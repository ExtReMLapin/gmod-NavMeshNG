-- THE list of the files of the navmesh addon (navmeshng), in the order they load (NAVSEP1, 2026-12-13; it was navmeshng/nav_files.lua, read by the soldier addon's loader: navmeshng now loads itself).
-- Shared by the two realms: the autorun of this addon (lua/autorun/navmeshng_init.lua) reads it to send and load the files, the tests read it to scan the source.
-- Nothing else lists the nav files: a new file of the nav addon is added HERE.
--
--   core     the base of the addon, loaded first in both realms (NavMeshNG.Cvar, Fault, Chat, MapReady, the bridge to the soldier addon, the paced net messages)
--   shared   loaded in both realms, before the others (the progress model of the bar)
--   client   loaded by the clients only: the progress bar and the navmesh viewer (a 3D drawing of the live mesh, off until navmeshng_navshow is 1), the in/out map, and ONE panel in the Q menu for super admins (owner, 2026-12-24). No window
-- (owner, 2026-12-13/14). The menu, the Navigation window and the 3D before/after comparison live on the local branch navmeshng-ui.
--   server   loaded by the server only, in this order; a bare name ("NavBlocked") is a helper of navmeshng/navgen loaded with NavMeshNG.Require, a path is a file of this addon
--
-- The modules of the generator keep their global names (NavMeshNG.NavGen, NavMeshNG.NavPrep...), their convars (navmeshng_navgen_*, navmeshng_navprep_*...) and their net messages: the owner's saved settings
-- and binds, and the soldier addon that reads them through NavMeshNG.RequireNav, are unchanged.

NavMeshNG = NavMeshNG or {}

-- the helpers of navmeshng/navgen that load on first use (NavMeshNG.Require): [global name] = file of lua/navmeshng/navgen
NavMeshNG.FILES = {
	NavGen = "sv_navgen.lua", -- the generator (it includes the other sv_navgen_*.lua itself)
	NavBsp = "sv_navbsp.lua",
	NavSolid = "sv_navsolid.lua", -- the generator's questions answered from the map file, without the engine (navmeshng_navgen_provider)
	EngineSeeds = "sv_engineseeds.lua",
	NavCarry = "sv_navcarry.lua",
	NavLadder = "sv_navladder.lua",
	NavWalkway = "sv_navwalkway.lua",
	NavObstacle = "sv_navobstacle.lua", -- what is a wall besides the map: asked through the bridge
	NavLint = "sv_navlint.lua",
	NavStairs = "sv_navstairs.lua", -- includes sv_navlint.lua itself
	NavHiding = "sv_navhiding.lua",
	NavBlocked = "sv_navblocked.lua",
}

NavMeshNG.LISTS = {
	core = {
		"navmeshng/core.lua",
		"navmeshng/bridge.lua",
	},
	shared = {
		"navmeshng/sh_navprogress.lua", -- O3: the progress model of the generator's bar
		"navmeshng/sh_navpanel.lua", -- the settings and the status of the Q menu panel: the rows and the words
		"navmeshng/sh_navshowsel.lua", -- the navmesh viewer: what to draw around the player (pure)
		"navmeshng/sh_navwave.lua", -- the shockwave over a fresh mesh: the distance index, the band and the colour (pure)
		"navmeshng/sh_zonemap.lua", -- the in/out map: the pure model and NavMeshNG.Zones.IsIndoor / Lookup
		"navmeshng/sh_roommap.lua", -- the rooms, openings and buildings: the records, the file and NavMeshNG.Rooms.At / Room / Opening / Building
	},
	client = {
		"navmeshng/cl_navprogress.lua", -- O3: the bar at the top of the screen
		"navmeshng/cl_navshow.lua", -- the navmesh viewer, client half: draws the live mesh when navmeshng_navshow is 1 (cheat convar)
		"navmeshng/cl_navwave.lua", -- the shockwave over a fresh mesh, client half: a ring over the areas the server sent, then nothing stays
		"navmeshng/cl_zones.lua", -- the in/out map, client half: the answers and the debug drawing
		"navmeshng/cl_rooms.lua", -- the rooms, client half: the three drawings of a super admin
		"navmeshng/cl_roomtool.lua", -- the tool "Buildings and rooms" of the tool gun: goes round the buildings and their rooms
		"navmeshng/cl_navcompare.lua", -- the tool "Compare navmeshes" of the tool gun: draws one of the two, its title, its legend
		"navmeshng/cl_navmenu.lua", -- the panel of the Q menu for super admins: the status, the settings, generate now, then the drawings
	},
	server = {
		"navmeshng/sv_navparts.lua", -- the version of each thing that is computed and kept (mesh, ladders, in/out map, rooms) and what depends on what
		"navmeshng/sv_navcheck.lua", -- K14 E11: the check of the mesh at map load, navmeshng_nav_check
		"navmeshng/sv_navmem.lua", -- MEM-1: memory estimate and caps of the generator, navmeshng_nav_cleanup
		"NavBlocked", -- NM-13: the engine's blocked marks of a big mesh made in Lua, found over frames (navmeshng_navgen_blocked_slice)
		"NavHiding", -- FNAVHIDE: the engine's hiding-spot rule for OUR meshes, navmeshng_navgen_hiding_spots (loaded before sv_navprep, which runs it after a generation)
		"navmeshng/sv_navprep.lua", -- the generator's driver: navmeshng_nav_prepare
		"NavLadder", -- the ladders of the map (func_useableladder, ladder brushes) as nav ladders, navmeshng_navgen_ladders
		"NavWalkway", -- the floor of the moving pieces one walks on (folding stairs, a drawbridge, a hatch), navmeshng_navgen_walkways
		"NavCarry", -- NAV-PARITY NM-3/4/5: places, mapper marks and ladders carried over a replacement
		"navmeshng/live/sv_live.lua", -- what changes while one plays: how the files of this folder hear of the game, and what they all do
		"navmeshng/live/sv_navladderoff.lua", -- the ladders the map turns on and off: one that is off leads nowhere
		"navmeshng/live/sv_navgate.lua", -- the doors nobody can open by hand (locked, or opened by a button): red while they are shut
		"navmeshng/live/sv_navbreak.lua", -- what a player can break: no wall, its top a floor, and links that follow it
		"navmeshng/live/sv_navwater.lua", -- the water that moves: no path into the areas it covers, only out of them
		"navmeshng/live/sv_navtrain.lua", -- the way of the trains that kill: a zone of sv_navhurt.lua that is always on
		"navmeshng/live/sv_navhurt.lua", -- the damage zones: areas of their own, marked "avoid" while they are on
		"navmeshng/sv_navread.lua",
		"navmeshng/sv_navsave.lua",
		"navmeshng/sv_navsnap.lua", -- NAVSNAP1: the identity of the map (its hash) and the boot check of the mesh
		"navmeshng/sv_navgaplinks.lua", -- fstairs1620: the upward links of a stair flight the engine linked down only, navmeshng_navrepair_stairgap (run by sv_navrepair.lua)
		"navmeshng/sv_navrepair.lua", -- NM-18: the links the map's own navmesh lacks between touching areas, in memory, navmeshng_navrepair
		"navmeshng/sv_navsliver.lua", -- NM-19: slivers the body does not fit in, ledges as narrow as a railing, steep links, in memory, navmeshng_navsliver / navmeshng_navsteep
		"navmeshng/sv_navshow.lua", -- the navmesh viewer, server half: reads the live mesh and streams it to the client that asked (navmeshng_navshow, a cheat convar)
		"navmeshng/sv_navwave.lua", -- the shockwave over a fresh mesh, server half: sends the areas to the admins at the end of a generation (navmeshng_navwave), navmeshng_navwave_now plays it by hand
		"navmeshng/sv_navafter.lua", -- the bar of a generation goes on through the save, the in/out map, the rooms and the send
		"navmeshng/sv_zones.lua", -- the in/out map of the level from the areas, navmeshng_zones
		"navmeshng/sv_roomscan.lua", -- the rooms, 1: floors, ceilings and walls read with rays
		"navmeshng/sv_roomfind.lua", -- the rooms, 2: rooms, openings and buildings found in the scan (pure)
		"navmeshng/sv_rooms.lua", -- the rooms, 3: when they are made, their file, the hooks and the super admins who draw them, navmeshng_rooms
		"navmeshng/sv_roomplaces.lua", -- the rooms and the mesh: where to stand at an opening, the areas of a room
		"navmeshng/sv_navdetour.lua", -- navmesh.BeginGeneration, IsGenerating, Load... lead to this addon, navmeshng_detour
		"navmeshng/sv_navcompare.lua", -- the tool "Compare navmeshes": the mesh of the map and ours, copied for the drawing; nothing is written
		"navmeshng/sv_navtools.lua", -- the buttons of our two tools of the tool gun, which work when one aims at nothing too
		"navmeshng/sv_navpanel.lua", -- the settings, the status and the generate button of the Q menu panel: navmeshng_set, navmeshng_generate_now
		"navmeshng/sv_navboot.lua", -- NAVRELEASE1: the boot flow of the public release (check, generate, save, end message) and the server-only rule of the commands; LAST: it wraps the commands the files above registered
	},
}
