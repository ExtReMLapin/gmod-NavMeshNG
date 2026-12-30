# What NavMeshNG does, and what it chooses not to do

1. [Bugs of the engine that are fixed](#bugs-of-the-engine-that-are-fixed)
2. [A mesh that follows the map](#a-mesh-that-follows-the-map): the engine has nothing of the kind
3. [Special cases of the generator](#special-cases-of-the-generator)
4. [Around the mesh](#around-the-mesh)
5. [Choices we stand by](#choices-we-stand-by): not bugs
6. [Not handled](#not-handled)

"Red" = blocked: the engine's path search does not go through. "Avoid" = a mark that tells the bot to go round. How each part works: [DETAILS.md](DETAILS.md). Every flag of an area: [the table](DETAILS.md#the-flags-of-an-area).

## Bugs of the engine that are fixed

| The engine | Here | Seen on |
|---|---|---|
| starts from the first player spawn only, refuses a map without one | starts from every spawn, NPC node, floor of the map and top of a prop | |
| makes strips a player does not fit in | every area and link is tested with a body 26 u wide, crouching allowed | `gm_construct` |
| assumes that one can walk back over a small drop | each way of a link is checked | |
| ignores the entities: links cross `func_brush` walls, fixed props, ammo crates | they are walls | `rp_downtown_v4c_v2`, `d1_canals_05` |
| links some stairs downwards only, leaves some touching areas without a link | both are right in our mesh, and repaired in memory in a mesh that is not ours | `gm_lakeview` |
| a mesh made from Lua is slow to search ([7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)), and loading it again freezes the server ([7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)) | neither happens | large maps |
| leaves the floor of an unlocked door or of a sliding gate red | the false red is taken off | `gm_late`, `ep2_outland_05` |
| forgets the red of a locked `prop_door_rotating` on a new mesh | put back | `gm_late` |
| `func_nav_avoid` and `func_nav_prefer` erase the other marks under them, and do nothing on a new mesh | both repaired, `func_nav_blocker` too | `d1_canals_05` |
| erases marks when it loads a mesh with stairs | the marks of the file are put back | `rp_downtown_v4c_v2` |

## A mesh that follows the map

The mesh is made once. Then it changes with the game, at once, and is right again after a map cleanup. None of these marks goes into a saved mesh.

| What moves | What the mesh does | Seen on |
|---|---|---|
| **water that rises or falls** | no path leads into a flooded floor; the ways out stay | `d1_canals_03` |
| **toxic water, a live cable** | areas of their own along the danger, "avoid" and "damaging" while it is on | `d1_canals_05`, `d1_town_01` |
| **a danger that kills at once** (crusher, pit) | no path leads in while it is on; the ways out stay | `d2_prison_05`, `ep2_outland_06` |
| **a train that kills** | its way is "avoid" all the time; lifts, garage doors and slow trams are none | `d1_trainstation_06`, `rp_industrial17_v1` |
| **boards, vent grates, panes, walls one can break** | red while they stand, open once broken or carried off | `d1_canals_03`, `gm_fugu_lawson` |
| **walls that only the map takes away** | the same | `d2_prison_03`, `ep2_outland_12` |
| **planks one can break** | a floor on top and one below; once broken, no path crosses the hole | `d1_canals_05` |
| **garage doors, sliding gates, locked doors** | the floor under them is red while nobody can open them by hand | `rp_downtown_v4c_v2`, `ep2_outland_05` |
| **a locked hatch** | the ladder or the drop through it is closed; the floors above and below stay open | `rp_downtown_v2` |
| **a trapdoor** | a floor while it is shut; open, it is red and one can drop through it | `gm_homeofphobia` |
| **ladders the map turns on or off** | in the mesh, used only while they are on | `d2_coast_04` |
| several of these in one place | the way opens when all of them allow it; the mapper's own marks are never taken off | |

A hook gives the areas that changed, so that a bot computes its path again: [API.md](API.md#a-path-that-is-no-longer-right).

## Special cases of the generator

| Case | What is done | Seen on |
|---|---|---|
| ladders | one from each floor to the next, on the right side, also under a hatch or over a dumpster | `gm_k9`, `rp_downtown_v2` |
| ladders one can only go down | joined downwards only | `gm_k9`, `d2_prison_01` |
| ladders nobody can use: a seat of a crane, a climbable fence with nothing to stand on | left out | `d2_coast_04`, `rp_city17_build210` |
| Left 4 Dead maps | their ladders, and the order of the files of Left 4 Dead 2 and Contagion | tried on a converted map only |
| tops of rocks, boats, towers, round pipes, catwalks made of an entity | they are floors | `gm_lakeview`, `d1_canals_01` |
| invisible floors that close a map from below | left out, unless one walks there or the mapper put NPC nodes there | `gm_white_forest_valley`, `d1_canals_03` |
| terrain | nothing under its back; one with the `nodraw` texture is a floor, the game draws it | `d2_coast_12`, `d2_coast_11` |
| low passages, down to 39 u | in the mesh, marked "crouch" | `gm_late`, `d2_prison_03` |
| stairs | the whole flight is marked; a ramp, a roof, a rock or a box is not | `gm_construct`, `gm_chinatown3` |
| jumps and falls | links up to 54 u high, 150 u across or 200 u down, one way when nobody comes back | `gm_construct` |
| window sills | linked, open or behind a pane | `gm_blighthouse_pr` |
| folding stairs, drawbridges | their floor is in the mesh, wherever they are at that moment | `gm_lakeview` |
| areas | large, with short borders: fewer points in a path, less CPU for each bot | `gm_lakeview` |
| hiding spots | the engine's rule, but none in a danger nor where water comes | `d1_canals_05` |
| no false marks | no "cliff" behind a railing, no "no jump" beside a steep bank, no area that floats beside a step | `gm_late`, `gm_homeofphobia` |

## Around the mesh

| | |
|---|---|
| Automatic | made when a map has no mesh of ours, or when the map was updated; the old file is copied first |
| Spread over frames | also on an empty server; a super admin can stop it, and it stays stopped |
| Marks and place names put by a person | carried to the new mesh |
| `navmesh.BeginGeneration()` | gives this mesh |
| Warnings in the console | a loaded mesh that does not fit the map; NextBots that waited for the first mesh and must be spawned again |
| Live view | a colour or a symbol for each mark, a legend, ladders drawn whole (grey where no bot can go); changes show by themselves |
| Indoors or outdoors, buildings and rooms | for other addons: [API.md](API.md) |

## Choices we stand by

They can look like bugs. They are not.

| Choice | Why |
|---|---|
| **Any other navmesh is replaced**, also one shipped with the map | one rule for every map. The old file is copied first; `navmeshng_nav_save confirm` keeps a mesh made by hand, `navmeshng_navboot 0` stops all of it |
| **A new version makes each mesh again, once** | otherwise the fixes would never reach a server that already has a mesh |
| **Made for a player's body** | a NextBot smaller than that gets no area where only it would fit |
| **No mesh under still water** deeper than 64 u | a NextBot does not swim: it would walk on the bottom |
| **A door is never a wall**, even locked | somebody may open it. Red only while it is shut and nobody can open it by hand |
| **What is red keeps its links** | the bot sees something to open or to break, not the end of the map |
| **Water that rises is not red** | a bot caught in it would find no way out |
| **A danger is "avoid", not closed**, unless it kills at once | it is sometimes the only way |
| **A bot may ignore "avoid"** | the default path cost of the engine does not read it: [what a bot has to do](API.md#for-the-authors-of-bots) |
| **No floor on a prop that can move**, nor on what players spawn | the mesh would be wrong a moment later |
| **Links over a drop are kept**, even a deep one | the mesh gives the way, the bot decides |
| **Roofs and closed places are meshed** when they are larger than 52 x 52 u | nearly all are real floors, reached by a teleport or a script |
| **An invisible wall for players only does not stop the mesh** | the mesh is for NPCs, as the engine's |
| **Any roof counts as indoors**, however high | hangars and halls must count |

## Not handled

| Case | |
|---|---|
| lifts, moving platforms, teleporters | the mesh does not follow them; the platform of `ep2_outland_03` stays red once it is back up |
| folding stairs | a path crosses them even while they are folded away (`gm_lakeview`) |
| which button opens what | nothing tells a bot |
| an invisible wall for NPCs that the map takes away later (`d1_canals_07`) | left as it is |
| the command `nav_generate` | still the engine's generator: Lua cannot replace a command of the engine |
