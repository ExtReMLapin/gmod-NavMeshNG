-- sample_order_job.lua (NAVSPEED1, MEASURE ONLY; builds nothing in the game, the loaded mesh is not touched).
-- Does the order of the seeds change the sampled cells? It matters for any plan that splits the sampling between processes (each takes some of the seeds, the cells are merged
-- afterwards): the merge is exact only if a cell set does not depend on which seed reached which cell first. The flood is run twice with the product's options and seeds
-- (NP.CollectSpec + NG.BuildSeeds + the options of NP.PlanOptions): in the normal order and with the seeds REVERSED (a different breadth-first order, the same fixed point if the rules are
-- order free). The two cell sets are compared: cells in one only, cells whose floor height differs by more than 0.5 u, cells whose move bits (`dirs`) differ, nudged cells.
-- Run: lua_job path=<worktree>\tools\navmesh\sample_order_job.lua clock="game" timeout_s=900 async=true  (about 2 x the sampling time, 60 s on gm_lakeview)
-- Research read: 3.2; sv_navgen.lua NG.Sample (flood, find, tryNudge) (snapshot format).
local A = job.args or {}
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
local out = {map = game.GetMap()}
local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities")})
local spec = NP.CollectSpec({})
local po = NP.PlanOptions({cell = 13}, {links = true})
local gopt = {cell = 13, rise = po.rise, nudge = po.nudge, stepSweep = po.stepSweep, crouch = po.crouch, water = po.water, tick = function() job:step() end}
local t0 = SysTime()
local seeds = NG.BuildSeeds(W, spec, {cell = 13, yield = function() job:step() end})
out.seeds, out.seedSeconds = #seeds, math.Round(SysTime() - t0, 1)
t0 = SysTime()
local G1 = NG.Sample(W, seeds, gopt)
out.seconds1, out.cells1 = math.Round(SysTime() - t0, 1), G1.count
local rev = {}

for i = #seeds, 1, -1 do rev[#rev + 1] = seeds[i] end

t0 = SysTime()
local G2 = NG.Sample(W, rev, gopt)
out.seconds2, out.cells2 = math.Round(SysTime() - t0, 1), G2.count

local function findIn(G, ix, iy, z)
	local c = G.col[NG.Key(ix, iy)]

	while c do
		if math.abs(G.zv[c] - z) <= 1 then return c end
		c = G.nxt[c]
	end

	return nil
end

local only1, zdiff, dirsdiff, matched, nudgeDiff = 0, 0, 0, 0, 0
local ex = {}

for c = 1, G1.count do
	local ix, iy, z = G1.ix[c], G1.iy[c], G1.zv[c]
	local d = findIn(G2, ix, iy, z)

	if d == nil then
		only1 = only1 + 1
		if #ex < 6 then ex[#ex + 1] = string.format("only in the normal order: cell %d,%d z %.1f", ix, iy, z) end
	else
		matched = matched + 1

		if math.abs(G2.zv[d] - z) > 0.5 then zdiff = zdiff + 1 end
		if G1.dirs[c] ~= G2.dirs[d] then dirsdiff = dirsdiff + 1 if #ex < 6 then ex[#ex + 1] = string.format("moves differ at %d,%d z %.1f: %d against %d", ix, iy, z, G1.dirs[c], G2.dirs[d]) end end
		if G1.ox and G2.ox and (((G1.ox[c] or 0) ~= (G2.ox[d] or 0)) or ((G1.oy[c] or 0) ~= (G2.oy[d] or 0))) then nudgeDiff = nudgeDiff + 1 end
	end

	if c % 20000 == 0 then job:step() end
end

out.matched, out.onlyNormal, out.onlyReversed = matched, only1, G2.count - matched
out.heightDiffOver05 = zdiff
out.movesDiffer = dirsdiff
out.nudgeDiffer = nudgeDiff
out.examples = ex
out.pctCellsEqual = math.Round(matched * 100 / math.max(G1.count, 1), 3)

return out
