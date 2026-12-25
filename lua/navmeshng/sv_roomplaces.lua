-- THE ROOMS AND THE NAVMESH (server): where to stand on each side of an opening, and which areas of the mesh belong to a room. Worked out when asked, from the areas: no line of the engine, nothing kept.
--   NavMeshNG.Rooms.Stand(opening) -> {side 1, side 2}     in the order of opening.rooms: a place of the mesh for a standing player, on that side, near the middle of the opening and clear of it; or false
--   NavMeshNG.Rooms.OfArea(area) -> room                   the room of most of the area, 0 = none
--   NavMeshNG.Rooms.AreasOf(room) -> {area, ...}           the areas whose OfArea is this room
-- Test seam: P.Areas.

NavMeshNG = NavMeshNG or {}
NavMeshNG.Rooms = NavMeshNG.Rooms or {}

local P = NavMeshNG.RoomPlaces or {}
NavMeshNG.RoomPlaces = P

local Rooms, RM = NavMeshNG.Rooms, NavMeshNG.RoomMap

local BODY = 16 -- half the width of a player
local NEAR, BEST, FAR = 32, 48, 96 -- how far from the line of the opening
local GRID = 8 -- between two places that are tried
local ASIDE, WIDEST = 64, 160 -- how far from the middle: at least, and at most in a wide opening
local STEP = 24 -- between the middle of the body and its corners: a slope of 45 degrees
local SAMPLE, SAMPLES = 32, 8 -- OfArea: a point every 32 u, 8 x 8 at most

local abs, min, max, ceil = math.abs, math.min, math.max, math.ceil

P.Areas = function(lo, hi) return navmesh.FindInBox(lo, hi) end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The mesh round a point: {area, x1, y1, x2, y2} for each area a standing player fits on

local function around(x, y, z, reach, height)
	local out = {}

	for _, a in ipairs(P.Areas(Vector(x - reach, y - reach, z - height), Vector(x + reach, y + reach, z + height)) or {}) do
		if not a:HasAttributes(NAV_MESH_CROUCH) then
			local c, d = a:GetCorner(0), a:GetCorner(2)
			out[#out + 1] = {a, c.x, c.y, d.x, d.y}
		end
	end

	return out
end

-- the height of the mesh at (x, y), the nearest to z and at most `reach` from it, or nil
local function meshAt(mesh, x, y, z, reach)
	local best

	for _, a in ipairs(mesh) do
		if x >= a[2] and x <= a[4] and y >= a[3] and y <= a[5] then
			local h = a[1]:GetZ(Vector(x, y, z))

			if abs(h - z) <= (best and abs(best - z) or reach) then best = h end
		end
	end

	return best
end

-- the place of a player at (x, y) near the height z, in the room (0 = in none), or nil. All of the body is on the mesh
local function place(mesh, x, y, z, reach, room)
	local h = meshAt(mesh, x, y, z, reach)

	if not h or RM.At(Rooms.index, x, y, h) ~= room then return nil end

	for sx = -BODY, BODY, 2 * BODY do
		for sy = -BODY, BODY, 2 * BODY do
			if not meshAt(mesh, x + sx, y + sy, h, STEP) then return nil end
		end
	end

	return Vector(x, y, h)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Stand

-- the places to try on one side of an opening, {out, aside}, the best first
local tries = {}

local function triesOf(aside)
	if tries[aside] then return tries[aside] end

	local list = {}

	for out = NEAR, FAR, GRID do
		for s = -aside, aside, GRID do list[#list + 1] = {out, s, abs(out - BEST) + abs(s)} end
	end

	table.sort(list, function(a, b)
		if a[3] ~= b[3] then return a[3] < b[3] end
		if a[1] ~= b[1] then return a[1] < b[1] end

		return a[2] < b[2]
	end)

	tries[aside] = list

	return list
end

-- all round a point: a ladder, a hatch
local function round(p, z, room)
	local mesh = around(p.x, p.y, z, FAR + BODY, FAR + STEP)

	for out = NEAR, FAR, GRID do
		for k = 0, 15 do
			local at = math.rad(k * 22.5)
			local found = place(mesh, p.x + math.cos(at) * out, p.y + math.sin(at) * out, z, BEST, room)

			if found then return found end
		end
	end

	return false
end

function Rooms.Stand(o)
	if not o or not Rooms.index then return {false, false} end

	local one, two = o.rooms[1], o.rooms[2]

	if o.kind == "ladder" then return {round(o.a, o.a.z, one), round(o.b, o.b.z, two)} end

	local z1, z2 = o.bottom - o.sills[1], o.bottom - o.sills[2] -- the floor of each side
	local x, y = (o.a.x + o.b.x) / 2, (o.a.y + o.b.y) / 2
	local ux, uy = o.b.x - o.a.x, o.b.y - o.a.y
	local long = math.sqrt(ux * ux + uy * uy)

	if long < 1 then return {round(o.a, z1, one), round(o.a, z2, two)} end

	ux, uy = ux / long, uy / long

	-- which way side 1 is: the way that has the most points of the rooms on their own side, close to the opening
	local score = 0

	for out = GRID, BEST, GRID do
		for s = -BODY, BODY, BODY do
			for way = -1, 1, 2 do
				local px, py = x - uy * out * way + ux * s, y + ux * out * way + uy * s

				if one > 0 and RM.At(Rooms.index, px, py, z1) == one then score = score + way end
				if two > 0 and RM.At(Rooms.index, px, py, z2) == two then score = score - way end
			end
		end
	end

	local way = score < 0 and -1 or 1
	local aside = max(ASIDE, GRID * math.floor(min(long / 2, WIDEST) / GRID))

	local function side(z, room, to)
		local mesh = around(x, y, z, FAR + aside + BODY, FAR + STEP)

		for _, t in ipairs(#mesh > 0 and triesOf(aside) or {}) do
			-- further out the ground of a stair or of a slope is further from the floor at the opening
			local found = place(mesh, x - uy * t[1] * to + ux * t[2], y + ux * t[1] * to + uy * t[2], z, STEP + t[1] * 0.75, room)

			if found then return found end
		end

		return false
	end

	return {side(z1, one, way), side(z2, two, -way)}
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The areas of a room

function Rooms.OfArea(area)
	local index = Rooms.index

	if not area or not index then return 0 end

	local c, d = area:GetCorner(0), area:GetCorner(2)
	local nx, ny = max(1, min(SAMPLES, ceil((d.x - c.x) / SAMPLE))), max(1, min(SAMPLES, ceil((d.y - c.y) / SAMPLE)))
	local p = Vector(0, 0, c.z)
	local count, best, most = {}, 0, 0

	for i = 1, nx do
		for j = 1, ny do
			p.x, p.y = c.x + (i - 0.5) * (d.x - c.x) / nx, c.y + (j - 0.5) * (d.y - c.y) / ny
			local room = RM.At(index, p.x, p.y, area:GetZ(p))
			local n = (count[room] or 0) + 1
			count[room] = n

			if n > most then best, most = room, n end
		end
	end

	return best
end

function Rooms.AreasOf(room)
	local out = {}

	if not room or not Rooms.index then return out end

	for _, area in ipairs(P.Areas(room.mins - Vector(0, 0, RM.BELOW), room.maxs) or {}) do
		if Rooms.OfArea(area) == room.id then out[#out + 1] = area end
	end

	return out
end
