-- NAVREVIEW1-d / NM-14 (2026-12-13): what the ENGINE does with func_nav_* brushes on a mesh made by OUR generator (areas created in Lua with navmesh.CreateNavArea).
-- tools/nattr2_func_bench_job.lua measured it on the engine's own mesh of gm_construct (the brush marks the areas whose centre is inside it within 0.2 s); no map of the test server
-- has a func_nav_* entity (BSP entity lumps of gm_construct, gm_flatgrass, gm_lakeview and the entity classes found live: none), so the entities are made at run time on a brush model.
-- Run on the map after `navmeshng_nav_prepare generate replace` (the mesh in memory is ours). Server realm, clock "game". Nothing is written to maps/. The entities made here are removed.
--   Q1  a brush spawned AFTER our mesh exists: how many areas get NAV_MESH_FUNC_COST (avoid, prefer)? is it the areas whose centre is in its box (the engine's rule)?
--   Q2  Disable / Enable / Remove give the marks back?
--   Q3  func_nav_blocker: BlockNav marks our areas blocked (IsBlocked + NAV_MESH_NAV_BLOCKER)? UnblockNav gives them back?
--   Q4  which other classes can be created (attribute_region, required, avoidance_obstacle, prerequisite): ents.Create valid? marks?
--   Q5  (args.later = true) the mesh made AFTER the brush (the real map: the entity exists at map load, our generation comes later): the marks the engine leaves on the new areas.
--       The job spawns the brushes, then runs `navmeshng_nav_prepare generate replace` and waits, then counts.
-- args.model = "*1" (the map's own brush model), args.at = {x, y, z} the point the brush is moved to (default: above the middle of the biggest flat area).
local A = job.args or {}
local out = {map = game.GetMap(), areas = navmesh.GetNavAreaCount()}
local made = {}
local MODEL = A.model or "*1"

local function bits(bit_)
	local n, ids = 0, {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if bit.band(a:GetAttributes(), bit_) ~= 0 then
			n = n + 1
			ids[#ids + 1] = a:GetID()
		end
	end
	return n, ids
end

local function blockedCount()
	local n = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:IsBlocked(-2, false) then n = n + 1 end
	end
	return n
end

local function insideBox(mins, maxs)
	local n = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		if c.x >= mins.x and c.x <= maxs.x and c.y >= mins.y and c.y <= maxs.y and c.z >= mins.z and c.z <= maxs.z then n = n + 1 end
	end
	return n
end

local function spawn(class, at, kv)
	local e = ents.Create(class)
	if not IsValid(e) then return nil end
	made[#made + 1] = e
	e:SetModel(MODEL)
	e:SetPos(at)
	for k, v in pairs(kv or {}) do e:SetKeyValue(k, v) end
	e:Spawn()
	e:Activate()
	return e
end

local ok, err = pcall(function()
	-- a point over the middle of a big area of the mesh
	local at = A.at and Vector(A.at[1], A.at[2], A.at[3])
	if not at then
		local best, bestN = nil, -1
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			local s = a:GetSizeX() * a:GetSizeY()
			if s > bestN and not a:IsUnderwater() then best, bestN = a, s end
		end
		at = best:GetCenter()
	end
	out.at = tostring(at)

	if A.later then
		-- Q5: the brushes first, then the mesh
		local keep = {}
		-- the brushes are NOT put on the same spot: a func_nav_blocker that shares its box with an avoid or prefer brush loses its blocked mark about 5 s after it spawns
		-- (measured, engine behaviour: blocker + avoid only, nothing fired; a blocker alone keeps it 15 s), which would hide what is measured here
		local far = nil
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			local c = a:GetCenter()
			if c:Distance2D(at) > 900 and c:Distance2D(at) < 2500 and (not far or math.abs(c.z - at.z) < math.abs(far.z - at.z)) then far = c end
		end
		local far2 = nil
		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			local c = a:GetCenter()
			if far and c:Distance2D(at) > 900 and c:Distance2D(far) > 900 and c:Distance2D(at) < 3500 and (not far2 or math.abs(c.z - at.z) < math.abs(far2.z - at.z)) then far2 = c end
		end
		keep.func_nav_avoid = spawn("func_nav_avoid", at)
		keep.func_nav_prefer = spawn("func_nav_prefer", far or at)
		keep.func_nav_blocker = spawn("func_nav_blocker", far2 or at)
		out.q5_spots = {tostring(at), tostring(far), tostring(far2)}
		job:sleep(0.6)
		out.q5_before = {funcCost = (bits(NAV_MESH_FUNC_COST)), blocked = blockedCount(), areas = navmesh.GetNavAreaCount()}
		RunConsoleCommand("navmeshng_nav_prepare", "generate", "replace")
		-- a change log of the marks every 0.25 s while the generation runs and 6 s after (what the new mesh shows, and when)
		out.q5_log = {}
		local last, t0, doneAt = "", CurTime(), nil
		while true do
			job:sleep(0.25)
			local busy = NavMeshNG.NavPrep.Busy()
			if not busy and not doneAt then doneAt = CurTime() end
			local line = string.format("areas %d fc %d blocked %d nbBusy %s npBusy %s", navmesh.GetNavAreaCount(), (bits(NAV_MESH_FUNC_COST)), blockedCount(), tostring(NavMeshNG.NavBlocked.Busy()), tostring(busy))
			local key = string.format("fc %d blocked %d", (bits(NAV_MESH_FUNC_COST)), blockedCount())
			if key ~= last then out.q5_log[#out.q5_log + 1] = string.format("t+%.2f ", CurTime() - t0) .. line last = key end
			if doneAt and CurTime() - doneAt > 6 then break end
			if CurTime() - t0 > 400 then break end
		end
		local mins, maxs = keep.func_nav_avoid:WorldSpaceAABB()
		local bmins, bmaxs = keep.func_nav_blocker:WorldSpaceAABB()
		local pmins, pmaxs = keep.func_nav_prefer:WorldSpaceAABB()
		out.q5_after = {funcCost = (bits(NAV_MESH_FUNC_COST)), blocked = blockedCount(), areas = navmesh.GetNavAreaCount(), centresInAvoidBox = insideBox(mins, maxs), centresInPreferBox = insideBox(pmins, pmaxs), centresInBlockerBox = insideBox(bmins, bmaxs)}
		-- the engine re-tests after a while? wait and count again (and watch the blocker's mark over 12 s)
		out.lastFuncNav = NavMeshNG.NavBlocked.lastFuncNav
		return
	end

	out.base = {funcCost = (bits(NAV_MESH_FUNC_COST)), blockerBit = (bits(NAV_MESH_NAV_BLOCKER)), blocked = blockedCount()}

	-- Q1, Q2: avoid and prefer
	for _, class in ipairs({"func_nav_avoid", "func_nav_prefer"}) do
		local e = spawn(class, at)
		if not e then out[class] = {created = false} else
			job:sleep(0.6)
			local mins, maxs = e:WorldSpaceAABB()
			local r = {created = true, box = {tostring(mins), tostring(maxs)}, centresInBox = insideBox(mins, maxs)}
			r.marked = (bits(NAV_MESH_FUNC_COST))
			e:Fire("Disable")
			job:sleep(0.6)
			r.afterDisable = (bits(NAV_MESH_FUNC_COST))
			e:Fire("Enable")
			job:sleep(0.6)
			r.afterEnable = (bits(NAV_MESH_FUNC_COST))
			e:Remove()
			job:sleep(0.6)
			r.afterRemove = (bits(NAV_MESH_FUNC_COST))
			out[class] = r
		end
	end

	-- Q3: blocker
	do
		local e = spawn("func_nav_blocker", at)
		if not e then out.func_nav_blocker = {created = false} else
			job:sleep(0.6)
			local mins, maxs = e:WorldSpaceAABB()
			local r = {created = true, centresInBox = insideBox(mins, maxs)}
			r.blocked = blockedCount()
			r.blockerBit = (bits(NAV_MESH_NAV_BLOCKER))
			e:Fire("UnblockNav")
			job:sleep(0.6)
			r.afterUnblock = blockedCount()
			e:Fire("BlockNav")
			job:sleep(0.6)
			r.afterReblock = blockedCount()
			e:Remove()
			job:sleep(0.6)
			r.afterRemove = blockedCount()
			out.func_nav_blocker = r
		end
	end

	-- Q4: the other classes
	out.others = {}
	for _, class in ipairs({"func_nav_attribute_region", "func_nav_required", "func_nav_avoidance_obstacle", "func_nav_prerequisite", "func_nav_connection_blocker"}) do
		local before = bits(NAV_MESH_FUNC_COST)
		local e = ents.Create(class)
		local r = {created = IsValid(e)}
		if IsValid(e) then
			made[#made + 1] = e
			e:SetModel(MODEL)
			e:SetPos(at)
			e:Spawn()
			job:sleep(0.6)
			r.funcCostAfter = (bits(NAV_MESH_FUNC_COST)) - before
			r.blocked = blockedCount()
			e:Remove()
		end
		out.others[class] = r
	end
end)

for _, e in ipairs(made) do if IsValid(e) then e:Remove() end end
if not ok then out.error = tostring(err) end
return out
