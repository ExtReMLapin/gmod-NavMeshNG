# NavMeshNG

Three things for Garry's Mod, written in Lua:

- **It generates the navmesh** of any map, and avoids the flaws of the Source engine's own generator.
- **It tells other addons whether a place is indoors or outdoors**: `NavMeshNG.Zones.IsIndoor(pos)`, on the server and on the client ([details](#indoors-and-outdoors)).
- **It finds the buildings, their rooms and the openings between them** (doors, windows, passages, stairs...), for other addons: `NavMeshNG.Rooms`, on the server ([details](#rooms-openings-and-buildings)).

For the authors of other addons, the hooks and every call are in **[API.md](API.md)**.

## The problem

A Garry's Mod map without a `.nav` file has no navigation: NextBots and bots cannot path. The engine can build one (`nav_generate`), but its generator has known defects, listed below.

What goes wrong with the engine's generator:

- **One seed.** It starts from the first `info_player_start` only, and refuses to run on a map that has none. Other spawns, and everything the first spawn cannot reach, are ignored.
- **Narrow areas that nothing tells apart.** It samples a 25 u grid with a 0.9 u hull, so areas can be 25 u strips flush against walls. A small NextBot can use them, but a player-sized body (26 u) is sent through them too, and nothing in the mesh says that it does not fit. On `gm_construct`, 744 of 2 150 regenerated areas are such strips, 142 links fail a 26 u body sweep, and 25 % of random paths have a bad leg for that body. NavMeshNG makes the other choice: its meshes are for a player-sized body (26 u wide, crouching allowed). A small NextBot can use them, but gets no area in passages that only it could fit through, such as a duct under 47 u high. Half-Life 2 NPCs (`npc_headcrab`...) are not affected: they use the map's node graph, not the navmesh.
- **Paths on the edge.** The engine's path puts a waypoint ON an area edge, so a body grazes the wall.
- **The sky test.** It reads a stale trace result (present in the shipped binaries; no symptom was measured on `gm_construct`).
- **Assumed links.** Between nodes less than 50 u apart in height, the way back is assumed walkable with no trace (read in the source, not verified at runtime).
- **Crashes**, reported on large maps, on displacements near the map edge, and on huge saves.

Each defect found in our own generator while fixing this has a test in `tests/` that keeps it from coming back.

## What it does

It builds the mesh from the map's real floor, for a 26 x 26 x 72 u body, and saves it as a normal `maps/<map>.nav`. The generator flood-fills body positions from every spawn, every ground node of the map's `.ain`, a lattice over the map and every up-facing face of the BSP; it joins the cells into rectangles, links them, prunes the links a body cannot walk, and leaves the 3D skybox and deep water out. A generator that works from the floor would otherwise mesh the miniature scenery of the 3D skybox: on `gm_construct` that was 90 % of its areas before the rule.

It does not claim to be free of bugs. Not everything is settled: whether the engine's jump-area removal bridges gaps with no trace is still open, and the assumed reverse links were read in the source but not verified at runtime.

It also makes the nav ladders (`CNavLadder`), from the `func_useableladder` entities of the map and from its ladder brushes (`func_ladder`, read in the BSP). Each one is joined both ways to the area at its foot and to the area at its top, and a floor that only a ladder reaches stays in the mesh. A ladder with no usable floor or no area at one end is left out (a pool ladder whose foot is in deep water, for example). Two things to know when you write a NextBot: `PathFollower:Compute` with no cost function crosses no ladder at all, the engine's own included, so give it one that accepts them (the example of the wiki does); and the climb itself is up to the bot's code. A mesh this addon saved before it made ladders is kept as it is: `navmeshng_nav_prepare generate replace`, then `navmeshng_nav_save confirm`, makes it again with them.

It treats as walls the entities a body cannot cross: locked `func_door` / `func_door_rotating`, `func_brush`, `func_wall`, breakables, panes of glass, and the solid props the map itself fixed in place (`prop_dynamic`, a `prop_physics` the mapper froze). On `rp_downtown_v4c_v2`, 108 of 7 258 links crossed one of them before this rule and none does now; on `gm_lakeview`, 463 of 48 904, and 23 are left. A door that opens is not a wall, and a `prop_door_rotating` counts as one that opens even when it is locked. Props that players or scripts spawned, or that can move, are ignored, so they never end up in a saved mesh. A fixed prop is a wall but not a floor: a walkway made of a `prop_dynamic` gets no area. As with the ladders, a mesh this addon saved before this rule is kept until you generate it again.

A moving piece one can walk on (folding stairs, a drawbridge, a hatch: a `func_door_rotating`, or a `func_door` / `func_movelinear` that slides level, with the brushes it carries) always has its floor in the mesh, in the position where it leads from one floor to another, wherever it is during the generation. On `gm_lakeview`, the folding stairs of the basement make a path of 325 u where it was 5 020 u. **The mesh does not say whether the piece is in place now**: when it is folded away, a path still goes over the void. The addon that sends somebody there has to look, or mark the area with `CNavArea:MarkAsBlocked()` (the engine's paths then go round) and take the mark off with `MarkAsUnblocked()`. Lifts and trains get nothing, and a locked door stays a wall. `navmeshng_navgen_walkways 0` turns it off.

The areas and links that no body can use (slivers, ledges as narrow as a railing, steep links into the scenery) are removed during the generation, so the saved `.nav` holds the result. On a mesh that is not ours, the same pass runs in memory after each load.

Players see one progress bar at the top of the screen while it builds, and one chat line at the end. Under the bar, a super admin reads where to turn the automatic generation off. The only menu is [a panel for super admins](#the-panel).

## The panel

Q menu, Utilities, NavMeshNG, "Settings and drawings", for super admins only. From the top:

- **the navmesh of this map**: none, being generated, made by NavMeshNG, by an older version of it, or by something else;
- **Generate now**: makes the mesh again and saves it, or stops the generation that runs (not in its last phases, once the old mesh is gone);
- **the settings of the server**, kept from one start to the next: automatic generation, save, progress bar, in/out map, rooms, shockwave.

To play without any generation, untick "Generate automatically on new maps", or type `navmeshng_navboot 0` in the server console.

Below, it draws the live navmesh around you (distance, number of areas, height over the floor) and the in/out map (indoor boxes in red, outdoor in green, the one you stand in brighter, a line up to the roof, a text under the crosshair), and the rooms (a floor colour each), their openings (a frame coloured by kind) and the buildings (a box each). Each super admin switches their own drawings on, on their own screen: no `sv_cheats`, nothing changes for the others.

## The tool "Buildings and rooms"

In the tool gun, category NavMeshNG, for super admins. The screen of the tool gun is a menu: the buttons, what each one does now, and the list you go round, with a thin bar that says where you are in it.

- **Right click**: the next building, or the next room (with the run key: the previous one).
- **Reload**: into the rooms of the building, and back to the buildings.
- **Left click**: the building or the room you aim at.

Only the selection is drawn, through the walls too. When it is out of view, an arrow at the edge of the screen says where it is and how far. The clicks never fire the tool gun.

The buildings and the rooms are only a detection that other addons can use: **on its own it changes nothing in the game**. The tool is there to look at the result.

## Indoors and outdoors

When a mesh is ready, the server works out which places are indoors: from points on the areas, rays go up: a place under a roof that is not the sky is indoors, a big hall included. The result is kept in `data/navmeshng_zones/<map>.dat` (about 8 KB on `gm_construct`), apart from the `.nav`, read back while the mesh and the map stay the same, and sent to the players. The method comes from [GryMod](https://github.com/ExtReMLapin/GryMod).

Only places with navmesh are in the map: nothing is guessed for the places around, so they count as outdoors.

For another addon, on the server and on the client: `NavMeshNG.Zones.IsIndoor(pos)`, a table read, no ray ([API.md](API.md)). A place the map does not know counts as outdoors.

## Rooms, openings and buildings

When a mesh is ready, the server works out the rooms of the level, in the background: 1 to 20 s of work on the seven maps tried on a dedicated server, more in a running game, where it takes a small part of each frame (70 s on `gm_everpine_mall`). It can use about 300 MB of Lua memory while it runs. The result is kept in `data/navmeshng_rooms/<map>.dat` and read back at the next map load. The mesh can be used meanwhile.

It scans every roofed place the mesh covers, on a 16 u grid, with traces. Doors count as closed, whatever they are doing. The places are then cut where they narrow: a door, a doorway, a lintel, the top of a flight of stairs. Rooms that a body can walk between, or drop between through a hole in the floor, are one building. Folding stairs, a drawbridge or a hatch count as a way, wherever they are at that moment, when the mesh goes over them. What cannot be walked to from a spawn, a door, an object or a soundscape of the map is left out, and so is the hollow under the terrain. The exception is a closed place whose floor and ceiling are painted (a sealed cellar, a floor without stairs): players see those by noclip or by teleport, so they are rooms, often in a building without a walkable exit. A strip where a player 32 u wide does not fit belongs to the room beside it.

On the server, `NavMeshNG.Rooms.Where(ply:GetPos())` gives the building, the level and the room of a player; other calls list the buildings, their rooms, doors and windows. They are all in [API.md](API.md).

What to expect: on six maps, 85 of 88 rooms marked by hand are found as marked. Caves are cut more or less at random, a ribbed corridor is sometimes cut in two, a very thin window can be missed, and a ruin with no roof is not a room. Walls made of models need their content on the server: a map whose models are missing gives wrong rooms.

## Calls to the engine's generator

A gamemode or an addon that calls `navmesh.BeginGeneration()` gets this generator, and the mesh is saved as at map start. `navmesh.IsGenerating()` is true while it runs, or while the engine generates. The walkable seeds (`navmesh.AddWalkableSeed`) and `navmesh.SetPlayerSpawnName` are used as seeds. `navmesh.Load()` and `navmesh.Reset()` also update the hooks of [API.md](API.md). The console command `nav_generate` is still the engine's. `navmeshng_detour 0` leaves the library untouched.

## Install

Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3860888613), or put this folder in `garrysmod/addons/`. The work is server-side; clients receive the progress bar, the in/out map, the optional viewer and the panel (the rooms only go to a super admin who draws them).

## What happens at map start

One question, asked in the first frame of the map: **is `garrysmod/maps/<map>.nav` one of our meshes, made on this version of the map, by a version of the generator that is still good?**

- **Yes**: nothing to do.
- **No**: a mesh is generated and saved there. "No" covers a map with no navmesh, a navmesh that is not ours (a file, a folder in `addons/`, a Workshop `.gma`), a map that was updated since we saved its mesh, and a mesh of ours that is too old (see below). The file or the addon's navmesh it replaces is copied to `data/navmeshng_navbackup/` first.

How it knows: each save records the SHA-256 of the `.nav` and a hash of the map's geometry in `data/navmeshng_navbackup/`. A mesh saved by a version of this addon that did not record the map is kept.

Each save also records the version of the generator. When an update of the addon fixes the meshes themselves, it raises the oldest version it accepts (`NP.GEN_OLDEST`): a mesh of ours made before that, or by a release that recorded no version, is generated again once, at the next start of its map. A smaller update keeps the mesh and says so in the console; to rebuild it anyway, run `navmeshng_nav_prepare generate replace`, then, once it has ended, `navmeshng_nav_save confirm`.

Why it holds: the engine reads `garrysmod/maps` before the addons and the `.gma` files (measured on a dedicated server and in the game), so our file is the one loaded next time.

The engine also sizes its area lookup grid only when it loads a `.nav` ([issue 7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)): a mesh made from Lua on a map that had none is slow to query. And loading a finished mesh back freezes the server for a time that grows with the square of its areas ([issue 7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)). So, just before it creates the areas, NavMeshNG saves and loads a tiny `.nav` (two areas, at the corners of the mesh to come): the engine sizes its grid for the new mesh in about 2 ms, whatever its size (`navmesh.GetNavArea` 5.1 -> 0.16 us on 2 610 areas). The final mesh then replaces that file.

## Commands (server console)

`navmeshng_generate_now [stop]`, `navmeshng_set <auto|save|progress|zones|rooms|wave> <0|1>`, `navmeshng_nav_prepare` (status, or `generate [replace]`), `navmeshng_nav_save confirm`, `navmeshng_nav_backups`, `navmeshng_nav_restore`, `navmeshng_nav_cleanup`, `navmeshng_nav_check_now`, `navmeshng_navrepair_now`, `navmeshng_navrepair_undo`, `navmeshng_navsliver_now`, `navmeshng_navsliver_undo`, `navmeshng_navwave_now`, `navmeshng_zones_rebuild`, `navmeshng_rooms_rebuild`.

## Main switches

| Convar | Default | |
|---|---|---|
| `navmeshng_navboot` | 1 | the map-start flow above; 0 = off |
| `navmeshng_navboot_save` | 1 | write the generated mesh to `maps/` |
| `navmeshng_navboot_progress` | 1 | the progress bar for every player |
| `navmeshng_navboot_server_only` | 1 | the commands work from the server console only (except the ones of the panel, for any super admin: `navmeshng_set`, `navmeshng_generate_now`, `navmeshng_zones_rebuild` and `navmeshng_rooms_rebuild`) |
| `navmeshng_detour` | 1 | `navmesh.BeginGeneration` and the related functions lead to this addon |
| `navmeshng_zones` | 1 | make the in/out map |
| `navmeshng_rooms` | 1 | find the rooms, the openings and the buildings |
| `navmeshng_navgen_ladders` | 1 | the nav ladders of the map; 0 = this addon makes none |
| `navmeshng_navgen_walkways` | 1 | the floor of the moving pieces one can walk on (see above); 0 = they have no area |
| `navmeshng_navgen_entities` | 2 | what is a wall besides the map (see above); 1 = a pane a shot breaks is not one |
| `navmeshng_navprep_keep_awake` | 1 | a dedicated server with no player sleeps and runs no Lua: while the addon builds, `sv_hibernate_think` is 1, then 0 again; 0 = never touch it |

62 convars in all (`navmeshng_navgen_*` for the generator, `navmeshng_navprep_*` for the preparation); each one has its help text in the game.

## Seeing the navmesh

One cheat switch draws the live navmesh (ours or the map's) around you: green outlines and a faint fill for the areas, yellow lines for the links. A super admin can also tick it in [the panel](#the-panel), without `sv_cheats`.

```
sv_cheats 1
navmeshng_navshow 1
```

| Convar | Default | |
|---|---|---|
| `navmeshng_navshow` | 0 | the switch (cheat convar; on a dedicated server set it from the server console) |
| `navmeshng_navshow_radius` | 2500 | only areas this close are drawn, in units: one distance, the same up and down as sideways |
| `navmeshng_navshow_max_draw` | 1500 | most areas drawn at once, nearest first (links: three times this) |
| `navmeshng_navshow_lift` | 4 | the drawing floats this high above the floor |
| `navmeshng_navshow_fast` | 1 | batch the drawing into a few meshes (about 20 times lighter) |

`navmeshng_navshow_refresh` (server console or an admin) sends the mesh again after a generation or a repair. With the switch at 0 nothing runs: no hook, no timer.

## The shockwave

When a generation has just put a mesh in memory (at map start, or with `navmeshng_nav_prepare generate`; a mesh restored from the cache counts), the server sends the whole mesh to every admin and the host of a listen server. Each client then plays a wave that spreads from the player's feet along the links of the mesh (it does not cross walls): an orange front whose outline trembles in red and cyan and that fades in ahead of itself, and a long cyan trail (1 500 u) that fades out behind it. Areas more than 10 000 u of path away, or with no path, are not shown. Nothing is synchronised between players, nothing stays on the screen afterwards, and a player who joins later does not see it.

| Convar / command | Default | |
|---|---|---|
| `navmeshng_navwave` | 1 | the switch (server); 0 = nothing is sent |
| `navmeshng_navwave_enable` | 1 | client side: 0 = ignore the shockwave on this client |
| `navmeshng_navwave_speed` | 1500 | client side: how fast the front spreads, in units a second (200 to 6000); read when a wave starts |
| `navmeshng_navwave_now` | | plays it now on the live mesh, with no generation (server console, rcon, host of a listen server; with `navmeshng_navboot_server_only 0` also an admin, for themself) |

It draws only the areas in the player's view (at most 500, the newest first): measured in game, 0.16 ms a frame on average on a 2 610-area mesh; an earlier version of the effect took 0.66 ms on average (2.95 ms at worst) on a 32 589-area mesh. The server reads the mesh over frames, not in one, then searches the paths over frames too, one player after the other.

## Status

Early. The generator was measured on `gm_construct`, `gm_flatgrass`, `gm_lakeview` and a farm of other maps. The Lua build of a very large map can use several GB of memory; a cap refuses a build that would not fit. Replacing a huge navmesh is slow, once: on `gm_fork` (114 923 areas replaced by 142 911, dedicated server) it took about 20 minutes, with the server running slowly and freezes of up to 12 s; the engine's own save of that mesh takes 8 s. On a `gm_construct`-sized map it is about 10 s with no visible freeze.

## Tests

`tests/*.lua` are unit tests for a dedicated server (`lua_mount` this folder). On `gm_construct`, 972 pass and 43 are skipped because they need another addon or a map of their own (four or five cases of older files fail on other maps); the 31 cases of `tests/cl_zones_test.lua`, `tests/cl_navview_test.lua`, `tests/cl_rooms_test.lua` and `tests/cl_roomtool_test.lua` run on a game client (`realm` client). The real-map jobs and the 100-map test bench are in `tests/jobs/` and `tools/`; they have not been ported to this layout yet, except `tests/jobs/navladder_job.lua` (the ladders of the loaded map: joined, crossed by a path, climbed) and `tests/jobs/navobstacle_job.lua` (the links that cross an entity, before and after the rule). `python -I tools/separation_lint.py` checks that only `lua/navmeshng/bridge.lua` names the soldier addon.


## License

MIT, see [LICENSE](LICENSE).
