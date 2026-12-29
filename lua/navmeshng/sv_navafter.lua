-- What follows a generation: the save, the in/out map, the rooms, the send of the mesh to the players. The bar of the generation (sv_navprep.lua) goes on through all of it and says "done" once nothing
-- works any more (owner, 2026-12-27: with "done" at the end of the areas alone, he ticked a drawing that was not computed yet).
--   NA.Begin(job)                     the generation is over, its job hands its bar over      NA.Job() -> that job, nil when nothing follows
--   NA.Working() -> phase | nil       what still works on the fresh mesh (a new part computed after a generation is added there); NavWave.Working asks it
--   NA.Step() -> phase, share | nil   that, then the send of the mesh to the players
--   NA.Progress(phase, done, total) -> taken    the passes feed the bar; false: there is none, the pass shows its own
--   NA.Bar(j, phase, done, total, finished, ok)   the bar of a job of one phase (the in/out map, the rooms): that one, else its own, kept in j.bar
--   NA.Tick(), NA.Stop()              one look (every 0.25 s); the bar is given up without a word (another generation starts)

NavMeshNG = NavMeshNG or {}

local NA = NavMeshNG.NavAfter or {}
NavMeshNG.NavAfter = NA

NA.TIMER = "navmeshng_navafter"

local job

function NA.Job()
	return job
end

function NA.Working()
	local boot, zones, rooms, prep = NavMeshNG.NavBoot, NavMeshNG.ZonesServer, NavMeshNG.RoomsServer, NavMeshNG.NavPrep

	if boot and boot.Working() or NavMeshNG.ReadyInfo() == nil then return "saving" end -- the save
	if zones and zones.Busy() then return "zones" end
	if rooms and rooms.Busy() then return "rooms" end

	local hiding, blocked = NavMeshNG.Require("NavHiding"), NavMeshNG.Require("NavBlocked")

	-- the cover points, the blocked marks
	if prep and prep.Busy() or hiding and hiding.Busy() or blocked and blocked.Busy() then return "saving" end
end

function NA.Step()
	local phase = NA.Working()

	if phase then return phase end

	local wave = NavMeshNG.NavWave
	local sent = wave and wave.SendPct()

	if sent then return "sending", sent end
end

function NA.Stop()
	job = nil
	timer.Remove(NA.TIMER)
	hook.Remove("PlayerInitialSpawn", NA.TIMER)
end

function NA.Tick()
	if not job then return NA.Stop() end

	local NP, j = NavMeshNG.NavPrep, job
	local phase, share = NA.Step()

	if phase then
		j.progress:Update(phase, share or 0, 1, SysTime())
		NP.SendProgress(j)
	else
		NA.Stop()
		j.progress:Finish(true)
		NP.SendProgress(j, true)
	end
end

function NA.Begin(j)
	NA.Stop()
	job = j
	NavMeshNG.SafeTimer(NA.TIMER, 0.25, 0, NA.Tick)

	-- who joins meanwhile sees the bar too
	if NavMeshNG.NavPrep.EveryoneSees(j) then
		NavMeshNG.Fault.Hook("PlayerInitialSpawn", NA.TIMER, function(ply) NavMeshNG.NavPrep.SendProgressTo(ply) end)
	end
end

function NA.Progress(phase, done, total)
	if not job then return false end

	job.progress:Update(phase, done, total, SysTime())
	NavMeshNG.NavPrep.SendProgress(job)

	return true
end

-- a failure (ok == false) always has a line of its own
function NA.Bar(j, phase, done, total, finished, ok)
	local NP = NavMeshNG.NavPrep

	if not (NP and NP.SendProgress) or ok ~= false and NA.Progress(phase, done, total) then return end

	if not j.bar then
		j.bar = {progress = NavMeshNG.NavProgress.New({[phase] = 1}), sendAt = 0, everyone = NavMeshNG.NavBoot ~= nil and NavMeshNG.NavBoot.ProgressForAll()}
	end

	if finished then
		j.bar.progress:Finish(ok)
		NP.SendProgress(j.bar, true)
	else
		j.bar.progress:Update(phase, done, total, SysTime())
		NP.SendProgress(j.bar)
	end
end

hook.Add("NavMeshNG_GenerationStarted", NA.TIMER, function() NA.Stop() end)
