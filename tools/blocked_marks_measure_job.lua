-- BLOCKED-1 (bm1, 2026-11-26): what the engine's "blocked" mark and the STAIRS bit do to the paths, and whether RestoreMesh gives them back.
-- Run on a FRESH map load (the marks exist only until the first navmesh.Reset + Load):
--   lua_job realm=server path=<worktree>\tools\navmesh\blocked_marks_measure_job.lua args={pairs=200}
-- Steps: 1. count the blocked areas and the STAIRS bits of the mesh the map loaded, compute `pairs` engine paths (seed 777) ; 2. NavMeshNG.JobUtil.RestoreMesh() (the helper the jobs use),
-- wait, count again, compute the same paths ; 3. report how many paths differ and how many marks / bits survived. It changes nothing on disk (the mesh is put back at the end).
-- Result is a table; it errors only when the setup is wrong (not gm_construct / no marks to measure), the numbers are the finding.

include("navmeshng/sv_jobutil.lua")

local A = job.args or {}
local JU = NavMeshNG.JobUtil
local STAIRS = 4096
local PAIRS = A.pairs or 200
local UP = Vector(0, 0, 2)
local out = {map = game.GetMap()}

local function census()
	local c = {areas = navmesh.GetNavAreaCount(), blocked = 0, stairs = 0, ids = {}, byLib = #navmesh.GetBlockedAreas()}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:IsBlocked() then
			c.blocked = c.blocked + 1
			c.ids[#c.ids + 1] = a:GetID()
		end

		if bit.band(a:GetAttributes(), STAIRS) ~= 0 then
			c.stairs = c.stairs + 1
		end
	end

	table.sort(c.ids)

	return c
end

local pairsList = {}
local bot

local function runPaths()
	local res, path = {}, Path("Follow")
	bot = IsValid(bot) and bot or NavMeshNG.API.Spawn(pairsList[1][1] + UP, Angle(0, 0, 0), {brain = false})
	job:frames(3)

	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1] + UP)
		bot:ClearLastKnownArea()
		job:frames(2)
		local want = navmesh.GetNavArea(pr[1] + Vector(0, 0, 10), 60)
		job:wait(function() return bot:GetLastKnownArea() == want end, 1)
		local ok = path:Compute(bot, pr[2]) and path:IsValid()
		res[i] = ok and math.Round(path:GetLength()) or false

		if i % 20 == 0 then job:progress(i, #pairsList, "paths") end
	end

	return res
end

local function compare(x, y)
	local same, diff, lost, gained = 0, 0, 0, 0

	for i = 1, #pairsList do
		if x[i] and y[i] then
			if math.abs(x[i] - y[i]) <= 1 then same = same + 1 else diff = diff + 1 end
		elseif x[i] then
			lost = lost + 1
		elseif y[i] then
			gained = gained + 1
		end
	end

	return {same = same, different = diff, only_before = lost, only_after = gained}
end

local ok, err = pcall(function()
	assert(game.GetMap() == "gm_construct", "needs gm_construct (a fresh map load)")
	local before = census()
	out.before = {areas = before.areas, blocked = before.blocked, library_blocked = before.byLib, stairs = before.stairs, blocked_ids = before.ids}
	assert(before.blocked > 0, "no blocked area in the live mesh: this is not a fresh map load (the marks are already lost)")

	local all = navmesh.GetAllNavAreas()
	table.sort(all, function(a, b) return a:GetID() < b:GetID() end)
	math.randomseed(A.seed or 777)

	for i = 1, PAIRS do
		pairsList[i] = {all[math.random(#all)]:GetCenter(), all[math.random(#all)]:GetCenter()}
	end

	local p1 = runPaths()
	local p1b = runPaths()
	out.repeat_check = compare(p1, p1b) -- the measure itself: the same mesh twice

	local r = {JU.RestoreMesh()}
	job:frames(5)
	local after = census()
	out.after_restore = {ok = r[1], areas = after.areas, blocked = after.blocked, library_blocked = after.byLib, stairs = after.stairs}
	out.after_restore.paths_vs_fresh = compare(p1, runPaths())
	job:frames(120)
	local later = census()
	out.after_120_frames = {blocked = later.blocked, stairs = later.stairs}
end)

if IsValid(bot) then bot:Remove() end
if not ok then error(tostring(err), 0) end

return out
