-- strips_search_job.lua (NAVSOTA1 R1 (d), MEASURE ONLY): what the area count and shape cost the engine's A* on `walks` start/goal pairs.
-- The pairs are drawn as tools/walk_job.lua draws them (areas of the main component, not underwater, not blocked, 300 to 2500 u apart, per-walk seed seed * 1000 + w), so they are the
-- shipped walk pairs for the mesh in memory. Nothing is written to maps/. The mesh is the one in memory: either the map's own, or (args.generate) the one of OUR generator built in memory with the
-- command's own options (`navmeshng_nav_prepare generate replace`: fine grid, seeds from the spawns, the nodes, the lattice and the BSP floor), which REPLACES the loaded mesh until the map is reloaded.
-- For each pair the engine's A* (Path:Compute with a Lua cost function that copies the engine's default cost: distance between area centres, a step penalty) is run 3 times; the job records
--   calls      cost callbacks = edges the search looked at
--   expanded   distinct areas that were expanded (the `from` of a callback) = nodes taken off the open list
--   seen       distinct areas looked at (expanded or only opened)
--   crossed    areas on the path (distinct areas of the path segments)
--   segments   path segments (waypoints the soldier steers to)
--   length     path length in u,   ms_native  Path:Compute without a Lua cost (best of 3)
-- args: generate (bool), walks (30), seed (4242), tag, save_pairs (bool: write the start/goal coordinates), load_pairs (bool: use those coordinates, snapped to the nearest area).
-- Output: data/navmeshng_strips/<map>_search_<tag>.json, and the summary as the return value.
-- Research read: R1 (d).

local A = job.args or {}
local WALKS = A.walks or 30
local SEED = A.seed or 4242
local TAG = A.tag or "mesh"
local NP = NavMeshNG.NavPrep

if A.generate then
	if A.maxCells then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NavMeshNG.NavGen.DEFAULTS.maxCells = A.maxCells end -- NAVDECOMP1: args.maxCells = 400 (the longest side of a rectangle, in cells; default 96)

	local done, res, why = false
	local ok, err = NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function(r, reason) res, why, done = r, reason, true end)

	if not ok then return {error = tostring(err)} end

	while not done do job:frames(1) end

	if not res then return {error = "generation failed: " .. tostring(why)} end

	job:frames(30)
	job:wait(function() return navmesh.GetNavAreaCount() > 0 end, 5)
end

if not scripted_ents.GetStored("navmeshng_strips_bot") then
	local ENT = {Base = "base_nextbot", Type = "nextbot"}
	function ENT:Initialize() self:SetModel("models/player/combine_soldier.mdl") end
	function ENT:RunBehaviour() while true do coroutine.wait(1) end end
	scripted_ents.Register(ENT, "navmeshng_strips_bot")
end

local areasAll = navmesh.GetAllNavAreas()
local out = {map = game.GetMap(), tag = TAG, areas = #areasAll, pairs = {}}

-- the main component, as walk_job.lua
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

		if head % 500 == 0 then job:step() end
	end
end

out.main_component = #main
local list = {}

if A.load_pairs then
	local t = util.JSONToTable(file.Read(string.format("navmeshng_strips/%s_pairs.json", game.GetMap()), "DATA") or "[]")

	for _, p in ipairs(t) do list[#list + 1] = {Vector(p[1], p[2], p[3]), Vector(p[4], p[5], p[6])} end
else
	for w = 1, WALKS do
		math.randomseed(SEED * 1000 + w)
		local sa, ga, sp, gp

		for _ = 1, 200 do
			sa, ga = main[math.random(#main)], main[math.random(#main)]
			sp, gp = sa:GetCenter(), ga:GetCenter()
			local d = sp:Distance(gp)

			if d > 300 and d < 2500 then break end
		end

		list[#list + 1] = {sp, gp}
	end

	if A.save_pairs then
		local t = {}

		for _, p in ipairs(list) do t[#t + 1] = {p[1].x, p[1].y, p[1].z, p[2].x, p[2].y, p[2].z} end

		file.CreateDir("navmeshng_strips")
		file.Write(string.format("navmeshng_strips/%s_pairs.json", game.GetMap()), util.TableToJSON(t))
	end
end

local bot = ents.Create("navmeshng_strips_bot")
bot:SetPos(main[1]:GetCenter() + Vector(0, 0, 4))
bot:Spawn()
bot:Activate()
job:frames(5)

if not IsValid(bot) then return {error = "bot invalid"} end

local calls, expanded, nexp, seenAreas, nseen = 0, {}, 0, {}, 0

local function lcost(area, from, ladder, elev, len)
	calls = calls + 1

	if not IsValid(from) then return 0 end

	local fid = from:GetID()

	if not expanded[fid] then expanded[fid] = true nexp = nexp + 1 end

	if not bot.loco:IsAreaTraversable(area) then return -1 end

	local aid = area:GetID()

	if not seenAreas[aid] then seenAreas[aid] = true nseen = nseen + 1 end

	local dist = len > 0 and len or (area:GetCenter() - from:GetCenter()):Length()
	local dz = from:ComputeAdjacentConnectionHeightChange(area)

	if dz >= 18 then
		if dz >= 58 then return -1 end

		dist = dist * 6
	elseif dz < -200 then
		return -1
	end

	return dist + from:GetCostSoFar()
end

for i, p in ipairs(list) do
	local s, g = p[1], p[2]
	local sa = navmesh.GetNearestNavArea(s, false, 300, false, true)
	local ga = navmesh.GetNearestNavArea(g, false, 300, false, true)
	local rec = {i = i, from = {s.x, s.y, s.z}, to = {g.x, g.y, g.z}}

	if not IsValid(sa) or not IsValid(ga) then
		rec.status = "nosnap"
	else
		local sp, gp = sa:GetClosestPointOnArea(s), ga:GetClosestPointOnArea(g)
		bot:SetPos(sp + Vector(0, 0, 2))

		for _ = 1, 14 do
			job:frames(1)
			local k = bot:GetLastKnownArea()

			if IsValid(k) and k:GetID() == sa:GetID() then break end
		end

		if not (IsValid(bot:GetLastKnownArea()) and bot:GetLastKnownArea():GetID() == sa:GetID()) then
			rec.status = "notstarted"
		else
			local path = Path("Follow")
			path:SetMinLookAheadDistance(300)
			local best = 1e9

			for _ = 1, 3 do
				local t = SysTime()
				path:Compute(bot, gp)
				best = math.min(best, (SysTime() - t) * 1000)
			end

			if not path:IsValid() then
				rec.status = "nopath"
			else
				calls, expanded, nexp, seenAreas, nseen = 0, {}, 0, {}, 0
				local ok2 = path:Compute(bot, gp, lcost)
				local segs, crossed, cr = 0, 0, {}

				for _, sg in pairs(path:GetAllSegments()) do
					segs = segs + 1

					if IsValid(sg.area) and not cr[sg.area:GetID()] then cr[sg.area:GetID()] = true crossed = crossed + 1 end
				end

				rec.status = ok2 and "ok" or "nopath_lua"
				rec.calls, rec.expanded, rec.seen, rec.crossed, rec.segments, rec.length, rec.ms_native = calls, nexp, nseen, crossed, segs, path:GetLength(), best
			end
		end
	end

	out.pairs[#out.pairs + 1] = rec
end

bot:Remove()

local function med(t)
	table.sort(t)

	return #t > 0 and t[math.ceil(#t / 2)] or 0
end

local function mean(t)
	local s = 0

	for _, v in ipairs(t) do s = s + v end

	return #t > 0 and s / #t or 0
end

local cols = {"calls", "expanded", "seen", "crossed", "segments", "length", "ms_native"}
local sum = {ok = 0, total = #out.pairs}
local vals = {}

for _, c in ipairs(cols) do vals[c] = {} end

for _, r in ipairs(out.pairs) do
	if r.status == "ok" then
		sum.ok = sum.ok + 1

		for _, c in ipairs(cols) do vals[c][#vals[c] + 1] = r[c] end
	end
end

for _, c in ipairs(cols) do sum[c] = {median = med(vals[c]), mean = mean(vals[c])} end

out.summary = sum
file.CreateDir("navmeshng_strips")
file.Write(string.format("navmeshng_strips/%s_search_%s.json", game.GetMap(), TAG), util.TableToJSON(out))

return {map = out.map, tag = TAG, areas = out.areas, main_component = out.main_component, summary = sum}
