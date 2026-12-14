-- NM-11 (CROUCH areas): can a SOLDIER cross the low passages the generator now makes? Builds the Lua mesh in memory like the gate (seeds = the centres of the loaded mesh, crouch ON), finds
-- passages "standing area A -> CROUCH area(s) -> standing area B" (A and B not CROUCH, B reached from A only through the low area when the area is a crossing), and walks a real soldier
-- (NavMeshNG.Nav.MoveTo, walk 120 u/s) from A to B with navmeshng_nav_crouch_real 1 and then 0: arrival, seconds, stalls (2 s with under 16 u of progress), the lowest hull it had on the way
-- (SetCollisionBounds maxs.z: 72 stand, 36 crouched). The shipped mesh comes back at the end.
--   lua_job path=<worktree>\tools\navmesh\crouch_walk_job.lua timeout_s=900 clock=game args={"trials":6}
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, U = NavMeshNG.NavGen, NavMeshNG.JobUtil
local UP = Vector(0, 0, 1)
local out = {walks = {}}
local CROUCH = 1

local function isCrouch(a) return bit.band(a:GetAttributes(), CROUCH) ~= 0 end

local function walk(from, to, convarValue)
	GetConVar("navmeshng_nav_crouch_real"):SetString(tostring(convarValue))
	local bot = NavMeshNG.API.Spawn(from:GetCenter() + UP * 4, Angle(0, 0, 0), {brain = false})
	if not IsValid(bot) then return {from = from:GetID(), to = to:GetID(), crouch_real = convarValue, result = "no spawn"} end
	job:frames(10)
	local result, why, done = nil, nil, false
	NavMeshNG.API.Do(bot, function(b)
		result, why = NavMeshNG.Nav.MoveTo(b, to:GetCenter(), {kind = "walk", speed = 120, tolerance = 40, maxTime = 40})
		done = true
	end)
	local t0, lastT, last, stalls, lowest, crouchedFrames = CurTime(), CurTime(), bot:GetPos(), 0, 72, 0
	while not done and CurTime() - t0 < 45 do
		job:frames(1)
		if not IsValid(bot) then break end
		local _, maxs = bot:GetCollisionBounds()
		lowest = math.min(lowest, maxs.z)
		if maxs.z < 70 then crouchedFrames = crouchedFrames + 1 end
		if CurTime() - lastT >= 2 then
			if bot:GetPos():Distance(last) < 16 then stalls = stalls + 1 end
			last, lastT = bot:GetPos(), CurTime()
		end
	end
	local r = {from = from:GetID(), to = to:GetID(), crouch_real = convarValue, result = result or "none", why = why, seconds = math.Round(CurTime() - t0, 1), stalls = stalls, lowest_hull = lowest, crouched_frames = crouchedFrames,
		end_dist = IsValid(bot) and math.floor(bot:GetPos():Distance2D(to:GetCenter())) or -1}
	if IsValid(bot) then bot:Remove() end
	job:frames(3)
	return r
end

local ok, err = pcall(function()
	U.EnsureMarks(job)
	local saved = GetConVar("navmeshng_nav_crouch_real"):GetString()
	out.saved_convar = saved
	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
	local opt = {tick = function() job:step() end, crouch = true}
	local W = NG.TraceWorld({})
	local G = NG.Sample(W, seeds, opt)
	local R = NG.Rectangles(G, opt)
	local L = NG.Links(G, R, {})
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W})
	job:frames(5)
	out.areas = navmesh.GetNavAreaCount()

	-- the low areas of the REAL map (z under 2000: the 3D skybox is a toy). Their STANDING neighbours (a link both ways; GetIncomingConnections only lists the one-way ones in the engine).
	-- Trips: "in" = from a standing neighbour to the centre of the low area (the spawn check refuses to put a soldier INSIDE a low area, so none starts there); "through" = from one
	-- standing neighbour to another 150 to 700 u away that has no direct link to it (the low area is the way).
	local trials = {}
	for _, c in ipairs(navmesh.GetAllNavAreas()) do
		if isCrouch(c) and c:GetCenter().z < 2000 and math.max(c:GetSizeX(), c:GetSizeY()) >= 30 then
			local ns = {}
			for _, a in ipairs(c:GetAdjacentAreas()) do
				if not isCrouch(a) and a:IsConnected(c) and a:GetCenter():Distance2D(c:GetCenter()) > 40 then ns[#ns + 1] = a end
			end
			local t = {via = c, ns = ns}
			for x = 1, #ns do
				for y = x + 1, #ns do
					local d = ns[x]:GetCenter():Distance2D(ns[y]:GetCenter())
					if d > 150 and d < 700 and not ns[x]:IsConnected(ns[y]) and not ns[y]:IsConnected(ns[x]) then t.through = {ns[x], ns[y], d} break end
				end
				if t.through then break end
			end
			trials[#trials + 1] = t
		end
	end
	out.low_areas_tried = #trials
	table.sort(trials, function(x, y) return (x.through and 1 or 0) > (y.through and 1 or 0) end)
	for k, t in ipairs(trials) do
		if k > (A.trials or 8) then break end
		local c = t.via:GetCenter()
		local row = {via = t.via:GetID(), via_center = {math.floor(c.x), math.floor(c.y), math.floor(c.z)}, size = {math.floor(t.via:GetSizeX()), math.floor(t.via:GetSizeY())}, neighbours = #t.ns}
		if #t.ns > 0 then
			row.in_on = walk(t.ns[1], t.via, 1)
			row.in_off = walk(t.ns[1], t.via, 0)
		end
		if t.through then
			row.through = math.floor(t.through[3])
			row.through_on = walk(t.through[1], t.through[2], 1)
			row.through_off = walk(t.through[1], t.through[2], 0)
		end
		out.walks[#out.walks + 1] = row
		job:step()
	end
	GetConVar("navmeshng_nav_crouch_real"):SetString(saved)
end)
pcall(function() GetConVar("navmeshng_nav_crouch_real"):SetString(out.saved_convar or "1") end)
pcall(U.RestoreMesh)
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
if not ok then out.error = tostring(err) end
return out
