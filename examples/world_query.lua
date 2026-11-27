-- GTA's CEntity::IsInArea includes area 13 geometry in every area. Older
-- Legacy query implementations only match the exact interior. Merge the
-- shared static geometry here without including unrelated interiors/entities.
local WorldQuery = {}
local SHARED_GTA_AREA = 13

local function cast(nativeFunction, dimension, interior, startX, startY, startZ, endX, endY, endZ, radius, options)
    local hit, problem

    if radius then
        hit, problem = nativeFunction(dimension, interior, startX, startY, startZ, endX, endY, endZ, radius, options)
    else
        hit, problem = nativeFunction(dimension, interior, startX, startY, startZ, endX, endY, endZ, options)
    end

    if problem or interior == -1 or interior == SHARED_GTA_AREA or (options.mask & COLLISION_WORLD) == 0 then
        return hit, problem
    end

    local sharedOptions = { mask = COLLISION_WORLD }
    local sharedHit, sharedProblem

    if radius then
        sharedHit, sharedProblem = nativeFunction(dimension, SHARED_GTA_AREA,
            startX, startY, startZ, endX, endY, endZ, radius, sharedOptions)
    else
        sharedHit, sharedProblem = nativeFunction(dimension, SHARED_GTA_AREA,
            startX, startY, startZ, endX, endY, endZ, sharedOptions)
    end

    if sharedProblem then
        return nil, sharedProblem
    end

    if sharedHit and (not hit or sharedHit.fraction < hit.fraction) then
        return sharedHit
    end

    return hit
end

function WorldQuery.sphereCast(dimension, interior, startX, startY, startZ, endX, endY, endZ, radius, options)
    return cast(sphereCastWorld, dimension, interior, startX, startY, startZ, endX, endY, endZ, radius, options)
end

function WorldQuery.raycast(dimension, interior, startX, startY, startZ, endX, endY, endZ, options)
    return cast(raycastWorld, dimension, interior, startX, startY, startZ, endX, endY, endZ, nil, options)
end

return WorldQuery
