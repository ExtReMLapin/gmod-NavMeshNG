-- NARROW WALKS (wv6, 2026-11-26, SOTA audit rows E2 / E3): are the links NavMeshNG.NavClear calls narrow really hard for a real soldier? Server realm, any map with a navmesh.
-- For each link the clearance table flags (c < 26: no centre of a 26 u body fits on its gate, or the hull cannot be swept across it), a non-thinking soldier (NavMeshNG.API.Spawn
-- {brain = false}) is put in the middle of area a and walks to the middle of area b with NavMeshNG.Nav.MoveTo (run, 220 u/s, tolerance 40, 20 s), the convars as they are (the path cost
-- may take another way when navmeshng_nav_link_clearance is on: args.cvars). The path's own narrow links are listed. A STALL is 2 s with less than 16 u of progress (the rule of sv_nav.lua).
-- Returns per walk: result, seconds, stalls; and the totals. This is what tells whether "refuse" (navmeshng_nav_link_clearance 2) is safe: a narrow
-- link that walks fine is a link the soldier slides through.
-- Run: lua_job path=<worktree>\tools\navmesh\narrow_walks_job.lua args={max=30, cvars={navmeshng_nav_link_clearance=0}} timeout_s=900. Removes its soldier; restores the convars.

local A = job.args or {}
local MAX = A.max or 30
local NC = NavMeshNG.NavClear
local UP = Vector(0, 0, 1)
include("navmeshng/sv_jobutil.lua")
local cvars = NavMeshNG.JobUtil.Cvars()
local out = {walks = {}, totals = {ok = 0, other = 0, stalls = 0}}
local bot
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()

local ok, err = pcall(function()
	NavMeshNG.API.Clear()
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)

	for name, value in pairs(A.cvars or {}) do
		cvars.Set(name, tostring(value))
	end

	NC.Reset()
	local stats = NC.AnnotateAll(120000)
	out.annotate = {links = stats.links, narrow = stats.narrow}
	local list = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, b in ipairs(a:GetAdjacentAreas()) do
			local c = NC.Get(a:GetID(), b:GetID())

			if c and c < NC.BODY and a:GetID() < b:GetID() and not a:IsUnderwater() and not b:IsUnderwater() then
				list[#list + 1] = {a = a, b = b, c = c}
			end
		end
	end

	bot = NavMeshNG.API.Spawn(list[1].a:GetCenter(), Angle(0, 0, 0), {brain = false})
	job:frames(5)

	for i = 1, math.min(MAX, #list) do
		local l = list[i]
		bot:SetPos(l.a:GetCenter() + UP * 4)
		bot:ClearLastKnownArea()
		job:wait(function() return bot:GetLastKnownArea() ~= nil end, 1)
		local res, why, done
		NavMeshNG.API.Do(bot, function(b)
			res, why = NavMeshNG.Nav.MoveTo(b, l.b:GetCenter(), {kind = "run", speed = 220, tolerance = 40, maxTime = 20})
			done = true
		end)

		local t0, samples, stalls = CurTime(), {}, 0
		local lastStall = -10

		while not done and CurTime() - t0 < 25 do
			job:sleep(0.25)
			local now = CurTime()
			samples[#samples + 1] = {now, bot:GetPos()}

			for k = #samples - 1, 1, -1 do
				if now - samples[k][1] >= 2 then
					if samples[k][2]:Distance(bot:GetPos()) < 16 and now - lastStall > 3 then
						lastStall = now
						stalls = stalls + 1
					end

					break
				end
			end
		end

		local w = {a = l.a:GetID(), b = l.b:GetID(), c = math.Round(l.c, 1), result = res or "none", why = why, seconds = math.Round(CurTime() - t0, 1), stalls = stalls}
		out.walks[#out.walks + 1] = w
		out.totals[res == "ok" and "ok" or "other"] = out.totals[res == "ok" and "ok" or "other"] + 1
		out.totals.stalls = out.totals.stalls + stalls
		job:progress(i, math.min(MAX, #list), w.result)
	end
end)

if IsValid(bot) then bot:Remove() end
if p and savedPos then p:SetPos(savedPos) end
NavMeshNG.API.Clear()
cvars.Restore()

if not ok then error(err, 0) end

return out
