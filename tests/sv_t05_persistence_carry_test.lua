-- PERSISTENCE, the carry-over (t05, 2026-12-22): what NavCarry.Take reads of a loaded mesh and what GiveAreas / GiveLadders put back on ours, on REAL engine areas and ladders (tests/sv_navcarry_test.lua
-- uses made-up ones). GLuaTest format, server realm, one frame. The live mesh is not touched.

local NC, NL
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function setCvar(name, value)
	local c = GetConVar(name)
	local was = c:GetString()
	undo[#undo + 1] = function() c:SetString(was) end
	c:SetString(tostring(value))
end

local function cleanUp()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- a place of its own for each case: an area the engine is asked to remove is still there until the end of the frame, and all the cases run in one frame
local column = 0

local function place()
	column = column + 1

	return Vector(0 + (column % 5) * 1400, -14000 + math.floor(column / 5) * 1400, 9000)
end

-- what the code under test makes in the engine is remembered (and removed at the end); navmesh.Reset is held back: the loaded map keeps its mesh
local made

local function watchEngine()
	made = {areas = {}, ladders = {}, resets = 0}
	local m = made
	local newArea, newLadder = navmesh.CreateNavArea, navmesh.CreateNavLadder

	undo[#undo + 1] = function()
		for _, l in ipairs(m.ladders) do if l:IsValid() then l:Remove() end end

		for _, a in ipairs(m.areas) do if a:IsValid() then a:Remove() end end
	end

	stub(navmesh, "Reset", function() m.resets = m.resets + 1 end)
	stub(navmesh, "CreateNavArea", function(...) local a = newArea(...) m.areas[#m.areas + 1] = a return a end)
	stub(navmesh, "CreateNavLadder", function(...) local l = newLadder(...) m.ladders[#m.ladders + 1] = l return l end)
	stub(NavMeshNG.Bridge, "Changed", function() end)
	stub(NavMeshNG.Require("NavBlocked"), "Ask", function() end)

	return m
end

local function idOf(a) return IsValid(a) and a:GetID() or 0 end

local function holds(list, lad)
	local n = 0

	for _, l in ipairs(list) do if l:GetID() == lad:GetID() then n = n + 1 end end

	return n
end


local function area(p, x0, x1, z, attr)
	local a = navmesh.CreateNavArea(p + Vector(x0, -50, z), p + Vector(x1, 50, z))
	a:SetAttributes(attr or 0)

	return a
end

-- the old mesh is gone when the ladders are given back: only what Take reads of it is made up here
local function oldArea(p, x0, x1, z, ladders)
	local a = {}
	local corners = {[0] = p + Vector(x0, -50, z), p + Vector(x1, -50, z), p + Vector(x1, 50, z), p + Vector(x0, 50, z)}
	function a.IsValid() return true end
	function a.GetPlace() return "" end
	function a.GetAttributes() return 0 end
	function a.GetCorner(_, k) return corners[k] end
	function a.GetCenter() return (corners[0] + corners[2]) / 2 end
	function a.GetLadders() return ladders end

	return a
end

local function oldMesh(p, foot, top)
	local ladder = {}
	local ladders = {ladder}
	local low, high = oldArea(p, foot[1], foot[2], 0, ladders), oldArea(p, top[1], top[2], 200, ladders)
	function ladder.GetID() return 1 end
	function ladder.GetTop() return p + Vector(0, 0, 200) end
	function ladder.GetBottom() return p + Vector(0, 0, 0) end
	function ladder.GetWidth() return 24 end
	function ladder.GetNormal() return Vector(-1, 0, 0) end
	function ladder.GetBottomArea() return low end
	function ladder.GetTopForwardArea() return high end
	function ladder.GetTopLeftArea() end
	function ladder.GetTopRightArea() end
	function ladder.GetTopBehindArea() end

	return {low, high}
end

return ({
	groupName = "t05 persistence: places, marks and ladders carried over a replacement, on engine areas",
	beforeEach = function() NC, NL = NavMeshNG.Require("NavCarry"), NavMeshNG.Require("NavLadder") end,
	afterEach = cleanUp,
	cases = {
		{
			name = "Take / GiveAreas on the engine: each mapper's mark and the place come back on the area at the same spot, the shape marks of the old area (crouch, jump, stairs, cliff) do not",
			func = function()
				watchEngine()
				local p = place()
				local shape = 1 + 2 + 4096 + 32768
				local old, new, marks = {}, {}, {128, 512, 64, 32, 16, 1024, 256, 2048}
				local names = {"Kitchen", "Bridge", "Roof", "House"} -- names the engine knows: SetPlace ignores any other

				for i, bits in ipairs(marks) do
					old[i] = area(p, i * 60, i * 60 + 50, 0, bits + shape)
					old[i]:SetPlace(names[i % 4 + 1])
					new[i] = area(p, i * 60 + 5, i * 60 + 45, 3)
				end

				local r = NC.GiveAreas(NC.Take(old), new)
				expect(r.places).to.equal(#marks)
				expect(r.marks).to.equal(#marks)

				for i, a in ipairs(new) do
					expect(a:GetAttributes()).to.equal(marks[i])
					expect(a:GetPlace()).to.equal(names[i % 4 + 1])
				end
			end
		},
		{
			name = "PRECISE and NO_JUMP are marks our generator puts by itself (navmeshng_navgen_attributes): those of OUR old mesh are not a mapper's, a new generation that finds the place wide and high must not get them back",
			func = function()
				watchEngine()
				local p = place()
				local NG = NavMeshNG.Require("NavGen")
				local ours = area(p, 0, 50, 0, NG.ATTR.PRECISE + NG.ATTR.NO_JUMP)
				local new = area(p, 0, 50, 0)
				NC.GiveAreas(NC.Take({ours}, true), {new})
				expect(new:GetAttributes()).to.equal(0)
			end
		},
		{
			name = "PRECISE and NO_JUMP of a mesh that is NOT ours are a person's: carried like the other marks, and the areas that had none of their own are told (the cache must not keep them)",
			func = function()
				watchEngine()
				local p = place()
				local old = {area(p, 0, 50, 0, 4 + 128), area(p, 60, 110, 0, 8), area(p, 120, 170, 0, 4 + 8), area(p, 180, 230, 0, 128)}
				local new = {area(p, 0, 50, 0), area(p, 60, 110, 0, 8), area(p, 120, 170, 0, 8), area(p, 180, 230, 0)}
				local r, added = NC.GiveAreas(NC.Take(old), new)
				expect(r.marks).to.equal(4)

				for i, want in ipairs({{4 + 128, 4}, {8, nil}, {4 + 8, 4}, {128, nil}}) do
					expect(new[i]:GetAttributes()).to.equal(want[1])
					expect(added[new[i]:GetID()]).to.equal(want[2])
				end
			end
		},
		{
			name = "a carried ladder is made with its width and its side, joined both ways to the area at each end and to no other; a second time it is not made again",
			func = function()
				local m, p = watchEngine(), place()
				local snap = NC.Take(oldMesh(p, {-100, -5}, {5, 100}))
				local low, high, beside = area(p, -100, -5, 0), area(p, 5, 100, 200), area(p, -160, -110, 200)
				local r = NC.GiveLadders(snap, {have = {}})
				expect(r.made).to.equal(1)
				expect(r.unjoined).to.equal(0)
				local lad = m.ladders[1]
				expect(lad:GetWidth()).to.equal(24)
				expect(lad:GetNormal()).to.equal(Vector(-1, 0, 0))
				expect(idOf(lad:GetBottomArea())).to.equal(low:GetID())
				expect(idOf(lad:GetTopForwardArea())).to.equal(high:GetID())
				expect(holds(low:GetLaddersAtSide(0), lad)).to.equal(1)
				expect(holds(high:GetLaddersAtSide(1), lad)).to.equal(1)
				expect(#beside:GetLadders()).to.equal(0)
				stub(navmesh, "GetAllNavAreas", function() return m.areas end)
				expect(NC.GiveLadders(snap).made).to.equal(0)
				expect(#m.ladders).to.equal(1)
			end
		},
		{
			name = "a carried ladder that lets off beside itself has its landing in the 'forward' slot, the one every path search follows",
			func = function()
				local m, p = watchEngine(), place()
				local snap = NC.Take(oldMesh(p, {-100, -5}, {-60, 60}))
				snap.ladders[1].topAt = p + Vector(0, 100, 200)
				local low = area(p, -100, -5, 0)
				local beside = navmesh.CreateNavArea(p + Vector(-60, 60, 200), p + Vector(60, 140, 200))
				NC.GiveLadders(snap, {have = {}})
				expect(#m.ladders).to.equal(1)
				expect(idOf(m.ladders[1]:GetBottomArea())).to.equal(low:GetID())
				expect(idOf(m.ladders[1]:GetTopForwardArea())).to.equal(beside:GetID())
			end
		},
		{
			name = "a carried ladder is joined to the areas at its ENDS: the old roof was one big area whose centre is 600 u away, ours is several, and the ladder leads to the one behind the wall",
			func = function()
				local m, p = watchEngine(), place()
				local snap = NC.Take(oldMesh(p, {-1000, -5}, {5, 1205}))
				local low, high = area(p, -100, -5, 0), area(p, 5, 100, 200)
				area(p, -600, -400, 0)
				area(p, 500, 700, 200)
				NC.GiveLadders(snap, {have = {}})
				expect(#m.ladders).to.equal(1)
				expect(idOf(m.ladders[1]:GetBottomArea())).to.equal(low:GetID())
				expect(idOf(m.ladders[1]:GetTopForwardArea())).to.equal(high:GetID())
			end
		},
		{
			name = "a carried ladder whose top has no floor in our mesh is counted as unjoined: the area found for it is the ground 150 u under, the engine refuses it, and the report must not say the ladder is joined at both ends",
			func = function()
				local m = watchEngine()
				local spawn = ents.FindByClass("info_player_start")[1]
				expect(IsValid(spawn)).to.beTrue()
				-- on the real ground: the engine looks for the floor under the point it is asked about
				local p = util.TraceLine({start = spawn:GetPos() + Vector(0, 0, 10), endpos = spawn:GetPos() - Vector(0, 0, 500), mask = MASK_SOLID_BRUSHONLY}).HitPos
				area(p, -100, -5, 0)
				area(p, 5, 100, 0)
				expect(IsValid(navmesh.GetNearestNavArea(p, false, 200, false, false))).to.beTrue()
				local top = p + Vector(0, 0, 150)
				local r = NC.GiveLadders({areas = {}, ladders = {{top = top, bottom = p, width = 24, normal = Vector(-1, 0, 0), topAt = top + Vector(50, 0, 0), bottomAt = p - Vector(50, 0, 0)}}}, {have = {}})

				local joined = 0

				for _, l in ipairs(m.ladders) do
					for _, get in ipairs({"GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}) do
						local high = l:IsValid() and l[get](l)

						if IsValid(high) then
							joined = joined + 1
							expect(math.abs(high:GetClosestPointOnArea(top).z - top.z) < 60).to.beTrue()
						end
					end
				end

				expect(joined).to.equal(0)
				expect(r.unjoined).to.equal(r.made)
			end
		},
		{
			name = "a carried ladder with none of our areas at either end is not made: no area would hold it, and the engine would keep and save it for ever",
			func = function()
				local m, p = watchEngine(), place()
				local snap = NC.Take(oldMesh(p, {-100, -5}, {5, 100}))
				expect(NC.GiveLadders(snap, {have = {}}).made).to.equal(0)
				expect(#m.ladders).to.equal(0)
			end
		},
		{
			name = "the ladders and the PRECISE marks of a mesh we made are not carried (they were the map's and the generator's, not a person's), its other marks are; all of any other mesh are: the map's own, a restored one",
			func = function()
				watchEngine()
				local NP, p = NavMeshNG.NavPrep, place()
				local old = oldMesh(p, {-100, -5}, {5, 100})
				old[1].GetAttributes = function() return 128 + 4 end
				stub(navmesh, "GetAllNavAreas", function() return old end)
				stub(navmesh, "GetNavAreaCount", function() return #old end)
				setCvar("navmeshng_navgen_carry", 1)

				-- the check is asked only when no boot flow ran (navmeshng_navboot 0)
				local source, ours
				stub(NP, "MeshSource", function() return source end)
				stub(NavMeshNG.NavSnap, "Verify", function() return {ours = ours} end)
				stub(NavMeshNG.NavBoot, "last", nil)

				for _, case in ipairs({{"generator", false, 0}, {"engine", true, 0}, {"engine", false, 1}, {"restore", true, 1}}) do
					source, ours = case[1], case[2]
					local snap = NP.TakeCarry({replace = true})
					expect(#snap.ladders).to.equal(case[3])
					expect(#snap.areas).to.equal(1)
					expect(snap.areas[1].marks).to.equal(case[3] == 1 and 128 + 4 or 128)
				end

				expect(NP.TakeCarry({})).to.beNil()
				expect(NP.TakeCarry({replace = true, carry = false})).to.beNil()
			end
		},
		{
			name = "BUG: a mesh our generator made, whose record is not here (its .nav was copied, or comes in an addon), is told by the grid of its corners: its own old NO_JUMP and PRECISE are not a person's (gm_lakeview: 23 false 'no jump')",
			func = function()
				local NP = NavMeshNG.NavPrep
				setCvar("navmeshng_navgen_carry", 1)
				stub(NP, "MeshSource", function() return "engine" end)
				stub(NavMeshNG.NavSnap, "Verify", function() return {ours = false} end)
				stub(NavMeshNG.NavBoot, "last", nil)

				-- 40 areas of 4 cells, a corner every `cell` u from `from`; one in four was moved off the grid, as the strips of a narrow door are
				local function marks(cell, from, moved)
					local list = {}

					for i = 1, 40 do
						local x = from + i * 4 * cell + (moved and i % 4 == 0 and 3.2 or 0)
						local a = oldArea(Vector(0, from + 50, 0), x, x + 4 * cell, 0, {})
						local corner = a.GetCorner
						function a.GetCorner(_, k) local p = corner(a, k) p.y = k < 2 and from or from + 4 * cell return p end
						function a.GetAttributes() return 128 + 4 + 8 end
						list[i] = a
					end

					stub(navmesh, "GetAllNavAreas", function() return list end)
					stub(navmesh, "GetNavAreaCount", function() return #list end)
					local snap = NP.TakeCarry({replace = true})
					expect(#snap.areas).to.equal(40)

					return snap.areas[1].marks
				end

				expect(marks(NP.FINE_CELL, -6.5 - 13 * 200)).to.equal(128)
				expect(marks(NP.FINE_CELL, -6.5 - 13 * 200, true)).to.equal(128)
				expect(marks(NP.COARSE_CELL, 13 + 26 * 70, true)).to.equal(128)
				-- the grid of the engine, and one a person drew by hand
				expect(marks(25, -2500)).to.equal(128 + 4 + 8)
				expect(marks(25, 0, true)).to.equal(128 + 4 + 8)
				expect(marks(17, 1001)).to.equal(128 + 4 + 8)
			end
		}
	}
})
