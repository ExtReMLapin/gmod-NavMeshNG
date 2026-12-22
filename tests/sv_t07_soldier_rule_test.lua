-- T07 (2026-12-22): does the mesh depend on whether the soldier addon is installed? The walls (B.ObstacleKind, B.PropFixed) and the
-- ground nodes of the .ain are this addon's own in both cases (they were his when he was there). The file maps/<map>.nav and the cache are the same for both, so the answers must be too. The cases with the real soldier need a merged mount
-- (see sv_t07_soldier_bridge_test.lua); the one of the .ain runs without him. GLuaTest format, server realm, one frame.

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

-- an entity as the two rules read it; v = what differs from a plain solid entity of the map
local function fake(class, v)
	v = v or {}
	local e = {}

	function e.IsValid() return true end
	function e.GetClass() return class end
	function e.GetName() return v.name or "" end
	function e.Health() return v.health or 10 end
	function e.GetSolid() return v.solid or SOLID_VPHYSICS end
	function e.GetCollisionGroup() return v.group or COLLISION_GROUP_NONE end
	function e.GetParent() return v.parent or NULL end
	function e.GetOwner() return NULL end
	function e.CreatedByMap() return v.map ~= false end
	function e.HasSpawnFlags(_, f) return bit.band(v.flags or 0, f) == f end
	function e.GetInternalVariable(_, key) return ({m_bLocked = v.locked or false, m_Material = v.material or 0, m_takedamage = v.takedamage or 2})[key] end

	function e.GetPhysicsObject()
		return {IsValid = function() return true end, IsMotionEnabled = function() return v.motion ~= false end}
	end

	return e
end

local function sky()
	local spawn = ents.FindByClass("info_player_start")[1]
	local from = spawn and spawn:GetPos() or Vector(0, 0, 0)
	local up = util.TraceLine({start = from + Vector(0, 0, 40), endpos = from + Vector(0, 0, 16000), mask = MASK_SOLID_BRUSHONLY})

	return LerpVector(0.5, from, up.HitPos)
end

local function make(class, model, pos, keys)
	local e = ents.Create(class)
	undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
	e:SetModel(model)
	e:SetPos(pos)

	for k, v in pairs(keys or {}) do e:SetKeyValue(k, v) end

	e:Spawn()
	e:Activate()

	return e
end

-- fn() with the soldier, then without him
local function both(fn)
	local with = fn()
	local host = NavMeshNG.Host
	NavMeshNG.Host = nil
	local ok, without = pcall(fn)
	NavMeshNG.Host = host

	if not ok then error(without, 0) end

	return with, without
end

local function sameKind(name, e)
	local with, without = both(function() return tostring(NavMeshNG.Bridge.ObstacleKind(e)) end)

	return with == without and "" or name .. ": " .. with .. " with the soldier, " .. without .. " without"
end

return ({
	groupName = "NavMeshNG beside the real soldier addon: the same walls and the same seeds with and without him (T07, server)",
	afterEach = undoAll,
	cases = needsSoldier({
		{
			name = "doors, walls, breakables and panes are the same walls with the soldier and without him",
			func = function()
				local wrong = {}

				for name, e in pairs({
					["func_wall"] = fake("func_wall"), ["func_brush"] = fake("func_brush"), ["func_wall_toggle"] = fake("func_wall_toggle"),
					["locked func_door"] = fake("func_door", {locked = true}), ["func_door"] = fake("func_door"), ["locked prop_door_rotating"] = fake("prop_door_rotating", {locked = true}),
					["leaf of a door"] = fake("func_brush", {parent = fake("func_door_rotating")}), ["leaf of a locked door"] = fake("func_brush", {parent = fake("func_door", {locked = true})}),
					["pane"] = fake("func_breakable"), ["named pane"] = fake("func_breakable", {name = "w"}), ["wood"] = fake("func_breakable", {material = 1}),
					["unbreakable glass"] = fake("func_breakable", {material = 7}), ["pane without damage"] = fake("func_breakable", {takedamage = 0}), ["func_tracktrain"] = fake("func_tracktrain")
				}) do
					local w = sameKind(name, e)

					if w ~= "" then wrong[#wrong + 1] = w end
				end

				table.sort(wrong)
				expect(table.concat(wrong, "; ")).to.equal("")
			end
		},
		{
			name = "a brush carried by a lift, or by the brush of a door (gm_lakeview: a lift cage, the steps of a stair that is a door), is no wall with the soldier either",
			func = function()
				expect(sameKind("the cage of a lift", fake("func_brush", {parent = fake("func_tracktrain")}))).to.equal("")
				expect(sameKind("a brush on a door's brush", fake("func_brush", {parent = fake("func_brush", {parent = fake("func_door_rotating")})}))).to.equal("")
			end
		},
		{
			name = "NG.TraceWorld (engine): a body passes a brush that a mover carries, with the soldier and without him",
			func = function()
				local model

				for _, e in ipairs(ents.FindByClass("func_brush")) do model = model or string.sub(e:GetModel() or "", 1, 1) == "*" and e:GetModel() end

				if not model then return end -- a map with no func_brush

				local at = sky()
				local mover, brush = make("func_movelinear", model, at), make("func_brush", model, at)
				brush:SetParent(mover)
				local mn, mx = brush:WorldSpaceAABB()
				local c = (mn + mx) / 2
				local with, without = both(function() return NavMeshNG.Require("NavGen").TraceWorld({entities = 2}).fits(c.x, c.y, c.z - 45) end)
				expect(without).to.beTrue()
				expect(with).to.beTrue()
			end
		},
		{
			name = "a prop_physics of the map that moves, frozen by a player, is no wall of the saved mesh with the soldier either",
			func = function()
				local e = fake("prop_physics", {motion = false}) -- no 'motion disabled' flag: the mapper let it move
				local with, without = both(function() return e:CreatedByMap() and NavMeshNG.Bridge.PropFixed(e) end) -- the filter of NG.TraceWorld
				expect(without).to.beFalse()
				expect(with).to.beFalse()
			end
		},
		{
			name = "the sliver pass (engine): a prop a script spawned is not in the body's way, with the soldier and without him (its cuts go into the mesh navmeshng_nav_save writes)",
			func = function()
				local at = sky()
				make("prop_dynamic", "models/props_junk/wood_crate001a.mdl", at, {solid = "6"})
				local with, without = both(function() return NavMeshNG.NavSliver.State.World().fits(at.x, at.y, at.z - 45, 12) end)
				expect(without).to.beTrue()
				expect(with).to.beTrue()
			end
		},
		{
			name = "the ground nodes of the map's .ain are seeds of the generator without the soldier addon too (README: every ground node of the map's .ain)",
			alone = true,
			func = function()
				local f = file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")

				if not f then return end -- a map with no node graph

				f:ReadLong()
				f:ReadLong()
				local count = f:ReadLong()
				f:Close()

				if count == 0 then return end

				stub(NavMeshNG, "Host", nil)
				expect(#NavMeshNG.NavPrep.CollectSpec({bspSeeds = false, skybox = false}).nodes > 0).to.beTrue()
			end
		},
		{
			name = "with the real soldier the ground nodes are read too",
			func = function()
				if not file.Exists("maps/graphs/" .. game.GetMap() .. ".ain", "GAME") then return end

				local nodes = NavMeshNG.NavPrep.CollectSpec({bspSeeds = false, skybox = false}).nodes
				expect(#nodes > 0).to.beTrue()
				expect(isnumber(nodes[1][1]) and isnumber(nodes[1][3])).to.beTrue()
			end
		}
	})
})
