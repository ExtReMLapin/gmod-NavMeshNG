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

-- a line of text that stays true while the panel is open
local function status(panel, read)
	local line = panel:Help(read())
	local was = read()

	function line:Think()
		local now = read()

		if now ~= was then
			was = now
			self:SetText(now)
		end
	end
end

local function settingBox(panel, s)
	local box = panel:CheckBox(s.label)
	box:SetChecked(NavMeshNG.NavPanel.Get(s.key))
	follow(box, function() return NavMeshNG.NavPanel.Get(s.key) end, function(self, on) self:SetChecked(on) end)
	function box:OnChange(on) RunConsoleCommand("navmeshng_set", s.key, on and "1" or "0") end
end

surface.CreateFont("navmeshng_card", {font = "Tahoma", size = 18, weight = 800, extended = true})

local CARD, EDGE, WORDS, TRACK = Color(250, 250, 250), Color(200, 200, 200), Color(70, 70, 70), Color(222, 222, 222)

local function heading(panel, text)
	local line = vgui.Create("DLabel", panel)
	line:SetText(text)
	line:SetFont("DermaDefaultBold")
	line:SetDark(true)
	panel:AddItem(line)
end

-- the bar of the pass that runs now (the mesh, then the in/out map and the rooms), or nil
local function running()
	return NavMeshNG.NavProgressView and NavMeshNG.NavProgressView.Running()
end

-- the state of the navmesh: a disc of its colour, a title, a line of text; while something is computed, how far it is
function M.Card(panel)
	local PN = NavMeshNG.NavPanel
	local card = vgui.Create("DPanel", panel)
	local text = vgui.Create("DLabel", card)
	text:SetWrap(true)
	text:SetAutoStretchVertical(true)
	text:SetTextColor(WORDS)

	function card:Think()
		local code, areas = PN.Status()
		local look, run = PN.Look(code, areas), running()

		if run and code == "ours" then look = PN.Look("busy", areas) end

		self.look, self.pct = look, run and run.pct
		local words = run and NavMeshNG.NavProgress.Title(run) or look.text

		if words ~= text:GetText() then text:SetText(words) end

		text:SetPos(46, 31)
		text:SetWide(self:GetWide() - 56)
		local tall = 31 + (words ~= "" and text:GetTall() or 0) + (run and 20 or 10)

		if tall ~= self:GetTall() then self:SetTall(tall) end
	end

	function card:Paint(w, h)
		local look = self.look

		if not look then return end

		draw.RoundedBox(6, 0, 0, w, h, EDGE)
		draw.RoundedBox(5, 1, 1, w - 2, h - 2, CARD)
		draw.RoundedBoxEx(5, 1, 1, 6, h - 2, look.color, true, false, true, false)
		draw.RoundedBox(8, 18, 12, 16, 16, look.color)
		draw.SimpleText(look.title, "navmeshng_card", 46, 10, look.color)

		if self.pct then
			draw.RoundedBox(3, 46, h - 14, w - 58, 6, TRACK)
			draw.RoundedBox(3, 46, h - 14, math.max(6, (w - 58) * self.pct / 100), 6, look.color)
		end
	end

	panel:AddItem(card)

	return card
end

function M.BuildServer(panel)
	local PN = NavMeshNG.NavPanel
	local function busy() return (PN.Status()) == "busy" end

	heading(panel, "Navmesh of this map")
	M.Card(panel)

	local go = panel:Button("Generate now")
	follow(go, busy, function(self, now) self:SetText(now and "Stop the generation" or "Generate now") end)
	function go:DoClick() RunConsoleCommand("navmeshng_generate_now", busy() and "stop" or "") end

	heading(panel, "Server settings")

	for _, s in ipairs(PN.SETTINGS) do settingBox(panel, s) end
end

function M.Build(panel)
	panel:Help("For super admins only.")

	M.BuildServer(panel)

	heading(panel, "Drawings, on your screen only: the navmesh")
	panel:CheckBox("Draw the navmesh", "navmeshng_view_mesh")
	panel:Help("Green: normal. Violet with slanted lines: crouched. Blue with lines across: stairs. Orange: one side is over a deep drop. Red: blocked. White: ladders. Yellow lines: links. An arrow: one way only.")
	panel:NumSlider("Distance (units)", "navmeshng_view_radius", 500, 20000, 0)
	panel:NumSlider("Areas drawn at most", "navmeshng_view_max_draw", 50, 20000, 0)
	panel:NumSlider("Height over the floor", "navmeshng_view_lift", 0, 30, 0)

	local again = panel:Button("Send the mesh again")
	again.DoClick = function() NavMeshNG.NavShowView.AskMine() end

	heading(panel, "Drawings: indoors and outdoors")
	status(panel, NavMeshNG.ZonesView.StatusText)
	panel:CheckBox("Draw the in/out map", "navmeshng_zones_show")
	panel:CheckBox("Indoor zones (red)", "navmeshng_zones_show_in")
	panel:CheckBox("Outdoor zones (green)", "navmeshng_zones_show_out")
	panel:CheckBox("Faces", "navmeshng_zones_show_faces")
	panel:CheckBox("Edges and roof height", "navmeshng_zones_show_edges")
	panel:NumSlider("Distance (units)", "navmeshng_zones_range", 256, 20000, 0)
	panel:Button("Make the in/out map again", "navmeshng_zones_rebuild")

	heading(panel, "Drawings: rooms and buildings")
	status(panel, NavMeshNG.RoomsView.StatusText)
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
