# GPS

Turn a start position and a destination into a road route. GPS reads one
prepared `routes.node` file and returns waypoints for your scripts to use.

The utility is **`GPS.lua`**. Autopilot, taxi behavior, map markers and server
commands are separate examples; requiring GPS does not activate them.

When upgrading, change lowercase imports to `require("GPS")`. Filename case
must match on Linux.

## Features

- One packed road-data file, with CRC32 and format validation.
- Directed road connections, elevations and nearest-road lookup.
- Shortest-route searches with waypoint and distance results.
- Incremental search budgets, cancellation and independent requests.
- Repeated initialization reuses the loaded graph.
- Optional player-autopilot and NPC-taxi examples.

## Lua Integration and LMP

```text
lmp install Legacy-Multiplayer/GPS:<version>
```

LMP places `GPS.lua` in `includes/` and the road data in `resources/`.
Use `--examples` to also install the autopilot and taxi examples. The include
contains parameter and return annotations for Lua Integration; no separate
definition file is needed. Functions and runtime behavior are unchanged.

## Installation

```bash
git clone https://github.com/Legacy-Multiplayer/GPS.git
```

Copy `includes/GPS.lua` to your server's `includes` directory and
`resources/routes.node` to its `resources` directory:

```text
server/
    includes/
        GPS.lua
    resources/
        routes.node
    main/
        main.lua
```

The utility requires Lua 5.3+ and standard file access. It does not call Legacy
entity, physics, timer or interface functions. The required road file is
included and ready to load.

## Initialize

```lua
local GPS = require("GPS")

addEventHandler("onMainScriptInit", function()
    local success, problem = GPS.initialize()
    assert(success, problem)
end)
```

The default file is `resources/routes.node`, relative to the server's working
directory. Pass another path to `GPS.initialize(path)` if needed. The function
can run from the appropriate initialization event for your script; it is not
tied to the example main script.

Repeated initialization of the same path in the same Lua module instance
reuses its graph. Reload the script to read changed bytes at that path.
Initialization loads the prepared file; it does not rebuild it or require GTA
to be installed on the server.

## Find a route

```lua
local route, problem = GPS.findRoute(
    { x = 2490, y = -1668, z = 13.4 },
    { x = 2230, y = -1651, z = 14 }
)

if route then
    print(string.format("Road distance: %.0f metres", route.distance))

    for index, waypoint in ipairs(route.points) do
        print(index, waypoint.x, waypoint.y, waypoint.z)
    end
else
    print(problem)
end
```

`findRoute` runs synchronously. For live server workloads, use the incremental
API and advance it from your own update loop:

```lua
local search, problem = GPS.beginRoute(startPosition, destinationPosition)
assert(search, problem)

-- Repeat on subsequent ticks until the request finishes.
local state, route, errorMessage = search:step(128)

if state == "ready" then
    print(route.distance)
elseif state == "failed" then
    print(errorMessage)
end

-- When the request is no longer needed:
-- search:cancel()
```

## API

| Function | Result |
| --- | --- |
| `GPS.initialize([path])` | `true`, or `false, error`. Loads and validates a graph. |
| `GPS.isInitialized()` | Whether a graph is loaded. |
| `GPS.getInfo()` | Path, format version, checksum, node count and edge count; nil before initialization. |
| `GPS.nearestRoad(position, [options])` | Road point and distance, or `nil, error`. |
| `GPS.getNearbyRoads(position, [options])` | Road points sorted by distance, or `nil, error`. |
| `GPS.beginRoute(start, destination, [options])` | Incremental search, or `nil, error`. |
| `GPS.findRoute(start, destination, [options])` | Completed route, or `nil, error`. |
| `search:step([budget])` | `state, route, error`; default budget 128 heap removals. |
| `search:cancel()` | Cancels pending work. |

Search states are `pending`, `ready`, `failed` and `cancelled`. A failed data
replacement keeps the existing graph. Successfully loading another graph
invalidates searches which were using the previous one.

Positions contain finite `x`, `y`, `z` values. Road points also contain `id`.
A route contains `points`, `distance`, `start` and `destination`. Its distance
follows road connections; it excludes off-road travel between the supplied
positions and their snapped road endpoints. Returned points are copies.

### Options

Road lookups support:

| Option | Default | Meaning |
| --- | --- | --- |
| `maxDistance` | `100` | Maximum lookup distance, up to 1000 metres. |
| `minDistance` | `0` | Exclude nearer roads. |
| `maxHeightDifference` | `8` | Maximum vertical difference in metres. |
| `ignoreHeight` | `false` | Use horizontal distance without height filtering. |
| `predicate` | Unset | Optional function receiving a copied road point; return true to allow it. |
| `limit` | `32` | Maximum nearby-list results, up to 1000. |

Route options are `maxSnapDistance` (default 100), `maxHeightDifference`
(default 8), `ignoreDestinationHeight`, `startPredicate` and `maxExpanded`
(default 50,000, maximum 200,000).

The utility finds road routes. It does not automatically discover custom-map
roads, avoid live vehicles, draw a GPS overlay or simulate traffic. Those
behaviors belong to scripts consuming the route.

## Examples

To run the standalone Grove Street demonstration:

1. Install `includes/GPS.lua` and `routes.node` as above.
2. Copy `examples/main.lua` to `main/main.lua`.
3. Copy the remaining `examples/*.lua` files to `main/examples/`.
4. Load the essential Constants, Messaging, Player, Vehicle, World and NPC
   addons. Place a compatible `world.collision` in `resources` for the example
   collision queries. It is not needed by the GPS utility itself.

These examples are for a test server; their commands are available to everyone.

### Player autopilot

Use `/infernus` or `/nrg`, then `/autopilot`, and mark a destination on the map.
You remain the driver. `/autostop` restores manual driving permissions.

![Player autopilot example on an NRG-500](docs/images/autopilot.png)

The example targets **80 km/h on clear straights**, with acceleration, braking
for upcoming corners and destination stopping. It controls velocity and angular
velocity, not native pad steering or driver-arm animation. It creates no NPC
driver and does not teleport or freeze the player.

### Called taxi

Use `/taxi` on foot near a road. A model **420** taxi approaches from a clear
location at least **140 metres away**, preferring one hidden by scenery.
The driver randomly uses skin **258, 259, 261 or 262**.

![NPC taxi arriving for pickup](docs/images/taxi.png)

Enter naturally as a passenger when it arrives, then mark your destination.
There is no forced-boarding command. Map clicks received after booking can
also queue the destination before boarding. A new booking clears an old trip
marker. The driver takes you along the road route using `driveNPC`.

Leave at the destination and the taxi drives away. `/taxicancel` dismisses it.
`/gpsstatus` reports controller status. Cleanup covers cancellation, death,
disconnect and changes of world or owned entities.

### Road support and obstacles

The examples query ground along short routed-road segments, rather than
projecting a single flat scan past a corner or hill. `world_query.lua` includes
GTA's shared area-13 static geometry alongside the current area, without
querying unrelated interiors. This keeps the example compatible with older
server collision filters; no server executable change is required.

Obstructions stop the vehicle with one "Path is blocked" notification. When
clear, it announces "Path cleared" and continues. Autopilot returns manual
control after eight seconds of blockage; a taxi keeps its car/passenger and
waits for clearance, another destination or cancellation. Pickup timeouts
still apply before boarding.

The controllers are examples, not full traffic AI. They do not implement
traffic-light obedience, overtaking, reverse maneuvers or arbitrary off-road
driving. In-game handling and client presentation need gameplay validation.

## Checks

Using Lua 5.3+ and Python 3.10+ from the repository root:

```bash
python tests/check_gps.py --lua lua
lua tests/check-gps-examples.lua
lua tests/check-world-query.lua
```

GPS checks use binary fixtures built with Python's independent CRC32. Example
checks simulate route following, natural passenger entry, obstacle waits,
notifications, cancellation and connection-ID reuse. GitHub Actions runs the
checks on Lua 5.3 and 5.4. Passing fixtures is separate from client gameplay.

The manual release workflow prepares a **draft** ZIP release with checksums.
It does not publish automatically on a source push.

After pushing the repository, open **Actions â†’ Draft release â†’ Run workflow**,
enter a version such as `v1.0.0`, and run it from `main`. Both Lua versions must
pass before the workflow creates the draft. Review its notes and attachments
under **Releases** before publishing. This Lua utility needs no DLL or SO.

## License

[MIT](LICENSE).
