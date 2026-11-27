-- Example: use GPS routes to control the caller's existing vehicle.
-- The caller remains its human driver; this example never creates an NPC.
local GPS = require("gps")
local Driving = require("examples.driving")
local Autopilot = {}

local context
local drivers = {}
local controls = {
    CONTROL_MOVE_FORWARD,
    CONTROL_MOVE_BACKWARD,
    CONTROL_MOVE_LEFT,
    CONTROL_MOVE_RIGHT,
    CONTROL_ACCELERATE,
    CONTROL_BRAKE,
    CONTROL_HANDBRAKE,
}

function Autopilot.configure(sharedContext)
    context = sharedContext
end

function Autopilot.stop(playerId, reason)
    local driver = drivers[playerId]

    if not driver then
        return
    end

    drivers[playerId] = nil

    if driver.search then
        driver.search:cancel()
    end

    if context.isCurrent(playerId, driver.session) then
        if driver.savedControls and isVehicleValid(driver.vehicleId)
            and getPlayerVehicleId(playerId) == driver.vehicleId and getPlayerVehicleSeat(playerId) == 0
        then
            local _, _, verticalVelocity = getVehicleVelocity(driver.vehicleId)
            setVehicleVelocity(driver.vehicleId, 0, 0, verticalVelocity)
            setVehicleAngularVelocity(driver.vehicleId, 0, 0, 0)
        end

        for control, enabled in pairs(driver.savedControls or {}) do
            setPlayerControlEnabled(playerId, control, enabled)
        end

        if reason then
            context.message(playerId, reason)
        end
    end
end

function Autopilot.setDestination(playerId, destination)
    local driver = drivers[playerId]

    if not driver then
        return
    end

    local position = Driving.vehiclePosition(driver.vehicleId)
    local search, problem = GPS.beginRoute(position, destination, {
        maxSnapDistance = 35,
        maxHeightDifference = 4,
        startPredicate = function(road)
            return Driving.clearConnection(position, road, driver.dimension, driver.interior)
        end,
    })

    if not search then
        return Autopilot.stop(playerId, "Cannot start autopilot: " .. tostring(problem))
    end

    if driver.search then
        driver.search:cancel()
    end

    driver.search = search
    driver.journey = nil

    if not driver.savedControls then
        driver.savedControls = {}

        for _, control in ipairs(controls) do
            driver.savedControls[control] = isPlayerControlEnabled(playerId, control)
            setPlayerControlEnabled(playerId, control, false)
        end
    end

    local _, _, verticalVelocity = getVehicleVelocity(driver.vehicleId)
    setVehicleVelocity(driver.vehicleId, 0, 0, verticalVelocity)
    context.message(playerId, "Calculating your road route...")
end

function Autopilot.toggle(playerId)
    if drivers[playerId] then
        return Autopilot.stop(playerId, "Autopilot off. You have control.")
    end

    if not context.ready() then
        return context.message(playerId, "GPS is unavailable right now.")
    end

    local vehicleId = getPlayerVehicleId(playerId)

    if not isVehicleValid(vehicleId) or getPlayerVehicleSeat(playerId) ~= 0 then
        return context.message(playerId, "Enter your driver's seat first. Use /infernus or /nrg.")
    end

    if getPlayerInterior(playerId) ~= 0 then
        return context.message(playerId, "Autopilot needs an outdoor road.")
    end

    local modelId = getVehicleModel(vehicleId)

    if modelId ~= 411 and modelId ~= 522 then
        return context.message(playerId, "This example supports the /infernus and /nrg vehicles.")
    end

    drivers[playerId] = {
        session = context.session(playerId),
        vehicleId = vehicleId,
        modelId = modelId,
        dimension = getPlayerDimension(playerId),
        interior = getPlayerInterior(playerId),
    }

    local destination = context.destination(playerId)

    if destination then
        Autopilot.setDestination(playerId, destination)
    else
        context.message(playerId, "Autopilot ready. Mark a road destination on your map.")
    end
end

local function updateDriver(playerId, driver, now, deltaSeconds)
    if not context.isCurrent(playerId, driver.session) or not isVehicleValid(driver.vehicleId)
        or getPlayerVehicleId(playerId) ~= driver.vehicleId or getPlayerVehicleSeat(playerId) ~= 0
        or getPlayerDimension(playerId) ~= driver.dimension or getPlayerInterior(playerId) ~= driver.interior
    then
        return Autopilot.stop(playerId, "Autopilot stopped because your vehicle or world changed.")
    end

    if driver.search then
        local status, route, problem = driver.search:step(160)

        if status == "pending" then
            return
        end

        driver.search = nil

        if status ~= "ready" then
            return Autopilot.stop(playerId, "No road route: " .. tostring(problem))
        end

        driver.journey = Driving.newJourney(route, Driving.vehiclePosition(driver.vehicleId), now)
        context.message(playerId, string.format("Autopilot driving %.0f metres. /autostop returns control.", route.distance))
    end

    if not driver.journey or not isVehicleGrounded(driver.vehicleId) then
        return
    end

    if getVehicleHealth(driver.vehicleId) < 250 then
        return Autopilot.stop(playerId, "Autopilot stopped because the vehicle is damaged.")
    end

    local heading = getVehicleRotation(driver.vehicleId)
    local decision, problem = Driving.update(
        driver.journey, Driving.vehiclePosition(driver.vehicleId), heading,
        driver.vehicleId, driver.modelId, driver.dimension, driver.interior, now, deltaSeconds
    )

    if not decision then
        return Autopilot.stop(playerId, "Autopilot stopped: " .. tostring(problem))
    end

    if decision.arrived then
        return Autopilot.stop(playerId, "Destination reached. You have control.")
    end

    local _, _, verticalVelocity = getVehicleVelocity(driver.vehicleId)

    if decision.blocked then
        setVehicleVelocity(driver.vehicleId, 0, 0, verticalVelocity)
        setVehicleAngularVelocity(driver.vehicleId, 0, 0, 0)

        if decision.justBlocked then
            context.message(playerId, "Path is blocked. Autopilot is waiting for it to clear.")
        end

        if decision.timedOut then
            Autopilot.stop(playerId, "Path is still blocked. Autopilot off; you have control.")
        end

        return
    end

    if decision.justCleared then
        context.message(playerId, "Path cleared. Autopilot is continuing.")
    end

    setVehicleAngularVelocity(driver.vehicleId, 0, 0, math.rad(decision.yawRate) / Driving.VELOCITY_SCALE)
    setVehicleVelocity(
        driver.vehicleId,
        decision.forwardX * decision.speed / Driving.VELOCITY_SCALE,
        decision.forwardY * decision.speed / Driving.VELOCITY_SCALE,
        verticalVelocity
    )
end

function Autopilot.update(now, deltaSeconds)
    for playerId, driver in pairs(drivers) do
        local success, problem = pcall(updateDriver, playerId, driver, now, deltaSeconds)

        if not success then
            print("[GPS example] Autopilot error: " .. tostring(problem))
            Autopilot.stop(playerId, "Autopilot stopped safely after an error.")
        end
    end
end

function Autopilot.status(playerId)
    local driver = drivers[playerId]

    if not driver then
        return "off"
    elseif driver.search then
        return "calculating route"
    elseif driver.journey and driver.journey.blockedAt then
        return "waiting for path to clear"
    elseif driver.journey then
        return "driving"
    end

    return "waiting for a map destination"
end

function Autopilot.shutdown()
    for playerId in pairs(drivers) do
        Autopilot.stop(playerId)
    end
end

return Autopilot
