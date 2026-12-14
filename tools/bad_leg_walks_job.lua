-- BAD-LEG WALKS (waypoint shift, 2026-11-25): walks a real soldier over the legs of engine paths that the soldier hull cannot sweep ("wall-flush
-- legs"), one short walk per distinct bad leg. Server realm, needs a host addon that provides its job helpers (not ported to this layout). For `paths` random pairs of the main component
-- (as walk_job.lua) the engine path is computed; every ON_GROUND leg whose hull sweep (26x26, 18..72, MASK_NPCSOLID_BRUSHONLY) hits is kept
-- (distinct by its rounded end points, at most `max_legs`). Each is walked by a NON-thinking soldier from 100 u before the leg's start (along
-- the previous leg) to the point after its end, with NavMeshNG.Nav.MoveTo (run, 220 u/s, tolerance 40, maxTime 20). A STALL is 2 s with less than 16 u
-- of progress; `hops` counts the unstick escalations that began (NavMeshNG.Jump.Hop is its first step, wrapped here only to count).
-- Result: per leg {from, to, result, seconds, stalls, hops} and totals {legs, ok, stuck, timeout, failed, stalled, hopped}.
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\bad_leg_walks_job.lua args={paths=300, seed=777, max_legs=60, tag="before", park={800,-1500,1140} (gm_construct roof; none: the player stays)} timeout_s=1800
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local HALF = 13
local UP = Vector(0, 0, 1)
local MASK = MASK_NPCSOLID_BRUSHONLY
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local saved = {}

if A.off then -- the run without the waypoint shift and without the blocked-link memory: the soldier as it was
	for _, name in ipairs({"navmeshng_waypoint_shift", "navmeshng_blocked_links"}) do
		local cv = GetConVar(name)

		if cv then
			saved[name] = cv:GetString()
			RunConsoleCommand(name, "0")
		end
	end
end

local trH = {mask = MASK, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72)}

local function legBlocked(a, b)
	trH.start, trH.endpos = a + UP, b + UP
	local tr = util.TraceHull(trH)

	return tr.StartSolid or tr.Hit
end

local function key(v)
	return math.Round(v.x / 8) .. "," .. math.Round(v.y / 8) .. "," .. math.Round(v.z / 8)
end

local hops = 0
local origHop = NavMeshNG.Jump.Hop
NavMeshNG.Jump.Hop = function(...)
	hops = hops + 1

	return origHop(...)
end

include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0
errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

local out = {legs = {}, totals = {legs = 0, ok = 0, stuck = 0, timeout = 0, failed = 0, stalled = 0, hopped = 0, slow_s = 0, seconds = 0}}
local T = out.totals

local ok, err = pcall(function()
	NavMeshNG.API.Clear()
	if p and A.park then p:SetPos(Vector(A.park[1], A.park[2], A.park[3])) end
	job:frames(3)
	-- BLOCKED-1: the pairs are drawn from the areas that are not blocked: the engine's marks must be there (a raw Reset + Load loses them), else the pairs are other ones
	NavMeshNG.JobUtil.EnsureMarks(job)

	local main = {}
	local spawn = ents.FindByClass("info_player_start")[1]
	local seed = navmesh.GetNearestNavArea(IsValid(spawn) and spawn:GetPos() or Vector(0, 0, 0), false, 2000, false, false)
	local seen, queue, head = {[seed:GetID()] = true}, {seed}, 1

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

	math.randomseed(A.seed or 777)
	local probe = NavMeshNG.API.Spawn(main[1]:GetCenter(), Angle(0, 0, 0), {brain = false})
	job:frames(3)
	local path = Path("Follow")
	local found, keys = {}, {}

	for i = 1, A.paths or 300 do
		local sa, ga = main[math.random(#main)], main[math.random(#main)]
		probe:SetPos(sa:GetCenter() + UP * 2)
		probe:ClearLastKnownArea()
		job:wait(function() return probe:GetLastKnownArea() ~= nil end, 1)

		if path:Compute(probe, ga:GetCenter()) and path:IsValid() then
			local pts, types = {}, {}

			for k, s in ipairs(path:GetAllSegments()) do
				pts[k], types[k] = s.pos, s.type
			end

			for k = 2, #pts do
				if types[k] == 0 and types[k - 1] == 0 and legBlocked(pts[k - 1], pts[k]) then
					local kk = key(pts[k - 1]) .. ">" .. key(pts[k])

					if not keys[kk] then
						keys[kk] = true
						local back = pts[k - 1]

						if k > 2 and types[k - 2] == 0 then
							local d = pts[k - 2] - pts[k - 1]
							local len = d:Length()
							back = pts[k - 1] + d * (math.min(100, len) / math.max(len, 1))
						end

						local goal = pts[k + 1] and types[k + 1] == 0 and pts[k + 1] or pts[k]
						found[#found + 1] = {from = back, to = goal, a = pts[k - 1], b = pts[k]}
					end
				end
			end
		end

		job:progress(i, A.paths or 300, #found .. " bad legs")
	end

	probe:Remove()
	-- keep a spread sample when there are more than max_legs
	local maxLegs = A.max_legs or 60

	while #found > maxLegs do
		table.remove(found, math.random(#found))
	end

	for n, leg in ipairs(found) do
		hops = 0
		local bot = NavMeshNG.API.Spawn(leg.from + UP * 2, Angle(0, 0, 0), {brain = false})
		job:frames(8)
		local res, why, done
		NavMeshNG.API.Do(bot, function(b)
			res, why = NavMeshNG.Nav.MoveTo(b, leg.to, {kind = "run", speed = 220, tolerance = 40, maxTime = 20})
			done = true
		end)

		local t0 = CurTime()
		local last, lastT, stalls = bot:GetPos(), CurTime(), 0
		local slow, sampleT = 0, CurTime()

		while not done and CurTime() - t0 < 25 do
			job:frames(2)

			if not IsValid(bot) then break end

			-- seconds spent crawling (under 80 u/s while it runs at 220) after the first second: grinding along a wall
			local dt = CurTime() - sampleT
			sampleT = CurTime()

			if CurTime() - t0 > 1 and bot:GetVelocity():Length2D() < 80 then slow = slow + dt end

			if CurTime() - lastT >= 2 then
				if bot:GetPos():Distance(last) < 16 then stalls = stalls + 1 end
				last, lastT = bot:GetPos(), CurTime()
			end
		end

		local r = res or "none"
		local rec = {from = {math.Round(leg.from.x), math.Round(leg.from.y), math.Round(leg.from.z)}, to = {math.Round(leg.to.x), math.Round(leg.to.y), math.Round(leg.to.z)}, a = {math.Round(leg.a.x), math.Round(leg.a.y), math.Round(leg.a.z)}, b = {math.Round(leg.b.x), math.Round(leg.b.y), math.Round(leg.b.z)}, result = r, reason = why, seconds = math.Round(CurTime() - t0, 1), stalls = stalls, hops = hops, slow_s = math.Round(slow, 2)}
		out.legs[n] = rec
		T.legs = T.legs + 1
		T[r] = (T[r] or 0) + 1
		T.slow_s = math.Round(T.slow_s + slow, 2)
		T.seconds = math.Round(T.seconds + rec.seconds, 1)
		if stalls > 0 then T.stalled = T.stalled + 1 end
		if hops > 0 then T.hopped = T.hopped + 1 end

		if IsValid(bot) then bot:Remove() end

		job:frames(3)
		job:progress(n, #found, string.format("ok %d stuck %d stalled %d hopped %d", T.ok, T.stuck, T.stalled, T.hopped))
	end
end)

NavMeshNG.Jump.Hop = origHop

for name, value in pairs(saved) do
	RunConsoleCommand(name, value)
end

if errWatch then errWatch.Stop() end
if p and savedPos then p:SetPos(savedPos) end
NavMeshNG.API.Clear()
out.action_errors = actionErrors
out.blocked_links = NavMeshNG.Waypoint and NavMeshNG.Waypoint.memory:Size(CurTime()) or 0

file.CreateDir("navmeshng_navmesh_research")
file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_badlegs_" .. (A.tag or "x") .. ".json", util.TableToJSON(out, true))

if not ok then
	error(tostring(err) .. "\n" .. util.TableToJSON(out.totals), 0)
end

return out.totals, out.action_errors, out.blocked_links
