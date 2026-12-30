-- The tool "Buildings and rooms" (Main, NavMeshNG): what it does is in lua/navmeshng/cl_roomtool.lua. Here only what the tool gun asks of a tool.

TOOL.Category = "NavMeshNG"
TOOL.Name = "#tool.navmeshng_roomview.name"
TOOL.Information = {
	{name = "left"}, {name = "right"}, {name = "reload"}
}

if CLIENT then
	language.Add("tool.navmeshng_roomview.name", "Buildings and rooms")
	language.Add("tool.navmeshng_roomview.desc", "Shows what NavMeshNG found for other addons. Changes nothing.")
	language.Add("tool.navmeshng_roomview.left", "Pick the building or the room you aim at")
	language.Add("tool.navmeshng_roomview.right", "Next building")
	language.Add("tool.navmeshng_roomview.right_room", "Next room")
	language.Add("tool.navmeshng_roomview.reload", "See the rooms of this building")
	language.Add("tool.navmeshng_roomview.reload_back", "Back to the buildings")
	language.Add("tool.navmeshng_roomview.info_back", "Hold the run key to go back in the list")
end

-- the buttons: lua/navmeshng/sv_navtools.lua. The one of the base clears objects that these tools do not have
function TOOL:Reload() return false end

function TOOL:DrawHUD() NavMeshNG.RoomTool.DrawHUD(self) end

function TOOL:DrawToolScreen(w, h) NavMeshNG.RoomTool.DrawScreen(w, h) end

function TOOL.BuildCPanel(panel) NavMeshNG.RoomTool.BuildPanel(panel) end
