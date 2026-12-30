-- THE DAMAGE ZONES (lua/navmeshng/live/sv_navhurt.lua; owner, 2026-12-29, d1_canals_05: a toxic pool, an electric cable): the mesh is cut along the edge of every trigger_hurt, and the areas inside one that is on
-- carry NAV_MESH_AVOID as long as it is. A small danger never marks a large area. The mark is of the moment: no save holds it.
-- GLuaTest format, server realm, one frame. The plans are pure (a made-up room); the marks are on real engine areas high over the map, the zones are made up (NH.State). The real map: tests/jobs/navhurt_job.lua.

local NH, NG, NP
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

-- an empty square room of side s at 0, 0
local function room(s)
	local W = {}
	function W.fits(x, y) return x >= 13 and y >= 13 and x <= s - 13 and y <= s - 13 end
	function W.floor(_, _, z) return z >= -20 and z <= 64 and 0 or nil end
	function W.below(_, _, z) if z >= 0 then return 0, true end return nil, "none" end
	function W.sweep(ax, ay, _, bx, by) return W.fits(ax, ay) and W.fits(bx, by) end

	return W
end

-- every kept rectangle: is it inside the danger, outside it, or both? -> number inside, number that mix, cells inside
local function sort(plan, solid)
	local kind, inside, mix, cells = {}, 0, 0, 0

	for c = 1, plan.G.count do
		local x, y = NG.CellXY(plan.G, c)
		local hurt = NH.Touches(solid, x, y, plan.G.zv[c], plan.G.cell / 2) -- anywhere on its square
		local r = plan.R.id[c]
		if hurt then cells = cells + 1 end
		if kind[r] == nil then kind[r] = hurt elseif kind[r] ~= hurt then kind[r] = "mix" end
	end

	for _, k in pairs(kind) do
		if k == "mix" then mix = mix + 1 elseif k then inside = inside + 1 end
	end

	return inside, mix, cells
end

local function area(x, y, w, h, attr)
	local p = Vector(-9000 + column * 900 + x, 14000 + y, 9500)
	local a = navmesh.CreateNavArea(p, p + Vector(w, h, 0))
	a:SetAttributes(attr or 0)
	made[#made + 1] = a

	return a
end

local function avoid(a) return a:HasAttributes(NAV_MESH_AVOID) end

-- the kept rectangles without danger that hold a point where the body is hurt (every 2 u of each) -> number of them, number without danger
local function green(plan, solids)
	local bad, n = 0, 0

	for r = 1, plan.R.count do
		if plan.keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(plan.G, plan.R, plan.L, r)
			local all, some = true, false

			for x = x0 + 1, x1 - 1, 2 do
				for y = y0 + 1, y1 - 1, 2 do
					local hurt = false
					for _, s in ipairs(solids) do hurt = hurt or NH.Touches(s, x, y, 0) end
					all, some = all and hurt, some or hurt
				end
			end

			local cx, cy, marked = (x0 + x1) / 2, (y0 + y1) / 2, false
			for _, s in ipairs(solids) do marked = marked or NH.Touches(s, cx, cy, 0, plan.G.cell / 2) end
			if not marked then n = n + 1 end
			if not marked and some then bad = bad + 1 end
		end
	end

	return bad, n
end

-- a trigger_hurt as the game gives it
local function trigger(o)
	return {IsValid = function() return true end, EntIndex = function() return o.i end, GetModel = function() return o.model or "*7" end, GetPos = function() return o.pos or Vector(0, 0, 0) end,
		GetAngles = function() return Angle(0, 0, 0) end, HasSpawnFlags = function(_, f) return bit.band(o.flags or 1, f) == f end, GetParent = function() return o.parent or NULL end,
		GetName = function() return o.name or "" end, WorldSpaceAABB = function() return Vector(0, 0, 0), Vector(10, 10, 10) end,
		GetInternalVariable = function(_, k)
			return ({m_flDamage = o.damage or 10, m_flOriginalDamage = o.first or o.damage or 10, m_damageModel = o.model1 and 1 or 0, m_bDisabled = o.off == true, m_iFilterName = o.filter or ""})[k]
		end}
end

local function carrier(class, parent)
	return {IsValid = function() return true end, GetClass = function() return class end, GetParent = function() return parent or NULL end}
end

-- the real NH.State.Zones of the file, over these triggers, each a box of 10 u where it stands
local realZones

local function triggers(list)
	stub(NH.State, "Zones", realZones)
	stub(NH.State, "Triggers", function() return list end)
	stub(NH.State, "Brushes", function(models)
		local t = {}
		for m in pairs(models) do t[m] = {{{1, 0, 0, 10}, {-1, 0, 0, 0}, {0, 1, 0, 10}, {0, -1, 0, 0}, {0, 0, 1, 10}, {0, 0, -1, 0}}} end

		return t
	end)
end

-- a dry area, two in the danger in a row, a dry one, joined both ways
local function row()
	local list = {area(0, 0, 100, 100), area(100, 0, 100, 100), area(200, 0, 100, 100), area(300, 0, 100, 100)}

	for i = 1, 3 do
		list[i]:ConnectTo(list[i + 1])
		list[i + 1]:ConnectTo(list[i])
	end

	return list
end

local function links(list)
	local t = {}

	for i, a in ipairs(list) do
		for j, b in ipairs(list) do if a ~= b and a:IsConnected(b) then t[#t + 1] = i .. j end end
	end

	return table.concat(t, " ")
end

-- a zone over the areas of this case: a box of the column, on or off
local zones, told, later, now

-- what waits for the next tick, or for the end of a hold
local function run(t)
	now = now + (t or 0)
	local l = later
	later = nil
	if l then l.fn() end
end

local function hooked(name) return (hook.GetTable()[name] or {}).navmeshng_navhurt end

local function zone(x0, y0, x1, y1, key)
	local ox, oy = -9000 + column * 900, 14000
	local z = {key = key or "z", on = true, solids = {box(ox + x0, oy + y0, 9490, ox + x1, oy + y1, 9560)}}
	zones[#zones + 1] = z

	return z
end

return ({
	groupName = "NavMeshNG damage zones: cut out of the mesh, AVOID while they are on (server)",
	afterAll = function() if NH and NavMeshNG.ReadyInfo() then NH.Start() end end, -- the zones of the map itself
	beforeEach = function()
		NH, NG, NP = NavMeshNG.NavHurt, NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
		made, zones, told, column = {}, {}, {}, column + 1
		if not NH then return end

		realZones = NH.State.Zones
		stub(NavMeshNG.NavWater, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
		stub(NavMeshNG.NavWater.State, "Waters", function() return {} end)
		stub(NavMeshNG.NavWater.State, "Changed", function() end)
		stub(NH, "S", NH.New())
		stub(NH.State, "Zones", function() return zones end)
		stub(NH.State, "Busy", function() return false end)
		later, now = nil, 1000
		stub(NH.State, "Now", function() return now end)
		stub(NH.State, "Later", function(delay, fn) later = {delay = delay, fn = fn} end)
		stub(NH.State, "Changed", function(areas) table.Add(told, areas) end)
	end,
	afterEach = function()
		if NH and NH.S.listening then NH.Listen(false) end

		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "the ground of an area is the top of what one can break, a prop too, as long as it stands: a plank 8 u over the bottom of a toxic pool (d1_canals_05)",
			func = function()
				local at = Vector(-9000 + column * 900, 14000, 9500)
				local plank = ents.Create("prop_physics")
				plank:SetModel("models/props_junk/wood_crate001a.mdl")
				plank:SetPos(at)
				plank:Spawn()
				plank:GetPhysicsObject():EnableMotion(false)
				undo[#undo + 1] = function() if IsValid(plank) then plank:Remove() end end
				local top = at.z + plank:OBBMaxs().z
				local is = false
				stub(NavMeshNG.NavBreak, "Is", function(e) return is and e == plank end)
				stub(NavMeshNG.NavBreak, "S", {listening = true, closed = {}})
				expect(math.abs(NH.State.Floor(Vector(at.x, at.y, top + 3)) - top - 3) < 0.01).to.beTrue()
				is = true
				expect(math.abs(NH.State.Floor(Vector(at.x, at.y, top + 3)) - top) < 1).to.beTrue()

				-- beside it, over the slit between two planks: the body is held by its edge
				local edge = at.x + plank:OBBMaxs().x + 4
				expect(math.abs(NH.State.Floor(Vector(edge, at.y, top + 3)) - top) < 1).to.beTrue()
				expect(math.abs(NH.State.Floor(Vector(edge + 20, at.y, top + 3)) - top - 3) < 0.01).to.beTrue()
			end
		},
		{
			name = "Again: the areas of a zone are found again, its place being the same",
			func = function()
				local list, felt = row(), 0
				local p = list[2]:GetCorner(0)
				zones[1] = {key = 1, on = true, solids = {box(p.x, p.y, p.z - 5, p.x + 200, p.y + 100, p.z + 50)}}
				NH.Start()
				stub(NH.State, "Floor", function(q) felt = felt + 1 return q.z end)
				NH.Watch()
				expect(felt).to.equal(0)
				expect(avoid(list[2])).to.beTrue()
				zones[1].solids[1].z1 = p.z - 4 -- as if the floor had come up out of it
				NH.Again()
				expect(avoid(list[2])).to.beFalse()
			end
		},
		{
			name = "Touches: the body of a player, 32 u wide and 1 u around (a trigger is felt before it is touched), 72 u high on its floor, meets the brush or not: beside it, over it, under it, at a slanted side",
			func = function()
				local b = box(0, 0, 50, 18, 18, 68) -- the cable of d1_canals_05: 18 u, at the height of the chest
				expect(NH.Touches(b, 9, 9, 0)).to.beTrue()
				expect(NH.Touches(b, -16, 9, 0)).to.beTrue()
				expect(NH.Touches(b, -18, 9, 0)).to.beFalse()
				expect(NH.Touches(b, 9, 34, 0)).to.beTrue()
				expect(NH.Touches(b, 9, 36, 0)).to.beFalse()
				expect(NH.Touches(b, 9, 9, 70)).to.beFalse()
				expect(NH.Touches(b, 9, 9, -30)).to.beFalse()

				-- the corner cut at x + y = 100
				local s = box(0, 0, 0, 100, 100, 50)
				s[#s + 1] = {0.70710678, 0.70710678, 0, 70.710678}
				expect(NH.Touches(s, 40, 40, 0)).to.beTrue()
				expect(NH.Touches(s, 60, 60, 0)).to.beTrue()
				expect(NH.Touches(s, 70, 70, 0)).to.beFalse()
			end
		},
		{
			name = "the plan: a small danger in the middle of a room has areas of its own, none is half in it, whatever the cover; no floor is lost",
			func = function()
				local solid = box(300, 300, 40, 318, 318, 58)

				for _, cell in ipairs({13, 26}) do
					for _, decomp in ipairs({"best", "greedy"}) do
						local function plan(hurt)
							return (NP.PlanMesh(room(624), {spawns = {{100, 100, 0}}, hurt = hurt}, NP.PlanOptions({cell = cell, decomp = decomp})))
						end

						local whole, cut = plan(nil), plan({solid})
						local _, mixed = sort(whole, solid)
						expect(mixed).to.beGreaterThan(0) -- the room is one area without the rule
						local inside, mix, cells = sort(cut, solid)
						expect(mix).to.equal(0)
						expect(cells).to.beGreaterThan(0)
						expect(inside).to.beBetween(1, 2)
						expect(cut.G.count).to.equal(whole.G.count)
						expect(cut.stats.kept).to.beLessThan(whole.stats.kept + 9)
					end
				end
			end
		},
		{
			name = "the plan: a pool from wall to wall stays joined to the floor on both sides (one may have to cross it)",
			func = function()
				local plan = NP.PlanMesh(room(624), {spawns = {{100, 100, 0}}, hurt = {box(200, -50, -20, 400, 700, 8)}}, NP.PlanOptions({cell = 13}))
				local first = plan.R.id[1]
				local seen, front, n = {[first] = true}, {first}, 0

				while #front > 0 do
					local r = table.remove(front)
					n = n + 1

					for b in pairs(plan.L.adj[r]) do
						if plan.keep[b] and not seen[b] then
							seen[b] = true
							front[#front + 1] = b
						end
					end
				end

				expect(n).to.equal(plan.stats.kept)
				expect(n).to.beGreaterThan(2)
			end
		},
		{
			name = "the plan: a danger over a passage where one crouches makes a kind of its own there too",
			func = function()
				local G = {count = 3, crouchCells = 2, cr = {[2] = true, [3] = "0/4"}, hurt = {[1] = true, [3] = true}}
				local k = NG.Kinds(G)
				expect(k[1] ~= nil and k[2] ~= nil and k[3] ~= nil).to.beTrue()
				expect(k[1] ~= k[2] and k[2] ~= k[3] and k[1] ~= k[3]).to.beTrue()
				G.hurt = nil
				expect(NG.Kinds(G)).to.equal(G.cr)
				G.crouchCells = 0
				expect(NG.Kinds(G)).to.beNil()
			end
		},
		{
			name = "the marks: AVOID on the areas in the zone, not beside it; off when the map turns it off, on again after; who draws the mesh is told of those only",
			func = function()
				local inside, beside = area(0, 0, 100, 100), area(200, 0, 100, 100)
				local z = zone(-20, -20, 110, 110)
				expect(NH.Pass()).to.equal(1)
				expect(avoid(inside)).to.beTrue()
				expect(avoid(beside)).to.beFalse()
				expect(#told).to.equal(1)
				NH.Pass()
				expect(#told).to.equal(1)

				z.on = false
				expect(NH.Pass()).to.equal(0)
				expect(avoid(inside)).to.beFalse()
				z.on = true
				NH.Pass()
				expect(avoid(inside)).to.beTrue()
				expect(#told).to.equal(3)

				zones[1] = nil -- killed by the map
				NH.Pass()
				expect(avoid(inside)).to.beFalse()
			end
		},
		{
			name = "the marks: a small danger never marks a large area (a mesh that is not ours), even in its middle; it marks the small area under it, and a zone over most of an area does",
			func = function()
				local large, small, most = area(0, 0, 400, 400), area(500, 0, 39, 39), area(0, 500, 100, 100)
				zone(190, 190, 208, 208, "a")
				zone(510, 10, 528, 28, "b")
				zone(0, 500, 80, 620, "c")
				NH.Pass()
				expect(avoid(large)).to.beFalse()
				expect(avoid(small)).to.beTrue()
				expect(avoid(most)).to.beTrue()
			end
		},
		{
			name = "the marks: the engine's IsDamaging is true for the areas of a zone that is on, also where the mapper had put AVOID, and false in the tick it goes off; two zones on one area: until the last is off; not in one that only another addon marked",
			func = function()
				local a, b, theirs, inside = area(0, 0, 100, 100), area(200, 0, 100, 100, NAV_MESH_AVOID), area(400, 0, 100, 100), area(600, 0, 100, 100)
				local one, two = zone(-20, -20, 320, 120, "one"), zone(-20, -20, 120, 120, "two")
				local other = zone(580, -20, 720, 120, "other")
				theirs:MarkAsDamaging(1000)
				inside:MarkAsDamaging(1000)
				NH.Pass()
				expect(a:IsDamaging()).to.beTrue()
				expect(b:IsDamaging()).to.beTrue()
				NH.Whole(function() end)
				expect(a:IsDamaging()).to.beTrue()

				one.on, other.on = false, false
				NH.Pass()
				expect(a:IsDamaging()).to.beTrue()
				expect(b:IsDamaging()).to.beFalse()
				expect(inside:IsDamaging()).to.beTrue()
				two.on = false
				NH.Pass()
				expect(a:IsDamaging()).to.beFalse()
				expect(theirs:IsDamaging()).to.beTrue()

				two.on = true
				NH.Pass()
				expect(a:IsDamaging()).to.beTrue()
				NH.Pause()
				expect(a:IsDamaging()).to.beFalse()
			end
		},
		{
			name = "the marks: a zone that moves takes its mark with it",
			func = function()
				local a, b = area(0, 0, 100, 100), area(200, 0, 100, 100)
				zone(0, 0, 100, 100, "here")
				NH.Pass()
				zones = {}
				zone(200, 0, 300, 100, "there")
				NH.Pass()
				expect(avoid(a)).to.beFalse()
				expect(avoid(b)).to.beTrue()

				-- the same zone, somewhere else at the next look
				zones = {}
				zone(0, 0, 100, 100, "there")
				NH.Pass()
				expect(avoid(a)).to.beTrue()
				expect(avoid(b)).to.beFalse()
			end
		},
		{
			name = "the marks: the AVOID a mapper had put stays when the zone is off, and so do the other marks",
			func = function()
				local a, b = area(0, 0, 100, 100, NAV_MESH_AVOID), area(200, 0, 100, 100, NAV_MESH_CROUCH)
				local z = zone(-20, -20, 320, 120)
				NH.Pass()
				z.on = false
				NH.Pass()
				expect(a:GetAttributes()).to.equal(NAV_MESH_AVOID)
				expect(b:GetAttributes()).to.equal(NAV_MESH_CROUCH)
			end
		},
		{
			name = "a save, the cache and the carried marks see the mesh without ours; they are back after, also when it raises",
			func = function()
				local a = area(0, 0, 100, 100)
				zone(-20, -20, 120, 120)
				NH.Pass()
				local seen
				expect(NH.Whole(function(x) seen = avoid(a) return x, 2 end, 1)).to.equal(1)
				expect(seen).to.beFalse()
				expect(avoid(a)).to.beTrue()
				expect((pcall(NH.Whole, function() error("x") end))).to.beFalse()
				expect(avoid(a)).to.beTrue()

				seen = nil
				stub(NavMeshNG.Detour.Original, "Save", function() seen = avoid(a) end)
				navmesh.Save()
				expect(seen).to.beFalse()
			end
		},
		{
			name = "the zones of the map: a trigger_hurt that hurts players or NPCs, on or off; not one that heals, that only moves things feel, or that a filter keeps for somebody",
			func = function()
				stub(NH.State, "Zones", realZones)
				stub(NH.State, "Triggers", function()
					return {trigger({i = 1}), trigger({i = 2, flags = 2, off = true}), trigger({i = 3, damage = -5}), trigger({i = 4, flags = 8}), trigger({i = 5, filter = "only_him"}), trigger({i = 6, flags = 64, pos = Vector(100, 0, 0)})}
				end)
				local asked = 0
				stub(NH.State, "Brushes", function(models) asked = asked + 1 expect(models[7]).to.beTrue() return {[7] = {{{1, 0, 0, 10}, {-1, 0, 0, 0}, {0, 1, 0, 10}, {0, -1, 0, 0}, {0, 0, 1, 10}, {0, 0, -1, 0}}}} end)
				local list = NH.State.Zones()
				expect(#list).to.equal(3)
				expect(list[1].on).to.beTrue()
				expect(list[2].on).to.beFalse()
				expect(#list[1].solids).to.equal(1)
				expect(list[3].solids[1].x0).to.equal(100)
				NH.State.Zones()
				expect(asked).to.equal(1) -- the map file is read once

				-- a zone that stands still keeps its brushes; a cable is where it hangs now, its former place is forgotten
				local pos, turn = Vector(0, 0, 0), Angle(2, 3, 0)
				local cable = trigger({i = 9})
				cable.GetPos, cable.GetAngles = function() return pos end, function() return turn end
				stub(NH.State, "Triggers", function() return {cable} end)
				local solids = NH.State.Zones()[1].solids
				expect(NH.State.Zones()[1].solids).to.equal(solids)
				pos, turn = Vector(40, 0, 0), Angle(0, 0, 0)
				expect(NH.State.Zones()[1].solids[1].x0).to.equal(40)
				expect(table.Count(NH.S.placed)).to.equal(1)
				stub(NH.State, "Triggers", function() return {trigger({i = 1})} end)

				-- a map file that cannot be read: the box of the trigger
				stub(NH, "S", NH.New())
				stub(NH.State, "Brushes", function() return nil, "no file" end)
				expect(NH.State.Zones()[1].solids[1].x1).to.equal(10)
			end
		},
		{
			name = "the game is listened to only on a map that has a zone, and no timer ever looks; at each mesh that is ready and after a cleanup it starts again; a generation takes the marks off first; 0 = nothing",
			func = function()
				local looks, a, after = {}, area(0, 0, 100, 100), nil
				stub(NavMeshNG.Fault, "SafeTimer", function(id, every, times, fn) looks[#looks + 1], after = id .. " " .. every .. " " .. times, fn end)
				NH.Start()
				expect(#looks).to.equal(0)
				expect(hooked("AcceptInput")).to.beNil()
				expect(hooked("EntityRemoved")).to.beNil()
				zone(-20, -20, 120, 120)
				hook.GetTable().NavMeshNG_MeshReady.navmeshng_navhurt({source = "loaded"})
				expect(#looks).to.equal(0)
				expect(hooked("AcceptInput")).to.exist()
				expect(hooked("EntityRemoved")).to.exist()
				expect(avoid(a)).to.beTrue()
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navhurt()
				expect(avoid(a)).to.beFalse()
				expect(#looks).to.equal(0)
				expect(later).to.beNil() -- nothing waits: the end of the generation announces the mesh
				hook.GetTable().PostCleanupMap.navmeshng_navhurt()
				expect(avoid(a)).to.beFalse()
				expect(looks[1]).to.equal("navmeshng_navhurt_cleanup 0.1 1")
				after()
				expect(avoid(a)).to.beTrue()
				looks = {}

				local c = GetConVar("navmeshng_navhurt")
				expect(c:GetDefault()).to.equal("1")
				stub(NavMeshNG, "Cvar", (function(real) return function(n) if n == "navmeshng_navhurt" then return 0 end return real(n) end end)(NavMeshNG.Cvar))
				NH.Start()
				expect(avoid(a)).to.beFalse()
				expect(#looks).to.equal(0)
				expect(hooked("AcceptInput")).to.beNil()
				expect(NH.Solids()).to.beNil()
			end
		},
		{
			name = "the plan: no point of an area without the mark is in the danger, beside a straight side, a slanted one and in a corridor with a live wall on each side; its safe middle stays one way through",
			func = function()
				local slanted = box(200, 200, -20, 420, 420, 60)
				slanted[#slanted + 1] = {0.6, 0.8, 0, 410}
				-- the live walls leave 72 u for the middle of the body, 36 on each side of 300 (d1_canals_05)
				local worlds = {{slanted}, {box(205, 205, -20, 331, 340, 60)}, {box(-50, -50, -20, 700, 247, 60), box(-50, 353, -20, 700, 700, 60)}}

				for i, solids in ipairs(worlds) do
					for _, cell in ipairs({13, 26}) do
						local plan = NP.PlanMesh(room(624), {spawns = {{100, 300, 0}}, hurt = solids}, NP.PlanOptions({cell = cell}))
						local bad, n = green(plan, solids)
						expect(bad).to.equal(0)
						expect(n).to.beGreaterThan(0)

						if i == 3 and cell == 13 then
							-- from one end to the other without the danger
							local front, seen, x0, x1 = {}, {}, 999, 0

							for r = 1, plan.R.count do
								local a0, b0, a1, b1 = NG.Bounds(plan.G, plan.R, plan.L, r)
								if plan.keep[r] and b0 > 247 and b1 < 353 and (#front == 0 and b0 <= 300 and b1 >= 300) then front[1], seen[r] = r, true end
							end

							while #front > 0 do
								local r = table.remove(front)
								local a0, _, a1 = NG.Bounds(plan.G, plan.R, plan.L, r)
								x0, x1 = math.min(x0, a0), math.max(x1, a1)

								for b in pairs(plan.L.adj[r]) do
									local _, b0, _, b1 = NG.Bounds(plan.G, plan.R, plan.L, b)

									if plan.keep[b] and not seen[b] and b0 >= 264 and b1 <= 336 then
										seen[b] = true
										front[#front + 1] = b
									end
								end
							end

							expect(x1 - x0).to.beGreaterThan(590)
						end
					end
				end
			end
		},
		{
			name = "the plan: on a slope the body stands higher than the ground under its middle, and feels sooner what hangs over it (ep2_outland_06)",
			func = function()
				local W = room(624)
				function W.floor(x, _, z) local f = x / 2 return z >= f - 20 and z <= f + 64 and f or nil end
				function W.below(x, _, z) if z >= x / 2 then return x / 2, true end return nil, "none" end
				local solid = box(0, 0, 240, 624, 624, 500)
				local plan = NP.PlanMesh(W, {spawns = {{100, 100, 50}}, hurt = {solid}}, NP.PlanOptions({cell = 13}))
				local felt, missed, wrong = 0, 0, 0

				for c = 1, plan.G.count do
					local x, y = NG.CellXY(plan.G, c)
					local hurt = plan.G.hurt[c] ~= nil

					if NH.Touches(solid, x, y, plan.G.zv[c] + 8) then
						felt = felt + 1
						if not hurt then missed = missed + 1 end
					elseif hurt and not NH.Touches(solid, x, y, plan.G.zv[c] + 9) then
						wrong = wrong + 1
					end
				end

				expect(felt).to.beGreaterThan(0)
				expect(missed).to.equal(0)
				expect(wrong).to.equal(0)
			end
		},
		{
			name = "the plan: two zones that the map does not turn on and off together do not share an area; two that nothing changes do",
			func = function()
				local function count(a, b)
					local one, two = box(200, 200, -20, 300, 400, 60), box(300, 200, -20, 400, 400, 60)
					one.group, two.group = a, b
					local plan = NP.PlanMesh(room(624), {spawns = {{100, 100, 0}}, hurt = {one, two}}, NP.PlanOptions({cell = 13}))
					local mix, set = 0, {}

					for c = 1, plan.G.count do
						local x, y = NG.CellXY(plan.G, c)
						local r, k = plan.R.id[c], tostring(NH.Touches(one, x, y, 0, 6.5)) .. tostring(NH.Touches(two, x, y, 0, 6.5))
						if set[r] ~= nil and set[r] ~= k then mix = mix + 1 end
						set[r] = k
					end

					return mix
				end

				expect(count("steam", "acid")).to.equal(0)
				expect(count("", "")).to.beGreaterThan(0)
			end
		},
		{
			name = "the marks: an area over two zones is marked by both together; one is off: by the other alone",
			func = function()
				local a = area(0, 0, 100, 100)
				zone(-20, -20, 20, 120, "left")
				local z = zone(80, -20, 120, 120, "right")
				NH.Pass()
				expect(avoid(a)).to.beTrue()
				z.on = false
				NH.Pass()
				expect(avoid(a)).to.beFalse()
			end
		},
		{
			name = "the marks: an area at the edge of the danger, one cell wide, is marked although the middle of it does not hurt; the next one is not",
			func = function()
				local edge, beside = area(0, 0, 13, 100), area(13, 0, 100, 100)
				zone(-100, -20, -14, 120) -- the body feels it up to x = 3
				NH.Pass()
				expect(avoid(edge)).to.beTrue()
				expect(avoid(beside)).to.beFalse()
			end
		},
		{
			name = "the marks: an area is flat and the ground under it is not: in doubt the ground is asked (d1_canals_05: a layer of 1 u that follows a slope)",
			func = function()
				local a, b = area(0, 0, 100, 100), area(200, 0, 100, 100)
				local z = zone(-20, -20, 320, 120)
				z.solids[1] = box(z.solids[1].x0, z.solids[1].y0, 9490, z.solids[1].x1, z.solids[1].y1, 9497) -- 3 u under the areas
				local bx, asked = b:GetCorner(0).x, 0
				stub(NH.State, "Floor", function(p) asked = asked + 1 return p.x < bx and p.z - 4 or p.z end)
				NH.Pass()
				expect(avoid(a)).to.beTrue()
				expect(avoid(b)).to.beFalse()
				expect(asked).to.beGreaterThan(0)

				-- one that hangs: where the body stands on a slope counts, not only the ground under its middle
				zones = {}
				zone(-20, -20, 320, 120, "hangs").solids[1].z0 = 9576
				zones[1].solids[1][6][4], zones[1].solids[1].z1, zones[1].solids[1][5][4] = -9576, 9600, 9600
				stub(NH.State, "Floor", function(p) return p.z end)
				stub(NH.State, "Body", function(p, low) return p.x < bx and low + 7 or low end)
				NH.Pass()
				expect(avoid(a)).to.beTrue()
				expect(avoid(b)).to.beFalse()

				-- no doubt, no question
				stub(NH.State, "Floor", function(p) asked = asked + 1 return p.z end)
				asked, zones = 0, {}
				zone(-20, -20, 320, 120, "deep")
				NH.Pass()
				expect(asked).to.equal(0)
				expect(avoid(b)).to.beTrue()
			end
		},
		{
			name = "a zone that kills: no way in while it is on, the ways out stay; off: every link is back; one that only hurts cuts nothing",
			func = function()
				local list = row()
				local before = links(list)
				local z = zone(110, -20, 290, 120)
				NH.Pass()
				expect(links(list)).to.equal(before)
				expect(avoid(list[2])).to.beTrue()

				z.deadly = true
				NH.Watch()
				expect(links(list)).to.equal("21 34")
				expect(avoid(list[2])).to.beTrue()
				expect(avoid(list[1])).to.beFalse()

				z.on = false
				NH.Watch()
				run(2)
				expect(links(list)).to.equal(before)
				for _, a in ipairs(list) do expect(a:GetAttributes()).to.equal(0) end

				z.on = true
				NH.Watch()
				expect(links(list)).to.equal("21 34")
				zones = {} -- killed by the map
				NH.Watch()
				expect(links(list)).to.equal(before)
			end
		},
		{
			name = "a zone that kills: a small one in a large area closes nothing; over one that hurts, only its own areas are closed",
			func = function()
				local list = row()
				local before = links(list)
				zone(140, 40, 150, 50, "small").deadly = true
				NH.Pass()
				expect(links(list)).to.equal(before)
				zones = {}
				zone(-20, -20, 420, 120, "slime")
				zone(230, -20, 270, 120, "press").deadly = true
				NH.Pass()
				expect(links(list)).to.equal("12 21 32 34")
				for _, a in ipairs(list) do expect(avoid(a)).to.beTrue() end
			end
		},
		{
			name = "a zone that kills: nothing of it in a save, the cuts are back after; none left when a generation starts; the moving water and it do not undo each other",
			func = function()
				local NW = NavMeshNG.NavWater
				local list = row()
				local before = links(list)
				local z = zone(110, -20, 190, 120)
				z.deadly = true
				NH.Watch()
				expect(links(list)).to.equal("21 23 34 43")

				local during, attr
				stub(NavMeshNG.Detour.Original, "Save", function() during, attr = links(list), list[2]:GetAttributes() end)
				navmesh.Save()
				expect(during).to.equal(before)
				expect(attr).to.equal(0)
				expect(links(list)).to.equal("21 23 34 43")
				expect(avoid(list[2])).to.beTrue()

				-- the water comes over the next area, the zone goes off, the water goes
				local wet = true
				stub(NW.State, "Areas", function() return list end)
				stub(NW.State, "Waters", function() return {{x0 = -20000, y0 = -20000, x1 = 20000, y1 = 20000, key = "w" .. tostring(wet)}} end)
				stub(NW.State, "Deep", function(a) return wet and a == list[3] end)
				stub(NW.State, "Busy", function() return false end)
				NW.Watch()
				expect(list[1]:IsConnected(list[2]) or list[4]:IsConnected(list[3])).to.beFalse()
				z.on = false
				NH.Watch()
				run(2)
				expect(links(list)).to.equal("12 21 32 34")
				expect(avoid(list[2])).to.beFalse()
				expect(avoid(list[3])).to.beTrue()
				z.on = true
				NH.Watch()
				wet = false
				NW.Watch()
				expect(links(list)).to.equal("21 23 34 43")
				expect(avoid(list[2])).to.beTrue()

				-- each starts again without the other
				NW.Start()
				expect(links(list)).to.equal("21 23 34 43")
				wet = true
				NW.Watch()
				expect(links(list)).to.equal("21 34")
				zones = {}
				local after
				stub(NavMeshNG.Fault, "SafeTimer", function(_, _, _, fn) after = fn end)
				hook.GetTable().PostCleanupMap.navmeshng_navhurt()
				after()
				expect(links(list)).to.equal("12 21 32 34") -- the water is still there
				zones = {z}
				NH.Start()
				expect(links(list)).to.equal("21 34")
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navhurt()
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navwater()
				expect(links(list)).to.equal(before)
				for _, a in ipairs(list) do expect(a:GetAttributes()).to.equal(0) end
			end
		},
		{
			name = "BUG: a zone that hurts and the moving water over one area: 'avoid' is there until both are gone, whichever came first and whichever goes first; that of the mapper always",
			func = function()
				local NW = NavMeshNG.NavWater
				local list, wet = row(), false
				stub(NW.State, "Areas", function() return list end)
				stub(NW.State, "Waters", function() return {{x0 = -20000, y0 = -20000, x1 = 20000, y1 = 20000, key = "w" .. tostring(wet)}} end)
				stub(NW.State, "Deep", function(a) return wet and a == list[2] end)
				stub(NW.State, "Busy", function() return false end)
				local z = zone(110, -20, 190, 120)

				local function put(what, on)
					if what == "water" then wet = on NW.Watch() else z.on = on NH.Pass() end
				end

				for _, own in ipairs({0, NAV_MESH_AVOID}) do
					put("water", false)
					put("zone", false)
					list[2]:SetAttributes(own)

					for _, o in ipairs({{"water", "zone"}, {"zone", "water"}}) do
						for _, first in ipairs({1, 2}) do
							local case = o[1] .. ", then " .. o[2] .. "; off first: " .. o[first] .. " "
							put(o[1], true)
							put(o[2], true)
							expect(case .. tostring(avoid(list[2]))).to.equal(case .. "true")
							put(o[first], false)
							expect(case .. tostring(avoid(list[2]))).to.equal(case .. "true")
							put(o[3 - first], false)
							expect(case .. list[2]:GetAttributes()).to.equal(case .. own)
						end
					end
				end
			end
		},
		{
			name = "which zone kills: 200 a second, the first touch takes half of it and a player has 100; of one that grows, the damage it starts with",
			func = function()
				triggers({trigger({i = 1, damage = 35}), trigger({i = 2, damage = 199}), trigger({i = 3, damage = 200}), trigger({i = 4, damage = 1000, off = true}), trigger({i = 5, damage = 320, first = 10, model1 = true})})
				local list = NH.State.Zones()
				expect(list[1].deadly).to.beFalse()
				expect(list[2].deadly).to.beFalse()
				expect(list[3].deadly).to.beTrue()
				expect(list[4].deadly).to.beTrue()
				expect(list[5].deadly).to.beFalse()
			end
		},
		{
			name = "the groups of the zones: those nothing changes are one; by name; one that kills is never with one that hurts; a carried one alone",
			func = function()
				triggers({trigger({i = 1}), trigger({i = 2}), trigger({i = 3, name = "steam"}), trigger({i = 4, name = "steam"}), trigger({i = 5, damage = 1000}), trigger({i = 6, parent = carrier("func_physbox")})})
				local g = {}
				for i, z in ipairs(NH.State.Zones()) do g[i] = z.solids[1].group end
				expect(g[1]).to.equal(g[2])
				expect(g[3]).to.equal(g[4])

				for _, p in ipairs({{1, 3}, {1, 5}, {1, 6}, {3, 5}, {3, 6}, {5, 6}}) do expect(g[p[1]] == g[p[2]]).to.beFalse() end
			end
		},
		{
			name = "a zone that a train, a door or a lift carries, itself or by what it holds, cuts and marks nothing; one on a physics object (a cable) does",
			func = function()
				local train = carrier("func_tracktrain")
				triggers({trigger({i = 1, parent = train}), trigger({i = 2, parent = carrier("func_door_rotating")}), trigger({i = 3, parent = carrier("func_movelinear")}), trigger({i = 4, parent = carrier("func_rot_button", train)}),
					trigger({i = 5, parent = carrier("env_spark", carrier("func_physbox"))}), trigger({i = 6, parent = carrier("func_brush")})})
				local list = NH.State.Zones()
				expect(#list).to.equal(2)
				expect(list[1].ent:EntIndex()).to.equal(5)
				expect(list[2].ent:EntIndex()).to.equal(6)
				expect(#NH.Solids()).to.equal(2)
			end
		},
		{
			name = "a zone made later, also on a map that had none, is seen at the next tick, when it stands in its place; not before a mesh is ready",
			func = function()
				local ready
				local new = {GetClass = function() return "trigger_hurt" end}
				local born = hooked("OnEntityCreated")
				stub(NavMeshNG, "ReadyInfo", function() return ready end)
				born(new)
				expect(later).to.beNil()
				ready = {source = "loaded"}
				born({GetClass = function() return "prop_physics" end})
				expect(later).to.beNil()
				born(new)
				expect(later.delay).to.equal(0)
				local a, b = area(0, 0, 100, 100), area(200, 0, 100, 100)
				zone(-20, -20, 120, 120)
				run()
				expect(avoid(a)).to.beTrue()
				expect(hooked("AcceptInput")).to.exist()

				-- one more, while the game is listened to
				born(new)
				zone(180, -20, 320, 120, "more")
				run()
				expect(avoid(b)).to.beTrue()
			end
		},
		{
			name = "an input that a zone gets, and its end, lead to one look at the next tick (the input has not been obeyed yet); those of another entity to nothing",
			func = function()
				local a = area(0, 0, 100, 100)
				local z = zone(-20, -20, 120, 120)
				z.on = false
				NH.Start()
				expect(avoid(a)).to.beFalse()
				local hurt, door = {GetClass = function() return "trigger_hurt" end}, {GetClass = function() return "func_door" end}
				expect(hooked("AcceptInput")(door, "Open")).to.beNil()
				hooked("EntityRemoved")(door)
				expect(later).to.beNil()

				local passes, real = 0, NH.Pass
				stub(NH, "Pass", function(...) passes = passes + 1 return real(...) end)
				expect(hooked("AcceptInput")(hurt, "Enable")).to.beNil()
				hooked("AcceptInput")(hurt, "Toggle")
				expect(later.delay).to.equal(0)
				expect(passes).to.equal(0)
				z.on = true
				run()
				expect(passes).to.equal(1)
				expect(avoid(a)).to.beTrue()
				expect(later).to.beNil()

				hooked("EntityRemoved")(hurt)
				zones = {}
				run()
				expect(avoid(a)).to.beFalse()
			end
		},
		{
			name = "a danger that is off again after a map cleanup is told; so is one that goes on or off on a floor that has the 'avoid' of a mapper: IsDamaging() changes there, and nothing else",
			func = function()
				local a, b = area(0, 0, 100, 100), area(200, 0, 100, 100, NAV_MESH_AVOID)
				local z, other = zone(-20, -20, 120, 120), zone(180, -20, 320, 120, "other")
				NH.Start()
				expect(table.HasValue(told, a)).to.beTrue()
				expect(b:IsDamaging()).to.beTrue()
				expect(table.HasValue(told, b)).to.beTrue()
				told, other.on = {}, false
				NH.Pass()
				expect(b:IsDamaging()).to.beFalse()
				expect(avoid(b)).to.beTrue()
				expect(table.concat({#told, tostring(told[1] == b)}, " ")).to.equal("1 true")

				local look
				stub(NavMeshNG, "ReadyInfo", function() return {} end)
				stub(NavMeshNG.Fault, "SafeTimer", function(_, _, _, fn) look = fn end)
				hook.GetTable().PostCleanupMap.navmeshng_navhurt()
				told, z.on = {}, false
				look()
				expect(avoid(a)).to.beFalse()
				expect(table.HasValue(told, a)).to.beTrue()
			end
		},
		{
			name = "a fence that goes off when it hurts and on again a second later (d1_town_01) does not blink: the mark stays 2 s after an off; then it goes",
			func = function()
				local a, b = area(0, 0, 100, 100), area(200, 0, 100, 100)
				local z = zone(-20, -20, 120, 120)
				NH.Start()
				told = {}

				for _ = 1, 3 do
					z.on = false
					NH.Watch()
					expect(avoid(a)).to.beTrue()
					expect(later.delay).to.beLessThan(2.01)
					now = now + 1.3
					z.on = true
					NH.Watch()
					now = now + 0.5
				end

				expect(#told).to.equal(0)
				z.on = false
				NH.Watch()
				-- another zone goes on meanwhile: at once
				now = now + 0.5
				zone(180, -20, 320, 120, "other")
				NH.Watch()
				expect(avoid(b)).to.beTrue()
				expect(avoid(a)).to.beTrue()
				run(1.5)
				expect(avoid(a)).to.beFalse()
				expect(avoid(b)).to.beTrue()
				expect(later).to.beNil()
			end
		},
		{
			name = "a look while a generation works (an input to a zone) waits a second and comes back; the marks return when its end announces the mesh",
			func = function()
				local a, busy = area(0, 0, 100, 100), false
				stub(NH.State, "Busy", function() return busy end)
				zone(-20, -20, 120, 120)
				NH.Start()
				busy = true
				hooked("NavMeshNG_GenerationStarted")()
				expect(avoid(a)).to.beFalse()
				expect(later).to.beNil()
				NH.Watch()
				expect(avoid(a)).to.beFalse()
				expect(later.delay).to.equal(1)
				run()
				expect(avoid(a)).to.beFalse()
				expect(later.delay).to.equal(1)
				busy = false
				run()
				expect(avoid(a)).to.beTrue()
				expect(later).to.beNil()

				hooked("NavMeshNG_GenerationStarted")()
				expect(avoid(a)).to.beFalse()
				hooked("NavMeshNG_MeshReady")({source = "loaded"})
				expect(avoid(a)).to.beTrue()
			end
		},
		{
			name = "the cache made with the cut is not the one made without it",
			func = function()
				local with = NP.CacheSig({map = "gm_x", bsp = 1, cell = 13}).opts
				stub(NavMeshNG, "Cvar", (function(real) return function(n) if n == "navmeshng_navhurt" then return 0 end return real(n) end end)(NavMeshNG.Cvar))
				expect(NP.CacheSig({map = "gm_x", bsp = 1, cell = 13}).opts ~= with).to.beTrue()
			end
		}
	}
})
