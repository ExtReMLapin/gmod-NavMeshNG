-- NM-16 (agent fmesh): on gm_lakeview, the owner's map, a soldier's path along a straight flat walk (a corridor, a street) and up a staircase on OUR generated mesh, before and after
-- the NM-16 passes. The owner: "on the generated one it is several small ones" and "close but not linked, often in the stairs".
-- Steps: the pairs are chosen on the ENGINE's mesh (fixed order: the areas by id, so every run uses the same pairs): STAIRS = two areas 64 u or more apart in height and at most 400 u
-- apart on the ground, joined by at most 10 engine links that climb at most 24 u each; FLAT = two areas at the same height (8 u), 700 u or more apart, whose engine path is at most 1.15 x the straight line.
-- Then our mesh is built TWICE in memory (navmeshng_nav_prepare generate replace: the fine grid and seed=mesh, the owner's way): once with every NM-16 convar off (the generator
-- before NM-16), once with the defaults; on each, the shortest path between the two points of every pair (Dijkstra over the links, centre to centre) and the number of areas
-- it crosses. With the defaults a soldier (NavMeshNG.Nav.MoveTo) walks one stair pair and one flat pair and must arrive.
-- Asserts: every pair has a path on the new mesh; the paths of the new mesh cross no more areas in all than the old ones; both walks answer "ok"; no Lua error.
-- Skipped on any other map. The engine's mesh is put back (NavMeshNG.JobUtil.RestoreMesh); nothing is written to maps/.

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

if game.GetMap() ~= "gm_lakeview" then
	return {skipped = true, why = "needs gm_lakeview (Workshop 3536905594)"}
end

include("navmeshng/sv_jobutil.lua")

local U, NP = NavMeshNG.JobUtil, NavMeshNG.NavPrep
local cvars = U.Cvars()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local out = {}
local OLD = {navmeshng_navgen_decomp = "greedy", navmeshng_navgen_edge_rows = 0, navmeshng_navgen_merge = 0, navmeshng_navgen_touch_links = 0, navmeshng_navgen_relink = 0, navmeshng_navgen_shift_hold = 0,
	navmeshng_navgen_prune_local = 0}
local NEW = {navmeshng_navgen_decomp = "best", navmeshng_navgen_edge_rows = 1, navmeshng_navgen_merge = 1, navmeshng_navgen_touch_links = 1, navmeshng_navgen_relink = 1, navmeshng_navgen_shift_hold = 1,
	navmeshng_navgen_prune_local = 2}

-- shortest path over the loaded mesh (centre to centre), returns the number of areas on it (nil: none) and its length
local function path(a, b)
	if not (IsValid(a) and IsValid(b)) then return nil end

	local dist, prev, open, done = {[a] = 0}, {}, {a}, {}
	local n = 0

	while #open > 0 and n < 20000 do
		local bi, best = 1, math.huge

		for i = 1, #open do
			if dist[open[i]] < best then bi, best = i, dist[open[i]] end
		end

		local x = table.remove(open, bi)

		if x == b then break end

		done[x] = true
		n = n + 1

		for _, y in ipairs(x:GetAdjacentAreas()) do
			if not done[y] then
				local d = best + x:GetCenter():Distance(y:GetCenter())

				if dist[y] == nil then open[#open + 1] = y end
				if dist[y] == nil or d < dist[y] then dist[y], prev[y] = d, x end
			end
		end

		if n % 200 == 0 then job:step() end
	end

	if dist[b] == nil then return nil end

	local count, x = 1, b

	while prev[x] do count, x = count + 1, prev[x] end

	return count, dist[b]
end

local function areaAt(p)
	return navmesh.GetNavArea(p + Vector(0, 0, 20), 100)
end

local function pickPairs()
	local list = navmesh.GetAllNavAreas()

	table.sort(list, function(x, y) return x:GetID() < y:GetID() end)

	local stairs, flat = {}, {}

	local function farFrom(set, p)
		for _, q in ipairs(set) do
			if q[1]:Distance(p) < 600 then return false end
		end

		return true
	end

	for i, a in ipairs(list) do
		if #stairs >= 3 and #flat >= 3 then break end
		if i % 50 == 0 then job:step() end

		local ca = a:GetCenter()
		-- the areas within 10 links, breadth first
		local seen, q, depth, h = {[a] = true}, {a}, {[a] = 0}, 1

		while h <= #q do
			local x = q[h]
			h = h + 1

			if depth[x] < 10 then
				for _, y in ipairs(x:GetAdjacentAreas()) do
					-- a link a soldier WALKS: it climbs at most 24 u from edge to edge (the engine's mesh also links climbs of 80 u and more, which nobody walks)
					local rise = y:GetClosestPointOnArea(x:GetCenter()).z - x:GetClosestPointOnArea(y:GetCenter()).z

					if not seen[y] and rise <= 24 then seen[y], depth[y] = true, depth[x] + 1 q[#q + 1] = y end
				end
			end
		end

		for _, b in ipairs(q) do
			local cb = b:GetCenter()
			local dz, dh = cb.z - ca.z, Vector(cb.x - ca.x, cb.y - ca.y, 0):Length()

			if #stairs < 3 and dz >= 64 and dh <= 400 and farFrom(stairs, ca) then
				stairs[#stairs + 1] = {ca, cb}

				break
			end
		end

		if #flat < 3 and farFrom(flat, ca) then
			for _, b in ipairs(list) do
				local cb = b:GetCenter()
				local straight = ca:Distance(cb)

				if math.abs(cb.z - ca.z) <= 8 and straight >= 700 and straight <= 1400 then
					local n, len = path(a, b)

					if n and len <= straight * 1.15 then
						flat[#flat + 1] = {ca, cb}

						break
					end
				end
			end
		end
	end

	return stairs, flat
end

local function build(set)
	for name, v in pairs(set) do cvars.Set(name, v) end

	-- seed=mesh takes the centres of the LOADED areas: the engine's mesh first, every time (not the mesh of the previous build)
	if NP.Replaced and NP.Replaced() then
		U.RestoreMesh()
		NP.ClearReplaced()
		job:frames(5)
	end

	local status = NP.RunCommand(nil, {"generate", "replace"})

	if status ~= "started" then error("the generation did not start: " .. tostring(status), 0) end

	job:wait(function() return not NP.Busy() end, 600)

	if not NP.last or not NP.Replaced() then error("the generation failed: " .. tostring(NP.lastFail and NP.lastFail.why), 0) end

	job:frames(5)

	return {areas = NP.last.areas, seconds = NP.last.seconds}
end

local function measure(pairs_)
	local res, total = {}, 0

	for i, p in ipairs(pairs_) do
		local n, len = path(areaAt(p[1]), areaAt(p[2]))

		res[i] = {areas = n, length = len and math.Round(len) or nil}
		total = total + (n or 1000)
	end

	return res, total
end

local function walk(p)
	local bot = NavMeshNG.API.Spawn(p[1] + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(10)

	local res, why, done

	NavMeshNG.API.Do(bot, function(b)
		res, why = NavMeshNG.Nav.MoveTo(b, p[2], {kind = "run", speed = 220, tolerance = 48, maxTime = 40})
		done = true
	end)

	local t0 = CurTime()

	while not done and CurTime() - t0 < 45 do job:sleep(0.25) end

	if IsValid(bot) then bot:Remove() end

	job:frames(3)

	return tostring(res), why and tostring(why) or nil, math.Round(CurTime() - t0, 1)
end

local ok, err = pcall(function()
	cvars.Set("navmeshng_navprep_ms_per_frame", 40)
	NavMeshNG.API.Clear()
	U.EnsureMarks(job)

	local stairs, flat = pickPairs()

	out.pairs = {stairs = #stairs, flat = #flat, first = stairs[1] and {tostring(stairs[1][1]), tostring(stairs[1][2])}}
	assert(#stairs >= 1 and #flat >= 1, "no stair or flat pair found on the engine's mesh")

	out.old = build(OLD)
	out.old.stairs, out.old.stairsAreas = measure(stairs)
	out.old.flat, out.old.flatAreas = measure(flat)

	out.new = build(NEW)
	out.new.stairs, out.new.stairsAreas = measure(stairs)
	out.new.flat, out.new.flatAreas = measure(flat)

	out.walkStairs = {walk(stairs[1])}
	out.walkFlat = {walk(flat[1])}
end)

if NP.Busy() then NP.Cancel() end
if NP.Replaced and NP.Replaced() then U.RestoreMesh() NP.ClearReplaced() end

cvars.Restore()
NavMeshNG.API.Clear()
watch.Stop()

if not ok then error(tostring(err), 0) end

out.errors = errors

for _, set in ipairs({out.new.stairs, out.new.flat}) do
	for i, r in ipairs(set) do assert(r.areas ~= nil, "a pair has no path on the new mesh (" .. i .. "): " .. util.TableToJSON(out)) end
end

assert(out.new.stairsAreas + out.new.flatAreas <= out.old.stairsAreas + out.old.flatAreas, "the new mesh's paths cross MORE areas: " .. (out.new.stairsAreas + out.new.flatAreas) .. " against " .. (out.old.stairsAreas + out.old.flatAreas))
assert(out.walkStairs[1] == "ok", "the soldier did not arrive up the stairs: " .. table.concat(out.walkStairs, " "))
assert(out.walkFlat[1] == "ok", "the soldier did not arrive along the flat walk: " .. table.concat(out.walkFlat, " "))
assert(errors == 0, errors .. " Lua errors during the job")

return out
