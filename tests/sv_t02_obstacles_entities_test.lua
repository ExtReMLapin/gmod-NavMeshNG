-- NAVOBSTACLE, the edge cases on REAL entities (test pass of 2026-12-22). sv_navobstacle_test.lua tests the rule on made-up tables; here the engine makes each entity (keyvalues, spawn flags, inputs,
-- parents, collision groups) in the sky over the map, the rule and the traces of NG.TraceWorld are asked about it, and where a "wall" is in doubt the judge is the engine: does a player-sized hull in the
-- collision group of a player's movement stop there? GLuaTest format, server realm, one frame. The brushes take an inline model ("*N") of the loaded map: on a map with none (gm_flatgrass) those cases are skipped.
-- What a doorway becomes in the mesh is in sv_t02_obstacles_mesh_test.lua.

local NO, NG, NR, NSL
local undo, made = {}, {}
local at
local CRATE = "models/props_junk/wood_crate001a.mdl"
local DOORMODEL = "models/props_c17/door01_left.mdl"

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

-- the smallest inline model that is at least a body wide on one side: a wall
local function brushModel()
	local best, size

	for _, e in ipairs(ents.GetAll()) do
		local m = e:GetModel() or ""

		if string.sub(m, 1, 1) == "*" and not e.navT02 then
			local s = e:OBBMaxs() - e:OBBMins()

			if s.z >= 60 and math.max(s.x, s.y) >= 60 and (not best or s:Length() < size) then best, size = m, s:Length() end
		end
	end

	return best
end

local function noBrush() return brushModel() == nil end

local function make(class, model, kv, spawn)
	local e = ents.Create(class)

	if not IsValid(e) then return nil end

	e.navT02 = true
	made[#made + 1] = e
	e:SetModel(model)
	e:SetPos(at)

	for k, v in pairs(kv or {}) do e:SetKeyValue(k, v) end
	if spawn then spawn(e) end

	e:Spawn()
	e:Activate()
	if string.sub(class, 1, 5) == "prop_" then e:SetHealth(0) end -- nobody breaks it: what one can break is no wall (sv_navbreak_test.lua)

	return e
end

-- removed at once for the traces of the next one: Entity:Remove ends with the frame
local function away(e)
	if IsValid(e) then
		e:SetNotSolid(true)
		e:SetPos(at + Vector(0, 0, 3000))
		e:Remove()
	end
end

local function feet(e)
	local mn, mx = e:WorldSpaceAABB()
	local c = (mn + mx) / 2

	return c.x, c.y, c.z - 45 -- the body hull goes from 18 to 72 over its feet: the middle of the entity is in the middle of it
end

local function fits(e, entities)
	return NG.TraceWorld({entities = entities}).fits(feet(e))
end

-- the engine's own answer: what a player's movement (or an NPC) meets there; no rule of this addon in it
local function stops(e, group, mask)
	local x, y, z = feet(e)
	local tr = util.TraceHull({start = Vector(x, y, z), endpos = Vector(x, y, z), mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72), mask = mask or MASK_PLAYERSOLID, collisiongroup = group or COLLISION_GROUP_PLAYER_MOVEMENT})

	return tr.Entity == e
end

local function byTheMap()
	stub(FindMetaTable("Entity"), "CreatedByMap", function(e) return e.navT02 == true end)
end

return ({
	groupName = "NavMeshNG obstacles, edge cases on real entities (server)",
	beforeEach = function()
		undo, made = {}, {}
		NG, NO = NavMeshNG.Require("NavGen"), NavMeshNG.Require("NavObstacle")
		NR, NSL = NavMeshNG.NavRepair, NavMeshNG.NavSliver
		stub(NavMeshNG, "Host", nil)

		local spawn = ents.FindByClass("info_player_start")[1]
		local from = (spawn and spawn:GetPos() or Vector(0, 0, 0)) + Vector(0, 0, 40)
		at = LerpVector(0.5, from, util.TraceLine({start = from, endpos = from + Vector(0, 0, 16000), mask = MASK_SOLID_BRUSHONLY}).HitPos)
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end
		for _, e in ipairs(made) do away(e) end
	end,
	cases = {
		{
			name = "a func_door is no wall whatever its lock: Lock and Unlock (the map's own inputs) change nothing for the traces; with entities 0 it is a wall either way",
			skip = noBrush(),
			func = function()
				local d = make("func_door", brushModel())
				expect(stops(d)).to.beTrue() -- it is there, closed
				expect(NO.KindOf(d)).to.equal(nil)
				expect(fits(d, 2)).to.beTrue()
				expect(fits(d, 0)).to.beFalse()

				d:Input("Lock")
				expect(d:GetInternalVariable("m_bLocked")).to.beTrue()
				expect(NO.KindOf(d)).to.equal(nil)
				expect(fits(d, 2)).to.beTrue()
				expect(fits(d, 1)).to.beTrue()
				expect(fits(d, 0)).to.beFalse()

				d:Input("Unlock")
				expect(NO.KindOf(d)).to.equal(nil)
				expect(fits(d, 2)).to.beTrue()
			end
		},
		{
			name = "a func_door_rotating with the spawn flag 'Starts Locked' (2048) is no wall, as without it",
			skip = noBrush(),
			func = function()
				local d = make("func_door_rotating", brushModel(), {spawnflags = "2048"})
				expect(d:GetInternalVariable("m_bLocked")).to.beTrue()
				expect(NO.KindOf(d)).to.equal(nil)
				expect(fits(d, 2)).to.beTrue()
				away(d)

				local open = make("func_door_rotating", brushModel())
				expect(stops(open)).to.beTrue()
				expect(NO.KindOf(open)).to.equal(nil)
				expect(fits(open, 2)).to.beTrue()
			end
		},
		{
			name = "a prop_door_rotating is never a wall: closed, locked by its input, made by the map or not",
			func = function()
				byTheMap()
				local d = make("prop_door_rotating", DOORMODEL)
				expect(stops(d)).to.beTrue()
				expect(fits(d, 2)).to.beTrue()

				d:Input("Lock")
				expect(d:GetInternalVariable("m_bLocked")).to.beTrue()
				expect(NO.KindOf(d)).to.equal(nil)
				expect(NO.IsFixed(d)).to.beFalse()
				expect(fits(d, 2)).to.beTrue()
			end
		},
		{
			name = "a brush the map switched off is no wall, and is one again when it is back: func_brush Disable / Enable, func_wall_toggle Toggle, func_brush 'never solid'",
			skip = noBrush(),
			func = function()
				local b = make("func_brush", brushModel())
				expect(fits(b, 2)).to.beFalse()
				b:Input("Disable")
				expect(fits(b, 2)).to.beTrue()
				b:Input("Enable")
				expect(fits(b, 2)).to.beFalse()
				away(b)

				local w = make("func_wall_toggle", brushModel())
				expect(fits(w, 2)).to.beFalse()
				w:Input("Toggle")
				expect(fits(w, 2)).to.beTrue()
				w:Input("Toggle")
				expect(fits(w, 2)).to.beFalse()
				away(w)

				expect(fits(make("func_brush", brushModel(), {Solidity = "1"}), 2)).to.beTrue()
			end
		},
		{
			name = "a real func_breakable: a plain pane is glass (a wall with entities 2, not 1); a name, another material, unbreakable glass, no health and 'only break on trigger' make it a wall with both",
			skip = noBrush(),
			func = function()
				local pane = make("func_breakable", brushModel(), {material = "0", health = "10"})
				expect(NO.KindOf(pane)).to.equal("glass")
				expect(fits(pane, 2)).to.beFalse()
				expect(fits(pane, 1)).to.beTrue()
				away(pane)

				for what, kv in pairs({
					name = {material = "0", health = "10", targetname = "t02_window"},
					wood = {material = "1", health = "10"},
					unbreakable = {material = "7", health = "10"},
					["no health"] = {material = "0", health = "0"},
					["only on trigger"] = {material = "0", health = "10", spawnflags = "1"}
				}) do
					local e = make("func_breakable", brushModel(), kv)
					expect(what .. " " .. tostring(NO.KindOf(e))).to.equal(what .. " breakable")
					expect(fits(e, 2)).to.beFalse()
					expect(fits(e, 1)).to.beFalse()
					away(e)
				end
			end
		},
		{
			name = "BUG: a breakable that a door or a lift carries is what its carrier is, as a func_brush is: a glass door that opens is no wall (gm_pinkhouse: 29 panes on func_doors), nor a locked one",
			skip = noBrush(),
			func = function()
				for _, class in ipairs({"func_door", "func_door_rotating", "prop_door_rotating", "func_tracktrain", "func_movelinear"}) do
					local carrier = make(class, class == "prop_door_rotating" and DOORMODEL or brushModel())
					local brush = make("func_brush", brushModel(), nil, function(e) e:SetParent(carrier) end)
					expect(class .. " brush " .. tostring(NO.KindOf(brush))).to.equal(class .. " brush nil") -- the rule for the other brushes
					away(brush)

					local pane = make("func_breakable", brushModel(), {material = "0", health = "10"}, function(e) e:SetParent(carrier) end)
					expect(pane:GetParent() == carrier).to.beTrue()
					expect(class .. " pane " .. tostring(NO.KindOf(pane))).to.equal(class .. " pane nil")
					away(pane)
					away(carrier)
				end

				local locked = make("func_door", brushModel(), {spawnflags = "2048"})
				local pane = make("func_breakable", brushModel(), {material = "0", health = "10"}, function(e) e:SetParent(locked) end)
				expect(NO.KindOf(pane)).to.equal(nil)
			end
		},
		{
			name = "BUG: a brush that never moves and stops a player is a wall whatever its class: func_reflective_glass (a mirror), func_monitor, func_lod, func_conveyor",
			skip = noBrush(),
			func = function()
				local missed = {}

				for _, class in ipairs({"func_reflective_glass", "func_monitor", "func_lod", "func_conveyor"}) do
					local e = make(class, brushModel())
					expect(class .. " " .. tostring(stops(e))).to.equal(class .. " true")

					if fits(e, 2) then missed[#missed + 1] = class end

					away(e)
				end

				expect(table.concat(missed, " ")).to.equal("")
			end
		},
		{
			name = "BUG: a func_physbox the mapper froze (spawn flag 32768, motion disabled) is a wall as a prop_physics he froze is",
			skip = noBrush(),
			func = function()
				byTheMap()
				local e = make("func_physbox", brushModel(), {spawnflags = "32768"})
				expect(IsValid(e:GetPhysicsObject()) and e:GetPhysicsObject():IsMotionEnabled()).to.beFalse()
				expect(stops(e)).to.beTrue()
				expect(fits(e, 2)).to.beFalse()
			end
		},
		{
			name = "BUG: an ammo crate, a thumper and a canister already landed stop a player, and the traces of the generator with him; a canister that has not come down yet stops neither",
			func = function()
				byTheMap()

				for class, v in pairs({item_ammo_crate = {"models/items/ammocrate_smg1.mdl", {AmmoType = "1"}}, prop_thumper = {"models/props_combine/combinethumper002.mdl", {}},
					env_headcrabcanister = {"models/props_combine/headcrabcannister01b.mdl", {spawnflags = "4096"}}}) do
					local e = make(class, v[1], v[2])
					expect(class .. " " .. tostring(stops(e))).to.equal(class .. " true")
					expect(class .. " " .. tostring(fits(e, 2))).to.equal(class .. " false")
					expect(class .. " " .. tostring(fits(e, 1))).to.equal(class .. " false")
					away(e)
				end

				local above = make("env_headcrabcanister", "models/props_combine/headcrabcannister01b.mdl")
				expect(stops(above)).to.beFalse()
				expect(NO.IsFixed(above)).to.beFalse()
			end
		},
		{
			name = "a prop_physics of the map: a wall when the mapper froze it (flag 8), not once EnableMotion let it go, not when a player froze one that was free, not when it is debris too (8 + 4)",
			func = function()
				byTheMap()

				for _, class in ipairs({"prop_physics", "prop_physics_multiplayer", "prop_physics_override"}) do
					local p = make(class, CRATE, {spawnflags = "8"})
					expect(p:GetPhysicsObject():IsMotionEnabled()).to.beFalse()
					expect(NO.IsFixed(p)).to.beTrue()
					expect(fits(p, 2)).to.beFalse()
					expect(fits(p, 1)).to.beFalse()

					p:Input("EnableMotion")
					expect(p:GetPhysicsObject():IsMotionEnabled()).to.beTrue()
					expect(fits(p, 2)).to.beTrue()
					away(p)

					local free = make(class, CRATE)
					expect(fits(free, 2)).to.beTrue()
					free:GetPhysicsObject():EnableMotion(false) -- the physics gun
					expect(stops(free)).to.beTrue()
					expect(fits(free, 2)).to.beTrue()
					away(free)

					local debris = make(class, CRATE, {spawnflags = "12"})
					expect(debris:GetPhysicsObject():IsMotionEnabled()).to.beFalse()
					expect(stops(debris)).to.beFalse()
					expect(NO.IsFixed(debris)).to.beFalse()
					expect(fits(debris, 2)).to.beTrue()
					away(debris)
				end
			end
		},
		{
			name = "what a script spawned is never a wall nor a floor, in any mode: a prop_dynamic, a frozen prop_physics (with the mapper's flag too), a prop on a parent, a player's body",
			func = function()
				for _, v in ipairs({{"prop_dynamic", {solid = "6"}}, {"prop_physics", {spawnflags = "8"}}, {"prop_physics", {}}}) do
					local e = make(v[1], CRATE, v[2])

					if v[1] == "prop_physics" then e:GetPhysicsObject():EnableMotion(false) end

					expect(stops(e)).to.beTrue()
					expect(e:CreatedByMap()).to.beFalse()

					for mode = 0, 2 do
						local W = NG.TraceWorld({entities = mode})
						expect(v[1] .. mode .. tostring(W.fits(feet(e)))).to.equal(v[1] .. mode .. "true")
						local z = W.below(at.x, at.y, at.z + 100)
						expect(z == nil or z < at.z - 60).to.beTrue()
					end

					away(e)
				end
			end
		},
		{
			name = "BUG: a prop of the map that no body collides with is no wall: for each collision group where neither a player, nor his movement, nor an NPC is stopped, the generator passes too",
			func = function()
				byTheMap()
				local e = make("prop_dynamic", CRATE, {solid = "6"})
				local wrong, walls = {}, 0

				for group = 0, 20 do
					e:SetCollisionGroup(group)

					local free = not stops(e) and not stops(e, COLLISION_GROUP_PLAYER) and not stops(e, COLLISION_GROUP_NPC, MASK_NPCSOLID)

					if free and not fits(e, 2) then wrong[#wrong + 1] = group end
					if not free and not fits(e, 2) then walls = walls + 1 end
				end

				expect(walls).to.beGreaterThan(8) -- the test sees the walls: NONE, PLAYER, NPC...
				expect(table.concat(wrong, " ")).to.equal("") -- 11 WEAPON, 16 DISSOLVING, 20 WORLD ("no collide" of many addons)
			end
		},
		{
			name = "BUG: the repair of a loaded mesh does not join two areas through a prop the map fixed in place (it asks for the brush kinds only: the mesh we saved is repaired at the next start of the map)",
			func = function()
				byTheMap()
				-- on the real floor: the walk looks for one under both ends
				local spawn = ents.FindByClass("info_player_start")[1]
				if not spawn then return end

				local W = NG.TraceWorld({})
				local p = spawn:GetPos()
				local z = W.below(p.x, p.y, p.z + 40)
				local walk = NR.State.Walk()
				expect(walk(p.x - 40, p.y, z, p.x + 40, p.y, z)).to.equal(nil) -- free floor

				local e = make("prop_dynamic", CRATE, {solid = "6"})
				e:SetPos(Vector(p.x, p.y, z - e:OBBMins().z))
				expect(NG.TraceWorld({entities = 2}).sweep(p.x - 40, p.y, z, p.x + 40, p.y, z)).to.beFalse() -- the generator does not
				expect(NR.State.Walk()(p.x - 40, p.y, z, p.x + 40, p.y, z)).to.equal("entity:prop_dynamic")
			end
		},
		{
			name = "the sliver pass stops at what the generator stops at with entities 2: a pane, a prop the map fixed; not at a door that opens nor at a script's prop",
			skip = noBrush(),
			func = function()
				setCvar("navmeshng_navgen_entities", 2)

				local function sliverFits(e)
					local x, y, z = feet(e)

					return NSL.State.World().fits(x, y, z, NSL.HALF)
				end

				local e = make("func_breakable", brushModel(), {material = "0", health = "10"})
				expect(sliverFits(e)).to.beFalse()
				away(e)
				e = make("func_door", brushModel())
				expect(sliverFits(e)).to.beTrue()
				away(e)
				e = make("prop_dynamic", CRATE, {solid = "6"})
				expect(sliverFits(e)).to.beTrue()
				byTheMap()
				expect(sliverFits(e)).to.beFalse()
			end
		},
		{
			name = "BUG: with navmeshng_navgen_entities 1 the sliver pass goes through a pane as the generation did (rp_downtown_v4c_v2: it cuts 10 of the areas made in the panes)",
			skip = noBrush(),
			func = function()
				setCvar("navmeshng_navgen_entities", 1)
				local e = make("func_breakable", brushModel(), {material = "0", health = "10"})
				expect(NO.KindOf(e)).to.equal("glass")
				expect(fits(e, NavMeshNG.Cvar("navmeshng_navgen_entities"))).to.beTrue()

				local x, y, z = feet(e)
				expect(NSL.State.World().fits(x, y, z, NSL.HALF)).to.beTrue()
			end
		}
	}
})
