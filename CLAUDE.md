# NavMeshNG: rules for every session and agent of this repository

One product: the navmesh generator for Garry's Mod (global `NavMeshNG`, prefix `navmeshng_`), with the fixes of the Source engine's navmesh bugs (see README.md).
Soldier options (gaze, patrol, squads, patrol zones...) are never part of it. This addon needs nothing of the soldier addon.

- The ONLY file that names the soldier addon is `lua/navmeshng/bridge.lua` (through the table `NavMeshNG.Host` that the soldier sets). The soldier's settings and modules are `gsol_*` / `GSOL.*`
  there and nowhere else (outside comments). A convar, command, net message, timer or hook that THIS addon defines is `navmeshng_*`.
  `python -I tools/separation_lint.py` checks it; `python -I -m unittest discover -s tools -p test_separation_lint.py` tests the lint.
- The soldier adopts this addon's settings through the hooks `NavMeshNG_CvarAdded(name, default, help, flags)` / `NavMeshNG_CvarForgotten(name)` and `NavMeshNG.CONVARS` / `NavMeshNG.CvarFlagsOf`
  (core.lua, shape pinned in tests/sv_navmeshngbridge_test.lua). Do not change them without the soldier repo.
- Keep it small: a feature that is not "generate a mesh" or "fix an engine mesh bug" belongs elsewhere. Exception (owner, 2026-12-24): the in/out map of the level (and later the rooms of its buildings), the hooks other addons plug into, one Q menu panel for super admins that draws the navmesh and that map and holds the main settings of the server, and one tool of the tool gun that goes round the buildings and rooms (2026-12-26).
- Whatever this addon computes and keeps (mesh, ladders, in/out map, buildings and rooms, and each new detection) has its own version in `lua/navmeshng/sv_navparts.lua`, with the parts it is made from (owner, 2026-12-27). A change of how a part is computed raises
  the version of THAT part only: it is computed again, and what depends on it, never what it is made from. No data is migrated, it is computed again; no version noted = older than all; no circle. Adding a detection = adding its line there, its version beside its data and its tests.
- `FEATURES.md` is the list of why one takes this addon (owner, 2026-12-29 and 2026-12-30): the bugs of the engine that are fixed, what the mesh does while the map runs (the engine has nothing of the kind), the special cases, the choices that are ours and that can look like bugs, what is not handled. A bug fix, a special case or a decision of the owner adds or changes its line there, in the same commit. One line each, no history, no comparison with our own older versions.
- `CHANGELOG.md` tells what a user gets since the last Workshop release: the net result, never commit by commit. A thing made and taken back in between is not in it; a gain that a later change ate is not a gain. The section "Not released yet" changes with the code; a release gives it its date.
- What changes while the map runs is in `lua/navmeshng/live/`, one file per kind of thing. They share `sv_live.lua` (states, inputs, what breaks, the hook `NavMeshNG_AreasChanged`): a new one uses it and does not add its own hooks or timers. Several of them may hold the same area: marks go through `NavBlocked.Hold` / `Drop`, links through `NavWater.Cut` / `Rejoin`. Nothing of the moment goes into a saved mesh.
- TDD: the test first, see it fail for the right reason, then the code; never loosen an assertion. Features and fixes ship ON; the convar is only the switch.
- Tests: `lua_mount` of this folder on a benchmark dedicated server (`instances_launch {kind:"srcds", bench:true}`), `tests_run tests/*.lua`, then `errors_since`. The README gives the true count.
- Commits: English, no `Co-Authored-By` / `Claude-Session` / `Generated with` line; nothing is pushed without the owner's word.
