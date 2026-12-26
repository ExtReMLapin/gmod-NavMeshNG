-- The commands of the navmesh tools (NAVSEP1, 2026-12-13): the list of what each console command of the nav addon does and what the player sees. It was the data of the page "Commands" of the
-- tab NavMeshNG; the main branch has no UI (owner, 2026-12-13), so the list stays as a plain registry: the check of the commands (tools/check_commands.py, tests/sv_commands_test.lua)
-- wants every console command to have an entry, and the docs name them. Loaded by the server only (navmeshng/files.lua).
-- The rule "every console command of the addon has an entry" is tested by tests/sv_navmeshngcore_test.lua.
--   NavMeshNG.Commands.Add(entry)   entry = {name, group, exec = "server", danger = "none" | "file" | "game", title, desc, sees, args?}      NavMeshNG.Commands.LIST (in order), BY_NAME

NavMeshNG = NavMeshNG or {}

local C = NavMeshNG.Commands or {}
NavMeshNG.Commands = C
C.LIST, C.BY_NAME = {}, {}

function C.Add(entry)
	if C.BY_NAME[entry.name] then
		for i, e in ipairs(C.LIST) do
			if e.name == entry.name then C.LIST[i] = entry end
		end
	else
		C.LIST[#C.LIST + 1] = entry
	end

	C.BY_NAME[entry.name] = entry
end

-- Each command of the navigation tools: what it does and what the player sees (the page of the old window is ignored: there is no window on this branch).
local function nav(name, title, desc, sees, _page, danger)
	C.Add({name = name, group = "navigation", exec = "server", danger = danger or "none", title = title, desc = desc, sees = sees})
end

nav("navmeshng_navwave_now", "Play the shockwave", "Plays now the shockwave over the live navmesh: the whole mesh is sent to every admin (from the server console) or to you (the host of a listen server; an admin in the game only with navmeshng_navboot_server_only 0), and a ring spreads from your feet over the areas, then fades. Works with navmeshng_navwave at 0.",
	"One line: how many players got it. On the screen: a ring over the areas for a few seconds, then nothing.", "État")
nav("navmeshng_zones_rebuild", "Make the in/out map again", "Computes again which places of the level are indoors (from the areas of the navmesh), writes data/navmeshng_zones and sends it to the players.",
	"A bar at the top of the screen for a moment; the drawing (navmeshng_zones_show 1) shows the new boxes.", "État")
nav("navmeshng_set", "Change a setting", "Turns a setting of the panel on or off: auto (the generation at the start of a map), save, progress, zones, rooms, wave. It counts from the next map on.",
	"One line in the console. The boxes of the panel follow.", "État")
nav("navmeshng_generate_now", "Generate the navmesh now", "Generates a fresh navmesh for this map and saves it (the file it replaces is copied first). With stop: gives up the generation that runs.",
	"The progress bar at the top of the screen, then one line in the chat.", "État")
nav("navmeshng_nav_check_now", "Navmesh health check", "Checks the navigation mesh of the map now: areas inside a wall, links that cross a wall, dead ends...",
	"One verdict line (how many faults of each kind).", "État")
nav("navmeshng_navrepair_now", "Link the forgotten neighbour areas", "Links now the areas of the map's mesh that touch, with no wall, glass or locked door between them, and that nobody had linked (in memory only, once per mesh).",
	"One line: how many pairs repaired, how many links added, and what was left aside and why.", "État")
nav("navmeshng_navrepair_undo", "Remove the links of the repair", "Removes the links that the mesh repair added: the mesh goes back to the one of the .nav file.",
	"One line: how many links removed.", "État")
nav("navmeshng_navsliver_now", "Cut the areas that are too narrow", "Cuts now, in the mesh in memory, the areas where the soldier's body fits nowhere, the climbs onto a ledge as wide as a railing and the links on a slope of more than 45 degrees where the body goes into the scenery (nothing is written in the .nav).",
	"One line: how many areas cut, areas made more expensive, ledges and slopes removed.", "État")
nav("navmeshng_navshow_refresh", "Send the mesh to the viewer again", "Sends the live navmesh again to every player who has the viewer on (navmeshng_navshow 1): after a generation, a repair or a navmesh reset.",
	"The drawing of the mesh around the player is replaced by the new one a few seconds later.", "État")
nav("navmeshng_navsliver_undo", "Give back the cut links", "Gives back the links that the narrow-areas pass removed: the mesh goes back to the one of the .nav file.",
	"One line: how many links given back.", "État")
nav("navmeshng_nav_prepare", "Prepare / generate the mesh", "With no argument: says what the mesh contains and whether the generator can rebuild it. \"generate replace\" builds OUR mesh in memory in place of the engine's.",
	"The report, then (generation) a progress bar at the top of the screen.", "Générer", "game")
nav("navmeshng_nav_save", "Write the mesh into the .nav", "Writes the mesh in memory into maps/<map>.nav after an automatic backup; asks for \"confirm\".",
	"A preview of what would be written, then (confirm) the file is replaced; reload the map to get it.", "Écrire / Sauvegardes", "file")
nav("navmeshng_nav_backups", "List the .nav backups", "Lists the backups of the map's .nav file (date, areas, checked fingerprint).",
	"One line per backup.", "Écrire / Sauvegardes")
nav("navmeshng_nav_restore", "Restore a .nav backup", "Puts a backup in place of the map's .nav; asks for \"confirm\".",
	"The .nav is replaced by the backup; reload the map to get it.", "Écrire / Sauvegardes", "file")
nav("navmeshng_nav_cleanup", "Clean up the old backups", "Deletes the old backups beyond the number kept (navmeshng_nav_keep_backups); asks for \"confirm\".",
	"The list of what would be deleted, then (confirm) the files disappear.", "Écrire / Sauvegardes", "file")
