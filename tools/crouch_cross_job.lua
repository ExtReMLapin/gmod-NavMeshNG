-- NM-11 diagnosis: the gate's cross_fail (links whose portal sweep hits world solid) with and without navmeshng_navgen_crouch: lists the failing pairs of the Lua mesh built like the gate
-- (greedy decomposition, seeds = the centres of the loaded mesh). args.crouch = false/true. Gives the shipped mesh back at the end.
--   lua_job path=<worktree>\tools\navmesh\crouch_cross_job.lua timeout_s=600 clock=game
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local MASK, HALF, UP = MASK_NPCSOLID_BRUSHONLY, 13, Vector(0, 0, 1)
local trH = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72)}
local trLow = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, NG.CROUCH_HEIGHT)}
local out = {}

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)
	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
	local opt = {tick = function() job:step() end, crouch = A.crouch ~= false, decomp = A.decomp}
	local W = NG.TraceWorld({})
	local G = NG.Sample(W, seeds, opt)
	local R = NG.Rectangles(G, opt)
	local L = NG.Links(G, R, {})
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W})
	job:frames(3)
	local list = {}
	local function sweep(a, b, low)
		local tr = low and trLow or trH
		tr.start, tr.endpos = a + UP, b + UP
		local t = util.TraceHull(tr)
		out.lastHit = t
		return t.StartSolid or t.Hit, t.StartSolid
	end
	local function isCrouch(a) return bit.band(a:GetAttributes(), 1) ~= 0 end
	local nCrouch = 0
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		if isCrouch(a) then nCrouch = nCrouch + 1 end
		for _, b in ipairs(a:GetAdjacentAreas()) do
			local pB = b:GetClosestPointOnArea(c)
			local pA = a:GetClosestPointOnArea(pB)
			local low = isCrouch(a) or isCrouch(b)
			local hit, startSolid = sweep(pA, pB, low)
			if hit then
				local ht = out.lastHit
				local cl = util.TraceLine({start = ht.HitPos + Vector(0, 0, 1), endpos = ht.HitPos + Vector(0, 0, 200), mask = MASK})
				local cl2 = util.TraceLine({start = pA + Vector(0, 0, 1), endpos = pA + Vector(0, 0, 200), mask = MASK})
				local cl3 = util.TraceLine({start = pB + Vector(0, 0, 1), endpos = pB + Vector(0, 0, 200), mask = MASK})
				list[#list + 1] = string.format("pA %d,%d,%d pB %d,%d,%d hit %d,%d,%d frac %.2f ceilAtHit %d ceilA %d ceilB %d", pA.x, pA.y, pA.z, pB.x, pB.y, pB.z, ht.HitPos.x, ht.HitPos.y, ht.HitPos.z, ht.Fraction, cl.HitPos.z - ht.HitPos.z, cl2.HitPos.z - pA.z, cl3.HitPos.z - pB.z)
				list[#list + 1] = string.format("a %d (%d,%d,%d) %s %dx%d -> b %d (%d,%d,%d) %s %dx%d  low=%s startSolid=%s",
					a:GetID(), c.x, c.y, c.z, isCrouch(a) and "CROUCH" or "stand", a:GetSizeX(), a:GetSizeY(),
					b:GetID(), b:GetCenter().x, b:GetCenter().y, b:GetCenter().z, isCrouch(b) and "CROUCH" or "stand", b:GetSizeX(), b:GetSizeY(), tostring(low), tostring(startSolid))
			end
		end
		if i % 100 == 0 then job:step() end
	end
	out.areas, out.crouch_areas, out.cross_fail, out.list = navmesh.GetNavAreaCount(), nCrouch, #list, list
end)
pcall(NavMeshNG.JobUtil.RestoreMesh)
if not ok then out.error = tostring(err) end
return out
