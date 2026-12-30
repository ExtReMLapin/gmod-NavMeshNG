-- THE SCAN OF THE ROOMS (lua/navmeshng/sv_roomscan.lua), GLuaTest, server realm. The level is made up: boxes, and lines that meet them as the engine's do. Nothing of the loaded map is read.
--   RoomScan.World(raw) / Leaf(rec, byId) are pure; Run(yield, progress) -> World, info; Shoot(...) -> bool

local S
local saved, level

local G = 16
local SEAMS = {"Trace", "Hull", "InWorld", "Areas", "Entities", "Ladders", "Bounds", "Solid", "Nearest", "Under", "Ways", "shotBlocks", "MAX_CELLS"}

-- ------------------------------------------------------------------------------------------------------------------------------------
-- The made-up level: level.boxes[i] = {x0, y0, z0, x1, y1, z1, sky, ent, crust}; crust = only the top face is there, for a line that comes from above (terrain)

local function allowed(q, ent)
	if not ent then return true end

	for _, e in ipairs(q.filter or {}) do
		if e == ent then return true end
	end

	return false
end

local function sweep(q, mins, maxs)
	local a, b = {q.start.x, q.start.y, q.start.z}, {q.endpos.x, q.endpos.y, q.endpos.z}
	local lo, hi = {mins.x, mins.y, mins.z}, {maxs.x, maxs.y, maxs.z}
	local best, hit, axis, left, solid, all = 1, nil, 3, 0, false, false

	for _, box in ipairs(level.boxes) do
		if allowed(q, box.ent) and not (box.see and q.mask == MASK_BLOCKLOS) then
			local t0, t1, k0 = -math.huge, math.huge, 3

			for k = 1, 3 do
				local d, u, v = b[k] - a[k], box[k] - hi[k], box[k + 3] - lo[k]

				if d == 0 then
					if a[k] <= u or a[k] >= v then t0 = math.huge end
				else
					local s, e = (u - a[k]) / d, (v - a[k]) / d
					if s > e then s, e = e, s end
					if s > t0 then t0, k0 = s, k end
					t1 = math.min(t1, e)
				end
			end

			if t0 < t1 and t1 > 0 and t0 < 1 then
				if box.crust then
					local under = box[6] - a[3]

					-- the engine meets the terrain again, at once, from just under its face
					if box.sticky and under > 0 and under < 12 and a[1] > box[1] and a[1] < box[4] and a[2] > box[2] and a[2] < box[5] and b[3] < a[3] then
						best, hit, axis = 0, box, 3
					elseif k0 == 3 and t0 >= 0 and b[3] < a[3] and t0 < best then
						best, hit, axis = t0, box, 3
					end
				elseif t0 < 0 then
					solid, left, all = true, math.max(left, math.min(t1, 1)), all or t1 >= 1
				elseif t0 < best then
					best, hit, axis = t0, box, k0
				end
			end
		end
	end

	local tr = q.output or {}
	tr.StartSolid, tr.AllSolid, tr.FractionLeftSolid = solid, all, solid and left or 0
	tr.Hit = solid or hit ~= nil
	tr.Fraction = solid and 0 or best
	tr.HitSky = not solid and hit ~= nil and hit.sky == true
	tr.HitNormal = Vector(0, 0, not solid and hit and axis == 3 and (b[3] < a[3] and 1 or -1) or 0)
	tr.HitTexture = hit and hit.crust and "**displacement**" or hit and hit.paint and "BRICK/BRICKWALL048A" or "TOOLS/TOOLSNODRAW" -- what no player was meant to see
	tr.Contents = CONTENTS_SOLID
	tr.Entity = hit and hit.ent
	level.lines = level.lines + 1

	return tr
end

local ZERO = Vector(0, 0, 0)

local function box(x0, y0, z0, x1, y1, z1, more)
	local b = {x0, y0, z0, x1, y1, z1}
	for k, v in pairs(more or {}) do b[k] = v end
	level.boxes[#level.boxes + 1] = b

	return b
end

-- a closed world: a slab under it, the sky over it, four walls
local function ground(w, h, top)
	level.size = {w, h, top}
	box(-32, -32, -32, w + 32, h + 32, 0)
	box(-32, -32, top, w + 32, h + 32, top + 32, {sky = true})
	box(-32, -32, 0, 0, h + 32, top)
	box(w, -32, 0, w + 32, h + 32, top)
	box(0, -32, 0, w, 0, top)
	box(0, h, 0, w, h + 32, top)
end

-- walls 8 u thick on the inside of x0..x1, y0..y1 and a roof
local function house(x0, y0, x1, y1, height, roofless)
	box(x0, y0, 0, x0 + 8, y1, height)
	box(x1 - 8, y0, 0, x1, y1, height)
	box(x0, y0, 0, x1, y0 + 8, height)
	box(x0, y1 - 8, 0, x1, y1, height)
	if not roofless then box(x0, y0, height, x1, y1, height + 8) end
end

-- a hole x0..x1 in the wall on the row y (a wall 8 u thick), the wall is cut in two
local function doorway(wall, x0, x1, top)
	local w, h = wall[4], wall[6]
	wall[4] = x0
	box(x1, wall[2], wall[3], w, wall[5], h)
	if top and top < h then box(x0, wall[2], top, x1, wall[5], h) end
end

local function area(x0, y0, x1, y1, z)
	local a = {
		GetCorner = function(a, i)
			if a.gone then error("Tried to use a NULL CNavArea!") end

			return i == 0 and Vector(x0, y0, z) or Vector(x1, y1, z)
		end,
		IsValid = function(a) return not a.gone end,
		GetZ = function() return z end,
		next = {},
		steps = {},
	}
	a.GetAdjacentAreas = function() return a.next end
	a.GetLadders = function() return a.steps end
	level.areas[#level.areas + 1] = a

	return a
end

local function entity(class, more)
	local id = #level.entities + 1
	local e = {vars = {}, pos = Vector(0, 0, 0), yaw = 0, lo = Vector(0, 0, 0), hi = Vector(0, 0, 0), solid = true}
	for k, v in pairs(more or {}) do e[k] = v end
	e.IsValid = function() return true end
	e.GetClass = function() return class end
	e.CreatedByMap = function() return not e.spawned end
	e.EntIndex = function() return id end
	e.MapCreationID = function() return 1000 + id end
	e.GetPos = function() return e.pos end
	e.GetAngles = function() return Angle(0, e.yaw, 0) end
	e.GetLocalPos, e.GetLocalAngles = e.GetPos, e.GetAngles
	e.OBBMins = function() return e.lo end
	e.OBBMaxs = function() return e.hi end
	e.GetParent = function() return e.parent or NULL end
	e.GetInternalVariable = function(_, k) return e.vars[k] end
	e.HasSpawnFlags = function() return false end
	e.IsSolid = function() return e.solid end
	e.WorldSpaceCenter = function() return e.pos + (e.lo + e.hi) / 2 end
	e.Health = function() return e.health or 0 end
	e.WorldSpaceAABB = function() return e.pos + e.lo, e.pos + e.hi end
	level.entities[id] = e

	return e
end

local function run()
	return S.Run(function() level.rests = level.rests + 1 end)
end

-- the cell of the World over (x, y) with its floor nearest to z
local function cell(W, x, y, z)
	local best

	for i = 1, W.n do
		if math.abs(W.x0 + W.ix[i] * G - x) <= 8 and math.abs(W.y0 + W.iy[i] * G - y) <= 8 and math.abs(W.f[i] - (z or 0)) < 8 then best = i end
	end

	return best
end

local function linkOf(W, i, j)
	for l = 1, W.m do
		if W.a[l] == i and W.b[l] == j or W.a[l] == j and W.b[l] == i then return l end
	end
end

local function count(list, want)
	local n = 0
	for _, v in ipairs(list) do if v == want then n = n + 1 end end

	return n
end

-- ------------------------------------------------------------------------------------------------------------------------------------
-- A raw scan drawn as text, for the pure part: one row of columns, "." = floor under a roof, "s" = under the sky; f = the floors; every link is free unless walls[i] says its bits

local function drawn(text, f, walls)
	local raw = {n = #text, m = #text - 1, x0 = 8, y0 = 8, f = {}, c = {}, pos = {}, flag = {}, link = {}}

	for i = 1, #text do
		raw.f[i], raw.c[i], raw.pos[i] = f and f[i] or 0, 200, i * 65536 + 5
		raw.flag[i] = 4 + 8 + (text:sub(i, i) == "s" and 1 or 0)
		if i > 1 then raw.link[i - 1] = S.Pack(i - 1, i, 0, walls and walls[i - 1] or 255) end
	end

	return raw
end

return ({
	groupName = "RoomScan: the floors, ceilings and walls of the roofed places (server)",
	beforeAll = function()
		if not NavMeshNG.RoomScan then NavMeshNG.Include("navmeshng/sv_roomscan.lua") end
		S = NavMeshNG.RoomScan
	end,
	beforeEach = function()
		saved = {}
		for _, k in ipairs(SEAMS) do saved[k] = S[k] end
		level = {boxes = {}, areas = {}, entities = {}, lines = 0, rests = 0, size = {0, 0, 0}}
		S.Trace = function(q) return sweep(q, ZERO, ZERO) end
		S.Hull = function(q) return sweep(q, q.mins, q.maxs) end
		S.InWorld = function(p) return p.x > 0 and p.y > 0 and p.z > 0 and p.x < level.size[1] and p.y < level.size[2] and p.z < level.size[3] end
		S.Areas = function() return level.areas end
		S.Entities = function() return level.entities end
		S.Ladders = function() return level.ladders or {} end
		S.Bounds = function() return Vector(-32, -32, -32), Vector(level.size[1] + 32, level.size[2] + 32, level.size[3] + 32) end
		S.Solid = function(e) return e.fixed == true end
		S.Nearest = function(p)
			for _, a in ipairs(level.areas) do
				local lo, hi = a:GetCorner(0), a:GetCorner(2)
				if p.x >= lo.x and p.x <= hi.x and p.y >= lo.y and p.y <= hi.y and math.abs(p.z - lo.z) <= 100 then return a end
			end
		end
		S.Ways = function() return {} end
		S.Under = function(p, depth)
			local best

			for _, a in ipairs(level.areas) do
				if a.gone then continue end

				local lo, hi, z = a:GetCorner(0), a:GetCorner(2), a:GetZ(p)
				if p.x >= lo.x and p.x <= hi.x and p.y >= lo.y and p.y <= hi.y and z <= p.z and z >= p.z - depth and (not best or z > best:GetZ(p)) then best = a end
			end

			return best
		end
	end,
	afterEach = function()
		for _, k in ipairs(SEAMS) do S[k] = saved[k] end
	end,
	cases = {
		{
			name = "a map without a navmesh or without a roof gives an empty World",
			func = function()
				ground(640, 640, 512)
				local W, info = run()
				expect(W.n).to.equal(0)
				expect(W.m).to.equal(0)
				area(0, 0, 640, 640, 0)
				W, info = run()
				expect(W.n).to.equal(0)
				expect(W.m).to.equal(0)
				expect(#W.doors).to.equal(0)
				expect(info.columns).to.equal(0)
			end
		},
		{
			name = "the cells past the first million keep their links and their falls (rp_nycity has two million)",
			func = function()
				local first = 2 ^ 20
				local raw = {n = first + 3, m = 2, x0 = 8, y0 = 8, f = {}, c = {}, pos = {}, flag = {}, link = {}}

				for i = 1, raw.n do raw.f[i], raw.c[i], raw.pos[i], raw.flag[i] = 0, 200, 65536 + 5, 0 end

				-- three cells in a row; the last one is 100 lower and has no mesh: only the fall leads to it
				for k = 1, 3 do raw.pos[first + k], raw.flag[first + k] = k * 65536 + 5, 4 + 8 + (k < 3 and 64 or 0) end

				raw.f[first + 3] = -100
				raw.link[1], raw.link[2] = S.Pack(first + 1, first + 2, 0, 255), S.Pack(first + 2, first + 3, 0, 255)
				local W = S.World(raw)
				expect(W.n).to.equal(3)
				expect(W.m).to.equal(2)
				expect(table.concat(W.f, " ")).to.equal("0 0 -100")
				expect(table.concat(W.a, " ") .. " / " .. table.concat(W.b, " ")).to.equal("1 2 / 2 3")
				expect(S.MAX_CELLS).to.equal(jit.arch == "x64" and 4000000 or 1000000)
			end
		},
		{
			name = "a scan that stops at its largest number of cells says so",
			func = function()
				ground(640, 640, 512)
				house(64, 64, 576, 576, 200)
				area(80, 80, 560, 560, 0)
				local _, info = run()
				expect(info.full).to.beFalse()
				S.MAX_CELLS = 300
				_, info = run()
				expect(info.full).to.beTrue()
				expect(info.cells).to.equal(300)
			end
		},
		{
			name = "a closed room: all its cells, its height, and nothing outside",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 512, 512, 128)
				area(270, 270, 330, 330, 0)
				local W, info = run()
				expect(W.n).to.equal(15 * 15) -- the columns at 264.31 .. 488.31 stand between the walls at 264 and 504
				expect(count(W.sky, false)).to.equal(W.n)
				expect(count(W.fill, true)).to.equal(0)
				expect(W.f[1]).to.equal(0)
				expect(W.c[1]).to.equal(128)
				expect(W.m).to.equal(2 * 15 * 14)
				expect(count(W.walk, 15)).to.equal(W.m)
				expect(count(W.see, 15)).to.equal(W.m)
				expect(math.abs(W.x0 - 264.31) < 0.001).to.beTrue()
				expect(info.columns < 400).to.beTrue()
				expect(level.rests > 200).to.beTrue()
			end
		},
		{
			name = "an open doorway: three columns of open ground, no more",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 512, 512, 128)
				doorway(level.boxes[9], 352, 400, 108)
				area(270, 270, 330, 330, 0)
				local W, info = run()
				expect(cell(W, 376, 240) ~= nil).to.beTrue()
				expect(W.sky[cell(W, 376, 240)]).to.beTrue()
				expect(cell(W, 376, 212) ~= nil).to.beTrue()
				expect(cell(W, 376, 180)).to.equal(nil)
				expect(info.cut).to.equal(0)
				-- the lintel stops the line 8 u under the ceiling of the room
				expect(W.walk[linkOf(W, cell(W, 376, 248), cell(W, 376, 264))]).to.equal(7)
				expect(W.walk[linkOf(W, cell(W, 376, 280), cell(W, 376, 264))]).to.equal(15)
			end
		},
		{
			name = "the mesh in the open air does not call the scan there",
			func = function()
				ground(4096, 4096, 512)
				house(256, 256, 512, 512, 128)
				area(0, 0, 4096, 4096, 0)
				local W, info = run()
				expect(W.n).to.equal(15 * 15)
				expect(info.columns < 400).to.beTrue()
				expect(info.traces < 20000).to.beTrue()
			end
		},
		{
			name = "a skylight is read whole, the strip round a kiosk is followed until it is larger than its roof",
			func = function()
				ground(2048, 2048, 512)
				-- a hall 480 x 480 with a hole of 160 x 160 in the middle of its roof
				house(256, 256, 736, 736, 128, true)
				box(256, 256, 128, 736, 416, 136)
				box(256, 576, 128, 736, 736, 136)
				box(256, 416, 128, 416, 576, 136)
				box(576, 416, 128, 736, 576, 136)
				-- a roof on four posts in the open
				box(1200, 1200, 128, 1520, 1520, 136)
				area(270, 270, 330, 330, 0)
				area(1220, 1220, 1500, 1500, 0)
				local W, info = run()
				local hole, out, kiosk = 0, 0, 0

				for i = 1, W.n do
					local inHall = W.x0 + W.ix[i] * G < 800

					if W.sky[i] then
						if inHall then hole = hole + 1 else out = out + 1 end
					elseif not inHall then
						kiosk = kiosk + 1
					end
				end

				expect(hole).to.equal(100)
				expect(kiosk).to.equal(400)
				expect(out > kiosk).to.beTrue()
				expect(info.cut).to.equal(0)
				expect(out < 3 * kiosk).to.beTrue()
			end
		},
		{
			name = "a table is furniture even when the mesh has an area on it, a gallery is a floor",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 768, 768, 300)
				box(400, 400, 0, 464, 464, 40)
				box(264, 600, 120, 760, 760, 128)
				area(270, 270, 330, 330, 0)
				area(404, 404, 460, 460, 40)
				area(270, 610, 750, 750, 128)
				local W = run()
				local t = cell(W, 430, 430, 40)
				expect(t ~= nil).to.beTrue()
				expect(W.fill[t]).to.beTrue()
				expect(W.fill[cell(W, 300, 300)]).to.beFalse()
				expect(W.fill[cell(W, 500, 700, 128)]).to.beFalse()
				expect(count(W.fill, true)).to.equal(16)
			end
		},
		{
			name = "a door that stands open is not in the way, its leaf is read closed",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 512, 512, 128)
				doorway(level.boxes[9], 352, 400, 108)
				local e = entity("prop_door_rotating", {pos = Vector(352, 260, 54), yaw = 90, lo = Vector(-2, -1, -54), hi = Vector(48, 1, 54), vars = {m_angRotationClosed = Angle(0, 0, 0)}})
				box(350, 260, 0, 354, 308, 108, {ent = e})
				area(270, 270, 330, 330, 0)
				local W = run()
				expect(#W.doors).to.equal(1)
				expect(W.doors[1].id).to.equal(1001)
				expect(math.abs(W.doors[1].seg[3] - 400) < 0.01).to.beTrue()
				expect(math.abs(W.doors[1].seg[4] - 260) < 0.01).to.beTrue()
				-- three links cross the closed leaf, along y
				expect(count(W.door, 1)).to.equal(3)
				local l = linkOf(W, cell(W, 376, 248), cell(W, 376, 264))
				expect(W.door[l]).to.equal(1)
				expect(W.walk[l]).to.equal(7)
				-- the open leaf hides nothing in the room
				expect(count(W.sky, false)).to.equal(15 * 15)
			end
		},
		{
			name = "what the map fixed in place is a wall, a loose prop is not there",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 512, 512, 128)
				local fixed = entity("prop_dynamic", {fixed = true, lo = Vector(300, 256, 0), hi = Vector(304, 512, 128)})
				local loose = entity("prop_physics", {lo = Vector(400, 256, 0), hi = Vector(440, 512, 128)})
				box(300, 256, 0, 304, 512, 128, {ent = fixed})
				box(400, 256, 0, 440, 512, 128, {ent = loose})
				area(330, 270, 390, 330, 0)
				local W = run()
				expect(cell(W, 420, 400) ~= nil).to.beTrue()
				expect(cell(W, 280, 400)).to.equal(nil)
				expect(W.n).to.equal(12 * 15)
			end
		},
		{
			name = "the hollow under terrain is no place",
			func = function()
				ground(1024, 1024, 512)
				box(0, 0, 0, 1024, 1024, 100, {crust = true})
				box(256, 256, 228, 512, 512, 236)
				area(260, 260, 500, 500, 100)
				local W = run()
				expect(W.n > 200).to.beTrue()
				for i = 1, W.n do expect(W.f[i]).to.equal(100) end
				expect(count(W.disp, true)).to.equal(W.n)
			end
		},
		{
			name = "a pane stops the feet and not the eyes, a hole lets a bullet through",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 768, 512, 128)
				local wall = box(496, 256, 0, 504, 512, 128)
				wall[5] = 336
				box(496, 400, 0, 504, 512, 128)
				local e = entity("func_breakable", {lo = Vector(499, 336, 0), hi = Vector(501, 400, 128), health = 5, vars = {m_Material = 0, m_takedamage = 2}})
				box(499, 336, 0, 501, 400, 128, {ent = e})
				area(270, 270, 330, 330, 0)
				local W = run()
				expect(#W.panes).to.equal(1)
				expect(W.panes[1].kind).to.equal("breakable")
				local l = linkOf(W, cell(W, 492, 360), cell(W, 508, 360))
				expect(W.walk[l]).to.equal(0)
				expect(W.see[l]).to.equal(15)
				expect(cell(W, 700, 300) ~= nil).to.beTrue()
				expect(S.Shoot(500, 336, 500, 400, 0, 128)).to.beTrue()
				expect(S.Shoot(500, 264, 500, 330, 0, 128)).to.beFalse()
				-- the same pane in glass that does not break
				e.vars.m_Material = 7
				W = run()
				expect(W.panes[1].kind).to.equal("solid")
				expect(S.Shoot(500, 336, 500, 400, 0, 128)).to.beFalse()
			end
		},
		{
			name = "one rule for the glass: which entity is a pane, and does a shot break it",
			func = function()
				local function glass(class, material, health, takedamage) return tostring(S.Glass(entity(class, {health = health or 5, vars = {m_Material = material, m_takedamage = takedamage or 2}}))) end
				expect(glass("func_breakable", 0)).to.equal("breakable")
				expect(glass("func_breakable", 0, 0)).to.equal("solid")
				expect(glass("func_breakable", 0, 5, 0)).to.equal("solid")
				expect(glass("func_breakable", 7)).to.equal("solid")
				expect(glass("func_breakable", 1)).to.equal("nil")
				expect(glass("func_breakable_surf", nil, 0)).to.equal("breakable")
				expect(glass("func_brush", 0)).to.equal("nil")
			end
		},
		{
			name = "a func_breakable that is no glass: a wall when nobody can break it (the rule of the generator), none when a shot or an output of the map does, nor when a script made it",
			func = function()
				S.Solid = saved.Solid
				ground(1024, 1024, 512)
				house(256, 256, 768, 512, 128)
				local wall = box(496, 256, 0, 504, 512, 128)
				wall[5] = 336
				box(496, 400, 0, 504, 512, 128)
				local e = entity("func_breakable", {lo = Vector(499, 336, 0), hi = Vector(501, 400, 128), health = 0, vars = {m_Material = 1, m_takedamage = 2}})
				e.name = ""
				e.GetName = function() return e.name end
				e.IsMarkedForDeletion = function() return false end
				box(499, 336, 0, 501, 400, 128, {ent = e})
				area(270, 270, 330, 330, 0)

				-- does the scan go through it, does a bullet
				local function through()
					local W = run()
					expect(#W.panes).to.equal(0)

					return tostring(cell(W, 700, 300) ~= nil) .. " " .. tostring(S.Shoot(500, 336, 500, 400, 0, 128))
				end

				expect(through()).to.equal("false false")
				e.health, e.vars.m_takedamage = 5, 0
				expect(through()).to.equal("false false")
				e.name = "the_map_breaks_it"
				expect(through()).to.equal("true true")
				e.name, e.vars.m_takedamage = "", 2
				expect(through()).to.equal("true true")
				-- what carries it takes it along when it goes, a func_brush too
				local plank = entity("func_breakable", {health = 5, vars = {m_Material = 1, m_takedamage = 2}})
				plank.GetName, plank.IsMarkedForDeletion = e.GetName, e.IsMarkedForDeletion
				e.health, e.parent = 0, plank
				expect(through()).to.equal("true true")
				e.GetClass = function() return "func_brush" end
				expect(through()).to.equal("true true")
				plank.health = 0
				expect(through()).to.equal("false false")
				e.GetClass, e.parent = plank.GetClass, nil
				expect(through()).to.equal("false false")
				e.spawned = true
				expect(through()).to.equal("true true")
			end
		},
		{
			name = "a hole in the floor over an empty slab as large as the map: the scan stays near the mesh and the slab is no place",
			func = function()
				level.size = {4096, 4096, 1200}
				box(-32, -32, -32, 4128, 4128, 0)
				box(-32, -32, 1200, 4128, 4128, 1232, {sky = true})
				box(-32, -32, 256, 1024, 4128, 600)
				box(1088, -32, 256, 4128, 4128, 600)
				box(1024, -32, 256, 1088, 1024, 600)
				box(1024, 1088, 256, 1088, 4128, 600)
				box(960, 960, 600, 968, 1300, 728)
				box(1292, 960, 600, 1300, 1300, 728)
				box(960, 960, 600, 1300, 968, 728)
				box(960, 1292, 600, 1300, 1300, 728)
				box(960, 960, 728, 1300, 1300, 736)
				area(1100, 1100, 1280, 1280, 600)
				local W, info = run()
				expect(W.n > 300).to.beTrue()
				expect(count(W.f, 0)).to.equal(0)
				expect(info.columns < 5000).to.beTrue()
			end
		},
		{
			name = "a piece of mesh with nothing in it (a hollow of the map) is not scanned; a door, a spawn or a link to a piece that has one keeps it",
			func = function()
				ground(2048, 1024, 512)
				house(256, 256, 512, 512, 128)
				house(768, 256, 1024, 512, 128)
				house(1280, 256, 1536, 512, 128)
				local a, b, c = area(270, 270, 330, 330, 0), area(780, 270, 840, 330, 0), area(1300, 270, 1360, 330, 0)
				-- nothing marks any piece: all of them count
				expect((run()).n).to.equal(3 * 225)
				entity("info_player_start", {pos = Vector(300, 300, 8)})
				local W, info = run()
				expect(W.n).to.equal(225)
				expect(cell(W, 300, 300) ~= nil).to.beTrue()
				expect(info.empty).to.equal(2)
				-- what sits in the walls of a map or came with the players proves nothing
				entity("npc_antlion_grub", {pos = Vector(800, 300, 8)})
				entity("prop_physics", {pos = Vector(800, 300, 8), spawned = true})
				expect((run()).n).to.equal(225)
				entity("prop_physics", {pos = Vector(800, 300, 8)})
				expect((run()).n).to.equal(2 * 225)
				-- a drop goes one way: from the hollow into the house is not a way into the hollow; a ladder goes both ways
				level.entities[4] = nil
				b.next = {a}
				expect((run()).n).to.equal(225)
				b.next, a.next = {}, {b}
				expect((run()).n).to.equal(2 * 225)
				b.steps, c.steps = {{GetID = function() return 7 end}}, {{GetID = function() return 7 end}}
				expect((run()).n).to.equal(3 * 225)
			end
		},
		{
			-- the owner, 2026-12-29, gm_late: two rooms behind two locked doors had no room, the nearest area to the middle of each door was the corridor's
			name = "a door leads to both its sides: what is behind a locked one is a place too, even with a bare ceiling",
			func = function()
				for _, turned in ipairs({false, true}) do
					level.boxes, level.areas, level.entities = {}, {}, {}
					ground(1024, 1024, 512)

					if turned then
						house(256, 256, 384, 512, 128)
						house(376, 256, 512, 512, 128)
						area(270, 270, 370, 500, 0)
						area(386, 270, 500, 500, 0)
						entity("func_door", {pos = Vector(380, 384, 55), lo = Vector(-3, -36, -55), hi = Vector(3, 36, 55)})
					else
						house(256, 256, 512, 384, 128)
						house(256, 376, 512, 512, 128)
						area(270, 270, 500, 370, 0)
						area(270, 386, 500, 500, 0)
						entity("func_door", {pos = Vector(384, 380, 55), lo = Vector(-36, -3, -55), hi = Vector(36, 3, 55)})
					end

					entity("item_battery", {pos = Vector(300, 300, 10)})
					local W, info = run()
					expect(info.empty).to.equal(0)
					expect(cell(W, 440, 440) ~= nil).to.beTrue()
				end
			end
		},
		{
			name = "a closed place that the map painted, floor and ceiling, is a place though nothing leads to it; one with a bare ceiling, a bare floor or terrain for a floor is a hollow",
			func = function()
				-- floor and roof: true = painted
				local function closed(x, floor, roof, more, wide)
					house(x, 256, x + 256, 512, 128, true)
					box(x, 256, 0, x + 256, 512, 4, more or {paint = floor})
					box(x, 256, 128, x + 256, 512, 136, {paint = roof})

					return area(x + 14, 270, x + 14 + (wide or 230), 500, 4)
				end

				ground(3584, 1024, 512)
				house(256, 256, 512, 512, 128)
				area(270, 270, 330, 330, 0)
				entity("info_player_start", {pos = Vector(300, 300, 8)})
				local bunker = closed(768, true, true)
				closed(1280, true, false)
				closed(1792, false, true)
				closed(2304, nil, true, {crust = true})
				closed(2816, true, true, nil, 60) -- a painted niche, smaller than 128 x 128
				local W, info = run()
				expect(W.n).to.equal(2 * 225)
				expect(cell(W, 900, 300, 4) ~= nil).to.beTrue()
				expect(info.empty).to.equal(4)
				-- one bare corner does not hide it, a bare half does
				bunker.next = {area(960, 270, 964, 274, 4)}
				box(956, 266, 4, 968, 278, 5)
				expect((run()).n).to.equal(2 * 225)
				bunker.next = {area(790, 270, 1000, 500, 5)}
				box(880, 350, 4, 910, 420, 5)
				expect((run()).n).to.equal(225)
			end
		},
		{
			name = "a flight of open steps: the columns between two steps have a floor, a hole a body falls through has none",
			func = function()
				ground(1280, 1024, 800)
				house(256, 256, 900, 512, 500)
				-- steps 10 deep, 8 apart, each 8 higher
				for k = 0, 24 do box(320 + 18 * k, 300, 8 * k + 6, 330 + 18 * k, 440, 8 * k + 8) end
				area(270, 270, 310, 330, 0)
				local ramp = area(320, 300, 762, 440, 0)
				local function height(x) return 4 + 8 * (x - 320) / 18 end
				ramp.GetZ = function(_, p) return height(p.x) end
				ramp.GetCorner = function(_, i) return i == 0 and Vector(320, 300, height(320)) or i == 2 and Vector(762, 440, height(762)) or Vector(i == 1 and 762 or 320, i == 1 and 300 or 440, height(i == 1 and 762 or 320)) end
				-- a gallery with a hole of 48 u under its area
				box(780, 300, 296, 800, 440, 300)
				box(848, 300, 296, 880, 440, 300)
				area(780, 300, 880, 440, 300)
				local W = run()
				local before

				for x = 424.31, 744, 16 do
					local i = cell(W, x, 370, height(x))
					expect(i ~= nil).to.beTrue()
					if before then expect(bit.band(W.walk[linkOf(W, before, i)], 3)).to.equal(3) end
					before = i
				end

				expect(cell(W, 792, 370, 300) ~= nil).to.beTrue()
				expect(cell(W, 824, 370, 300)).to.beNil()
			end
		},
		{
			name = "a moving piece one walks on (folding stairs): where the mesh goes over the void on it there is a floor, joined at both ends; not where the mesh does not go",
			func = function()
				ground(1280, 1024, 800)
				house(256, 256, 900, 512, 500)
				box(264, 300, 192, 400, 440, 200)
				box(560, 300, 192, 700, 440, 200)
				area(270, 300, 400, 440, 200)
				area(560, 300, 700, 440, 200)
				local deck = {-1, 0, 0, -402}
				-- 402..546 x 300..440, its top at 200: 14 u short of the second floor
				local solid = {deck, {1, 0, 0, 546}, {0, -1, 0, -300}, {0, 1, 0, 440}, {0, 0, 1, 200}, {0, 0, -1, -196}, x0 = 402, y0 = 300, z0 = 196, x1 = 546, y1 = 440, z1 = 200}
				S.Ways = function() return {{solids = {solid}}} end
				local W = run()
				expect(cell(W, 472, 370, 200)).to.beNil() -- the mesh was made without it

				area(400, 300, 560, 440, 200)
				W = run()
				local before

				for x = 376.31, 600, 16 do
					local i = cell(W, x, 370, 200)
					expect(i ~= nil).to.beTrue()
					if before then expect(bit.band(W.walk[linkOf(W, before, i)], 3)).to.equal(3) end
					before = i
				end

				S.Ways = function() return {} end
				expect(cell(run(), 472, 370, 200)).to.beNil()
			end
		},
		{
			name = "a drop beside a rock leads under the terrain: the mesh is not followed through there",
			func = function()
				ground(2048, 1024, 512)
				house(256, 256, 512, 512, 128)
				house(1280, 256, 1536, 512, 128)
				-- the terrain is met from above only
				box(560, 128, 190, 1700, 700, 200, {crust = true})
				local a, under, b = area(270, 270, 330, 330, 0), area(600, 270, 1200, 330, 0), area(1300, 270, 1360, 330, 0)
				a.next, under.next = {under}, {b}
				entity("info_player_start", {pos = Vector(300, 300, 8)})
				local W, info = run()
				expect(W.n).to.equal(225)
				expect(info.empty).to.equal(2)
				-- one point of the area under the ground is enough: rocks hide the rest of it
				box(600, 128, 100, 1100, 700, 110)
				expect((run()).n).to.equal(225)
				level.boxes[#level.boxes] = nil
				-- a cellar has the terrain above its roof: a place like any other
				a.next = {b}
				expect((run()).n).to.equal(2 * 225)
			end
		},
		{
			name = "a bump of the terrain over the flat plane of an area is no hollow: the house behind it is kept; a soundscape marks a place",
			func = function()
				ground(2048, 1024, 512)
				house(256, 256, 512, 512, 128)
				house(1280, 256, 1536, 512, 128)
				house(1700, 256, 1956, 512, 128)
				box(860, 128, 40, 940, 700, 50, {crust = true})
				local a, open, b = area(270, 270, 330, 330, 0), area(600, 270, 1200, 330, 0), area(1300, 270, 1360, 330, 0)
				area(1720, 270, 1780, 330, 0)
				a.next, open.next = {open}, {b}
				entity("info_player_start", {pos = Vector(300, 300, 8)})
				expect((run()).n).to.equal(2 * 225)
				entity("env_soundscape", {pos = Vector(1750, 300, 60)})
				expect((run()).n).to.equal(3 * 225)
			end
		},
		{
			name = "an area removed while the scan runs is left out, with no error",
			func = function()
				ground(1600, 1024, 512)
				house(256, 256, 512, 512, 128)
				house(768, 256, 1024, 512, 128)
				area(270, 270, 330, 330, 0)
				local b = area(780, 270, 840, 330, 0)
				local steps, total = 0, 0
				S.Run(function() total = total + 1 end)

				for _, at in ipairs({1, 2, 3, 10, math.floor(total / 2), total - 5}) do
					steps, b.gone = 0, false
					local W = S.Run(function()
						steps = steps + 1
						if steps == at then b.gone = true end
					end)
					expect(cell(W, 300, 300) ~= nil).to.beTrue()
				end
			end
		},
		{
			name = "the terrain that is met again from under its face does not cost a line every half unit",
			func = function()
				ground(1024, 1024, 512)
				house(256, 256, 512, 512, 128)
				area(270, 270, 330, 330, 0)
				local terrain = box(100, 100, 290, 900, 900, 300, {crust = true})
				local _, plain = run()
				terrain.sticky = true
				local W, info = run()
				expect(W.n).to.equal(225)
				expect(info.columns).to.equal(plain.columns)
				expect((info.traces - plain.traces) / info.columns <= 4).to.beTrue()
			end
		},
		{
			name = "progress: from 0 to 1, never back, in small steps, whatever is read: rooms, the sky around, the pieces of sky that are followed",
			func = function()
				ground(1600, 1024, 512)
				house(256, 256, 768, 768, 128)
				area(270, 270, 330, 330, 0)
				area(600, 600, 700, 700, 0)
				box(900, 300, 128, 1300, 700, 136) -- on posts
				area(910, 310, 990, 410, 0)
				area(1000, 720, 1500, 1000, 0)
				local last, most, calls = 0, 0, 0

				local _, info = S.Run(nil, function(done, total)
					local share = done / total
					expect(share >= last and share <= 1).to.beTrue()
					most, last, calls = math.max(most, share - last), share, calls + 1
				end)

				expect(info.followed > 0).to.beTrue()
				expect(last).to.equal(1)
				expect(calls > 20).to.beTrue()
				expect(most < 0.25).to.beTrue()
			end
		},
		{
			name = "the order of the areas does not change the World",
			func = function()
				ground(1600, 1024, 512)
				house(256, 256, 768, 768, 128)
				doorway(level.boxes[9], 352, 400, 108)
				box(496, 256, 0, 504, 700, 128)
				area(270, 270, 330, 330, 0)
				area(600, 600, 700, 700, 0)
				-- a roof on posts, so that a piece of sky has to be followed
				box(900, 300, 128, 1300, 700, 136)
				area(910, 310, 990, 410, 0)
				local A, info = run()
				expect(info.followed > 0).to.beTrue()
				level.areas = {level.areas[3], level.areas[2], level.areas[1]}
				local B = run()
				expect(A.n).to.equal(B.n)
				expect(A.m).to.equal(B.m)
				for _, k in ipairs({"f", "c", "ix", "iy", "a", "b", "walk", "see"}) do expect(table.concat(A[k], ",") == table.concat(B[k], ",")).to.beTrue() end
			end
		},
		{
			name = "pure: furniture, the sky beside it, and what nobody reaches",
			func = function()
				-- floor, a box of 40, the sky on the other side of a window sill, a shelf at 150 that only air joins
				local raw = drawn("...s.", {0, 0, 40, 30, 150})
				raw.reach = {true, true, false, false, false}
				local W = S.World(raw)
				expect(W.n).to.equal(4)
				expect(table.concat({tostring(W.fill[1]), tostring(W.fill[2]), tostring(W.fill[3]), tostring(W.fill[4])}, " ")).to.equal("false false true false")
				expect(W.sky[4]).to.beTrue()
				expect(W.m).to.equal(3)
				expect(W.ix[1]).to.equal(0)
				expect(W.x0).to.equal(8 + 16)
				expect(W.y0).to.equal(8 + 5 * 16)
			end
		},
		{
			name = "pure: on foot = steps of 18, falls, ladders; not up a wall of 40",
			func = function()
				local function used(raw)
					raw.flag[1] = raw.flag[1] + 64 -- the mesh is at the first cell
					local n = raw.n
					local W = S.World(raw)
					local t = {}
					for i = 1, n do t[i] = "-" end
					for i = 1, W.n do t[(W.x0 - 8) / 16 + W.ix[i]] = W.fill[i] and "f" or "x" end

					return table.concat(t)
				end

				expect(used(drawn("....", {0, 18, 36, 54}))).to.equal("xxxx")
				expect(used(drawn("....", {120, 0, 0, 0}))).to.equal("xxxx")
				expect(used(drawn("....", {0, 0, 120, 120}))).to.equal("xx--")
				local raw = drawn("....", {0, 0, 120, 120})
				raw.ladders = {{{40, 88, 0}, {56, 88, 120}}}
				expect(used(raw)).to.equal("xxxx")
			end
		},
		{
			name = "pure: the closed leaf of a sliding door, of a turning one, on a parent, and no leaf for a hatch",
			func = function()
				local function near(seg, want)
					for i = 1, 6 do
						if math.abs(seg[i] - want[i]) > 0.01 then return false end
					end

					return true
				end

				local slide = {pos = {100, 0, 50}, yaw = 0, mins = {-1, -32, -50}, maxs = {1, 32, 50}, pos1 = {0, 0, 50}}
				expect(near(S.Leaf(slide, {}), {0, -32, 0, 32, 0, 100})).to.beTrue()
				-- it stands open at 90 degrees, closed it is along x
				local turning = {pos = {10, 20, 54}, yaw = 90, mins = {0, -1, -54}, maxs = {48, 1, 54}, turn = 0}
				expect(near(S.Leaf(turning, {}), {10, 20, 58, 20, 0, 108})).to.beTrue()
				-- without a closed angle the pose of now stays
				turning.turn = nil
				expect(near(S.Leaf(turning, {}), {10, 20, 10, 68, 0, 108})).to.beTrue()
				-- the closed position of a child is in the space of its parent, itself read closed
				local base = {pos = {500, 0, 0}, yaw = 90, mins = {0, 0, 0}, maxs = {0, 0, 0}, pos1 = {400, 0, 0}}
				local child = {pos = {0, 0, 0}, yaw = 90, mins = {-32, -1, 0}, maxs = {32, 1, 100}, pos1 = {10, 0, 0}, parent = 7}
				expect(near(S.Leaf(child, {[7] = base}), {400, -22, 400, 42, 0, 100})).to.beTrue()
				expect(S.Leaf({pos = {0, 0, 0}, yaw = 0, mins = {-32, -32, -2}, maxs = {32, 32, 2}}, {})).to.equal(nil)
				expect(S.Leaf({pos = {0, 0, 0}, yaw = 0, mins = {-60, -60, 0}, maxs = {60, 60, 100}}, {})).to.equal(nil)
			end
		},
		{
			name = "the engine's lines, whitelist and closed angles are there",
			func = function()
				for _, k in ipairs(SEAMS) do S[k] = saved[k] end
				-- the empty whitelist still meets the world and not a player or a prop
				local out = {}
				local p = game.GetWorld():GetModelBounds()
				local spawn = ents.FindByClass("info_player_start")[1]
				local from = IsValid(spawn) and spawn:GetPos() + Vector(0, 0, 40) or p
				util.TraceLine({start = from, endpos = from - Vector(0, 0, 4000), mask = MASK_PLAYERSOLID, filter = {}, whitelist = true, output = out})
				expect(out.HitWorld).to.beTrue()
				local prop = ents.Create("prop_physics")
				prop:SetModel("models/props_c17/oildrum001.mdl")
				prop:SetPos(from)
				prop:Spawn()
				util.TraceLine({start = from + Vector(60, 0, 0), endpos = from - Vector(60, 0, 0), mask = MASK_PLAYERSOLID, filter = {}, whitelist = true, output = out})
				expect(out.Entity ~= prop).to.beTrue()
				util.TraceLine({start = from + Vector(60, 0, 0), endpos = from - Vector(60, 0, 0), mask = MASK_PLAYERSOLID, filter = {prop}, whitelist = true, output = out})
				expect(out.Entity == prop).to.beTrue()
				expect(S.Solid(prop)).to.beFalse()
				prop:Remove()
				local door = ents.Create("prop_door_rotating")
				door:SetModel("models/props_c17/door01_left.mdl")
				door:SetPos(from)
				door:SetAngles(Angle(0, 30, 0))
				door:Spawn()
				expect(math.abs(math.AngleDifference(S.Record(door).turn, 30)) < 0.1).to.beTrue()
				door:Remove()
			end
		},
	}
})
