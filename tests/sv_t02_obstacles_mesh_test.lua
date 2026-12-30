-- NAVOBSTACLE in the mesh (test pass of 2026-12-22): one doorway, everything a map can put in it, and what the generator makes of the two rooms. Not a made-up world: a slab and two walls (func_brush with
-- inline models of the loaded map) are set up in the sky, the obstacle is a real entity in the doorway, the plan is NP.PlanMesh over NG.TraceWorld with the product's options, kept to a box of 300 x 240 u.
-- Each case says: both rooms keep their floor, and they are joined through the doorway or not. GLuaTest format, server realm, one frame; needs the brushes of gm_construct (skipped elsewhere).

local NP, NG
local undo, made = {}, {}
local slabTop, origin
local HALFX, HALFY, GAP = 150, 120, 64 -- the box around the doorway, and the doorway's width
local CRATE = "models/props_junk/wood_crate001a.mdl" -- 40 u: no body passes beside it in 64 u

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- inline models by their shape: the slab (flat, wide), the wall (thin along x, long along y, taller than a body)
local function shapes()
	local slab, wall

	for _, e in ipairs(ents.FindByClass("func_brush")) do
		local m, s = e:GetModel() or "", e:OBBMaxs() - e:OBBMins()

		if string.sub(m, 1, 1) == "*" and not e.navT02 then
			if s.z <= 20 and s.x >= 2 * HALFX + 60 and s.y >= 2 * HALFY + 60 then slab = m end
			if s.x <= 16 and s.y >= HALFY + 60 and s.z >= 100 then wall = m end
		end
	end

	return slab, wall
end

local function missing()
	local slab, wall = shapes()

	return slab == nil or wall == nil
end

-- an entity whose box is centred on (x, y) and stands on z (a brush's origin is anywhere)
local function put(class, model, x, y, z, kv, spawn)
	local e = ents.Create(class)
	e.navT02 = true
	made[#made + 1] = e
	e:SetModel(model)

	for k, v in pairs(kv or {}) do e:SetKeyValue(k, v) end
	if spawn then spawn(e) end

	e:Spawn()
	e:Activate()
	if string.sub(class, 1, 5) == "prop_" then e:SetHealth(0) end -- nobody breaks it: what one can break is no wall (sv_navbreak_test.lua)

	local mn, mx = e:WorldSpaceAABB()
	e:SetPos(e:GetPos() + Vector(x - (mn.x + mx.x) / 2, y - (mn.y + mx.y) / 2, z - mn.z))

	return e
end

local function byTheMap()
	stub(FindMetaTable("Entity"), "CreatedByMap", function(e) return e.navT02 == true end)
end

-- the plan of the two rooms: {left = area u^2, right = area u^2, joined = bool}
local function mesh(entities, cell)
	local T = NG.TraceWorld({entities = entities})
	local W = setmetatable({}, {__index = T})
	local ox, oy = origin.x, origin.y

	local function inside(x, y) return math.abs(x - ox) <= HALFX and math.abs(y - oy) <= HALFY end

	function W.floor(x, y, z) return inside(x, y) and T.floor(x, y, z) or nil end

	function W.below(x, y, z)
		if not inside(x, y) then return nil, "none" end

		return T.below(x, y, z)
	end

	local seeds = {{ox - 75, oy, slabTop, true}, {ox + 75, oy, slabTop, true}}
	local P = assert(NP.PlanMesh(W, {seeds = seeds, doors = NP.DoorBoxes()}, NP.PlanOptions({cell = cell or 13, cap = 1000000}, {memMB = 100000})))
	local left, right, side = 0, 0, {}

	for r = 1, P.R.count do
		if P.keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(P.G, P.R, P.L, r)
			local size = (x1 - x0) * (y1 - y0)

			if x1 <= ox + 14 then
				left = left + size
				side[r] = "left"
			elseif x0 >= ox - 14 then
				right = right + size
				side[r] = "right"
			end
		end
	end

	-- by the walking links alone: a jump over a crate is not a doorway
	local seen, front, joined = {}, {}, false

	for r, s in pairs(side) do
		if s == "left" then
			seen[r] = true
			front[#front + 1] = r
		end
	end

	while #front > 0 do
		local r = table.remove(front)
		joined = joined or side[r] == "right"

		for n in pairs(P.L.adj[r]) do
			if P.keep[n] and not seen[n] then
				seen[n] = true
				front[#front + 1] = n
			end
		end
	end

	return {left = left, right = right, joined = joined}
end

-- no room lost, whatever stands in the doorway: at least the floor a body has beside the wall, less a hand's breadth (each room is 137 x 240 u)
local function expectRooms(m, what)
	expect(what .. " left " .. tostring(m.left > 137 * 240 * 0.8)).to.equal(what .. " left true")
	expect(what .. " right " .. tostring(m.right > 137 * 240 * 0.8)).to.equal(what .. " right true")
end

local function check(what, entities, want)
	for _, cell in ipairs({13, 26}) do
		local m = mesh(entities, cell)
		expectRooms(m, what .. " cell " .. cell)
		expect(what .. " cell " .. cell .. " joined " .. tostring(m.joined)).to.equal(what .. " cell " .. cell .. " joined " .. tostring(want))
	end
end

local function away(e)
	e:SetNotSolid(true)
	e:SetPos(e:GetPos() + Vector(0, 0, 3000))
	e:Remove()
end

local function wallModel() return select(2, shapes()) end

return ({
	groupName = "NavMeshNG obstacles, a doorway in the mesh (server)",
	beforeEach = function()
		undo, made = {}, {}
		NG, NP = NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
		stub(NavMeshNG, "Host", nil)

		if missing() then return end

		local slab, wall = shapes()
		local spawn = ents.FindByClass("info_player_start")[1]
		local from = spawn:GetPos() + Vector(0, 0, 40)
		local up = util.TraceLine({start = from, endpos = from + Vector(0, 0, 16000), mask = MASK_SOLID_BRUSHONLY}).HitPos
		origin = LerpVector(0.5, from, up)
		local floor = put("func_brush", slab, origin.x, origin.y, origin.z)
		slabTop = select(2, floor:WorldSpaceAABB()).z

		for _, s in ipairs({-1, 1}) do
			local w = put("func_brush", wall, origin.x, origin.y, slabTop)
			local mn, mx = w:WorldSpaceAABB()
			w:SetPos(w:GetPos() + Vector(0, s * ((mx.y - mn.y) / 2 + GAP / 2), 0))
		end
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end
		for _, e in ipairs(made) do if IsValid(e) then away(e) end end
	end,
	cases = {
		{
			name = "the empty doorway joins the rooms; a func_brush closes it, a locked func_door and a locked func_door_rotating do not, and no floor of the rooms is lost",
			skip = missing(),
			func = function()
				check("nothing", 2, true)

				for what, v in pairs({func_brush = {}, func_door = {spawnflags = "2048"}, func_door_rotating = {spawnflags = "2048"}}) do
					local e = put(what, wallModel(), origin.x, origin.y, slabTop, v)
					check(what, 2, what ~= "func_brush")
					away(e)
				end
			end
		},
		{
			name = "a door that opens does not cut the doorway: a func_door, a func_door_rotating, a prop_door_rotating closed and locked; with entities 0 the func_door does",
			skip = missing(),
			func = function()
				for _, class in ipairs({"func_door", "func_door_rotating"}) do
					local e = put(class, wallModel(), origin.x, origin.y, slabTop)
					check(class, 2, true)
					if class == "func_door" then check(class .. " mode 0", 0, false) end
					away(e)
				end

				local d = put("prop_door_rotating", "models/props_c17/door01_left.mdl", origin.x, origin.y, slabTop)
				d:Input("Lock")
				check("prop_door_rotating", 2, true)
			end
		},
		{
			name = "a pane in the doorway: closed with entities 2, open with 1; a named one is closed with both",
			skip = missing(),
			func = function()
				local e = put("func_breakable", wallModel(), origin.x, origin.y, slabTop, {material = "0", health = "10"})
				check("pane", 2, false)
				check("pane mode 1", 1, true)
				away(e)

				e = put("func_breakable", wallModel(), origin.x, origin.y, slabTop, {material = "0", health = "10", targetname = "t02_pane"})
				check("named pane", 2, false)
				check("named pane mode 1", 1, false)
			end
		},
		{
			name = "BUG: a glass door (a pane a func_door carries) that opens does not cut the doorway",
			skip = missing(),
			func = function()
				local d = put("func_door", wallModel(), origin.x, origin.y, slabTop)
				local pane = put("func_breakable", wallModel(), origin.x, origin.y, slabTop, {material = "0", health = "10"})
				pane:SetParent(d)
				check("glass door", 2, true)
			end
		},
		{
			name = "a crate in the doorway: fixed by the map (prop_dynamic, frozen prop_physics) it closes it; loose, or spawned by a script and frozen, it does not",
			skip = missing(),
			func = function()
				local function crate(class, kv) return put(class, CRATE, origin.x, origin.y, slabTop, kv) end

				local e = crate("prop_physics", {spawnflags = "8"})
				check("a script's frozen crate", 2, true)
				away(e)
				e = crate("prop_dynamic", {solid = "6"})
				check("a script's prop_dynamic", 2, true)
				away(e)

				byTheMap()
				e = crate("prop_dynamic", {solid = "6"})
				check("the map's prop_dynamic", 2, false)
				away(e)
				e = crate("prop_physics", {spawnflags = "8"})
				check("the map's frozen crate", 2, false)
				away(e)
				e = crate("prop_physics")
				check("the map's loose crate", 2, true)
			end
		},
		{
			name = "a brush the map switched off leaves the doorway open; the mesh made once it is back is closed",
			skip = missing(),
			func = function()
				local e = put("func_brush", wallModel(), origin.x, origin.y, slabTop)
				e:Input("Disable")
				check("disabled", 2, true)
				e:Input("Enable")
				check("enabled", 2, false)
			end
		}
	}
})
