-- MEM-1 the memory guards on gm_construct (lua/navmeshng/sv_navmem.lua), run with gmod-mcp lua_job, realm server (about 20 s).
--   1. the generator seeded by the shipped mesh: the estimate of NM.EstimateCells (surface / cell^2) within 10 % of the cells really sampled, and the Lua memory it took
--      (peak sampled every 256 cells and at every frame, steady after a full collection) under the bytes per cell the estimator uses (NM.PEAK_BYTES, NM.STEADY_BYTES): a change
--      that makes a cell heavier turns this red before it fills a client; everything is released at the end (less than 2 MB left);
--   2. the coarse mesh of sv_navprep with a memory cap of 1 MB (opt.memMB; the cap is not a convar any more, it follows jit.arch): refused before the flood, the message says what to do;
-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua") -- NavMeshNG.JobUtil.Host (hostconv)

local function check(cond, msg)
	if not cond then error("FAIL: " .. msg, 0) end
end

local NM = NavMeshNG.NavMem
check(NM, "NavMeshNG.NavMem is not loaded")
NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
local NG = NavMeshNG.NavGen
local out = {}

local function settle()
	collectgarbage("collect")
	collectgarbage("collect")
	return collectgarbage("count") * 1024
end

-- 1. the estimate and the bytes per cell
local surface, seeds = 0, {}
for i, a in ipairs(navmesh.GetAllNavAreas()) do
	surface = surface + a:GetSizeX() * a:GetSizeY()
	local c = a:GetCenter()
	seeds[i] = {c.x, c.y, c.z}
end
local est = NM.EstimateCells({surface = surface, cell = 13})
local base = settle()
local peak = base
local function poll()
	local c = collectgarbage("count") * 1024
	if c > peak then peak = c end
end
local G, R, L
-- fsigflake 2026-12-06 (battery of 2026-12-06: "a build took 266.9 bytes per cell at its peak, the estimator counts 260", green alone, 193 B): the peak above the settled start is NOT a
-- property of the build alone, it follows the size of the heap the build starts from. The collector starts its next cycle when the heap reaches twice what the last cycle left (gcpause
-- 200), so the build's garbage piles up to about the start heap before anything is freed. Measured on gm_construct (590 441 cells, 10 + 10 builds, the start heap enlarged with
-- strings kept alive): start 37 MB -> 193 B a cell (109 MB), 98 MB -> 293 B, 158 MB -> 395 B, 238 MB -> 533 B; the same builds with gcpause 120: 154 to 215 B, with gcpause 110: 138 to
-- 160 B, whatever the start. The jobs before this one in a battery leave a bigger start heap (caches, tables of the addon): 267 B is what a start heap of about 80 MB gives (read off these figures, not measured in the battery). The measure is made under gcpause 110
-- (put back at once, whatever happens), so that it reads the build and not the heap it started from; the limits NM.PEAK_BYTES / STEADY_BYTES are unchanged. The estimator itself,
-- which counts no start heap, is the owner's decision.
out.startHeapMB = math.Round(base / 1048576, 1)
local pause0 = collectgarbage("setpause", 110)
local W = NG.TraceWorld({})
local opt = {tick = function() poll() job:step() end}
local okBuild, errBuild = pcall(function()
	G = NG.Sample(W, seeds, opt)
	poll()
	R = NG.Rectangles(G, opt)
	poll()
	L = NG.Links(G, R, {})
	poll()
end)
collectgarbage("setpause", pause0)
assert(okBuild, errBuild)
local held = settle() - base
local cells = G.count
G, R, L, W = nil, nil, nil, nil
local left = settle() - base
out.cells, out.estimate = cells, est
out.peakBytesPerCell, out.steadyBytesPerCell = math.Round((peak - base) / cells, 1), math.Round(held / cells, 1)
out.leftMB = math.Round(left / 1048576, 2)
check(math.abs(est - cells) <= cells * 0.1, "the estimate " .. est .. " is more than 10 % off the " .. cells .. " cells sampled")
check(out.peakBytesPerCell <= NM.PEAK_BYTES, "a build took " .. out.peakBytesPerCell .. " bytes per cell at its peak, the estimator counts " .. NM.PEAK_BYTES)
check(out.steadyBytesPerCell <= NM.STEADY_BYTES, "a built mesh holds " .. out.steadyBytesPerCell .. " bytes per cell, the estimator counts " .. NM.STEADY_BYTES)
check(out.leftMB < 2, out.leftMB .. " MB left after the generator's structures were released")
job:step()

-- 2. the refusal of the coarse mesh
local ok, plan, why = pcall(NavMeshNG.NavPrep.PlanMesh, NG.TraceWorld({}), NavMeshNG.NavPrep.CollectSpec({}), {cell = 26, memMB = 1})
check(ok, "PlanMesh raised: " .. tostring(plan))
check(plan == nil, "the coarse mesh was built under a 1 MB cap")
check(tostring(why):find("64-bit", 1, true) and tostring(why):find("--grid", 1, true), "the refusal does not say what to do: " .. tostring(why))
out.refusal = string.sub(tostring(why), 1, 120)

NavMeshNG.JobUtil.HostRelease() -- after the last use of the host (a hand-made bot on a dedicated server; nothing when a player is there)
return {pass = true, facts = out}
