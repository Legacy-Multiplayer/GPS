-- Standalone Grove Street demonstration for a Legacy server.
-- Install this as main/main.lua and the other example files as main/examples/.
local Examples = require("examples.gps_examples")

local vehicles = {}
local spawn = { x = 2490, y = -1668, z = 13.4, heading = 90 }

local function message(playerId, text)
    sendMessage(playerId, 0xFFFFFFFF, text)
end

local function removeCar(playerId)
    Examples.stopAutopilot(playerId)
    local vehicleId = vehicles[playerId]

    if vehicleId and isVehicleValid(vehicleId) then
        removeVehicle(vehicleId)
    end

    vehicles[playerId] = nil
end

local function spawnPlayerAtGrove(playerId)
    Examples.cleanup(playerId)
    removeCar(playerId)
    setPlayerInterior(playerId, 0)
    setPlayerDimension(playerId, 0)
    setPlayerControllable(playerId, true)
    setPlayerSpawnData(playerId, 23, spawn.x, spawn.y, spawn.z, spawn.heading, 0, 0, 0, 0, 0, 0)
    spawnPlayer(playerId)
end

local function spawnCar(playerId, modelId)
    Examples.cleanup(playerId)
    removeCar(playerId)
    local x, y, z = getPlayerCoordinates(playerId)
    local vehicleId = spawnVehicle(modelId, x + 4, y, z + 0.5, getPlayerHeading(playerId), 1, 1, -1, false)

    if not vehicleId or vehicleId <= 0 or vehicleId >= 65535 then
        return message(playerId, "Vehicle spawn failed.")
    end

    vehicles[playerId] = vehicleId
    setPlayerVehicle(playerId, vehicleId, 0)
end

local commands = {
    help = function(playerId)
        message(playerId, "/grove /infernus /nrg /delveh /autopilot /autostop /gpsstatus /taxi /taxicancel")
    end,

    grove = spawnPlayerAtGrove,
    delveh = removeCar,
    autopilot = Examples.toggleAutopilot,
    autostop = Examples.stopAutopilot,
    gpsstatus = Examples.status,
    taxi = Examples.callTaxi,
    taxicancel = Examples.cancelTaxi,

    infernus = function(playerId)
        spawnCar(playerId, 411)
    end,

    nrg = function(playerId)
        spawnCar(playerId, 522)
    end,
}

addEventHandler("onMainScriptInit", function()
    setServerDescription("GPS examples - Grove Street")
    setWorldTime(12)
    setWorldWeather(1)
    disableInteriorEntrances()
end)

addEventHandler("onPlayerConnect", spawnPlayerAtGrove)

addEventHandler("onPlayerSpawn", function(playerId)
    setPlayerControllable(playerId, true)
    resetPlayerCamera(playerId)
    message(playerId, "GPS examples. /help lists the available commands.")
end)

addEventHandler("onPlayerDisconnect", removeCar)

addEventHandler("onPlayerCommandText", function(playerId, text)
    local command = text:match("^/(%S+)%s*$")
    local handler = command and commands[command:lower()]

    if not handler then
        return 0
    end

    handler(playerId)
    return 1
end)

addEventHandler("onMainScriptExit", function()
    for playerId in pairs(vehicles) do
        removeCar(playerId)
    end
end)
