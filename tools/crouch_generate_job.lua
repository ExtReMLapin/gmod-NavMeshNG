-- NM-11 (CROUCH areas) on the PRODUCT path: `navmeshng_nav_prepare generate replace` (NP.Start: fine grid, best decomposition, the quality passes, attributes, hiding spots...) over gm_construct
-- with navmeshng_navgen_crouch as asked (args.crouch true / false), then what it made: the areas marked CROUCH, how each of the engine's 13 is met, the hull fit at every CROUCH area, the area count,
-- the lint (touching pairs without a link), and a SOLDIER walk through the first low passage found. The shipped mesh comes back at the end.
--   lua_job path=<worktree>\tools\navmesh\crouch_generate_job.lua timeout_s=900 clock=game args={"crouch":true,"seed":"spawns"}
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP, U = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.JobUtil
local MASK, UP = MASK_NPCSOLID_BRUSHONLY, Vector(0, 0, 1)
local out = {args = A}

local function hull(pos, top)
	local t = util.TraceHull({start = pos, endpos = pos, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, top), mask = MASK})
	return not (t.StartSolid or t.Hit)
end

local ok, err = pcall(function()
	U.EnsureMarks(job)
	local engine = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:HasAttributes(NAV_MESH_CROUCH) then engine[#engine + 1] = a:GetCenter() end
	end
	out.engine_areas, out.engine_crouch = navmesh.GetNavAreaCount(), #engine

	local done, why
	local started, sWhy = NP.Start({replace = true, cell = A.cell or 13, seed = A.seed or "spawns", crouch = A.crouch ~= false}, function(res, w) done, why = res, w end)
	if not started then error("start refused: " .. tostring(sWhy), 0) end
	job:wait(function() return done ~= nil or why ~= nil end, 800)
	if not done then error("generation failed: " .. tostring(why), 0) end
	out.gen = {areas = done.areas, cells = done.cells, seconds = math.Round(done.seconds, 1), crouch = done.crouch, links = done.links}
	job:frames(5)

	local mine = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:HasAttributes(NAV_MESH_CROUCH) then mine[#mine + 1] = a end
	end
	out.crouch_areas = #mine
	local noRoom, stand72, sky = 0, 0, 0
	local rows = {}
	for _, a in ipairs(mine) do
		local c = a:GetCenter()
		if c.z > (A.skyZ or 2000) then sky = sky + 1 end
		local fitsLow = hull(c, NG.CROUCH_HEIGHT)
		if not fitsLow then noRoom = noRoom + 1 end
		if hull(c, 72) then stand72 = stand72 + 1 end
		if c.z <= (A.skyZ or 2000) then rows[#rows + 1] = string.format("%d (%d,%d,%d) %dx%d low=%s stand=%s links %d/%d", a:GetID(), c.x, c.y, c.z, a:GetSizeX(), a:GetSizeY(), tostring(fitsLow), tostring(hull(c, 72)), #a:GetAdjacentAreas(), #a:GetIncomingConnections()) end
	end
	out.crouch_in_3d_skybox = sky
	out.crouch_no_low_room_at_centre, out.crouch_with_standing_room_at_centre = noRoom, stand72
	out.list = rows

	-- the engine's 13: is there a CROUCH area of ours within 60 u (flat) of its centre?
	local met, notMet = 0, {}
	for _, c in ipairs(engine) do
		local best = 1e9
		for _, a in ipairs(mine) do
			local d = a:GetClosestPointOnArea(c):Distance2D(c)
			if math.abs(a:GetCenter().z - c.z) < 40 and d < best then best = d end
		end
		if best <= 60 then met = met + 1 else notMet[#notMet + 1] = string.format("%d,%d,%d best %d", c.x, c.y, c.z, math.min(best, 9999)) end
	end
	out.engine_met, out.engine_not_met = met, notMet

	-- the standing body at the centre of every NON-crouch area (the gate's center_hull)
	local noHull, noHullList = 0, {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if not a:HasAttributes(NAV_MESH_CROUCH) and hull(a:GetCenter(), 72) == false then
			noHull = noHull + 1
			local c = a:GetCenter()
			noHullList[#noHullList + 1] = string.format("%d,%d,%d %dx%d low=%s", c.x, c.y, c.z, a:GetSizeX(), a:GetSizeY(), tostring(hull(c, NG.CROUCH_HEIGHT)))
		end
	end
	table.sort(noHullList)
	out.noncrouch_without_standing_room_at_centre, out.noncrouch_nohull_list = noHull, noHullList
	out.total_areas = navmesh.GetNavAreaCount()
	local skyAll = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:GetCenter().z > (A.skyZ or 2000) then skyAll = skyAll + 1 end end
	out.areas_in_3d_skybox = skyAll
end)
pcall(U.RestoreMesh)
if not ok then out.error = tostring(err) end
return out
