# Why this addon: what it fixes, and the special cases it handles

One line per thing. How each works, its limits and its measurements: [DETAILS.md](DETAILS.md). Every fix and every special case is added here in the commit that makes it.

## Bugs of the engine's navmesh

| The engine | Here |
|---|---|
| starts from the first player spawn only, and refuses a map that has none | starts from every spawn, every NPC node, the floors of the map and the tops of the props |
| makes strips that a player-sized body does not fit in, and nothing says so | every area and link is for a body of 26 u, crouching allowed |
| assumes that one can walk back over a small drop, without a check | each way of a link is checked |
| the lookup grid keeps its size when a mesh is made from Lua: slow searches ([issue 7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)) | the grid is made for the new mesh |
| loading a finished mesh again freezes the server on a large map ([issue 7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)) | the mesh is put in memory without loading it again |
| takes the window of a door for a wall: a red area under an unlocked door, at map load and after a cleanup | the red is taken off |
| takes a sliding gate (`func_movelinear`) for a wall while it is closed: a red area, no path through (`ep2_outland_05`, `ep1_c17_00`, `ep2_outland_03`) | a door like any other: no wall, and red only while it is shut and nobody can open it by hand |
| a locked `prop_door_rotating` is marked blocked only when its lock turns or after a cleanup | marked on a new mesh and at map load too; every change of it is told to the other addons and to the live view at once. A board that breaks before the door leaves the red of the door |
| a `func_nav_avoid` or `func_nav_prefer` takes every other mark (crouch, stairs, avoid...) off the areas under it, each time one is made, switched or removed | put back in the same frame; a `func_nav_blocker` that shares its place with one keeps its red too |
| tests the stairs again each time it loads a saved mesh: a stair area it does not find loses its mark, one it finds loses every other mark (crouch, precise, cliff, those of a person). `rp_downtown_v4c_v2`: 68 areas | the marks of the file are put back, at map load and after `navmesh.Load()`, and before a new mesh takes over those of a person |
| `navmesh.BeginGeneration()` gives the engine's mesh | gives this one |

## What the engine's generator forgets

| Case | What is done | Seen on |
|---|---|---|
| ladders: wrong side, too high to reach, several floors, under a locked hatch, over a dumpster | one nav ladder from each floor to the next, joined at both ends, at its full height even behind an invisible brush | `rp_downtown_v2`, `d1_trainstation_02` |
| low passages | in the mesh, marked "crouch" | |
| stairs | each area on a flight is marked, also one that lies aslant over several treads, read on the real floor; a smooth slope, a roof with a rim, a rock or a box is not one: the steps make at least half of the climb | `gm_construct`: 37 areas, 4 before; `gm_chinatown3`, `gm_white_forest_valley` |
| drops and gaps | links to jump over or fall, one way when nobody comes back | `gm_construct` |
| thin strips along the borders | large areas, cut again for shorter borders: fewer points in a path | `gm_lakeview` |
| deep water, the 3D skybox | left out | |

## Tricks of the mappers

| Trick | What is done | Seen on |
|---|---|---|
| **toxic water, a live cable** (`trigger_hurt`) | areas of their own, cut along the danger (every place where the body of a player is hurt), marked "avoid" and "damaging" while it is on; the marks follow each on and off of the map at once | `d1_canals_05`, `d1_town_01` |
| **the way of a train that kills**: a train that passes now and then, those of Half-Life 2 | areas of their own, as wide as the train, marked "avoid" all the time, whether it is there or not; one crosses them when there is no other way. A lift, a garage door or a slow tram, made with the same entity, is none | `d1_trainstation_06`, `d1_canals_01`, `d2_coast_08`, `rp_industrial17_v1` |
| **a danger that kills at once** (a crusher, a pit, 200 damage a second or more) | no path leads in while it is on, and the ways out stay | `d2_prison_05`, `ep2_outland_06` |
| **water that rises or falls** | the floor under it is in the mesh; while it is covered no path leads in, and the ways out stay | `d1_canals_03` |
| a hiding spot in one of these two dangers, where the engine puts them too | none there, whatever the state of the danger: toxic water that is off comes back, a dry floor gets flooded | `d1_canals_05`: 203 of 1 250 spots; `d1_canals_03`: 67 of 763 |
| invisible floors that close a map under its terrain | no mesh, except where one really walks | `gm_white_forest_valley` |
| an invisible floor where the mapper put NPC nodes | in the mesh, from the first start of the map: the nodes are read in the map file, not only in the `.ain` that the game writes later | `d1_canals_03`: 44 areas more at a first start |
| a terrain with the invisible texture (`nodraw`) | a floor like any other: the game draws it all the same | `d2_coast_11`: a heap in a tunnel, bare before |
| walls made of entities: `func_brush`, props fixed in place, what nobody can break | the way is closed | `rp_downtown_v4c_v2` |
| **what a player can break and the map holds in place**: boards across a passage, the grate of an air duct, a wall, a pane | the way behind it is in the mesh. While it stands the place is red (blocked) and no path goes through; its links stay, so that a bot sees something to break and not the end of the mesh. The way opens as soon as it is broken, also by a bullet, which tells no addon that it broke a pane (`gm_fugu_lawson`), and closes again after a map cleanup | `d1_canals_03`, `d1_canals_01`, `gm_lakeview` |
| **several of these in one place**: a hatch behind boards, a toxic pool that floods | each closes and marks for itself: a way is open once all of them let one through, "avoid" is gone once the last of them is; the mapper's own "avoid" is never taken off | |
| **what only the map takes away**: the wall an antlion guard runs through, a `func_brush` that a script switches off or removes | the same: the way is there from the start, red, and opens at that moment | `d2_prison_03`, `d2_prison_05`, `d3_c17_12` |
| **planks one walks on and can break** | their top is a floor, and so is what lies under them. Once they are gone, no path goes over the hole. Over a toxic pool, their top is no danger | `d1_canals_05`, `d1_canals_03` |
| a board somebody takes with a physgun and freezes elsewhere | the place it was taken from is a way; put back there, it closes it again | `d1_canals_03` |
| a building made of `func_lod` that the scenario takes away | no wall: red while it stands, a way once it is gone | `ep2_outland_12` |
| things that stand on the ground for good: an ammo crate, a thumper, a headcrab canister that is there from the start | the mesh goes round them; a canister that falls later is no wall | `d1_canals_05`, `gm_white_forest_valley` |
| a catwalk or a floor that is a brush entity (`func_brush`, `func_wall`, `func_lod`), cut off from the rest | its top is a floor of the mesh, as the floors of the map are; not an invisible one, a railing nor a beam | `d1_canals_01`, `d2_coast_04` |
| doors, even locked | never a wall: somebody may open it | `gm_late` |
| **a garage door that a button alone opens, a sliding door that is locked** | the way is there, red while the door is shut, and open as soon as the door moves or is unlocked, also for a door that the map starts open. The floor under each door is an area of its own, so that only it turns red (`ep2_outland_05`). The game does it by itself for one kind of door only, the locked `prop_door_rotating` | `rp_downtown_v4c_v2`, `rp_littletown`, `d2_coast_10`, `d2_prison_07` |
| a door that stands open while the mesh is made | its doorway has an area of its own all the same, at the place of the shut door: only that area turns red when it shuts | `d2_coast_10`, `gm_lakeview` |
| **a locked hatch**: a door that lies | the floors above and below keep their colour, the way between them is closed: the ladder under it leads nowhere, and nobody drops through its hole. Unlocked, all of it is back at once | `rp_downtown_v2` |
| **a trapdoor under the feet** (`func_door_rotating`, or a floor that slides away) | its top is an area of its own: shut, one walks over it; open, it is red, and a way down leads from its edges to the floor below when one survives the fall (200 u). One rule with the ladder of a locked hatch: nothing goes through while it is shut and nobody can open it, nor on to stairs under it that reach as high as its top | `gm_homeofphobia` |
| **ladders that the map turns on later** (`StartDisabled`), or off | the ladder and the floors it leads to are in the mesh; no path goes over it while it is off. The one that comes down with a sliding door is placed where the open door holds it | `d2_coast_04`, `d1_eli_02` |
| a ladder one can only go down | joined downwards, drawn where the ladder is, with an arrow for the fall | `gm_k9`, `d2_prison_01` |
| a fence made of the climbable material of the game (`metalfence004a`) with nothing to stand on beside it | no nav ladder | `rp_city17_build210`, `d2_prison_02` |
| fake ladders (spawnflag 1: the seat of a crane) | no nav ladder: nobody can get on it | `d2_coast_04` |
| ladders of the Left 4 Dead maps (`func_simpleladder`) | a nav ladder like the others, on the side the map tells | no such map here: `gm_construct` with its ladder changed into one |
| maps of Left 4 Dead 2 and Contagion, whose file has its header in another order | read like the others (the server froze for minutes before); a header in no known order is refused: the engine's traces are used and the console says so | no such map here: the file of `gm_construct` read in that order |
| folding stairs, drawbridges, hatches | their floor is in the mesh, wherever they are during the generation | `gm_lakeview` |
| a floor left under the terrain (the concrete of a canal under its earth) | no mesh: a terrain has one side, what is under its back is the inside of the scenery. A tunnel with a roof of its own keeps its mesh | `d2_coast_12`: 16 448 areas before, 11 666 now |
| railings along a drop, whose bar is over the knee | no "cliff" mark: the whole body is pushed over the edge, and it must fall | `gm_late` |
| **the sill of a window**, open or behind a pane one breaks | linked from both sides: it is as narrow as a railing, but one goes through the wall there | `gm_blighthouse_pr`, `rp_city17_build210` |
| a floor with a step along two of its sides (a door sill, a platform) | lies on the floor: it does not float over all the room to clear the edges of the steps | `gm_homeofphobia` |
| round pipes | their top is a floor, although each of its faces is only 4 u wide | `d1_canals_05` |
| rocks, boats, towers, planks made of props | their top is a floor | |
| a bank too steep to walk on along a floor | no false "no jump" where the edge of the floor passes under its foot | `d1_canals_12` |
| `func_nav_avoid`, `func_nav_prefer`, `func_nav_blocker` of the mapper | their marks are put back on the new mesh | |

## Around the mesh

| | |
|---|---|
| marks of the moment (locked door, flooded floor, danger, ladder turned off) | never in a saved mesh |
| a mesh that is replaced | the marks a person put on it are kept; the "no jump" and "precise" of an older mesh of ours are not, even when its `.nav` was copied from another server (`gm_lakeview`: 23 false marks) |
| a map cleanup | the marks of the water, of the dangers, of what one can break, of the doors and of the ladders are right again a moment later |
| the live view | each mark has its colour or its symbol; what changes in the mesh shows by itself |
| the flags of an area (`NAV_MESH_...`) | each one of the game: what it means, whether it is set here and when: [the table](DETAILS.md#the-flags-of-an-area) |
| a ladder that goes on past what a bot can use, or leads to no floor | drawn whole in the live view: white for the nav ladder, grey for the rest (`d1_canals_03`, `d1_canals_05`) |
| other addons | indoors / outdoors, buildings and rooms, hooks ([API.md](API.md)) |
| a wall of the map (a `func_brush`, a fixed prop) removed before the rooms are computed | the rooms are used but not kept: the hole does not stay in the file | `d1_canals_05` |
| NextBots that were there before the first mesh of the map: many look once for a mesh, and never move | the line that says the mesh is ready says to spawn them again, only when there is one | |
| a bot on its way when a passage closes | a hook gives the areas that changed: it computes its path again only when one of them is on it ([API.md](API.md#a-path-that-is-no-longer-right)) |
| a generation that a super admin stops | it stays stopped until the next map or until a person asks again: another addon that wants a mesh does not start it again |

## Known, and not handled

| Case | Why |
|---|---|
| lifts, moving walkways | the mesh does not follow them yet |
| an invisible wall for NPCs only, taken away later by the map (`d1_canals_07`) | a trick of one map: left as it is |
