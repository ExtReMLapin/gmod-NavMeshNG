-- NAVOBSTACLE (2026-12-22): what the generator treats as a wall besides the map itself, decided by this addon alone (lua/navmeshng/navgen/sv_navobstacle.lua): locked doors, func_brush / func_wall,
-- breakables, panes of glass, and the props the MAP fixed in place. Before, only the soldier addon knew, and without it the generator saw none of them (103 of 5 244 links of rp_downtown_v4c_v2 crossed a
-- pane or a func_wall_toggle). GLuaTest format, server realm, one frame. The rule is tested on made-up entities, the traces of NG.TraceWorld on real ones made in the sky and removed at the end. The real
-- maps (links crossed, pieces, doors) are in tests/jobs/navobstacle_job.lua.

local NO, B, NG
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- an entity as the rule reads it; v = what differs from a plain solid entity of the map
local function fake(class, v)
	v = v or {}
	local e = {}

	function e.IsValid() return v.valid ~= false end
	function e.GetClass() return class end
	function e.GetName() return v.name or "" end
	function e.Health() return v.health or 10 end
	function e.GetSolid() return v.solid or SOLID_VPHYSICS end
	function e.GetCollisionGroup() return v.group or COLLISION_GROUP_NONE end
	function e.GetParent() return v.parent or NULL end
	function e.CreatedByMap() return v.map ~= false end
	function e.OBBMins() return v.lo or Vector(-20, -20, 0) end
	function e.OBBMaxs() return v.hi or Vector(20, 20, 40) end
	function e.GetUp() return v.up or Vector(0, 0, 1) end
	function e.HasSpawnFlags(_, f) return bit.band(v.flags or 0, f) == f end
	function e.GetInternalVariable(_, key) return ({m_bLocked = v.locked or false, m_Material = v.material or 0, m_takedamage = v.takedamage or 2})[key] end

	function e.GetPhysicsObject()
		return {IsValid = function() return v.phys ~= false end, IsMotionEnabled = function() return v.motion ~= false end}
	end

	return e
end

-- a real entity in the sky over the map, and the point of the floor it stands on
local function sky()
	local spawn = ents.FindByClass("info_player_start")[1]
	local from = spawn and spawn:GetPos() or Vector(0, 0, 0)
	local up = util.TraceLine({start = from + Vector(0, 0, 40), endpos = from + Vector(0, 0, 16000), mask = MASK_SOLID_BRUSHONLY})

	return LerpVector(0.5, from, up.HitPos)
end

local function make(class, model, pos, spawn)
	local e = ents.Create(class)
	undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
	e:SetModel(model)
	e:SetPos(pos)

	if spawn then spawn(e) end

	e:Spawn()
	e:Activate()

	return e
end

local CRATE = "models/props_junk/wood_crate001a.mdl"

return ({
	groupName = "NavMeshNG obstacles of the generator, without the soldier addon (server)",
	beforeEach = function()
		undo = {}
		B, NG = NavMeshNG.Bridge, NavMeshNG.Require("NavGen")
		NO = NavMeshNG.Require("NavObstacle")
		stub(NavMeshNG, "Host", nil)
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end
	end,
	cases = {
		{
			name = "the doors: none is a wall, locked or not: a lock is a state, somebody may open it (owner, 2026-12-29)",
			func = function()
				expect(NO.KindOf(fake("func_door", {locked = true}))).to.equal(nil)
				expect(NO.KindOf(fake("func_door_rotating", {locked = true}))).to.equal(nil)
				expect(NO.KindOf(fake("func_door"))).to.equal(nil)
				expect(NO.KindOf(fake("func_door_rotating"))).to.equal(nil)
				expect(NO.KindOf(fake("prop_door_rotating"))).to.equal(nil)
				expect(NO.KindOf(fake("prop_door_rotating", {locked = true}))).to.equal(nil)
			end
		},
		{
			name = "where a door is when it is shut and when it is open: a sliding one that starts open stands at its second place, a turning one has its two angles swapped (measured, d2_coast_10, d2_prison_07); a momentary_door is a func_movelinear; nil for what is no door",
			func = function()
				local function places(class, vars, flags)
					local pos, turned, open, openAng = NO.DoorPlaces({
						GetClass = function() return class end, GetLocalPos = function() return Vector(9, 9, 9) end, GetLocalAngles = function() return Angle(0, 5, 0) end,
						HasSpawnFlags = function(_, f) return bit.band(flags or 0, f) == f end, GetInternalVariable = function(_, k) return vars[k] end
					})

					return pos and string.format("%d %d > %d %d", pos.x, turned.y, open.x, openAng.y)
				end

				local slide, turn = {m_vecPosition1 = Vector(1, 0, 0), m_vecPosition2 = Vector(2, 0, 0)}, {m_vecAngle1 = Vector(0, 10, 0), m_vecAngle2 = Angle(0, 20, 0), m_vecPosition1 = Vector(1, 0, 0), m_vecPosition2 = Vector(2, 0, 0)}

				for _, class in ipairs({"func_door", "func_movelinear", "momentary_door"}) do
					for _, flags in ipairs({0, 1, 33}) do expect(places(class, slide, flags)).to.equal("1 5 > 2 5") end
				end

				expect(places("func_door_rotating", turn)).to.equal("9 10 > 9 20")
				expect(places("func_door_rotating", turn, 1)).to.equal("9 20 > 9 10")
				expect(places("prop_door_rotating", {m_angRotationClosed = Vector(0, 90, 0), m_angRotationOpenForward = Vector(0, 0, 0)}, 1)).to.equal("9 90 > 9 0")
				expect(places("func_tracktrain", slide)).to.equal(nil)
				expect(places("func_door", {})).to.equal(nil)

				for _, class in ipairs(NO.DOORS) do expect(NO.DOORS[class]).to.beTrue() end
				expect(#NO.DOORS).to.equal(#NO.BRUSH_DOORS + 1)
			end
		},
		{
			name = "the sliver pass meets what the generation met, a shut door too with navmeshng_navgen_entities 0 (the brushes alone), where the generator knows no door",
			func = function()
				local c = GetConVar("navmeshng_navgen_entities")
				local was = c:GetString()
				undo[#undo + 1] = function() c:SetString(was) end
				local model

				for _, e in ipairs(ents.GetAll()) do
					local size = e:OBBMaxs() - e:OBBMins()
					if string.sub(e:GetModel() or "", 1, 1) == "*" and e:GetClass() == "func_brush" and size.z > 40 then model = model or e:GetModel() end
				end

				expect(model ~= nil).to.beTrue()
				local door = make("func_door", model, sky())
				local lo, hi = door:WorldSpaceAABB()
				local mid = (lo + hi) / 2

				for mode, free in pairs({[0] = false, [1] = true, [2] = true}) do
					c:SetString(tostring(mode))
					expect(mode .. tostring(NG.TraceWorld({entities = mode}).fits(mid.x, mid.y, mid.z - 45))).to.equal(mode .. tostring(free))
					expect(mode .. tostring(NavMeshNG.NavSliver.State.World().fits(mid.x, mid.y, mid.z - 45, 12))).to.equal(mode .. tostring(free))
				end
			end
		},
		{
			name = "the brushes: func_brush, func_wall, func_wall_toggle are walls; the leaf of a door is what its door is; movers, triggers, players and removed entities are nothing",
			func = function()
				for _, class in ipairs({"func_brush", "func_wall", "func_wall_toggle"}) do expect(NO.KindOf(fake(class))).to.equal("fixed") end

				expect(NO.KindOf(fake("func_brush", {parent = fake("func_door_rotating")}))).to.equal(nil)
				expect(NO.KindOf(fake("func_brush", {parent = fake("prop_door_rotating")}))).to.equal(nil)
				expect(NO.KindOf(fake("func_brush", {parent = fake("func_door", {locked = true})}))).to.equal(nil)
				expect(NO.KindOf(fake("func_brush", {parent = fake("func_brush")}))).to.equal("fixed")
				expect(NO.KindOf(fake("func_brush", {parent = fake("func_brush", {parent = fake("func_door_rotating")})}))).to.equal(nil) -- gm_lakeview: the steps of a stair that is a door
				expect(NO.KindOf(fake("func_brush", {parent = fake("func_tracktrain")}))).to.equal(nil) -- gm_lakeview: the cage of a lift

				for _, class in ipairs({"func_tracktrain", "func_movelinear", "func_rotating", "trigger_once", "player", "npc_citizen"}) do expect(NO.KindOf(fake(class))).to.equal(nil) end

				expect(NO.KindOf(fake("func_brush", {valid = false}))).to.equal(nil)
				expect(NO.KindOf(NULL)).to.equal(nil)
				expect(NO.KindOf(nil)).to.equal(nil)
			end
		},
		{
			name = "the breakables: a pane a shot breaks is glass (its own kind, for navmeshng_navgen_entities 1); a named pane, unbreakable glass, one that takes no damage and any other material are breakable",
			func = function()
				expect(NO.KindOf(fake("func_breakable"))).to.equal("glass")
				expect(NO.KindOf(fake("func_breakable_surf", {material = 3}))).to.equal("glass") -- always a pane
				expect(NO.KindOf(fake("func_breakable", {name = "window_1"}))).to.equal("breakable")
				expect(NO.KindOf(fake("func_breakable", {material = 7}))).to.equal("breakable")
				expect(NO.KindOf(fake("func_breakable", {material = 1}))).to.equal("breakable")
				expect(NO.KindOf(fake("func_breakable", {takedamage = 0}))).to.equal("breakable")
				expect(NO.KindOf(fake("func_breakable", {health = 0}))).to.equal("breakable")
			end
		},
		{
			name = "the props: a solid prop_dynamic of the map is fixed; not one that a door or a lift carries, that is not solid, that a body walks through",
			func = function()
				expect(NO.IsFixed(fake("prop_dynamic"))).to.beTrue()
				expect(NO.IsFixed(fake("prop_dynamic_override"))).to.beTrue()
				expect(NO.IsFixed(fake("prop_dynamic", {parent = fake("func_tracktrain")}))).to.beFalse()
				expect(NO.IsFixed(fake("prop_dynamic", {solid = SOLID_NONE}))).to.beFalse()

				for _, group in ipairs({COLLISION_GROUP_DEBRIS, COLLISION_GROUP_DEBRIS_TRIGGER, COLLISION_GROUP_INTERACTIVE_DEBRIS, COLLISION_GROUP_PASSABLE_DOOR, COLLISION_GROUP_PUSHAWAY}) do
					expect(NO.IsFixed(fake("prop_dynamic", {group = group}))).to.beFalse()
				end

				expect(NO.IsFixed(fake("func_brush"))).to.beFalse()
				expect(NO.IsFixed(fake("prop_dynamic", {valid = false}))).to.beFalse()
				expect(NO.IsFixed(nil)).to.beFalse()
			end
		},
		{
			name = "the floors (owner, 2026-12-29: the boats of gm_lakeview and gm_white_forest_valley are walked on): a fixed prop_dynamic that nothing can move, take away or break; not a named one (the map may), one with health, a frozen physics prop (a physgun lets it go), one that moves or that a script made",
			func = function()
				local function floor(class, v)
					v = v or {}
					v.health = v.health or 0

					return NO.IsFloor(fake(class, v))
				end

				expect(floor("prop_dynamic")).to.beTrue()
				expect(floor("prop_dynamic_override")).to.beTrue()
				expect(floor("prop_dynamic", {health = 10, takedamage = 0})).to.beTrue()
				expect(floor("prop_dynamic", {name = "bridge"})).to.beFalse()
				expect(floor("prop_dynamic", {health = 10})).to.beFalse()
				expect(floor("prop_dynamic", {map = false})).to.beFalse()
				expect(floor("prop_dynamic", {parent = fake("func_tracktrain")})).to.beFalse()
				expect(floor("prop_dynamic", {solid = SOLID_NONE})).to.beFalse()
				expect(floor("prop_physics", {motion = false, flags = 8})).to.beFalse()
				expect(floor("func_brush")).to.beFalse() -- a brush: NO.KindOf
				expect(NO.IsFloor(NULL)).to.beFalse()
			end
		},
		{
			name = "a plank one can break is a floor until it breaks (gm_chinatown3, 2026-12-29: two of them lead to a ladder); not a crate, a plate, a plank against a wall, one the map can move or one that is no longer fixed",
			func = function()
				local function plank(v)
					local all = {health = 50, lo = Vector(-8, -101, -1), hi = Vector(8, 101, 1)}

					for k, x in pairs(v or {}) do all[k] = x end

					return NO.IsFloor(fake("prop_dynamic", all))
				end

				expect(plank()).to.beTrue()
				expect(plank({up = Vector(0.07, 0, 0.998)})).to.beTrue()
				expect(plank({lo = Vector(-20, -101, -10), hi = Vector(20, 101, 10)})).to.beFalse() -- higher than a step
				expect(plank({lo = Vector(-12, -12, 0), hi = Vector(12, 12, 2)})).to.beFalse() -- too small to be a way
				expect(plank({up = Vector(1, 0, 0)})).to.beFalse()
				expect(plank({name = "plank"})).to.beFalse()
				expect(plank({map = false})).to.beFalse()
				expect(NavMeshNG.NavPrep.GEN_OLDEST >= 27).to.beTrue()
			end
		},
		{
			name = "the physics props: only one the MAPPER froze (motion disabled by its own spawn flag, and still so); never one that can move, nor one a player froze",
			func = function()
				for _, class in ipairs({"prop_physics", "prop_physics_multiplayer", "prop_physics_override"}) do
					expect(NO.IsFixed(fake(class, {motion = false, flags = 8}))).to.beTrue()
					expect(NO.IsFixed(fake(class))).to.beFalse()
					expect(NO.IsFixed(fake(class, {motion = true, flags = 8}))).to.beFalse() -- let go since
					expect(NO.IsFixed(fake(class, {motion = false}))).to.beFalse() -- the map let it move: a player froze it
					expect(NO.IsFixed(fake(class, {motion = false, flags = 8, phys = false}))).to.beFalse()
				end
			end
		},
		{
			name = "BUG: a vent grate that the mapper did not freeze but set in its hole stops a body until it breaks (gm_born, 3439 5248 -148; d1_canals_01, ep1_c17_00): thin, upright, a wall on both sides; not a crate, a grate that lies about, one in the open, one nobody can break",
			func = function()
				local walls = {["0 1 0"] = 24, ["0 -1 0"] = 24} -- how far the walls are from its middle, in each direction
				stub(NO, "Wall", function(from, to)
					local d = to - from
					local n = d:GetNormalized()

					return (walls[string.format("%d %d %d", math.Round(n.x), math.Round(n.y), math.Round(n.z))] or 9999) <= d:Length()
				end)

				local function vent(v)
					v = table.Merge({lo = Vector(-2, -23, -23), hi = Vector(2, 23, 23), motion = true}, v or {})
					local e = fake(v.class or "prop_physics", v)
					function e.GetForward() return v.forward or Vector(1, 0, 0) end
					function e.GetRight() return v.right or Vector(0, -1, 0) end
					function e.LocalToWorld(_, p) return p end
					function e.IsSolid() return true end
					function e.IsMarkedForDeletion() return false end
					return e
				end

				expect(NO.Holds(vent())).to.beTrue()
				expect(NO.Breaks(vent())).to.beTrue()
				expect(NO.IsFixed(vent())).to.beFalse()
				expect(NO.Breaks(vent({takedamage = 0}))).to.beFalse()
				expect(NO.Breaks(vent({map = false}))).to.beFalse()
				expect(NO.Breaks(vent({group = COLLISION_GROUP_DEBRIS}))).to.beFalse()
				expect(NO.Breaks(vent({lo = Vector(-23, -23, -23), hi = Vector(23, 23, 23)}))).to.beFalse() -- a crate
				expect(NO.Breaks(vent({forward = Vector(0, 0, 1), up = Vector(-1, 0, 0)}))).to.beFalse() -- it lies about
				expect(NO.Breaks(vent({lo = Vector(-2, -8, -8), hi = Vector(2, 8, 8)}))).to.beFalse() -- a plate
				walls["1 0 0"] = 4
				expect(NO.Breaks(vent())).to.beFalse() -- it leans against a wall (gm_boreas, a pallet)
				walls["1 0 0"] = nil
				-- over a shaft, held on its four sides (zs_backrooms, 1524 2380 -58)
				local flat = {forward = Vector(0, 0, -1), up = Vector(1, 0, 0)}
				expect(NO.Breaks(vent(flat))).to.beFalse()
				walls["1 0 0"], walls["-1 0 0"] = 24, 24
				expect(NO.Breaks(vent(flat))).to.beTrue()
				walls["1 0 0"], walls["-1 0 0"], walls["0 -1 0"] = nil, nil, 60
				expect(NO.Breaks(vent())).to.beFalse()
			end
		},
		{
			name = "an ammo crate, a thumper and a headcrab canister the mapper put there landed are walls; not a canister that falls later, nor one of them that something carries or a script made; their tops are no floors",
			func = function()
				for class, flags in pairs({item_ammo_crate = 0, prop_thumper = 0, env_headcrabcanister = 4096 + 2}) do
					expect(NO.IsFixed(fake(class, {flags = flags}))).to.beTrue()
					expect(NO.IsFixed(fake(class, {flags = flags, parent = fake("func_tracktrain")}))).to.beFalse()
					expect(NO.IsFixed(fake(class, {flags = flags, solid = SOLID_NONE}))).to.beFalse()
					expect(NO.IsFixed(fake(class, {flags = flags, map = false}))).to.beFalse()
					expect(NO.IsFloor(fake(class, {flags = flags}))).to.beFalse()
				end

				expect(NO.IsFixed(fake("env_headcrabcanister", {flags = 2}))).to.beFalse()
				expect(NO.IsFixed(fake("item_item_crate"))).to.beFalse() -- a box of supplies: it is pushed and it breaks
			end
		},
		{
			name = "a button is no wall: on a wall it stops a body less than a step before the wall does, and one as large as a door is taken away when it is pressed (gm_chinatown3: 257 buttons, no way through one)",
			func = function()
				for _, class in ipairs({"func_button", "func_rot_button", "momentary_rot_button"}) do
					expect(NO.KindOf(fake(class, {flags = 1025}))).to.equal(nil)
					expect(NO.IsFixed(fake(class, {flags = 1025}))).to.beFalse()
				end
			end
		},
		{
			name = "what players and scripts spawned is never a wall, frozen or not: a regeneration would bake their contraptions into the mesh",
			func = function()
				expect(NO.IsFixed(fake("prop_dynamic", {map = false}))).to.beFalse()
				expect(NO.IsFixed(fake("prop_physics", {map = false, motion = false, flags = 8}))).to.beFalse()
			end
		},
		{
			name = "a breakable that something carries: a wall like any other when the carrier stays where it is (a frame that is a fixed prop or a func_brush), and still glass there; no wall when that one moves, locked or not",
			func = function()
				local pane = function(parent) return NO.KindOf(fake("func_breakable", {parent = parent})) end
				expect(pane(fake("prop_dynamic"))).to.equal("glass")
				expect(pane(fake("func_brush"))).to.equal("glass")
				expect(NO.KindOf(fake("func_breakable", {name = "w", parent = fake("prop_dynamic")}))).to.equal("breakable")
				expect(NO.KindOf(fake("func_brush", {parent = fake("prop_dynamic")}))).to.equal("fixed")
				expect(pane(fake("prop_dynamic", {parent = fake("func_door")}))).to.equal(nil)
				expect(pane(fake("func_door"))).to.equal(nil)
				expect(pane(fake("func_door", {locked = true}))).to.equal(nil)
			end
		},
		{
			name = "a func_physbox is a wall when the mapper froze it, never when a player did, when it moves or when a script made it",
			func = function()
				for _, class in ipairs({"func_physbox", "func_physbox_multiplayer"}) do
					expect(NO.IsFixed(fake(class, {motion = false, flags = 32768}))).to.beTrue()
					expect(NO.IsFixed(fake(class, {motion = false}))).to.beFalse()
					expect(NO.IsFixed(fake(class, {motion = false, flags = 8}))).to.beFalse()
					expect(NO.IsFixed(fake(class, {flags = 32768}))).to.beFalse()
					expect(NO.IsFixed(fake(class, {motion = false, flags = 32768, map = false}))).to.beFalse()
				end
			end
		},
		{
			name = "the sliver pass sees what the generation saw: with navmeshng_navgen_entities 0 (the brushes alone) a fixed prop is not in its way",
			func = function()
				local c = GetConVar("navmeshng_navgen_entities")
				local was = c:GetString()
				undo[#undo + 1] = function() c:SetString(was) end
				local at = sky()
				local z = at.z - 45
				make("prop_dynamic", CRATE, at, function(e) e:SetKeyValue("solid", "6") end):SetHealth(0) -- nobody breaks it
				stub(FindMetaTable("Entity"), "CreatedByMap", function() return true end)

				for mode, free in pairs({[0] = true, [1] = false, [2] = false}) do
					c:SetString(tostring(mode))
					expect(mode .. tostring(NG.TraceWorld({entities = mode}).fits(at.x, at.y, z))).to.equal(mode .. tostring(free))
					expect(mode .. tostring(NavMeshNG.NavSliver.State.World().fits(at.x, at.y, z, 12))).to.equal(mode .. tostring(free))
				end
			end
		},
		{
			name = "the bridge: this addon's rule decides, with the soldier addon or without it (the saved mesh and the cache are the same file for both)",
			func = function()
				expect(B.ObstacleKind(fake("func_wall"))).to.equal("fixed")
				expect(B.ObstacleKind(fake("func_door"))).to.equal(nil)
				expect(B.PropFixed(fake("prop_dynamic"))).to.beTrue()
				expect(B.PropFixed(fake("prop_dynamic", {map = false}))).to.beFalse()

				local modules = {NavObstacle = {KindOf = function() return "his" end}, NavProps = {IsFixed = function() return true end}}
				NavMeshNG.Host = {Module = function(name) return modules[name] end}
				expect(B.ObstacleKind(fake("func_door"))).to.equal(nil)
				expect(B.PropFixed(fake("prop_physics"))).to.beFalse()
				expect(B.ObstacleKind(fake("func_wall"))).to.equal("fixed")
				expect(B.PropFixed(fake("prop_dynamic"))).to.beTrue()
			end
		},
		{
			name = "NG.TraceWorld (engine): a body does not pass a func_brush, and its top is a floor; it passes what the rule calls no wall",
			func = function()
				local model

				for _, e in ipairs(ents.FindByClass("func_brush")) do model = model or string.sub(e:GetModel() or "", 1, 1) == "*" and e:GetModel() end

				if not model then return end -- a map with no func_brush

				local at = sky()
				local brush = make("func_brush", model, at)
				local mn, mx = brush:WorldSpaceAABB()
				local c = (mn + mx) / 2
				local W = NG.TraceWorld({entities = 2})
				local z = W.below(c.x, c.y, mx.z + 100)

				expect(W.fits(c.x, c.y, c.z - 45)).to.beFalse()
				expect(W.sweep(mn.x - 60, c.y, c.z - 45, mx.x + 60, c.y, c.z - 45)).to.beFalse()
				expect(z ~= nil and z > mn.z - 1).to.beTrue()

				stub(NO, "KindOf", function() return nil end) -- as an unlocked door
				expect(NG.TraceWorld({entities = 2}).fits(c.x, c.y, c.z - 45)).to.beTrue()
			end
		},
		{
			name = "NG.TraceWorld (engine): a pane of glass is a wall with entities 2, not with 1",
			func = function()
				local at = sky()
				local crate = make("prop_dynamic", CRATE, at, function(e) e:SetKeyValue("solid", "6") end)
				local z = at.z - 45
				stub(NO, "KindOf", function(e) return e == crate and "glass" or nil end)
				stub(NO, "IsFixed", function() return false end)
				expect(NG.TraceWorld({entities = 2}).fits(at.x, at.y, z)).to.beFalse()
				expect(NG.TraceWorld({entities = 1}).fits(at.x, at.y, z)).to.beTrue()
			end
		},
		{
			name = "NG.WallFilters: a locked hatch stops neither a body nor a line, for the floors and for the ladders under it (rp_downtown_v2); a pane does",
			func = function()
				local c = GetConVar("navmeshng_navbreak") -- 1: a pane is followed instead (sv_navbreak_test.lua)
				local was = c:GetString()
				undo[#undo + 1] = function() c:SetString(was) end
				c:SetString("0")
				local body, line = NG.WallFilters(2)

				for want, e in pairs({[false] = fake("func_door_rotating", {locked = true}), [true] = fake("func_breakable")}) do
					e.IsWorld = function() return false end
					expect(body(e) == true).to.equal(want)
					expect(line(e) == true).to.equal(want)
				end
			end
		},
		{
			name = "NG.TraceWorld (engine): a body does not pass a prop_dynamic of the map; it passes one a script made, and with the soldier addon there too (his rule takes any frozen prop)",
			func = function()
				local at = sky()
				local z = at.z - 45
				make("prop_dynamic", CRATE, at, function(e) e:SetKeyValue("solid", "6") end):SetHealth(0) -- nobody breaks it
				expect(NG.TraceWorld({entities = 2}).fits(at.x, at.y, z)).to.beTrue()

				NavMeshNG.Host = {Module = function(name) return name == "NavProps" and {IsFixed = function() return true end} or nil end}
				expect(NG.TraceWorld({entities = 2}).fits(at.x, at.y, z)).to.beTrue()
				NavMeshNG.Host = nil

				stub(FindMetaTable("Entity"), "CreatedByMap", function() return true end)
				local W = NG.TraceWorld({entities = 2})
				expect(W.fits(at.x, at.y, z)).to.beFalse()
				expect(W.sweep(at.x - 80, at.y, z, at.x + 80, at.y, z)).to.beFalse()
				expect(NG.TraceWorld({entities = 1}).fits(at.x, at.y, z)).to.beFalse()

				-- its top is a floor when the rule says so (NO.IsFloor), and only then
				for _, is in ipairs({false, true}) do
					stub(NO, "IsFloor", function() return is end)
					W = NG.TraceWorld({entities = 2})
					local onIt = W.below(at.x, at.y, at.z + 100)
					expect(onIt ~= nil and onIt > at.z and onIt < at.z + 60).to.equal(is)
					expect(W.fits(at.x, at.y, z)).to.beFalse()
				end
			end
		},
		{
			name = "a cache made before this rule is built again (GEN_VERSION moved)",
			func = function()
				expect(NavMeshNG.NavPrep.GEN_VERSION >= 23).to.beTrue()
			end
		}
	}
})
