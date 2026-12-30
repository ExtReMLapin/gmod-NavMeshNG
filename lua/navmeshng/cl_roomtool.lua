-- THE TOOL "Buildings and rooms" OF THE TOOL GUN, CLIENT (lua/weapons/gmod_tool/stools/navmeshng_roomview.lua; owner, 2026-12-26): goes round what NavMeshNG found on the map. The screen of the tool gun
-- is a menu: the buttons and what each one does now, then a list, the buildings or the rooms of one of them.
--   right click  the next line of the list, the first one is "All" (run key: the previous one)
--   reload       into the rooms of the building selected, and back
--   left click   what is aimed at: a building, or a room in the list of the rooms
-- The clicks never fire the tool gun. The drawing is cl_rooms.lua's (V.Focus: only what is selected), the names and the screen are here. It lasts while the tool is in the hands: no permanent hook. Super admins only.
-- The clicks come from the server (TOOL:LeftClick... run there; in singleplayer they never run on the client), message navmeshng_roomtool.
-- The idea and the look come from gHomes (ExtReMLapin, MIT: the buttons and the list on the screen of the tool gun, right click goes round it) and from the room tool of the soldier addon.
--   NavMeshNG.RoomTool: .sel {building, room, list = "buildings" | "rooms"}   .Cycle(i, n, dir)   .Act(action, back)   .Aim(map, roomAt, hit, normal, stand)   .Labels(map, sel, eye)
--   .Buttons(sel) -> {{key, text, name}}   .Information(sel) (the texts at the top left)   .Rows(map, sel) -> rows, title, first, total   .Trouble(map) -> why there is nothing | nil   .Selected()   .Activate()

NavMeshNG = NavMeshNG or {}

local T = NavMeshNG.RoomTool or {}
NavMeshNG.RoomTool = T

T.MODE = "navmeshng_roomview"
T.ABOUT = "NavMeshNG finds the buildings, rooms, doors and windows of a map, for other addons to use (bots, minimaps, sounds...). This tool only shows what it found: it changes nothing in the game, and if no addon you have uses it, you can ignore it."
T.LEFT, T.RIGHT, T.RELOAD = 0, 1, 2
T.LINES = 6 -- of the list on the screen

local ID = "navmeshng_roomtool"
local NEAR_BUILDINGS, NEAR_LABELS, NEAR_OPENINGS = 6, 16, 12
local WALL = 48 -- a wall or a roof stands just outside the floor of its rooms
local METRE = 52.49 -- units

local WHITE, GREY, ORANGE, BLUE = Color(255, 255, 255), Color(165, 175, 190), Color(255, 170, 60), Color(120, 190, 255)

local fonts -- made at the first screen

T.sel = T.sel or {building = 0, room = 0, list = "buildings"}

local labels, labelsAt = {}, 0

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The selection

-- 0 (none) then 1 .. n, round
function T.Cycle(i, n, dir)
	return (i + dir) % (n + 1)
end

-- the room and the building at the point aimed at; else the smallest building whose walls hold the point; else where the player stands
function T.Aim(map, roomAt, hit, normal, stand)
	local room = roomAt(hit + normal * 8)

	if room > 0 then return map.rooms[room].building, room end

	local best, size

	for id, b in ipairs(map.buildings) do
		if hit.x > b.mins.x - WALL and hit.x < b.maxs.x + WALL and hit.y > b.mins.y - WALL and hit.y < b.maxs.y + WALL and hit.z > b.mins.z - WALL and hit.z < b.maxs.z + WALL then
			local s = (b.maxs.x - b.mins.x) * (b.maxs.y - b.mins.y)

			if not size or s < size then best, size = id, s end
		end
	end

	if best then return best, 0 end

	room = roomAt(stand)

	return room > 0 and map.rooms[room].building or 0, room
end

function T.Select(building, room, list)
	T.sel = {building = building, room = room, list = list or T.sel.list}
	labelsAt = 0
	NavMeshNG.RoomsView.Focus(T.sel, not T.Selected()) -- a line of the panel can be clicked without the tool in the hands
end

local NEXT, OPEN, NO = "ui/buttonrollover.wav", "ui/buttonclick.wav", "common/wpn_denyselect.wav"

function T.Act(action, back)
	local map = NavMeshNG.Rooms.map

	if not map then return end

	local sel, dir = T.sel, back and -1 or 1
	local rooms = map.buildings[sel.building] and map.buildings[sel.building].rooms
	local sound = NEXT

	if action == T.RIGHT then
		if sel.list == "rooms" and rooms then
			T.Select(sel.building, rooms[T.Cycle(table.KeyFromValue(rooms, sel.room) or 0, #rooms, dir)] or 0)
		else
			T.Select(T.Cycle(sel.building, #map.buildings, dir), 0, "buildings")
		end
	elseif action == T.RELOAD then
		if rooms then
			T.Select(sel.building, 0, sel.list == "rooms" and "buildings" or "rooms")
			sound = OPEN
		else
			sound = NO
		end
	else
		local ply = LocalPlayer()
		local trace = ply:GetEyeTrace()
		local building, room = T.Aim(map, NavMeshNG.Rooms.At, trace.HitPos, trace.HitNormal, ply:GetPos())

		if building > 0 then
			T.Select(building, sel.list == "rooms" and room or 0)
			sound = OPEN
		elseif room > 0 then
			T.Select(0, room, "buildings") -- a tunnel is a room of no building
			sound = OPEN
		else
			sound = NO
		end
	end

	surface.PlaySound(sound)
end

net.Receive("navmeshng_roomtool", function()
	T.Act(net.ReadUInt(2), net.ReadBool())
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The names in the level: {pos, text, color, pin}; pin = the selection: at the edge of the screen, with an arrow, when it is out of view

local function several(n, word)
	return n .. " " .. word .. (n == 1 and "" or "s")
end

local function nearest(list, eye, max)
	table.sort(list, function(a, b) return a.pos:DistToSqr(eye) < b.pos:DistToSqr(eye) end)

	for i = #list, max + 1, -1 do list[i] = nil end

	return list
end

local function metres(units)
	return math.Round(units / METRE) .. " m"
end

function T.Labels(map, sel, eye)
	local out = {}

	if sel.building == 0 and sel.room == 0 then
		for id, b in ipairs(map.buildings) do
			local pos = (b.mins + b.maxs) / 2
			out[id] = {pos = pos, text = "Building " .. id .. " (" .. several(#b.rooms, "room") .. ", " .. metres(pos:Distance(eye)) .. ")", color = ORANGE}
		end

		return nearest(out, eye, NEAR_BUILDINGS)
	end

	if sel.room == 0 then
		for _, id in ipairs(map.buildings[sel.building].rooms) do
			local r = map.rooms[id]
			out[#out + 1] = {pos = r.center + Vector(0, 0, 48), text = "Room " .. id, color = WHITE}
		end

		nearest(out, eye, NEAR_LABELS)
		local b = map.buildings[sel.building]
		local pos = (b.mins + b.maxs) / 2
		table.insert(out, 1, {pos = Vector(pos.x, pos.y, b.maxs.z), text = "Building " .. sel.building .. ", " .. metres(pos:Distance(eye)), color = ORANGE, pin = true})

		return out
	end

	local r = map.rooms[sel.room]

	for _, id in ipairs(r.openings) do
		local o = map.openings[id]
		local other = o.rooms[1] == sel.room and o.rooms[2] or o.rooms[1]
		out[#out + 1] = {pos = o.center, text = o.kind .. (other > 0 and " to room " .. other or " to the outside"), color = BLUE}
	end

	nearest(out, eye, NEAR_OPENINGS)
	local pos = r.center + Vector(0, 0, 48)
	table.insert(out, 1, {pos = pos, text = "Room " .. sel.room .. ", " .. metres(pos:Distance(eye)), color = ORANGE, pin = true})

	return out
end

-- where the name of a thing out of view goes: dir = forward, left, up from the eye -> x, y, and the way of the arrow (degrees, 0 = right, 90 = down)
function T.Edge(dir, w, h)
	local dx, dy = -dir.y, -dir.z

	if dx * dx + dy * dy < 1 then dx, dy = 0, 1 end

	local rx, ry = w / 2 - 50, h / 2 - 50
	local k = math.min(rx / math.max(math.abs(dx), 1e-3), ry / math.max(math.abs(dy), 1e-3))

	return w / 2 + dx * k, h / 2 + dy * k, math.deg(math.atan2(dy, dx))
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The buttons: on the screen of the tool gun and at the top left. name = the text of the language, its start gives the icon of the game

local PICK = {key = "left", name = "left", text = "Pick by aiming"}
local NEXT_BUILDING, NEXT_ROOM = {key = "right", name = "right", text = "Next building"}, {key = "right", name = "right_room", text = "Next room"}
local ROOMS, BACK = {key = "reload", name = "reload", text = "See its rooms"}, {key = "reload", name = "reload_back", text = "Back to buildings"}

function T.Buttons(sel)
	if sel.list == "rooms" then return {PICK, NEXT_ROOM, BACK} end
	if sel.building > 0 then return {PICK, NEXT_BUILDING, ROOMS} end

	return {PICK, NEXT_BUILDING}
end

function T.Information(sel)
	local out = {}

	for i, b in ipairs(T.Buttons(sel)) do out[i] = {name = b.name} end

	out[#out + 1] = {name = "info_back"}

	return out
end

-- why there is nothing to show, line by line
function T.Trouble(map)
	if not NavMeshNG.RoomsView.MayDraw(LocalPlayer()) then return "Super admins\nonly" end
	if NavMeshNG.RoomsView.Waiting() then return "Waiting for\nthe server..." end
	if not map then return "No rooms yet.\nThey come after\nthe navmesh of\nthis map." end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The list: T.LINES lines around the selected one. rows = {{text, on, color}}, first = the place of the first of them among the total

function T.Rows(map, sel)
	local V = NavMeshNG.RoomsView
	local b = map.buildings[sel.building]
	local inside = sel.list == "rooms" and b ~= nil
	local list = inside and b.rooms or map.buildings
	local at = inside and (table.KeyFromValue(list, sel.room) or 0) or not inside and sel.building
	local title

	if inside then
		title = "Building " .. sel.building .. ": " .. (at > 0 and at .. " / " .. #list or several(#list, "room"))
	elseif b then
		title = "Building " .. at .. " / " .. #list
	else
		title = sel.room > 0 and "Tunnel, room " .. sel.room or several(#list, "building")
	end

	local total = #list + 1
	local first = math.Clamp(at + 1 - math.floor(T.LINES / 2), 1, math.max(1, total - T.LINES + 1))
	local rows = {}

	for i = first, math.min(total, first + T.LINES - 1) do
		local row = {on = i == at + 1 and (inside or sel.room == 0), text = "All"}

		if i > 1 and inside then
			local id = list[i - 1]
			local r = map.rooms[id]
			row.text = "Room " .. id .. ", " .. math.Round(r.length / METRE) .. " x " .. metres(r.width)
			row.color = V.RoomColor(id)
		elseif i > 1 then
			row.text = "Building " .. i - 1 .. ", " .. several(#list[i - 1].rooms, "room")
			row.color = V.BuildingColor(i - 1)
		end

		rows[#rows + 1] = row
	end

	return rows, title, first, total
end

local icons = {}
local bar = 0 -- the top of the thin bar beside the list, 0 to 1

function T.DrawScreen(w, h)
	T.Activate()

	if not fonts then
		fonts = true
		surface.CreateFont("NavMeshNGToolBig", {font = "Roboto Bk", size = 27, weight = 900})
		surface.CreateFont("NavMeshNGTool", {font = "Roboto Bk", size = 21, weight = 700})

		for key, name in pairs({left = "gui/lmb.png", right = "gui/rmb.png", reload = "gui/r.png"}) do icons[key] = Material(name, "smooth ignorez") end -- ignorez: else the scene hides them on this screen
	end

	surface.SetDrawColor(18, 22, 28, 255)
	surface.DrawRect(0, 0, w, h)
	local map = NavMeshNG.Rooms.map
	local trouble = T.Trouble(map)

	if trouble then
		for i, text in ipairs(string.Explode("\n", trouble)) do draw.SimpleText(text, "NavMeshNGToolBig", w / 2, 40 + 34 * i, ORANGE, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER) end

		return
	end

	local y = 5

	for _, b in ipairs(T.Buttons(T.sel)) do
		surface.SetDrawColor(255, 255, 255, 255)
		surface.SetMaterial(icons[b.key])
		surface.DrawTexturedRect(8, y, 24, 24)
		draw.SimpleText(b.text, "NavMeshNGTool", 42, y + 12, WHITE, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		y = y + 26
	end

	local rows, title, first, total = T.Rows(map, T.sel)
	y = 86
	surface.SetDrawColor(ORANGE)
	surface.DrawRect(0, y - 2, w, 2)
	draw.SimpleText(title, "NavMeshNGToolBig", 8, y + 14, ORANGE, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
	y = y + 30

	for _, r in ipairs(rows) do
		if r.on then
			surface.SetDrawColor(20, 100, 20, 255)
			surface.DrawRect(0, y, w - 8, 22)
		end

		if r.color then
			surface.SetDrawColor(r.color.r, r.color.g, r.color.b, 255)
			surface.DrawRect(8, y + 5, 12, 12)
		end

		draw.SimpleText(r.text, "NavMeshNGTool", 28, y + 11, r.on and WHITE or GREY, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		y = y + 23
	end

	-- where one is in the list: a thin bar that slides
	if total > #rows then
		local top, tall = 118, h - 124
		bar = Lerp(math.min(1, RealFrameTime() * 12), bar, (first - 1) / total)
		surface.SetDrawColor(255, 255, 255, 25)
		surface.DrawRect(w - 5, top, 3, tall)
		surface.SetDrawColor(255, 255, 255, 140)
		surface.DrawRect(w - 5, top + tall * bar, 3, tall * #rows / total)
	end
end

-- tool = the object of the stool: its texts at the top left are the buttons of the moment
function T.DrawHUD(tool)
	T.Activate()
	tool.Information = T.Information(T.sel)
	local map = NavMeshNG.Rooms.map

	if not map or not NavMeshNG.RoomsView.MayDraw(LocalPlayer()) then return end

	if RealTime() >= labelsAt then labels, labelsAt = T.Labels(map, T.sel, EyePos()), RealTime() + 0.2 end

	for _, l in ipairs(labels) do
		local p = l.pos:ToScreen()
		local seen = p.visible and p.x > 0 and p.y > 0 and p.x < ScrW() and p.y < ScrH()
		local x, y = p.x, p.y

		if l.pin and not seen then
			local angle
			x, y, angle = T.Edge(WorldToLocal(l.pos, angle_zero, EyePos(), EyeAngles()), ScrW(), ScrH())
			local c, s = math.cos(math.rad(angle)), math.sin(math.rad(angle))
			local ax, ay = x + c * 20, y + s * 20
			draw.NoTexture()
			surface.SetDrawColor(l.color)
			surface.DrawPoly({{x = ax + c * 12, y = ay + s * 12}, {x = ax - s * 8, y = ay + c * 8}, {x = ax + s * 8, y = ay - c * 8}})
			-- the text goes inwards, clear of the arrow whatever its length
			surface.SetFont("DermaLarge")
			local tw, th = surface.GetTextSize(l.text)
			x, y = math.Clamp(x - c * (tw / 2 + 8), tw / 2 + 8, ScrW() - tw / 2 - 8), y - s * (th / 2 + 8)
		end

		if seen or l.pin then draw.SimpleTextOutlined(l.text, l.pin and "DermaLarge" or "DermaDefaultBold", x, y, l.color, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, color_black) end
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- From the first frame with this tool in the hands to the last one

function T.Selected()
	local ply = LocalPlayer()
	local weapon = IsValid(ply) and ply:Alive() and ply:GetActiveWeapon()

	return IsValid(weapon) and weapon:GetClass() == "gmod_tool" and GetConVarString("gmod_toolmode") == T.MODE
end

function T.Activate()
	if timer.Exists(ID) or not T.Selected() then return end

	NavMeshNG.RoomsView.Focus(T.sel)

	NavMeshNG.SafeTimer(ID, 0.2, 0, function()
		if T.Selected() then return end

		timer.Remove(ID)
		NavMeshNG.RoomsView.Focus(nil)
	end)
end

-- what the server sent (cl_rooms.lua): another result has other numbers, the same one keeps the selection
function T.OnMap(map)
	labelsAt = 0

	if not map or map.key == T.key then return end

	T.key, T.sel = map.key, {building = 0, room = 0, list = "buildings"}

	if NavMeshNG.RoomsView.focus then NavMeshNG.RoomsView.focus = T.sel end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The panel of the tool

local function list(panel, tall, ...)
	local l = vgui.Create("DListView")
	l:SetTall(tall)
	l:SetMultiSelect(false)

	for _, name in ipairs({...}) do l:AddColumn(name) end

	panel:AddItem(l)

	return l
end

function T.BuildPanel(panel)
	panel:Help(T.ABOUT)
	panel:Help("Take the tool gun: its screen shows the buttons to press and the list you go round. Super admins only.")
	panel:CheckBox("See the selection through the walls", "navmeshng_roomview_xray")
	panel:Help("Buildings:")
	local buildings = list(panel, 200, "Building", "Rooms", "Levels")
	function buildings:OnRowSelected(_, line) T.Select(line.id, 0, "buildings") end
	panel:Help("Rooms of the building:")
	local rooms = list(panel, 200, "Room", "Level", "Openings")
	function rooms:OnRowSelected(_, line) T.Select(T.sel.building, line.id, "rooms") end

	-- the lists follow the map and the selection; Think runs only while the panel is on the screen
	local map, building

	function buildings:Think()
		local now = NavMeshNG.Rooms.map

		if now ~= map then
			map, building = now, nil
			self:Clear()

			for id, b in ipairs(now and now.buildings or {}) do self:AddLine(id, #b.rooms, #b.levels).id = id end
		end

		if T.sel.building == building then return end

		building = T.sel.building
		rooms:Clear()

		for _, id in ipairs(now and now.buildings[building] and now.buildings[building].rooms or {}) do
			rooms:AddLine(id, now.rooms[id].level, #now.rooms[id].openings).id = id
		end
	end
end
