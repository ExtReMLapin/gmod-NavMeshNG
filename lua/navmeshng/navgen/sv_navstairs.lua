-- NM-18 STAIRCASE VERIFICATION (agent fmeshfix, 2026-11-27; the owner: "I want the stairs not to be broken"). A PURE reader of a navigation mesh, any mesh (the engine's .nav, the
-- one our generator builds, the one the runtime repair fixed): it FINDS the staircases and says what is wrong with each one. The walking checks (a soldier's own path, a soldier that walks
-- it up and down) are in tests/jobs/navstairs_job.lua; this file only reads areas as plain tables, the lint's shape (NavMeshNG.NavLint: id, x0, y0, x1, y1, zNW, zNE, zSE, zSW, attr, to).
--
-- WHAT IS A STAIRCASE. Two areas that TOUCH (NavMeshNG.NavLint.Pairs: footprints within 2 u) make a STEP EDGE when the lint calls the pair "stairs" (a STAIRS attribute on either one, or two treads
-- at most 40 u deep with a height change over 2 u, or a sloped area: NL.Classify) or the height change is a stair riser (6 to 30 u: over the soldier's 18 u it is counted `steep`) between two treads. Step edges join areas into groups
-- (union-find); a group of 3 areas or more that climbs 12 u or more is a flight. (The SDK's TestStairs rewrites ALL the attribute bits of an area: nothing here writes an attribute.)
--   NS.Detect(areas, opt) -> flights    {id, areas = {index...} (bottom first), bottom, top (indices), rise, steps (step edges), maxRiser, minRiser, steep (edges over the soldier's step), attr (areas
--                                       with STAIRS), cx / cy / cz of the bottom and of the top as bx, by, bz, tx, ty, tz}
-- The checks of each flight (unlinked treads, overlaps, a walk up and down) are for the tests and the jobs only: X.Analyse of tests/lib/navlint.lua.
-- opt: gap 2, step 18 (the soldier's), riserMin 6, riserMax 30, tread 40, minAreas 3, minRise 12, yield().

NavMeshNG = NavMeshNG or {}

local NS = {}
NavMeshNG.NavStairs = NS

NS.DEFAULTS = {step = 18, riserMin = 6, riserMax = 30, tread = 40, minAreas = 3, minRise = 12} -- riserMax: the lint's own limit of a pair; over the step (18) a riser is counted steep

local abs, max, min = math.abs, math.max, math.min

local function centre(A)
	local cx, cy = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2

	return cx, cy, NavMeshNG.NavLint.ZAt(A, cx, cy)
end

local function load()
	NavMeshNG.Require("NavLint")

	return NavMeshNG.NavLint
end

-- the step edges: touching pairs that belong to a staircase
local function edges(areas, opt)
	local NL = load()
	local depth = NL.Depth
	local P = NL.Pairs(areas, opt)
	local rmin, rmax, tread = opt.riserMin or NS.DEFAULTS.riserMin, opt.riserMax or NS.DEFAULTS.riserMax, opt.tread or NS.DEFAULTS.tread
	local E = {}

	for k = 1, #P do
		local p = P[k]
		local A, B = areas[p.a], areas[p.b]
		local adz = abs(p.dz)
		local attr = bit.band(A.attr or 0, NL.STAIRS) ~= 0 or bit.band(B.attr or 0, NL.STAIRS) ~= 0
		local cls = NL.Classify(p, A, B, opt)
		local riser = adz >= rmin and adz <= rmax and depth(A, p.axis) <= tread and depth(B, p.axis) <= tread

		if attr or cls == "stairs" or riser then E[#E + 1] = p end
	end

	return E, P
end

function NS.Detect(areas, opt)
	opt = opt or {}
	local E = edges(areas, opt)
	local parent = {}

	local function find(x)
		while parent[x] ~= x do
			parent[x] = parent[parent[x]]
			x = parent[x]
		end

		return x
	end

	for k = 1, #E do
		local a, b = E[k].a, E[k].b

		parent[a] = parent[a] or a
		parent[b] = parent[b] or b

		local ra, rb = find(a), find(b)

		if ra ~= rb then parent[ra] = rb end
	end

	local groups = {}

	for x in pairs(parent) do
		local r = find(x)

		groups[r] = groups[r] or {areas = {}, edges = {}}
		groups[r].areas[#groups[r].areas + 1] = x
	end

	for k = 1, #E do
		local g = groups[find(E[k].a)]

		g.edges[#g.edges + 1] = E[k]
	end

	local minAreas, minRise = opt.minAreas or NS.DEFAULTS.minAreas, opt.minRise or NS.DEFAULTS.minRise
	local step = opt.step or NS.DEFAULTS.step
	local flights = {}

	for _, g in pairs(groups) do
		if #g.areas >= minAreas then
			local zs = {}
			local lo, hi

			for _, i in ipairs(g.areas) do
				local _, _, z = centre(areas[i])

				zs[i] = z

				if not lo or z < zs[lo] or (z == zs[lo] and i < lo) then lo = i end
				if not hi or z > zs[hi] or (z == zs[hi] and i < hi) then hi = i end
			end

			local rise = zs[hi] - zs[lo]

			if rise >= minRise then
				table.sort(g.areas, function(a, b)
					if zs[a] ~= zs[b] then return zs[a] < zs[b] end

					return a < b
				end)

				local maxR, minR, steep, attrN = 0, math.huge, 0, 0

				for _, e in ipairs(g.edges) do
					local adz = abs(e.dz)

					maxR = max(maxR, adz)
					if adz > 2 then minR = min(minR, adz) end
					if adz > step then steep = steep + 1 end
				end

				for _, i in ipairs(g.areas) do
					if bit.band(areas[i].attr or 0, load().STAIRS) ~= 0 then attrN = attrN + 1 end
				end

				local bx, by, bz = centre(areas[lo])
				local tx, ty, tz = centre(areas[hi])

				flights[#flights + 1] = {areas = g.areas, bottom = lo, top = hi, rise = rise, steps = #g.edges, maxRiser = maxR, minRiser = minR == math.huge and 0 or minR, steep = steep,
					attr = attrN, bx = bx, by = by, bz = bz, tx = tx, ty = ty, tz = tz, edges = g.edges}
			end
		end
	end

	-- a stable order: bottom area first by id then index
	table.sort(flights, function(f, g)
		local fa, ga = areas[f.bottom].id, areas[g.bottom].id

		if fa ~= ga then return fa < ga end

		return f.bottom < g.bottom
	end)

	for n, f in ipairs(flights) do f.id = n end

	return flights
end

-- WHICH AREAS GET THE MARK STAIRS (NAVREVIEW1-c, 2026-12-13; one rule for all since 2026-12-30). Read on the real floor, never on the areas alone: the generator covers a flight with an area for each tread, or with
-- one that lies aslant over two of them (gm_construct: 14 of the 19 stair areas of the engine had no mark), and it cuts a sand dune in the same manner.
-- From the middle of the area one goes along the floor in the four directions. It is on stairs when one of them goes down a riser (a jump of NS.RISER_JUMP between two samples) and another one goes up a riser, no more than the
-- depth of a tread between the two; when they climb more than a step together, within NS.REACH; and when the risers make at least half of that climb (a roof with a rim, a slope are none). What goes up and comes down
-- again (a rail, a sleeper) is no climb. So the floor at the foot, the landing at the top and a room with a flight at each end are none; the tread where a staircase turns is one.
NS.FLOOR_INC = 2
NS.RISER_JUMP = 3
NS.CLIMB_SHARE = 0.5
NS.REACH = 60 -- u from the middle of the area
NS.KERB = 12 -- u: up and down again within this is a kerb, a rail, no step (rp_downtown_re: 8 u on both sides of a gutter)

-- one direction: how far its first riser is (nil: none), up (1) or down (-1), the height won and the part of it that risers make
local function walk(floor, x, y, z0, dx, dy)
	local z, first, way, climbed = z0, nil, 0, 0
	local before, at -- as it was in front of the last riser

	for t = NS.FLOOR_INC, NS.REACH, NS.FLOOR_INC do
		if not first and t > NS.DEFAULTS.tread then break end

		local to = floor(x + dx * t, y + dy * t, z)
		if not to or abs(to - z) > NS.DEFAULTS.step then break end

		local d = to - z

		if abs(d) >= NS.RISER_JUMP then
			local s = d > 0 and 1 or -1

			if first and s ~= way then
				if t - at <= NS.KERB then return unpack(before, 1, 4) end

				break
			end

			before, at = {first, way, z - z0, climbed}, t
			first, way, climbed = first or t, s, climbed + d
		end

		z = to
	end

	return first, way, z - z0, climbed
end

local function onStairs(A, floor)
	local x, y, z = centre(A)
	z = floor(x, y, z + 8)

	if not z then return false end

	local down, up = {}, {}

	for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
		local first, way, rise, climbed = walk(floor, x, y, z, d[1], d[2])
		if first then table.insert(way > 0 and up or down, {first, rise, climbed}) end
	end

	for _, l in ipairs(down) do
		for _, h in ipairs(up) do
			local rise = h[2] - l[2]
			if l[1] + h[1] <= NS.DEFAULTS.tread and rise > NS.DEFAULTS.step and h[3] - l[3] >= NS.CLIMB_SHARE * rise then return true end
		end
	end

	return false
end

-- the indices of the areas that are on stairs; floor(x, y, zHint) -> z | nil = the real floor (W.floor of the generator)
function NS.StairIndices(areas, floor, yield)
	load()
	local out = {}

	for i, A in ipairs(areas) do
		if yield and i % 16 == 0 then yield() end

		-- no floor is read where there can be none: a wide flat area has no riser on both sides of its middle
		local flat = max(A.zNW, A.zNE, A.zSE, A.zSW) - min(A.zNW, A.zNE, A.zSE, A.zSW) < NS.RISER_JUMP
		if not (flat and min(A.x1 - A.x0, A.y1 - A.y0) > NS.DEFAULTS.tread) and onStairs(A, floor) then out[#out + 1] = i end
	end

	return out
end

return NS
