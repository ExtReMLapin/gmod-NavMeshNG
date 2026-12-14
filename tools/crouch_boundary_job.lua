-- NAV-CROUCHGATE diagnosis (navcrouch2, 2026-12-13): builds the mesh like the gate (args.decomp, args.crouch) and, for every link whose portal sweep (gate rule) hits the world, prints both
-- areas with their four corners next to the REAL floor under each corner (W.floor) and the free height over the real floor at the corners and at the centre; then, for every area within
-- args.near (x,y,r) of a point, the same. Gives the shipped mesh back at the end.
--   lua_job path=<worktree>\tools\navmesh\crouch_boundary_job.lua timeout_s=600 clock=game args={"decomp":"best"}
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local MASK, HALF, UP = MASK_NPCSOLID_BRUSHONLY, 13, Vector(0, 0, 1)
local trH = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72)}
local trLow = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, NG.CROUCH_HEIGHT)}
local out = {}
local function isCrouch(a) return bit.band(a:GetAttributes(), 1) ~= 0 end
local function floorAt(x, y, z)
	local t = util.TraceLine({start = Vector(x, y, z + 30), endpos = Vector(x, y, z - 60), mask = MASK})
	if not t.Hit or t.StartSolid then return nil end
	local c = util.TraceLine({start = t.HitPos + UP, endpos = t.HitPos + Vector(0, 0, 200), mask = MASK})
	return t.HitPos.z, c.HitPos.z - t.HitPos.z
end
local function describe(a)
	local s = string.format("area %d %s %dx%d attr %d", a:GetID(), isCrouch(a) and "CROUCH" or "stand", a:GetSizeX(), a:GetSizeY(), a:GetAttributes())
	for k = 0, 3 do
		local c = a:GetCorner(k)
		local dx = (k == 0 or k == 3) and 0.5 or -0.5
		local dy = (k == 0 or k == 1) and 0.5 or -0.5
		local f, gap = floorAt(c.x + dx, c.y + dy, c.z)
		s = s .. string.format(" | c%d (%.0f,%.0f,%.1f) floor %s gap %s", k, c.x, c.y, c.z, f and string.format("%.1f", f) or "-", gap and string.format("%.1f", gap) or "-")
	end
	local c = a:GetCenter()
	local f, gap = floorAt(c.x, c.y, c.z)
	return s .. string.format(" | centre (%.0f,%.0f,%.1f) floor %s gap %s", c.x, c.y, c.z, f and string.format("%.1f", f) or "-", gap and string.format("%.1f", gap) or "-")
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)
	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
	local opt = {tick = function() job:step() end, crouch = A.crouch ~= false, decomp = A.decomp}
	local W = NG.TraceWorld({headroom = A.headroom})
	local G = NG.Sample(W, seeds, opt)
	local R = NG.Rectangles(G, opt)
	local L = NG.Links(G, R, {})
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W})
	job:frames(3)
	local list, seen = {}, {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		for _, b in ipairs(a:GetAdjacentAreas()) do
			local pB = b:GetClosestPointOnArea(c)
			local pA = a:GetClosestPointOnArea(pB)
			local low = isCrouch(a) or isCrouch(b)
			local tr = low and trLow or trH
			tr.start, tr.endpos = pA + UP, pB + UP
			local t = util.TraceHull(tr)
			if t.StartSolid or t.Hit then
				list[#list + 1] = string.format("FAIL pA %.1f,%.1f,%.1f pB %.1f,%.1f,%.1f low=%s frac %.2f startSolid %s hit %.1f,%.1f,%.1f", pA.x, pA.y, pA.z, pB.x, pB.y, pB.z, tostring(low), t.Fraction, tostring(t.StartSolid), t.HitPos.x, t.HitPos.y, t.HitPos.z)
				for _, q in ipairs({a, b}) do
					if not seen[q:GetID()] then seen[q:GetID()] = true list[#list + 1] = "   " .. describe(q) end
				end
			end
		end
		if i % 100 == 0 then job:step() end
	end
	if A.near then
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			local c = a:GetCenter()
			if math.abs(c.x - A.near[1]) < A.near[3] and math.abs(c.y - A.near[2]) < A.near[3] and not seen[a:GetID()] then
				list[#list + 1] = "NEAR " .. describe(a)
			end
		end
	end
	out.areas, out.list = navmesh.GetNavAreaCount(), list
end)
pcall(NavMeshNG.JobUtil.RestoreMesh)
if not ok then out.error = tostring(err) end
return out
