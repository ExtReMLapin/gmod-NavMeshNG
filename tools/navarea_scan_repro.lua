-- navarea_scan_repro.lua: standalone repro (no addon needed), server realm, any map.
--
-- CLAIM: once the map's loaded mesh has been thrown away (navmesh.Reset(), or area:Remove() on every loaded area) and a mesh is built again with
-- navmesh.CreateNavArea, the cost of CNavArea:IsValid() and of CNavArea:GetAdjacentAreas() grows linearly with the POSITION of the area in the
-- engine's list (navmesh.GetAllNavAreas() order): ~0.4 us for IsValid at the start of a 22 500 area list, ~6 us at the end; GetAdjacentAreas ~1 us
-- then ~44 us. When the same areas are ADDED to the loaded mesh, the cost is flat. Calls that do not push a CNavArea (GetID, GetCenter, GetSizeX,
-- GetCostSoFar...) stay flat in both cases. A path cost function that calls IsValid on the areas it gets therefore costs O(areas) per edge, and the
-- A* O(visited areas x areas). The mechanism is NOT known (the Valve SDK source has no such scan; GMod's own binding is closed source).
--
-- HOW TO RUN: on a map WITH a .nav file (gm_construct), freshly loaded, in the server realm (run this file with lua_exec_file, or include it):
--   REPRO_MODE = "add"    (default) the grid is added to the loaded mesh: the cost is FLAT (about 0.3 us for IsValid, 0.6 us for GetAdjacentAreas)
--   REPRO_MODE = "reset"  navmesh.Reset() first, then the grid: the cost grows with the position of the area in the list
--   REPRO_TILES = 150     a 150 x 150 grid of small areas (22 500), linked 4-ways, high above the map (z = 8000)
-- WHAT IT DOES: adds the grid, then ONE SECOND LATER (timer: the slowdown only shows once a frame has passed since the creation; measured in the same
-- frame, the "reset" mode looks flat) times IsValid / GetAdjacentAreas / GetID over 20 areas taken at 1 %, 10 %, 25 %, 50 %, 75 %, 99 % of the list and
-- prints the table to the server console (also left in the global REPRO_RESULT).
-- It writes NOTHING to disk and never saves the mesh. Reload the map afterwards (the "reset" mode destroys the loaded mesh in memory).
--
-- RESULT on gm_construct, srcds x64, 2026-12-13 (microseconds per call, position 1 % -> 99 % of the list):
--   "add":   IsValid 0.34 -> 0.28    GetAdjacentAreas 0.88 -> 0.57    (2 271 loaded + 22 500 added)
--   "reset": IsValid 0.37 -> 5.74    GetAdjacentAreas 1.06 -> 43.87   (22 500 added)
-- Removing the loaded areas one by one (area:Remove(), then a frame later the grid) gives the same slope as "reset", even with ONE old area left alive.
-- has the whole study.

local TILES = REPRO_TILES or 150
local REPS = REPRO_REPS or 3000

if REPRO_MODE == "reset" then navmesh.Reset() end

local loadedCount = navmesh.GetNavAreaCount()
local added = {}
local x0, y0, Z, S = -2000, -2000, 8000, 12

local grid = {}

for i = 1, TILES do
	grid[i] = {}

	for j = 1, TILES do
		local a = navmesh.CreateNavArea(Vector(x0 + i * S, y0 + j * S, Z), Vector(x0 + i * S + S - 2, y0 + j * S + S - 2, Z))

		assert(a, "CreateNavArea returned nil")
		grid[i][j] = a
		added[#added + 1] = a
	end
end

for i = 1, TILES do
	for j = 1, TILES do
		if i < TILES then grid[i][j]:ConnectTo(grid[i + 1][j]) grid[i + 1][j]:ConnectTo(grid[i][j]) end
		if j < TILES then grid[i][j]:ConnectTo(grid[i][j + 1]) grid[i][j + 1]:ConnectTo(grid[i][j]) end
	end
end

local function measure()
local areas = navmesh.GetAllNavAreas()
local n = #areas

local function at(frac, op)
	local base = math.max(1, math.min(n - 20, math.floor(n * frac)))
	local t0 = SysTime()

	for _ = 1, REPS do
		for k = 0, 19 do
			local a = areas[base + k]

			if op == "IsValid" then IsValid(a) elseif op == "GetAdjacentAreas" then a:GetAdjacentAreas() else a:GetID() end
		end
	end

	return math.floor((SysTime() - t0) / (REPS * 20) * 1e8) / 100
end

print(string.format("[navarea_scan_repro] mode %s, map %s: %d areas (%d loaded + %d added); microseconds per call, 20 areas taken at each position of the list", REPRO_MODE or "add", game.GetMap(), n, loadedCount, #added))
print("[navarea_scan_repro] position   IsValid   GetAdjacentAreas   GetID")

local out = {}

for _, f in ipairs({0.01, 0.1, 0.25, 0.5, 0.75, 0.99}) do
	local row = {position = f, IsValid = at(f, "IsValid"), GetAdjacentAreas = at(f, "GetAdjacentAreas"), GetID = at(f, "GetID")}

	out[#out + 1] = row
	print(string.format("[navarea_scan_repro] %5.0f %%   %7.2f   %16.2f   %5.2f", f * 100, row.IsValid, row.GetAdjacentAreas, row.GetID))
end

REPRO_RESULT = {mode = REPRO_MODE or "add", areas = n, loaded = loadedCount, added = #added, rows = out}

for _, a in ipairs(added) do if IsValid(a) then a:Remove() end end
end

REPRO_RESULT = nil
timer.Simple(1, measure)

return {mode = REPRO_MODE or "add", started = true, note = "read the [navarea_scan_repro] lines in the server console one second later, then reload the map"}
