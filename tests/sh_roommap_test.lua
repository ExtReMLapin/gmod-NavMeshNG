-- THE MAP OF THE ROOMS (lua/navmeshng/sh_roommap.lua, NavMeshNG.RoomMap and NavMeshNG.Rooms), GLuaTest, shared realm, pure: the worlds are drawn by hand, one letter a cell.
--   RoomMap.Build(world, found, ctx) -> map   .Encode(map, header, yield) -> bytes   .Decode(bytes, yield) -> map, header | nil, why   .Index(map)   .At(index, x, y, z) -> room, 0 = none

if not (NavMeshNG and NavMeshNG.RoomMap) then NavMeshNG.Include("navmeshng/sh_roommap.lua") end

local RM = NavMeshNG.RoomMap
local G = 16

-- the runner's debug hook keeps LuaJIT from compiling: what is measured runs without it (as in sh_zonemap_test.lua)
local function unhooked(fn)
	local hook, mask, count = debug.gethook()
	debug.sethook()
	local results = {pcall(fn)}
	pcall(function() if hook then debug.sethook(hook, mask, count) end end)

	if not results[1] then error(results[2], 0) end

	return unpack(results, 2)
end

local function rng(seed)
	local s = seed

	return function(n)
		s = (s * 48271) % 2147483647

		return s % n
	end
end

-- An empty world whose cell (0, 0) covers x 0..16, y 0..16
local function empty()
	return {n = 0, g = G, x0 = 8, y0 = 8, f = {}, c = {}, ix = {}, iy = {}, sky = {}, fill = {}, disp = {}, void = {}, m = 0, a = {}, b = {}, axis = {}, walk = {}, see = {}, door = {},
		doors = {}, ladders = {}, panes = {}},
		{count = 0, label = {}, openings = {}, buildings = {}, links = {}}
end

local function cell(w, found, ix, iy, f, c, room, fill)
	local n = w.n + 1
	w.n = n
	w.ix[n], w.iy[n], w.f[n], w.c[n], w.sky[n], w.fill[n], w.disp[n], w.void[n] = ix, iy, f, c, room == 0, fill == true, false, false
	found.label[n] = room

	if room > found.count then found.count = room end
end

-- rows of letters: "." nothing, "0" the open, "1".."9" a room; the first row is iy = 0, the first letter ix = 0. o = {z, h, at = {ix, iy}, floor(ix, iy), ceil(ix, iy), fill(ix, iy)}
local function floor(w, found, rows, o)
	o = o or {}
	local z, h, at = o.z or 0, o.h or 128, o.at or {0, 0}

	for j, row in ipairs(rows) do
		for i = 1, #row do
			local ch = string.sub(row, i, i)

			if ch ~= "." then
				local ix, iy = at[1] + i - 1, at[2] + j - 1
				local f = o.floor and o.floor(ix, iy) or z
				cell(w, found, ix, iy, f, o.ceil and o.ceil(ix, iy) or z + h, tonumber(ch), o.fill and o.fill(ix, iy))
			end
		end
	end
end

local function opening(found, r1, r2, x0, y0, x1, y1, o)
	o = o or {}
	local z = o.z or 0
	local rec = {x0 = x0, y0 = y0, x1 = x1, y1 = y1, z = z, width = o.width or math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2), bottom = o.bottom or z, top = o.top or z + 108, sill1 = o.sill1 or 0, sill2 = o.sill2 or 0,
		kind = o.kind or "passage", walk = o.walk ~= false, see = o.see ~= false, r1 = r1, r2 = r2, door = o.door}
	found.openings[#found.openings + 1] = rec

	return rec
end

local function all(n)
	local t = {}

	for i = 1, n do t[i] = i end

	return t
end

local yes = {shoot = function() return true end}

-- two rooms of 4 x 4 cells side by side, the door between them, a window and the way out of the first one; numbered 2 and 1 by the finder on purpose
local function house()
	local w, found = empty()
	floor(w, found, {"22221111", "22221111", "22221111", "22221111"})
	w.doors[1] = {seg = {64, 16, 64, 48, 0, 108}, id = 1234}
	w.panes[1] = {30, -2, 40, 50, 2, 90, kind = "breakable", id = 77}
	found.buildings[1] = {1, 2}
	opening(found, 1, 2, 64, 48, 64, 16, {kind = "door", door = 1, sill1 = 1, sill2 = 2})
	opening(found, 0, 2, 32, 0, 48, 0, {kind = "window", walk = false, bottom = 40, top = 90, sill1 = 44, sill2 = 40})
	opening(found, 2, 0, 0, 16, 0, 48, {})

	return w, found
end

local function same(a, b, path, out)
	if type(a) ~= type(b) then
		out[#out + 1] = path .. ": " .. tostring(a) .. " / " .. tostring(b)
	elseif type(a) == "table" then
		for k, v in pairs(a) do same(v, b[k], path .. "." .. tostring(k), out) end
		for k in pairs(b) do if a[k] == nil then out[#out + 1] = path .. "." .. tostring(k) .. " is new" end end
	elseif a ~= b then
		out[#out + 1] = path .. ": " .. tostring(a) .. " / " .. tostring(b)
	end
end

local function difference(a, b)
	local out = {}
	same(a, b, "map", out)

	return table.concat(out, "; ", 1, math.min(#out, 5))
end

local function xyz(v) return v.x .. " " .. v.y .. " " .. v.z end

-- a made-up level of many rooms: a grid of rooms of random sizes on some storeys, neighbours joined by passages
local function village(nx, ny, storeys, seed)
	local w, found = empty()
	local r = rng(seed)
	local id = 0
	local at = {}

	for s = 0, storeys - 1 do
		for i = 0, nx - 1 do
			for j = 0, ny - 1 do
				id = id + 1
				at[s .. ":" .. i .. ":" .. j] = id
				local sx, sy = 8 + r(6), 8 + r(6)
				local step = r(3) == 0

				for ix = 0, sx - 1 do
					for iy = 0, sy - 1 do
						-- some rooms have steps, a pillar and a lower ceiling in a corner
						if not (ix == 4 and iy == 4) then cell(w, found, i * 16 + ix, j * 16 + iy, s * 160 + (step and ix * 8 or 0), s * 160 + (step and 140 or 128) - (iy > 5 and 24 or 0), id, r(9) == 0) end
					end
				end
			end
		end
	end

	for s = 0, storeys - 1 do
		for i = 0, nx - 1 do
			for j = 0, ny - 1 do
				local a, b = at[s .. ":" .. i .. ":" .. j], at[s .. ":" .. (i + 1) .. ":" .. j]

				if b then opening(found, a, b, (i + 1) * 256, j * 256 + 32, (i + 1) * 256, j * 256 + 80, {z = s * 160}) end
			end
		end
	end

	found.buildings[1] = all(id)

	return w, found
end

-- the same places with the cells in another order and other numbers from the finder
local function shuffled(w, found, seed)
	local w2, found2 = empty()
	local r = rng(seed)
	local order, number = all(w.n), all(found.count)

	for _, t in ipairs({order, number}) do
		for i = #t, 2, -1 do
			local j = r(i) + 1
			t[i], t[j] = t[j], t[i]
		end
	end

	number[0] = 0

	for _, i in ipairs(order) do cell(w2, found2, w.ix[i], w.iy[i], w.f[i], w.c[i], number[found.label[i]], w.fill[i]) end

	w2.doors, w2.panes = w.doors, w.panes

	for i = #found.openings, 1, -1 do
		local o = table.Copy(found.openings[i])
		-- the other side first, the other end first
		o.r1, o.r2, o.sill1, o.sill2 = number[o.r2], number[o.r1], o.sill2, o.sill1
		o.x0, o.y0, o.x1, o.y1 = o.x1, o.y1, o.x0, o.y0
		found2.openings[#found2.openings + 1] = o
	end

	for i = #found.buildings, 1, -1 do
		local t = {}

		for _, room in ipairs(found.buildings[i]) do table.insert(t, 1, number[room]) end

		found2.buildings[#found2.buildings + 1] = t
	end

	for _, room in ipairs(found.links) do found2.links[#found2.links + 1] = number[room] end

	return w2, found2
end

-- what At must answer, read from the cells: the room whose floor is the nearest under the feet, 0 where no cell of a room covers the point
local function reference(w, found, x, y, z)
	local best, bestF = 0, -math.huge

	for i = 1, w.n do
		if found.label[i] > 0 and w.f[i] <= z and z <= w.c[i] and w.f[i] > bestF then
			local cx, cy = w.x0 + w.ix[i] * G, w.y0 + w.iy[i] * G

			if math.abs(x - cx) <= 8 and math.abs(y - cy) <= 8 then best, bestF = found.label[i], w.f[i] end
		end
	end

	return best
end

return ({
	groupName = "NavRooms: the records, the file and the index of the rooms (shared, pure)",
	cases = {
		{
			name = "a house of two rooms: the fields of a room",
			func = function()
				local w, found = house()
				local map = RM.Build(w, found, yes)
				expect(#map.rooms).to.equal(2)
				local r = map.rooms[1] -- the finder's 2: the lowest corner comes first
				expect(r.id).to.equal(1)
				expect(r.building).to.equal(1)
				expect(r.level).to.equal(0)
				expect(r.link).to.beFalse()
				expect(xyz(r.mins)).to.equal("0 0 0")
				expect(xyz(r.maxs)).to.equal("64 64 128")
				expect(r.area).to.equal(64 * 64)
				expect(r.length).to.equal(64)
				expect(r.width).to.equal(64)
				expect(r.ceiling).to.equal(128)
				expect(#r.rects).to.equal(1)
				local q = r.rects[1]
				expect(table.concat({q.x1, q.y1, q.x2, q.y2, q.zmin, q.zmax}, " ")).to.equal("0 0 64 64 0 128")
				expect(table.concat(r.openings, " ")).to.equal("1 2 3")
				expect(#r.sees).to.equal(0)
				expect(table.concat(map.rooms[2].openings, " ")).to.equal("3")
				expect(type(map.key)).to.equal("string")
			end
		},
		{
			name = "the fields of a door, a window with a breakable pane and a way out: the first side is a room, the sills follow their side",
			func = function()
				local w, found = house()
				local asked = {}
				local map = RM.Build(w, found, {shoot = function(o) asked[#asked + 1] = o.kind return o.kind ~= "door" end})
				expect(#map.openings).to.equal(3)
				expect(#asked).to.equal(3)
				local out, window, door = map.openings[1], map.openings[2], map.openings[3]
				expect(out.kind .. " " .. window.kind .. " " .. door.kind).to.equal("passage window door")
				expect(table.concat(door.rooms, " ")).to.equal("1 2")
				expect(table.concat(door.sills, " ")).to.equal("2 1")
				expect(door.entity).to.equal(1234)
				expect(door.glass).to.beNil()
				expect(door.walk).to.beTrue()
				expect(door.see).to.beTrue()
				expect(door.shoot).to.beFalse()
				expect(door.width).to.equal(32)
				expect(xyz(door.a)).to.equal("64 16 0")
				expect(xyz(door.b)).to.equal("64 48 0")
				expect(xyz(door.center)).to.equal("64 32 54")
				expect(door.bottom .. " " .. door.top).to.equal("0 108")
				expect(table.concat(window.rooms, " ")).to.equal("1 0")
				expect(table.concat(window.sills, " ")).to.equal("40 44")
				expect(window.walk).to.beFalse()
				expect(window.shoot).to.beTrue()
				expect(window.glass).to.equal("breakable")
				expect(window.entity).to.equal(77)
				expect(out.entity).to.beNil()
				expect(table.concat(out.rooms, " ")).to.equal("1 0")
			end
		},
		{
			name = "glass: solid when it lets the eyes through but neither the feet nor the bullets; nothing for a hole, a door, or a pane that is elsewhere",
			func = function()
				local function glass(o, shoot, pane)
					local w, found = house()
					found.openings = {}
					w.panes = {pane}
					opening(found, 2, 0, 32, 0, 48, 0, o)
					local got = RM.Build(w, found, {shoot = function() return shoot end}).openings[1]

					return got.glass, got.entity
				end

				local window = {kind = "window", walk = false, bottom = 40, top = 90}
				local solid = {30, -2, 40, 50, 2, 90, kind = "solid", id = 5}
				local far = {330, -2, 40, 350, 2, 90, kind = "breakable", id = 6}
				local high = {30, -2, 140, 50, 2, 190, kind = "breakable", id = 6}
				expect((glass(window, false))).to.equal("solid")
				expect((glass(window, true))).to.beNil()
				expect((glass({kind = "passage"}, false))).to.beNil()
				expect(select(2, glass(window, false, solid))).to.equal(5)
				expect((glass(window, false, solid))).to.equal("solid")
				expect((glass(window, true, far))).to.beNil()
				expect(select(2, glass(window, true, far))).to.beNil()
				expect((glass(window, true, high))).to.beNil()
				-- an entity the map did not make has no number to give
				expect(select(2, glass(window, true, {30, -2, 40, 50, 2, 90, kind = "breakable", id = -1}))).to.beNil()
			end
		},
		{
			name = "sees: the rooms on the other side of an opening the feet do not take; the outdoors is not a room",
			func = function()
				local w, found = empty()
				floor(w, found, {"111222333", "111222333", "111222333"})
				found.buildings[1] = {1, 2, 3}
				opening(found, 1, 2, 48, 0, 48, 48)
				opening(found, 3, 2, 96, 0, 96, 48, {kind = "ledge", walk = false})
				opening(found, 3, 0, 144, 0, 144, 48, {kind = "window", walk = false})
				local map = RM.Build(w, found, yes)
				expect(#map.rooms[1].sees).to.equal(0)
				expect(table.concat(map.rooms[2].sees, " ")).to.equal("3")
				expect(table.concat(map.rooms[3].sees, " ")).to.equal("2")
			end
		},
		{
			name = "a ladder: foot, head, the room of each end in this order; a ladder between two places that are no room is left out",
			func = function()
				local w, found = empty()
				floor(w, found, {"1111", "1111"})
				floor(w, found, {"2222", "2222"}, {z = 160})
				found.buildings[1] = {1, 2}
				opening(found, 2, 1, 20, 10, 24, 10, {kind = "ladder", z = 160, bottom = 160, top = 0, width = 32})
				opening(found, 0, 0, 500, 10, 504, 10, {kind = "ladder", z = 0, bottom = 0, top = 90, width = 32})
				local map = RM.Build(w, found, {shoot = function() error("a ladder is not asked") end})
				expect(#map.openings).to.equal(1)
				local o = map.openings[1]
				expect(xyz(o.a)).to.equal("20 10 160")
				expect(xyz(o.b)).to.equal("24 10 0")
				expect(table.concat(o.rooms, " ")).to.equal("2 1")
				expect(o.shoot).to.beTrue()
			end
		},
		{
			name = "rects: every cell of every room is in one rect of its room and in one only, floors within 24 and ceilings within 64 of each other, on steps, slopes and stacked floors",
			func = function()
				for seed = 1, 6 do
					local w, found = village(3, 3, 2, seed)
					-- a ramp and a sloped roof in one more room
					floor(w, found, {string.rep("1", 40), string.rep("1", 40)}, {at = {100, 100}, floor = function(ix) return (ix - 100) * 7 end, ceil = function(ix, iy) return 300 + (ix - 100) * 11 end})
					local map = RM.Build(w, found, yes)
					local cells = 0

					for _, r in ipairs(map.rooms) do
						for _, q in ipairs(r.rects) do
							expect(q.x2 > q.x1 and q.y2 > q.y1 and q.zmax > q.zmin).to.beTrue()
							cells = cells + (q.x2 - q.x1) * (q.y2 - q.y1) / (G * G)
						end
					end

					expect(cells).to.equal(w.n)

					-- the numbers of the finder are not those of the map: found by a cell
					local index = RM.Index(map)

					for i = 1, w.n do
						local x, y = w.x0 + w.ix[i] * G, w.y0 + w.iy[i] * G
						local r = map.rooms[RM.At(index, x, y, w.f[i])]
						local holding = 0

						for _, q in ipairs(r and r.rects or {}) do
							if x > q.x1 and x < q.x2 and y > q.y1 and y < q.y2 and w.f[i] >= q.zmin and w.c[i] <= q.zmax and w.f[i] - q.zmin <= 24 and q.zmax - w.c[i] <= 64 then holding = holding + 1 end
						end

						expect(holding).to.equal(1)
					end
				end
			end
		},
		{
			name = "a rectangle of a room is one rect, an L is two, a step of 32 cuts it",
			func = function()
				local function count(rows, o)
					local w, found = empty()
					floor(w, found, rows, o)
					found.buildings[1] = {1}

					return #RM.Build(w, found, yes).rooms[1].rects
				end

				expect(count({"111111", "111111", "111111"})).to.equal(1)
				expect(count({"111111", "111111", "11....", "11...."})).to.equal(2)
				expect(count({"111111", "111111"}, {floor = function(ix) return ix > 2 and 32 or 0 end})).to.equal(2)
				expect(count({"111111", "111111"}, {floor = function(ix) return ix > 2 and 24 or 0 end})).to.equal(1)
				expect(count({"111111", "111111"}, {ceil = function(ix) return ix > 2 and 200 or 128 end})).to.equal(2)
			end
		},
		{
			name = "center: the middle of a real cell, never the top of a piece of furniture, inside an L; the floor and the free height do not count the furniture",
			func = function()
				local w, found = empty()
				floor(w, found, {"11111", "11111", "11111", "11111", "11111"}, {
					fill = function(ix, iy) return ix >= 1 and ix <= 3 and iy >= 1 and iy <= 3 end,
					floor = function(ix, iy) return ix >= 1 and ix <= 3 and iy >= 1 and iy <= 3 and 48 or 0 end,
					ceil = function() return 128 end
				})
				floor(w, found, {"2.........", "2.........", "2.........", "2.........", "2.........", "2222222222"}, {at = {40, 0}})
				found.buildings = {{1}, {2}}
				local map = RM.Build(w, found, yes)
				local index = RM.Index(map)

				for i, r in ipairs(map.rooms) do
					local real

					for k = 1, w.n do
						if w.x0 + w.ix[k] * G == r.center.x and w.y0 + w.iy[k] * G == r.center.y and w.f[k] == r.center.z and not w.fill[k] then real = found.label[k] end
					end

					expect(real).to.equal(i)
					expect(RM.At(index, r.center.x, r.center.y, r.center.z)).to.equal(i)
				end

				expect(map.rooms[1].ceiling).to.equal(128)
				expect(map.rooms[1].area).to.equal(25 * 256)
			end
		},
		{
			name = "length and width: a rectangle and a square, an L corridor as long as it is walked, a corridor at 30 and at 45 degrees within 15 %",
			func = function()
				local function sides(inside)
					local w, found = empty()

					for ix = 0, 119 do
						for iy = 0, 119 do
							if inside(ix * G + 8, iy * G + 8) then cell(w, found, ix, iy, 0, 128, 1) end
						end
					end

					found.buildings[1] = {1}
					local r = RM.Build(w, found, yes).rooms[1]

					return r.length, r.width
				end

				local l, w = sides(function(x, y) return x < 640 and y < 256 end)
				expect(l .. " " .. w).to.equal("640 256")
				l, w = sides(function(x, y) return x < 320 and y < 320 end)
				expect(l .. " " .. w).to.equal("320 320")
				l, w = sides(function(x, y) return x < 1024 and y < 128 or x < 128 and y < 1024 end)
				expect(w).to.equal(128)
				expect(l).to.beBetween(1850, 1950)

				for _, degrees in ipairs({30, 45, 60, 120, 135}) do
					local c, s = math.cos(math.rad(degrees)), math.sin(math.rad(degrees))
					l, w = sides(function(x, y)
						x, y = x - 960, y - 960

						return math.abs(x * c + y * s) < 600 and math.abs(y * c - x * s) < 64
					end)
					expect(w).to.beBetween(128 * 0.85, 128 * 1.15)
					expect(l).to.beBetween(1200 * 0.85, 1200 * 1.15)
				end
			end
		},
		{
			name = "a square room with crates in it keeps its sides within a quarter",
			func = function()
				local w, found = empty()

				for ix = 0, 39 do
					for iy = 0, 39 do
						if not (ix % 10 >= 4 and ix % 10 <= 5 and iy % 10 >= 4 and iy % 10 <= 5) then cell(w, found, ix, iy, 0, 128, 1) end
					end
				end

				found.buildings[1] = {1}
				local r = RM.Build(w, found, yes).rooms[1]
				expect(r.width).to.beBetween(480, 640)
				expect(r.length).to.beBetween(600, 800)
			end
		},
		{
			name = "levels: a new one from 96 u above the room before it, per building, from 0; the numbers of the rooms go up with the levels",
			func = function()
				local w, found = empty()

				-- building 1: 0, 95 (the same level), 191 (96 above the last one), 400; building 2 has its own 0
				for i, z in ipairs({400, 191, 95, 0}) do floor(w, found, {tostring(i), tostring(i)}, {at = {i * 2, 0}, z = z}) end

				floor(w, found, {"5", "5"}, {at = {40, 0}, z = 1000})
				found.buildings = {{1, 2, 3, 4}, {5}}
				local map = RM.Build(w, found, yes)
				local text = {}

				for _, r in ipairs(map.rooms) do text[#text + 1] = r.building .. ":" .. r.level .. ":" .. r.mins.z end

				expect(table.concat(text, " ")).to.equal("1:0:95 1:0:0 1:1:191 1:2:400 2:0:1000")
				local levels = map.buildings[1].levels
				expect(#levels).to.equal(3)
				expect(levels[1].z .. " " .. levels[2].z .. " " .. levels[3].z).to.equal("0 191 400")
				expect(table.concat(levels[1].rooms, " ")).to.equal("1 2")
				expect(table.concat(levels[3].rooms, " ")).to.equal("4")
			end
		},
		{
			name = "buildings: box, rooms, openings, exits; a link belongs to none and each of the two buildings names it with the other",
			func = function()
				local w, found = empty()
				floor(w, found, {"1122....", "1122....", "33333333", "......44", "......44"})
				found.buildings, found.links = {{4}, {2, 1}}, {3}
				opening(found, 1, 2, 32, 0, 32, 32)
				opening(found, 2, 3, 32, 32, 64, 32)
				opening(found, 3, 4, 96, 48, 128, 48)
				opening(found, 0, 1, 0, 0, 0, 32)
				local map = RM.Build(w, found, yes)
				expect(#map.buildings).to.equal(2)
				local one, two = map.buildings[1], map.buildings[2]
				expect(one.id).to.equal(1)
				expect(xyz(one.mins) .. " / " .. xyz(one.maxs)).to.equal("0 0 0 / 64 32 128")
				expect(table.concat(one.rooms, " ")).to.equal("1 2")
				expect(table.concat(two.rooms, " ")).to.equal("3")
				local tunnel = map.rooms[4] -- the links come after the rooms of the buildings
				expect(tunnel.link).to.beTrue()
				expect(tunnel.building).to.equal(0)
				expect(#one.openings).to.equal(3)
				expect(#one.exits).to.equal(2)

				for _, id in ipairs(one.exits) do
					local o = map.openings[id]
					expect(o.rooms[2] == 0 or o.rooms[2] == 4).to.beTrue()
				end

				expect(#one.links).to.equal(1)
				expect(one.links[1].room .. " " .. one.links[1].building).to.equal("4 2")
				expect(two.links[1].room .. " " .. two.links[1].building).to.equal("4 1")
				expect(#two.exits).to.equal(1)
			end
		},
		{
			name = "a room the finder put in no building, or a number without a cell, gives a building of its own, or nothing: never an error",
			func = function()
				local w, found = empty()
				floor(w, found, {"11.33"})
				found.count = 4
				found.buildings = {{1, 2}}
				opening(found, 2, 4, 0, 0, 0, 16)
				opening(found, 1, 2, 32, 0, 32, 16)
				local map = RM.Build(w, found, yes)
				expect(#map.rooms).to.equal(2)
				expect(#map.buildings).to.equal(2)
				expect(#map.openings).to.equal(1)
				expect(table.concat(map.openings[1].rooms, " ")).to.equal("1 0")
			end
		},
		{
			name = "the same places give the same numbers and the same key whatever the order of the cells and the numbers of the finder; a door moved by 16 u changes the key",
			func = function()
				for seed = 1, 4 do
					local w, found = village(3, 2, 2, seed)
					local map = RM.Build(w, found, yes)

					for k = 1, 3 do
						local again = RM.Build(shuffled(w, found, seed * 100 + k))
						local first = RM.Build(w, found)
						expect(difference(first, again)).to.equal("")
						expect(again.key).to.equal(first.key)
					end

					found.openings[1].x0, found.openings[1].x1 = found.openings[1].x0 + 16, found.openings[1].x1 + 16
					expect(RM.Build(w, found, yes).key).toNot.equal(map.key)
				end

				local w, found = house()
				expect(RM.Build(shuffled(w, found, 9)).key).to.equal(RM.Build(w, found).key)
			end
		},
		{
			name = "the file: everything comes back the same, numbers with a fraction too, with the size of the map file and the rule",
			func = function()
				local w, found = village(4, 3, 2, 5)
				w.x0, w.y0 = -5000 + 8.31, 3000 + 8.31

				for i = 1, w.n do w.f[i], w.c[i] = w.f[i] + 0.03125 + i % 7 / 9, w.c[i] - i % 5 / 11 end

				opening(found, 1, 0, 10.4, 20.7, 30.1, 40.9, {kind = "window", walk = false, sill1 = -3.3, sill2 = 41.7, bottom = 33.3})
				w.panes[1] = {0, 0, 0, 60, 60, 200, kind = "breakable", id = 4000}
				found.buildings, found.links = {all(20)}, {21, 22, 23, 24}
				local map = RM.Build(w, found, yes)
				local bytes = RM.Encode(map, {bspSize = 123456789, rule = 7})
				expect(type(bytes)).to.equal("string")
				local back, header = RM.Decode(bytes)
				expect(back ~= nil).to.beTrue()
				expect(difference(map, back)).to.equal("")
				expect(back.key).to.equal(map.key)
				expect(header.bspSize).to.equal(123456789)
				expect(header.rule).to.equal(7)
				expect(RM.Encode(back, header)).to.equal(bytes)
			end
		},
		{
			name = "no room at all: an empty map, a file, no error, 0 everywhere",
			func = function()
				local w, found = empty()
				local map = RM.Build(w, found, yes)
				expect(#map.rooms + #map.openings + #map.buildings).to.equal(0)
				local back = RM.Decode(RM.Encode(map, {bspSize = 1, rule = 1}))
				expect(difference(map, back)).to.equal("")
				expect(RM.At(RM.Index(back), 0, 0, 0)).to.equal(0)
				expect(RM.At(nil, 0, 0, 0)).to.equal(0)
			end
		},
		{
			name = "a file cut anywhere, or with one byte changed anywhere, is refused with a reason and without an error",
			func = function()
				local w, found = house()
				local bytes = RM.Encode(RM.Build(w, found, yes), {bspSize = 5, rule = 1})
				expect(RM.Decode(bytes) ~= nil).to.beTrue()

				for i = 0, #bytes - 1 do
					local map, why = RM.Decode(string.sub(bytes, 1, i))
					expect(map).to.beNil()
					expect(type(why)).to.equal("string")
				end

				for i = 1, #bytes do
					for _, add in ipairs({1, 128, 255}) do
						local bad = string.sub(bytes, 1, i - 1) .. string.char((string.byte(bytes, i) + add) % 256) .. string.sub(bytes, i + 1)
						expect((RM.Decode(bad))).to.beNil()
					end
				end

				expect((RM.Decode(bytes .. "\0"))).to.beNil()
				expect((RM.Decode(""))).to.beNil()
				expect((RM.Decode(nil))).to.beNil()
				expect((RM.Decode(12))).to.beNil()
			end
		},
		{
			name = "a file made wrong on purpose, its checksum put right, is refused or read whole: no error, no number of a room or an opening that is not there",
			func = function()
				local w, found = village(2, 2, 2, 3)
				local bytes = RM.Encode(RM.Build(w, found, yes), {bspSize = 5, rule = 1})
				local body = string.sub(bytes, 1, -5)
				local r = rng(77)

				for _ = 1, 3000 do
					local i = r(#body) + 1
					local bad = string.sub(body, 1, i - 1) .. string.char(r(256)) .. string.sub(body, i + 1)
					local ok, map = pcall(RM.Decode, RM.Seal(bad))
					expect(ok).to.beTrue()

					if map then
						for _, o in ipairs(map.openings) do
							for side = 1, 2 do expect(o.rooms[side] == 0 or map.rooms[o.rooms[side]] ~= nil).to.beTrue() end
						end

						for _, room in ipairs(map.rooms) do
							expect(room.building == 0 or map.buildings[room.building] ~= nil).to.beTrue()

							for _, q in ipairs(room.rects) do expect(q.x2 > q.x1 and q.y2 > q.y1 and q.zmax >= q.zmin).to.beTrue() end
						end
					end
				end
			end
		},
		{
			name = "At: two rooms above one another, a jump, a step under the sampled floor, the border of a rect, the sky over the roof, bad numbers",
			func = function()
				local w, found = empty()
				floor(w, found, {"1111", "1111", "1111", "1111"}, {h = 128})
				floor(w, found, {"2222", "2222", "2222", "2222"}, {z = 144, h = 128})
				found.buildings[1] = {1, 2}
				local at = RM.Index(RM.Build(w, found, yes))
				expect(RM.At(at, 32, 32, 0)).to.equal(1)
				expect(RM.At(at, 32, 32, 70)).to.equal(1) -- in a jump
				expect(RM.At(at, 32, 32, 128)).to.equal(1)
				expect(RM.At(at, 32, 32, 144)).to.equal(2)
				expect(RM.At(at, 32, 32, 130)).to.equal(2) -- a foot lower than the floor of the column: a step
				expect(RM.At(at, 32, 32, 200)).to.equal(2)
				expect(RM.At(at, 32, 32, -10)).to.equal(1)
				expect(RM.At(at, 32, 32, -60)).to.equal(0)
				expect(RM.At(at, 32, 32, 290)).to.equal(0) -- on the roof

				for _, p in ipairs({{0, 0}, {64, 64}, {0, 64}, {64, 32}}) do expect(RM.At(at, p[1], p[2], 0)).to.equal(1) end

				-- a loft over the low half of a room whose other half is higher: both rects hold the point, the floor under the feet says which
				local w2, found2 = empty()
				floor(w2, found2, {"1111", "1111"}, {ceil = function(ix) return ix < 2 and 80 or 140 end})
				floor(w2, found2, {"22", "22"}, {z = 96, h = 100})
				found2.buildings[1] = {1, 2}
				local loft = RM.Index(RM.Build(w2, found2, yes))
				expect(RM.At(loft, 10, 10, 96)).to.equal(2)
				expect(RM.At(loft, 10, 10, 60)).to.equal(1)
				expect(RM.At(loft, 50, 10, 96)).to.equal(1)

				expect(RM.At(at, 64.01, 32, 0)).to.equal(0)
				expect(RM.At(at, -0.01, 32, 0)).to.equal(0)
				expect(RM.At(at, 1e9, 32, 0)).to.equal(0)
				expect(RM.At(at, 0 / 0, 32, 0)).to.equal(0)
				expect(RM.At(at, 32, 32, 0 / 0)).to.equal(0)
				expect(RM.At(at, math.huge, -math.huge, 0)).to.equal(0)
				expect(RM.At(at, nil, 32, 0)).to.equal(0)
			end
		},
		{
			name = "a hole in the roof: the open part of a room goes up to its roof, not to the sky; a floor above that roof keeps the height of a man",
			func = function()
				local w, found = empty()
				floor(w, found, {"11111111", "11111111", "11111111", "11111111"}, {ceil = function(ix) return ix < 6 and 128 or 1920 end, floor = function(ix) return ix == 7 and 100 or 0 end})
				for i = 1, w.n do w.sky[i] = w.c[i] == 1920 end
				found.buildings[1] = {1}
				local map = RM.Build(w, found, yes)
				expect(map.rooms[1].maxs.z).to.equal(172)
				expect(map.buildings[1].maxs.z).to.equal(172)
				expect(map.rooms[1].ceiling).to.equal(128)
				local at = RM.Index(map)
				expect(RM.At(at, 100, 32, 60)).to.equal(1)
				expect(RM.At(at, 100, 32, 300)).to.equal(0)
				expect(RM.At(at, 120, 32, 100)).to.equal(1)
				expect(w.c[8]).to.equal(1920) -- the World is not changed
				-- without any roof the height stays as it was read
				for i = 1, w.n do w.sky[i] = true end
				expect(RM.Build(w, found, yes).rooms[1].maxs.z).to.equal(1920)
			end
		},
		{
			name = "At on a staircase from one room to the other: every step answers a room, the lower one then the upper one, once",
			func = function()
				local w, found = empty()
				-- 20 steps of 8 u from room 1 up to room 2, which has its own floor over room 1
				floor(w, found, {string.rep("1", 20), string.rep("1", 20)}, {floor = function(ix) return ix * 8 end, ceil = function(ix) return ix < 12 and 130 or ix * 8 + 128 end})
				floor(w, found, {string.rep("2", 12), string.rep("2", 12)}, {at = {20, 0}, z = 160})
				floor(w, found, {string.rep("2", 12), string.rep("2", 12)}, {z = 160})
				found.buildings[1] = {1, 2}
				local map = RM.Build(w, found, yes)
				local at = RM.Index(map)
				local lower = RM.At(at, 8, 8, 0)
				local upper = lower == 1 and 2 or 1
				expect(lower > 0).to.beTrue()

				for ix = 0, 31 do
					local z = math.min(ix * 8, 160)

					for _, dx in ipairs({0.5, 8, 15.5}) do
						for _, up in ipairs({-7, 0, 1, 40}) do expect(RM.At(at, ix * G + dx, 16, z + up)).to.equal(ix < 20 and lower or upper) end
					end
				end
			end
		},
		{
			name = "At is what the cells say, on 3000 points of made-up levels",
			func = function()
				for seed = 1, 3 do
					local w, found = village(3, 3, 2, seed + 20)
					local map = RM.Build(w, found, yes)
					local index = RM.Index(map)
					local r = rng(seed)
					-- which number of the map a room of the finder has: read at the center of each room
					local number = {[0] = 0}

					for id, room in ipairs(map.rooms) do number[reference(w, found, room.center.x, room.center.y, room.center.z)] = id end

					for _ = 1, 1000 do
						-- never on a border: there both answers are right
						local x, y = r(900) - 50 + 0.5, r(900) - 50 + 0.5
						local z = r(2) * 160 + r(60) + 60
						local want, got = reference(w, found, x, y, z), RM.At(index, x, y, z)

						if want > 0 then expect(got).to.equal(number[want]) end
						if got > 0 and want == 0 then
							-- only the height may differ from the cell: the point is over a cell of that room
							local over = false

							for i = 1, w.n do
								if number[found.label[i]] == got and math.abs(w.x0 + w.ix[i] * G - x) <= 8 and math.abs(w.y0 + w.iy[i] * G - y) <= 8 then over = true end
							end

							expect(over).to.beTrue()
						end
					end
				end
			end
		},
		{
			name = "At on 500 rooms: under 1000 ns, and no memory",
			timing = true,
			func = function()
				local w, found = village(16, 16, 2, 11)
				local map = RM.Build(w, found, yes)
				expect(#map.rooms).to.equal(512)
				local index = RM.Index(map)
				local r = rng(4)
				local xs, ys, zs = {}, {}, {}

				for i = 1, 1000 do xs[i], ys[i], zs[i] = r(4200), r(4200), r(2) * 160 + r(100) end

				local at = RM.At

				local n = 0

				local function ask(count)
					for i = 1, count do n = n + at(index, xs[i % 1000 + 1], ys[i % 1000 + 1], zs[i % 1000 + 1]) end
				end

				local ns, hits, memory = unhooked(function()
					ask(200000) -- the same loop once before: what the compiler keeps is not what a call costs
					collectgarbage()
					collectgarbage("stop")
					local before = collectgarbage("count")
					local t0 = SysTime()
					ask(200000)
					local t1 = SysTime()
					local after = collectgarbage("count")
					collectgarbage("restart")

					return (t1 - t0) / 200000 * 1e9, n, after - before
				end)

				local rects = 0

				for _, room in ipairs(map.rooms) do rects = rects + #room.rects end

				print(string.format("[roommap perf] At: %.0f ns on %d rooms, %d rects, %.1f KB for 200000 calls", ns, #map.rooms, rects, memory))
				expect(hits > 0).to.beTrue()
				expect(ns < 1000).to.beTrue()
				expect(memory < 64).to.beTrue()
			end
		},
		{
			name = "the long loops give the hand back: yield is called at least once every 5000 cells",
			func = function()
				local w, found = village(6, 6, 2, 8)
				local n = 0
				local map = RM.Build(w, found, {shoot = yes.shoot, yield = function() n = n + 1 end})
				expect(n >= w.n / 5000).to.beTrue()
				n = 0
				local bytes = RM.Encode(map, {bspSize = 1, rule = 1}, function() n = n + 1 end)
				expect(n > 0).to.beTrue()
				n = 0
				RM.Decode(bytes, function() n = n + 1 end)
				expect(n > 0).to.beTrue()
			end
		},
		{
			name = "NavMeshNG.Rooms: nothing before a map is set, then the records, the counts and the answers; an unknown number is nil",
			func = function()
				local R = NavMeshNG.Rooms
				local was = {R.map, R.index, R.info}

				local ok, err = pcall(function()
					R.Set(nil)
					expect(R.Ready()).to.beFalse()
					expect(R.Info()).to.beNil()
					expect(R.At(Vector(10, 10, 0))).to.equal(0)
					expect(R.Room(1)).to.beNil()
					expect(table.concat({R.Count()}, " ")).to.equal("0 0 0")
					local w, found = house()
					local map = RM.Build(w, found, yes)
					R.Set(map, "computed", "some_map")
					expect(R.Ready()).to.beTrue()
					expect(R.At(Vector(10, 10, 0))).to.equal(1)
					expect(R.At(Vector(100, 10, 0))).to.equal(2)
					expect(R.At(Vector(1000, 10, 0))).to.equal(0)
					expect(R.At(nil)).to.equal(0)
					expect(R.Room(2)).to.equal(map.rooms[2])
					expect(R.Opening(1)).to.equal(map.openings[1])
					expect(R.Building(1)).to.equal(map.buildings[1])
					expect(R.Room(3)).to.beNil()
					expect(table.concat({R.Count()}, " ")).to.equal("2 3 1")
					local info = R.Info()
					expect(info.map .. " " .. info.source .. " " .. info.rooms .. " " .. info.openings .. " " .. info.buildings).to.equal("some_map computed 2 3 1")
					expect(info.key).to.equal(map.key)
				end)

				R.map, R.index, R.info = unpack(was, 1, 3)

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NavMeshNG.Rooms, the lists: the buildings, the rooms of one, the openings of a building or a room, all or of some kinds; empty lists with no map",
			func = function()
				local R = NavMeshNG.Rooms
				local was = {R.map, R.index, R.info}

				local function ids(list)
					local t = {}

					for i, r in ipairs(list) do t[i] = r.id end

					return table.concat(t, " ")
				end

				local ok, err = pcall(function()
					R.Set(nil)
					expect(#R.Buildings()).to.equal(0)
					expect(#R.RoomsOf(nil)).to.equal(0)
					expect(#R.OpeningsOf(nil, "door")).to.equal(0)
					local map = RM.Build(select(1, house()), select(2, house()), yes)
					R.Set(map, "computed", "some_map")
					expect(#R.Buildings()).to.equal(1)
					local b = R.Buildings()[1]
					expect(b).to.equal(map.buildings[1])
					expect(ids(R.RoomsOf(b))).to.equal("1 2")
					expect(R.RoomsOf(b)[2]).to.equal(map.rooms[2])
					expect(ids(R.OpeningsOf(b))).to.equal(table.concat(b.openings, " "))
					expect(#R.OpeningsOf(b)).to.equal(3)
					expect(#R.OpeningsOf(b, "window")).to.equal(1)
					expect(R.OpeningsOf(b, "window")[1].kind).to.equal("window")
					expect(#R.OpeningsOf(b, "window", "door")).to.equal(2)
					expect(#R.OpeningsOf(b, "ladder")).to.equal(0)
					expect(#R.OpeningsOf(map.rooms[2], "door")).to.equal(1)
					expect(#R.OpeningsOf(map.rooms[2], "window")).to.equal(0)
				end)

				R.map, R.index, R.info = unpack(was, 1, 3)

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NavMeshNG.Rooms.Where: the building, the room and the level of a place, indoors or not; a link has no building; outside a room the in/out map answers",
			func = function()
				local R, Z = NavMeshNG.Rooms, NavMeshNG.Zones
				local was, isIndoor = {R.map, R.index, R.info}, Z.IsIndoor
				local roof = false

				local ok, err = pcall(function()
					Z.IsIndoor = function() return roof end
					R.Set(nil)
					local p = R.Where(Vector(10, 10, 0))
					expect(p.indoor).to.beFalse()
					expect(p.room == nil and p.building == nil and p.level == nil).to.beTrue()
					roof = true
					expect(R.Where(Vector(10, 10, 0)).indoor).to.beTrue()
					roof = false
					local w, found = house()
					local map = RM.Build(w, found, yes)
					R.Set(map, "computed", "some_map")
					p = R.Where(Vector(100, 10, 0))
					expect(p.indoor).to.beTrue()
					expect(p.room).to.equal(map.rooms[2])
					expect(p.building).to.equal(map.buildings[1])
					expect(p.level).to.equal(0)
					p = R.Where(Vector(1000, 10, 0))
					expect(p.indoor).to.beFalse()
					expect(p.room == nil and p.building == nil and p.level == nil).to.beTrue()
					expect(R.Where(nil).indoor).to.beFalse()
					map.rooms[2].link, map.rooms[2].building = true, 0
					p = R.Where(Vector(100, 10, 0))
					expect(p.room).to.equal(map.rooms[2])
					expect(p.building == nil and p.level == nil).to.beTrue()
				end)

				R.map, R.index, R.info = unpack(was, 1, 3)
				Z.IsIndoor = isIndoor

				if not ok then error(err, 0) end
			end
		},
		{
			name = "the drawing of a ladder: two rails and rungs in the plane of the ladder, between its foot and its head, leaning with it; without a side the lean gives it; no height, no drawing",
			func = function()
				local function box(quads)
					local lo, hi = Vector(math.huge, math.huge, math.huge), Vector(-math.huge, -math.huge, -math.huge)

					for _, quad in ipairs(quads) do
						expect(#quad).to.equal(4)

						for _, p in ipairs(quad) do
							for _, k in ipairs({"x", "y", "z"}) do lo[k], hi[k] = math.min(lo[k], p[k]), math.max(hi[k], p[k]) end
						end
					end

					return lo, hi
				end

				-- the climber is on the side of -x: the ladder is wide along y, and thin along x
				local quads = RM.LadderQuads({foot = Vector(100, 50, 0), head = Vector(100, 50, 160), normal = Vector(-1, 0, 0), width = 32})
				local lo, hi = box(quads)
				expect(#quads).to.equal(4 + 2 * 10) -- a rung every 16 u
				expect(math.abs(lo.y - 34) < 0.01 and math.abs(hi.y - 66) < 0.01).to.beTrue()
				expect(hi.x - lo.x < 5 and lo.x > 90 and hi.x <= 101).to.beTrue()
				expect(math.abs(lo.z) < 0.01 and math.abs(hi.z - 160) < 0.01).to.beTrue()
				-- one that leans, its side not known: wide across the lean
				lo, hi = box(RM.LadderQuads({foot = Vector(0, 0, 0), head = Vector(60, 0, 160), width = 32}))
				expect(math.abs(hi.y - lo.y - 32) < 0.01).to.beTrue()
				expect(hi.x > 55 and lo.x < 5).to.beTrue()
				-- a very long one: fewer rungs, not thousands of quads
				expect(#RM.LadderQuads({foot = Vector(0, 0, 0), head = Vector(0, 0, 8000), width = 32}) <= 132).to.beTrue()
				expect(#RM.LadderQuads({foot = Vector(0, 0, 0), head = Vector(0, 0, 0), width = 32})).to.equal(0)
			end
		},
		{
			name = "NavMeshNG.Rooms.Views: the rooms seen through the openings the feet do not take, one entry per opening, from both sides; not the door, not the window on the open air; the same rule as sees",
			func = function()
				local R = NavMeshNG.Rooms
				local was = {R.map, R.index, R.info}

				local function text(room)
					local t = {}

					for i, v in ipairs(R.Views(room)) do t[i] = v.room.id .. " by " .. v.opening.kind end

					table.sort(t)

					return table.concat(t, ", ")
				end

				local ok, err = pcall(function()
					R.Set(nil)
					expect(#R.Views(nil)).to.equal(0)
					local w, found = house()
					opening(found, 1, 2, 64, 0, 64, 10, {kind = "window", walk = false, bottom = 40, top = 90, sill1 = 40, sill2 = 40})
					opening(found, 2, 1, 64, 50, 64, 60, {kind = "ledge", walk = false})
					local map = RM.Build(w, found, yes)
					R.Set(map, "computed", "some_map")
					expect(text(map.rooms[1])).to.equal("2 by ledge, 2 by window")
					expect(text(map.rooms[2])).to.equal("1 by ledge, 1 by window")
					expect(table.concat(map.rooms[1].sees, " ")).to.equal("2")
					local v = R.Views(map.rooms[1])[1]
					expect(v.room).to.equal(map.rooms[2])
					expect(v.opening).to.equal(map.openings[v.opening.id])
					v.opening.walk = true
					expect(#R.Views(map.rooms[1])).to.equal(1)
					expect(#R.Views(nil)).to.equal(0)
				end)

				R.map, R.index, R.info = unpack(was, 1, 3)

				if not ok then error(err, 0) end
			end
		},
		{
			name = "NavMeshNG.Rooms.Entity: the door of an opening as it is now in the level; nil for a hole and for a door that is gone",
			func = function()
				local R = NavMeshNG.Rooms
				local get = ents.GetMapCreatedEntity
				local asked, door = nil, game.GetWorld()

				local ok, err = pcall(function()
					ents.GetMapCreatedEntity = function(id)
						asked = id

						return door
					end

					expect(R.Entity({kind = "door", entity = 1234})).to.equal(door)
					expect(asked).to.equal(1234)
					door = NULL
					expect(R.Entity({kind = "door", entity = 1234})).to.beNil()
					expect(select("#", R.Entity({kind = "door", entity = 1234}))).to.equal(1) -- tostring(R.Entity(o)) does not raise
					asked = nil
					expect(R.Entity({kind = "passage"})).to.beNil()
					expect(R.Entity(nil)).to.beNil()
					expect(asked).to.beNil()
				end)

				ents.GetMapCreatedEntity = get

				if not ok then error(err, 0) end
			end
		},
	}
})
