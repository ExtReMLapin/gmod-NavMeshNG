-- THE IN/OUT MAP ON A CLIENT (lua/navmeshng/cl_zones.lua), GLuaTest, client realm (on a server this file has no case). The map received is saved and put back.
--   NavMeshNG.ZonesView: .OnData(index, count, data)   .Select(pos) -> the boxes drawn around pos   the debug drawing exists only while navmeshng_zones_show is 1

local V, Z
local saved

local function file(boxes)
	return NavMeshNG.ZoneMap.Encode({boxes = boxes, sampleCount = #boxes, skipped = 0, cells = #boxes}, {bspSize = 1, nodeCount = 1, complete = true})
end

-- an indoor box on the cell (0, 0), an outdoor one far away, both on layer 0
local BOXES = {{layer = 0, x1 = 0, y1 = 0, x2 = 0, y2 = 0, state = 2, ceil = 3}, {layer = 0, x1 = 200, y1 = 0, x2 = 200, y2 = 0, state = 1, ceil = 0}}

return ({
	groupName = "NavZones: the client's copy of the in/out map and its debug drawing (client)",
	beforeAll = function()
		if SERVER then return end

		V, Z = NavMeshNG.ZonesView, NavMeshNG.Zones
		saved = {index = Z.index, map = V.map, show = GetConVar("navmeshng_zones_show"):GetString(), inside = GetConVar("navmeshng_zones_show_in"):GetString(), outside = GetConVar("navmeshng_zones_show_out"):GetString()}
	end,
	afterAll = function()
		if SERVER then return end

		Z.index, V.map = saved.index, saved.map
		RunConsoleCommand("navmeshng_zones_show", saved.show)
		GetConVar("navmeshng_zones_show_in"):SetString(saved.inside)
		GetConVar("navmeshng_zones_show_out"):SetString(saved.outside)
	end,
	cases = CLIENT and {
		{
			name = "a file in pieces becomes the map; no piece left of it drops it",
			func = function()
				local bytes = file(BOXES)
				V.OnData(0, 2, string.sub(bytes, 1, 10))
				V.OnData(1, 2, string.sub(bytes, 11))
				expect(Z.IsIndoor(Vector(64, 64, 0))).to.beTrue()
				expect(Z.IsIndoor(Vector(200 * 128 + 64, 64, 0))).to.beFalse()
				V.OnData(0, 0, "")
				expect(Z.index).to.equal(nil)
				expect(V.map).to.equal(nil)
			end
		},
		{
			name = "a piece out of order, or a damaged file, leaves no map and no error",
			func = function()
				local bytes = file(BOXES)
				V.OnData(1, 2, string.sub(bytes, 11))
				expect(Z.index).to.equal(nil)
				V.OnData(0, 1, bytes .. "x")
				expect(Z.index).to.equal(nil)
			end
		},
		{
			name = "the drawing takes the boxes within the range, of the kinds that are shown",
			func = function()
				V.OnData(0, 1, file(BOXES))
				GetConVar("navmeshng_zones_show_in"):SetString("1")
				GetConVar("navmeshng_zones_show_out"):SetString("1")
				expect(#V.Select(Vector(0, 0, 0))).to.equal(1) -- the far one is out of range
				expect(#V.Select(Vector(200 * 128, 0, 0))).to.equal(1)
				GetConVar("navmeshng_zones_show_in"):SetString("0")
				expect(#V.Select(Vector(0, 0, 0))).to.equal(0)
			end
		},
		{
			name = "the drawing hooks exist only while the switch is on",
			async = true,
			timeout = 5,
			func = function()
				RunConsoleCommand("navmeshng_zones_show", "1")
				timer.Simple(0.2, function()
					expect(V.Drawing()).to.beTrue()
					RunConsoleCommand("navmeshng_zones_show", "0")
					timer.Simple(0.2, function()
						expect(V.Drawing()).to.beFalse()
						done()
					end)
				end)
			end
		},
	} or {}
})
