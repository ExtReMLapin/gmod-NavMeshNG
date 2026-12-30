# NavMeshNG: how it works

The long version of the [README](README.md): why the addon exists, what each part does, its limits and its measurements. The calls and hooks for other addons are in [API.md](API.md), what the mesh tells a bot in [CONTRACT.md](CONTRACT.md).

**Area, link, blocked, "avoid", red, pink...**: the words and the colours of the drawing are explained in [FEATURES.md](FEATURES.md#words-and-colours).

## The problem

A Garry's Mod map without a `.nav` file has no navigation: NextBots and bots cannot path. The engine can build one (`nav_generate`), but its generator has known defects, listed below.

What goes wrong with the engine's generator:

- **One seed.** It starts from the first `info_player_start` only, and refuses to run on a map that has none. Other spawns, and everything the first spawn cannot reach, are ignored.
- **Narrow areas that nothing tells apart.** It tests the floor every 25 u with a body almost as thin as a line (0.9 u), so areas can be 25 u strips flush against walls. A small NextBot can use them, but a player-sized body (26 u) is sent through them too, and nothing in the mesh says that it does not fit. On `gm_construct`, 744 of 2 150 regenerated areas are such strips, 142 links fail a 26 u body sweep, and 25 % of random paths have a bad leg for that body. NavMeshNG makes the other choice: its meshes are for a player-sized body (26 u wide, crouching allowed). A small NextBot can use them, but gets no area in passages that only it could fit through, such as a duct under 39 u high. Half-Life 2 NPCs (`npc_headcrab`...) are not affected: they use the map's node graph, not the navmesh.
- **Paths on the edge.** The engine's path puts a waypoint ON an area edge, so a body grazes the wall.
- **The sky test.** It reads a stale trace result (present in the shipped binaries; no symptom was measured on `gm_construct`).
- **Assumed links.** Between nodes less than 50 u apart in height, the way back is assumed walkable with no trace (read in the source, not verified at runtime).
- **Crashes**, reported on large maps, on displacements near the map edge, and on huge saves.

Each defect found in our own generator while fixing this has a test in `tests/` that keeps it from coming back.

## What it does

It builds the mesh from the map's real floor, for a body of 26 x 26 x 72 u (36.5 u crouched), and saves it as a normal `maps/<map>.nav`:

1. **Seeds**, the points it starts from. Every spawn, every NPC node of the map (read in the `.bsp`: the game writes the `.ain` only after the first start), a lattice over the map, every floor of the map file, the tops of the static props and of the entities that stay where they are.
2. **Spreading.** From each seed the body walks from cell to cell (13 u), as far as it fits.
3. **Rectangles.** The cells become areas. Then each area and its neighbours are cut again when that gives shorter borders: a path has one point per border crossed, and following those points is most of the CPU cost of a bot. On `gm_lakeview` (11 799 areas, then 8 229), following a long trip costs three times less CPU. `navmeshng_navgen_borders 0` turns this off.
4. **Links**, jumps and falls included; those a body cannot take are removed.
5. **What is left out**: the 3D skybox (90 % of the areas on `gm_construct` before this rule), deep water, what lies under the back of a terrain, the invisible floors that close a map from below (60 % of the surface on `gm_white_forest_valley`).

An invisible floor (`nodraw`) keeps its mesh when one walks onto it from a visible one, or when a spawn or an NPC node stands on it. A large one (more than 128 x 128 u) with nothing drawn on it needs the spawns or the nodes. The top of a clip (an invisible wall or ramp put by the mapper) is a floor only when a real floor is at most 40 u under it, as the ramps laid over steps.

### Ladders

The nav ladders (`CNavLadder`) come from the `func_useableladder` entities and the ladder brushes of the map (`func_ladder`, and the `func_simpleladder` of Left 4 Dead). Each one joins the floor at its foot to the floor at its top, both ways, and a floor that only a ladder reaches stays in the mesh.

- Several floors along a ladder give one nav ladder from each floor to the next.
- One that begins 64 to 200 u over the floor is joined downwards only, when there is a floor to get on it (40 u at most from its top). The live view draws it as long as the ladder of the map, with an arrow for the fall.
- One with fewer than two usable floors is left out. So is one with the spawnflag 1: the game lets nobody on it (the seat of the crane of `d2_coast_04`).
- One that the map has turned off (`StartDisabled`, `Disable`) is in the mesh, but leads nowhere until it is on: `GetBottomArea()` and `GetTopForwardArea()` give no area. The inputs are followed at once.
- One fixed to a sliding door is placed where the open door holds it.

For the code of a NextBot: `PathFollower:Compute` without a cost function crosses no ladder at all, and the climb itself is up to the bot.

### Walls and doors

A wall is what a body cannot cross and nobody can take away: `func_brush`, `func_wall`, and the solid props that the map itself fixed in place (`prop_dynamic`, a frozen `prop_physics`, an ammo crate, a thumper, a headcrab canister that is there from the start). Props that players or scripts spawned, or that can move, are ignored, so they never end up in a saved mesh. The top of a fixed `prop_dynamic` (a boat, a car) is a floor too, unless it has a name (the map may move it) or can break.

**A door is not a wall, even locked**: somebody may open it. The game blocks the floor of one kind only, a locked `prop_door_rotating`. This addon does the same for the others (`func_door`, `func_door_rotating`, `func_movelinear`, `momentary_door`) while they are shut and nobody can open them by hand: locked, or opened by nothing but a button. The floor under each door is an area of its own, so only that one is blocked.

- **A door that stands**: its area is blocked, its links stay, so that a bot sees a way to open.
- **A hatch**, a door in a floor or a ceiling: bots walk over it and under it. Only the ladder and the falls that go through it are closed.
- **A trapdoor** one walks on is an area of its own. When it opens, that area is blocked (nobody crosses the hole), and a way down leads from its edges to the floor below, 200 u lower at most.

The inputs of a door make the addon look, and look again while it moves; nothing runs otherwise. Limits: a door carried by another thing (that of a lift) is not followed, nor one that a Lua script moves without an input. `navmeshng_navgate 0` turns it off.

### What breaks

Boards across a passage, the grate of an air duct, a wall one breaks, a pane, a plank: what a player can break and the map holds in place is no wall. The floor in its place is in the mesh, and so is its top when a body can stand there.

- While it stands, the areas in its place are blocked and marked "may change" (`NAV_MESH_TRANSIENT`). They keep their links, as behind a locked door.
- Once it is broken they are a way like any other. The floor on its top is gone: its areas are blocked and lose their links.
- What only the map takes away follows the same rule, read in the outputs of the map (the walls that the antlion guards run through in `d2_prison_03`).
- A thing that a physgun or an input lets go counts as gone, unless it is frozen again in its place.
- A thin breakable prop that the mapper did not freeze but wedged between two walls (the grates of `gm_born`) follows the same rule.

The game tells when something breaks: no timer looks. A map cleanup closes all of it again. Limits: a nav ladder that ends in such a place is not cut, a prop that a strong blow knocks loose without breaking it is not noticed. `navmeshng_navbreak 0` makes them walls again.

### Folding stairs, drawbridges

A moving piece that is a way (folding stairs, a drawbridge: a `func_door_rotating`, or a door that slides level, with the brushes it carries) always has its floor in the mesh, in the position where it leads from one floor to another. On `gm_lakeview`, the folding stairs of the basement make a path of 325 u where it was 5 020 u. **The mesh does not say whether the piece is in place now**: when it is folded away, a path still goes over the void. The addon that sends somebody there has to look, or mark the area with `CNavArea:MarkAsBlocked()` and take the mark off with `MarkAsUnblocked()`. Lifts get nothing. `navmeshng_navgen_walkways 0` turns it off.

### Water that moves

The floor under moving water (`func_water`, `func_water_analog`: a room that floods, `d1_canals_03`) is in the mesh. While it stands more than `navmeshng_navgen_water_depth` (64 u) over an area, the links that lead into that area are cut, those that lead out stay, and the area carries `NAV_MESH_AVOID`. So no path goes through the water, and a bot caught there gets out. The areas are not blocked: a bot inside would find no way out (`d1_canals_03`: 23 bots of 25 stayed stuck). It follows the water once a second while it moves. The water of the map itself never moves. `navmeshng_navwater 0` turns it off.

### Dangers

The damage zones of the map (`trigger_hurt`: toxic water, a live cable; `d1_canals_05`) are cut out of the areas around them, along their real shape and for the body of a player (32 u): what is not marked does not hurt, and up to 13 u of safe floor beside a danger is marked with it. While a zone is on, its areas carry `NAV_MESH_AVOID`, and `CNavArea:IsDamaging()` answers true for them; an area under moving water has `NAV_MESH_AVOID` only, so a bot can tell the two apart.

`NAV_MESH_AVOID` is only an advice: the engine's own path cost does not read it, a NextBot has to give `PathFollower:Compute` [a cost function](CONTRACT.md#ask-for-a-path). Then, of 60 trips of `d1_canals_05` whose shortest way crosses a pool, 32 went round it, and the 28 others have no other way at all.

A zone of 200 damage a second or more kills at the first touch (crushers, pits; `d2_prison_05`, `ep2_outland_06`). While it is on, the links that lead into its areas are cut and those that lead out stay, as for the water.

The marks change at once, and cost nothing while nothing changes. A zone that goes off keeps its marks 2 s more, because some go off and on again each second (the electric fence of `d1_town_01`). A cable that swings is not followed. Zones that heal, that only push, that a filter keeps for somebody, or that a train, a door or a lift carries are left alone. `navmeshng_navhurt 0` turns it off.

No hiding spot (`CNavArea:GetHidingSpots`) is put in a damage zone, on or off, nor on a floor that the moving water reaches: the spots are saved, and the danger comes back.

### Trains that kill

The way of a train that kills is cut out in the same manner, and marked `NAV_MESH_AVOID` all the time: nothing follows where the train is. The way is read in the chain of `path_track` of each `func_tracktrain` and `func_tanktrain`, not on the rails, which are often only there for the look. A train kills when it takes 100 health at a touch, goes at 150 u/s or more, and has a way of at least 500 u, mostly level. So lifts, garage doors and trams do not count. These areas do not answer true to `IsDamaging()`. `navmeshng_navtrain 0` turns it off.

### The marks of the mapper

A `func_nav_avoid` or `func_nav_prefer` makes the engine replace all the marks of the areas under it by its own (`NAV_MESH_FUNC_COST`), 0.2 to 0.4 s after any of these brushes is made, switched or removed, and nothing gives them back. This addon looks at those areas for a second after each such event and puts the marks back in the frame they go, the ones of the mapper as well as ours. `navmeshng_navgen_func_nav 0` turns it off.

### A mesh that is not ours

The areas and links that no body can use (slivers, ledges as narrow as a railing, steep links into the scenery) are removed during the generation. On a mesh that is not ours, for example with `navmeshng_navboot 0`, three passes run in memory each time one is loaded; the file is not touched:

- a check: one line in the console when more than 15 % of the areas do not fit the map (`navmeshng_nav_check`);
- a repair: links that miss between areas that touch, and the way up of the stairs that the engine linked downwards only (`navmeshng_navrepair`);
- the removal of the narrow areas and links above.

### Speed

Where the walls and the floors are is asked millions of times, and a trace costs more in the call from Lua to the engine than in the trace itself. So the map file is read once (its brushes, terrain and static props) and most questions are answered from it, in Lua. In doubt the engine is asked: the mesh is the same. When the file cannot be read, or when the map is too large for the memory, the whole generation uses the engine and the console says why. `navmeshng_navgen_provider 0` always uses the engine.

### What the players see

One progress bar at the top of the screen while it builds, a thinner one under it for the current step, and one chat line at the end. When a mesh of ours is built again only because the generator has a new version, an orange tag on the bar says so. Under the bar, a super admin reads where to turn the automatic generation off. The only menu is [a panel for super admins](#the-panel).

## The flags of an area

Every `NAV_MESH_` flag of Garry's Mod, and what this addon does with it. **yes**: worked out by this addon. **kept**: the choice of a person; a mark that is on the mesh we replace goes on the new area at the same place (`navmeshng_navgen_carry`). **game**: put by the game itself; on a new mesh this addon only asks the game to put it again. **no**: never set. `navmeshng_navgen_attributes 0` turns off `PRECISE`, `NO_JUMP`, `STAIRS` and `CLIFF`.

| Flag | Value | What it means | Set here? | When, or why not |
|---|---|---|---|---|
| `NAV_MESH_INVALID` | 0 | by its name, no valid area | no | not a mark: the value of an area that has none |
| `NAV_MESH_CROUCH` | 1 | one has to crouch there | yes | the crouched body fits, the standing one (72 u) does not; `navmeshng_navgen_crouch 0`: no such area |
| `NAV_MESH_JUMP` | 2 | one has to jump there | no | a help for the engine's own generator while it works; here a jump is a link between two areas |
| `NAV_MESH_PRECISE` | 4 | walk straight, do not step aside for an obstacle | yes | a strip at most 3 cells (39 u) wide with a wall along 80 % of both long sides; also kept from a mesh that is not ours |
| `NAV_MESH_NO_JUMP` | 8 | do not jump there | yes | less than 90 u under the ceiling (a body and a step); also kept from a mesh that is not ours |
| `NAV_MESH_STOP` | 16 | stop when entering | kept | the choice of a mapper |
| `NAV_MESH_RUN` | 32 | run there | kept | the choice of a mapper |
| `NAV_MESH_WALK` | 64 | walk there | kept | the choice of a mapper |
| `NAV_MESH_AVOID` | 128 | go round it when there is another way | yes | under water that moves, while it is deep (`navmeshng_navwater`), in a damage zone, while it is on (`navmeshng_navhurt`), and on the way of a train that kills, always (`navmeshng_navtrain`): in memory only, never in a saved mesh. That of a mapper is kept |
| `NAV_MESH_TRANSIENT` | 256 | may become blocked: look before going in | yes | in the place of something one can break, while it stands (`navmeshng_navbreak`): in memory only, never in a saved mesh. That of a mapper is kept |
| `NAV_MESH_DONT_HIDE` | 512 | no hiding spot there | kept | the choice of a mapper |
| `NAV_MESH_STAND` | 1024 | who hides there stays standing | kept | the choice of a mapper |
| `NAV_MESH_NO_HOSTAGES` | 2048 | not for hostages | kept | the choice of a mapper |
| `NAV_MESH_STAIRS` | 4096 | stairs: walk up, do not jump | yes | a rise of more than 18 u made of steps (a ramp is not one), and every area on a flight, whether it is one tread or lies aslant over several (`navmeshng_navgen_stairs_flights`): from its middle the real floor goes down a step on one side and up a step on another. The engine puts its own marks when it loads a file, and takes every other mark off the areas it finds to be stairs: all those of the file are put back |
| `NAV_MESH_NO_MERGE` | 8192 | do not join it with the areas beside | no | for the engine's own generator; ours joins the floor before the areas exist |
| `NAV_MESH_OBSTACLE_TOP` | 16384 | the top of an obstacle one climbs on | no | for the engine's own generator; here the top of an obstacle is a floor like any other |
| `NAV_MESH_CLIFF` | 32768 | beside a deep drop | yes | 32 u past an edge, a fall of 300 u or more, or nothing at all, with no wall and no railing that holds a body back |
| `NAV_MESH_BLOCKED_LUA` | 65536 | somebody called `CNavArea:MarkAsBlocked()` | yes | in the place of something one can break, while it stands; under a door that nobody can open by hand, while it is shut; on the top of an open trapdoor or of a broken plank: in memory only. An area whose middle is in a wall loses this flag, but `IsBlocked()` stays true |
| `NAV_MESH_BLOCKED_PROPDOOR` | 268435456 | under a locked `prop_door_rotating` | game | a new mesh, or the start of the map: each locked one is locked again, and the game marks its floor. A door that is only closed has no mark |
| `NAV_MESH_FUNC_COST` | 536870912 | in a `func_nav_avoid` or a `func_nav_prefer` | game | a new mesh: each brush that did not start disabled is enabled again (`navmeshng_navgen_func_nav`) |
| `NAV_MESH_HAS_ELEVATOR` | 1073741824 | in the way of a lift | no | nothing is done for lifts yet |
| `NAV_MESH_NAV_BLOCKER` | 2147483648 | in a `func_nav_blocker` that blocks | game | a new mesh: each brush that did not start disabled blocks again (`navmeshng_navgen_func_nav`). In Lua this global is negative: test it with `bit.band(...) ~= 0` |

The cache of a generated mesh keeps only what describes the floor: not the marks of a mapper, nor the last five flags. `IsBlocked()` is the question to ask for a blocked area, not a flag. `tests/sv_navflags_test.lua` checks that each flag of the game has its line.

## What happens at map start

One question, asked in the first frame of the map: **is `garrysmod/maps/<map>.nav` one of our meshes, made on this version of the map, by a version of the generator that is still good?**

- **Yes**: nothing to do.
- **No**: a mesh is generated and saved there. "No" covers a map with no navmesh, a navmesh that is not ours (a file, a folder in `addons/`, a Workshop `.gma`), a map that was updated since we saved its mesh, and a mesh of ours that is too old (see below). The file or the addon's navmesh it replaces is copied to `data/navmeshng_navbackup/` first.

How it knows: each save records the SHA-256 of the `.nav` and a hash of the map's geometry in `data/navmeshng_navbackup/`. A mesh saved by a version of this addon that did not record the map is kept.

Everything the addon computes and keeps has its own version: the mesh, its ladders, the in/out map, the rooms (`lua/navmeshng/sv_navparts.lua`). When an update changes one of them, that part is computed again at the next start of the map, with the parts made from it, and nothing else:

```
mesh ──┬── ladders ──┐
       ├─────────────┴── rooms
       └── zones (indoors / outdoors)
```

New ladders alone therefore cost no generation: they are put on the saved mesh, and only the rooms are computed again. No version noted means the oldest one. For the mesh, which takes minutes, a small update keeps the saved one and says so in the console; to rebuild it anyway, use "Generate now" in the panel, or `navmeshng_nav_prepare generate replace`, then, once it has ended, `navmeshng_nav_save confirm`.

Why it holds: the engine reads `garrysmod/maps` before the addons and the `.gma` files (measured on a dedicated server and in the game), so our file is the one loaded next time.

The engine also sizes its area lookup grid only when it loads a `.nav` ([issue 7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)): a mesh made from Lua on a map that had none is slow to query. And loading a finished mesh back freezes the server for a time that grows with the square of its areas ([issue 7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)). So, just before it creates the areas, NavMeshNG saves and loads a tiny `.nav` (two areas, at the corners of the mesh to come): the engine sizes its grid for the new mesh in about 2 ms, whatever its size (`navmesh.GetNavArea` 5.1 -> 0.16 us on 2 610 areas). The final mesh then replaces that file. With `navmeshng_navboot 0` a generation by hand skips this step: a server stopped in between would keep the tiny file for ever. The grid is then the one of the mesh that was loaded.

## Calls to the engine's generator

A gamemode or an addon that calls `navmesh.BeginGeneration()` gets this generator, and the mesh is saved as at map start. `navmesh.IsGenerating()` is true while it runs, or while the engine generates. The walkable seeds (`navmesh.AddWalkableSeed`) and `navmesh.SetPlayerSpawnName` are used as seeds. `navmesh.Save()` writes the mesh without the marks of the moment. `navmesh.Load()` and `navmesh.Reset()` also update the hooks of [API.md](API.md). The console command `nav_generate` is still the engine's. `CNavArea:IsUnderwater()` looks at the water when it is called, 1 u over the floor under the centre, as the engine does once when it reads a file (1.4 to 2.8 us a call instead of 0.2). `navmeshng_detour 0` leaves the library untouched. After a person has stopped a generation, the call is refused until the next map (the console says so).

## Indoors and outdoors

When a mesh is ready, the server works out which places are indoors: from points on the areas, rays go up: a place under a roof that is not the sky is indoors, a big hall included. The result is kept in `data/navmeshng_zones/<map>.dat` (about 8 KB on `gm_construct`), apart from the `.nav`, read back while the mesh and the map stay the same, and sent to the players. The method comes from [GryMod](https://github.com/ExtReMLapin/GryMod).

Only places with navmesh are in the map: nothing is guessed for the places around, so they count as outdoors.

For another addon, on the server and on the client: `NavMeshNG.Zones.IsIndoor(pos)`, a table read, no ray ([API.md](API.md)). A place the map does not know counts as outdoors.

## Rooms, openings and buildings

When a mesh is ready, the server works out the rooms of the level, in the background: 1 to 20 s of work on the seven maps tried on a dedicated server, more in a running game, where it takes a small part of each frame (70 s on `gm_everpine_mall`). It can use about 300 MB of Lua memory while it runs, 1.2 GB on a whole city (`rp_nycity`, 2.2 million cells, about 160 s on a dedicated server). It reads 4 million cells at most (1 million in a 32-bit game): on a larger map the rest has no rooms, and the console says so. The result is kept in `data/navmeshng_rooms/<map>.dat` and read back at the next map load. The mesh can be used meanwhile.

It scans every roofed place the mesh covers, on a 16 u grid. Doors count as closed. What nobody can break is a wall; what breaks is not, and a pane stops the feet, not the eyes. The places are cut where they narrow: a door, a doorway, a lintel, the top of a flight of stairs. Rooms that a body can walk between, or drop between, are one building.

- **Left out**: what cannot be walked to from a spawn, a door, an object or a soundscape of the map, and the hollow under the terrain. A closed place whose floor and ceiling are painted is a room all the same: players go there by noclip or by teleport.
- **No room**: a place with a roof but few walls (an awning, a bridge, the ground under a house on piles). The in/out map does not look at walls: it is indoors there.
- **A room of its house**: a covered terrace, an outside stair. A strip too narrow for a player belongs to the room beside it.
- When a pane, a door or a wall of the map is gone at that moment, the result is used but not written.

On the server, `NavMeshNG.Rooms.Where(ply:GetPos())` gives the building, the level and the room of a player; other calls list the buildings, their rooms, doors and windows. They are all in [API.md](API.md).

What to expect: on six maps, 85 of 88 rooms marked by hand are found as marked. Caves are cut more or less at random, a ribbed corridor is sometimes cut in two, a very thin window can be missed, and a ruin with no roof is not a room. Walls made of models need their content on the server: a map whose models are missing gives wrong rooms.

## The panel

Q menu, Utilities, NavMeshNG, "Settings and drawings", for super admins only. From the top:

- **the navmesh of this map**, a card with a colour of its own, not those of the drawing: red (none, or not made by NavMeshNG), orange (made by an older version: generate it again), green (up to date), blue (at work, with the progress);
- **Generate now**: makes the mesh again and saves it, or stops the generation that runs (not in its last phases, once the old mesh is gone). A stop holds until the next map: another addon cannot start a generation meanwhile, only this button or `navmeshng_nav_prepare generate`;
- **the settings of the server**, kept from one start to the next: automatic generation, fast generation (off = engine raycasts only, slower, the same mesh), save, progress bar, in/out map, rooms, shockwave.

To play without any generation, untick "Generate automatically on new maps", or type `navmeshng_navboot 0` in the server console. The in/out map and the rooms are not computed either: those kept from before are read, the others come with "Generate now", their own button, or a click of the tool "Buildings and rooms".

Below, it draws the live navmesh around you (distance, number of areas, height over the floor) and the in/out map (boxes with colours of their own: red indoors, green outdoors, the one you stand in brighter, a line up to the roof, a text under the crosshair), and the rooms (a floor colour each), their openings (a frame coloured by kind) and the buildings (a box each). Each super admin switches their own drawings on, on their own screen: no `sv_cheats`, nothing changes for the others.

## The tool "Buildings and rooms"

In the tool gun, category NavMeshNG, for super admins. The screen of the tool gun is a menu: the buttons, what each one does now, and the list you go round, with a thin bar that says where you are in it.

- **Right click**: the next building, or the next room (with the run key: the previous one).
- **Reload**: into the rooms of the building, and back to the buildings.
- **Left click**: the building or the room you aim at.

Only the selection is drawn, through the walls too. When it is out of view, an arrow at the edge of the screen says where it is and how far. The clicks never fire the tool gun.

The buildings and the rooms are only a detection that other addons can use: **on its own it changes nothing in the game**. The tool is there to look at the result.

## The tool "Compare navmeshes"

In the tool gun, category NavMeshNG, for super admins: the navmesh that came with the map (BEFORE) against ours (AFTER), as a drawing. The map must have been loaded with the automatic generation off, else ours has already taken the place.

- **Reload (R)**: makes ours. It asks once more first, in large on the screen and on the tool gun. Bots use ours meanwhile; at the end the navmesh of the map is loaded again from its file. The engine freezes for that: 1.7 s for the 11 835 areas of `gm_lakeview`.
- **Left click**: draws the one of the map. **Right click**: draws ours. The clicks change the drawing only.
- At the top right: which one is drawn, where the one of the map comes from (which addon, the map itself, a file of the server), the areas, links and ladders of both, and the legend.

Both drawings are pictures taken once: break a window or open a door, they do not change. The mesh in real use follows the map.

Nothing is written on the disk. The two drawings go away when the map changes or gets another navmesh.

## Seeing the navmesh

One cheat switch draws the live navmesh (ours or the map's) around you, with [these colours](FEATURES.md#words-and-colours). The other flags have a white symbol; [the panel](#the-panel) has the legend of what there is on this map. A nav ladder has a line to each floor it joins. What changes afterwards shows by itself, within a few seconds at most. A super admin can also tick it in the panel, without `sv_cheats`.

```
sv_cheats 1
navmeshng_navshow 1
```

| Convar | Default | |
|---|---|---|
| `navmeshng_navshow` | 0 | the switch (cheat convar; on a dedicated server set it from the server console) |
| `navmeshng_navshow_radius` | 2500 | the blocks of the map (512 to 2048 u) this close are drawn, in units: one distance, the same up and down as sideways |
| `navmeshng_navshow_max_draw` | 1500 | most areas drawn at once, the nearest blocks first |
| `navmeshng_navshow_lift` | 4 | the drawing floats this high above the floor |
| `navmeshng_navshow_fast` | 1 | each block is written once into the graphics card (many times lighter) |

`navmeshng_navshow_refresh` (server console) sends the mesh again; the panel has a button for it. With the switch at 0 nothing runs: no hook, no timer.

## The shockwave

When a mesh has just been made and all that is computed from it is ready, every admin and the host of a listen server see a wave that spreads from their feet along the links of the mesh, up to 10 000 u of path away. Nothing stays on the screen afterwards.

| Convar / command | Default | |
|---|---|---|
| `navmeshng_navwave` | 1 | the switch (server); 0 = nothing is sent |
| `navmeshng_navwave_enable` | 1 | client side: 0 = ignore the shockwave on this client |
| `navmeshng_navwave_speed` | 1500 | client side: how fast the front spreads, in units a second (200 to 6000); read when a wave starts |
| `navmeshng_navwave_now` | | plays it now on the live mesh, with no generation (server console, rcon, host of a listen server; with `navmeshng_navboot_server_only 0` also an admin, for themself) |

It draws only the areas in the player's view, at most 500: 0.16 ms a frame on average on a mesh of 2 610 areas.

## Limits

Early. The generator was measured on `gm_construct`, `gm_flatgrass`, `gm_lakeview` and a farm of other maps. The Lua build of a very large map can use several GB of memory; a cap refuses a build that would not fit. Replacing a huge navmesh is slow, once: on `gm_fork` (114 923 areas, dedicated server, an older version of the generator) it took about 20 minutes, with freezes of up to 12 s; the engine's own save of that mesh takes 8 s. On `gm_construct` it is about 15 s with no visible freeze, on `gm_white_forest_valley` (34 000 areas) 2 minutes with frames of 0.4 s at worst.

## Tests

`tests/*.lua` are unit tests for a dedicated server (`lua_mount` this folder). On `gm_construct`, 1 356 pass and 26 are skipped because they need another addon or a map of their own. The 41 cases of `tests/cl_*.lua` run on a game client (`realm` client). What [CONTRACT.md](CONTRACT.md) says of the path search of the game is checked by `tests/jobs/contract_job.lua`, which runs the examples of the page. The jobs on real maps and the 100-map bench are in `tests/jobs/` and `tools/`. `python -I tools/separation_lint.py` checks that only `lua/navmeshng/bridge.lua` names the soldier addon.
