-- speed_profile_job.lua (NAVSPEED1, MEASURE ONLY: no generator output and no default changes). Where does the time of ONE real generation go?
-- It runs the product path of `navmeshng_nav_prepare generate replace` on the loaded map (spawns + ground nodes + lattice + BSP floor seeds, the product's cell and
-- options, ToNavMesh, blocked marks, hiding spots) and gives the mesh back at the end (NavMeshNG.JobUtil.RestoreMesh). Nothing is written to maps/.
-- args:
--   mode      "start"  (default) NP.Start: the coroutine resumed by the Think hook, `msPerFrame` of work per frame (what the owner's game does)
--             "direct" NP.Generate resumed in slices of 100 ms (a frame of a bench server costs under 0.1 %: the unsliced floor of what the machine can do); phase times from the tick callback
--   msPerFrame  8 (navmeshng_navprep_ms_per_frame), only for mode start
--   sample    K: time every K-th call of each world function (floor, fits, sweep ...) with SysTime and report the mean in-situ cost per kind and the share of the
--             run: the engine-trace share. (K = 0: no wrapper, the cleanest wall clock.)
--   gc        "stop": collectgarbage("stop") during the whole generation (what the collector costs = the difference of two runs; memory peak reported);
--             "pause": collectgarbage("setpause", 400) (a collection each time the heap grows 4x)
--   jitabort  true: jit.attach a listener on trace events and report the trace aborts by reason and source line (is the hot loop compiled?)
--   jitoff    true: jit.off() for the whole run (the interpreter alone: the gain of the JIT = how much Lua matters)
--   split     true: time (inclusive, SysTime around every call) the pieces of the "areas" phase: NG.ClearMesh, NG.SnapCorner, NG.LiftCorners, NG.AreaAttributes,
--             navmesh.CreateNavArea, CNavArea SetCorner / ConnectTo / SetAttributes, NavCarry Take / GiveAreas, NP.MarkStairFlights, NavBlocked.AfterMesh, Bridge.Changed
--   cache     true: after the build, NP.SaveCache + navmesh.Reset + NP.LoadCache of the same mesh are timed (the hand-over of a mesh baked elsewhere: file size, save and load seconds); the cache file is deleted
--   cell      13 (the product's fine grid)
-- Result: seconds, phase seconds, counters per kind (W.floorTraces / fitsTraces / sweepTraces / other), in-situ means, memory (start, peak, end), GC steps, frames.
-- Research read: 3.2 (cost) 8.0.
-- Run: lua_job path=<worktree>\tools\navmesh\speed_profile_job.lua clock="game" timeout_s=900 args={mode="direct", sample=16}  (a freshly loaded map)
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NP, NG
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep

local cvars = NavMeshNG.JobUtil.Cvars()
local mode = A.mode or "start"
local K = A.sample or 0
local out = {map = game.GetMap(), mode = mode, msPerFrame = A.msPerFrame or 8, sample = K, gc = A.gc, jitabort = A.jitabort, jitoff = A.jitoff, cell = A.cell or 13}
local lastW
local stats = {}
local origTW = NG.TraceWorld

NG.TraceWorld = function(o)
	local W = origTW(o)
	lastW = W

	if K > 0 then
		for _, name in ipairs({"floor", "below", "fits", "fitsLow", "sweep", "sweepLow", "clear", "headroom", "deep"}) do
			local f = W[name]

			if f then
				local s = {calls = 0, sampled = 0, secs = 0}
				stats[name] = s
				local n = 0

				W[name] = function(a, b, c, d, e, g)
					n = n + 1

					if n % K == 0 then
						local t = SysTime()
						local r1, r2 = f(a, b, c, d, e, g)
						s.secs = s.secs + (SysTime() - t)
						s.sampled = s.sampled + 1
						s.calls = n

						return r1, r2
					end

					s.calls = n

					return f(a, b, c, d, e, g)
				end
			end
		end
	end

	return W
end

-- A.split: inclusive time of the pieces of the "areas" phase (a few hundred thousand calls at most: the SysTime pair is below 0.1 us)
local split, restore = {}, {}

local function timed(tbl, key, label)
	local f = tbl and tbl[key]

	if type(f) ~= "function" then return end

	local s = {calls = 0, secs = 0}
	split[label] = s
	restore[#restore + 1] = {tbl, key, f}

	local function fin(t, ...)
		s.secs = s.secs + (SysTime() - t)
		s.calls = s.calls + 1

		return ...
	end

	tbl[key] = function(...)
		return fin(SysTime(), f(...))
	end
end

if A.split then
	local meta = FindMetaTable("CNavArea")
	timed(NG, "ClearMesh", "NG.ClearMesh")
	timed(NG, "SnapCorner", "NG.SnapCorner")
	timed(NG, "LiftCorners", "NG.LiftCorners")
	timed(NG, "AreaAttributes", "NG.AreaAttributes")
	timed(NG, "CornerHeights", "NG.CornerHeights")
	timed(navmesh, "CreateNavArea", "navmesh.CreateNavArea")
	timed(meta, "SetCorner", "CNavArea:SetCorner")
	timed(meta, "ConnectTo", "CNavArea:ConnectTo")
	timed(meta, "SetAttributes", "CNavArea:SetAttributes")
	timed(NP, "MarkStairFlights", "NP.MarkStairFlights")
	timed(NavMeshNG.Require("NavCarry"), "Take", "NavCarry.Take")
	timed(NavMeshNG.Require("NavCarry"), "GiveAreas", "NavCarry.GiveAreas")
	timed(NavMeshNG.NavBlocked, "AfterMesh", "NavBlocked.AfterMesh")
	timed(NavMeshNG.Bridge, "Changed", "Bridge.Changed")
	timed(NG, "ToNavMesh", "NG.ToNavMesh (all)")
end

-- trace aborts: reason table of lj_traceerr.h (LuaJIT 2.1), by my recollection of its order, zero based; the NYI ones carry the function in `oex`
local TRERR = {[0] = "error thrown or hook called during recording", "trace too short", "trace too long", "trace too deep", "too many snapshots", "blacklisted", "retry recording", "NYI: bytecode", "leaving loop in root trace", "inner loop in root trace", "loop unroll limit reached", "bad argument type", "JIT compilation disabled for function", "call unroll limit reached", "down-recursion, restarting", "NYI: C function", "NYI: FastFunc", "NYI: unsupported variant of FastFunc", "NYI: return to lower frame", "store with nil or NaN key", "missing metamethod", "looping index/newindex metamethod chain", "NYI: mixed sparse/dense table", "symbol not in cache", "NYI: unsupported C type conversion", "NYI: unsupported C function type", "guard would always fail", "too many PHIs", "persistent type instability", "failed to allocate mcode memory", "machine code too long", "hit mcode limit (retrying)", "too many spill slots", "inconsistent register allocation", "NYI: cannot assemble IR instruction", "NYI: PHI type mismatch", "NYI: register coalescing too complex"}
local aborts, traceStarts, traceStops = {}, 0, 0

if A.jitabort then
	local ok, err = pcall(jit.attach, function(what, tr, func, pc, otr, oex)
		if what == "start" then
			traceStarts = traceStarts + 1
		elseif what == "stop" then
			traceStops = traceStops + 1
		elseif what == "abort" then
			local loc = "?"
			local okf, fi = pcall(jit.util.funcinfo, func, pc)

			if okf and fi then loc = tostring(fi.source or "?"):gsub("^@", "") .. ":" .. tostring(fi.currentline or fi.linedefined or "?") end

			local ex = ""

			if type(oex) == "function" then
				ex = (oex == util.TraceHull and " util.TraceHull") or (oex == util.TraceLine and " util.TraceLine") or (oex == util.PointContents and " util.PointContents") or ""
			end

			local key = tostring(TRERR[otr] or ("code " .. tostring(otr))) .. ex .. " @ " .. loc
			aborts[key] = (aborts[key] or 0) + 1
		end
	end, "trace")

	out.jitattach = ok and "ok" or tostring(err)
end

local frames, phaseTime, phaseOrder = 0, {}, {}
local memStart = collectgarbage("count") / 1024
local memPeak = memStart
local result, why

local phaseTraces, tracesSeen = {}, 0

local function addPhase(name, secs)
	if phaseTime[name] == nil then phaseOrder[#phaseOrder + 1] = name end

	phaseTime[name] = (phaseTime[name] or 0) + secs
	-- the engine calls of the world seam spent in this phase (W.traces counts every trace, floor, hull and line)
	local n = lastW and lastW.traces or 0
	phaseTraces[name] = (phaseTraces[name] or 0) + (n - tracesSeen)
	tracesSeen = n
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)
	cvars.Set("navmeshng_navprep_ms_per_frame", out.msPerFrame)

	-- the product defaults (the test server's config.cfg may hold stale ARCHIVED zeros for them:, "known trap"): attributes, hiding spots, carry-over, the decomposition
	for name, value in pairs({navmeshng_navgen_attributes = "1", navmeshng_navgen_hiding_spots = "1", navmeshng_navgen_carry = "1", navmeshng_navgen_decomp = "best", navmeshng_navgen_stairs_flights = "1", navmeshng_navgen_keep_grid = "1"}) do
		cvars.Set(name, value)
	end

	job:frames(2)

	if A.gc == "stop" then collectgarbage("stop") elseif A.gc == "pause" then collectgarbage("setpause", 400) end
	if A.jitoff then jit.off() jit.flush() end

	collectgarbage("collect")
	memStart = collectgarbage("count") / 1024
	local t0 = SysTime()
	local opts = {replace = true, cell = out.cell, cap = 0, updateBlocked = true, say = function() end}

	if mode == "direct" then
		local last, tlast = "sampling", t0
		local sliceEnd = 0
		opts.tick = function(done, total, phase)
			local now = SysTime()

			-- the harness restarts the collector at every frame it resumes the job: stop it again at every tick (the memory peak tells whether it held)
			if A.gc == "stop" then collectgarbage("stop") elseif A.gc == "pause" then collectgarbage("setpause", 400) end

			local mem = collectgarbage("count") / 1024
			if mem > memPeak then memPeak = mem end

			if phase ~= last then
				addPhase(last, now - tlast)
				last, tlast = phase, now
				local m = collectgarbage("count") / 1024
				if m > memPeak then memPeak = m end
			end

			-- a frame is given back every 100 ms only (the harness wants an answer within 10 s): the frame overhead of a bench server is below 0.1 %
			if now > sliceEnd then coroutine.yield() end
		end
		local co = coroutine.create(function() return NP.Generate(opts) end)
		local okc, res, rwhy

		repeat
			sliceEnd = SysTime() + 0.1
			okc, res, rwhy = coroutine.resume(co)
			assert(okc, tostring(res))
			frames = frames + 1
			if coroutine.status(co) ~= "dead" then job:yield() end
		until coroutine.status(co) == "dead"

		addPhase(last, SysTime() - tlast)
		result, why = res, rwhy
	else
		local started, reason = NP.Start(opts, function(res, rs) result, why = res or false, rs end)
		assert(started, tostring(reason))
		job:yield()
		local last = "starting"

		while result == nil and SysTime() - t0 < 1500 do
			job:yield()
			frames = frames + 1
			local dt = job:dt()
			local st = NP.Status()
			addPhase(last, dt)
			last = st and st.phase or last

			if frames % 50 == 0 then
				local m = collectgarbage("count") / 1024
				if m > memPeak then memPeak = m end
			end
		end
	end

	out.seconds = math.Round(SysTime() - t0, 2)

	if A.cache and result then
		local sig = NP.CacheSig({cell = out.cell, map = game.GetMap() .. "_speedjob"})
		local path = NP.CachePath(sig.map)
		local c0 = SysTime()
		local saved, serr = NP.SaveCache(sig)
		out.cacheSave_s = math.Round(SysTime() - c0, 2)
		out.cacheBytes = file.Size(path, "DATA")
		out.cacheSaved = saved and "ok" or tostring(serr)
		local areasNow = navmesh.GetNavAreaCount()
		navmesh.Reset()
		job:frames(2)
		c0 = SysTime()
		local n, why2 = NP.LoadCache(sig)
		out.cacheLoad_s = math.Round(SysTime() - c0, 2)
		out.cacheLoaded = n and (n .. " of " .. areasNow .. " areas") or tostring(why2)
		file.Delete(path)
	end

	local m = collectgarbage("count") / 1024
	if m > memPeak then memPeak = m end
	out.result = result and {areas = result.areas, links = result.links, cells = result.cells, rects = result.rects, kept = result.kept, seconds = math.Round(result.seconds or 0, 2), hidingMs = result.hiding and result.hiding.ms and math.Round(result.hiding.ms), worstFrameMs = result.worstFrameMs} or tostring(why)
end)

if A.jitoff then jit.on() end
collectgarbage("restart")
collectgarbage("setpause", 200)
NG.TraceWorld = origTW

for i = #restore, 1, -1 do restore[i][1][restore[i][2]] = restore[i][3] end

cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()
out.frames = frames
out.memMB = {start = math.Round(memStart), peak = math.Round(memPeak), now = math.Round(collectgarbage("count") / 1024)}

for k, v in pairs(phaseTime) do phaseTime[k] = math.Round(v, 2) end

out.phaseSeconds = phaseTime
out.phaseTraces = phaseTraces
out.phaseOrder = phaseOrder

if lastW then
	out.traces = {total = lastW.traces, floor = lastW.floorTraces, fits = lastW.fitsTraces, sweep = lastW.sweepTraces, other = lastW.traces - lastW.floorTraces - lastW.fitsTraces - lastW.sweepTraces}
end

if A.split then
	out.split = {}

	for label, st in pairs(split) do out.split[label] = {calls = st.calls, secs = math.Round(st.secs, 2)} end
end

if K > 0 then
	local total = 0
	out.inSitu = {}

	for name, s in pairs(stats) do
		if s.sampled > 0 then
			local mean = s.secs / s.sampled
			local est = mean * s.calls
			total = total + est
			out.inSitu[name] = {calls = s.calls, sampled = s.sampled, mean_us = math.Round(mean * 1e6, 3), est_total_s = math.Round(est, 2)}
		end
	end

	out.inSituTotal_s = math.Round(total, 2)
end

if A.jitabort then
	local list = {}

	for k, v in pairs(aborts) do list[#list + 1] = {v, k} end

	table.sort(list, function(a, b) return a[1] > b[1] end)
	out.jitTraces = {started = traceStarts, stopped = traceStops, abortKinds = #list}
	out.jitAborts = {}

	for i = 1, math.min(25, #list) do out.jitAborts[i] = list[i][1] .. "  " .. list[i][2] end
end

if not ok then out.error = tostring(err) end

return out
