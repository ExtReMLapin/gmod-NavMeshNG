-- What the navmesh viewer draws (pure, shared: tests/sh_navshowsel_test.lua runs it without a screen). The client (cl_navshow.lua) holds the areas and the links of the live mesh as flat
-- arrays. They are cut into BLOCKS, cubes of the map: a block is written once into the graphics card and kept, so what is left to choose is which blocks are near, and only when the player has moved. (Until
-- 2026-12-29 the areas themselves were read and sorted again twice a second, standing still too: 105 ms each time for the 63 168 areas and 297 688 links of gm_white_forest_valley, a stutter.)
--   Sel.Blocks(size) -> T                     no block yet; T.list = the blocks {areas, links = {numbers}, x0, y0, z0, x1, y1, z1 = the box of its areas}, T.nA, T.nL = the areas and links already in
--   Sel.Grow(T, S, Lk, most) -> bool          puts at most `most` new areas and links in their blocks; true when one was added. A link is in the block of the area it starts from
--   Sel.Near(T, eye, cfg) -> {n, areas, links, cut, [k] = block}     the blocks whose box is within cfg.radius (ONE distance for the three axes, owner 2026-12-14), the nearest first, as long as their
--                                             areas are no more than cfg.maxDraw (the nearest block is always there); cut = some were left out
--   Sel.SizeFor(radius) -> u                  the side of a block: small enough for the edge of the drawing to look round, large enough to have few of them

NavMeshNG = NavMeshNG or {}

local Sel = {}
NavMeshNG.NavShowSel = Sel

-- the convars of the viewer, in this shared file because a replicated convar must be declared in the two realms
local CHEAT = bit.bor(FCVAR_REPLICATED, FCVAR_CHEAT, FCVAR_NOTIFY) -- not archived: a cheat switch starts at 0 every session
local PLAIN = FCVAR_REPLICATED

NavMeshNG.AddCvar("navmeshng_navshow", "0", "1 = draw the live navmesh around you (needs sv_cheats 1; set on the server console of a dedicated server). 0 = nothing", CHEAT)
NavMeshNG.AddCvar("navmeshng_navshow_radius", "2500", "navmesh viewer: the blocks of the map (512 to 2048 u) this close to the player are drawn, units, the same distance up, down and sideways (500 to 20000)", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_max_draw", "1500", "navmesh viewer: most areas drawn at once, the nearest blocks first (50 to 20000)", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_lift", "4", "navmesh viewer: the drawing floats this many units above the floor so that it does not sink into it (0 to 30)", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_fast", "1", "navmesh viewer: 1 = each block of the map is written once into the graphics card (many times lighter); 0 = one call per line", PLAIN)

-- the width in bits of the number of an area in the links of the net message: 18 bits hold up to 262 143 (gm_boreas has 66 989; a 16-bit number made a link to area 66 988 arrive as 1 452)
Sel.ID_BITS = 18
-- a coordinate travels as a signed 18-bit number of half units
Sel.COORD_BITS = 18

-- what an area is, for its colour: the first that fits. The number travels on Sel.KIND_BITS
Sel.KIND_BITS = 3
Sel.NORMAL, Sel.CROUCH, Sel.STAIRS, Sel.BLOCKED, Sel.CLIFF = 0, 1, 2, 3, 4

function Sel.KindOf(area)
	if area:IsBlocked() then return Sel.BLOCKED end
	if area:HasAttributes(NAV_MESH_CROUCH) then return Sel.CROUCH end
	if area:HasAttributes(NAV_MESH_STAIRS) then return Sel.STAIRS end
	if area:HasAttributes(NAV_MESH_CLIFF) then return Sel.CLIFF end

	return Sel.NORMAL
end

local MAXQ = 131071

function Sel.Q(v)
	local q = math.floor(v * 2 + 0.5)

	return q > MAXQ and MAXQ or (q < -MAXQ and -MAXQ or q)
end

function Sel.Unq(q)
	return q / 2
end

-- one area as sv_navshow.lua writes it, read from the message under way into the flat arrays S as number n (their next one when not given) -> its number
function Sel.ReadArea(S, n)
	local x0, y0, x1, y1 = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
	local zNW, zNE, zSE, zSW = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
	n = n or S.n + 1
	S.n = math.max(S.n, n)
	S.x0[n], S.y0[n], S.x1[n], S.y1[n] = x0, y0, x1, y1
	S.zNW[n], S.zNE[n], S.zSE[n], S.zSW[n] = zNW, zNE, zSE, zSW
	S.cx[n], S.cy[n], S.cz[n] = (x0 + x1) * 0.5, (y0 + y1) * 0.5, (zNW + zNE + zSE + zSW) * 0.25

	return n
end

-- The links: rows k = 1 .. n, i[k] -> j[k], one[k] = nobody comes back by it. They arrive area after area; rows[i] = the rows of area i. A row that leads to its own area is not drawn.
function Sel.NewLinks()
	return {n = 0, i = {}, j = {}, one = {}, first = {}, count = {}, more = {}}
end

function Sel.AddLink(L, i, j, one)
	local n = L.n + 1
	L.n, L.i[n], L.j[n], L.one[n] = n, i, j, one
	local first = L.first[i]

	if not first then
		L.first[i], L.count[i] = n, 1
	elseif first + L.count[i] == n then
		L.count[i] = L.count[i] + 1
	else
		L.more[i] = L.more[i] or {}
		table.insert(L.more[i], n)
	end
end

-- the links of area i are now those: list = {{j, one}, ...}. Its rows are used again, new ones are added at the end
function Sel.SetLinks(L, i, list)
	local rows = {}

	for k = L.first[i] or 1, (L.first[i] or 1) + (L.count[i] or 0) - 1 do rows[#rows + 1] = k end

	table.Add(rows, L.more[i])

	for q, k in ipairs(rows) do
		local new = list[q]
		L.j[k], L.one[k] = new and new[1] or i, new ~= nil and new[2]
	end

	for q = #rows + 1, #list do Sel.AddLink(L, i, list[q][1], list[q][2]) end
end

function Sel.SizeFor(radius)
	return radius <= 2000 and 512 or radius <= 10000 and 1024 or 2048
end

function Sel.Blocks(size)
	return {size = size, nA = 0, nL = 0, list = {}, at = {}, of = {}} -- at[key] = a block, of[area] = its block
end

local function blockAt(T, x, y, z)
	local floor, size = math.floor, T.size
	local key = (floor(x / size) + 512) * 1048576 + (floor(y / size) + 512) * 1024 + floor(z / size) + 512
	local b = T.at[key]

	if not b then
		b = {areas = {}, links = {}, x0 = math.huge, y0 = math.huge, z0 = math.huge, x1 = -math.huge, y1 = -math.huge, z1 = -math.huge}
		T.at[key] = b
		T.list[#T.list + 1] = b
	end

	return b
end

function Sel.Grow(T, S, Lk, most)
	local min, max = math.min, math.max
	local fromA, fromL = T.nA, T.nL
	local toA = min(S.n, fromA + most)

	for i = fromA + 1, toA do
		local b = blockAt(T, S.cx[i], S.cy[i], S.cz[i])
		b.areas[#b.areas + 1] = i
		T.of[i] = b
		b.x0, b.y0, b.z0 = min(b.x0, S.x0[i]), min(b.y0, S.y0[i]), min(b.z0, S.zNW[i], S.zNE[i], S.zSE[i], S.zSW[i])
		b.x1, b.y1, b.z1 = max(b.x1, S.x1[i]), max(b.y1, S.y1[i]), max(b.z1, S.zNW[i], S.zNE[i], S.zSE[i], S.zSW[i])
	end

	T.nA = toA

	for k = fromL + 1, min(Lk.n, fromL + most - (toA - fromA)) do
		local b = T.of[Lk.i[k]]

		if not b or not T.of[Lk.j[k]] then break end -- one of its areas has not arrived yet: the next call goes on from here

		b.links[#b.links + 1] = k
		T.nL = k
	end

	return T.nA > fromA or T.nL > fromL
end

-- the squared distance from a point to the box of a block, 0 inside
function Sel.Dist2(b, x, y, z)
	local dx = x < b.x0 and b.x0 - x or x > b.x1 and x - b.x1 or 0
	local dy = y < b.y0 and b.y0 - y or y > b.y1 and y - b.y1 or 0
	local dz = z < b.z0 and b.z0 - z or z > b.z1 and z - b.z1 or 0

	return dx * dx + dy * dy + dz * dz
end

local function nearer(a, b) return a.d2 < b.d2 end

function Sel.Near(T, eye, cfg)
	local r2 = cfg.radius * cfg.radius
	local x, y, z = eye.x, eye.y, eye.z
	local found, near = {}, {n = 0, areas = 0, links = 0, cut = false}

	for _, b in ipairs(T.list) do
		b.d2 = Sel.Dist2(b, x, y, z)
		if b.d2 <= r2 then found[#found + 1] = b end
	end

	table.sort(found, nearer)

	for k, b in ipairs(found) do
		if k > 1 and near.areas + #b.areas > cfg.maxDraw then near.cut = true break end

		near[k], near.n = b, k
		near.areas, near.links = near.areas + #b.areas, near.links + #b.links
	end

	return near
end

-- The two ends of the line that draws the link i -> j. The line NEVER enters an area:
--   * the facing points: on each axis, the middle of the stretch the two areas share in plan (two neighbours that touch: the middle of their common edge), or the near edge when they do not
--     overlap on that axis (a gap, a diagonal: the corner). `a` is the facing point on the border of i, the other one is the facing point on j;
--   * the line runs from a toward the facing point of j and stops at 60 % of the way: both directions of a two-way link are drawn, each from its own area, and the two halves overlap into one
--     full line; a one-way link shows as a part-line that leaves from the area it opens from, pointing the way;
--   * two areas that touch (same height: the two facing points are one point): a small tick (Sel.LINK_TICK u each side) lies ON the shared edge, centred, never longer than what the two share;
--   * two areas one above the other (a drop): the facing points are the same in plan and the line is the vertical between the two floors.
-- Heights: the area's own floor at the point (bilinear over its four corners) + lift. Pure, no allocation: returns ax, ay, az, bx, by, bz.
Sel.LINK_TICK = 6
Sel.LINK_FRACTION = 0.6

local function floorAt(S, i, x, y)
	local x0, y0, x1, y1 = S.x0[i], S.y0[i], S.x1[i], S.y1[i]
	local u = x1 > x0 and (x - x0) / (x1 - x0) or 0.5
	local v = y1 > y0 and (y - y0) / (y1 - y0) or 0.5
	-- corners: NW (x0, y0), NE (x1, y0), SE (x1, y1), SW (x0, y1)
	local north = S.zNW[i] + (S.zNE[i] - S.zNW[i]) * u
	local south = S.zSW[i] + (S.zSE[i] - S.zSW[i]) * u

	return north + (south - north) * v
end

-- The lines that hatch an area, beside its colour: slanted where one crouches, across the rise on stairs, none elsewhere. A list of {ax, ay, az, bx, by, bz}; pure
Sel.HATCH = 24 -- u between two slanted lines, along x
Sel.TREAD = 16
Sel.MAX_HATCH = 64 -- lines of one area at most: on a large one they are farther apart

function Sel.Hatch(S, i)
	local kind, out = S.kind[i], {}

	if kind ~= Sel.CROUCH and kind ~= Sel.STAIRS then return out end

	local x0, y0 = math.min(S.x0[i], S.x1[i]), math.min(S.y0[i], S.y1[i])
	local w, h = math.abs(S.x1[i] - S.x0[i]), math.abs(S.y1[i] - S.y0[i])

	local function line(ax, ay, bx, by) out[#out + 1] = {ax, ay, floorAt(S, i, ax, ay), bx, by, floorAt(S, i, bx, by)} end

	if kind == Sel.CROUCH then
		local every = math.max(Sel.HATCH, (w + h) / Sel.MAX_HATCH)

		for d = every, w + h - 1, every do line(x0 + math.min(d, w), y0 + math.max(d - w, 0), x0 + math.max(d - h, 0), y0 + math.min(d, h)) end

		return out
	end

	local alongX = math.abs(S.zNE[i] - S.zNW[i]) + math.abs(S.zSE[i] - S.zSW[i]) >= math.abs(S.zSW[i] - S.zNW[i]) + math.abs(S.zSE[i] - S.zNE[i])
	local length = alongX and w or h
	local every = math.max(Sel.TREAD, length / Sel.MAX_HATCH)

	for d = every, length - 1, every do
		if alongX then line(x0 + d, y0, x0 + d, y0 + h) else line(x0, y0 + d, x0 + w, y0 + d) end
	end

	return out
end

-- the facing coordinate on one axis: (point on i, point on j, the length of the stretch they share on this axis, 0 when they do not overlap)
local function facing(i0, i1, j0, j1)
	local lo, hi = i0 > j0 and i0 or j0, i1 < j1 and i1 or j1

	if lo <= hi then
		local m = (lo + hi) * 0.5

		return m, m, hi - lo
	end

	if i1 < j0 then return i1, j0, 0 end

	return i0, j1, 0
end

-- The arrow of a link one can take one way only: ax, ay, az (tail), bx, by, bz (tip). From the border of i to that of j; between two areas that touch, or a step apart, it goes through the border.
Sel.ARROW = 16 -- u on each side of the border, less in a small area
Sel.HEAD, Sel.HEAD_HALF = 12, 6

function Sel.Arrow(S, i, j, lift)
	local ax, bx = facing(S.x0[i], S.x1[i], S.x0[j], S.x1[j])
	local ay, by = facing(S.y0[i], S.y1[i], S.y0[j], S.y1[j])
	local az, bz = floorAt(S, i, ax, ay), floorAt(S, j, bx, by)

	if math.abs(bx - ax) + math.abs(by - ay) < 1 and math.abs(bz - az) <= 18 then
		local dx, dy = S.cx[j] - S.cx[i], S.cy[j] - S.cy[i]
		local alongX = math.abs(dx) >= math.abs(dy)
		local lo, hi = alongX and S.x0 or S.y0, alongX and S.x1 or S.y1
		local s = (alongX and dx or dy) < 0 and -1 or 1
		local p, q = math.min(Sel.ARROW, (hi[i] - lo[i]) / 2) * s, math.min(Sel.ARROW, (hi[j] - lo[j]) / 2) * s

		if alongX then ax, bx = ax - p, bx + q else ay, by = ay - p, by + q end

		az, bz = floorAt(S, i, ax, ay), floorAt(S, j, bx, by)
	end

	return ax, ay, az + lift, bx, by, bz + lift
end

-- the head of an arrow from a to b: two crossed darts, seen from every side, each the four corners of a quad
function Sel.ArrowHead(a, b)
	local way = b - a
	local length = way:Length()

	if length < 0.1 then return {} end

	way = way / length
	local size = math.min(1, length * 0.6 / Sel.HEAD)
	local side = math.abs(way.z) > 0.9 and Vector(1, 0, 0) or Vector(-way.y, way.x, 0):GetNormalized()
	local back, notch, out = b - way * Sel.HEAD * size, b - way * Sel.HEAD * size * 0.7, {}

	for k, s in ipairs({side, way:Cross(side)}) do
		s = s * Sel.HEAD_HALF * size
		out[k] = {Vector(b.x, b.y, b.z), back + s, notch, back - s} -- a copy: the caller uses b again
	end

	return out
end

function Sel.LinkEnds(S, i, j, lift)
	local ax, bx, ox = facing(S.x0[i], S.x1[i], S.x0[j], S.x1[j])
	local ay, by, oy = facing(S.y0[i], S.y1[i], S.y0[j], S.y1[j])
	local az = floorAt(S, i, ax, ay) + lift
	local bz = floorAt(S, j, bx, by) + lift
	local dx, dy, dz = bx - ax, by - ay, bz - az

	if dx * dx + dy * dy + dz * dz < 1 then
		-- the two areas touch: a tick along the shared edge (the edge runs across the way from the centre of i to the centre of j)
		if math.abs(S.cx[j] - S.cx[i]) >= math.abs(S.cy[j] - S.cy[i]) then
			local h = oy * 0.5
			h = h < Sel.LINK_TICK and h or Sel.LINK_TICK

			return ax, ay - h, floorAt(S, i, ax, ay - h) + lift, ax, ay + h, floorAt(S, i, ax, ay + h) + lift
		end

		local h = ox * 0.5
		h = h < Sel.LINK_TICK and h or Sel.LINK_TICK

		return ax - h, ay, floorAt(S, i, ax - h, ay) + lift, ax + h, ay, floorAt(S, i, ax + h, ay) + lift
	end

	local f = Sel.LINK_FRACTION

	return ax, ay, az, ax + dx * f, ay + dy * f, az + dz * f
end
