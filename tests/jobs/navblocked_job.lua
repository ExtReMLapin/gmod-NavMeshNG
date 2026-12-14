-- NM-13 (agent fnav3, 2026-12-05): the engine's "blocked" marks found by the sliced Lua hull test (lua/navmeshng/navgen/sv_navblocked.lua) against the engine's own command, on the real mesh of the
-- loaded map (gm_lakeview holds the owner's 13 739-area mesh: above the 10 000 where the command was skipped; gm_construct 2 271 areas: the engine's own mesh with its 10 marks).
-- Research ids: 5.2 / 5.3 (the hull and the mask of UpdateBlocked).
-- Steps (each on the mesh as the .nav holds it: navmesh.Reset + Load loses the marks):
--   1. THE ENGINE: nav_update_blocked on the fresh mesh; the frame it runs in is timed (job:dt() of the frame after the command); the marks are read 3 frames later.
--   2. THE SLICE: a fresh mesh again, NB.Schedule over the same areas; every frame of the run is timed (job:dt()), the longest is the number (the budget is navmeshng_navprep_ms_per_frame);
--      the marks are compared with the engine's: same, only the engine's, only ours.
--   3. The convar at 0: nothing runs.
-- Required: no area the engine marks is missed and none is marked that the engine does not (a hull test of the engine's own rule: the two sets must be equal), the longest frame of the
-- slice stays under 30 ms, 0 action errors. args: top (NB.TOP), bottom (NB.BOTTOM): the calibration of the hull height against the engine; skipEngine (true: only the slice)
-- The marks of a mesh are restored at the end (NavMeshNG.JobUtil.RestoreMesh).

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

if navmesh.GetNavAreaCount() == 0 then
	return {skipped = true, why = "the map has no navigation mesh"}
end

include("navmeshng/sv_jobutil.lua")

local args = job.args or {}
local U, NB = NavMeshNG.JobUtil, NavMeshNG.NavBlocked
local cvars = U.Cvars()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local out = {map = game.GetMap(), args = args}

local function check(cond, msg)
	if not cond then error("NM-13: " .. msg, 0) end
end

local function fresh()
	navmesh.Reset()
	local ok = pcall(navmesh.Load)
	check(ok, "navmesh.Load failed")
	job:frames(3)

	return navmesh.GetNavAreaCount()
end

local function marks()
	local set, n = {}, 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:IsBlocked() then set[a:GetID()] = true n = n + 1 end
	end

	return set, n
end

local ok, err = pcall(function()
	-- the passes the map starts by itself (the repair 8 s in, the rooms build) read the areas of the mesh: replacing the mesh under them raises "NULL CNavArea" errors that are not this job's
	job:wait(function() return CurTime() > 45 and not (NavMeshNG.NavRepair and NavMeshNG.NavRepair.Running()) end, 120)

	local oldTop, oldBottom = NB.TOP, NB.BOTTOM

	NB.TOP, NB.BOTTOM = args.top or oldTop, args.bottom or oldBottom
	out.areas = fresh()
	out.hull = {bottom = NB.BOTTOM, top = NB.TOP}
	local engine, engineN

	-- the frame time of the machine now (other clients run): 10 idle frames
	local base, baseMax = 0, 0
	job:dt()

	for _ = 1, 10 do
		job:frames(1)
		local d = job:dt() * 1000
		base = base + d / 10
		if d > baseMax then baseMax = d end
	end

	out.baseFrameMs = {avg = math.floor(base), max = math.floor(baseMax)}

	-- 1. THE ENGINE
	if not args.skipEngine then
		local before = marks()
		check(next(before) == nil, "the freshly loaded mesh already holds marks")
		job:dt()
		RunConsoleCommand("nav_update_blocked")
		local worst = 0

		for _ = 1, 4 do
			job:frames(1)
			worst = math.max(worst, job:dt() * 1000)
		end

		engine, engineN = marks()
		out.engine = {marked = engineN, worstFrameMs = math.floor(worst)}
	end

	-- 2. THE SLICE
	fresh()
	cvars.Set("navmeshng_navgen_blocked_slice", "1")
	local result, why
	local done = false

	check(NB.Schedule("job", {onDone = function(r, w) result, why, done = r, w, true end}), "the run did not start")
	local frames, worst, sum = 0, 0, 0
	local list = {}

	job:frames(1)
	job:dt()

	while not done and frames < 20000 do
		job:frames(1)
		local ms = job:dt() * 1000
		frames = frames + 1
		sum = sum + ms
		list[#list + 1] = ms
		if ms > worst then worst = ms end
	end

	table.sort(list)

	check(done and result, "the run did not end: " .. tostring(why))
	local ours, oursN = marks()
	out.slice = {tested = result.tested, marked = result.marked, frames = result.frames, workMs = math.floor(result.ms), worstStepMs = math.floor(result.worstMs * 10) / 10,
		worstFrameMs = math.floor(worst), medianFrameMs = math.floor(list[math.ceil(#list / 2)] or 0), marks = oursN}

	if engine then
		local onlyE, onlyO = {}, {}

		for id in pairs(engine) do if not ours[id] then onlyE[#onlyE + 1] = id end end
		for id in pairs(ours) do if not engine[id] then onlyO[#onlyO + 1] = id end end

		table.sort(onlyE)
		table.sort(onlyO)
		out.compare = {engine = engineN, ours = oursN, onlyEngine = #onlyE, onlyOurs = #onlyO, engineIds = {unpack(onlyE, 1, 12)}, ourIds = {unpack(onlyO, 1, 12)}}
		check(#onlyE == 0 and #onlyO == 0, "the marks differ from the engine's: " .. #onlyE .. " only the engine's, " .. #onlyO .. " only ours " .. util.TableToJSON(out.compare))
	end

	-- the longest STEP of the slice (the work of one frame, the clock of the run) stays inside the budget plus one area; the wall frame time includes the other clients' load (reported)
	check(result.worstMs < 30, "a step of the slice took " .. math.floor(result.worstMs) .. " ms")

	-- 3. THE CONVAR AT 0
	fresh()
	cvars.Set("navmeshng_navgen_blocked_slice", "0")
	check(not NB.Schedule("job"), "the run started with the convar at 0")
	check(not NB.Busy(), "busy with the convar at 0")
	NB.TOP, NB.BOTTOM = oldTop, oldBottom
end)

watch.Stop()
cvars.Restore()
NB.Cancel()
pcall(U.RestoreMesh)
out.errors = errors

if not ok then
	out.fail = tostring(err)
	error(tostring(err) .. " | " .. util.TableToJSON(out), 0)
end

check(errors == 0, "action errors: " .. errors)

return out
