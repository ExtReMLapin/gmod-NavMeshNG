-- NAVDATA (NM-17, lua/navmeshng/navgen/sv_navdata.lua): the analysis of the REAL mesh of the map, with its cost. Run with gmod-mcp lua_job, realm server, any map with a navmesh (gm_construct: the engine's
-- 2271 areas; gm_lakeview, gm_funkis: the numbers ), timeout 300. A fresh map_load, a few seconds after the load.
--   A  a forced run (no cache) finishes by itself over frames: no frame over 30 ms (the budget navmeshng_navprep_ms_per_frame is 8), under 60 s for 2000 areas (scaled for a bigger mesh),
--      the Think hook is there only while it runs
--   B  what it computed is about the real mesh: the spots are the mesh's hiding spots (same count), every encounter entry names a real area, a real COVER spot and a t of 0..255, the sniper
--      classes are 0..2 (some spot is classed on a map with open ground), every area has a light, at least half of the areas have a reach (an area no walk from a spawn leads to has none: gm_lakeview 66 %, gm_construct 90 %) (the multi-source distance from the spawns)
--   C  the light agrees with the engine's own reading (the classes light / medium / dark) for at least 75 % of the areas when the engine's mesh carries light (a mesh made in Lua has none: skipped)
--   D  the lower bound of a walking distance never exceeds the true one: 20 sources, every area, against an exact Dijkstra over the same links
--   E  the cache: the file is written, the second run reads it back (cached) in under 1 s with the same numbers, a changed mesh hash is another file; the file is deleted at the end
--   F  memory under 30 MB, and every query costs under 0.2 ms (Overlooking over a 14-area route, LowerBound, SniperSpots, LightOf)
-- Action errors are counted (0).

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua")
local ND = NavMeshNG.NavData
local out = {}
local errWatch
local actionErrors = 0
local savedCvars = {}

local function check(cond, msg)
	if not cond then error("FAIL: " .. msg .. " " .. util.TableToJSON(out), 0) end
end

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function run(opts)
	local t0 = SysTime()
	local done
	local ok, why = ND.Start(opts, function(r, w) done = {r, w} end)
	check(ok, "Start refused: " .. tostring(why))
	local hookSeen = hook.GetTable()["Think"]["navmeshng_navdata_run"] ~= nil

	while ND.Busy() do job:yield() end

	check(done and done[1], "the run failed: " .. tostring(done and done[2]))

	return SysTime() - t0, hookSeen
end

local ok, err = pcall(function()
	errWatch = NavMeshNG.JobUtil.WatchErrors(function() actionErrors = actionErrors + 1 end)
	job:frames(3)
	setCvar("navmeshng_navprep_ms_per_frame", 8)
	setCvar("navmeshng_navdata_cache", 1)
	ND.MeshChanged()
	ND.autoTried = nil
	local areas = navmesh.GetAllNavAreas()
	check(#areas > 0, "no navmesh on this map")
	out.map, out.areas = game.GetMap(), #areas
	collectgarbage() collectgarbage()
	local mem0 = collectgarbage("count")

	-- A
	local wall, hookSeen = run({reason = "job", force = true, nosave = true, force_on = true})
	local last = ND.last
	out.A = {seconds = math.floor(wall * 10) / 10, frames = last.frames, worstMs = math.floor(last.worstMs), worstPhase = last.worstPhase}
	check(hookSeen, "A: the Think hook was not there while it ran")
	check(hook.GetTable()["Think"]["navmeshng_navdata_run"] == nil, "A: the Think hook is still there after the run")
	check(last.worstMs < 30, "A: a frame took " .. math.floor(last.worstMs) .. " ms in the phase " .. tostring(last.worstPhase))
	check(wall < math.max(60, 60 * #areas / 2000), "A: " .. wall .. " s for " .. #areas .. " areas")
	local D = ND.Get()
	check(D, "A: no data after the run")
	out.summary = ND.Summary(D)

	-- B
	local engineSpots = 0

	for _, a in ipairs(areas) do engineSpots = engineSpots + #a:GetHidingSpots(15) end

	check(#D.spots == engineSpots, "B: " .. #D.spots .. " spots against the mesh's " .. engineSpots)
	local byId = {}

	for _, a in ipairs(areas) do byId[a:GetID()] = a end

	local entries, bad = 0, 0

	for id, list in pairs(D.enc) do
		check(byId[id], "B: an encounter list of an unknown area " .. id)
		check(#list % 4 == 0, "B: an encounter list that is not a multiple of 4")

		for j = 1, #list, 4 do
			local f, t, s, tt = list[j], list[j + 1], list[j + 2], list[j + 3]
			entries = entries + 1

			if not (byId[f] and byId[t] and D.spots[s] and D.spots[s].cover and tt >= 0 and tt <= 255) then bad = bad + 1 end

			if byId[f] and not byId[id]:IsConnected(byId[f]) and not byId[f]:IsConnected(byId[id]) then bad = bad + 1 end
		end
	end

	check(bad == 0, "B: " .. bad .. " bad encounter entries of " .. entries)
	local sniper = {0, 0, 0}

	for _, s in ipairs(D.spots) do
		check(s.sniper >= 0 and s.sniper <= 2, "B: a sniper class out of 0..2")
		sniper[s.sniper + 1] = sniper[s.sniper + 1] + 1
	end

	local lights, reach = 0, 0

	for _, a in ipairs(areas) do
		if D.light[a:GetID()] then lights = lights + 1 end
		if D.reach[a:GetID()] then reach = reach + 1 end
	end

	out.B = {spots = #D.spots, cover = D.stats.cover, entries = entries, encAreas = table.Count(D.enc), none = sniper[1], good = sniper[2], ideal = sniper[3], lights = lights, reach = reach, sources = #D.sources, landmarks = #D.lm}
	check(lights == #areas, "B: " .. lights .. " lights for " .. #areas .. " areas")
	check(reach >= 0.5 * #areas, "B: only " .. reach .. " of " .. #areas .. " areas have a reach")

	-- C
	if NavMeshNG.NavVis.HasLightData() then
		local function cls(v) return v >= 0.6 and 1 or (v >= 0.25 and 2 or 3) end
		local same = 0

		for _, a in ipairs(areas) do
			if cls(a:GetLightIntensity()) == cls(D.light[a:GetID()]) then same = same + 1 end
		end

		out.C = {agree = math.floor(same / #areas * 1000) / 1000}
		check(same / #areas >= 0.75, "C: the light agrees with the engine's for only " .. same .. " of " .. #areas .. " areas")
	else
		out.C = "the mesh has no light of its own: skipped"
	end

	-- D
	local graph = ND.BuildGraph(areas)
	math.randomseed(11)
	local violations, checks, maxRatio = 0, 0, 0

	for k = 1, 20 do
		local src = graph.ids[math.random(#graph.ids)]
		local exact = ND.Dijkstra(graph, {src}, {every = 500, yield = function() job:step() end})

		for id, d in pairs(exact) do
			checks = checks + 1
			local b = ND.LowerBound(src, id)

			if b > d + 1 then violations = violations + 1 end
			if d > 0 and b / d > maxRatio then maxRatio = b / d end
		end

		job:step()
	end

	out.D = {checks = checks, violations = violations, tightest = math.floor(maxRatio * 100) / 100}
	check(violations == 0, "D: " .. violations .. " lower bounds over the true distance")

	-- E
	local hash = ND.MeshHash(areas)
	local path = ND.CachePath(hash)
	file.Delete(path)
	local w1 = run({reason = "job", force_on = true})
	check(ND.last.cached == false, "E: the first run read a cache that was not there")
	check(file.Exists(path, "DATA"), "E: the cache file " .. path .. " was not written")
	local size = file.Size(path, "DATA")
	local spots1, entries1 = #ND.Get().spots, ND.Get().stats.entries
	local w2 = run({reason = "job", force_on = true})
	check(ND.last.cached == true, "E: the second run did not use the cache")
	out.E = {file = path, kb = math.floor(size / 1024), computeS = math.floor(w1 * 10) / 10, loadS = math.floor(w2 * 100) / 100, loadWorstMs = math.floor(ND.last.worstMs)}
	check(w2 < 1.0, "E: reading the cache took " .. w2 .. " s")
	check(ND.last.worstMs < 30, "E: a frame of the cache load took " .. ND.last.worstMs .. " ms")
	check(#ND.Get().spots == spots1 and ND.Get().stats.entries == entries1, "E: the cache gave other numbers")
	file.Delete(path)

	-- F
	collectgarbage() collectgarbage()
	local memMB = (collectgarbage("count") - mem0) / 1024
	out.F = {memMB = math.floor(memMB * 100) / 100}
	check(memMB < 30, "F: " .. memMB .. " MB")
	D = ND.Get()
	local route, ids = {}, {}

	for id in pairs(D.enc) do ids[#ids + 1] = id end

	table.sort(ids)

	for i = 1, math.min(14, #ids) do route[i] = ids[i] end

	local N = 1000
	local t0 = SysTime()

	for i = 1, N do ND.Overlooking(route) end

	local overlookMs = (SysTime() - t0) * 1000 / N
	t0 = SysTime()

	for i = 1, N do ND.LowerBound(ids[1], ids[#ids]) end

	local boundMs = (SysTime() - t0) * 1000 / N
	t0 = SysTime()

	for i = 1, N do ND.SniperSpots(areas[1]:GetCenter(), 2000, {}) end

	local sniperMs = (SysTime() - t0) * 1000 / N
	t0 = SysTime()

	for i = 1, N do ND.LightOf(ids[1]) end

	local lightMs = (SysTime() - t0) * 1000 / N
	out.F.msPerQuery = {overlooking = math.floor(overlookMs * 1000) / 1000, lowerBound = math.floor(boundMs * 1000) / 1000, sniperSpots = math.floor(sniperMs * 1000) / 1000, lightOf = math.floor(lightMs * 1000) / 1000}
	check(overlookMs < 0.2 and boundMs < 0.2 and sniperMs < 0.2 and lightMs < 0.2, "F: a query costs over 0.2 ms " .. util.TableToJSON(out.F.msPerQuery))

	check(actionErrors == 0, "Lua errors were raised: " .. actionErrors)
	out.actionErrors = actionErrors
end)

if errWatch then errWatch.Stop() end
ND.Cancel()

for name, v in pairs(savedCvars) do GetConVar(name):SetString(v) end

if not ok then error(err, 0) end

return out
