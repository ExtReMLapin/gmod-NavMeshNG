-- THE TOOL "Buildings and rooms" OF THE TOOL GUN, CLIENT (lua/weapons/gmod_tool/stools/navmeshng_roomview.lua; owner, 2026-12-26): goes round what NavMeshNG found on the map, one building then one room at a time.
--   left click   the building aimed at; aimed at again: the room aimed at
--   right click  the next building, then none (run key: the previous one)
--   reload       the next room of the building, then all of them (run key: the previous one)
-- The drawing is cl_rooms.lua's (V.Focus: only what is selected), the names and the screen of the tool gun are here. It lasts while the tool is in the hands: no permanent hook. Super admins only.
-- The clicks come from the server (TOOL:LeftClick... run there; in singleplayer they never run on the client), message navmeshng_roomtool.
-- The idea and the look come from gHomes (ExtReMLapin, MIT: right click goes round the list, the screen of the tool gun says which one) and from the room tool of the soldier addon.
--   NavMeshNG.RoomTool: .sel {building, room}   .Cycle(i, n, dir)   .Act(action, back)   .Aim(map, roomAt, hit, normal, stand)   .Labels(map, sel, eye)   .ScreenLines(map, sel)   .Selected()   .Activate()

NavMeshNG = NavMeshNG or {}

local T = NavMeshNG.RoomTool or {}
NavMeshNG.RoomTool = T

T.MODE = "navmeshng_roomview"
T.ABOUT = "NavMeshNG finds the buildings, rooms, doors and windows of a map, for other addons to use (bots, minimaps, sounds...). This tool only shows what it found: it changes nothing in the game, and if no addon you have uses it, you can ignore it."
T.LEFT, T.RIGHT, T.RELOAD = 0, 1, 2

local ID = "navmeshng_roomtool"
local NEAR_BUILDINGS, NEAR_LABELS, NEAR_OPENINGS = 6, 40, 12
local WALL = 48 -- a wall or a roof stands just outside the floor of its rooms
local METRE = 52.49 -- units

local WHITE, GREY, ORANGE, BLUE = Color(255, 255, 255), Color(165, 175, 190), Color(255, 170, 60), Color(120, 190, 255)

local fonts -- made at the first screen

T.sel = T.sel or {building = 0, room = 0}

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

function T.Select(building, room)
	T.sel = {building = building, room = room}
	labelsAt = 0
	NavMeshNG.RoomsView.Focus(T.sel)
end

function T.Act(action, back)
	local map = NavMeshNG.Rooms.map

	if not map then return end

	local sel, dir = T.sel, back and -1 or 1

	if action == T.RIGHT then
		T.Select(T.Cycle(sel.building, #map.buildings, dir), 0)
	elseif action == T.RELOAD then
		local list = map.buildings[sel.building] and map.buildings[sel.building].rooms

		if not list then return end

		local at = table.KeyFromValue(list, sel.room) or 0
		T.Select(sel.building, list[T.Cycle(at, #list, dir)] or 0)
	else
		local ply = LocalPlayer()
		local trace = ply:GetEyeTrace()
		local building, room = T.Aim(map, NavMeshNG.Rooms.At, trace.HitPos, trace.HitNormal, ply:GetPos())

		-- the building first, its room at the next click; a tunnel is a room of no building
		if building > 0 and building ~= sel.building then room = 0 end

		T.Select(building, room)
	end
end

net.Receive("navmeshng_roomtool", function()
	T.Act(net.ReadUInt(2), net.ReadBool())
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The names in the level: {pos, text, color}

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

		return nearest(out, eye, NEAR_LABELS)
	end

	local r = map.rooms[sel.room]

	for _, id in ipairs(r.openings) do
		local o = map.openings[id]
		local other = o.rooms[1] == sel.room and o.rooms[2] or o.rooms[1]
		out[#out + 1] = {pos = o.center, text = o.kind .. (other > 0 and " to room " .. other or " to the outside"), color = BLUE}
	end

	nearest(out, eye, NEAR_OPENINGS)
	table.insert(out, 1, {pos = r.center + Vector(0, 0, 48), text = "Room " .. sel.room, color = ORANGE})

	return out
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The screen of the tool gun: {text, big, color}

function T.ScreenLines(map, sel)
	local out = {}

	local function add(text, color, big) out[#out + 1] = {text = text, color = color or WHITE, big = big} end

	if not NavMeshNG.RoomsView.MayDraw(LocalPlayer()) then
		add("Super admins", ORANGE, true)
		add("only", ORANGE, true)

		return out
	end

	if NavMeshNG.RoomsView.Waiting() then
		add("Waiting for", GREY)
		add("the server", GREY)

		return out
	end

	if not map then
		add("No rooms yet", ORANGE, true)
		add("They need a navmesh", GREY)
		add("made or loaded first", GREY)

		return out
	end

	local b = map.buildings[sel.building]

	if not b and sel.room == 0 then
		add(several(#map.buildings, "building"), ORANGE, true)
		add(several(#map.rooms, "room"))
		add("LMB: the one you aim at", GREY)
		add("RMB: the first one", GREY)

		return out
	end

	if b then add("Building " .. sel.building .. " / " .. #map.buildings, ORANGE, true) else add("Tunnel", ORANGE, true) end

	if sel.room == 0 then
		add(several(#b.rooms, "room") .. ", " .. several(#b.levels, "level"))
		add(several(#b.exits, "way") .. " out or view")
		add("RMB: next building", GREY)
		add("R: its rooms", GREY)
	else
		local r = map.rooms[sel.room]
		add("Room " .. sel.room, WHITE, true)

		if b then add(table.KeyFromValue(b.rooms, sel.room) .. " of " .. #b.rooms .. ", level " .. r.level) end

		add(metres(r.length) .. " x " .. metres(r.width) .. ", " .. several(#r.openings, "opening"))
		add("R: next room", GREY)
	end

	return out
end

function T.DrawScreen(w, h)
	T.Activate()

	if not fonts then
		fonts = true
		surface.CreateFont("NavMeshNGToolBig", {font = "Roboto Bk", size = 34, weight = 900})
		surface.CreateFont("NavMeshNGTool", {font = "Roboto Bk", size = 24, weight = 700})
	end

	surface.SetDrawColor(18, 22, 28, 255)
	surface.DrawRect(0, 0, w, h)
	local y = 30

	for _, l in ipairs(T.ScreenLines(NavMeshNG.Rooms.map, T.sel)) do
		draw.SimpleText(l.text, l.big and "NavMeshNGToolBig" or "NavMeshNGTool", w / 2, y, l.color, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
		y = y + (l.big and 44 or 36)
	end
end

function T.DrawHUD()
	T.Activate()
	local map = NavMeshNG.Rooms.map

	if not map or not NavMeshNG.RoomsView.MayDraw(LocalPlayer()) then return end

	if RealTime() >= labelsAt then labels, labelsAt = T.Labels(map, T.sel, EyePos()), RealTime() + 0.2 end

	for _, l in ipairs(labels) do
		local p = l.pos:ToScreen()

		if p.visible then draw.SimpleTextOutlined(l.text, "DermaDefaultBold", p.x, p.y, l.color, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, color_black) end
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

	T.key, T.sel = map.key, {building = 0, room = 0}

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
	panel:Help("Super admins only.")
	panel:CheckBox("See the selection through the walls", "navmeshng_roomview_xray")
	panel:Help("Buildings:")
	local buildings = list(panel, 200, "Building", "Rooms", "Levels")
	function buildings:OnRowSelected(_, line) T.Select(line.id, 0) end
	panel:Help("Rooms of the building:")
	local rooms = list(panel, 200, "Room", "Level", "Openings")
	function rooms:OnRowSelected(_, line) T.Select(T.sel.building, line.id) end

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
