-- navgrid_repro.lua: a standalone repro, no addon needed (plain Garry's Mod Lua, server realm).
--
-- CLAIM: a navmesh built with navmesh.CreateNavArea after navmesh.Reset() is 25 to 40 times slower to query than the same areas loaded from a .nav file, because the engine's spatial grid
-- is never sized for them: CNavMesh::AddNavArea, when the grid is empty, calls AllocateGrid(0, 0, 0, 0): a grid of ONE cell, every area in it, every lookup scans every area.
-- (Valve source-sdk-2013, src/game/server/nav_mesh.cpp, CNavMesh::AddNavArea and CNavMesh::AllocateGrid; the only places that size the grid from the real extent are the .nav loader
-- (nav_file.cpp) and the engine's own generation (nav_generate.cpp, CreateNavAreasFromNodes): none is reachable from Lua.)
--
-- HOW TO RUN (any map that has a .nav file, a dedicated server or a listen server, `sv_cheats` not needed):
--     lua_openscript navgrid_repro.lua            (file in garrysmod/lua/), or paste it in the server console with lua_run, or include() it from a test.
-- It does not write any file. It DESTROYS the loaded mesh in memory twice: run `changelevel <map>` afterwards to get the .nav back.
--
-- WHAT IT DOES: times the same four queries on (1) the mesh as loaded from the .nav, then on a copy of the same areas (same corners, same links) created with CreateNavArea
-- (2) after navmesh.Reset() (REPRO_MODE = "reset", the default), or (3) after removing the loaded areas one by one with area:Remove() WITHOUT a Reset (REPRO_MODE = "remove":
-- the loaded grid survives). One mode per run, `changelevel` between the runs. Expected if the claim is true: (2) many times slower than (1), (3) about as fast as (1).

local N_POINTS, REPEATS = 800, 20

local seed = 12345
local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648 return seed / 2147483648 end

local function snapshot()
	local list = navmesh.GetAllNavAreas()
	local index, rows = {}, {}

	for i, a in ipairs(list) do index[a:GetID()] = i end

	for i, a in ipairs(list) do
		local c = {}

		for k = 0, 3 do local v = a:GetCorner(k) c[k] = Vector(v.x, v.y, v.z) end

		local adj = {}

		for _, o in ipairs(a:GetAdjacentAreas()) do adj[#adj + 1] = index[o:GetID()] end

		rows[i] = {c = c, adj = adj}
	end

	return rows
end

local function points(rows)
	local pts = {}

	for i = 1, N_POINTS do
		local r = rows[1 + math.floor(rnd() * #rows)]
		local x = (r.c[0].x + r.c[2].x) / 2 + (rnd() - 0.5) * 60
		local y = (r.c[0].y + r.c[2].y) / 2 + (rnd() - 0.5) * 60

		pts[i] = Vector(x, y, r.c[0].z + 10)
	end

	return pts
end

local function time(fn, pts)
	local t0 = SysTime()
	local n = 0

	for _ = 1, REPEATS do
		for i = 1, #pts do fn(pts[i]) n = n + 1 end
	end

	return (SysTime() - t0) / n * 1e6
end

local function bench(label, pts)
	local areas = navmesh.GetAllNavAreas()
	local sample = {}

	for i = 1, math.min(#areas, N_POINTS) do sample[i] = areas[1 + math.floor(rnd() * #areas)] end

	local out = {
		label = label, areas = navmesh.GetNavAreaCount(),
		GetNearestNavArea_us = time(function(p) return navmesh.GetNearestNavArea(p, false, 100, false, true) end, pts),
		Find_us = time(function(p) return navmesh.Find(p, 200, 40, 40) end, pts),
		GetNavArea_us = time(function(p) return navmesh.GetNavArea(p, 20) end, pts),
	}

	local t0, n = SysTime(), 0

	for _ = 1, REPEATS do
		for i = 1, #sample do local adj = sample[i]:GetAdjacentAreas() n = n + 1 end
	end

	out.GetAdjacentAreas_us = (SysTime() - t0) / math.max(n, 1) * 1e6

	return out
end

local function rebuild(rows, how)
	if how == "reset" then
		navmesh.Reset()
	else
		for _, a in ipairs(navmesh.GetAllNavAreas()) do a:Remove() end
	end

	local made = {}

	for i, r in ipairs(rows) do
		local a = navmesh.CreateNavArea(r.c[0], r.c[2])

		a:SetCorner(1, r.c[1])
		a:SetCorner(3, r.c[3])
		made[i] = a
	end

	for i, r in ipairs(rows) do
		for _, j in ipairs(r.adj) do made[i]:ConnectTo(made[j]) end
	end
end

local rows = snapshot()
assert(#rows > 0, "this map has no navmesh loaded: use a map with a .nav file")

local pts = points(rows)
local mode = REPRO_MODE or "reset" -- "reset" (default) or "remove"; reload the map (changelevel) between the two runs: each one destroys the loaded mesh in memory
local results = {bench("1. loaded from the .nav", pts)}

rebuild(rows, mode)

if mode == "reset" then
	results[2] = bench("2. same areas, CreateNavArea after navmesh.Reset()", pts)
else
	results[2] = bench("3. same areas, CreateNavArea after area:Remove() of the loaded ones (no Reset)", pts)
end

for _, r in ipairs(results) do
	print(string.format("[navgrid_repro] %-72s areas=%d  GetNearestNavArea %.1f us  Find %.1f us  GetNavArea %.1f us  GetAdjacentAreas %.1f us",
		r.label, r.areas or 0, r.GetNearestNavArea_us or 0, r.Find_us or 0, r.GetNavArea_us or 0, r.GetAdjacentAreas_us or 0))
end

return results
