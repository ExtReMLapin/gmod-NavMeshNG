-- trace_cost_bench_job.lua (NAVSPEED1, MEASURE ONLY, read-only, any map with a navmesh, server realm).
-- Question: of the ~3 us a `util.TraceHull` costs the generator, how much is the ENGINE's collision work and how much is the Lua <-> engine binding (parsing the trace table,
-- pushing the result table with its new Vectors, the garbage they leave)? That bounds what a gmsv_ binary module could gain (it could call the engine's trace interface without
-- the table round trip), and what a smarter caller could not.
-- Variants (all on points taken from the loaded mesh's area centres, so the stream is a real floor, in the order a flood visits it), N calls each, interleaved over `rounds`
-- rounds, the median of the rounds kept (the machine is shared):
--   noop       CurTime()                                   a bare C function call from Lua (the floor of any binding)
--   ptcont     util.PointContents(v)                       one Vector argument, one number back, the engine does a BSP leaf lookup
--   inworld    util.IsInWorld(v)
--   fieldwr    the Vector writes of the generator's wrapper alone (SetUnpacked x2), no engine call
--   lineTiny   util.TraceLine, start -> start + 1 u up in open air (the engine work is the minimum a trace can cost, the binding is complete)
--   lineFloor  the generator's W.floor line: 84 u down from the cell centre (what NG.TraceWorld does, incl. out.HitNormal.z / out.HitPos.z reads)
--   hullStay   util.TraceHull start == endpos at the cell centre, the 26 x 26, 18..72 u body (the generator's `fits`)
--   hullMove   the same hull moved 13 u (the generator's `sweep`)
--   hullTiny   a 2 u cube hull start == endpos in open air above the floor (minimum engine work, hull code path)
--   hullNoOut  hullStay but with no `output` table (the engine allocates the result table too)
-- plus: Lua memory allocated per call (collectgarbage("count") over `memN` calls with the collector stopped) and what the collector costs (hullStay with and without GC).
-- Run: lua_job path=<worktree>\tools\navmesh\trace_cost_bench_job.lua timeout_s=600 clock="game" args={n=200000, rounds=5}
local N = (job.args and job.args.n) or 200000
local ROUNDS = (job.args and job.args.rounds) or 5
local MEMN = (job.args and job.args.memN) or 20000
local mask = MASK_NPCSOLID_BRUSHONLY
local areas = navmesh.GetAllNavAreas()
assert(#areas > 100, "no navmesh")
local pts, np = {}, 0

for i = 1, #areas do
	local c = areas[i]:GetCenter()
	np = np + 1
	pts[np] = {c.x, c.y, c.z}
end

local out = {}
local from, to, one, v = Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0)
local lineT = {start = from, endpos = to, mask = mask, output = out}
local stayT = {start = one, endpos = one, mask = mask, output = out, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
local moveT = {start = from, endpos = to, mask = mask, output = out, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
local tinyT = {start = one, endpos = one, mask = mask, output = out, mins = Vector(-1, -1, -1), maxs = Vector(1, 1, 1)}
local noOutT = {start = one, endpos = one, mask = mask, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
local band = bit.band
local sink = 0

local variants = {
	noop = function(x, y, z) sink = sink + CurTime() end,
	ptcont = function(x, y, z) v:SetUnpacked(x, y, z + 40) sink = sink + util.PointContents(v) end,
	inworld = function(x, y, z) v:SetUnpacked(x, y, z + 40) if util.IsInWorld(v) then sink = sink + 1 end end,
	fieldwr = function(x, y, z) from:SetUnpacked(x, y, z + 20) to:SetUnpacked(x, y, z - 64) end,
	lineTiny = function(x, y, z) from:SetUnpacked(x, y, z + 40) to:SetUnpacked(x, y, z + 41) util.TraceLine(lineT) end,
	lineFloor = function(x, y, z)
		from:SetUnpacked(x, y, z + 20)
		to:SetUnpacked(x, y, z - 64)
		util.TraceLine(lineT)
		if not (out.StartSolid or not out.Hit or out.HitNormal.z < 0.7) then sink = sink + out.HitPos.z end
	end,
	hullStay = function(x, y, z) one:SetUnpacked(x, y, z) util.TraceHull(stayT) if not (out.StartSolid or out.Hit) then sink = sink + 1 end end,
	hullMove = function(x, y, z)
		from:SetUnpacked(x, y, z + 1)
		to:SetUnpacked(x + 13, y, z + 1)
		util.TraceHull(moveT)
		if not (out.StartSolid or out.Hit) then sink = sink + 1 end
	end,
	hullTiny = function(x, y, z) one:SetUnpacked(x, y, z + 40) util.TraceHull(tinyT) end,
	hullNoOut = function(x, y, z) one:SetUnpacked(x, y, z) local r = util.TraceHull(noOutT) if not (r.StartSolid or r.Hit) then sink = sink + 1 end end
}

local order = {"noop", "ptcont", "inworld", "fieldwr", "lineTiny", "lineFloor", "hullStay", "hullMove", "hullTiny", "hullNoOut"}
local samples = {}

for _, name in ipairs(order) do samples[name] = {} end

local function run(f, n)
	local t0 = SysTime()

	for i = 1, n do
		local p = pts[(i - 1) % np + 1]
		f(p[1], p[2], p[3])
	end

	return (SysTime() - t0) * 1e6 / n
end

for round = 1, ROUNDS + 1 do -- round 1 is the warm-up
	for _, name in ipairs(order) do
		local us = run(variants[name], N)

		if round > 1 then samples[name][#samples[name] + 1] = us end

		job:step()
	end
end

local res = {map = game.GetMap(), points = np, n = N, rounds = ROUNDS, us = {}}

for _, name in ipairs(order) do
	local s = samples[name]
	table.sort(s)
	res.us[name] = {median = math.Round(s[math.ceil(#s / 2)], 3), min = math.Round(s[1], 3), max = math.Round(s[#s], 3)}
end

-- Lua memory per call (the collector stopped): what one call leaves for the collector (the result Vectors HitPos, HitNormal, Normal, StartPos ... are new userdata at every trace)
res.kbPerCall = {}
collectgarbage("collect")

for _, name in ipairs({"noop", "ptcont", "lineTiny", "lineFloor", "hullStay", "hullMove", "hullNoOut"}) do
	collectgarbage("collect")
	collectgarbage("stop")
	local m0 = collectgarbage("count")
	run(variants[name], MEMN)
	local m1 = collectgarbage("count")
	collectgarbage("restart")
	res.kbPerCall[name] = math.Round((m1 - m0) * 1024 / MEMN, 1) -- bytes per call
end

collectgarbage("collect")

-- what the collector costs: hullStay with it running against stopped, interleaved
local gcOn, gcOff = {}, {}

for round = 1, ROUNDS do
	collectgarbage("collect")
	gcOn[#gcOn + 1] = run(variants.hullStay, N)
	job:step()
	collectgarbage("collect")
	collectgarbage("stop")
	gcOff[#gcOff + 1] = run(variants.hullStay, N)
	res.gcStoppedMB = math.Round(collectgarbage("count") / 1024, 0)
	collectgarbage("restart")
	collectgarbage("collect")
	job:step()
end

table.sort(gcOn)
table.sort(gcOff)
res.gc = {hullStay_gc_running_us = math.Round(gcOn[math.ceil(#gcOn / 2)], 3), hullStay_gc_stopped_us = math.Round(gcOff[math.ceil(#gcOff / 2)], 3)}
-- the interpreter against the compiled loop for the same hullStay (is the Lua around the engine call a cost at all?)
local jitOn, jitOff = {}, {}

for round = 1, ROUNDS do
	jitOn[#jitOn + 1] = run(variants.hullStay, N)
	job:step()
	jit.off()
	jitOff[#jitOff + 1] = run(variants.hullStay, N)
	jit.on()
	jit.flush()
	job:step()
end

table.sort(jitOn)
table.sort(jitOff)
res.jit = {hullStay_jit_us = math.Round(jitOn[math.ceil(#jitOn / 2)], 3), hullStay_interpreted_us = math.Round(jitOff[math.ceil(#jitOff / 2)], 3)}
res.sink = sink

return res
