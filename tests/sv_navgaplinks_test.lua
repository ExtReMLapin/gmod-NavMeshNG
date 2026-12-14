-- fstairs1620 (2026-11-29): THE UPWARD LINKS OF A STAIR FLIGHT THE ENGINE MESH LACKS (lua/navmeshng/sv_navgaplinks.lua, NavMeshNG.NavGapLinks; convar navmeshng_navrepair_stairgap).
-- The lab map grylab_stairs: a flight of 10 steps of 16 u riser and 20 u tread. The engine generator samples the floor every 25 u: the areas it makes there are
-- 25..75 u apart (areas 27 / 54 / 82: x 50..100 z 0..32, x 125..200 z 64..112, x 225..250 z 144..160) and a climb from one to the next is 32 u (two risers) at the generator's
-- sampling, over its step (18), so it links the flight DOWN only (54 -> 27, 82 -> 54) and the landing is unreachable from the floor (Path:Compute fails, MoveTo "no path to the goal").
-- A real soldier walks it (StepHeight 20 > 16). The rule: a ONE-WAY link whose two areas are at most 40 u apart, with the ground sampled between them continuous (no hole, no
-- change over 18 u between two samples) and the body's sweep free, gets the link the other way. GLuaTest format, server realm, pure (made-up lint areas, the ground and the sweep injected).
-- The real mesh and the soldier's walk: tools/lab/stairs_climb_job.lua.

local NG, NR
local saved = {}

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[#saved + 1] = {c, c:GetString()}
	c:SetString(tostring(value))
end

-- a lint area (id, x0, y0, x1, y1, zNW, zNE, zSE, zSW): `to` = {[index] = true}
local function A(id, x0, y0, x1, y1, zw, ze, to)
	return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = zw, zNE = ze, zSE = ze, zSW = zw, to = to or {}, attr = 0}
end

-- the lab flight: 19 floor, 27 (x 50..100), 54 (x 125..200), 82 (x 225..250), 21 landing; every link the engine made (index = position in the list)
local function labFlight()
	return {
		A(19, 25, 275, 50, 375, 0, 0, {[2] = true}), -- 1
		A(27, 50, 300, 100, 350, 0, 32, {[1] = true}), -- 2: down to 19 (and 19 up to 27: both ways)
		A(54, 125, 300, 200, 350, 64, 112, {[2] = true}), -- 3: down to 27 only
		A(82, 225, 300, 250, 350, 144, 160, {[3] = true, [5] = true}), -- 4: down to 54, both ways with the landing
		A(21, 250, 300, 275, 350, 160, 160, {[4] = true}) -- 5
	}
end

-- the real flight's ground: 16 u risers, 20 u treads from x 64 to 264, the floor before and the landing after
local function labGround(x, y)
	if x < 64 then return 0 end
	if x >= 264 then return 160 end

	return 16 * (math.floor((x - 64) / 20) + 1)
end

local function groundOf(f)
	return function(x, y, top, bottom) return f(x, y) end
end

local free = function() return nil end

local function linkIds(plan)
	local out = {}

	for i, l in ipairs(plan.links) do out[i] = l.ida .. ">" .. l.idb end

	return table.concat(out, ",")
end

-- the engine's CNavArea as a table (the getters of NR.Read and the calls of NR.Run, checked)
local function fakeArea(spec)
	local a = {id = spec.id, to = {}, connects = {}}

	function a.IsValid() return true end
	function a.GetID() return spec.id end
	function a.GetCorner(self, i)
		if i == 0 then return Vector(spec.x0, spec.y0, spec.zNW) end
		if i == 1 then return Vector(spec.x1, spec.y0, spec.zNE) end
		if i == 2 then return Vector(spec.x1, spec.y1, spec.zSE) end

		return Vector(spec.x0, spec.y1, spec.zSW)
	end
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
	function a.ConnectTo(self, other) self.to[other:GetID()] = true self.connects[#self.connects + 1] = other:GetID() end
	function a.Disconnect(self, other) self.to[other:GetID()] = nil end

	return a
end

local function fakeMesh(areas)
	local list = {}

	for i, s in ipairs(areas) do list[i] = fakeArea(s) end

	for i, s in ipairs(areas) do
		list[i].mesh = list

		for j in pairs(s.to) do list[i].to[areas[j].id] = true end
	end

	return list
end

local real = {}

return ({
	groupName = "NavMeshNG stair flight upward links (fstairs1620, server, pure)",
	beforeAll = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")
		NR = NavMeshNG.NavRepair
		NG = NavMeshNG.NavGapLinks
		real.Areas, real.Source, real.Busy, real.Walk, real.Ground = NR.State.Areas, NR.State.Source, NR.State.Busy, NR.State.Walk, NG and NG.State.Ground
		real.Create, real.Remove = NR.State.CreateArea, NR.State.RemoveArea
	end,
	beforeEach = function()
		NR.Reset()
		NR.State.Source = function() return "engine" end
		NR.State.Busy = function() return false end
		NR.State.Walk = function() return free end
	end,
	afterEach = function()
		NR.Reset()
		NR.State.Areas, NR.State.Source, NR.State.Busy, NR.State.Walk = real.Areas, real.Source, real.Busy, real.Walk
		NR.State.CreateArea, NR.State.RemoveArea = real.Create, real.Remove

		if NG then NG.State.Ground = real.Ground end

		for i = #saved, 1, -1 do saved[i][1]:SetString(saved[i][2]) end

		saved = {}
	end,
	cases = {
		{
			name = "fstairs1620: the module exists, its convar is on by default (a bug fix) and 0 switches it off",
			func = function()
				expect(NG).to.beA("table")
				expect(GetConVar("navmeshng_navrepair_stairgap")).toNot.beNil()
				expect(GetConVar("navmeshng_navrepair_stairgap"):GetDefault()).to.equal("1")
				expect(NG.Enabled()).to.beTrue()
				setConvar("navmeshng_navrepair_stairgap", "0")
				expect(NG.Enabled()).to.beFalse()
			end
		},
		{
			name = "fstairs1620 judge (pure): the ground between two areas is walkable when it has no hole and no change over 20 u between two samples",
			func = function()
				expect(NG.Judge({0, 16, 16, 32, 32, 48})).to.beTrue()
				expect(NG.Judge({0, 20, 40})).to.beTrue() -- the soldier's StepHeight is 20
				expect(NG.Judge({0, 21})).to.beFalse() -- a riser over the step
				expect(NG.Judge({0, 16, false, 32})).to.beFalse() -- a hole
				expect(NG.Judge({100, 24, 0})).to.beFalse() -- a cliff, going down too
				expect(NG.Judge({0})).to.beTrue()
			end
		},
		{
			name = "fstairs1620 plan: the lab flight (16 u risers, 20 u treads, links down only) gets its two upward links 27 > 54 and 54 > 82",
			func = function()
				local plan = NG.Plan(labFlight(), {ground = groundOf(labGround), walk = free})

				expect(linkIds(plan)).to.equal("27>54,54>82")
				expect(plan.links[1].class).to.equal("stairs")

				-- the BRIDGE: the strip between the facing edges (x 100..125 and 200..225), each edge at the height of its own area
				local b1, b2 = plan.links[1].bridge, plan.links[2].bridge
				expect(b1.x0).to.equal(100)
				expect(b1.x1).to.equal(125)
				expect(b1.y0).to.equal(300)
				expect(b1.y1).to.equal(350)
				expect(b1.zNW).to.equal(32)
				expect(b1.zSW).to.equal(32)
				expect(b1.zNE).to.equal(64)
				expect(b1.zSE).to.equal(64)
				expect(b2.x0).to.equal(200)
				expect(b2.x1).to.equal(225)
				expect(b2.zNW).to.equal(112)
				expect(b2.zNE).to.equal(144)
				expect(plan.links[1].a).to.equal(2)
				expect(plan.links[1].b).to.equal(3)
				expect(plan.links[2].a).to.equal(3)
				expect(plan.links[2].b).to.equal(4)
				expect(plan.pairs).to.equal(2)
			end
		},
		{
			name = "fstairs1620 plan: the pairs the lint's own repair already planned, and pairs linked both ways, are left alone",
			func = function()
				local planned = {["2:3"] = true, ["3:2"] = true}
				local plan = NG.Plan(labFlight(), {ground = groundOf(labGround), walk = free, planned = planned})

				expect(linkIds(plan)).to.equal("54>82")

				local both = labFlight()
				both[2].to[3] = true
				both[3].to[4] = true
				expect(#NG.Plan(both, {ground = groundOf(labGround), walk = free}).links).to.equal(0)
			end
		},
		{
			name = "fstairs1620 plan: a riser over the soldier's step (22 u), a hole in the ground and a cliff beside the flight give NO link",
			func = function()
				local function tall(x, y) if x < 64 then return 0 end if x >= 264 then return 160 end return 22 * (math.floor((x - 64) / 20) + 1) end
				local steep = NG.Plan(labFlight(), {ground = groundOf(tall), walk = free})
				expect(#steep.links).to.equal(0)
				expect(steep.refused.ground).to.beGreaterThan(0)

				local function holey(x, y) if x > 110 and x < 118 then return false end return labGround(x, y) end
				-- the hole is between 27 and 54 only: the pair 54 > 82 further up is still a flight
				expect(linkIds(NG.Plan(labFlight(), {ground = groundOf(holey), walk = free}))).to.equal("54>82")

				-- the flank: the same two areas, but the ground between them falls 76 u at once (a ledge): not a stair
				local function ledge(x, y) if x > 100 and x < 125 then return -44 end return labGround(x, y) end
				expect(linkIds(NG.Plan(labFlight(), {ground = groundOf(ledge), walk = free}))).to.equal("54>82")
			end
		},
		{
			name = "fstairs1620 plan: areas more than 40 u apart, a blocked area, a body that does not pass (wall, door) give NO link, each under its reason",
			func = function()
				local far = labFlight()
				far[3].x0, far[3].x1 = 160, 235 -- 60 u from area 27
				local p1 = NG.Plan(far, {ground = groundOf(labGround), walk = free})
				expect(p1.refused.gap).to.beGreaterThan(0)

				local blocked = labFlight()
				blocked[3].blocked = true
				local p2 = NG.Plan(blocked, {ground = groundOf(labGround), walk = free})
				expect(linkIds(p2)).to.equal("")
				expect(p2.refused.blocked).to.beGreaterThan(0)

				local p3 = NG.Plan(labFlight(), {ground = groundOf(labGround), walk = function() return "wall" end})
				expect(#p3.links).to.equal(0)
				expect(p3.refused.wall).to.beGreaterThan(0)

				local p4 = NG.Plan(labFlight(), {ground = groundOf(labGround), walk = function() return "entity:func_door" end})
				expect(#p4.links).to.equal(0)
				expect(p4.refused.entity).to.beGreaterThan(0)
			end
		},
		{
			name = "fstairs1620 bridge (pure): a corner gap, a narrow overlap and a touching pair get no bridge; a gap along y is a strip along x",
			func = function()
				local B, A = labFlight()[2], labFlight()[3]

				-- diagonal: apart on both axes
				local diag = {id = 7, x0 = 125, y0 = 360, x1 = 200, y1 = 400, zNW = 64, zNE = 64, zSE = 64, zSW = 64}
				local spec, why = NG.Bridge(B, diag)
				expect(spec).to.beNil()
				expect(why).to.equal("corner")

				-- the overlap on y is 10 u: the body does not fit
				local narrow = {id = 8, x0 = 125, y0 = 340, x1 = 200, y1 = 400, zNW = 64, zNE = 64, zSE = 64, zSW = 64}
				spec, why = NG.Bridge(B, narrow)
				expect(spec).to.beNil()
				expect(why).to.equal("narrow")

				-- 2 u apart: they touch
				local near = {id = 9, x0 = 102, y0 = 300, x1 = 200, y1 = 350, zNW = 64, zNE = 64, zSE = 64, zSW = 64}
				spec, why = NG.Bridge(B, near)
				expect(spec).to.beNil()
				expect(why).to.equal("seam")

				-- a flight along y: a strip along y, the south area first
				local S = {id = 20, x0 = 0, y0 = 0, x1 = 60, y1 = 50, zNW = 0, zNE = 0, zSE = 32, zSW = 32}
				local N = {id = 21, x0 = 0, y0 = 75, x1 = 60, y1 = 125, zNW = 64, zNE = 64, zSE = 96, zSW = 96}
				spec = NG.Bridge(S, N)
				expect(spec.y0).to.equal(50)
				expect(spec.y1).to.equal(75)
				expect(spec.x0).to.equal(0)
				expect(spec.x1).to.equal(60)
				expect(spec.zNW).to.equal(32)
				expect(spec.zSW).to.equal(64)
			end
		},
		{
			name = "fstairs1620 run: NavRepair.Run fills each gap with a bridge area joined both ways to both ends (no direct climb link), counts it under stairs, and navmeshng_navrepair_undo takes the links back and removes the bridges",
			func = function()
				local list = fakeMesh(labFlight())
				local made, removed = {}, {}

				NR.State.Areas = function() return list end
				NG.State.Ground = groundOf(labGround)
				NR.State.CreateArea = function(spec, attr)
					local a = fakeArea({id = 900 + #made, x0 = spec.x0, y0 = spec.y0, x1 = spec.x1, y1 = spec.y1, zNW = spec.zNW, zNE = spec.zNE, zSE = spec.zSE, zSW = spec.zSW})
					a.mesh = list
					list[#list + 1] = a
					made[#made + 1] = {spec = spec, attr = attr, area = a}

					return a
				end
				NR.State.RemoveArea = function(area)
					removed[#removed + 1] = area:GetID()

					for i, a in ipairs(list) do
						if a == area then table.remove(list, i) break end
					end
				end

				local res = NR.Run({})

				expect(res.skipped).to.beNil()
				expect(res.stairs).to.equal(2)
				expect(#made).to.equal(2)
				expect(NR.Added()).to.equal(8) -- four links per bridge
				expect(list[2].to[54]).to.beNil() -- 27 > 54 directly is the climb the soldier cannot make: not made
				expect(list[3].to[82]).to.beNil()
				expect(list[2].to[900]).to.beTrue() -- 27 > bridge
				expect(made[1].area.to[54]).to.beTrue() -- bridge > 54
				expect(list[3].to[900]).to.beTrue() -- 54 > bridge
				expect(made[1].area.to[27]).to.beTrue() -- bridge > 27
				expect(list[2].to[19]).toNot.beNil() -- what was linked stays

				-- a second run on the same mesh makes nothing more
				local again = NR.Run({})
				expect(again.stairs or 0).to.equal(0)
				expect(#made).to.equal(2)

				local undone = NR.Undo()
				expect(undone).to.equal(8)
				expect(#removed).to.equal(2)
				expect(list[2].to[900]).to.beNil()
				expect(list[3].to[82]).to.beNil()
				expect(list[3].to[27]).to.beTrue()
				expect(#list).to.equal(5)
			end
		},
		{
			name = "fstairs1620 run: with navmeshng_navrepair_stairgap 0 the mesh is left as it is (the flight stays one-way)",
			func = function()
				local list = fakeMesh(labFlight())

				setConvar("navmeshng_navrepair_stairgap", "0")
				NR.State.Areas = function() return list end
				NG.State.Ground = groundOf(labGround)

				local res = NR.Run({})

				expect(res.stairs or 0).to.equal(0)
				expect(NR.Added()).to.equal(0)
				expect(list[2].to[54]).to.beNil()
			end
		}
	}
})
