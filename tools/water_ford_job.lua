-- water_ford_job.lua (NAVWATER1, MEASURE ONLY): does the water rule leave the soldier's way over SHALLOW water as it was?
-- Builds the product mesh twice on the loaded map (navmeshng_nav_prepare generate replace, NP.Start: first with navmeshng_navgen_water 0, then 1), and for the same routes compares what a soldier gets:
--   * the routes: random pairs of areas of the walking mesh made without the rule that a path crosses at least `minWet` shallow areas on (centre under 8 to DEEP u of water: the soldier wades it),
--     at most `maxLen` u long; the first `routes` found, kept as positions, so both meshes answer the same question
--   * per mesh and route: does a path exist, its length, the number of shallow segments on it, and (with args.walk) does a real soldier arrive (NavMeshNG.Nav.MoveTo, as the gate's walks) and in how long
--   * the cells of shallow water of the first mesh that the second still has (an area of ours within 13 u of each shallow-cell sample)
-- Puts the engine's mesh back at the end (NavMeshNG.JobUtil.RestoreMesh). Run on a FRESH map load:
--   lua_job {path = "<worktree>\\tools\\navmesh\\water_ford_job.lua", clock = "game", timeout_s = 1200, args = {routes = 6, walk = true}}
-- Research read: 8.1; lua/navmeshng/soldier/sv_nav.lua DEEP_WATER (read only).

local A = job.args or {}
include("navmeshng/sv_jobutil.lua")

local JU = NavMeshNG.JobUtil
local NP = NavMeshNG.NavPrep
local cv = GetConVar("navmeshng_navgen_water")
local old = cv:GetString()
local DEEP = 64
local out = {map = game.GetMap()}
local UP = Vector(0, 0, 1)

local function depthAt(c)
	local tr = util.TraceLine({start = c + Vector(0, 0, 1000), endpos = c, mask = MASK_WATER})

	if tr.AllSolid or tr.StartSolid then return 1000 end

	return tr.Hit and tr.HitPos.z - c.z or 0
end

local function generate(water)
	cv:SetString(tostring(water))

	local done, res, why = false
	local started, sWhy = NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true, say = function() end}, function(r, w) res, why, done = r, w, true end)

	assert(started, tostring(sWhy))
	job:wait(function() return done end, 900)
	assert(res, "no mesh: " .. tostring(why))
	job:frames(3)

	return res
end

local function pathOf(a, b)
	local p = Path("Follow")
	local probe = NavMeshNG.API.Spawn(a:GetCenter() + UP * 2, Angle(0, 0, 0), {brain = false})

	job:frames(2)

	local ok = p:Compute(probe, b:GetCenter()) and p:IsValid()
	local len, wet, segs = 0, 0, 0

	if ok then
		len = p:GetLength()

		for _, s in ipairs(p:GetAllSegments()) do
			segs = segs + 1
			local d = depthAt(s.pos)

			if d > 8 and d <= DEEP then wet = wet + 1 end
		end
	end

	probe:Remove()

	return ok, len, wet, segs
end

local spawned = {}
local function walk(from, to)
	local bot = NavMeshNG.API.Spawn(from + UP * 2, Angle(0, 0, 0), {brain = false})
	local result, reason
	local t0 = CurTime()

	spawned[#spawned + 1] = bot
	job:frames(3)
	NavMeshNG.API.Do(bot, function(self) result, reason = NavMeshNG.Nav.MoveTo(self, to, {speed = 200, tolerance = 48, maxTime = 60}) end)
	JU.WaitGameUntil(job, function() return result ~= nil end, 70)

	local took = CurTime() - t0
	local ok = result ~= nil and NavMeshNG.Move.Verdict(result) == "arrived"

	bot:Remove()

	return ok, took, tostring(result)
end

local ok, err = pcall(function()
	local routes = {}

	-- 1. the mesh without the rule: the routes and the shallow cells
	out.noRule = generate(0).areas

	local areas = navmesh.GetAllNavAreas()
	local spawn
	for _, e in ipairs(ents.GetAll()) do if string.sub(e:GetClass(), 1, 12) == "info_player_" then spawn = e:GetPos() break end end

	local start = navmesh.GetNearestNavArea(spawn, false, 10000, false, true)
	local reach, queue, qh = {[start:GetID()] = true}, {start}, 1

	while qh <= #queue do
		for _, b in ipairs(queue[qh]:GetAdjacentAreas()) do
			if not reach[b:GetID()] then reach[b:GetID()] = true queue[#queue + 1] = b end
		end

		qh = qh + 1

		if qh % 512 == 0 then job:step() end
	end

	local pool, shallow = {}, {}

	for i, a in ipairs(queue) do
		local d = depthAt(a:GetCenter())

		if d > 8 and d <= DEEP then shallow[#shallow + 1] = a:GetCenter() elseif d <= 8 then pool[#pool + 1] = a end

		if i % 256 == 0 then job:step() end
	end

	out.reachable, out.shallowAreas, out.dryAreas = #queue, #shallow, #pool

	math.randomseed(4242)

	local tries = 0

	while #routes < (A.routes or 6) and tries < (A.tries or 600) and #pool > 1 do
		tries = tries + 1

		local a, b = pool[math.random(#pool)], pool[math.random(#pool)]
		local d = a:GetCenter():Distance(b:GetCenter())

		if d > 300 and d < (A.maxLen or 1500) then
			local okp, len, wet = pathOf(a, b)

			if okp and wet >= (A.minWet or 3) and len < (A.maxLen or 1500) * 1.6 then
				routes[#routes + 1] = {from = a:GetCenter(), to = b:GetCenter(), len0 = len, wet0 = wet}
			end
		end
	end

	out.routesFound, out.tries = #routes, tries

	-- the shallow samples of the first mesh
	local samples = {}

	for i = 1, #shallow, math.max(1, math.floor(#shallow / 400)) do samples[#samples + 1] = shallow[i] end

	-- walks on the first mesh
	for i, r in ipairs(routes) do
		if A.walk then r.arrived0, r.t0 = walk(r.from, r.to) end

		job:step()
	end

	-- 2. the mesh with the rule
	out.withRule = generate(1).areas

	local kept = 0

	for i, p in ipairs(samples) do
		local a = navmesh.GetNearestNavArea(p, false, 13, false, true)

		if a and IsValid(a) then kept = kept + 1 end

		if i % 64 == 0 then job:step() end
	end

	out.shallowSamples, out.shallowKept = #samples, kept

	for i, r in ipairs(routes) do
		local a = navmesh.GetNearestNavArea(r.from, false, 200, false, true)
		local b = navmesh.GetNearestNavArea(r.to, false, 200, false, true)

		if a and b then
			r.exists1, r.len1, r.wet1 = pathOf(a, b)
		end

		if A.walk then r.arrived1, r.t1 = walk(r.from, r.to) end

		job:step()
	end

	for _, r in ipairs(routes) do
		r.from, r.to = string.format("%d %d %d", r.from.x, r.from.y, r.from.z), string.format("%d %d %d", r.to.x, r.to.y, r.to.z)
	end

	out.routes = routes
end)

cv:SetString(old)

for _, b in ipairs(spawned) do if IsValid(b) then b:Remove() end end

if not ok then out.error = tostring(err) end

pcall(NavMeshNG.JobUtil.RestoreMesh)

return out
