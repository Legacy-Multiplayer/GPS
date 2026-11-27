-- Test-server wiring only. The reusable include is includes/GPS.lua.
local GPS = require("GPS")
local Driving = require("examples.driving")
local Autopilot = require("examples.autopilot")
local Taxi = require("examples.taxi")
local Examples = {}

local DESTINATION_MARKER = 90
local DESTINATION_COLOR = 0xB2FF59FF

local sessions = {}
local destinations = {}
local markerEchoes = {}
local nextSession = 0
local ready = false
local timer

local context = {}

function context.message(playerId, text)
    if doesPlayerExist(playerId) then
        sendMessage(playerId, DESTINATION_COLOR, "[GPS] " .. text)
    end
end

function context.ready()
    return ready
end

function context.session(playerId)
    return sessions[playerId]
end

function context.isCurrent(playerId, session)
    return session ~= nil and sessions[playerId] == session and doesPlayerExist(playerId)
end

function context.destination(playerId)
    return destinations[playerId]
end

function context.mark(playerId, markerId, position, color)
    local echoes = markerEchoes[playerId] or {}
    markerEchoes[playerId] = echoes

    if #echoes >= 32 then
        table.remove(echoes, 1)
    end

    -- Some clients report server-created coordinate blips through MapClick.
    -- Suppress only our own recent coordinates to avoid a marker feedback loop.
    echoes[#echoes + 1] = { x = position.x, y = position.y, at = getSystemTickCount() }
    createPlayerMapIcon(playerId, markerId, position.x, position.y, position.z, 0, color, 1)
end

function context.removeMarker(playerId, markerId)
    if doesPlayerExist(playerId) then
        removePlayerMapIcon(playerId, markerId)
    end
end

function context.clearDestination(playerId)
    destinations[playerId] = nil
    context.removeMarker(playerId, DESTINATION_MARKER)
end

Autopilot.configure(context)
Taxi.configure(context)

function Examples.cleanup(playerId)
    Autopilot.stop(playerId)
    Taxi.cancel(playerId)
    context.removeMarker(playerId, DESTINATION_MARKER)
    destinations[playerId] = nil
    markerEchoes[playerId] = nil
end

function Examples.stopAutopilot(playerId)
    Autopilot.stop(playerId, "Autopilot off. You have control.")
end

function Examples.toggleAutopilot(playerId)
    Autopilot.toggle(playerId)
end

function Examples.callTaxi(playerId)
    Taxi.call(playerId)
end

function Examples.cancelTaxi(playerId)
    Taxi.cancel(playerId, "Taxi dismissed.")
end

function Examples.status(playerId)
    context.message(playerId, "Autopilot: " .. Autopilot.status(playerId) .. ". Taxi: " .. Taxi.status(playerId) .. ".")

    if destinations[playerId] then
        local point = destinations[playerId]
        context.message(playerId, string.format("Road destination: %.1f, %.1f, %.1f.", point.x, point.y, point.z))
    end
end

local function onMapClick(playerId, x, y, z)
    if not ready or not sessions[playerId] then
        return
    end

    local now = getSystemTickCount()
    local echoes = markerEchoes[playerId] or {}

    for index = #echoes, 1, -1 do
        local echo = echoes[index]

        if Driving.elapsed(now, echo.at) > 3000 then
            table.remove(echoes, index)
        elseif math.abs(x - echo.x) < 0.05 and math.abs(y - echo.y) < 0.05 then
            table.remove(echoes, index)
            return
        end
    end

    local destination, problem = GPS.nearestRoad({ x = x, y = y, z = z }, {
        maxDistance = 100,
        ignoreHeight = true,
    })

    if not destination then
        return context.message(playerId, "Choose a point closer to a road.")
    end

    local previous = destinations[playerId]

    if previous and previous.id == destination.id then
        return
    end

    destinations[playerId] = destination
    context.mark(playerId, DESTINATION_MARKER, destination, DESTINATION_COLOR)

    if Taxi.isActive(playerId) then
        Taxi.setDestination(playerId)
    else
        Autopilot.setDestination(playerId, destination)

        if Autopilot.status(playerId) == "off" then
            context.message(playerId, "Road destination marked. Use /autopilot or call /taxi.")
        end
    end
end

addEventHandler("onMainScriptInit", function()
    local loaded, problem = GPS.initialize()

    if not loaded then
        print("[GPS examples] Could not load road data: " .. tostring(problem))
        return
    end

    if not loadWorldCollision() then
        print("[GPS examples] Could not load world.collision for the driving examples.")
        return
    end

    ready = true
    local info = GPS.getInfo()
    print(string.format("[GPS examples] Ready: %d road nodes, %d connections.", info.nodeCount, info.edgeCount))

    local previousTick = getSystemTickCount()
    timer = createTimer(function()
        local now = getSystemTickCount()
        local deltaSeconds = Driving.clamp(Driving.elapsed(now, previousTick) / 1000, 0.01, 0.2)
        previousTick = now
        Autopilot.update(now, deltaSeconds)
        Taxi.update(now)
    end, 50, true)

    assert(timer and timer ~= 0, "GPS example update timer could not be created")
end)

addEventHandler("onPlayerConnect", function(playerId)
    nextSession = nextSession + 1
    sessions[playerId] = nextSession
end)

addEventHandler("onPlayerDisconnect", function(playerId)
    Examples.cleanup(playerId)
    sessions[playerId] = nil
end)

addEventHandler("onPlayerDeath", Examples.cleanup)
addEventHandler("onPlayerClickMap", onMapClick)

addEventHandler("onNPCDestroy", function(driverId)
    Taxi.entityRemoved(driverId, true)
end)

addEventHandler("onVehicleDeath", function(vehicleId)
    Taxi.entityRemoved(vehicleId, false)
end)

addEventHandler("onMainScriptExit", function()
    if timer then
        removeTimer(timer)
        timer = nil
    end

    Autopilot.shutdown()
    Taxi.shutdown()

    for playerId in pairs(sessions) do
        context.removeMarker(playerId, DESTINATION_MARKER)
    end

    sessions = {}
    destinations = {}
    markerEchoes = {}
    ready = false
end)

return Examples
