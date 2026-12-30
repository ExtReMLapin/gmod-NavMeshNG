-- THE DISPLAY PANEL OF THE Q MENU AND WHAT IT DRIVES (cl_navmenu.lua, cl_navshow.lua, cl_zones.lua), GLuaTest, client realm (on a server this file has no case).

local V, W, Z
local saved

local CONVARS = {"navmeshng_view_mesh", "navmeshng_view_radius", "navmeshng_navshow_radius", "navmeshng_zones_show_in"}

local BOXES = {{layer = 0, x1 = 0, y1 = 0, x2 = 1, y2 = 0, state = 2, ceil = 3}, {layer = 0, x1 = 200, y1 = 0, x2 = 200, y2 = 0, state = 1, ceil = 0}}

local function load()
	local bytes = NavMeshNG.ZoneMap.Encode({boxes = BOXES, sampleCount = 2, skipped = 0, cells = 3}, {bspSize = 1, nodeCount = 1, complete = true})
	W.OnData(0, 1, bytes)
end

local function fakePanel()
	local p = {checks = {}, sliders = {}, buttons = {}, boxes = {}, order = {}, byLabel = {}}

	local function thing(label)
		local t = {SetChecked = function(b, on) b.checked = on end, SetText = function(b, text) b.text = text end, SetEnabled = function(b, on) b.enabled = on end}
		p.byLabel[label] = t

		return t
	end

	function p:Help() return thing("") end
	function p:ControlHelp() return {} end

	function p:CheckBox(label, convar)
		self.checks[#self.checks + 1] = convar
		self.order[#self.order + 1] = label
		local box = thing(label)

		if not convar then self.boxes[#self.boxes + 1] = box end

		return box
	end

	function p:NumSlider(_, convar) self.sliders[#self.sliders + 1] = convar return {} end

	function p:Button(label, command)
		self.buttons[#self.buttons + 1] = command
		self.order[#self.order + 1] = label

		return thing(label)
	end

	return p
end

-- the panel built on a stand-in: vgui.Create wants a real parent, so its labels and its card are made without one, and go away
local function build(p)
	local create = vgui.Create
	vgui.Create = function(class, parent, name) return create(class, ispanel(parent) and parent or nil, name) end
	function p:AddItem(item) item:Remove() end
	local ok, err = pcall(NavMeshNG.Menu.Build, p)
	vgui.Create = create

	if not ok then error(err, 0) end
end

return ({
	groupName = "NavMeshNG display panel: mesh and in/out map for super admins (client)",
	beforeAll = function()
		if SERVER then return end

		V, W, Z = NavMeshNG.NavShowView, NavMeshNG.ZonesView, NavMeshNG.Zones
		saved = {index = Z.index, map = W.map, convars = {}}

		for _, name in ipairs(CONVARS) do saved.convars[name] = GetConVar(name) and GetConVar(name):GetString() end
	end,
	afterAll = function()
		if SERVER then return end

		Z.index, W.map = saved.index, saved.map

		for name, value in pairs(saved.convars) do
			if name ~= "navmeshng_navshow_radius" and GetConVar(name) then GetConVar(name):SetString(value) end
		end
	end,
	cases = CLIENT and {
		{
			name = "my own box turns the mesh view on, with my own distance; without it the server's switch and distance count",
			func = function()
				GetConVar("navmeshng_view_mesh"):SetString("1")
				GetConVar("navmeshng_view_radius"):SetString("900")
				expect(V.On()).to.beTrue()
				expect(V.Cfg().radius).to.equal(900)
				GetConVar("navmeshng_view_mesh"):SetString("0")
				expect(V.On()).to.equal(GetConVar("navmeshng_navshow"):GetInt() > 0)
				expect(V.Cfg().radius).to.equal(math.Clamp(GetConVar("navmeshng_navshow_radius"):GetInt(), 500, 20000))
			end
		},
		{
			name = "my request has its own message",
			func = function()
				local start, send = net.Start, net.SendToServer
				local asked = {}
				net.Start = function(name) asked[#asked + 1] = name end
				net.SendToServer = function() end
				local ok, err = pcall(V.AskMine)
				net.Start, net.SendToServer = start, send
				expect(ok and "" or err).to.equal("")
				expect(table.concat(asked, " ")).to.equal("navmeshng_navshow_me")
			end
		},
		{
			name = "told that the mesh changed: the old one goes and the new one is asked for, only while the drawing is on",
			func = function()
				local start, send, read = net.Start, net.SendToServer, net.ReadUInt
				local asked = {}
				net.Start = function(name) asked[#asked + 1] = name end
				net.SendToServer = function() end
				net.ReadUInt = function() return 0 end
				local ok, err = pcall(function()
					GetConVar("navmeshng_view_mesh"):SetString("0")
					net.Receivers["navmeshng_navshow"](3)
					expect(#asked).to.equal(0)
					GetConVar("navmeshng_view_mesh"):SetString("1")
					table.Empty(asked) -- the switch asks too
					net.Receivers["navmeshng_navshow"](3)
				end)
				net.Start, net.SendToServer, net.ReadUInt = start, send, read
				expect(ok and "" or tostring(err)).to.equal("")
				expect(table.concat(asked, " ")).to.equal("navmeshng_navshow_me")
			end
		},
		{
			name = "only a super admin sees the drawings",
			func = function()
				expect(W.MayDraw({IsSuperAdmin = function() return true end})).to.beTrue()
				expect(W.MayDraw({IsSuperAdmin = function() return false end})).to.beFalse()
			end
		},
		{
			name = "the text under the crosshair names the box, what it is, the height of its roof and its cells",
			func = function()
				load()
				local a, b, c = W.HudLines(Vector(64, 64, 0))
				expect(a).to.equal("In/out map: box 1 / 2")
				expect(b).to.equal("indoors, roof about 120 units up")
				expect(c).to.equal("layer 0, cells x 0..1, y 0..0 (2 x 1)")
				a, b, c = W.HudLines(Vector(200 * 128 + 64, 64, 0))
				expect(b).to.equal("outdoors, open sky")
				a, b, c = W.HudLines(Vector(5000, 5000, 0))
				expect(a).to.equal("In/out map: unknown here (no box), counts as outdoors")
				expect(b).to.equal(nil)
				W.OnData(0, 0, "")
				local running = NavMeshNG.NavProgressView.Running
				NavMeshNG.NavProgressView.Running = function() return true end
				local busy = W.HudLines(Vector(64, 64, 0))
				NavMeshNG.NavProgressView.Running = function() return false end
				local idle = W.HudLines(Vector(64, 64, 0))
				NavMeshNG.NavProgressView.Running = running
				expect(busy).to.equal("In/out map: not ready yet, see the bar at the top of the screen")
				expect(idle).to.equal("In/out map: the server has none")
			end
		},
		{
			name = "an addon on the client is told when the map is there",
			func = function()
				local got
				hook.Add("NavMeshNG_ZonesReady", "cl_navview_test", function(info) got = info end)
				load()
				hook.Remove("NavMeshNG_ZonesReady", "cl_navview_test")
				expect(got).to.exist()
				expect(got.boxes).to.equal(2)
				expect(got.map).to.equal(game.GetMap())
			end
		},
		{
			name = "the top of the panel, first: the status, generate now, the settings with the automatic generation first; they follow the server, a click asks it, drawing them asks nothing",
			func = function()
				local realGet, realRun, realStatus = GetGlobalBool, RunConsoleCommand, NavMeshNG.NavPanel.Status
				local on, code, asked = false, "none", {}
				GetGlobalBool = function(name, default) if name == "navmeshng_set_auto" then return on end return realGet(name, default) end
				RunConsoleCommand = function(...) asked[#asked + 1] = string.Trim(table.concat({...}, " ")) end
				NavMeshNG.NavPanel.Status = function() return code, 12 end

				local ok, err = pcall(function()
					local p = fakePanel()
					build(p)
					local box = p.boxes[1]
					expect(#p.boxes).to.equal(#NavMeshNG.NavPanel.SETTINGS)
					expect(p.order[1]).to.equal("Generate now")
					expect(p.order[2]).to.equal(NavMeshNG.NavPanel.BY_KEY.auto.label)
					expect(box.checked).to.beFalse()
					on = true
					box:Think()
					expect(box.checked).to.beTrue()
					expect(#asked).to.equal(0)

					box:OnChange(false)
					box.checked = false
					box:Think() -- the server has not answered yet: the click stays
					expect(box.checked).to.beFalse()

					local go = p.byLabel["Generate now"]
					go:Think()
					expect(go.text).to.equal("Generate now")
					go:DoClick()
					code = "busy"
					go:Think()
					expect(go.text).to.equal("Stop the generation")
					go:DoClick()
					expect(table.concat(asked, ", ")).to.equal("navmeshng_set auto 0, navmeshng_generate_now, navmeshng_generate_now stop")
					expect(box.enabled).to.equal(LocalPlayer():IsSuperAdmin())
				end)

				GetGlobalBool, RunConsoleCommand, NavMeshNG.NavPanel.Status = realGet, realRun, realStatus
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "the hint under the bar: only while a mesh is generated, for a super admin, while the automatic generation is on",
			func = function()
				local P = NavMeshNG.NavProgressView
				local realGet = GetGlobalBool
				local on = true
				GetGlobalBool = function(name, default) if name == "navmeshng_set_auto" then return on end return realGet(name, default) end
				local function yes() return true end
				local super, guest = {IsValid = yes, IsSuperAdmin = yes}, {IsValid = yes, IsSuperAdmin = function() return false end}

				local ok, err = pcall(function()
					expect(P.Hint({phase = "sampling", state = 0}, super)).to.contain("can be turned off")
					expect(P.Hint({phase = "sampling", state = 0}, guest)).to.beNil()
					expect(P.Hint({phase = "sampling", state = 1}, super)).to.beNil()

					for _, phase in ipairs({"zones", "rooms"}) do expect(P.Hint({phase = phase, state = 0}, super)).to.beNil() end

					on = false
					expect(P.Hint({phase = "sampling", state = 0}, super)).to.beNil()
				end)

				GetGlobalBool = realGet
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "the panel has every switch and slider of the drawings, and each names a convar that exists",
			func = function()
				local p = fakePanel()
				build(p)
				expect(table.concat(p.checks, " ")).to.equal("navmeshng_view_mesh navmeshng_zones_show navmeshng_zones_show_in navmeshng_zones_show_out navmeshng_zones_show_faces navmeshng_zones_show_edges navmeshng_rooms_show navmeshng_rooms_show_openings navmeshng_rooms_show_buildings")
				expect(table.concat(p.sliders, " ")).to.equal("navmeshng_view_radius navmeshng_view_max_draw navmeshng_view_lift navmeshng_zones_range")

				for _, list in ipairs({p.checks, p.sliders}) do
					for _, name in ipairs(list) do expect(GetConVar(name)).to.exist() end
				end
			end
		},
	} or {}
})
