-- THE TOOL "Compare navmeshes" OF THE TOOL GUN, CLIENT (lua/weapons/gmod_tool/stools/navmeshng_compare.lua; owner, 2026-12-30). While it is in the hands of a super admin the navmesh of the map is drawn, also with every box of
-- the Q menu off; reload makes ours beside it (sv_navcompare.lua), then left click draws the one of the map (BEFORE) and right click ours (AFTER). The mesh of the game does not change with the clicks.
-- At the top right (the game writes the help of a tool at the top left): which one it is, the numbers of both, the legend. The clicks come from the server, as those of the other tool, and never fire the tool gun.
--   NavMeshNG.CompareTool: .shown "before" | "after"   .state {working, source, version, before, after = {areas, links, ladders}}   .Show(which)   .Lines() -> title, color, sub, rows   .Selected()   .Activate()

NavMeshNG = NavMeshNG or {}

local T = NavMeshNG.CompareTool or {}
NavMeshNG.CompareTool = T

T.MODE = "navmeshng_compare"
T.ABOUT = "Shows the navmesh that came with the map, then the one NavMeshNG would make, to compare them. Only a drawing: the game keeps the navmesh it has, and nothing is written."
T.SAY = 8 -- s: a message stays
T.WIDE = 420 -- on a screen of 1080 lines

T.shown = T.shown or "before"
T.state = T.state or {}

local ID = "navmeshng_navcompare"
local WHITE, GREY, BACK, MESSAGE = Color(255, 255, 255), Color(170, 178, 190), Color(16, 19, 24, 225), Color(255, 230, 120)
local ASK = Color(255, 90, 70)
T.COLORS = {before = Color(255, 160, 50), after = Color(80, 170, 255)}

local said, saidAt = "", -100
local untilThen, whole = 0, 1 -- the server waits for the second press until then
local fonts -- the scale they were made for
surface.CreateFont("NavMeshNGCompareTool", {font = "Roboto Bk", size = 52, weight = 900})

local function view() return NavMeshNG.NavShowView end

function T.Say(text)
	said, saidAt = text, RealTime()
end

function T.Said()
	return RealTime() - saidAt < T.SAY and said or nil
end

-- how much of the time to press R once more is left, 1 to 0; nil: nothing is asked
function T.Asking()
	local left = untilThen - RealTime()

	return left > 0 and left / whole or nil
end

function T.Show(which)
	if not T.state[which] then
		T.Say(T.state.working and "Our navmesh is not ready yet." or which == "after" and "No AFTER yet: press R to make our navmesh." or "Nothing to show yet.")
		surface.PlaySound("common/wpn_denyselect.wav")

		return
	end

	T.shown = which
	if T.active then view().Compare(which) end

	surface.PlaySound("ui/buttonclick.wav")
end

-- the title, its colour, the line under it, and a row for each of the two: {name, color, on, areas, links, ladders}
function T.Lines()
	local s, rows = T.state, {}

	for _, which in ipairs({"before", "after"}) do
		local n = s[which]
		rows[#rows + 1] = {name = string.upper(which), color = T.COLORS[which], on = which == T.shown, areas = n and string.Comma(n.areas) or "-", links = n and string.Comma(n.links) or "-", ladders = n and string.Comma(n.ladders) or "-"}
	end

	return string.upper(T.shown), T.COLORS[T.shown], T.shown == "before" and "The navmesh the game uses, " .. (s.source or "") or "NavMeshNG, version " .. (s.version or ""), rows
end

-- ours is a picture taken when it was made: nothing follows the map in it (owner, 2026-12-30: he broke a window, its floor stayed red)
function T.Note()
	if T.shown == "after" then return "A frozen picture: bots do not use this navmesh. Break a window or open a door, the drawing does not change. In real use it does." end
end

-- what to do next
function T.Hint()
	if T.state.working then return "Making our navmesh, see the bar at the top." end
	if T.state.before and not T.state.after then return "Press R to make ours and compare." end
end

-- everything grows with the screen: made for 1080 lines. For the panel only: while the screen of the tool gun is drawn ScrH() is its height (256), and a font made again at each frame fills the game until it stops
-- ("overflow", 2026-12-30)
local function makeFonts()
	local k = math.max(ScrH() / 1080, 0.7)

	if fonts ~= k then
		fonts = k
		surface.CreateFont("NavMeshNGCompareTitle", {font = "Roboto Bk", size = math.Round(76 * k), weight = 900})
		surface.CreateFont("NavMeshNGCompareText", {font = "Roboto", size = math.Round(20 * k), weight = 500})
	end

	return k
end

function T.Wrap(text, wide, measure)
	local lines, line = {}, ""

	for word in string.gmatch(text, "%S+") do
		local longer = line == "" and word or line .. " " .. word

		if line ~= "" and measure(longer) > wide then
			lines[#lines + 1] = line
			line = word
		else
			line = longer
		end
	end

	if line ~= "" then lines[#lines + 1] = line end

	return lines
end

-- the question in large, in the middle: a text that changes in a corner is not seen
local function drawQuestion(k)
	local left = T.Asking()

	if not left then return end

	local w, h = 760 * k, 170 * k
	local x, y = (ScrW() - w) / 2, ScrH() * 0.2
	local beat = math.abs(math.sin(RealTime() * 5))
	draw.RoundedBox(h / 2, x, y, w, h, Color(200 + 45 * beat, 50, 40))
	draw.RoundedBox(h / 2 - 6 * k, x + 6 * k, y + 6 * k, w - 12 * k, h - 12 * k, BACK)
	draw.SimpleText("PRESS R AGAIN", "NavMeshNGCompareTitle", x + w / 2, y + 60 * k, ASK, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	draw.SimpleText("to confirm: make our navmesh", "NavMeshNGCompareText", x + w / 2, y + 112 * k, WHITE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	surface.SetDrawColor(ASK)
	surface.DrawRect(x + (w - 420 * k * left) / 2, y + 134 * k, 420 * k * left, 6 * k)
end

function T.DrawHUD()
	T.Activate()

	if not LocalPlayer():IsSuperAdmin() then return end

	local k = makeFonts()
	drawQuestion(k)

	local title, color, sub, rows = T.Lines()
	local w, pad, step = T.WIDE * k, 18 * k, 24 * k
	local x, y = ScrW() - w - 20 * k, 20 * k
	surface.SetFont("NavMeshNGCompareText")

	local function measure(t) return (surface.GetTextSize(t)) end

	local text = T.Said() or T.Hint()
	local words = text and T.Wrap(text, w - 2 * pad, measure) or {}
	local under = T.Wrap(sub, w - 2 * pad, measure)
	local note = T.Note()
	note = note and T.Wrap(note, w - 2 * pad, measure) or {}
	local seen = T.state[T.shown] and view().In(T.shown, view().Seen)
	local legend, tall = {}, 0
	if seen then legend, tall = NavMeshNG.Menu.LegendRows(seen) end

	local h = 84 * k + (#under + #note + #rows + 1 + #words) * step + (words[1] and 8 * k or 0) + (tall > 0 and (tall + 8) * k or 0) + 14 * k
	draw.RoundedBox(6, x, y, w, h, BACK)
	surface.SetDrawColor(color)
	surface.DrawRect(x, y, 8 * k, h)
	draw.SimpleText(title, "NavMeshNGCompareTitle", x + pad, y + 2 * k, color)
	y = y + 78 * k

	local function line(t, ink)
		draw.SimpleText(t, "NavMeshNGCompareText", x + pad, y, ink)
		y = y + step
	end

	for _, l in ipairs(under) do line(l, WHITE) end
	for _, l in ipairs(note) do line(l, MESSAGE) end

	y = y + 6 * k

	local at = {areas = x + 190 * k, links = x + 295 * k, ladders = x + w - pad}

	for name, right in pairs(at) do draw.SimpleText(name, "NavMeshNGCompareText", right, y, GREY, TEXT_ALIGN_RIGHT) end

	y = y + step

	for _, r in ipairs(rows) do
		for name, right in pairs(at) do draw.SimpleText(r[name], "NavMeshNGCompareText", right, y, r.on and WHITE or GREY, TEXT_ALIGN_RIGHT) end

		line(r.name, r.color)
	end

	if words[1] then
		y = y + 8 * k
		for _, l in ipairs(words) do line(l, T.Said() and MESSAGE or GREY) end
	end

	if tall > 0 then NavMeshNG.Menu.PaintRows(legend, x + pad, y + 8 * k, w - 2 * pad, WHITE, k, "NavMeshNGCompareText") end
end

function T.DrawScreen(w, h)
	if T.Asking() then
		surface.SetDrawColor(210, 40, 30, 255)
		surface.DrawRect(0, 0, w, h)
		draw.SimpleText("R AGAIN", "NavMeshNGCompareTool", w / 2, h / 2 - 24, WHITE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
		draw.SimpleText("to confirm", "DermaLarge", w / 2, h / 2 + 30, WHITE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)

		return
	end

	surface.SetDrawColor(18, 22, 28, 255)
	surface.DrawRect(0, 0, w, h)
	draw.SimpleText(string.upper(T.shown), "NavMeshNGCompareTool", w / 2, h / 2 - 30, T.COLORS[T.shown], TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	draw.SimpleText(T.state.working and "working..." or T.state.after and "left / right click" or "R: make ours", "DermaLarge", w / 2, h / 2 + 30, WHITE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- From the first frame with this tool in the hands to the last one

function T.Selected()
	local ply = LocalPlayer()
	local weapon = IsValid(ply) and ply:Alive() and ply:GetActiveWeapon()

	return IsValid(weapon) and weapon:GetClass() == "gmod_tool" and GetConVarString("gmod_toolmode") == T.MODE and ply:IsSuperAdmin()
end

local function ask(on)
	T.active = on
	view().Compare(on and T.shown or nil)
	net.Start(ID .. "_ask")
	net.WriteBool(on)
	net.SendToServer()
end

function T.Activate()
	if T.active or not T.Selected() then return end

	ask(true)

	NavMeshNG.SafeTimer(ID, 0.2, 0, function()
		if T.Selected() then return end

		timer.Remove(ID)
		ask(false)
	end)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- What the server sends

function T.OnState(s, text, left)
	if left and left > 0 then surface.PlaySound("buttons/button17.wav") end
	untilThen, whole = RealTime() + (left or 0), math.max(left or 0, 0.01)
	local had = T.state.after
	T.state = s

	for _, which in ipairs({"before", "after"}) do
		if not s[which] then view().Forget(which) end
	end

	-- ours has just come: it is shown; gone: the one of the map
	if s.after and not had then T.shown = "after" elseif not s.after then T.shown = "before" end
	if T.active then view().Compare(T.shown) end
	if text ~= "" then T.Say(text) end
end

net.Receive(ID .. "_state", function()
	local s = {working = net.ReadBool(), source = net.ReadString()}
	local text = net.ReadString()
	s.version = net.ReadUInt(16)
	local left = net.ReadFloat()

	for _, which in ipairs({"before", "after"}) do
		if net.ReadBool() then s[which] = {areas = net.ReadUInt(32), links = net.ReadUInt(32), ladders = net.ReadUInt(16)} end
	end

	T.OnState(s, text, left)
end)

net.Receive(ID, function()
	view().In(net.ReadBool() and "after" or "before", view().Receive)
end)

net.Receive(ID .. "_click", function()
	T.Show(net.ReadBool() and "after" or "before")
end)

function T.BuildPanel(panel)
	panel:Help(T.ABOUT)
	panel:Help("Left click: BEFORE, the navmesh of the map.\nRight click: AFTER, the one of NavMeshNG.\nReload (R): make ours. It asks once more; bots use ours until it is done.")
	panel:Help("For super admins. Load the map with \"Generate automatically on new maps\" off (Utilities, NavMeshNG), else ours has already taken the place.")
	panel:NumSlider("Distance (units)", "navmeshng_view_radius", 500, 20000, 0)
	panel:NumSlider("Areas drawn at most", "navmeshng_view_max_draw", 50, 20000, 0)
	panel:NumSlider("Height over the floor", "navmeshng_view_lift", 0, 30, 0)
end
