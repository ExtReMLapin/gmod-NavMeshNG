-- THE MOVING WATER (lua/navmeshng/live/sv_navwater.lua; owner, 2026-12-29): the mesh is made as if the water that moves were not there; while it stands over an area, the links that lead into it are cut, those that lead
-- out stay, and the links inside lead towards the way out only. The mesh that is saved is always the whole one.
-- GLuaTest format, server realm, one frame. The areas are real engine areas high over the map, the water is made up (NW.State). The real water of d1_canals_03: tests/jobs/navwater_job.lua.

local NW, NP
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- the map is cleaned up -> the look that comes a moment later
local function cleaned()
	local look
	stub(NavMeshNG.Fault, "SafeTimer", function(_, _, _, fn) look = fn end)
	hook.GetTable().PostCleanupMap.navmeshng_navwater()

	return look
end

-- the plan of a made-up graph: deep = {name = true}, links = {"ab", "ba", ...} (from, to); the cuts as sorted "ab" strings
local function cuts(deep, links, ladders)
	local names, index, list = {}, {}, {}

	local function node(n)
		if not index[n] then
			names[#names + 1] = n
			index[n] = #names
			list[#names] = {deep = deep[n] or false, x = #names * 100, y = 0, z = 0, to = {}, up = {}}
		end

		return index[n]
	end

	for _, l in ipairs(links) do
		local a, b = node(l[1]), node(l[2])
		table.insert(list[a].to, b)
	end

	for _, l in ipairs(ladders or {}) do
		local a, b = node(l[1]), node(l[2])
		table.insert(list[a].up, b)
	end

	local out = {}

	for _, c in ipairs(NW.Plan(list)) do out[#out + 1] = names[c[1]] .. names[c[2]] end

	table.sort(out)

	return table.concat(out, " ")
end

local function both(...)
	local t = {}

	for _, l in ipairs({...}) do
		t[#t + 1] = {l:sub(1, 1), l:sub(2, 2)}
		t[#t + 1] = {l:sub(2, 2), l:sub(1, 1)}
	end

	return t
end

local column = 0
local made, told

local function area(x, y, z, attr)
	local p = Vector(-9000 + column * 900 + x, -15000 + y, 9500 + (z or 0))
	local a = navmesh.CreateNavArea(p, p + Vector(50, 50, 0))
	a:SetAttributes(attr or 0)
	made[#made + 1] = a

	return a
end

local function join(a, b)
	a:ConnectTo(b)
	b:ConnectTo(a)
end

-- the water of the case: wet[area id] = true, at the height z
local wet, z, there

local function world(list)
	wet, z, there = {}, 0, true
	stub(NW.State, "Areas", function() return list end)
	stub(NW.State, "Waters", function()
		if not there then return {} end

		return {{x0 = -20000, y0 = -20000, x1 = 20000, y1 = 20000, key = "w" .. z}}
	end)
	stub(NW.State, "Deep", function(a) return wet[a:GetID()] == true end)
	stub(NW.State, "Busy", function() return false end)
end

local function links(list)
	local t = {}

	for i, a in ipairs(list) do
		for side = 0, 3 do
			for _, b in ipairs(a:GetAdjacentAreasAtSide(side)) do t[#t + 1] = i .. ">" .. table.KeyFromValue(list, b) .. "@" .. side end
		end
	end

	table.sort(t)

	return table.concat(t, " ")
end

-- 1 dry, 2 and 3 deep, 4 dry: a trough
local function trough()
	local list = {area(0, 0), area(50, 0, -40), area(100, 0, -40), area(150, 0)}

	for i = 1, 3 do join(list[i], list[i + 1]) end

	world(list)
	wet[list[2]:GetID()], wet[list[3]:GetID()] = true, true

	return list
end

return ({
	groupName = "NavMeshNG moving water: one-way links into the areas it covers",
	afterAll = function() if NavMeshNG.ReadyInfo() then NW.Start() end end, -- the water of the map itself
	beforeEach = function()
		NW, NP = NavMeshNG.NavWater, NavMeshNG.NavPrep
		made, column = {}, column + 1
		stub(NW, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
		told = {}
		stub(NavMeshNG.NavHurt, "S", NavMeshNG.NavHurt.New()) -- the zones of the map itself
		stub(NW.State, "Changed", function(areas) table.Add(told, areas) end)
	end,
	afterEach = function()
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "plan: the link into a deep area is cut, the one out of it stays; dry areas are not touched",
			func = function()
				expect(cuts({b = true}, both("ab", "ac"))).to.equal("ab")
			end
		},
		{
			name = "plan: inside, only the links that bring nearer to the way out stay (a dry, b c d deep in a row)",
			func = function()
				expect(cuts({b = true, c = true, d = true}, both("ab", "bc", "cd"))).to.equal("ab bc cd")
			end
		},
		{
			name = "plan: whatever the path, it leads out: from each deep area every walk over the links that stay ends on dry ground",
			func = function()
				local deep, all = {}, {}

				for i = 0, 24 do
					local n = string.char(97 + i)
					deep[n] = i ~= 0

					if i % 5 < 4 then table.Add(all, both(n .. string.char(98 + i))) end
					if i < 20 then table.Add(all, both(n .. string.char(102 + i))) end
				end

				local gone = {}

				for w in cuts(deep, all):gmatch("%S+") do gone[w] = true end

				local go = {}

				for _, l in ipairs(all) do
					if not gone[l[1] .. l[2]] then
						go[l[1]] = go[l[1]] or {}
						table.insert(go[l[1]], l[2])
					end
				end

				-- the longest walk, and that no deep area is a dead end
				local function longest(n, steps)
					expect(steps < 30).to.beTrue()

					if not deep[n] then return end

					expect(go[n]).to.exist()

					for _, m in ipairs(go[n]) do longest(m, steps + 1) end
				end

				for n, d in pairs(deep) do if d then longest(n, 0) end end
			end
		},
		{
			name = "plan: a pool nobody can leave on foot keeps its inner links",
			func = function()
				expect(cuts({b = true, c = true}, {{"a", "b"}, {"b", "c"}, {"c", "b"}})).to.equal("ab")
			end
		},
		{
			name = "plan: a ladder is a way out only where one cannot walk out",
			func = function()
				-- b c deep; c has a ladder up to d; no walk out: b goes to c
				expect(cuts({b = true, c = true}, both("bc"), {{"c", "d"}})).to.equal("cb")
				-- the same with a walk out of b: c goes to b
				expect(cuts({b = true, c = true}, both("ab", "bc"), {{"c", "d"}})).to.equal("ab bc")
			end
		},
		{
			name = "engine: the water comes and goes: links cut and AVOID set, then everything as before, each link on its side",
			func = function()
				local list = trough()
				local before = links(list)
				expect(NW.Pass()).to.equal(2)
				expect(list[1]:IsConnected(list[2])).to.beFalse()
				expect(list[2]:IsConnected(list[1])).to.beTrue()
				expect(list[4]:IsConnected(list[3])).to.beFalse()
				expect(list[3]:IsConnected(list[4])).to.beTrue()
				expect(list[2]:HasAttributes(NAV_MESH_AVOID)).to.beTrue()
				expect(list[1]:HasAttributes(NAV_MESH_AVOID)).to.beFalse()
				expect(list[2]:IsDamaging()).to.beFalse() -- a danger, not a damage: sv_navhurt.lua

				wet = {}
				expect(NW.Pass()).to.equal(0)
				expect(links(list)).to.equal(before)

				for _, a in ipairs(list) do expect(a:GetAttributes()).to.equal(0) end
			end
		},
		{
			name = "engine: the AVOID a mapper had put stays when the water goes, and so do the other marks",
			func = function()
				local list = trough()
				list[2]:SetAttributes(NAV_MESH_AVOID + NAV_MESH_CROUCH)
				list[3]:SetAttributes(NAV_MESH_CROUCH)
				NW.Pass()
				wet = {}
				NW.Pass()
				expect(list[2]:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_CROUCH)
				expect(list[3]:GetAttributes()).to.equal(NAV_MESH_CROUCH)
			end
		},
		{
			name = "engine: the water rises further: what was cut before is planned again from the whole mesh",
			func = function()
				local list = trough()
				local before = links(list)
				wet[list[3]:GetID()] = nil
				NW.Pass()
				expect(list[2]:IsConnected(list[3])).to.beTrue()
				expect(list[3]:IsConnected(list[2])).to.beFalse()
				wet[list[3]:GetID()], wet[list[4]:GetID()] = true, true
				NW.Pass()
				-- the only way out is now the first area
				expect(list[3]:IsConnected(list[2])).to.beTrue()
				expect(list[2]:IsConnected(list[3])).to.beFalse()
				expect(list[4]:IsConnected(list[3])).to.beTrue()
				wet = {}
				NW.Pass()
				expect(links(list)).to.equal(before)
			end
		},
		{
			name = "engine: no way down a ladder into the water, the way up stays; given back after",
			func = function()
				local low, high = area(0, 0), area(60, 0, 200)
				local foot = low:GetCorner(0)
				local lad = navmesh.CreateNavLadder(foot + Vector(55, 25, 200), foot + Vector(55, 25, 0), 24, Vector(-1, 0, 0))
				undo[#undo + 1] = function() if lad:IsValid() then lad:Remove() end end
				lad:SetBottomArea(low)
				low:ConnectTo(lad)
				lad:SetTopForwardArea(high)
				high:ConnectTo(lad)
				world({low, high})
				wet[low:GetID()] = true
				NW.Pass()
				expect(#high:GetLadders()).to.equal(0)
				expect(#low:GetLadders()).to.equal(1)
				expect(lad:GetTopForwardArea() == high).to.beTrue()
				wet = {}
				NW.Pass()
				expect(#high:GetLadders()).to.equal(1)
				expect(#low:GetLadders()).to.equal(1)
			end
		},
		{
			name = "engine: a ladder that is only gone down (d1_canals_11: its foot does not hold it) leads into no covered area either; given back after",
			func = function()
				local low, high = area(0, 0), area(60, 0, 200)
				local foot = low:GetCorner(0)
				local lad = navmesh.CreateNavLadder(foot + Vector(55, 25, 200), foot + Vector(55, 25, 0), 24, Vector(-1, 0, 0))
				undo[#undo + 1] = function() if lad:IsValid() then lad:Remove() end end
				lad:SetBottomArea(low)
				lad:SetTopForwardArea(high)
				high:ConnectTo(lad)
				if #low:GetLadders() > 0 then low:Disconnect(lad) end
				world({low, high})
				wet[low:GetID()] = true
				NW.Pass()
				expect(#low:GetLadders()).to.equal(0)
				expect(#high:GetLadders()).to.equal(0)
				wet = {}
				NW.Pass()
				expect(#high:GetLadders()).to.equal(1)
				expect(#low:GetLadders()).to.equal(0)
			end
		},
		{
			name = "NW.Whole: what runs inside sees the whole mesh (a save), the cuts are back after, also when it raises",
			func = function()
				local list = trough()
				local before = links(list)
				NW.Pass()
				local during, attr
				local r = NW.Whole(function(x) during, attr = links(list), list[2]:GetAttributes() return x + 1 end, 4)
				expect(r).to.equal(5)
				expect(during).to.equal(before)
				expect(attr).to.equal(0)
				expect(list[1]:IsConnected(list[2])).to.beFalse()
				expect(list[2]:HasAttributes(NAV_MESH_AVOID)).to.beTrue()

				expect(pcall(NW.Whole, function() error("no disk") end)).to.beFalse()
				expect(list[1]:IsConnected(list[2])).to.beFalse()
			end
		},
		{
			name = "navmesh.Save by anybody writes the whole mesh",
			func = function()
				local list = trough()
				local before, during = links(list), nil
				NW.Pass()
				stub(NavMeshNG.Detour.Original, "Save", function() during = links(list) end)
				navmesh.Save()
				expect(during).to.equal(before)
				expect(list[1]:IsConnected(list[2])).to.beFalse()
			end
		},
		{
			name = "the snapshot of the cache holds the whole mesh, without our AVOID",
			func = function()
				local list = trough()
				NW.Pass()
				stub(navmesh, "GetAllNavAreas", function() return list end)
				local got
				stub(NP, "WriteCache", function(snap) got = snap return "x" end)
				NP.SaveCache({map = "x"})
				expect(#got.areas[1].to).to.equal(1)
				expect(#got.areas[2].to).to.equal(2)
				expect(got.areas[2].attr).to.equal(0)
			end
		},
		{
			name = "the marks of the moment (a locked door, a cost brush, a blocker, a lift) are not part of the mesh in the cache",
			func = function()
				local list = {area(0, 0, 0, 1 + 268435456), area(100, 0, 0, 8 + 536870912), area(200, 0, 0, 4096 + 1073741824), area(300, 0, 0, 4 + 65536 + 131072)}
				world(list)
				stub(navmesh, "GetAllNavAreas", function() return list end)
				local got
				stub(NP, "WriteCache", function(snap) got = snap return "x" end)
				NP.SaveCache({map = "x"})
				expect(got.areas[1].attr).to.equal(1)
				expect(got.areas[2].attr).to.equal(8)
				expect(got.areas[3].attr).to.equal(4096)
				expect(got.areas[4].attr).to.equal(4)
			end
		},
		{
			name = "the watch looks at the areas only when the water has moved, and one last time when it has stopped",
			func = function()
				trough()
				local n = 0
				local real = NW.Pass
				stub(NW, "Pass", function(...) n = n + 1 return real(...) end)
				NW.Watch()
				expect(n).to.equal(1)
				for _ = 1, 3 do NW.Watch() end
				expect(n).to.equal(2)
				z = 10
				NW.Watch()
				z = 14
				NW.Watch()
				expect(n).to.equal(4)
				for _ = 1, 3 do NW.Watch() end
				expect(n).to.equal(5)
			end
		},
		{
			name = "the water is looked at every second only from the input that moves it until it stands still; a removal too; one that goes back by itself or is carried is always looked at",
			func = function()
				trough()
				local runs, free = false, false
				stub(NW.State, "Free", function() return free end)
				stub(NavMeshNG.Fault, "SafeTimer", function(id, every, times)
					if id == "navmeshng_navwater" then runs = every == 1 and times == 0 end
				end)
				stub(timer, "Remove", function(id) if id == "navmeshng_navwater" then runs = false end end)
				stub(timer, "Exists", function(id) return id == "navmeshng_navwater" and runs end)
				local function hooked(name) return (hook.GetTable()[name] or {}).navmeshng_navwater end
				undo[#undo + 1] = function() NW.Listen(false) end

				NW.Start()
				expect(runs).to.beTrue()
				for _ = 1, 3 do NW.Watch() end
				expect(runs).to.beFalse()

				local water, door = {GetClass = function() return "func_water_analog" end}, {GetClass = function() return "func_door" end}
				expect(hooked("AcceptInput")(door, "Open")).to.beNil()
				expect(runs).to.beFalse()
				expect(hooked("AcceptInput")(water, "Open")).to.beNil()
				expect(runs).to.beTrue()

				-- told again just before a look that would have been the last: it has not moved yet
				NW.Watch()
				hooked("AcceptInput")(water, "Close")
				NW.Watch()
				expect(runs).to.beTrue()

				for i = 1, 5 do
					z = i
					NW.Watch()
					expect(runs).to.beTrue()
				end

				for _ = 1, 3 do NW.Watch() end
				expect(runs).to.beFalse()
				hooked("EntityRemoved")(water)
				expect(runs).to.beTrue()

				free = true
				NW.Start()
				for _ = 1, 5 do NW.Watch() end
				expect(runs).to.beTrue()

				-- a generation that begins: nothing waits for its end, which announces the mesh
				free = false
				NW.Start()
				for _ = 1, 3 do NW.Watch() end
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navwater()
				expect(runs).to.beFalse()

				there = false
				NW.Start()
				expect(runs).to.beFalse()
				expect(hooked("AcceptInput")).to.beNil()
				expect(hooked("EntityRemoved")).to.beNil()
			end
		},
		{
			name = "a map cleanup: the water is where it began; one look a moment later puts the mesh right",
			func = function()
				local list = trough()
				local before = links(list)
				NW.Watch()
				local look = cleaned()
				expect(links(list)).notTo.equal(before)
				wet, told = {}, {}
				look()
				expect(links(list)).to.equal(before)
				for i = 1, 4 do expect(table.HasValue(told, list[i])).to.beTrue() end -- the way is open again: who waited has to know
			end
		},
		{
			name = "those who draw the mesh are told at once which areas changed, each time the water covers more or less of them",
			func = function()
				local list = trough()
				NW.Watch()
				for i = 1, 4 do expect(table.HasValue(told, list[i])).to.beTrue() end
				told = {}
				z = 5
				NW.Watch()
				expect(#told).to.equal(0) -- it moved, the same areas are covered
				z, wet = 10, {}
				NW.Watch()
				for i = 1, 4 do expect(table.HasValue(told, list[i])).to.beTrue() end
			end
		},
		{
			name = "the water is taken away by a script: the mesh is whole again",
			func = function()
				local list = trough()
				local before = links(list)
				NW.Watch()
				expect(links(list)).notTo.equal(before)
				there = false
				NW.Watch()
				expect(links(list)).to.equal(before)
			end
		},
		{
			name = "nothing is done while a generation works, and its start gives the links back (the old mesh is read before it goes)",
			func = function()
				local list = trough()
				local before = links(list)
				NW.Watch()
				NW.Pause()
				expect(links(list)).to.equal(before)
				stub(NW.State, "Busy", function() return true end)
				z = 50
				NW.Watch()
				expect(links(list)).to.equal(before)
			end
		},
		{
			name = "an area that is gone or is another one now is left alone",
			func = function()
				local list = trough()
				NW.Pass()
				NW.S.cuts[1].from.x = NW.S.cuts[1].from.x + 500 -- the id belongs to another area
				local a, b = NW.S.cuts[1].from.id, NW.S.cuts[1].to.id
				NW.Lift()
				expect(navmesh.GetNavAreaByID(a):IsConnected(navmesh.GetNavAreaByID(b))).to.beFalse()
				expect(#NW.S.cuts).to.equal(0)
			end
		},
		{
			name = "navmeshng_navwater 0: the mesh is left whole",
			func = function()
				local list = trough()
				local before = links(list)
				NW.Watch()
				expect(links(list)).notTo.equal(before)
				local real = NavMeshNG.Cvar
				stub(NavMeshNG, "Cvar", function(n) if n == "navmeshng_navwater" then return 0 end return real(n) end)
				NW.Start()
				expect(links(list)).to.equal(before)
			end
		},
		{
			name = "the start: at each mesh that is ready and after a map cleanup",
			func = function()
				trough()
				local n = 0
				stub(NW, "Start", function() n = n + 1 end)
				hook.GetTable()["NavMeshNG_MeshReady"]["navmeshng_navwater"]({source = "loaded"})
				cleaned()()
				expect(n).to.equal(2)
			end
		},
		{
			name = "generation: water that moves is not deep water, water of the map is",
			func = function()
				local NG = NavMeshNG.Require("NavGen")
				stub(util, "PointContents", function() return CONTENTS_WATER end)
				local W = NG.TraceWorld({movingWater = {NULL}})
				stub(NG, "StaticWater", function() return false end)
				expect(W.deep(0, 0, 0)).to.beFalse()
				stub(NG, "StaticWater", function() return true end)
				expect(W.deep(0, 0, 0)).to.beTrue()
				-- a map without moving water asks nothing more
				stub(NG, "StaticWater", function() error("asked") end)
				expect(NG.TraceWorld({movingWater = {}}).deep(0, 0, 0)).to.beTrue()
			end
		},
	}
})
