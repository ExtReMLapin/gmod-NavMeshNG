-- WHAT CHANGES WHILE ONE PLAYS (owner, 2026-12-30: one place for what was written again in each file). The mesh is made once; the files of this folder keep it true afterwards: the water that moves, the damage zones and the
-- way of the trains, what one can break, the doors and the hatches, the ladders that are off. Each of them says what it follows, in which state it is, and what is closed meanwhile; how they hear of the game is here.
--   L.State(id) -> {Busy, Later, Changed}     is the mesh being made; one look later (one at a time: the last one asked); tells who draws the mesh and the other addons
--   L.Listen(id, on, fn, more)                fn(ent) before an entity obeys an input or is removed, by the map, a script or the tool gun; more = {[hook] = which argument is the entity}. Nobody can take one and forget the other
--   L.Follow(id, {start, started, created, cvar, held, state})    a mesh is ready, a moment after the map is cleaned up, the switch is turned; a generation begins (each end of it announces the mesh that is there); an entity is
--                                             made. held() = the areas it holds closed or marked: what they were before a cleanup or the switch is told once it has started again (CONTRACT.md: a way that opens is always told)
--   L.Note(area) -> note / L.Find(note) -> area | nil    an area by its number and its place: after another mesh (navmesh.Load, a backup) the number is another area's. What is kept from one look to the next is a note
--   L.Notes(areas) -> {[id] = note}           of {[id] = area}
--   L.Found(notes) -> {area, ...}             of such a table, those that are still there
--   L.Aside(off, on, fn, ...) -> fn's answer  runs fn with something taken off, and puts it back also when fn raises: a save sees the whole mesh
--   L.IsOne(ids, ent) -> bool                 is it a thing of the map that is in the list
--   L.Breaks(id, fn | nil) / L.TellBreak(ent)    fn(ent) when a pane (func_breakable_surf) that was asked to tell breaks. A bullet that breaks one makes no hook of the game run, and the entity stays (gm_fugu_lawson)

NavMeshNG = NavMeshNG or {}

local L = NavMeshNG.Live or {}
NavMeshNG.Live = L

local TOLD = {AcceptInput = 1, EntityRemoved = 1}

function L.State(id)
	return {
		Busy = NavMeshNG.MeshBusy,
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
	local function again()
		if not NavMeshNG.ReadyInfo() then return end -- the one to come says so

		local was = on.held and on.held() or {}
		on.start()
		if #was > 0 then on.state.Changed(was) end
	end

	hook.Add("NavMeshNG_MeshReady", id, function() on.start() end)
	hook.Add("NavMeshNG_GenerationStarted", id, function() on.started() end)
	hook.Add("PostCleanupMap", id, function() NavMeshNG.Fault.SafeTimer(id .. "_cleanup", 0.1, 1, again) end)
	if on.created then hook.Add("OnEntityCreated", id, function(e) on.created(e) end) end
	if on.cvar then cvars.AddChangeCallback(on.cvar, again, id) end
end

function L.Note(area)
	local c = area:GetCenter()

	return {id = area:GetID(), x = c.x, y = c.y, z = c.z}
end

function L.Find(n)
	local a = navmesh.GetNavAreaByID(n.id)
	if not IsValid(a) then return nil end

	local c = a:GetCenter()

	return math.abs(c.x - n.x) + math.abs(c.y - n.y) + math.abs(c.z - n.z) < 1 and a or nil
end

function L.Notes(areas)
	local notes = {}
	for id, a in pairs(areas) do notes[id] = L.Note(a) end

	return notes
end

-- the areas of a list of notes that are still there
function L.Found(notes)
	local list = {}
	for _, n in pairs(notes) do list[#list + 1] = L.Find(n) end

	return list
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

-- An output is added to the pane, once: it sends an input the engine does not know to the pane itself, and we stop it there. One hook for all who listen: the first answer would keep the others from hearing
local BROKEN = "navmeshng_broken"
local told = setmetatable({}, {__mode = "k"}) -- the panes that have the output
L.hears = L.hears or {} -- [id] = fn

function L.TellBreak(ent)
	if told[ent] or ent:GetClass() ~= "func_breakable_surf" then return end

	told[ent] = true
	ent:SetKeyValue("OnBreak", "!self," .. BROKEN .. ",,0,-1")
end

function L.Breaks(id, fn)
	L.hears[id] = fn

	if next(L.hears) == nil then return hook.Remove("AcceptInput", BROKEN) end

	hook.Add("AcceptInput", BROKEN, function(ent, input)
		if input ~= BROKEN then return end

		for _, f in pairs(table.Copy(L.hears)) do f(ent) end

		return true
	end)
end

return L
