-- O3 (the owner: "the computation must not freeze the game"): the frame times of a generation of OUR generator run like `navmeshng_nav_prepare generate replace` (NP.Start, the
-- coroutine resumed by a Think hook, the mesh seeds of the areas loaded now) on the map loaded. Each resume of this job is one frame: job:dt() is the frame's length.
-- Result: the worst frame (ms), the 5 worst with their phase, the seconds of each phase (to weigh the progress bar, sh_navprogress.lua NPG.WEIGHTS), the areas built, then the
-- shipped mesh back (NavMeshNG.JobUtil.RestoreMesh). args = {cell = 26 | 13, yieldEvery = n (NG.YIELD_EVERY; 1e9 = the phases in one block, as before O3), msPerFrame = 8}.
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG = NavMeshNG.NavGen
local NP = NavMeshNG.NavPrep
local cvars = NavMeshNG.JobUtil.Cvars()
local savedEvery = NG.YIELD_EVERY
local out = {map = game.GetMap(), cell = A.cell or 26, yieldEvery = A.yieldEvery or NG.YIELD_EVERY}

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)
	cvars.Set("navmeshng_navprep_ms_per_frame", A.msPerFrame or 8)
	NG.YIELD_EVERY = A.yieldEvery or NG.YIELD_EVERY
	local seeds, surface = NP.MeshSeeds()
	local result, why
	local before = navmesh.GetNavAreaCount()
	-- args.seeds = "world": the spawns, the .ain ground nodes and the lattice (what `navmeshng_nav_prepare generate replace seed=spawns` and a map with no mesh use)
	local spec = A.seeds ~= "world" and {seeds = seeds, surface = surface} or nil
	out.rise = A.rise
	assert(NP.Start({replace = true, cell = out.cell, cap = 0, spec = spec, updateBlocked = true, rise = A.rise, say = function() end},
		function(res, reason) result, why = res or false, reason end))
	job:yield()

	local frames, worst, phaseTime, last = {}, 0, {}, "starting"
	local t0 = SysTime()

	while result == nil and SysTime() - t0 < 600 do
		job:yield()
		local dt = job:dt() * 1000
		local st = NP.Status()
		local phase = st and st.phase or last
		phaseTime[last] = (phaseTime[last] or 0) + dt / 1000
		last = phase
		frames[#frames + 1] = {dt, phase}
		if dt > worst then worst = dt end
	end

	table.sort(frames, function(a, b) return a[1] > b[1] end)
	out.worstMs = math.Round(worst, 1)
	out.top = {}
	for i = 1, math.min(5, #frames) do out.top[i] = string.format("%.0f ms %s", frames[i][1], frames[i][2]) end
	out.frames = #frames
	out.seconds = math.Round(SysTime() - t0, 1)
	for k, v in pairs(phaseTime) do phaseTime[k] = math.Round(v, 2) end
	out.phaseSeconds = phaseTime
	out.areasBefore = before
	out.result = result and {areas = result.areas, links = result.links, cells = result.cells, worstFrameMs = result.worstFrameMs, worstFramePhase = result.worstFramePhase} or tostring(why)

	-- O3 (the lead's find): areas with NO link at all, in or out (a slab of stairs left alone), and a few of them
	local incoming, lone, examples = {}, 0, {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, b in ipairs(a:GetAdjacentAreas()) do incoming[b:GetID()] = true end
	end
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if #a:GetAdjacentAreas() == 0 and not incoming[a:GetID()] then
			lone = lone + 1
			if #examples < 8 then
				local c = a:GetCenter()
				examples[#examples + 1] = string.format("%d,%d,%d (%dx%d)", c.x, c.y, c.z, a:GetSizeX(), a:GetSizeY())
			end
		end
		job:step()
	end
	out.lone, out.loneExamples = lone, examples
end)

NG.YIELD_EVERY = savedEvery
cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()
if not ok then error(tostring(err), 0) end
return out
