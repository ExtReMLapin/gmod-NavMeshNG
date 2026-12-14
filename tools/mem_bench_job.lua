-- MEM-1 MEMORY BENCH: how much Lua memory each navmesh structure of the addon takes, at its PEAK while it is built and in its STEADY
-- state once built, how long it takes, and what is left after it is released (a leak). Plain words: "Lua memory" = the memory the game's scripts can use, read with
-- collectgarbage("count") after a full collection (the garbage collector run twice) before and after every step. A development tool, measures only: it changes nothing
-- for good (convars it turns on are put back, every structure is released, the live mesh is never replaced unless args.apply).
--   lua_job path=<worktree>\tools\navmesh\mem_bench_job.lua slice_ms=40 timeout_s=1200 args={parts={"ng","rooms",...}, ...}
-- parts (default: all that apply to the map):
--   ng        the Lua generator (lua/navmeshng/navgen/sv_navgen.lua): cells (NG.Sample), rectangles, links, the clearance sidecar `clr` (NG.ClearanceTable); args.seedMode "mesh" (the
--             centres of the loaded areas, as the gate) or "world" (spawns, .ain nodes, a lattice; args.bounds, args.spacing, args.maxFloors as navgen_build_job); args.decomp
--   rooms     the model of rooms (soldier/sv_rooms.lua: R.Ensure, the coroutine build), and the share of its graph `g`
--   navread   the .nav reader (sv_navread.lua: NR.Parse of maps/<map>.nav): the file string and the parsed tables
--   navclear  the clearance of every link (sv_navclear.lua: NC.AnnotateAll until done)
--   navattrs  the per-area attribute caches of sv_navattrs.lua and sv_navflags.lua (every area asked once, the convars on for the run)
--   fallback  the .ain fallback mesh (soldier/sv_navfallback.lua): the parsed graph and the plan of tiles (only where maps/graphs/<map>.ain exists)
--   caches    the caches filled by the soldiers: hiding spots per area (B.HidingNear over every area), navmeshng_blocked_links at its cap
-- args.hold = seconds held at each checkpoint (default 0) so that an outside sampler of the process memory (Working Set) sees each state; every checkpoint has a time (os.time).
-- args.file = name of a JSON file written in data/navmeshng_membench/ with the result (default <map>.json; false: none).
local A = (job and job.args) or {}
local out = {map = game.GetMap(), areas = navmesh.GetNavAreaCount(), parts = {}, marks = {}}
local KB = 1024

local peak = 0
local function count() return collectgarbage("count") end
local function poll()
	local c = count()
	if c > peak then peak = c end
	return c
end
local function settle()
	collectgarbage("collect")
	collectgarbage("collect")
	return count()
end
local function step()
	poll()
	job:step()
end
local function mb(kb) return math.Round(kb / KB, 2) end
local function mark(name)
	out.marks[#out.marks + 1] = {name = name, t = os.time(), luaMB = mb(count())}
	if (A.hold or 0) > 0 then job:sleep(A.hold) end
end

-- a part: base (settled), build (fn returns the things to hold and a table of facts), peak (sampled while it builds), steady (settled, still held), released (settled after release)
local function part(name, fn)
	local base = settle()
	peak = base
	mark(name .. ":base")
	local t0 = SysTime()
	local ok, held, facts, release = pcall(fn)
	local seconds = SysTime() - t0
	local after = poll()
	local r = {seconds = math.Round(seconds, 2)}
	if not ok then
		r.error = tostring(held)
		out.parts[name] = r
		return
	end
	local steady = settle()
	mark(name .. ":built")
	r.peakMB, r.steadyMB, r.beforeCollectMB, r.absPeakMB = mb(peak - base), mb(steady - base), mb(after - base), mb(peak)
	for k, v in pairs(facts or {}) do r[k] = v end
	if release then release(held) end
	held = nil
	local left = settle()
	r.leftMB = mb(left - base)
	mark(name .. ":released")
	out.parts[name] = r
	-- the result so far is written after every part: a client that crashes or drops its player (the navdiff of a huge mesh did, MEM-1) leaves what was measured
	if A.file ~= false then
		file.CreateDir("navmeshng_membench")
		file.Write("navmeshng_membench/" .. (A.file or game.GetMap()) .. ".json", util.TableToJSON(out, true))
	end
end

local function want(name)
	if not A.parts then return true end
	for _, p in ipairs(A.parts) do if p == name then return true end end
	return false
end

local function setCvar(name, value)
	local cv = GetConVar(name)
	local old = cv and cv:GetString()
	RunConsoleCommand(name, tostring(value))
	return old
end

-- the surface of the loaded mesh and the cell estimate (MEM-1: the generator's estimator uses the same number when it is seeded by the mesh)
local surface = 0
for _, a in ipairs(navmesh.GetAllNavAreas()) do surface = surface + a:GetSizeX() * a:GetSizeY() end
out.meshSurface = math.floor(surface)
out.lua0MB = mb(settle())

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("ng") and (out.areas > 0 or A.seedMode == "world") then
	local NG = NavMeshNG.NavGen
	if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
	local opt = {decomp = A.decomp, tick = function() step() end}
	local W = NG.TraceWorld({})
	local seeds = {}
	if A.seedMode == "world" then
		local spawns, nodes = {}, {}
		for _, e in ipairs(ents.GetAll()) do
			local c = e:GetClass()
			if c:sub(1, 12) == "info_player_" or c == "gmod_player_start" then local p = e:GetPos() spawns[#spawns + 1] = {p.x, p.y, p.z} end
		end
		if not NavMeshNG.EngineSeeds then NavMeshNG.Include("navmeshng/navgen/sv_engineseeds.lua") end
		local b = A.bounds or NavMeshNG.EngineSeeds.WorldBounds()
		seeds = NG.BuildSeeds(W, {spawns = spawns, nodes = nodes, bounds = b, spacing = A.spacing, maxFloors = A.maxFloors}, opt)
	else
		for i, a in ipairs(navmesh.GetAllNavAreas()) do local c = a:GetCenter() seeds[i] = {c.x, c.y, c.z} end
	end
	out.ngSeeds = #seeds
	-- args.gcPause: the collector's pause while the generator builds (LuaJIT default 200: a new cycle starts when the memory has doubled since the last one); put back after
	local oldPause = A.gcPause and collectgarbage("setpause", A.gcPause)
	out.gcPause = A.gcPause
	if NG.Estimate then out.ngEstimate = NG.Estimate({surface = surface, areas = out.areas}) end

	local G, R, L
	part("ng.cells", function()
		G = NG.Sample(W, seeds, opt)
		return G, {cells = G.count, traces = W.traces, bytesPerCell = 0}
	end)
	if G then
		local pc = out.parts["ng.cells"]
		pc.bytesPerCell = math.Round(pc.steadyMB * KB * KB / math.max(1, G.count), 1)
		pc.peakBytesPerCell = math.Round(pc.peakMB * KB * KB / math.max(1, G.count), 1)
		pc.dirsHash = NG.DirsHash(G)
		out.ngCells = G.count
		-- the cells are kept for the next phases: the part released nothing (G is an upvalue), so leftMB = steadyMB here
		part("ng.rects", function()
			R = NG.Rectangles(G, opt)
			return R, {rects = R.count}
		end)
		if R then
			local pr = out.parts["ng.rects"]
			pr.bytesPerCell = math.Round(pr.steadyMB * KB * KB / math.max(1, G.count), 1)
			pr.peakBytesPerCell = math.Round(pr.peakMB * KB * KB / math.max(1, G.count), 1)
			part("ng.links", function()
				L = NG.Links(G, R, {})
				local n = 0
				for a = 1, R.count do for _ in pairs(L.adj[a]) do n = n + 1 end end
				return L, {links = n}
			end)
			if L then
				part("ng.clr", function()
					local ids = {}
					for i = 1, R.count do ids[i] = i end
					local clr = NG.ClearanceTable(L, ids)
					local n = 0
					for _ in pairs(clr) do n = n + 1 end
					return clr, {entries = n}
				end)
			end
		end
		-- everything of the generator released together: what is left is a leak of the module
		local before = settle()
		local all = mb(before - (out.lua0MB * KB))
		G, R, L = nil, nil, nil
		seeds, W = nil, nil
		local after = settle()
		out.parts["ng.total"] = {heldMB = all, freedMB = mb(before - after), leftMB = mb(after - out.lua0MB * KB), seconds = 0}
		for k, v in pairs(out.parts) do if k:sub(1, 3) == "ng." and k ~= "ng.total" then out.parts["ng.total"].seconds = out.parts["ng.total"].seconds + (v.seconds or 0) end end
		-- the peak of the whole build: the highest Lua memory seen in any of its phases (each phase starts from the structures of the previous ones), above the start
		local top = 0
		for k, v in pairs(out.parts) do if k:sub(1, 3) == "ng." and v.absPeakMB and v.absPeakMB > top then top = v.absPeakMB end end
		out.parts["ng.total"].buildPeakMB = math.Round(top - out.lua0MB, 2)
		if oldPause then collectgarbage("setpause", oldPause) end
		mark("ng:released")
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("rooms") and out.areas > 0 and NavMeshNG.Rooms then
	local Rm = NavMeshNG.Rooms
	local oldBudget = setCvar("navmeshng_rooms_budget", A.roomsBudget or 20)
	Rm.Invalidate()
	part("rooms", function()
		local t0 = SysTime()
		local frames = 0
		while not Rm.Ready() do
			Rm.Ensure()
			poll()
			job:yield()
			frames = frames + 1
			if SysTime() - t0 > (A.roomsTimeout or 300) then error("rooms build longer than " .. (A.roomsTimeout or 300) .. " s") end
		end
		local m = Rm.Model
		local nRooms, nDoors = 0, #(m.res.doors or {})
		for _ in pairs(m.res.rooms) do nRooms = nRooms + 1 end
		return m, {rooms = nRooms, doors = nDoors, frames = frames, graphLinks = m.g.links and #m.g.links or nil, buildMs = m.ms and math.Round(m.ms.total) or nil}
	end, function() end)
	-- the share of the graph g: the model is built again and g dropped
	if Rm.Ready() then
		local full = settle()
		Rm.Model.g = nil -- measure only: the model is invalidated right after
		local withoutG = settle()
		out.parts.rooms.graphShareMB = mb(full - withoutG)
	end
	Rm.Invalidate()
	out.parts.rooms.leftAfterInvalidateMB = mb(settle() - out.lua0MB * KB)
	setCvar("navmeshng_rooms_budget", oldBudget or "3")
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("navread") and NavMeshNG.NavRead and file.Exists("maps/" .. game.GetMap() .. ".nav", "GAME") then
	local data
	part("navread.file", function()
		data = file.Read("maps/" .. game.GetMap() .. ".nav", "GAME")
		return data, {bytes = #data}
	end)
	if data then
		part("navread.parse", function()
			local mesh, why = NavMeshNG.NavRead.Parse(data)
			if not mesh then error(why) end
			return mesh, {areas = #mesh.areas}
		end)
	end
	data = nil
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("navclear") and out.areas > 0 and NavMeshNG.NavClear then
	local NC = NavMeshNG.NavClear
	NC.Reset()
	part("navclear", function()
		-- ONE call (NC.AnnotateAll starts its walk over the areas again at every call: called with a small budget on gm_boreas it never got past the areas already done)
		local s = NC.AnnotateAll(A.navclearBudgetMs or 120000)
		if not s.done then error("navclear not done in " .. (A.navclearBudgetMs or 120000) .. " ms") end
		local st = NC.Stats()
		return true, {links = st.links, narrow = st.narrow}
	end, function() NC.Reset() end)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("navattrs") and out.areas > 0 and NavMeshNG.NavAttrs and NavMeshNG.NavFlags then
	local NA, F = NavMeshNG.NavAttrs, NavMeshNG.NavFlags
	local olds = {}
	for _, c in ipairs({"navmeshng_nav_attributes", "navmeshng_nav_cliff", "navmeshng_nav_func_cost"}) do olds[c] = setCvar(c, 1) end
	job:frames(2)
	part("navattrs", function()
		NA.Reset()
		F.Reset()
		NA.Prepare(CurTime())
		F.Prepare(CurTime())
		local n = 0
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			NA.AreaMul(a)
			F.AreaMul(a)
			n = n + 1
			if n % 2000 == 0 then step() end
		end
		return true, {areas = n}
	end, function() NA.Reset() F.Reset() end)
	for c, v in pairs(olds) do setCvar(c, v or "0") end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("fallback") and NavMeshNG.NavFallback and file.Exists("maps/graphs/" .. game.GetMap() .. ".ain", "GAME") then
	local NF = NavMeshNG.NavFallback
	local graph
	part("fallback.graph", function()
		local f = file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")
		local why
		graph, why = NF.ParseAin(f)
		f:Close()
		if not graph then error(why) end
		return graph, {nodes = #graph.nodes}
	end)
	if graph then
		local tr = {mask = MASK_SOLID_BRUSHONLY}
		local res = {}
		tr.output = res
		local function floorAt(x, y, hint)
			tr.start, tr.endpos = Vector(x, y, hint + 40), Vector(x, y, hint - 100)
			util.TraceLine(tr)
			if res.StartSolid or not res.Hit then return nil end
			return res.HitPos.z
		end
		part("fallback.plan", function()
			local plan = NF.PlanTiles(graph, floorAt)
			return plan, {tiles = #plan.tiles, edges = #plan.edges}
		end)
	end
	graph = nil
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
if want("caches") and out.areas > 0 and NavMeshNG.Brain and NavMeshNG.Brain.HidingNear then
	part("caches.spots", function()
		local n = 0
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			NavMeshNG.Brain.HidingNear(a:GetCenter(), 1)
			n = n + 1
			if n % 500 == 0 then step() end
		end
		return true, {areasAsked = n}
	end)
	out.parts["caches.spots"].note = "the hiding-spot cache of sv_brain.lua keeps one table per area asked, for the whole map: never released (the release step cannot reach it)"
end

out.lua1MB = mb(settle())
out.leakMB = math.Round(out.lua1MB - out.lua0MB, 2)
-- what is left may be held by the compiled code of the JIT (a trace keeps the tables and strings it was specialised on as constants): flushed, then measured again
if jit and jit.flush then
	jit.flush()
	out.leakAfterJitFlushMB = math.Round(mb(settle()) - out.lua0MB, 2)
end
if A.file ~= false then
	file.CreateDir("navmeshng_membench")
	file.Write("navmeshng_membench/" .. (A.file or game.GetMap()) .. ".json", util.TableToJSON(out, true))
end
return out
