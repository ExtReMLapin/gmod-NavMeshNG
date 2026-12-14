-- NAV-CROUCHGATE measure (navcrouch2): how many sampled cells keep their body room only because the hull is tested AT the floor and not 1..3 u above it (every sweep of the generator
-- and of the gate starts 1 u above the floor, the area planes float up to the lift above it). Builds the cells like the gate (args.decomp, args.crouch) and counts, per margin m,
-- the standing cells that do not fit at floor + m and the crouch cells that do not fit low at floor + m. Lists the first args.list of them. No mesh is built or changed.
--   lua_job path=<worktree>\tools\navmesh\crouch_margin_job.lua timeout_s=600 clock=game
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local seeds = {}
for i, a in ipairs(navmesh.GetAllNavAreas()) do
	local c = a:GetCenter()
	seeds[i] = {c.x, c.y, c.z}
end
local W = NG.TraceWorld({})
local G = NG.Sample(W, seeds, {tick = function() job:step() end, crouch = A.crouch ~= false})
local out = {cells = G.count, crouchCells = G.crouchCells}
local margins = {0.5, 1, 2, 3}
local std, low, listed = {}, {}, {}
for _, m in ipairs(margins) do std[m], low[m] = 0, 0 end
for c = 1, G.count do
	local x, y, z = G.ix[c] * G.cell + (G.ox[c] or 0), G.iy[c] * G.cell + (G.oy[c] or 0), G.zv[c]
	local isLow = G.cr[c]
	for _, m in ipairs(margins) do
		local ok = isLow and W.fitsLow(x, y, z + m) or (not isLow and W.fits(x, y, z + m))
		if not ok then
			if isLow then low[m] = low[m] + 1 else std[m] = std[m] + 1 end
			if m == 1 and #listed < (A.list or 30) then listed[#listed + 1] = string.format("%s %.0f,%.0f,%.1f", isLow and "low" or "std", x, y, z) end
		end
	end
	if c % 20000 == 0 then job:step() end
end
out.std_cells_lost, out.crouch_cells_lost, out.listed = std, low, listed
return out
