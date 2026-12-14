-- water_measure_job.lua (NAVWATER1 + NAVISLAND1, MEASURE ONLY): the product command `navmeshng_nav_prepare generate replace` (NP.Start, fine 13 u grid, seeds = spawns + ground nodes + lattice + BSP floor,
-- updateBlocked) with navmeshng_navgen_water as asked, then what it made:
--   * areas, links, cells sampled, seeds refused for lying under deep water, cells refused, generation seconds (SysTime), the Lua memory kept after a collect (KB), the longest frame
--   * the ENGINE FLOOR covered: the share of the engine's own areas (read BEFORE the replace) that have an area of ours within 40 u of their centre; apart: the engine areas that lie
--     under DEEP water (the soldier's rule: more than 64 u of water over the centre, a trace down with MASK_WATER) and the others
--   * isolated areas (no link in or out)
--   * NAVISLAND1: the areas a forward walk (every link, jump and drop included) from the spawn cannot reach, by region (on the engine's floor / dry off it / wet) and by what keeps them apart
--     (one-way exit only, touching a reachable area but unlinked, near one, far from every one)
-- It puts the engine's mesh back at the end (NavMeshNG.JobUtil.RestoreMesh) unless args.keep. Nothing is written to maps/.
-- Run on a FRESH map load with a worktree mounted through tools/merged_mount.py:
--   lua_job {path = "<worktree>\\tools\\navmesh\\water_measure_job.lua", clock = "game", timeout_s = 900, args = {water = 1}}
-- args: water (1 / 0, default the convar), depth (navmeshng_navgen_water_depth), engineFile (data/<file> with the engine's rectangles when the loaded mesh is not the engine's), keep (true: leave our mesh loaded, for navmesh_lint_job.lua and the walks)
-- Research read: 8.0 8.1 (the water measure) NM-7.

local A = job.args or {}
include("navmeshng/sv_jobutil.lua")

local NP = NavMeshNG.NavPrep
local cv, cd = GetConVar("navmeshng_navgen_water"), GetConVar("navmeshng_navgen_water_depth")
local old, oldDepth = cv:GetString(), cd:GetString()

if A.water ~= nil then cv:SetString(tostring(A.water)) end
if A.depth ~= nil then cd:SetString(tostring(A.depth)) end

local out = {map = game.GetMap(), water = cv:GetString()}
local band = bit.band
local DEEP = 64

local function depthAt(c)
	local tr = util.TraceLine({start = c + Vector(0, 0, 1000), endpos = c, mask = MASK_WATER})

	if tr.AllSolid or tr.StartSolid then return 1000 end

	return tr.Hit and tr.HitPos.z - c.z or 0
end

local ok, err = pcall(function()
	-- 1. the engine's mesh, before the replace
	local eng = {}

	if A.engineFile then
		-- the real engine mesh of a map whose loaded mesh is not the engine's (gm_lakeview here holds a mesh made by our generator): the rectangles read OFFLINE from the .nav backup
		-- by tools/strips_lib.py read_nav, {areas = {{x0, y0, x1, y1, z}, ...}} in data/<file>
		local t = util.JSONToTable(file.Read(A.engineFile, "DATA"))

		out.engineAreas = #t.areas

		for i, r in ipairs(t.areas) do
			local c = Vector((r[1] + r[3]) / 2, (r[2] + r[4]) / 2, r[5])

			eng[i] = {c = c, x0 = math.min(r[1], r[3]), x1 = math.max(r[1], r[3]), y0 = math.min(r[2], r[4]), y1 = math.max(r[2], r[4]), z = r[5], deep = depthAt(c) > DEEP, wet = false}

			if i % 256 == 0 then job:step() end
		end
	else
		local engAreas = navmesh.GetAllNavAreas()

		out.engineAreas = #engAreas

		for i, a in ipairs(engAreas) do
			local nw, se, c = a:GetCorner(0), a:GetCorner(2), a:GetCenter()

			eng[i] = {c = c, x0 = math.min(nw.x, se.x), x1 = math.max(nw.x, se.x), y0 = math.min(nw.y, se.y), y1 = math.max(nw.y, se.y), z = c.z, deep = depthAt(c) > DEEP, wet = a:IsUnderwater()}

			if i % 256 == 0 then job:step() end
		end
	end

	local engDeep = 0

	for i = 1, #eng do if eng[i].deep then engDeep = engDeep + 1 end end

	out.engineDeep, out.engineUnderwaterFlag = engDeep, 0

	for i = 1, #eng do if eng[i].wet then out.engineUnderwaterFlag = out.engineUnderwaterFlag + 1 end end

	-- a hash of the engine's rectangles for "is this point on the engine's floor"
	local HC, hash = 256, {}

	for i, e in ipairs(eng) do
		for gx = math.floor(e.x0 / HC), math.floor(e.x1 / HC) do
			for gy = math.floor(e.y0 / HC), math.floor(e.y1 / HC) do
				local k = gx * 100003 + gy
				local l = hash[k]

				if not l then l = {} hash[k] = l end

				l[#l + 1] = i
			end
		end
	end

	local function onEngineFloor(c)
		local l = hash[math.floor(c.x / HC) * 100003 + math.floor(c.y / HC)]

		for _, i in ipairs(l or {}) do
			local e = eng[i]

			if c.x >= e.x0 - 4 and c.x <= e.x1 + 4 and c.y >= e.y0 - 4 and c.y <= e.y1 + 4 and math.abs(c.z - e.z) <= 60 then return true end
		end

		return false
	end

	-- 2. the product command
	local done, res, why = false
	local t0 = SysTime()
	local started, sWhy = NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true, say = function() end}, function(r, w)
		res, why, done = r, w, true
	end)

	assert(started, tostring(sWhy))
	job:wait(function() return done end, 900)
	out.seconds = SysTime() - t0
	out.cellsMB = math.floor((res.cells or 0) * 220 / 1048576) -- the sampler's arrays, at the 220 bytes a cell of sv_navmem.lua (the mesh itself lives in the engine: collectgarbage cannot see it)
	assert(res, "no mesh: " .. tostring(why))
	collectgarbage("collect")
	out.cells, out.areas, out.links, out.cell = res.cells, res.areas, res.links, res.cell
	out.waterRefused, out.seedsWater = res.waterRefused, res.seedsWater
	out.workedMs = res.worstMs
	out.crouch, out.hidespots = res.crouch, res.hidespots
	job:frames(3)

	-- 3. the mesh made
	local areas = navmesh.GetAllNavAreas()
	local n = #areas
	local idx = {}

	for i, a in ipairs(areas) do idx[a:GetID()] = i end

	local adj, inc, deg = {}, {}, {}

	for i, a in ipairs(areas) do
		local o = {}

		for _, b in ipairs(a:GetAdjacentAreas()) do
			local j = idx[b:GetID()]

			if j then
				o[#o + 1] = j
				inc[j] = inc[j] or {}
				inc[j][#inc[j] + 1] = i
			end
		end

		adj[i] = o

		if i % 256 == 0 then job:step() end
	end

	local isolated = 0

	for i = 1, n do
		if #adj[i] == 0 and #(inc[i] or {}) == 0 then isolated = isolated + 1 end
	end

	out.isolated = isolated

	-- engine floor covered: an area of ours within 40 u of the centre of an engine area
	local covered, coveredDry, dryTotal, coveredDeep, coveredXY = 0, 0, 0, 0, 0

	for i, e in ipairs(eng) do
		local a = navmesh.GetNearestNavArea(e.c, false, 40, false, true)

		local ax = navmesh.GetNearestNavArea(e.c, true, 40, false, false) -- the same, the height ignored: the mean height of a big engine rectangle over a slope is not the floor

		if ax and IsValid(ax) then coveredXY = coveredXY + 1 end

		if a and IsValid(a) then
			covered = covered + 1

			if e.deep then coveredDeep = coveredDeep + 1 else coveredDry = coveredDry + 1 end
		end

		if not e.deep then dryTotal = dryTotal + 1 end

		if i % 128 == 0 then job:step() end
	end

	out.engineCovered, out.engineCoveredPct = covered, math.floor(1000 * covered / math.max(1, #eng)) / 10
	out.engineNotDeep, out.engineNotDeepCovered, out.engineNotDeepPct = dryTotal, coveredDry, math.floor(1000 * coveredDry / math.max(1, dryTotal)) / 10
	out.engineDeepCovered = coveredDeep
	out.engineCoveredXY = coveredXY

	-- 4. NAVISLAND1: the walk from the spawn
	local spawn
	for _, e in ipairs(ents.GetAll()) do
		if string.sub(e:GetClass(), 1, 12) == "info_player_" then spawn = e:GetPos() break end
	end

	local start = spawn and navmesh.GetNearestNavArea(spawn, false, 10000, false, true)

	out.spawn = spawn and string.format("%d %d %d", spawn.x, spawn.y, spawn.z)

	if start then
		local reach, queue, qh = {}, {idx[start:GetID()]}, 1

		reach[queue[1]] = true

		while qh <= #queue do
			local i = queue[qh]
			qh = qh + 1

			for _, j in ipairs(adj[i]) do
				if not reach[j] then reach[j] = true queue[#queue + 1] = j end
			end

			if qh % 512 == 0 then job:step() end
		end

		out.reachable = #queue
		out.unreachable = n - #queue

		-- components of the unreachable areas (undirected)
		local comp, comps = {}, {}

		for s = 1, n do
			if not reach[s] and not comp[s] then
				local members, q, h = {s}, {s}, 1

				comp[s] = #comps + 1

				while h <= #q do
					local i = q[h]
					h = h + 1

					for _, j in ipairs(adj[i]) do
						if not reach[j] and not comp[j] then comp[j] = #comps + 1 q[#q + 1] = j members[#members + 1] = j end
					end

					for _, j in ipairs(inc[i] or {}) do
						if not reach[j] and not comp[j] then comp[j] = #comps + 1 q[#q + 1] = j members[#members + 1] = j end
					end
				end

				comps[#comps + 1] = members
			end

			if s % 512 == 0 then job:step() end
		end

		out.components = #comps

		-- distance of a sample of each component to the reachable mesh
		local function nearestReachable(a)
			local c = a:GetCenter()
			local best = 1e9

			for _, b in ipairs(navmesh.Find(c, 200, 60, 60) or {}) do
				local j = idx[b:GetID()]

				if j and reach[j] then
					local d = b:GetClosestPointOnArea(c):Distance(c)

					if d < best then best = d end
				end
			end

			return best
		end

		local byRegion = {engine = {areas = 0}, dry = {areas = 0}, wet = {areas = 0}}
		local byCause = {}
		local big = {}

		for ci, members in ipairs(comps) do
			-- the cause of the component
			local exit = false

			for _, i in ipairs(members) do
				for _, j in ipairs(adj[i]) do
					if reach[j] then exit = true break end
				end

				if exit then break end
			end

			local cause

			if exit then
				cause = "one-way exit (a drop or a jump out; nothing leads in)"
			else
				local best, step = 1e9, math.max(1, math.floor(#members / 12))

				for k = 1, #members, step do
					local d = nearestReachable(areas[members[k]])

					if d < best then best = d end
				end

				cause = best <= 30 and "touches the reachable mesh (<= 30 u) and is not linked" or best <= 200 and "near the reachable mesh (30 to 200 u): a wall, a prop, a step too high" or "far from the reachable mesh (> 200 u): its own island"
			end

			local rc = {engine = 0, dry = 0, wet = 0}

			for _, i in ipairs(members) do
				local a = areas[i]
				local c = a:GetCenter()
				local r

				if onEngineFloor(c) then
					r = "engine"
				elseif band(util.PointContents(c + Vector(0, 0, 2)), MASK_WATER) ~= 0 then
					r = "wet"
				else
					r = "dry"
				end

				rc[r] = rc[r] + 1
				byRegion[r].areas = byRegion[r].areas + 1
				byRegion[r][cause] = (byRegion[r][cause] or 0) + 1
			end

			byCause[cause] = (byCause[cause] or 0) + #members

			if #members >= 40 then
				local c = areas[members[1]]:GetCenter()

				big[#big + 1] = {n = #members, at = string.format("%d %d %d", c.x, c.y, c.z), cause = cause, engine = rc.engine, dry = rc.dry, wet = rc.wet}
			end

			job:step()
		end

		table.sort(big, function(a, b) return a.n > b.n end)

		local top = {}

		for i = 1, math.min(15, #big) do top[i] = big[i] end

		out.byRegion, out.byCause, out.bigComponents, out.top = byRegion, byCause, #big, top

		local sizes = {1, 0, 0, 0, 0}
		sizes = {s1 = 0, s2_9 = 0, s10_39 = 0, s40_199 = 0, s200 = 0}

		for _, m in ipairs(comps) do
			local k = #m

			if k == 1 then sizes.s1 = sizes.s1 + 1 elseif k < 10 then sizes.s2_9 = sizes.s2_9 + 1 elseif k < 40 then sizes.s10_39 = sizes.s10_39 + 1 elseif k < 200 then sizes.s40_199 = sizes.s40_199 + 1 else sizes.s200 = sizes.s200 + 1 end
		end

		out.componentSizes = sizes
	end
end)

if A.water ~= nil then cv:SetString(old) end
if A.depth ~= nil then cd:SetString(oldDepth) end

if not ok then out.error = tostring(err) end

if not A.keep then pcall(NavMeshNG.JobUtil.RestoreMesh) end

return out
