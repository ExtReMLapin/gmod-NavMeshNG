-- THE SCAN OF THE ROOMS (server): the floors, ceilings and walls of the roofed places of the level, read with lines of the engine. First stage of the rooms (docs/superpowers/specs/2026-12-24-rooms-design.md):
-- sv_roomfind.lua cuts what this file returns into rooms.
--
--   RoomScan.Run(yield, progress) -> World, info     the whole scan; yield() is called all along (it hands the frame back when the slice is over), progress(done, total) now and then: from 0 to 1 over the whole scan, never back (how much is left of a part is a guess)
--   RoomScan.World(raw, yield) -> World              pure: which cells count (reached on foot, furniture, the open rim beside it), the closed leaves, the panes. EMPTIES raw as it goes (memory)
--   RoomScan.Leaf(rec, byId) -> seg | nil            pure: the leaf of a door entity when it is CLOSED, {x0, y0, x1, y1, z0, z1}
--   RoomScan.Shoot(x0, y0, x1, y1, bottom, top) -> bool     a bullet goes both ways through the middle of an opening
--   World = {n, g, x0, y0, f, c, ix, iy, sky, fill, disp, void, m, a, b, axis, walk, see, door, doors, ladders, panes}, all flat and from 1 (the plan of 2026-12-24 has the details)
--
-- A column every 16 u, a cell per floor of a column that has 40 u of air. The columns are read on demand: the start is the points of the navmesh that are under a roof; from a cell the scan goes on
-- through every free body line, as long as there is a roof, and RIM columns under the open sky. A piece of sky that could be taken for a hole in a roof is then followed until it is known whole or is larger
-- than the largest roofed piece it touches (holes, below): cut short, the strip around a house reads as a skylight.
--
-- Traps of the engine: terrain stops a line from above only (every wall is asked both ways, and a cell whose ceiling line went through the floor above is the hollow under terrain: left out); a line that starts in
-- a solid tells where it ends for a brush (FractionLeftSolid) and not for a prop or terrain; the outside of the map is hit like a floor (util.IsInWorld).
-- No entity is changed. The lines meet the world, its static props and the entities of a WHITELIST: what the map made and nobody moves (NavMeshNG.NavObstacle, the rule of the generator). Doors, what they carry, what breaks,
-- players, NPCs, weapons, items, ragdolls, movers and loose props are not in it, whenever they spawn. The engine reads the list again at each line (56 entities: 10 us a line, 2: 3 us), hence one short list per block of the map.
-- The mesh also goes where nobody does: the hollows between the walls and under the terrain. What no spawn, door or object leads to is scanned only when the map painted its floor and its ceiling (S.Lived).
-- A line falls between two steps of an open flight: where the mesh has a floor that the line missed, the floor is asked on both sides of the gap (GAP).
-- The moving pieces one walks on (folding stairs, a drawbridge) are not met by the lines either: where the mesh goes over the void on one of them (sv_navwalkway.lua), its floor is asked by calculation, wherever
-- it is now (S.Ways). The rooms at both ends are then joined like by any stairs.
-- Test seams: S.Ways, S.Trace, S.Hull, S.InWorld, S.Areas, S.Entities, S.Ladders, S.Bounds, S.Nearest, S.Under.

NavMeshNG = NavMeshNG or {}

local S = NavMeshNG.RoomScan or {}
NavMeshNG.RoomScan = S

local G, OFF = 16, 8.31 -- no wall of a map lies on such a line
local RIM = 3 -- columns read under the open sky beside a roof
local MIN_AIR = 40 -- free height of a cell
local MIN_COMMON = 16 -- height two cells must share to be neighbours
local STEP, FALL_MAX = 18, 110 -- a step; the highest piece of furniture
local SAME = 56 -- two floors closer than this are the same place for the finder
local ISLAND = 100 -- cells: a larger raised place is a floor, not furniture
local HOLE = 0.2 -- the rule of the finder: a piece of sky is a hole in a roof when this share of its outline is roof and it is no larger than that roof
local ROUNDS = 24
local GAP = 9 -- half of the widest gap between two steps or two boards that is still a floor
local BESIDE = 32 -- the two sides of a door are looked for this far from its leaf
local PAINTED, CLOSED_MIN = 0.9, 128 * 128 -- a closed place is a place when this share of what it has under a roof, and this much, is painted, floor and ceiling
local CELL, LINK = 2 ^ 22, 2 ^ 23 -- the number of a cell and of a link inside a packed number (a number of Lua holds 53 bits)
S.MAX_CELLS = jit.arch == "x64" and 4000000 or 1000000 -- under CELL. rp_nycity has 2.2 million (1.1 GB of Lua memory at the peak): at one million its eastern half had no rooms. A 32-bit game has 1.5 GB in all

local SKY, DISP, KEPT, DONE, NEAR_DISP, CLOSED, SEED = 1, 2, 4, 8, 16, 32, 64 -- flags of a cell; bits 128 and 256: its distance under the sky (columns)
local FAR = 128
local USE, FILL = 512, 1024 -- the answer of classify

local band, bor, floor, min, max, abs = bit.band, bit.bor, math.floor, math.min, math.max, math.abs

S.Trace = S.Trace or util.TraceLine
S.Hull = S.Hull or util.TraceHull
S.InWorld = S.InWorld or util.IsInWorld
S.Areas = S.Areas or function() return navmesh.GetAllNavAreas() end
S.Entities = S.Entities or function() return ents.GetAll() end
S.Nearest = S.Nearest or function(p) return navmesh.GetNearestNavArea(p, false, 100, false, false) end

S.Under = S.Under or function(p, depth) return navmesh.GetNavArea(p, depth) end

-- the moving pieces one walks on, in both positions (folding stairs, a drawbridge): {{solids}}
S.Ways = S.Ways or function(yield)
	local NW = NavMeshNG.Require("NavWalkway")

	return NW and NW.Shapes({yield = yield}) or {}
end

S.Bounds = S.Bounds or function()
	local lo, hi = game.GetWorld():GetModelBounds()

	return lo, hi
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Pure: groups of cells

local function find(p, i)
	while p[i] ~= i do
		p[i] = p[p[i]]
		i = p[i]
	end

	return i
end

local function join(p, i, j)
	i, j = find(p, i), find(p, j)

	if i < j then p[j] = i elseif j < i then p[i] = j end
end

-- a link of the raw scan in one number: a and b (22 bits each), axis, 4 bits for the body and 4 for the eyes
local LA, LB = CELL * 2 ^ 9, 2 ^ 9

function S.Pack(a, b, axis, bits)
	return a * LA + b * LB + axis * 256 + bits
end

local function unpackLink(l)
	local a = floor(l / LA)
	l = l - a * LA
	local b = floor(l / LB)

	return a, b, l - b * LB
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Pure: doors

local function turn(yaw, x, y)
	local c, s = math.cos(math.rad(yaw)), math.sin(math.rad(yaw))

	return x * c - y * s, x * s + y * c
end

-- where an entity stands when it and all it hangs from are closed: x, y, z, yaw. The closed position of a sliding door and the closed angle of a turning one are given in the space of the parent
local function closedAt(q, byId, depth)
	local p = q.parent and byId[q.parent]
	local pos = q.pos

	if not p or depth > 8 then
		if not q.parent and q.pos1 then return q.pos1[1], q.pos1[2], q.pos1[3], q.yaw end

		return pos[1], pos[2], pos[3], not q.parent and q.turn or q.yaw
	end

	local px, py, pz, pyaw = closedAt(p, byId, depth + 1)
	local x, y, z

	if q.pos1 then
		x, y, z = q.pos1[1], q.pos1[2], q.pos1[3]
	else
		x, y = turn(-p.yaw, pos[1] - p.pos[1], pos[2] - p.pos[2])
		z = pos[3] - p.pos[3]
	end

	x, y = turn(pyaw, x, y)

	return px + x, py + y, pz + z, q.turn and pyaw + q.turn or q.yaw + pyaw - p.yaw
end

-- rec = {pos = {x, y, z}, yaw, mins = {}, maxs = {} (box in its own space), parent = key in byId, pos1 = closed position of a sliding door, turn = closed yaw of a turning one}. nil for a hatch or a lift
function S.Leaf(rec, byId)
	local lo, hi = rec.mins, rec.maxs
	local sx, sy = hi[1] - lo[1], hi[2] - lo[2]

	if hi[3] - lo[3] < 60 or min(sx, sy) > 40 then return nil end

	local x, y, z, yaw = closedAt(rec, byId or {}, 0)
	local mx, my = (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2
	local ax, ay, bx, by

	if sx > sy then
		ax, ay, bx, by = lo[1], my, hi[1], my
	else
		ax, ay, bx, by = mx, lo[2], mx, hi[2]
	end

	ax, ay = turn(yaw, ax, ay)
	bx, by = turn(yaw, bx, by)

	return {x + ax, y + ay, x + bx, y + by, z + lo[3], z + hi[3]}
end

-- does the closed leaf cross the link (x0, y0)-(x1, y1) over the floor f; a leaf whose model is missing hangs up to 64 u over its floor
local function through(s, x0, y0, x1, y1, f)
	if f >= s[6] or f <= s[5] - 64 then return false end
	if max(x0, x1) < min(s[1], s[3]) - 1 or min(x0, x1) > max(s[1], s[3]) + 1 or max(y0, y1) < min(s[2], s[4]) - 1 or min(y0, y1) > max(s[2], s[4]) + 1 then return false end

	local dx, dy = s[3] - s[1], s[4] - s[2]

	if (dx * (y0 - s[2]) - dy * (x0 - s[1])) * (dx * (y1 - s[2]) - dy * (x1 - s[1])) > 0 then return false end

	dx, dy = x1 - x0, y1 - y0

	return (dx * (s[2] - y0) - dy * (s[1] - x0)) * (dx * (s[4] - y0) - dy * (s[3] - x0)) <= 0
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Pure: the raw scan -> what counts
-- raw = {n, x0, y0 (column 0, 0), f, c, pos (ix * 65536 + iy), flag (1 sky, 2 terrain floor, 4 kept, 8 all its neighbours were read, 64 a navmesh area is there), m, link (S.Pack),
--        reach = the cells reached on foot when they are known (tests), doors = {records of S.Leaf + id}, byId, panes = {{x0, y0, z0, x1, y1, z1, kind, id}}, ladders = {{foot, head}}}

-- [column] = {things whose box (x0, y0)-(x1, y1) comes within a column of it}
local function overColumns(raw, list, box)
	local at = {}

	for i, v in ipairs(list) do
		local x0, y0, x1, y1 = box(v)

		for ix = max(0, floor((x0 - raw.x0) / G) - 1), floor((x1 - raw.x0) / G) + 2 do
			for iy = max(0, floor((y0 - raw.y0) / G) - 1), floor((y1 - raw.y0) / G) + 2 do
				local k = ix * 65536 + iy
				local t = at[k]

				if t then t[#t + 1] = i else at[k] = {i} end
			end
		end
	end

	return at
end

-- raw.leaves and raw.glass: the closed leaves, the panes that stop the feet, and where they are
local function hang(raw)
	raw.leaves, raw.glass = {}, {}

	for _, q in ipairs(raw.doors or {}) do
		local seg = S.Leaf(q, raw.byId)

		if seg then raw.leaves[#raw.leaves + 1] = {seg = seg, id = q.id} end
	end

	for _, p in ipairs(raw.panes or {}) do
		if p[6] - p[3] >= 24 and min(p[4] - p[1], p[5] - p[2]) <= 32 then raw.glass[#raw.glass + 1] = p end
	end

	raw.leafAt = overColumns(raw, raw.leaves, function(d) local s = d.seg return min(s[1], s[3]), min(s[2], s[4]), max(s[1], s[3]), max(s[2], s[4]) end)
	raw.glassAt = overColumns(raw, raw.glass, function(p) return p[1], p[2], p[4], p[5] end)
end

-- the closed leaf across the link a-b (0 = none; the last one of the list, as in the prototype)
local function leafOf(raw, a, b)
	local near = raw.leafAt[raw.pos[a]]

	if not near then return 0 end

	local pa, pb = raw.pos[a], raw.pos[b]
	local ia, ib = floor(pa / 65536), floor(pb / 65536)
	local x0, y0, x1, y1 = raw.x0 + ia * G, raw.y0 + (pa - ia * 65536) * G, raw.x0 + ib * G, raw.y0 + (pb - ib * 65536) * G
	local found = 0

	for _, i in ipairs(near) do
		if through(raw.leaves[i].seg, x0, y0, x1, y1, raw.f[a]) then found = i end
	end

	return found
end

-- glass stops the feet, not the eyes: the scan lets both through
local function behindGlass(raw, a, b, axis)
	local near = raw.glassAt[raw.pos[a]]

	if not near then return false end

	local pa = raw.pos[a]
	local ix = floor(pa / 65536)
	local x, y = raw.x0 + (ix + (axis == 0 and 0.5 or 0)) * G, raw.y0 + (pa - ix * 65536 + axis * 0.5) * G
	local t = max(raw.f[a], raw.f[b])

	for _, i in ipairs(near) do
		local p = raw.glass[i]
		local across = p[5] - p[2] < p[4] - p[1] and 1 or 0 -- the axis that crosses the pane

		if across == axis and p[6] > t + 18 and p[3] < t + 64 then
			local u, v, mid, lo, hi = x, y, (p[1] + p[4]) / 2, p[2], p[5]

			if axis == 1 then u, v, mid, lo, hi = y, x, (p[2] + p[5]) / 2, p[1], p[4] end
			if abs(u - mid) <= G / 2 and v >= lo - 3 and v <= hi + 3 then return true end
		end
	end

	return false
end

-- the columns of the raw scan: [column] = first cell * 256 + cells (the cells of a column follow each other)
local function rowsOf(raw)
	if raw.rows then return raw.rows end

	local rows, pos = {}, raw.pos

	for i = 1, raw.n do
		local ix = floor(pos[i] / 65536)
		local iy = pos[i] - ix * 65536
		local row = rows[ix]

		if not row then
			row = {}
			rows[ix] = row
		end

		row[iy] = row[iy] and row[iy] + 1 or i * 256 + 1
	end

	raw.rows = rows

	return rows
end

-- the cells round the end of a ladder: in each column within 48 u, the highest floor up to 48 u over it
local function cellsNear(raw, p)
	local rows, f, out = rowsOf(raw), raw.f, {}
	local ix, iy = floor((p[1] - raw.x0 + OFF) / G), floor((p[2] - raw.y0 + OFF) / G)

	for x = ix - 3, ix + 3 do
		for y = iy - 3, iy + 3 do
			local e = rows[x] and rows[x][y]

			if e and e > 0 then
				local first, best = floor(e / 256), nil

				for i = first, first + e % 256 - 1 do
					if band(raw.flag[i], KEPT) ~= 0 and f[i] <= p[3] + 48 and f[i] >= p[3] - 400 and (not best or f[i] > f[best]) then best = i end
				end

				out[#out + 1] = best
			end
		end
	end

	return out
end

-- The cells reached on foot from the navmesh: steps of 18 u, falls of any height, ladders. A small raised place that only a fall leaves (a table, a crate: the generator puts areas there) is no start of its own.
local function reachOf(raw, yield)
	local f, c, flag, link, n = raw.f, raw.c, raw.flag, raw.link, raw.n
	local p, falls = {}, {}

	for i = 1, n do p[i] = i end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])

		if band(w, 7) == 7 and min(c[a], c[b]) - max(f[a], f[b]) >= 72 and band(flag[a], flag[b], KEPT) ~= 0 then
			local up = f[b] - f[a]

			if abs(up) <= STEP then join(p, a, b) else falls[#falls + 1] = up > 0 and b * CELL + a or a * CELL + b end
		end

		if l % 256 == 0 then yield() end
	end

	local size, roofed, seeded, cut, reached, leak = {}, {}, {}, {}, {}, {}

	for i = 1, n do
		local r, e = find(p, i), flag[i]
		size[r] = (size[r] or 0) + 1

		if band(e, SKY) == 0 then roofed[r] = (roofed[r] or 0) + 1 end
		if band(e, SEED) ~= 0 then seeded[r] = true end

		-- it goes on where nothing was read: its size is not known
		if band(e, KEPT + DONE) == KEPT then
			cut[r] = true
			if band(e, SKY) == 0 then leak[r] = true end
		end

		if i % 1024 == 0 then yield() end
	end

	for r in pairs(seeded) do reached[r] = true end

	for _, e in ipairs(falls) do
		local a = floor(e / CELL)
		local b = e % CELL
		local ra, rb = find(p, a), find(p, b)

		if seeded[ra] and seeded[rb] and not cut[ra] and size[ra] <= ISLAND and size[rb] > size[ra] and f[a] - f[b] <= FALL_MAX then reached[ra] = nil end
	end

	local ladders = {}

	for _, l in ipairs(raw.ladders or {}) do
		local foot, head = cellsNear(raw, l[1]), cellsNear(raw, l[2])
		if foot[1] and head[1] then ladders[#ladders + 1] = {foot, head} end
	end

	repeat
		local more = false

		for k, e in ipairs(falls) do
			local a = find(p, floor(e / CELL))

			if reached[a] then
				local b = find(p, e % CELL)

				-- a large roofed floor without any mesh is no place: the mesh of gm_lakeview has one area on the edge of the empty slab under the whole map (257 000 cells)
				if not reached[b] and (seeded[b] or (roofed[b] or 0) <= ISLAND and not leak[b]) then reached[b], more = true, true end
			end

			if k % 256 == 0 then yield() end
		end

		for _, l in ipairs(ladders) do
			local any = false

			for _, e in ipairs(l) do
				for _, i in ipairs(e) do any = any or reached[find(p, i)] end
			end

			for _, e in ipairs(any and l or {}) do
				for _, i in ipairs(e) do
					local r = find(p, i)
					if not reached[r] then reached[r], more = true, true end
				end
			end
		end
	until not more

	local on = {}

	for i = 1, n do on[i] = reached[find(p, i)] == true end

	return on
end

-- flag USE: the cells of the World; FILL: tops of furniture and window sills = small groups that nobody reaches on foot, beside a floor that is reached. The sky beside one is used too: it shows the edge of a
-- roof or a window sill
local function classify(raw, yield)
	local f, flag, link, n = raw.f, raw.flag, raw.link, raw.n
	local on = raw.reach or reachOf(raw, yield)
	local p, size, touch = {}, {}, {}

	for i = 1, n do p[i] = i end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])

		if band(w, 3) == 3 then
			if not on[a] and not on[b] and band(flag[a], SKY) == 0 and band(flag[b], SKY) == 0 and abs(f[a] - f[b]) <= SAME then join(p, a, b) end
		end

		if l % 256 == 0 then yield() end
	end

	local function unreached(i) return not on[i] and band(flag[i], SKY) == 0 and band(flag[i], KEPT) ~= 0 end

	for i = 1, n do
		if unreached(i) then
			local r = find(p, i)
			size[r] = (size[r] or 0) + 1
		end
	end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])

		if band(w, 3) == 3 and on[a] ~= on[b] then
			local low, high = a, b
			if on[b] then low, high = b, a end

			if unreached(high) and band(flag[low], SKY) == 0 and f[high] >= f[low] and f[high] - f[low] <= FALL_MAX then touch[find(p, high)] = true end
		end

		if l % 256 == 0 then yield() end
	end

	for i = 1, n do
		local r = unreached(i) and find(p, i)
		local e = band(flag[i], USE - 1)

		if r and touch[r] and size[r] <= ISLAND then
			e = e + USE + FILL
		elseif on[i] and band(e, KEPT) ~= 0 then
			e = e + USE
		end

		flag[i] = e
	end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])

		if band(w, 3) == 3 and band(flag[a], FILL) ~= band(flag[b], FILL) then
			local top, side = a, b
			if band(flag[b], FILL) ~= 0 then top, side = b, a end

			if band(flag[side], SKY) ~= 0 and band(flag[side], KEPT) ~= 0 and f[side] <= f[top] + SAME then flag[side] = bor(flag[side], USE) end
		end

		if l % 256 == 0 then yield() end
	end

	raw.known = true
end

-- the World out of the raw scan. The cells go column by column from the lowest x, then y, from the top; the links along x first: the same places give the same numbers whatever the order of the scan
function S.World(raw, yield)
	yield = yield or function() end

	local W = {n = 0, m = 0, g = G, x0 = raw.x0, y0 = raw.y0, f = {}, c = {}, ix = {}, iy = {}, sky = {}, fill = {}, disp = {}, void = {}, a = {}, b = {}, axis = {}, walk = {}, see = {}, door = {},
		doors = {}, ladders = raw.ladders or {}, panes = {}}

	if not raw.leaves then hang(raw) end
	if not raw.known then classify(raw, yield) end

	W.doors, W.panes = raw.leaves, raw.glass
	raw.rows, raw.reach = nil, nil

	local flag, pos, f = raw.flag, raw.pos, raw.f
	local rows, x0, x1, y0 = {}, math.huge, -1, math.huge

	for i = 1, raw.n do
		if band(flag[i], USE) ~= 0 then
			local ix = floor(pos[i] / 65536)
			local iy = pos[i] - ix * 65536
			local row = rows[ix]

			if not row then
				row = {}
				rows[ix] = row
				x0, x1 = min(x0, ix), max(x1, ix)
			end

			if iy < y0 then y0 = iy end

			row[#row + 1] = (iy * 65536 + 65535 - floor((f[i] + 16384) * 2 + 0.5)) * CELL + i
		end

		if i % 1024 == 0 then yield() end
	end

	local from, to, n = {}, {}, 0

	for i = 1, raw.n do to[i] = 0 end

	for ix = x0, x1 do
		local row = rows[ix]

		if row then
			table.sort(row)

			for _, k in ipairs(row) do
				local i = k % CELL
				n = n + 1
				from[n], to[i] = i, n
			end

			rows[ix] = nil
			yield()
		end
	end

	if n == 0 then return W end

	W.n, W.x0, W.y0 = n, raw.x0 + x0 * G, raw.y0 + y0 * G

	-- the links of each cell, x then y
	local link, head, after = raw.link, {}, {}

	for i = 1, 2 * n do head[i] = 0 end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])
		after[l] = 0

		if band(flag[a], flag[b], USE) ~= 0 then
			local h = (w >= 256 and n or 0) + to[a]
			after[l], head[h] = head[h], l
		end

		if l % 256 == 0 then yield() end
	end

	local m, mine = 0, {}
	local wa, wb, waxis, wwalk, wsee, wdoor = W.a, W.b, W.axis, W.walk, W.see, W.door

	for h = 1, 2 * n do
		local l, k = head[h], 0

		while l > 0 do
			local _, b = unpackLink(link[l])
			k = k + 1
			local at = k

			while at > 1 and mine[at - 1] > to[b] * LINK do
				mine[at] = mine[at - 1]
				at = at - 1
			end

			mine[at] = to[b] * LINK + l
			l = after[l]
		end

		for e = 1, k do
			local a, b, w = unpackLink(link[mine[e] % LINK])
			local axis = w >= 256 and 1 or 0
			local door = leafOf(raw, a, b)
			m = m + 1
			wa[m], wb[m], waxis[m], wdoor[m] = to[a], to[b], axis, door
			wwalk[m] = door == 0 and behindGlass(raw, a, b, axis) and 0 or band(w, 15)
			wsee[m] = floor(band(w, 255) / 16)
		end

		if h % 256 == 0 then yield() end
	end

	W.m = m
	raw.link, link, head, after, to = nil, nil, nil, nil, nil

	for k = 1, n do
		local i = from[k]
		local e, ix = flag[i], floor(pos[i] / 65536)
		W.ix[k], W.iy[k] = ix - x0, pos[i] - ix * 65536 - y0
		W.sky[k], W.disp[k], W.fill[k], W.void[k] = band(e, SKY) ~= 0, band(e, DISP) ~= 0, band(e, FILL) ~= 0, false
		if k % 512 == 0 then yield() end
	end

	raw.pos, raw.flag, pos, flag = nil, nil, nil, nil

	for k = 1, n do
		W.f[k], W.c[k] = f[from[k]], raw.c[from[k]]
		if k % 1024 == 0 then yield() end
	end

	raw.f, raw.c = nil, nil

	return W
end

-- Pure: the pieces of sky that the finder could take for a hole in a roof while the scan stopped in the middle of them -> {{need = cells still to read before it is larger than the roof, cell, ...}, ...}
-- The same groups as the finder's: links that a body follows, no closed door, no glass; for the roofs, no lintel either (his are cut at least as small)
local function holes(raw, yield)
	local f, c, flag, link, n = raw.f, raw.c, raw.flag, raw.link, raw.n
	local p, border = {}, {}

	for i = 1, n do p[i] = i end

	local inner = {}

	local function same(a, b, w)
		local gap = min(c[a], c[b]) - max(f[a], f[b])

		if gap < MIN_AIR or band(w, 3) ~= 3 or band(w, 4) == 0 and gap >= 65 then return false end

		local up = f[b] - f[a]

		if band(flag[a], FILL) == band(flag[b], FILL) then return abs(up) <= SAME end
		if band(flag[a], FILL) ~= 0 then return up >= -FALL_MAX and up <= STEP end

		return up <= FALL_MAX and up >= -STEP
	end

	for l = 1, raw.m do
		local a, b, w = unpackLink(link[l])

		if band(flag[a], flag[b], USE) ~= 0 and same(a, b, w) and leafOf(raw, a, b) == 0 and not behindGlass(raw, a, b, w >= 256 and 1 or 0) then
			local sa, sb = band(flag[a], SKY) ~= 0, band(flag[b], SKY) ~= 0

			if sa ~= sb then
				border[#border + 1] = l
			elseif sa then
				join(p, a, b)
				inner[a] = (inner[a] or 0) + 2 -- counted per cell now, per piece below
			elseif band(w, 8) ~= 0 then
				join(p, a, b)
			end
		end

		if l % 256 == 0 then yield() end
	end

	local size, inside, cut = {}, {}, {}
	-- in the order of the places, not of the scan
	local function place(i) return raw.pos[i] * 65536 + 65535 - floor((f[i] + 16384) * 2 + 0.5) end

	for i = 1, n do
		if band(flag[i], USE) ~= 0 then
			local r = find(p, i)
			size[r] = (size[r] or 0) + 1
			if inner[i] then inside[r] = (inside[r] or 0) + inner[i] end

			if band(flag[i], SKY) ~= 0 and band(flag[i], DONE) == 0 then
				local t = cut[r]
				if t then t[#t + 1] = i else cut[r] = {i} end
			end
		end

		if i % 1024 == 0 then yield() end
	end

	local touch, big, list = {}, {}, {}

	for _, l in ipairs(border) do
		local a, b = unpackLink(link[l])
		if band(flag[a], SKY) == 0 then a, b = b, a end

		local s, r = find(p, a), find(p, b)
		touch[s], big[s] = (touch[s] or 0) + 1, max(big[s] or 0, size[r])
	end

	for s, cells in pairs(cut) do
		if touch[s] and size[s] <= big[s] and touch[s] >= HOLE * (4 * size[s] - (inside[s] or 0)) then
			table.sort(cells, function(u, v) return place(u) < place(v) end)
			cells.need, cells.piece = big[s] - size[s] + 1, place(cells[1])
			list[#list + 1] = cells
		end
	end

	table.sort(list, function(u, v) return u.piece < v.piece end)

	return list
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The entities

-- nobody breaks it, nor what carries it: the engine takes away with a thing what is attached to it
local function lasts(ent)
	while IsValid(ent) do
		if NavMeshNG.Bridge.Breaks(ent) then return false end

		ent = ent:GetParent()
	end

	return true
end

-- what the lines meet besides the map itself
S.Solid = S.Solid or function(ent)
	if not ent:IsSolid() then return false end

	local B = NavMeshNG.Bridge
	local kind = B.ObstacleKind(ent)

	return kind == "fixed" or kind == "breakable" and ent:CreatedByMap() and lasts(ent) or B.PropFixed(ent)
end

local DOOR = {func_door = true, func_door_rotating = true, prop_door_rotating = true}
local GLASS, HARD_GLASS = 0, 7 -- m_Material of a func_breakable
local OPENED = 1 -- "starts open" of an old func_door_rotating: the engine swaps its two angles

local function triple(v) return {v.x, v.y, v.z} end

local function record(ent)
	local class, parent = ent:GetClass(), ent:GetParent()
	local rec = {pos = triple(ent:GetPos()), yaw = ent:GetAngles().y, mins = triple(ent:OBBMins()), maxs = triple(ent:OBBMaxs()), parent = IsValid(parent) and parent:EntIndex() or nil, id = ent:MapCreationID()}

	if class == "func_door" then
		local v = ent:GetInternalVariable("m_vecPosition1")
		rec.pos1 = isvector(v) and triple(v) or nil
	elseif DOOR[class] then
		local v = ent:GetInternalVariable(class == "prop_door_rotating" and "m_angRotationClosed" or ent:HasSpawnFlags(OPENED) and "m_vecAngle2" or "m_vecAngle1")
		rec.turn = v and v.y or nil -- an angle comes as a Vector or an Angle
	end

	return rec
end

S.Record = record

local function onDoor(ent)
	for _ = 1, 8 do
		ent = ent:GetParent()
		if not IsValid(ent) then return false end
		if DOOR[ent:GetClass()] then return true end
	end

	return false
end

-- a pane of glass: "breakable", or "solid" when no shot breaks it; nil: no glass
function S.Glass(ent)
	local class = ent:GetClass()

	if class == "func_breakable_surf" then return "breakable" end
	if class ~= "func_breakable" then return nil end

	local material = ent:GetInternalVariable("m_Material")

	if material == GLASS and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 then return "breakable" end

	return (material == GLASS or material == HARD_GLASS) and "solid" or nil
end

local function paneOf(ent)
	local kind = S.Glass(ent)

	if not kind or not ent:IsSolid() or onDoor(ent) then return nil end

	local lo, hi = ent:WorldSpaceAABB()

	return {lo.x, lo.y, lo.z, hi.x, hi.y, hi.z, kind = kind, id = ent:MapCreationID()}
end

-- the usable ladders of the map (their ends are given from the entity), then the ladders of the mesh that are none of those (ladder brushes)
S.Ladders = S.Ladders or function(list, areas)
	local out = {}

	for _, e in ipairs(list) do
		if e:GetClass() == "func_useableladder" and not NavMeshNG.Require("NavLadder").IsFake(e) then
			local top, foot = e:GetInternalVariable("m_vecPlayerMountPositionTop"), e:GetInternalVariable("m_vecPlayerMountPositionBottom")

			if isvector(top) and isvector(foot) then
				local p = e:GetPos()
				top, foot = p + top, p + foot
				if top.z < foot.z then top, foot = foot, top end
				out[#out + 1] = {triple(foot), triple(top)}
			end
		end
	end

	local seen, entities = {}, #out

	for _, area in ipairs(areas) do
		for _, l in ipairs(area.GetLadders and area:GetLadders() or {}) do
			if IsValid(l) and not seen[l:GetID()] then
				seen[l:GetID()] = true
				local foot, head, known = l:GetBottom(), l:GetTop(), false

				for i = 1, entities do
					local a, b = out[i][1], out[i][2]
					known = known or abs(a[1] - foot.x) < 64 and abs(a[2] - foot.y) < 64 and a[3] < head.z and b[3] > foot.z
				end

				if not known then out[#out + 1] = {triple(foot), triple(head)} end
			end
		end
	end

	return out
end

-- short lists of what the lines may meet, per block of the map
local BLOCK, EMPTY = 128, {}

local function blocksOf(list)
	local at = {}

	for _, e in ipairs(list) do
		local lo, hi = e:WorldSpaceAABB()

		for x = floor((lo.x - 40) / BLOCK), floor((hi.x + 40) / BLOCK) do
			for y = floor((lo.y - 40) / BLOCK), floor((hi.y + 40) / BLOCK) do
				local k = x * 65536 + y
				local t = at[k]

				if t then t[#t + 1] = e else at[k] = {e} end
			end
		end
	end

	return at
end

local function met(blocks, x, y)
	return blocks[floor(x / BLOCK) * 65536 + floor(y / BLOCK)] or EMPTY
end

-- entities -> raw.doors, raw.byId, raw.panes; what the lines meet; the same with the glass that no bullet breaks
local function readEntities(raw)
	local solid, hard = {}, {}
	raw.doors, raw.byId, raw.panes = {}, {}, {}

	for _, e in ipairs(S.Entities()) do
		if IsValid(e) then
			local pane = paneOf(e)

			if DOOR[e:GetClass()] then
				local rec = record(e)
				raw.byId[e:EntIndex()] = rec
				raw.doors[#raw.doors + 1] = rec
				local p = e:GetParent()

				for _ = 1, 8 do
					if not IsValid(p) or raw.byId[p:EntIndex()] then break end
					raw.byId[p:EntIndex()] = record(p)
					p = p:GetParent()
				end
			elseif pane then
				raw.panes[#raw.panes + 1] = pane
				if pane.kind == "solid" then hard[#hard + 1] = e end
			elseif S.Solid(e) then
				solid[#solid + 1] = e
				hard[#hard + 1] = e
			end
		end
	end

	S.shotBlocks = blocksOf(hard)

	return blocksOf(solid)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The scan

local DX, DY = {1, -1, 0, 0}, {0, 0, 1, -1}

-- what a mapper puts where somebody goes. Not the grubs, they sit in the rock
local MARKS = {"^info_player_", "^gmod_player_start$", "^info_landmark$", "^info_teleport_destination$", "^item_", "^weapon_", "^npc_", "^func_door", "^prop_door_rotating$", "^func_button$", "^func_breakable",
	"^prop_physics", "^prop_vehicle", "^env_soundscape"}
local NO_MARK = {npc_antlion_grub = true, npc_bullseye = true}

local function marks(e)
	local class = IsValid(e) and e:GetClass()

	if not class or NO_MARK[class] or not e:CreatedByMap() then return false end

	for _, pattern in ipairs(MARKS) do
		if string.find(class, pattern) then return true end
	end

	return false
end

-- is this area under the terrain: from one of its points a line up goes out through the back of the ground, and the way down meets it (rocks can hide the other points; no area is on both sides).
-- An area is flat and the terrain is not: a bump through its plane is no hollow, hence BUMP
local BUMP = 64 -- the bumps of gm_construct reach 51; at 80 low hollows of gm_lakeview come back

local function buried(area, top)
	local a, b = area:GetCorner(0), area:GetCorner(2)
	local far = max(abs(b.x - a.x), abs(b.y - a.y)) > 64 and 1 or 0
	local q = {mask = MASK_PLAYERSOLID, filter = {}, whitelist = true, output = {}}
	local p = Vector(0, 0, 0)

	for i = -far, far do
		for j = -far, far do
			p:SetUnpacked(a.x + (b.x - a.x) * (0.5 + i / 3), a.y + (b.y - a.y) * (0.5 + j / 3), 0)
			local z = area:GetZ(p) + 36
			q.start, q.endpos = Vector(p.x, p.y, z), Vector(p.x, p.y, top)
			S.Trace(q)
			local up = q.output.Fraction

			if not q.output.StartSolid then
				local high = z + (top - z) * up - 1
				local low = z - 36 + BUMP
				q.start, q.endpos = Vector(p.x, p.y, high), Vector(p.x, p.y, low)
				if high > low then S.Trace(q) end
				if high > low and q.output.Hit and q.output.HitTexture == "**displacement**" then return true end
			end
		end
	end

	return false
end

-- a face that players were meant to see: not nodraw, skip, clip...; terrain and models prove nothing, the hollows have them too
local function painted(tr)
	local t = string.lower(tr.HitTexture or "")

	return tr.Hit and not tr.StartSolid and not tr.HitSky and t ~= "" and t ~= "**displacement**" and t ~= "**studio**" and t ~= "**empty**" and string.sub(t, 1, 6) ~= "tools/"
end

-- Among the areas that nothing leads to (lived[area] = false): the closed places that the map painted, a sealed cellar, a floor without stairs. The hollows of a map have a bare floor or a bare ceiling
local function addPainted(areas, lived, top, rest)
	local number, group, left = {}, {}, {}

	for _, area in ipairs(areas) do
		if lived[area] == false and IsValid(area) then
			left[#left + 1] = area
			number[area], group[#left] = #left, #left
		end
	end

	local roofed, good = {}, {}
	local q = {mask = MASK_PLAYERSOLID, filter = {}, whitelist = true, output = {}}

	for i, area in ipairs(left) do
		if IsValid(area) then
			for _, other in ipairs(area:GetAdjacentAreas()) do
				if number[other] then join(group, i, number[other]) end
			end
		end

		if i % 256 == 0 then rest() end
	end

	for i, area in ipairs(left) do
		if IsValid(area) then
			local a, b = area:GetCorner(0), area:GetCorner(2)
			local p = Vector((a.x + b.x) / 2, (a.y + b.y) / 2, 0)
			p.z = area:GetZ(p) + 36
			q.start, q.endpos = p, Vector(p.x, p.y, top)
			S.Trace(q)

			if q.output.Hit and not q.output.HitSky and not q.output.StartSolid then
				local g, size = find(group, i), abs((b.x - a.x) * (b.y - a.y))
				local ceiling = painted(q.output)
				roofed[g] = (roofed[g] or 0) + size
				q.endpos = Vector(p.x, p.y, p.z - 72)
				if ceiling then S.Trace(q) end
				if ceiling and painted(q.output) then good[g] = (good[g] or 0) + size end
			end
		end

		if i % 16 == 0 then rest() end
	end

	for i, area in ipairs(left) do
		local g = find(group, i)

		if (good[g] or 0) >= CLOSED_MIN and good[g] >= PAINTED * roofed[g] then lived[area] = true end
	end
end

-- Lived(areas, entities, rest) -> the areas that can be walked to, not through the hollow under the terrain, from a place where the map put something, and the closed places that it painted; how many were left out.
-- All of them when nothing marks any place
function S.Lived(areas, entities, rest)
	local rungs, lived, todo = {}, {}, {}

	for i, area in ipairs(areas) do
		lived[area] = false

		for _, ladder in ipairs(IsValid(area) and area:GetLadders() or {}) do
			local id = ladder:GetID()
			rungs[id] = rungs[id] or {}
			table.insert(rungs[id], area)
		end

		if i % 256 == 0 then rest() end
	end

	local _, hi = S.Bounds()
	local top, dark = min(hi.z + 64, 16300), {}

	local function reach(area)
		if lived[area] ~= false or dark[area] then return end

		dark[area] = buried(area, top)
		if dark[area] then return end

		lived[area] = true
		todo[#todo + 1] = area
	end

	for _, e in ipairs(entities) do
		if marks(e) then
			local p = e:WorldSpaceCenter()
			local area = S.Nearest(p)

			if area then reach(area) end

			-- a door leads to both its sides, a locked one too (gm_late: the nearest area to the middle of the door was always the corridor's)
			local leaf = DOOR[e:GetClass()] and S.Leaf(record(e), {})

			if leaf then
				local dx, dy = leaf[3] - leaf[1], leaf[4] - leaf[2]
				local far = BESIDE / max(math.sqrt(dx * dx + dy * dy), 1)

				for side = -1, 1, 2 do
					area = S.Nearest(Vector((leaf[1] + leaf[3]) / 2 - dy * far * side, (leaf[2] + leaf[4]) / 2 + dx * far * side, p.z))

					if area then reach(area) end
				end
			end
		end
	end

	local all = #todo == 0 -- nothing marks any place

	local steps = 0

	while #todo > 0 do
		local area = table.remove(todo)

		-- an addon can remove an area between two frames
		if IsValid(area) then
			for _, other in ipairs(area:GetAdjacentAreas()) do reach(other) end

			for _, ladder in ipairs(area:GetLadders()) do
				for _, other in ipairs(rungs[ladder:GetID()] or {}) do
					if IsValid(other) then reach(other) end
				end
			end
		end

		steps = steps + 1

		if steps % 16 == 0 then rest() end
	end

	if not all then addPainted(areas, lived, top, rest) end

	local out = {}

	for _, area in ipairs(areas) do
		if (all or lived[area]) and IsValid(area) then out[#out + 1] = area end
	end

	return out, #areas - #out
end

function S.Run(yield, progress)
	yield, progress = yield or function() end, progress or function() end

	local info = {traces = 0, columns = 0, followed = 0, cut = 0, kept = 0, cells = 0}

	-- The parts of the scan by their share of the time, measured on d1_canals_05, d2_coast_04 and gm_lakeview: the places that can be walked to 4 %, the roofed places 56, the sky beside them 10, the pieces
	-- of sky that are followed 30. begin, finish = the part under way; howFar() -> done, total inside it, asked every 64 cells
	local told, begin, finish, howFar, expanded = 0, 0, 0, nil, 0

	local function tell(done, total)
		told = max(told, begin + (finish - begin) * min(done / max(total, 1), 1))
		progress(told, 1)
	end

	local areas
	areas, info.empty = S.Lived(S.Areas(), S.Entities(), yield)
	local lo, hi = S.Bounds()
	local bx, by = floor(lo.x / G) - 2, floor(lo.y / G) - 2
	local nx, ny = min(65535, floor(hi.x / G) + 3 - bx), min(65535, floor(hi.y / G) + 3 - by)
	local x0, y0, TOP, BOT = bx * G + OFF, by * G + OFF, min(hi.z + 64, 16300), max(lo.z - 64, -16380)
	local f, c, pos, flag, link, rows = {}, {}, {}, {}, {}, {}
	local raw = {n = 0, m = 0, x0 = x0, y0 = y0, f = f, c = c, pos = pos, flag = flag, link = link, rows = rows}
	local blocks = readEntities(raw)
	raw.ladders = S.Ladders(S.Entities(), areas)
	hang(raw)
	local ways = S.Ways(yield)

	-- one Vector per role and one answer: a line makes no garbage
	local from, to, mins, maxs, p = Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0)
	local tr = {}
	local ray = {start = from, endpos = to, mask = MASK_PLAYERSOLID, output = tr, filter = EMPTY, whitelist = true}
	local hull = {start = from, endpos = to, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, output = tr, filter = EMPTY, whitelist = true}
	local CLIP, NO_CLIP = CONTENTS_PLAYERCLIP, band(MASK_PLAYERSOLID, bit.bnot(CONTENTS_PLAYERCLIP))
	local trace, sweep, inWorld = S.Trace, S.Hull, S.InWorld

	local function line(ax, ay, az, ex, ey, ez, mask)
		from:SetUnpacked(ax, ay, az)
		to:SetUnpacked(ex, ey, ez)
		ray.mask = mask
		info.traces = info.traces + 1
		trace(ray)

		return tr
	end

	-- half units, as the dumps of the prototype
	local function add(ix, iy, low, high, bits)
		local i = raw.n + 1
		raw.n = i
		f[i], c[i], pos[i], flag[i] = floor(low * 2 + 0.5) / 2, floor(high * 2 + 0.5) / 2, ix * 65536 + iy, bits
	end

	-- the height of the floor at z on both sides of (x, y), nil when one side has none
	local function bridge(x, y, z)
		for d = 1, 3, 2 do
			local sum = 0

			for k = d, d + 1 do
				local ex, ey = x + DX[k] * GAP, y + DY[k] * GAP
				line(ex, ey, z + STEP, ex, ey, z - STEP, MASK_PLAYERSOLID)
				sum = tr.Hit and not tr.StartSolid and tr.HitNormal.z > 0 and sum and sum + z + STEP - 2 * STEP * tr.Fraction
			end

			if sum then return sum / 2 end
		end
	end

	-- the floor of a moving piece near the height z of the mesh; beside its end, where the mesh goes on over a gap too narrow to fall in, the one of the end
	local function deck(x, y, z)
		local NW = #ways > 0 and NavMeshNG.Require("NavWalkway")

		for k = 0, NW and 4 or -1 do
			local ex, ey = x + (DX[k] or 0) * NW.LIP, y + (DY[k] or 0) * NW.LIP

			for _, way in ipairs(ways) do
				local floorZ = NW.Floor(way.solids, ex, ey, z + STEP, z - STEP)
				if floorZ then return floorZ end
			end
		end
	end

	-- the floors of the mesh in the air between low and high that the line missed -> the ceiling of what is left under them
	local function gaps(ix, iy, x, y, low, high, bits)
		local from = high - MIN_AIR

		while from - low > STEP do
			p:SetUnpacked(x, y, from)
			local area = S.Under(p, from - low - STEP)
			local z = area and area:GetZ(p)

			if not z or z <= low + STEP or z > from + STEP or raw.n >= S.MAX_CELLS then break end

			local floorZ = bridge(x, y, z) or deck(x, y, z)

			if floorZ and high - floorZ >= MIN_AIR then
				add(ix, iy, floorZ, high, bits)
				high, bits = floorZ - 2, 0
			end

			from = min(z, high) - MIN_AIR
		end

		return high, bits
	end

	-- the cells of a column, from the top; as the prototype's dump read them (roomsdump_job.lua)
	local function read(ix, iy)
		local x, y = x0 + ix * G, y0 + iy * G
		local z, above, first, terrain = TOP, nil, raw.n + 1, false
		ray.filter = met(blocks, x, y)
		info.columns = info.columns + 1

		for _ = 1, 400 do
			if z <= BOT or raw.n >= S.MAX_CELLS or raw.n - first >= 250 then break end

			line(x, y, z, x, y, BOT, MASK_PLAYERSOLID)
			local texture = tr.HitTexture
			terrain = terrain or texture == "**displacement**"

			if tr.StartSolid then
				local left = tr.FractionLeftSolid

				if tr.AllSolid and left <= 0 and texture ~= "**studio**" and texture ~= "**displacement**" then break end

				z = left > 0 and left < 1 and z - left * (z - BOT) - 0.1 or z - 8
			else
				if not tr.Hit or tr.Fraction >= 1 then break end

				local fz = z + tr.Fraction * (BOT - z)
				p:SetUnpacked(x, y, fz + 1)

				if not tr.HitSky and tr.HitNormal.z > 0 and inWorld(p) then
					local ground = texture == "**displacement**"
					local ez = above and above + 2 or TOP
					line(x, y, fz + 1, x, y, ez, MASK_PLAYERSOLID)
					terrain = terrain or tr.HitTexture == "**displacement**"

					-- no hit: the line went past the floor above, so this is the hollow under terrain (or nothing closes the map)
					if not tr.StartSolid and tr.Hit and tr.Fraction < 1 then
						local cz, sky = fz + 1 + tr.Fraction * (ez - fz - 1), tr.HitSky

						if not (above and cz > above) then
							if band(tr.Contents, CLIP) ~= 0 and band(tr.Contents, CONTENTS_SOLID) == 0 then
								line(x, y, fz + 1, x, y, TOP, NO_CLIP)
								sky = tr.HitSky or not tr.Hit
							end

							if cz - fz >= MIN_AIR then
								local bits
								cz, bits = gaps(ix, iy, x, y, fz, cz, sky and SKY or 0)
								if cz - fz >= MIN_AIR then add(ix, iy, fz, cz, bits + (ground and DISP or 0)) end
							end
						end
					end
				end

				-- just under its face the terrain is met again at once, for 12 u: the line starts lower then
				local again = above and texture == "**displacement**" and z - fz < 0.1
				above, z = fz, fz - (again and G or 0.5)
			end
		end

		for i = first, terrain and raw.n or 0 do flag[i] = flag[i] + NEAR_DISP end

		yield()

		return first * 256 + raw.n - first + 1
	end

	local function column(ix, iy)
		if ix < 0 or iy < 0 or ix > nx or iy > ny then return 0 end

		local row = rows[ix]

		if not row then
			row = {}
			rows[ix] = row
		end

		local e = row[iy]

		if not e then
			e = read(ix, iy)
			if e % 256 == 0 then e = 0 end
			row[iy] = e
		end

		return e
	end

	-- the 8 bits of the link between two neighbour cells: free for the body, free for the eyes, at 20, 40 and 64 u over the higher floor and 8 u under the lower ceiling, both ways
	local function bitsOf(i, j, ax, ay, ex, ey)
		local high, low = max(f[i], f[j]), min(c[i], c[j])
		local gap = low - high
		ray.filter = met(blocks, ax, ay)
		hull.filter = ray.filter

		-- a thin upright box holds the four lines: nothing met both ways = all are free (3 times less work than 8 lines). It misses 1 wall of terrain in 100: indoors the lines go one by one there
		if band(bor(flag[i], flag[j]), NEAR_DISP) == 0 or band(flag[i], flag[j], SKY) ~= 0 then
			local tall = gap > 136
			local bottom = min(high + 20, low - 8)
			local top = tall and high + 64 or max(low - 8, gap > 65 and high + 64 or gap > 41 and high + 40 or gap > 21 and high + 20 or 0)
			maxs:SetUnpacked(0, 0, top - bottom)
			from:SetUnpacked(ax, ay, bottom)
			to:SetUnpacked(ex, ey, bottom)
			sweep(hull)

			if not tr.Hit and not tr.StartSolid then
				from:SetUnpacked(ex, ey, bottom)
				to:SetUnpacked(ax, ay, bottom)
				sweep(hull)

				if not tr.Hit and not tr.StartSolid then
					if not tall then return (8 + (gap > 21 and 1 or 0) + (gap > 41 and 2 or 0) + (gap > 65 and 4 or 0)) * 17 end

					line(ax, ay, low - 8, ex, ey, low - 8, MASK_PLAYERSOLID)

					if not tr.Hit and not tr.StartSolid then
						line(ex, ey, low - 8, ax, ay, low - 8, MASK_PLAYERSOLID)
						if not tr.Hit and not tr.StartSolid then return 255 end
					end
				end
			end
		end

		local bits, bit1 = 0, 1

		for k = 1, 4 do
			local z = k == 1 and high + 20 or k == 2 and high + 40 or k == 3 and high + 64 or low - 8

			if z < low - 1 and z > high then
				line(ax, ay, z, ex, ey, z, MASK_PLAYERSOLID)
				local free = not tr.Hit and not tr.StartSolid

				if free then
					line(ex, ey, z, ax, ay, z, MASK_PLAYERSOLID)
					free = not tr.Hit and not tr.StartSolid
				end

				if free then
					bits = bits + bit1 * 17
				else
					line(ax, ay, z, ex, ey, z, MASK_BLOCKLOS)

					if not tr.Hit and not tr.StartSolid then
						line(ex, ey, z, ax, ay, z, MASK_BLOCKLOS)
						if not tr.Hit and not tr.StartSolid then bits = bits + bit1 * 16 end
					end
				end
			end

			bit1 = bit1 * 2
		end

		return bits
	end

	local roofs, skies = {}, {{}, {}} -- cells whose neighbours are still to be read: under a roof; 1 and 2 columns out
	local follow -- the cells of the piece of sky that is being followed

	local function keep(i, far, same)
		local e = flag[i]

		if band(e, SKY) == 0 then
			if band(e, KEPT) == 0 then
				flag[i] = e + KEPT
				roofs[#roofs + 1] = i
				info.kept = info.kept + 1
			end

			return
		end

		far = min(far, RIM)

		if band(e, KEPT) == 0 then
			flag[i] = e + KEPT + far * FAR
			info.kept = info.kept + 1
			if follow and same then follow[#follow + 1] = i end
		elseif band(e, DONE) == 0 and far < band(floor(e / FAR), 3) then
			flag[i] = e % FAR + far * FAR
		else
			return
		end

		if far < RIM then skies[far][#skies[far] + 1] = i end
	end

	local function neighbours(i, visit)
		local ix = floor(pos[i] / 65536)
		local iy = pos[i] - ix * 65536

		for d = 1, 4 do
			local e = column(ix + DX[d], iy + DY[d])
			local first = floor(e / 256)

			for j = first, first + e % 256 - 1 do
				if min(c[i], c[j]) - max(f[i], f[j]) >= MIN_COMMON then visit(i, j, d, ix, iy) end
			end
		end
	end

	local function join2(i, j, d, ix, iy)
		local back = d == 2 or d == 4
		local ax, ay = x0 + ix * G, y0 + iy * G
		local bits = bitsOf(i, j, ax, ay, ax + DX[d] * G, ay + DY[d] * G)
		raw.m = raw.m + 1
		link[raw.m] = S.Pack(back and j or i, back and i or j, d > 2 and 1 or 0, bits)

		return bits
	end

	local function visit(i, j, d, ix, iy)
		if band(flag[j], DONE) ~= 0 or band(flag[i], flag[j], CLOSED) ~= 0 then return end -- read from the other side
		if band(join2(i, j, d, ix, iy), 3) ~= 3 then return end

		keep(j, (band(flag[i], SKY) ~= 0 and band(floor(flag[i] / FAR), 3) or 0) + 1, abs(f[i] - f[j]) <= SAME)
	end

	-- The mesh in blocks of 128 u. Under a roof the scan stays within two blocks of it, one up or down: a leak into the hollows of the map goes no further
	local mesh, near = {}, {}

	-- ix, iy: a column; z: a height
	local function meshBlock(ix, iy, z) return (floor(ix / 8) * 8192 + floor(iy / 8)) * 512 + floor((z + 16384) / 128) + 1 end

	for _, area in ipairs(areas) do
		if not IsValid(area) then continue end

		local a, b = area:GetCorner(0), area:GetCorner(2)
		local low, high = min(a.z, b.z), max(a.z, b.z)

		for k = 1, 3, 2 do
			local z = area:GetCorner(k).z
			low, high = min(low, z), max(high, z)
		end

		for x = floor((min(a.x, b.x) - x0) / 128), floor((max(a.x, b.x) - x0) / 128) do
			for y = floor((min(a.y, b.y) - y0) / 128), floor((max(a.y, b.y) - y0) / 128) do
				for z = floor(low / 128), floor(high / 128) do mesh[meshBlock(x * 8, y * 8, z * 128)] = true end
			end
		end

		yield()
	end

	local function nearMesh(i)
		local ix = floor(pos[i] / 65536)
		local k = meshBlock(ix, pos[i] - ix * 65536, f[i])
		local known = near[k]

		if known == nil then
			known = false

			for x = -2, 2 do
				for y = -2, 2 do
					for z = -1, 1 do known = known or mesh[k + (x * 8192 + y) * 512 + z] == true end
				end
			end

			near[k] = known
		end

		return known
	end

	local function expand(i)
		if band(flag[i], DONE) ~= 0 or raw.m >= LINK - 1024 or band(flag[i], SKY) == 0 and not nearMesh(i) then return end

		neighbours(i, visit)
		flag[i] = flag[i] + DONE
		expanded = expanded + 1
		if expanded % 64 == 0 then tell(howFar()) end
		yield()
	end

	local function drain(list)
		while #list > 0 do
			local i = list[#list]
			list[#list] = nil
			expand(i)
		end
	end

	-- the cells still in the lists may add others: the bar slows down, it does not go back
	local function flood(from, to)
		local before = expanded
		begin, finish = from, to
		howFar = function() return expanded - before, expanded - before + #roofs + #skies[1] + #skies[2] end

		repeat
			drain(roofs)
			local near = #skies[1] > 0 and skies[1] or skies[2]
			local i = near[#near]

			if i then
				near[#near] = nil
				expand(i)
			end
		until not i and #roofs == 0

		tell(1, 1)
	end

	-- the cell of a column whose floor is nearest to z
	local function cellAt(ix, iy, z, tolerance)
		local e = rows[ix] and rows[ix][iy]

		if not e or e == 0 then return nil end

		local first, best, off = floor(e / 256), nil, tolerance

		for i = first, first + e % 256 - 1 do
			local d = abs(f[i] - z)
			if d <= off then best, off = i, d end
		end

		return best
	end

	local function columnsOf(area)
		local a, b = area:GetCorner(0), area:GetCorner(2)
		local ix0, ix1 = math.ceil((min(a.x, b.x) - x0) / G), floor((max(a.x, b.x) - x0) / G)
		local iy0, iy1 = math.ceil((min(a.y, b.y) - y0) / G), floor((max(a.y, b.y) - y0) / G)

		-- an area thinner than a column has the column nearest to its middle
		if ix0 > ix1 then
			ix0 = floor(((a.x + b.x) / 2 - x0) / G + 0.5)
			ix1 = ix0
		end

		if iy0 > iy1 then
			iy0 = floor(((a.y + b.y) / 2 - y0) / G + 0.5)
			iy1 = iy0
		end

		return ix0, ix1, iy0, iy1
	end

	local under, walked = 0, 0 -- the columns of the mesh: all of them, those already looked at

	for _, area in ipairs(areas) do
		if IsValid(area) then
			local ix0, ix1, iy0, iy1 = columnsOf(area)
			under = under + (ix1 - ix0 + 1) * (iy1 - iy0 + 1)
		end

		yield()
	end

	-- A roofed place is read whole from the first area that touches it: the work done is counted in cells too (a cell costs far more than a column that is known), against the columns that are left
	begin, finish = 0.04, 0.6
	howFar = function() return 2 * info.kept + walked, 2 * info.kept + max(under, walked) end

	-- 1. every place under a roof that the mesh covers: a point every 3 columns, a line up only where the scan has not come yet
	for k, area in ipairs(areas) do
		if not IsValid(area) then continue end

		local ix0, ix1, iy0, iy1 = columnsOf(area)
		local ix = ix0

		while ix <= ix1 and IsValid(area) do
			local iy = iy0

			while iy <= iy1 and IsValid(area) do
				if ix >= 0 and iy >= 0 and ix <= nx and iy <= ny then
					local x, y = x0 + ix * G, y0 + iy * G
					p:SetUnpacked(x, y, 0)
					local z = area:GetZ(p)

					if not (rows[ix] and rows[ix][iy]) then
						ray.filter = met(blocks, x, y)
						line(x, y, z + 36, x, y, TOP, NO_CLIP)
						if tr.StartSolid or tr.Hit and not tr.HitSky then column(ix, iy) end
					end

					local i = cellAt(ix, iy, z, 40)
					if i and band(flag[i], SKY) == 0 then keep(i, 0) end
				end

				iy = iy < iy1 and min(iy + 3, iy1) or iy1 + 1
			end

			drain(roofs)
			yield()
			ix = ix < ix1 and min(ix + 3, ix1) or ix1 + 1
		end

		walked = walked + (ix1 - ix0 + 1) * (iy1 - iy0 + 1)
		if k % 16 == 0 then tell(howFar()) end
	end

	-- 2. where the mesh is, among what was read
	local function markMesh()
		for _, area in ipairs(areas) do
			if not IsValid(area) then continue end

			local ix0, ix1, iy0, iy1 = columnsOf(area)

			for ix = ix0, ix1 do
				local row = rows[ix]

				for iy = row and iy0 or 1, row and iy1 or 0 do
					if row[iy] and row[iy] > 0 then
						p:SetUnpacked(x0 + ix * G, y0 + iy * G, 0)
						local i = cellAt(ix, iy, area:GetZ(p), 24)
						if i and band(flag[i], KEPT) ~= 0 then flag[i] = bor(flag[i], SEED) end
					end
				end
			end

			yield()
		end
	end

	-- 3. the links between cells at the edge of what was read
	local function closeEdge(i, j, d, ix, iy)
		if band(flag[j], KEPT + DONE + CLOSED) == KEPT + CLOSED then join2(i, j, d, ix, iy) end
	end

	local function closeEdges()
		for i = 1, raw.n do
			if band(flag[i], KEPT + DONE + CLOSED) == KEPT then
				local ix = floor(pos[i] / 65536)
				local iy = pos[i] - ix * 65536

				-- only the columns that were read
				for d = 1, 4 do
					local e = rows[ix + DX[d]] and rows[ix + DX[d]][iy + DY[d]] or 0
					local first = floor(e / 256)

					for j = first, first + e % 256 - 1 do
						if min(c[i], c[j]) - max(f[i], f[j]) >= MIN_COMMON then closeEdge(i, j, d, ix, iy) end
					end
				end

				flag[i] = flag[i] + CLOSED
				yield()
			end
		end
	end

	flood(0.6, 0.7)

	-- 4. the pieces of sky cut short are followed until none can pass for a hole
	for round = 1, ROUNDS do
		closeEdges()
		markMesh()
		classify(raw, yield)
		local list = holes(raw, yield)
		info.cut = #list

		if #list == 0 or round == ROUNDS or raw.n >= S.MAX_CELLS then break end

		-- the first round has nearly all of the work, each next one a fifth of what the bar has left
		local from, to, all, gone = 1 - 0.3 * 0.2 ^ (round - 1), 1 - 0.3 * 0.2 ^ round, 0, 0
		local at, limit = 1, 0
		for _, piece in ipairs(list) do all = all + #piece + piece.need * 1.1 + 16 end
		begin, finish = from, to - (to - from) / 10
		howFar = function() return gone + min(at, limit), all end

		for _, piece in ipairs(list) do
			follow = piece
			local before = #piece
			at, limit = 1, before + piece.need * 1.1 + 16

			while follow[at] and #follow <= limit do
				expand(follow[at])
				at = at + 1
			end

			info.followed = info.followed + #follow - before
			follow = nil
			gone, at = gone + limit, 0
		end

		raw.known = false
		flood(finish, to)
	end

	begin, finish = 0, 1
	tell(1, 1)
	info.cells = raw.n
	info.full = raw.n >= S.MAX_CELLS or raw.m >= LINK - 1024 -- the rest of the map was not read
	f, c, pos, flag, link, rows = nil, nil, nil, nil, nil, nil -- World lets go of these tables one by one
	return S.World(raw, yield), info
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- A finished opening: does a bullet go through its middle, both ways. A pane that breaks lets it through, the glass that does not break stops it

function S.Shoot(x0, y0, x1, y1, bottom, top)
	if not S.shotBlocks then readEntities({}) end

	local x, y, z = (x0 + x1) / 2, (y0 + y1) / 2, (bottom + top) / 2
	local dx, dy = y0 - y1, x1 - x0
	local d = math.sqrt(dx * dx + dy * dy)
	local a, b = Vector(x, y, top + 8), Vector(x, y, bottom - 8) -- a hatch: straight down

	if d >= 1 then
		dx, dy = dx / d * 24, dy / d * 24
		a, b = Vector(x - dx, y - dy, z), Vector(x + dx, y + dy, z)
	end

	local out = {}
	local q = {start = a, endpos = b, mask = MASK_SHOT, output = out, filter = met(S.shotBlocks, x, y), whitelist = true}
	S.Trace(q)

	if out.Hit or out.StartSolid then return false end

	q.start, q.endpos = b, a
	S.Trace(q)

	return not (out.Hit or out.StartSolid)
end

return S
