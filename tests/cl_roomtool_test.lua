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
		R.map, T.sel = map(), {building = 0, room = 0, list = "buildings"}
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
				expect(#tool.Information).to.equal(3) -- replaced at each frame by the buttons of the moment

				for _, k in ipairs({"name", "desc", "left", "right", "reload"}) do
					local key = "tool.navmeshng_roomview." .. k
					expect(language.GetPhrase(key)).toNot.equal(key)
				end

				expect(T.ABOUT).to.contain("other addons")
				expect(T.ABOUT).to.contain("changes nothing")
			end
		},
		{
			name = "right click is the next line of the list, reload goes into the rooms of the building and back, both the same way in the two lists",
			func = function()
				local seen = {}

				for i = 1, 4 do T.Act(T.RIGHT, false) seen[i] = T.sel.building end

				expect(table.concat(seen, " ")).to.equal("1 2 0 1")
				T.Act(T.RELOAD, false)
				expect(T.sel.list .. " " .. T.sel.building .. " " .. T.sel.room).to.equal("rooms 1 0")
				seen = {}

				for i = 1, 4 do T.Act(T.RIGHT, false) seen[i] = T.sel.room end

				expect(table.concat(seen, " ")).to.equal("1 2 3 0")
				T.Act(T.RIGHT, true)
				expect(T.sel.room).to.equal(3)
				expect(saved.asked.room).to.equal(3)
				T.Act(T.RELOAD, false)
				expect(T.sel.list .. " " .. T.sel.building .. " " .. T.sel.room).to.equal("buildings 1 0")
				T.Act(T.RIGHT, true)
				expect(T.sel.building).to.equal(0)
				T.Act(T.RELOAD, false)
				expect(T.sel.list).to.equal("buildings") -- no building, no rooms to go into
			end
		},
		{
			name = "left click takes what is aimed at: a building in the list of the buildings, a room in the list of the rooms; nothing there: the selection stays",
			func = function()
				local aim = T.Aim
				local building, room = 1, 2
				T.Aim = function() return building, room end
				local ok, err = pcall(function()
					local function click() T.Act(T.LEFT, false) return T.sel.list .. " " .. T.sel.building .. " " .. T.sel.room end

					expect(click()).to.equal("buildings 1 0")
					T.Act(T.RELOAD, false)
					expect(click()).to.equal("rooms 1 2")
					building, room = 2, 4
					expect(click()).to.equal("rooms 2 4")
					building, room = 0, 0
					expect(click()).to.equal("rooms 2 4")
					building, room = 0, 5
					expect(click()).to.equal("buildings 0 5") -- a tunnel is a room of no building
				end)
				T.Aim = aim
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "the clicks do not fire the tool gun, and its texts say what each button does now",
			func = function()
				local tool = weapons.GetStored("gmod_tool").Tool.navmeshng_roomview

				for _, k in ipairs({"LeftClick", "RightClick", "Reload"}) do expect(tool[k](tool, {})).to.beFalse() end

				local function buttons(sel)
					local out = {}

					for _, h in ipairs(T.Buttons(sel)) do out[#out + 1] = h.key .. ": " .. h.text end

					return table.concat(out, ", ")
				end

				expect(buttons({building = 0, room = 0, list = "buildings"})).to.equal("left: Pick by aiming, right: Next building")
				expect(buttons({building = 1, room = 0, list = "buildings"})).to.equal("left: Pick by aiming, right: Next building, reload: See its rooms")
				expect(buttons({building = 1, room = 2, list = "rooms"})).to.equal("left: Pick by aiming, right: Next room, reload: Back to buildings")

				for _, i in ipairs(T.Information({building = 1, room = 2, list = "rooms"})) do
					local key = "tool.navmeshng_roomview." .. i.name
					expect(language.GetPhrase(key)).toNot.equal(key)
				end
			end
		},
		{
			name = "the list on the screen: the lines around the selected one, the selected one marked",
			func = function()
				local function lines(sel)
					local rows, title = T.Rows(R.map, sel)
					local out = {title}

					for _, r in ipairs(rows) do out[#out + 1] = (r.on and "> " or "") .. r.text end

					return table.concat(out, " | ")
				end

				expect(lines({building = 0, room = 0, list = "buildings"})).to.equal("2 buildings | > All | Building 1, 3 rooms | Building 2, 1 room")
				expect(lines({building = 2, room = 0, list = "buildings"})).to.equal("Building 2 / 2 | All | Building 1, 3 rooms | > Building 2, 1 room")
				expect(lines({building = 1, room = 0, list = "rooms"})).to.equal("Building 1: 3 rooms | > All | Room 1, 2 x 1 m | Room 2, 2 x 1 m | Room 3, 2 x 1 m")
				expect(lines({building = 1, room = 3, list = "rooms"})).to.equal("Building 1: 3 / 3 | All | Room 1, 2 x 1 m | Room 2, 2 x 1 m | > Room 3, 2 x 1 m")
				expect(lines({building = 0, room = 5, list = "buildings"})).to.equal("Tunnel, room 5 | All | Building 1, 3 rooms | Building 2, 1 room")

				for i = 3, 20 do R.map.buildings[i] = R.map.buildings[2] end

				local rows, _, first, total = T.Rows(R.map, {building = 12, room = 0, list = "buildings"})
				expect(#rows).to.equal(T.LINES)
				expect(total).to.equal(21)
				expect(rows[1].text).to.equal("Building " .. (first - 1) .. ", 1 room")
				local on = 0

				for _, r in ipairs(rows) do if r.on then on = on + 1 end end

				expect(on).to.equal(1)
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
				expect(words(T.Labels(m, {building = 1, room = 0}, eye))).to.equal("Building 1, 0 m | Room 2 | Room 1 | Room 3")
				expect(words(T.Labels(m, {building = 1, room = 1}, eye))).to.equal("Room 1, 2 m | door to room 2 | window to the outside")

				for _ = 1, 30 do table.insert(m.rooms[1].openings, 2) end

				expect(#T.Labels(m, {building = 1, room = 1}, eye)).to.equal(13) -- a hall with many windows: the nearest ones
				expect(words(T.Labels(m, {building = 0, room = 5}, eye))).to.equal("Room 5, 10 m")
				expect(T.Labels(m, {building = 1, room = 0}, eye)[1].pin).to.beTrue()
			end
		},
		{
			name = "the selection out of view: its name goes to the edge of the screen, on its side",
			func = function()
				local function side(x, y, z)
					local sx, sy = T.Edge(Vector(x, y, z), 1000, 600)
					expect(sx >= 0 and sx <= 1000 and sy >= 0 and sy <= 600).to.beTrue()

					return (sx < 300 and "left" or sx > 700 and "right" or "middle") .. " " .. (sy < 200 and "top" or sy > 400 and "bottom" or "middle")
				end

				-- forward, left, up
				expect(side(-10, 100, 0)).to.equal("left middle")
				expect(side(10, -100, 0)).to.equal("right middle")
				expect(side(0, 0, 100)).to.equal("middle top")
				expect(side(-100, 0, -1)).to.equal("middle bottom")
				expect(side(-100, 0, 0)).to.equal("middle bottom") -- just behind: turn round
			end
		},
		{
			name = "why there is nothing to show",
			func = function()
				expect(T.Trouble(R.map)).to.beNil()
				expect(T.Trouble(nil)).to.contain("No rooms yet")
				V.Waiting = function() return true end
				expect(T.Trouble(nil)).to.contain("Waiting")
				V.MayDraw = function() return false end
				expect(T.Trouble(R.map)).to.contain("Super admins")
			end
		},
		{
			name = "the same rooms sent again keep the selection, other rooms let it go; before the rooms are there a click does nothing",
			func = function()
				T.OnMap({key = "a"})
				T.sel = {building = 1, room = 2, list = "rooms"}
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
			name = "a click on a line of the panel is let go by itself when the tool is not in the hands, not when it is",
			func = function()
				local selected, brief = T.Selected, nil
				local hands = false
				T.Selected = function() return hands end
				V.Focus = function(_, b) brief = b end
				local ok, err = pcall(function()
					T.Select(1, 0, "buildings")
					expect(brief).to.beTrue()
					hands = true
					T.Select(2, 0, "buildings")
					expect(brief).to.beFalse()
				end)
				T.Selected = selected
				expect(ok and "" or tostring(err)).to.equal("")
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
