-- NM-18 STAIRCASE VERIFICATION (agent fmeshfix, 2026-11-27; the owner: "I want the stairs not to be broken"). A PURE reader of a navigation mesh, any mesh (the engine's .nav, the
-- one our generator builds, the one the runtime repair fixed): it FINDS the staircases and says what is wrong with each one. The walking checks (a soldier's own path, a soldier that walks
-- it up and down) are in tests/jobs/navstairs_job.lua; this file only reads areas as plain tables, the lint's shape (NavMeshNG.NavLint: id, x0, y0, x1, y1, zNW, zNE, zSE, zSW, attr, to).
--
-- WHAT IS A STAIRCASE. Two areas that TOUCH (NavMeshNG.NavLint.Pairs: footprints within 2 u) make a STEP EDGE when the lint calls the pair "stairs" (a STAIRS attribute on either one, or two treads
-- at most 40 u deep with a height change over 2 u, or a sloped area: NL.Classify) or the height change is a stair riser (6 to 30 u: over the soldier's 18 u it is counted `steep`) between two treads. Step edges join areas into groups
-- (union-find); a group of 3 areas or more that climbs 12 u or more is a flight. (The SDK's TestStairs rewrites ALL the attribute bits of an area: nothing here writes an attribute.)
--   NS.Detect(areas, opt) -> flights    {id, areas = {index...} (bottom first), bottom, top (indices), rise, steps (step edges), maxRiser, minRiser, steep (edges over the soldier's step), attr (areas
--                                       with STAIRS), cx / cy / cz of the bottom and of the top as bx, by, bz, tx, ty, tz}
--   NS.Analyse(areas, opt) -> flights   the same, each with its checks: unlinked = {{ida, idb, why, dz, x, y, z, class, defect, way (a way round of 3 links or less inside the flight)}} (touching treads a soldier could walk and that have no link; opt.walk says
--                                       why: nil = the body walks across: a defect), overlaps (overlaps at the same floor that involve an area of the flight), cut (pairs a stall rule of OUR generator
--                                       cut: opt.whyGen), walkUp / walkDown (a walkable route over the flight's own links, bottom to top and back: false = a link is missing or climbs over a step),
--                                       gap = the largest riser among the links of the flight (u): over opt.step (18) it is a fact of the map, not of the mesh
-- opt: gap 2, step 18 (the soldier's), riserMin 6, riserMax 30, tread 40, minAreas 3, minRise 12, walk(ax, ay, az, bx, by, bz) -> nil | reason, whyGen(a, b) -> string, yield().

NavMeshNG = NavMeshNG or {}

local NS = {}
NavMeshNG.NavStairs = NS

NS.WAY_HOPS = 3 -- an unlinked pair with a way round of at most this many links inside its flight is a harmless cut
NS.DEFAULTS = {step = 18, riserMin = 6, riserMax = 30, tread = 40, minAreas = 3, minRise = 12} -- riserMax: the lint's own limit of a pair; over the step (18) a riser is counted steep

local abs, max, min = math.abs, math.max, math.min

local function depth(A, axis)
	return axis == "x" and (A.x1 - A.x0) or (A.y1 - A.y0)
end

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

-- is `to` reachable from `from` over the flight's own links that a soldier walks (a link that climbs at most the step, any drop), in at most maxHops links (nil: no limit)? The seam height of a
-- link is read from the edge list.
local function route(flight, areas, from, to, step, maxHops)
	local rise = {}

	for _, e in ipairs(flight.edges) do
		rise[e.a * 1048576 + e.b] = e.dz -- b - a at the seam
		rise[e.b * 1048576 + e.a] = -e.dz
	end

	local member = {}

	for _, i in ipairs(flight.areas) do member[i] = true end

	local seen, q, h = {[from] = 0}, {from}, 1

	while h <= #q do
		local x = q[h]
		h = h + 1

		if x == to then return true end

		if not maxHops or seen[x] < maxHops then
			for y in pairs(areas[x].to) do
				local dz = rise[x * 1048576 + y]

				if member[y] and seen[y] == nil and (dz == nil or dz <= step) then
					seen[y] = seen[x] + 1
					q[#q + 1] = y
				end
			end
		end
	end

	return false
end

-- NAVREVIEW1-c (2026-12-13): which areas of the flights NS.Detect found WRITE the STAIRS attribute. Our generator cuts a staircase into one flat tread per step, so its own per-area rule
-- (sv_navgen_attrs.lua: a rise of more than a step INSIDE one area) never fires on it: gm_construct, attributes ON: 4 areas marked (the engine 19), none of the 8 real flights (24 areas).
-- A flight is a staircase when EVERY step edge of it is a stair riser (minRiser at least opt.riserMin, 6 u) and it climbs opt.minRise (12 u): a hillside is a flight too (sloped areas, risers of
-- 2 to 5 u: 237 "flights" on gm_lakeview, 27 of them 60 u or more high) and is not one. Returns the indices (in the list given to Detect) of the areas to mark, once each.
-- Sand dunes and hills are cut into flat areas too (measured on gm_construct, the owner's screenshot: a 10-area "flight" with risers of 6 to 9 u was a dune), so flat treads with a small
-- riser prove nothing by themselves. With opt.areas (the list given to Detect) and opt.floor(x, y, zHint) -> z | nil (the real floor, e.g. W.floor of the generator) a flight must also have
-- a RISER in the world: between the centres of two linked treads of the flight the floor, read every NS.FLOOR_INC (2) u, jumps by NS.RISER_JUMP (3) u or more between two samples (a 45 degree
-- ramp rises 2 u over 2 u); at least NS.RISER_SHARE (0.6) of the linked pairs must show one. No floor read at all (nil answers) proves nothing: the flight is dropped.
-- With opt.areas a flat area is picked only when it is a step (flatSteps; owner, 2026-12-29).
NS.FLOOR_INC = 2
NS.RISER_JUMP = 3
NS.RISER_SHARE = 0.6

local function hasWorldRisers(areas, f, floor)
	local inFlight = {}

	for _, i in ipairs(f.areas) do inFlight[i] = true end

	local pairsSeen, withRiser = 0, 0

	for _, i in ipairs(f.areas) do
		local A = areas[i]

		for j in pairs(A.to) do
			if inFlight[j] and j > i then
				local B = areas[j]
				local ax, ay = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2
				local bx, by = (B.x0 + B.x1) / 2, (B.y0 + B.y1) / 2
				local zA = (A.zNW + A.zNE + A.zSE + A.zSW) / 4
				local zB = (B.zNW + B.zNE + B.zSE + B.zSW) / 4
				local hint = math.max(zA, zB) + 4
				local n = math.max(1, math.floor(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / NS.FLOOR_INC))
				local prev, jumped = nil, false

				for k = 0, n do
					local t = k / n
					local z = floor(ax + (bx - ax) * t, ay + (by - ay) * t, hint)

					if z and prev and math.abs(z - prev) >= NS.RISER_JUMP then
						jumped = true

						break
					end

					prev = z or prev
				end

				pairsSeen = pairsSeen + 1

				if jumped then withRiser = withRiser + 1 end
			end
		end
	end

	return pairsSeen > 0 and withRiser >= NS.RISER_SHARE * pairsSeen
end

-- The flat areas that are steps: one goes up from it and down from it, within the depth of a tread (a room may have a flight at each end). Flat = it climbs less than one riser over the depth of a tread: the mesh may lay
-- a floor a little aslant (gm_chinatown3, 8 u over 193). The floor at the foot of a flight, the corner between two flights and the landing at the top are flat areas that only touch the stairs
local function flatSteps(areas, riserMin, riserMax, tread)
	local up, down = {}, {}

	for _, p in ipairs(load().Pairs(areas, {})) do
		local dz = abs(p.dz)

		if dz >= riserMin and dz <= riserMax then
			local low, high = p.dz > 0 and p.a or p.b, p.dz > 0 and p.b or p.a

			if depth(areas[low], p.axis) <= tread then up[low] = true end
			if depth(areas[high], p.axis) <= tread then down[high] = true end
		end
	end

	return function(i)
		local A = areas[i]
		local alongX = abs(A.zNE + A.zSE - A.zNW - A.zSW) / 2 / (A.x1 - A.x0)
		local alongY = abs(A.zSW + A.zSE - A.zNW - A.zNE) / 2 / (A.y1 - A.y0)
		local flat = max(alongX, alongY) < riserMin / tread or max(A.zNW, A.zNE, A.zSE, A.zSW) - min(A.zNW, A.zNE, A.zSE, A.zSW) <= 2

		return not flat or (up[i] and down[i]) == true
	end
end

function NS.StairIndices(flights, opt)
	local D = NS.DEFAULTS
	local riserMin = (opt and opt.riserMin) or D.riserMin
	local minRise = (opt and opt.minRise) or D.minRise
	local areas, floor = opt and opt.areas, opt and opt.floor
	local out, seen = {}, {}
	local isStep = areas and flights and flights[1] and flatSteps(areas, riserMin, (opt and opt.riserMax) or D.riserMax, (opt and opt.tread) or D.tread)

	for _, f in ipairs(flights or {}) do
		if (f.minRiser or 0) >= riserMin and (f.rise or 0) >= minRise and (not (areas and floor) or hasWorldRisers(areas, f, floor)) then
			for _, i in ipairs(f.areas) do
				if not seen[i] and (not isStep or isStep(i)) then
					seen[i] = true
					out[#out + 1] = i
				end
			end
		end
	end

	return out
end

function NS.Analyse(areas, opt)
	opt = opt or {}
	local NL = load()
	local flights = NS.Detect(areas, opt)
	local lint = NL.Lint(areas, {walk = opt.walk, whyGen = opt.whyGen, yield = opt.yield, step = opt.step, size = false})
	local member = {}
	local step = opt.step or NS.DEFAULTS.step

	for _, f in ipairs(flights) do
		f.unlinked, f.overlaps, f.cut = {}, 0, 0

		for _, i in ipairs(f.areas) do member[i] = f end

		f.walkUp = route(f, areas, f.bottom, f.top, step)
		f.walkDown = route(f, areas, f.top, f.bottom, step)
		f.gap = 0

		for _, e in ipairs(f.edges) do
			-- a link of the flight that climbs: the riser of a walked edge
			if (areas[e.a].to[e.b] or areas[e.b].to[e.a]) then f.gap = max(f.gap, abs(e.dz)) end
		end
	end

	for _, u in ipairs(lint.unlinked) do
		local f = member[u.a]

		if f and member[u.b] == f then
			-- a way round inside the flight (at most NS.WAY_HOPS links) for each direction that is missing: a cut that leaves one is harmless to a soldier, one that leaves none breaks the flight
			local way = (not u.missAB or route(f, areas, u.a, u.b, step, NS.WAY_HOPS)) and (not u.missBA or route(f, areas, u.b, u.a, step, NS.WAY_HOPS))

			f.unlinked[#f.unlinked + 1] = {ida = u.ida, idb = u.idb, why = u.why, gen = u.gen, dz = u.dz, x = u.x, y = u.y, z = u.z, class = u.class, defect = u.why == nil, way = way}

			if type(u.gen) == "string" and u.gen:sub(1, 4) == "cut:" then f.cut = f.cut + 1 end
		end
	end

	for _, o in ipairs(lint.overlapList) do
		local fa, fb = member[o.a], member[o.b]

		if fa then fa.overlaps = fa.overlaps + 1 end
		if fb and fb ~= fa then fb.overlaps = fb.overlaps + 1 end
	end

	return flights, lint
end

return NS
