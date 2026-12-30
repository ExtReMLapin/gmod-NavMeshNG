-- THE DOORS NOBODY CAN OPEN BY HAND (lua/navmeshng/live/sv_navgate.lua; owner, 2026-12-30): one that is locked, or that a button alone opens. The mesh is there; it is red while the door is shut, and a ladder under a shut hatch leads
-- nowhere. GLuaTest format, server realm, one frame. The areas and the ladder are real, high over the map; the doors are tables.

local GT, NL, LO, NW
local undo, made = {}, {}
local column = 0
local Y, Z = 0, 9200
local gates, shut, free, told, later
local real = {} -- of GT.State, what the cases replace

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function area(x0, x1, z, y0, y1)
	local a = navmesh.CreateNavArea(Vector(x0, Y + (y0 or 0), z or Z), Vector(x1, Y + (y1 or 60), z or Z))
	made[#made + 1] = a

	return a
end

local function gate(id, x0, y0, z0, x1, y1, z1)
	y0, y1 = Y + y0, Y + y1

	return {id = id, solids = {{{1, 0, 0, x1}, {-1, 0, 0, -x0}, {0, 1, 0, y1}, {0, -1, 0, -y0}, {0, 0, 1, z1}, {0, 0, -1, -z0}, x0 = x0, y0 = y0, z0 = z0, x1 = x1, y1 = y1, z1 = z1}}}
end

local function red(list)
	local s = ""
	for _, a in ipairs(list) do s = s .. (a:IsBlocked() and "1" or "0") end

	return s
end

local function door(class, v)
	v = v or {}
	local e = {}
	function e.GetClass() return class end
	function e.GetName() return v.name or "" end
	function e.HasSpawnFlags(_, f) return bit.band(v.flags or 0, f) == f end
	function e.GetInternalVariable(_, key) return ({m_bLocked = v.locked == true})[key] end

	return e
end

return ({
	groupName = "NavMeshNG the doors nobody can open by hand: red while shut, and so the ladder under a hatch (server)",
	beforeEach = function()
		GT, NL, LO, NW = NavMeshNG.NavGate, NavMeshNG.Require("NavLadder"), NavMeshNG.NavLadderOff, NavMeshNG.NavWater
		column = column + 1
		Y, gates, shut, free, told, later = -13500 + column * 300, {}, {}, {}, {}, 0
		if not GT then return end

		stub(NW, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
		stub(LO, "S", {})
		stub(LO.State, "Changed", function(areas) table.Add(told, areas) end)
		stub(GT, "S", {})
		real.Gates, real.Look = GT.State.Gates, GT.State.Look
		stub(GT.State, "Gates", function() return gates end)
		stub(GT.State, "Look", function(t) return shut[t.id] ~= false, shut[t.id] == "moves" end)
		stub(GT.State, "Free", function(t) return free[t.id] == true end)
		stub(GT.State, "Busy", function() return false end)
		stub(GT.State, "Changed", function(areas) table.Add(told, areas) end)
		stub(GT.State, "Later", function() later = later + 1 end)
	end,
	afterEach = function()
		if GT then GT.Pause() GT.Listen(false) end
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo, made = {}, {}
	end,
	afterAll = function() if GT and NavMeshNG.ReadyInfo() then GT.Start() end end,
	cases = {
		{
			name = "who can open it: a locked one nobody; one that opens at use or at a touch anybody; one a trigger opens whoever comes near; one that a button alone opens, or nothing, nobody",
			func = function()
				stub(GT.State, "ByTouch", function(name) return name == "auto" end)
				local yes = {door("func_door", {flags = 256}), door("func_door_rotating", {flags = 1024}), door("func_door", {name = "auto"}), door("func_movelinear", {name = "auto"})}
				local no = {door("func_door", {flags = 256, locked = true}), door("func_door", {name = "auto", locked = true}), door("func_door", {name = "garage"}), door("func_door"), door("func_movelinear", {name = "gate", flags = 256})}
				for i, e in ipairs(yes) do expect(i .. tostring(GT.CanOpen(e))).to.equal(i .. "true") end
				for i, e in ipairs(no) do expect(i .. tostring(GT.CanOpen(e))).to.equal(i .. "false") end
			end
		},
		{
			name = "a sliding door that starts open (flag 1: garage_door of d2_coast_10, door_croom2_gate of d2_prison_07) stands at its second place: open there, shut at the first; a turning one is shut at its second angle",
			func = function()
				local function fake(class, id, at, ang, vars)
					local e = {IsValid = function() return true end}
					for name, v in pairs({GetClass = class, GetName = "", MapCreationID = id, CreatedByMap = true, IsSolid = true, IsMarkedForDeletion = false, GetParent = NULL, GetModel = "*" .. id, GetSolid = SOLID_BSP, GetModelScale = 1,
						OBBMins = Vector(-50, -4, 0), OBBMaxs = Vector(50, 4, 100)}) do e[name] = function() return v end end
					function e.GetPos() return e.at end
					function e.GetAngles() return e.ang end
					e.GetLocalPos, e.GetLocalAngles, e.at, e.ang = e.GetPos, e.GetAngles, at, ang
					function e.HasSpawnFlags(_, f) return bit.band(33, f) == f end
					function e.GetInternalVariable(_, k) return vars[k] end

					return e
				end

				local slide = fake("func_door", 1, Vector(0, 158, 0), Angle(0, 0, 0), {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(0, 158, 0)})
				local turn = fake("func_door_rotating", 2, Vector(500, 0, 0), Angle(0, 90, 0), {m_vecAngle1 = Vector(0, 90, 0), m_vecAngle2 = Vector(0, 0, 0)})
				stub(ents, "FindByClass", function(class) return class == "func_door" and {slide} or class == "func_door_rotating" and {turn} or {} end)
				stub(ents, "GetMapCreatedEntity", function(id) return id == 1 and slide or turn end)
				stub(NavMeshNG.NavBreak.State, "Brushes", function() return {} end)
				local list = real.Gates()
				expect(#list).to.equal(2)
				table.sort(list, function(a, b) return a.id < b.id end)
				expect(math.Round(list[1].solids[1].y0)).to.equal(-4)
				for _, t in ipairs(list) do expect(t.id .. tostring((real.Look(t)))).to.equal(t.id .. "false") end
				slide.at, turn.ang = Vector(0, 0, 0), Angle(0, 0, 0)
				for _, t in ipairs(list) do expect(t.id .. tostring((real.Look(t)))).to.equal(t.id .. "true") end

				-- the gates that slide are followed too, under both names
				local gate = {func_movelinear = 3, momentary_door = 4}
				stub(ents, "FindByClass", function(class) return gate[class] and {fake(class, gate[class], Vector(0, 0, 0), Angle(0, 0, 0), {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(0, 158, 0)})} or {} end)
				expect(#real.Gates()).to.equal(2)
			end
		},
		{
			name = "a garage door: the floor under it is red while it is shut, its links stay; it goes up, the red goes; it comes down again, the red is back; unlocked for good, no red",
			func = function()
				local list = {area(0, 100), area(100, 126), area(126, 226)}
				for i = 1, 2 do list[i]:ConnectTo(list[i + 1]) list[i + 1]:ConnectTo(list[i]) end
				gates = {gate(1, 109, 0, Z, 117, 60, Z + 110)}
				GT.Start()
				expect(red(list)).to.equal("010")
				expect(list[1]:IsConnected(list[2]) and list[2]:IsConnected(list[3])).to.beTrue()

				shut[1], told = false, {}
				GT.Look()
				expect(red(list)).to.equal("000")
				expect(table.HasValue(told, list[2])).to.beTrue()
				shut[1], told = true, {}
				GT.Look()
				expect(red(list)).to.equal("010")
				told = {}
				GT.Look()
				expect(#told).to.equal(0) -- nothing new, nobody is told
				free[1] = true
				GT.Look()
				expect(red(list)).to.equal("000")
			end
		},
		{
			name = "a door of two leaves that close from both sides (gm_lakeview, basementdoor): green once both are open, red as soon as one is shut, and red again each time it closes",
			func = function()
				local list = {area(0, 100, Z, 0, 104), area(100, 126, Z, 0, 104), area(126, 226, Z, 0, 104)}
				for i = 1, 2 do list[i]:ConnectTo(list[i + 1]) list[i + 1]:ConnectTo(list[i]) end
				gates = {gate(1, 109, 0, Z, 117, 52, Z + 110), gate(2, 109, 52, Z, 117, 104, Z + 110)}
				GT.Start()
				expect(red(list)).to.equal("010")

				for _ = 1, 2 do
					shut[1] = false
					GT.Look()
					expect(red(list)).to.equal("010")
					shut[2] = false
					GT.Look()
					expect(red(list)).to.equal("000")
					shut[1], shut[2], told = "moves", "moves", {}
					GT.Look()
					expect(red(list)).to.equal("010")
					expect(table.HasValue(told, list[2])).to.beTrue()
					shut[1], shut[2] = true, true
					GT.Look()
					expect(red(list)).to.equal("010")
				end

				expect(list[1]:IsConnected(list[2]) and list[2]:IsConnected(list[3])).to.beTrue()
			end
		},
		{
			name = "a save sees none of our red, and it is back after it, also when the save fails",
			func = function()
				local list = {area(0, 100), area(100, 126)}
				gates = {gate(1, 109, 0, Z, 117, 60, Z + 110)}
				GT.Start()
				local seen, mark
				NavMeshNG.NavHurt.Whole(function() seen, mark = red(list), list[2]:HasAttributes(NAV_MESH_BLOCKED_LUA) end)
				expect(seen).to.equal("00")
				expect(mark).to.beFalse()
				expect(red(list)).to.equal("01")
				expect((pcall(NavMeshNG.NavHurt.Whole, function() error("x") end))).to.beFalse()
				expect(red(list)).to.equal("01")
			end
		},
		{
			name = "a door and a wall one breaks over the same floor: red until both are open",
			func = function()
				local NB = NavMeshNG.NavBlocked
				local a = area(0, 60)
				expect(NB.Redden(a, "wall")).to.beTrue()
				expect(NB.Redden(a, "door")).to.beTrue()
				NB.Clear(a, "wall")
				expect(a:IsBlocked()).to.beTrue()
				NB.Clear(a, "door")
				expect(a:IsBlocked()).to.beFalse()
				expect(a:HasAttributes(NAV_MESH_BLOCKED_LUA)).to.beFalse()
			end
		},
		{
			name = "a locked hatch over a ladder (rp_downtown_v2, gencoimports_basementtrapdoor): the ladder leads nowhere; unlocked, it is a way again by itself, up and down; a save sees it whole",
			func = function()
				local low, high = area(0, 100, Z, -50, 50), area(110, 210, Z + 150, -50, 50)
				local st = NL.Make({{kind = "entity", x = 105, y = Y, nx = -1, ny = 0, width = 32, bottom = {80, Y, Z}, top = {130, Y, Z + 150}}})
				local lad = st.ladders[1]
				undo[#undo + 1] = function() if lad:IsValid() then lad:Remove() end end

				local function way()
					return tostring(IsValid(lad:GetTopForwardArea()) and lad:GetTopForwardArea():GetID() == high:GetID()) .. " " .. tostring(IsValid(lad:GetBottomArea()) and lad:GetBottomArea():GetID() == low:GetID())
				end

				expect(way()).to.equal("true true")
				gates = {gate(1, 62, -25, Z + 147, 120, 25, Z + 151), gate(2, 62, 200, Z + 147, 120, 250, Z + 151)}
				GT.Start()
				expect(way()).to.equal("false false")
				local seen
				NavMeshNG.NavHurt.Whole(function() seen = way() end)
				expect(seen).to.equal("true true")
				expect(way()).to.equal("false false")

				free[1], told = true, {}
				GT.Look()
				expect(way()).to.equal("true true")
				expect(table.HasValue(told, high) and table.HasValue(told, low)).to.beTrue()
				free[1] = false
				GT.Look()
				expect(way()).to.equal("false false")
				shut[1] = false
				GT.Look()
				expect(way()).to.equal("true true")
			end
		},
		{
			name = "a hatch is a door that lies (owner, 2026-12-30): shut, the way down through its hole is cut, one can walk on the floors above and below; a way down beside it stays; open, all is back; a save sees it whole",
			func = function()
				-- the floor above ends at x = 100, the hole goes from 100 to 160; the floor below lies under all of it
				local high, low = area(0, 100, Z + 150, 0, 60), area(60, 220, Z, 0, 60)
				local beside, under = area(0, 100, Z + 150, 60, 120), area(60, 220, Z, 60, 120)
				for _, p in ipairs({{high, low}, {beside, under}}) do p[1]:ConnectTo(p[2]) p[2]:ConnectTo(p[1]) end
				local function ways()
					local s = ""
					for _, p in ipairs({{high, low}, {low, high}, {beside, under}, {under, beside}}) do s = s .. (p[1]:IsConnected(p[2]) and "1" or "0") end

					return s
				end

				expect(ways()).to.equal("1111")
				gates = {gate(1, 100, 0, Z + 146, 160, 60, Z + 150)}
				GT.Start()
				expect(ways()).to.equal("0011")
				expect(red({high, low, beside, under})).to.equal("0000")
				local seen
				NavMeshNG.NavHurt.Whole(function() seen = ways() end)
				expect(seen).to.equal("1111")
				expect(ways()).to.equal("0011")
				shut[1], told = false, {}
				GT.Look()
				expect(ways()).to.equal("1111")
				expect(table.HasValue(told, high) and table.HasValue(told, low)).to.beTrue()
				shut[1] = true
				GT.Look()
				expect(ways()).to.equal("0011")
				GT.Pause()
				expect(ways()).to.equal("1111")
			end
		},
		{
			name = "a trapdoor under the feet (gm_homeofphobia; owner, 2026-12-30): shut, one walks over it and nothing goes down; open, it is red and one falls to the floor below, not back up; unlocked, the way down is there as it is for a ladder; a save sees nothing of it",
			func = function()
				local list = {area(0, 100), area(100, 160), area(160, 260)}
				local below, far = area(100, 160, Z - 71), area(100, 160, Z - 700, 100, 160)
				for i = 1, 2 do list[i]:ConnectTo(list[i + 1]) list[i + 1]:ConnectTo(list[i]) end

				local function ways()
					local s = ""
					for _, p in ipairs({{list[1], below}, {list[3], below}, {below, list[1]}, {below, list[3]}}) do s = s .. (p[1]:IsConnected(p[2]) and "1" or "0") end

					return red(list) .. " " .. s
				end

				gates = {gate(1, 100, 0, Z - 6, 160, 60, Z)}
				gates[1].floor = true
				GT.Start()
				expect(ways()).to.equal("000 0000")

				for _ = 1, 2 do
					shut[1], told = false, {}
					GT.Look()
					expect(ways()).to.equal("010 1100")
					expect(table.HasValue(told, list[1]) and table.HasValue(told, list[2]) and table.HasValue(told, below)).to.beTrue()
					local seen
					NavMeshNG.NavHurt.Whole(function() seen = ways() end)
					expect(seen).to.equal("000 0000")
					expect(ways()).to.equal("010 1100")
					shut[1] = true
					GT.Look()
					expect(ways()).to.equal("000 0000")
				end

				free[1] = true
				GT.Look()
				expect(ways()).to.equal("000 1100")
				expect(list[1]:IsConnected(list[2]) and list[2]:IsConnected(list[3])).to.beTrue()
				GT.Pause()
				expect(ways()).to.equal("000 0000")

				-- a link of the mesh that goes there too is not ours to take away
				list[1]:ConnectTo(below)
				shut[1], free[1] = false, false
				GT.Start()
				expect(ways()).to.equal("010 1100")
				GT.Pause()
				expect(ways()).to.equal("000 1000")
			end
		},
		{
			name = "a trapdoor over a pit nobody falls into alive: red once it is open, and no way down",
			func = function()
				local list = {area(0, 100), area(100, 160)}
				local pit = area(100, 160, Z - 700)
				list[1]:ConnectTo(list[2])
				list[2]:ConnectTo(list[1])
				gates = {gate(1, 100, 0, Z - 6, 160, 60, Z)}
				gates[1].floor = true
				shut[1] = false
				GT.Start()
				expect(red(list)).to.equal("01")
				expect(list[1]:IsConnected(pit)).to.beFalse()
			end
		},
		{
			name = "the generator keeps the top of a trapdoor apart: its cells, those over the gap round it too, have a kind of their own; the floor beside it, and one under it, do not",
			func = function()
				local NG = NavMeshNG.Require("NavGen")
				local cells = {{50, 30, Z}, {93, 30, Z}, {106, 30, Z}, {130, 30, Z}, {130, 30, Z - 71}, {80, 30, Z}, {130, 90, Z}}
				stub(NG, "CellXY", function(_, c) return cells[c][1], cells[c][2] end)
				local G = {count = #cells, zv = {}}
				for i, c in ipairs(cells) do G.zv[i] = c[3] end

				-- the floor of the room ends 8 u before the trapdoor
				local bare = {floor = function(x, _, z) return z > Z - 10 and (x < 92 or x > 168) and Z or z < Z - 60 and Z - 71 or nil end}
				local t = gate(7, 100, -Y, Z - 6, 160, 60 - Y, Z)
				expect(GT.Mark(G, bare, {t})).to.equal(3)
				local s = ""
				for i = 1, #cells do s = s .. (G.hurt[i] and G.noMerge[i] and "1" or "0") end
				expect(s).to.equal("0111000")
			end
		},
		{
			name = "which door is a floor while it is shut: one that lies, wide enough for a body, and that does not go up and down (a lift)",
			func = function()
				local flat, tall = gate(1, 0, 0, Z - 6, 60, 60, Z).solids, gate(2, 0, 0, Z, 60, 8, Z + 110).solids
				expect(GT.Carries(flat, Vector(0, 0, 0), Vector(0, 0, 0))).to.beTrue()
				expect(GT.Carries(flat, Vector(0, 0, 0), Vector(64, 0, 0))).to.beTrue()
				expect(GT.Carries(flat, Vector(0, 0, 0), Vector(0, 0, 300))).to.beFalse()
				expect(GT.Carries(tall, Vector(0, 0, 0), Vector(0, 0, 0))).to.beFalse()
				expect(GT.Carries(gate(3, 0, 0, Z - 6, 60, 20, Z).solids, Vector(0, 0, 0), Vector(0, 0, 0))).to.beFalse()
			end
		},
		{
			name = "a hatch that closes half of the hole leaves the way down; a flap that lies at the height of the belt (a counter, rp_downtown_v2) is in the way of who walks: red, as a door that stands",
			func = function()
				local high, low = area(0, 100, Z + 150, 0, 60), area(60, 220, Z, 0, 60)
				local counter = area(300, 330)
				high:ConnectTo(low)
				gates = {gate(1, 100, 0, Z + 146, 160, 25, Z + 150), gate(2, 300, 0, Z + 36, 330, 60, Z + 38)}
				GT.Start()
				expect(high:IsConnected(low)).to.beTrue()
				expect(red({high, low, counter})).to.equal("001")
			end
		},
		{
			name = "an input to one of them makes one look, that to another thing none; while one moves it is looked at again; no hook and no look on a map without such a door",
			func = function()
				GT.Start()
				expect(hook.GetTable().AcceptInput["navmeshng_navgate"] == nil).to.beTrue()
				expect(later).to.equal(0)

				gates = {gate(7, 109, 0, Z, 117, 60, Z + 110)}
				GT.Start()
				later = 0
				local function e(id) return {IsValid = function() return true end, MapCreationID = function() return id end} end
				local fn = hook.GetTable().AcceptInput["navmeshng_navgate"]
				expect(fn(e(8), "Open") == nil).to.beTrue()
				expect(later).to.equal(0)
				expect(fn(e(7), "Unlock") == nil).to.beTrue()
				expect(later).to.equal(1)
				-- it is not opened but taken away: the remover of the tool gun, a script (rp_city17transitblock_v6 has one that takes itself away)
				local gone = hook.GetTable().EntityRemoved["navmeshng_navgate"]
				later = 0
				expect(gone(e(8)) == nil).to.beTrue()
				expect(later).to.equal(0)
				expect(gone(e(7)) == nil).to.beTrue()
				expect(later).to.equal(1)
				-- it has not begun to move when it is looked at just after the order: again, for a second (rp_downtown_v2: the garage was open and red)
				later = 0
				GT.Look()
				expect(later).to.equal(1)
				local now = CurTime()
				stub(_G, "CurTime", function() return now + 2 end)
				later = 0
				GT.Look()
				expect(later).to.equal(0)
				shut[7] = "moves"
				GT.Look()
				expect(later).to.equal(1)
			end
		}
	}
})
