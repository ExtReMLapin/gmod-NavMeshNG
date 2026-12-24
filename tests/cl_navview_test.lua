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
	local p = {checks = {}, sliders = {}, buttons = {}}
	function p:Help() return {} end
	function p:ControlHelp() return {} end
	function p:CheckBox(_, convar) self.checks[#self.checks + 1] = convar return {} end
	function p:NumSlider(_, convar) self.sliders[#self.sliders + 1] = convar return {} end
	function p:Button(_, command) self.buttons[#self.buttons + 1] = command return {} end

	return p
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
				expect((W.HudLines(Vector(64, 64, 0)))).to.equal("In/out map: not received")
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
			name = "the panel has every switch and slider of the drawings, and each names a convar that exists",
			func = function()
				local p = fakePanel()
				NavMeshNG.Menu.Build(p)
				expect(table.concat(p.checks, " ")).to.equal("navmeshng_view_mesh navmeshng_zones_show navmeshng_zones_show_in navmeshng_zones_show_out navmeshng_zones_show_faces navmeshng_zones_show_edges navmeshng_rooms_show navmeshng_rooms_show_openings navmeshng_rooms_show_buildings")
				expect(table.concat(p.sliders, " ")).to.equal("navmeshng_view_radius navmeshng_view_max_draw navmeshng_view_lift navmeshng_zones_range")

				for _, list in ipairs({p.checks, p.sliders}) do
					for _, name in ipairs(list) do expect(GetConVar(name)).to.exist() end
				end
			end
		},
	} or {}
})
