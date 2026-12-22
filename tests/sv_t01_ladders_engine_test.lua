-- T01 LADDERS, the nav ladders of the engine (2026-12-22): NL.Make on real areas made high above the map and removed at the end: two ladders side by side, the storey an end is joined to, a sloped area, the
-- carry of a replaced mesh. GLuaTest format, server realm, one frame. The path search over them needs frames: tests/jobs/t01_ladders_real_job.lua.

local NL, NC
local undo = {}
local Z = 9000
local X = -2000 -- Remove() of an area takes effect at the end of the frame: each case has its own place

local function area(x0, y0, x1, y1, z)
	local a = navmesh.CreateNavArea(Vector(X + x0, y0, z), Vector(X + x1, y1, z))
	undo[#undo + 1] = function() if IsValid(a) then a:Remove() end end

	return a
end

local function make(list, opt)
	local st = NL.Make(list, opt)
	undo[#undo + 1] = function()
		for _, l in ipairs(st.ladders) do
			if l:IsValid() then l:Remove() end
		end
	end

	return st
end

local function ladder(y, z0, z1)
	return {kind = "brush", x = X + 9105, y = y, nx = -1, ny = 0, width = 32, sx = X + 9087, sy = y, bottom = {X + 9080, y, z0}, top = {X + 9130, y, z1}}
end

local function ids(list)
	local t = {}

	for _, l in ipairs(list) do t[l:GetID()] = (t[l:GetID()] or 0) + 1 end

	return t
end

return ({
	groupName = "NavMeshNG nav ladders on real areas (T01, server)",
	beforeAll = function()
		NL, NC = NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavCarry")
	end,
	beforeEach = function() X = X + 700 end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "two ladders side by side between the same two areas: two nav ladders, each once in the up list of the low area and once in the down list of the high one",
			func = function()
				local low, high = area(9000, 9000, 9100, 9200, Z), area(9110, 9000, 9210, 9200, Z + 200)
				local st = make({ladder(9050, Z, Z + 200), ladder(9114, Z, Z + 200)})
				expect(st.made).to.equal(2)
				expect(st.oneWay).to.equal(0)

				local up, down = ids(low:GetLaddersAtSide(0)), ids(high:GetLaddersAtSide(1))

				for _, l in ipairs(st.ladders) do
					expect(up[l:GetID()]).to.equal(1)
					expect(down[l:GetID()]).to.equal(1)
					expect(l:GetBottomArea():GetID()).to.equal(low:GetID())
					expect(l:GetTopForwardArea():GetID()).to.equal(high:GetID())
				end

				expect(#low:GetLadders()).to.equal(2)
				expect(#high:GetLadders()).to.equal(2)
			end
		},
		{
			name = "two ladders 40 u apart between their own areas (a partition wall between two rooms): each is made",
			func = function()
				for _, y in ipairs({9000, 9042}) do
					area(9000, y, 9100, y + 38, Z)
					area(9110, y, 9210, y + 38, Z + 200)
				end

				local st = make({ladder(9020, Z, Z + 200), ladder(9060, Z, Z + 200)})
				expect(st.made).to.equal(2)
				expect(st.same).to.equal(0)
			end
		},
		{
			name = "a ladder brush of the map with no func_useableladder: the nav ladder on its face has its whole height (gm_construct: the engine left 0 u of 80, its lines started in the brush)",
			when = function() return #(NavMeshNG.Require("NavBsp").MapLadders() or {}) > 0 end,
			func = function()
				local list = NL.Find(NavMeshNG.Require("NavGen").TraceWorld(), {entities = {}})
				expect(#list > 0).to.beTrue()

				local l = list[1]
				local lad = NL.Create(Vector(l.x, l.y, l.top[3]), Vector(l.x, l.y, l.bottom[3]), l.width, Vector(l.nx, l.ny, 0))
				undo[#undo + 1] = function() lad:Remove() end
				expect(math.abs(lad:GetTop().z - l.top[3]) < 1).to.beTrue()
				expect(math.abs(lad:GetBottom().z - l.bottom[3]) < 1).to.beTrue()
				expect(lad:GetTop():Distance2D(Vector(l.x, l.y, 0)) <= 1.1).to.beTrue()
				expect(IsValid(lad:GetBottomArea()) or IsValid(lad:GetTopForwardArea())).to.beFalse()
			end
		},
		{
			name = "three storeys over each other and two ladders: each end is joined to the area of its own storey, never to the one 128 u over or under it",
			func = function()
				local west = {area(9000, 9000, 9100, 9100, Z), area(9000, 9000, 9100, 9100, Z + 128)}
				local east = {area(9110, 9000, 9210, 9100, Z + 128), area(9110, 9000, 9210, 9100, Z + 256)}
				local st = make({ladder(9050, Z, Z + 128), ladder(9050, Z + 128, Z + 256)})
				expect(st.made).to.equal(2)

				for i, l in ipairs(st.ladders) do
					expect(l:GetBottomArea():GetID()).to.equal(west[i]:GetID())
					expect(l:GetTopForwardArea():GetID()).to.equal(east[i]:GetID())
				end
			end
		},
		{
			name = "an end 41 u beside the nearest area, or 31 u over it, is joined to nothing: no nav ladder is made and none is left in the lists of the other area",
			func = function()
				local high = area(9110, 9000, 9210, 9100, Z + 200)
				area(9000, 9000, 9039, 9100, Z) -- the foot is at x = 9080
				local st = make({ladder(9050, Z, Z + 200)})
				expect(st.made).to.equal(0)
				expect(st.unjoined).to.equal(1)
				expect(#high:GetLadders()).to.equal(0)

				area(9000, 9000, 9100, 9100, Z - 31)
				expect(make({ladder(9050, Z, Z + 200)}).made).to.equal(0)
				area(9041, 9000, 9079, 9100, Z)
				expect(make({ladder(9050, Z, Z + 200)}).made).to.equal(1)
			end
		},
		{
			name = "both ends on one area (a ladder up a ledge the mesh has as one area) make no nav ladder from an area to itself",
			func = function()
				local a = area(9000, 9000, 9210, 9100, Z)
				local st = make({ladder(9050, Z, Z + 28)})
				expect(st.made).to.equal(0)
				expect(st.unjoined).to.equal(1)
				expect(#a:GetLadders()).to.equal(0)
			end
		},
		{
			name = "a short ladder at the low end of a slope whose CENTRE is higher than the middle of the ladder (the engine then files it as a way down only): it is counted, not reported as joined both ways",
			func = function()
				local low = area(9000, 9000, 9100, 9400, Z)
				low:SetCorner(2, Vector(X + 9100, 9400, Z + 160))
				low:SetCorner(3, Vector(X + 9000, 9400, Z + 160))
				area(9110, 9000, 9210, 9100, Z + 60)

				local l = ladder(9010, Z + 4, Z + 60)
				local st = make({l})
				expect(st.made).to.equal(1)
				expect(#low:GetLaddersAtSide(0)).to.equal(0)
				expect(st.oneWay).to.equal(1)
			end
		},
		{
			name = "the same list twice, as a second generation does (opt.have as NP's ladder pass gives it to the carry): the ladders of the replaced mesh are recognised, none is made again",
			func = function()
				local low, high = area(9000, 9000, 9100, 9200, Z), area(9110, 9000, 9210, 9200, Z + 200)
				local st = make({ladder(9050, Z, Z + 200), ladder(9114, Z, Z + 200)})
				local snap = NC.Take({low, high})
				expect(#snap.ladders).to.equal(2)

				local have = {}

				for i, l in ipairs(st.ladders) do have[i] = {top = l:GetTop(), bottom = l:GetBottom(), normal = l:GetNormal()} end

				local r = NC.GiveLadders(snap, {have = have})
				expect(r.made).to.equal(0)
				expect(r.skipped).to.equal(2)
				expect(#low:GetLadders()).to.equal(2)
			end
		},
		{
			name = "a ladder of the replaced mesh that the map does not have (a mapper's own) is made again on the new areas, joined both ways",
			func = function()
				local low, high = area(9000, 9000, 9100, 9200, Z), area(9110, 9000, 9210, 9200, Z + 200)
				local snap = {areas = {}, ladders = {{top = Vector(X + 9105, 9100, Z + 200), bottom = Vector(X + 9105, 9100, Z), width = 32, normal = Vector(-1, 0, 0), topAt = high:GetCenter(), bottomAt = low:GetCenter()}}}
				local r = NC.GiveLadders(snap, {have = {}})
				local lad = low:GetLadders()[1]
				undo[#undo + 1] = function() if lad and lad:IsValid() then lad:Remove() end end
				expect(r.made).to.equal(1)
				expect(r.unjoined).to.equal(0)
				expect(lad).to.exist()
				expect(ids(low:GetLaddersAtSide(0))[lad:GetID()]).to.equal(1)
				expect(ids(high:GetLaddersAtSide(1))[lad:GetID()]).to.equal(1)
				expect(lad:GetTopForwardArea():GetID()).to.equal(high:GetID())
				expect(lad:GetBottomArea():GetID()).to.equal(low:GetID())
			end
		}
	}
})
