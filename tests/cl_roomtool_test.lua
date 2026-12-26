-- THE TOOL "Buildings and rooms" (lua/navmeshng/cl_roomtool.lua, the stool navmeshng_roomview), GLuaTest, client realm (on a server this file has no case). A made-up map; the selection and the rooms are put back.

local T, V, R
local saved

-- two buildings side by side (rooms 1 2 3 and 4), a tunnel (5)
local function map()
	local function room(id, building, x)
		return {id = id, building = building, level = 0, center = Vector(x + 50, 50, 0), mins = Vector(x, 0, 0), maxs = Vector(x + 100, 100, 100), length = 105, width = 52.49, openings = {}, sees = {},
			rects = {{x1 = x, y1 = 0, x2 = x + 100, y2 = 100, zmin = 0, zmax = 0}}}
	end

	local m = {key = "test", rooms = {room(1, 1, 0), room(2, 1, 100), room(3, 1, 200), room(4, 2, 1000), room(5, 0, 600)}, openings = {}, buildings = {
		{id = 1, rooms = {1, 2, 3}, openings = {1, 2}, exits = {2}, levels = {{}}, mins = Vector(0, 0, 0), maxs = Vector(300, 100, 100)},
		{id = 2, rooms = {4}, openings = {}, exits = {}, levels = {{}}, mins = Vector(1000, 0, 0), maxs = Vector(1100, 100, 100)}
	}}
	m.openings[1] = {id = 1, kind = "door", rooms = {1, 2}, a = Vector(100, 20, 0), b = Vector(100, 60, 0), center = Vector(100, 40, 40), bottom = 0, top = 80}
	m.openings[2] = {id = 2, kind = "window", rooms = {1, 0}, a = Vector(0, 20, 0), b = Vector(0, 60, 0), center = Vector(0, 40, 40), bottom = 20, top = 80}
	m.rooms[1].openings, m.rooms[2].openings = {1, 2}, {1}

	return m
end

local function roomAt(m)
	return function(p)
		for id, r in ipairs(m.rooms) do if p:WithinAABox(r.mins, r.maxs) then return id end end

		return 0
	end
end

local function words(lines)
	local out = {}

	for i, l in ipairs(lines) do out[i] = l.text end

	return table.concat(out, " | ")
end

return ({
	groupName = "NavRooms: the tool that goes round the buildings and rooms (client)",
	beforeEach = function()
		if SERVER then return end

		T, V, R = NavMeshNG.RoomTool, NavMeshNG.RoomsView, NavMeshNG.Rooms
		saved = {sel = T.sel, key = T.key, map = R.map, focus = V.Focus, waiting = V.Waiting, may = V.MayDraw}
		V.Waiting = function() return false end
		V.MayDraw = function() return true end
		V.Focus = function(f) saved.asked = f end
		R.map, T.sel = map(), {building = 0, room = 0}
	end,
	afterEach = function()
		if SERVER then return end

		T.sel, T.key, R.map, V.Focus, V.Waiting, V.MayDraw = saved.sel, saved.key, saved.map, saved.focus, saved.waiting, saved.may
	end,
	cases = CLIENT and {
		{
			name = "the tool is in the tool gun, with its texts, its icons and a panel",
			func = function()
				local tool = weapons.GetStored("gmod_tool").Tool.navmeshng_roomview
				expect(tool).to.exist()
				expect(tool.Category).to.equal("NavMeshNG")
				expect(#tool.Information).to.equal(3)

				for _, k in ipairs({"name", "desc", "left", "right", "reload"}) do
					local key = "tool.navmeshng_roomview." .. k
					expect(language.GetPhrase(key)).toNot.equal(key)
				end

				expect(T.ABOUT).to.contain("other addons")
				expect(T.ABOUT).to.contain("changes nothing")
			end
		},
		{
			name = "right click goes round the buildings and none, both ways; reload goes round the rooms of the building and all of them",
			func = function()
				local seen = {}

				for i = 1, 4 do T.Act(T.RIGHT, false) seen[i] = T.sel.building end

				expect(table.concat(seen, " ")).to.equal("1 2 0 1")
				T.Act(T.RELOAD, false)
				T.Act(T.RELOAD, false)
				expect(T.sel.room).to.equal(2)
				expect(saved.asked.room).to.equal(2)
				T.Act(T.RELOAD, true)
				T.Act(T.RELOAD, true)
				expect(T.sel.room).to.equal(0)
				T.Act(T.RELOAD, true)
				expect(T.sel.room).to.equal(3)
				T.Act(T.RIGHT, false)
				expect(T.sel.building .. " " .. T.sel.room).to.equal("2 0") -- the room of the other building is let go
				T.Act(T.RIGHT, true)
				T.Act(T.RIGHT, true)
				expect(T.sel.building).to.equal(0)
				T.Act(T.RELOAD, false)
				expect(T.sel.room).to.equal(0) -- no building, no rooms to go round
			end
		},
		{
			name = "what is aimed at: a room, a wall or a roof of a building, else where the player stands; nothing",
			func = function()
				local m = R.map
				local at, up, away = roomAt(m), Vector(0, 0, 1), Vector(5000, 0, 0)
				local function aim(hit, stand) return table.concat({T.Aim(m, at, hit, up, stand or away)}, " ") end

				expect(aim(Vector(150, 50, 0))).to.equal("1 2")
				expect(aim(Vector(150, 120, 50))).to.equal("1 0")
				expect(aim(Vector(650, 50, 0))).to.equal("0 5")
				expect(aim(Vector(3000, 50, 0), Vector(1050, 50, 10))).to.equal("2 4")
				expect(aim(Vector(3000, 50, 0))).to.equal("0 0")
			end
		},
		{
			name = "the names: the buildings with their distance, then the rooms of one, then a room with where its openings lead",
			func = function()
				local m, eye = R.map, Vector(150, 50, 50)
				expect(words(T.Labels(m, {building = 0, room = 0}, eye))).to.equal("Building 1 (3 rooms, 0 m) | Building 2 (1 room, 17 m)")
				expect(words(T.Labels(m, {building = 1, room = 0}, eye))).to.equal("Room 2 | Room 1 | Room 3")
				expect(words(T.Labels(m, {building = 1, room = 1}, eye))).to.equal("Room 1 | door to room 2 | window to the outside")

				for _ = 1, 30 do table.insert(m.rooms[1].openings, 2) end

				expect(#T.Labels(m, {building = 1, room = 1}, eye)).to.equal(13) -- a hall with many windows: the nearest ones
				expect(words(T.Labels(m, {building = 0, room = 5}, eye))).to.equal("Room 5")
			end
		},
		{
			name = "the screen of the tool gun says where one is in the list, and why there is nothing",
			func = function()
				local m = R.map
				expect(words(T.ScreenLines(m, {building = 0, room = 0}))).to.contain("2 buildings | 5 rooms")
				expect(words(T.ScreenLines(m, {building = 1, room = 0}))).to.contain("Building 1 / 2 | 3 rooms, 1 level")
				expect(words(T.ScreenLines(m, {building = 1, room = 2}))).to.contain("Building 1 / 2 | Room 2 | 2 of 3, level 0 | 2 m x 1 m, 1 opening")
				expect(words(T.ScreenLines(m, {building = 0, room = 5}))).to.contain("Tunnel | Room 5")
				expect(words(T.ScreenLines(nil, T.sel))).to.contain("No rooms yet")
				V.Waiting = function() return true end
				expect(words(T.ScreenLines(nil, T.sel))).to.contain("Waiting")
				V.MayDraw = function() return false end
				expect(words(T.ScreenLines(m, T.sel))).to.contain("Super admins")
			end
		},
		{
			name = "the same rooms sent again keep the selection, other rooms let it go; before the rooms are there a click does nothing",
			func = function()
				T.OnMap({key = "a"})
				T.sel = {building = 1, room = 2}
				T.OnMap(nil)
				T.OnMap({key = "a"})
				expect(T.sel.room).to.equal(2)
				T.OnMap({key = "b"})
				expect(T.sel.building .. " " .. T.sel.room).to.equal("0 0")
				R.map = nil
				T.Act(T.RIGHT, false)
				expect(T.sel.building).to.equal(0)
			end
		},
		{
			name = "only the selection is drawn: all the rooms, those of the building, one with the others pale and its openings",
			func = function()
				V.Focus = saved.focus
				local realSync = V.Sync
				V.Sync = function() end -- no question to the server

				local function quads(f)
					V.focus = f
					V.Free()
					local n, list = 0, V.Parts()

					for _, p in ipairs(list) do n = n + p.quads end

					return #list .. " " .. n
				end

				local ok, err = pcall(function()
					expect(quads({building = 0, room = 0})).to.equal("5 5")
					expect(quads({building = 1, room = 0})).to.equal("4 13") -- 3 floors, 2 frames of 5
					expect(quads({building = 1, room = 2})).to.equal("4 8") -- 3 floors, 1 frame
					expect(quads({building = 0, room = 5})).to.equal("1 1")
				end)

				V.focus = nil
				V.Free()
				V.Sync = realSync
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
	} or {}
})
