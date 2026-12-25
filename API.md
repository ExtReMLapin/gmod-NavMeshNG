# NavMeshNG: API for other addons

Everything is in the global table `NavMeshNG`. All the calls below read tables that are already in memory: no trace, no file, cheap enough for a `Think` hook.

| Module | What it does | Where |
|---|---|---|
| Hooks | say when the mesh, the in/out map or the rooms are ready | server (one on the client) |
| `NavMeshNG.Zones` | is this place indoors or outdoors | server and client |
| `NavMeshNG.Rooms` | the buildings, their rooms, doors and windows, and "where am I" | server |

The navmesh itself is the engine's: use `navmesh.*` and `CNavArea` as usual.

## Hooks

| Hook | Arguments | When |
|---|---|---|
| `NavMeshNG_GenerationStarted` | `{map, cell, replace}` | a generation starts |
| `NavMeshNG_GenerationFinished` | `result, why` | it ends; `result` is nil and `why` says why when it failed or was cancelled |
| `NavMeshNG_MeshRestored` | `{map, areas}` | a backup has been rebuilt in memory |
| `NavMeshNG_MeshReady` | `{map, areas, source, ours}` | the areas can be read; `source` is `loaded`, `generated`, `shipped`, `cache` or `restored` |
| `NavMeshNG_ZonesStarted` | `{map, areas}` | the in/out map is being computed |
| `NavMeshNG_ZonesFinished` | `ok, why` | the computation ends |
| `NavMeshNG_ZonesReady` | `{map, boxes, source}` | the in/out map can be asked; `source` is `computed` or `loaded`. On a client: `{map, boxes}`, when the map has arrived |
| `NavMeshNG_RoomsStarted` | `{map}` | the rooms are being computed |
| `NavMeshNG_RoomsFinished` | `ok, why` | the computation ends |
| `NavMeshNG_RoomsReady` | `{map, key, rooms, openings, buildings, source}` | the rooms can be asked; the same result has the same `key` |
| `NavMeshNG_RoomsDropped` | | the rooms are no longer valid: a new mesh is being made |

All of them run on the server; `NavMeshNG_ZonesReady` also runs on the client.

An addon that loads late asks instead: `NavMeshNG.ReadyInfo()` (what the last `NavMeshNG_MeshReady` carried, nil while the mesh is being renewed) and `NavMeshNG.Rooms.Ready()`. After a map load, the repair and narrow-area passes may still change links some seconds after `MeshReady`; the areas do not move.

```lua
hook.Add("NavMeshNG_RoomsReady", "my_addon", function(info)
	print(info.map, info.buildings .. " buildings", info.rooms .. " rooms")
end)
```

## Indoors or outdoors

| Call | Answer |
|---|---|
| `NavMeshNG.Zones.IsIndoor(pos)` | true under a roof that is not the sky |
| `NavMeshNG.Zones.Lookup(pos)` | `state, ceiling`: state 0 = not known, 1 = outdoors, 2 = indoors; ceiling 0 = open sky, 1 to 7 = from a low roof to a high one |

A place without navmesh is not known, and `IsIndoor` answers false there. The air above each floor is in the map, so a jump does not change the answer. The map is made of cells of 128 u: within a few steps of a wall the answer can be the one of the other side.

```lua
if NavMeshNG.Zones.IsIndoor(ply:GetPos()) then ... end
```

## Buildings, rooms and openings

On the server only. `pos` is a place a player can be: use `ply:GetPos()`.

### Where am I

```lua
local here = NavMeshNG.Rooms.Where(ply:GetPos())

if here.building then
	print("building " .. here.building.id .. ", level " .. here.level .. ", room " .. here.room.id)
elseif here.room then
	print("in the tunnel between two buildings, room " .. here.room.id)
else
	print(here.indoor and "under a roof, in no known room" or "outdoors")
end
```

### List a building

```lua
local R = NavMeshNG.Rooms

for _, building in ipairs(R.Buildings()) do
	print("building " .. building.id, #building.rooms .. " rooms", #building.levels .. " levels")

	for _, room in ipairs(R.RoomsOf(building)) do
		print("  room " .. room.id, "level " .. room.level, #R.OpeningsOf(room, "window") .. " windows", #R.OpeningsOf(room, "door") .. " doors")
	end

	for _, id in ipairs(building.exits) do
		local exit = R.Opening(id)
		print("  way out", exit.kind, exit.center, R.Entity(exit)) -- the door entity, or nil
	end
end
```

### Calls

| Call | Answer |
|---|---|
| `Ready()` | true when the rooms are known |
| `Info()` | `{map, key, rooms, openings, buildings, source}`, or nil |
| `Count()` | how many rooms, openings, buildings |
| `Where(pos)` | `{indoor, room, building, level}`: the records of this place; `room`, `building`, `level` are nil when there is none |
| `At(pos)` | only the number of the room, 0 = none: the fastest |
| `Buildings()` | the list of the buildings |
| `RoomsOf(building)` | the list of its rooms |
| `OpeningsOf(building or room, kind, ...)` | the list of its openings, all or only the kinds named: `OpeningsOf(room, "window", "door")` |
| `Room(id)`, `Opening(id)`, `Building(id)` | one record from its number, or nil |
| `Entity(opening)` | the door or the pane of an opening as it is now in the level, or nil |

Before the rooms are ready, the lists are empty, `At` answers 0 and `Where` only knows `indoor`. The records are to read, never to change. The numbers hold while the map and the result are the same (same `key`).

### Building

| Field | |
|---|---|
| `id` | its number, from 1 |
| `mins`, `maxs` | its box |
| `rooms`, `openings` | lists of numbers |
| `exits` | numbers of the openings that lead out of it, windows included |
| `levels` | `{{z, rooms}, ...}`; `levels[1]` is level 0, the lowest (a cellar when there is one) |
| `links` | `{{room, building}, ...}`: the tunnel and the building it leads to |

### Room

| Field | |
|---|---|
| `id`, `building`, `level` | its number, the number of its building (0 for a tunnel between two), its level |
| `center` | a real point of its floor, near the middle |
| `mins`, `maxs`, `rects` | its box, and its exact shape as flat boxes `{x1, y1, x2, y2, zmin, zmax}` |
| `area`, `length`, `width` | its size |
| `floor`, `ceiling` | height of the floor in the level, free height above it |
| `openings` | numbers of its openings |
| `sees` | numbers of the rooms in view through an opening one cannot walk through |
| `link` | true for a tunnel between two buildings |

### Opening

| Field | |
|---|---|
| `id`, `kind` | `door`, `passage` (no door), `window`, `ledge` (a drop, a gallery), `stairs`, `ladder` |
| `rooms` | the rooms of its two sides, 0 = outdoors |
| `a`, `b`, `center`, `width` | its two ends on the floor, its middle half way up, its width |
| `bottom`, `top`, `sills` | its height in the level, and the height of the bottom above the floor of each side |
| `walk`, `see`, `shoot` | what goes through it |
| `glass` | nil, `breakable` or `solid` |
| `entity` | the `MapCreationID` of the door or the pane; `Entity(opening)` gives the entity |

Doors count as closed when the rooms are cut, whatever they are doing in the game. What the detection gets wrong is in the [README](README.md#rooms-openings-and-buildings).
