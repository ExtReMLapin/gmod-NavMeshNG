-- WALK TEST (navmesh research, question 1: how many of the soldier's blocks does the navmesh explain?). Server realm, needs a host addon that provides its job helpers (not ported to this layout).
-- For `walks` random start/goal pairs (areas of the main component, not underwater, 300..2500 u apart, fixed seed) a NON-thinking soldier
-- (NavMeshNG.API.Spawn {brain=false}) walks with NavMeshNG.Nav.MoveTo (run, 220 u/s, tolerance 60, maxTime 35). Before it walks, the engine path for
-- the same pair is computed and every ON_GROUND leg is swept with the soldier hull (26x26, 18..72, world only): the "bad legs".
-- While it walks, its position is sampled every 0.25 s; a STALL is 2 s with less than 16 u of progress (the same rule as sv_nav.lua).
-- Each stall is classified: "bad_leg" (within 48 u of a bad leg of its path), "sliver" (on or within 16 u of an area narrower than 26 u),
-- "stairs" (an area with the STAIRS attribute or a path leg rising > 10 u over 30 u), "other". Result per walk + totals.
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\walk_job.lua args={walks=40, seed=4242} timeout_s=1800. Removes its soldiers.
local A = job.args or {}
local WALKS = A.walks or 40
local HALF = 13
local MASK = MASK_NPCSOLID_BRUSHONLY
local UP = Vector(0, 0, 1)
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local trH = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72)}

local function legBlocked(a, b)
	trH.start, trH.endpos = a + UP, b + UP
	local tr = util.TraceHull(trH)
	return tr.StartSolid or tr.Hit, tr.HitPos
end

local function distToSeg(pt, a, b)
	local ab = b - a
	local len2 = ab:LengthSqr()
	local t = len2 > 0 and math.Clamp((pt - a):Dot(ab) / len2, 0, 1) or 0
	return pt:Distance(a + ab * t)
end

include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0
errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

-- wv6: args.cvars = {navmeshng_nav_link_clearance = 1, ...} are set for the run and given back (compare the same walks with and without a convar)
include("navmeshng/sv_jobutil.lua")
local cvars = NavMeshNG.JobUtil.Cvars()

for name, value in pairs(A.cvars or {}) do
	cvars.Set(name, tostring(value))
end

local out = {walks = {}, totals = {ok = 0, stuck = 0, failed = 0, timeout = 0, other = 0, stalls = 0, stall_bad_leg = 0, stall_sliver = 0, stall_stairs = 0, stall_other = 0, walks_with_bad_leg = 0, stalls_on_walks_with_bad_leg = 0}}
local T = out.totals

local ok, err = pcall(function()
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)
	-- BLOCKED-1: the pairs are drawn from the areas that are not blocked: the engine's marks must be there (a raw Reset + Load loses them), else the pairs are other ones
	if not A.keep_lost_marks then NavMeshNG.JobUtil.EnsureMarks(job) end -- args.keep_lost_marks = true: measures on the mesh as it is (to show what lost marks do to the pairs)

	local main = {}
	-- main component by a BFS from the area under the spawn
	local spawn = ents.FindByClass("info_player_start")[1]
	local seed = navmesh.GetNearestNavArea(IsValid(spawn) and spawn:GetPos() or Vector(0, 0, 0), false, 2000, false, false)
	local seen, queue, head = {[seed:GetID()] = true}, {seed}, 1

	while head <= #queue do
		local a = queue[head]
		head = head + 1

		if not a:IsUnderwater() and not a:IsBlocked() then
			main[#main + 1] = a
		end

		for _, b in ipairs(a:GetAdjacentAreas()) do
			if not seen[b:GetID()] and b:IsConnected(a) then
				seen[b:GetID()] = true
				queue[#queue + 1] = b
			end
		end
	end

	-- NAVDECOMP1: args.pairs_file = "navmeshng_strips/gm_construct_pairs.json" (strips_search_job.lua save_pairs): the SAME start / goal positions on every mesh, each snapped to the nearest area
	local fixed = A.pairs_file and util.JSONToTable(file.Read(A.pairs_file, "DATA") or "[]") or nil

	math.randomseed(A.seed or 4242)
	local probe = NavMeshNG.API.Spawn(main[1]:GetCenter(), Angle(0, 0, 0), {brain = false})
	job:frames(3)
	local path = Path("Follow")

	for w = A.first or 1, A.last or WALKS do -- args.first / args.last: a range of walks (with per_walk_seed: the same pairs as in the full run)
		-- args.per_walk_seed = true: the pairs of walk w do not depend on how many random numbers the earlier walks used (the soldier's own code draws some, timing-dependent), so two runs
		-- (an A/B of a convar) walk the SAME pairs; without it only the first pair is the same from run to run
		if A.per_walk_seed then math.randomseed((A.seed or 4242) * 1000 + w) end

		local sa, ga, sp, gp

		for _ = 1, (fixed and 0 or 200) do
			sa, ga = main[math.random(#main)], main[math.random(#main)]
			sp, gp = sa:GetCenter(), ga:GetCenter()
			local d = sp:Distance(gp)

			if d > 300 and d < 2500 then break end
		end

		if fixed then
			local t = fixed[w]

			sa = navmesh.GetNearestNavArea(Vector(t[1], t[2], t[3]), false, 300, false, false)
			ga = navmesh.GetNearestNavArea(Vector(t[4], t[5], t[6]), false, 300, false, false)
			sp, gp = sa and sa:GetCenter(), ga and ga:GetCenter()
		end

		-- the engine path and its bad legs, for the probe soldier standing at the start
		probe:SetPos(sp + UP * 2)
		probe:ClearLastKnownArea()
		job:wait(function() return probe:GetLastKnownArea() ~= nil end, 1)
		local badLegs, nLegs = {}, 0

		if path:Compute(probe, gp) and path:IsValid() then
			local prev

			for _, s in ipairs(path:GetAllSegments()) do
				if prev and s.type == 0 and prev.type == 0 then
					nLegs = nLegs + 1

					if legBlocked(prev.pos, s.pos) then
						badLegs[#badLegs + 1] = {prev.pos, s.pos}
					end
				end

				prev = s
			end
		end

		probe:SetPos(main[1]:GetCenter() + UP * 2)
		local bot = NavMeshNG.API.Spawn(sp + UP * 2, Angle(0, math.random(0, 359), 0), {brain = false})
		job:frames(10)
		if A.fix_bounds then -- experiment: hull bottom at the feet (the model gives mins.z = -8.05, which eats 8 u of the 20 u step height)
			bot:SetCollisionBounds(Vector(-13, -13, 0), Vector(13, 13, 72))
		end
		local result, reason
		local done = false
		NavMeshNG.API.Do(bot, function(b)
			result, reason = NavMeshNG.Nav.MoveTo(b, gp, {kind = "run", speed = 220, tolerance = 60, maxTime = 35})
			done = true
		end)

		local t0 = CurTime()
		local samples = {}
		local stalls = {}
		local lastStallT = -10

		while not done and CurTime() - t0 < 40 do
			job:sleep(0.25)

			if not IsValid(bot) then break end

			local now = CurTime()
			samples[#samples + 1] = {now, bot:GetPos()}

			-- a stall: the sample of 2 s ago is less than 16 u away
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

		local walk = {from = {math.Round(sp.x), math.Round(sp.y), math.Round(sp.z)}, to = {math.Round(gp.x), math.Round(gp.y), math.Round(gp.z)}, result = result or "none", reason = reason, seconds = math.Round(CurTime() - t0, 1), legs = nLegs, bad_legs = #badLegs, stalls = {}}

		if result ~= "ok" and IsValid(bot) then walk.end_pos = {math.Round(bot:GetPos().x), math.Round(bot:GetPos().y), math.Round(bot:GetPos().z)} end -- NAVDECOMP1: where a failed walk ended

		if #badLegs > 0 then
			T.walks_with_bad_leg = T.walks_with_bad_leg + 1
			T.stalls_on_walks_with_bad_leg = T.stalls_on_walks_with_bad_leg + #stalls
		end

		for _, sp2 in ipairs(stalls) do
			local cls = "other"

			for _, leg in ipairs(badLegs) do
				if distToSeg(sp2, leg[1], leg[2]) < 48 then
					cls = "bad_leg"
					break
				end
			end

			if cls == "other" then
				for _, a in ipairs(navmesh.Find(sp2, 40, 40, 40)) do
					if math.min(a:GetSizeX(), a:GetSizeY()) < 26 and a:GetClosestPointOnArea(sp2):Distance(sp2) < 16 then
						cls = "sliver"
						break
					end

					if a:HasAttributes(NAV_MESH_STAIRS) and a:GetClosestPointOnArea(sp2):Distance(sp2) < 16 then
						cls = "stairs"
					end
				end
			end

			T.stalls = T.stalls + 1
			T["stall_" .. cls] = T["stall_" .. cls] + 1
			walk.stalls[#walk.stalls + 1] = {math.Round(sp2.x), math.Round(sp2.y), math.Round(sp2.z), cls}
		end

		local r = walk.result
		T[r] = (T[r] or 0) + 1
		out.walks[w] = walk

		if IsValid(bot) then bot:Remove() end
		job:frames(3)
		job:progress(w, WALKS, string.format("ok %d stuck %d stalls %d", T.ok, T.stuck, T.stalls))
	end

	probe:Remove()
end)

if errWatch then errWatch.Stop() end
cvars.Restore()
if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
out.action_errors = actionErrors

if A.out ~= false then
	file.CreateDir("navmeshng_navmesh_research")
	file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_walks_" .. (A.tag or "stock") .. ".json", util.TableToJSON(out, true))
end

if not ok then
	error(tostring(err) .. "\n" .. util.TableToJSON(out.totals), 0)
end

return out.totals, out.action_errors
