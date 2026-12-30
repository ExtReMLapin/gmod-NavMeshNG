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

	for _, s in ipairs(PN.SETTINGS) do
		settingBox(panel, s)
		if s.help then panel:ControlHelp(s.help) end
	end
end

local PLATE, INK, LINK = Color(45, 48, 52), Color(50, 50, 50), Color(255, 215, 60)
local ROW, WIDE, HIGH = 24, 40, 20 -- a row of the legend, and the small drawing at its head

-- the rows of the legend for what there is on the map (V.Seen), and its height. The small drawings are made of the lines of the map (Sel.Hatch) on an area of 80 x 40 u; the symbols are in two columns
function M.LegendRows(seen)
	local Sel = NavMeshNG.NavShowSel
	local rows, symbols = {}, {}

	if seen.plain then rows[1] = {text = "a floor like any other", marks = 0} end

	for k, m in ipairs(Sel.MARKS) do
		if bit.band(seen.marks, 2 ^ (k - 1)) ~= 0 then table.insert(m.strokes and symbols or rows, {text = m.text, marks = 2 ^ (k - 1)}) end
	end

	local ladder = {{30, 4, 0, 30, 36}, {50, 4, 0, 50, 36}, {30, 12, 0, 50, 12}, {30, 20, 0, 50, 20}, {30, 28, 0, 50, 28}}

	if seen.ladder then rows[#rows + 1] = {text = "a ladder", color = Sel.WHITE, lines = ladder} end
	if seen.unused then rows[#rows + 1] = {text = "part of a ladder no bot can use", color = Sel.GREY, lines = ladder} end
	if seen.link then rows[#rows + 1] = {text = "a link between two areas", color = LINK, lines = {{14, 20, 0, 66, 20}}} end
	if seen.one then rows[#rows + 1] = {text = "a link one can take one way only", color = LINK, lines = {{14, 20, 0, 66, 20}, {54, 28, 0, 66, 20}, {54, 12, 0, 66, 20}}} end

	local first = #rows
	table.Add(rows, symbols)

	for k, r in ipairs(rows) do
		local s = k - first
		r.x, r.y = s > 0 and s % 2 == 0 and 0.5 or 0, (s > 0 and first + math.ceil(s / 2) or k) * ROW - ROW

		if r.marks then
			local S = {x0 = {0}, y0 = {0}, x1 = {80}, y1 = {40}, zNW = {0}, zNE = {0}, zSE = {0}, zSW = {0}, marks = {r.marks}}
			r.color, r.lines = Sel.ColorOf(r.marks), Sel.Hatch(S, 1)
			table.Add(r.lines, {{0, 0, 0, 79, 0}, {79, 0, 0, 79, 39}, {79, 39, 0, 0, 39}, {0, 39, 0, 0, 0}})
		end
	end

	return rows, (first + math.ceil(#symbols / 2)) * ROW
end

-- the rows of M.LegendRows at x0, y0, w wide; k = how many times larger, with that font
function M.PaintRows(rows, x0, y0, w, ink, k, font)
	k = k or 1
	local wide, high = math.Round(WIDE * k), math.Round(HIGH * k)

	for _, r in ipairs(rows) do
		local x, y = x0 + math.floor(r.x * w), y0 + math.Round(r.y * k)
		surface.SetDrawColor(PLATE)
		surface.DrawRect(x, y, wide, high)

		if r.marks then
			surface.SetDrawColor(r.color.r, r.color.g, r.color.b, 60)
			surface.DrawRect(x, y, wide, high)
		end

		for _, l in ipairs(r.lines) do
			surface.SetDrawColor(l[7] or r.color)
			surface.DrawLine(x + l[1] / 2 * k, y + high - 1 - l[2] / 2 * k, x + l[4] / 2 * k, y + high - 1 - l[5] / 2 * k)
		end

		draw.SimpleText(r.text, font or "DermaDefault", x + wide + 8 * k, y + high / 2, ink, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
	end
end

-- the legend of the navmesh: a row for each thing one can see on THIS map, once its mesh is finished and drawn; before, a line that says so (owner, 2026-12-29)
function M.Legend(panel)
	local legend = vgui.Create("DPanel", panel)
	local rows, key, words = {}, nil, nil
	legend:SetTall(ROW)

	function legend:Think()
		local seen = NavMeshNG.NavPanel.Status() ~= "busy" and NavMeshNG.NavShowView.Seen()
		words = not seen and (seen == false and "The colours come when the generation is finished." or "Draw the navmesh to see its colours here.") or nil
		local now = words or string.format("%d %s %s %s %s %s", seen.marks, tostring(seen.plain), tostring(seen.ladder), tostring(seen.unused), tostring(seen.link), tostring(seen.one))

		if now ~= key then
			local tall = ROW
			key, rows = now, {}
			if seen then rows, tall = M.LegendRows(seen) end
			self:SetTall(tall)
		end
	end

	function legend:Paint(w)
		if words then draw.SimpleText(words, "DermaDefault", 0, ROW / 2, INK, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER) end

		M.PaintRows(rows, 0, 0, w, INK)
	end

	panel:AddItem(legend)

	return legend
end

function M.Build(panel)
	panel:Help("For super admins only.")

	M.BuildServer(panel)

	heading(panel, "Drawings, on your screen only: the navmesh")
	panel:CheckBox("Draw the navmesh", "navmeshng_view_mesh")
	M.Legend(panel)
	panel:NumSlider("Distance (units)", "navmeshng_view_radius", 500, 20000, 0)
	panel:NumSlider("Areas drawn at most", "navmeshng_view_max_draw", 50, 20000, 0)
	panel:NumSlider("Height over the floor", "navmeshng_view_lift", 0, 30, 0)

	local again = panel:Button("Send the mesh again")
	again.DoClick = function() NavMeshNG.NavShowView.AskMine() end
	panel:Help("The navmesh that came with the map against ours: the tool \"Compare navmeshes\" of the tool gun.")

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
