-- ISLAND PROBE (NG2): why does a part of the Lua mesh that the main part cannot reach stay apart? Builds the mesh like navgen_build_job.lua (same seeds, with the drop
-- links), takes the `parts` biggest strongly connected parts outside the main one and, for every boundary cell of each (a cell with a move bit missing), walks the same tests as
-- NG.DropLinks in the same order and counts where it stops: the verdict says which rule keeps the part apart (the body does not fit one cell out, no floor lower, no landing cell,
-- a wall in the fall...). Read-only. Run: lua_job path=<worktree>\tools\navmesh\island_probe_job.lua args={parts=8, dropMin=40, dropMax=200} slice_ms=40 timeout_s=600
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
RunString(file.Read("tools/navgen_dev.lua", "MOD"), "tools/navgen_dev.lua") -- NG.Connectivity
local A = (job and job.args) or {}
local band = bit.band
local DX, DY, BIT = {1, -1, 0, 0}, {0, 0, 1, -1}, {1, 2, 4, 8}
local W = NG.TraceWorld()
local seeds = A.seeds
if not seeds then
	seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do local c = a:GetCenter() seeds[i] = {c.x, c.y, c.z} end
end
local G = NG.Sample(W, seeds, {tick = function() job:step() end})
local R = NG.Rectangles(G)
local L = NG.Links(G, R)
NG.DropLinks(W, G, R, L, {dropMin = A.dropMin, dropMax = A.dropMax})
local C = NG.Connectivity(G, R, L)
local dropMin, dropMax = A.dropMin or 40, A.dropMax or 200
local out = {parts = {}}

for pi = 1, math.min(A.parts or 8, #C.outside) do
	local o = C.outside[pi]
	local why = {}
	local function count(k) why[k] = (why[k] or 0) + 1 end
	local boundary = 0
	for c = 1, G.count do
		local r = R.id[c]
		if r and C.scc[r] == o.id then
			local cx, cy, z = G.ix[c], G.iy[c], G.zv[c]
			for d = 1, 4 do
				if band(G.dirs[c], BIT[d]) == 0 then
					boundary = boundary + 1
					local nx, ny, fx, fy = cx + DX[d], cy + DY[d], cx + 2 * DX[d], cy + 2 * DY[d]
					if NG.Find(G, nx, ny, z) or NG.Find(G, fx, fy, z) then
						count("a cell exists one or two out at this height (another floor of the part, a step the sweep refused)")
					elseif not W.fits(nx * G.cell, ny * G.cell, z) then
						count("body does not fit one cell out (a wall)")
					elseif not W.fits(fx * G.cell, fy * G.cell, z) then
						count("body does not fit two cells out")
					else
						local wx, wy = fx * G.cell, fy * G.cell
						local fz = W.floor(wx, wy, z - dropMin - 20) or W.floor(wx, wy, z - dropMax + 64)
						if fz == nil then
							count("no floor 40..200 below two cells out (void, deeper than 200, or a steep floor)")
						elseif z - fz < dropMin or z - fz > dropMax then
							count("floor found but " .. (z - fz < dropMin and "less than 40" or "more than 200") .. " below")
						else
							local lc = NG.Find(G, fx, fy, fz)
							if not lc then count("floor below but no sampled cell there (the body does not fit down there, or nobody seeded it)")
							elseif not R.id[lc] then count("landing cell has no rectangle")
							elseif R.id[lc] == r then count("lands on the same rectangle")
							elseif C.scc[R.id[lc]] == o.id then count("lands in the same part")
							elseif not W.sweep(wx, wy, z, wx, wy, fz) then count("the fall is blocked (a ceiling or ledge below)")
							else count(L.drop[r][R.id[lc]] and "already has a drop link" or "DROP POSSIBLE (not recorded?)") end
						end
					end
				end
			end
		end
		if c % 4096 == 0 then job:step() end
	end
	out.parts[pi] = {part = string.format("%s %d rects %d cells at %.0f,%.0f,%.0f", o.kind, o.rects, o.cells, o.x, o.y, o.z), boundaryMoves = boundary, why = why}
end
return out
