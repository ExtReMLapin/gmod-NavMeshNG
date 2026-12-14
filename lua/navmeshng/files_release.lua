-- THE list of the files of the PUBLIC RELEASE of the navmesh addon (NAVRELEASE1, 2026-12-13).
-- The release has NO menu: no tab in the Q menu, no Navigation window, no 3D before/after comparison (only the small viewer of the live mesh, off by default), no settings channel, no diagnostic note, no dev job, no test. The settings stay as convars (navmeshng_navgen_*).
-- What it keeps is what the boot flow needs: the generator and its helpers, the driver (navmeshng_nav_prepare), the reader and the writer of the .nav (with its backup), the check of the shipped meshes,
-- the passes the generator calls (hiding spots, blocked marks, the places carried over, the repair and the sliver pass), the progress bar and the boot flow (sv_navboot.lua).
-- tools/make_release.py copies exactly these files, plus the manifest and the .nav files, into a folder ready for gmad, and writes THIS list as lua/navmeshng/files.lua of the package (the autorun of the
-- addon reads navmeshng/files.lua): so in the package it is THE list; in the repository (where navmeshng/files.lua is the full list) it only records itself in NavMeshNG.RELEASE, for the tests and the script.
-- tools/nav_separation_lint.py checks that this file exists and names no menu file; tests/sv_navseparation_test.lua loads the whole list with the soldier addon absent.
-- The release is the standalone product: do not run it next to the soldier addon (that one wants the full addon: the tab, the window, the comparison).

local R = {}

-- the helpers of navmeshng/navgen that load on first use (NavMeshNG.Require): [global name] = file of lua/navmeshng/navgen. NavDiff (the 3D comparison), NavData (the soldier's analysis) and NavBlocks (off) are not shipped.
R.FILES = {
	NavGen = "sv_navgen.lua", -- the generator (it includes sv_navgen_attrs.lua, sv_navgen_quality.lua and sv_navgen_largest.lua itself)
	NavBsp = "sv_navbsp.lua",
	EngineSeeds = "sv_engineseeds.lua",
	NavCarry = "sv_navcarry.lua",
	NavLint = "sv_navlint.lua",
	NavStairs = "sv_navstairs.lua", -- includes sv_navlint.lua itself
	NavHiding = "sv_navhiding.lua",
	NavBlocked = "sv_navblocked.lua",
}

R.LISTS = {
	core = {
		"navmeshng/core.lua",
		"navmeshng/bridge.lua",
	},
	shared = {
		"navmeshng/sh_navprogress.lua", -- the progress model of the bar, and the words (English only)
		"navmeshng/sh_navshowsel.lua", -- the navmesh viewer: what to draw around the player (pure)
	},
	client = {
		"navmeshng/cl_navprogress.lua", -- the bar at the top of the screen and the end message in the chat
		"navmeshng/cl_navshow.lua", -- the navmesh viewer, client half: draws the live mesh when navmeshng_navshow is 1 (cheat convar)
	},
	server = {
		"navmeshng/sv_navmem.lua", -- memory estimate and caps of the generator
		"NavBlocked",
		"NavHiding",
		"navmeshng/sv_navprep.lua", -- the generator's driver
		"NavCarry",
		"navmeshng/sv_navread.lua",
		"navmeshng/sv_navsave.lua",
		"navmeshng/sv_navgma.lua", -- NAVGMA1: the file table of the mounted addons' GMA files, which one ships maps/<map>.nav (navmeshng_navgen_gma_scan)
		"navmeshng/sv_navsnap.lua", -- the hash of the map, the manifest of the shipped meshes, the boot check
		"navmeshng/sv_navgaplinks.lua",
		"navmeshng/sv_navrepair.lua",
		"navmeshng/sv_navsliver.lua",
		"navmeshng/sv_navshow.lua", -- the navmesh viewer, server half: reads the live mesh and streams it to the client that asked (navmeshng_navshow, a cheat convar)
		"navmeshng/sv_navboot.lua", -- LAST: the boot flow and the server-only rule (it wraps the commands the files above registered)
	},
}

NavMeshNG = NavMeshNG or {}
NavMeshNG.RELEASE = R

-- packaged as navmeshng/files.lua: this IS the list
if NavMeshNG.FILES == nil then
	NavMeshNG.FILES, NavMeshNG.LISTS = R.FILES, R.LISTS
end

return R
