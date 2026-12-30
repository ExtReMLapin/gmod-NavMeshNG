-- THE ROOMS ON A CLIENT (lua/navmeshng/cl_rooms.lua), GLuaTest, client realm (on a server this file has no case). What was received and the switches are put back.
--   NavMeshNG.RoomsView: .OnData(index, count, data)   .Hues(boxes)   .Select(list, eye) -> parts, quads   .InFront(box, eye, forward)   .HudLine(pos)   .StatusText()   .MayDraw(ply)   .Drawing()

local V, R, RM
local saved
local SWITCHES = {"navmeshng_rooms_show", "navmeshng_rooms_show_openings", "navmeshng_rooms_show_buildings"}

-- nx x ny rooms of 8 x 8 cells in a square, each cut in many rects, a passage between two neighbours; storeys above one another
local function level(nx, ny, link)
	local w = {n = 0, g = 16, x0 = 8, y0 = 8, m = 0, doors = {}, ladders = {}, panes = {}, f = {}, c = {}, ix = {}, iy = {}, fill = {}, sky = {}}
	local found = {count = nx * ny, label = {}, openings = {}, buildings = {{}}, links = {}}

	for i = 0, nx - 1 do
		for j = 0, ny - 1 do
			local id = i * ny + j + 1

			if id == link then found.links[1] = id else found.buildings[1][#found.buildings[1] + 1] = id end

			for ix = 0, 7 do
				for iy = 0, 7 do
					local n = w.n + 1
					w.n, w.ix[n], w.iy[n], w.f[n], w.c[n], w.fill[n], found.label[n] = n, i * 8 + ix, j * 8 + iy, (ix + iy) % 2 * 30, 200, false, id
				end
			end

			if i > 0 then
				found.openings[#found.openings + 1] = {x0 = i * 128, y0 = j * 128 + 32, x1 = i * 128, y1 = j * 128 + 80, z = 0, width = 48, bottom = 0, top = 108, sill1 = 0, sill2 = 0, kind = "passage", walk = true, see = true,
					r1 = id - ny, r2 = id}
			end
		end
	end

	return RM.Build(w, found)
end

local function receive(map, size)
	local data = util.Compress(RM.Encode(map, {bspSize = 1, rule = 1}))
	size = size or #data
	local count = math.ceil(#data / size)

	for i = 1, count do V.OnData(i - 1, count, string.sub(data, (i - 1) * size + 1, i * size)) end
end

-- the switches, without the callbacks of the engine (they run at the next frame)
local function switch(values)
	for i, name in ipairs(SWITCHES) do GetConVar(name):SetString(values[i] and "1" or "0") end

	V.Sync()
end

local function wire(fn)
	local out = {}
	local start, bool, send = net.Start, net.WriteBool, net.SendToServer
	net.Start = function(name) out[#out + 1] = name end
	net.WriteBool = function(v) out[#out] = out[#out] .. " " .. tostring(v) end
	net.SendToServer = function() end
	local ok, err = pcall(fn)
	net.Start, net.WriteBool, net.SendToServer = start, bool, send

	if not ok then error(err, 0) end

	return table.concat(out, ", ")
end

return ({
	groupName = "NavRooms: the drawings of a super admin (client)",
	beforeAll = function()
		if SERVER then return end

		V, R, RM = NavMeshNG.RoomsView, NavMeshNG.Rooms, NavMeshNG.RoomMap
		saved = {may = V.MayDraw}

		for _, name in ipairs(SWITCHES) do saved[name] = GetConVar(name):GetString() end
	end,
	beforeEach = function()
		if SERVER then return end

		V.MayDraw = function() return true end
		wire(function() switch({}) end)
	end,
	afterAll = function()
		if SERVER then return end

		V.MayDraw = saved.may

		for _, name in ipairs(SWITCHES) do GetConVar(name):SetString(saved[name]) end

		V.Sync()
	end,
	cases = CLIENT and {
		{
			name = "off: no hook, no timer, nothing kept, nothing asked; the first switch asks the server, the last one off tells it to stop",
			func = function()
				expect(V.Drawing()).to.beFalse()
				expect(timer.Exists("navmeshng_rooms")).to.beFalse()
				expect(wire(function() V.Sync() end)).to.equal("")
				expect(wire(function() switch({true}) end)).to.equal("navmeshng_rooms_want true")
				expect(V.Drawing()).to.beTrue()
				expect(timer.Exists("navmeshng_rooms")).to.beTrue()
				expect(wire(function() switch({true, true}) end)).to.equal("")
				receive(level(2, 2))
				expect(timer.Exists("navmeshng_rooms")).to.beFalse() -- answered
				expect(R.Ready()).to.beTrue()
				expect(wire(function() switch({}) end)).to.equal("navmeshng_rooms_want false")
				expect(R.Ready()).to.beFalse()
				expect(V.Drawing()).to.beFalse()
				expect((hook.GetTable().PostDrawTranslucentRenderables or {}).navmeshng_rooms).to.beNil()
				expect((hook.GetTable().HUDPaint or {}).navmeshng_rooms).to.beNil()
			end
		},
		{
			name = "a file in pieces becomes the rooms; a piece out of order or a damaged file leaves none and no error; none = the server has none",
			func = function()
				wire(function() switch({true}) end)
				local map = level(3, 2)
				receive(map, 100)
				expect(R.Ready()).to.beTrue()
				expect(R.Info().key).to.equal(map.key)
				expect(R.At(Vector(20, 20, 0))).to.equal(1)
				V.OnData(1, 3, "abc")
				expect(R.Info().key).to.equal(map.key)
				V.OnData(0, 1, "abc")
				expect(R.Ready()).to.beFalse()
				receive(map)
				V.OnData(0, 0, "")
				expect(R.Ready()).to.beFalse()
				-- it comes after the switch went off: not kept
				wire(function() switch({}) end)
				receive(map)
				expect(R.Ready()).to.beFalse()
			end
		},
		{
			name = "colours: two rooms that touch are at least a sixth of the wheel apart, side by side and above one another",
			func = function()
				local boxes = {}

				for x = 0, 9 do
					for y = 0, 9 do
						for z = 0, 1 do boxes[#boxes + 1] = {mins = Vector(x * 200, y * 200, z * 150), maxs = Vector(x * 200 + 190, y * 200 + 190, z * 150 + 140)} end
					end
				end

				local hues = V.Hues(boxes)
				local worst = 360

				for i, a in ipairs(boxes) do
					for j, b in ipairs(boxes) do
						local dx, dy, dz = math.abs(a.mins.x - b.mins.x), math.abs(a.mins.y - b.mins.y), math.abs(a.mins.z - b.mins.z)

						-- they share a wall or a floor
						if i ~= j and (dx + dy == 200 and dz == 0 or dx + dy == 0) then
							local d = math.abs(hues[i] - hues[j])
							worst = math.min(worst, d, 360 - d)
						end
					end
				end

				expect(worst >= 60).to.beTrue()
			end
		},
		{
			name = "what is drawn: the near parts, the nearest first, never more quads than the cap; behind the eye is left out",
			func = function()
				wire(function() switch({true, true}) end)
				receive(level(12, 12))
				local parts = V.Parts()
				local total = 0

				for _, p in ipairs(parts) do
					total = total + p.quads
					expect(p.quads <= 1280).to.beTrue()
				end

				-- one rect a cell (the floors go up and down by 30), five quads an opening
				expect(total).to.equal(144 * 64 + 132 * 5)
				local near, quads = V.Select(parts, Vector(64, 64, 40))
				expect(quads <= V.MAX_QUADS).to.beTrue()
				expect(quads > V.MAX_QUADS / 2).to.beTrue()
				expect(#near > 0 and near[1].mins.x <= 64 and near[1].maxs.x >= 64).to.beTrue()
				expect(#(V.Select(parts, Vector(50000, 0, 0)))).to.equal(0)
				local box = {mins = Vector(100, -50, 0), maxs = Vector(200, 50, 100)}
				expect(V.InFront(box, Vector(0, 0, 50), Vector(1, 0, 0))).to.beTrue()
				expect(V.InFront(box, Vector(0, 0, 50), Vector(-1, 0, 0))).to.beFalse()
				expect(V.InFront(box, Vector(150, 0, 50), Vector(-1, 0, 0))).to.beTrue() -- inside it
			end
		},
		{
			name = "a ladder is drawn as rails and rungs, on the line of the climber until the server tells where the ladder is; nothing is kept after the switch goes off",
			func = function()
				local w, found = {n = 0, g = 16, x0 = 8, y0 = 8, m = 0, doors = {}, ladders = {}, panes = {}, f = {}, c = {}, ix = {}, iy = {}, fill = {}, sky = {}}, {count = 1, label = {}, openings = {}, buildings = {{1}}, links = {}}

				for ix = 0, 7 do
					local n = w.n + 1
					w.n, w.ix[n], w.iy[n], w.f[n], w.c[n], w.fill[n], found.label[n] = n, ix, 0, 0, 200, false, 1
				end

				found.openings[1] = {x0 = 64, y0 = 8, x1 = 64, y1 = 8, z = 0, width = 32, bottom = 0, top = 160, sill1 = 0, sill2 = 0, kind = "ladder", walk = true, see = true, r1 = 1, r2 = 0}
				wire(function() switch({false, true}) end)
				receive(RM.Build(w, found))
				local parts = V.Parts()
				expect(#parts).to.equal(1)
				expect(parts[1].quads).to.equal(24)
				expect(parts[1].maxs.x < 100).to.beTrue()
				V.OnLadders({{id = 1, foot = Vector(82, 8, 0), head = Vector(82, 8, 320), normal = Vector(-1, 0, 0), width = 32}})
				parts = V.Parts()
				expect(parts[1].quads).to.equal(44)
				expect(parts[1].maxs.z >= 320).to.beTrue()
				local made = 0
				parts[1].make(function() made = made + 1 end)
				expect(made).to.equal(44)
				wire(function() switch({}) end)
				V.OnLadders({{id = 1, foot = Vector(), head = Vector(0, 0, 100), normal = Vector(1, 0, 0), width = 32}})
				expect(V.Drawing()).to.beFalse()
			end
		},
		{
			name = "the line on the screen: room, building and level; a link; no room; nothing received",
			func = function()
				local running = NavMeshNG.NavProgressView.Running
				NavMeshNG.NavProgressView.Running = function() return true end
				wire(function() switch({true}) end)
				local busy = V.HudLine(Vector(20, 20, 0))
				NavMeshNG.NavProgressView.Running = function() return false end
				local idle = V.HudLine(Vector(20, 20, 0))
				NavMeshNG.NavProgressView.Running = running
				expect(busy).to.equal("Rooms: not ready yet, see the bar at the top of the screen")
				expect(idle).to.equal("Rooms: waiting for the server")
				V.OnData(0, 0, "")
				expect(V.HudLine(Vector(20, 20, 0))).to.equal("Rooms: the server has none yet")
				receive(level(2, 1, 2))
				expect(V.HudLine(Vector(20, 20, 0))).to.equal("room 1, building 1, level 0")
				expect(V.HudLine(Vector(150, 20, 0))).to.equal("room 2, link between buildings")
				expect(V.HudLine(Vector(1500, 20, 0))).to.equal("no room here")
				expect(V.StatusText()).to.equal("Rooms: 2 rooms, 1 opening, 1 building")
			end
		},
		{
			name = "a frame of each drawing raises no error and draws; the meshes are freed when it goes off",
			func = function()
				wire(function() switch({true, true, true}) end)
				local map = level(4, 4)
				receive(map)
				local parts = V.Parts()
				local faults = NavMeshNG.Fault.total
				local frame = hook.GetTable().PostDrawTranslucentRenderables.navmeshng_rooms
				local eyePos, eyeAngles = EyePos, EyeAngles
				EyePos = function() return Vector(-100, 200, 100) end
				EyeAngles = function() return Angle(0, 0, 0) end
				cam.Start3D(EyePos(), EyeAngles())
				local ok, err = pcall(function()
					for _ = 1, 10 do frame(false, false, false) end
				end)
				cam.End3D()
				EyePos, EyeAngles = eyePos, eyeAngles
				expect(ok and "" or err).to.equal("")
				expect(NavMeshNG.Fault.total).to.equal(faults)

				-- a few are made each frame: after ten frames all of these are there
				for _, p in ipairs(parts) do expect(p.mesh ~= nil).to.beTrue() end

				hook.GetTable().HUDPaint.navmeshng_rooms()
				expect(NavMeshNG.Fault.total).to.equal(faults)
				wire(function() switch({}) end)

				for _, p in ipairs(parts) do expect(p.mesh).to.beNil() end
			end
		},
		{
			name = "only a super admin; the panel has the three switches and the button, whose command goes to the server",
			func = function()
				expect(saved.may({IsSuperAdmin = function() return true end})).to.beTrue()
				expect(saved.may({IsSuperAdmin = function() return false end})).to.beFalse()
				V.MayDraw = function() return false end
				expect(wire(function() switch({true}) end)).to.equal("")
				local commands = {}
				local panel = {Help = function() return {} end, CheckBox = function() return {SetChecked = function() end} end, NumSlider = function() return {} end, ControlHelp = function() return {} end}
				function panel:Button(_, command) commands[#commands + 1] = command return {} end
				function panel:AddItem(item) item:Remove() end
				local create = vgui.Create -- it wants a real parent: the labels and the card are made without one
				vgui.Create = function(class, parent, name) return create(class, ispanel(parent) and parent or nil, name) end
				local ok, err = pcall(NavMeshNG.Menu.Build, panel)
				vgui.Create = create
				expect(ok and "" or tostring(err)).to.equal("")
				expect(table.concat(commands, " ")).to.equal("navmeshng_zones_rebuild navmeshng_rooms_rebuild")
				expect(concommand.GetTable()["navmeshng_rooms_rebuild"]).to.beNil()
			end
		},
	} or {}
})
