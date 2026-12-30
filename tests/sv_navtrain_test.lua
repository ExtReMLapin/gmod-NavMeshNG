-- THE WAY OF THE TRAINS THAT KILL (lua/navmeshng/live/sv_navtrain.lua; owner, 2026-12-30, rp_industrial17_v1: a train that passes now and then): its way has areas of its own that carry AVOID all the time; nobody follows
-- where the train is. A lift, a garage door or a tram on foot speed are made with the same entity: they are none.
-- GLuaTest format, server realm, one frame. The trains are tables, the areas real, high over the map.

local NT, NH
local undo, made = {}, {}
local column = 0

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function track(points, v)
	local list = {}
	for i, p in ipairs(points) do list[i] = {pos = p[1], teleport = p.teleport, speed = p.speed or 0} end

	return table.Merge({speed = 200, dmg = 0, hurt = 6000, passable = false, fixed = false, ways = {list}, boxes = {{Vector(-300, -48, -50), Vector(300, 48, 100)}}}, v or {})
end

local LEVEL = {{Vector(0, 0, 0)}, {Vector(2000, 0, 0)}}

local function meets(solids, x, y, z)
	for _, s in ipairs(solids) do if NH.Touches(s, x, y, z) then return true end end

	return false
end

return ({
	groupName = "NavMeshNG the way of the trains that kill: AVOID (server)",
	beforeEach = function()
		NT, NH = NavMeshNG.NavTrain, NavMeshNG.NavHurt
		column = column + 1
	end,
	afterEach = function()
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end

		undo, made = {}, {}
	end,
	cases = {
		{
			name = "which one is a train that kills: by its own damage or by a zone it carries, 150 u/s or more, along a way that is mostly level",
			func = function()
				local yes = {
					rp_industrial17 = track(LEVEL), d1_trainstation_06 = track(LEVEL, {speed = 500, dmg = 500, hurt = 0}), d1_canals_01 = track(LEVEL, {speed = 500, dmg = 100000, hurt = 260, passable = true}),
					fast_on_the_way = track({{Vector(0, 0, 0), speed = 700}, {Vector(2000, 0, 0)}}, {speed = 10})
				}
				local no = {
					lift = track({{Vector(0, 0, 0)}, {Vector(300, 0, 900)}}, {speed = 300, dmg = 500}), ep2_outland_11_lift = track({{Vector(0, 0, 0)}, {Vector(1476, 0, 572)}}, {speed = 60, dmg = 100}),
					garage_door = track({{Vector(0, 0, 0)}, {Vector(200, 0, 60)}}, {speed = 200, dmg = 100}), tram = track(LEVEL, {speed = 40, dmg = 10000}), harmless = track(LEVEL, {hurt = 0, dmg = 25}),
					passes_through = track(LEVEL, {hurt = 0, dmg = 1000, passable = true}), no_way = track({{Vector(0, 0, 0)}})
				}
				for k, t in pairs(yes) do expect(k .. tostring(NT.Kills(t))).to.equal(k .. "true") end
				for k, t in pairs(no) do expect(k .. tostring(NT.Kills(t))).to.equal(k .. "false") end
			end
		},
		{
			name = "its way: as wide as the train all along, not the platform beside it, also in a slanted part; the train sticks out at both ends",
			func = function()
				local s = NT.Way(track({{Vector(0, 0, 0)}, {Vector(2000, 0, 0)}, {Vector(3000, 1000, 0)}}))
				for _, p in ipairs({{-250, 0}, {0, 0}, {1000, 60}, {1000, -60}, {2500, 500}, {3150, 1150}}) do expect(p[1] .. tostring(meets(s, p[1], p[2], -40))).to.equal(p[1] .. "true") end
				for _, p in ipairs({{-400, 0}, {1000, 90}, {1000, -90}, {2500, 700}, {2700, 500}}) do expect(p[1] .. tostring(meets(s, p[1], p[2], -40))).to.equal(p[1] .. "false") end
				expect(meets(s, 1000, 0, 110)).to.beFalse() -- a bridge over it
				expect(meets(s, 1000, 0, -130)).to.beFalse() -- a tunnel under it
			end
		},
		{
			name = "no way between two points when the train is only put at the second one (path_track, flag 16); a train that never turns keeps its box",
			func = function()
				local s = NT.Way(track({{Vector(0, 0, 0)}, {Vector(1000, 0, 0)}, {Vector(1000, 5000, 0), teleport = true}, {Vector(3000, 5000, 0)}}))
				expect(meets(s, 1000, 2500, 0)).to.beFalse()
				expect(meets(s, 2000, 5000, 0)).to.beTrue()
				-- d2_coast_08: 2 837 u long along y, it goes along y
				s = NT.Way(track({{Vector(0, 0, 0)}, {Vector(0, 9000, 0)}}, {fixed = true, boxes = {{Vector(-60, -1400, -50), Vector(60, 1400, 100)}}}))
				expect(meets(s, 70, 4000, 0)).to.beTrue()
				expect(meets(s, 90, 4000, 0)).to.beFalse()
				expect(meets(s, 0, -1300, 0)).to.beTrue()
				-- and there its brush is a line of 3 u that stands for a train of 128: it is taken as wide and as high as a train
				s = NT.Way(track({{Vector(0, 0, 0)}, {Vector(0, 9000, 0)}}, {fixed = true, boxes = {{Vector(-1.5, -1400, -1.5), Vector(1.5, 1400, 1.5)}}}))
				expect(meets(s, 70, 4000, 20)).to.beTrue()
				expect(meets(s, -70, 4000, 20)).to.beTrue()
				expect(meets(s, 90, 4000, 0)).to.beFalse()
			end
		},
		{
			name = "the areas on its way carry AVOID all the time, not the platform; they are not said to hurt (the train is seldom there); no link is cut; a save sees no mark",
			func = function()
				local at = Vector(-9000 + column * 900, -14500, 9700)
				local list = {}
				for i, y in ipairs({-60, 80}) do
					list[i] = navmesh.CreateNavArea(at + Vector(400, y, 0), at + Vector(500, y + 120, 0))
					made[#made + 1] = list[i]
				end
				list[1]:ConnectTo(list[2])
				list[2]:ConnectTo(list[1])
				local t = track({{at}, {at + Vector(1000, 0, 0)}}, {key = "t"})
				stub(NavMeshNG.NavWater, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
				stub(NavMeshNG.NavWater.State, "Waters", function() return {} end)
				stub(NH, "S", NH.New())
				stub(NH.State, "Triggers", function() return {} end)
				stub(NH.State, "Changed", function() end)
				stub(NH.State, "Busy", function() return false end)
				stub(NT, "S", {})
				stub(NT.State, "Trains", function() return {t} end)
				local function marks() return tostring(list[1]:HasAttributes(NAV_MESH_AVOID)) .. " " .. tostring(list[2]:HasAttributes(NAV_MESH_AVOID)) end

				expect(#(NH.Solids() or {}) > 0).to.beTrue() -- so the generator cuts them out
				NH.Pass()
				expect(marks()).to.equal("true false")
				expect(list[1]:IsDamaging()).to.beFalse()
				expect(list[1]:IsConnected(list[2]) and list[2]:IsConnected(list[1])).to.beTrue()
				local seen
				NH.Whole(function() seen = marks() end)
				expect(seen).to.equal("false false")
				expect(marks()).to.equal("true false")
				NH.Pause()
				expect(marks()).to.equal("false false")
			end
		},
		{
			name = "read from the entities: the zone it carries, also held by something it carries; the way of its path_tracks, round a loop once, both branches",
			func = function()
				local function ent(class, v)
					local e = {v = v}
					function e.GetClass() return class end
					function e.GetName() return v.name or "" end
					function e.GetPos() return v.pos or Vector(0, 0, 0) end
					function e.GetAngles() return Angle(0, 0, 0) end
					function e.EntIndex() return v.i or 1 end
					function e.OBBMins() return v.mins or Vector(-8, -8, -8) end
					function e.OBBMaxs() return v.maxs or Vector(8, 8, 8) end
					function e.GetChildren() return v.children or {} end
					function e.HasSpawnFlags(_, f) return bit.band(v.flags or 0, f) == f end
					function e.GetInternalVariable(_, k) return (v.keys or {})[k] end
					function e.GetKeyValues() return v.keys or {} end
					function e.WorldToLocal(_, p) return p - e.GetPos() end

					return e
				end

				local hurt = ent("trigger_hurt", {pos = Vector(100, 0, 0), mins = Vector(-300, -48, -40), maxs = Vector(300, 48, 60), keys = {m_flDamage = 6000}})
				local prop = ent("prop_dynamic", {pos = Vector(0, 0, 0), children = {hurt}})
				local train = ent("func_tracktrain", {i = 9, children = {prop}, flags = 512, keys = {m_maxSpeed = 200, m_flBlockDamage = 0, m_height = 4, target = "a"}})
				local tracks = {
					ent("path_track", {name = "a", pos = Vector(0, 0, 0), keys = {target = "b"}}), ent("path_track", {name = "b", pos = Vector(2000, 0, 0), keys = {target = "c", altpath = "d"}}),
					ent("path_track", {name = "c", pos = Vector(2000, 2000, 0), flags = 16, keys = {target = "a"}}), ent("path_track", {name = "d", pos = Vector(4000, 0, 0), keys = {}})
				}
				local t = NT.Read(train, tracks)
				expect(t.hurt).to.equal(6000)
				expect(t.speed).to.equal(200)
				expect(NT.Kills(t)).to.beTrue()
				local s = NT.Way(t)
				expect(meets(s, 1000, 0, 0)).to.beTrue()
				expect(meets(s, 3000, 0, 0)).to.beTrue()
				expect(meets(s, 2000, 1000, 0)).to.beFalse() -- put there
				expect(meets(s, 1000, 1000, 0)).to.beTrue() -- back to the start
			end
		}
	}
})
