-- STALL PROBE (ng4): where and WHY does a real soldier stop on the Lua mesh? Builds the mesh with the generator file args.file (a copy in lua/mcpagent_tmp/, "" = the loaded generator
-- navmeshng/navgen/sv_navgen.lua), then walks the pairs args.pairs = {{x,y,z, x,y,z, yaw}, ...} (start, goal) with NavMeshNG.Nav.MoveTo, and every 0.25 s records the position, the speed and, when the soldier
-- moved less than 16 u in 2 s, WHAT is in front of it: a hull trace (the soldier's bounds) along the path direction and along its facing, from the feet raised 0, 8 and 18 u, the entity or brush hit, the normal,
-- the distance; the ground under it, the area under it, the path segment it heads for. Result in data/navmeshng_navmesh_research/<map>_stallprobe_<tag>.json and returned.
local A = job.args or {}
local UP = Vector(0, 0, 1)
local NG
if A.file and A.file ~= "" then
	NavMeshNG.NavGen = nil
	include("mcpagent_tmp/" .. A.file)
else
	NavMeshNG.NavGen = nil
	NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
end
NG = NavMeshNG.NavGen
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local out = {walks = {}}

local function v3(v) return {math.Round(v.x, 1), math.Round(v.y, 1), math.Round(v.z, 1)} end

local ok, err = pcall(function()
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	job:frames(3)
	if not A.keepMesh then
		local seeds = {}
		for i, a in ipairs(navmesh.GetAllNavAreas()) do
			local c = a:GetCenter()
			seeds[i] = {c.x, c.y, c.z}
		end
		local opt = {tick = function() job:step() end}
		local W = NG.TraceWorld({})
		local G = NG.Sample(W, seeds, opt)
		local R = NG.Rectangles(G, opt)
		local L = NG.Links(G, R, opt)
		local keep = NG.Keep(G, R, L, {seeds = seeds})
		NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W})
		job:frames(5)
	end
	out.areas = navmesh.GetNavAreaCount()

	for w, pr in ipairs(A.pairs) do
		local sa = navmesh.GetNearestNavArea(Vector(pr[1], pr[2], pr[3]), false, 300, false, false)
		local ga = navmesh.GetNearestNavArea(Vector(pr[4], pr[5], pr[6]), false, 300, false, false)
		local sp, gp = sa:GetCenter(), ga:GetCenter()
		local bot = NavMeshNG.API.Spawn(sp + UP * 2, Angle(0, pr[7] or 0, 0), {brain = false})
		job:frames(10)
		local mins, maxs = bot:GetCollisionBounds()
		local rec = {w = w, from = v3(sp), to = v3(gp), bounds = {v3(mins), v3(maxs)}, trace = {}, events = {}}
		out.walks[w] = rec
		local result, reason, done = nil, nil, false
		NavMeshNG.API.Do(bot, function(b)
			result, reason = NavMeshNG.Nav.MoveTo(b, gp, {kind = "run", speed = 220, tolerance = 60, maxTime = 35})
			done = true
		end)
		local t0, samples, lastStallT = CurTime(), {}, -10
		while not done and CurTime() - t0 < 40 do
			job:sleep(0.25)
			if not IsValid(bot) then break end
			local now, pos = CurTime(), bot:GetPos()
			samples[#samples + 1] = {now, pos}
			if #samples % 4 == 0 then rec.trace[#rec.trace + 1] = {math.Round(now - t0, 1), v3(pos), math.Round(bot:GetVelocity():Length())} end
			for k = #samples - 1, 1, -1 do
				if now - samples[k][1] >= 2 then
					if samples[k][2]:Distance(pos) < 16 and now - lastStallT > 3 then
						lastStallT = now
						local ev = {t = math.Round(now - t0, 1), pos = v3(pos), vel = v3(bot:GetVelocity()), yaw = math.Round(bot:GetAngles().y), onGround = bot:IsOnGround(), stuck = bot.loco and bot.loco:IsStuck(), probes = {}}
						local under = navmesh.GetNearestNavArea(pos, false, 80, false, false)
						if under then
							ev.area = {under:GetID(), math.Round(under:GetSizeX()), math.Round(under:GetSizeY()), v3(under:GetCenter()), under:GetClosestPointOnArea(pos):Distance(pos)}
						end
						local fw = bot:GetForward()
						local back = samples[1][2] - pos
						local dirs = {facing = fw}
						if bot:GetVelocity():Length2D() > 5 then dirs.velocity = bot:GetVelocity():GetNormalized() end
						for name, dir in pairs(dirs) do
							for _, z0 in ipairs({0, 8, 18}) do
								local tr = util.TraceHull({start = pos + UP * z0, endpos = pos + UP * z0 + dir * 24, mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 72 - z0), mask = MASK_NPCSOLID, filter = bot})
								ev.probes[#ev.probes + 1] = {name, z0, tr.Hit, tr.StartSolid, math.Round(tr.Fraction, 2), tr.Entity and IsValid(tr.Entity) and tr.Entity:GetClass() or (tr.HitWorld and "world" or "none"), v3(tr.HitNormal)}
							end
						end
						-- the wall distance on the four sides (world only), from the body centre at knee height
						ev.walls = {}
						for k2, d in ipairs({Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0)}) do
							local tr = util.TraceLine({start = pos + UP * 30, endpos = pos + UP * 30 + d * 40, mask = MASK_NPCSOLID_BRUSHONLY})
							ev.walls[k2] = math.Round(tr.Fraction * 40, 1)
						end
						rec.events[#rec.events + 1] = ev
					end
					break
				end
			end
		end
		rec.result, rec.reason, rec.seconds = result or "none", reason, math.Round(CurTime() - t0, 1)
		if IsValid(bot) then bot:Remove() end
		job:frames(3)
	end
end)

if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
file.CreateDir("navmeshng_navmesh_research")
file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_stallprobe_" .. (A.tag or "x") .. ".json", util.TableToJSON(out, true))
if not ok then error(tostring(err), 0) end
return out
