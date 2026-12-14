-- NATTR-2 bench 1 (audit rows E9, C13/FUNC_COST): what the ENGINE already does with func_nav_avoid / func_nav_prefer / func_nav_blocker, measured BEFORE any code.
-- Server realm, gm_construct, run with lua_job (timeout 300 s). Nothing is written to maps/. The entities it makes are removed.
-- Questions:
--   Q1  after a func_nav_avoid / func_nav_prefer (brush *1) is spawned, which areas get NAV_MESH_FUNC_COST (the engine marks them within 0.2 s)? Which stay marked after Disable, Enable?
--   Q2  does the engine's own cost (Path:Compute with NO Lua cost function) go round a func_nav_avoid / through a func_nav_prefer (is ComputeFuncNavCost applied by the default cost)?
--   Q3  does the soldier's own cost (NavMeshNG.Nav.Compute) change? (it must not, nothing reads FUNC_COST yet)
--   Q4  func_nav_blocker: BlockNav marks the areas blocked (IsBlocked, NAV_BLOCKER)? does loco:IsAreaTraversable refuse them? do the engine path and the soldier's path avoid them? UnblockNav gives it back?
-- Result: a table of counts, returned.
local UP = Vector(0, 0, 1)
local out = {}
local made = {}
local all = navmesh.GetAllNavAreas()
local bot

local function setup()
	local p = player.GetAll()[1]
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	job:frames(3)
	bot = NavMeshNG.API.Spawn(Vector(0, 0, 0), Angle(0, 0, 0), {brain = false})
	made[#made + 1] = bot
end

local function countBit(bit_)
	local n, ids = 0, {}
	for _, a in ipairs(all) do
		if bit.band(a:GetAttributes(), bit_) ~= 0 then
			n = n + 1
			ids[#ids + 1] = a:GetID()
		end
	end
	return n, ids
end

local function idsOf(path)
	local ids, last = {}, nil
	for _, s in ipairs(path:GetAllSegments()) do
		local id = IsValid(s.area) and s.area:GetID() or nil
		if id and id ~= last then ids[#ids + 1] = id last = id end
	end
	return ids
end

local function put(area)
	bot:SetPos(area:GetCenter() + UP * 4)
	bot:ClearLastKnownArea()
	job:wait(function() local k = bot:GetLastKnownArea() return k ~= nil and k:GetID() == area:GetID() end, 0.5)
end

local function enginePath(a, b)
	put(a)
	local path = Path("Follow")
	if path:Compute(bot, b:GetCenter()) then return idsOf(path) end
end

local function soldierPath(a, b)
	put(a)
	local path = Path("Follow")
	if NavMeshNG.Nav.Compute(bot, path, b:GetCenter()) then return idsOf(path) end
end

local function crosses(ids, set)
	local n = 0
	for _, id in ipairs(ids or {}) do if set[id] then n = n + 1 end end
	return n
end

local function toSet(ids)
	local s = {}
	for _, id in ipairs(ids) do s[id] = true end
	return s
end

local ok, err = pcall(function()
	setup()
	out.base_func_cost = (countBit(NAV_MESH_FUNC_COST))
	out.base_blocker = (countBit(NAV_MESH_NAV_BLOCKER))

	-- pairs whose engine path is long (>= 4 areas), fixed seed
	math.randomseed(20261127)
	local pairsList, tries = {}, 0
	while #pairsList < 40 and tries < 800 do
		tries = tries + 1
		local a, b = all[math.random(#all)], all[math.random(#all)]
		local d = a:GetCenter():Distance(b:GetCenter())
		if d > 500 and d < 3500 and not a:IsUnderwater() and not b:IsUnderwater() then
			local ids = enginePath(a, b)
			if ids and #ids >= 4 then pairsList[#pairsList + 1] = {a = a, b = b, ids = ids} end
		end
		if tries % 10 == 0 then job:step() end
	end
	out.pairs = #pairsList

	-- Q1..Q3: one brush on the wall of the wv6 job (nine areas), avoid then prefer
	for _, class in ipairs({"func_nav_avoid", "func_nav_prefer"}) do
		local e = ents.Create(class)
		made[#made + 1] = e
		e:SetModel("*1")
		e:SetPos(Vector(-1975, -1550, -100))
		e:Spawn()
		e:Activate()
		job:sleep(0.6)
		local r = {}
		r.marked, r.ids = countBit(NAV_MESH_FUNC_COST)
		local set = toSet(r.ids)
		-- an independent count of the areas whose centre is inside the brush's box
		local mins, maxs = e:WorldSpaceAABB()
		local inside = 0
		for _, a in ipairs(all) do
			local c = a:GetCenter()
			if c.x >= mins.x and c.x <= maxs.x and c.y >= mins.y and c.y <= maxs.y and c.z >= mins.z and c.z <= maxs.z then inside = inside + 1 end
		end
		r.centres_in_box = inside
		r.box = {mins, maxs}
		r.internal = {disabled = e:GetInternalVariable("m_isDisabled"), team = e:GetInternalVariable("m_team"), tags = e:GetInternalVariable("tags"), start_disabled = e:GetInternalVariable("start_disabled")}

		-- Q2 / Q3: the paths of the pairs with the engine's cost and the soldier's cost, with the brush, compared with the same paths without
		local engineSame, engineCrossLess, engineCrossMore, soldierSame = 0, 0, 0, 0
		local engineWith, soldierWith = {}, {}
		for i, pr in ipairs(pairsList) do
			local ids = enginePath(pr.a, pr.b)
			local sids = soldierPath(pr.a, pr.b)
			engineWith[i], soldierWith[i] = ids, sids
			if i % 5 == 0 then job:step() end
		end
		r.pairs_crossing_the_zone_before = 0
		for i, pr in ipairs(pairsList) do
			if crosses(pr.ids, set) > 0 then r.pairs_crossing_the_zone_before = r.pairs_crossing_the_zone_before + 1 end
		end

		-- remove the brush, recompute without: the "before" of each pair
		e:Remove()
		job:sleep(0.6)
		r.marked_after_remove = (countBit(NAV_MESH_FUNC_COST))
		for i, pr in ipairs(pairsList) do
			local ids = enginePath(pr.a, pr.b)
			local sids = soldierPath(pr.a, pr.b)
			local ew, sw = engineWith[i], soldierWith[i]
			if ids and ew then
				local cb, ca = crosses(ids, set), crosses(ew, set)
				if ca < cb then engineCrossLess = engineCrossLess + 1 elseif ca > cb then engineCrossMore = engineCrossMore + 1 else engineSame = engineSame + 1 end
			end
			if sids and sw then
				local same = #sids == #sw
				if same then for k = 1, #sids do if sids[k] ~= sw[k] then same = false break end end end
				if same then soldierSame = soldierSame + 1 end
			end
			if i % 5 == 0 then job:step() end
		end
		r.engine_cost_cross_less_with_brush = engineCrossLess
		r.engine_cost_cross_more_with_brush = engineCrossMore
		r.engine_cost_same = engineSame
		r.soldier_cost_same_path = soldierSame
		out[class] = r
	end

	-- Disable / Enable inputs (avoid)
	local e = ents.Create("func_nav_avoid")
	made[#made + 1] = e
	e:SetModel("*1")
	e:SetPos(Vector(-1975, -1550, -100))
	e:Spawn()
	job:sleep(0.6)
	local m0 = (countBit(NAV_MESH_FUNC_COST))
	e:Fire("Disable")
	job:sleep(0.6)
	local m1 = (countBit(NAV_MESH_FUNC_COST))
	local d1 = e:GetInternalVariable("m_isDisabled")
	e:Fire("Enable")
	job:sleep(0.6)
	local m2 = (countBit(NAV_MESH_FUNC_COST))
	out.disable_enable = {marked = m0, after_disable = m1, disabled_var = d1, after_enable = m2}
	e:Remove()
	job:sleep(0.6)

	-- a start-disabled one
	local e2 = ents.Create("func_nav_avoid")
	made[#made + 1] = e2
	e2:SetModel("*1")
	e2:SetPos(Vector(-1975, -1550, -100))
	e2:SetKeyValue("start_disabled", "1")
	e2:Spawn()
	job:sleep(0.6)
	out.start_disabled = {marked = (countBit(NAV_MESH_FUNC_COST)), var = e2:GetInternalVariable("m_isDisabled")}
	e2:Remove()
	job:sleep(0.6)

	-- Q4: func_nav_blocker
	local b = ents.Create("func_nav_blocker")
	made[#made + 1] = b
	b:SetModel("*1")
	b:SetPos(Vector(-1975, -1550, -100))
	b:Spawn()
	job:sleep(0.6)
	local rb = {}
	local blockedAreas = {}
	for _, a in ipairs(all) do if a:IsBlocked(-2, false) then blockedAreas[#blockedAreas + 1] = a end end
	rb.blocked_after_spawn = #blockedAreas
	rb.nav_blocker_bit = (countBit(NAV_MESH_NAV_BLOCKER))
	-- traversable?
	local trav = 0
	for _, a in ipairs(blockedAreas) do if bot.loco:IsAreaTraversable(a) then trav = trav + 1 end end
	rb.blocked_but_traversable = trav
	-- the paths
	local set = {}
	for _, a in ipairs(blockedAreas) do set[a:GetID()] = true end
	local engineCross, soldierCross = 0, 0
	for i, pr in ipairs(pairsList) do
		if not (pr.a:IsBlocked(-2, false) or pr.b:IsBlocked(-2, false)) then
			local ids = enginePath(pr.a, pr.b)
			local sids = soldierPath(pr.a, pr.b)
			if crosses(ids, set) > 0 then engineCross = engineCross + 1 end
			if crosses(sids, set) > 0 then soldierCross = soldierCross + 1 end
		end
		if i % 5 == 0 then job:step() end
	end
	rb.engine_paths_crossing_blocked = engineCross
	rb.soldier_paths_crossing_blocked = soldierCross
	b:Fire("UnblockNav")
	job:sleep(0.6)
	local still = 0
	for _, a in ipairs(all) do if a:IsBlocked(-2, false) then still = still + 1 end end
	rb.blocked_after_unblock = still
	b:Fire("BlockNav")
	job:sleep(0.6)
	local again = 0
	for _, a in ipairs(all) do if a:IsBlocked(-2, false) then again = again + 1 end end
	rb.blocked_after_reblock = again
	b:Remove()
	job:sleep(0.6)
	local rem = 0
	for _, a in ipairs(all) do if a:IsBlocked(-2, false) then rem = rem + 1 end end
	rb.blocked_after_remove = rem
	out.func_nav_blocker = rb
end)

for _, e in ipairs(made) do if IsValid(e) then e:Remove() end end
if not ok then out.error = tostring(err) end
return out
