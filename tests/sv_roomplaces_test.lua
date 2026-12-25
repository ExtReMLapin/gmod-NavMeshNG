-- THE ROOMS AND THE NAVMESH (lua/navmeshng/sv_roomplaces.lua), GLuaTest, server realm. The rooms and the areas are made up: flat boxes.
--   NavMeshNG.Rooms.Stand(opening) -> {side 1, side 2}, a Vector or false   .OfArea(area) -> room, 0 = none   .AreasOf(room) -> areas   seam NavMeshNG.RoomPlaces.Areas(lo, hi)

if not NavMeshNG.RoomMap then NavMeshNG.Include("navmeshng/sh_roommap.lua") end
if not NavMeshNG.RoomPlaces then NavMeshNG.Include("navmeshng/sv_roomplaces.lua") end

local P, R = NavMeshNG.RoomPlaces, NavMeshNG.Rooms
local was, areas, asked

-- a flat area, or one that climbs along x (slope = height per unit)
local function area(x1, y1, x2, y2, z, o)
	o = o or {}
	local a = {}

	function a:GetCorner(i) return Vector((i == 0 or i == 3) and x1 or x2, i < 2 and y1 or y2, z) end
	function a:GetZ(p) return z + (p.x - x1) * (o.slope or 0) end
	function a:HasAttributes(bits) return bit.band(o.attributes or 0, bits) ~= 0 end

	areas[#areas + 1] = a

	return a
end

local function room(x1, y1, x2, y2, z, height)
	return {rects = {{x1 = x1, y1 = y1, x2 = x2, y2 = y2, zmin = z, zmax = z + (height or 128)}}, openings = {}, mins = Vector(x1, y1, z), maxs = Vector(x2, y2, z + (height or 128))}
end

local function set(...)
	local rooms = {...}

	for i, r in ipairs(rooms) do r.id = i end

	R.Set({rooms = rooms, openings = {}, buildings = {}, key = "made up"}, "computed", "some_map")
end

-- an opening across x = 205, y 80 to 120
local function hole(one, two, o)
	o = o or {}
	local rec = {kind = "door", a = Vector(205, 80, 0), b = Vector(205, 120, 0), width = 40, bottom = 0, top = 100, sills = {0, 0}, rooms = {one, two}}

	for k, v in pairs(o) do rec[k] = v end

	rec.center = Vector((rec.a.x + rec.b.x) / 2, (rec.a.y + rec.b.y) / 2, (rec.bottom + rec.top) / 2)

	return rec
end

-- where it is: how far from the line of the opening (under 0 = the side of the small x), how far from its middle, the height
local function near(p, z)
	expect(isvector(p)).to.beTrue()
	expect(math.abs(p.x - 205) >= 32 and math.abs(p.x - 205) <= 96).to.beTrue()
	expect(math.abs(p.z - z) < 0.01).to.beTrue()

	return p.x < 205 and "left" or "right"
end

return ({
	groupName = "NavRooms: where to stand at an opening, and the areas of a room (server)",
	beforeEach = function()
		was, areas, asked = {R.map, R.index, R.info, P.Areas}, {}, {}

		P.Areas = function(lo, hi)
			asked[#asked + 1] = {lo, hi}
			local out = {}

			for _, a in ipairs(areas) do
				local c, d = a:GetCorner(0), a:GetCorner(2)

				if c.x <= hi.x and d.x >= lo.x and c.y <= hi.y and d.y >= lo.y then out[#out + 1] = a end
			end

			return out
		end
	end,
	afterEach = function() R.map, R.index, R.info, P.Areas = unpack(was, 1, 4) end,
	cases = {
		{
			name = "a door between two rooms: a point in each, in the order of the rooms, in front of the middle; the other order gives the other order",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0))
				area(0, 0, 200, 200, 0)
				area(210, 0, 400, 200, 0)
				local s = R.Stand(hole(1, 2))
				expect(near(s[1], 0) .. " " .. near(s[2], 0)).to.equal("left right")
				expect(s[1].y).to.equal(100)
				expect(s[2].y).to.equal(100)
				expect(R.At(s[1]) .. " " .. R.At(s[2])).to.equal("1 2")
				s = R.Stand(hole(2, 1))
				expect(near(s[1], 0) .. " " .. near(s[2], 0)).to.equal("right left")
			end
		},
		{
			name = "the open air is a point of the mesh in no room, on the other side of the wall; no mesh there, or another room only: false",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0))
				area(0, 0, 200, 200, 0)
				local s = R.Stand(hole(1, 0))
				expect(near(s[1], 0)).to.equal("left")
				expect(s[2]).to.beFalse()
				area(210, 0, 400, 200, 0)
				expect(R.Stand(hole(1, 0))[2]).to.beFalse()
				set(room(0, 0, 200, 200, 0))
				s = R.Stand(hole(1, 0))
				expect(near(s[2], 0)).to.equal("right")
				-- a room of 40 u: what is behind it is in no room either, but it is not the open side
				set(room(165, 0, 200, 200, 0))
				areas = {}
				area(0, 0, 200, 200, 0)
				expect(R.Stand(hole(1, 0))[2]).to.beFalse()
			end
		},
		{
			name = "a window, a ledge: each side has its own floor, under the bottom of the opening by its sill; the floor over it or under it is not taken",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, -300), room(210, 0, 400, 200, 0))
				area(0, 0, 200, 200, 0)
				area(0, 0, 200, 200, -300)
				area(210, 0, 400, 200, 0)
				area(210, 0, 400, 200, -300)
				local s = R.Stand(hole(1, 2, {kind = "ledge", sills = {0, 300}}))
				expect(near(s[1], 0) .. " " .. near(s[2], -300)).to.equal("left right")
				s = R.Stand(hole(1, 3, {kind = "window", bottom = 40, sills = {40, 40}}))
				expect(near(s[1], 0) .. " " .. near(s[2], 0)).to.equal("left right")
			end
		},
		{
			name = "stairs that go up from the opening: the point is on the slope of the mesh",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0, 300))
				area(0, 0, 200, 200, 0)
				area(205, 0, 400, 200, 0, {slope = 0.8})
				local s = R.Stand(hole(1, 2, {kind = "stairs"}))
				expect(isvector(s[2])).to.beTrue()
				expect(math.abs(s[2].z - (s[2].x - 205) * 0.8) < 0.01).to.beTrue()
			end
		},
		{
			name = "the whole body is on the mesh, 16 u each way: a table in the middle is stepped round, a strip of 24 u is no place, a place to crouch neither",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0))
				area(0, 0, 200, 80, 0) -- the left room has a table at y 80 to 120
				area(0, 120, 200, 200, 0)
				area(210, 88, 400, 112, 0)
				local s = R.Stand(hole(1, 2))
				near(s[1], 0)
				expect(s[1].y <= 64 or s[1].y >= 136).to.beTrue()
				expect(math.abs(s[1].y - 100) <= 48).to.beTrue()
				expect(s[2]).to.beFalse()
				-- two areas side by side hold a body between them
				area(210, 60, 400, 88, 0)
				area(210, 112, 400, 140, 0)
				near(R.Stand(hole(1, 2))[2], 0)
				areas = {}
				area(210, 0, 400, 200, 0, {attributes = NAV_MESH_CROUCH})
				expect(R.Stand(hole(1, 2))[2]).to.beFalse()
			end
		},
		{
			name = "a ladder: near its foot, then near its head; it may join two floors of one room, or start outdoors",
			func = function()
				set(room(0, 0, 400, 400, 0, 100), room(0, 0, 400, 400, 200))
				area(0, 0, 400, 400, 0)
				area(0, 0, 400, 400, 200)
				local ladder = {kind = "ladder", a = Vector(200, 200, 0), b = Vector(200, 201, 200), center = Vector(200, 200, 100), width = 32, bottom = 0, top = 200, sills = {0, 0}, rooms = {1, 2}}

				local function at(p, z)
					local d = p:Distance2D(Vector(200, 200, 0))

					return p.z == z and d >= 24 and d <= 97
				end

				local s = R.Stand(ladder)
				expect(at(s[1], 0) and at(s[2], 200)).to.beTrue()
				ladder.rooms = {1, 1}
				expect(R.Stand(ladder)[2]).to.beFalse()
				set(room(0, 0, 400, 400, 200))
				ladder.rooms = {0, 1}
				s = R.Stand(ladder)
				expect(at(s[1], 0) and at(s[2], 200)).to.beTrue()
			end
		},
		{
			name = "a hatch has no line: a place round it on each side; no opening, no rooms: two times false",
			func = function()
				set(room(0, 0, 200, 200, 0, 100), room(0, 0, 200, 200, 120))
				area(0, 0, 200, 200, 0)
				area(0, 0, 90, 200, 120)
				area(120, 0, 200, 200, 120)
				local s = R.Stand({kind = "ledge", a = Vector(105, 100, 120), b = Vector(105, 100, 120), center = Vector(105, 100, 120), width = 0, bottom = 120, top = 120, sills = {0, 120}, rooms = {2, 1}})
				expect(s[1].z .. " " .. s[2].z).to.equal("120 0")
				s = R.Stand(nil)
				expect(s[1] == false and s[2] == false).to.beTrue()
				R.Set(nil)
				s = R.Stand(hole(1, 2))
				expect(s[1] == false and s[2] == false).to.beTrue()
			end
		},
		{
			name = "OfArea: the room of most of the area, 0 when most of it is in none, and on another floor",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0))
				expect(R.OfArea(area(0, 0, 300, 200, 0))).to.equal(1)
				expect(R.OfArea(area(180, 0, 400, 200, 0))).to.equal(2)
				expect(R.OfArea(area(-300, 0, 100, 200, 0))).to.equal(0)
				expect(R.OfArea(area(10, 10, 14, 14, 0))).to.equal(1)
				expect(R.OfArea(area(0, 0, 200, 200, 500))).to.equal(0)
				expect(R.OfArea(nil)).to.equal(0)
				R.Set(nil)
				expect(R.OfArea(areas[1])).to.equal(0)
			end
		},
		{
			name = "AreasOf: the areas whose OfArea is the room, asked near the room only",
			func = function()
				set(room(0, 0, 200, 200, 0), room(210, 0, 400, 200, 0))
				local one, two, both = area(0, 0, 100, 200, 0), area(100, 0, 195, 200, 0), area(190, 0, 400, 200, 0)
				area(3000, 3000, 3100, 3100, 0)
				local got = R.AreasOf(R.Room(1))
				expect(#got).to.equal(2)
				expect(got[1]).to.equal(one)
				expect(got[2]).to.equal(two)
				expect(#asked).to.equal(1)
				expect(asked[1][1].x >= -64 and asked[1][2].x <= 264 and asked[1][2].y <= 264).to.beTrue()
				expect(R.AreasOf(R.Room(2))[1]).to.equal(both)
				expect(#R.AreasOf(nil)).to.equal(0)
				R.Set(nil)
				expect(#R.AreasOf({id = 1, mins = Vector(), maxs = Vector()})).to.equal(0)
			end
		},
	}
})
