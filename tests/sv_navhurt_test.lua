-- THE DAMAGE ZONES (lua/navmeshng/sv_navhurt.lua; owner, 2026-12-29, d1_canals_05: a toxic pool, an electric cable): the mesh is cut along the edge of every trigger_hurt, and the areas inside one that is on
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
		local hurt = NH.Touches(solid, x, y, plan.G.zv[c])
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

-- a zone over the areas of this case: a box of the column, on or off
local zones, told

local function zone(x0, y0, x1, y1, key)
	local ox, oy = -9000 + column * 900, 14000
	local z = {key = key or "z", on = true, solids = {box(ox + x0, oy + y0, 9490, ox + x1, oy + y1, 9560)}}
	zones[#zones + 1] = z

	return z
end

return ({
	groupName = "NavMeshNG damage zones: cut out of the mesh, AVOID while they are on (server)",
	beforeEach = function()
		NH, NG, NP = NavMeshNG.NavHurt, NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
		made, zones, told, column = {}, {}, {}, column + 1
		if not NH then return end

		stub(NH, "S", NH.New())
		stub(NH.State, "Zones", function() return zones end)
		stub(NH.State, "Busy", function() return false end)
		stub(NH.State, "Changed", function(areas) table.Add(told, areas) end)
	end,
	afterEach = function()
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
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
				local function trigger(o)
					return {IsValid = function() return true end, EntIndex = function() return o.i end, GetModel = function() return o.model or "*7" end, GetPos = function() return o.pos or Vector(0, 0, 0) end,
						GetAngles = function() return Angle(0, 0, 0) end, HasSpawnFlags = function(_, f) return bit.band(o.flags or 1, f) == f end, GetParent = function() return NULL end,
						WorldSpaceAABB = function() return Vector(0, 0, 0), Vector(10, 10, 10) end,
						GetInternalVariable = function(_, k) return ({m_flDamage = o.damage or 10, m_bDisabled = o.off == true, m_iFilterName = o.filter or ""})[k] end}
				end

				undo[#undo]() undo[#undo] = nil undo[#undo]() undo[#undo] = nil undo[#undo]() undo[#undo] = nil -- the real NH.State.Zones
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

				-- a cable that swings a little is the same zone; one that has moved is another
				local pos, turn = Vector(0, 0, 0), Angle(2, 3, 0)
				local cable = trigger({i = 9})
				cable.GetPos, cable.GetAngles = function() return pos end, function() return turn end
				stub(NH.State, "Triggers", function() return {cable} end)
				local key = NH.State.Zones()[1].key
				pos, turn = Vector(1, 2, 0), Angle(5.5, -4, 1)
				expect(NH.State.Zones()[1].key).to.equal(key)
				pos = Vector(40, 0, 0)
				expect(NH.State.Zones()[1].key == key).to.beFalse()
				expect(table.Count(NH.S.placed)).to.equal(1) -- the places it has left are forgotten
				stub(NH.State, "Triggers", function() return {trigger({i = 1})} end)

				-- a map file that cannot be read: the box of the trigger
				stub(NH, "S", NH.New())
				stub(NH.State, "Brushes", function() return nil, "no file" end)
				expect(NH.State.Zones()[1].solids[1].x1).to.equal(10)
			end
		},
		{
			name = "the look of every second runs only on a map that has a zone; at each mesh that is ready and after a cleanup it starts again; a generation takes the marks off first; 0 = nothing",
			func = function()
				local looks, a = {}, area(0, 0, 100, 100)
				stub(NavMeshNG.Fault, "SafeTimer", function(id, every) looks[#looks + 1] = id .. " " .. every end)
				NH.Start()
				expect(#looks).to.equal(0)
				zone(-20, -20, 120, 120)
				hook.GetTable().NavMeshNG_MeshReady.navmeshng_navhurt({source = "loaded"})
				expect(looks[1]).to.equal("navmeshng_navhurt 1")
				expect(avoid(a)).to.beTrue()
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navhurt()
				expect(avoid(a)).to.beFalse()
				hook.GetTable().PostCleanupMap.navmeshng_navhurt()
				expect(avoid(a)).to.beTrue()

				local c = GetConVar("navmeshng_navhurt")
				expect(c:GetDefault()).to.equal("1")
				stub(NavMeshNG, "Cvar", (function(real) return function(n) if n == "navmeshng_navhurt" then return 0 end return real(n) end end)(NavMeshNG.Cvar))
				NH.Start()
				expect(avoid(a)).to.beFalse()
				expect(#looks).to.equal(2)
				expect(NH.Solids()).to.beNil()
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
