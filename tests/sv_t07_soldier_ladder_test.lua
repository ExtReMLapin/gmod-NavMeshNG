-- T07 (2026-12-22): the nav ladders this addon makes, used by the REAL soldier's ladder code (GSOL.Ladder: the climb, its cost, its own pass). Merged mount: see sv_t07_soldier_bridge_test.lua.
-- The areas and ladders are made high above the map and removed at the end. GLuaTest format, server realm, one frame. The real maps: tests/jobs/t07_soldier_job.lua.

local real = GSOL ~= nil and GSOL.NavObstacle ~= nil and GSOL.Ladder ~= nil and NavMeshNG.Host ~= nil -- the real addon, not a stand-in: without it these cases are skipped
local undo = {}

local function stub(tbl, key, value)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = value
end

local function undoAll()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

local function needsSoldier(cases)
	for _, c in ipairs(cases) do
		if not real and not c.alone then c.skip = true end
	end

	return cases
end

local Z = 11000 -- not the place of sv_navladder_test.lua: an area removed by a test of the same run is there until the next frame

-- two areas 200 u apart in height and the ladder between them, as NL.Find gives it. y: a place of its own for each case (the engine takes a removed area away in the next frame only)
local function scene(y)
	local low, high = navmesh.CreateNavArea(Vector(9000, y, Z), Vector(9100, y + 100, Z)), navmesh.CreateNavArea(Vector(9110, y, Z + 200), Vector(9210, y + 100, Z + 200))
	undo[#undo + 1] = function()
		low:Remove()
		high:Remove()
	end

	return {kind = "brush", x = 9105, y = y + 50, nx = -1, ny = 0, width = 32, bottom = {9080, y + 50, Z}, top = {9165, y + 40, Z + 200}}, low
end

local function gone(list)
	undo[#undo + 1] = function() for _, l in ipairs(list) do if l:IsValid() then l:Remove() end end end
end

return ({
	groupName = "NavMeshNG beside the real soldier addon: his climb on our ladders (T07, server)",
	afterEach = undoAll,
	cases = needsSoldier({
		{
			name = "a ladder we make is one the soldier climbs: his route ends on our landing, his cost accepts it, and he has no link to add",
			func = function()
				local L, NL = GSOL.Ladder, NavMeshNG.Require("NavLadder")
				stub(L, "landing", {})
				L.LinkAll() -- those of the map's own mesh

				local st = NL.Make({(scene(9000))})
				gone(st.ladders)
				expect(st.made).to.equal(1)

				local up, down = L.Route(st.ladders[1], "up"), L.Route(st.ladders[1], "down")
				expect(up[#up]:Distance(Vector(9165, 9040, Z + 200)) < 1).to.beTrue()
				expect(down[1]:Distance(Vector(9165, 9040, Z + 200)) < 1).to.beTrue()
				expect(down[#down]:Distance(Vector(9087, 9050, Z)) < 2).to.beTrue() -- in front of the ladder, at its foot
				expect(L.Cost(st.ladders[1]) > 0).to.beTrue()
				GSOL.Nav.Changed("t07")
				expect(L.LinkAll()).to.equal(0)
			end
		},
		{
			name = "the end of a build does not run the soldier's own ladder pass (each ladder would be there twice); with navmeshng_navgen_ladders 0 it runs, once",
			func = function()
				local NP, passes = NavMeshNG.NavPrep, 0
				local cv = GetConVar("navmeshng_navgen_ladders")
				local was = cv:GetString()
				undo[#undo + 1] = function() cv:SetString(was) end
				stub(GSOL.Ladder, "BuildNavLadders", function() passes = passes + 1 return 0 end)
				stub(NP, "Generate", function() error("the generator must not run in this test") end)
				stub(NP, "OnGenerated", nil)
				stub(NavMeshNG.NavWave, "OnGenerated", function() end)
				stub(NP, "last", NP.last)
				stub(GSOL.NavFallback, "builtFor", GSOL.NavFallback.builtFor)
				stub(GSOL.NavFallback, "lastBuild", GSOL.NavFallback.lastBuild)

				local function build()
					expect(NP.Start({cell = 26}, function() end)).to.beTrue()
					NP.finishJob({areas = 3, seconds = 0.5, ladders = {made = 2}}, nil)
				end

				cv:SetString("1")
				build()
				expect(passes).to.equal(0)
				expect(GSOL.NavFallback.lastBuild.ladders).to.equal(2)
				cv:SetString("0")
				build()
				expect(passes).to.equal(1)
			end
		},
		{
			name = "a carried ladder does not take the landing of a ladder of the old mesh that had its number (the engine numbers the ladders again after a reset): the climb ends at its own top",
			func = function()
				local L, NL, NC = GSOL.Ladder, NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavCarry")
				local l, low = scene(10000)
				stub(L, "landing", {})

				local probe = NL.Create(Vector(12000, 12000, Z + 100), Vector(12000, 12000, Z), 32, Vector(1, 0, 0))
				local id = probe:GetID()
				probe:Remove()

				for i = 1, 4 do L.landing[id + i] = Vector(-3000, -3000, 0) end -- what the soldier's pass left for the ladders that are gone

				NC.GiveLadders({areas = {}, ladders = {{top = Vector(l.x, l.y, Z + 200), bottom = Vector(l.x, l.y, Z), width = 32, normal = Vector(-1, 0, 0), topAt = Vector(9160, 10050, Z + 200), bottomAt = Vector(9050, 10050, Z)}}}, {have = {}})

				local list = low:GetLadders()
				gone(list)
				expect(#list).to.equal(1)
				expect(list[1]:GetID() > id).to.beTrue()

				local route = L.Route(list[1], "up")
				expect(route[#route]:Distance(Vector(l.x, l.y, Z + 200)) < 100).to.beTrue()
			end
		}
	})
})
