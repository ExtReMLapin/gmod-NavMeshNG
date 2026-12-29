-- NM-16 MESH LINT (agent fmesh, 2026-11-27; the owner: "the areas that are generated, close but not linked, often in the stairs" and "on the base one it is one big
-- rectangle for the corridor, and on the generated one it is several small ones"). A PURE measure of a navigation mesh, any mesh: the engine's .nav or the one our generator builds.
-- It takes the areas as plain tables (the job tests/jobs/navmesh_lint_job.lua reads them from navmesh.GetAllNavAreas(); the pure tests build them by hand or from a plan
-- of the generator through NL.FromPlan), so the same code judges the engine's gm_construct, our gm_lakeview and a made-up corridor.
--
-- An area: {id, x0, y0, x1, y1, zNW, zNE, zSE, zSW, attr (NAV_MESH_* bits, 0), to = {[index] = true} (the areas it links TO, one way)}.
--   NL.Size(areas)                 -> {areas, surface (u^2), m2, per1000m2, median, min, max, tiny (a side <= NL.TINY), tinyShare, sides...}
--   NL.Pairs(areas, opt)           -> touching pairs {a, b, axis, seam {x, y}, width (u of shared edge), gap, dz (b - a at the seam), za, zb} and overlaps {a, b, dz, ox, oy}
--   NL.Lint(areas, opt)            -> {size, pairs = n, linked, unlinked = list, byClass = {flat, step, stairs, drop, tiny = {pairs, unlinked, defect}}, overlaps, ...}
--      opt.walk(ax, ay, az, bx, by, bz) -> nil (the body walks from a to b) or a reason ("wall", "entity:<class>"): the job's hull traces, a test's made-up world
--   NL.Classify(p, A, B, opt)      -> "flat" | "step" | "stairs" | "drop" | "tiny"
--   NL.FromPlan(G, R, L, keep)     -> areas (the kept rectangles of a plan of the generator, with NG.Bounds and NG.CornerHeights, links walk + drop + jump), rectOf[index]
--   NL.WhyUnlinked(G, R, L, ra, rb) -> why the generator left two of its rectangles unlinked: "cut:portal" | "cut:lip" | "cut:riser" | "refused" | "apart" | "linked"
--      (with opt.whyGen, a pair a stall rule cut on purpose is explained as "pruned:<rule>", apart from the walls)
-- A pair TOUCHES when their footprints are at most opt.gap (2 u) apart along one axis and share at least opt.minWidth (1 u) of edge along the other; the height change
-- at the middle of the shared edge decides what a soldier can do there: within opt.step (18 u, the engine's StepHeight) he walks both ways, lower by up to opt.maxDz (30 u) he
-- steps / drops down (one way). A pair whose walkable direction(s) have no link is UNLINKED; opt.walk then says whether the body really crosses there (a defect) or a wall,
-- a door, a breakable is between them (explained).

NavMeshNG = NavMeshNG or {}

local NL = {}
NavMeshNG.NavLint = NL

NL.TINY = 30 -- an area with a side this short or shorter is "tiny" (the owner's 10 x 25 pieces; the 26 u grid makes 26 u strips)
NL.STAIRS = 4096 -- NAV_MESH_STAIRS
NL.U2_PER_M2 = 1 / (0.0254 * 0.0254) -- 1550 u^2 in a square metre (1 u = 1 inch)
NL.DEFAULTS = {gap = 2, minWidth = 1, step = 18, maxDz = 30, overlap = 2, overlapDz = 40, bucket = 128, into = 16}

local abs, min, max, floor = math.abs, math.min, math.max, math.floor

-- the engine's height of an area at (x, y): bilinear over its corners, (x, y) clamped to the area (CNavArea::GetZ)
local function zAt(A, x, y)
	local sx, sy = A.x1 - A.x0, A.y1 - A.y0
	local u = sx > 0 and (x - A.x0) / sx or 0
	local v = sy > 0 and (y - A.y0) / sy or 0

	if u < 0 then u = 0 elseif u > 1 then u = 1 end
	if v < 0 then v = 0 elseif v > 1 then v = 1 end

	local north = A.zNW + u * (A.zNE - A.zNW)
	local south = A.zSW + u * (A.zSE - A.zSW)

	return north + v * (south - north)
end

NL.ZAt = zAt

function NL.Size(areas)
	local n = #areas
	local sizes, surface, tiny = {}, 0, 0

	for i = 1, n do
		local A = areas[i]
		local sx, sy = A.x1 - A.x0, A.y1 - A.y0
		local s = sx * sy

		sizes[i] = s
		surface = surface + s

		if sx <= NL.TINY or sy <= NL.TINY then tiny = tiny + 1 end
	end

	table.sort(sizes)

	local m2 = surface / NL.U2_PER_M2

	return {areas = n, surface = surface, m2 = m2, per1000m2 = m2 > 0 and n / (m2 / 1000) or 0, median = sizes[floor((n + 1) / 2)] or 0, min = sizes[1] or 0,
		max = sizes[n] or 0, p10 = sizes[max(1, floor(n * 0.1))] or 0, p90 = sizes[max(1, floor(n * 0.9))] or 0, tiny = tiny, tinyShare = n > 0 and tiny / n or 0}
end

-- every pair of areas whose footprints touch (or overlap) near the same height; a bucket grid keeps it near linear. opt.yield(done, total) every 256 areas.
function NL.Pairs(areas, opt)
	opt = opt or {}
	local gap, minWidth, maxDz = opt.gap or NL.DEFAULTS.gap, opt.minWidth or NL.DEFAULTS.minWidth, opt.maxDz or NL.DEFAULTS.maxDz
	local ovMin, ovDz = opt.overlap or NL.DEFAULTS.overlap, opt.overlapDz or NL.DEFAULTS.overlapDz
	local B = opt.bucket or NL.DEFAULTS.bucket
	local grid = {}
	local yield = opt.yield

	for i = 1, #areas do
		if yield and i % 64 == 0 then yield(i, #areas) end -- NM-18: the bucket grid of a big mesh is a long loop too

		local A = areas[i]

		for bx = floor((A.x0 - gap) / B), floor((A.x1 + gap) / B) do
			for by = floor((A.y0 - gap) / B), floor((A.y1 + gap) / B) do
				local k = bx * 100003 + by
				local list = grid[k]

				if not list then list = {} grid[k] = list end

				list[#list + 1] = i
			end
		end
	end

	local pairs_, overlaps, seen = {}, {}, {}

	for i = 1, #areas do
		if yield and i % 64 == 0 then yield(i, #areas) end

		local A = areas[i]

		for bx = floor((A.x0 - gap) / B), floor((A.x1 + gap) / B) do
			for by = floor((A.y0 - gap) / B), floor((A.y1 + gap) / B) do
				local list = grid[bx * 100003 + by]

				for t = 1, #list do
					local j = list[t]

					if j > i then
						local key = i * 1048576 + j

						if not seen[key] then
							seen[key] = true

							local C = areas[j]
							local ox = min(A.x1, C.x1) - max(A.x0, C.x0)
							local oy = min(A.y1, C.y1) - max(A.y0, C.y0)

							if ox > ovMin and oy > ovMin then
								-- the footprints overlap: a defect when it is the same floor (a deck over a room is far above)
								local cx, cy = (max(A.x0, C.x0) + min(A.x1, C.x1)) / 2, (max(A.y0, C.y0) + min(A.y1, C.y1)) / 2
								local dz = zAt(C, cx, cy) - zAt(A, cx, cy)

								if abs(dz) < ovDz then overlaps[#overlaps + 1] = {a = i, b = j, dz = dz, ox = ox, oy = oy, x = cx, y = cy, z = zAt(A, cx, cy)} end
							else
								local axis, width, g, sx, sy

								if ox <= ovMin and ox >= -gap and oy >= minWidth then
									-- side by side along x: the seam is a line x = const, the shared edge runs along y
									axis, width, g = "x", oy, -ox
									sx = (A.x1 + A.x0 < C.x1 + C.x0) and (A.x1 + C.x0) / 2 or (A.x0 + C.x1) / 2
									sy = (max(A.y0, C.y0) + min(A.y1, C.y1)) / 2
								elseif oy <= ovMin and oy >= -gap and ox >= minWidth then
									axis, width, g = "y", ox, -oy
									sy = (A.y1 + A.y0 < C.y1 + C.y0) and (A.y1 + C.y0) / 2 or (A.y0 + C.y1) / 2
									sx = (max(A.x0, C.x0) + min(A.x1, C.x1)) / 2
								end

								if axis then
									local za, zb = zAt(A, sx, sy), zAt(C, sx, sy)

									if abs(zb - za) <= maxDz then
										pairs_[#pairs_ + 1] = {a = i, b = j, axis = axis, x = sx, y = sy, width = width, gap = g, za = za, zb = zb, dz = zb - za}
									end
								end
							end
						end
					end
				end
			end
		end
	end

	return pairs_, overlaps
end

-- the area's depth across the seam (the side the soldier crosses it along)
local function depth(A, axis)
	return axis == "x" and (A.x1 - A.x0) or (A.y1 - A.y0)
end

local function tread(A, axis)
	return depth(A, axis) <= 40
end

local function tilt(A)
	local sx, sy = max(A.x1 - A.x0, 1), max(A.y1 - A.y0, 1)
	local gx = abs((A.zNE + A.zSE) - (A.zNW + A.zSW)) / 2 / sx
	local gy = abs((A.zSW + A.zSE) - (A.zNW + A.zNE)) / 2 / sy

	return max(gx, gy)
end

NL.Depth, NL.Tilt = depth, tilt -- the staircase reader asks them too (sv_navstairs.lua)

-- the class of a touching pair. drop: the height change is over a step (one way down); stairs: either area is flagged STAIRS, or the step is between treads (both areas
-- at most 40 u deep across the seam) or onto a sloped area (a stair the generator covered with one plane); tiny: an area with a side <= NL.TINY; flat: |dz| <= 2; step.
function NL.Classify(p, A, B, opt)
	local step = (opt and opt.step) or NL.DEFAULTS.step
	local adz = abs(p.dz)

	if adz > step then return "drop" end

	local st = bit.band(A.attr or 0, NL.STAIRS) ~= 0 or bit.band(B.attr or 0, NL.STAIRS) ~= 0

	if st or (adz > 2 and ((tread(A, p.axis) and tread(B, p.axis)) or tilt(A) > 0.25 or tilt(B) > 0.25)) then return "stairs" end

	local function small(X) return (X.x1 - X.x0) <= NL.TINY or (X.y1 - X.y0) <= NL.TINY end

	if small(A) or small(B) then return "tiny" end
	if adz <= 2 then return "flat" end

	return "step"
end

-- a point `into` u inside area X from the seam point, along the crossing axis (half the area's depth at most)
local function inside(X, p, into, sign)
	local d = min(into, depth(X, p.axis) / 2)

	if p.axis == "x" then
		local x = p.x + sign * d

		return x, p.y, zAt(X, x, p.y)
	end

	local y = p.y + sign * d

	return p.x, y, zAt(X, p.x, y)
end

function NL.Lint(areas, opt)
	opt = opt or {}
	local step = opt.step or NL.DEFAULTS.step
	local into = opt.into or NL.DEFAULTS.into
	local P, overlaps = NL.Pairs(areas, opt)
	local res = {size = opt.size ~= false and NL.Size(areas) or {areas = #areas}, -- NM-18: opt.size = false skips the sort of every area's size (a runtime repair does not need it)
		pairs = #P, linked = 0, unlinked = {}, overlaps = #overlaps, overlapList = overlaps, byClass = {}, defects = 0, explained = 0}

	for _, c in ipairs({"flat", "step", "stairs", "drop", "tiny"}) do
		res.byClass[c] = {pairs = 0, unlinked = 0, defect = 0, explained = 0, why = {}}
	end

	for k = 1, #P do
		if opt.yield and k % 32 == 0 then opt.yield(k, #P) end

		local p = P[k]
		local A, B = areas[p.a], areas[p.b]
		local cls = NL.Classify(p, A, B, opt)
		local bc = res.byClass[cls]
		local ab, ba = A.to[p.b] == true, B.to[p.a] == true
		-- the walkable directions: both within a step; else only down (a -> b when b is lower)
		local needAB, needBA = true, true

		if abs(p.dz) > step then
			needAB, needBA = p.dz < 0, p.dz > 0
		end

		bc.pairs = bc.pairs + 1

		local missAB, missBA = needAB and not ab, needBA and not ba

		if not (missAB or missBA) then
			res.linked = res.linked + 1
		else
			bc.unlinked = bc.unlinked + 1

			-- the sign of the crossing: a lies on the low side of the seam when its centre is lower on the axis
			local sa = p.axis == "x" and ((A.x0 + A.x1 < B.x0 + B.x1) and -1 or 1) or ((A.y0 + A.y1 < B.y0 + B.y1) and -1 or 1)
			local why

			if opt.walk then
				local ax, ay, az = inside(A, p, into, sa)
				local bx, by, bz = inside(B, p, into, -sa)

				if missAB then why = opt.walk(ax, ay, az, bx, by, bz) end
				if why == nil and missBA then why = opt.walk(bx, by, bz, ax, ay, az) end
			end

			local u = {a = p.a, b = p.b, ida = A.id, idb = B.id, class = cls, x = p.x, y = p.y, z = (p.za + p.zb) / 2, dz = p.dz, width = p.width, gap = p.gap, axis = p.axis,
				missAB = missAB, missBA = missBA, why = why}

			if opt.whyGen then
				u.gen = opt.whyGen(p.a, p.b)

				-- a link one of the stall rules cut on purpose (ng4 narrow portal, ng5 lip, ng6 riser), with a way round through at most navmeshng_navgen_prune_local
				-- areas: explained as "pruned:<rule>", counted apart from the walls (the report shows both)
				if why == nil and type(u.gen) == "string" and u.gen:sub(1, 4) == "cut:" then
					why = "pruned:" .. u.gen:sub(5)
					u.why = why
				end
			end

			res.unlinked[#res.unlinked + 1] = u

			if why == nil and opt.walk then
				bc.defect = bc.defect + 1
				res.defects = res.defects + 1
			else
				local w = why or "unknown"

				bc.explained = bc.explained + 1
				res.explained = res.explained + 1
				bc.why[w] = (bc.why[w] or 0) + 1
			end
		end
	end

	return res
end

-- The kept rectangles of a plan (NP.PlanMesh) as lint areas: NG.Bounds and NG.CornerHeights (no world snap: the plan's own heights), the links of L (walk, drop, jump).
-- rectOf[index] = the rectangle number, index[rect] = the area index.
function NL.FromPlan(G, R, L, keep)
	local NG = NavMeshNG.Require("NavGen")
	local areas, rectOf, index = {}, {}, {}

	for r = 1, R.count do
		if keep == nil or keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
			local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, r, L)
			local k = #areas + 1

			areas[k] = {id = r, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = zNW, zNE = zNE, zSE = zSE, zSW = zSW, attr = 0, to = {}}
			rectOf[k], index[r] = r, k
		end
	end

	for k = 1, #areas do
		local r = rectOf[k]

		for _, T in ipairs({L.adj, L.drop or false, L.jump or false}) do
			if T and T[r] then
				for b in pairs(T[r]) do
					if index[b] then areas[k].to[index[b]] = true end
				end
			end
		end
	end

	return areas, rectOf, index
end

-- Why the generator left rectangles ra and rb without a walking link: a pruning pass cut it (L.cut, NG.PrunePortals / PruneLips / PruneRisers), the flood refused every move
-- between their cells ("refused": a cell of one is next to a cell of the other, at its floor, but no move bit), or no cell of one is next to a cell of the other ("apart": the
-- footprints meet only because a side was pushed out, NG.EdgeReach, A4 I1 or NG.NudgeShift).
function NL.WhyUnlinked(G, R, L, ra, rb)
	if L.adj[ra] and L.adj[ra][rb] then return "linked" end

	local cut = L.cut and ((L.cut[ra] and L.cut[ra][rb]) or (L.cut[rb] and L.cut[rb][ra]))

	if cut then return "cut:" .. cut end

	local NG = NavMeshNG.Require("NavGen")
	local DX, DY = {1, -1, 0, 0}, {0, 0, 1, -1}
	local id = R.id
	local adjacent = false

	for ix = R.x0[ra], R.x1[ra] do
		for iy = R.y0[ra], R.y1[ra] do
			local c = G.col[NG.Key(ix, iy)]

			while c do
				if id[c] == ra then
					for d = 1, 4 do
						local nc = NG.Find(G, ix + DX[d], iy + DY[d], G.zv[c])

						if nc and id[nc] == rb then
							adjacent = true

							if bit.band(G.dirs[c], bit.lshift(1, d - 1)) ~= 0 then return "linked-cells" end
						end
					end
				end

				c = G.nxt[c]
			end
		end
	end

	return adjacent and "refused" or "apart"
end

return NL
