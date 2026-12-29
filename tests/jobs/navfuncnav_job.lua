-- The marks of the mesh under a func_nav_avoid / func_nav_prefer, on the real engine (sv_navblocked.lua, NB.KeepMarks). No map of the test server has such a brush, so they are made on brush models of the map.
-- A dedicated server, on a map with damage zones (d1_canals_05) or moving water (d1_canals_03):
--   lua_job tests/jobs/navfuncnav_job.lua {gen = true}      gen: makes the mesh first, with a brush already there, as on a map that has one; mark = 128: the brush goes over the areas with that mark
-- Says, after each thing done to the brushes: how many areas carry FUNC_COST, which marks were lost and which came (none of the two, but FUNC_COST), how long the areas were without their marks.

local args = job.args or {}
local out, made = {}, {}
local function say(...) out[#out + 1] = string.format(...) end
local COST = NAV_MESH_FUNC_COST
local NH, NP, NW = NavMeshNG.NavHurt, NavMeshNG.NavPrep, NavMeshNG.NavWater

-- the brush model whose box, put on one of the areas, holds the most centres of marked areas: {model, place}
local function spot()
	local best, score = nil, 0
	local marked = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do if bit.band(a:GetAttributes(), args.mark or -1) ~= 0 then marked[#marked + 1] = a:GetCenter() end end

	for m = 1, 400 do
		local e = ents.Create("info_target")
		e:SetModel("*" .. m)
		local lo, hi = e:GetModelBounds()
		e:Remove()
		if not lo or hi.x - lo.x < 1 then break end

		if hi.z - lo.z > 8 then
			for i = 1, #marked, math.max(1, math.floor(#marked / 60)) do
				job:step()
				local n, d, mid = 0, (hi - lo) / 2, marked[i]
				for _, c in ipairs(marked) do if math.abs(c.x - mid.x) < d.x and math.abs(c.y - mid.y) < d.y and math.abs(c.z - mid.z) < d.z then n = n + 1 end end
				if n > score then best, score = {"*" .. m, mid - (lo + hi) / 2, mid}, n end
			end
		end
	end

	return best, score
end

local function brush(class, at)
	local e = ents.Create(class)
	e:SetModel(at[1])
	e:SetPos(at[2])
	e:Spawn()
	e:Activate()
	made[#made + 1] = e

	return e
end

local function read()
	local t = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do t[a:GetID()] = {a:GetAttributes(), a} end

	return t
end

local was

local function compare(what)
	local cost, lost, came, bits = 0, 0, 0, {}

	for id, r in pairs(read()) do
		local old = was[id] and was[id][1] or 0
		if bit.band(r[1], COST) ~= 0 then cost = cost + 1 end
		local gone, new = bit.band(old, bit.bnot(bit.bor(r[1], COST))), bit.band(r[1], bit.bnot(bit.bor(old, COST)))
		if gone ~= 0 then lost = lost + 1 bits[gone] = (bits[gone] or 0) + 1 end
		if new ~= 0 then came = came + 1 end
	end

	local list = {}
	for b, n in pairs(bits) do list[#list + 1] = b .. " x" .. n end
	say("%s: FUNC_COST on %d, marks lost on %d (%s), marks come on %d", what, cost, lost, table.concat(list, ", "), came)
end

-- game time from a wipe to the marks back, tick by tick for a second
local function act(what, fn)
	local t0, bare, first = CurTime(), 0, nil
	fn()

	for _ = 1, math.ceil(1.2 / engine.TickInterval()) do
		job:ticks(1)
		local n = 0
		for id, r in pairs(was) do if bit.band(r[1], bit.bnot(COST)) ~= 0 and r[2]:GetAttributes() == COST then n = n + 1 end end
		if n > 0 then bare, first = bare + 1, first or CurTime() - t0 end
	end

	compare(what)
	if first then say("   without their marks during %d ticks, from +%.3f s", bare, first) end
end

local ok, err = pcall(function()
	job:sleep_game(2)

	local at, n

	if args.gen then
		if navmesh.GetNavAreaCount() == 0 then
			local done = false
			NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function() done = true end)
			while not done do job:frames(1) end
			job:sleep_game(3)
		end

		at, n = spot()
		brush("func_nav_avoid", at)
		job:sleep_game(1)
		local fresh
		hook.Add("NavMeshNG_MeshReady", "navmeshng_test_funcnav", function() fresh = read() end)
		local done, res = false, nil
		NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function(r) done, res = true, r end)
		while not done or not fresh do job:frames(1) end
		job:sleep_game(3)
		hook.Remove("NavMeshNG_MeshReady", "navmeshng_test_funcnav")
		say("made with the brush there: %d areas in %.1f s", res and res.areas or 0, res and res.seconds or 0)
		was = fresh
		-- the marks of the water and of the zones of the moment may come after
		compare("a new mesh, 3 s after")
		made[1]:Remove()
		job:sleep_game(1)
		-- as if the brush had never been there, for what follows
		for _, r in pairs(fresh) do r[2]:SetAttributes(bit.band(r[1], bit.bnot(COST))) end
	end

	at, n = at or spot(), n
	say("%s: %d areas, %d damage marks, %d water marks; brush model %s on %s, %s marked areas in it", game.GetMap(), navmesh.GetNavAreaCount(), table.Count(NH.S.marks), #NW.S.marks, at[1], tostring(at[3]), tostring(n))
	was = read()
	local a, b
	act("avoid made", function() a = brush("func_nav_avoid", at) end)
	act("prefer made on it", function() b = brush("func_nav_prefer", at) end)
	act("avoid off", function() a:Fire("Disable") end)
	act("avoid on", function() a:Fire("Enable") end)
	act("on, off, on in one frame", function() a:Fire("Enable") a:Fire("Disable") b:Fire("Enable") end)
	act("avoid removed", function() a:Remove() end)
	act("zones and water looked at again", function() NH.Start() NW.Start() end)

	-- what a save sees: none of the marks of the moment
	local mine, leaked, all = {}, 0, 0
	for id in pairs(NH.S.marks) do mine[id] = true end
	for _, m in ipairs(NW.S.marks) do mine[m.id] = true end
	NH.Whole(function()
		for id, r in pairs(read()) do
			if bit.band(r[1], NAV_MESH_AVOID) ~= 0 then leaked, all = leaked + (mine[id] and 1 or 0), all + 1 end
		end
	end)
	say("a save sees %d of the %d marks of the moment, and %d AVOID in all (0 on a mesh of ours that replaced none of a mapper)", leaked, table.Count(mine), all)
	act("after it", function() end)

	-- a blocker that shares its place with the prefer
	local c
	local function red() local k = 0 for _, r in pairs(was) do if r[2]:IsBlocked(-2, false) then k = k + 1 end end return k end
	local before = red()
	c = brush("func_nav_blocker", at)
	job:sleep_game(1)
	local early = red()
	b:Fire("Enable")
	job:sleep_game(10)
	say("a func_nav_blocker there: %d red areas before, %d after 1 s, %d 10 s after an Enable of the prefer", before, early, red())
	c:Remove()
	job:sleep_game(1)
	say("   removed: %d", red())
	act("prefer removed", function() b:Remove() end)
end)

hook.Remove("NavMeshNG_MeshReady", "navmeshng_test_funcnav")
for _, e in ipairs(made) do if IsValid(e) then e:Remove() end end
if not ok then out.error = tostring(err) end

return out
