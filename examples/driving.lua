-- Shared driving helpers for the examples. None of this is part of GPS.lua.
local Driving = {}
local WorldQuery = require("examples.world_query")

local CRUISE_SPEED = 80 / 3.6
local ACCELERATION = 4
local BRAKING = 7

Driving.VELOCITY_SCALE = 50
Driving.STATIC_MASK = COLLISION_WORLD | COLLISION_OBJECT

function Driving.clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

function Driving.elapsed(now, previous)
    return (now - previous) & 0xFFFFFFFF
end

function Driving.distance(first, second)
    return math.sqrt((first.x - second.x)^2 + (first.y - second.y)^2)
end

function Driving.playerPosition(playerId)
    local x, y, z = getPlayerCoordinates(playerId)
    return { x = x, y = y, z = z }
end

function Driving.vehiclePosition(vehicleId)
    local x, y, z = getVehicleCoordinates(vehicleId)
    return { x = x, y = y, z = z }
end

function Driving.groundPosition(position, dimension, interior, clearance)
    local hit, problem = WorldQuery.sphereCast(
        dimension, interior,
        position.x, position.y, position.z + 1.2,
        position.x, position.y, position.z - 3,
        0.05,
        { mask = Driving.STATIC_MASK }
    )

    if not problem and not hit then
        hit, problem = WorldQuery.sphereCast(
            dimension, interior,
            position.x, position.y, position.z + 4,
            position.x, position.y, position.z - 6,
            0.05,
            { mask = Driving.STATIC_MASK }
        )
    end

    if problem or not hit or hit.normalZ < 0.65 then
        return nil
    end

    return { x = position.x, y = position.y, z = hit.z + (clearance or 0.8) }
end

function Driving.clearConnection(startPosition, endPosition, dimension, interior)
    if math.abs(startPosition.z - endPosition.z) > 4 then
        return false
    end

    local hit, problem = WorldQuery.sphereCast(
        dimension, interior,
        startPosition.x, startPosition.y, startPosition.z + 0.3,
        endPosition.x, endPosition.y, endPosition.z + 0.8,
        0.65,
        { mask = Driving.STATIC_MASK }
    )

    return not hit and not problem
end

function Driving.newJourney(route, position, now)
    return {
        route = route,
        waypointIndex = 1,
        speed = 0,
        entryPosition = { x = position.x, y = position.y, z = position.z },
        progressPosition = position,
        progressAt = now,
    }
end

-- Return a steering/speed decision. The player example applies native vehicle
-- velocities; the taxi example integrates the decision and calls driveNPC.
function Driving.update(journey, position, heading, vehicleId, modelId, dimension, interior, now, deltaSeconds)
    local points = journey.route.points

    while journey.waypointIndex < #points do
        local target = points[journey.waypointIndex]
        local previous = points[journey.waypointIndex - 1] or journey.entryPosition
        local segmentX, segmentY = target.x - previous.x, target.y - previous.y
        local length = math.sqrt(segmentX^2 + segmentY^2)
        local passed = false

        if length > 0.01 then
            local beyond = (position.x - target.x) * segmentX + (position.y - target.y) * segmentY
            local crossTrack = math.abs((position.x - previous.x) * segmentY - (position.y - previous.y) * segmentX) / length
            passed = beyond >= 0 and crossTrack < 7
        end

        if Driving.distance(position, target) >= 4 and not passed then
            break
        end

        journey.waypointIndex = journey.waypointIndex + 1
    end

    local waypoint = points[journey.waypointIndex]
    local remaining = Driving.distance(position, waypoint)
    local finalWaypoint = journey.waypointIndex == #points

    if finalWaypoint and remaining < 3.5 then
        return { arrived = true, speed = 0, yawRate = 0 }
    end

    local desiredHeading = math.deg(math.atan(-(waypoint.x - position.x), waypoint.y - position.y)) % 360
    local headingError = (desiredHeading - heading + 180) % 360 - 180
    local desiredSpeed = math.max(3.5, CRUISE_SPEED * (1 - math.min(math.abs(headingError), 100) / 115))

    if finalWaypoint then
        desiredSpeed = math.min(desiredSpeed, math.sqrt(2 * BRAKING * math.max(remaining - 3.5, 0)))
    end

    -- Look through intermediate nodes when braking. A corner two nodes ahead
    -- can already be inside the stopping distance at the higher cruise speed.
    local distanceToTurn = remaining

    for index = journey.waypointIndex, #points - 1 do
        local previous = points[index - 1] or position
        local current, following = points[index], points[index + 1]
        local incoming = math.deg(math.atan(-(current.x - previous.x), current.y - previous.y))
        local outgoing = math.deg(math.atan(-(following.x - current.x), following.y - current.y))
        local corner = math.abs((outgoing - incoming + 180) % 360 - 180)

        if corner > 20 then
            local cornerSpeed = math.max(4.5, 11 - corner / 15)
            local approachSpeed = math.sqrt(cornerSpeed^2 + 2 * BRAKING * math.max(distanceToTurn - 4, 0))
            desiredSpeed = math.min(desiredSpeed, approachSpeed)
        end

        distanceToTurn = distanceToTurn + Driving.distance(current, following)

        if distanceToTurn > 100 then
            break
        end
    end

    local radians = math.rad(heading)
    local forwardX, forwardY = -math.sin(radians), math.cos(radians)
    -- Keep checking the original stopping corridor while stationary. Shrinking
    -- it with speed would repeatedly lose and rediscover the same obstacle.
    local scanDistance = math.max(4, journey.speed^2 / (2 * BRAKING) + journey.speed * 0.25 + 2,
        journey.blockedScanDistance or 0)
    local scanPosition = position
    local distanceLeft = scanDistance
    local hit, problem
    local options = {
        mask = Driving.STATIC_MASK | COLLISION_VEHICLE | COLLISION_PLAYER,
        ignoreType = PHYSICS_ENTITY_VEHICLE,
        ignoreId = vehicleId,
    }

    -- Follow the routed road in short, ground-projected segments. Looking
    -- straight past a corner, or across a hill's crest, is not a road test.
    for index = journey.waypointIndex, #points do
        local roadPoint = points[index]
        local segmentStart = scanPosition
        local length = Driving.distance(segmentStart, roadPoint)
        local amount = math.min(length, distanceLeft)
        local sampleCount = math.max(1, math.ceil(amount / 3))

        if length > 0.01 then
            for sample = 1, sampleCount do
                local fraction = (amount / length) * (sample / sampleCount)
                local ground = Driving.groundPosition({
                    x = segmentStart.x + (roadPoint.x - segmentStart.x) * fraction,
                    y = segmentStart.y + (roadPoint.y - segmentStart.y) * fraction,
                    z = segmentStart.z + (roadPoint.z + 0.8 - segmentStart.z) * fraction,
                }, dimension, interior)

                if not ground then
                    return nil, "No supporting road ahead"
                end

                local riseLimit = 0.45 + Driving.distance(scanPosition, ground) * 0.7
                if math.abs(ground.z - scanPosition.z) > riseLimit then
                    return nil, "The road ahead changes height too abruptly"
                end

                hit, problem = WorldQuery.sphereCast(
                    dimension, interior,
                    scanPosition.x, scanPosition.y, scanPosition.z + 0.3,
                    ground.x, ground.y, ground.z + 0.3,
                    modelId == 522 and 0.4 or 0.8, options
                )
                scanPosition = ground

                if hit or problem then
                    break
                end
            end
        end

        distanceLeft = distanceLeft - amount
        if hit or problem or distanceLeft <= 0.01 then
            break
        end
    end

    if problem then
        return nil, "Road collision query failed"
    end

    if hit then
        local justBlocked = journey.blockedAt == nil
        journey.speed = 0
        journey.blockedAt = journey.blockedAt or now
        journey.blockedScanDistance = scanDistance

        return {
            blocked = true,
            justBlocked = justBlocked,
            timedOut = Driving.elapsed(now, journey.blockedAt) > 8000,
            speed = 0,
            yawRate = 0,
            braking = true,
        }
    end

    local justCleared = journey.blockedAt ~= nil

    if justCleared then
        -- Waiting for an obstacle is not a failure to make progress.
        journey.progressPosition = position
        journey.progressAt = now
        journey.blockedTimeoutNotified = nil
    end

    journey.blockedAt = nil
    journey.blockedScanDistance = nil

    if Driving.distance(position, journey.progressPosition) > 1 then
        journey.progressPosition = position
        journey.progressAt = now
    end

    if Driving.elapsed(now, journey.progressAt) > 8000 then
        return nil, "The vehicle could not make progress"
    end

    local previousSpeed = journey.speed
    journey.speed = journey.speed + Driving.clamp(desiredSpeed - journey.speed,
        -BRAKING * deltaSeconds, ACCELERATION * deltaSeconds)

    return {
        justCleared = justCleared,
        speed = journey.speed,
        yawRate = Driving.clamp(headingError * 2, -80, 80),
        headingError = headingError,
        forwardX = forwardX,
        forwardY = forwardY,
        braking = journey.speed < previousSpeed,
    }
end

return Driving
