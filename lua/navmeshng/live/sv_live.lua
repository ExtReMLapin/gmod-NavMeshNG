-- WHAT CHANGES WHILE ONE PLAYS (owner, 2026-12-30: one place for what was written again in each file). The mesh is made once; the files of this folder keep it true afterwards: the water that moves, the damage zones and the
-- way of the trains, what one can break, the doors and the hatches, the ladders that are off. Each of them says what it follows, in which state it is, and what is closed meanwhile; how they hear of the game is here.
--   L.State(id) -> {Busy, Later, Changed}     is the mesh being made; one look later (one at a time: the last one asked); tells who draws the mesh and the other addons
--   L.Listen(id, on, fn, more)                fn(ent) before an entity obeys an input or is removed, by the map, a script or the tool gun; more = {[hook] = which argument is the entity}. Nobody can take one and forget the other
--   L.Follow(id, {start, started, cleanup, created, cvar})    a mesh is ready; a generation begins; the map is cleaned up (none: start; false: nothing); an entity is made; the switch is turned
--   L.Resumes(M) -> fn                        for `started`: M.Pause(), then M.Start() when the generation ends without a new mesh. Also makes M.Again
--   L.Aside(off, on, fn, ...) -> fn's answer  runs fn with something taken off, and puts it back also when fn raises: a save sees the whole mesh
--   L.IsOne(ids, ent) -> bool                 is it a thing of the map that is in the list

NavMeshNG = NavMeshNG or {}

local L = NavMeshNG.Live or {}
NavMeshNG.Live = L

local TOLD = {AcceptInput = 1, EntityRemoved = 1}

function L.Busy()
	local NP, NB = NavMeshNG.NavPrep, NavMeshNG.NavBoot

	return NP and NP.Busy() or NB and NB.Working() or false
end

function L.State(id)
	return {
		Busy = L.Busy,
		Later = function(delay, fn) NavMeshNG.Fault.SafeTimer(id .. "_later", delay, 1, fn) end,
		Changed = function(areas)
			if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
			NavMeshNG.EmitChanged(areas)
		end
	}
end

function L.Listen(id, on, fn, more)
	for name, arg in pairs(table.Merge(table.Copy(TOLD), more or {})) do
		if on then hook.Add(name, id, function(a, b) fn(arg == 1 and a or b) end) else hook.Remove(name, id) end
	end
end

function L.Follow(id, on)
	hook.Add("NavMeshNG_MeshReady", id, function() on.start() end)
	hook.Add("NavMeshNG_GenerationStarted", id, function() on.started() end)
	if on.cleanup ~= false then hook.Add("PostCleanupMap", id, function() (on.cleanup or on.start)() end) end
	if on.created then hook.Add("OnEntityCreated", id, function(e) on.created(e) end) end
	if on.cvar then cvars.AddChangeCallback(on.cvar, function() if NavMeshNG.ReadyInfo() then on.start() end end, id) end
end

function L.Resumes(M)
	function M.Again()
		if M.State.Busy() then return M.State.Later(1, M.Again) end
		if not M.S.places then M.Start() end
	end

	return function()
		local had = M.S.places ~= nil
		M.Pause()
		if had then M.State.Later(1, function() M.Again() end) end
	end
end

function L.Aside(off, on, fn, ...)
	off()

	local function back(ok, ...)
		on()
		if not ok then error(..., 0) end

		return ...
	end

	return back(pcall(fn, ...))
end

function L.IsOne(ids, ent)
	return ids ~= nil and IsValid(ent) and ids[ent:MapCreationID()] == true
end

return L
