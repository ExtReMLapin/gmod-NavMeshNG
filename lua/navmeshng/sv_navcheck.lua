-- NV-13 / E11 (SOTA audit 2, package K14, 2026-11-26): a check of the navmesh at map load. A .nav file built for ANOTHER version of the map (a Workshop map updated since, a mesh
-- copied from a similar map) has areas that float in the air, lie in walls or hang outside the world: the soldiers then path through places that are not there and look
-- stuck for no reason, and nothing says so. With navmeshng_nav_check 1 one console line says it.
-- Research read: s.1 (Navmesh Optimizer, StrawWagen, GPL-3: `navmeshIsCorrupted`, "more than 15 % of the areas outside the world"; the idea
-- is re-implemented here, none of the code)/navmesh/02-quality-analyser.md (center_solid on the stock meshes).
--
-- WHAT IS WRONG. Per area, from its centre: OUTSIDE the world (util.IsInWorld false), BURIED (the points 4 u and 18 u above it are both solid: a wall or rock, see sv_navbad.lua),
-- or FAR from the floor (the nearest floor under it, looked for from 20 u above to 64 u below, is more than 48 u from the area's own height, or there is none).
-- A stock mesh is far under 15 % (gm_construct 0 %, gm_fugu_lawson see README); a mesh of another map version is far above.
--   navmeshng_nav_check 0   1: 5 s after a mesh was loaded (NavMeshNG.OnMeshLoaded: the start of the map, navmesh.Load...) the check runs in a timer (sliced, 2 ms a tick) and, when MORE than 15 % of the areas are wrong (and the
--                      mesh has at least 20 areas), prints ONE line to the console. It changes nothing else. 0: nothing runs.
--   console command navmeshng_nav_check_now   (superadmin or console) runs the check at once and prints the verdict line, fine mesh or not.
--
--   NC.Enabled() -> bool          NC.Wrong(probe) -> "outside" | "buried" | "far" | nil   (pure)    NC.Verdict(total, wrong) -> {percent, corrupt}   (pure)
--   NC.Line(res) -> string | nil  the one line for a corrupt mesh (pure)    NC.Summary(res) -> string   the verdict line for any mesh (pure)
--   NC.Run() -> res               the whole check now: {areas, wrong, percent, corrupt, reasons = {outside, buried, far}}; also kept (NC.Result())
--   NC.Report(res) -> line | nil  prints the line of a corrupt mesh (nothing for a fine one)       NC.Start() -> bool   the sliced check, reports when it ends
--   NC.Result() -> res | nil      NC.Reset()
-- Test seams: NC.State.Probe(area [, dz]) -> {buried, outside, off} (the world; dz lifts the probe, tools), NC.State.Areas() -> list, NC.State.Print(line).

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_nav_check", "1", "NV-13 / E11: 1 = when the map has loaded, the navmesh is checked (the centre of each area: outside the world, buried, or far from the floor) and ONE console line says so when more than 15 % of the areas are wrong (a mesh built for another version of the map). 0 = no check")

local NC = {}
NavMeshNG.NavCheck = NC

NC.FAR = 48 -- u between the area's height and the floor under its centre
NC.PERCENT = 15
NC.MIN_AREAS = 20
NC.SLICE_MS = 2
NC.TICK = 0.05
NC.DELAY = 5 -- s after the mesh was loaded

NC.State = {}

local result
local run
local TIMER = "NavMeshNG navcheck"

local lineTrace = {mask = MASK_NPCSOLID_BRUSHONLY}
local lineResult = {}
lineTrace.output = lineResult

NC.State.Areas = function()
	return navmesh.GetAllNavAreas()
end

NC.State.Print = function(line)
	print(line)
end

NC.State.Probe = function(area, dz)
	local c = area:GetCenter()
	local z = c.z + (dz or 0)
	local out = {}
	out.outside = not util.IsInWorld(Vector(c.x, c.y, z + 4))
	out.buried = bit.band(util.PointContents(Vector(c.x, c.y, z + 4)), MASK_NPCSOLID_BRUSHONLY) ~= 0 and bit.band(util.PointContents(Vector(c.x, c.y, z + 18)), MASK_NPCSOLID_BRUSHONLY) ~= 0
	lineTrace.start = Vector(c.x, c.y, z + 20)
	lineTrace.endpos = Vector(c.x, c.y, z - 64)
	util.TraceLine(lineTrace)

	if lineResult.StartSolid or not lineResult.Hit then
		out.off = nil
	else
		out.off = math.abs(lineResult.HitPos.z - z)
	end

	return out
end

function NC.Enabled()
	return (NavMeshNG.Cvar("navmeshng_nav_check") or 0) > 0
end

function NC.Wrong(probe)
	if probe.outside then
		return "outside"
	end

	if probe.buried then
		return "buried"
	end

	if probe.off == nil or probe.off > NC.FAR then
		return "far"
	end

	return nil
end

function NC.Verdict(total, wrong)
	local percent = total > 0 and wrong * 100 / total or 0

	return {percent = percent, corrupt = total >= NC.MIN_AREAS and percent > NC.PERCENT}
end

local function reasonText(reasons)
	local parts = {}

	for _, k in ipairs({"outside", "buried", "far"}) do
		if (reasons[k] or 0) > 0 then
			parts[#parts + 1] = reasons[k] .. " " .. k
		end
	end

	return table.concat(parts, ", ")
end

function NC.Line(res)
	if not res.corrupt then
		return nil
	end

	return string.format("[NavMeshNG] this navmesh looks built for another version of the map: %d of %d areas (%.0f %%) are wrong (%s). The soldiers may path through places that are not there (navmeshng_nav_check)",
		res.wrong, res.areas, res.percent, reasonText(res.reasons or {}))
end

function NC.Summary(res)
	local line = NC.Line(res)

	if line then
		return line
	end

	return string.format("[NavMeshNG] navmesh check (navmeshng_nav_check): %d of %d areas (%.1f %%) are wrong, under the %d %% line: the mesh looks fine", res.wrong, res.areas, res.percent, NC.PERCENT)
end

local function begin(list)
	return {list = list, i = 1, areas = #list, wrong = 0, reasons = {outside = 0, buried = 0, far = 0}}
end

local function finish(state)
	local v = NC.Verdict(state.areas, state.wrong)
	result = {areas = state.areas, wrong = state.wrong, percent = v.percent, corrupt = v.corrupt, reasons = state.reasons}

	return result
end

local function step(state, budgetMs)
	local t0 = SysTime()
	local list = state.list

	while state.i <= #list do
		local area = list[state.i]
		state.i = state.i + 1

		if IsValid(area) then
			local reason = NC.Wrong(NC.State.Probe(area))

			if reason then
				state.wrong = state.wrong + 1
				state.reasons[reason] = state.reasons[reason] + 1
			end
		end

		if budgetMs and (SysTime() - t0) * 1000 > budgetMs then
			return false
		end
	end

	return true
end

function NC.Reset()
	result, run = nil, nil
	timer.Remove(TIMER)
end

function NC.Result()
	return result
end

function NC.Run()
	local state = begin(NC.State.Areas())
	step(state, nil)

	return finish(state)
end

function NC.Report(res)
	local line = NC.Line(res)

	if line then
		NC.State.Print(line)
	end

	return line
end

local function tick()
	if not run then
		timer.Remove(TIMER)

		return
	end

	if step(run, NC.SLICE_MS) then
		local state = run
		run = nil
		timer.Remove(TIMER)
		NC.Report(finish(state))
	end
end

function NC.Start()
	if not NC.Enabled() or run or navmesh.GetNavAreaCount() == 0 then
		return false
	end

	if NavMeshNG.MeshBusy() then return false end -- the mesh is about to be replaced

	result = nil
	run = begin(NC.State.Areas())
	NavMeshNG.SafeTimer(TIMER, NC.TICK, 0, tick)

	return true
end

-- the areas are gone: the check of them ends and its answer is forgotten. The same mesh ready again (a generation given up) keeps its answer
NavMeshNG.Bridge.OnChanged("navcheck", NC.Reset)

NavMeshNG.OnMeshLoaded(TIMER .. " start", NC.DELAY, function()
	if not result then NC.Start() end
end)

cvars.AddChangeCallback("navmeshng_nav_check", function(_, _, new)
	if (tonumber(new) or 0) > 0 then
		NC.Start()
	end
end, "NavMeshNG navcheck")

concommand.Add("navmeshng_nav_check_now", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then
		return
	end

	local line = NC.Summary(NC.Run())
	NC.State.Print(line)

	-- NM-18: what the runtime repair of the map's own mesh added (sv_navrepair.lua)
	local repair = NavMeshNG.NavRepair and NavMeshNG.NavRepair.Line()

	if repair then NC.State.Print(repair) end

	-- NM-19: what the sliver pass removed or made dearer (sv_navsliver.lua)
	local sliver = NavMeshNG.NavSliver and NavMeshNG.NavSliver.Line()

	if sliver then NC.State.Print(sliver) end
end, nil, "K14 / E11: checks the navmesh of the map now and prints the verdict line (superadmin or console)")
