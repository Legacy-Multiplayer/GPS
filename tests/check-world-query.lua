package.path = "./includes/?.lua;./?.lua;" .. package.path

COLLISION_WORLD = 1
local calls, currentHit, sharedHit, currentError, sharedError

local function query(_, interior, ...)
    local arguments = { ... }
    calls[#calls + 1] = { interior = interior, options = arguments[#arguments] }
    if interior == 13 then
        return sharedHit, sharedError
    end
    return currentHit, currentError
end

raycastWorld = query
sphereCastWorld = query
local WorldQuery = require("examples.world_query")

local function reset()
    calls = {}
    currentHit, sharedHit = { fraction = 0.8 }, { fraction = 0.2 }
    currentError, sharedError = nil, nil
end

local function ray(interior, mask)
    return WorldQuery.raycast(0, interior, 0, 0, 10, 0, 0, 0, { mask = mask })
end

reset()
assert(ray(0, 3) == sharedHit)
assert(#calls == 2 and calls[2].interior == 13 and calls[2].options.mask == COLLISION_WORLD)
reset()
currentHit.fraction = 0.1
assert(ray(4, 3) == currentHit)
assert(calls[1].interior == 4 and calls[2].interior == 13)
reset()
assert(ray(0, 2) == currentHit and #calls == 1)
reset()
assert(ray(-1, 3) == currentHit and #calls == 1)
reset()
assert(ray(13, 3) == sharedHit and #calls == 1)
reset()
currentError = "query failed"
local _, problem = ray(0, 3)
assert(problem == currentError and #calls == 1)
reset()
sharedError = "shared query failed"
local hit
hit, problem = ray(0, 3)
assert(hit == nil and problem == sharedError)
reset()
assert(WorldQuery.sphereCast(0, 0, 0, 0, 10, 0, 0, 0, 1, { mask = 3 }) == sharedHit)
assert(#calls == 2)
print("World query checks: 8 passed")
