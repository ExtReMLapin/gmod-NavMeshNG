-- MICRO-BENCHMARK for A4 LuaJIT fix 2 ("one Vector call instead of three per point"): does writing the trace points with
-- Vector:SetUnpacked, or using ONE Vector as both start and endpos of a `fits` trace, make a trace cheaper than three field writes per point?
-- Variants of the `fits` trace (a hull trace where start == endpos), 100 000 traces each, interleaved over 5 rounds (the machine is shared: only the medians of
-- interleaved runs mean anything):
--   field   from.x, from.y, from.z = ...; to.x, to.y, to.z = ...      (what TraceWorld does now)
--   unpack  from:SetUnpacked(x, y, z); to:SetUnpacked(x, y, z)
--   one     ONE vector for start and endpos, three field writes
--   oneUnp  ONE vector, one SetUnpacked
-- and of the floor trace (TraceLine): field against SetUnpacked.
-- Run: lua_job path=<worktree>\tools\navmesh\trace_vector_bench_job.lua timeout_s=300  (server realm, any map; read-only). Returns microseconds per trace.
local N = (job and job.args and job.args.n) or 100000
local ROUNDS = (job and job.args and job.args.rounds) or 5
local mask = MASK_NPCSOLID_BRUSHONLY
local out = {}
local from, to, one = Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0)
local lineT = {start = from, endpos = to, mask = mask, output = out}
local hullT = {start = from, endpos = to, mask = mask, output = out, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
local oneT = {start = one, endpos = one, mask = mask, output = out, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
local hasUnpack = from.SetUnpacked ~= nil

local variants = {
	field = function(x, y, z)
		from.x, from.y, from.z = x, y, z
		to.x, to.y, to.z = x, y, z
		util.TraceHull(hullT)
	end,
	unpack = function(x, y, z)
		from:SetUnpacked(x, y, z)
		to:SetUnpacked(x, y, z)
		util.TraceHull(hullT)
	end,
	one = function(x, y, z)
		one.x, one.y, one.z = x, y, z
		util.TraceHull(oneT)
	end,
	oneUnp = function(x, y, z)
		one:SetUnpacked(x, y, z)
		util.TraceHull(oneT)
	end,
	lineField = function(x, y, z)
		from.x, from.y, from.z = x, y, z + 20
		to.x, to.y, to.z = x, y, z - 64
		util.TraceLine(lineT)
	end,
	lineUnpack = function(x, y, z)
		from:SetUnpacked(x, y, z + 20)
		to:SetUnpacked(x, y, z - 64)
		util.TraceLine(lineT)
	end
}

local order = {"field", "unpack", "one", "oneUnp", "lineField", "lineUnpack"}
local samples = {}
for _, name in ipairs(order) do samples[name] = {} end

for round = 1, ROUNDS + 1 do -- round 1 is the warm-up (compiled traces, caches), not kept
	for _, name in ipairs(order) do
		if hasUnpack or not name:find("npack") and name ~= "oneUnp" then
			local f = variants[name]
			local t0 = SysTime()

			for i = 1, N do
				f((i % 400) * 13 - 2600, ((i * 7) % 400) * 13 - 2600, 100)
			end

			local us = (SysTime() - t0) * 1e6 / N

			if round > 1 then samples[name][#samples[name] + 1] = us end
			job:step()
		end
	end
end

local res = {hasSetUnpacked = hasUnpack, n = N, rounds = ROUNDS}
for _, name in ipairs(order) do
	local s = samples[name]
	table.sort(s)
	res[name] = s[1] and {median_us = math.Round(s[math.ceil(#s / 2)], 3), min_us = math.Round(s[1], 3), max_us = math.Round(s[#s], 3)} or "skipped"
end
return res
