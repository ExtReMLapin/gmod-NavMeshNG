-- THE TOP OF THE Q MENU PANEL, SHARED HALF (owner, 2026-12-26): the settings of the server that a super admin changes from the game, and the words of the status line. Pure but for the reads of the globals.
-- The server publishes them as global variables (sv_navpanel.lua), the panel (cl_navmenu.lua) and the hint of the progress bar (cl_navprogress.lua) read them.
--   PN.SETTINGS            the rows: key (navmeshng_set <key> 0|1), convar, label
--   PN.Get(key) -> bool    the server's value, as this realm knows it
--   PN.Status() -> code, areas     none | busy | ours | old (by a version of the generator before this one, kept or not) | other
--   PN.Look(code, areas) -> {color, title, text}: the card of the panel. Red = nothing of ours, orange = out of date, green = good, blue = at work (owner, 2026-12-27)

NavMeshNG = NavMeshNG or {}

local PN = NavMeshNG.NavPanel or {}
NavMeshNG.NavPanel = PN

PN.SETTINGS = {
	{key = "auto", convar = "navmeshng_navboot", label = "Generate automatically on new maps", help = "Off: nothing is computed when a map starts, neither the navmesh nor the rooms."},
	{key = "fast", convar = "navmeshng_navgen_provider", label = "Fast generation (off: engine raycasts, slower)"},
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

local RED, ORANGE, GREEN, BLUE, GREY = Color(214, 64, 58), Color(236, 145, 32), Color(62, 168, 84), Color(58, 138, 220), Color(150, 150, 150)

function PN.Look(code, areas)
	local n = string.Comma(areas) .. (areas == 1 and " area" or " areas")

	if code == "none" then return {color = RED, title = "No navmesh", text = "NPCs and bots cannot find their way on this map."} end
	if code == "other" then return {color = RED, title = "Not generated", text = "The navmesh of this map does not come from NavMeshNG (" .. n .. ")."} end
	if code == "old" then return {color = ORANGE, title = "Out of date", text = "Made by an older version of NavMeshNG (" .. n .. "). Generate it again to update it."} end
	if code == "ours" then return {color = GREEN, title = "Up to date", text = n .. "."} end
	if code == "busy" then return {color = BLUE, title = "Generation in progress", text = ""} end

	return {color = GREY, title = "Waiting for the server", text = ""}
end

return PN
