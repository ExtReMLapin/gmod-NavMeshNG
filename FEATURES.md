# What NavMeshNG does, and what it chooses not to do

1. [Words and colours](#words-and-colours)
2. [Bugs of the engine that are fixed](#bugs-of-the-engine-that-are-fixed)
3. [A mesh that follows the map](#a-mesh-that-follows-the-map): the engine has nothing of the kind
4. [Special cases of the generator](#special-cases-of-the-generator)
5. [Around the mesh](#around-the-mesh)
6. [Choices we stand by](#choices-we-stand-by): not bugs
7. [Not handled](#not-handled)

## Words and colours

Area = a flat piece of floor where a bot can walk. Link = a passage from one area to the next. u = the unit of the game: a player is 72 u tall.

A bot reads these two, the game itself shows nothing: **the colours below exist only in the drawing of the navmesh**, which a super admin turns on in Q menu > Utilities > NavMeshNG.

| | | | |
|---|---|---|---|
| ![green](images/key/walk.svg) | bots walk here | ![red](images/key/blocked.svg) | **blocked**: bots do not go through for now |
| ![pink](images/key/avoid.svg) | **"avoid"**: dangerous, better go round | ![violet](images/key/crouch.svg) | one has to crouch |
| ![blue](images/key/stairs.svg) | stairs | ![orange](images/key/drop.svg) | beside a deep drop |
| ![yellow line](images/key/link.svg) | a link, both ways | ![yellow arrow](images/key/oneway.svg) | a link, one way only |
| ![white ladder](images/key/ladder.svg) | a ladder (grey: the part no bot can use) | | |

Three things that look alike:

- **blocked**: bots do not go in, but the navmesh still knows that there is a way (a door to open, a grate to break);
- **no way in, only out**: a flooded floor, a danger that kills at once. A bot caught inside can leave;
- **"avoid"**: an advice. The bot has to look at it: [what its code must do](CONTRACT.md#ask-for-a-path).

How each part works: [DETAILS.md](DETAILS.md). Every flag of an area: [the table](DETAILS.md#the-flags-of-an-area).

## Bugs of the engine that are fixed

| The engine | Here | Seen on |
|---|---|---|
| starts from the first player spawn only, refuses a map without one | starts from every spawn, NPC node, floor of the map and top of a prop | |
| puts areas in gaps where a player gets stuck | every area and link is tested with a body 26 u wide, crouching allowed | `gm_construct` |
| assumes that one can climb back up a ledge one dropped from | going down and coming back are tested one by one | |
| ignores the entities: links cross `func_brush` walls, fixed props, ammo crates | they are walls | `rp_downtown_v4c_v2`, `d1_canals_05` |
| links some stairs downwards only, leaves some touching areas without a link | both are right in our mesh, and repaired in memory in a mesh that is not ours | `gm_lakeview` |
| a mesh made from Lua is slow to search ([7196](https://github.com/Facepunch/garrysmod-issues/issues/7196)), and loading it again freezes the server ([7201](https://github.com/Facepunch/garrysmod-issues/issues/7201)) | neither happens | large maps |
| keeps bots out of a door that is not locked, or of an open sliding gate | they go through | `gm_late`, `ep2_outland_05` |
| forgets, on a new mesh, that a locked door is blocked (`prop_door_rotating`) | it is blocked again | `gm_late` |
| `func_nav_avoid` and `func_nav_prefer` erase the other marks under them, and do nothing on a new mesh | both repaired, `func_nav_blocker` too | `d1_canals_05` |
| works out once which areas are under water, when it reads the file: never on a new mesh, never again when the water moves | `CNavArea:IsUnderwater()` looks at the water as it is now | `d1_canals_03` |
| erases marks when it loads a mesh with stairs | the marks of the file are put back | `rp_downtown_v4c_v2` |

## A mesh that follows the map

The mesh is made once. Then it changes with the game, at once, and is right again after a map cleanup. None of these marks goes into a saved mesh.

| What moves | What the bots do | Seen on |
|---|---|---|
| **water that rises or falls** | they do not go into a flooded floor; one caught there finds the way out | `d1_canals_03` |
| **toxic water, a live cable** | while it is on, the floor that hurts is "avoid", and only that floor: the safe floor beside it is an area of its own | `d1_canals_05`, `d1_town_01` |
| **a danger that kills at once** (crusher, pit) | they never go in while it is on; one who is inside can leave | `d2_prison_05`, `ep2_outland_06` |
| **a train that kills** | its track is "avoid" all the time. Lifts, garage doors and slow trams do not count as such trains | `d1_trainstation_06`, `rp_industrial17_v1` |
| **boards, vent grates, panes, walls one can break** | they do not go through while it stands; they do once it is broken or taken away | `d1_canals_03`, `gm_fugu_lawson` |
| **a grate that is only wedged in its hole** (the mapper did not freeze it) | the same: thin, held by a wall on both sides, it shuts the way until it breaks. One that lies about or leans against a wall shuts nothing | `gm_born`, `zs_backrooms` |
| **walls that an event of the map takes away** | the same | `d2_prison_03`, `ep2_outland_12` |
| **planks one can break** | they walk on it, and under it; once it is broken, they no longer cross the hole | `d1_canals_05` |
| **garage doors, sliding gates, locked doors** | they do not go through while it is shut and nobody can open it by hand (locked, or worked by a button); they do as soon as it opens | `rp_downtown_v4c_v2`, `ep2_outland_05` |
| **a locked hatch** (a door in a floor or a ceiling) | they do not take the ladder that goes through it, but still walk above and below | `rp_downtown_v2` |
| **a trapdoor** | shut, they walk over it; open, they no longer cross it, but can drop to the floor below | `gm_homeofphobia` |
| **ladders the map turns on or off** | they use one only while it is on | `d2_coast_04` |
| several of these in one place (a locked door in a flooded room) | the way opens when all of them are over; the mapper's own marks are never taken off | |

A hook gives the areas that changed, so that a bot computes its path again. What the code of a bot sees in each of these cases: [CONTRACT.md](CONTRACT.md#thing-by-thing).

## Special cases of the generator

| Case | What is done | Seen on |
|---|---|---|
| ladders | one from each floor to the next, on the right side, also under a hatch or over a dumpster | `gm_k9`, `rp_downtown_v2` |
| ladders that lean, or that are not in line with the grid | the ladder of the navmesh leans and turns with them | `zs_backrooms`, `gm_ethereal_forest`, `rp_apocalypse` |
| ladders one can only go down | bots go down, never up | `gm_k9`, `d2_prison_01` |
| ladders nobody can use: a seat of a crane, a climbable fence with nothing to stand on | left out | `d2_coast_04`, `rp_city17_build210` |
| Left 4 Dead maps | their ladders, and the order of the files of Left 4 Dead 2 and Contagion | tried on a converted map only |
| tops of rocks, boats, towers, round pipes, catwalks made of an entity | they are floors | `gm_lakeview`, `d1_canals_01` |
| invisible floors that close a map from below | left out, unless one walks there or the mapper put NPC nodes there | `gm_white_forest_valley`, `d1_canals_03` |
| terrain | no mesh under the ground; one with the `nodraw` texture is a floor, the game draws it | `d2_coast_12`, `d2_coast_11` |
| low passages, down to 39 u | in the mesh, marked "crouch" | `gm_late`, `d2_prison_03` |
| stairs | the whole flight is marked; a ramp, a roof, a rock, a box or a kerb beside a gutter is not | `gm_construct`, `gm_chinatown3`, `rp_downtown_re` |
| straight stairs with high steps | one area over the whole flight, not one every two steps. Stairs that turn keep theirs | `zs_backrooms`, `gm_construct` |
| jumps and falls | links up to 54 u high, 150 u across or 200 u down, one way when nobody comes back | `gm_construct` |
| window sills | linked, open or behind a pane | `gm_blighthouse_pr` |
| folding stairs, drawbridges | their floor is in the mesh, wherever they are at that moment | `gm_lakeview` |
| areas | large, with short borders: fewer points in a path, less CPU for each bot | `gm_lakeview` |
| hiding spots | the engine's rule, but none in a danger nor where water comes | `d1_canals_05` |
| no false marks | an edge with a railing is not marked as a deep drop, and no area floats beside a step | `gm_late`, `gm_homeofphobia` |

## Around the mesh

| | |
|---|---|
| Automatic | made when a map has no mesh of ours, or when the map was updated; the old file is copied first |
| Spread over frames | also on an empty server; a super admin can stop it, and it stays stopped |
| Marks and place names put by a person | carried to the new mesh |
| `navmesh.BeginGeneration()` | gives this mesh |
| Warnings in the console | a loaded mesh that does not fit the map; NextBots that waited for the first mesh and must be spawned again |
| Live view | [the colours above](#words-and-colours), and what changes shows by itself |
| Before / after | a tool of the tool gun draws the navmesh that came with the map, then ours, to compare them. Nothing is written, and the game keeps the one it has |
| Indoors or outdoors, buildings and rooms | for other addons: [API.md](API.md) |

## Choices we stand by

They can look like bugs. They are not.

| Choice | Why |
|---|---|
| **Any other navmesh is replaced**, also one shipped with the map | one rule for every map. The old file is copied first; `navmeshng_nav_save confirm` keeps a mesh made by hand, `navmeshng_navboot 0` stops all of it, the search of the rooms too |
| **A new version makes each mesh again, once** | otherwise the fixes would never reach a server that already has a mesh |
| **Made for a player's body** | a NextBot smaller than that gets no area where only it would fit |
| **No mesh at the bottom of a lake or a pool**, deeper than 64 u | a NextBot does not swim: it would walk on the bottom. Water that rises and falls is another matter, see above |
| **A door is never a wall**, even locked | it is blocked while nobody can open it by hand, not erased: the navmesh goes on behind it |
| **What is blocked keeps its links** | the bot sees something to open or to break, not the end of the map |
| **A flooded floor is not blocked** | bots do not go in, but one caught there must be able to leave |
| **A danger is "avoid", not closed**, unless it kills at once | it is sometimes the only way |
| **A bot may ignore "avoid"** | the default path cost of the engine does not read it: [what a bot has to do](CONTRACT.md#ask-for-a-path) |
| **No floor on a prop that can move**, nor on what players spawn | the mesh would be wrong a moment later |
| **Links over a drop are kept**, even a deep one | the mesh gives the way, the bot decides |
| **Roofs and closed places are meshed** when they are larger than 52 x 52 u | nearly all are real floors, reached by a teleport or a script |
| **An invisible wall for players only does not stop the mesh** | the mesh is for bots, and they walk through it |
| **Any roof counts as indoors**, however high | hangars and halls must count |

## Not handled

| Case | |
|---|---|
| lifts, moving platforms, teleporters | the mesh does not follow them; the platform of `ep2_outland_03` stays blocked once it is back up |
| folding stairs | a path crosses them even while they are folded away (`gm_lakeview`) |
| which button opens what | nothing tells a bot |
| a path through what the bot could open or break | the path search of the game never gives one: [CONTRACT.md](CONTRACT.md#search-the-way-yourself) |
| an invisible wall for NPCs that the map takes away later (`d1_canals_07`) | left as it is |
| the command `nav_generate` | still the engine's generator: Lua cannot replace a command of the engine |
