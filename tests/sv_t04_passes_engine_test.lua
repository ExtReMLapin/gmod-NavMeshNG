-- T04 (2026-12-22): THE PASSES OVER A LOADED MESH WITH THE REAL ENGINE: the repair (sv_navrepair.lua), its stair bridges (sv_navgaplinks.lua) and the slivers (sv_navsliver.lua) on CNavAreas made by
-- navmesh.CreateNavArea and solid entities, on a flat piece of the map's floor near a spawn. The older tests of these passes run on tables that look like areas and on made-up worlds. GLuaTest format, server realm, one frame:
-- everything made here is removed at the end of its case. What the passes do to the .nav of a real map: tests/jobs/passes_engine_mesh_job.lua.

local NR, NSL, NG, NO
local undo = {}
local o -- the south-west corner of the floor of the case
local PLATE = "models/hunter/plates/plate8x8.mdl"
local CRATE = "models/props_junk/wood_crate001a.mdl" -- about 40 x 40 x 40, its origin in the middle

local function later(fn) undo[#undo + 1] = fn end

local function stub(tbl, key, fn)
	local was = tbl[key]
	later(function() tbl[key] = was end)
	tbl[key] = fn
end

local function prop(model, pos)
	local e = ents.Create("prop_dynamic")
	later(function() if IsValid(e) then e:Remove() end end)
	e:SetModel(model)
	e:SetPos(pos)
	e:SetKeyValue("solid", "6")
	e:Spawn()
	e:Activate()
	e:SetHealth(0) -- nobody breaks it: what one can break is no wall (sv_navbreak_test.lua)

	return e
end

-- a flat piece of the map's own floor, 260 x 230 u with 130 u free over it, near a spawn: the south-west corner. The world and brush entities are the only floors these passes know (their floor lines
-- are MASK_*_BRUSHONLY: the engine shows them no prop)
local found

local function flatFloor()
	if found then return Vector(found) end

	local down = {mask = MASK_NPCSOLID, collisiongroup = COLLISION_GROUP_NONE}

	local function try(x, y, z)
		local first

		for i = 0, 5 do
			for j = 0, 5 do
				down.start, down.endpos = Vector(x + i * 52, y + j * 46, z + 40), Vector(x + i * 52, y + j * 46, z - 200)
				local tr = util.TraceLine(down)

				if tr.StartSolid or not tr.HitWorld or tr.HitNormal.z < 0.999 then return end

				first = first or tr.HitPos.z

				if math.abs(tr.HitPos.z - first) > 0.1 then return end
			end
		end

		local free = util.TraceHull({start = Vector(x + 130, y + 115, first + 1), endpos = Vector(x + 130, y + 115, first + 1), mins = Vector(-140, -125, 0), maxs = Vector(140, 125, 130), mask = MASK_NPCSOLID})

		return not free.Hit and not free.StartSolid and Vector(x, y, first) or nil
	end

	for _, class in ipairs({"info_player_start", "info_player_deathmatch", "info_player_terrorist", "info_player_counterterrorist"}) do
		for _, s in ipairs(ents.FindByClass(class)) do
			local p = s:GetPos()

			for dx = -8, 8 do
				for dy = -8, 8 do
					found = try(p.x + dx * 90, p.y + dy * 90, p.z)

					if found then return Vector(found) end
				end
			end
		end
	end

	error("no flat free floor of 260 x 230 u near a spawn of this map: these cases need one (gm_construct, gm_flatgrass)")
end

-- a slab whose west edge is at x, south edge at y and top at z
local function slab(model, x, y, z)
	local p = prop(model, Vector(x, y, z))
	local mn, mx = p:WorldSpaceAABB()
	p:SetPos(p:GetPos() + Vector(x - mn.x, y - mn.y, z - mx.z))
	mn, mx = p:WorldSpaceAABB()
	assert(math.abs(mn.x - x) < 1 and math.abs(mx.z - z) < 1, "the slab is not where this test wants it")

	return mx.z - 0.05, mx, mn
end

-- a real func_brush on the floor, its middle at (x, y); nil on a map with no brush of a fit size
local function brush(x, y)
	local all = ents.GetAll()

	-- the thinnest first: both ends of a walk through it are on free floor
	table.sort(all, function(p, q)
		local a, b = p:OBBMaxs() - p:OBBMins(), q:OBBMaxs() - q:OBBMins()
		a, b = math.min(a.x, a.y), math.min(b.x, b.y)

		if a ~= b then return a < b end

		return p:EntIndex() < q:EntIndex()
	end)

	for _, e in ipairs(all) do
		local s = e:OBBMaxs() - e:OBBMins()

		if string.sub(e:GetModel() or "", 1, 1) == "*" and s.z > 45 and s.x < 340 and s.y < 340 then
			local b = ents.Create("func_brush")
			later(function() if IsValid(b) then b:Remove() end end)
			b:SetModel(e:GetModel())
			b:Spawn()
			b:Activate()

			if s.y < s.x then b:SetAngles(Angle(0, 90, 0)) end -- thin along x

			local mn, mx = b:WorldSpaceAABB()
			b:SetPos(b:GetPos() + Vector(x, y, o.z + 2 + (mx.z - mn.z) / 2) - (mn + mx) / 2)
			local p = Vector(x, y, o.z + 35)

			-- a hollow brush or a trigger's is no wall in its middle: the next one
			if util.TraceLine({start = p, endpos = p + Vector(0, 0, 1), mask = MASK_NPCSOLID_BRUSHONLY}).Entity == b then return b end

			b:SetNotSolid(true)
		end
	end
end

-- the low ceiling over passage 3 alone (47 x 95 u), its underside h u over the floor
local function ceiling(h)
	local _, mx, mn = slab("models/hunter/plates/plate1x2.mdl", o.x + 99, o.y + 12, o.z + h + 4)
	local east, north = mx.x - o.x, mx.y - o.y
	assert(east > 135 and north > 80 and north < 148, "the ceiling is not over passage 3 alone")

	return mn.z - o.z
end

local mesh -- the areas of the case, what the passes see

local function area(x0, y0, x1, y1, z, attr)
	local a = navmesh.CreateNavArea(Vector(o.x + x0, o.y + y0, z or o.z), Vector(o.x + x1, o.y + y1, z or o.z))
	assert(IsValid(a), "no area made")
	later(function() if IsValid(a) then a:Remove() end end)

	if attr then a:SetAttributes(attr) end

	mesh[#mesh + 1] = a

	return a
end

local function both(a, b) a:ConnectTo(b) b:ConnectTo(a) end

-- every directed link between the areas of the case, sorted
local function links()
	local name, list = {}, {}

	for i, a in ipairs(mesh) do if IsValid(a) then name[a:GetID()] = i end end

	for i, a in ipairs(mesh) do
		for _, b in ipairs(IsValid(a) and a:GetAdjacentAreas() or {}) do list[#list + 1] = i .. ">" .. (name[b:GetID()] or "?") end
	end

	table.sort(list)

	return table.concat(list, " ")
end

local function crate(x, y) return prop(CRATE, Vector(o.x + x, o.y + y, o.z + 21)) end

-- the flight is made of props (a map makes it of world brushes): the ground line sees them, nothing else is changed
local function seePropsAsGround()
	stub(NG.State, "Ground", function(x, y, top, bottom)
		local tr = util.TraceLine({start = Vector(x, y, top), endpos = Vector(x, y, bottom), mask = MASK_NPCSOLID})

		return not tr.StartSolid and tr.Hit and tr.HitPos.z or false
	end)
end

local function ofTheMap() stub(FindMetaTable("Entity"), "CreatedByMap", function() return true end) end

-- 1 and 2: floors; 3: the narrow passage between them where the crate stands; 4: another passage, free. 2 > 3 has no way back: the mapper's (or the engine's) choice
local function twoPassages(attr)
	area(10, 10, 110, 210)
	area(135, 10, 235, 210)
	area(110, 40, 135, 80, nil, attr)
	area(110, 150, 135, 200)
	both(mesh[1], mesh[3])
	mesh[2]:ConnectTo(mesh[3])
	both(mesh[1], mesh[4])
	both(mesh[2], mesh[4])
end

-- 1 and 2 touch with no link, 40 u of common edge; 3 keeps 1 from being an island
local function gap()
	area(10, 40, 110, 80)
	area(110, 40, 210, 80)
	area(10, 80, 110, 200)
	both(mesh[1], mesh[3])
end

return ({
	groupName = "NavMeshNG passes over a loaded mesh, real areas and entities (T04, server)",
	beforeEach = function()
		undo, mesh = {}, {}
		o = flatFloor() -- first: nothing is stubbed yet if the map has none
		NR, NSL, NG = NavMeshNG.NavRepair, NavMeshNG.NavSliver, NavMeshNG.NavGapLinks
		NO = NavMeshNG.Require("NavObstacle")
		NavMeshNG.Require("NavLint")
		stub(NavMeshNG, "Host", nil) -- this addon alone

		for _, pass in ipairs({NR, NSL}) do
			pass.Reset()
			stub(pass.State, "Areas", function() return mesh end)
			stub(pass.State, "Source", function() return "engine" end)
			stub(pass.State, "Busy", function() return false end)
			stub(pass.State, "Print", function() end)
		end

		-- the bridge areas are the case's too: Undo looks for them in the list of the areas
		local create = NR.State.CreateArea
		stub(NR.State, "CreateArea", function(...)
			local a = create(...)
			later(function() if IsValid(a) then a:Remove() end end)
			mesh[#mesh + 1] = a

			return a
		end)

		stub(NSL.State, "Repairing", function() return false end)
	end,
	afterEach = function()
		NR.Reset()
		NSL.Reset()

		for i = #undo, 1, -1 do undo[i]() end
	end,
	cases = {
		{
			name = "slivers: a passage a prop of the map fills is cut off, every link to it and from it and no other; Undo gives back exactly the engine's links, the one-way one included",
			func = function()
				twoPassages()
				local first = links()
				ofTheMap()
				crate(122, 60)
				local r = NSL.Run({})

				expect(r.isolate).to.equal(1)
				expect(r.removed).to.equal(3)
				expect(links()).to.equal("1>4 2>4 4>1 4>2")
				expect(NSL.Undo()).to.equal(3)
				expect(links()).to.equal(first)
			end
		},
		{
			name = "slivers: the same passage with a prop a script or a player spawned in it stays (it is gone tomorrow), and with nothing in it",
			func = function()
				twoPassages()
				local first = links()
				expect(NSL.Run({}).removed).to.equal(0)
				NSL.Reset()
				crate(122, 60)
				expect(NSL.Run({}).removed).to.equal(0)
				expect(links()).to.equal(first)
			end
		},
		{
			name = "slivers: a narrow passage for a CROUCHED body (NAV_MESH_CROUCH, 60 u under the ceiling: a vent) is not a sliver; the generator makes such areas, a crouched body walks them",
			func = function()
				twoPassages(NAV_MESH_CROUCH)
				local first = links()
				ofTheMap()
				expect(ceiling(60) > 55).to.beTrue() -- 18 to 45 (NG.CROUCH_HEIGHT) is free, 18 to 72 is not
				local W = NavMeshNG.Require("NavGen").TraceWorld({entities = 2})
				expect(W.fits(o.x + 122, o.y + 60, o.z)).to.beFalse()
				expect(W.fitsLow(o.x + 122, o.y + 60, o.z)).to.beTrue()

				local r = NSL.Run({})
				expect(r.isolate).to.equal(0)
				expect(links()).to.equal(first)
			end
		},
		{
			name = "slivers: a passage lower than a crouched body (30 u) is cut off, marked for crouching or not",
			func = function()
				twoPassages(NAV_MESH_CROUCH)
				ofTheMap()
				ceiling(30)
				expect(NSL.Run({}).isolate).to.equal(1)
				expect(#mesh[3]:GetAdjacentAreas()).to.equal(0)
			end
		},
		{
			name = "repair: two real areas that touch get their link each way, the second run changes nothing, Undo gives the first mesh back",
			func = function()
				gap()
				local first = links()
				expect(NR.Run({}).added).to.equal(2)
				expect(links()).to.equal("1>2 1>3 2>1 3>1")
				expect(NR.Run({}).skipped).to.equal("already repaired")
				expect(NR.Undo()).to.equal(2)
				expect(links()).to.equal(first)
			end
		},
		{
			name = "repair: no link through a brush entity (func_brush)",
			func = function()
				gap()
				local first = links()

				if not brush(o.x + 110, o.y + 60) then return end -- a map with no brush of that size

				local r = NR.Run({})
				expect(r.added).to.equal(0)
				expect(r.refused.entity).to.equal(1)
				expect(links()).to.equal(first)
			end
		},
		{
			name = "repair: no link through a prop the map fixed in place either: the rule of the generator and of the slivers (B.PropFixed); a script's prop does not count",
			func = function()
				gap()
				crate(110, 60)
				expect(NR.Run({}).added).to.equal(2)
				NR.Undo()
				NR.Reset()
				ofTheMap()
				local r = NR.Run({})
				expect(r.added).to.equal(0)
				expect(r.refused.entity).to.equal(1)
			end
		},
		{
			name = "stair gap: a flight of 16 u risers the engine linked down only gets a real bridge area between its two areas, joined both ways; Undo removes the area and its links",
			func = function()
				seePropsAsGround()
				local mid = slab(PLATE, o.x + 110, o.y - 60, o.z + 16)
				local top = slab(PLATE, o.x + 135, o.y - 60, mid + 16)
				area(10, 40, 110, 140)
				area(135, 40, 235, 140, top)
				mesh[2]:ConnectTo(mesh[1])
				local count = navmesh.GetNavAreaCount()
				local r = NR.Run({})

				expect(r.stairs).to.equal(1)
				expect(navmesh.GetNavAreaCount()).to.equal(count + 1)
				local bridge = mesh[3]
				expect(IsValid(bridge)).to.beTrue()
				expect(bridge:IsConnected(mesh[1])).to.beTrue()
				expect(bridge:IsConnected(mesh[2])).to.beTrue()
				expect(mesh[2]:IsConnected(bridge)).to.beTrue()
				expect(math.abs(bridge:GetZ(Vector(o.x + 111, o.y + 90, 0)) - o.z) < 3).to.beTrue()
				expect(math.abs(bridge:GetZ(Vector(o.x + 134, o.y + 90, 0)) - top) < 3).to.beTrue()

				-- the engine takes an area away at the next frame: what is seen now is the call, and the links
				local gone
				local remove = NR.State.RemoveArea
				stub(NR.State, "RemoveArea", function(a) gone = a return remove(a) end)
				expect(NR.Undo()).to.equal(4)
				expect(gone == bridge).to.beTrue()
				expect(links()).to.equal("2>1")
			end
		},
		{
			name = "stair gap: a cliff of the same height (no step between) keeps its one way down",
			func = function()
				seePropsAsGround()
				local top = slab(PLATE, o.x + 134, o.y - 60, o.z + 32) -- 1 u under the area: the line at its very edge sees the top
				area(10, 40, 110, 140)
				area(135, 40, 235, 140, top)
				mesh[2]:ConnectTo(mesh[1])
				local count = navmesh.GetNavAreaCount()
				local r = NR.Run({})
				expect(r.stairs).to.equal(0)
				expect(r.stairsRefused == nil or r.stairsRefused.ground == nil or r.stairsRefused.ground == 1).to.beTrue()
				expect(navmesh.GetNavAreaCount()).to.equal(count)
				expect(links()).to.equal("2>1")
			end
		},
		{
			name = "blocked marks: a real area with a brush entity over its centre is blocked for NB.State.Test, one with a prop is not (the engine's own test sees no prop), nor a free one; the mark does not leave NAV_MESH_NAV_BLOCKER behind",
			func = function()
				local NB = NavMeshNG.NavBlocked
				area(10, 10, 110, 110)
				area(160, 10, 260, 110)
				expect(NB.State.Test(mesh[1])).to.beFalse()
				crate(210, 60)

				if not brush(o.x + 60, o.y + 60) then return end -- a map with no brush of that size

				expect(NB.State.Test(mesh[1])).to.beTrue()
				expect(NB.State.Test(mesh[2])).to.beFalse()
				NB.Mark(mesh[1])
				expect(mesh[1]:IsBlocked()).to.beTrue()
				expect(bit.band(mesh[1]:GetAttributes(), 65536)).to.equal(0)
				expect(mesh[2]:IsBlocked()).to.beFalse()
			end
		}
	}
})
