-- NAVMESH POST-PROCESS (navmesh research, question 2c): a cleanup pass in Lua on the LOADED mesh, in memory (it never saves unless
-- args.save = true, which calls navmesh.Save() and writes garrysmod/maps/<map>.nav: never do that on the owner's game folder).
-- Concepts only (no code from any clone). Server realm. Each step is optional (args.steps, default all but "cut"):
--   "unusable"  remove areas where the soldier hull (26x26, 18..72, world only) fits neither at the center nor at any corner (moved 13 u in)
--   "oneway"    add the missing reverse link of a one-way link when the height change is under the step height and a hull sweep is free
--   "missing"   connect two areas that touch (an edge point of A has B 14 u outside, same height within the step) when the hull sweep is free
--   "cut"       remove a link whose crossing (portal to portal) hull sweep hits world solid AND whose height change is under the step
--               (a link through a wall); off by default: stairs and lips can look like that
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\postprocess.lua args={steps={"unusable","oneway","missing"}}
-- Returns the counts of each change and the time. Run analyse.lua after it to measure.
local A = (job and job.args) or {}
local HALF, HEIGHT, STEP = 13, 72, 18
local MASK = MASK_NPCSOLID_BRUSHONLY
local UP = Vector(0, 0, 1)
local steps = {}

for _, s in ipairs(A.steps or {"unusable", "oneway", "missing"}) do
	steps[s] = true
end

local trH = {mask = MASK, mins = Vector(-HALF, -HALF, STEP), maxs = Vector(HALF, HALF, HEIGHT)}

local function hullAt(p)
	trH.start, trH.endpos = p, p
	local tr = util.TraceHull(trH)
	return tr.StartSolid or tr.Hit
end

local function sweepFree(a, b)
	trH.start, trH.endpos = a + UP, b + UP
	local tr = util.TraceHull(trH)
	return not (tr.StartSolid or tr.Hit)
end

local function step()
	if job then job:step() end
end

local out = {areas_before = navmesh.GetNavAreaCount(), removed = 0, reverse_added = 0, missing_added = 0, cut = 0}
local t0 = SysTime()

if steps.unusable then
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()

		if hullAt(c) then
			local any = false

			for k = 0, 3 do
				local p = a:GetCorner(k)
				local q = Vector(p.x + math.Clamp(c.x - p.x, -HALF, HALF), p.y + math.Clamp(c.y - p.y, -HALF, HALF), 0)
				q.z = a:GetZ(q)

				if not hullAt(q) then
					any = true
					break
				end
			end

			if not any then
				a:Remove()
				out.removed = out.removed + 1
			end
		end

		step()
	end
end

if steps.oneway or steps.cut then
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if not IsValid(a) then continue end
		local ca = a:GetCenter()

		for _, b in ipairs(a:GetAdjacentAreas()) do
			if not IsValid(b) then continue end
			local pB = b:GetClosestPointOnArea(ca)
			local pA = a:GetClosestPointOnArea(pB)
			local flat = math.abs(pB.z - pA.z) <= STEP

			if steps.oneway and flat and not b:IsConnected(a) and sweepFree(pB, pA) then
				b:ConnectTo(a)
				out.reverse_added = out.reverse_added + 1
			end

			if steps.cut and flat and not sweepFree(pA - (pB - pA):GetNormalized() * 8, pB + (pB - pA):GetNormalized() * 8) then
				a:Disconnect(b)
				out.cut = out.cut + 1
			end
		end

		step()
	end
end

if steps.missing then
	local DIRS = {[0] = Vector(0, -1, 0), Vector(1, 0, 0), Vector(0, 1, 0), Vector(-1, 0, 0)}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if not IsValid(a) then continue end -- a removed area can still be listed for a while
		local nw, se = a:GetCorner(0), a:GetCorner(2)

		for d = 0, 3 do
			local dir = DIRS[d]
			local horizontal = d == 0 or d == 2
			local from = horizontal and nw.x or nw.y
			local to = horizontal and se.x or se.y
			local fixed = (d == 0 and nw.y) or (d == 2 and se.y) or (d == 1 and se.x) or nw.x
			local len = to - from
			local n = math.max(1, math.floor(len / 25))

			for s = 1, n do
				local t = from + len * (s - 0.5) / n
				local e = horizontal and Vector(t, fixed, 0) or Vector(fixed, t, 0)
				e.z = a:GetZ(e)
				local q = e + dir * 14
				local b = navmesh.GetNavArea(q + UP * (STEP + 2), STEP + 40)

				if IsValid(b) and b ~= a and not a:IsConnected(b) then
					q.z = b:GetZ(q)

					if math.abs(q.z - e.z) <= STEP and sweepFree(e - dir * HALF, q + dir * HALF) then
						a:ConnectTo(b)
						out.missing_added = out.missing_added + 1
					end
				end
			end
		end

		step()
	end
end

out.areas_after = navmesh.GetNavAreaCount()
out.seconds = math.Round(SysTime() - t0, 2)

if A.save then
	navmesh.Save()
	out.saved = true
end

return out
