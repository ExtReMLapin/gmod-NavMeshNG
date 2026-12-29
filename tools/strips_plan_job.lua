-- strips_plan_job.lua (NAVSOTA1 R1, MEASURE ONLY): build the plan of the product path (the same options as `navmeshng_nav_prepare generate replace`: fine 13 u grid, seeds from the
-- spawns + ground nodes + lattice + BSP floor, decomp best + EdgeRows + MergeFlat + Keep ...), create NOTHING (no area, no file in maps/), keep the plan in the global
-- STRIPS_PLAN (G, R, L, keep, W) for strips_cuts_job.lua, and dump the sampled cells and the rectangles to data/navmeshng_strips/<map>_<tag>.dat for tools/strips_census.py.
--
-- Run (a srcds in benchmark mode, the worktree mounted through tools/merged_mount.py):
--   lua_job {path = "<worktree>\\tools\\navmesh\\strips_plan_job.lua", clock = "game", timeout_s = 900, args = {tag = "best", cell = 13}}
-- args: reuse (dump the plan of the last run, no new sampling), tag (file name suffix, default "best"), cell (13), decomp (nil = the convar), entities (nil = the convar navmeshng_navgen_entities), dump (false = no file), seed ("spawns" default, or "mesh" = the centres of the areas loaded now), seeds_file (a data/ file of seeds, see below).
-- Result: counts and the time. File format (little endian, written with the File API):
--   "GSTR" magic (4 bytes), long version (1), long cell, long cells, long rects, long map z-offset 0 (reserved)
--   per cell:  short ix, short iy, float z, byte dirs, long rect id (0 = none)
--   per rect:  short x0, y0, x1, y1 (cell indices, inclusive), float z (mean), float gx, float gy (height change per cell), byte keep (1 = kept by NG.Keep and not dropped as a sliver)
-- Research read: (R1) (whole).

local A = job.args or {}
local TAG = A.tag or "best"
local CELL = A.cell or 13
local NP = NavMeshNG.NavPrep
local NG = NavMeshNG.NavGen

if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
RunString(file.Read("tools/navgen_dev.lua", "MOD"), "tools/navgen_dev.lua") -- NG.Connectivity

local entities = A.entities

if entities == nil then entities = NavMeshNG.Cvar("navmeshng_navgen_entities") end

local W = NG.TraceWorld({entities = entities})
local plan, why, t0
local spec

if A.reuse and STRIPS_PLAN then
	-- args.reuse: dump the plan kept in the global STRIPS_PLAN by an earlier run (no new sampling)
elseif A.seeds_file then
	-- args.seeds_file: data/<file> = {seeds = [[x, y, z], ...], surface = u^2}: the seeds of `seed=mesh` taken from a mesh read OFFLINE (the engine's .nav of the map), the loaded mesh is not touched
	local t = util.JSONToTable(file.Read(A.seeds_file, "DATA"))
	spec = {seeds = t.seeds, surface = t.surface, doors = NP.DoorBoxes()}
elseif A.seed == "mesh" then
	local seeds, surface = NP.MeshSeeds()
	spec = {seeds = seeds, surface = surface, doors = NP.DoorBoxes()}
else
	spec = NP.CollectSpec({})
end

local popt = {cell = CELL, decomp = A.decomp, tick = function() job:step() end}

for k, v in pairs(A.opts or {}) do popt[k] = v end -- NAVDECOMP1: args.opts = {edgeRows = false, mergeFlat = false, ...} overrides a PlanOptions field

local po = NP.PlanOptions(popt, {links = true})
t0 = SysTime()

if A.reuse and STRIPS_PLAN then
	plan, W = STRIPS_PLAN, STRIPS_W
else
	plan, why = NP.PlanMesh(W, spec, po)
end

if not plan then return {error = tostring(why)} end

local G, R = plan.G, plan.R
local secs = SysTime() - t0
STRIPS_PLAN, STRIPS_W = plan, W
local res = {map = game.GetMap(), tag = TAG, seconds = secs, cell = G.cell, cells = G.count, rects = R.count, kept = plan.stats.kept, decomp = po.decomp, entities = entities,
	traces = W.traces, quality = plan.stats.quality and {rectsBefore = plan.stats.quality.rectsBefore, rectsAfter = plan.stats.quality.rectsAfter, rows = plan.stats.quality.rows, merged = plan.stats.quality.merged, slivers = plan.stats.quality.slivers} or nil}

-- NAVDECOMP1: the connectivity of the plan (the share of the cells in the main strongly connected part: the walks start there) and the links
local C = NG.Connectivity(G, R, plan.L, plan.keep)

res.scc_cell_share, res.scc_rect_share = math.Round(C.fractionCells, 4), math.Round(C.fractionRects, 4)

if A.dump == false then return res end

file.CreateDir("navmeshng_strips")
local name = string.format("navmeshng_strips/%s_%s.dat", game.GetMap(), TAG)
local f = file.Open(name, "wb", "DATA")

if not f then return {error = "cannot open " .. name} end

f:Write("GSTR")
f:WriteLong(1)
f:WriteLong(G.cell)
f:WriteLong(G.count)
f:WriteLong(R.count)
f:WriteLong(0)
local ix, iy, zv, dirs, id = G.ix, G.iy, G.zv, G.dirs, R.id

for c = 1, G.count do
	f:WriteShort(ix[c])
	f:WriteShort(iy[c])
	f:WriteFloat(zv[c])
	f:WriteByte(dirs[c])
	f:WriteLong(id[c] or 0)

	if c % 4000 == 0 then job:step() end
end

for r = 1, R.count do
	f:WriteShort(R.x0[r])
	f:WriteShort(R.y0[r])
	f:WriteShort(R.x1[r])
	f:WriteShort(R.y1[r])
	f:WriteFloat(R.z[r])
	f:WriteFloat(R.gx[r] or 0)
	f:WriteFloat(R.gy[r] or 0)
	f:WriteByte(plan.keep[r] and 1 or 0)
end

f:Close()
res.file = name
res.bytes = file.Size(name, "DATA")
res.dump_seconds = SysTime() - t0 - secs

return res
