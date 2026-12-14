-- NM-13 (agent fnav3, 2026-12-05): the engine's "blocked" marks of a navmesh made in Lua, found over several frames.
-- Research read: (5.2: UpdateBlocked hull MIN(size / 2 - 5, 16); 5.3: MASK_NPCSOLID_BRUSHONLY, doors and breakables ignored)
-- item 8 (the same expression in three copies of the SDK)
--
-- WHY. A mesh built in memory (NG.ToNavMesh, the snapshot / cache readers) starts with none of the engine's "blocked" marks: an area whose centre is in solid is walkable for every
-- path until the engine's own test has run. The engine's test is the console command `nav_update_blocked` (one frame, every area: 6.6 s on a mesh of 39 561 areas, measured), so the
-- generator only asked for it up to NG.BLOCKED_MAX (10 000) areas and a bigger mesh kept NO mark (stats.blockedSkipped): a path could cross a wall there.
-- WHAT. The same test in Lua, a few hundred areas a frame (the budget `navmeshng_navprep_ms_per_frame`, a Think hook that exists only while it runs): the hull the engine uses
-- (half width MIN(size / 2 - 5, 16) on each axis, NB.BOTTOM to NB.TOP u over the centre, calibrated on the engine's marks) is traced in place against the world and the solid entities
-- except doors and breakables (what the engine ignores); an area it does not fit in gets `MarkAsBlocked()`, and the attribute bit NAV_MESH_NAV_BLOCKER that call also sets (the engine's own
-- marks never carry it: FIX-4 of sv_jobutil.lua) is taken off again unless the area had it. Marks only: nothing is written to maps/.
--
--   NB.Wanted() -> bool                       navmeshng_navgen_blocked_slice
--   NB.Hull(area) -> halfX, halfY             (pure) the half widths of the hull
--   NB.Start(areas, opts, onDone) -> true | false, why    the sliced run (opts.every: areas between two looks at the clock, default 25); onDone(result | nil, why)
--                                             result = {tested, marked, skipped, frames, worstMs, ms}
--   NB.Schedule(reason, opts) -> true | false, why        the run over the mesh in memory (what NG.ToNavMesh calls above NG.BLOCKED_MAX areas)
--   NB.Ask(reason)                            what the mesh readers (a snapshot, a restored backup) call after laying a mesh down: the engine's command up to NB.MAX_COMMAND areas, the sliced run above it
--   NB.Step() / NB.Busy() / NB.Cancel() / NB.Mark(area)
--   NB.FuncNav(reason) -> {avoid, prefer, blocker} | nil   NM-14: puts back the marks of the map's func_nav_* brushes on a mesh that replaced the old one (navmeshng_navgen_func_nav)
-- Test seams: NB.State.Test(area) -> bool, NB.State.Mark(area), NB.State.Clock() -> s, NB.State.Count() -> areas in the mesh, NB.State.FuncNavEntities() -> the func_nav_* brushes.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navgen_blocked_slice", "1", "NM-13: the engine's 'blocked' marks (an area whose centre is inside solid) of a navmesh the addon made itself are found over several frames by the same hull test as the engine's (a few hundred areas a frame, navmeshng_navprep_ms_per_frame) when the mesh has more than 10 000 areas, where the engine's own command nav_update_blocked froze the game 6.6 s in one frame and was skipped (a path could cross a wall there). 0 = skipped as before")

NavMeshNG.AddCvar("navmeshng_navgen_func_nav", "1", "NM-14: after our generator (or a snapshot / cache reader) laid a new mesh down, the map's func_nav_avoid, func_nav_prefer and func_nav_blocker brushes mark its areas again (the engine only marks when a brush spawns or gets an input: measured on gm_lakeview, a brush that existed before the replacement left 0 marks on the 13 610 new areas). The engine's own code does it: Enable (avoid, prefer) or BlockNav (blocker) is fired once per brush that did not start disabled. 0 = the new mesh keeps no func_nav_* mark")

local NB = {}
NavMeshNG.NavBlocked = NB

NB.HALF_WIDTH = 16 -- the engine's HalfHumanWidth
NB.MIN_HALF = 0.5
NB.BOTTOM = 30 -- u over the centre: CALIBRATED against the engine's own command (not the step height 18 / crouch height 55 of the SDK constants: those marked 11 areas more on gm_construct and 5 more on gm_lakeview)
NB.TOP = 40 -- every pair bottom 26 to 35 / top 33 to 44 gives exactly the engine's marks on both meshes (gm_construct 10 of 10, 0 extra; gm_lakeview 4 of 4, 0 extra): the middle of that range
NB.NAV_BLOCKER = 65536
NB.EVERY = 25
NB.MAX_COMMAND = 10000 -- NG.BLOCKED_MAX: the engine's command is one frame of work for every area
NB.State = {}

local MASK = MASK_NPCSOLID_BRUSHONLY
local IGNORED = {func_door = true, func_door_rotating = true, prop_door_rotating = true, func_breakable = true, func_breakable_surf = true, func_physbox = true}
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
local function filter(ent)
	if ent:IsWorld() then
		return true
	end

	if ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() or IGNORED[ent:GetClass()] then
		return false
	end

	return true
end

local tr = {start = from, endpos = to, mask = MASK, output = res, mins = mins, maxs = maxs, filter = filter}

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

function NB.Mark(area)
	NB.State.Mark(area)
end

local function finish(res_, why)
	local job = running
	running = nil
	hook.Remove("Think", "navmeshng_navblocked_run")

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
	NavMeshNG.Fault.Hook("Think", "navmeshng_navblocked_run", NB.Step)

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

-- NM-14: a second after a mesh was laid down (the engine's blocked command has run by then) the func_nav_* brushes mark it
function NB.AfterMesh(reason)
	if (NavMeshNG.Cvar("navmeshng_navgen_func_nav") or 0) > 0 then
		NavMeshNG.SafeTimer("navmeshng_navgen_func_nav", 1, 1, function()
			local r = NB.FuncNav(reason)

			NB.lastFuncNav = r -- what the last run did (the tools and the tests read it)

			if r and r.avoid + r.prefer + r.blocker > 0 then
				print(string.format("[NavMeshNG] func_nav_* marks put back on the new mesh (navmeshng_navgen_func_nav): %d avoid, %d prefer, %d blocker", r.avoid, r.prefer, r.blocker))
			end
		end)
	end
end

-- After a reader laid a mesh down: the engine's own command while it is cheap, the sliced run for a big mesh (a reader called the command at any size before NM-13).
function NB.Ask(reason)
	NB.AfterMesh(reason)

	if navmesh.GetNavAreaCount() > NB.MAX_COMMAND and NB.Wanted() then
		return NB.Schedule(reason)
	end

	RunConsoleCommand("nav_update_blocked")

	return true
end

-- Starts the run over the mesh in memory.
function NB.Schedule(reason, opts)
	opts = table.Copy(opts or {})
	opts.reason = reason

	return NB.Start(navmesh.GetAllNavAreas(), opts, opts.onDone or report)
end
