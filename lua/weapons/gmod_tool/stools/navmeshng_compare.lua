-- The tool "Compare navmeshes" (Main, NavMeshNG): what it does is in lua/navmeshng/cl_navcompare.lua and sv_navcompare.lua. Here only the clicks: they run on the server.

TOOL.Category = "NavMeshNG"
TOOL.Name = "#tool.navmeshng_compare.name"
TOOL.Information = {
	{name = "left"}, {name = "right"}, {name = "reload"}
}

if CLIENT then
	language.Add("tool.navmeshng_compare.name", "Compare navmeshes")
	language.Add("tool.navmeshng_compare.desc", "The navmesh of the map against the one of NavMeshNG. Only a drawing.")
	language.Add("tool.navmeshng_compare.left", "BEFORE: the navmesh of the map")
	language.Add("tool.navmeshng_compare.right", "AFTER: the navmesh of NavMeshNG")
	language.Add("tool.navmeshng_compare.reload", "Make the navmesh of NavMeshNG (asks once more)")
end

-- always false: true would fire the tool gun (its beam and its sound)
local function tell(tool, button)
	if CLIENT then return false end

	local ply = tool:GetOwner()

	if IsValid(ply) and ply:IsSuperAdmin() then NavMeshNG.NavCompare.Click(ply, button) end

	return false
end

function TOOL:LeftClick() return tell(self, 0) end

function TOOL:RightClick() return tell(self, 1) end

function TOOL:Reload() return tell(self, 2) end

function TOOL:DrawHUD() NavMeshNG.CompareTool.DrawHUD() end

function TOOL:DrawToolScreen(w, h) NavMeshNG.CompareTool.DrawScreen(w, h) end

function TOOL.BuildCPanel(panel) NavMeshNG.CompareTool.BuildPanel(panel) end
