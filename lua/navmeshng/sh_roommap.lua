-- THE MAP OF THE ROOMS, SHARED: the rooms, the openings and the buildings of the level as records, their file, and the answer to "which room is this place in".
-- The server makes it (sv_rooms.lua) from the scan (sv_roomscan.lua) and the finder (sv_roomfind.lua); a client has it only while a super admin draws it (cl_rooms.lua).
-- This file is PURE up to the answers at its end: no trace, no file, no entity.
--
-- For other addons (server side; tables to read, never to change; a number goes from 1, 0 = no room there, or not known):
--   NavMeshNG.Rooms.Ready()   .Info() -> {map, key, rooms, openings, buildings, source} | nil   .Count() -> rooms, openings, buildings
--   NavMeshNG.Rooms.At(pos) -> room   .Room(id)   .Opening(id)   .Building(id)
--   NavMeshNG.Rooms.Where(pos) -> {indoor, room, building, level}: the records of the place, nil when there is none
--   NavMeshNG.Rooms.Buildings()   .RoomsOf(building)   .OpeningsOf(building or room, kind, ...) -> lists of records
--   NavMeshNG.Rooms.Views(room) -> {{room =, opening =}, ...}: what the room sees through the openings the feet do not take, one entry per opening
--   NavMeshNG.Rooms.Entity(opening) -> its door or its pane in the level now, or nil
--   and on the server only: .Stand(opening)   .OfArea(area)   .AreasOf(room) (sv_roomplaces.lua)   .Rebuild(done)   .Progress() (sv_rooms.lua)
--
-- room      id, building (0 for a link), level (0 = the lowest of its building), link, mins, maxs, center (the middle of a real cell of its floor), area, length, width,
--           floor and ceiling (median floor height, median free height), rects = {{x1 =, y1 =, x2 =, y2 =, zmin =, zmax =}, ...}, openings = {id, ...}, sees = {room, ...}: the rooms on the
--           other side of an opening the feet do not take
-- opening   id, kind = "door" | "passage" | "window" | "breach" | "ledge" | "stairs" | "ladder", a, b (its two ends, on the floor; of a ladder: foot, head), center (half way up), width, bottom, top,
--           sills = {side 1, side 2} (height of the bottom over the floor of each side), rooms = {side 1, side 2} (0 = outdoors, on side 2 but for a ladder), walk, see, shoot,
--           glass = nil | "breakable" | "solid", entity = MapCreationID of the door or the pane, or nil
-- building  id, mins, maxs, rooms, openings, exits (the openings that lead out of it), levels = {{z =, rooms =}, ...} (levels[1] is level 0), links = {{room =, building =}, ...}
-- map       {rooms, openings, buildings, key}: the same result has the same key
--
-- World and Found are described in docs/superpowers/plans/2026-12-24-rooms.md.

NavMeshNG = NavMeshNG or {}
NavMeshNG.RoomMap = NavMeshNG.RoomMap or {}

local RM = NavMeshNG.RoomMap

RM.FORMAT_VERSION = 1
RM.FLOORS, RM.CEILINGS = 24, 64 -- how far apart the floors and the ceilings of one rect may be
RM.LEVEL = 96 -- a room this much over the one before it starts a level
RM.MAN = 72 -- a standing player
RM.BELOW = 24 -- a foot this much under the sampled floor (a step between two columns) is still in the room
RM.PANE = 16 -- how far from a pane the middle of its opening may be
RM.KINDS = {"door", "passage", "window", "breach", "ledge", "stairs", "ladder"}

local floor, abs, min, max, sqrt = math.floor, math.abs, math.min, math.max, math.sqrt
local byte, char, sub, format = string.byte, string.char, string.sub, string.format
local concat, sort = table.concat, table.sort
local unpack = unpack

local function nothing() end

-- every length of a map is a multiple of 1/16 u: what the file gives back is exactly what was made
local QUANTUM = 16

local function q(v)
	return floor(v * QUANTUM + 0.5) / QUANTUM
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- What is read from the records themselves: the lists. The same function after a computation and after a file, so the two give the same tables.

local function widen(box, mins, maxs)
	if not box.mins then
		box.mins, box.maxs = Vector(mins.x, mins.y, mins.z), Vector(maxs.x, maxs.y, maxs.z)
	else
		local a, b = box.mins, box.maxs
		a.x, a.y, a.z = min(a.x, mins.x), min(a.y, mins.y), min(a.z, mins.z)
		b.x, b.y, b.z = max(b.x, maxs.x), max(b.y, maxs.y), max(b.z, maxs.z)
	end
end

-- Views(map, room) -> the rooms on the other side of its openings the eyes take and the feet do not, one entry per opening. The open air is no room
function RM.Views(map, room)
	local out = {}

	for _, id in ipairs(room.openings) do
		local o = map.openings[id]
		local other = o.rooms[1] == room.id and o.rooms[2] or o.rooms[1]

		if o.see and not o.walk and other > 0 and other ~= room.id then out[#out + 1] = {room = map.rooms[other], opening = o} end
	end

	return out
end

-- Sees(map, room) -> the numbers of these rooms, each once
function RM.Sees(map, room)
	local out, seen = {}, {}

	for _, v in ipairs(RM.Views(map, room)) do
		if not seen[v.room.id] then
			seen[v.room.id] = true
			out[#out + 1] = v.room.id
		end
	end

	sort(out)

	return out
end

local function complete(map, yield)
	local rooms, openings, buildings = map.rooms, map.openings, map.buildings
	local walls = {} -- links: the rooms on the other side of their openings

	for id, r in ipairs(rooms) do
		yield()
		r.id, r.openings = id, {}
		local x1, y1, z1, x2, y2, z2 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge

		for _, t in ipairs(r.rects) do
			x1, y1, z1 = min(x1, t.x1), min(y1, t.y1), min(z1, t.zmin)
			x2, y2, z2 = max(x2, t.x2), max(y2, t.y2), max(z2, t.zmax)
		end

		r.mins, r.maxs = Vector(x1, y1, z1), Vector(x2, y2, z2)

		if not r.link then
			local b = buildings[r.building]

			if not b then
				b = {id = r.building, rooms = {}, openings = {}, exits = {}, levels = {}, links = {}}
				buildings[r.building] = b
			end

			b.rooms[#b.rooms + 1] = id
			widen(b, r.mins, r.maxs)
			local level = b.levels[r.level + 1]

			if not level then
				level = {z = r.floor, rooms = {}}
				b.levels[r.level + 1] = level
			end

			level.z = min(level.z, r.floor)
			level.rooms[#level.rooms + 1] = id
		end
	end

	for id, o in ipairs(openings) do
		yield()
		o.id = id
		local one, two = o.rooms[1], o.rooms[2]
		local here, there = one > 0 and rooms[one].building or 0, two > 0 and rooms[two].building or 0

		if one > 0 then rooms[one].openings[#rooms[one].openings + 1] = id end

		if two > 0 and two ~= one then rooms[two].openings[#rooms[two].openings + 1] = id end

		if here > 0 then buildings[here].openings[#buildings[here].openings + 1] = id end

		if there > 0 and there ~= here then buildings[there].openings[#buildings[there].openings + 1] = id end

		if here ~= there then
			if here > 0 then buildings[here].exits[#buildings[here].exits + 1] = id end

			if there > 0 then buildings[there].exits[#buildings[there].exits + 1] = id end
		end

		if one > 0 and two > 0 and one ~= two then
			for side = 1, 2 do
				local r = o.rooms[side]

				if rooms[r].link then
					walls[r] = walls[r] or {}
					walls[r][o.rooms[3 - side]] = true
				end
			end
		end
	end

	for _, r in ipairs(rooms) do
		yield()
		r.sees = RM.Sees(map, r)
	end

	-- the buildings on each side of a link, through the next link when two follow each other
	for id, r in ipairs(rooms) do
		if r.link then
			local met, todo, sides = {[id] = true}, {id}, {}

			while #todo > 0 do
				for other in pairs(walls[table.remove(todo)] or {}) do
					if not met[other] then
						met[other] = true

						if rooms[other].link then
							todo[#todo + 1] = other
						else
							sides[rooms[other].building] = true
						end
					end
				end
			end

			for _, b in ipairs(buildings) do
				if sides[b.id] then
					for _, c in ipairs(buildings) do
						if c ~= b and sides[c.id] then b.links[#b.links + 1] = {room = id, building = c.id} end
					end
				end
			end
		end
	end

	return map
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The shape of one room, from its cells

local function median(t)
	sort(t)

	return t[floor((#t + 1) / 2)]
end

-- The cells of a room cut into rectangles: from the first free cell (lowest row, then lowest column) as far as it goes in x, then in y. list is in the order row, column, floor.
local function rectangles(world, c, list, wide, yield)
	local ix, iy, f, g = world.ix, world.iy, world.f, world.g
	local first = {} -- [column] = its first place in the list; the other floors of the column follow

	for p = #list, 1, -1 do first[iy[list[p]] * wide + ix[list[p]]] = p end

	local used, out = {}, {}
	local lo, hi, clo, chi

	-- the free cell of a column that goes with the rect, or nil; at most one fits, two floors of a column are further apart than RM.FLOORS
	local function fit(col)
		local p = first[col]

		while p do
			local i = list[p]

			if not i or iy[i] * wide + ix[i] ~= col then return nil end

			if not used[p] and max(hi, f[i]) - min(lo, f[i]) <= RM.FLOORS and max(chi, c[i]) - min(clo, c[i]) <= RM.CEILINGS then
				lo, hi, clo, chi = min(lo, f[i]), max(hi, f[i]), min(clo, c[i]), max(chi, c[i])

				return p
			end

			p = p + 1
		end
	end

	for p = 1, #list do
		if p % 1024 == 0 then yield() end

		if not used[p] then
			local i = list[p]
			lo, hi, clo, chi = f[i], f[i], c[i], c[i]
			used[p] = true
			local x, y, w, h = ix[i], iy[i], 1, 1

			while true do
				local n = fit(y * wide + x + w)

				if not n then break end

				used[n] = true
				w = w + 1
			end

			while true do
				local was1, was2, was3, was4 = lo, hi, clo, chi
				local row = {}

				for k = 0, w - 1 do
					row[k + 1] = fit((y + h) * wide + x + k)

					if not row[k + 1] then break end
				end

				if #row < w then
					lo, hi, clo, chi = was1, was2, was3, was4

					break
				end

				for k = 1, w do used[row[k]] = true end

				h = h + 1
			end

			out[#out + 1] = {x1 = q(world.x0 + (x - 0.5) * g), y1 = q(world.y0 + (y - 0.5) * g), x2 = q(world.x0 + (x + w - 0.5) * g), y2 = q(world.y0 + (y + h - 0.5) * g), zmin = q(lo), zmax = q(chi)}
		end
	end

	return out
end

-- Length and width of a room: the width is the median free width of its cells (the shorter of the two straight rows through each), the length is the area over it. So an L is as wide as its
-- arms and as long as it is walked. The rows follow the sides of the smallest box around the room among six directions, so a corridor at 45 degrees is not wider than it is.
local TURNS = {}

for k = 0, 5 do TURNS[k + 1] = {math.cos(math.rad(15 * k)), math.sin(math.rad(15 * k))} end

local ROOM_FOR = 2 ^ 18 -- cells numbered inside a sort key: 12 bits of row, 21 of place, 18 of cell

local function sides(world, list, yield)
	local ix, iy, g = world.ix, world.iy, world.g
	local n = min(#list, ROOM_FOR - 1)
	local best, cos, sin, u0, v0

	for k, turn in ipairs(TURNS) do
		yield()
		local cs, sn = turn[1], turn[2]
		local u1, u2, v1, v2 = math.huge, -math.huge, math.huge, -math.huge

		for p = 1, n do
			local x, y = ix[list[p]] * g, iy[list[p]] * g
			local u, v = x * cs + y * sn, y * cs - x * sn
			u1, u2, v1, v2 = min(u1, u), max(u2, u), min(v1, v), max(v2, v)
		end

		local size = (u2 - u1 + g) * (v2 - v1 + g)

		-- the axes of the map win unless a turned box is clearly smaller: a ragged wall is not a slanted one
		if not best or size < best * 0.9 then
			best, cos, sin, u0, v0 = k == 1 and size or size / 0.9, cs, sn, u1, v1
		end
	end

	local free = {}
	local gap = g * (cos + sin) * 1.5 -- two cells of one row are at most g * (cos + sin) apart
	local keys = {}

	for way = 1, 2 do
		for p = 1, n do
			local x, y = ix[list[p]] * g, iy[list[p]] * g
			local u, v = x * cos + y * sin - u0, y * cos - x * sin - v0

			if way == 2 then u, v = v, u end

			keys[p] = (floor(v / g + 0.5) * 2097152 + floor(u * QUANTUM + 0.5)) * ROOM_FOR + p
		end

		sort(keys)
		yield()
		local from, last, row = 1, nil, nil

		local function close(to)
			local first = floor(keys[from] / ROOM_FOR) % 2097152
			local long = (last - first) / QUANTUM + g

			for k = from, to do
				local p = keys[k] % ROOM_FOR
				free[p] = min(free[p] or math.huge, long)
			end
		end

		for k = 1, n do
			local v, u = floor(keys[k] / ROOM_FOR / 2097152), floor(keys[k] / ROOM_FOR) % 2097152

			if last and (v ~= row or (u - last) / QUANTUM > gap) then
				close(k - 1)
				from = k
			end

			last, row = u, v
		end

		close(n)
	end

	local wide = median(free)
	local long = #list * g * g / wide

	return q(max(long, wide)), q(min(long, wide))
end

-- the ceilings of the cells of a room. Under a hole in the roof it is the highest ceiling of the room and not the sky, but never less than a man over the floor
local function lids(world, list)
	local f, c, sky, roof = world.f, world.c, world.sky, -math.huge

	for _, i in ipairs(list) do
		if not sky[i] then roof = max(roof, c[i]) end
	end

	if roof == -math.huge then return c end

	local out = {}

	for _, i in ipairs(list) do out[i] = sky[i] and min(c[i], max(roof, f[i] + RM.MAN)) or c[i] end

	return out
end

local function measure(world, list, wide, yield)
	local ix, iy, f, fill = world.ix, world.iy, world.f, world.fill
	local c = lids(world, list)
	local plain, low = {}, {}

	for _, i in ipairs(list) do
		if not fill[i] then
			low[#low + 1] = i

			if c[i] - f[i] >= 64 then plain[#plain + 1] = i end
		end
	end

	if #low == 0 then low = list end

	if #plain == 0 then plain = low end

	local floors, heights = {}, {}

	for k, i in ipairs(low) do floors[k], heights[k] = f[i], c[i] - f[i] end

	local x, y, z = 0, 0, 0

	for _, i in ipairs(plain) do x, y, z = x + ix[i], y + iy[i], z + f[i] end

	x, y, z = x / #plain, y / #plain, z / #plain
	local middle, far = nil, math.huge

	for _, i in ipairs(plain) do
		local d = ((ix[i] - x) ^ 2 + (iy[i] - y) ^ 2) * world.g * world.g + (f[i] - z) ^ 2

		if d < far then middle, far = i, d end
	end

	yield()
	local r = {area = #list * world.g * world.g, floor = q(median(floors)), ceiling = q(median(heights)), link = false, building = 0, level = 0}
	r.center = Vector(q(world.x0 + ix[middle] * world.g), q(world.y0 + iy[middle] * world.g), q(f[middle]))
	r.length, r.width = sides(world, list, yield)
	r.rects = rectangles(world, c, list, wide, yield)

	return r
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Build

local function before(a, b)
	for i = 1, #a do
		if a[i] ~= b[i] then return a[i] < b[i] end
	end

	return false
end

local function byOrder(a, b) return before(a.order, b.order) end

-- the lowest corner of a room, then what tells two rooms with the same corner apart
local function place(r)
	local x1, y1, z1, x2, y2 = math.huge, math.huge, math.huge, -math.huge, -math.huge

	for _, t in ipairs(r.rects) do x1, y1, z1, x2, y2 = min(x1, t.x1), min(y1, t.y1), min(z1, t.zmin), max(x2, t.x2), max(y2, t.y2) end

	return {x1, y1, z1, x2, y2, r.area, r.center.x, r.center.y, r.center.z}
end

-- the pane the middle of an opening lies in, the breakable one first
local function paneAt(panes, p)
	local found

	for _, b in ipairs(panes) do
		if p.x >= b[1] - RM.PANE and p.x <= b[4] + RM.PANE and p.y >= b[2] - RM.PANE and p.y <= b[5] + RM.PANE and p.z >= b[3] and p.z <= b[6] then
			if b.kind == "breakable" then return b end

			found = found or b
		end
	end

	return found
end

local function mapId(id)
	return id and id >= 0 and id or nil
end

local KIND = {}

for i, k in ipairs(RM.KINDS) do KIND[k] = i end

-- Build(world, found, ctx) -> map. ctx.shoot(opening of the finder) -> true when a bullet goes through (not asked for a ladder; without it, where the feet go); ctx.yield() is called in the long loops.
-- Nothing depends on the order of the cells nor on the numbers of the finder.
function RM.Build(world, found, ctx)
	ctx = ctx or {}
	local yield = ctx.yield or nothing
	local label, ix, iy, f = found.label, world.ix, world.iy, world.f

	-- the cells of each room, in the order row, column, floor
	local wide = 2 -- one column more than the world has: a step out of a row never lands in the next one

	for i = 1, world.n do
		if ix[i] + 2 > wide then wide = ix[i] + 2 end
	end

	yield()
	local keys, cellOf = {}, {}

	for i = 1, world.n do
		local r = label[i]

		if r and r > 0 then
			keys[r] = keys[r] or {}
			local key = (iy[i] * wide + ix[i]) * 262144 + floor(f[i]) + 131072
			keys[r][#keys[r] + 1] = key
			cellOf[key] = i
		end

		if i % 2048 == 0 then yield() end
	end

	local made = {} -- [number of the finder] = room

	for r = 1, found.count do
		local list = keys[r]

		if list then
			sort(list)

			for p, key in ipairs(list) do list[p] = cellOf[key] end

			made[r] = measure(world, list, wide, yield)
			made[r].place = place(made[r])
			keys[r] = nil
			yield()
		end
	end

	keys, cellOf = nil, nil

	-- the buildings by their lowest corner, and the level of each room in its own
	local groups, placed = {}, {}

	local function group(list)
		local b = {}

		for _, r in ipairs(list) do
			if made[r] and not placed[r] then
				placed[r] = true
				b[#b + 1] = made[r]
			end
		end

		if #b == 0 then return end

		sort(b, function(m, n) return m.floor < n.floor end)
		local level, corner = 0, {math.huge, math.huge, math.huge}

		for i, r in ipairs(b) do
			if i > 1 and r.floor - b[i - 1].floor >= RM.LEVEL then level = level + 1 end

			r.level = level

			for k = 1, 3 do corner[k] = min(corner[k], r.place[k]) end
		end

		-- two buildings with the same corner: the place of their first room
		local least = b[1].place

		for _, r in ipairs(b) do
			if before(r.place, least) then least = r.place end
		end

		b.order = {corner[1], corner[2], corner[3], unpack(least)}
		groups[#groups + 1] = b
	end

	for _, r in ipairs(found.links) do
		if made[r] then
			made[r].link = true
			placed[r] = true
		end
	end

	for _, list in ipairs(found.buildings) do group(list) end

	for r = 1, found.count do group({r}) end -- a room that is in no building is one of its own

	sort(groups, byOrder)

	local map = {rooms = {}, openings = {}, buildings = {}}
	local rooms = map.rooms

	for id, b in ipairs(groups) do
		for _, r in ipairs(b) do
			r.building = id
			rooms[#rooms + 1] = r
		end
	end

	for r = 1, found.count do
		if made[r] and made[r].link then rooms[#rooms + 1] = made[r] end
	end

	for _, r in ipairs(rooms) do
		r.order = {r.link and #groups + 1 or r.building, r.level, unpack(r.place)}
	end

	sort(rooms, byOrder)

	for id, r in ipairs(rooms) do r.id, r.order, r.place = id, nil, nil end

	-- the openings
	for _, o in ipairs(found.openings) do
		yield()
		local one, two = made[o.r1] and made[o.r1].id or 0, made[o.r2] and made[o.r2].id or 0

		if one > 0 or two > 0 then
			local ladder = o.kind == "ladder"
			local a, b = Vector(q(o.x0), q(o.y0), q(ladder and o.bottom or o.z)), Vector(q(o.x1), q(o.y1), q(ladder and o.top or o.z))
			local sill1, sill2 = q(o.sill1 or 0), q(o.sill2 or 0)

			if not ladder then
				if one == 0 or two > 0 and two < one then one, two, sill1, sill2 = two, one, sill2, sill1 end

				if b.x < a.x or b.x == a.x and b.y < a.y then a, b = b, a end
			end

			local rec = {kind = o.kind, a = a, b = b, width = q(o.width), bottom = q(o.bottom), top = q(o.top), sills = {sill1, sill2}, rooms = {one, two}, walk = o.walk == true, see = o.see == true}
			rec.center = Vector(q((a.x + b.x) / 2), q((a.y + b.y) / 2), q((o.bottom + o.top) / 2))

			if ladder then
				rec.shoot = true
			elseif ctx.shoot then
				rec.shoot = ctx.shoot(o) == true
			else
				rec.shoot = rec.walk
			end

			local door = o.door and world.doors[o.door]
			local pane = not ladder and paneAt(world.panes, rec.center)

			if pane and pane.kind == "breakable" then
				rec.glass = "breakable"
			elseif rec.see and not rec.walk and not rec.shoot then
				rec.glass = "solid"
			end

			rec.entity = mapId(door and door.id) or rec.glass and pane and mapId(pane.id) or nil

			local x, y = max(one, two), min(one, two) -- 0 = outdoors first, then the rooms in their order
			rec.order = {y > 0 and y or x, y > 0 and x or 0, a.x, a.y, a.z, b.x, b.y, b.z, KIND[rec.kind] or 0, rec.bottom, rec.top, rec.width, rec.entity or -1}
			map.openings[#map.openings + 1] = rec
		end
	end

	sort(map.openings, byOrder)

	for _, o in ipairs(map.openings) do o.order = nil end

	complete(map, yield)
	local bytes, why = RM.Encode(map, nil, yield)

	if not bytes then error("the rooms do not fit the file: " .. why, 0) end

	map.key = RM.Key(bytes, yield)

	return map
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The drawing of a ladder: its shape only (cl_rooms.lua paints it)

local RAIL, RUNG, EVERY, MAX_RUNGS = 1.5, 1, 16, 64 -- half thicknesses; one rung every EVERY u
local PROUD = 3 -- the drawing is this much in front of the ladder, or its model hides it

-- LadderQuads({foot, head, normal (to the climber; nil = not known), width}) -> {{p1, p2, p3, p4}, ...}: two rails and the rungs, each of two crossed ribbons, so that it is seen from every side
function RM.LadderQuads(l)
	local out = {}
	local along = l.head - l.foot
	local length = along:Length()

	if length < 8 then return out end

	along = along / length
	local n = l.normal

	if not n then
		-- a ladder that leans is climbed from under its lean or from over it: either way it is wide across it
		n = Vector(-along.x, -along.y, 0)
		n = n:Length() > 0.02 and n:GetNormalized() or Vector(0, 1, 0)
	end

	local across = Vector(-n.y, n.x, 0)
	local face = across:Cross(along)
	local shift = l.normal and n * PROUD or Vector(0, 0, 0)
	local foot, half = l.foot + shift, max(l.width / 2, 8)

	local function ribbon(a, b, side) out[#out + 1] = {a - side, b - side, b + side, a + side} end

	for s = -1, 1, 2 do
		local a = foot + across * (s * (half - RAIL))
		local b = a + along * length
		ribbon(a, b, across * RAIL)
		ribbon(a, b, face * RAIL)
	end

	local rungs = min(max(floor(length / EVERY), 1), MAX_RUNGS)
	local reach = across * (half - 2 * RAIL)

	for i = 1, rungs do
		local c = foot + along * (length * (i - 0.5) / rungs)
		ribbon(c - reach, c + reach, along * RUNG)
		ribbon(c - reach, c + reach, face * RUNG)
	end

	return out
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The file
-- ---------------------------------------------------------------------------------------------------------------------------------------
-- little endian. header (20 bytes): "NRM1", uint8 version, uint8 0, uint16 rule, uint32 size of the .bsp, uint16 rooms, uint16 openings, uint32 rects. Then the rooms (32 bytes each), the rects of
-- all of them in their order (18), the openings (52), and a checksum of everything before it (uint32). A length is an int24 in 1/16 u. Only what complete() cannot find again is written.

local HEADER, ROOM, RECT, OPENING, CHECKSUM = 20, 32, 18, 52, 4
local LIMIT = 8388608 -- 2^23
local GLASS = {[0] = nil, [1] = "breakable", [2] = "solid"}

-- a changed byte always changes it: the factor and the modulus (a prime) have no common divisor
local function hash(s, from, to, factor, yield)
	local h = 0
	local i = from

	while i <= to do
		local last = min(i + 4095, to)

		for k = i, last do h = (h * factor + byte(s, k) + 1) % 4294967291 end

		i = last + 1
		yield()
	end

	return h
end

local function u32(v)
	return char(v % 256, floor(v / 256) % 256, floor(v / 65536) % 256, floor(v / 16777216) % 256)
end

-- Seal(body) -> the body and its checksum
function RM.Seal(body, yield)
	return body .. u32(hash(body, 1, #body, 65599, yield or nothing))
end

-- Key(bytes) -> the identity of the result: the records only, so neither the map file nor the rule counts
function RM.Key(bytes, yield)
	yield = yield or nothing
	local to = #bytes - CHECKSUM

	return format("%08x%08x", hash(bytes, HEADER + 1, to, 65599, yield), hash(bytes, HEADER + 1, to, 8191, yield))
end

-- Encode(map, header, yield) -> string | nil, why. header = {bspSize =, rule =}
function RM.Encode(map, header, yield)
	header, yield = header or {}, yield or nothing
	local rooms, openings = map.rooms, map.openings
	local parts, buf, n = {}, {}, 0
	local bad

	local function flush()
		parts[#parts + 1] = char(unpack(buf, 1, n))
		n = 0
		yield()
	end

	local function put(v, bytes)
		if not (v >= 0 and v < 256 ^ bytes) or v ~= floor(v) then
			bad = bad or "a number out of range"
			v = 0
		end

		if n > 4000 then flush() end

		for _ = 1, bytes do
			n = n + 1
			buf[n] = v % 256
			v = floor(v / 256)
		end
	end

	-- a length, in 1/16 u
	local function put24(v)
		v = floor(v * QUANTUM + 0.5)

		if not (v >= -LIMIT and v < LIMIT) then
			bad = bad or "a length out of range"
			v = 0
		end

		put(v < 0 and v + 2 * LIMIT or v, 3)
	end

	local function put3(v)
		put24(v.x)
		put24(v.y)
		put24(v.z)
	end

	local rects = 0

	for _, r in ipairs(rooms) do rects = rects + #r.rects end

	buf[1], buf[2], buf[3], buf[4] = byte("NRM1", 1, 4)
	n = 4
	put(RM.FORMAT_VERSION, 1)
	put(0, 1)
	put(header.rule or 0, 2)
	put(header.bspSize or 0, 4)
	put(#rooms, 2)
	put(#openings, 2)
	put(rects, 4)

	for _, r in ipairs(rooms) do
		put(r.building, 2)
		put(r.level, 1)
		put(r.link and 1 or 0, 1)
		put(#r.rects, 3)
		put24(r.floor)
		put24(r.ceiling)
		put3(r.center)
		put(r.area, 4)
		put24(r.length)
		put24(r.width)
	end

	for _, r in ipairs(rooms) do
		for _, t in ipairs(r.rects) do
			put24(t.x1)
			put24(t.y1)
			put24(t.x2)
			put24(t.y2)
			put24(t.zmin)
			put24(t.zmax)
		end
	end

	for _, o in ipairs(openings) do
		put(KIND[o.kind] or 0, 1)
		put((o.walk and 1 or 0) + (o.see and 2 or 0) + (o.shoot and 4 or 0) + (o.glass == "breakable" and 8 or o.glass == "solid" and 16 or 0), 1)
		put(o.rooms[1], 2)
		put(o.rooms[2], 2)
		put3(o.a)
		put3(o.b)
		put3(o.center)
		put24(o.width)
		put24(o.bottom)
		put24(o.top)
		put24(o.sills[1])
		put24(o.sills[2])
		put(o.entity and o.entity + 1 or 0, 4)
	end

	flush()

	if bad then return nil, bad end

	return RM.Seal(concat(parts), yield)
end

-- Decode(bytes, yield) -> map, {bspSize =, rule =} | nil, why. Strict: nothing is trusted, a bad file is refused with a reason
function RM.Decode(bytes, yield)
	yield = yield or nothing

	if type(bytes) ~= "string" then return nil, "not a string" end

	local size = #bytes

	if size < HEADER + CHECKSUM then return nil, "too short" end
	if sub(bytes, 1, 4) ~= "NRM1" then return nil, "bad magic" end
	if byte(bytes, 5) ~= RM.FORMAT_VERSION or byte(bytes, 6) ~= 0 then return nil, "bad version" end

	local at = 7

	local function get(count)
		local a, b, c, d = byte(bytes, at, at + count - 1)
		at = at + count

		return a + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
	end

	local function get24()
		local a, b, c = byte(bytes, at, at + 2)
		at = at + 3
		local v = a + b * 256 + c * 65536

		return (v >= LIMIT and v - 2 * LIMIT or v) / QUANTUM
	end

	local function get3()
		local x, y, z = get24(), get24(), get24()

		return Vector(x, y, z)
	end

	local header = {rule = get(2), bspSize = get(4)}
	local nRooms, nOpenings, nRects = get(2), get(2), get(4)

	if size ~= HEADER + nRooms * ROOM + nRects * RECT + nOpenings * OPENING + CHECKSUM then return nil, "bad size" end
	if RM.Seal(sub(bytes, 1, size - CHECKSUM), yield) ~= bytes then return nil, "bad checksum" end

	local map = {rooms = {}, openings = {}, buildings = {}}
	local counts, left = {}, nRects
	local building, level, links = 0, 0, false

	for i = 1, nRooms do
		if i % 64 == 0 then yield() end

		local r = {building = get(2), level = get(1)}
		local flag = get(1)
		counts[i] = get(3)
		r.floor, r.ceiling, r.center, r.area, r.length, r.width = get24(), get24(), get3(), get(4), get24(), get24()
		r.link = flag == 1
		left = left - counts[i]

		-- the order of the numbers: building after building, level after level, then the links
		local good

		if r.link then
			links = true
			good = r.building == 0 and r.level == 0
		elseif r.building == building then
			good = building > 0 and (r.level == level or r.level == level + 1)
		else
			good = r.building == building + 1 and r.level == 0
		end

		if not good or flag > 1 or links and not r.link or counts[i] == 0 or left < 0 then return nil, "bad room" end

		if not r.link then building, level = r.building, r.level end

		map.rooms[i] = r
	end

	if left ~= 0 then return nil, "bad room" end

	for i = 1, nRooms do
		local rects = {}

		for k = 1, counts[i] do
			if k % 64 == 1 then yield() end

			local t = {x1 = get24(), y1 = get24(), x2 = get24(), y2 = get24(), zmin = get24(), zmax = get24()}

			if t.x2 <= t.x1 or t.y2 <= t.y1 or t.zmax < t.zmin then return nil, "bad rect" end

			rects[k] = t
		end

		map.rooms[i].rects = rects
	end

	for i = 1, nOpenings do
		if i % 64 == 0 then yield() end

		local o = {kind = RM.KINDS[get(1)]}
		local flags = get(1)
		o.rooms = {get(2), get(2)}
		o.a, o.b, o.center, o.width, o.bottom, o.top = get3(), get3(), get3(), get24(), get24(), get24()
		o.sills = {get24(), get24()}
		local entity = get(4)

		if not o.kind or flags >= 24 or o.rooms[1] > nRooms or o.rooms[2] > nRooms or o.rooms[1] + o.rooms[2] == 0 then return nil, "bad opening" end

		o.walk, o.see, o.shoot, o.glass = flags % 2 == 1, floor(flags / 2) % 2 == 1, floor(flags / 4) % 2 == 1, GLASS[floor(flags / 8)]
		o.entity = entity > 0 and entity - 1 or nil
		map.openings[i] = o
	end

	complete(map, yield)
	map.key = RM.Key(bytes, yield)

	return map, header
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The index: the rects by square of 128 u, in flat arrays (first[square] .. first[square + 1] - 1 are places of list, which holds numbers of rects)

local SQUARE = 128

function RM.Index(map)
	local index = {x = 0, y = 0, w = 0, h = 0, first = {1}, list = {}, room = {}, x1 = {}, y1 = {}, x2 = {}, y2 = {}, z1 = {}, z2 = {}}
	local n = 0
	local sx1, sy1, sx2, sy2 = math.huge, math.huge, -math.huge, -math.huge

	for id, r in ipairs(map and map.rooms or {}) do
		for _, t in ipairs(r.rects) do
			n = n + 1
			index.room[n], index.x1[n], index.y1[n], index.x2[n], index.y2[n], index.z1[n], index.z2[n] = id, t.x1, t.y1, t.x2, t.y2, t.zmin, t.zmax
			sx1, sy1 = min(sx1, floor(t.x1 / SQUARE)), min(sy1, floor(t.y1 / SQUARE))
			sx2, sy2 = max(sx2, floor(t.x2 / SQUARE)), max(sy2, floor(t.y2 / SQUARE))
		end
	end

	if n == 0 then return index end

	index.x, index.y, index.w, index.h = sx1, sy1, sx2 - sx1 + 1, sy2 - sy1 + 1
	local w, squares = index.w, index.w * index.h
	local first, list = index.first, index.list

	for s = 1, squares + 1 do first[s] = 0 end

	-- each square is counted, then filled from its end: the first rects stay first
	local function each(t, fn)
		for sy = floor(index.y1[t] / SQUARE) - sy1, floor(index.y2[t] / SQUARE) - sy1 do
			for sx = floor(index.x1[t] / SQUARE) - sx1, floor(index.x2[t] / SQUARE) - sx1 do fn(sy * w + sx + 1, t) end
		end
	end

	for t = 1, n do each(t, function(s) first[s] = first[s] + 1 end) end

	local total = 0

	for s = 1, squares do
		total = total + first[s]
		first[s] = total + 1
	end

	first[squares + 1] = total + 1

	for i = 1, total do list[i] = 0 end

	for t = n, 1, -1 do
		each(t, function(s, rect)
			first[s] = first[s] - 1
			list[first[s]] = rect
		end)
	end

	return index
end

-- At(index, x, y, z) -> the room, 0 = none. Of the rects over and under the point, the one with the nearest floor under it; when there is none, the one whose floor is a step higher.
-- No table, closure or engine call.
function RM.At(index, x, y, z)
	if not index or not x or not y or not z then return 0 end

	local sx, sy = floor(x / SQUARE) - index.x, floor(y / SQUARE) - index.y
	local w = index.w

	if not (sx >= 0 and sx < w and sy >= 0 and sy < index.h) then return 0 end

	local s = sy * w + sx + 1
	local first, list, x1, x2, y1, y2, z1, z2 = index.first, index.list, index.x1, index.x2, index.y1, index.y2, index.z1, index.z2
	local best, near = 0, RM.BELOW

	for i = first[s], first[s + 1] - 1 do
		local t = list[i]

		if x >= x1[t] and x <= x2[t] and y >= y1[t] and y <= y2[t] and z <= z2[t] then
			local up = z - z1[t]

			-- near = how good the best one is: over 0 a floor higher than the feet, under 0 a floor below them (the smaller drop is the greater)
			if up >= 0 then
				if near > 0 or up < -near then best, near = t, -up end
			elseif near > 0 and -up <= near then
				best, near = t, -up
			end
		end
	end

	return best > 0 and index.room[best] or 0
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The answers

NavMeshNG.Rooms = NavMeshNG.Rooms or {}

local Rooms = NavMeshNG.Rooms

-- Set(map, source, name of the level): the rooms in force; nil = none (sv_rooms.lua, cl_rooms.lua)
function Rooms.Set(map, source, level)
	Rooms.map, Rooms.index, Rooms.info = map, map and RM.Index(map), nil

	if map then Rooms.info = {map = level, key = map.key, rooms = #map.rooms, openings = #map.openings, buildings = #map.buildings, source = source} end
end

function Rooms.Ready()
	return Rooms.map ~= nil
end

function Rooms.Info()
	return Rooms.info
end

function Rooms.Count()
	local map = Rooms.map

	if not map then return 0, 0, 0 end

	return #map.rooms, #map.openings, #map.buildings
end

function Rooms.At(pos)
	local index = Rooms.index

	if not index or not pos then return 0 end

	return RM.At(index, pos.x, pos.y, pos.z)
end

function Rooms.Room(id)
	return Rooms.map and Rooms.map.rooms[id]
end

function Rooms.Opening(id)
	return Rooms.map and Rooms.map.openings[id]
end

function Rooms.Building(id)
	return Rooms.map and Rooms.map.buildings[id]
end

-- the list the map holds, to read only
function Rooms.Buildings()
	return Rooms.map and Rooms.map.buildings or {}
end

function Rooms.RoomsOf(building)
	local out = {}

	for i, id in ipairs(building and Rooms.map and building.rooms or {}) do out[i] = Rooms.map.rooms[id] end

	return out
end

-- the openings of a building or of a room: all of them, or those of the kinds that are named
function Rooms.OpeningsOf(of, ...)
	local out, kinds = {}, select("#", ...) > 0 and {} or nil

	for _, kind in ipairs({...}) do kinds[kind] = true end

	for _, id in ipairs(of and Rooms.map and of.openings or {}) do
		local o = Rooms.map.openings[id]

		if not kinds or kinds[o.kind] then out[#out + 1] = o end
	end

	return out
end

function Rooms.Views(room)
	return room and Rooms.map and RM.Views(Rooms.map, room) or {}
end

-- a room counts as indoors whole, the part under a hole of its roof too; elsewhere the in/out map answers
function Rooms.Where(pos)
	local room = Rooms.Room(Rooms.At(pos)) or nil
	local building = room and Rooms.Building(room.building) or nil

	return {indoor = room ~= nil or NavMeshNG.Zones.IsIndoor(pos), room = room, building = building, level = building and room.level}
end

function Rooms.Entity(opening)
	local e = opening and opening.entity and ents.GetMapCreatedEntity(opening.entity)

	return e and e ~= NULL and e or nil
end
