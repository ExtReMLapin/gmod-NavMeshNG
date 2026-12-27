-- THE TOP OF THE Q MENU PANEL, SHARED HALF (owner, 2026-12-26): the settings of the server that a super admin changes from the game, and the words of the status line. Pure but for the reads of the globals.
-- The server publishes them as global variables (sv_navpanel.lua), the panel (cl_navmenu.lua) and the hint of the progress bar (cl_navprogress.lua) read them.
--   PN.SETTINGS            the rows: key (navmeshng_set <key> 0|1), convar, label
--   PN.Get(key) -> bool    the server's value, as this realm knows it
--   PN.Status() -> code, areas     none | busy | ours | old (by a version of the generator before this one, kept or not) | other
--   PN.StatusText(code, areas) -> the line of the panel

NavMeshNG = NavMeshNG or {}

local PN = NavMeshNG.NavPanel or {}
NavMeshNG.NavPanel = PN

PN.SETTINGS = {
	{key = "auto", convar = "navmeshng_navboot", label = "Generate automatically on new maps"},
	{key = "save", convar = "navmeshng_navboot_save", label = "Save the generated navmesh"},
	{key = "progress", convar = "navmeshng_navboot_progress", label = "Progress bar for every player"},
	{key = "zones", convar = "navmeshng_zones", label = "Find what is indoors and outdoors"},
	{key = "rooms", convar = "navmeshng_rooms", label = "Find the rooms, doors and windows"},
	{key = "wave", convar = "navmeshng_navwave", label = "Shockwave when everything is ready"},
}

PN.BY_KEY = {}

for _, s in ipairs(PN.SETTINGS) do PN.BY_KEY[s.key] = s end

PN.GLOBAL = "navmeshng_set_" -- .. key
PN.STATE, PN.AREAS = "navmeshng_mesh_state", "navmeshng_mesh_areas"

function PN.Get(key)
	return GetGlobalBool(PN.GLOBAL .. key, true)
end

function PN.Status()
	return GetGlobalString(PN.STATE, ""), GetGlobalInt(PN.AREAS, 0)
end

function PN.StatusText(code, areas)
	local n = areas .. (areas == 1 and " area" or " areas")

	if code == "none" then return "No navmesh on this map." end
	if code == "busy" then return "Generation in progress..." end
	if code == "ours" then return "Made by NavMeshNG (" .. n .. ")." end
	if code == "old" then return "Not up to date: made by an older NavMeshNG (" .. n .. "). \"Generate now\" makes a new one." end
	if code == "other" then return "Not made by NavMeshNG (" .. n .. ")." end

	return "Status not received yet."
end

return PN
