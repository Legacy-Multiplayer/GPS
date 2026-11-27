-- Simulated-controller checks. Actual client movement remains a gameplay test.
package.path = "./includes/?.lua;./?.lua;" .. package.path

local controlsList = {
    "CONTROL_MOVE_FORWARD", "CONTROL_MOVE_BACKWARD", "CONTROL_MOVE_LEFT",
    "CONTROL_MOVE_RIGHT", "CONTROL_ACCELERATE", "CONTROL_BRAKE", "CONTROL_HANDBRAKE",
}

for index, name in ipairs(controlsList) do
    _G[name] = index
end

COLLISION_WORLD, COLLISION_OBJECT, COLLISION_VEHICLE, PHYSICS_ENTITY_VEHICLE = 1, 2, 4, 1
COLLISION_PLAYER = 8

local events, timers, cars, npcs, messages, permissions = {}, {}, {}, {}, {}, {}
local players = { [5] = { x = 2490, y = -1668, z = 13.4, vehicle = 0, seat = -1 } }
local now, nextCar, nextNpc, npcCreations = 0, 10, 1000, 0
local blocked = false
local obstacleMask = COLLISION_VEHICLE
local skins = {}
local createdCars = {}

local function entity(id)
    return players[id] or npcs[id]
end

function addEventHandler(name, callback)
    events[name] = events[name] or {}
    table.insert(events[name], callback)
end

local function emit(name, ...)
    for _, callback in ipairs(events[name] or {}) do callback(...) end
end

function createTimer(callback)
    timers[#timers + 1] = callback
    return #timers
end

function removeTimer(id) timers[id] = false end
function getSystemTickCount() return now end
function doesPlayerExist(id) return players[id] ~= nil end
function sendMessage(_, _, text) messages[#messages + 1] = text end
function loadWorldCollision() return true end
function getPlayerDimension() return 0 end
function getPlayerInterior() return 0 end
function setVehicleDimension() return true end
function setVehicleInterior() return true end
function setVehicleEngine() return true end

function getPlayerCoordinates(id)
    local player = assert(entity(id))
    local car = cars[player.vehicle]
    if car then return car.x, car.y, car.z end
    return player.x, player.y, player.z
end

function getPlayerVehicleId(id) return entity(id).vehicle end
function getPlayerVehicleSeat(id) return entity(id).seat end
function isPlayerInAnyVehicle(id) return entity(id).vehicle ~= 0 end
function isPlayerInVehicle(id, vehicle) return entity(id).vehicle == vehicle end
function isVehicleValid(id) return cars[id] ~= nil end
function getVehicleModel(id) return cars[id].model end
function getVehicleHealth() return 1000 end
function isVehicleGrounded() return true end
function getVehicleRotation(id) return cars[id].heading end
function getVehicleCoordinates(id) return cars[id].x, cars[id].y, cars[id].z end
function getVehicleVelocity(id) return cars[id].vx, cars[id].vy, cars[id].vz end

function setVehicleVelocity(id, x, y, z)
    cars[id].vx, cars[id].vy, cars[id].vz = x, y, z
    return true
end

function setVehicleAngularVelocity(id, _, _, z)
    cars[id].yaw = z
    return true
end

function isPlayerControlEnabled(_, control) return permissions[control] ~= false end
function setPlayerControlEnabled(_, control, enabled) permissions[control] = enabled end

function createPlayerMapIcon(id, _, x, y, z)
    -- Exercise the coordinate-blip echo guard with an immediate echo.
    emit("onPlayerClickMap", id, x, y, z)
    return true
end

function removePlayerMapIcon() return true end
function forEachPlayer(callback) for id in pairs(players) do callback(id) end end
function raycastWorld() return nil end
function overlapWorldSphere() return {} end

function sphereCastWorld(_, _, x, y, z, endX, endY, endZ, radius, options)
    if x == endX and y == endY and endZ < z then
        return { z = 12.35, normalZ = 1, fraction = 0.5 }
    end
    if blocked and (options.mask & obstacleMask) ~= 0 then
        return { entityType = 0, entityId = -1, fraction = 0.5 }
    end
    return nil
end

function spawnVehicle(model, x, y, z, heading)
    nextCar = nextCar + 1
    cars[nextCar] = { model = model, x = x, y = y, z = z, heading = heading, vx = 0, vy = 0, vz = 0, yaw = 0 }
    createdCars[#createdCars + 1] = { id = nextCar, model = model, x = x, y = y }
    return nextCar
end

function removeVehicle(id)
    cars[id] = nil
    for _, player in pairs(players) do
        if player.vehicle == id then player.vehicle, player.seat = 0, -1 end
    end
end

function createNPC(_, skin, x, y, z)
    nextNpc = nextNpc + 1
    npcCreations = npcCreations + 1
    skins[skin] = true
    npcs[nextNpc] = { x = x, y = y, z = z, skin = skin, vehicle = 0, seat = -1 }
    return nextNpc
end

function doesNPCExist(id) return npcs[id] ~= nil end
function destroyNPC(id) npcs[id] = nil; emit("onNPCDestroy", id) end

function setPlayerVehicle(id, vehicle, seat)
    local player = entity(id)
    player.vehicle, player.seat = vehicle, seat
    return true
end

function driveNPC(id, x, y, z, heading, vx, vy, vz)
    local npc = npcs[id]
    local car = npc and cars[npc.vehicle]
    if not car or npc.seat ~= 0 then return false end
    car.x, car.y, car.z, car.heading = x, y, z, heading
    car.vx, car.vy, car.vz = vx, vy, vz
    car.npcDriven = true
    return true
end

local Examples = require("examples.gps_examples")
local Taxi = require("examples.taxi")
local Autopilot = require("examples.autopilot")

emit("onMainScriptInit")
emit("onPlayerConnect", 5)

local function step(count)
    for _ = 1, count do
        now = now + 50
        for _, callback in pairs(timers) do if callback then callback() end end
        for _, car in pairs(cars) do
            if not car.npcDriven then
                car.heading = (car.heading + math.deg(car.yaw) * 50 * 0.05) % 360
                car.x = car.x + car.vx * 50 * 0.05
                car.y = car.y + car.vy * 50 * 0.05
            end
        end
    end
end

local function resetPlayer()
    Examples.cleanup(5)
    players[5] = { x = 2490, y = -1668, z = 13.4, vehicle = 0, seat = -1 }
end

local function messageCount(text)
    local count = 0

    for _, message in ipairs(messages) do
        if message:find(text, 1, true) then
            count = count + 1
        end
    end

    return count
end

local Driving = require("examples.driving")
local originalCast = sphereCastWorld
local obstaclePresent = true
sphereCastWorld = function(dimension, interior, x, y, z, endX, endY, endZ, radius, options)
    if obstaclePresent and (options.mask & COLLISION_VEHICLE) ~= 0
        and y <= 7 and endY >= 7
    then
        return { entityType = 1, entityId = 99, fraction = 0.5 }
    end

    return originalCast(dimension, interior, x, y, z, endX, endY, endZ, radius, options)
end

local position = { x = 0, y = 0, z = 13.4 }
local journey = Driving.newJourney({ points = { position, { x = 0, y = 100, z = 13.4 } } }, position, 0)
journey.speed = 10
local decision = assert(Driving.update(journey, position, 0, 1, 411, 0, 0, 1000, 0.05))
assert(decision.blocked and decision.justBlocked)
decision = assert(Driving.update(journey, position, 0, 1, 411, 0, 0, 1100, 0.05))
assert(decision.blocked and not decision.justBlocked, "stopping shrank the sensor and lost the obstacle")
obstaclePresent = false
decision = assert(Driving.update(journey, position, 0, 1, 411, 0, 0, 30000, 0.05))
assert(decision.justCleared and decision.speed > 0, "waiting was incorrectly counted as being stuck")
sphereCastWorld = originalCast
print("PASS stopped vehicles retain their obstacle corridor and reset the progress timer on clearing")

local car = spawnVehicle(411, 2490, -1668, 13.4, 90)
setPlayerVehicle(5, car, 0)
permissions[1] = false
Examples.toggleAutopilot(5)
assert(npcCreations == 0 and permissions[2] ~= false)
emit("onPlayerClickMap", 5, 2230, -1651, 0)
step(1600)
assert(Autopilot.status(5) == "off")
assert(math.abs(cars[car].x - 2230) < 5 and math.abs(cars[car].y + 1651) < 5)
assert(permissions[1] == false and permissions[2] == true and npcCreations == 0)
print("PASS human autopilot follows a map route and restores prior controls without an NPC")

Examples.toggleAutopilot(5)
emit("onPlayerClickMap", 5, 2490, -1663, 0)
blocked = true
step(180)
blocked = false
assert(Autopilot.status(5) == "off" and permissions[2] == true)
assert(messageCount("Path is blocked. Autopilot is waiting") == 1)
print("PASS obstructed autopilot stops safely")

Examples.toggleAutopilot(5)
for _ = 1, 40 do
    step(1)
    if Autopilot.status(5) == "driving" then break end
end
local beforeBlock = messageCount("Path is blocked. Autopilot is waiting")
blocked = true
step(60)
assert(Autopilot.status(5) == "waiting for path to clear")
assert(cars[car].vx == 0 and cars[car].vy == 0)
assert(messageCount("Path is blocked. Autopilot is waiting") == beforeBlock + 1)
blocked = false
step(30)
assert(Autopilot.status(5) == "driving")
assert(messageCount("Path cleared. Autopilot is continuing.") == 1)
Examples.stopAutopilot(5)
print("PASS temporary obstacles pause/resume autopilot without notification spam")

resetPlayer()
emit("onPlayerClickMap", 5, 2230, -1651, 0)
Examples.callTaxi(5)
for _ = 1, 1000 do
    step(1)
    if npcCreations > 0 then break end
end
assert(npcCreations == 1, "taxi driver did not spawn")
local taxiCar = createdCars[#createdCars]
assert(taxiCar.model == 420)
local spawnDistance = math.sqrt((taxiCar.x - 2490)^2 + (taxiCar.y + 1668)^2)
assert(spawnDistance >= 140, "taxi spawned beside the player")
assert(skins[258] or skins[259] or skins[261] or skins[262])
assert(players[5].vehicle == 0)
print("PASS taxi model, requested random driver skin and distant spawn")

for _ = 1, 2400 do
    step(1)
    if Taxi.status(5) == "waiting at pickup" then break end
end
assert(Taxi.status(5) == "waiting at pickup", "taxi did not reach pickup: " .. Taxi.status(5))
-- Simulate normal client passenger entry, not a script boarding command.
setPlayerVehicle(5, taxiCar.id, 1)
step(2)
assert(players[5].vehicle == taxiCar.id and players[5].seat > 0)
assert(Taxi.status(5) == "waiting for destination")
print("PASS taxi approaches, waits and boards the owner as a passenger")

emit("onPlayerClickMap", 5, 2230, -1651, 0)
obstacleMask = COLLISION_PLAYER
blocked = true
step(240)
assert(Taxi.status(5) == "driving you (path blocked)")
assert(cars[taxiCar.id] and players[5].seat > 0, "blocked taxi disappeared with the passenger")
assert(cars[taxiCar.id].vx == 0 and cars[taxiCar.id].vy == 0)
assert(messageCount("Path is blocked. Your taxi is waiting") == 1)
assert(messageCount("Path is still blocked. Your taxi will wait") == 1)
blocked = false
obstacleMask = COLLISION_VEHICLE
for _ = 1, 2400 do
    step(1)
    if Taxi.status(5) == "arrived" then break end
end
assert(Taxi.status(5) == "arrived", "taxi did not finish the trip: " .. Taxi.status(5))
assert(players[5].seat > 0 and cars[taxiCar.id].npcDriven)
assert(messageCount("Path cleared. Your taxi is continuing.") == 1)
print("PASS passenger map destination drives an NPC taxi to arrival")

Examples.cancelTaxi(5)
assert(not cars[taxiCar.id] and not next(npcs) and players[5].vehicle == 0)
print("PASS taxi cancellation removes owned entities and cancels work")

math.randomseed(42)
for _ = 1, 20 do
    resetPlayer()
    Examples.callTaxi(5)
    local previous = npcCreations
    for _ = 1, 1000 do step(1); if npcCreations > previous then break end end
    Examples.cancelTaxi(5)
end
for _, skin in ipairs({ 258, 259, 261, 262 }) do assert(skins[skin]) end
print("PASS driver randomization can select all four requested skins")

resetPlayer()
Examples.callTaxi(5)
emit("onPlayerDisconnect", 5)
step(20)
assert(not next(npcs) and Taxi.status(5) == "not called")
emit("onPlayerConnect", 5)
assert(Autopilot.status(5) == "off" and Taxi.status(5) == "not called")
print("PASS disconnect and reused player ID retain no old taxi or controller")

emit("onMainScriptExit")
print("10 GPS example checks passed")
