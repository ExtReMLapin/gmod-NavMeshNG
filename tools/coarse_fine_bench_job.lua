-- COARSE-TO-FINE SAMPLING BENCH (ng5 item 6; "estimate: half to a third of the traces on open maps", UNMEASURED).
-- A micro-benchmark BEFORE any code change: how many of the traces of the fine sampler could an inference from the coarse grid have saved, and how often would it have been WRONG?
-- It samples gm_construct (the seeds of the shipped mesh) with the normal generator, then treats the cells with both indices even as the coarse grid (26 u) and asks, for every other
-- fine position (ix, iy):
--   inferable   its two coarse neighbours on the axis (odd, even / even, odd) or its four coarse corners (odd, odd) all exist, with the same floor within 1 u: the fine cell would be CREATED
--               without its floor and `fits` traces (the hull at the in-between point is covered by the union of the two end hulls: A4 fix 1's argument; the floor under it is not)
--   wrong       an inferable position whose real cell does not exist (a thin wall or a hole between two floors that agree), or whose real floor differs from the coarse ones by more than 1 u
--               (a bump of a few units: invisible to the `fits` hull that starts at the step height, 18 u)
-- Every other fine position keeps its two traces. The gain is (inferable positions x 2 traces) / (all traces of the build). The rule of the batch: implement the sampler change ONLY
-- when the gain is >= 20 % and `wrong` is 0 (the mesh would be identical, so the gate result is). args.map is not read: it measures the map that is loaded.
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end

local seeds = {}
for i, a in ipairs(navmesh.GetAllNavAreas()) do
	local c = a:GetCenter()
	seeds[i] = {c.x, c.y, c.z}
end

local W = NG.TraceWorld({})
local G = NG.Sample(W, seeds, {tick = function() job:step() end})
local out = {cells = G.count, traces = W.traces, floorTraces = W.floorTraces, fitsTraces = W.fitsTraces, sweepTraces = W.sweepTraces}

local function floorsAt(ix, iy)
	local list, c = {}, G.col[NG.Key(ix, iy)]
	while c do list[#list + 1] = G.zv[c] c = G.nxt[c] end
	return list
end

-- the cell of column (ix, iy) closest to z within one cell layer
local function nearZ(ix, iy, z)
	local c = NG.Find(G, ix, iy, z)
	return c and G.zv[c] or nil
end

local function same(a, b) return a ~= nil and b ~= nil and math.abs(a - b) <= 1 end

local inferable, wrongMissing, wrongHeight, fine, n = 0, 0, 0, 0, 0
local seenKey = {}

-- every fine position that has a cell, or sits between two coarse cells that agree
for c = 1, G.count do
	local ix, iy, z = G.ix[c], G.iy[c], G.zv[c]
	local oddX, oddY = ix % 2 ~= 0, iy % 2 ~= 0

	if oddX or oddY then
		fine = fine + 1
		local ok, zExp
		if oddX and not oddY then
			local a, b = nearZ(ix - 1, iy, z), nearZ(ix + 1, iy, z)
			ok = same(a, b) and same(a, z) or (a ~= nil and b ~= nil and same(a, b))
			zExp = a
		elseif oddY and not oddX then
			local a, b = nearZ(ix, iy - 1, z), nearZ(ix, iy + 1, z)
			ok = same(a, b) and same(a, z) or (a ~= nil and b ~= nil and same(a, b))
			zExp = a
		else
			local a, b, d, e = nearZ(ix - 1, iy - 1, z), nearZ(ix + 1, iy - 1, z), nearZ(ix - 1, iy + 1, z), nearZ(ix + 1, iy + 1, z)
			ok = a ~= nil and same(a, b) and same(a, d) and same(a, e)
			zExp = a
		end
		if ok then
			inferable = inferable + 1
			if not same(zExp, z) then wrongHeight = wrongHeight + 1 end
		end
	end
	n = n + 1
	if n % 4000 == 0 then job:step() end
end
out.fineCells, out.inferable = fine, inferable
out.wrongHeight = wrongHeight

-- the other kind of wrong: a position between two agreeing coarse cells (on an axis) that has NO cell in the real mesh
for c = 1, G.count do
	local ix, iy, z = G.ix[c], G.iy[c], G.zv[c]
	if ix % 2 == 0 and iy % 2 == 0 then
		for _, d in ipairs({{1, 0}, {0, 1}}) do
			local c2 = NG.Find(G, ix + 2 * d[1], iy + 2 * d[2], z)
			if c2 and same(G.zv[c2], z) and NG.Find(G, ix + d[1], iy + d[2], z) == nil then wrongMissing = wrongMissing + 1 end
		end
	end
	n = n + 1
	if n % 4000 == 0 then job:step() end
end
out.wrongMissing = wrongMissing
out.savedTraces = inferable * 2
out.gainShare = math.Round(out.savedTraces / out.traces, 4)
out.verdict = (out.gainShare >= 0.2 and wrongHeight == 0 and wrongMissing == 0) and "IMPLEMENT (>= 20 % and identical)" or "SKIP (needs >= 20 % fewer traces and no wrong inference)"
return out
