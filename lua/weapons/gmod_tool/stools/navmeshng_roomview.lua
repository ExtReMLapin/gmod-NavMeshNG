-- The tool "Buildings and rooms" (Main, NavMeshNG): what it does is in lua/navmeshng/cl_roomtool.lua. Here only the clicks: they run on the server, which tells the client of the player.

TOOL.Category = "NavMeshNG"
TOOL.Name = "#tool.navmeshng_roomview.name"
TOOL.Information = {
	{name = "left"}, {name = "right"}, {name = "reload"}
}

if CLIENT then
	language.Add("tool.navmeshng_roomview.name", "Buildings and rooms")
	language.Add("tool.navmeshng_roomview.desc", "Shows what NavMeshNG found for other addons. Changes nothing.")
	language.Add("tool.navmeshng_roomview.left", "The building you aim at, then the room you aim at")
	language.Add("tool.navmeshng_roomview.right", "Next building (with the run key: previous)")
	language.Add("tool.navmeshng_roomview.reload", "Next room of the building (with the run key: previous)")
else
	util.AddNetworkString("navmeshng_roomtool")
end

local function tell(tool, action)
	if CLIENT then return true end

	local ply = tool:GetOwner()

	if not IsValid(ply) or not ply:IsSuperAdmin() then return false end

	net.Start("navmeshng_roomtool")
	net.WriteUInt(action, 2)
	net.WriteBool(ply:KeyDown(IN_SPEED))
	net.Send(ply)

	return true
end

function TOOL:LeftClick() return tell(self, 0) end

function TOOL:RightClick() return tell(self, 1) end

function TOOL:Reload() return tell(self, 2) end

function TOOL:DrawHUD() NavMeshNG.RoomTool.DrawHUD() end

function TOOL:DrawToolScreen(w, h) NavMeshNG.RoomTool.DrawScreen(w, h) end

function TOOL.BuildCPanel(panel) NavMeshNG.RoomTool.BuildPanel(panel) end
