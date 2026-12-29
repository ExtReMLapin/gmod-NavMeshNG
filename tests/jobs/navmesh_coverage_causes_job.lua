-- NAVMESH COVERAGE CAUSES (agent fcoverage, 2026-11-27, NM-15: "why does seed=spawns miss a sixth of the city?"). A MEASURING job: it asserts nothing about the numbers.
-- Run on a FRESH map load with the ENGINE's mesh loaded (the official nav_generate of a unique zz_navtest_* copy): lua_job path=<this file> args={...}.
-- It never replaces the mesh: our generator is run as a PLAN only (NavMeshNG.NavPrep.PlanMesh over the real world traces, pure: nothing is created), so the engine's areas stay
-- loaded for the comparison. Each engine floor point (the sampler of navmesh_parity_job.lua, on the branch navmeshng-ui: by surface, a 26 u x 36 u hull stands there) that our plan does not cover is
-- given ONE cause, tested in this order:
--   edge     a kept area of ours at the same height within one cell: the area stops on the centre line of its outer cells (13 u from the wall at best, up to 13 + cell u)
--   dropped  a cell of ours is there, but NG.Keep dropped its region (< 16 cells, no trusted seed, no link from a kept region)
--   plane    a kept cell is there but no area holds the point within 24 u of its plane
--   nofit    no grid centre around the point holds the body (26 u wide, 72 u high from 18 u: W.fits): sub-causes ceiling (headroom < 72), steep / no floor, entity (the hull meets
--            a non-world entity: its class), narrow (a passage the 26 u grid misses: a grid centre is never in the window where the body fits)
--   island   the body fits next to the point but the region it floods (our own flood, from there) never meets our mesh: no seed in it, and the walk from our mesh stops at a
--            barrier. The barrier is looked for along the ENGINE's mesh: the shortest chain of engine links from the point's engine area to an engine area our plan covers;
--            the last link (uncovered -> covered) is tested with our rules from our side: step (rise over 18 u / G.rise), drop (fall over 18 u), nofloor, nofit (narrow / entity),
--            sweep (the body cannot move: a lip, a thin rail, an entity), oneway (the engine itself links it one way only), noroute (the engine has no chain to our mesh)
--   tiny     the flooded region is smaller than 16 cells (NG.Keep would drop it even with a seed)
-- args: points (default 1500), seed (4242), cell (26), links (1/0, default the convar), spacing (lattice, default the generator's), cap (cells of a local flood, 6000),
--       edge (1/0: NG.EdgeReach, default navmeshng_navgen_edge_reach), bsp (1/0: the BSP floor seeds, default navmeshng_navgen_bsp_seeds), entities (0/1/2: NG.TraceWorld opt.entities,
--       default navmeshng_navgen_entities), nudge (1/0: NG.Sample opt.nudge, default navmeshng_navgen_nudge), pairs (engine point pairs for the path phase, default 200), climb (64),
--       opts (table merged into the plan's opt: the knobs a fix adds), out (file name tag)
-- Output: data/navmeshng_navcov/<map>_<tag>_<stamp>.json (points, causes, islands, our kept rectangles and the engine areas, for tools/coverage_map.py) and the summary.

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua")

if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end

local args = job.args or {}
local NG, NP, U = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.JobUtil
local NPOINTS = tonumber(args.points) or 1500
local CELL = tonumber(args.cell) or NP.COARSE_CELL
local CAP = tonumber(args.cap) or 6000
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local floor, abs, sqrt = math.floor, math.abs, math.sqrt
local out = {map = game.GetMap(), stamp = os.date("%Y%m%d-%H%M%S"), args = args}

local MASK = MASK_NPCSOLID_BRUSHONLY

local function standable(pos)
	local t = util.TraceHull({start = pos + Vector(0, 0, 24), endpos = pos - Vector(0, 0, 40), mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 2), mask = MASK})

	if not t.Hit or t.StartSolid or t.HitNormal.z < 0.7 then return nil end

	local fl = t.HitPos
	local up = util.TraceHull({start = fl + Vector(0, 0, 2), endpos = fl + Vector(0, 0, 3), mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 36), mask = MASK})

	if up.StartSolid or up.Hit then return nil end

	return fl
end

local function inEngine(pos)
	local a = navmesh.GetNavArea(pos + Vector(0, 0, 20), 60)

	if not IsValid(a) then return nil end
	if abs(a:GetZ(pos) - pos.z) > 24 then return nil end

	return a
end

-- what the generator's hull meets at (x, y, z): nil (free), "world", or the class of the entity
local function hullHit(x, y, z)
	local t = util.TraceHull({start = Vector(x, y, z), endpos = Vector(x, y, z), mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72), mask = MASK})

	if not (t.Hit or t.StartSolid) then return nil end
	if IsValid(t.Entity) and not t.Entity:IsWorld() then return t.Entity:GetClass() end

	return "world"
end

local function sweepHit(ax, ay, az, bx, by, bz)
	local t = util.TraceHull({start = Vector(ax, ay, az + 1), endpos = Vector(bx, by, bz + 1), mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72), mask = MASK})

	if not (t.Hit or t.StartSolid) then return nil end
	if IsValid(t.Entity) and not t.Entity:IsWorld() then return t.Entity:GetClass() end

	return "world"
end

local result
local ok, err = pcall(function()
	math.randomseed(tonumber(args.seed) or 4242)

	if navmesh.GetNavAreaCount() == 0 then error("no navmesh loaded: this job compares the engine's mesh with our plan", 0) end

	-- 1. the engine's floor points
	local areas = navmesh.GetAllNavAreas()
	local cum, total = {}, 0

	for i, a in ipairs(areas) do
		total = total + a:GetSizeX() * a:GetSizeY()
		cum[i] = total
	end

	local pts, tries = {}, 0

	while #pts < NPOINTS and tries < NPOINTS * 4 do
		tries = tries + 1
		local r = math.random() * total
		local lo, hi = 1, #cum

		while lo < hi do
			local mid = floor((lo + hi) / 2)

			if cum[mid] < r then lo = mid + 1 else hi = mid end
		end

		-- a point of the area drawn with math.random (seeded: the same points run after run; GetRandomPoint uses the engine's own generator)
		local ar = areas[lo]
		local c0, c2 = ar:GetCorner(0), ar:GetCorner(2)
		local q = Vector(c0.x + math.random() * (c2.x - c0.x), c0.y + math.random() * (c2.y - c0.y), 0)
		q.z = ar:GetZ(q)
		local p = standable(q)
		local ea = p and inEngine(p)

		if ea then pts[#pts + 1] = {pos = p, area = ea} end
		if tries % 50 == 0 then job:step() end
	end

	out.engineAreas = #areas
	-- the pairs of the path phase are drawn now, before the plan (the plan does not use math.random today, but the pairs must not depend on it)
	local pairDraw = {}

	for k = 1, tonumber(args.pairs) or 200 do
		local i, j = math.random(#pts), math.random(#pts)

		if i == j then j = j % #pts + 1 end

		pairDraw[k] = {i, j}
	end
	job:progress(1, 4, string.format("engine: %d areas, %d points", #areas, #pts))

	-- 2. our plan (pure: nothing created)
	local ent = args.entities

	if ent == nil then ent = NavMeshNG.Cvar("navmeshng_navgen_entities") end

	local W = NG.TraceWorld({entities = tonumber(ent)})
	local bsp = args.bsp

	if bsp ~= nil then bsp = tonumber(bsp) == 1 end

	local spec = NP.CollectSpec({spacing = tonumber(args.spacing), bspSeeds = bsp})
	local links = args.links

	if links == nil then links = NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 else links = tonumber(links) == 1 end

	local edge = args.edge

	if edge == nil then edge = NavMeshNG.Cvar("navmeshng_navgen_edge_reach") == 1 else edge = tonumber(edge) == 1 end

	local nudge = args.nudge

	if nudge == nil then nudge = NavMeshNG.Cvar("navmeshng_navgen_nudge") == 1 else nudge = tonumber(nudge) == 1 end

	local popt = {cell = CELL, links = links, edgeReach = edge, nudge = nudge, tick = function() job:step() end}

	for k, v in pairs(args.opts or {}) do popt[k] = v end

	local note = CompileString(file.Read("tests/lib/navnote.lua", "MOD"), "tests/lib/navnote.lua")()
	local diag = note.Watch(popt)
	local t0 = SysTime()
	local plan, why = NP.PlanMesh(W, spec, popt)

	if not plan then error("our plan failed: " .. tostring(why), 0) end

	local G, R, L, keep = plan.G, plan.R, plan.L, plan.keep
	out.plan = {seconds = SysTime() - t0, cells = G.count, rects = R.count, kept = plan.stats.kept, seeds = plan.stats.seeds, seedsUsed = G.seedsUsed, seedsCovered = G.seedsCovered,
		seedsRejected = G.seedsRejected, spawns = #spec.spawns, nodes = #spec.nodes, bounds = spec.bounds, rise = G.rise, edges = plan.stats.edges, edgeReach = edge, bsp = spec.floorSource ~= nil,
		memMB = math.floor(collectgarbage("count") / 1024), entities = tonumber(ent), nudge = nudge, shifted = plan.stats.shifted, nudged = plan.stats.nudged}
	job:progress(2, 4, string.format("ours (plan): %d cells, %d rects, %d kept", G.count, R.count, plan.stats.kept))

	-- index of our kept rectangles by 256 u buckets
	local B = 256
	local idx, recs = {}, {}

	local function bkey(bx, by) return (bx + 32768) * 65536 + (by + 32768) end

	for r = 1, R.count do
		if keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
			local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, r, L)
			local rec = {x0, y0, x1, y1, zNW, zNE, zSE, zSW, r}
			recs[#recs + 1] = rec

			for bx = floor(x0 / B), floor(x1 / B) do
				for by = floor(y0 / B), floor(y1 / B) do
					local k = bkey(bx, by)
					idx[k] = idx[k] or {}
					table.insert(idx[k], rec)
				end
			end
		end

		if r % 256 == 0 then job:step() end
	end

	-- the kept area of ours over (x, y) within 24 u of z, else nil, and the horizontal distance to the nearest kept area at that height (up to `near`)
	local function ours(x, y, z, near)
		near = near or 0
		local best = math.huge

		for bx = floor((x - near) / B), floor((x + near) / B) do
			for by = floor((y - near) / B), floor((y + near) / B) do
				for _, rc in ipairs(idx[bkey(bx, by)] or {}) do
					local cx, cy = math.Clamp(x, rc[1], rc[3]), math.Clamp(y, rc[2], rc[4])
					local zz = NG.SurfaceZ(rc[1], rc[2], rc[3], rc[4], rc[5], rc[6], rc[7], rc[8], cx, cy)

					if abs(zz - z) <= 24 then
						local d = sqrt((cx - x) ^ 2 + (cy - y) ^ 2)

						if d <= 0.01 then return rc, 0 end
						if d < best then best = d end
					end
				end
			end
		end

		return nil, best
	end

	local function gridCell(x, y, z)
		local ix, iy = floor(x / CELL + 0.5), floor(y / CELL + 0.5)
		local bestC, bestD

		for dx = -1, 1 do
			for dy = -1, 1 do
				local c = NG.Find(G, ix + dx, iy + dy, z)

				if c then
					local d = dx * dx + dy * dy

					if not bestD or d < bestD then bestC, bestD = c, d end
				end
			end
		end

		return bestC
	end

	-- the seeds (diag): nearest seed at a similar height, nearest rejected seed
	note.Seeds(diag, plan)

	local function nearest(list, x, y, z, dzMax)
		local best, bi = math.huge, nil

		for i = 1, #list, 4 do
			if abs(list[i + 2] - z) <= dzMax then
				local d = (list[i] - x) ^ 2 + (list[i + 1] - y) ^ 2

				if d < best then best, bi = d, i end
			end
		end

		return bi and sqrt(best) or nil, bi and list[bi + 3] or nil
	end

	-- the engine's chain from area `a` to the nearest engine area our plan covers (breadth first over both directions; at most 400 areas)
	local coveredArea = {}

	local function areaCovered(a)
		local id = a:GetID()
		local v = coveredArea[id]

		if v == nil then
			local c = a:GetCenter()
			v = ours(c.x, c.y, c.z) ~= nil
			coveredArea[id] = v
		end

		return v
	end

	local function engineRoute(a0)
		local seen, parent, queue, h = {[a0:GetID()] = true}, {}, {a0}, 1

		while h <= #queue and h <= 400 do
			local a = queue[h]
			h = h + 1
			local nb = {}

			for _, b in ipairs(a:GetAdjacentAreas()) do nb[#nb + 1] = b end
			for _, b in ipairs(a:GetIncomingConnections() or {}) do nb[#nb + 1] = b end

			for _, b in ipairs(nb) do
				local id = b:GetID()

				if not seen[id] then
					seen[id] = true
					parent[id] = a

					if areaCovered(b) then
						local depth, x = 0, a

						while parent[x:GetID()] do depth = depth + 1 x = parent[x:GetID()] end

						return a, b, depth
					end

					queue[#queue + 1] = b
				end
			end
		end

		return nil
	end

	-- the shared edge of two engine areas: the overlap of their extents along the side they touch, and its middle
	local function portal(a, b)
		local a0, a1, b0, b1 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
		local ox = math.min(a1.x, b1.x) - math.max(a0.x, b0.x)
		local oy = math.min(a1.y, b1.y) - math.max(a0.y, b0.y)
		local mx, my, width

		if ox >= oy then
			width = ox
			mx = (math.max(a0.x, b0.x) + math.min(a1.x, b1.x)) / 2
			my = (abs(a1.y - b0.y) < abs(b1.y - a0.y)) and (a1.y + b0.y) / 2 or (b1.y + a0.y) / 2
		else
			width = oy
			my = (math.max(a0.y, b0.y) + math.min(a1.y, b1.y)) / 2
			mx = (abs(a1.x - b0.x) < abs(b1.x - a0.x)) and (a1.x + b0.x) / 2 or (b1.x + a0.x) / 2
		end

		return width, mx, my
	end

	-- our rules on the crossing: from the kept cell of ours nearest to the portal (on b's side) one cell toward a's side
	local function crossTest(a, b)
		local width, mx, my = portal(a, b)
		local ac, bc = a:GetCenter(), b:GetCenter()
		local zb = b:GetZ(Vector(mx, my, bc.z))
		local za = a:GetZ(Vector(mx, my, ac.z))
		local res = {width = math.floor(width), engineDz = math.floor(za - zb), oneway = not a:IsConnected(b) or not b:IsConnected(a), at = {math.floor(mx), math.floor(my), math.floor(zb)}}
		-- direction from b to a
		local dx, dy = ac.x - bc.x, ac.y - bc.y
		local sx, sy = 0, 0

		if abs(dx) >= abs(dy) then sx = dx > 0 and 1 or -1 else sy = dy > 0 and 1 or -1 end

		res.engineRise = res.engineDz
		-- the cell of ours nearest the portal, on b's side
		local c = gridCell(mx - sx * CELL / 2, my - sy * CELL / 2, zb)

		if not c then
			res.test = "nocell" -- our mesh does not reach the engine's portal: the covered engine area is only partly ours

			return res
		end

		local x, y, z = NG.CellXY(G, c)
		z = G.zv[c]
		local wx, wy = x + sx * CELL, y + sy * CELL
		local fz = W.floor(wx, wy, z)
		local up = W.floor(wx, wy, z + 54)
		res.from = {x, y, math.floor(z)}

		if fz == nil and up == nil then
			res.test = "nofloor"
		else
			local f = fz

			-- prefer the floor the engine is on
			if up and (f == nil or abs(up - za) < abs(f - za)) then f = up end

			res.dz = math.floor(f - z)

			if f - z > NG.DEFAULTS.step then
				res.test = (f - z <= G.rise) and "step_stair" or "step"
			elseif z - f > NG.DEFAULTS.step then
				res.test = "drop"
			else
				local hit = hullHit(wx, wy, f)

				if hit then
					res.test = hit == "world" and "nofit" or "entity"
					res.what = hit
				else
					local sh = sweepHit(x, y, z, wx, wy, f)

					if sh then
						res.test = sh == "world" and "sweep" or "entity"
						res.what = sh
					else
						res.test = "passes" -- our one move passes here: the barrier is elsewhere (an earlier cell, or the flood's order)
					end
				end
			end
		end

		return res
	end

	-- 3. every engine point
	local cause, sub = {}, {}
	local islands = {} -- {cells, seedDist, cross, points, example}
	local islandOf = {} -- column key -> list {z, island index}
	local missed, covered = {}, 0

	local function islandAt(x, y, z)
		local list = islandOf[NG.Key(floor(x / CELL + 0.5), floor(y / CELL + 0.5))]

		if list then
			for _, e in ipairs(list) do
				if abs(e[1] - z) < 36 then return e[2] end
			end
		end

		return nil
	end

	local function note(c, s)
		cause[c] = (cause[c] or 0) + 1

		if s then
			sub[c .. ":" .. s] = (sub[c .. ":" .. s] or 0) + 1
		end
	end

	for k, p in ipairs(pts) do
		local x, y, z = p.pos.x, p.pos.y, p.pos.z
		local rc, d = ours(x, y, z, CELL)

		if rc then
			covered = covered + 1
		else
			local m = {pos = {math.floor(x), math.floor(y), math.floor(z)}, engineArea = p.area:GetID()}
			missed[#missed + 1] = m
			m.seedDist = nearest(diag.seeds, x, y, z, 72)
			m.rejectDist, m.rejectWhy = nearest(diag.rejected, x, y, z, 72)

			if m.seedDist then m.seedDist = math.floor(m.seedDist) end
			if m.rejectDist then m.rejectDist = math.floor(m.rejectDist) end

			local c = gridCell(x, y, z)

			if d <= CELL then
				m.cause, m.dist = "edge", math.floor(d)
				note("edge")
			elseif c and not keep[R.id[c]] then
				m.cause = "dropped"
				note("dropped")
			elseif c then
				m.cause = "plane"
				note("plane")
			else
				local isl = islandAt(x, y, z)

				if isl then
					m.cause, m.island = islands[isl].kind, isl
					islands[isl].points = islands[isl].points + 1
					note(m.cause, islands[isl].sub)
				else
					-- a grid centre around the point that holds the body
					local ix, iy = floor(x / CELL + 0.5), floor(y / CELL + 0.5)
					local seed

					for dx = -1, 1 do
						for dy = -1, 1 do
							local cx, cy = (ix + dx) * CELL, (iy + dy) * CELL
							local fz = W.floor(cx, cy, z)

							if fz and abs(fz - z) <= 24 and W.fits(cx, cy, fz) then
								if not seed or (dx * dx + dy * dy) < seed[4] then seed = {cx, cy, fz, dx * dx + dy * dy} end
							end
						end
					end

					if not seed then
						m.cause = "nofit"
						local hr = W.headroom(x, y, z + 1, 72)
						local hit = hullHit(x, y, z)
						local fl = W.floor(x, y, z)

						if hr < 71 then
							m.sub = "ceiling"
							m.headroom = math.floor(hr)
						elseif fl == nil then
							m.sub = "steep"
						elseif hit and hit ~= "world" then
							m.sub = "entity"
							m.what = hit
						elseif hit then
							m.sub = "wall" -- the generator's hull (from 18 u to 72 u) meets the world at the point itself: a low ceiling over 36 u, a ledge, a window sill
						else
							m.sub = "narrow" -- the body fits at the point, at no grid centre around it
						end

						note("nofit", m.sub .. (m.what and ("=" .. m.what) or ""))
					else
						-- the region our own flood reaches from there (capped)
						local G2 = NG.Sample(W, {{seed[1], seed[2], seed[3]}}, {cell = CELL, cellCap = CAP, rise = G.rise, tick = function() job:step() end})
						local isl = {cells = G2 and G2.count or CAP, capped = G2 == nil, points = 1, example = m.pos, seedDist = m.seedDist}
						islands[#islands + 1] = isl
						m.island = #islands

						if G2 then
							for cc = 1, G2.count do
								local kk = NG.Key(G2.ix[cc], G2.iy[cc])
								islandOf[kk] = islandOf[kk] or {}
								table.insert(islandOf[kk], {G2.zv[cc], #islands})
							end
						else
							local kk = NG.Key(floor(seed[1] / CELL + 0.5), floor(seed[2] / CELL + 0.5))
							islandOf[kk] = islandOf[kk] or {}
							table.insert(islandOf[kk], {seed[3], #islands})
						end

						if G2 and G2.count < 16 then
							isl.kind, isl.sub = "tiny", nil
						else
							isl.kind = "island"
							local a, b, depth = engineRoute(p.area)

							if not a then
								isl.sub = "noroute"
							else
								isl.cross = crossTest(a, b)
								isl.cross.depth = depth
								isl.sub = isl.cross.oneway and ("oneway_" .. isl.cross.test) or isl.cross.test
							end
						end

						m.cause = isl.kind
						note(isl.kind, isl.sub)
					end
				end
			end
		end

		if k % 20 == 0 then
			job:progress(k, #pts, string.format("%d covered, %d missed", covered, #missed))
		end

		job:step()
	end

	-- the islands, biggest first (by points, then cells)
	local order = {}

	for i, isl in ipairs(islands) do isl.id = i order[#order + 1] = isl end

	table.sort(order, function(a, b) if a.points ~= b.points then return a.points > b.points end return a.cells > b.cells end)

	out.points = #pts
	out.covered = covered
	out.pct = math.floor(covered / math.max(1, #pts) * 1000 + 0.5) / 10
	out.missed = #missed
	out.cause = cause
	out.sub = sub
	out.islands = order
	out.missedList = missed
	-- the drawing: our kept rectangles and the engine's areas (x0, y0, x1, y1, z)
	local ourR, engR = {}, {}

	for _, rc in ipairs(recs) do ourR[#ourR + 1] = {math.floor(rc[1]), math.floor(rc[2]), math.floor(rc[3]), math.floor(rc[4]), math.floor((rc[5] + rc[7]) / 2)} end

	for _, a in ipairs(areas) do
		local c0, c2 = a:GetCorner(0), a:GetCorner(2)
		engR[#engR + 1] = {math.floor(c0.x), math.floor(c0.y), math.floor(c2.x), math.floor(c2.y), math.floor(a:GetCenter().z)}
	end

	-- 4. PATHS: pairs of engine floor points the engine can walk between (directed, over its links and ladders); for each one our plan cannot, the barrier: along the engine's
	-- own path, the first engine area our walk from the start does not reach. Kinds: endpoint (a point of the pair is not covered by our areas), uncovered (the engine's path
	-- crosses floor we have no area on), then for an area we have but cannot reach, the crossing test of crossTest (step, drop, nofit, entity, sweep, passes = our walk
	-- links exist on the cells but not between our rectangles: a link test, not the floor)
	local NPAIRS = tonumber(args.pairs) or 200

	local function rectAt(pos)
		local rc = ours(pos.x, pos.y, pos.z)

		return rc and rc[9]
	end

	local function ourReach(r1)
		local seen, queue, h = {[r1] = true}, {r1}, 1

		while h <= #queue do
			local a = queue[h]
			h = h + 1

			for _, T in ipairs({L.adj, L.drop or false, L.jump or false}) do
				if T and T[a] then
					for b in pairs(T[a]) do
						if keep[b] and not seen[b] then
							seen[b] = true
							queue[#queue + 1] = b
						end
					end
				end
			end
		end

		return seen
	end

	local CLIMB = tonumber(args.climb) or 64

	local function engineReach(a1, strict)
		local parent, queue, h = {[a1:GetID()] = false}, {a1}, 1

		while h <= #queue do
			local a = queue[h]
			h = h + 1
			local nexts = a:GetAdjacentAreas()

			for _, l in ipairs(a:GetLadders() or {}) do
				for _, e in ipairs({l:GetTopForwardArea(), l:GetTopLeftArea(), l:GetTopRightArea(), l:GetTopBehindArea(), l:GetBottomArea()}) do
					if IsValid(e) then nexts[#nexts + 1] = e end
				end
			end

			local ac = a:GetCenter()
			local nl = #nexts - #(a:GetAdjacentAreas())

			for n, b in ipairs(nexts) do
				-- args.climb (default 64 u): an engine link that climbs more than this from edge to edge is not walkable (no ladder): the engine's mesh has such links
				-- (measured on rp_downtown: flat areas 128 to 200 u apart linked both ways); the job counts the engine's pairs with and without them
				local ok = true

				if strict and n <= #nexts - nl then
					local rise = b:GetClosestPointOnArea(ac).z - a:GetClosestPointOnArea(b:GetCenter()).z

					if rise > CLIMB then ok = false end
				end

				if ok and parent[b:GetID()] == nil then
					parent[b:GetID()] = a
					queue[#queue + 1] = b
				end
			end

			if h % 200 == 0 then job:step() end
		end

		return parent
	end

	local pc, pairsOut = {engine = 0, ours = 0, both = 0, engineRaw = 0, engineClimbOnly = 0}, {}
	local barrier = {}
	local bySrc = {}

	for k = 1, NPAIRS do
		local i, j = pairDraw[k][1], pairDraw[k][2]

		bySrc[i] = bySrc[i] or {}
		table.insert(bySrc[i], j)
	end

	for i, list in pairs(bySrc) do
		local a1 = pts[i].area
		local raw = engineReach(a1, false)
		local par = engineReach(a1, true)
		local r1 = rectAt(pts[i].pos)
		local S = r1 and ourReach(r1)

		for _, j in ipairs(list) do
			local a2 = pts[j].area
			local eOk = par[a2:GetID()] ~= nil

			if raw[a2:GetID()] ~= nil then pc.engineRaw = pc.engineRaw + 1 end
			if raw[a2:GetID()] ~= nil and not eOk then pc.engineClimbOnly = pc.engineClimbOnly + 1 end
			local r2 = rectAt(pts[j].pos)
			local oOk = S ~= nil and r2 ~= nil and S[r2] == true

			if eOk then pc.engine = pc.engine + 1 end
			if oOk then pc.ours = pc.ours + 1 end
			if eOk and oOk then pc.both = pc.both + 1 end

			if eOk and not oOk then
				local b = {from = {floor(pts[i].pos.x), floor(pts[i].pos.y), floor(pts[i].pos.z)}, to = {floor(pts[j].pos.x), floor(pts[j].pos.y), floor(pts[j].pos.z)}}

				if not r1 or not r2 then
					b.kind = "endpoint"
				else
					-- the engine's path a1 -> a2, then the first area on it our walk from r1 does not reach
					local chain, x = {}, a2

					while x do
						table.insert(chain, 1, x)
						x = par[x:GetID()] or nil
					end

					b.kind = "unknown"

					for c = 2, #chain do
						local ar = rectAt(chain[c]:GetCenter())

						if not ar then
							b.kind = "uncovered"
							b.at = {floor(chain[c]:GetCenter().x), floor(chain[c]:GetCenter().y), floor(chain[c]:GetCenter().z)}
							local ct = crossTest(chain[c], chain[c - 1])
							b.test, b.what, b.dz, b.width = ct.test, ct.what, ct.dz, ct.width

							break
						elseif not S[ar] then
							local ct = crossTest(chain[c], chain[c - 1])
							b.kind = "unlinked"
							b.test, b.what, b.dz, b.width, b.engineDz, b.oneway, b.at = ct.test, ct.what, ct.dz, ct.width, ct.engineDz, ct.oneway, ct.at

							break
						end
					end
				end

				local key = b.kind .. (b.test and (":" .. b.test) or "")
				barrier[key] = (barrier[key] or 0) + 1
				pairsOut[#pairsOut + 1] = b
			end

			job:step()
		end
	end

	out.reach = {pairs = NPAIRS, engine = pc.engine, ours = pc.ours, both = pc.both, pct = math.floor(pc.both / math.max(1, pc.engine) * 1000 + 0.5) / 10, barrier = barrier,
		engineRaw = pc.engineRaw, engineClimbOnly = pc.engineClimbOnly, climb = CLIMB}
	out.reachLost = pairsOut
	out.ourRects, out.engineRects = ourR, engR
	out.seedsDiag = diag.seeds
	out.rejectedDiag = diag.rejected
	file.CreateDir("navmeshng_navcov")
	local path = "navmeshng_navcov/" .. string.gsub(out.map, "[^%w_%-]", "_") .. "_" .. (args.out or "run") .. "_" .. out.stamp .. ".json"
	file.Write(path, util.TableToJSON(out))
	out.file = "data/" .. path
	result = out
end)

watch.Stop()

if not ok then error(tostring(err), 0) end

local top = {}

for i = 1, math.min(15, #result.islands) do
	local isl = result.islands[i]
	top[i] = {points = isl.points, cells = isl.cells, capped = isl.capped, kind = isl.kind, sub = isl.sub, at = isl.example, cross = isl.cross, seedDist = isl.seedDist}
end

return {file = result.file, plan = result.plan, points = result.points, covered = result.covered, pct = result.pct, missed = result.missed, cause = result.cause, sub = result.sub, top = top, errors = errors,
	reach = result.reach}
