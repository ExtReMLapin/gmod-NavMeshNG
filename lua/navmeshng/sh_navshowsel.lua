-- What the navmesh viewer draws (pure, shared: tests/sh_navshowsel_test.lua runs it without a screen). The client (cl_navshow.lua) holds the areas and the links of the live mesh as flat
-- arrays; Select picks the ones to draw around the player:
--   * ONE distance for the three axes, navmeshng_navshow_radius (owner 2026-12-14: no separate height setting; it was a height limit of its own, a quarter-weighted vertical when 0);
--   * a BOX first: a cube of half-side radius around the player. An area whose centre is farther than the radius in x, in y or in z is dropped with three comparisons, before any multiplication
--     (most of a big mesh goes here, and the floors far above and below with it);
--   * then the squared distance dx2 + dy2 + dz2 <= radius2 (no square root: the radius is squared once, the distances are compared squared), the vertical counting in full, so a corner of the box
--     is out and the order of the nearest is the true distance;
--   * the links are chosen like the areas: the NEAREST first, cut at 3 x the cap;
--   * a uniform grid of 512 u cells (built once, grown as the net messages bring more areas, not rebuilt) so that a selection visits only the cells under the box: on a mesh of 13 700 areas it
--     reads a few hundreds of areas instead of 13 700 + 27 000 links. The result is the same as the brute force (cfg.noGrid forces it: the test compares).
-- Ported from the choice of the old comparison view (one mesh now: no before / after, no delta; the height setting is gone).

NavMeshNG = NavMeshNG or {}

local Sel = {}
NavMeshNG.NavShowSel = Sel

-- the convars of the viewer, in this shared file because a replicated convar must be declared in the two realms
local CHEAT = bit.bor(FCVAR_REPLICATED, FCVAR_CHEAT, FCVAR_NOTIFY) -- not archived: a cheat switch starts at 0 every session
local PLAIN = FCVAR_REPLICATED

NavMeshNG.AddCvar("navmeshng_navshow", "0", "1 = draw the live navmesh around you (needs sv_cheats 1; set on the server console of a dedicated server). 0 = nothing", CHEAT)
NavMeshNG.AddCvar("navmeshng_navshow_radius", "2500", "navmesh viewer: only the areas this close to the player are drawn, units, the same distance up, down and sideways (500 to 20000)", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_max_draw", "1500", "navmesh viewer: most areas drawn at once, the nearest first (50 to 20000); the links are drawn up to three times this", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_lift", "4", "navmesh viewer: the drawing floats this many units above the floor so that it does not sink into it (0 to 30)", PLAIN)
NavMeshNG.AddCvar("navmeshng_navshow_fast", "1", "navmesh viewer: 1 = the drawing is batched into a few meshes rebuilt when the selection changes (about 20 times lighter); 0 = one call per line", PLAIN)

-- the width in bits of the number of an area in the links of the net message: 18 bits hold up to 262 143 (gm_boreas has 66 989; a 16-bit number made a link to area 66 988 arrive as 1 452)
Sel.ID_BITS = 18
-- a coordinate travels as a signed 18-bit number of half units
Sel.COORD_BITS = 18

local SHIFT = 2097152 -- the key of a candidate is floor(distance squared) * SHIFT + its index, so a sort of the keys is a sort by distance

local CELL = 512
local OFF = 4096
local MAXQ = 131071

function Sel.Q(v)
	local q = math.floor(v * 2 + 0.5)

	return q > MAXQ and MAXQ or (q < -MAXQ and -MAXQ or q)
end

function Sel.Unq(q)
	return q / 2
end

local function cellOf(v)
	local g = math.floor(v / CELL)

	return g < -OFF + 1 and -OFF + 1 or (g > OFF - 2 and OFF - 2 or g)
end

local function cellKey(gx, gy)
	return (gx + OFF) * 8192 + (gy + OFF)
end

-- The grid of a list (the areas, or the links by the cell of their first area): cells[key] = the indices; n = how many are already in. Grows, never rebuilt, unless the list was replaced by a
-- smaller one (a new mesh).
local function growAreas(S)
	local g = S.grid

	if not g or g.n > S.n then
		g = {n = 0, cells = {}}
		S.grid = g
	end

	local cells, cx, cy = g.cells, S.cx, S.cy

	for i = g.n + 1, S.n do
		local key = cellKey(cellOf(cx[i]), cellOf(cy[i]))
		local list = cells[key]

		if list then
			list[#list + 1] = i
		else
			cells[key] = {i}
		end
	end

	g.n = S.n

	return g
end

local function growLinks(S, Lk)
	local g = Lk.grid

	if not g or g.n > Lk.n then
		g = {n = 0, cells = {}}
		Lk.grid = g
	end

	local cells, cx, cy, li = g.cells, S.cx, S.cy, Lk.i

	for k = g.n + 1, Lk.n do
		local i = li[k]

		if not cx[i] then break end -- the area of this link has not arrived yet: the grid stops here and goes on at the next selection

		local key = cellKey(cellOf(cx[i]), cellOf(cy[i]))
		local list = cells[key]

		if list then
			list[#list + 1] = k
		else
			cells[key] = {k}
		end

		g.n = k
	end

	return g
end

-- The indices under the box of the eye: a list, or nil when the whole list is to be read (the box is bigger than the list, or noGrid).
local function candidates(g, count, eye, r, cfg)
	if cfg.noGrid then
		return nil
	end

	local gx0, gx1, gy0, gy1 = cellOf(eye.x - r), cellOf(eye.x + r), cellOf(eye.y - r), cellOf(eye.y + r)

	if (gx1 - gx0 + 1) * (gy1 - gy0 + 1) >= count then
		return nil
	end

	local out, n, cells = {}, 0, g.cells

	for gx = gx0, gx1 do
		for gy = gy0, gy1 do
			local list = cells[cellKey(gx, gy)]

			if list then
				for q = 1, #list do
					n = n + 1
					out[n] = list[q]
				end
			end
		end
	end

	return out, n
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

-- S = {n, cx, cy, cz, ...}, Lk = {n, i, j}, cfg = {radius, maxDraw, noGrid}, eye = a vector.
-- Returns {codes, n, cut, links, nl, linksCut, used, visited}: the indices of the areas (the nearest first) and of the links (the nearest first, by the area they start from), cut = the cap
-- left areas out, linksCut = the cap of links left links out, used = "grid" or "brute", visited = how many areas and links were read (the grid reads the ones under the box, the brute force
-- all of them: a count that does not depend on the machine's load, the test compares it).
function Sel.Select(S, Lk, cfg, eye)
	local r = cfg.radius
	local r2 = r * r
	local ex, ey, ez = eye.x, eye.y, eye.z
	local cap = cfg.maxDraw
	local maxLinks = cap * 3
	local used = "brute"
	local cx, cy, cz = S.cx, S.cy, S.cz
	local areas, nA = {}, 0
	local links, nL = {}, 0
	local list, cnt

	if not cfg.noGrid then
		list, cnt = candidates(growAreas(S), S.n, eye, r, cfg)
	end

	if list then used = "grid" end

	local visited = list and cnt or S.n

	for q = 1, visited do
		local i = list and list[q] or q
		local dx = cx[i] - ex
		local dy = cy[i] - ey
		local dz = cz[i] - ez

		if dx <= r and dx >= -r and dy <= r and dy >= -r and dz <= r and dz >= -r then
			local d2 = dx * dx + dy * dy + dz * dz

			if d2 <= r2 then
				nA = nA + 1
				areas[nA] = math.floor(d2) * SHIFT + i
			end
		end
	end

	local llist, lcnt

	if not cfg.noGrid then
		llist, lcnt = candidates(growLinks(S, Lk), Lk.n, eye, r, cfg)
	end

	local li = Lk.i
	local nLinks = llist and lcnt or Lk.n
	visited = visited + nLinks

	for q = 1, nLinks do
		local k = llist and llist[q] or q
		local i = li[k]
		local ax = cx[i]

		if ax then
			local dx = ax - ex
			local dy = cy[i] - ey
			local dz = cz[i] - ez

			if dx <= r and dx >= -r and dy <= r and dy >= -r and dz <= r and dz >= -r then
				local d2 = dx * dx + dy * dy + dz * dz

				if d2 <= r2 then
					nL = nL + 1
					links[nL] = math.floor(d2) * SHIFT + k
				end
			end
		end
	end

	table.sort(areas)
	table.sort(links)

	local out, total = {}, 0

	for k = 1, nA do
		if total >= cap then break end
		total = total + 1
		out[total] = areas[k] % SHIFT
	end

	local linkOut, nl = {}, 0

	for k = 1, nL do
		if nl >= maxLinks then break end
		nl = nl + 1
		linkOut[nl] = links[k] % SHIFT
	end

	return {codes = out, n = total, cut = total >= cap and nA > cap, links = linkOut, nl = nl, linksCut = nl >= maxLinks and nL > maxLinks, used = used, visited = visited}
end
