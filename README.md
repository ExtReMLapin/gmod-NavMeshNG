# NavMeshNG

A navmesh generator for Garry's Mod, written in Lua. It builds a navigation mesh on any map, and avoids the flaws of the Source engine's own generator.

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

No menu, no window. Players see one progress bar at the top of the screen while it builds, and one chat line at the end.

## Install

Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3860888613), or put this folder in `garrysmod/addons/`. The work is server-side; clients only receive the progress bar and the optional viewer.

## What happens at map start

One question, asked in the first frame of the map: **is `garrysmod/maps/<map>.nav` one of our meshes, made on this version of the map?**

- **Yes**: nothing to do.
- **No**: a mesh is generated and saved there. "No" covers a map with no navmesh, a navmesh that is not ours (a file, a folder in `addons/`, a Workshop `.gma`), and a map that was updated since we saved its mesh. The file or the addon's navmesh it replaces is copied to `data/navmeshng_navbackup/` first.

How it knows: each save records the SHA-256 of the `.nav` and a hash of the map's geometry in `data/navmeshng_navbackup/`. A mesh saved by a version of this addon that did not record the map is kept.

An update of the addon does not rebuild a mesh it already saved. When the mesh was made by an older version of the generator, the console says so at map start; to rebuild it, run `navmeshng_nav_prepare generate replace`, then, once it has ended, `navmeshng_nav_save confirm`.

Why it holds: the engine reads `garrysmod/maps` before the addons and the `.gma` files (measured on a dedicated server and in the game), so our file is the one loaded next time.

The engine also sizes its area lookup grid only when it loads a `.nav` ([issue 7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)): a mesh made from Lua on a map that had none is slow to query. And loading a finished mesh back freezes the server for a time that grows with the square of its areas ([issue 7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)). So, just before it creates the areas, NavMeshNG saves and loads a tiny `.nav` (two areas, at the corners of the mesh to come): the engine sizes its grid for the new mesh in about 2 ms, whatever its size (`navmesh.GetNavArea` 5.1 -> 0.16 us on 2 610 areas). The final mesh then replaces that file.

## Commands (server console)

`navmeshng_nav_prepare` (status, or `generate [replace]`), `navmeshng_nav_save confirm`, `navmeshng_nav_backups`, `navmeshng_nav_restore`, `navmeshng_nav_cleanup`, `navmeshng_nav_check_now`, `navmeshng_navrepair_now`, `navmeshng_navsliver_now`, `navmeshng_navwave_now`.

## Main switches

| Convar | Default | |
|---|---|---|
| `navmeshng_navboot` | 1 | the map-start flow above; 0 = off |
| `navmeshng_navboot_save` | 1 | write the generated mesh to `maps/` |
| `navmeshng_navboot_progress` | 1 | the progress bar for every player |
| `navmeshng_navboot_server_only` | 1 | the commands work from the server console only |
| `navmeshng_navgen_ladders` | 1 | the nav ladders of the map; 0 = this addon makes none |
| `navmeshng_navgen_entities` | 2 | what is a wall besides the map (see above); 1 = a pane a shot breaks is not one |
| `navmeshng_navprep_keep_awake` | 1 | a dedicated server with no player sleeps and runs no Lua: while the addon builds, `sv_hibernate_think` is 1, then 0 again; 0 = never touch it |

58 convars in all (`navmeshng_navgen_*` for the generator, `navmeshng_navprep_*` for the preparation); each one has its help text in the game.

## Seeing the navmesh

One cheat switch draws the live navmesh (ours or the map's) around you: green outlines and a faint fill for the areas, yellow lines for the links.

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

`tests/*.lua` are unit tests for a dedicated server (`lua_mount` this folder). 754 pass, 43 are skipped because they need another addon or a map of their own. The real-map jobs and the 100-map test bench are in `tests/jobs/` and `tools/`; they have not been ported to this layout yet, except `tests/jobs/navladder_job.lua` (the ladders of the loaded map: joined, crossed by a path, climbed) and `tests/jobs/navobstacle_job.lua` (the links that cross an entity, before and after the rule). `python -I tools/separation_lint.py` checks that only `lua/navmeshng/bridge.lua` names the soldier addon.


## License

MIT, see [LICENSE](LICENSE).
