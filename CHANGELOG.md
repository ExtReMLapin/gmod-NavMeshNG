# Changelog

What changes for a user, release after release.

## Not released yet

- `CNavArea:IsUnderwater()` tells the truth: on a new navmesh at once (the game answered false everywhere until the next start of the map), and when the water rises or goes down.

## 2026-12-30, second release

The navmeshes are kept: nothing is made again.

**For the authors of addons**

- [CONTRACT.md](CONTRACT.md), new: what each thing of a map becomes in the navmesh, how the code of a bot reads it, and what the path search of the game does with it. It needs no call of this addon.
- After a map cleanup, `NavMeshNG_AreasChanged` also gives the areas that are open again (a door that was locked meanwhile, water that is gone). It also tells when only `IsDamaging()` changes.

## 2026-12-30

Since the Workshop release of 2026-12-28. Each map makes its navmesh again, once, at its next start.

**The mesh now follows the map while you play**

- What one can break (boards, grates, windows, walls, planks) is no longer a wall for ever: the way is closed while it stands and opens when it breaks. A grate that the mapper only wedged in its hole counts too.
- Bots no longer go through a garage door, a sliding gate or a locked door that nobody can open by hand, until it opens. Nor up a ladder under a locked hatch. They walk over a shut trapdoor; when it opens, they go round the hole or drop through it.
- Water that rises: no path leads into it, and a bot caught there finds the way out.
- Toxic water, live cables, the way of a train that kills: marked "avoid". No path leads into what kills at once.
- Ladders that the map turns on or off are used only while they are on.

**A better mesh**

- Larger areas, so fewer of them on most maps (`gm_construct`: 1 454 instead of 2 572) and fewer links: following a long trip costs a bot less CPU, three times less on `gm_lakeview`.
- Tops of rocks, boats, pipes and catwalks are floors.
- No more useless areas under the terrain, in the 3D skybox, nor on the invisible floors that close a map from below.
- More ladders, which bots can leave at each floor along them, ladders one can only go down (`gm_k9`: 11 instead of 4), and ladders that lean.
- Lower passages (39 u high instead of 43; a player is 72 u tall), window sills, stairs marked over the whole flight and no longer on ramps and rocks, a straight flight in one area.
- The marks that the engine loses (locked doors, `func_nav_avoid`, the marks of a saved file) are put back, and the open doors that it kept blocked are free again.

**In the game**

- The drawing of the navmesh has a colour or a symbol for each mark, a legend, the ladders, arrows for the one-way links, and it follows the changes by itself without stutter.
- New tool of the tool gun, "Compare navmeshes": the navmesh that came with the map, then ours, with a left and a right click.
- The progress bar shows the current step, and says when a mesh is made again because of a new version.
- A generation that you stop stays stopped until the next map.
- "Generate automatically on new maps" off now means that nothing is computed when a map starts, neither the in/out map nor the rooms. They come with "Generate now", or with a click of the tool "Buildings and rooms".

**Generation time**: about the same as before, for much more work. On seven maps, from a third faster (`d1_canals_05`, `rp_downtown_v2`) to a fifth slower (`gm_chinatown3`).

**For the authors of addons**

- New hook `NavMeshNG_AreasChanged(areas)`: compute the paths that cross them again.
- What the code of a bot has to look at (blocked, "avoid", damage, ladders) is explained in [API.md](API.md#for-the-authors-of-bots).

**Settings**

- New, all on: `navmeshng_navbreak`, `navmeshng_navgate`, `navmeshng_navwater`, `navmeshng_navhurt`, `navmeshng_navtrain`, `navmeshng_navgen_borders`, `navmeshng_navgen_provider`.
- Gone: `navmeshng_fallback_generate`, `navmeshng_navgen_gma_scan`, `navmeshng_navgen_shipped`, `navmeshng_navnote_keep`.
