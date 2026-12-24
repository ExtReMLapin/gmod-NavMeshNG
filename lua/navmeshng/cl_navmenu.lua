-- THE PANEL OF THE Q MENU (Utilities, NavMeshNG): the drawings of this addon for a super admin, the live navmesh (cl_navshow.lua), the in/out map (cl_zones.lua)
-- and the rooms (cl_rooms.lua). Every box and slider is bound to a convar of this client. The server decides who gets the mesh; the drawings check the rank again.

NavMeshNG = NavMeshNG or {}

local M = {}
NavMeshNG.Menu = M

local HOOK = "navmeshng_menu"

function M.Build(panel)
	panel:Help("For super admins only.")

	panel:Help("NAVMESH")
	panel:CheckBox("Draw the navmesh", "navmeshng_view_mesh")
	panel:NumSlider("Distance (units)", "navmeshng_view_radius", 500, 20000, 0)
	panel:NumSlider("Areas drawn at most", "navmeshng_view_max_draw", 50, 20000, 0)
	panel:NumSlider("Height over the floor", "navmeshng_view_lift", 0, 30, 0)

	local again = panel:Button("Send the mesh again")
	again.DoClick = function() NavMeshNG.NavShowView.AskMine() end

	panel:Help("INDOOR / OUTDOOR")
	panel:Help(NavMeshNG.ZonesView.StatusText())
	panel:CheckBox("Draw the in/out map", "navmeshng_zones_show")
	panel:CheckBox("Indoor zones (red)", "navmeshng_zones_show_in")
	panel:CheckBox("Outdoor zones (green)", "navmeshng_zones_show_out")
	panel:CheckBox("Faces", "navmeshng_zones_show_faces")
	panel:CheckBox("Edges and roof height", "navmeshng_zones_show_edges")
	panel:NumSlider("Distance (units)", "navmeshng_zones_range", 256, 20000, 0)
	panel:Button("Make the in/out map again", "navmeshng_zones_rebuild")

	panel:Help("ROOMS")
	panel:Help(NavMeshNG.RoomsView.StatusText())
	panel:CheckBox("Rooms (a floor colour each)", "navmeshng_rooms_show")
	panel:CheckBox("Openings (a frame, coloured by kind)", "navmeshng_rooms_show_openings")
	panel:CheckBox("Buildings (a box each)", "navmeshng_rooms_show_buildings")
	panel:Button("Make the rooms again", "navmeshng_rooms_rebuild")
end

hook.Add("AddToolMenuCategories", HOOK, function()
	spawnmenu.AddToolCategory("Utilities", "NavMeshNG", "NavMeshNG")
end)

hook.Add("PopulateToolMenu", HOOK, function()
	spawnmenu.AddToolMenuOption("Utilities", "NavMeshNG", HOOK, "Navmesh and zones", "", "", function(panel) M.Build(panel) end)
end)
