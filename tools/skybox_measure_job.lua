-- skybox_measure_job.lua (NAVSKY1, MEASURE ONLY): the product command `navmeshng_nav_prepare generate replace` (NP.Start, fine 13 u grid, seeds = spawns + ground nodes + lattice + BSP floor,
-- updateBlocked) with navmeshng_navgen_skybox as asked, then what it made: areas, links, cells sampled, cells and seeds refused for lying in the room of the 3D skybox, generation seconds
-- (SysTime), the cells' arrays at 220 bytes a cell, the longest frame, the areas whose centre lies in the room (the toy), isolated areas, the ENGINE FLOOR covered (the share of the
-- engine's own areas, read BEFORE the replace, that have an area of ours within 40 u of their centre) and the areas reachable from the first spawn.
-- It puts the engine's mesh back at the end (NavMeshNG.JobUtil.RestoreMesh) unless args.keep. Nothing is written to maps/.
-- Run on a FRESH map load with a worktree mounted through tools/merged_mount.py:
--   lua_job {path = "<worktree>\\tools\\navmesh\\skybox_measure_job.lua", clock = "game", timeout_s = 900, args = {sky = 1}}
-- args: sky (1 / 0, default the convar), cell (13 = NP.FINE_CELL by default; 26 for the coarse grid), engineFile (data/<file> with the engine's rectangles when the loaded mesh is not the engine's), keep (true: leave our mesh loaded)
-- Research read: 3 (the toy) 8.1.

local A = job.args or {}
include("navmeshng/sv_jobutil.lua")

local NP = NavMeshNG.NavPrep
local cv = GetConVar("navmeshng_navgen_skybox")
local old = cv:GetString()

if A.sky ~= nil then cv:SetString(tostring(A.sky)) end

local out = {map = game.GetMap(), sky = cv:GetString()}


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

			eng[i] = {c = c, x0 = math.min(r[1], r[3]), x1 = math.max(r[1], r[3]), y0 = math.min(r[2], r[4]), y1 = math.max(r[2], r[4]), z = r[5]}

			if i % 256 == 0 then job:step() end
		end
	else
		local engAreas = navmesh.GetAllNavAreas()

		out.engineAreas = #engAreas

		for i, a in ipairs(engAreas) do
			local nw, se, c = a:GetCorner(0), a:GetCorner(2), a:GetCenter()

			eng[i] = {c = c, x0 = math.min(nw.x, se.x), x1 = math.max(nw.x, se.x), y0 = math.min(nw.y, se.y), y1 = math.max(nw.y, se.y), z = c.z}

			if i % 256 == 0 then job:step() end
		end
	end

	-- 2. the product command
	local done, res, why = false
	local t0 = SysTime()
	local started, sWhy = NP.Start({cell = A.cell or NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true, say = function() end}, function(r, w)
		res, why, done = r, w, true
	end)

	assert(started, tostring(sWhy))
	job:wait(function() return done end, 900)
	out.seconds = SysTime() - t0
	out.why = why and tostring(why)
	assert(res, "no mesh: " .. tostring(why))
	out.cellsMB = math.floor((res.cells or 0) * 220 / 1048576) -- the sampler's arrays, at the 220 bytes a cell of sv_navmem.lua (the mesh itself lives in the engine: collectgarbage cannot see it)
	assert(res, "no mesh: " .. tostring(why))
	collectgarbage("collect")
	out.cells, out.areas, out.links, out.cell = res.cells, res.areas, res.links, res.cell
	out.skyRefused, out.seedsSky, out.skyExcluded, out.skyBoxes = res.skyRefused, res.seedsSky, res.skyExcluded, res.skyBoxes
	out.seedsUsed = res.seedsUsed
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
	local covered = 0

	for i, e in ipairs(eng) do
		local a = navmesh.GetNearestNavArea(e.c, false, 40, false, true)

		if a and IsValid(a) then covered = covered + 1 end

		if i % 128 == 0 then job:step() end
	end

	out.engineCovered, out.engineCoveredPct = covered, math.floor(1000 * covered / math.max(1, #eng)) / 10

	-- the room of the 3D skybox: areas of ours with the centre inside, and the highest area
	local boxes = NP.SkyboxFor({skybox = true}, NP.SpawnPoints())

	out.box = boxes and boxes[1]

	local inBox, zmax = 0, -1e9

	for i, a in ipairs(areas) do
		local c = a:GetCenter()

		if boxes and c.x >= boxes[1][1] and c.x <= boxes[1][4] and c.y >= boxes[1][2] and c.y <= boxes[1][5] and c.z >= boxes[1][3] and c.z <= boxes[1][6] then inBox = inBox + 1 end
		if c.z > zmax then zmax = c.z end

		if i % 512 == 0 then job:step() end
	end

	out.areasInSkybox, out.zMax = inBox, zmax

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
	end
end)

if A.sky ~= nil then cv:SetString(old) end

if not ok then out.error = tostring(err) end

if not A.keep then pcall(NavMeshNG.JobUtil.RestoreMesh) end

return out
