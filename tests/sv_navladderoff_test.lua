-- THE LADDERS THAT ARE NONE, AND THOSE THE MAP TURNS ON AND OFF (lua/navmeshng/navgen/sv_navladder.lua, lua/navmeshng/live/sv_navladderoff.lua; owner, 2026-12-30). A func_useableladder with the spawnflag 1
-- only tells the map that somebody touched it (the seat of the crane, d2_coast_04): nobody ever gets on it. One with StartDisabled is a real ladder the scenario turns on: it has its nav ladder, that leads nowhere while it is off.
-- GLuaTest format, server realm, one frame. The entities are real, the areas are real engine areas high over the map.

local LO, NL, NW
local undo = {}
local made, told

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function entity(class, keys)
	local e = ents.Create(class)
	-- it goes at the end of the frame: the files after this one count the ladders of the map
	undo[#undo + 1] = function() if IsValid(e) then e:RemoveSpawnFlags(1) e:Remove() end end

	for k, v in pairs(keys) do e:SetKeyValue(k, v) end

	e:Spawn()

	return e
end

local function vec(x, y, z) return string.format("%f %f %f", x, y, z) end

-- a real func_useableladder whose line goes from z0 to z1 at x, y
local function ladder(x, y, z0, z1, keys)
	return entity("func_useableladder", table.Merge({point0 = vec(x, y, z0), point1 = vec(x, y, z1), origin = vec(x, y, (z0 + z1) / 2)}, keys or {}))
end

-- the map has these ladders and no other
local function mapHas(list, dismounts)
	local real = ents.FindByClass

	stub(ents, "FindByClass", function(class)
		if class == "func_useableladder" then return list end
		if class == "info_ladder_dismount" then return dismounts or {} end

		return real(class)
	end)
end

local Z = 9000
local column = 0 -- a case has its own place: what the one before made goes at the end of the frame
local Y

-- two floors 200 u apart and the nav ladder between them, its line 18 u in front of it
local function floors(x)
	local low, high = navmesh.CreateNavArea(Vector(x, Y - 50, Z), Vector(x + 100, Y + 50, Z)), navmesh.CreateNavArea(Vector(x + 110, Y - 50, Z + 200), Vector(x + 210, Y + 50, Z + 200))
	made[#made + 1], made[#made + 2] = low, high
	local st = NL.Make({{kind = "entity", x = x + 105, y = Y, nx = -1, ny = 0, width = 32, bottom = {x + 80, Y, Z}, top = {x + 130, Y, Z + 200}}})
	expect(st.made).to.equal(1)
	undo[#undo + 1] = function() if st.ladders[1]:IsValid() then st.ladders[1]:Remove() end end

	return st.ladders[1], low, high, x + 87
end

local function leads(lad, low, high)
	return IsValid(lad:GetBottomArea()) and lad:GetBottomArea():GetID() == low:GetID() and IsValid(lad:GetTopForwardArea()) and lad:GetTopForwardArea():GetID() == high:GetID()
end

local function nowhere(lad)
	return not (IsValid(lad:GetBottomArea()) or IsValid(lad:GetTopForwardArea()) or IsValid(lad:GetTopLeftArea()) or IsValid(lad:GetTopRightArea()) or IsValid(lad:GetTopBehindArea()))
end

return ({
	groupName = "NavMeshNG ladders that are none, ladders turned on and off",
	beforeEach = function()
		LO, NL, NW = NavMeshNG.NavLadderOff, NavMeshNG.Require("NavLadder"), NavMeshNG.NavWater
		made, told = {}, {}
		column = column + 1
		Y = -12000 + column * 1000
		stub(NavMeshNG, "ReadyInfo", function() return {} end)
		stub(NW, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})

		if LO then
			stub(LO, "S", {})
			stub(LO.State, "asked", nil) -- the inputs of the cases before are of this frame too
			stub(LO.State, "Changed", function(areas) table.Add(told, areas) end)
		end
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end

		undo = {}
	end,
	cases = {
		{
			name = "a func_useableladder with the spawnflag 1 (the seat of the crane, d2_coast_04) is no ladder: no record, counted apart; the same without the flag, or turned off, is one",
			func = function()
				local W = {
					below = function(x) return x > 250 and 200 or 0, true end,
					floor = function(x) return x > 250 and 200 or 0 end,
					fits = function() return true end,
					sweep = function() return true end
				}
				stub(util, "TraceLine", function(t)
					local d = t.endpos - t.start

					return {Hit = d.x > 0, StartSolid = false, Fraction = 18 / 80, HitPos = t.endpos}
				end)

				local function find(keys)
					local e = ladder(232, 290, 0, 200, keys)
					mapHas({e})
					local list, st = NL.Find(W, {boxes = {}})

					return #list, st
				end

				expect((find({}))).to.equal(1)
				expect((find({StartDisabled = "1"}))).to.equal(1)
				local n, st = find({spawnflags = "1"})
				expect(n).to.equal(0)
				expect(st.fake).to.equal(1)
				expect(st.entities).to.equal(0)
				expect(st.refused).to.equal(0)
			end
		},
		{
			name = "the rooms take no fake ladder for a way either",
			func = function()
				local real, fake = ladder(232, 290, 9000, 9200), ladder(532, 290, 9000, 9200, {spawnflags = "1"})
				expect(#NavMeshNG.RoomScan.Ladders({real}, {})).to.equal(1)
				expect(#NavMeshNG.RoomScan.Ladders({fake}, {})).to.equal(0)
			end
		},
		{
			name = "a ladder that is off and fixed to a sliding door (the lower ladder of the crane, d2_coast_04, d1_canals_13) is read where the open door holds it; turned on, where it is",
			func = function()
				local door = entity("func_door", {origin = vec(9000, 9000, 9300), movedir = "90 0 0", model = "*1", spawnflags = "8"})
				door:SetSaveValue("m_vecPosition2", Vector(9000, 9000, 9212))
				local e = ladder(9020, 9000, 9100, 9330, {StartDisabled = "1"})
				e:SetParent(door)
				local c = NL.FromEntity(e)
				expect(math.Round(c.z0)).to.equal(9012)
				expect(math.Round(c.z1)).to.equal(9242)
				expect(math.Round(c.sx)).to.equal(9020)
				e:Input("Enable")
				c = NL.FromEntity(e)
				expect(math.Round(c.z0)).to.equal(9100)
				expect(math.Round(c.z1)).to.equal(9330)
			end
		},
		{
			name = "off: the nav ladder leads nowhere, the areas still know it; on again: both ends are back; the other ladders are left alone, a ladder with no entity too",
			func = function()
				local lad, low, high, x = floors(9000)
				local other, low2, high2, x2 = floors(9500)
				local alone, low3, high3 = floors(10000)
				local e = ladder(x, Y, Z, Z + 200, {StartDisabled = "1"})
				mapHas({e, ladder(x2, Y, Z, Z + 200)})
				LO.Refresh()
				expect(nowhere(lad)).to.beTrue()
				expect(#low:GetLadders()).to.equal(1)
				expect(#high:GetLadders()).to.equal(1)
				expect(leads(other, low2, high2)).to.beTrue()
				expect(leads(alone, low3, high3)).to.beTrue()
				LO.Refresh() -- a second look changes nothing
				expect(nowhere(lad)).to.beTrue()

				e:Input("Enable")
				LO.Refresh()
				expect(leads(lad, low, high)).to.beTrue()
				expect(#LO.S).to.equal(0)
				expect(#low:GetLaddersAtSide(0)).to.equal(1)
				expect(#high:GetLaddersAtSide(1)).to.equal(1)
			end
		},
		{
			name = "of two ladders at the same place the one that is on counts (a map that changes one for the other)",
			func = function()
				local lad, low, high, x = floors(9000)
				mapHas({ladder(x, Y, Z, Z + 200, {StartDisabled = "1"}), ladder(x, Y, Z, Z + 200)})
				LO.Refresh()
				expect(leads(lad, low, high)).to.beTrue()
			end
		},
		{
			name = "a ladder that is off does not turn off the one beside it, nor the one on the floor above",
			func = function()
				local lad, low, high, x = floors(9000)
				mapHas({ladder(x, Y + 60, Z, Z + 200, {StartDisabled = "1"}), ladder(x, Y, Z + 210, Z + 400, {StartDisabled = "1"})})
				LO.Refresh()
				expect(leads(lad, low, high)).to.beTrue()
			end
		},
		{
			name = "live: the inputs Enable and Disable of the map are heard, looked at once in the next frame, and stay the map's own; other inputs and other entities are not",
			func = function()
				local lad, low, high, x = floors(9000)
				local e = ladder(x, Y, Z, Z + 200)
				mapHas({e})
				local later = {}
				stub(timer, "Simple", function(_, fn) later[#later + 1] = fn end)
				local function frame() local list = later later = {} for _, fn in ipairs(list) do fn() end return #list end

				e:Input("Disable")
				e:Input("Enable")
				e:Input("disable")
				expect(leads(lad, low, high)).to.beTrue()
				expect(frame()).to.equal(1)
				expect(nowhere(lad)).to.beTrue()
				expect(table.HasValue(told, low) and table.HasValue(told, high)).to.beTrue()

				e:Input("Enable")
				expect(frame()).to.equal(1)
				expect(leads(lad, low, high)).to.beTrue()

				e:Input("FireUser1")
				hook.GetTable()["AcceptInput"]["navmeshng_navladderoff"](game.GetWorld(), "Enable")
				expect(frame()).to.equal(0)

				-- no mesh, or one that is being renewed: MeshReady looks
				stub(NavMeshNG, "ReadyInfo", function() return nil end)
				e:Input("Disable")
				frame()
				expect(leads(lad, low, high)).to.beTrue()
			end
		},
		{
			name = "navmesh.Save by anybody writes the ladder whole, and it is off again after, also when the save raises",
			func = function()
				local lad, low, high, x = floors(9000)
				mapHas({ladder(x, Y, Z, Z + 200, {StartDisabled = "1"})})
				LO.Refresh()
				local during
				stub(NavMeshNG.Detour.Original, "Save", function() during = leads(lad, low, high) end)
				navmesh.Save()
				expect(during).to.beTrue()
				expect(nowhere(lad)).to.beTrue()
				expect(pcall(NavMeshNG.NavHurt.Whole, function() error("no disk") end)).to.beFalse()
				expect(nowhere(lad)).to.beTrue()
			end
		},
		{
			name = "with the moving water over its foot: the way down comes back only when the water has gone, the ladder only when it is on",
			func = function()
				local lad, low, high, x = floors(9000)
				local e = ladder(x, Y, Z, Z + 200, {StartDisabled = "1"})
				local wet = true
				mapHas({e})
				stub(NW.State, "Areas", function() return {low, high} end)
				stub(NW.State, "Waters", function() return {{x0 = -20000, y0 = -20000, x1 = 20000, y1 = 20000, key = "w"}} end)
				stub(NW.State, "Deep", function(a) return wet and a:GetID() == low:GetID() end)
				stub(NW.State, "Changed", function() end)
				NW.Pass()
				expect(#high:GetLadders()).to.equal(0)
				LO.Refresh()
				expect(nowhere(lad)).to.beTrue()

				e:Input("Enable")
				LO.Refresh()
				expect(leads(lad, low, high)).to.beTrue()
				expect(#low:GetLadders()).to.equal(1)
				expect(#high:GetLadders()).to.equal(0) -- still nobody goes down

				wet = false
				NW.Pass()
				expect(#high:GetLadders()).to.equal(1)
				expect(leads(lad, low, high)).to.beTrue()
			end
		},
		{
			name = "looked at when a mesh is ready and after a map cleanup, given back when a generation starts; navmeshng_navgen_ladders 0: nothing is followed",
			func = function()
				local lad, low, high, x = floors(9000)
				mapHas({ladder(x, Y, Z, Z + 200, {StartDisabled = "1"})})
				local hooks, ID = hook.GetTable(), "navmeshng_navladderoff"
				hooks["NavMeshNG_MeshReady"][ID]({source = "generated"})
				expect(nowhere(lad)).to.beTrue()
				hooks["NavMeshNG_GenerationStarted"][ID]({})
				expect(leads(lad, low, high)).to.beTrue()
				local look
				stub(NavMeshNG.Fault, "SafeTimer", function(_, _, _, fn) look = fn end)
				hooks["PostCleanupMap"][ID]()
				look()
				expect(nowhere(lad)).to.beTrue()
				stub(NL, "Wanted", function() return false end)
				hooks["PostCleanupMap"][ID]()
				look()
				expect(leads(lad, low, high)).to.beTrue()
			end
		},
		{
			name = "a nav ladder that is gone, or whose number is another's now, is left alone",
			func = function()
				local lad, _, _, x = floors(9000)
				mapHas({ladder(x, Y, Z, Z + 200, {StartDisabled = "1"})})
				LO.Refresh()
				expect(#LO.S).to.equal(1)
				LO.S[1].top = LO.S[1].top + Vector(0, 0, 50)
				LO.Lift()
				expect(nowhere(lad)).to.beTrue()
				expect(#LO.S).to.equal(0)
			end
		}
	}
})
