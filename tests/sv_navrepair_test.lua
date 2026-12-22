-- NM-18 (agent fmeshfix, 2026-11-27): the RUNTIME REPAIR of a loaded engine mesh (lua/navmeshng/sv_navrepair.lua, NavMeshNG.NavRepair). The owner's gm_lakeview ships its own .nav (2 174 areas):
-- the lint of NM-16 found 30 pairs of areas that touch, are at a walkable height, have no wall, pane or locked door between them and are not linked (the owner's pair: areas 3365 and
-- 3245, 10 x 25 u, same level, gap 0). The repair links them with CNavArea:ConnectTo IN MEMORY (never navmesh.Save), strictly: when in doubt it does not link, and it counts every
-- reason of refusal. GLuaTest format, server realm, one frame. Pure: made-up areas (the lint's shape: id, x0, y0, x1, y1, corner heights, attr, to) and fake CNavAreas (every getter the
-- code reads, every argument checked). The real meshes are in tests/jobs/navrepair_job.lua.

local NR, NL
local saved = {}

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[#saved + 1] = {c, c:GetString()}
	c:SetString(tostring(value))
end

-- a lint area; to = {[index] = true}
local function A(id, x0, y0, x1, y1, z, to, attr)
	return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = z, zNE = z, zSE = z, zSW = z, to = to or {}, attr = attr or 0}
end

local free = function(ax, ay, az, bx, by, bz)
	assert(isnumber(ax) and isnumber(ay) and isnumber(az) and isnumber(bx) and isnumber(by) and isnumber(bz), "the walk wants six numbers")

	return nil
end

-- the engine's CNavArea as a table: the getters the repair reads, the calls it makes (checked)
local function fakeArea(id, x0, y0, x1, y1, z, o)
	o = o or {}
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
	function a.GetAttributes() return o.attr or 0 end
	function a.IsBlocked() return o.blocked == true end
	function a.IsUnderwater() return o.water == true end
	function a.GetAdjacentAreas(self)
		local list = {}

		for _, b in ipairs(self.mesh) do
			if self.to[b:GetID()] then list[#list + 1] = b end
		end

		return list
	end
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

-- a mesh of fake areas: specs {id, x0, y0, x1, y1, z, links = {ids}, attr, blocked}
local function mesh(specs)
	local list, byId = {}, {}

	for i, s in ipairs(specs) do
		list[i] = fakeArea(s[1], s[2], s[3], s[4], s[5], s[6] or 0, {attr = s.attr, blocked = s.blocked, water = s.water})
		byId[s[1]] = list[i]
	end

	for i, s in ipairs(specs) do
		list[i].mesh = list
		for _, id in ipairs(s.links or {}) do list[i].to[id] = true end
	end

	return list, byId
end

-- the flat floor of three 100 u squares in a row, the first two NOT linked to each other; the third is linked both ways to both (so none is isolated)
local function threeSquares(over)
	local specs = {
		{1, 0, 0, 100, 100, 0, links = {3}},
		{2, 100, 0, 200, 100, 0, links = {3}},
		{3, 0, 100, 200, 200, 0, links = {1, 2}}
	}

	for k, v in pairs(over or {}) do specs[1][k] = v end

	return mesh(specs)
end

-- a row of n squares that touch and are not linked to each other, all linked both ways to one long area under them (none isolated): 2 (n - 1) links to make
local function rowMesh(n)
	local specs, ids = {}, {}

	for i = 1, n do
		specs[#specs + 1] = {i, i * 100, 0, i * 100 + 100, 100, 0, links = {1000}}
		ids[i] = i
	end

	specs[#specs + 1] = {1000, 100, 100, n * 100 + 100, 200, 0, links = ids}

	return mesh(specs)
end

local real = {}

return ({
	groupName = "NavMeshNG navmesh repair NM-18 (server, pure)",
	beforeAll = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")
		NL = NavMeshNG.NavLint
		NR = NavMeshNG.NavRepair
		real.Areas, real.Source, real.Busy, real.Walk, real.Budget, real.Cut = NR.State.Areas, NR.State.Source, NR.State.Busy, NR.State.Walk, NR.State.Budget, NR.State.Cut
	end,
	beforeEach = function()
		NR.Reset()
		NR.State.Source = function() return "engine" end
		NR.State.Busy = function() return false end
		NR.State.Walk = function() return free end
		NR.State.Cut = function() return false end -- the real record of the sliver pass is about real area ids: the made-up areas here have the ids 1, 2, 3...
	end,
	afterEach = function()
		NR.Reset()
		NR.State.Areas, NR.State.Source, NR.State.Busy, NR.State.Walk, NR.State.Budget, NR.State.Cut = real.Areas, real.Source, real.Busy, real.Walk, real.Budget, real.Cut

		for i = #saved, 1, -1 do saved[i][1]:SetString(saved[i][2]) end

		saved = {}
	end,
	cases = {
		{
			name = "NM-18: the module exists and its convar is on by default (a bug fix, 0 = never)",
			func = function()
				expect(NR).to.beA("table")
				expect(GetConVar("navmeshng_navrepair")).toNot.beNil()
				expect(GetConVar("navmeshng_navrepair"):GetDefault()).to.equal("1")
				expect(NR.Enabled()).to.beTrue()
				setConvar("navmeshng_navrepair", "0")
				expect(NR.Enabled()).to.beFalse()
			end
		},
		{
			name = "NM-18 plan: two flat areas that touch with no link get a link each way when the body walks between them",
			func = function()
				local plan = NR.Plan({A(11, 0, 0, 100, 100, 0, {[3] = true}), A(12, 100, 0, 200, 100, 0, {[3] = true}), A(13, 0, 100, 200, 200, 0, {[1] = true, [2] = true})}, {walk = free})

				expect(#plan.links).to.equal(2)
				expect(plan.links[1].a).to.equal(1)
				expect(plan.links[1].b).to.equal(2)
				expect(plan.links[2].a).to.equal(2)
				expect(plan.links[2].b).to.equal(1)
				expect(plan.links[1].ida).to.equal(11)
				expect(plan.links[1].idb).to.equal(12)
				expect(plan.pairs).to.equal(1)
			end
		},
		{
			name = "NM-18 plan: a pair that is already linked both ways, and two areas that do not touch, give nothing",
			func = function()
				local linked = NR.Plan({A(1, 0, 0, 100, 100, 0, {[2] = true}), A(2, 100, 0, 200, 100, 0, {[1] = true})}, {walk = free})
				expect(#linked.links).to.equal(0)

				local apart = NR.Plan({A(1, 0, 0, 100, 100, 0, {[3] = true}), A(2, 110, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 0, {[1] = true, [2] = true})}, {walk = free})
				expect(#apart.links).to.equal(0)
			end
		},
		{
			name = "NM-18 plan: a wall, a pane, a locked door or a breakable between two areas is never linked, and each is counted under its own reason",
			func = function()
				local function with(reason)
					return NR.Plan({A(1, 0, 0, 100, 100, 0, {[3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 0, {[1] = true, [2] = true})},
						{walk = function() return reason end})
				end

				local wall = with("wall")
				expect(#wall.links).to.equal(0)
				expect(wall.refused.wall).to.equal(1)

				local pane = with("entity:func_breakable")
				expect(#pane.links).to.equal(0)
				expect(pane.refused.entity).to.equal(1)

				local door = with("entity:func_door")
				expect(#door.links).to.equal(0)
				expect(door.refused.entity).to.equal(1)

				local nofloor = with("nofloor")
				expect(#nofloor.links).to.equal(0)
				expect(nofloor.refused.nofloor).to.equal(1)
			end
		},
		{
			name = "NM-18 plan: a drop of more than a step goes ONE way, down; more than 30 u is not a pair at all",
			func = function()
				local plan = NR.Plan({A(1, 0, 0, 100, 100, 25, {[3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 12, {[1] = true, [2] = true})}, {walk = free})

				expect(#plan.links).to.equal(1)
				expect(plan.links[1].a).to.equal(1)
				expect(plan.links[1].b).to.equal(2)
				expect(plan.links[1].class).to.equal("drop")

				local cliff = NR.Plan({A(1, 0, 0, 100, 100, 40, {[3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 20, {[1] = true, [2] = true})}, {walk = free})
				expect(#cliff.links).to.equal(0)
			end
		},
		{
			name = "NM-18 plan: a step within 18 u goes both ways",
			func = function()
				local plan = NR.Plan({A(1, 0, 0, 100, 100, 12, {[3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 6, {[1] = true, [2] = true})}, {walk = free})

				expect(#plan.links).to.equal(2)
			end
		},
		{
			name = "NM-18 plan: STRICT: a STEP pair linked one way only is left alone (the mapper may have cut the other way on purpose), counted as oneway; a flat one gets its missing way",
			func = function()
				local plan = NR.Plan({A(1, 0, 0, 100, 100, 8, {[2] = true, [3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 4, {[1] = true, [2] = true})}, {walk = free})

				expect(#plan.links).to.equal(0)
				expect(plan.refused.oneway).to.equal(1)

				-- a FLAT pair linked one way is a forgotten link (gm_construct 1321 / 2025): the other way is added
				local flat = NR.Plan({A(1, 0, 0, 100, 100, 0, {[2] = true, [3] = true}), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 0, {[1] = true, [2] = true})}, {walk = free})

				expect(#flat.links).to.equal(1)
				expect(flat.links[1].a).to.equal(2)
				expect(flat.links[1].b).to.equal(1)
			end
		},
		{
			name = "NM-18 plan: STRICT: an area the mapper marked AVOID, a blocked one, an underwater one, a pair with a lonely area: refused, each counted",
			func = function()
				local function plan(a1, a2)
					return NR.Plan({a1, a2, A(3, 0, 100, 200, 200, 0, {[1] = true, [2] = true})}, {walk = free})
				end

				local avoid = plan(A(1, 0, 0, 100, 100, 0, {[3] = true}, 128), A(2, 100, 0, 200, 100, 0, {[3] = true}))
				expect(#avoid.links).to.equal(0)
				expect(avoid.refused.avoid).to.equal(1)

				local blocked1 = A(1, 0, 0, 100, 100, 0, {[3] = true})
				blocked1.blocked = true
				local b = plan(blocked1, A(2, 100, 0, 200, 100, 0, {[3] = true}))
				expect(#b.links).to.equal(0)
				expect(b.refused.blocked).to.equal(1)

				local w1 = A(1, 0, 0, 100, 100, 0, {[3] = true})
				w1.water = true
				local w = plan(w1, A(2, 100, 0, 200, 100, 0, {[3] = true}))
				expect(#w.links).to.equal(0)
				expect(w.refused.blocked).to.equal(1)

				-- two areas that have no link with anything: an island
				local island = NR.Plan({A(1, 0, 0, 100, 100, 0), A(2, 100, 0, 200, 100, 0)}, {walk = free})
				expect(#island.links).to.equal(0)
				expect(island.refused.isolated).to.equal(1)
			end
		},
		{
			name = "NM-18 plan: an ORPHAN (no link at all) that touches a connected area gets its links; one that touches nothing is listed as an orphan and nothing is linked",
			func = function()
				local plan = NR.Plan({A(1, 0, 0, 100, 100, 0), A(2, 100, 0, 200, 100, 0, {[3] = true}), A(3, 0, 100, 200, 200, 0, {[2] = true}), A(4, 5000, 5000, 5050, 5025, 0)}, {walk = free})

				expect(#plan.links).to.equal(4) -- 1 touches 2 (side) and 3 (below): both ways each
				expect(plan.links[1].a).to.equal(1)
				expect(#plan.orphans).to.equal(1)
				expect(plan.orphans[1]).to.equal(4)
			end
		},
		{
			name = "fnavred: an orphan is about the mesh it was found on: NR.Orphan is false while the mesh has another area count (a generated mesh numbers its areas again), true when it is back",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local list = mesh({{1, 0, 0, 100, 100, 0, links = {2}}, {2, 100, 0, 200, 100, 0, links = {1}}, {9, 5000, 5000, 5050, 5025, 0}})
				NR.State.Areas = function() return list end

				local NB = NavMeshNG.NavBad
				local realMark, realKey = NB.Mark, NR.State.Key -- roomkey1: the orphans key on the identity of the mesh (NavMeshNG.Nav.Key), the seam is State.Key
				local count = 2271

				NB.Mark = function() end
				NR.State.Key = function() return "map:" .. count end

				local ok, err = pcall(function()
					NR.Run({})
					expect(NR.Orphan(9)).to.beTrue()
					count = 3536
					expect(NR.Orphan(9)).to.beFalse()
					count = 2271
					expect(NR.Orphan(9)).to.beTrue()
				end)

				NB.Mark, NR.State.Key = realMark, realKey
				NR.Undo()

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NM-18 run: the orphans are marked unusable for goals in NavMeshNG.NavBad (reason orphan), NR.Orphan says which, and undo forgets them",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local list = mesh({{1, 0, 0, 100, 100, 0, links = {2}}, {2, 100, 0, 200, 100, 0, links = {1}}, {9, 5000, 5000, 5050, 5025, 0}})
				NR.State.Areas = function() return list end

				local NB = NavMeshNG.NavBad
				local realMark = NB.Mark
				local marked = {}

				NB.Mark = function(id, reason)
					assert(isnumber(id) and isstring(reason), "NavBad.Mark wants an id and a reason")
					marked[#marked + 1] = id .. ":" .. reason
				end

				local ok, err = pcall(function()
					local res = NR.Run({})

					expect(res.orphans).to.equal(1)
					expect(marked[1]).to.equal("9:orphan")
					expect(NR.Orphan(9)).to.beTrue()
					expect(NR.Orphan(1)).to.beFalse()
					NR.Undo()
					expect(NR.Orphan(9)).to.beFalse()
				end)

				NB.Mark = realMark

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NM-18 plan: the same mesh gives the same links in the same order, whatever the order the table was built in (determinism)",
			func = function()
				local function mk()
					return {A(1, 0, 0, 100, 100, 0, {[5] = true}), A(2, 100, 0, 200, 100, 0, {[5] = true}), A(3, 200, 0, 300, 100, 0, {[5] = true}), A(4, 300, 0, 400, 100, 0, {[5] = true}),
						A(5, 0, 100, 400, 200, 0, {[1] = true, [2] = true, [3] = true, [4] = true})}
				end

				local p1, p2 = NR.Plan(mk(), {walk = free}), NR.Plan(mk(), {walk = free})
				expect(#p1.links).to.equal(6)
				expect(#p2.links).to.equal(6)

				for i = 1, #p1.links do
					expect(p1.links[i].a).to.equal(p2.links[i].a)
					expect(p1.links[i].b).to.equal(p2.links[i].b)
				end
			end
		},
		{
			name = "NM-18 plan: the yield is called (every loop yields: the caller's slice) and the walk gets each pair's two points",
			func = function()
				local calls, walks = 0, 0
				local areas = {}

				for i = 1, 700 do
					areas[i] = A(i, i * 100, 0, i * 100 + 100, 100, 0, {})
				end

				NR.Plan(areas, {walk = function() walks = walks + 1 return nil end, yield = function() calls = calls + 1 end})
				expect(calls).to.beGreaterThan(2)
				expect(walks).to.beGreaterThan(0)
			end
		},
		{
			name = "NM-18 hash: the same mesh the same hash; one link more, another hash; an id or a corner changed, another hash",
			func = function()
				local function mk(extra)
					return {A(1, 0, 0, 100, 100, 0, {[2] = true}), A(2, 100, 0, 200, 100, 0, extra and {[1] = true} or {})}
				end

				expect(NR.Hash(mk(false))).to.equal(NR.Hash(mk(false)))
				expect(NR.Hash(mk(true))).toNot.equal(NR.Hash(mk(false)))

				local moved = mk(false)
				moved[2].x1 = 201
				expect(NR.Hash(moved)).toNot.equal(NR.Hash(mk(false)))
			end
		},
		{
			name = "NM-18 read: the fake engine areas become lint areas (corners, attributes, links) and the repair reads nothing else",
			func = function()
				local list = threeSquares({attr = 128})
				local areas, index = NR.Read(list, {})

				expect(#areas).to.equal(3)
				expect(areas[1].x0).to.equal(0)
				expect(areas[1].x1).to.equal(100)
				expect(areas[2].y1).to.equal(100)
				expect(areas[1].attr).to.equal(128)
				expect(areas[1].to[3]).to.beTrue()
				expect(areas[1].to[2]).to.beNil()
				expect(index[3]).to.equal(3)
			end
		},
		{
			name = "NM-18 run: the repair connects the engine areas, with the right arguments, and records every link it made",
			func = function()
				local list, byId = threeSquares()
				NR.State.Areas = function() return list end

				local res = NR.Run({})

				expect(res.skipped).to.beNil()
				expect(res.added).to.equal(2)
				expect(byId[1].to[2]).to.beTrue()
				expect(byId[2].to[1]).to.beTrue()
				expect(#byId[1].connects).to.equal(1)
				expect(#NR.Links()).to.equal(2)
				expect(NR.Links()[1].from).to.equal(1)
				expect(NR.Links()[1].to).to.equal(2)
				expect(NR.Added()).to.equal(2)
				expect(NR.Line()).to.beA("string")
				expect(NR.Line()).to.contain("2 links")
			end
		},
		{
			name = "NM-19 (fperf3): the run reports its OWN plan (planned links, planned pairs) and what it added is that plan: the books of the run balance",
			func = function()
				local list = rowMesh(5)
				NR.State.Areas = function() return list end

				local res = NR.Run({})

				expect(res.planned).to.equal(8) -- 4 touching pairs, both ways
				expect(res.plannedLint).to.equal(8) -- (no stair gap link here)
				expect(res.plannedPairs).to.equal(4)
				expect(res.added).to.equal(res.planned)
				expect(res.pairs).to.equal(res.plannedPairs)
			end
		},
		{
			name = "NM-19 (fperf3): a plan made BEFORE the world changed is not the run's plan: a pair whose walk was blocked (a door, a pane) and is free when the run starts adds links the old plan never had, and the run still balances",
			func = function()
				local list = rowMesh(5)
				NR.State.Areas = function() return list end
				local blocked = true

				NR.State.Walk = function()
					return function(ax, ay, az, bx, by, bz)
						-- the pairs 2 | 3 touch at x = 300: the walk across x = 300 is blocked while `blocked`
						if blocked and math.min(ax, bx) < 300 and math.max(ax, bx) > 300 then return "entity:func_breakable" end

						return nil
					end
				end

				local areas = NR.Read(list, {})
				local early = NR.Plan(areas, {walk = NR.State.Walk()})

				expect(#early.links).to.equal(6) -- one pair held back by the entity
				blocked = false -- a soldier broke it in between (the walk scenes of tests/jobs/navrepair_job.lua)

				local res = NR.Run({})

				expect(res.added).to.equal(8)
				expect(res.added > #early.links).to.beTrue() -- NOT a bug of the sliced run: the old plan was stale
				expect(res.planned).to.equal(res.added)
			end
		},
		{
			name = "NM-19 (fperf3): the repair does not give back a link the sliver pass cut (navmeshng_navrepair_keep_cuts 1): that pair is refused as `sliver`, counted, and the other pairs are repaired; with 0 it is given back as before",
			func = function()
				local list, byId = rowMesh(4)
				NR.State.Areas = function() return list end
				NR.State.Cut = function(ida, idb) return (ida == 2 and idb == 3) or (ida == 3 and idb == 2) end

				local res = NR.Run({})

				expect(res.added).to.equal(4) -- 3 pairs, one cut by the sliver pass: 2 pairs x 2
				expect(res.pairs).to.equal(2)
				expect(res.refused.sliver).to.equal(1)
				expect(byId[2].to[3]).to.beNil()
				expect(byId[3].to[2]).to.beNil()
				expect(byId[1].to[2]).to.beTrue()
				expect(res.planned).to.equal(4)

				NR.Reset()
				list, byId = rowMesh(4)
				NR.State.Areas = function() return list end
				setConvar("navmeshng_navrepair_keep_cuts", "0")
				local old = NR.Run({})

				expect(old.added).to.equal(6)
				expect(old.refused.sliver).to.beNil()
				expect(byId[2].to[3]).to.beTrue()
			end
		},
		{
			name = "NM-18 run: not twice on the same mesh (the mark by mesh hash); a mesh given back in its first state (a restore) is repaired again",
			func = function()
				local list, byId = threeSquares()
				NR.State.Areas = function() return list end

				expect(NR.Run({}).added).to.equal(2)
				local second = NR.Run({})
				expect(second.skipped).to.equal("already repaired")
				expect(#byId[1].connects).to.equal(1)
				expect(NR.Added()).to.equal(2)

				-- the mesh is restored (JobUtil.RestoreMesh: navmesh.Reset + Load gives the first state back): the repair may run again
				byId[1].to[2], byId[2].to[1] = nil, nil
				local third = NR.Run({})
				expect(third.skipped).to.beNil()
				expect(third.added).to.equal(2)
				expect(NR.Added()).to.equal(2)
			end
		},
		{
			name = "NM-18 run: the soldiers' memory of unreachable places is wiped when links were added (a place behind a repaired pair is reachable now), and not when none was",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local PM = NavMeshNG.PlaceMemory
				local realReset = PM.Reset
				local resets = 0

				PM.Reset = function() resets = resets + 1 end

				local ok, err = pcall(function()
					local list = threeSquares()
					NR.State.Areas = function() return list end
					NR.Run({})
					expect(resets).to.equal(1)
					NR.Run({})
					expect(resets).to.equal(1)
					NR.Undo()
					expect(resets).to.equal(2)
				end)

				PM.Reset = realReset

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NM-18 reports: navmeshng_nav_check_now prints the line of the repair (nothing when it never ran); the Navigation window row is on the branch navmeshng-ui",
			func = function()
				local list = threeSquares()
				NR.State.Areas = function() return list end
				expect(NR.Line()).to.beNil()
				NR.Run({})

				local printed = {}
				local NC = NavMeshNG.NavCheck
				local realPrint, realAreas = NC.State.Print, NC.State.Areas
				-- the command also prints the line of the sliver pass (NM-19) when that pass has run: since NavMeshNG.MapReady the pass starts by itself a few seconds after the map
				-- load, so a first run of the suite right after a load saw a third line. This test is about the repair line: the sliver line is silenced while it runs.
				local sliverNs = NavMeshNG.NavSliver
				local realSliverLine = sliverNs and sliverNs.Line
				if sliverNs then sliverNs.Line = function() return nil end end
				NC.State.Print = function(line) printed[#printed + 1] = line end
				NC.State.Areas = function() return {} end

				local ok, err = pcall(function()
					concommand.GetTable()["navmeshng_nav_check_now"](nil)
				end)

				NC.State.Print, NC.State.Areas = realPrint, realAreas
				if sliverNs then sliverNs.Line = realSliverLine end

				if not ok then error(err, 0) end

				expect(#printed).to.equal(2)
				expect(printed[2]).to.contain("2 links added by the repair")

				NR.Undo()
				expect(NR.Added()).to.equal(0)
			end
		},
		{
			name = "NM-18 undo: navmeshng_navrepair_undo takes every link back with Disconnect, the mesh is the one it was, and the count is 0",
			func = function()
				local list, byId = threeSquares()
				NR.State.Areas = function() return list end
				NR.Run({})

				expect(NR.Undo()).to.equal(2)
				expect(byId[1].to[2]).to.beNil()
				expect(byId[2].to[1]).to.beNil()
				expect(byId[1].to[3]).to.beTrue()
				expect(#byId[1].disconnects).to.equal(1)
				expect(NR.Added()).to.equal(0)
				expect(NR.Undo()).to.equal(0)
			end
		},
		{
			name = "NM-18 run: nothing at 0, nothing on a mesh our generator made or a backup, nothing while a generation runs, nothing on an empty mesh",
			func = function()
				local list, byId = threeSquares()
				NR.State.Areas = function() return list end

				setConvar("navmeshng_navrepair", "0")
				expect(NR.Run({}).skipped).to.equal("off")
				setConvar("navmeshng_navrepair", "1")

				NR.State.Source = function() return "generator" end
				expect(NR.Run({}).skipped).to.equal("not the engine's mesh")
				NR.State.Source = function() return "restore" end
				expect(NR.Run({}).skipped).to.equal("not the engine's mesh")
				NR.State.Source = function() return "engine" end

				NR.State.Busy = function() return true end
				expect(NR.Run({}).skipped).to.equal("a generation runs")
				NR.State.Busy = function() return false end

				NR.State.Areas = function() return {} end
				expect(NR.Run({}).skipped).to.equal("no mesh")

				expect(#byId[1].connects).to.equal(0)
			end
		},
		{
			name = "NM-18 run: a walk that sees a wall links nothing, and the run says what it refused",
			func = function()
				local list, byId = threeSquares()
				NR.State.Areas = function() return list end
				NR.State.Walk = function() return function() return "wall" end end

				local res = NR.Run({})

				expect(res.added).to.equal(0)
				expect(res.refused.wall).to.equal(1)
				expect(#byId[1].connects).to.equal(0)
				expect(NR.Line()).to.contain("0 links")
			end
		},
		{
			name = "NM-18 start: sliced over frames by a Think hook that exists only while it runs, the budget of navmeshng_navprep_ms_per_frame, ends with the same links as the synchronous run",
			func = function()
				local list, byId = rowMesh(300)

				NR.State.Areas = function() return list end
				NR.State.Budget = function() return 0 end -- every yield hands the frame back

				expect(NR.Start()).to.beTrue()
				expect(hook.GetTable().Think["NavMeshNG navrepair"]).toNot.beNil()
				expect(NR.Running()).to.beTrue()

				local ticks = 0

				while NR.Running() and ticks < 5000 do
					NR.Tick()
					ticks = ticks + 1
				end

				expect(NR.Running()).to.beFalse()
				expect(ticks).to.beGreaterThan(5)
				expect(hook.GetTable().Think["NavMeshNG navrepair"]).to.beNil()
				expect(NR.Added()).to.equal(2 * 299)
				expect(#byId[1].connects).to.equal(1)
			end
		},
		{
			name = "NM-18 start: a generation that starts while the repair runs stops it without touching the mesh",
			func = function()
				local list, byId = rowMesh(300)
				NR.State.Areas = function() return list end
				NR.State.Budget = function() return 0 end
				expect(NR.Start()).to.beTrue()
				NR.Tick()
				expect(NR.Running()).to.beTrue()
				NR.State.Busy = function() return true end

				local n = 0

				while NR.Running() and n < 200 do
					NR.Tick()
					n = n + 1
				end

				expect(NR.Running()).to.beFalse()
				expect(NR.Added()).to.equal(0)
				expect(#byId[1].connects).to.equal(0)
				expect(hook.GetTable().Think["NavMeshNG navrepair"]).to.beNil()
			end
		},
		{
			name = "a renewed mesh (Bridge.OnChanged) ends the run in progress (its areas are gone); the start planned after the map load stays planned",
			func = function()
				local list, byId = rowMesh(300)
				NR.State.Areas = function() return list end
				NR.State.Budget = function() return 0 end
				expect(NR.Start()).to.beTrue()
				NR.Tick()
				NavMeshNG.Bridge.RunListeners("test")
				expect(NR.Running()).to.beFalse()
				expect(hook.GetTable().Think["NavMeshNG navrepair"]).to.beNil()
				expect(NR.Added()).to.equal(0)
				expect(#byId[1].connects).to.equal(0)
				expect((NR.Start())).to.beTrue()
			end
		}
	}
})
