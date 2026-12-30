# NavMeshNG: how it works

The long version of the [README](README.md): why the addon exists, what each part does, its limits and its measurements. The calls and hooks for other addons are in [API.md](API.md).

## The problem

A Garry's Mod map without a `.nav` file has no navigation: NextBots and bots cannot path. The engine can build one (`nav_generate`), but its generator has known defects, listed below.

What goes wrong with the engine's generator:

- **One seed.** It starts from the first `info_player_start` only, and refuses to run on a map that has none. Other spawns, and everything the first spawn cannot reach, are ignored.
- **Narrow areas that nothing tells apart.** It samples a 25 u grid with a 0.9 u hull, so areas can be 25 u strips flush against walls. A small NextBot can use them, but a player-sized body (26 u) is sent through them too, and nothing in the mesh says that it does not fit. On `gm_construct`, 744 of 2 150 regenerated areas are such strips, 142 links fail a 26 u body sweep, and 25 % of random paths have a bad leg for that body. NavMeshNG makes the other choice: its meshes are for a player-sized body (26 u wide, crouching allowed). A small NextBot can use them, but gets no area in passages that only it could fit through, such as a duct under 39 u high. Half-Life 2 NPCs (`npc_headcrab`...) are not affected: they use the map's node graph, not the navmesh.
- **Paths on the edge.** The engine's path puts a waypoint ON an area edge, so a body grazes the wall.
- **The sky test.** It reads a stale trace result (present in the shipped binaries; no symptom was measured on `gm_construct`).
- **Assumed links.** Between nodes less than 50 u apart in height, the way back is assumed walkable with no trace (read in the source, not verified at runtime).
- **Crashes**, reported on large maps, on displacements near the map edge, and on huge saves.

Each defect found in our own generator while fixing this has a test in `tests/` that keeps it from coming back.

## What it does

It builds the mesh from the map's real floor, for a 26 x 26 x 72 u body, leaves out what lies under the back of a terrain (a line going up meets nothing, the same line coming down is stopped), and saves it as a normal `maps/<map>.nav`. The generator flood-fills body positions from every spawn, every ground node of the map (read in the `.bsp`, because the game writes the `.ain` only after the first start; the `.ain` is read for a map whose file has no node), a lattice over the map, every up-facing face of the BSP, those of the brush entities that stay where they are (a catwalk made of a `func_brush`; only a face that is drawn and at least as wide as a body: no railing, no beam) and the tops of the static props (rocks, towers: they are in no face of the map; one that nothing leads to is kept only with a square of 52 u of floor); it joins the cells into rectangles, links them, prunes the links a body cannot walk, and leaves the 3D skybox and deep water out. It does not start from a floor that the map does not draw (`nodraw`), such as the slab that closes a map under its terrain: 60 % of the surface of the mesh on `gm_white_forest_valley`. A floor of this material hidden under a model keeps its mesh when one walks onto it from a visible floor, or when a spawn or a ground node is on it (a node under the terrain, high over it, does not count); reached in no such way, it gets none. A large one (more than 128 x 128 u) that is walked onto from the terrain is taken away all the same when nothing is drawn there and too few spawns or ground nodes stand on it: 4 900 of the 27 200 areas of `ep2_outland_10a` lay on such slabs. A terrain with this texture is no such floor: the game draws it all the same (the top of a heap in a tunnel of `d2_coast_11`). The top of a clip (the invisible blocks that only stop NPCs or players) is a floor when a real one is at most 40 u under it, as the ramps laid over steps; higher, it is a wall. A generator that works from the floor would otherwise mesh the miniature scenery of the 3D skybox: on `gm_construct` that was 90 % of its areas before the rule.

Once the floor is cut into rectangles, a pass cuts each one and its neighbours again and keeps the cut with the shorter borders. The reason is in the engine: a path has one point per border crossed, and at every tick the bot traces towards the points up to 300 u ahead, which is most of its CPU cost. On `gm_lakeview` (11 799 -> 8 229 areas before the tops of the props were added), following a long trip costs three times less CPU; on six maps the long trips take 4 % less time and as many bots arrive. The generation is about 10 % longer there and its memory peak higher. `navmeshng_navgen_borders 0` turns the pass off.

It does not claim to be free of bugs. Not everything is settled: whether the engine's jump-area removal bridges gaps with no trace is still open, and the assumed reverse links were read in the source but not verified at runtime.

It also makes the nav ladders (`CNavLadder`), from the `func_useableladder` entities of the map and from its ladder brushes (`func_ladder`, read in the BSP; the `func_simpleladder` of the Left 4 Dead maps too, on the side the map tells, or on the other one when nobody can stand there). Each one is joined both ways to the area at its foot and to the area at its top, and a floor that only a ladder reaches stays in the mesh. A ladder that begins too high to be climbed from the floor (64 to 200 u) is joined downwards only, when one gets on it from a floor beside its top (40 u at most) and lands under its foot. The live view draws it as long as the ladder of the map, with an arrow for the fall. A ladder with several floors along it gives one nav ladder from each floor to the next, even when its own two ends hang over nothing. A ladder under a locked door or hatch is kept, since somebody may open it, and so is one with a low thing (a dumpster) at its foot. A ladder with fewer than two usable floors is left out (a pool ladder whose foot is in deep water, for example). Two things to know when you write a NextBot: `PathFollower:Compute` with no cost function crosses no ladder at all, the engine's own included, so give it one that accepts them (the example of the wiki does); and the climb itself is up to the bot's code. The side one climbs from is read on the visible model of the ladder, not guessed from the walls around, and an invisible wall that only stops players counts as a wall. A `func_useableladder` with the spawnflag 1 gets no nav ladder: the game never lets anybody on it, it only tells the map that somebody touched it (the seat of the crane of `d2_coast_04`). One that the map has turned off (`StartDisabled`, or the input `Disable`) has its nav ladder, and the floor it leads to is in the mesh; while it is off, `GetBottomArea()` and `GetTopForwardArea()` of that nav ladder give no area, so no path goes over it, and it is drawn without its two lines. The inputs `Enable` and `Disable` are followed at once; a saved mesh always holds the ladder whole. One fixed to a sliding door (the lower ladder of a crane, that comes down) is placed where the open door holds it. A ladder that a script takes away is not followed. A saved mesh of ours whose ladders were made by an older version gets new ladders at the next start of its map, without a new generation (42 ms on `gm_lakeview`).

It treats as walls the entities a body cannot cross: `func_brush`, `func_wall`, the breakables that nobody can break, and the solid props the map itself fixed in place (`prop_dynamic`, a `prop_physics` the mapper froze, an ammo crate, a thumper, a headcrab canister that has landed before the map starts). A button is not one: it hangs on a wall, and no way across an area of `gm_chinatown3` meets one of its 257. On `rp_downtown_v4c_v2`, 108 of 7 258 links crossed one of them before this rule and none does now; on `gm_lakeview`, 463 of 48 904, and 23 are left. A door is not a wall, even locked: somebody may open it, and what to do in front of it is the NPC's affair (the game marks the floor of a locked `prop_door_rotating` as blocked, and this addon puts that mark back on a new mesh; for the other kinds of doors, see below). A sliding gate or a garage door made with a `func_movelinear` is a door too: the red that the game puts under it while it is closed is not made, or taken off. A train (`func_tracktrain`) is not: the floor under a car that stands there is red, and the game takes the red off by itself a few seconds after it has left. Props that players or scripts spawned, or that can move, are ignored, so they never end up in a saved mesh. The top of a fixed `prop_dynamic` (a boat, a car, a walkway) is a floor too, unless it has a name (the map may move it) or can break; a plank that lies is one even when it can break, because it is often the only way (`gm_chinatown3`). A frozen `prop_physics` that does not break is a wall only.

What a player can break and the map holds in place is no such wall: boards across a passage, the grate of an air duct, a `func_breakable` wall, a pane, a plank. The generator gives it two floors, the one of its place, as if it were gone, and the one of its top when a body can stand there; each has areas of its own. While it stands, the areas of its place are red (`CNavArea:MarkAsBlocked()`) and carry `NAV_MESH_TRANSIENT`; they keep their links, as behind a locked door, and the path search of the engine takes no red area. Once it is broken they are a way like any other, and the areas of its top turn red and lose their links: there is a hole. What only the map takes away follows the same rule, read in the outputs of the map: a `func_brush` or a `func_wall_toggle` that gets `Disable`, `Toggle` or `Kill`, a `func_lod` that gets `Kill`, a prop that gets `Break`, `EnableMotion`, `DisableCollision` or `Kill` (the walls that the antlion guards run through in `d2_prison_03`). A thing that a physgun or an input lets go counts as gone, and so does one that is frozen again more than 2 u from its place. The game tells when something breaks: no timer looks, and a map cleanup closes all of it again. A saved mesh holds every link, and nothing of the moment. Limits: a nav ladder that ends in such a place is not cut, a prop that a strong blow knocks loose without breaking it is not noticed, and a `func_breakable` that gives way under a body, or a `prop_dynamic` with a name, has no floor on its top. On `d1_canals_03` (194 such things) the mesh goes from 1 578 to 1 721 areas for 0.4 s more. `navmeshng_navbreak 0` makes them walls again.

The game reddens the floor of one kind of door only, a locked `prop_door_rotating`. This addon does it for the others (`func_door`, `func_door_rotating`, `func_movelinear`, `momentary_door`) while they are shut and nobody can open them by hand: locked, or opened by nothing but a button (a garage). One that opens at use, at a touch, or that a trigger opens for whoever comes near, is red only when it is locked. The engine has no way to say that an area belongs to a door: which areas, ladders and links lie in the place of each door when it is shut is noted when the mesh is ready. From then on the inputs that the door gets make this addon look, and look again while it moves; nothing runs otherwise. What closes depends on how the door lies. One that stands is in the way of who walks: its areas are red, their links stay. One that lies, a hatch, is walked over and under: the areas keep their colour, a nav ladder that goes through it leads nowhere (`GetBottomArea()` and `GetTopForwardArea()` give no area) and the links that go down its hole are cut, unless a part of the hole is free. One that lies at the height of the belt (the flap of a counter) is in the way of who walks, so it is red. In memory only: a save holds the whole mesh. Limits: a door carried by another thing (that of a lift) is not followed, nor is one that a Lua script moves without an input. One that is removed (the tool gun) leaves the way open. `navmeshng_navgate 0` turns it off.

A moving piece one can walk on (folding stairs, a drawbridge, a hatch: a `func_door_rotating`, or a `func_door` / `func_movelinear` / `momentary_door` that slides level, with the brushes it carries) always has its floor in the mesh, in the position where it leads from one floor to another, wherever it is during the generation. On `gm_lakeview`, the folding stairs of the basement make a path of 325 u where it was 5 020 u. **The mesh does not say whether the piece is in place now**: when it is folded away, a path still goes over the void. The addon that sends somebody there has to look, or mark the area with `CNavArea:MarkAsBlocked()` (the engine's paths then go round) and take the mark off with `MarkAsUnblocked()`. Lifts and trains get nothing. `navmeshng_navgen_walkways 0` turns it off.

A trapdoor one walks on while it is shut has an area of its own. When it opens, that area turns red, and from each area beside it a way down leads to the floor below, 200 u lower at most. The mesh itself has no such way, because the top was a floor there: it is made in memory, never in a saved mesh. What goes through a hatch, a ladder or a fall, follows one rule: closed while it is shut and nobody can open it by hand, open otherwise. A link of the mesh goes through it when the straight way down from the edge of the high area meets the door, or, where one walks on to the low area instead of falling (stairs that reach as high as the top), when the way to its middle does. A lift is no trapdoor.

Water that moves (`func_water_analog`: a room that floods; `d1_canals_03`) is not deep water for the generator: the floor and the ladders under it are in the mesh. While it stands more than `navmeshng_navgen_water_depth` (64 u) over an area, the links that lead into it are cut, the way down of a ladder too; those that lead out stay, and under water only the links that go towards the way out stay. So no path goes through the water, and a bot caught there gets out. These areas also carry `NAV_MESH_AVOID`. It is computed when the mesh is ready, after a map cleanup, and once a second from the input that moves the water until it stands still; it is in memory only, a save always holds the whole mesh. The areas are not marked "blocked": a bot inside would find no way out (23 of 25). The water of the map itself never moves. `navmeshng_navwater 0` turns it off.

The damage zones of the map (`trigger_hurt`: toxic water, a live cable; `d1_canals_05`) are cut out of the areas around them, along their real shape, whatever their size: a cable of 18 u has a small area of its own and does not mark the hall it hangs in. The body counted is that of a player (32 u wide), anywhere on the cells of the grid (13 u) and at the height where it stands on a slope: what is not marked does not hurt. So up to one cell of safe floor beside a danger is marked with it; in the live metal corridor of `d1_canals_05` the strip that stays free in the middle is 52 u wide on average, in one piece, and a player bot put on 212 places of it was hurt on none. While a zone is on, its areas carry `NAV_MESH_AVOID`, and `CNavArea:IsDamaging()` answers true for them (`MarkAsDamaging` does no damage, it only says so); an area under moving water has `NAV_MESH_AVOID` only, so a bot can tell the two apart. The marks are never in a saved mesh. `NAV_MESH_AVOID` is only an advice: the engine's own path cost does not read it. A NextBot has to give `PathFollower:Compute` a cost function that makes those areas dear; then, of 60 trips of `d1_canals_05` whose shortest way crosses a pool, 32 went round it, and the 28 others have no other way at all.

A zone of 200 damage a second or more kills: it gives half of that at the first touch, and a player has 100 health (crushers, pits, shield walls; `d2_prison_05`, `ep2_outland_06`). While it is on, the links that lead into its areas are cut and those that lead out stay, as for the water that moves. The map turns zones on and off, kills them and makes new ones: the game tells it, and the marks follow at the next tick; no timer looks. A zone that goes off keeps its marks 2 s more, because some go off when they hurt and on again a second later (the electric fence of `d1_town_01`). The place of a zone is the one it has when it is looked at: a cable that swings is not followed. Zones that heal, that only move things, that a filter keeps for somebody, or that a train, a door or a lift carries are left alone. `navmeshng_navhurt 0` turns it off.

The way of a train that kills is cut out in the same manner, and marked `NAV_MESH_AVOID` all the time: nothing follows where the train is. Rails are not looked for, most of them are only there for the look; the way is read in the chain of `path_track` of each `func_tracktrain` and `func_tanktrain`, as wide and as high as the train and the `trigger_hurt` it carries (128 u at least when its brush is a mere line). A train that kills is one that takes 100 health when it touches somebody (its own damage, unless one passes through it, or a `trigger_hurt` of 200 a second or more that it carries), that goes at 150 u/s or more, and whose way is at least 500 u long and mostly level. So lifts (10 to 120 u/s, or upright), garage doors and trams are none. These areas do not answer true to `IsDamaging()`. The default cost of a path knows nothing of `NAV_MESH_AVOID`: the code of the bot has to read it. `d1_trainstation_06`: 513 areas marked, 3 138 areas in all instead of 2 694. `navmeshng_navtrain 0` turns it off.

No hiding spot (`CNavArea:GetHidingSpots`) is put where a body touches a damage zone, on or off, nor on a floor that the moving water reaches between its lowest and its highest place. This one does not follow the state of the moment: the spots are computed once and saved with the mesh. A mesh that has spots already (the engine's, a restored backup) keeps them.

A `func_nav_avoid` or `func_nav_prefer` of the mapper makes the engine replace all the marks of the areas under it by its own (`NAV_MESH_FUNC_COST`), 0.2 to 0.4 s after any of these brushes is made, switched or removed, and nothing gives them back: with one brush over `d1_canals_05`, 905 areas lost their "avoid", "crouch" or "stairs". This addon looks at those areas for a second after each such event and puts the marks back in the frame they go, the ones of the mapper as well as ours; a mark of the moment still goes with its danger and is still in no save. `navmeshng_navgen_func_nav 0` turns it off.

The areas and links that no body can use (slivers, ledges as narrow as a railing but not the sill of a window, steep links into the scenery) are removed during the generation, so the saved `.nav` holds the result. On a mesh that is not ours, the same pass runs in memory each time one is loaded: at the start of the map, after `navmesh.Load()`, and after a generation that failed or was stopped.

Where the walls and the floors are is asked millions of times, and a trace costs more in the call from Lua to the engine than in the trace itself. So, at the start of a generation, the map file is read once (its brushes, terrain and static props) and most questions are answered from it, in Lua. In doubt (a prop that is touched, an entity, the edge of a terrain, a point outside the world) the engine is asked, as before: the mesh is the same. When the file cannot be read, the whole generation uses the engine and the console says why. So does a map too large for the memory (`gm_boreas` on the 32-bit game), and `navmeshng_navgen_entities 0`, where every entity stops a trace. `navmeshng_navgen_provider 0` always uses the engine. `tests/jobs/navprovider_job.lua` generates with both and compares the two meshes.

Players see one progress bar at the top of the screen while it builds, and one chat line at the end. Under it, a thinner bar shows how far the current step is (the sampling, the rooms...); it is not there while the server cannot know, for example during the save. When a mesh we made is built again only because the generator has a new version, an orange tag on the bar says so, with the old and the new version. Under the bar, a super admin reads where to turn the automatic generation off. The only menu is [a panel for super admins](#the-panel).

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
| `NAV_MESH_BLOCKED_LUA` | 65536 | somebody called `CNavArea:MarkAsBlocked()` | no | left to other addons. An area whose middle is in a wall is blocked by the same call, but this flag is taken off again: `IsBlocked()` stays true without it |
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

New ladders therefore cost no generation: they are put on the saved mesh, and only the rooms are computed again. No version noted means the oldest one. For the mesh, which takes minutes, a small update keeps the saved one and says so in the console; to rebuild it anyway, use "Generate now" in the panel, or `navmeshng_nav_prepare generate replace`, then, once it has ended, `navmeshng_nav_save confirm`.

Why it holds: the engine reads `garrysmod/maps` before the addons and the `.gma` files (measured on a dedicated server and in the game), so our file is the one loaded next time.

The engine also sizes its area lookup grid only when it loads a `.nav` ([issue 7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)): a mesh made from Lua on a map that had none is slow to query. And loading a finished mesh back freezes the server for a time that grows with the square of its areas ([issue 7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)). So, just before it creates the areas, NavMeshNG saves and loads a tiny `.nav` (two areas, at the corners of the mesh to come): the engine sizes its grid for the new mesh in about 2 ms, whatever its size (`navmesh.GetNavArea` 5.1 -> 0.16 us on 2 610 areas). The final mesh then replaces that file. With `navmeshng_navboot 0` a generation by hand skips this step: a server stopped in between would keep the tiny file for ever. The grid is then the one of the mesh that was loaded.

## Calls to the engine's generator

A gamemode or an addon that calls `navmesh.BeginGeneration()` gets this generator, and the mesh is saved as at map start. `navmesh.IsGenerating()` is true while it runs, or while the engine generates. The walkable seeds (`navmesh.AddWalkableSeed`) and `navmesh.SetPlayerSpawnName` are used as seeds. `navmesh.Load()` and `navmesh.Reset()` also update the hooks of [API.md](API.md). The console command `nav_generate` is still the engine's. `navmeshng_detour 0` leaves the library untouched. After a person has stopped a generation, the call is refused until the next map (the console says so).

## Indoors and outdoors

When a mesh is ready, the server works out which places are indoors: from points on the areas, rays go up: a place under a roof that is not the sky is indoors, a big hall included. The result is kept in `data/navmeshng_zones/<map>.dat` (about 8 KB on `gm_construct`), apart from the `.nav`, read back while the mesh and the map stay the same, and sent to the players. The method comes from [GryMod](https://github.com/ExtReMLapin/GryMod).

Only places with navmesh are in the map: nothing is guessed for the places around, so they count as outdoors.

For another addon, on the server and on the client: `NavMeshNG.Zones.IsIndoor(pos)`, a table read, no ray ([API.md](API.md)). A place the map does not know counts as outdoors.

## Rooms, openings and buildings

When a mesh is ready, the server works out the rooms of the level, in the background: 1 to 20 s of work on the seven maps tried on a dedicated server, more in a running game, where it takes a small part of each frame (70 s on `gm_everpine_mall`). It can use about 300 MB of Lua memory while it runs, 1.2 GB on a whole city (`rp_nycity`, 2.2 million cells, about 160 s on a dedicated server). It reads 4 million cells at most (1 million in a 32-bit game): on a larger map the rest has no rooms, and the console says so. The result is kept in `data/navmeshng_rooms/<map>.dat` and read back at the next map load. The mesh can be used meanwhile.

It scans every roofed place the mesh covers, on a 16 u grid, with traces. Doors count as closed, whatever they are doing. What nobody can break is a wall (the rule of the mesh); what breaks is not, nor what is attached to it, and a pane stops the feet, not the eyes. When a pane, a door or a wall of the map is gone at that moment, the result is used but not written: it is computed again after a map cleanup, or at the next start of the map. The places are then cut where they narrow: a door, a doorway, a lintel, the top of a flight of stairs. Rooms that a body can walk between, or drop between through a hole in the floor, are one building. Folding stairs, a drawbridge or a hatch count as a way, wherever they are at that moment, when the mesh goes over them. What cannot be walked to from a spawn, a door, an object or a soundscape of the map is left out, and so is the hollow under the terrain. The exception is a closed place whose floor and ceiling are painted (a sealed cellar, a floor without stairs): players see those by noclip or by teleport, so they are rooms, often in a building without a walkable exit. A strip where a player 32 u wide does not fit belongs to the room beside it. A place with a roof but few walls (an awning, a bridge, the ground under a house on piles) is no room; under a very high ceiling it takes more walls. A covered terrace or an outside stair stays a room of its house, and its open sides are neither windows nor ledges. The in/out map does not look at walls: all of these stay indoors there.

On the server, `NavMeshNG.Rooms.Where(ply:GetPos())` gives the building, the level and the room of a player; other calls list the buildings, their rooms, doors and windows. They are all in [API.md](API.md).

What to expect: on six maps, 85 of 88 rooms marked by hand are found as marked. Caves are cut more or less at random, a ribbed corridor is sometimes cut in two, a very thin window can be missed, and a ruin with no roof is not a room. Walls made of models need their content on the server: a map whose models are missing gives wrong rooms.

## The panel

Q menu, Utilities, NavMeshNG, "Settings and drawings", for super admins only. From the top:

- **the navmesh of this map**, a card with a colour: red (none, or not made by NavMeshNG), orange (made by an older version: generate it again), green (up to date), blue (at work, with the progress);
- **Generate now**: makes the mesh again and saves it, or stops the generation that runs (not in its last phases, once the old mesh is gone). A stop holds until the next map: another addon cannot start a generation meanwhile, only this button or `navmeshng_nav_prepare generate`;
- **the settings of the server**, kept from one start to the next: automatic generation, fast generation (off = engine raycasts only, slower, the same mesh), save, progress bar, in/out map, rooms, shockwave.

To play without any generation, untick "Generate automatically on new maps", or type `navmeshng_navboot 0` in the server console.

Below, it draws the live navmesh around you (distance, number of areas, height over the floor) and the in/out map (indoor boxes in red, outdoor in green, the one you stand in brighter, a line up to the roof, a text under the crosshair), and the rooms (a floor colour each), their openings (a frame coloured by kind) and the buildings (a box each). Each super admin switches their own drawings on, on their own screen: no `sv_cheats`, nothing changes for the others.

## The tool "Buildings and rooms"

In the tool gun, category NavMeshNG, for super admins. The screen of the tool gun is a menu: the buttons, what each one does now, and the list you go round, with a thin bar that says where you are in it.

- **Right click**: the next building, or the next room (with the run key: the previous one).
- **Reload**: into the rooms of the building, and back to the buildings.
- **Left click**: the building or the room you aim at.

Only the selection is drawn, through the walls too. When it is out of view, an arrow at the edge of the screen says where it is and how far. The clicks never fire the tool gun.

The buildings and the rooms are only a detection that other addons can use: **on its own it changes nothing in the game**. The tool is there to look at the result.

## Seeing the navmesh

One cheat switch draws the live navmesh (ours or the map's) around you: outlines and a faint fill for the areas (green; red when blocked, pink and crossed where the mark is "avoid", violet and hatched where one crouches, blue with treads on stairs, orange with a second frame beside a deep drop; a white symbol for each other flag; the panel has the legend of what there is on this map, once the mesh is finished and drawn, and an area with several marks shows them all), yellow lines for the links, and the nav ladders in white, with a line from each end to the area it is joined to. The part of a ladder of the map that no nav ladder covers, so no bot can use, is in grey: the whole of a ladder that leads to no floor, or what goes on 72 u or more past the nav ladder. A link one can take one way only is an arrow; so is the line from a ladder to a floor nobody can take it from. What changes in the mesh afterwards (the water that moves, a locked door, a repair, another addon) is sent by itself, only the areas and the ladders concerned: at once for the water, within a few seconds for the rest (4.7 s on `gm_lakeview`, 11 836 areas; about 1 ms of server time every 0.1 s, only while somebody draws). A super admin can also tick it in [the panel](#the-panel), without `sv_cheats`.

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

`navmeshng_navshow_refresh` (server console or an admin) sends the mesh again after a generation or a repair. With the switch at 0 nothing runs: no hook, no timer.

## The shockwave

When a generation has just put a mesh in memory (at map start, or with `navmeshng_nav_prepare generate`; a mesh restored from the cache counts) and all that is computed from it is done too (the save, the in/out map, the rooms), the server sends the whole mesh to every admin and the host of a listen server. Each client then plays a wave that spreads from the player's feet along the links of the mesh (it does not cross walls): an orange front whose outline trembles in red and cyan and that fades in ahead of itself, and a long cyan trail (1 500 u) that fades out behind it. Areas more than 10 000 u of path away, or with no path, are not shown. Nothing is synchronised between players, nothing stays on the screen afterwards, and a player who joins later does not see it.

| Convar / command | Default | |
|---|---|---|
| `navmeshng_navwave` | 1 | the switch (server); 0 = nothing is sent |
| `navmeshng_navwave_enable` | 1 | client side: 0 = ignore the shockwave on this client |
| `navmeshng_navwave_speed` | 1500 | client side: how fast the front spreads, in units a second (200 to 6000); read when a wave starts |
| `navmeshng_navwave_now` | | plays it now on the live mesh, with no generation (server console, rcon, host of a listen server; with `navmeshng_navboot_server_only 0` also an admin, for themself) |

It draws only the areas in the player's view (at most 500, the newest first): measured in game, 0.16 ms a frame on average on a 2 610-area mesh; an earlier version of the effect took 0.66 ms on average (2.95 ms at worst) on a 32 589-area mesh. The server reads the mesh over frames, not in one, then searches the paths over frames too, one player after the other.

## Limits

Early. The generator was measured on `gm_construct`, `gm_flatgrass`, `gm_lakeview` and a farm of other maps. The Lua build of a very large map can use several GB of memory; a cap refuses a build that would not fit. Replacing a huge navmesh is slow, once: on `gm_fork` (114 923 areas replaced by 142 911, dedicated server) it took about 20 minutes, with the server running slowly and freezes of up to 12 s; the engine's own save of that mesh takes 8 s. On a `gm_construct`-sized map it is about 10 s with no visible freeze.

## Tests

`tests/*.lua` are unit tests for a dedicated server (`lua_mount` this folder). On `gm_construct`, 1 324 pass and 26 are skipped because they need another addon or a map of their own (four or five cases of older files fail on other maps); the 32 cases of `tests/cl_zones_test.lua`, `tests/cl_navview_test.lua`, `tests/cl_rooms_test.lua` and `tests/cl_roomtool_test.lua` run on a game client (`realm` client). The real-map jobs and the 100-map test bench are in `tests/jobs/` and `tools/`; they have not been ported to this layout yet, except `tests/jobs/navladder_job.lua` (the ladders of the loaded map: joined, crossed by a path, climbed), `tests/jobs/navwater_job.lua` (the moving water of `d1_canals_03`) and `tests/jobs/navobstacle_job.lua` (the links that cross an entity, before and after the rule). `python -I tools/separation_lint.py` checks that only `lua/navmeshng/bridge.lua` names the soldier addon.
