-- THE PANEL OF THE Q MENU (Utilities, NavMeshNG), for super admins. First the server: what navmesh the map has, generate now, the settings (sh_navpanel.lua, sv_navpanel.lua: each click is a
-- command, the server checks the rank). Then the drawings, on this screen only: the live navmesh (cl_navshow.lua), the in/out map (cl_zones.lua)
-- and the rooms (cl_rooms.lua). Their boxes and sliders are bound to convars of this client. The server decides who gets the mesh; the drawings check the rank again.

NavMeshNG = NavMeshNG or {}

local M = {}
NavMeshNG.Menu = M

local HOOK = "navmeshng_menu"

local function maySet()
	local ply = LocalPlayer()

	return IsValid(ply) and ply:IsSuperAdmin()
end

-- what the server says now, and follows it: the panel is built once, long before the end of a generation
local function follow(thing, read, show)
	local last

	function thing:Think()
		local now = read()

		if now ~= last then
			last = now
			show(self, now)
		end

		if self.SetEnabled then self:SetEnabled(maySet()) end
	end
end

local function settingBox(panel, s)
	local box = panel:CheckBox(s.label)
	box:SetChecked(NavMeshNG.NavPanel.Get(s.key))
	follow(box, function() return NavMeshNG.NavPanel.Get(s.key) end, function(self, on) self:SetChecked(on) end)
	function box:OnChange(on) RunConsoleCommand("navmeshng_set", s.key, on and "1" or "0") end
end

function M.BuildServer(panel)
	local PN = NavMeshNG.NavPanel
	local function text() return PN.StatusText(PN.Status()) end
	local function busy() return (PN.Status()) == "busy" end

	panel:Help("NAVMESH OF THIS MAP")
	follow(panel:Help(text()), text, function(self, now) self:SetText(now) end)

	local go = panel:Button("Generate now")
	follow(go, busy, function(self, now) self:SetText(now and "Stop the generation" or "Generate now") end)
	function go:DoClick() RunConsoleCommand("navmeshng_generate_now", busy() and "stop" or "") end

	panel:Help("SERVER SETTINGS")

	for _, s in ipairs(PN.SETTINGS) do settingBox(panel, s) end
end

function M.Build(panel)
	panel:Help("For super admins only.")

	M.BuildServer(panel)

	panel:Help("DRAWINGS (on your screen only)")

	panel:Help("LIVE NAVMESH")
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
	panel:Help("One by one: the tool \"Buildings and rooms\" of the tool gun.")
end

hook.Add("AddToolMenuCategories", HOOK, function()
	spawnmenu.AddToolCategory("Utilities", "NavMeshNG", "NavMeshNG")
end)

hook.Add("PopulateToolMenu", HOOK, function()
	spawnmenu.AddToolMenuOption("Utilities", "NavMeshNG", HOOK, "Settings and drawings", "", "", function(panel) M.Build(panel) end)
end)
