-- navshape_bench_job.lua: SHAPE or SIZE? (the owner, 2026-12-13: "is it the squareness, or just the size of the areas?")
--
-- A flat square of floor, W x W units, tiled in regular grids of rectangles: the same floor, the same links rule (each tile linked to its four neighbours), only the TILING changes.
-- For each tiling the engine's A* (Path("Follow"):Compute with a Lua cost function, as the soldiers do) goes between the same pairs of points, along x, along y and across,
-- and the job records: the wall time of one Compute, the number of calls of the cost function (= areas the search looked at), the segments and the length of the path.
--
--   shape effect = same number of tiles, different aspect  (60 x 60 against 20 x 180 against 10 x 360)
--   size effect  = same aspect (1), different number of tiles (30 x 30, 60 x 60, 120 x 120)
--
-- Run it on a map with a .nav (it needs the loaded mesh's spatial grid, see tools/navgrid_repro.lua: a mesh made after navmesh.Reset() is slow to query whatever its shape):
-- the loaded areas are removed one by one (the grid stays), the tilings are made high above the map (z = 3000), nothing is written. Reload the map afterwards.
-- lua_job {path = ..., clock = "game", timeout_s = 900}; args: {repeats = 5, size = 3000}.

local args = job.args or {}
local REPEATS = args.repeats or 5
local W = args.size or 3000
local Z = 3000

if not scripted_ents.GetStored("navmeshng_shape_bot") then
	local ENT = {Base = "base_nextbot", Type = "nextbot"}
	function ENT:Initialize() self:SetModel("models/player/combine_soldier.mdl") end
	function ENT:RunBehaviour() while true do coroutine.wait(1) end end
	scripted_ents.Register(ENT, "navmeshng_shape_bot")
end

-- the window: the centre of the loaded mesh, so the tiles stay inside the extent the engine's grid was sized for
local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	local c = a:GetCenter()
	x0, y0, x1, y1 = math.min(x0, c.x), math.min(y0, c.y), math.max(x1, c.x), math.max(y1, c.y)
end

local ox, oy = (x0 + x1) / 2 - W / 2, (y0 + y1) / 2 - W / 2

local function clear()
	for _, a in ipairs(navmesh.GetAllNavAreas()) do a:Remove() end

	for _ = 1, 60 do
		job:frames(1)

		if navmesh.GetNavAreaCount() == 0 then return end
	end

	error("the areas did not go")
end

-- cols x rows tiles over the W x W window; returns the grid of areas
local function tile(cols, rows)
	local g = {}
	local tw, th = W / cols, W / rows

	for i = 1, cols do
		g[i] = {}

		for j = 1, rows do
			local a = navmesh.CreateNavArea(Vector(ox + (i - 1) * tw, oy + (j - 1) * th, Z), Vector(ox + i * tw, oy + j * th, Z))

			assert(a, "CreateNavArea returned nil")
			g[i][j] = a
		end

		if i % 10 == 0 then job:step() end
	end

	for i = 1, cols do
		for j = 1, rows do
			local a = g[i][j]

			if i < cols then a:ConnectTo(g[i + 1][j]) g[i + 1][j]:ConnectTo(a) end
			if j < rows then a:ConnectTo(g[i][j + 1]) g[i][j + 1]:ConnectTo(a) end
		end

		if i % 10 == 0 then job:step() end
	end

	return g
end

local pairsList = { -- from, to (fractions of the window): along x, along y, across (both ways), and two longer shifted ones
	{0.1, 0.5, 0.9, 0.5, "x"}, {0.5, 0.1, 0.5, 0.9, "y"}, {0.1, 0.1, 0.9, 0.9, "diag"}, {0.9, 0.1, 0.1, 0.9, "anti"},
	{0.15, 0.3, 0.85, 0.7, "x-ish"}, {0.3, 0.15, 0.7, 0.85, "y-ish"},
}

local bot
local results = {}

local function measure(label, cols, rows)
	clear()
	local grid = tile(cols, rows)
	local n = cols * rows
	local calls = 0
	local function cost(area, from)
		calls = calls + 1

		if not IsValid(from) then return 0 end

		return (area:GetCenter() - from:GetCenter()):Length() + from:GetCostSoFar()
	end

	if not IsValid(bot) then
		bot = ents.Create("navmeshng_shape_bot")
		bot:Spawn()
		bot:Activate()
	end

	-- a first run measured the bot drifting 11 u more at every placement: the locomotion's gravity pulls it down (nothing under z = 3000) and its fall speed adds up from one pair to the next
	bot.loco:SetGravity(0)
	bot.loco:SetVelocity(Vector(0, 0, 0))

	local rec = {label = label, cols = cols, rows = rows, tiles = n, aspect = math.max(rows / cols, cols / rows), tile = string.format("%.0f x %.0f", W / cols, W / rows), pairs = {}}
	local tsum, csum, ssum, lsum, k = 0, 0, 0, 0, 0

	for _, p in ipairs(pairsList) do
		-- NOT on a tile edge (an edge belongs to two or four tiles: the lookup of the start area is then ambiguous and the thin strips refused the path): a fixed odd offset
		local s = Vector(ox + p[1] * W + 7.3, oy + p[2] * W + 3.1, Z + 2)
		local g = Vector(ox + p[3] * W + 5.9, oy + p[4] * W + 4.7, Z + 2)
		bot:SetPos(s)
		bot.loco:SetVelocity(Vector(0, 0, 0))

		-- Path:Compute starts from the bot's last known area, which the engine updates over a few frames: wait for the area under the start (the way the other benchmarks do)
		local want = navmesh.GetNavArea(s, 30)

		for _ = 1, 14 do
			job:frames(1)

			local known = bot:GetLastKnownArea()

			if IsValid(want) and IsValid(known) and known:GetID() == want:GetID() then break end
		end

		local best, c0, segs, len
		local path = Path("Follow")
		local known = bot:GetLastKnownArea()
		-- a first run showed paths SHORTER than the straight line: the bot was not at the start
		local placed = IsValid(want) and IsValid(known) and known:GetID() == want:GetID() and bot:GetPos():Distance(s) < 8

		if not placed then
			print(string.format("[navshape] WARNING %s: the bot is %.0f u from the start of pair %s", label, bot:GetPos():Distance(s), p[5]))
		end

		for _ = 1, placed and REPEATS or 0 do
			calls = 0
			local t0 = SysTime()
			local ok = path:Compute(bot, g, cost)
			local dt = SysTime() - t0

			if not ok or not path:IsValid() then best = nil break end

			if not best or dt < best then best = dt c0, segs, len = calls, #path:GetAllSegments(), path:GetLength() end
		end

		if best then
			local straight = s:Distance(g)
			rec.pairs[#rec.pairs + 1] = {p[5], ms = math.floor(best * 1e4) / 10, calls = c0, segs = segs, lenRatio = math.floor(len / straight * 1000) / 1000}
			tsum, csum, ssum, lsum, k = tsum + best, csum + c0, ssum + segs, lsum + len / straight, k + 1
		else
			rec.pairs[#rec.pairs + 1] = {p[5], failed = true, misplaced = not placed}
		end
	end

	if k > 0 then rec.avg = {ms = math.floor(tsum / k * 1e4) / 10, calls = math.floor(csum / k), segs = math.floor(ssum / k), lenRatio = math.floor(lsum / k * 1000) / 1000, usPerCall = math.floor(tsum / math.max(csum, 1) * 1e7) / 10} end

	results[#results + 1] = rec
	print(string.format("[navshape] %-34s tiles %6d  tile %-10s aspect %4.1f  avg %.1f ms  %d cost calls  %d segments  length x%.3f  %.2f us/call", label, n, rec.tile, rec.aspect,
		rec.avg and rec.avg.ms or -1, rec.avg and rec.avg.calls or -1, rec.avg and rec.avg.segs or -1, rec.avg and rec.avg.lenRatio or -1, rec.avg and rec.avg.usPerCall or -1))
end

-- SIZE: aspect 1, the number of tiles changes
measure("size: 30 x 30 (aspect 1)", 30, 30)
measure("size: 60 x 60 (aspect 1)", 60, 60)
measure("size: 120 x 120 (aspect 1)", 120, 120)
-- SHAPE: 3600 tiles, the aspect changes
measure("shape: 60 x 60 (aspect 1)", 60, 60)
measure("shape: 30 x 120 (aspect 4)", 30, 120)
measure("shape: 20 x 180 (aspect 9)", 20, 180)
measure("shape: 10 x 360 (aspect 36)", 10, 360)
-- the same strips turned the other way (the path along or across the strips)
measure("shape: 120 x 30 (aspect 4, turned)", 120, 30)
measure("shape: 360 x 10 (aspect 36, turned)", 360, 10)

if IsValid(bot) then bot:Remove() end

clear()

-- the average of a tiling over its OWN successful pairs is not comparable when a pair failed in some tilings only: compare on the pairs that worked EVERYWHERE
local okEverywhere = {}

for _, p in ipairs(pairsList) do okEverywhere[p[5]] = true end

for _, rec in ipairs(results) do
	for _, pr in ipairs(rec.pairs) do
		if pr.failed then okEverywhere[pr[1]] = nil end
	end
end

local common = {}

for _, rec in ipairs(results) do
	local t, c, s, n = 0, 0, 0, 0

	for _, pr in ipairs(rec.pairs) do
		if okEverywhere[pr[1]] then t, c, s, n = t + pr.ms, c + pr.calls, s + pr.segs, n + 1 end
	end

	common[#common + 1] = {label = rec.label, tiles = rec.tiles, aspect = rec.aspect, pairs = n, ms = n > 0 and math.floor(t / n * 10) / 10 or nil, calls = n > 0 and math.floor(c / n) or nil, segs = n > 0 and math.floor(s / n) or nil}
	print(string.format("[navshape] COMMON PAIRS %-34s tiles %6d aspect %4.1f  (%d pairs)  %.1f ms  %d cost calls  %d segments", rec.label, rec.tiles, rec.aspect, n, n > 0 and t / n or -1, n > 0 and c / n or -1, n > 0 and s / n or -1))
end

return {common = common, results = results}
