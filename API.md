# NavMeshNG: API for other addons

Everything is in the global table `NavMeshNG`. The calls below read tables that are already in memory: no trace, no file, cheap enough for a `Think` hook, but for the few in [Rooms and the navmesh](#rooms-and-the-navmesh) and `Rebuild`.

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
| `NavMeshNG_MeshReady` | `{map, areas, source, ours, trial}` | the areas can be read; `source` is `loaded`, `generated`, `cache` or `restored`. `trial` is true for a mesh made only to be drawn by the tool "Compare navmeshes": the one of the map comes back a few seconds later, with a `MeshReady` of its own |
| `NavMeshNG_AreasChanged` | `areas` | links or marks of these areas (a list of `CNavArea`) changed while the map runs: something broke, a door or a hatch was locked, unlocked or opened, water moved, a danger or a ladder was switched on or off. See [A path that is no longer right](#a-path-that-is-no-longer-right) |
| `NavMeshNG_ZonesStarted` | `{map, areas}` | the in/out map is being computed |
| `NavMeshNG_ZonesFinished` | `ok, why` | the computation ends |
| `NavMeshNG_ZonesReady` | `{map, boxes, source}` | the in/out map can be asked; `source` is `computed` or `loaded`. On a client: `{map, boxes}`, when the map has arrived |
| `NavMeshNG_RoomsStarted` | `{map}` | the rooms are being computed |
| `NavMeshNG_RoomsFinished` | `ok, why` | the computation ends |
| `NavMeshNG_RoomsReady` | `{map, key, rooms, openings, buildings, source}` | the rooms can be asked; the same result has the same `key` |
| `NavMeshNG_RoomsDropped` | | the rooms are no longer valid: a new mesh is being made |
| `NavMeshNG_OpeningChanged` | `opening` | its pane broke or its door was removed, or a map cleanup gave it back; see [What changes during the game](#what-changes-during-the-game) |

All of them run on the server; `NavMeshNG_ZonesReady` also runs on the client.

With "Generate automatically on new maps" off, nothing is computed when a map starts: `NavMeshNG_ZonesReady` and `NavMeshNG_RoomsReady` come then only if a file was kept from before, or when an admin asks. Have a way without them.

An addon that loads late asks instead: `NavMeshNG.ReadyInfo()` (what the last `NavMeshNG_MeshReady` carried, nil while the mesh is being renewed) and `NavMeshNG.Rooms.Ready()`. When `source` is `loaded` or `cache`, the repair and narrow-area passes may still change links some seconds after `MeshReady`; the areas do not move.

```lua
hook.Add("NavMeshNG_RoomsReady", "my_addon", function(info)
	print(info.map, info.buildings .. " buildings", info.rooms .. " rooms")
end)
```

### A path that is no longer right

A path is worked out once, from the mesh of that moment: a bot already on its way does not know that a passage closed. `NavMeshNG_AreasChanged` gives the areas and nothing else. What to do: is one of them on my path? Then compute it again, and the new path takes the mesh as it is now.

```lua
hook.Add("NavMeshNG_AreasChanged", "my_bots", function(areas)
	local changed = {}
	for _, area in ipairs(areas) do changed[area:GetID()] = true end

	for _, bot in ipairs(my_bots) do
		for _, segment in ipairs(bot.path:GetAllSegments() or {}) do
			if IsValid(segment.area) and changed[segment.area:GetID()] then bot.repath = true break end
		end
	end
end)
```

It comes in the moment after the change, once for all the areas. `area:IsBlocked()` says if an area is closed now: something one can break stands there, a door nobody can open by hand is shut, a trapdoor is open. What another addon changes itself (`MarkAsBlocked`, `Disconnect`...) is not in it.

### For the authors of bots

What the mesh says, the default path of the game does not always read. `path:Compute(bot, goal)` without a function ignores the flags: it goes through a toxic pool when that is the shortest way. With a function:

```lua
path:Compute(bot, goal, function(area, from, ladder, elevator, length)
	if not IsValid(from) then return 0 end

	local dist = IsValid(ladder) and ladder:GetLength() or length > 0 and length or area:GetCenter():Distance(from:GetCenter())

	if area:IsDamaging() then dist = dist * 20 -- it hurts there now
	elseif area:HasAttributes(NAV_MESH_AVOID) then dist = dist * 5 end -- deep water, the way of a train, or the choice of a mapper

	if area:HasAttributes(NAV_MESH_CROUCH) then dist = dist * 2 end

	if not IsValid(ladder) then
		local up = from:ComputeAdjacentConnectionHeightChange(area)

		if up > bot.loco:GetJumpHeight() or up < -bot.loco:GetDeathDropHeight() then return -1 end
		if up > bot.loco:GetStepHeight() then dist = dist * 3 end -- the bot has to jump
	end

	return from:GetCostSoFar() + dist
end)
```

- A link that goes up more than a step needs a jump, and a NextBot does not jump by itself: call `loco:Jump()` or `loco:JumpAcrossGap()`. The links go up 54 u at most.
- A crouch area needs a body that crouches: the game does not make the hull of a NextBot smaller.
- `area:IsUnderwater()` answers false for every area of a new mesh, until the next start of the map: only the reading of a `.nav` sets it. Ask `util.PointContents(area:GetCenter() + Vector(0, 0, 2))`.
- `area:GetLightIntensity()` is 1 everywhere: the light is not computed.
- Go through `navmesh.GetAllNavAreas()`, not from 1 to `GetNavAreaCount()`: the numbers of the areas may have holes. They change when the mesh is made again: keep a position, not a number.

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
| `Views(room)` | what the room sees through the openings one cannot walk through: `{{room, opening}, ...}`, one entry per opening. Same rule as `room.sees`: another room, never the open air |
| `Entity(opening)` | the door or the pane of an opening as it is now in the level, or nil |
| `Rebuild(done)` | computes the rooms again, as `navmeshng_rooms_rebuild` does: true when it has started; false and the reason without a finished mesh or with `navmeshng_rooms 0` |
| `Progress()` | 0 to 1 while the rooms are computed, nil otherwise |

Before the rooms are ready, the lists are empty, `At` answers 0 and `Where` only knows `indoor`. The records are to read, never to change. The numbers hold while the map and the result are the same (same `key`).

`done(ok, why)` is called once, at the end, and only when `Rebuild` has started: `true`, or `false` with the error or `"cancelled"` (a generation, another `Rebuild`). A map cleanup or a new mesh in the middle starts the computation again and `done` waits for the new end. After a cleanup every computation waits 3 s: some entities are not in place before. The old rooms answer until then.

The computation is spread over the frames: `navmeshng_navprep_ms_per_frame` (8) is its time per frame in ms, `navmeshng_navprep_idle_ms_per_frame` (30) the one while no human is on the server (0 = the first one always). The generation of the mesh uses the same two.

### Rooms and the navmesh

Worked out from the areas at each call, nothing is kept: no trace, but not for every frame.

| Call | Answer |
|---|---|
| `Stand(opening)` | `{side1, side2}`, in the order of `opening.rooms`: a `Vector` on the mesh where a player can stand, 32 to 96 u from the line of the opening and near its middle, in the room of that side (in no room for 0); `false` when that side has none |
| `OfArea(area)` | the number of the room most of a `CNavArea` is in, 0 = none |
| `AreasOf(room)` | the list of the `CNavArea` whose `OfArea` is this room |

```lua
local spot = NavMeshNG.Rooms.Stand(window)

if spot[1] then npc:SetLastPosition(spot[1]) end -- the side of window.rooms[1]
```

For a ladder, `Stand` answers near the foot, then near the head. The two sides of a window or a ledge can be on different floors (see `sills`). A side with no mesh on that floor within reach has no place, and a loose prop on the place is not seen. Some rooms (a cave, a roof space) have no mesh at all: `AreasOf` is empty.

### What changes during the game

When the pane or the door of an opening is gone, its record changes one tick later and `NavMeshNG_OpeningChanged` runs: `glass` is gone, `shoot` is asked again, `walk` becomes true when a player fits (a bullet goes through, bottom at most 18 u over the floor of both sides, 72 u high, 32 u wide), and `sees` and `Views` follow. When a second pane stands behind the first one, or above or below it where the player would pass, `glass` and `entity` become the ones of that pane and `walk` waits for it to break. `kind` and the numbers never change. A map cleanup puts the records back, with the hook for each of them.

```lua
hook.Add("NavMeshNG_OpeningChanged", "my_addon", function(opening)
	print(opening.kind .. " " .. opening.id, opening.glass and "closed again" or "open", opening.walk and "a way through" or "")
end)
```

- A `func_breakable_surf` stays in the level once broken: it counts as gone from its first broken piece, although `Entity` still gives it.
- Only the middle of an opening counts: the panes beside it are not followed, and in a hole no player fits through, the panes above and below neither.
- What somebody builds or puts in an opening is not seen. The drawing of the super admins keeps the state of the computation.
- A computation takes the level as it is: a pane, a door or a wall (a `func_brush`, a fixed prop) that is gone at that moment is not in its result. That result is used but not written to the file, and the map cleanup that brings them back starts a new computation by itself: wait for `NavMeshNG_RoomsReady`.
- A pane, a door or a wall that goes in the first 3 s of the map or after a cleanup is taken for the map's own doing: it does not count as gone for the line above.

### Building

| Field | |
|---|---|
| `id` | its number, from 1 |
| `mins`, `maxs` | its box |
| `rooms`, `openings` | lists of numbers |
| `exits` | numbers of the openings that lead out of it, windows included. A sealed cellar has none, a floor without stairs only windows or ledges: when no exit has `walk`, nobody goes in or out on foot |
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
| `a`, `b`, `center`, `width` | its two ends on the floor, its middle half way up, its width. For a ladder `a` is the foot and `b` the head, `rooms` in the same order |
| `bottom`, `top`, `sills` | its height in the level, and the height of the bottom above the floor of each side |
| `walk`, `see`, `shoot` | what goes through it |
| `glass` | nil, `breakable` or `solid` |
| `entity` | the `MapCreationID` of the door or the pane; `Entity(opening)` gives the entity |

Doors count as closed when the rooms are cut, whatever they are doing in the game. What the detection gets wrong is in [DETAILS.md](DETAILS.md#rooms-openings-and-buildings).
