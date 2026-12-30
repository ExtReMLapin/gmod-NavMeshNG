-- The tool "Compare navmeshes" (Main, NavMeshNG): what it does is in lua/navmeshng/cl_navcompare.lua and sv_navcompare.lua. Here only what the tool gun asks of a tool.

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

-- the buttons: lua/navmeshng/sv_navtools.lua. The one of the base clears objects that these tools do not have
function TOOL:Reload() return false end

function TOOL:DrawHUD() NavMeshNG.CompareTool.DrawHUD() end

function TOOL:DrawToolScreen(w, h) NavMeshNG.CompareTool.DrawScreen(w, h) end

function TOOL.BuildCPanel(panel) NavMeshNG.CompareTool.BuildPanel(panel) end
