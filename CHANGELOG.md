# Changelog

What changes for a user, release after release.

## Not released yet

Since the Workshop release of 2026-12-28. Each map makes its navmesh again, once, at its next start.

**The mesh now follows the map while you play**

- What one can break (boards, grates, panes, walls, planks) is no longer a wall for good: the way is closed while it stands and opens when it breaks.
- Garage doors, sliding gates and locked doors: closed while they are shut and nobody can open them by hand. A locked hatch closes its ladder; an open trapdoor is a hole one can drop through.
- Water that rises: no path leads into it, and a bot caught there finds the way out.
- Toxic water, live cables, the way of a train that kills: marked "avoid". No path leads into what kills at once.
- Ladders that the map turns on or off.

**A better mesh**

- Larger areas, so fewer of them on most maps (`gm_construct`: 1 480 instead of 2 572) and fewer links: following a long trip costs a bot less CPU, three times less on `gm_lakeview`.
- Tops of rocks, boats, pipes and catwalks are floors.
- Nothing left under the terrain, in the 3D skybox, nor on the invisible floors that close a map from below.
- More ladders, one nav ladder for each floor along them, and ladders one can only go down (`gm_k9`: 11 instead of 4).
- Lower passages (39 u instead of 43), window sills, stairs marked over the whole flight and no longer on ramps and rocks.
- The marks that the engine loses (locked doors, `func_nav_avoid`, the marks of a saved file) are put back, and its false red under open doors is taken off.

**In the game**

- The drawing of the navmesh has a colour or a symbol for each mark, a legend, the ladders, arrows for the one-way links, and it follows the changes by itself without stutter.
- The progress bar shows the current step, and says when a mesh is made again because of a new version.
- A generation that you stop stays stopped until the next map.

**Generation time**: about the same as before, for much more work. On seven maps, from a third faster (`d1_canals_05`, `rp_downtown_v2`) to a fifth slower (`gm_chinatown3`).

**For the authors of addons**

- New hook `NavMeshNG_AreasChanged(areas)`: compute the paths that cross them again.
- What a bot has to read (red, "avoid", damage, ladders) is explained in [API.md](API.md#for-the-authors-of-bots).
- `NavMeshNG_MeshReady` no longer has the source `shipped`.

**Settings**

- New, all on: `navmeshng_navbreak`, `navmeshng_navgate`, `navmeshng_navwater`, `navmeshng_navhurt`, `navmeshng_navtrain`, `navmeshng_navgen_borders`, `navmeshng_navgen_provider`.
- Gone: `navmeshng_fallback_generate`, `navmeshng_navgen_gma_scan`, `navmeshng_navgen_shipped`, `navmeshng_navnote_keep`.
