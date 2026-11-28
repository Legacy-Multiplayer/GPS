-- GPS road routing utility. This file never creates timers, entities or UI.
-- Load a prepared routes.node once, then request waypoint routes from scripts.
---@class GPS.Position
---@field x number
---@field y number
---@field z number

---@class GPS.Point: GPS.Position
---@field id integer

---@class GPS.RoadOptions
---@field maxDistance? number
---@field minDistance? number
---@field maxHeightDifference? number
---@field ignoreHeight? boolean
---@field limit? integer
---@field predicate? fun(point: GPS.Point): boolean

---@class GPS.RouteOptions
---@field maxExpanded? integer
---@field maxSnapDistance? number
---@field maxHeightDifference? number
---@field startPredicate? fun(point: GPS.Point): boolean
---@field ignoreDestinationHeight? boolean

---@class GPS.Route
---@field points GPS.Point[]
---@field distance number
---@field start GPS.Point
---@field destination GPS.Point

---@class GPS.Info
---@field path string
---@field version integer
---@field nodeCount integer
---@field edgeCount integer
---@field checksum integer

local GPS = {}
---@class GPS.Search
---@field state 'pending'|'ready'|'failed'|'cancelled'
---@field route? GPS.Route
---@field error? string
local Search = {}
Search.__index = Search

local DEFAULT_PATH = "resources/routes.node"
local HEADER_BYTES = 24
local NODE_BYTES = 24
local EDGE_BYTES = 8
local CELL_SIZE = 64
local MAX_FILE_BYTES = 64 * 1024 * 1024

local graph
local checksumTable = {}

for byte = 0, 255 do
    local value = byte

    for _ = 1, 8 do
        value = (value >> 1) ~ ((value & 1) ~= 0 and 0xEDB88320 or 0)
    end

    checksumTable[byte] = value
end

local function crc32(data)
    local checksum = 0xFFFFFFFF

    for index = 1, #data do
        local byte = (checksum ~ data:byte(index)) & 255
        checksum = (checksum >> 8) ~ checksumTable[byte]
    end

    return (~checksum) & 0xFFFFFFFF
end

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validPosition(position)
    return type(position) == "table"
        and finite(position.x)
        and finite(position.y)
        and finite(position.z)
end

local function distance(first, second)
    return math.sqrt((first.x - second.x)^2 + (first.y - second.y)^2 + (first.z - second.z)^2)
end

local function point(node)
    return { id = node.id, x = node.x, y = node.y, z = node.z }
end

local function cellKey(x, y)
    return x .. ":" .. y
end

local function decode(data, path)
    if #data < HEADER_BYTES or #data > MAX_FILE_BYTES then
        return nil, "Invalid routes.node file size"
    end

    local magic, version, headerSize, nodeCount, edgeCount, payloadSize, checksum =
        string.unpack("<c4I2I2I4I4I4I4", data)

    if magic ~= "LGPS" or version ~= 1 or headerSize ~= HEADER_BYTES then
        return nil, "Unsupported routes.node format or version"
    end

    if nodeCount < 1 or nodeCount > 200000 or edgeCount > 2000000 then
        return nil, "routes.node exceeds graph limits"
    end

    if payloadSize ~= nodeCount * NODE_BYTES + edgeCount * EDGE_BYTES
        or #data ~= HEADER_BYTES + payloadSize
    then
        return nil, "Truncated routes.node file or invalid record counts"
    end

    if crc32(data:sub(HEADER_BYTES + 1)) ~= checksum then
        return nil, "routes.node checksum mismatch"
    end

    local result = {
        path = path,
        version = version,
        checksum = checksum,
        nodeCount = nodeCount,
        edgeCount = edgeCount,
        nodes = {},
        edges = {},
        cells = {},
        heuristicScale = 1,
    }

    local seenIds = {}
    local expectedFirstEdge = 0

    for index = 1, nodeCount do
        local offset = HEADER_BYTES + 1 + (index - 1) * NODE_BYTES
        local id, x, y, z, firstEdge, count, flags = string.unpack("<I4fffI4I2I2", data, offset)

        if seenIds[id] or not validPosition({ x = x, y = y, z = z })
            or firstEdge ~= expectedFirstEdge or firstEdge + count > edgeCount or flags ~= 0
            or math.abs(x) > 100000 or math.abs(y) > 100000 or math.abs(z) > 100000
        then
            return nil, "Invalid road-node record " .. index
        end

        seenIds[id] = true
        expectedFirstEdge = firstEdge + count

        local node = { id = id, x = x, y = y, z = z, firstEdge = firstEdge + 1, edgeCount = count }
        result.nodes[index] = node

        local key = cellKey(math.floor(x / CELL_SIZE), math.floor(y / CELL_SIZE))
        local cell = result.cells[key] or {}
        result.cells[key] = cell
        cell[#cell + 1] = index
    end

    if expectedFirstEdge ~= edgeCount then
        return nil, "Unreferenced edge records in routes.node"
    end

    local edgeOffset = HEADER_BYTES + 1 + nodeCount * NODE_BYTES

    for index = 1, edgeCount do
        local target, cost = string.unpack("<I4f", data, edgeOffset + (index - 1) * EDGE_BYTES)

        if target >= nodeCount or not finite(cost) or cost < 0 then
            return nil, "Invalid road connection " .. index
        end

        result.edges[index] = { target = target + 1, cost = cost }
    end

    -- Packed float costs may round slightly below the exact segment length.
    -- Scale the heuristic so shortest-route searches remain admissible.
    for _, node in ipairs(result.nodes) do
        for index = node.firstEdge, node.firstEdge + node.edgeCount - 1 do
            local edge = result.edges[index]
            local length = distance(node, result.nodes[edge.target])

            if length > 0 then
                result.heuristicScale = math.min(result.heuristicScale, edge.cost / length)
            end
        end
    end

    return result
end

---@param path? string
---@return boolean success, string? problem
function GPS.initialize(path)
    path = path or DEFAULT_PATH

    if type(path) ~= "string" or path == "" then
        return false, "GPS data path must be a nonempty string"
    end

    if graph and graph.path == path then
        return true
    end

    local file, problem = io.open(path, "rb")

    if not file then
        return false, problem
    end

    local data, readError = file:read(MAX_FILE_BYTES + 1)
    file:close()

    if not data then
        return false, readError or "Empty routes.node file"
    end

    local loaded, decodeError = decode(data, path)

    if not loaded then
        return false, decodeError
    end

    -- A failed replacement never discards the graph already in use.
    graph = loaded
    return true
end

---@return boolean
function GPS.isInitialized()
    return graph ~= nil
end

---@return GPS.Info?
function GPS.getInfo()
    if not graph then
        return nil
    end

    return {
        path = graph.path,
        version = graph.version,
        nodeCount = graph.nodeCount,
        edgeCount = graph.edgeCount,
        checksum = graph.checksum,
    }
end

local function nearby(position, options)
    if not graph then
        return nil, "Call GPS.initialize() first"
    end

    if not validPosition(position) or type(options) ~= "table" then
        return nil, "Invalid road lookup position or options"
    end

    local maximum = options.maxDistance or 100
    local minimum = options.minDistance or 0
    local heightLimit = options.maxHeightDifference or 8

    if not finite(maximum) or maximum < 0 or maximum > 1000
        or not finite(minimum) or minimum < 0 or minimum > maximum
        or not finite(heightLimit) or heightLimit < 0
        or (options.predicate ~= nil and type(options.predicate) ~= "function")
    then
        return nil, "Invalid road lookup limits"
    end

    local matches = {}
    local firstX = math.floor((position.x - maximum) / CELL_SIZE)
    local lastX = math.floor((position.x + maximum) / CELL_SIZE)
    local firstY = math.floor((position.y - maximum) / CELL_SIZE)
    local lastY = math.floor((position.y + maximum) / CELL_SIZE)

    for cellX = firstX, lastX do
        for cellY = firstY, lastY do
            for _, index in ipairs(graph.cells[cellKey(cellX, cellY)] or {}) do
                local node = graph.nodes[index]
                local horizontal = math.sqrt((node.x - position.x)^2 + (node.y - position.y)^2)
                local heightMatches = options.ignoreHeight or math.abs(node.z - position.z) <= heightLimit

                if horizontal >= minimum and horizontal <= maximum and heightMatches then
                    local length = options.ignoreHeight and horizontal or distance(position, node)

                    if length <= maximum and (not options.predicate or options.predicate(point(node))) then
                        matches[#matches + 1] = { index = index, distance = length }
                    end
                end
            end
        end
    end

    table.sort(matches, function(first, second)
        if first.distance == second.distance then
            return first.index < second.index
        end
        return first.distance < second.distance
    end)

    return matches
end

---@param position GPS.Position
---@param options? GPS.RoadOptions
---@return GPS.Point[]? points, string? problem
function GPS.getNearbyRoads(position, options)
    options = options or {}
    local matches, problem = nearby(position, options)

    if not matches then
        return nil, problem
    end

    local limit = options.limit or 32

    if not finite(limit) or limit < 1 or limit > 1000 or limit % 1 ~= 0 then
        return nil, "Road result limit must be 1..1000"
    end

    local points = {}

    for index = 1, math.min(limit, #matches) do
        points[index] = point(graph.nodes[matches[index].index])
    end

    return points
end

---@param position GPS.Position
---@param options? GPS.RoadOptions
---@return GPS.Point? point, number|string? distanceOrProblem
function GPS.nearestRoad(position, options)
    local matches, problem = nearby(position, options or {})

    if not matches then
        return nil, problem
    end

    if not matches[1] then
        return nil, "No road within the requested distance and height limits"
    end

    return point(graph.nodes[matches[1].index]), matches[1].distance
end

local function push(heap, item)
    local index = #heap + 1

    while index > 1 do
        local parent = index // 2
        if heap[parent].priority <= item.priority then
            break
        end
        heap[index] = heap[parent]
        index = parent
    end

    heap[index] = item
end

local function pop(heap)
    local first = heap[1]
    local last = table.remove(heap)

    if #heap > 0 then
        local index = 1

        while index * 2 <= #heap do
            local child = index * 2
            if child < #heap and heap[child + 1].priority < heap[child].priority then
                child = child + 1
            end

            if last.priority <= heap[child].priority then
                break
            end
            heap[index] = heap[child]
            index = child
        end

        heap[index] = last
    end

    return first
end

function Search:cancel()
    if self.state == "pending" then
        self.state = "cancelled"
        self.error = "Route request cancelled"
    end
end

---@param budget? integer
---@return 'pending'|'ready'|'failed'|'cancelled' state, GPS.Route? route, string? problem
function Search:step(budget)
    budget = budget or 128

    if not finite(budget) or budget < 1 or budget > 50000 or budget % 1 ~= 0 then
        return "failed", nil, "Search budget must be 1..50000"
    end

    if self.state ~= "pending" then
        return self.state, self.route, self.error
    end

    if graph ~= self.graph then
        self.state, self.error = "failed", "GPS data changed while the route was being calculated"
        return self.state, nil, self.error
    end

    for _ = 1, budget do
        if #self.open == 0 then
            self.state, self.error = "failed", "No connected road route"
            break
        end

        local current = pop(self.open)

        if self.costs[current.index] == current.cost then
            if current.index == self.destinationIndex then
                local reverse = {}
                local index = current.index

                while index do
                    reverse[#reverse + 1] = point(self.graph.nodes[index])
                    index = self.previous[index]
                end

                local points = {}
                for position = #reverse, 1, -1 do
                    points[#points + 1] = reverse[position]
                end

                self.route = {
                    points = points,
                    distance = current.cost,
                    start = point(self.graph.nodes[self.startIndex]),
                    destination = point(self.graph.nodes[self.destinationIndex]),
                }
                self.state = "ready"
                break
            end

            self.expanded = self.expanded + 1

            if self.expanded > self.maximumExpanded then
                self.state, self.error = "failed", "Route search expansion limit reached"
                break
            end

            local node = self.graph.nodes[current.index]

            for edgeIndex = node.firstEdge, node.firstEdge + node.edgeCount - 1 do
                local edge = self.graph.edges[edgeIndex]
                local cost = current.cost + edge.cost

                if self.costs[edge.target] == nil or cost < self.costs[edge.target] then
                    self.costs[edge.target] = cost
                    self.previous[edge.target] = current.index

                    local heuristic = distance(self.graph.nodes[edge.target], self.graph.nodes[self.destinationIndex])
                        * self.graph.heuristicScale
                    push(self.open, { index = edge.target, cost = cost, priority = cost + heuristic })
                end
            end
        end
    end

    return self.state, self.route, self.error
end

---@param startPosition GPS.Position
---@param destinationPosition GPS.Position
---@param options? GPS.RouteOptions
---@return GPS.Search? search, string? problem
function GPS.beginRoute(startPosition, destinationPosition, options)
    options = options or {}

    if type(options) ~= "table" then
        return nil, "Route options must be a table"
    end

    local maximumExpanded = options.maxExpanded or 50000

    if not finite(maximumExpanded) or maximumExpanded < 1 or maximumExpanded > 200000 or maximumExpanded % 1 ~= 0 then
        return nil, "maxExpanded must be 1..200000"
    end

    local starts, startError = nearby(startPosition, {
        maxDistance = options.maxSnapDistance or 100,
        maxHeightDifference = options.maxHeightDifference or 8,
        predicate = options.startPredicate,
    })

    if not starts or not starts[1] then
        return nil, startError or "No road near the starting point"
    end

    local destinations, destinationError = nearby(destinationPosition, {
        maxDistance = options.maxSnapDistance or 100,
        maxHeightDifference = options.maxHeightDifference or 8,
        ignoreHeight = options.ignoreDestinationHeight,
    })

    if not destinations or not destinations[1] then
        return nil, destinationError or "No road near the destination"
    end

    local startIndex = starts[1].index
    local destinationIndex = destinations[1].index
    local search = setmetatable({
        graph = graph,
        startIndex = startIndex,
        destinationIndex = destinationIndex,
        open = {},
        costs = { [startIndex] = 0 },
        previous = {},
        state = "pending",
        expanded = 0,
        maximumExpanded = maximumExpanded,
    }, Search)

    push(search.open, {
        index = startIndex,
        cost = 0,
        priority = distance(graph.nodes[startIndex], graph.nodes[destinationIndex]) * graph.heuristicScale,
    })

    return search
end

---@param startPosition GPS.Position
---@param destinationPosition GPS.Position
---@param options? GPS.RouteOptions
---@return GPS.Route? route, string? problem
function GPS.findRoute(startPosition, destinationPosition, options)
    local search, problem = GPS.beginRoute(startPosition, destinationPosition, options)

    if not search then
        return nil, problem
    end

    while search.state == "pending" do
        search:step(1024)
    end

    return search.route, search.error
end

return GPS
