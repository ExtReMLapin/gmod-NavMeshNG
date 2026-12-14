-- BISECT OF THE WALK REGRESSION (ng4, 2026-11-25). Several versions of the Lua generator, ONE soldier code (the mounted worktree), the SAME 30 start/goal pairs.
-- For each candidate of args.cands = {{name = "A", file = "ng_A.lua", drops = false, build = {...}}, ...}: the generator file is included from lua/mcpagent_tmp/<file>
-- (copy a version there with `git show <commit>:lua/navmeshng/navgen/sv_navgen.lua`), the mesh is rebuilt over the world with the seeds of the SHIPPED mesh (taken once, first),
-- put in place of the loaded one, then the soldiers walk the pairs. A candidate with no `file` (name "ENG") keeps the loaded engine mesh (control; put it FIRST).
-- The pairs are chosen once on the engine mesh like walk_job.lua does (main component, 300..2500 u apart, seed 4242) and snapped to the nearest area of each mesh.
-- A walk is judged exactly like walk_job.lua (real non-thinking soldier, NavMeshNG.Nav.MoveTo run 220 u/s tolerance 60 maxTime 35, stall = 2 s with less than 16 u).
-- Per failing or stalling walk the record names the areas of the engine path (id, link kind, one way?), the stall points, the area under each and the leg it is on.
-- Run: lua_job path=...\bisect_walk_job.lua args={tag="r1", walks=30, cands={...}} timeout_s=3600. Returns one line of totals per candidate; details in
-- data/navmeshng_navmesh_research/<map>_bisect_<tag>_<name>.json.
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local WALKS = A.walks or 30
local HALF, MASK, UP = 13, MASK_NPCSOLID_BRUSHONLY, Vector(0, 0, 1)
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local trH = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72)}
local ENG = "ENG"

local function legBlocked(a, b)
	trH.start, trH.endpos = a + UP, b + UP
	local tr = util.TraceHull(trH)
	return tr.StartSolid or tr.Hit
end

local function distToSeg(pt, a, b)
	local ab = b - a
	local len2 = ab:LengthSqr()
	local t = len2 > 0 and math.Clamp((pt - a):Dot(ab) / len2, 0, 1) or 0
	return pt:Distance(a + ab * t)
end

local function v3(v) return {math.Round(v.x), math.Round(v.y), math.Round(v.z)} end

include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0
errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

local summary = {}
local ok, err = pcall(function()
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)
	-- BLOCKED-1: the pairs are drawn from the areas that are not blocked: the engine's marks must be there (a raw Reset + Load loses them), else the pairs are other ones
	NavMeshNG.JobUtil.EnsureMarks(job)

	-- the seeds of the shipped mesh and the pairs, once (the first candidate must see the engine mesh)
	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end

	-- the 30 random start/goal pairs of walk_job.lua (seed 4242, areas of the main component of the mesh that is loaded NOW, 300..2500 u apart)
	local function pickPairs()
		local main = {}
		local spawn = ents.FindByClass("info_player_start")[1]
		local seed0 = navmesh.GetNearestNavArea(IsValid(spawn) and spawn:GetPos() or Vector(0, 0, 0), false, 2000, false, false)
		local seen, queue, head = {[seed0:GetID()] = true}, {seed0}, 1
		while head <= #queue do
			local a = queue[head]
			head = head + 1
			if not a:IsUnderwater() and not a:IsBlocked() then main[#main + 1] = a end
			for _, b in ipairs(a:GetAdjacentAreas()) do
				if not seen[b:GetID()] and b:IsConnected(a) then
					seen[b:GetID()] = true
					queue[#queue + 1] = b
				end
			end
		end

		math.randomseed(A.seed or 4242)
		local list = {}
		for w = 1, WALKS do
			local sa, ga, sp, gp
			for _ = 1, 200 do
				sa, ga = main[math.random(#main)], main[math.random(#main)]
				sp, gp = sa:GetCenter(), ga:GetCenter()
				local d = sp:Distance(gp)
				if d > 300 and d < 2500 then break end
			end
			list[w] = {sp, gp, math.random(0, 359)}
		end
		return list
	end

	-- args.ownPairs: every candidate gets the pairs of ITS OWN mesh (what walk_job.lua does, and what measured); default: the pairs of the shipped mesh for all
	local pairsList = pickPairs()
	job:frames(2)

	for ci, cand in ipairs(A.cands) do
		local T = {ok = 0, stuck = 0, failed = 0, timeout = 0, other = 0, nopath = 0, stalls = 0, walks_with_stall = 0}
		local out = {name = cand.name, cand = cand, walks = {}, totals = T}
		local tStart = SysTime()

		if cand.file then
			-- build this version of the generator over the world
			NavMeshNG.NavGen = nil
			include("mcpagent_tmp/" .. cand.file)
			local NG = NavMeshNG.NavGen
			assert(NG and NG.Sample, "generator file " .. cand.file .. " did not load")
			local b = cand.build or {}
			local opt = {tick = function() job:step() end, planeTolAbove = b.planeTolAbove, flatSweep = b.flatSweep, thin = b.thin, extend = b.extend}
			local W = NG.TraceWorld({})
			local G = NG.Sample(W, seeds, opt)
			local R = NG.Rectangles(G, opt)
			job:step()
			local L = NG.Links(G, R, opt)
			if cand.drops and NG.DropLinks then out.drops = NG.DropLinks(W, G, R, L, {}) end
			local keep = NG.Keep(G, R, L, {seeds = seeds})
			local _, stats = NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W, snapDown = b.snapDown, snapUp = b.snapUp, thin = b.thin, extend = b.extend})
			out.areas, out.failedAreas, out.cells = navmesh.GetNavAreaCount(), stats and stats.failed, G.count
			G, R, L, W, NG = nil, nil, nil, nil, nil
			collectgarbage()
			job:frames(5)
		else
			out.areas = navmesh.GetNavAreaCount()
		end

		if A.ownPairs then pairsList = pickPairs() end
		local probe = NavMeshNG.API.Spawn(navmesh.GetAllNavAreas()[1]:GetCenter(), Angle(0, 0, 0), {brain = false})
		job:frames(3)
		local path = Path("Follow")

		for w = 1, WALKS do
			local pr = pairsList[w]
			local sa = navmesh.GetNearestNavArea(pr[1], false, 300, false, false)
			local ga = navmesh.GetNearestNavArea(pr[2], false, 300, false, false)
			local walk = {w = w}
			out.walks[w] = walk

			if not sa or not ga then
				walk.result = "nopath"
				walk.why = "no area near the pair"
				T.nopath = T.nopath + 1
			else
				local sp, gp = sa:GetCenter(), ga:GetCenter()
				walk.from, walk.to = v3(sp), v3(gp)
				walk.startArea, walk.goalArea = sa:GetID(), ga:GetID()
				probe:SetPos(sp + UP * 2)
				probe:ClearLastKnownArea()
				job:wait(function() return probe:GetLastKnownArea() ~= nil end, 1)
				local badLegs, segs = {}, {}

				if path:Compute(probe, gp) and path:IsValid() then
					local prev, prevArea
					for _, s in ipairs(path:GetAllSegments()) do
						local ar = s.area
						local id = IsValid(ar) and ar:GetID() or -1
						local oneWay = false
						if prevArea and IsValid(ar) and IsValid(prevArea) and ar ~= prevArea then
							oneWay = not (prevArea:IsConnected(ar) and ar:IsConnected(prevArea))
						end
						segs[#segs + 1] = {id, s.type, oneWay and 1 or 0, v3(s.pos)}
						if prev and s.type == 0 and prev.type == 0 and legBlocked(prev.pos, s.pos) then
							badLegs[#badLegs + 1] = {prev.pos, s.pos}
						end
						prev, prevArea = s, ar
					end
				else
					walk.result = "nopath"
					walk.why = "engine path invalid"
					T.nopath = T.nopath + 1
				end

				if walk.result == nil then
					probe:SetPos(navmesh.GetAllNavAreas()[1]:GetCenter() + UP * 2)
					local bot = NavMeshNG.API.Spawn(sp + UP * 2, Angle(0, pr[3], 0), {brain = false})
					job:frames(10)
					local result, reason, done = nil, nil, false
					NavMeshNG.API.Do(bot, function(b)
						result, reason = NavMeshNG.Nav.MoveTo(b, gp, {kind = "run", speed = 220, tolerance = 60, maxTime = 35})
						done = true
					end)

					local t0, samples, stalls, lastStallT = CurTime(), {}, {}, -10
					while not done and CurTime() - t0 < 40 do
						job:sleep(0.25)
						if not IsValid(bot) then break end
						local now = CurTime()
						samples[#samples + 1] = {now, bot:GetPos()}
						for k = #samples - 1, 1, -1 do
							if now - samples[k][1] >= 2 then
								if samples[k][2]:Distance(bot:GetPos()) < 16 and now - lastStallT > 3 then
									lastStallT = now
									stalls[#stalls + 1] = bot:GetPos()
								end
								break
							end
						end
					end

					walk.result, walk.reason, walk.seconds, walk.segments, walk.bad_legs = result or "none", reason, math.Round(CurTime() - t0, 1), #segs, #badLegs
					walk.stalls = {}
					for _, sp2 in ipairs(stalls) do
						local cls = "other"
						for _, leg in ipairs(badLegs) do
							if distToSeg(sp2, leg[1], leg[2]) < 48 then cls = "bad_leg" break end
						end
						-- the area under the stall, the nearest path segment (its index, kind, one way)
						local under = navmesh.GetNearestNavArea(sp2, false, 80, false, false)
						local info = {pos = v3(sp2), cls = cls}
						if under then
							info.area = under:GetID()
							info.size = {math.Round(under:GetSizeX()), math.Round(under:GetSizeY())}
							info.corners = {}
							for c = 0, 3 do info.corners[#info.corners + 1] = math.Round(under:GetCorner(c).z) end
							info.dist = math.Round(under:GetClosestPointOnArea(sp2):Distance(sp2), 1)
							info.neighbours = #under:GetAdjacentAreas()
						end
						local best, bd = nil, 1e9
						for i, s in ipairs(segs) do
							local d = Vector(s[4][1], s[4][2], s[4][3]):Distance(sp2)
							if d < bd then best, bd = i, d end
						end
						if best then info.seg, info.segType, info.segOneWay, info.segArea, info.segDist = best, segs[best][2], segs[best][3], segs[best][1], math.Round(bd) end
						walk.stalls[#walk.stalls + 1] = info
					end
					T.stalls = T.stalls + #stalls
					if #stalls > 0 then T.walks_with_stall = T.walks_with_stall + 1 end
					T[walk.result] = (T[walk.result] or 0) + 1
					if walk.result ~= "ok" or #stalls > 0 then walk.path = segs end
					if IsValid(bot) then bot:Remove() end
					job:frames(3)
				end
			end

			job:progress((ci - 1) * WALKS + w, #A.cands * WALKS, string.format("%s: ok %d stuck %d timeout %d stalls %d", cand.name, T.ok, T.stuck, T.timeout, T.stalls))
		end

		probe:Remove()
		out.seconds = math.Round(SysTime() - tStart)
		file.CreateDir("navmeshng_navmesh_research")
		file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_bisect_" .. (A.tag or "x") .. "_" .. cand.name .. ".json", util.TableToJSON(out, true))
		local line = string.format("%s areas=%s ok=%d stuck=%d failed=%d timeout=%d other=%d nopath=%d stalls=%d (walks with stall %d) seconds=%d", cand.name, tostring(out.areas), T.ok, T.stuck, T.failed, T.timeout, T.other, T.nopath, T.stalls, T.walks_with_stall, out.seconds)
		summary[#summary + 1] = line
		job:report(line)
	end
end)

if errWatch then errWatch.Stop() end
if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end

if not ok then
	error(tostring(err) .. "\n" .. table.concat(summary, "\n"), 0)
end

return summary, actionErrors
