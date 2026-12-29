-- NAVGEN PIPELINE (NavMeshNG research): a SERVER-ONLY helper addon for a dedicated server (or a test
-- client) that generates navmeshes for a queue of maps with no human: for each map it adds walkable seeds, runs navmesh.BeginGeneration(),
-- lets the engine save garrysmod/maps/<map>.nav and reload the map, then runs the quality analyser and the navdump export on the loaded
-- mesh, writes the reports under data/navgen_pipeline/, and changes level to the next map. Never install it on a game you play on: it
-- changes level by itself and overwrites maps/<map>.nav (on a dedicated server, that is the server's own maps folder).
--
-- Input:  data/navgen_pipeline/queue.txt   one map name per line (the batch script writes it); lines starting with # are skipped.
--         data/navgen_pipeline/config.json optional: {"cvars": {"nav_quicksave": "2", ...}, "seeds": "both", "pairs": 0,
--                                          "skip_existing": true, "quit_when_done": true}
-- State:  data/navgen_pipeline/state.json  {current, phase = "generating" | "analysed", t_start, results = {[map] = {...}}}
-- Output: data/navgen_pipeline/<map>.json (analyser summary + timings), data/navgen_pipeline/<map>_navdump.json(.lzma.dat),
--         data/navgen_pipeline/done.txt when the queue is empty.
-- The analyser (lua/navgen/analyse.lua) and navdump (lua/navgen/navdump.lua) are copies of tools/analyse.lua and navdump.lua made by
-- tools/navgen_batch.py; they run inside a coroutine with a small stand-in for gmod-mcp's `job` object.
if not SERVER then return end

local DIR = "navgen_pipeline"
local NG = {}
NAVGEN = NG

local function readJSON(name)
	local s = file.Read(DIR .. "/" .. name, "DATA")
	return s and util.JSONToTable(s) or nil
end

local function writeJSON(name, t)
	file.CreateDir(DIR)
	file.Write(DIR .. "/" .. name, util.TableToJSON(t, true))
end

local function queue()
	local q = {}
	for line in string.gmatch(file.Read(DIR .. "/queue.txt", "DATA") or "", "[^\r\n]+") do
		line = string.Trim(line)
		if line ~= "" and line:sub(1, 1) ~= "#" then q[#q + 1] = line end
	end
	return q
end

local function log(...)
	local msg = string.format(...)
	print("[navgen] " .. msg)
	file.Append(DIR .. "/log.txt", os.date("%Y-%m-%d %H:%M:%S ") .. msg .. "\n")
end

-- a stand-in for gmod-mcp's `job` object: step() yields when the frame's slice is used, frames(n)/sleep(s)/wait(fn) yield across ticks
local function makeJob(args)
	local j = {args = args, slice = 0.02, t = SysTime()}
	function j:step() if SysTime() - self.t > self.slice then coroutine.yield() end end
	function j:yield() coroutine.yield() end
	function j:frames(n) for _ = 1, n or 1 do coroutine.yield() end end
	function j:sleep(s) local e = CurTime() + s while CurTime() < e do coroutine.yield() end end
	function j:wait(fn, timeout) local e = CurTime() + (timeout or 10) while not fn() and CurTime() < e do coroutine.yield() end return fn() end
	function j:progress() end
	function j:report() end
	function j:elapsed() return SysTime() - self.t0 end
	j.t0 = SysTime()
	return j
end

-- runs lua/navgen/<name>.lua as a job; calls done(ok, result) when it ends
local function runJob(name, args, done)
	local fn = CompileFile("navgen/" .. name .. ".lua")
	if not fn then done(false, "cannot compile navgen/" .. name .. ".lua") return end
	local j = makeJob(args)
	local co = coroutine.create(function()
		_G.job = j
		return fn(j)
	end)
	hook.Add("Think", "navgen_job_" .. name, function()
		j.t = SysTime()
		_G.job = j
		local ok, res = coroutine.resume(co)
		if not ok or coroutine.status(co) == "dead" then
			hook.Remove("Think", "navgen_job_" .. name)
			_G.job = nil
			done(ok, res)
		end
	end)
end

local function nextMap(state)
	local q = queue()
	for _, m in ipairs(q) do
		if not state.results[m] then return m end
	end
end

local function advance(state, cfg)
	local m = nextMap(state)
	writeJSON("state.json", state)
	if not m then
		file.Write(DIR .. "/done.txt", os.date("%Y-%m-%d %H:%M:%S"))
		log("queue done")
		if cfg.quit_when_done then timer.Simple(2, function() RunConsoleCommand("quit") end) end
		return
	end
	log("next map: %s", m)
	timer.Simple(1, function() RunConsoleCommand("changelevel", m) end)
end

local function addSeeds(mode, cfg)
	local n = 0
	local function seed(pos)
		local tr = util.TraceLine({start = pos + Vector(0, 0, 16), endpos = pos - Vector(0, 0, 256), mask = MASK_NPCSOLID_BRUSHONLY})
		if tr.Hit and not tr.StartSolid and tr.HitNormal.z > 0.7 then
			navmesh.AddWalkableSeed(tr.HitPos, tr.HitNormal)
			n = n + 1
		end
	end
	navmesh.ClearWalkableSeeds()
	if mode == "starts" or mode == "both" then
		for _, class in ipairs({"info_player_start", "info_player_deathmatch", "info_player_combine", "info_player_rebel", "info_player_terrorist", "info_player_counterterrorist", "info_player_teamspawn", "info_landmark"}) do
			for _, e in ipairs(ents.FindByClass(class)) do seed(e:GetPos()) end
		end
	end
	if (mode == "ain" or mode == "both") and NavMeshNG and NavMeshNG.NavFallback then
		local f = file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")
		if f then
			local graph = NavMeshNG.NavFallback.ParseAin(f)
			f:Close()
			for _, nd in ipairs(graph and graph.nodes or {}) do
				if nd.type == 2 then seed(nd.pos) end
			end
		end
	end
	-- fg1: extra points given by the caller, {{x, y, z}, ...}; each one is snapped to the floor under it like a spawn
	for _, p in ipairs(cfg and cfg.extra_seeds or {}) do seed(Vector(p[1], p[2], p[3])) end
	-- fg1: cfg.grid = N adds a lattice of floor seeds every N u over the world bounds (NavMeshNG.EngineSeeds, staged copies of lua/navmeshng/navgen/ under lua/navgen/)
	if cfg and (tonumber(cfg.grid) or 0) > 0 then
		include("navgen/sv_navgen.lua")
		include("navgen/sv_engineseeds.lua")
		include("navgen/engineseeds_dev.lua") -- GridPoints
		local pts, st = NavMeshNG.EngineSeeds.GridPoints(tonumber(cfg.grid), cfg.max_floors)
		if not pts then log("grid seeds refused: %s", tostring(st)) end
		for _, p in ipairs(pts or {}) do
			navmesh.AddWalkableSeed(Vector(p[1], p[2], p[3]), Vector(0, 0, 1))
			n = n + 1
		end
		if pts then log("grid seeds: %d (spacing %s, %d probes, %d rejected)", #pts, tostring(cfg.grid), st.probes, st.rejected) end
	end
	return n
end

local function onMap()
	local cfg = readJSON("config.json") or {}
	local state = readJSON("state.json") or {results = {}}
	state.results = state.results or {}
	local map = game.GetMap()
	local q = queue()
	if #q == 0 then return end -- not a pipeline run

	if state.current == map and state.phase == "generating" then
		-- the engine reloaded the map after saving: analyse what it loaded
		local r = {generated = navmesh.IsLoaded(), areas = navmesh.GetNavAreaCount(), wall_seconds = os.time() - (state.t_start or os.time()), seeds = state.seeds}
		r.nav_bytes = file.Size("maps/" .. map .. ".nav", "MOD")
		log("%s: generated %d areas in about %d s", map, r.areas, r.wall_seconds)
		runJob("analyse", {tag = "pipeline", pairs = cfg.pairs or 0, out = false}, function(ok, summary)
			r.analysis = ok and summary or {error = tostring(summary)}
			runJob("navdump", {mode = "export", file = map .. "_navdump.json"}, function(ok2, dump)
				r.navdump = ok2 and dump or {error = tostring(dump)}
				writeJSON(map .. ".json", r)
				state.results[map] = {areas = r.areas, wall_seconds = r.wall_seconds}
				state.phase, state.current = "analysed", nil
				advance(state, cfg)
			end)
		end)
		return
	end

	if state.results[map] or not table.HasValue(q, map) then
		advance(state, cfg)
		return
	end

	if cfg.skip_existing and navmesh.IsLoaded() then
		log("%s already has a navmesh (%d areas): analysed, not generated", map, navmesh.GetNavAreaCount())
		state.current, state.phase, state.t_start = map, "generating", os.time()
		writeJSON("state.json", state)
		onMap()
		return
	end

	for name, v in pairs(cfg.cvars or {}) do RunConsoleCommand(name, tostring(v)) end
	timer.Simple(0.5, function()
		state.seeds = addSeeds(cfg.seeds or "both", cfg)
		state.current, state.phase, state.t_start = map, "generating", os.time()
		writeJSON("state.json", state)
		log("%s: generation starts with %d seeds", map, state.seeds)
		navmesh.BeginGeneration()
	end)
end

-- the engine loads the map's .nav after InitPostEntity (measured): wait a little
hook.Add("InitPostEntity", "navgen_pipeline", function()
	RunConsoleCommand("sv_hibernate_think", "1")
	timer.Simple(5, onMap)
end)
