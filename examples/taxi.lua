-- Example taxi service. GPS supplies routes; this script owns the taxi,
-- driver, pickup/boarding lifecycle and calls to Legacy's driveNPC function.
local GPS = require("gps")
local Driving = require("examples.driving")
local WorldQuery = require("examples.world_query")
local Taxi = {}

local TAXI_MODEL = 420
local DRIVER_SKINS = { 258, 259, 261, 262 }
local PICKUP_MARKER = 91
local TAXI_COLOR = 0xFFD34DFF

local context
local customers = {}

function Taxi.configure(sharedContext)
    context = sharedContext
end

function Taxi.isActive(playerId)
    return customers[playerId] ~= nil
end

function Taxi.cancel(playerId, reason)
    local customer = customers[playerId]

    if not customer then
        return
    end

    -- Detach first because destroying the NPC can invoke cleanup callbacks.
    customers[playerId] = nil

    if customer.search then
        customer.search:cancel()
    end

    if customer.driverId and doesNPCExist(customer.driverId) then
        destroyNPC(customer.driverId)
    end

    if customer.vehicleId and isVehicleValid(customer.vehicleId) then
        removeVehicle(customer.vehicleId)
    end

    if context.isCurrent(playerId, customer.session) then
        context.removeMarker(playerId, PICKUP_MARKER)

        if reason then
            context.message(playerId, reason)
        end
    end
end

local function playerIsPassenger(playerId, customer)
    return customer.vehicleId and getPlayerVehicleId(playerId) == customer.vehicleId
        and getPlayerVehicleSeat(playerId) > 0
end

local function stopDriver(customer)
    if customer.driverId and customer.vehicleId and doesNPCExist(customer.driverId)
        and isVehicleValid(customer.vehicleId)
    then
        local position = Driving.vehiclePosition(customer.vehicleId)
        driveNPC(customer.driverId, position.x, position.y, position.z,
            getVehicleRotation(customer.vehicleId), 0, 0, 0,
            { brake = true, handbrake = true, throttle = 0, steer = 0, yawRate = 0 })
    end
end

local function roadCandidates(position, dimension, interior)
    local roads = GPS.getNearbyRoads(position, {
        minDistance = 140,
        maxDistance = 280,
        maxHeightDifference = 15,
        limit = 160,
    }) or {}

    local candidates = {}

    for _, road in ipairs(roads) do
        local spawn = Driving.groundPosition(road, dimension, interior)

        if spawn then
            local hits, problem = overlapWorldSphere(dimension, interior, spawn.x, spawn.y, spawn.z, 2.5,
                { mask = COLLISION_VEHICLE })

            if not problem and hits and #hits == 0 then
                local wall = WorldQuery.raycast(dimension, interior,
                    position.x, position.y, position.z + 1,
                    spawn.x, spawn.y, spawn.z + 1,
                    { mask = Driving.STATIC_MASK })

                candidates[#candidates + 1] = {
                    road = road,
                    spawn = spawn,
                    -- Keep the 140 m minimum while preferring an efficient
                    -- approach hidden behind scenery over a distant detour.
                    score = (wall and 1000 or 0) - Driving.distance(position, spawn),
                }
            end
        end
    end

    table.sort(candidates, function(first, second)
        return first.score > second.score
    end)

    return candidates
end

local function tryCandidate(customer)
    while customer.candidateIndex <= math.min(24, #customer.candidates) do
        local candidate = customer.candidates[customer.candidateIndex]
        local search = GPS.beginRoute(candidate.road, customer.pickup)

        if search then
            customer.search = search
            customer.candidate = candidate
            return true
        end

        customer.candidateIndex = customer.candidateIndex + 1
    end

    return false
end

function Taxi.call(playerId)
    if customers[playerId] then
        return context.message(playerId, "You already have a taxi. /taxicancel dismisses it.")
    end

    if not context.ready() then
        return context.message(playerId, "The taxi service is unavailable right now.")
    end

    if isPlayerInAnyVehicle(playerId) or getPlayerInterior(playerId) ~= 0 then
        return context.message(playerId, "Call your taxi while standing outside on foot.")
    end

    local position = Driving.playerPosition(playerId)
    local dimension = getPlayerDimension(playerId)
    local interior = getPlayerInterior(playerId)
    local pickup, problem = GPS.nearestRoad(position, {
        maxDistance = 80,
        maxHeightDifference = 5,
        predicate = function(road)
            return Driving.clearConnection(position, road, dimension, interior)
        end,
    })

    if not pickup then
        return context.message(playerId, "Walk closer to an accessible road before calling a taxi.")
    end

    local candidates = roadCandidates(position, dimension, interior)

    if #candidates == 0 then
        return context.message(playerId, "No taxi can approach this pickup point right now.")
    end

    -- A new booking must not depart toward an old autopilot/taxi marker.
    -- Map clicks after this call can queue the customer's new destination.
    context.clearDestination(playerId)

    local customer = {
        session = context.session(playerId),
        dimension = dimension,
        interior = interior,
        pickup = pickup,
        candidates = candidates,
        candidateIndex = 1,
        stage = "finding a taxi",
        createdAt = getSystemTickCount(),
    }
    customers[playerId] = customer

    if not tryCandidate(customer) then
        return Taxi.cancel(playerId, "There is no connected road route to your pickup point.")
    end

    context.mark(playerId, PICKUP_MARKER, pickup, TAXI_COLOR)
    context.message(playerId, "Taxi requested. Wait near the yellow pickup marker.")
end

local function spawnTaxi(playerId, customer, route, now)
    local position = customer.candidate.spawn
    local occupants, queryError = overlapWorldSphere(customer.dimension, customer.interior,
        position.x, position.y, position.z, 2.5, { mask = COLLISION_VEHICLE })

    -- The caller or another vehicle may have moved while A* was running.
    -- Recheck before creating anything so the taxi never appears beside them.
    if Driving.distance(Driving.playerPosition(playerId), position) < 140
        or queryError or not occupants or #occupants > 0
    then
        customer.candidateIndex = customer.candidateIndex + 1

        if tryCandidate(customer) then
            return
        end

        return Taxi.cancel(playerId, "No clear distant approach point is available.")
    end

    local nextPoint = route.points[2] or route.points[1]
    local heading = math.deg(math.atan(-(nextPoint.x - position.x), nextPoint.y - position.y)) % 360

    local vehicleId = spawnVehicle(TAXI_MODEL, position.x, position.y, position.z, heading, 6, 1, -1, false)

    if not vehicleId or vehicleId <= 0 or vehicleId >= 65535 then
        return Taxi.cancel(playerId, "No taxi vehicle could be created.")
    end

    customer.vehicleId = vehicleId
    setVehicleDimension(vehicleId, customer.dimension)
    setVehicleInterior(vehicleId, customer.interior)

    local skinId = DRIVER_SKINS[math.random(#DRIVER_SKINS)]
    local driverId = createNPC("Taxi_" .. playerId, skinId, position.x, position.y, position.z, heading,
        { dimension = customer.dimension, interior = customer.interior })

    if not driverId or driverId < 0 or driverId >= 65535 then
        return Taxi.cancel(playerId, "No taxi driver slot is available.")
    end

    customer.driverId = driverId

    if not setPlayerVehicle(driverId, vehicleId, 0) then
        return Taxi.cancel(playerId, "The taxi driver could not enter the vehicle.")
    end

    setVehicleEngine(vehicleId, true)
    customer.stage = "approaching pickup"
    customer.journey = Driving.newJourney(route, position, now)
    customer.candidates = nil
    customer.lastDriveAt = now
    context.message(playerId, string.format("Your taxi is on its way, about %.0f metres by road.", route.distance))
end

local function beginTrip(playerId, customer)
    local destination = context.destination(playerId)

    if not destination then
        return context.message(playerId, "Mark a road destination on your map when you are ready.")
    end

    if customer.search then
        customer.search:cancel()
    end

    local search, problem = GPS.beginRoute(Driving.vehiclePosition(customer.vehicleId), destination)

    if not search then
        return context.message(playerId, "That destination cannot be reached: " .. tostring(problem))
    end

    customer.search = search
    customer.journey = nil
    customer.stage = "planning your trip"
    stopDriver(customer)
    context.message(playerId, "Calculating your taxi route...")
end

function Taxi.setDestination(playerId)
    local customer = customers[playerId]

    if not customer then
        return
    end

    if playerIsPassenger(playerId, customer) then
        beginTrip(playerId, customer)
    else
        context.message(playerId, "Destination saved. Board your taxi when it arrives.")
    end
end

local function startDeparture(playerId, customer)
    local position = Driving.vehiclePosition(customer.vehicleId)
    local candidates = GPS.getNearbyRoads(position, { minDistance = 180, maxDistance = 300, limit = 32 }) or {}
    local destination = candidates[#candidates]

    if not destination then
        return Taxi.cancel(playerId)
    end

    local search = GPS.beginRoute(position, destination)

    if not search then
        return Taxi.cancel(playerId)
    end

    customer.search = search
    customer.journey = nil
    customer.stage = "leaving"
    context.removeMarker(playerId, PICKUP_MARKER)
end

local function updateTaxi(playerId, customer, now)
    if not context.isCurrent(playerId, customer.session)
        or getPlayerDimension(playerId) ~= customer.dimension or getPlayerInterior(playerId) ~= customer.interior
    then
        return Taxi.cancel(playerId)
    end

    if customer.vehicleId then
        if not isVehicleValid(customer.vehicleId) or not doesNPCExist(customer.driverId)
            or getPlayerVehicleId(customer.driverId) ~= customer.vehicleId or getPlayerVehicleSeat(customer.driverId) ~= 0
        then
            return Taxi.cancel(playerId, "Your taxi is no longer available.")
        end

        local stolen = false
        forEachPlayer(function(otherId)
            if getPlayerVehicleId(otherId) == customer.vehicleId and getPlayerVehicleSeat(otherId) == 0 then
                stolen = true
            end
        end)

        if stolen then
            return Taxi.cancel(playerId, "Taxi service ended because the driver's seat changed.")
        end

        if getVehicleHealth(customer.vehicleId) < 250 then
            return Taxi.cancel(playerId, "Your taxi is too damaged to continue.")
        end
    end

    -- Natural passenger entry can finish just before the pickup-arrival tick.
    -- Accept that transition instead of deleting the taxi underneath its rider.
    if customer.stage == "approaching pickup" and playerIsPassenger(playerId, customer) then
        stopDriver(customer)
        customer.journey = nil
        customer.stage = "waiting for destination"
        context.message(playerId, "Welcome! Mark your destination on the map.")

        if context.destination(playerId) then
            beginTrip(playerId, customer)
        end
    end

    if customer.stage == "finding a taxi" or customer.stage == "approaching pickup" then
        if isPlayerInAnyVehicle(playerId) or Driving.distance(Driving.playerPosition(playerId), customer.pickup) > 80 then
            return Taxi.cancel(playerId, "Taxi cancelled because you left the pickup area.")
        end

        if Driving.elapsed(now, customer.createdAt) > 120000 then
            return Taxi.cancel(playerId, "Your taxi could not reach the pickup point in time.")
        end
    end

    if customer.search then
        local status, route, problem = customer.search:step(160)

        if status == "pending" then
            return
        end

        customer.search = nil

        if status ~= "ready" then
            if customer.stage == "finding a taxi" then
                customer.candidateIndex = customer.candidateIndex + 1
                if tryCandidate(customer) then
                    return
                end
            end

            return Taxi.cancel(playerId, "The taxi could not find a road route: " .. tostring(problem))
        end

        if customer.stage == "finding a taxi" and route.distance > 600 then
            customer.candidateIndex = customer.candidateIndex + 1

            if tryCandidate(customer) then
                return
            end

            return Taxi.cancel(playerId, "No taxi has a practical approach route to this pickup point.")
        end

        if customer.stage == "finding a taxi" then
            return spawnTaxi(playerId, customer, route, now)
        end

        customer.journey = Driving.newJourney(route, Driving.vehiclePosition(customer.vehicleId), now)
        customer.lastDriveAt = now

        if customer.stage == "planning your trip" then
            customer.stage = "driving you"
            context.message(playerId, string.format("Taxi trip started: %.0f metres by road.", route.distance))
        end
    end

    local aboard = playerIsPassenger(playerId, customer)

    if customer.stage == "waiting at pickup" then
        stopDriver(customer)

        if aboard then
            customer.stage = "waiting for destination"
            context.message(playerId, "Welcome! Mark your destination on the map.")
            if context.destination(playerId) then
                beginTrip(playerId, customer)
            end
        elseif Driving.elapsed(now, customer.arrivedAt) > 60000 then
            startDeparture(playerId, customer)
        end

        return
    end

    if customer.stage == "waiting for destination" or customer.stage == "arrived" then
        stopDriver(customer)
        if not aboard then
            startDeparture(playerId, customer)
        end
        return
    end

    if (customer.stage == "driving you" or customer.stage == "planning your trip") and not aboard then
        stopDriver(customer)
        startDeparture(playerId, customer)
        return
    end

    if not customer.journey or Driving.elapsed(now, customer.lastDriveAt) < 100 then
        return
    end

    local deltaSeconds = Driving.clamp(Driving.elapsed(now, customer.lastDriveAt) / 1000, 0.01, 0.2)
    customer.lastDriveAt = now
    local position = Driving.vehiclePosition(customer.vehicleId)
    local heading = getVehicleRotation(customer.vehicleId)
    local decision, problem = Driving.update(customer.journey, position, heading,
        customer.vehicleId, TAXI_MODEL, customer.dimension, customer.interior, now, deltaSeconds)

    if not decision then
        return Taxi.cancel(playerId, "Taxi stopped: " .. tostring(problem))
    end

    if decision.arrived then
        customer.journey = nil
        stopDriver(customer)

        if customer.stage == "approaching pickup" then
            customer.stage = "waiting at pickup"
            customer.arrivedAt = now
            context.message(playerId, "Your taxi has arrived. Enter as a passenger to choose your destination.")
        elseif customer.stage == "leaving" then
            Taxi.cancel(playerId)
        else
            customer.stage = "arrived"
            context.message(playerId, "Destination reached. Leave the taxi when you are ready.")
        end

        return
    end

    if decision.blocked then
        stopDriver(customer)

        if decision.justBlocked then
            context.message(playerId, "Path is blocked. Your taxi is waiting for it to clear.")
        end

        if decision.timedOut and not customer.journey.blockedTimeoutNotified then
            customer.journey.blockedTimeoutNotified = true
            context.message(playerId, "Path is still blocked. Your taxi will wait; choose another destination or use /taxicancel.")
        end

        return
    end

    if decision.justCleared then
        context.message(playerId, "Path cleared. Your taxi is continuing.")
    end

    local nextHeading = (heading + decision.yawRate * deltaSeconds) % 360
    local radians = math.rad(nextHeading)
    local nextPosition = {
        x = position.x - math.sin(radians) * decision.speed * deltaSeconds,
        y = position.y + math.cos(radians) * decision.speed * deltaSeconds,
        z = position.z,
    }
    local ground = Driving.groundPosition(nextPosition, customer.dimension, customer.interior)

    local heightLimit = 0.45 + Driving.distance(position, nextPosition) * 0.7

    if not ground or math.abs(ground.z - position.z) > heightLimit then
        return Taxi.cancel(playerId, "The taxi cannot safely continue on this surface.")
    end

    local scale = deltaSeconds * Driving.VELOCITY_SCALE
    local accepted = driveNPC(customer.driverId, ground.x, ground.y, ground.z, nextHeading,
        (ground.x - position.x) / scale, (ground.y - position.y) / scale, (ground.z - position.z) / scale,
        {
            steer = -Driving.clamp(decision.headingError / 60, -1, 1),
            throttle = decision.braking and 0 or 0.6,
            brake = decision.braking,
            yawRate = decision.yawRate,
        })

    if not accepted then
        Taxi.cancel(playerId, "The taxi driver is no longer able to drive.")
    end
end

function Taxi.update(now)
    for playerId, customer in pairs(customers) do
        local success, problem = pcall(updateTaxi, playerId, customer, now)

        if not success then
            print("[GPS example] Taxi error: " .. tostring(problem))
            Taxi.cancel(playerId, "Taxi service ended safely after an error.")
        end
    end
end

function Taxi.status(playerId)
    local customer = customers[playerId]

    if not customer then
        return "not called"
    end

    if customer.journey and customer.journey.blockedAt then
        return customer.stage .. " (path blocked)"
    end

    return customer.stage
end

function Taxi.entityRemoved(entityId, isDriver)
    for playerId, customer in pairs(customers) do
        local ownedId = isDriver and customer.driverId or customer.vehicleId

        if ownedId == entityId then
            Taxi.cancel(playerId, "Your taxi is no longer available.")
        end
    end
end

function Taxi.shutdown()
    for playerId in pairs(customers) do
        Taxi.cancel(playerId)
    end
end

return Taxi
