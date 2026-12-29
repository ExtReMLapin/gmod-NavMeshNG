-- ROOMS, OPENINGS AND BUILDINGS (lua/navmeshng/sv_roomfind.lua, NavMeshNG.RoomFind), GLuaTest, server realm. The module is pure: every level here is drawn with characters, 16 u each, first line = north.
--   "." open ground under the sky   "r" roofed, ceiling at 128   "l" under a lintel, ceiling at 104   "h" ceiling at 192   "t" ceiling at 800   "s" a shelf, ceiling at 44   0..9 = a slope, ceiling at 128 + 12 x the digit   "#" or " " a wall
-- The plans come from the laboratory of the method (hand-checked against pictures of real maps); the ones with a place name are the reduced copy of a real place.

local CEIL = {["."] = 9999, r = 128, l = 104, h = 192, t = 800, s = 44}

-- drawn(plans, o) -> found, at(column, line, plan) = the room there. plans = a drawing, or several one over the other: {text, z = floor height}
-- o.doors / o.panes = {x0, y0, x1, y1} in cells of the drawing, south-west corner = 0, 0 (closed leaves / panes the body does not pass and the eyes do)   o.floor(i, j, plan) = another floor height
-- o.fill(i, j) = top of furniture   o.ladders   o.joins = links between two plans are looked for too (stairs)
local function drawn(plans, o)
	o = o or {}

	if type(plans) == "string" then plans = {{plans, z = 0}} end

	local W = {n = 0, m = 0, g = 16, x0 = 0, y0 = 0, doors = {}, ladders = o.ladders or {}, panes = {}}
	for _, k in ipairs({"f", "c", "ix", "iy", "sky", "fill", "disp", "void", "a", "b", "axis", "walk", "see", "door"}) do W[k] = {} end

	local at, heights, columns = {}, {}, {}

	for p, plan in ipairs(plans) do
		local lines = {}

		for line in string.gmatch(plan[1], "[^\n]+") do lines[#lines + 1] = line end

		heights[p], at[p] = #lines, {}

		for j, line in ipairs(lines) do
			for i = 0, #line - 1 do
				local ch = string.sub(line, i + 1, i + 1)

				if ch ~= "#" and ch ~= " " then
					local n, y = W.n + 1, #lines - j
					local key = i * 1000 + y

					W.n = n
					W.ix[n], W.iy[n] = i, y
					W.f[n] = o.floor and o.floor(i, y, p) or plan.z or 0
					W.c[n] = (plan.z or 0) + (tonumber(ch) and 128 + 12 * tonumber(ch) or CEIL[ch])
					W.sky[n], W.disp[n], W.void[n] = ch == ".", false, false
					W.fill[n] = o.fill and o.fill(i, y) or false
					at[p][key] = n
					columns[key] = columns[key] or {}
					table.insert(columns[key], {n = n, plan = p})
				end
			end
		end
	end

	local function crosses(list, u, v, axis)
		local x, y = (W.ix[u] + W.ix[v]) / 2, (W.iy[u] + W.iy[v]) / 2

		for i, s in ipairs(list or {}) do
			local alongX = s[3] > s[1]

			if alongX == (axis == 1) and x >= s[1] - 0.5 and x <= s[3] + 0.5 and y >= s[2] - 0.5 and y <= s[4] + 0.5 then return i end
		end
	end

	local keys = {}
	for key in pairs(columns) do keys[#keys + 1] = key end
	table.sort(keys)

	for axis = 0, 1 do
		for _, key in ipairs(keys) do
			for _, u in ipairs(columns[key]) do
				for _, v in ipairs(columns[key + (axis == 0 and 1000 or 1)] or {}) do
					local hi, lo = math.max(W.f[u.n], W.f[v.n]), math.min(W.c[u.n], W.c[v.n])

					if lo - hi >= 16 and (u.plan == v.plan or o.joins) then
						local bits = 0

						for i, h in ipairs({hi + 20, hi + 40, hi + 64, lo - 8}) do
							if h > hi and h < lo - 1 then bits = bits + 2 ^ (i - 1) end
						end

						local m = W.m + 1
						W.m = m
						W.a[m], W.b[m], W.axis[m], W.see[m] = u.n, v.n, axis, bits
						W.walk[m] = crosses(o.panes, u.n, v.n, axis) and 0 or bits
						W.door[m] = crosses(o.doors, u.n, v.n, axis) or 0
					end
				end
			end
		end
	end

	for i in ipairs(o.doors or {}) do W.doors[i] = {seg = {0, 0, 0, 0, 0, 104}} end

	local found = NavMeshNG.RoomFind.Detect(W)

	return found, function(i, j, p)
		p = p or 1

		return found.label[at[p][i * 1000 + heights[p] - 1 - j]]
	end
end

local function rep(line, times) return string.rep(line .. "\n", times or 1) end

-- a drawing in the middle of open ground: 6 cells all round
local function boxed(text)
	local lines, w = {}, 0

	for line in string.gmatch(text, "[^\n]+") do
		lines[#lines + 1] = line
		w = math.max(w, #line)
	end

	local side = rep(string.rep(".", w + 12), 6)

	for i, line in ipairs(lines) do lines[i] = "......" .. line .. string.rep(".", w - #line) .. "......" end

	return side .. table.concat(lines, "\n") .. "\n" .. side
end

local function wall(n) return rep(string.rep("#", n)) end

local function kinds(found, walk)
	local t = {}
	for _, o in ipairs(found.openings) do if walk == nil or o.walk == walk then t[#t + 1] = o.kind end end
	table.sort(t)

	return table.concat(t, " ")
end

-- the group of a room, 0 = none
local function building(found, r)
	for i, list in ipairs(found.buildings) do if table.HasValue(list, r) then return i end end

	return 0
end

local cases = {}
local function case(name, func) cases[#cases + 1] = {name = name, func = func} end

-- ------------------------------------------------------------------------------------------------------------------------------- rooms

local ROOM = "#" .. string.rep("r", 14) .. "#"

case("a strip where no player fits is no room: it goes with the room beside it, or with none; one 32 wide is a room", function()
	local hall, strip = wall(26) .. rep("#" .. string.rep("h", 24) .. "#", 10), string.rep("#\n", 11)
	local function level(lines) return {{hall .. string.rep(" \n", lines) .. wall(26), z = 0}, {strip .. rep(" " .. string.rep("r", 24), lines) .. "#", z = 128}} end

	local found, at = drawn(level(1), {joins = true})
	expect(found.count).to.equal(1)
	expect(at(5, 11, 2)).to.equal(1)
	expect(#found.openings).to.equal(0)

	found, at = drawn(level(2), {joins = true})
	expect(found.count).to.equal(2)
	expect(at(5, 11, 2) ~= at(5, 5, 1)).to.beTrue()

	expect((drawn(boxed(wall(26) .. rep("#" .. string.rep("r", 24) .. "#") .. wall(26)))).count).to.equal(0)
	expect((drawn(boxed(wall(26) .. rep("#" .. string.rep("r", 24) .. "#", 2) .. wall(26)))).count).to.equal(1)
end)

case("two rooms joined by a doorway under a lintel are two rooms, one passage 48 wide between them", function()
	local found, at = drawn(boxed(wall(16) .. rep(ROOM, 10) .. rep("######lll#######") .. rep(ROOM, 10) .. wall(16)))
	expect(found.count).to.equal(2)
	expect(at(12, 10) ~= at(12, 22)).to.beTrue()
	expect(#found.openings).to.equal(1)
	expect(found.openings[1].kind).to.equal("passage")
	expect(found.openings[1].width).to.equal(48)
	expect(found.openings[1].top).to.equal(104)
	expect(#found.buildings).to.equal(1)
end)

case("a passage as high as the ceiling, 112 wide and 128 long, makes two rooms: the red line of ep2_outland_03", function()
	local wide = "#" .. string.rep("r", 30) .. "#"
	local found, at = drawn(boxed(wall(32) .. rep(wide, 16) .. rep("############rrrrrrr#############", 8) .. rep(wide, 16) .. wall(32)))
	expect(found.count).to.equal(2)
	expect(at(20, 10) ~= at(20, 42)).to.beTrue()
	expect(kinds(found)).to.equal("passage")
	expect(found.openings[1].width).to.equal(112)
	-- in the middle of the passage, not at one end: 6 + 1 + 16 lines of ground, wall and room under it, half of its 8 lines, minus half a cell
	expect(math.abs((found.openings[1].y0 + found.openings[1].y1) / 2 - (6 + 1 + 16 + 4 - 0.5) * 16) <= 16).to.beTrue()
end)

case("an opening without a door 80 or 96 wide makes two rooms, with and without a lintel", function()
	for _, gap in ipairs({5, 6}) do
		for _, ch in ipairs({"l", "r"}) do
			local line = "#" .. string.rep("r", 20) .. "#"
			local jamb = "########" .. string.rep(ch, gap) .. string.rep("#", 14 - gap)
			local found = drawn(boxed(wall(22) .. rep(line, 14) .. rep(jamb) .. rep(line, 14) .. wall(22)))
			expect(found.count).to.equal(2)
		end
	end
end)

case("a closed leaf alone makes two rooms and a door; without it the same place is one room", function()
	local text = boxed(wall(26) .. rep("#" .. string.rep("r", 24) .. "#", 8) .. wall(26))
	expect((drawn(text)).count).to.equal(1)

	local found = drawn(text, {doors = {{18.5, 0, 18.5, 99}}})
	expect(found.count).to.equal(2)
	expect(kinds(found, true)).to.equal("door")
	expect(found.openings[1].door).to.equal(1)
end)

case("a garage with its front open and a room whose front is blown out are rooms", function()
	expect((drawn(boxed(wall(17) .. rep("#rrrrrrrrrrrrrrr#", 10) .. rep("##rrrrrrrrrrr####")))).count).to.equal(1)
	expect((drawn(boxed(wall(18) .. rep("#rrrrrrrrrrrrrrrr#", 11)))).count).to.equal(1)
end)

case("a bus shelter, an awning, an open corner, a carport, eaves and a wide recess are not rooms", function()
	expect((drawn(boxed(wall(14) .. rep("#rrrrrrrrrrrr#", 5)))).count).to.equal(0)
	expect((drawn(boxed(wall(8) .. rep("#rrrrrr#", 5)))).count).to.equal(0)
	expect((drawn(boxed(wall(20) .. rep("rrrrrrrrrrrrrrrrrrrr", 10)))).count).to.equal(0)
	expect((drawn(boxed(wall(20) .. rep("#rrrrrrrrrrrrrrrrrrr", 10)))).count).to.equal(0)
	expect((drawn(boxed(rep("rrrrrrrrrrrr", 4) .. rep("#rrrrrrrrrr#") .. rep("rrrrrrrrrrrr", 6)))).count).to.equal(0)
	expect((drawn(boxed(wall(20) .. rep("rrrrrrrrrrrrrrrrrrrr", 3)))).count).to.equal(0)
	expect((drawn(boxed(wall(34) .. rep("#" .. string.rep("r", 32) .. "#", 11)))).count).to.equal(0)
end)

case("a higher bay on the side, a beam, or a beam with its two posts do not cut a straight corridor", function()
	expect((drawn(boxed(wall(50) .. rep("#" .. string.rep("r", 20) .. "hhhh" .. string.rep("r", 24) .. "#", 8) .. rep(string.rep("#", 21) .. "hhhh" .. string.rep("#", 25), 3) .. wall(50)))).count).to.equal(1)

	for _, beam in ipairs({"#llllllll#", "##llllll##"}) do
		expect((drawn(boxed(wall(10) .. rep("#rrrrrrrr#", 20) .. rep(beam) .. rep("#rrrrrrrr#", 20) .. wall(10)))).count).to.equal(1)
	end
end)

case("under a very high roof, half of the walls is not enough: the beach under a house on piles (gm_lakeview)", function()
	local function under(ch) return drawn(boxed(wall(40) .. rep(string.rep(ch, 40), 10) .. rep(string.rep("#", 18) .. string.rep(ch, 22)))) end
	expect((under("r")).count).to.equal(1)
	expect((under("t")).count).to.equal(0)
	expect(#(under("t")).openings).to.equal(0)
	-- a hall as high, with its walls and a way in
	expect((drawn(boxed(wall(40) .. rep("#" .. string.rep("t", 38) .. "#", 20) .. rep(string.rep("#", 18) .. "llll" .. string.rep("#", 18))))).count).to.equal(1)
end)

case("a shelf of three boards does not stop the finder (gm_rutland_home)", function()
	local function boards(row) return boxed(wall(16) .. rep("#" .. string.rep(row, 14) .. "#") .. rep("#" .. string.rep("s", 14) .. "#") .. wall(16)) end
	local low = boards("9")
	local high = string.gsub(boards(" "), "[%.#]", " ")
	local ok, err = pcall(drawn, {{low, z = 0}, {high, z = 48}, {high, z = 108}}, {joins = true, fill = function(_, y) return y == 7 end})
	expect(ok and "" or err).to.equal("")
end)

case("a lower corridor that ends in the corner of a higher room is another room", function()
	expect((drawn(boxed(wall(44) .. rep("#" .. string.rep("r", 24) .. string.rep("h", 18) .. "#", 8) .. rep(string.rep("#", 25) .. string.rep("h", 18) .. "#", 10) .. wall(44)))).count).to.equal(2)
end)

case("a doorway under a sloped ceiling is seen, the slope itself cuts nothing", function()
	local slope = ""
	for k = 9, 0, -1 do slope = slope .. rep("#" .. string.rep(tostring(k), 14) .. "#") end

	local found, at = drawn(boxed(wall(16) .. slope .. rep("#####llll#######") .. rep(ROOM, 10) .. wall(16)))
	expect(found.count).to.equal(2)
	expect(at(6 + 3, 6 + 1)).to.equal(at(6 + 12, 6 + 9))
end)

case("a skylight belongs to the room under it", function()
	local found, at = drawn(boxed(wall(16) .. rep(ROOM, 5) .. rep("#rrrrr....rrrrr#", 4) .. rep(ROOM, 5) .. wall(16)))
	expect(found.count).to.equal(1)
	expect(at(6 + 7, 6 + 7)).to.equal(at(6 + 2, 6 + 2))
end)

case("the top of a table is in the room around it", function()
	local function table_(i, y) return i >= 12 and i <= 15 and y >= 10 and y <= 12 end
	local found, at = drawn(boxed(wall(16) .. rep(ROOM, 12) .. wall(16)), {fill = table_, floor = function(i, y) return table_(i, y) and 40 or 0 end})
	expect(found.count).to.equal(1)
	expect(at(13, 6 + 8)).to.equal(at(8, 8))
	expect(#found.openings).to.equal(0)
end)

case("a counter 80 high across a whole corridor does not cut it", function()
	local function counter(_, y) return y >= 20 and y <= 21 end
	local found = drawn(boxed(wall(10) .. rep("#rrrrrrrr#", 30) .. wall(10)), {fill = function(i, y) return i > 6 and i < 15 and counter(i, y) end, floor = function(i, y) return i > 6 and i < 15 and counter(i, y) and 80 or 0 end})
	expect(found.count).to.equal(1)
end)

case("the strip of roof along the front of a house is outdoors, its door leads there", function()
	local found, at = drawn(boxed(wall(16) .. rep(ROOM, 10) .. rep("######lll#######") .. rep(string.rep("r", 16), 3)))
	expect(found.count).to.equal(1)
	expect(at(6 + 2, 6 + 13)).to.equal(0)
	expect(kinds(found, true)).to.equal("passage")
	expect(math.min(found.openings[1].r1, found.openings[1].r2)).to.equal(0)
end)

case("a nook behind a lintel joins its room, a closet of the same size behind a door is a room", function()
	local text = boxed(wall(16) .. rep(ROOM, 10) .. rep("######ll########") .. rep("#####rrrr#######", 3) .. wall(16))
	expect((drawn(text)).count).to.equal(1)
	-- the leaf hangs between the room and the doorway: line 6 + 1 + 10 from the top, 30 lines in all
	expect((drawn(text, {doors = {{12, 10.5, 13, 10.5}}})).count).to.equal(2)
end)

case("a level all under the sky, or with nothing in it, has no room and no error", function()
	local found = drawn(rep(string.rep(".", 30), 30))
	expect(found.count).to.equal(0)
	expect(#found.openings + #found.buildings).to.equal(0)

	found = drawn("####")
	expect(found.count).to.equal(0)
end)

-- ------------------------------------------------------------------------------------------------------------------------------- openings

case("a gap too thin for a body is not an opening", function()
	local room = "#rrrrrrrrrrrr#rrrrrrrrrrrr#"
	local found = drawn(boxed(wall(27) .. rep(room, 5) .. rep("#" .. string.rep("r", 25) .. "#") .. rep(room, 5) .. wall(27)))
	expect(found.count).to.equal(2)
	expect(#found.openings).to.equal(0)
end)

case("a border that turns gives one straight piece per side, never a line across the corner", function()
	local found = drawn(boxed(wall(22) .. rep("#" .. string.rep("r", 20) .. "#", 10) .. rep("#" .. string.rep("r", 20), 4) .. string.rep("#", 15) .. "......"))
	local walked = 0

	for _, o in ipairs(found.openings) do
		if o.walk then
			walked = walked + 1
			expect(math.min(math.abs(o.x0 - o.x1), math.abs(o.y0 - o.y1)) < 24).to.beTrue()
		end
	end

	expect(walked > 0).to.beTrue()
end)

case("a pane is a window: the two rooms see each other, they are two buildings", function()
	local found = drawn(boxed(wall(26) .. rep("#" .. string.rep("r", 24) .. "#", 12) .. wall(26)), {panes = {{18.5, 0, 18.5, 99}}})
	expect(found.count).to.equal(2)
	expect(kinds(found)).to.equal("window")
	expect(found.openings[1].walk).to.beFalse()
	expect(found.openings[1].see).to.beTrue()
	expect(#found.buildings).to.equal(2)
end)

-- ------------------------------------------------------------------------------------------------------------------------------- buildings

case("two houses with open ground between them are two buildings, and their doors lead outdoors", function()
	local found, at = drawn(boxed(wall(40) .. rep(ROOM .. "........" .. ROOM, 10) .. rep("######ll######## ........######ll########")))
	expect(found.count).to.equal(2)
	expect(building(found, at(8, 8)) ~= building(found, at(32, 8))).to.beTrue()

	for _, o in ipairs(found.openings) do expect(math.min(o.r1, o.r2)).to.equal(0) end
end)

-- a ground floor and an upper floor; what joins them is given by o
local function storeys(o)
	return drawn({{boxed(wall(16) .. rep(ROOM, 10) .. wall(16)), z = 0}, {(string.gsub(boxed(wall(16) .. rep(ROOM, 10) .. wall(16)), "%.", " ")), z = 160}}, o)
end

case("two floors with nothing between them are two buildings; a ladder makes them one", function()
	expect(#(storeys()).buildings).to.equal(2)

	local found = storeys({ladders = {{{160, 160, 0}, {160, 160, 160}}}})
	expect(#found.buildings).to.equal(1)
	expect(kinds(found)).to.equal("ladder")
end)

case("two floors joined only by a hole in the floor are one building (the owner's choice)", function()
	-- under the hole (9 = 236 u) the room below is as high as the one above, whose floor is at 144: links cross at the edge of the hole
	local below = boxed(wall(16) .. rep(ROOM, 4) .. rep("#rrrrr9999rrrrr#", 4) .. rep(ROOM, 4) .. wall(16))
	local above = string.gsub(boxed(wall(16) .. rep(ROOM, 4) .. rep("#rrrrr    rrrrr#", 4) .. rep(ROOM, 4) .. wall(16)), "%.", " ")
	local found, at = drawn({{below, z = 0}, {above, z = 144}}, {joins = true})
	expect(at(8, 8) > 0 and at(8, 8, 2) > 0 and at(8, 8) ~= at(8, 8, 2)).to.beTrue()
	expect(building(found, at(8, 8))).to.equal(building(found, at(8, 8, 2)))
	expect(string.find(kinds(found, false), "ledge", 1, true) ~= nil).to.beTrue()
end)

case("RoomFind.Joins: by feet, or by a drop; not by the eyes, not through the outdoors", function()
	local J = NavMeshNG.RoomFind.Joins
	expect(J({r1 = 1, r2 = 2, walk = true, kind = "passage"})).to.beTrue()
	expect(J({r1 = 1, r2 = 2, walk = false, kind = "ledge"})).to.beTrue()
	expect(J({r1 = 1, r2 = 2, walk = false, kind = "window"})).to.beFalse()
	expect(J({r1 = 1, r2 = 0, walk = true, kind = "door"})).to.beFalse()
end)

-- steps of 16 u per cell from 0 to 160, then the landing: one place drawn on one plan
case("a tall flight of stairs separates two levels of the same building, its top is an opening of kind stairs", function()
	local text = boxed(wall(40) .. rep("#" .. string.rep("9", 38) .. "#", 8) .. wall(40))
	local function height(i) return math.Clamp((i - 6 - 14) * 16, 0, 160) end
	local lines = {}
	for line in string.gmatch(text, "[^\n]+") do lines[#lines + 1] = line end

	local found, at = drawn({{text, z = 0}}, {floor = function(i, y) return y > 6 and y < 15 and i > 6 and i < 45 and height(i) or 0 end})
	-- under a ceiling of 236 the landing at 160 keeps 76 u: a body stands there
	expect(at(10, 10) > 0 and at(42, 10) > 0 and at(10, 10) ~= at(42, 10)).to.beTrue()
	expect(kinds(found)).to.equal("stairs")
	expect(#found.buildings).to.equal(1)
end)

case("a long tunnel between two houses is a link, in no building", function()
	local house = "#" .. string.rep("r", 14)
	local solid = string.rep("#", 40)
	local text = boxed(rep(string.rep("#", 15) .. solid .. string.rep("#", 15)) .. rep(house .. solid .. string.rep("r", 14) .. "#", 6) .. rep(house .. "l" .. string.rep("r", 38) .. "l" .. string.rep("r", 14) .. "#", 5)
		.. rep(house .. solid .. string.rep("r", 14) .. "#", 6) .. rep("######ll#######" .. solid .. "######ll#######"))
	local found, at = drawn(text)
	expect(found.count).to.equal(3)
	expect(#found.links).to.equal(1)
	expect(found.links[1]).to.equal(at(6 + 34, 6 + 9))
	expect(#found.buildings).to.equal(2)
end)

-- a covered deck 300 over the ground, between two houses, all under one roof 800 high; house = false: the deck alone, against a wall
local function deck(house)
	local side = house and "#" .. string.rep("r", 14) or ""
	local other = house and string.rep("r", 14) .. "#" or ""
	local w = 40 + #side + #other
	local up = house and rep(string.rep("#", 15) .. string.rep(" ", 40) .. string.rep("#", 15)) .. rep(side .. string.rep(" ", 40) .. other, 3) .. rep(side .. string.rep("r", 40) .. other, 6) .. rep(side .. string.rep(" ", 40) .. other, 3)
		.. rep("######ll#######" .. string.rep(" ", 40) .. "######ll#######") .. rep("      ..       " .. string.rep(" ", 40) .. "      ..       ", 2) or wall(40) .. rep(string.rep("r", 40), 6) .. rep("....", 10)
	local ground, above, blank = {}, {}, rep(string.rep(" ", w + 24), 12)

	-- the ground: 9 cells of open sky, 3 under the high roof all round, solid under what stands over it
	for line in string.gmatch(boxed(boxed(up)), "[^\n]+") do ground[#ground + 1] = string.rep(".", 9) .. string.gsub(string.sub(line, 10, -10), ".", function(c) return (c == "." or c == " ") and "t" or "#" end) .. string.rep(".", 9) end

	for i = 1, 9 do ground[i], ground[#ground + 1 - i] = string.rep(".", w + 24), string.rep(".", w + 24) end
	for line in string.gmatch(up, "[^\n]+") do above[#above + 1] = string.rep(" ", 12) .. line .. string.rep(" ", w + 12 - #line) end

	return drawn({{table.concat(ground, "\n"), z = 0}, {blank .. table.concat(above, "\n") .. "\n" .. blank, z = 300}}, {joins = true})
end

case("the open sides of a covered deck are no windows and no ledges, only the ways off it are openings", function()
	local found, at = deck(false)
	expect(found.count).to.equal(1)
	expect(at(30, 15, 2)).to.equal(1)
	expect(kinds(found, false)).to.equal("")
	expect(kinds(found, true)).to.equal("passage")
end)

case("a room whose front is blown out over a drop keeps its ledge", function()
	local up = wall(18) .. rep("#rrrrrrrrrrrrrrrr#", 11)
	local above = string.gsub(boxed(up), "%.", " ")
	local found = drawn({{(string.gsub(boxed(up), "#", "r")), z = 0}, {above, z = 300}}, {joins = true})
	expect(string.find(kinds(found, false), "ledge", 1, true) ~= nil).to.beTrue()
end)

case("two houses joined by a covered deck are one building: a tunnel is a link, an open deck is not", function()
	local found, at = deck(true)
	expect(at(12 + 35, 12 + 9, 2) > 0 and at(12 + 35, 12 + 9, 2) ~= at(12 + 5, 12 + 9, 2)).to.beTrue()
	expect(#found.links).to.equal(0)
	expect(building(found, at(12 + 5, 12 + 6, 2))).to.equal(building(found, at(12 + 65, 12 + 6, 2)))
end)

-- ------------------------------------------------------------------------------------------------------------------------------- the contract

case("the same level gives the same answer twice, and every link of the answer is in range", function()
	local text = boxed(wall(16) .. rep(ROOM, 10) .. rep("######lll#######") .. rep(ROOM, 10) .. wall(16))
	local one, two = drawn(text), drawn(text)
	expect(util.TableToJSON(one)).to.equal(util.TableToJSON(two))

	for _, o in ipairs(one.openings) do
		expect(o.r1 >= 0 and o.r1 <= one.count and o.r2 >= 0 and o.r2 <= one.count).to.beTrue()
	end
end)

case("the work is cut in slices: slice() is called, and may stop the work and go on later", function()
	local text = boxed(wall(16) .. rep(ROOM, 10) .. rep("######lll#######") .. rep(ROOM, 10) .. wall(16))
	local whole = util.TableToJSON((drawn(text)))
	local real, stops = NavMeshNG.RoomFind.Detect, 0

	NavMeshNG.RoomFind.Detect = function(W)
		local co = coroutine.create(function() return real(W, coroutine.yield) end)

		while true do
			local ok, answer = coroutine.resume(co)
			assert(ok, answer)

			if coroutine.status(co) == "dead" then return answer end

			stops = stops + 1
		end
	end

	local ok, sliced = pcall(function() return util.TableToJSON((drawn(text))) end)
	NavMeshNG.RoomFind.Detect = real
	expect(ok).to.beTrue()
	expect(sliced).to.equal(whole)
	expect(stops > 20).to.beTrue()
end)

case("the finder of the rooms job (sv_rooms.lua, S.Find) tells how far it is, forward only", function()
	local text = "rrrr\nrrrr\nrrrr\nrrrr"
	local real, last, calls = NavMeshNG.RoomFind.Detect, 0, 0

	-- drawn() asks Detect: the finder of the job in its place, which asks the real one
	NavMeshNG.RoomFind.Detect = function(W)
		NavMeshNG.RoomFind.Detect = real

		return NavMeshNG.RoomsServer.Find(W, nil, function(done, total)
			expect(done / total > last and done / total <= 1).to.beTrue()
			last, calls = done / total, calls + 1
		end)
	end

	local ok, err = pcall(drawn, text)
	NavMeshNG.RoomFind.Detect = real
	expect(ok and "" or tostring(err)).to.equal("")
	expect(calls).to.equal(2)
end)

case("the function that crashed the game (LuaJIT 2.1.0-beta3, 2026-12-29) is never compiled", function()
	local kept = {}
	local env = {NavMeshNG = {}, jit = {off = function(f, inner) kept[#kept + 1] = {f, inner} end}}
	local source = NavMeshNG.Read("navmeshng/sv_roomfind.lua")
	local run = CompileString(source, "roomfind")
	setfenv(run, setmetatable(env, {__index = _G}))
	run()
	expect(#kept).to.equal(1)
	expect(kept[1][2]).to.beTrue() -- the functions inside it too
	local line = string.Explode("\n", source)[debug.getinfo(kept[1][1], "S").linedefined]
	expect(string.find(line, "function sides(", 1, true) ~= nil).to.beTrue()
end)

return {
	groupName = "RoomFind: rooms, openings and buildings of a drawn level (server)",
	beforeAll = function()
		if not (NavMeshNG and NavMeshNG.RoomFind) then include("navmeshng/sv_roomfind.lua") end
	end,
	cases = cases,
}
