-- MEM-1: a memory reduction of the generator must not change the mesh it makes (the owner's rule: refused unless STRICTLY identical). This job builds the mesh twice on the
-- same seeds and compares everything: the cells (DirsHash and every cell), the rectangles (every field), the links (adjacency and clearance) and the CORNERS of every
-- area as NG.ToNavMesh would make them (bounds, corner heights, snap and lift on the real world), with no rounding.
--   1. load the OLD generator into NavMeshNG.NavGen first: lua_exec_file {realm: server, path: <a copy of sv_navgen.lua from git, e.g. git show 5d0c8f3:...>}
--   2. lua_job path=<worktree>\tools\navmesh\mem_identity_job.lua args={decomps = {"greedy", "best"}}
-- The new generator is the worktree's lua/navmeshng/navgen/sv_navgen.lua (included here). Seeds: the centres of the loaded mesh (as the gate). Returns per decomposition the counts
-- of each and the number of differences (0 everywhere = identical).
local A = (job and job.args) or {}
local OLD = NavMeshNG.NavGen
assert(OLD and not OLD.CellOrder, "load the OLD sv_navgen.lua first (it has no NG.CellOrder)")
NavMeshNG.NavGen = nil
NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
local NEW = NavMeshNG.NavGen
assert(NEW and NEW.CellOrder, "the new generator was not included")

local seeds = {}
for i, a in ipairs(navmesh.GetAllNavAreas()) do local c = a:GetCenter() seeds[i] = {c.x, c.y, c.z} end

local function build(NG, decomp)
	local W = NG.TraceWorld({})
	local opt = {decomp = decomp, tick = function() job:step() end}
	local G = NG.Sample(W, seeds, opt)
	job:step()
	local R = NG.Rectangles(G, opt)
	job:step()
	local L = NG.Links(G, R, {})
	job:step()
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	local corners = {}
	for i = 1, R.count do
		local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)
		local a, b, c, d = NG.CornerHeights(G, R, i, L)
		a, b, c, d = NG.SnapCorner(W, x0, y0, a), NG.SnapCorner(W, x1, y0, b), NG.SnapCorner(W, x1, y1, c), NG.SnapCorner(W, x0, y1, d)
		a, b, c, d = NG.LiftCorners(W, x0, y0, x1, y1, a, b, c, d, {})
		corners[i] = {x0, y0, x1, y1, a, b, c, d, keep[i] and 1 or 0}
		if i % 200 == 0 then job:step() end
	end
	return {G = G, R = R, L = L, corners = corners, hash = NG.DirsHash(G)}
end

local out = {map = game.GetMap(), seeds = #seeds}
for _, decomp in ipairs(A.decomps or {"greedy"}) do
	local o = build(OLD, decomp)
	collectgarbage()
	local n = build(NEW, decomp)
	local r = {cellsOld = o.G.count, cellsNew = n.G.count, hashOld = o.hash, hashNew = n.hash, rectsOld = o.R.count, rectsNew = n.R.count, diffs = 0, samples = {}}
	local function diff(what)
		r.diffs = r.diffs + 1
		if #r.samples < 8 then r.samples[#r.samples + 1] = what end
	end
	if o.G.count == n.G.count then
		for c = 1, o.G.count do
			if o.G.ix[c] ~= n.G.ix[c] or o.G.iy[c] ~= n.G.iy[c] or o.G.zv[c] ~= n.G.zv[c] or o.G.dirs[c] ~= n.G.dirs[c] or o.R.id[c] ~= n.R.id[c] then diff("cell " .. c) end
		end
	else
		diff("cell count")
	end
	if o.R.count == n.R.count then
		for i = 1, o.R.count do
			for _, f in ipairs({"x0", "y0", "x1", "y1", "z", "zf", "gx", "gy"}) do
				if o.R[f][i] ~= n.R[f][i] then diff("rect " .. i .. " " .. f) end
			end
			for k = 1, 9 do
				if o.corners[i][k] ~= n.corners[i][k] then diff("corner " .. i .. " #" .. k) end
			end
			for b in pairs(o.L.adj[i]) do
				if not n.L.adj[i][b] then diff("link " .. i .. "-" .. b .. " lost") end
				if o.L.clear[i][b] ~= n.L.clear[i][b] or o.L.lo[i][b] ~= n.L.lo[i][b] or o.L.hi[i][b] ~= n.L.hi[i][b] then diff("clearance " .. i .. "-" .. b) end
			end
			for b in pairs(n.L.adj[i]) do
				if not o.L.adj[i][b] then diff("link " .. i .. "-" .. b .. " new") end
			end
			if i % 500 == 0 then job:step() end
		end
	else
		diff("rect count")
	end
	r.identical = r.diffs == 0
	out[decomp] = r
	o, n = nil, nil
	collectgarbage()
end
NavMeshNG.NavGen = NEW
return out
