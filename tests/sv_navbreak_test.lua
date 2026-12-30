-- WHAT A PLAYER CAN BREAK (lua/navmeshng/live/sv_navbreak.lua; owner, 2026-12-30: boards, vent grates, a wall one breaks, a pane): it is no wall for the generator, its top is a floor and so is what lies under it; the areas
-- in its place are closed while it stands, those on its top once it is gone. Nothing is generated at the moment it breaks.
-- GLuaTest format, server realm, one frame. The plans are pure (a made-up room); the links are on real engine areas high over the map, the things are made up (NK.State). The real maps: tests/jobs/navbreak_job.lua.

local NK, NG, NP, NO
local undo, made = {}, {}
local column = 0

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function box(x0, y0, z0, x1, y1, z1)
	return {{1, 0, 0, x1}, {-1, 0, 0, -x0}, {0, 1, 0, y1}, {0, -1, 0, -y0}, {0, 0, 1, z1}, {0, 0, -1, -z0}, x0 = x0, y0 = y0, z0 = z0, x1 = x1, y1 = y1, z1 = z1}
end

local function thing(id, floor, ...) return {id = id, floor = floor, solids = {...}} end

-- an entity as the rule reads it
local function fake(class, v)
	v = v or {}
	local e = {}

	function e.IsValid() return v.valid ~= false end
	function e.GetClass() return class end
	function e.GetName() return v.name or "" end
	function e.Health() return v.health or 50 end
	function e.GetSolid() return v.solid or SOLID_VPHYSICS end
	function e.IsSolid() return (v.solid or SOLID_VPHYSICS) ~= SOLID_NONE and not v.through end
	function e.IsMarkedForDeletion() return v.marked == true end
	function e.OBBMins() return Vector(-20, -20, -20) end -- a crate
	function e.OBBMaxs() return Vector(20, 20, 20) end
	function e.GetForward() return Vector(1, 0, 0) end
	function e.GetRight() return Vector(0, -1, 0) end
	function e.GetUp() return Vector(0, 0, 1) end
	function e.GetCollisionGroup() return COLLISION_GROUP_NONE end
	function e.GetParent() return v.parent or NULL end
	function e.CreatedByMap() return v.map ~= false end
	function e.MapCreationID() return v.map == false and -1 or v.id or 1234 end
	function e.HasSpawnFlags(_, f) return bit.band(v.flags or 0, f) == f end
	function e.GetInternalVariable(_, key) return ({m_Material = v.material or 1, m_takedamage = v.takedamage or 2, m_bIsBroken = v.broken == true})[key] end

	function e.GetPhysicsObject()
		return {IsValid = function() return true end, IsMotionEnabled = function() return v.motion == true end}
	end

	return e
end

-- a square room of side s at 0, 0, its ground at 0; hole = {x0, y0, x1, y1, z}: the ground is at z there
local function room(s, hole)
	local W = {}

	local function ground(x, y)
		return hole and x >= hole[1] and y >= hole[2] and x <= hole[3] and y <= hole[4] and hole[5] or 0
	end

	-- the body, 26 u wide, meets the ground of its corners when it is a step higher
	function W.fits(x, y, z)
		if x < 13 or y < 13 or x > s - 13 or y > s - 13 then return false end

		for dx = -13, 13, 26 do
			for dy = -13, 13, 26 do if ground(x + dx, y + dy) > z + 18 then return false end end
		end

		return true
	end

	function W.floor(x, y, z)
		local g = ground(x, y)
		return g <= z + 20 and g >= z - 64 and g or nil
	end

	function W.below(x, y, z)
		local g = ground(x, y)
		if z >= g then return g, true end
		return nil, "none"
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for k = 0, 8 do
			local t = k / 8
			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then return false end
		end

		return true
	end

	return W
end

local function plan(W, things, seeds, links)
	local P, why = NP.PlanMesh(NK.World(W, things), {seeds = seeds, things = things}, {cell = 13, links = links, borders = true, edgeRows = true, mergeFlat = true, nudge = true, memMB = 500})
	assert(P, why)

	return P
end

-- for each kept rectangle, how many of its cells touch the solid with the body, and how many do not -> rectangles inside, rectangles that mix
local function sort(P, s)
	local inside, out = {}, {}

	for c = 1, P.G.count do
		local x, y = NG.CellXY(P.G, c)
		local z, r = P.G.zv[c], P.R.id[c]
		local set = NK.Touches(s, x, y, z + 18, z + 72, 13) and inside or out
		set[r] = (set[r] or 0) + 1
	end

	local n, mix = 0, 0

	for r in pairs(inside) do
		n = n + 1
		if out[r] then mix = mix + 1 end
	end

	return n, mix, inside
end

-- is there a way from the rectangle at a to the one at b that goes through no rectangle of the set
local function way(P, a, b, without)
	local L, seen, todo = P.L, {[a] = true}, {a}

	while #todo > 0 do
		local r = table.remove(todo)
		if r == b then return true end

		for _, kind in ipairs({L.adj, L.jump or {}, L.drop or {}}) do
			for o in pairs(kind[r] or {}) do
				if not seen[o] and not without[o] then
					seen[o] = true
					todo[#todo + 1] = o
				end
			end
		end
	end

	return false
end

local function rectAt(P, x, y, z)
	local c = NG.Find(P.G, math.floor(x / 13 + 0.5), math.floor(y / 13 + 0.5), z)

	return c and P.R.id[c]
end

local function area(x, y, w, h, z)
	local p = Vector(-9000 + column * 900 + x, 13000 + y, 9500 + (z or 0))
	local a = navmesh.CreateNavArea(p, p + Vector(w, h, 0))
	made[#made + 1] = a

	return a
end

-- a solid over the areas of this case
local function here(x0, y0, z0, x1, y1, z1)
	local ox, oy = -9000 + column * 900, 13000

	return box(ox + x0, oy + y0, 9500 + z0, ox + x1, oy + y1, 9500 + z1)
end

local function links(list)
	local t = {}

	for i, a in ipairs(list) do
		for j, b in ipairs(list) do if a ~= b and a:IsConnected(b) then t[#t + 1] = i .. j end end
	end

	return table.concat(t, " ")
end

-- the links a path can take: the engine's search goes through no red area
local function ways(list)
	local t = {}

	for i, a in ipairs(list) do
		for j, b in ipairs(list) do if a ~= b and a:IsConnected(b) and not a:IsBlocked() and not b:IsBlocked() then t[#t + 1] = i .. j end end
	end

	return table.concat(t, " ")
end

-- three areas in a row joined both ways; the one in the middle holds a wall one breaks
local function row()
	local list = {area(0, 0, 100, 60), area(100, 0, 30, 60), area(130, 0, 100, 60)}

	for i = 1, 2 do
		list[i]:ConnectTo(list[i + 1])
		list[i + 1]:ConnectTo(list[i])
	end

	return list
end

local things, stand, told, later
local ID = "navmeshng_navbreak"
local standsNow -- NK.State.Stands, which the cases replace

return ({
	groupName = "NavMeshNG what one can break: no wall, two floors, links that follow (server)",
	beforeEach = function()
		NK, NG, NP, NO = NavMeshNG.NavBreak, NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep, NavMeshNG.Require("NavObstacle")
		made, things, stand, told, later, column = {}, {}, {}, {}, nil, column + 1
		if not NK then return end

		stub(NavMeshNG.NavWater, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
		stub(NavMeshNG.NavWater.State, "Waters", function() return {} end)
		stub(NavMeshNG.NavWater.State, "Changed", function() end)
		stub(NK, "S", NK.New())
		stub(NK.State, "Things", function() return things end)
		standsNow = NK.State.Stands
		stub(NK.State, "Stands", function(t) return stand[t.id] ~= false end)
		stub(NK.State, "Floor", function() return nil end)
		stub(NK.State, "Busy", function() return false end)
		stub(NavMeshNG.NavBlocked.State, "Test", function() return false end) -- so high it is all solid
		stub(NK.State, "Ours", function() return true end)
		stub(NK.State, "Changed", function(areas) table.Add(told, areas) end)
		stub(NK.State, "Later", function(_, fn) later = fn end)
	end,
	afterEach = function()
		if NK and NK.S.listening then NK.Listen(false) end

		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "the rule: what the map made, that stands still and has health to lose: a frozen board, a grate, a wall, a pane; never what is loose, what nobody can break, what a player spawned",
			func = function()
				local yes, no = {fake("prop_physics", {flags = 8}), fake("prop_dynamic"), fake("func_breakable"), fake("func_breakable", {material = 0}), fake("func_breakable_surf", {material = 0}),
					fake("func_physbox", {flags = 32768}), fake("func_breakable", {health = 0, takedamage = 0, name = "wall"})}, -- the last one: only the map breaks it
					{fake("prop_physics", {flags = 8, motion = true}), fake("prop_physics"), fake("prop_physics", {flags = 8, health = 0}), fake("prop_physics", {flags = 8, map = false}),
					fake("func_breakable", {health = 0, takedamage = 0}), fake("func_brush"), fake("prop_dynamic", {health = 0}), fake("func_breakable_surf", {material = 0, broken = true}), NULL}

				for i, e in ipairs(yes) do expect(i .. tostring(NO.Breaks(e))).to.equal(i .. "true") end
				for i, e in ipairs(no) do expect(i .. tostring(NO.Breaks(e))).to.equal(i .. "false") end
			end
		},
		{
			name = "a wall that only the map takes away is one too: broken, let go, killed or switched off by one of its outputs (the walls the antlion guard goes through in d2_prison_03, d2_prison_05, d3_c17_12)",
			func = function()
				stub(NO, "Fired", function(name) return ({plug = {["break"] = true}, tile = {enablemotion = true}, brush = {disable = true}, light = {turnon = true}, gone = {kill = true}, ghost = {disablecollision = true}})[name] or {} end)
				local soft = {health = 0, takedamage = 0}
				local function e(class, name, flags) return fake(class, {health = soft.health, takedamage = soft.takedamage, name = name, flags = flags}) end

				local yes = {e("prop_physics", "plug", 8), e("func_physbox", "tile", 32768), e("func_brush", "brush"), e("func_brush", "gone"), e("prop_dynamic", "gone"), e("prop_dynamic", "ghost"), e("func_wall_toggle", "gone")}
				local no = {e("prop_physics", "light", 8), e("func_brush", "light"), e("func_brush", ""), e("func_brush", "tile"), e("prop_dynamic", "tile"), e("func_door", "gone"), e("prop_physics", "plug")}
				for i, x in ipairs(yes) do expect(i .. tostring(NO.Breaks(x))).to.equal(i .. "true") end
				for i, x in ipairs(no) do expect(i .. tostring(NO.Breaks(x))).to.equal(i .. "false") end
				expect(NO.Holds(fake("func_brush", {name = "brush", through = true}))).to.beFalse() -- switched off
			end
		},
		{
			name = "one that breaks is gone at once, also in the tick in which the game still has it: no body meets it any more, or it is to be removed (gm_chinatown3: a window that stayed closed for ever)",
			func = function()
				expect(NO.Holds(fake("func_breakable"))).to.beTrue()
				expect(NO.Holds(fake("func_breakable", {through = true}))).to.beFalse()
				expect(NO.Holds(fake("prop_physics", {flags = 8, marked = true}))).to.beFalse()
			end
		},
		{
			name = "a board that somebody takes with a physgun and freezes elsewhere stands no more: its place is a way; put back, to a unit or two, it closes it again",
			func = function()
				local e = fake("prop_physics", {flags = 8, id = 71})
				local pos, ang = Vector(100, 200, 300), Angle(0, 90, 0)
				function e.GetPos() return pos end
				function e.GetAngles() return ang end
				function e.GetModel() return "models/x.mdl" end
				stub(ents, "FindByClass", function(class) return class == "prop_physics" and {e} or {} end)
				stub(NK, "known", {})
				stub(NavMeshNG.Require("NavSolid"), "EntityBrushes", function() return {box(0, 0, 0, 10, 10, 10)} end)
				function e.GetModelScale() return 1 end
				local t = NK.Things()[1]
				t.ent = e
				expect((standsNow(t))).to.beTrue()
				pos = Vector(100, 260, 300)
				expect((standsNow(t))).to.beFalse()
				pos = Vector(101, 200, 300.5)
				expect((standsNow(t))).to.beTrue()
				ang = Angle(0, 45, 0)
				expect((standsNow(t))).to.beFalse()
			end
		},
		{
			name = "a func_lod that an output of the map kills (the sawmill, the cabin and the lodge of ep2_outland_12) is one of them; it has no other input: 'disable' takes none away",
			func = function()
				stub(NO, "Fired", function(name) return ({sawmill_lods = {kill = true}, off = {disable = true, toggle = true}})[name] or {} end)
				local e = fake("func_lod", {health = 0, takedamage = 0, name = "sawmill_lods", id = 72})
				expect(NO.Breaks(e)).to.beTrue()
				expect(NO.Breaks(fake("func_lod", {health = 0, takedamage = 0, name = "off"}))).to.beFalse()
				expect(NO.Breaks(fake("func_lod", {health = 0, takedamage = 0}))).to.beFalse()
				e.GetBrushSurfaces = function() return {1} end
				expect(NO.BreaksFloor(e)).to.beTrue()

				function e.GetPos() return Vector(0, 0, 0) end
				function e.GetAngles() return Angle(0, 0, 0) end
				function e.GetModel() return "*72" end
				stub(ents, "FindByClass", function(class) return class == "func_lod" and {e} or {} end)
				stub(NK, "known", {})
				stub(NK.State, "Brushes", function() return {[72] = {{{1, 0, 0, 5}, {-1, 0, 0, 5}, {0, 1, 0, 5}, {0, -1, 0, 5}, {0, 0, 1, 5}, {0, 0, -1, 5}}}} end)
				local list = NK.Things()
				expect(list ~= nil and #list).to.equal(1)
				expect(list[1].floor).to.beTrue()
			end
		},
		{
			name = "a map cleanup makes the new one while the game still has the old one: looked at again once the old one is gone, and not for ever",
			func = function()
				local list, going = row(), true
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(ways(list)).to.equal("")
				expect(later == nil).to.beTrue()

				stub(NK.State, "Stands", function() return not going, going end)
				NK.Look()
				expect(ways(list)).to.equal("12 21 23 32")
				local again = later
				expect(again ~= nil).to.beTrue()

				going, later = false, nil
				again()
				expect(ways(list)).to.equal("")
				expect(later == nil).to.beTrue()
			end
		},
		{
			name = "no floor on what breaks under the feet, nor on what the map can move",
			func = function()
				expect(NO.BreaksFloor(fake("func_breakable"))).to.beTrue()
				expect(NO.BreaksFloor(fake("prop_physics", {flags = 8}))).to.beTrue()
				expect(NO.BreaksFloor(fake("func_breakable", {flags = 2}))).to.beFalse() -- on touch
				expect(NO.BreaksFloor(fake("func_breakable", {flags = 4}))).to.beFalse() -- on pressure
				expect(NO.BreaksFloor(fake("prop_dynamic", {name = "arm"}))).to.beFalse()

				-- a clip that keeps the monsters out until the scenario lifts it (ep2_outland_05: 452 areas over a room, on nothing)
				local clip, shown = fake("func_brush", {name = "clip"}), fake("func_brush", {name = "bridge"})
				clip.GetBrushSurfaces, shown.GetBrushSurfaces = function() return {} end, function() return {1} end
				expect(NO.BreaksFloor(clip)).to.beFalse()
				expect(NO.BreaksFloor(shown)).to.beTrue()
			end
		},
		{
			name = "the walls of the generator: what one can break is none, with navmeshng_navbreak 0 it is one again",
			func = function()
				local body, line = NG.WallFilters(2)
				local e = fake("func_breakable")
				e.IsWorld = function() return false end
				local real = NavMeshNG.Cvar
				expect(tostring(body(e))).to.equal("false")
				expect(tostring(line(e))).to.equal("false")
				stub(NavMeshNG, "Cvar", function(name) if name == "navmeshng_navbreak" then return 0 end return real(name) end)
				expect(body(e)).to.beTrue()
				expect(line(e)).to.beTrue()
			end
		},
		{
			name = "a crate in a room: its place is meshed, in areas of its own, and so is its top; no area holds a cell in it and a cell beside it",
			func = function()
				local s = box(140, 140, 0, 200, 200, 48)
				local P = plan(room(400), {thing(1, true, s)}, {{39, 39, 0}, {169, 169, 48}}, true)
				local n, mix = sort(P, s)
				expect(n > 0).to.beTrue()
				expect(mix).to.equal(0)
				expect(rectAt(P, 169, 169, 0) ~= nil).to.beTrue()
				expect(rectAt(P, 169, 169, 48) ~= nil).to.beTrue()
				expect(P.G.zv[NG.Find(P.G, 13, 13, 48)]).to.equal(48)
			end
		},
		{
			name = "a wall one breaks between two halves of a room: every way across goes through its own areas",
			func = function()
				local s = box(0, 198, 0, 400, 206, 120)
				local P = plan(room(400), {thing(1, true, s)}, {{39, 39, 0}}, true)
				local n, mix, inside = sort(P, s)
				local a, b = rectAt(P, 195, 52, 0), rectAt(P, 195, 351, 0)
				expect(n > 0).to.beTrue()
				expect(mix).to.equal(0)
				expect(a ~= nil and b ~= nil).to.beTrue()
				expect(way(P, a, b, {})).to.beTrue()
				expect(way(P, a, b, inside)).to.beFalse()
			end
		},
		{
			name = "a plank over a pit: a floor on it AND the floor of the pit under it (owner: both layers)",
			func = function()
				local s = box(0, 150, -4, 400, 250, 0)
				local P = plan(room(400, {130, 0, 270, 400, -50}), {thing(1, true, s)}, {{39, 39, 0}, {195, 39, -50}}, true)
				local up, down = rectAt(P, 195, 195, 0), rectAt(P, 195, 195, -50)
				expect(up ~= nil).to.beTrue()
				expect(down ~= nil).to.beTrue()
				expect(up ~= down).to.beTrue()

				-- the part over the pit is not one area with the ground beside it: that one stays when the plank goes
				expect(rectAt(P, 52, 195, 0) ~= up).to.beTrue()
			end
		},
		{
			name = "BUG: the search round these things and the marks of their cells hand the frame back (gm_chinatown3: one frame of 1.1 s), and give the same with it",
			func = function()
				local W, list = room(2000), {thing(1, true, box(100, 100, 0, 1500, 1500, 40))}
				local n = 0
				local function yield() n = n + 1 end
				local seeds = NK.Seeds(W, list, 13, yield)

				expect(n > 100).to.beTrue()
				expect(#seeds).to.equal(#NK.Seeds(W, list, 13))

				local function cells()
					local G = {cell = 13, count = 3 * NG.YIELD_EVERY, ix = {}, iy = {}, zv = {}, ox = {}, oy = {}}
					for c = 1, G.count do G.ix[c], G.iy[c], G.zv[c] = c % 100, math.floor(c / 100), 0 end
					return G
				end

				n = 0
				local marked = NK.Mark(cells(), W, list, yield)
				expect(n).to.equal(3)
				expect(marked > 0).to.beTrue()
				expect(marked).to.equal(NK.Mark(cells(), W, list))

				n = 0
				NavMeshNG.NavGate.MarkPlaces(cells(), list, yield)
				NavMeshNG.NavGate.Mark(cells(), {floor = function() end}, list, yield)
				expect(n).to.equal(6)
			end
		},
		{
			name = "the slats of a grate are no floor: the rest of the grate is where the body would stand (d1_canals_01)",
			func = function()
				local W = NK.World(room(400), {thing(1, true, box(195, 150, 0, 205, 250, 14), box(198, 150, 14, 202, 250, 100))})
				expect(W.floor(197, 200, 0)).to.equal(0)
				expect(W.floor(200, 200, 90)).to.equal(100)
				local P = plan(room(400), {thing(1, true, box(195, 150, 0, 205, 250, 14), box(198, 150, 14, 202, 250, 100))}, {{39, 39, 0}}, true)
				for c = 1, P.G.count do expect(P.G.zv[c] == 0 or P.G.zv[c] == 100).to.beTrue() end
			end
		},
		{
			name = "the damage zones are looked at again when something breaks: a plank just over a toxic pool keeps the feet out of it (d1_canals_05)",
			func = function()
				row()
				things = {thing(8, true, here(100, 0, -4, 130, 60, 0))}
				local n = 0
				stub(NavMeshNG.NavHurt, "Again", function() n = n + 1 end)
				NK.Start()
				n = 0
				NK.Look()
				expect(n).to.equal(0)
				stand[8] = false
				NK.Look()
				expect(n).to.equal(1)
			end
		},
		{
			name = "an air duct that opens over a floor 30 u lower: the body leaves it crouched and climbs back, one way 120 u over it (the grate and the pipe of d1_canals_03)",
			func = function()
				for depth, back in pairs({[30] = true, [120] = false}) do
					local W = room(400, {200, 0, 400, 400, -depth})
					local open = W.fits

					-- west of x = 200 a ceiling 40 u over the ground, in a wall
					function W.fits(x, y, z) return x > 213 and open(x, y, z) end
					function W.fitsLow(x, y, z) return open(x, y, z) and (z >= 0 and z <= 2 or x > 213) and x + 13 <= 387 end
					function W.sweepLow(ax, ay, az, bx, by, bz)
						for k = 0, 16 do
							if not W.fitsLow(ax + (bx - ax) * k / 16, ay + (by - ay) * k / 16, az + (bz - az) * k / 16) then return false end
						end

						return true
					end

					local P = assert(NP.PlanMesh(W, {seeds = {{39, 195, 0}, {351, 195, -depth}}}, {cell = 13, links = true, crouch = true, memMB = 500}))
					local duct, low = {}, {}

					for c = 1, P.G.count do (P.G.zv[c] == 0 and duct or low)[P.R.id[c]] = true end

					local function joined(from, to)
						for _, kind in ipairs({P.L.jump, P.L.drop}) do
							for a, set in pairs(kind) do
								for b in pairs(from[a] and set or {}) do if to[b] then return true end end
							end
						end

						return false
					end

					expect(depth .. tostring(joined(duct, low))).to.equal(depth .. "true")
					expect(depth .. tostring(joined(low, duct))).to.equal(depth .. tostring(back))
				end
			end
		},
		{
			name = "what lies just behind a passage is looked for: a narrow ledge no other seed falls on is in the mesh when the body can go on to it, and not when nothing leads there",
			func = function()
				-- the ground ends at x = 200 over a deep hole; a ledge of one cell, 20 u lower, 40 u further
				local function made(list)
					local W = room(400, {200, 0, 400, 400, -900})
					local ground, open = W.floor, W.fits

					function W.floor(x, y, z)
						if x >= 240 and x <= 256 then return z >= -40 and z <= 44 and -20 or nil end
						return ground(x, y, z)
					end

					function W.below(x, y, z)
						if x >= 240 and x <= 256 and z >= -20 then return -20, true end
						if x < 200 and z >= 0 then return 0, true end
						return nil, "none"
					end

					function W.fits(x, y, z) return x >= 13 and y >= 13 and y <= 387 and x <= 387 and (x > 213 or z >= -18) end

					local P = plan(W, list, {{39, 195, 0}}, true)
					local n = 0
					for c = 1, P.G.count do if P.G.zv[c] == -20 and P.keep[P.R.id[c]] then n = n + 1 end end

					return n
				end

				expect(made({})).to.equal(0)
				expect(made({thing(1, false, box(198, 150, 0, 202, 250, 60))}) > 0).to.beTrue()
			end
		},
		{
			name = "a pane between two ledges: no jump goes through it, unless it begins or ends in its place",
			func = function()
				local hole = {150, 0, 250, 400, -500}

				local function across(list)
					local P = plan(room(400, hole), list, {{39, 39, 0}, {351, 351, 0}}, true)
					local n = 0 -- from one ledge to the other

					for a, to in pairs(P.L.jump or {}) do
						for b in pairs(to) do
							local ax, bx = P.R.x0[a] * 13, P.R.x0[b] * 13
							if ax < 150 and bx > 250 or ax > 250 and bx < 150 then n = n + 1 end
						end
					end

					return n
				end

				local open = across({})
				expect(open > 0).to.beTrue()
				expect(across({thing(1, false, box(196, 0, 0, 204, 400, 120))})).to.equal(0)
			end
		},
		{
			name = "while it stands the areas in its place are closed, both ways, and told as 'may be blocked'; broken, the links are back, and after a map cleanup closed again",
			func = function()
				local list = row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(ways(list)).to.equal("")
				expect(list[2]:HasAttributes(NAV_MESH_TRANSIENT)).to.beTrue()
				expect(list[1]:HasAttributes(NAV_MESH_TRANSIENT)).to.beFalse()

				stand[7], told = false, {}
				NK.Look()
				expect(ways(list)).to.equal("12 21 23 32")
				expect(list[2]:HasAttributes(NAV_MESH_TRANSIENT)).to.beFalse()
				expect(table.HasValue(told, list[2]) and table.HasValue(told, list[1])).to.beTrue()

				stand[7] = true
				NK.Look()
				expect(ways(list)).to.equal("")
			end
		},
		{
			name = "what is closed is red (owner, 2026-12-30: as behind a locked door), with the mark that keeps the game from taking it off; open, it is not; a save sees no red of ours; a red somebody else put stays",
			func = function()
				local list = row()
				local function red() local s = "" for _, a in ipairs(list) do s = s .. (a:IsBlocked() and "1" or "0") .. (a:HasAttributes(NAV_MESH_BLOCKED_LUA) and "1" or "0") .. " " end return s end
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(red()).to.equal("00 11 00 ")
				local seen
				NavMeshNG.NavHurt.Whole(function() seen = red() end)
				expect(seen).to.equal("00 00 00 ")
				expect(red()).to.equal("00 11 00 ")
				stand[7] = false
				NK.Look()
				expect(red()).to.equal("00 00 00 ")
				stand[7] = true
				NK.Look()
				expect(red()).to.equal("00 11 00 ")
				NK.Pause()
				expect(red()).to.equal("00 00 00 ")

				list[2]:MarkAsBlocked()
				NK.Start()
				stand[7] = false
				NK.Look()
				expect(red()).to.equal("00 11 00 ")
				list[2]:MarkAsUnblocked()

				-- the top of a plank that is gone
				stand[7], things = false, {thing(7, true, here(100, 0, -10, 130, 60, 0))}
				NK.Start()
				expect(red()).to.equal("00 11 00 ")
				expect(list[2]:HasAttributes(NAV_MESH_TRANSIENT)).to.beFalse()
				stand[7] = true
				NK.Look()
				expect(red()).to.equal("00 00 00 ")
			end
		},
		{
			name = "a wall that stands is red and keeps its links (owner, 2026-12-30: as a locked door, so that a bot sees something to break and not the end of the world); only the top of a plank that is gone loses them, there is a hole",
			func = function()
				local list = row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(list[2]:IsBlocked()).to.beTrue()
				expect(links(list)).to.equal("12 21 23 32")
				stand[7] = false
				NK.Look()
				expect(list[2]:IsBlocked()).to.beFalse()
				expect(links(list)).to.equal("12 21 23 32")

				-- a plank and a wall on it: the plank goes, the wall still holds; then the wall comes back over the hole
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100)), thing(8, true, here(100, 0, -4, 130, 60, 0))}
				stand[7], stand[8] = true, true
				NK.Start()
				expect(links(list)).to.equal("12 21 23 32")
				stand[8] = false
				NK.Look()
				expect(list[2]:IsBlocked()).to.beTrue()
				expect(links(list)).to.equal("")
				stand[8] = true
				NK.Look()
				expect(list[2]:IsBlocked()).to.beTrue()
				expect(links(list)).to.equal("12 21 23 32")
				stand[8] = false
				NK.Look()
				NavMeshNG.NavHurt.Whole(function() expect(links(list)).to.equal("12 21 23 32") end)
				expect(links(list)).to.equal("")
			end
		},
		{
			name = "BUG: a map cleanup gives back what was broken and tells nobody (d2_coast_04: 114 red areas, 0 after): a moment later its place is closed again",
			func = function()
				local list, after = row(), nil
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				stand[7] = false
				NK.Start()
				expect(ways(list)).to.equal("12 21 23 32")
				expect(hook.GetTable().PostCleanupMap[ID] ~= nil).to.beTrue()
				stub(NavMeshNG.Fault, "SafeTimer", function(_, _, _, fn) after = fn end)
				hook.GetTable().PostCleanupMap[ID]()
				stand[7] = true
				after()
				expect(ways(list)).to.equal("")
				expect(list[2]:IsBlocked()).to.beTrue()

				-- closed before, open after: told too
				hook.GetTable().PostCleanupMap[ID]()
				stand[7], told = false, {}
				after()
				expect(list[2]:IsBlocked()).to.beFalse()
				expect(table.HasValue(told, list[2])).to.beTrue()
			end
		},
		{
			name = "BUG: a board that breaks before a locked door (the game's own red), under a func_nav_blocker or in a wall takes its own red off and leaves theirs, whoever came first",
			func = function()
				local PROP_DOOR, BLOCKER = 268435456, -2147483648
				local list = row()
				local a = list[2]
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}

				local function game(mark)
					a:MarkAsBlocked()
					a:SetAttributes(bit.bor(bit.band(a:GetAttributes(), bit.bnot(65536)), mark))
				end

				for _, mark in ipairs({PROP_DOOR, BLOCKER}) do
					stand[7] = true
					game(mark)
					NK.Start()
					expect(a:HasAttributes(NAV_MESH_BLOCKED_LUA)).to.beTrue()
					stand[7] = false
					NK.Look()
					expect(a:GetAttributes()).to.equal(mark)
					if mark == PROP_DOOR then expect(a:IsBlocked()).to.beTrue() end -- the engine does not count a func_nav_blocker there
					a:MarkAsUnblocked()

					stand[7] = true
					NK.Look()
					a:SetAttributes(bit.bor(a:GetAttributes(), mark))
					stand[7] = false
					NK.Look()
					expect(a:GetAttributes()).to.equal(mark)
					a:MarkAsUnblocked()
				end

				-- the mark of a wall has no bit
				stub(NavMeshNG.NavBlocked.State, "Test", function() return true end)
				game(0)
				stand[7] = true
				NK.Look()
				stand[7] = false
				NK.Look()
				expect(a:IsBlocked()).to.beTrue()
				expect(a:GetAttributes()).to.equal(0)
			end
		},
		{
			name = "BUG: a locked door is opened behind a board that stands: the game takes every red off its floor, ours too (measured); it is back in the next tick",
			func = function()
				local NB, list, soon = NavMeshNG.NavBlocked, row(), nil
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				stub(NB.State, "AreasIn", function() return {list[2]} end)
				stub(NB.State, "Soon", function(fn) soon = fn end)
				stub(NB.State, "Changed", function() end)
				local door = {IsValid = function() return true end, GetClass = function() return "prop_door_rotating" end, WorldSpaceAABB = function() return Vector(), Vector(4, 48, 108) end, GetInternalVariable = function() return true end}
				hook.GetTable().AcceptInput.navmeshng_navblocked_doors(door, "Unlock")
				local marks = list[2]:GetAttributes()
				list[2]:MarkAsUnblocked()
				list[2]:SetAttributes(marks)
				expect(list[2]:IsBlocked()).to.beFalse()
				soon()
				expect(list[2]:IsBlocked()).to.beTrue()
				expect(list[2]:GetAttributes()).to.equal(marks) -- MarkAsBlocked adds its bit once more to one that has it (measured)
				stand[7] = false
				NK.Look()
				expect(list[2]:IsBlocked()).to.beFalse()
			end
		},
		{
			name = "BUG: after another mesh (navmesh.Load, a backup) the number is another area's: it is not closed, and its red is not taken off",
			func = function()
				local list = row()
				local function move(a, y) for i = 0, 3 do a:SetCorner(i, a:GetCorner(i) + Vector(0, y, 0)) end end
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				stand[7] = false
				NK.Start()
				move(list[2], 300)
				stand[7] = true
				NK.Look()
				expect(ways(list)).to.equal("12 21 23 32")
				expect(list[2]:IsBlocked()).to.beFalse()

				move(list[2], -300)
				NK.Look()
				expect(list[2]:IsBlocked()).to.beTrue()
				move(list[2], 300)
				NK.Pause()
				expect(list[2]:IsBlocked()).to.beTrue()
			end
		},
		{
			name = "a generation that begins: all is given back and nothing waits, MeshReady comes at every end of it",
			func = function()
				local list = row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				later = nil
				hook.GetTable().NavMeshNG_GenerationStarted[ID]()
				expect(ways(list)).to.equal("12 21 23 32")
				expect(later == nil).to.beTrue()
			end
		},
		{
			name = "the areas on its top are open while it stands and closed once it is gone; what lies beside stays",
			func = function()
				local list = row()
				things = {thing(8, true, here(100, 0, -4, 130, 60, 0))}
				NK.Start()
				expect(ways(list)).to.equal("12 21 23 32")
				stand[8] = false
				NK.Look()
				expect(ways(list)).to.equal("")
				stand[8] = true
				NK.Look()
				expect(ways(list)).to.equal("12 21 23 32")
			end
		},
		{
			name = "its top a step over a floor is no loss: that area stays when it is gone",
			func = function()
				local list = row()
				stub(NK.State, "Floor", function(p) return p.z - 10 end)
				things = {thing(8, true, here(100, 0, -10, 130, 60, 0))}
				stand[8] = false
				NK.Start()
				expect(ways(list)).to.equal("12 21 23 32")
			end
		},
		{
			name = "two things in one place: open once both are gone",
			func = function()
				local list = row()
				things = {thing(1, false, here(112, 0, 0, 118, 30, 100)), thing(2, false, here(112, 30, 0, 118, 60, 100))}
				NK.Start()
				stand[1] = false
				NK.Look()
				expect(ways(list)).to.equal("")
				stand[2] = false
				NK.Look()
				expect(ways(list)).to.equal("12 21 23 32")
			end
		},
		{
			name = "the moving water and a wall one breaks cut the same link: neither gives back what the other holds",
			func = function()
				local list = row()
				local NW, wet = NavMeshNG.NavWater, true
				local w = here(120, 0, 0, 300, 60, 100)
				stub(NW.State, "Waters", function() return {{x0 = w.x0, y0 = w.y0, x1 = w.x1, y1 = w.y1, key = tostring(wet)}} end)
				stub(NW.State, "Deep", function(a) return wet and a == list[3] end)
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NW.Pass()
				expect(ways(list)).to.equal("12 21 32")
				NK.Start()
				expect(ways(list)).to.equal("")
				wet = false
				NW.Pass()
				expect(ways(list)).to.equal("")
				wet = true
				NW.Pass()
				stand[7] = false
				NK.Look()
				expect(ways(list)).to.equal("12 21 32")
				wet = false
				NW.Pass()
				expect(ways(list)).to.equal("12 21 23 32")
			end
		},
		{
			name = "a save sees the whole mesh, without our mark, and the mesh is as before after it, also when the save fails",
			func = function()
				local list = row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				local seen, mark

				NavMeshNG.NavHurt.Whole(function() seen, mark = ways(list), list[2]:HasAttributes(NAV_MESH_TRANSIENT) end)
				expect(seen).to.equal("12 21 23 32")
				expect(mark).to.beFalse()
				expect(ways(list)).to.equal("")
				expect(list[2]:HasAttributes(NAV_MESH_TRANSIENT)).to.beTrue()
				expect((pcall(NavMeshNG.NavHurt.Whole, function() error("x") end))).to.beFalse()
				expect(ways(list)).to.equal("")
			end
		},
		{
			name = "a mark a person put is kept: 'may be blocked' was there before, it stays",
			func = function()
				local list = row()
				list[2]:SetAttributes(NAV_MESH_TRANSIENT)
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				stand[7] = false
				NK.Look()
				expect(list[2]:HasAttributes(NAV_MESH_TRANSIENT)).to.beTrue()
			end
		},
		{
			name = "the game tells: its removal, damage, an input, a physgun or a gravity gun make one look at the next tick; anything else makes none, and there is no hook on a map that has no such thing",
			func = function()
				local mine, other = fake("prop_physics", {id = 7}), fake("prop_physics", {id = 99})
				NK.Start()
				expect(NK.S.listening).to.beFalse()
				expect(hook.GetTable().EntityRemoved["navmeshng_navbreak"] == nil).to.beTrue()

				row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(NK.S.listening).to.beTrue()

				for name, args in pairs({EntityRemoved = {mine}, AcceptInput = {mine, "Break"}, PostEntityTakeDamage = {mine}, OnPhysgunPickup = {NULL, mine}, GravGunOnPickedUp = {NULL, mine}, GravGunPunt = {NULL, mine}}) do
					later = nil
					local fn = hook.GetTable()[name]["navmeshng_navbreak"]
					expect(fn(unpack(args)) == nil).to.beTrue()
					expect(name .. tostring(later ~= nil)).to.equal(name .. "true")
				end

				later = nil
				hook.GetTable().EntityRemoved["navmeshng_navbreak"](other)
				expect(later == nil).to.beTrue()
			end
		},
		{
			name = "BUG: a pane (func_breakable_surf) that a bullet breaks makes no hook run (gm_fugu_lawson: its floor stayed red until another one broke): it is asked to tell, once, and again the new one after a cleanup; the rooms hear of it too",
			func = function()
				local L = NavMeshNG.Live
				local keys, heard = 0, 0

				local function pane()
					local e = fake("func_breakable_surf", {id = 7})
					function e.SetKeyValue(_, k, v) keys = keys + (k == "OnBreak" and v == "!self,navmeshng_broken,,0,-1" and 1 or 100) end

					return e
				end

				local e = pane()
				stub(ents, "GetMapCreatedEntity", function(id) return id == 7 and e or NULL end)
				stub(NK.State, "Stands", standsNow)
				row()
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				things[1].pos, things[1].ang = Vector(0, 0, 0), Angle(0, 0, 0)
				stub(NO, "IsAt", function() return true end)
				NK.Start()
				NK.Look()
				expect(keys).to.equal(1)

				L.Breaks("x_other", function(ent) heard = heard + (ent == e and 1 or 100) end)
				undo[#undo + 1] = function() L.Breaks("x_other", nil) end
				later = nil
				local tell = hook.GetTable().AcceptInput.navmeshng_broken
				expect(tell(e, "Break") == nil).to.beTrue()
				expect(later == nil and heard == 0).to.beTrue()
				expect(tell(e, "navmeshng_broken")).to.beTrue() -- the engine has no such input: it would say so in the console
				expect(later ~= nil and heard == 1).to.beTrue()

				e = pane()
				things[1].ent = nil
				NK.Start()
				expect(keys).to.equal(2)

				L.Breaks("x_other", nil)
				NK.Listen(false)
				expect(L.hears[ID] == nil and L.hears.x_other == nil).to.beTrue()
				local on = hook.GetTable().AcceptInput
				expect((on and on.navmeshng_broken ~= nil or false) == (next(L.hears) ~= nil)).to.beTrue() -- no hook when nobody listens
			end
		},
		{
			name = "the marks 'blocked' of a new mesh: what one can break is no wall",
			func = function()
				local NB = NavMeshNG.NavBlocked
				local e = fake("prop_physics", {flags = 8})
				e.IsWorld, e.IsPlayer, e.IsNPC, e.IsNextBot = function() return false end, function() return false end, function() return false end, function() return false end
				expect(NB.IsWall(e)).to.beFalse()
				local hard = fake("prop_physics", {flags = 8, health = 0})
				hard.IsWorld, hard.IsPlayer, hard.IsNPC, hard.IsNextBot = e.IsWorld, e.IsPlayer, e.IsNPC, e.IsNextBot
				expect(NB.IsWall(hard)).to.beTrue()
			end
		},
		{
			name = "a mesh that is not ours is left alone: it was not cut along these things",
			func = function()
				local list = row()
				stub(NK.State, "Ours", function() return false end)
				things = {thing(7, false, here(112, 0, 0, 118, 60, 100))}
				NK.Start()
				expect(ways(list)).to.equal("12 21 23 32")
			end
		},
	}
})
