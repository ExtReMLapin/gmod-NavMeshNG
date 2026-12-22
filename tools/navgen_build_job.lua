-- NAVGEN BUILD: builds a navigation mesh with the Lua generator (lua/navmeshng/navgen/sv_navgen.lua) over the real world and puts it
-- in memory, in place of the loaded mesh when args.replace is true (nothing is saved to disk). Seeds: the centres of the areas of the mesh that is loaded
-- now (the engine's own), so both meshes cover the same region; args.seeds = {{x, y, z}, ...} overrides. Run with gmod-mcp lua_job (realm server):
--   lua_job path=<worktree>\tools\navmesh\navgen_build_job.lua slice_ms=40 args={replace=true, cell=13, body=26}
-- args.compare=N runs N pairs of the sampling with and without the flat-move sweeps (A4 fix 1) and returns traces per kind, seconds and DirsHash of each;
-- args.drops=true adds the one-way drop links (A4 I3 /) and reports their number, seconds and traces.
-- args.flatSweep=true builds with every move swept (the behaviour before that fix).
-- Then run tools/analyse.lua with another tag and compare with tools/delta.py. Returns the counts and the time of each phase.
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end

local A = (job and job.args) or {}
local opt = {cell = A.cell, body = A.body, step = A.step, planeTol = A.planeTol, planeTolAbove = A.planeTolAbove, maxCells = A.maxCells, flatSweep = A.flatSweep, decomp = A.decomp, tick = function() job:step() end} -- ng6: args.decomp, args.lift, args.riserMax
local out = {map = game.GetMap(), areasBefore = navmesh.GetNavAreaCount()}

local W = NG.TraceWorld({body = A.body, step = A.step, entities = A.entities})
local seeds = A.seeds

-- args.seedMode = "world" (NG1): seeds WITHOUT the engine mesh, so the generator runs on a map that has no .nav (and no .ain): every spawn
-- (info_player_*, gmod_player_start), every ground node of maps/graphs/<map>.ain when the file is readable, then a lattice of floor probes over the map bounds
-- (args.spacing, 400 u by default; args.noAin = true ignores the .ain file; args.maxFloors floors per probe, 4). The default (the centres of the loaded engine areas) is kept for the comparisons.
if not seeds and A.seedMode == "world" then
	local spawns, nodes = {}, {}
	for _, e in ipairs(ents.GetAll()) do
		local c = e:GetClass()
		if c:sub(1, 12) == "info_player_" or c == "gmod_player_start" then
			local p = e:GetPos()
			spawns[#spawns + 1] = {p.x, p.y, p.z}
		end
	end
	local f = file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")
	if f and NavMeshNG.NavFallback and not A.noAin then
		local graph = NavMeshNG.NavFallback.ParseAin(f)
		f:Close()
		for _, n in ipairs(graph and graph.nodes or {}) do
			if n.type == 2 then nodes[#nodes + 1] = {n.pos.x, n.pos.y, n.pos.z} end
		end
	end
	-- ng6 (defect found by fg1): GetModelBounds is the box of every model of the world (gm_flatgrass: top z = 15937, the 16384 u probe lines never reach the
	-- floor at -12288: 0 lattice seeds); NavMeshNG.EngineSeeds.WorldBounds() reads m_WorldMins / m_WorldMaxs (the brushes), as the engine-seed planner does
	if not NavMeshNG.EngineSeeds then NavMeshNG.Include("navmeshng/navgen/sv_engineseeds.lua") end
	local b
	if NavMeshNG.EngineSeeds and NavMeshNG.EngineSeeds.WorldBounds then
		b = NavMeshNG.EngineSeeds.WorldBounds()
	else
		local mn, mx = game.GetWorld():GetModelBounds()
		b = {x0 = mn.x, y0 = mn.y, x1 = mx.x, y1 = mx.y, top = mx.z}
	end
	if A.bounds then b = A.bounds end
	local ts = SysTime()
	local st
	seeds, st = NG.BuildSeeds(W, {spawns = spawns, nodes = nodes, bounds = b, spacing = A.spacing, maxFloors = A.maxFloors}, opt)
	-- args.noSkybox = true: the lattice seeds inside the 3D skybox room (NavMeshNG.EngineSeeds.SkyboxBox) are dropped (spawns and nodes are kept)
	local sky = A.noSkybox and NavMeshNG.EngineSeeds and NavMeshNG.EngineSeeds.SkyboxBox and NavMeshNG.EngineSeeds.SkyboxBox()
	if sky then
		local kept = {}
		for _, sd in ipairs(seeds) do
			local inside = sd[1] >= sky[1] and sd[1] <= sky[4] and sd[2] >= sky[2] and sd[2] <= sky[5] and sd[3] >= sky[3] and sd[3] <= sky[6]
			if sd[4] or not inside then kept[#kept + 1] = sd end
		end
		out.skyboxSeedsDropped = #seeds - #kept
		seeds = kept
	end
	out.seedStats, out.seedBounds, out.seedSeconds, out.seedTraces = st, {math.floor(b.x0), math.floor(b.y0), math.floor(b.x1), math.floor(b.y1), math.floor(b.top)}, math.Round(SysTime() - ts, 2), W.traces
	out.hasNavFile, out.hasAinFile = file.Exists("maps/" .. game.GetMap() .. ".nav", "GAME"), f ~= nil
end

if not seeds then
	seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
end
out.seeds = #seeds

-- args.compare = N: before the real build, N pairs of (every move swept = the behaviour before A4 fix 1, flat moves not swept) on the same seeds, with the
-- traces per kind, the sampling seconds (wall time across the job's frames) and DirsHash of each mesh: the two must have the SAME hash (same cells, same move bits).
if A.compare then
	out.compare = {}
	for n = 1, A.compare do
		for _, flat in ipairs({true, false}) do
			local Wc = NG.TraceWorld({body = A.body, step = A.step, entities = A.entities})
			local o = {tick = opt.tick, cell = opt.cell, step = opt.step, flatSweep = flat}
			local tc = SysTime()
			local Gc = NG.Sample(Wc, seeds, o)
			out.compare[#out.compare + 1] = {flatSweep = flat, seconds = math.Round(SysTime() - tc, 2), traces = Wc.traces, floor = Wc.floorTraces, fits = Wc.fitsTraces,
				sweep = Wc.sweepTraces, cells = Gc.count, hash = NG.DirsHash(Gc)}
			Gc, Wc = nil, nil
			collectgarbage()
			job:step()
		end
	end
end

W.traces, W.floorTraces, W.fitsTraces, W.sweepTraces = 0, 0, 0, 0
local t0 = SysTime()
local G = NG.Sample(W, seeds, opt)
out.sampleSeconds, out.cells, out.traces = math.Round(SysTime() - t0, 2), G.count, W.traces
out.tracesByKind = {floor = W.floorTraces, fits = W.fitsTraces, sweep = W.sweepTraces}
out.dirsHash = NG.DirsHash(G)
out.seedsUsed, out.seedsCovered, out.seedsRejected = G.seedsUsed, G.seedsCovered, G.seedsRejected
out.lua_kb_after_sample = math.Round(collectgarbage("count"))

local t1 = SysTime()
local R = NG.Rectangles(G, opt)
out.rectSeconds, out.rects = math.Round(SysTime() - t1, 3), R.count
-- ng5 item 2: args.merge = true joins coplanar neighbours of the same width (NG.Merge), the rectangle count before and after is reported
if A.merge then
	local tm = SysTime()
	local merged
	R, merged = NG.Merge(G, R, {maxCells = A.maxCells, planeTol = A.mergeTol, planeTolAbove = A.mergeTol})
	out.rectsBeforeMerge, out.merged, out.mergeSeconds, out.rects = out.rects, merged, math.Round(SysTime() - tm, 3), R.count
end
job:step()

local t2 = SysTime()
local L = NG.Links(G, R, {lipVar = A.lipVar, riserMax = A.riserMax}) -- ng5 item 1: args.lipVar (u, 8 suggested) cuts the links with a lip when another route exists
local links = 0
for a = 1, R.count do for _ in pairs(L.adj[a]) do links = links + 1 end end
out.linkSeconds, out.links = math.Round(SysTime() - t2, 3), links
out.lipPruned = L.lipPruned
do -- ng5 item 1: how many links have a lip (the height change across the seam varies along the run by 8 u or more), counted once per pair
	local lips, big = 0, 0
	for a = 1, R.count do
		for b in pairs(L.adj[a]) do
			if b > a then
				local range = NG.LinkLip(L, a, b)
				if range and range >= 8 then lips = lips + 1 end
				if range and range >= 16 then big = big + 1 end
			end
		end
	end
	out.lipLinks, out.lipLinks16 = lips, big
end

-- NG4: link clearance from the cell runs, zero traces: how many ordered links and the histogram of the widest run of each (every link passes a body of 26 by construction: a link needs one cell).
do
	local hist, n = {["26"] = 0, ["27-38"] = 0, ["39-51"] = 0, ["52-103"] = 0, [">=104"] = 0}, 0
	for a = 1, R.count do
		for b, w in pairs(L.clear[a]) do
			n = n + 1
			local k = w <= 26 and "26" or (w < 39 and "27-38" or (w < 52 and "39-51" or (w < 104 and "52-103" or ">=104")))
			hist[k] = hist[k] + 1
		end
	end
	out.clearance = {links = n, histogram = hist}
end

if A.drops then -- one-way drop links from a ledge to a floor 40 to 200 u lower (NG.DropLinks); compare one_way_drop of the analyser with the engine's 44
	local t4, tr0 = SysTime(), W.traces
	local nDrops = NG.DropLinks(W, G, R, L, {dropMin = A.dropMin, dropMax = A.dropMax})
	out.dropLinks, out.dropSeconds, out.dropTraces = nDrops, math.Round(SysTime() - t4, 3), W.traces - tr0
end

-- ng5 item 3: args.jumps = true adds the jump links (climbs up to 54 u, gaps up to 150 u, NG.JumpLinks) and the short falls back; args.ladders = true adds the ladder-end links of the map's
-- func_useableladder entities and ladder brushes (NG.LadderLinks; sv_navladder.lua finds them). Counts, seconds and traces are reported; the kinds are counted once per directed link.
if A.jumps then
	local tj, tr0 = SysTime(), W.traces
	local nj = NG.JumpLinks(W, G, R, L, {jumpMax = A.jumpMax, reach = A.reach})
	out.jumpLinks, out.jumpSeconds, out.jumpTraces = nj, math.Round(SysTime() - tj, 3), W.traces - tr0
	local kinds = {jump = 0, drop = 0}
	for a = 1, R.count do
		for _ in pairs(L.jump[a]) do kinds.jump = kinds.jump + 1 end
		for _ in pairs(L.drop[a]) do kinds.drop = kinds.drop + 1 end
	end
	out.jumpKinds = kinds
end
if A.ladders then
	local list, st = NG.GatherLadders()
	local nl, ls = NG.LadderLinks(G, R, L, list, {reach = A.ladderReach})
	out.ladderLinks, out.ladderStats, out.ladderEntities = nl, ls, st
end

-- NG2: connectivity of the whole rectangle graph (two-way links and one-way drops), then of the part NG.Keep keeps (what the analyser sees): strongly connected share
-- and the biggest parts outside the main one with a kind (trap, source, island) and a position, so each can be looked at.
local function connectivity(keepSet)
	local C = NG.Connectivity(G, R, L, keepSet)
	local kinds, list = {trap = 0, source = 0, island = 0}, {}
	for i, o in ipairs(C.outside) do
		kinds[o.kind] = kinds[o.kind] + 1
		if i <= (A.outsideList or 12) then
			list[#list + 1] = string.format("%s %d rects %d cells at %.0f,%.0f,%.0f", o.kind, o.rects, o.cells, o.x, o.y, o.z)
		end
	end
	return {rects = C.rects, cells = C.cells, mainRects = C.mainRects, mainCells = C.mainCells, fractionRects = math.Round(C.fractionRects, 4),
		fractionCells = math.Round(C.fractionCells, 4), outsideParts = #C.outside, kinds = kinds, biggestOutside = list}
end
local tc = SysTime()
out.connectivityAll = connectivity(nil)
local keep, dropped, rescued = NG.Keep(G, R, L, {minCells = A.minCells, seeds = seeds})
out.droppedRects, out.rescuedRects = dropped, rescued
out.connectivityKept = connectivity(keep)
out.connectivitySeconds = math.Round(SysTime() - tc, 3)

-- The same measure on the mesh that is loaded (the engine's, or the .ain fallback) and the share of each mesh that a soldier starting at the player spawn can WALK to (forward
-- reach along two-way links and drops): the fair comparison, because a closed room or a piece of the 3D skybox is a separate part in BOTH meshes (the shipped gm_construct
-- mesh has them: its areas were seeded there; the regenerated engine mesh of has none because the engine seeds only from the first spawn).
if out.areasBefore > 0 and not A.noEngineConnectivity then
	local areas = navmesh.GetAllNavAreas()
	local index, eout = {}, {}
	for i, a in ipairs(areas) do index[a:GetID()] = i end
	for i, a in ipairs(areas) do
		local o = {}
		for _, b in ipairs(a:GetAdjacentAreas()) do o[#o + 1] = index[b:GetID()] end
		eout[i] = o
	end
	local scc, count = NG.StrongComponents(eout, #areas)
	local size, big = {}, 0
	for i = 1, #areas do size[scc[i]] = (size[scc[i]] or 0) + 1 end
	for id, n in pairs(size) do if n > big then big = n end end
	out.engineConnectivity = {areas = #areas, parts = count, mainAreas = big, fractionAreas = math.Round(big / #areas, 4)}

	local sp = ents.FindByClass("info_player_start")[1]
	if IsValid(sp) then
		local p = sp:GetPos()
		local fz = W.floor(p.x, p.y, p.z) or p.z
		local ix, iy = math.floor(p.x / G.cell + 0.5), math.floor(p.y / G.cell + 0.5)
		local c0
		for dx = -2, 2 do for dy = -2, 2 do c0 = c0 or NG.Find(G, ix + dx, iy + dy, fz) end end
		local r0 = c0 and R.id[c0]
		if r0 then
			local seen, q, h, cells = {[r0] = true}, {r0}, 1, 0
			while h <= #q do
				local a = q[h]
				h = h + 1
				cells = cells + (R.x1[a] - R.x0[a] + 1) * (R.y1[a] - R.y0[a] + 1)
				for b in pairs(L.adj[a]) do if not seen[b] then seen[b] = true q[#q + 1] = b end end
				if L.drop then for b in pairs(L.drop[a]) do if not seen[b] then seen[b] = true q[#q + 1] = b end end end
			end
			out.luaReachFromSpawn = {rects = #q, cells = cells, fractionRects = math.Round(#q / R.count, 4), fractionCells = math.Round(cells / G.count, 4)}
		end
		local near = navmesh.GetNearestNavArea(p, false, 400, false, false)
		if near then
			local seen, q, h = {[index[near:GetID()]] = true}, {index[near:GetID()]}, 1
			while h <= #q do
				for _, b in ipairs(eout[q[h]]) do if not seen[b] then seen[b] = true q[#q + 1] = b end end
				h = h + 1
			end
			out.engineReachFromSpawn = {areas = #q, fractionAreas = math.Round(#q / #areas, 4)}
		end
	end
end

-- args.explain = N (NG2 step 2): for each of the N biggest parts outside the main one, how the ENGINE mesh connects it to the rest. The engine areas whose centre lies in the part
-- (a sampled cell of that part in the column) and that have a connection to an area that is NOT in the part: where, the height change, the distance between the two areas,
-- whether the link is two-way, and whether a ladder is involved. This is the list of what the generator misses (a stair the cell flood refused, a ladder, a jump, a door).
if A.explain and out.areasBefore > 0 then
	local C = NG.Connectivity(G, R, L, nil)
	local function partOf(pos)
		local ix, iy = math.floor(pos.x / G.cell + 0.5), math.floor(pos.y / G.cell + 0.5)
		for dx = -1, 1 do
			for dy = -1, 1 do
				local c = NG.Find(G, ix + dx, iy + dy, pos.z)
				if c and R.id[c] then return C.scc[R.id[c]] end
			end
		end
	end
	local byPart = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local pa = partOf(a:GetCenter())
		if pa and pa ~= C.main then
			for _, b in ipairs(a:GetAdjacentAreas()) do
				local pb = partOf(b:GetCenter())
				if pb ~= pa then
					local cp = b:GetClosestPointOnArea(a:GetCenter())
					local dz = b:GetCenter().z - a:GetCenter().z
					local l = byPart[pa] or {}
					byPart[pa] = l
					if #l < 6 then
						local ac = a:GetCenter()
						l[#l + 1] = string.format("%d at %.0f,%.0f,%.0f -> %d (%s) dz %.0f gap %.0f twoWay %s ladders %d/%d", a:GetID(), ac.x, ac.y, ac.z, b:GetID(),
							pb == C.main and "main" or (pb and "other" or "no cell"), dz, cp:Distance(a:GetClosestPointOnArea(cp)), tostring(b:IsConnected(a)), #(a:GetLadders() or {}), #(b:GetLadders() or {}))
					end
				end
			end
		end
	end
	out.explain = {}
	for i = 1, math.min(A.explain, #C.outside) do
		local o = C.outside[i]
		out.explain[i] = {part = string.format("%s %d rects %d cells at %.0f,%.0f,%.0f", o.kind, o.rects, o.cells, o.x, o.y, o.z), engineExits = byPart[o.id] or {}}
	end
end

-- coverage of the engine mesh that was loaded when the job started (coarse): the share of its area centres that have a sampled cell of the same floor in their
-- column or the next (a centre may sit up to one cell off a cell centre). args.noCoverage skips it.
if not A.noCoverage and out.areasBefore > 0 then
	local hit, total = 0, 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		local ix, iy = math.floor(c.x / G.cell + 0.5), math.floor(c.y / G.cell + 0.5)
		total = total + 1
		for dx = -1, 1 do
			if NG.Find(G, ix + dx, iy, c.z) or NG.Find(G, ix, iy + dx, c.z) then hit = hit + 1 break end
		end
	end
	out.engineCentresCovered, out.engineCentres = hit, total
	out.engineCoverage = total > 0 and math.Round(hit / total, 4) or 0
end

local noLinks, smallest = 0, math.huge
for a = 1, R.count do
	if next(L.adj[a]) == nil then noLinks = noLinks + 1 end
	smallest = math.min(smallest, (R.x1[a] - R.x0[a] + 1) * (R.y1[a] - R.y0[a] + 1))
end
out.rectsWithoutLinks, out.smallestRectCells = noLinks, smallest

if A.replace then
	local t3 = SysTime()
	local areas, stats = NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W, snapDown = A.snapDown, snapUp = A.snapUp, lift = A.lift})
	out.applySeconds, out.areasAfter = math.Round(SysTime() - t3, 2), navmesh.GetNavAreaCount()
	out.areasCreated, out.areasFailed = stats.created, stats.failed -- A4 M5: CreateNavArea calls that returned nil (must be 0)

	local engineIsolated, samples = 0, {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if #a:GetAdjacentAreas() == 0 and #a:GetIncomingConnections() == 0 then
			engineIsolated = engineIsolated + 1
			if #samples < 6 then
				local c = a:GetCenter()
				samples[#samples + 1] = string.format("%d size %.0fx%.0f at %.0f,%.0f,%.0f", a:GetID(), a:GetSizeX(), a:GetSizeY(), c.x, c.y, c.z)
			end
		end
	end
	out.engineIsolated, out.isolatedSamples = engineIsolated, samples
end

return out
