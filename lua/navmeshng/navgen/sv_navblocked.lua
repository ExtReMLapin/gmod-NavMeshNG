-- NM-13 (agent fnav3, 2026-12-05): the engine's "blocked" marks of a navmesh made in Lua, found over several frames.
-- Research read: (5.2: UpdateBlocked hull MIN(size / 2 - 5, 16); 5.3: MASK_NPCSOLID_BRUSHONLY, doors and breakables ignored)
-- item 8 (the same expression in three copies of the SDK)
--
-- WHY. A mesh built in memory (NG.ToNavMesh, the snapshot / cache readers) starts with none of the engine's "blocked" marks: an area whose centre is in solid is walkable for every
-- path until the engine's own test has run. The engine's test is the console command `nav_update_blocked` (one frame, every area: 6.6 s on a mesh of 39 561 areas, measured), and it
-- takes the window fixed to a door for a wall: the floor of an open door stays red (gm_late; owner, 2026-12-29). So it is only used when this test is off.
-- WHAT. The same test in Lua, a few hundred areas a frame (the budget `navmeshng_navprep_ms_per_frame`, a timer that exists only while it runs): the hull the engine uses
-- (half width MIN(size / 2 - 5, 16) on each axis, NB.BOTTOM to NB.TOP u over the centre, calibrated on the engine's marks) is traced in place against the world and the solid entities
-- except breakables, doors (what the engine ignores), sliding gates and what is fixed to a door or a gate; an area it does not fit in gets `MarkAsBlocked()`, and the attribute bit NAV_MESH_NAV_BLOCKER that call also sets (the engine's own
-- marks never carry it: FIX-4 of sv_jobutil.lua) is taken off again unless the area had it. Marks only: nothing is written to maps/.
--
--   NB.Wanted() -> bool                       navmeshng_navgen_blocked_slice
--   NB.Hull(area) -> halfX, halfY             (pure) the half widths of the hull
--   NB.Start(areas, opts, onDone) -> true | false, why    the sliced run (opts.every: areas between two looks at the clock, default 25); onDone(result | nil, why)
--                                             result = {tested, marked, skipped, frames, worstMs, ms}
--   NB.Schedule(reason, opts) -> true | false, why        the run over the mesh in memory that lives now
--   NB.Ask(reason) -> "sliced" | "command" | nil   what whoever laid a mesh down calls: every mark that a new mesh lacks
--   NB.LockedDoors() -> n                     gives the locked prop_door_rotating the game's own red again
--   NB.Loaded()                               the same for a mesh the game read as the map loaded, and takes off the red a window of a door left
--   NB.IsWall(ent) -> bool                    does it make the area it stands on red
--   NB.Step() / NB.Busy() / NB.Cancel() / NB.Mark(area)
--   NB.FuncNav(reason) -> {avoid, prefer, blocker} | nil   NM-14: puts back the marks of the map's func_nav_* brushes on a mesh that replaced the old one (navmeshng_navgen_func_nav)
--   NB.KeepMarks() / LookAtMarks() / GiveBack()   the engine wipes every mark under a func_nav_avoid / prefer: watch for a second; a look; put back what is gone
--   NB.Hold(area, mark, who) -> note | nil / NB.Drop(note, mark, who)    a mark of the moment (AVOID, TRANSIENT, NB.NAV_BLOCKER: a red that lasts) and its end, after a GiveBack; nil: somebody else had put it there
-- Test seams: NB.State.Test(area) -> bool, NB.State.Mark(area), NB.State.Clock() -> s, NB.State.Count() -> areas in the mesh, NB.State.FuncNavEntities() -> the func_nav_* brushes, NB.State.CostAreas() -> the areas of
-- those that give a cost, NB.State.Now() -> game time.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navgen_blocked_slice", "1", "NM-13: the engine's 'blocked' marks (an area whose centre is inside solid) of a navmesh the addon made itself are found over several frames by the same hull test as the engine's (a few hundred areas a frame, navmeshng_navprep_ms_per_frame), which knows that the window of a door is the door, and a sliding gate too; as a map loads, the marks its doors got wrong in the mesh the game read are put right. 0 = the engine's own command nav_update_blocked, up to 10 000 areas (it does them in one frame: 6.6 s for 39 561), nothing above: the floor of a door with a window stays blocked")

NavMeshNG.AddCvar("navmeshng_navgen_func_nav", "1", "NM-14: after our generator (or a snapshot / cache reader) laid a new mesh down, the map's func_nav_avoid, func_nav_prefer and func_nav_blocker brushes mark its areas again (the engine only marks when a brush spawns or gets an input: measured on gm_lakeview, a brush that existed before the replacement left 0 marks on the 13 610 new areas). The engine's own code does it: Enable (avoid, prefer) or BlockNav (blocker) is fired once per brush that did not start disabled. The engine takes every other mark (crouch, stairs, avoid...) off the areas of a func_nav_avoid or func_nav_prefer each time one of them is made or switched: they are put back at once. 0 = the new mesh keeps no func_nav_* mark, and nothing is put back")

local NB = {}
NavMeshNG.NavBlocked = NB

NB.HALF_WIDTH = 16 -- the engine's HalfHumanWidth
NB.MIN_HALF = 0.5
NB.BOTTOM = 30 -- u over the centre: CALIBRATED against the engine's own command (not the step height 18 / crouch height 55 of the SDK constants: those marked 11 areas more on gm_construct and 5 more on gm_lakeview)
NB.TOP = 40 -- every pair bottom 26 to 35 / top 33 to 44 gives exactly the engine's marks on both meshes (gm_construct 10 of 10, 0 extra; gm_lakeview 4 of 4, 0 extra): the middle of that range
NB.NAV_BLOCKER = 65536
local GIVEN = bit.bor(NB.NAV_BLOCKER, 268435456, 0x80000000) -- the marks somebody asked for: MarkAsBlocked, a locked prop_door_rotating, a func_nav_blocker
NB.EVERY = 25
NB.MAX_COMMAND = 10000 -- areas: the engine's command does them all in one frame (6.6 s for 39 561)
NB.State = {}

local MASK = MASK_NPCSOLID_BRUSHONLY
local IGNORED = {func_door = true, func_door_rotating = true, prop_door_rotating = true, func_breakable = true, func_breakable_surf = true, func_physbox = true}
-- a gate, a garage door (d1_canals_11, ep1_c17_01): what opens is never a wall, but the engine's test does not know them for doors. A func_tracktrain is a wall while it stands there: nearly all are real
-- trains and lifts (d1_trainstation_06: 69 areas in the cars), and the game takes the red off by itself a few seconds after one has left
local GATES = {func_movelinear = true, momentary_door = true} -- the same entity under two names
local running

function NB.Wanted()
	return (NavMeshNG.Cvar("navmeshng_navgen_blocked_slice") or 0) > 0
end

function NB.Hull(area)
	local hx = math.Clamp(area:GetSizeX() / 2 - 5, NB.MIN_HALF, NB.HALF_WIDTH)
	local hy = math.Clamp(area:GetSizeY() / 2 - 5, NB.MIN_HALF, NB.HALF_WIDTH)

	return hx, hy
end

local res = {}
local from = Vector(0, 0, 0)
local to = Vector(0, 0, 0)
local mins, maxs = Vector(0, 0, NB.BOTTOM), Vector(0, 0, NB.TOP)

-- the world and the solid entities the engine's test does not skip: players, NPCs, doors and breakables are no wall
-- What is fixed to a door is the door: the engine's own test does not know that, and the window of a door (gm_late, a func_reflective_glass) made its floor red for ever.
function NB.IsWall(ent)
	local first = ent
	if ent:IsWorld() then return true end
	if ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() then return false end
	while IsValid(ent) do
		if IGNORED[ent:GetClass()] or GATES[ent:GetClass()] then return false end

		ent = ent:GetParent()
	end

	return not NavMeshNG.NavBreak.Is(first) -- what one can break: its links are cut while it stands (sv_navbreak.lua)
end

local tr = {start = from, endpos = to, mask = MASK, output = res, mins = mins, maxs = maxs, filter = NB.IsWall}

NB.State.Test = function(area)
	if not IsValid(area) then
		return false
	end

	local hx, hy = NB.Hull(area)
	local c = area:GetCenter()

	from:SetUnpacked(c.x, c.y, c.z)
	to:SetUnpacked(c.x, c.y, c.z)
	mins:SetUnpacked(-hx, -hy, NB.BOTTOM)
	maxs:SetUnpacked(hx, hy, NB.TOP)
	util.TraceHull(tr)

	return res.StartSolid == true
end

-- FIX-4 (sv_jobutil.lua): MarkAsBlocked also sets NAV_MESH_NAV_BLOCKER, which the engine's own marks never carry
NB.State.Mark = function(area)
	local had = bit.band(area:GetAttributes(), NB.NAV_BLOCKER) ~= 0

	area:MarkAsBlocked()

	if not had then
		area:RemoveAttributes(NB.NAV_BLOCKER)
	end
end

-- A mark of the moment and who asked for it: it is there until the last of them drops it. One that was there before is a mapper's or another addon's: nobody's here, and never taken off.
-- A red keeps its attribute: without it the game takes the red off within 0.1 s where nothing solid stands (measured)
local held = {} -- [area id] = {note, [mark] = {[who] = true}}

local function put(area, mark)
	local marks = bit.bor(area:GetAttributes(), mark)
	if mark == NB.NAV_BLOCKER then area:MarkAsBlocked() end -- on an area that has the bit it adds it once more, into the next one (measured)
	NB.SetMarks(area, marks)
end

function NB.Hold(area, mark, who)
	local L = NavMeshNG.Live
	local h = held[area:GetID()]
	if not h or not L.Find(h.note) then h = {note = L.Note(area)} end

	if not h[mark] then
		if bit.band(area:GetAttributes(), mark) ~= 0 then return nil end
		h[mark] = {}
	end

	held[h.note.id], h[mark][who] = h, true
	put(area, mark)

	return h.note
end

function NB.Drop(note, mark, who)
	local h = held[note.id]
	local by = h and h[mark]
	if not by then return end

	by[who] = nil
	if next(by) then return end

	h[mark] = nil
	local area = NavMeshNG.Live.Find(note)
	if not area then return end

	local marks = bit.band(area:GetAttributes(), bit.bnot(mark))
	-- MarkAsUnblocked takes the red of everybody off, and the game does not put its own back (measured: a locked prop_door_rotating): not where one of theirs is left, nor inside a wall
	if mark == NB.NAV_BLOCKER and bit.band(marks, GIVEN) == 0 and not NB.State.Test(area) then area:MarkAsUnblocked() end
	NB.SetMarks(area, marks)
end

NB.State.Clock = SysTime

NB.State.Count = function()
	return navmesh.GetNavAreaCount()
end

local FUNC_NAV = {func_nav_avoid = "avoid", func_nav_prefer = "prefer", func_nav_blocker = "blocker"}
local FUNC_NAV_INPUT = {func_nav_avoid = {"Enable"}, func_nav_prefer = {"Enable"}, func_nav_blocker = {"BlockNav"}}

NB.State.FuncNavEntities = function()
	local list = {}

	for class in pairs(FUNC_NAV) do
		for _, e in ipairs(ents.FindByClass(class)) do
			list[#list + 1] = e
		end
	end

	return list
end

-- NM-14 (NAVREVIEW1-d). The engine marks the areas of a func_nav_avoid / func_nav_prefer (FUNC_COST) and of a func_nav_blocker (blocked + NAV_MESH_NAV_BLOCKER) when the brush spawns or
-- receives Enable / BlockNav, never when a new mesh appears: measured on gm_lakeview, brushes made before `navmeshng_nav_prepare generate replace` left FUNC_COST 0 and blocked 0 on the 13 610
-- new areas, 3 s later too, while the same brushes made AFTER the mesh marked exactly the areas whose centre was inside (1 = 1). Firing the input again makes the engine do the marking
-- on the mesh that exists now (measured: Enable 0 -> 1 on a mesh of 13 610 areas, BlockNav 0 -> 2 on a mesh made after the brush), with its own team and box rules, so nothing of the engine's rule is copied here. A brush with start_disabled is
-- skipped (the map enables it itself; a brush a map script disabled LATER cannot be told apart and is enabled again: the limit, documented). func_nav_attribute_region,
-- func_nav_required and func_nav_connection_blocker cannot even be created in this build (ents.Create answers NULL: measured), func_nav_avoidance_obstacle and func_nav_prerequisite mark nothing.
-- Returns the counts per kind, or nil when navmeshng_navgen_func_nav is 0.
function NB.FuncNav(reason)
	if (NavMeshNG.Cvar("navmeshng_navgen_func_nav") or 0) <= 0 then
		return nil
	end

	local r = {avoid = 0, prefer = 0, blocker = 0, reason = reason}

	for _, e in ipairs(NB.State.FuncNavEntities()) do
		if IsValid(e) then
			local class = e:GetClass()
			local kind = FUNC_NAV[class]
			local off = e:GetInternalVariable("start_disabled") == true or e:GetInternalVariable("StartDisabled") == true

			if kind and not off then
				for _, input in ipairs(FUNC_NAV_INPUT[class]) do e:Fire(input) end

				r[kind] = r[kind] + 1
			end
		end
	end

	return r
end

-- The engine REPLACES the marks of the areas under every func_nav_avoid / func_nav_prefer that is on by NAV_MESH_FUNC_COST, 0.2 to 0.4 s after any one of them is made, removed or gets an
-- input (measured: 905 areas under one brush lost the AVOID of a damage zone, CROUCH, STAIRS...), and gives nothing back when the brush goes. So from that moment, for a second, the areas under
-- them are looked at in every frame, and the marks that go are put back in the same frame, whoever set them. Who holds a mark of the moment calls GiveBack before the marks are read (it may
-- run between the engine and the look); NB.Hold and NB.Drop write them with SetMarks.
local COST = NAV_MESH_FUNC_COST
local COST_BRUSH = {func_nav_avoid = true, func_nav_prefer = true}
local COST_ID = "navmeshng_navblocked_cost"
NB.KEEP = 1 -- s of game time
local under, till = {}, 0

NB.State.Now = CurTime

NB.State.CostAreas = function()
	local list = {}

	for class in pairs(COST_BRUSH) do
		for _, e in ipairs(ents.FindByClass(class)) do table.Add(list, NB.State.AreasIn(e:WorldSpaceAABB())) end
	end

	return list
end

function NB.GiveBack()
	local told = {}

	for _, u in pairs(under) do
		if IsValid(u.area) then
			local now = u.area:GetAttributes()

			if now == COST and u.marks ~= COST and u.marks ~= 0 then
				now = bit.bor(u.marks, COST)
				u.area:SetAttributes(now)
				told[#told + 1] = u.area
			end

			u.marks = now
		end
	end

	if #told > 0 and NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(told) end
end

function NB.SetMarks(area, marks)
	local u = under[area:GetID()]
	area:SetAttributes(marks)
	if u then u.marks = marks end
end

function NB.LookAtMarks()
	NB.GiveBack()

	if NB.State.Now() > till then
		under = {}
		timer.Remove(COST_ID)
	end
end

function NB.KeepMarks()
	NB.GiveBack()
	under, till = {}, NB.State.Now() + NB.KEEP

	for _, a in ipairs(NB.State.CostAreas()) do under[a:GetID()] = {area = a, marks = a:GetAttributes()} end

	NavMeshNG.SafeTimer(COST_ID, 0, 0, NB.LookAtMarks)
end

local function cost(e)
	return COST_BRUSH[e:GetClass()] and (NavMeshNG.Cvar("navmeshng_navgen_func_nav") or 0) > 0
end

hook.Add("AcceptInput", COST_ID, function(e) if cost(e) then NB.KeepMarks() end end)
hook.Add("EntityRemoved", COST_ID, function(e) if cost(e) then NB.KeepMarks() end end)
-- its box is known in the next frame only
hook.Add("OnEntityCreated", COST_ID, function(e) if cost(e) then timer.Simple(0, NB.KeepMarks) end end)

function NB.Mark(area)
	NB.State.Mark(area)
end

local function finish(res_, why)
	local job = running
	running = nil
	NavMeshNG.StopTick("navmeshng_navblocked_run")

	if job and job.onDone then
		job.onDone(res_, why)
	end
end

function NB.Busy()
	return running ~= nil
end

function NB.Cancel()
	if running then
		finish(nil, "cancelled")
	end
end

function NB.Start(areas, opts, onDone)
	opts = opts or {}

	if not NB.Wanted() then
		return false, "navmeshng_navgen_blocked_slice is 0"
	end

	if running then
		return false, "a run is already under way"
	end

	if #areas == 0 then
		return false, "no area"
	end

	running = {areas = areas, i = 1, every = math.max(1, opts.every or NB.EVERY), count = NB.State.Count(), onDone = onDone, tested = 0, marked = 0, skipped = 0, frames = 0, worstMs = 0,
		t0 = NB.State.Clock(), reason = opts.reason}
	NavMeshNG.EveryTick("navmeshng_navblocked_run", NB.Step)

	return true
end

-- one frame of the run: areas are tested until the budget of navmeshng_navprep_ms_per_frame is spent (the clock is looked at every `every` areas)
function NB.Step()
	local job = running

	if not job then
		return
	end

	local clock = NB.State.Clock
	local t0 = clock()
	local sliceEnd = t0 + NavMeshNG.SliceSeconds()

	-- fewer areas than at the start: a generation or a restore replaced the mesh under the run, the areas in hand are gone
	if NB.State.Count() < job.count then
		return finish(nil, "the mesh changed while the blocked marks were computed")
	end

	local areas, n = job.areas, #job.areas
	local k = 0

	while job.i <= n do
		local a = areas[job.i]
		job.i = job.i + 1

		if IsValid(a) then
			if a:IsBlocked() then
				job.skipped = job.skipped + 1
			else
				job.tested = job.tested + 1

				if NB.State.Test(a) then
					NB.State.Mark(a)
					job.marked = job.marked + 1
				end
			end
		end

		k = k + 1

		if k % job.every == 0 and clock() >= sliceEnd then
			break
		end
	end

	job.frames = job.frames + 1
	local ms = (clock() - t0) * 1000

	if ms > job.worstMs then
		job.worstMs = ms
	end

	if job.i > n then
		finish({tested = job.tested, marked = job.marked, skipped = job.skipped, frames = job.frames, worstMs = job.worstMs, ms = (clock() - job.t0) * 1000, reason = job.reason})
	end
end

local function report(result, why)
	if result then
		print(string.format("[NavMeshNG] blocked marks (navmeshng_navgen_blocked_slice): %d areas tested, %d marked blocked, %d already marked, over %d frames (longest %.1f ms)", result.tested, result.marked, result.skipped, result.frames, result.worstMs))
	elseif why ~= "cancelled" then
		print("[NavMeshNG] blocked marks not computed: " .. tostring(why))
	end
end

NB.State.Doors = function(class) return ents.FindByClass(class) end
NB.State.AreasIn = function(lo, hi) return navmesh.FindInBox(lo, hi) end

-- The game itself marks the floor of a prop_door_rotating when it is locked and takes the mark off when it is unlocked, never when a mesh comes. Lock again: it marks the new areas. Returns how many
function NB.LockedDoors()
	local n = 0

	for _, door in ipairs(NB.State.Doors("prop_door_rotating")) do
		if IsValid(door) and door:GetInternalVariable("m_bLocked") == true then
			door:Fire("Lock")
			n = n + 1
		end
	end

	return n
end

local ROUND, OVER = Vector(NB.HALF_WIDTH, NB.HALF_WIDTH, 0), Vector(0, 0, NB.TOP)

-- a door or a gate, and what it carries
local function freeUnder(ent)
	if not IGNORED[ent:GetClass()] then
		local lo, hi = ent:WorldSpaceAABB()

		for _, area in ipairs(NB.State.AreasIn(lo - ROUND - OVER, hi + ROUND)) do
			if area:IsBlocked() and bit.band(area:GetAttributes(), GIVEN) == 0 and not NB.State.Test(area) then area:MarkAsUnblocked() end
		end
	end

	for _, child in ipairs(ent:GetChildren()) do
		if IsValid(child) then freeUnder(child) end
	end
end

-- The game marks and frees the floor of a prop_door_rotating by itself, in the tick after the input that locks or unlocks it (measured: gm_funkis), and tells nobody: its event nav_blocked comes for
-- MarkAsBlocked only. So the areas at the door are read before the input and in the next tick, and what differs is told
local DOORS_ID = "navmeshng_navblocked_doors"
local looking = {}

NB.State.Soon = function(fn) timer.Simple(0, fn) end

NB.State.Changed = function(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

local function atDoor(door, removed)
	if door:GetClass() ~= "prop_door_rotating" or looking[door] then return end

	local lo, hi = door:WorldSpaceAABB()
	local was = {}
	-- a locked door that goes: its floor is free already (measured), so what is not red there may just have been
	local freed = removed and door:GetInternalVariable("m_bLocked") == true

	for _, area in ipairs(NB.State.AreasIn(lo - ROUND - OVER, hi + ROUND)) do was[area] = freed or area:IsBlocked() end

	looking[door] = true
	NB.State.Soon(function()
		looking[door] = nil
		local changed = {}

		for area, red in pairs(was) do
			if area:IsValid() then
				-- the game has taken ours off too (measured)
				local h = held[area:GetID()]
				if h and h[NB.NAV_BLOCKER] and not area:IsBlocked() then put(area, NB.NAV_BLOCKER) end
				if area:IsBlocked() ~= red then changed[#changed + 1] = area end
			end
		end

		if changed[1] then NB.State.Changed(changed) end
	end)
end

-- no value goes back: the first hook that returns one ends the run
hook.Add("AcceptInput", DOORS_ID, function(ent) if IsValid(ent) then atDoor(ent) end end)
hook.Add("EntityRemoved", DOORS_ID, function(ent) if IsValid(ent) then atDoor(ent, true) end end)

-- A mesh the game read itself as the map loaded has the marks of the game's own test, false under the window of a door and under a gate, and none of a locked prop_door_rotating (gm_late, rp_downtown_v2, without
-- this addon too). Only the doors are looked at
function NB.Loaded()
	for _, class in ipairs({"prop_door_rotating", "func_door", "func_door_rotating", "func_movelinear", "momentary_door"}) do
		for _, door in ipairs(NB.State.Doors(class)) do
			if IsValid(door) then freeUnder(door) end
		end
	end

	NB.LockedDoors()
end

-- the game marks a little after the mesh is there, and again 1.02 s (measured) after a cleanup has made the doors anew
local function soon()
	if NB.Wanted() then NavMeshNG.SafeTimer("navmeshng_navblocked_loaded", 2, 1, NB.Loaded) end
end

hook.Add("NavMeshNG_MeshReady", "navmeshng_navblocked", function(info)
	if info.source == "loaded" then soon() end
end)

hook.Add("PostCleanupMap", "navmeshng_navblocked", function() soon() end)

-- NM-14: a second after a mesh was laid down the locked doors and the func_nav_* brushes mark it
function NB.AfterMesh(reason)
	NavMeshNG.SafeTimer("navmeshng_navgen_func_nav", 1, 1, function()
		NB.LockedDoors()
		local r = NB.FuncNav(reason)

		NB.lastFuncNav = r -- what the last run did (the tools and the tests read it)

		if r and r.avoid + r.prefer + r.blocker > 0 then
			print(string.format("[NavMeshNG] func_nav_* marks put back on the new mesh (navmeshng_navgen_func_nav): %d avoid, %d prefer, %d blocker", r.avoid, r.prefer, r.blocker))
		end
	end)
end

-- After a mesh was laid down (a build, a cache, a snapshot, a backup): "sliced" = our own test, over the next frames; "command" = the engine's, when ours is off and the mesh is small enough for one frame; nil = neither
function NB.Ask(reason)
	NB.AfterMesh(reason)
	NB.Cancel() -- a run over the mesh before

	if NB.Schedule(reason) then return "sliced" end
	if NB.Wanted() or navmesh.GetNavAreaCount() > NB.MAX_COMMAND then return nil end

	RunConsoleCommand("nav_update_blocked")

	return "command"
end

-- Starts the run over the mesh in memory.
function NB.Schedule(reason, opts)
	opts = table.Copy(opts or {})
	opts.reason = reason

	return NB.Start(navmesh.GetAllNavAreas(), opts, opts.onDone or report)
end
