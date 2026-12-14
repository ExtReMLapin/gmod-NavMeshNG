-- decomp_bench_job.lua (NAVDECOMP1, MEASURE ONLY): the time and the memory of each decomposition on the SAME sampled cells. The plan of the product path is built once (NP.PlanMesh, like
-- strips_plan_job.lua: the fine 13 u grid, the command's own options), then NG.Rectangles(G, {decomp = ...}) runs on its cells for each decomposition, three times, and the job records
-- the wall seconds of the cover alone (the best of the three: other servers share the CPU), the number of rectangles and the growth of the Lua memory. Nothing is created in the game,
-- nothing is written to maps/.
--   lua_job {path = "<worktree>\\tools\\navmesh\\decomp_bench_job.lua", clock = "game", timeout_s = 900, args = {decomps = {"best", "largest"}, repeats = 3}}

local A = job.args or {}
local NP, NG = NavMeshNG.NavPrep, NavMeshNG.NavGen

if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end

local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities")})
local spec = NP.CollectSpec({})
local po = NP.PlanOptions({cell = A.cell or 13, tick = function() job:step() end}, {links = true})
local plan, why = NP.PlanMesh(W, spec, po)

if not plan then return {error = tostring(why)} end

local G = plan.G
local out = {map = game.GetMap(), cells = G.count, runs = {}}

for _, name in ipairs(A.decomps or {"best", "largest"}) do
	local best, rects, grow

	for rep = 1, A.repeats or 3 do
		collectgarbage()
		collectgarbage()
		local m0 = collectgarbage("count")
		local t0 = SysTime()
		local R = NG.Rectangles(G, {decomp = name}) -- no yield: the cover is timed in one piece
		local secs = SysTime() - t0
		local m1 = collectgarbage("count")

		if best == nil or secs < best then best = secs end

		rects, grow = R.count, (m1 - m0) / 1024
		job:frames(2)
	end

	out.runs[#out.runs + 1] = {decomp = name, rects = rects, seconds_best = best, memory_growth_mb_after_cover = grow}
end

return out
