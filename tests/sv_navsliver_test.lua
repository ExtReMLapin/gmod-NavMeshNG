-- NM-19 (agent fmeshfix2, 2026-11-28): SLIVERS, PERCHES AND STEEP SLOPES of a loaded mesh (lua/navmeshng/sv_navsliver.lua, NavMeshNG.NavSliver). The owner's gm_lakeview black boxes of the night:
-- soldiers "blocked in a doorway entrance" on narrow areas (1), a soldier that jumps up onto a metal railing, zone 8547, 13 u wide, linked up from the floor 32 u lower (2), a soldier
-- stuck in a displacement slope at (-870 -575 -30) (3). GLuaTest format, server realm, one frame. Pure: made-up areas (the lint's shape), a made-up world (fits / sweep / stand / floorZ,
-- every argument checked) and fake CNavAreas. The real mesh is in tests/jobs/mesh_slivers_job.lua.

local NSL, NR
local saved = {}

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[#saved + 1] = {c, c:GetString()}
	c:SetString(tostring(value))
end

-- a lint area; to = {[index] = true}
local function A(id, x0, y0, x1, y1, z, to)
	return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = z, zNE = z, zSE = z, zSW = z, to = to or {}, attr = 0}
end

-- a made-up world: every question checks its arguments
local function world(o)
	o = o or {}
	local W = {hole = o.hole}

	function W.fits(x, y, z, half)
		assert(isnumber(x) and isnumber(y) and isnumber(z) and isnumber(half), "fits wants four numbers")

		return o.fits == nil and true or o.fits(x, y, z, half)
	end

	function W.sweep(ax, ay, az, bx, by, bz, half)
		assert(isnumber(ax) and isnumber(ay) and isnumber(az) and isnumber(bx) and isnumber(by) and isnumber(bz) and isnumber(half), "sweep wants seven numbers")

		return o.sweep == nil and true or o.sweep(ax, ay, az, bx, by, bz, half)
	end

	function W.stand(x, y, z)
		assert(isnumber(x) and isnumber(y) and isnumber(z), "stand wants three numbers")

		return o.stand ~= nil and o.stand(x, y, z) or false
	end

	function W.floorZ(x, y, z)
		assert(isnumber(x) and isnumber(y) and isnumber(z), "floorZ wants three numbers")

		if o.floorZ ~= nil then return o.floorZ(x, y, z) end

		return z
	end

	return W
end

-- the engine's CNavArea as a table (every getter the pass reads, the calls it makes checked)
local function fakeArea(id, x0, y0, x1, y1, z)
	local a = {id = id, to = {}, connects = {}, disconnects = {}}

	function a.IsValid() return true end
	function a.GetID(self) assert(self == a, "GetID is a method call") return id end
	function a.GetCorner(self, i)
		assert(i >= 0 and i <= 3, "corner 0..3")

		if i == 0 then return Vector(x0, y0, z) end
		if i == 1 then return Vector(x1, y0, z) end
		if i == 2 then return Vector(x1, y1, z) end

		return Vector(x0, y1, z)
	end
	function a.GetCenter() return Vector((x0 + x1) / 2, (y0 + y1) / 2, z) end
	function a.GetZ() return z end
	function a.GetAttributes() return 0 end
	function a.IsBlocked() return false end
	function a.IsUnderwater() return false end
	function a.GetAdjacentAreas(self)
		local list = {}

		for _, b in ipairs(self.mesh) do
			if self.to[b:GetID()] then list[#list + 1] = b end
		end

		return list
	end
	function a.GetAdjacentAreasAtSide() return {} end -- these areas do not know the sides of their links
	function a.ConnectTo(self, other)
		assert(self == a and type(other) == "table" and other.GetID, "ConnectTo wants an area")
		self.to[other:GetID()] = true
		self.connects[#self.connects + 1] = other:GetID()
	end
	function a.Disconnect(self, other)
		assert(self == a and type(other) == "table" and other.GetID, "Disconnect wants an area")
		self.to[other:GetID()] = nil
		self.disconnects[#self.disconnects + 1] = other:GetID()
	end

	return a
end

local function mesh(specs)
	local list, byId = {}, {}

	for i, s in ipairs(specs) do
		list[i] = fakeArea(s[1], s[2], s[3], s[4], s[5], s[6] or 0)
		byId[s[1]] = list[i]
	end

	for i, s in ipairs(specs) do
		list[i].mesh = list

		for _, id in ipairs(s.links or {}) do list[i].to[id] = true end
	end

	return list, byId
end

-- the owner's railing: a floor 100 x 100 at z 192, a rail strip 13 wide on the top of a rail at z 224 (void both sides), linked up from the floor and back down
local function railAreas()
	return {A(1, 0, 0, 100, 100, 192, {[2] = true}), A(2, 110, 0, 123, 180, 224, {[1] = true})}
end

local real = {}

return ({
	groupName = "NavMeshNG navmesh slivers NM-19 (server, pure)",
	beforeAll = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")
		NSL = NavMeshNG.NavSliver
		NR = NavMeshNG.NavRepair
		real.Mark, real.Unmark = NavMeshNG.Bridge.MarkBad, NavMeshNG.Bridge.UnmarkBad

		if NSL then
			real.Areas, real.Busy, real.Budget, real.World, real.Repairing = NSL.State.Areas, NSL.State.Busy, NSL.State.Budget, NSL.State.World, NSL.State.Repairing
		end
	end,
	beforeEach = function()
		NSL.Reset()
		NSL.State.Busy = function() return false end
		NSL.State.Repairing = function() return false end
	end,
	afterEach = function()
		NSL.Reset()
		NSL.State.Areas, NSL.State.Busy, NSL.State.Budget, NSL.State.World, NSL.State.Repairing = real.Areas, real.Busy, real.Budget, real.World, real.Repairing

		for i = #saved, 1, -1 do saved[i][1]:SetString(saved[i][2]) end

		saved = {}
		NavMeshNG.Bridge.MarkBad, NavMeshNG.Bridge.UnmarkBad = real.Mark, real.Unmark
	end,
	cases = {
		{
			name = "the module and its two convars exist, both on by default (a bug fix), and the pure judges are public",
			func = function()
				expect(NSL).toNot.beNil()
				expect(NavMeshNG.Cvar("navmeshng_navsliver")).to.equal(1)
				expect(NavMeshNG.Cvar("navmeshng_navsteep")).to.equal(1)

				for _, fn in ipairs({"Narrow", "JudgeArea", "JudgePerch", "JudgeSteep", "Points", "WayRound", "Plan", "Run", "Start", "Undo", "Marked", "Links", "Line", "Summary"}) do
					expect(isfunction(NSL[fn])).to.beTrue()
				end
			end
		},
		{
			name = "JudgeArea: a wide area, an open strip (the body fits at 3 places or more) and an unmeasured one are left alone",
			func = function()
				expect(NSL.JudgeArea({w = 100, l = 100, fit = 0, along = false})).to.beNil()
				expect(NSL.JudgeArea({w = 13, l = 969, fit = 9, along = true})).to.beNil()
				expect(NSL.JudgeArea({w = 13, l = 969, fit = 3, along = false})).to.beNil()
				expect(NSL.JudgeArea({w = 13, l = 969})).to.beNil()
			end
		},
		{
			name = "JudgeArea: narrow, the body fits nowhere and no sweep passes = isolate; fits nowhere but a sweep passes, or fits at 1 or 2 places = precise (dearer, never cut)",
			func = function()
				expect(NSL.JudgeArea({w = 13, l = 180, fit = 0, along = false})).to.equal("isolate")
				expect(NSL.JudgeArea({w = 13, l = 180, fit = 0, along = true})).to.equal("precise")
				expect(NSL.JudgeArea({w = 13, l = 180, fit = 1, along = false})).to.equal("precise")
				expect(NSL.JudgeArea({w = 31, l = 180, fit = 2, along = true})).to.equal("precise")
				expect(NSL.JudgeArea({w = 32, l = 180, fit = 0, along = false})).to.beNil() -- 32 is not under the hull of the brief
			end
		},
		{
			name = "JudgePerch: a climb over a step onto an area narrower than the body, with void on both long sides, is a perch; each condition alone is not",
			func = function()
				expect(NSL.JudgePerch({rise = 32, w = 13, l = 180, ridge = 3})).to.equal("perch")
				expect(NSL.JudgePerch({rise = 32, w = 13, l = 180, ridge = 2})).to.equal("perch")
				expect(NSL.JudgePerch({rise = 18, w = 13, l = 180, ridge = 3})).to.beNil() -- a step is walked
				expect(NSL.JudgePerch({rise = 32, w = 26, l = 180, ridge = 3})).to.beNil() -- as wide as the body
				expect(NSL.JudgePerch({rise = 32, w = 13, l = 180, ridge = 1})).to.beNil() -- floor beside it: a ledge against a wall, a platform edge
				expect(NSL.JudgePerch({rise = 32, w = 13, l = 180})).to.beNil()
				expect(NSL.JudgePerch({rise = 32, w = 13, l = 180, ridge = 3, stair = true})).to.beNil() -- a flight's own riser
			end
		},
		{
			name = "JudgeSteep: over 45 degrees, more than a step, and the body starts in the world at both ends = steep; a gentle slope, a step, one end only are not",
			func = function()
				expect(NSL.JudgeSteep({dz = -110, gap = 17, solid = true})).to.equal("steep")
				expect(NSL.JudgeSteep({dz = 41, gap = 13, solid = true})).to.equal("steep")
				expect(NSL.JudgeSteep({dz = -110, gap = 17, solid = false})).to.beNil()
				expect(NSL.JudgeSteep({dz = -17, gap = 4, solid = true})).to.beNil()
				expect(NSL.JudgeSteep({dz = -40, gap = 60, solid = true})).to.beNil() -- 34 degrees
				expect(NSL.JudgeSteep({dz = -40, gap = 40, solid = true})).to.beNil() -- exactly 45: not steeper
			end
		},
		{
			name = "Points: nine places, the centre first, each pulled in by half the body; an area narrower than the body has them all on its middle line",
			func = function()
				local pts = NSL.Points({x0 = 0, y0 = 0, x1 = 100, y1 = 100}, 12)

				expect(#pts).to.equal(9)
				expect(pts[1][1]).to.equal(50)
				expect(pts[1][2]).to.equal(50)

				local thin = NSL.Points({x0 = 0, y0 = 0, x1 = 13, y1 = 180}, 12)

				for _, p in ipairs(thin) do
					expect(p[1]).to.equal(6.5)
					expect(p[2] >= 12 and p[2] <= 168).to.beTrue()
				end
			end
		},
		{
			name = "WayRound: the neighbours of an area still join each other without it (within the hops), or they do not",
			func = function()
				-- 1 is the hub of 2 and 3; 2 - 3 are linked
				local ring = {{2, 3}, {1, 3}, {1, 2}}

				expect(NSL.WayRound(ring, 1, 6)).to.beTrue()

				-- 1 is the only bridge between 2 and 3
				local bridge = {{2, 3}, {1}, {1}}

				expect(NSL.WayRound(bridge, 1, 6)).to.beFalse()

				-- 2 - 4 - 5 - 3 is a way round of 3 links: within 3 hops, not within 2
				local long = {{2, 3}, {1, 4}, {1, 5}, {2, 5}, {4, 3}}

				expect(NSL.WayRound(long, 1, 3)).to.beTrue()
				expect(NSL.WayRound(long, 1, 2)).to.beFalse()

				-- an area with one neighbour cuts nothing
				expect(NSL.WayRound({{2}, {1}}, 1, 6)).to.beTrue()
			end
		},
		{
			name = "Plan (2): the owner's railing. The climb from the floor onto the 13 u strip is a perch, the way back down is not; the same strip with a floor beside it is not a perch",
			func = function()
				local floorBeside = false
				local W = world({floorZ = function(x, y, z) return floorBeside and z or 192 end}) -- 192 = 32 u under the strip: void for the body
				local plan = NSL.Plan(railAreas(), {world = W})

				expect(#plan.perch).to.equal(1)
				expect(plan.perch[1][1]).to.equal(1)
				expect(plan.perch[1][2]).to.equal(2)
				expect(plan.stats.perch).to.equal(1)

				floorBeside = true
				plan = NSL.Plan(railAreas(), {world = W})
				expect(#plan.perch).to.equal(0)
			end
		},
		{
			name = "Plan: a sill is no railing (gm_blighthouse_pr, a broken pane). The climb onto it stays, from both sides, and so does the strip under it, where the body stands at the very edge, whatever the way round",
			func = function()
				-- a corridor, the strip under the window, the sill, the ground outside; the corridor and the ground also meet by a door
				local wall = {A(1, 0, 0, 100, 100, 0, {[2] = true, [4] = true}), A(2, 20, 100, 80, 107, 0, {[1] = true, [3] = true}), A(3, 40, 112, 53, 125, 29, {[2] = true, [4] = true}), A(4, 0, 130, 100, 230, 0, {[3] = true, [1] = true})}
				local hole = true
				local W = world({
					floorZ = function() return 0 end,
					fits = function(_, y) return y < 101 or y > 111 end,
					sweep = function() return false end,
					hole = function(a) return hole and a.x0 == 40 end
				})
				local plan = NSL.Plan(wall, {world = W})
				expect(#plan.perch).to.equal(0)
				expect(#plan.isolate).to.equal(0)
				expect(plan.precise[1]).to.equal(2)

				hole = false -- the same as a railing between the two floors
				plan = NSL.Plan(wall, {world = W})
				expect(plan.isolate[1]).to.equal(2)
				expect(#plan.perch).to.equal(1)
			end
		},
		{
			name = "Plan (2): a staircase's own riser (stairEdge) and a rise of one step are never a perch, whatever the width",
			func = function()
				local W = world({floorZ = function() return 0 end})
				local plan = NSL.Plan(railAreas(), {world = W, stairEdge = function(a, b) return true end})

				expect(#plan.perch).to.equal(0)

				local low = {A(1, 0, 0, 100, 100, 206, {[2] = true}), A(2, 110, 0, 123, 180, 224, {[1] = true})}

				expect(#NSL.Plan(low, {world = W}).perch).to.equal(0) -- a rise of 18
			end
		},
		{
			name = "Plan (1): a 13 u strip whose floor is open (the body fits) is not touched; a pocket the body fits nowhere in, with another way round, is isolated; the only bridge is made dearer, never cut",
			func = function()
				-- areas 1, 2, 3 side by side, linked in a row both ways, and 1 - 3 linked: the middle one (2) is a 13 u strip
				local rows = {A(1, 0, 0, 100, 100, 0, {[2] = true, [3] = true}), A(2, 100, 0, 113, 100, 0, {[1] = true, [3] = true}), A(3, 113, 0, 213, 100, 0, {[2] = true, [1] = true})}
				local plan = NSL.Plan(rows, {world = world()})

				expect(#plan.isolate).to.equal(0)
				expect(#plan.precise).to.equal(0)
				expect(plan.stats.openStrips).to.equal(1)

				local tight = world({fits = function() return false end, sweep = function() return false end})

				plan = NSL.Plan(rows, {world = tight})
				expect(#plan.isolate).to.equal(1)
				expect(plan.isolate[1]).to.equal(2)
				expect(plan.stats.under26).to.equal(1)

				-- the same strip as the only bridge between 1 and 3
				local bridge = {A(1, 0, 0, 100, 100, 0, {[2] = true}), A(2, 100, 0, 113, 100, 0, {[1] = true, [3] = true}), A(3, 113, 0, 213, 100, 0, {[2] = true})}

				plan = NSL.Plan(bridge, {world = tight})
				expect(#plan.isolate).to.equal(0)
				expect(#plan.precise).to.equal(1)
				expect(plan.stats.bridge).to.equal(1)
			end
		},
		{
			name = "Plan (3): the owner's shore. A 110 u drop over 17 u where the body starts in the world at both ends is steep, once for the pair; a body that stands fine is left alone",
			func = function()
				local shore = {A(1, 0, 0, 40, 40, 0, {[2] = true}), A(2, 57, 0, 97, 40, -110, {[1] = true})}
				local inSolid = world({stand = function() return true end})
				local plan = NSL.Plan(shore, {world = inSolid})

				expect(#plan.steep).to.equal(1)

				local ok = world({stand = function() return false end})

				expect(#NSL.Plan(shore, {world = ok}).steep).to.equal(0)

				-- a gentle drop (110 u over 200 u) is not steep even where the body starts in the world
				local gentle = {A(1, 0, 0, 40, 40, 0, {[2] = true}), A(2, 240, 0, 280, 40, -110, {[1] = true})}

				expect(#NSL.Plan(gentle, {world = inSolid}).steep).to.equal(0)
			end
		},
		{
			name = "Plan (1) and (3): an area for a crouched body (NAV_MESH_CROUCH) is asked with the crouched body, as high as the generator's; the others with the standing one",
			func = function()
				local asked = {}
				local W = {
					fits = function(x, _, _, _, low) asked["fits " .. (x < 113 and 1 or 2) .. tostring(low)] = true return false end,
					sweep = function(ax, _, _, _, _, _, _, low) asked["sweep " .. (ax < 113 and 1 or 2) .. tostring(low)] = true return true end,
					stand = function(_, _, _, low) return not low end, -- no room to stand: a low ceiling over both
					floorZ = function(_, _, z) return z end
				}
				local list = {A(1, 100, 0, 113, 100, 0, {[2] = true}), A(2, 113, 0, 126, 100, 24, {[1] = true})}
				list[1].attr, list[2].attr = NAV_MESH_CROUCH, NAV_MESH_CROUCH
				expect(#NSL.Plan(list, {world = W}).steep).to.equal(0) -- a step of 24 u in a vent
				list[2].attr = 0
				expect(#NSL.Plan(list, {world = W}).steep).to.equal(0) -- one end alone is no slope
				expect(asked["fits 1true"] and asked["sweep 1true"] and asked["fits 2true"] and asked["fits 2false"] and asked["sweep 2false"]).to.beTrue()
				expect(asked["fits 1false"]).to.beNil()
				list[1].attr = 0
				expect(#NSL.Plan(list, {world = W}).steep).to.equal(1)
				expect(NSL.LOW).to.equal(NavMeshNG.Require("NavGen").CROUCH_HEIGHT)
			end
		},
		{
			name = "WayRound along the directed links: every way through the area must exist without it, past no area already cut off",
			func = function()
				-- 2 <-> 1 <-> 3 and a drop 2 -> 3: from 3 the only way back is 1
				local out, into = {{2, 3}, {1, 3}, {1}}, {{2, 3}, {1}, {1, 2}}
				expect(NSL.WayRound(out, 1, 6, into)).to.beFalse()
				-- 1 itself is one way (2 -> 1 -> 3): the drop does the same
				expect(NSL.WayRound({{3}, {1, 3}, {}}, 1, 6, {{2}, {}, {1, 2}})).to.beTrue()
				-- 4 is the other way, unless it is gone
				local square = {{2, 3}, {1, 4}, {1, 4}, {2, 3}}
				expect(NSL.WayRound(square, 1, 6)).to.beTrue()
				expect(NSL.WayRound(square, 1, 6, square, {[4] = true})).to.beFalse()
			end
		},
		{
			name = "a renewed mesh (Bridge.OnChanged): the run in progress ends, the record of the cuts is empty, the marks of the old ids are not those of the next run",
			func = function()
				local list = mesh({{1, 0, 0, 100, 100, 0, links = {2}}, {2, 100, 0, 113, 100, 0, links = {1, 3}}, {3, 113, 0, 213, 100, 0, links = {2}}})
				local key = "first"
				local realSig = NSL.State.MeshSig
				NSL.State.MeshSig = function() return key end
				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({fits = function() return false end, sweep = function() return false end}) end

				local ok, err = pcall(function()
					NSL.Run({}) -- 2 is the only bridge: marked
					expect(NSL.Marked(2)).to.beTrue()
					NavMeshNG.Bridge.RunListeners("test")
					expect(NSL.Marked(2)).to.beTrue() -- the same mesh loaded again
					expect(NSL.Result()).to.beNil()

					key = "second"
					list = mesh({{1, 0, 0, 100, 100, 0, links = {2}}, {2, 100, 0, 200, 100, 0, links = {1}}, {3, 200, 0, 300, 100, 0, links = {2}}})
					expect(NSL.Marked(2)).to.beFalse()
					NSL.Run({})
					expect(NSL.Marked(2)).to.beFalse()

					NSL.State.Budget = function() return 0 end
					NSL.Reset()
					expect((NSL.Start())).to.beTrue()
					NavMeshNG.Bridge.RunListeners("test")
					expect(NSL.Running()).to.beFalse()
				end)

				NSL.State.MeshSig = realSig
				assert(ok, err)
			end
		},
		{
			name = "Plan: a rule can be left out (opt.sliver / perch / steep = false) and no world means no world question",
			func = function()
				local W = world({floorZ = function() return 192 end, stand = function() return true end})
				local plan = NSL.Plan(railAreas(), {world = W, perch = false})

				expect(#plan.perch).to.equal(0)

				local shore = {A(1, 0, 0, 40, 40, 0, {[2] = true}), A(2, 57, 0, 97, 40, -110, {[1] = true})}

				expect(#NSL.Plan(shore, {world = W, steep = false}).steep).to.equal(0)
				expect(#NSL.Plan(shore, {}).steep).to.equal(0)
			end
		},
		{
			name = "Run: the perch link is cut (one way only), recorded, the areas are given back by Undo, and a second run on the same mesh does nothing",
			func = function()
				local list, byId = mesh({{1, 0, 0, 100, 100, 192, links = {2}}, {2, 110, 0, 123, 180, 224, links = {1}}})

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({floorZ = function() return 192 end}) end

				local res = NSL.Run({})

				expect(res.skipped).to.beNil()
				expect(res.perch).to.equal(1)
				expect(res.removed).to.equal(1)
				expect(byId[1].to[2]).to.beNil() -- the climb is gone
				expect(byId[2].to[1]).to.beTrue() -- the way down stays
				expect(byId[1].disconnects[1]).to.equal(2)
				expect(NSL.Count()).to.equal(1)
				expect(NSL.Links()[1].from).to.equal(1)
				expect(NSL.Links()[1].kind).to.equal("perch")
				expect(isstring(NSL.Line())).to.beTrue()

				local again = NSL.Run({})

				expect(again.skipped).to.equal("already done")
				expect(#byId[1].disconnects).to.equal(1)

				expect(NSL.Undo()).to.equal(1)
				expect(byId[1].to[2]).to.beTrue()
				expect(NSL.Count()).to.equal(0)
				expect(NSL.Line()).to.beNil()
			end
		},
		{
			name = "Bake: a link the generator's body walked both ways, step by step (NSL.Walks), is neither a perch nor a slope, whatever the planes of the two areas say; a link one way only is still judged",
			func = function()
				local list, byId = mesh({{11, 0, 0, 100, 100, 192, links = {12}}, {12, 110, 0, 123, 180, 224, links = {11}}})
				local made = {[3] = list[1], [5] = list[2]}

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({floorZ = function() return 192 end}) end

				local walks = NSL.Walks({[3] = {[5] = true}, [5] = {[3] = true}}, made)

				expect(walks(11, 12)).to.beTrue()
				expect(walks(12, 11)).to.beTrue()
				expect(walks(11, 99)).to.beFalse()
				expect(NSL.Bake(nil, walks).perch).to.equal(0)
				expect(byId[11].to[12]).to.beTrue()

				NSL.Reset()

				local falls = NSL.Walks({[3] = {}, [5] = {[3] = true}}, made)

				expect(falls(12, 11)).to.beFalse()
				expect(NSL.Bake(nil, falls).perch).to.equal(1)
				expect(byId[11].to[12]).to.beNil()
			end
		},
		{
			name = "NM-19 (fperf3): WasCut says which links the pass took away (by area id, one direction), so the repair of sv_navrepair.lua does not give them back; Undo and Reset forget them",
			func = function()
				local list = mesh({{1, 0, 0, 100, 100, 192, links = {2}}, {2, 110, 0, 123, 180, 224, links = {1}}})

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({floorZ = function() return 192 end}) end

				expect(NSL.WasCut(1, 2)).to.beFalse() -- nothing cut yet
				NSL.Run({})
				expect(NSL.WasCut(1, 2)).to.beTrue() -- the climb
				expect(NSL.WasCut(2, 1)).to.beFalse() -- the way down was left alone
				expect(NSL.WasCut(1, 3)).to.beFalse()
				NSL.Undo()
				expect(NSL.WasCut(1, 2)).to.beFalse()
			end
		},
		{
			name = "Run: a steep pair is cut both ways; a sliver pocket loses every link to it and is told to the bridge as bad; Undo takes it back",
			func = function()
				-- 1 and 2: the shore pair, steep; 3, 4, 5 in a row on the flat, 4 a pocket the body fits nowhere in with 3 - 5 linked as a way round
				local list, byId = mesh({
					{1, 0, 0, 40, 40, 0, links = {2}}, {2, 57, 0, 97, 40, -110, links = {1}},
					{3, 0, 300, 100, 400, 0, links = {4, 5}}, {4, 100, 300, 113, 400, 0, links = {3, 5}}, {5, 113, 300, 213, 400, 0, links = {4, 3}}
				})

				NSL.State.Areas = function() return list end
				NSL.State.World = function()
					return world({
						stand = function(x, y, z) return y < 100 end,
						fits = function(x, y, z, half) return y < 100 or x < 100 or x > 114 end,
						sweep = function(ax, ay, az, bx, by, bz, half) return not (ax >= 100 and ax <= 114) end
					})
				end

				local bad = {}
				NavMeshNG.Bridge.MarkBad = function(id, why) bad[id] = why end
				NavMeshNG.Bridge.UnmarkBad = function(id, why) if bad[id] == why then bad[id] = nil end end

				local res = NSL.Run({})

				expect(res.steep).to.equal(1)
				expect(res.isolate).to.equal(1)
				expect(byId[1].to[2]).to.beNil()
				expect(byId[2].to[1]).to.beNil()
				expect(byId[3].to[4]).to.beNil()
				expect(byId[5].to[4]).to.beNil()
				expect(byId[4].to[3]).to.beNil()
				expect(byId[3].to[5]).to.beTrue() -- the way round is untouched
				expect(NSL.Marked(4)).to.beTrue()
				expect(bad[4]).to.equal("sliver")

				NSL.Undo()
				expect(byId[1].to[2]).to.beTrue()
				expect(byId[2].to[1]).to.beTrue()
				expect(byId[4].to[3]).to.beTrue()
				expect(NSL.Marked(4)).to.beFalse()
				expect(bad[4]).to.beNil()
			end
		},
		{
			name = "Run: the only bridge between two areas is marked, not cut, and the convars at 0 do nothing at all",
			func = function()
				local list = mesh({{1, 0, 0, 100, 100, 0, links = {2}}, {2, 100, 0, 113, 100, 0, links = {1, 3}}, {3, 113, 0, 213, 100, 0, links = {2}}})

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({fits = function() return false end, sweep = function() return false end}) end
				setConvar("navmeshng_navsliver", 1)

				NSL.Run({}) -- 2 is the only bridge: precise, marked

				expect(NSL.Marked(2)).to.beTrue()
				expect(NSL.Marked(1)).to.beFalse()

				NSL.Reset()
				setConvar("navmeshng_navsliver", 0)
				setConvar("navmeshng_navsteep", 0)

				expect(NSL.Run({}).skipped).to.equal("off")
			end
		},
		{
			name = "Run: nothing is touched while a generation or the repair runs",
			func = function()
				local list, byId = mesh({{1, 0, 0, 100, 100, 192, links = {2}}, {2, 110, 0, 123, 180, 224, links = {1}}})

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({floorZ = function() return 192 end}) end
				NSL.State.Busy = function() return true end
				expect(NSL.Run({}).skipped).to.equal("a generation runs")
				NSL.State.Busy = function() return false end
				NSL.State.Repairing = function() return true end
				expect(NSL.Run({}).skipped).to.equal("the repair runs")
				expect(byId[1].to[2]).to.beTrue()
			end
		},
		{
			name = "Start: the sliced run ends on its own (the Think hook goes away) and the result is the same as the run in one go",
			func = function()
				local list, byId = mesh({{1, 0, 0, 100, 100, 192, links = {2}}, {2, 110, 0, 123, 180, 224, links = {1}}})

				NSL.State.Areas = function() return list end
				NSL.State.World = function() return world({floorZ = function() return 192 end}) end
				NSL.State.Budget = function() return 0 end

				local printed = {}
				local realPrint = NSL.State.Print
				NSL.State.Print = function(line) printed[#printed + 1] = line end

				local ok = NSL.Start()

				expect(ok).to.beTrue()
				expect(NSL.Running()).to.beTrue()

				for _ = 1, 400 do
					if not NSL.Running() then break end

					NSL.Tick()
				end

				NSL.State.Print = realPrint

				expect(NSL.Running()).to.beFalse()
				expect(byId[1].to[2]).to.beNil()
				expect(#printed).to.equal(1)
			end
		}
	}
})
