-- THE ROOMS, CLIENT: three drawings for a super admin, switched in the panel of the Q menu (cl_navmenu.lua), and one line of text that says which room he is in.
--   navmeshng_rooms_show             the floor of each room in its own colour, two rooms that touch never alike
--   navmeshng_rooms_show_openings    a frame in each opening, a colour a kind (blue door, green passage, yellow window, orange ledge, violet stairs, white ladder)
--   navmeshng_rooms_show_buildings   a box around each building in its colour, and that colour on the floors when the rooms are not drawn
-- The server sends the rooms only while one of them is on (sv_rooms.lua), so NavMeshNG.Rooms answers on this client only then.
-- What does not move is written once in meshes (parts: a piece of a room, or some openings), made the first time they are near; a frame draws the near ones in front, V.MAX_QUADS quads at most.
--   NavMeshNG.RoomsView: .OnData(index, count, data)   .Sync()   .Parts()   .Select(parts, eye)   .InFront(box, eye, forward)   .Hues(boxes)   .HudLine(pos)   .StatusText()   .MayDraw(ply)   .Drawing()
--   .Focus({building, room} or nil)   the tool of the tool gun (cl_roomtool.lua): only this building or this room is drawn, whatever the switches; 0, 0 = the buildings around

NavMeshNG = NavMeshNG or {}

local V = NavMeshNG.RoomsView or {}
NavMeshNG.RoomsView = V

local ID = "navmeshng_rooms"
local RANGE = 3000
local PART = 256 -- rects, or openings, in one mesh at most
local LIFT = 2 -- over the floor, or the two flicker
local FROM_SCRATCH = 4 -- meshes made in one frame at most

V.MAX_QUADS = 6000
V.LINGER = 30 -- seconds

local LINGER = "navmeshng_rooms_linger"

local rooms = CreateClientConVar("navmeshng_rooms_show", "0", false, false, "Draw the rooms of the level around you: a floor colour for each (super admins)")
local openings = CreateClientConVar("navmeshng_rooms_show_openings", "0", false, false, "Draw the openings between the rooms around you: a frame coloured by kind (super admins)")
local buildings = CreateClientConVar("navmeshng_rooms_show_buildings", "0", false, false, "Draw the buildings around you: a box for each (super admins)")

local xray = CreateClientConVar("navmeshng_roomview_xray", "1", true, false, "The tool \"Buildings and rooms\": see the selection through the walls")

local parts -- the pieces of what is drawn, nil = to be cut again
local near, nextSelect = nil, 0
local buildingHues, roomHues

function V.MayDraw(ply)
	return ply ~= nil and ply:IsSuperAdmin() == true
end

-- the meshes are not garbage: they are destroyed by hand
local function free()
	for _, p in ipairs(parts or {}) do
		if p.mesh then p.mesh:Destroy() end

		p.mesh = nil
	end

	parts, near = nil, nil
end

V.Free = free

-- the colours of the drawing, for the list of the tool
local colorOf

function V.RoomColor(id) return colorOf("rooms", id) end

function V.BuildingColor(id) return colorOf("buildings", id) end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- What the server sends

local pieces, expected
local sides = {} -- [opening] = {foot, head, normal, width}: where the ladders are and the side they are climbed from
local drawing, answered = false, false

local function keep(map)
	free()
	buildingHues, roomHues, sides = nil, nil, {}
	NavMeshNG.Rooms.Set(map, map and "received", game.GetMap())

	if NavMeshNG.RoomTool then NavMeshNG.RoomTool.OnMap(map) end
end

function V.OnData(index, count, data)
	if not drawing then return end

	if count > 0 then
		if index == 0 then
			pieces, expected = {data}, count
		elseif pieces and expected == count and index == #pieces then
			pieces[#pieces + 1] = data
		else
			pieces = nil

			return
		end

		if #pieces < expected then return end
	end

	local bytes = count > 0 and util.Decompress(table.concat(pieces)) or nil
	pieces, answered = nil, true
	timer.Remove(ID)
	keep((NavMeshNG.RoomMap.Decode(bytes)))
end

net.Receive("navmeshng_rooms_data", function()
	local index, count, length = net.ReadUInt(16), net.ReadUInt(16), net.ReadUInt(16)

	V.OnData(index, count, length > 0 and net.ReadData(length) or "")
end)

-- they come after the rooms they belong to
function V.OnLadders(list)
	if not drawing or not NavMeshNG.Rooms.map then return end

	sides = {}

	for _, l in ipairs(list) do sides[l.id] = l end

	free()
end

net.Receive("navmeshng_rooms_ladders", function()
	local list = {}

	for i = 1, net.ReadUInt(16) do
		list[i] = {id = net.ReadUInt(16), foot = net.ReadVector(), head = net.ReadVector(), normal = net.ReadNormal(), width = net.ReadUInt(8)}
	end

	V.OnLadders(list)
end)

local function want(on)
	if not V.MayDraw(LocalPlayer()) then return end

	net.Start("navmeshng_rooms_want")
	net.WriteBool(on)
	net.SendToServer()
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The colours

local TOUCH = 48 -- the thickness of a wall or of a floor

-- do they share a wall or a floor (a corner does not count)?
local function touch(a, b)
	local dx = math.max(a.mins.x, b.mins.x) - math.min(a.maxs.x, b.maxs.x)

	if dx >= TOUCH then return false end

	local dy, dz = math.max(a.mins.y, b.mins.y) - math.min(a.maxs.y, b.maxs.y), math.max(a.mins.z, b.mins.z) - math.min(a.maxs.z, b.maxs.z)

	return dy < TOUCH and dz < TOUCH and (dx < 0 and 1 or 0) + (dy < 0 and 1 or 0) + (dz < 0 and 1 or 0) >= 2
end

-- a hue (0 .. 330) for each box, as far as can be from those of the boxes it touches; among equals the one used the least
function V.Hues(boxes)
	local hues, used = {}, {}

	for h = 0, 330, 30 do used[h] = 0 end

	for i, b in ipairs(boxes) do
		local apart = {}

		for h = 0, 330, 30 do apart[h] = 90 end -- further than that is not more different

		for j = 1, i - 1 do
			if touch(b, boxes[j]) then
				for h = 0, 330, 30 do
					local d = math.abs(h - hues[j])
					apart[h] = math.min(apart[h], d, 360 - d)
				end
			end
		end

		local best = 0

		for h = 30, 330, 30 do
			if apart[h] > apart[best] or apart[h] == apart[best] and used[h] < used[best] then best = h end
		end

		hues[i] = best
		used[best] = used[best] + 1
	end

	return hues
end

local KIND = {
	door = Color(70, 130, 255), passage = Color(60, 230, 90), window = Color(255, 230, 60), breach = Color(255, 60, 60), ledge = Color(255, 150, 40), stairs = Color(200, 90, 255),
	ladder = Color(255, 255, 255)
}

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The parts: {mins, maxs, quads = how many, make(quad)} ; make calls quad(p1, p2, p3, p4, colour, alpha) for each

local function floorParts(out, r, color, alpha)
	for from = 1, #r.rects, PART do
		local to = math.min(from + PART - 1, #r.rects)
		local mins, maxs = Vector(math.huge, math.huge, math.huge), Vector(-math.huge, -math.huge, -math.huge)

		for i = from, to do
			local t = r.rects[i]
			mins.x, mins.y, mins.z = math.min(mins.x, t.x1), math.min(mins.y, t.y1), math.min(mins.z, t.zmin)
			maxs.x, maxs.y, maxs.z = math.max(maxs.x, t.x2), math.max(maxs.y, t.y2), math.max(maxs.z, t.zmax)
		end

		out[#out + 1] = {mins = mins, maxs = maxs, quads = to - from + 1, make = function(quad)
			for i = from, to do
				local t = r.rects[i]
				local z = t.zmin + LIFT
				quad(Vector(t.x1, t.y1, z), Vector(t.x1, t.y2, z), Vector(t.x2, t.y2, z), Vector(t.x2, t.y1, z), color, alpha or 110)
			end
		end}
	end
end

-- a ladder: rails and rungs, on the ladder itself when the server told where it is, else on the line of the climber
local function ladderQuads(o)
	return NavMeshNG.RoomMap.LadderQuads(sides[o.id] or {foot = o.a, head = o.b, width = 24})
end

-- a frame of four ribbons and a thin face
local function frame(o, quad)
	local color = KIND[o.kind] or color_white
	local a, b = o.a, o.b
	local x, y = b.x - a.x, b.y - a.y
	local long = math.sqrt(x * x + y * y)

	if long < 1 then x, y, long = 1, 0, 1 end

	x, y = x / long * 2, y / long * 2
	local low, high = math.min(o.bottom, o.top) + 1, math.max(o.bottom, o.top)

	local function at(p, k, z) return Vector(p.x + x * k, p.y + y * k, z) end

	quad(at(a, 0, low), at(a, 0, high), at(a, 1, high), at(a, 1, low), color, 230)
	quad(at(b, -1, low), at(b, -1, high), at(b, 0, high), at(b, 0, low), color, 230)
	quad(at(a, 0, high - 2), at(a, 0, high), at(b, 0, high), at(b, 0, high - 2), color, 230)
	quad(at(a, 0, low), at(a, 0, low + 2), at(b, 0, low + 2), at(b, 0, low), color, 230)
	quad(at(a, 1, low + 2), at(a, 1, high - 2), at(b, -1, high - 2), at(b, -1, low + 2), color, 35)
end

local function frameParts(out, list)
	-- they come by their rooms, so the neighbours in the list are neighbours in the level; small parts, for the boxes to stay small
	for from = 1, #list, 16 do
		local to = math.min(from + 15, #list)
		local mins, maxs = Vector(math.huge, math.huge, math.huge), Vector(-math.huge, -math.huge, -math.huge)
		local count, ladders = 0, {}

		local function hold(p, low, high)
			mins.x, mins.y, mins.z = math.min(mins.x, p.x - 12), math.min(mins.y, p.y - 12), math.min(mins.z, low)
			maxs.x, maxs.y, maxs.z = math.max(maxs.x, p.x + 12), math.max(maxs.y, p.y + 12), math.max(maxs.z, high)
		end

		for i = from, to do
			local o = list[i]

			for _, p in ipairs({o.a, o.b}) do hold(p, math.min(o.bottom, o.top), math.max(o.bottom, o.top)) end

			if o.kind == "ladder" then
				ladders[i] = ladderQuads(o)

				for _, t in ipairs(ladders[i]) do hold(t[1], t[1].z, t[1].z) hold(t[3], t[3].z, t[3].z) end
			end

			count = count + (ladders[i] and #ladders[i] or 5)
		end

		if count > 0 then
			out[#out + 1] = {mins = mins, maxs = maxs, quads = count, make = function(quad)
				for i = from, to do
					if ladders[i] then
						for _, t in ipairs(ladders[i]) do quad(t[1], t[2], t[3], t[4], KIND.ladder, 230) end
					else
						frame(list[i], quad)
					end
				end
			end}
		end
	end
end

local hsv

function colorOf(kind, id)
	local map = NavMeshNG.Rooms.map
	buildingHues, roomHues = buildingHues or V.Hues(map.buildings), roomHues or V.Hues(map.rooms)
	local hue = (kind == "rooms" and roomHues or buildingHues)[id]

	return hue and hsv(hue) or color_white
end

function hsv(h)
	return HSVToColor(h, 0.8, 1)
end

-- what the tool shows: the building selected, or one room with the others of its building pale; nothing selected: every building in its colour
local function focusParts(out, map, f)
	if f.building == 0 and f.room == 0 then
		for _, r in ipairs(map.rooms) do floorParts(out, r, buildingHues[r.building] and hsv(buildingHues[r.building]) or Color(200, 200, 200)) end

		return
	end

	local b, one = map.buildings[f.building], map.rooms[f.room]

	for _, id in ipairs(b and b.rooms or {f.room}) do
		if map.rooms[id] then floorParts(out, map.rooms[id], hsv(roomHues[id]), one and id ~= f.room and 20 or 120) end
	end

	local list = {}

	for _, id in ipairs((one or b or {openings = {}}).openings) do list[#list + 1] = map.openings[id] end

	frameParts(out, list)
end

function V.Parts()
	if parts then return parts end

	parts = {}
	local map = NavMeshNG.Rooms.map

	if not map then return parts end

	buildingHues, roomHues = buildingHues or V.Hues(map.buildings), roomHues or V.Hues(map.rooms)

	if V.focus then
		focusParts(parts, map, V.focus)

		return parts
	end

	if rooms:GetBool() or buildings:GetBool() then
		local hues = rooms:GetBool() and roomHues

		for id, r in ipairs(map.rooms) do
			floorParts(parts, r, hues and hsv(hues[id]) or buildingHues[r.building] and hsv(buildingHues[r.building]) or Color(200, 200, 200))
		end
	end

	if openings:GetBool() then frameParts(parts, map.openings) end

	return parts
end

local function distance2(b, p)
	local dx = math.max(b.mins.x - p.x, 0, p.x - b.maxs.x)
	local dy = math.max(b.mins.y - p.y, 0, p.y - b.maxs.y)
	local dz = math.max(b.mins.z - p.z, 0, p.z - b.maxs.z)

	return dx * dx + dy * dy + dz * dz
end

-- Select(parts, eye) -> the parts within the range, the nearest first, as many as the cap allows, and their quads
function V.Select(list, eye, range)
	local out, far = {}, {}
	range = range or RANGE

	for _, p in ipairs(list) do
		local d = distance2(p, eye)

		if d <= range * range then
			out[#out + 1] = p
			far[p] = d
		end
	end

	table.sort(out, function(a, b) return far[a] < far[b] end)
	local quads = 0

	for i, p in ipairs(out) do
		if quads + p.quads > V.MAX_QUADS then
			for k = #out, i, -1 do out[k] = nil end

			break
		end

		quads = quads + p.quads
	end

	return out, quads
end

-- is a corner of the box in front of the eye?
function V.InFront(box, eye, forward)
	local x = (forward.x > 0 and box.maxs.x or box.mins.x) - eye.x
	local y = (forward.y > 0 and box.maxs.y or box.mins.y) - eye.y
	local z = (forward.z > 0 and box.maxs.z or box.mins.z) - eye.z

	return x * forward.x + y * forward.y + z * forward.z > 0
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- A frame

local PAINT = CreateMaterial("navmeshng_rooms_vc", "UnlitGeneric", {["$basetexture"] = "color/white", ["$vertexcolor"] = 1, ["$vertexalpha"] = 1, ["$translucent"] = 1, ["$nocull"] = 1})
local ORIGIN, NOANGLE = Vector(0, 0, 0), Angle(0, 0, 0)

local function corner(p, c, alpha)
	mesh.Position(p)
	mesh.Color(c.r, c.g, c.b, alpha)
	mesh.AdvanceVertex()
end

local function quad(p1, p2, p3, p4, c, alpha)
	corner(p1, c, alpha)
	corner(p2, c, alpha)
	corner(p3, c, alpha)
	corner(p4, c, alpha)
end

local function build(p)
	p.mesh = Mesh()
	mesh.Begin(p.mesh, MATERIAL_QUADS, p.quads)
	local ok, err = pcall(p.make, quad)
	mesh.End() -- also after an error: an open mesh stops every drawing of the game

	if not ok then error(err, 0) end
end

local function draw3d(_, skybox, skybox3d)
	if skybox or skybox3d or not NavMeshNG.Rooms.map or not V.MayDraw(LocalPlayer()) then return end

	local eye, forward = EyePos(), EyeAngles():Forward()
	local f = V.focus
	local chosen = f and (f.building > 0 or f.room > 0)

	if not near or RealTime() >= nextSelect then near, nextSelect = V.Select(V.Parts(), eye, chosen and math.huge or nil), RealTime() + 0.25 end

	local through = chosen and xray:GetBool() or false
	cam.IgnoreZ(through)
	render.SetMaterial(PAINT)
	local fresh = 0

	for _, p in ipairs(near) do
		if V.InFront(p, eye, forward) then
			if not p.mesh and fresh < FROM_SCRATCH then
				fresh = fresh + 1
				build(p)
			end

			if p.mesh then p.mesh:Draw() end
		end
	end

	local one = chosen and NavMeshNG.Rooms.map.buildings[f.building]

	if one then
		render.DrawWireframeBox(ORIGIN, NOANGLE, one.mins, one.maxs, hsv(buildingHues[f.building]), not through)
	elseif f and not chosen or not f and buildings:GetBool() then
		for id, b in ipairs(NavMeshNG.Rooms.map.buildings) do
			if distance2(b, eye) <= RANGE * RANGE and V.InFront(b, eye, forward) then render.DrawWireframeBox(ORIGIN, NOANGLE, b.mins, b.maxs, hsv(buildingHues[id]), true) end
		end
	end

	cam.IgnoreZ(false)
end

function V.HudLine(pos)
	local R = NavMeshNG.Rooms

	if not R.Ready() and NavMeshNG.NavProgressView.Running() then return "Rooms: not ready yet, see the bar at the top of the screen" end
	if not R.Ready() then return answered and "Rooms: the server has none yet" or "Rooms: waiting for the server" end

	local r = R.Room(R.At(pos))

	if not r then return "no room here" end
	if r.link then return "room " .. r.id .. ", link between buildings" end

	return "room " .. r.id .. ", building " .. r.building .. ", level " .. r.level
end

local function several(n, word)
	return n .. " " .. word .. (n == 1 and "" or "s")
end

function V.StatusText()
	if not drawing then return "Rooms: sent by the server when a drawing is on" end
	if not NavMeshNG.Rooms.Ready() then return V.HudLine() end

	local r, o, b = NavMeshNG.Rooms.Count()

	return "Rooms: " .. several(r, "room") .. ", " .. several(o, "opening") .. ", " .. several(b, "building")
end

local hudAt, hudText = 0, ""

local function hud()
	local ply = LocalPlayer()

	if not IsValid(ply) or not V.MayDraw(ply) or V.focus or not V.Switched() then return end

	-- the line is made a few times a second, not at each frame
	if RealTime() >= hudAt then hudAt, hudText = RealTime() + 0.1, V.HudLine(ply:GetPos()) end

	draw.SimpleTextOutlined(hudText, "DermaDefaultBold", ScrW() / 2, ScrH() / 2 + 52, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_TOP, 1, color_black)
end

function V.Drawing()
	return drawing
end

-- asked, and the server has not answered yet
function V.Waiting()
	return drawing and not answered
end

function V.Switched()
	return V.focus ~= nil or rooms:GetBool() or openings:GetBool() or buildings:GetBool()
end

-- the switches as they are now: the hooks exist, and the server sends, only while one of them is on
function V.Sync()
	free()
	local on = V.Switched() or timer.Exists(LINGER)

	if on == drawing then return end

	drawing, answered, pieces = on, false, nil

	if on then
		NavMeshNG.Fault.Hook("PostDrawTranslucentRenderables", ID, draw3d)
		NavMeshNG.Fault.Hook("HUDPaint", ID, hud)
		-- asked again until there is an answer: the server answers a player once a second at most
		NavMeshNG.SafeTimer(ID, 2, 0, function() want(true) end)
	else
		hook.Remove("PostDrawTranslucentRenderables", ID)
		hook.Remove("HUDPaint", ID)
		timer.Remove(ID)
		keep(nil)
	end

	want(on)
end

-- the rooms are kept for a while after the tool is put away: another weapon for a moment does not ask the server again
function V.Focus(f)
	if f then
		timer.Remove(LINGER)
	elseif V.focus then
		NavMeshNG.SafeTimer(LINGER, V.LINGER, 1, function()
			timer.Remove(LINGER)
			V.Sync()
		end)
	end

	V.focus = f
	V.Sync()
end

for _, name in ipairs({"navmeshng_rooms_show", "navmeshng_rooms_show_openings", "navmeshng_rooms_show_buildings"}) do cvars.AddChangeCallback(name, V.Sync, ID) end
