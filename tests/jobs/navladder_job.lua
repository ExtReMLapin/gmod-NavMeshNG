-- The ladders of a REAL map (NAVLADDER, 2026-12-22; lua/navmeshng/navgen/sv_navladder.lua), gmod-mcp lua_job, realm server, on any map with a ladder (measured on gm_construct, gm_lakeview, gm_bigcity,
-- gm_pinkhouse, gm_floot_derws). 1) the generator builds the mesh in place of the loaded one, IN MEMORY (nothing is saved); 2) every ladder the map has and a body can use is one nav ladder, joined both ways to
-- an area at each end, and none is there twice; 3) for each, the engine's own path search (PathFollower) from its foot to its top and back goes over it when it is the way; 4) a NextBot walks to the foot, is
-- moved up the ladder with its body traced at each step (an engine NextBot has no climb of its own), and walks off the top. Returns the figures. args: {build = false} looks at the mesh in memory, {walk = n} ladders at most (8), {cache = true} reads and writes the cache file of the map.

local opt = job.args or {}
local NP, NL, NG, NF = NavMeshNG.NavPrep, NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavGen"), NavMeshNG.Bridge.Fallback()
local out = {map = game.GetMap(), problems = {}}
local spawned = {}

local function problem(...) out.problems[#out.problems + 1] = string.format(...) end

if opt.build ~= false then
	local res, why, ended
	local started, busy = NP.Start({replace = true, cacheRead = opt.cache, cacheWrite = opt.cache}, function(r, w) res, why, ended = r, w, true end)

	if not started then return {error = busy} end

	job:wait(function() return ended end, 900)

	if not res then return {error = why or "no answer"} end

	out.build = {areas = res.areas, seconds = res.seconds, worstFrameMs = res.worstFrameMs, worstPhase = res.worstFramePhase, ladders = res.ladders, carry = res.carry, planned = res.plan and res.plan.ladders, fromCache = res.fromCache}
end

local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities"), headroom = NP.Headroom()})
local list, st = NL.Find(W)
out.find = st

-- the nav ladders in memory, by the areas that hold them
local lads, byId = {}, {}

for i, a in ipairs(navmesh.GetAllNavAreas()) do
	for side = 0, 1 do
		for _, l in ipairs(a:GetLaddersAtSide(side)) do
			local e = byId[l:GetID()]

			if not e then
				e = {l = l, up = 0, down = 0}
				byId[l:GetID()] = e
				lads[#lads + 1] = e
			end

			if side == 0 then e.up = e.up + 1 else e.down = e.down + 1 end
		end
	end

	if i % 500 == 0 then job:step() end
end

out.inMesh = #lads
out.ladders = {}

for i, a in ipairs(lads) do
	local l = a.l
	local low, high = l:GetBottomArea(), l:GetTopForwardArea()
	out.ladders[i] = string.format("top %s bottom %s, areas %s -> %s, up lists %d, down lists %d", tostring(l:GetTop()), tostring(l:GetBottom()), IsValid(low) and low:GetID() or "none", IsValid(high) and high:GetID() or "none", a.up, a.down)

	if not IsValid(low) or not IsValid(high) then problem("ladder %d has an end with no area", l:GetID()) end
	if a.up ~= 1 or a.down ~= 1 then problem("ladder %d is in %d up lists and %d down lists", l:GetID(), a.up, a.down) end

	for j = 1, i - 1 do
		local m = lads[j].l

		if m:GetTop():Distance(l:GetTop()) < 48 and m:GetBottom():Distance(l:GetBottom()) < 48 then problem("ladders %d and %d are the same one", m:GetID(), l:GetID()) end
	end
end

-- the path search and the climb
scripted_ents.Register({Type = "nextbot", Base = "base_nextbot", Initialize = function(s) s:SetModel("models/player/kleiner.mdl") s.loco:SetStepHeight(18) s.loco:SetDesiredSpeed(200) end,
	RunBehaviour = function(s)
		while true do
			if s.Goal then s.loco:FaceTowards(s.Goal) s.loco:Approach(s.Goal, 1) end
			coroutine.yield()
		end
	end}, "navladder_bot")

local MINS, MAXS, LOW = Vector(-13, -13, 0), Vector(13, 13, 72), Vector(13, 13, 45)

local function free(bot, a, b)
	for _, top in ipairs({MAXS, LOW}) do
		local tr = util.TraceHull({start = a, endpos = b, mins = MINS, maxs = top, mask = MASK_PLAYERSOLID_BRUSHONLY, filter = function(e) return e ~= bot and not string.StartWith(e:GetClass(), "func_door") and e:GetClass() ~= "prop_door_rotating" end}) -- a trapdoor over a ladder opens (gm_pinkhouse)

		if not tr.Hit then return true end
	end

	return false
end

-- the cost function of the wiki's NextBot example: with none, the engine's PathFollower crosses no ladder at all (measured on the engine's own ladder of gm_construct too)
local function cost(area, from, ladder, _, length)
	if not IsValid(from) then return 0 end

	local d = IsValid(ladder) and ladder:GetLength() or length > 0 and length or area:GetCenter():Distance(from:GetCenter())

	return from:GetCostSoFar() + d
end

local function pathOver(bot, goal)
	local p = Path("Follow")
	p:SetGoalTolerance(20)
	local whole = p:Compute(bot, goal, cost)
	local over = 0

	for _, s in ipairs(p:IsValid() and p:GetAllSegments() or {}) do
		if s.ladder and s.ladder.IsValid and s.ladder:IsValid() then over = over + 1 end
	end

	return whole and true or false, over, p:IsValid() and p:GetLength() or 0
end

local function walk(bot, goal, seconds)
	bot.Goal = goal
	job:wait(function() return not IsValid(bot) or bot:GetPos():Distance2D(goal) < 16 end, seconds)

	if IsValid(bot) then bot.Goal = nil end

	return IsValid(bot) and bot:GetPos():Distance2D(goal) < 24 and math.abs(bot:GetPos().z - goal.z) < 40
end

local function run()
	out.used, out.climbed = 0, 0
	out.walks = {}

	for i = 1, math.min(#list, opt.walk or 8) do
		local l = list[i]
		local foot, top = Vector(unpack(l.bottom)), Vector(unpack(l.top))
		local lad, low

		for _, e in ipairs(lads) do
			if e.l:GetTop():Distance(Vector(l.x, l.y, l.top[3])) < 48 then lad, low = e.l, e.l:GetBottomArea() end
		end

		local bot = ents.Create("navladder_bot")
		spawned[#spawned + 1] = bot
		bot:SetPos((low and low:GetClosestPointOnArea(foot) or foot) + Vector(0, 0, 2))
		bot:Spawn()
		job:frames(20)

		local upWhole, upOver, upLen = pathOver(bot, top)
		bot:SetPos(top + Vector(0, 0, 2))
		job:frames(20)
		local downWhole, downOver = pathOver(bot, foot)

		if upWhole and upOver > 0 then out.used = out.used + 1 end

		-- from a few steps away to the foot
		local from = IsValid(low) and low:GetCenter() or foot
		bot:SetPos(from + Vector(0, 0, 2))
		job:frames(5)
		local atFoot = walk(bot, foot, 6)
		if not W.fits(top.x, top.y, top.z) then bot:SetCollisionBounds(MINS, LOW) end -- a crawl space: the body crouches

		-- up the line, then over the edge: the body is traced on each step
		local line = Vector(l.sx, l.sy, 0)
		local pos, blocked = Vector(foot), nil
		local steps = {}

		for z = foot.z + 4, top.z, 8 do steps[#steps + 1] = Vector(line.x, line.y, z) end

		steps[#steps + 1] = Vector(line.x, line.y, top.z + 1)
		steps[#steps + 1] = top + Vector(0, 0, 1)

		for k, s in ipairs(steps) do
			-- on the line only: the game itself puts a player on a ladder and off it with no collision
			if k > 1 and k < #steps and not blocked and not free(bot, pos + Vector(0, 0, 1), s) then blocked = tostring(s) end

			pos = s
			bot:SetPos(s)
			bot.loco:SetVelocity(vector_origin)
			job:frames(1)
		end

		job:frames(20)
		local stood = IsValid(bot) and bot:GetPos():Distance(top) < 40
		local high = lad and lad:GetTopForwardArea()
		local off = stood and IsValid(high) and walk(bot, high:GetClosestPointOnArea(high:GetCenter()), 6) or false

		if atFoot and not blocked and stood then out.climbed = out.climbed + 1 end

		out.walks[i] = string.format("%s %.0f %.0f: path up %s over %d ladder(s) (%.0f u), down %s over %d; walked to the foot %s, climb %s, stands at the top %s, walks to the middle of the top area %s", l.kind, l.x, l.y, upWhole and "whole" or "PARTIAL", upOver, upLen, downWhole and "whole" or "PARTIAL", downOver, tostring(atFoot), blocked and ("BLOCKED at " .. blocked) or "clear", tostring(stood), tostring(off))

		if IsValid(bot) then bot:Remove() end
	end
end

local ok, err = pcall(run)

for _, e in ipairs(spawned) do
	if IsValid(e) then e:Remove() end
end

if not ok then out.error = err end

return out
