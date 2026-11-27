-- Run via tools/check_gps.py so malformed binary fixtures are generated with
-- an independent Python CRC implementation. No Legacy runtime is needed.
package.path = "./includes/?.lua;./?.lua;" .. package.path

local function forbidden()
    error("The GPS utility must not call entity, UI or timer functions")
end

createTimer = forbidden
createNPC = forbidden
spawnVehicle = forbidden
createPlayerMapIcon = forbidden

local GPS = require("GPS")
local fixtures = assert(arg[1], "Pass the generated fixture directory")
local count = 0

local function check(name, callback)
    callback()
    count = count + 1
    print("PASS " .. name)
end

local function initialize(name)
    local success, problem = GPS.initialize(fixtures .. "/" .. name .. ".node")
    assert(success, problem)
end

check("initialization, missing data and default path", function()
    assert(not GPS.isInitialized())
    assert(not GPS.initialize(fixtures .. "/missing.node"))
    assert(not GPS.getInfo())
    assert(GPS.initialize())
    local info = GPS.getInfo()
    assert(info.nodeCount == 21575 and info.edgeCount == 35925)
end)

check("repeated initialization reuses the loaded graph", function()
    local originalOpen = io.open
    io.open = forbidden
    local success = GPS.initialize()
    io.open = originalOpen
    assert(success)
end)

check("stock road pack has a connected Grove Street route", function()
    local route, problem = GPS.findRoute({ x = 2490, y = -1668, z = 13.4 }, { x = 2230, y = -1651, z = 14 })
    assert(route, problem)
    assert(#route.points > 10 and route.distance > 250 and route.distance < 400)
end)

check("nearest roads, spatial limits and defensive copies", function()
    initialize("valid")
    local road = assert(GPS.nearestRoad({ x = 0, y = 0, z = 0 }, { maxDistance = 1 }))
    assert(road.id == 1)
    road.x = 500
    assert(GPS.nearestRoad({ x = 0, y = 0, z = 0 }, { maxDistance = 1 }).x == 0)
    assert(not GPS.nearestRoad({ x = 900, y = 900, z = 0 }, { maxDistance = 1 }))
    local roads = assert(GPS.getNearbyRoads({ x = 0, y = 0, z = 0 }, { minDistance = 9, maxDistance = 15 }))
    assert(#roads == 2)
    assert(not GPS.nearestRoad({ x = 0, y = 0, z = 0 }, { maxDistance = -1 }))
end)

check("shortest route, directed edges and disconnected roads", function()
    local route = assert(GPS.findRoute({ x = 0, y = 0, z = 0 }, { x = 10, y = 10, z = 0 }))
    assert(#route.points == 3 and route.points[2].id == 3 and math.abs(route.distance - 20) < 0.001)
    assert(not GPS.findRoute({ x = 10, y = 10, z = 0 }, { x = 0, y = 0, z = 0 }))
    assert(not GPS.findRoute({ x = -50, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }))
end)

check("incremental budgets, same-node requests and cancellation", function()
    local search = assert(GPS.beginRoute({ x = 0, y = 0, z = 0 }, { x = 10, y = 10, z = 0 }))
    assert(search:step(1) == "pending" and search.expanded == 1)
    search:cancel()
    assert(search:step(1) == "cancelled")
    local route = assert(GPS.findRoute({ x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }))
    assert(#route.points == 1 and route.distance == 0)
    assert(not GPS.findRoute({ x = 0, y = 0, z = 0 }, { x = 10, y = 10, z = 0 }, { maxExpanded = 1 }))
end)

check("bad files are rejected without losing the current graph", function()
    for _, name in ipairs({ "truncated", "checksum", "version", "edge", "duplicate", "nan", "range" }) do
        local success, problem = GPS.initialize(fixtures .. "/" .. name .. ".node")
        assert(not success and problem, name)
        assert(GPS.getInfo().nodeCount == 5)
    end
end)

check("separate requests retain independent search state", function()
    local first = assert(GPS.beginRoute({ x = 0, y = 0, z = 0 }, { x = 10, y = 10, z = 0 }))
    local second = assert(GPS.beginRoute({ x = 0, y = 0, z = 0 }, { x = 100, y = 0, z = 0 }))
    while first.state == "pending" or second.state == "pending" do
        first:step(1)
        second:step(1)
    end
    assert(first.route.distance == 20 and second.route.distance == 100)
end)

check("replacing data invalidates old searches safely", function()
    local search = assert(GPS.beginRoute({ x = 0, y = 0, z = 0 }, { x = 10, y = 10, z = 0 }))
    initialize("other")
    assert(search:step(1) == "failed")
end)

print(count .. " GPS utility checks passed")
