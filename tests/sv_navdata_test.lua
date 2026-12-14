-- NAVDATA (NM-17, agent fnavdata 2026-11-27; lua/navmeshng/navgen/sv_navdata.lua): our own analysis of the navmesh, the data the engine does not compute.
-- GLuaTest format, server realm, one frame, MADE-UP areas and a made-up world seam (a fake area answers every getter the module reads: GetID GetCenter GetCorner GetAdjacentAreas
-- GetAdjacentAreasAtSide GetHidingSpots HasAttributes GetLadders). The real geometry is in tests/jobs/navdata_job.lua. Rules under test, from the SDK's nav_area.cpp:
--   encounters (AddSpotEncounters :3995): a spot that BECOMES visible along the path, to the SIDE of it (|dot| < 0.7071), never one visible at the start, never in front / behind;
--   sniper (ClassifySniperSpot :3852): cells seen from 1000 u or more; IDEAL when the span is 200 x 200 or the farthest is 1500 u; else GOOD;
--   Dijkstra / lower bound; the light model; the file; the runner.

local ND

local savedCvars = {}
local savedFns = {}

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function stub(tbl, key, fn)
	savedFns[#savedFns + 1] = {tbl, key, tbl[key]}
	tbl[key] = fn
end

-- a rectangular fake area: x0 y0 (low corner) to x1 y1, ground z; links by side
local function fakeArea(id, x0, y0, x1, y1, z, opts)
	opts = opts or {}
	local a = {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, z = z or 0, sides = {[0] = {}, {}, {}, {}}, spots = opts.spots or {}, attrs = opts.attrs or 0, ladders = opts.ladders or {}}

	function a:GetID() return self.id end
	function a:GetCenter() return Vector((self.x0 + self.x1) / 2, (self.y0 + self.y1) / 2, self.z) end

	function a:GetCorner(k)
		assert(isnumber(k) and k >= 0 and k <= 3, "GetCorner takes 0..3")

		if k == 0 then return Vector(self.x0, self.y0, self.z) end
		if k == 1 then return Vector(self.x1, self.y0, self.z) end
		if k == 2 then return Vector(self.x1, self.y1, self.z) end

		return Vector(self.x0, self.y1, self.z)
	end

	function a:GetAdjacentAreasAtSide(d)
		assert(isnumber(d) and d >= 0 and d <= 3, "side 0..3")

		return self.sides[d]
	end

	function a:GetAdjacentAreas()
		local out = {}

		for d = 0, 3 do
			for _, n in ipairs(self.sides[d]) do out[#out + 1] = n end
		end

		return out
	end

	function a:GetLadders() return self.ladders end
	function a:HasAttributes(m) return bit.band(self.attrs, m) ~= 0 end

	function a:GetHidingSpots(mask)
		assert(isnumber(mask), "GetHidingSpots takes a bit mask")
		local list = {}

		for _, s in ipairs(self.spots) do
			if bit.band(s[2], mask) ~= 0 then list[#list + 1] = s[1] end
		end

		return list
	end

	return a
end

-- a joins b on a's side d (and b joins a on the opposite side)
local function link(a, b, d, oneWay)
	a.sides[d][#a.sides[d] + 1] = b

	if not oneWay then
		local opp = {[0] = 2, [1] = 3, [2] = 0, [3] = 1}
		b.sides[opp[d]][#b.sides[opp[d]] + 1] = a
	end
end

-- 2D segment intersection (the walls of the made-up world)
local function crosses(p, q, a, b)
	local function cross(ax, ay, bx, by) return ax * by - ay * bx end
	local rx, ry = q.x - p.x, q.y - p.y
	local sx, sy = b[1] - a[1], b[2] - a[2]
	local den = cross(rx, ry, sx, sy)

	if math.abs(den) < 1e-9 then return false end

	local t = cross(a[1] - p.x, a[2] - p.y, sx, sy) / den
	local u = cross(a[1] - p.x, a[2] - p.y, rx, ry) / den

	return t >= 0 and t <= 1 and u >= 0 and u <= 1
end

-- the world seam: walls = {{x1, y1, x2, y2}, ...} block every line crossing them
local function world(walls, extra)
	local W = {}
	W.calls = 0

	function W.Clear(from, to)
		assert(isvector(from) and isvector(to), "Clear takes two vectors")
		W.calls = W.calls + 1

		for _, w in ipairs(walls or {}) do
			if crosses(from, to, {w[1], w[2]}, {w[3], w[4]}) then return false end
		end

		return true
	end

	W.ClearSniper = W.Clear
	W.Spawns = function() return {} end
	W.AreaAt = function() return nil end
	W.LightEnv = function() return nil end
	W.Lamps = function() return {} end
	W.LightAt = function() return {env = false, sun = false, open = 0, lamp = 0} end

	for k, v in pairs(extra or {}) do W[k] = v end

	return W
end

-- the corridor: A [0,100] B [100,200] C [200,300] along x (y 0..100), z 0, linked west-east
local function corridor()
	local A = fakeArea(1, 0, 0, 100, 100, 0)
	local B = fakeArea(2, 100, 0, 200, 100, 0)
	local C = fakeArea(3, 200, 0, 300, 100, 0)
	link(A, B, 1)
	link(B, C, 1)

	return A, B, C
end

local function fakeClock()
	local t = 1000

	return function()
		t = t + 0.001

		return t
	end
end

local function drain(limit)
	local frames = 0

	while ND.Busy() and frames < (limit or 400) do
		ND.Step()
		frames = frames + 1
	end

	return frames
end

return ({
	groupName = "NavMeshNG navmesh analysis NavData (NM-17, server)",
	beforeEach = function()
		ND = NavMeshNG.NavData
		setCvar("navmeshng_navprep_idle_ms_per_frame", "0") -- NAVSPEED3: no idle budget (a test server has no human): the cases are about the 8 ms of navmeshng_navprep_ms_per_frame
	end,
	afterEach = function()
		if ND and ND.Cancel then ND.Cancel() end

		if ND then
			ND.data = nil
			ND.autoTried = nil
		end

		for i = #savedFns, 1, -1 do
			local s = savedFns[i]
			s[1][s[2]] = s[3]
		end

		savedFns = {}

		for name, v in pairs(savedCvars) do
			local c = GetConVar(name)

			if c then c:SetString(v) end
		end

		savedCvars = {}
	end,
	cases = {
		{
			-- NAVREVIEW1-a (2026-12-13): navmesh.IsLoaded() is the engine's "a .nav file was loaded" flag and is false for a mesh made in Lua (our generator): measured on gm_lakeview,
			-- 13 605 generated areas, IsLoaded false, and `navmeshng_navdata compute` answered "no walking area": the light, sniper, ambush and walking-distance data were never computed there.
			name = "the analysis runs on areas made in Lua: the engine's loaded flag is false, the areas are there (NAVREVIEW1-a)",
			func = function()
				stub(navmesh, "IsLoaded", function() return false end)
				stub(navmesh, "GetNavAreaCount", function() return 13605 end)
				expect(ND.AreasAlive()).to.beTrue()
				stub(navmesh, "GetNavAreaCount", function() return 0 end)
				expect(ND.AreasAlive()).to.beFalse()
				stub(navmesh, "IsLoaded", function() return true end)
				expect(ND.AreasAlive()).to.beFalse() -- a file with no area: nothing to analyse
			end
		},
		{
			name = "the module exists, its convars have defaults (navmeshng_navdata_enable is data only: 1), the file is versioned",
			func = function()
				expect(ND).to.exist()
				expect(ND.VERSION).to.beGreaterThan(0)
				expect(GetConVar("navmeshng_navdata_enable"):GetString()).to.equal("1")
				expect(GetConVar("navmeshng_navdata_cache"):GetString()).to.equal("1")
				expect(GetConVar("navmeshng_navdata_enc_range"):GetString()).to.equal("2000")
				expect(GetConVar("navmeshng_navdata_enc_step"):GetString()).to.equal("50")
				expect(GetConVar("navmeshng_navdata_sniper_samples"):GetString()).to.equal("300")
				expect(GetConVar("navmeshng_navdata_sniper_range"):GetString()).to.equal("4000")
				expect(ND.CachePath("abc")).to.contain("navmeshng_navdata/")
				expect(ND.CachePath("abc")).to.contain("_abc_v" .. ND.VERSION .. ".json")
			end
		},
		-- ------------------------------------------------------------------------------------------------ encounters
		{
			name = "ENCOUNTER side rule: the engine keeps the spots to the SIDE of the path (|dot| < 0.7071), drops the ones in front of and behind the walker",
			func = function()
				expect(ND.EncounterSide(0)).to.beTrue()
				expect(ND.EncounterSide(0.5)).to.beTrue()
				expect(ND.EncounterSide(-0.5)).to.beTrue()
				expect(ND.EncounterSide(0.72)).to.beFalse()
				expect(ND.EncounterSide(-0.72)).to.beFalse()
				expect(ND.EncounterSide(1)).to.beFalse()
			end
		},
		{
			name = "ENCOUNTER: a spot that BECOMES visible along the path, to the side, is kept with t = where along the path; one visible from the start is never added; one in front is dropped; one behind a wall never",
			func = function()
				local W = world({{100, -150, 140, -150}, {0, 400, 400, 400}}) -- the first wall hides S1 until the walker is past x = 133; the second hides S5
				local spots = {
					{pos = Vector(150, -250, 0), i = 1}, -- north of the path: hidden at x = 100, visible from x = 150
					{pos = Vector(150, 250, 0), i = 2}, -- south, visible from the start (marked, not added)
					{pos = Vector(400, 50, 0), i = 3}, -- straight ahead: dropped
					{pos = Vector(-200, 50, 0), i = 4}, -- straight behind: dropped
					{pos = Vector(150, 450, 0), i = 5} -- behind the second wall: never seen
				}
				local out = ND.PathEncounters(spots, Vector(100, 50, 64), Vector(200, 50, 64), W, {step = 50})
				expect(#out).to.equal(1)
				expect(out[1][1]).to.equal(1)
				expect(math.abs(out[1][2] - 0.5) < 0.001).to.beTrue()
			end
		},
		{
			name = "ENCOUNTER: the range limits it (a spot 2500 u away is no encounter with the engine's 2000), the cap keeps at most max per path",
			func = function()
				local W = world({})
				local hidden = world({{100, -150, 140, -150}}) -- the spot is hidden at the start, seen from x = 150
				local far = {{pos = Vector(150, -2600, 0), i = 1}}
				expect(#ND.PathEncounters(far, Vector(100, 50, 64), Vector(200, 50, 64), hidden, {step = 50, range = 2000})).to.equal(0)
				expect(#ND.PathEncounters(far, Vector(100, 50, 64), Vector(200, 50, 64), hidden, {step = 50, range = 3000})).to.equal(1)
				-- the cap: nine spots that all become visible at the second eye point, max 3
				local wall = world({{0, -150, 140, -150}})
				local many = {}

				for k = 1, 9 do many[k] = {pos = Vector(150 + k, -250, 0), i = k} end

				expect(#ND.PathEncounters(many, Vector(100, 50, 64), Vector(200, 50, 64), wall, {step = 50, max = 3})).to.equal(3)
			end
		},
		{
			name = "ENCOUNTER over a mesh: Analyse stores for the area B the pair (A in, C out) with the spot that overlooks it, only in cover spots, and not the reverse pair (visible at the start)",
			func = function()
				local A, B, C = corridor()
				local D = fakeArea(4, 100, -300, 200, -200, 0, {spots = {{Vector(150, -250, 0), 1}, {Vector(160, -250, 0), 8}}}) -- one cover spot, one exposed (no encounter for it)
				local W = world({{100, -150, 140, -150}})
				local data = ND.Analyse({A, B, C, D}, W, {sniper = false, light = false, reach = false, every = 1})
				expect(data.stats.cover).to.equal(1)
				local list = data.enc[2]
				expect(list).to.exist()
				local found, reverse = false, false

				for j = 1, #list, 4 do
					if list[j] == 1 and list[j + 1] == 3 and list[j + 2] == 1 then
						found = true
						expect(math.abs(list[j + 3] / 255 - 0.5) < 0.02).to.beTrue()
					end

					if list[j] == 3 and list[j + 1] == 1 then reverse = true end
				end

				expect(found).to.beTrue()
				expect(reverse).to.beFalse()
				-- the exposed spot never appears as an encounter
				for j = 1, #list, 4 do expect(list[j + 2]).to.equal(1) end
			end
		},
		{
			name = "OVERLOOKING: the spots that overlook a route are counted per area with the right (in, out) links, best first",
			func = function()
				ND.data = ND.Index({spots = {{area = 9, pos = Vector(0, 0, 0), cover = true, sniper = 0}, {area = 9, pos = Vector(1, 0, 0), cover = true, sniper = 0}},
					enc = {[2] = {1, 3, 1, 100, 3, 1, 1, 100, 1, 3, 2, 60}, [3] = {2, 4, 1, 50}}, light = {}, reach = {}, lm = {}, stats = {}})
				local r = ND.Overlooking({1, 2, 3, 4})
				expect(r[1].spot).to.equal(1) -- spot 1: area 2 (1 -> 3) and area 3 (2 -> 4)
				expect(r[1].votes).to.equal(2)
				expect(r[2].spot).to.equal(2)
				expect(r[2].votes).to.equal(1)
				-- the reverse pair of area 2 (3 -> 1) matches only the reversed route
				local rev = ND.Overlooking({3, 2, 1})
				expect(rev[1].spot).to.equal(1)
				expect(rev[1].votes).to.equal(1)
				-- no data: nil
				ND.data = nil
				expect(ND.Overlooking({1, 2})).to.beNil()
			end
		},
		-- ------------------------------------------------------------------------------------------------ sniper
		{
			name = "SNIPER class (the engine's thresholds): nothing seen from 1000 u = 0; one cell at 1100 = good; a 300 x 300 span from 1000 u = ideal; one cell at 1600 = ideal",
			func = function()
				expect(ND.SniperClass({})).to.equal(0)
				expect(ND.SniperClass({{900, 0, 900 * 900}})).to.equal(0)
				expect(ND.SniperClass({{1100, 0, 1100 * 1100}})).to.equal(1)
				expect(ND.SniperClass({{1100, 0, 1100 * 1100}, {1100, 100, 1100 * 1100 + 10000}})).to.equal(1) -- a narrow strip: 0 area
				expect(ND.SniperClass({{1100, 0, 1100 * 1100}, {1400, 300, 1400 * 1400}})).to.equal(2) -- 300 x 300 and 1400 < 1500: the span decides
				expect(ND.SniperClass({{1600, 0, 1600 * 1600}})).to.equal(2) -- the farthest decides
				expect(ND.SniperClass({{500, 0, 250000}, {1100, 0, 1210000}})).to.equal(1) -- the cell under 1000 u does not count
			end
		},
		{
			name = "SNIPER over a mesh: a spot that sees far cells is classified, one behind a wall is 0; the standing eye is tried when the crouching one sees nothing; the farthest yaw is kept",
			func = function()
				local hill = fakeArea(1, 0, 0, 100, 100, 0, {spots = {{Vector(50, 50, 0), 8}}})
				local farA = fakeArea(2, 1200, 0, 1300, 100, 0)
				local farB = fakeArea(3, 1200, 300, 1300, 400, 0)
				local W = world({})
				local data = ND.Analyse({hill, farA, farB}, W, {enc = false, light = false, reach = false, every = 1})
				expect(data.spots[1].sniper).to.equal(1) -- farthest about 1250 u, the span 0 x 300 wide in x: area 0 -> good
				expect(math.abs(data.spots[1].yaw) < 25 or math.abs(data.spots[1].yaw - 360) < 25).to.beTrue()
				expect(data.spots[1].far >= 1200).to.beTrue()
				expect(data.stats.good).to.equal(1)
				-- a wall between: 0
				local walled = world({{600, -1000, 600, 1000}})
				local data2 = ND.Analyse({hill, farA, farB}, walled, {enc = false, light = false, reach = false, every = 1})
				expect(data2.spots[1].sniper).to.equal(0)
				-- only the standing eye sees over a low wall (z test through the seam)
				local seamStand = world({}, {ClearSniper = function(from, to)
					assert(isvector(from) and isvector(to))

					return from.z >= 60
				end})
				local data3 = ND.Analyse({hill, farA, farB}, seamStand, {enc = false, light = false, reach = false, every = 1})
				expect(data3.spots[1].sniper).to.equal(1)
				expect(data3.spots[1].stand).to.beTrue()
			end
		},
		{
			name = "SNIPER: the number of traced cells is capped by navmeshng_navdata_sniper_samples (a spot sees thousands of cells but only the cap is traced)",
			func = function()
				local areas = {fakeArea(1, 0, 0, 100, 100, 0, {spots = {{Vector(50, 50, 0), 8}}})}

				for k = 1, 200 do areas[#areas + 1] = fakeArea(k + 1, 1200 + k * 5, 0, 1200 + k * 5 + 4, 4, 0) end

				local count = 0
				local W = world({}, {ClearSniper = function() count = count + 1 return true end})
				ND.Analyse(areas, W, {enc = false, light = false, reach = false, sniperSamples = 20})
				expect(count <= 20 * 2).to.beTrue() -- two eyes at most
				expect(count >= 15).to.beTrue()
			end
		},
		-- ------------------------------------------------------------------------------------------------ distances
		{
			name = "DIJKSTRA: multi-source distances over directed links, unreachable absent",
			func = function()
				local graph = {ids = {1, 2, 3, 4, 5}, nbrs = {[1] = {{2, 10}}, [2] = {{3, 5}}, [3] = {}, [4] = {{3, 1}}, [5] = {}}}
				local d = ND.Dijkstra(graph, {1, 4})
				expect(d[1]).to.equal(0)
				expect(d[2]).to.equal(10)
				expect(d[3]).to.equal(1) -- from 4, not 15 from 1
				expect(d[4]).to.equal(0)
				expect(d[5]).to.beNil()
				-- the shorter of two ways
				local g2 = {ids = {1, 2, 3}, nbrs = {[1] = {{2, 100}, {3, 10}}, [2] = {}, [3] = {{2, 10}}}}
				expect(ND.Dijkstra(g2, {1})[2]).to.equal(20)
			end
		},
		{
			name = "REACH and LOWER BOUND over a made-up mesh: reach is the walking distance from the spawn, the bound never exceeds the true distance (with the slack), unknown = 0",
			func = function()
				local A, B, C = corridor()
				local Dd = fakeArea(4, 300, 0, 400, 100, 0)
				local E = fakeArea(5, 400, 0, 500, 100, 0)
				link(C, Dd, 1)
				link(Dd, E, 1)
				local W = world({}, {Spawns = function() return {Vector(50, 50, 0)} end, AreaAt = function(p) return A end})
				local data = ND.Analyse({A, B, C, Dd, E}, W, {enc = false, sniper = false, light = false})
				expect(data.reach[1]).to.equal(0)
				expect(data.reach[5]).to.equal(400)
				expect(#data.lm > 0).to.beTrue()
				ND.data = data
				-- the true distances are 100 per hop; a bound never goes over them
				for from = 1, 5 do
					for to = 1, 5 do
						expect(ND.LowerBound(from, to) <= math.abs(to - from) * 100 + 0.001).to.beTrue()
					end
				end

				expect(ND.LowerBound(2, 5) > 100).to.beTrue() -- it does prune something: 3 hops, more than 1
				expect(ND.LowerBound(2, 2)).to.equal(0)
				expect(ND.LowerBound(99, 100)).to.equal(0)
				expect(ND.EarliestOccupy(5, 200)).to.equal(2)
				ND.data = nil
				expect(ND.LowerBound(1, 5)).to.equal(0)
				expect(ND.ReachOf(1)).to.beNil()
			end
		},
		{
			name = "REACH: a ladder joins two areas (a bound that ignored it would claim a distance the walker can skip)",
			func = function()
				local low = fakeArea(1, 0, 0, 100, 100, 0)
				local high = fakeArea(2, 1000, 0, 1100, 100, 500) -- no link: only a ladder
				low.ladders = {{GetBottomArea = function() return low end, GetTopForwardArea = function() return high end, GetTopLeftArea = function() return nil end,
					GetTopRightArea = function() return nil end, GetTopBehindArea = function() return nil end, GetLength = function() return 500 end}}
				local graph = ND.BuildGraph({low, high})
				local d = ND.Dijkstra(graph, {1})
				expect(d[2]).to.equal(501)
				expect(ND.Dijkstra(graph, {2})[1]).to.equal(501)
			end
		},
		-- ------------------------------------------------------------------------------------------------ light
		{
			name = "LIGHT model: sunlit open ground is 1, shaded open ground is lit, indoors with a lamp is medium, indoors with nothing is dark; a map without light_environment has no sky light",
			func = function()
				local sunlit = ND.LightFrom({env = true, sun = true, open = 1, lamp = 0})
				local shade = ND.LightFrom({env = true, sun = false, open = 1, lamp = 0})
				local lamp = ND.LightFrom({env = true, sun = false, open = 0, lamp = 1})
				local dark = ND.LightFrom({env = true, sun = false, open = 0, lamp = 0})
				expect(sunlit).to.equal(1)
				expect(shade >= 0.54).to.beTrue()
				expect(lamp >= 0.25 and lamp < 0.6).to.beTrue()
				expect(dark < 0.25).to.beTrue()
				expect(sunlit > shade and shade > lamp and lamp > dark).to.beTrue()
				-- no light_environment: the sky does not light the area whatever the open fraction says
				expect(ND.LightFrom({env = false, sun = true, open = 1, lamp = 0})).to.equal(dark)
				-- everything stays in 0..1
				expect(ND.LightFrom({env = true, sun = true, open = 5, lamp = 9})).to.equal(1)
			end
		},
		{
			name = "LIGHT over a mesh: every area gets a value from the seam, rounded to 0.01, dark areas counted",
			func = function()
				local A, B, C = corridor()
				local W = world({}, {LightAt = function(p)
					assert(isvector(p))

					return {env = true, sun = p.x < 150, open = 1, lamp = 0}
				end})
				local data = ND.Analyse({A, B, C}, W, {enc = false, sniper = false, reach = false})
				expect(data.light[1]).to.equal(1)
				expect(data.light[3] < 1 and data.light[3] > 0.5).to.beTrue()
				expect(data.stats.dark).to.equal(0)
				local W2 = world({}, {LightAt = function() return {env = true, sun = false, open = 0, lamp = 0} end})
				local d2 = ND.Analyse({A, B, C}, W2, {enc = false, sniper = false, reach = false})
				expect(d2.stats.dark).to.equal(3)
			end
		},
		-- ------------------------------------------------------------------------------------------------ the file
		{
			name = "FILE: Encode then Decode gives back the spots, the encounters, the light, the reach and the landmarks; another version is refused",
			func = function()
				local A, B, C = corridor()
				local Dd = fakeArea(4, 100, -300, 200, -200, 0, {spots = {{Vector(150, -250, 0), 1}}})
				local W = world({{100, -150, 140, -150}}, {Spawns = function() return {Vector(50, 50, 0)} end, AreaAt = function() return A end,
					LightAt = function() return {env = true, sun = false, open = 1, lamp = 0} end})
				local data = ND.Analyse({A, B, C, Dd}, W, {every = 1})
				data.hash = "h1"
				local json = ND.Encode(data, "h1")
				expect(#json < 20000).to.beTrue()
				local back = ND.Decode(json)
				expect(back).to.exist()
				expect(back.hash).to.equal("h1")
				expect(#back.spots).to.equal(#data.spots)
				expect(back.spots[1].cover).to.equal(data.spots[1].cover)
				expect(back.spots[1].sniper).to.equal(data.spots[1].sniper)
				expect(back.spots[1].pos:Distance(data.spots[1].pos) < 0.2).to.beTrue()
				expect(table.concat(back.enc[2], ",")).to.equal(table.concat(data.enc[2], ","))
				expect(back.light[1]).to.equal(data.light[1])
				expect(back.reach[3]).to.equal(data.reach[3])
				expect(#back.lm).to.equal(#data.lm)
				expect(back.lm[1].dist[1]).to.equal(data.lm[1].dist[1])
				expect(back.spotAreas[1][2]).to.beTrue()
				-- a file of another version is not read
				local t = util.JSONToTable(json)
				t.version = ND.VERSION + 1
				expect(ND.Decode(util.TableToJSON(t))).to.beNil()
				expect(ND.Decode("not json")).to.beNil()
			end
		},
		{
			name = "FILE: the mesh hash is the same for the same mesh and changes when a corner, a link or a hiding spot changes",
			func = function()
				local A, B, C = corridor()
				local h1 = ND.MeshHash({A, B, C})
				expect(ND.MeshHash({A, B, C})).to.equal(h1)
				A.x1 = 101
				expect(ND.MeshHash({A, B, C})).notTo.equal(h1)
				A.x1 = 100
				expect(ND.MeshHash({A, B, C})).to.equal(h1)
				link(A, C, 1, true)
				expect(ND.MeshHash({A, B, C})).notTo.equal(h1)
				local A2, B2, C2 = corridor()
				B2.spots = {{Vector(150, 50, 0), 1}}
				expect(ND.MeshHash({A2, B2, C2})).notTo.equal(h1)
			end
		},
		-- ------------------------------------------------------------------------------------------------ the runner
		{
			name = "RUNNER: Start computes over frames with a Think hook that exists only while it runs, the data is ready after, the progress bar ends",
			func = function()
				setCvar("navmeshng_navdata_cache", "0")
				local A, B, C = corridor()
				local W = world({}, {Spawns = function() return {Vector(50, 50, 0)} end, AreaAt = function() return A end})
				local done
				expect(ND.Ready()).to.beFalse()
				local t = 1000
				local slow = function() t = t + 0.003 return t end -- 3 ms per read: a frame holds two or three looks at the clock
				local ok = ND.Start({areas = {A, B, C}, world = W, clock = slow, every = 1, nosave = true}, function(res, why) done = {res, why} end)
				expect(ok).to.beTrue()
				expect(ND.Busy()).to.beTrue()
				expect(hook.GetTable()["Think"]["navmeshng_navdata_run"]).to.exist()
				expect(ND.Start({areas = {A, B, C}, world = W})).to.beFalse() -- one run at a time
				local frames = drain()
				expect(frames > 1).to.beTrue()
				expect(ND.Busy()).to.beFalse()
				expect(hook.GetTable()["Think"]["navmeshng_navdata_run"]).to.beNil()
				expect(done[1]).to.exist()
				expect(ND.Ready()).to.beTrue()
				expect(ND.Get().reach[3]).to.equal(200)
				expect(ND.Summary(ND.Get())).to.contain("3 areas")
			end
		},
		{
			name = "RUNNER: every frame stays inside the budget (a slice ends at the clock: the work yields in the loops)",
			func = function()
				setCvar("navmeshng_navdata_cache", "0")
				setCvar("navmeshng_navprep_ms_per_frame", "5")
				local areas = {}

				for k = 1, 60 do areas[k] = fakeArea(k, k * 100, 0, k * 100 + 100, 100, 0) end

				for k = 1, 59 do link(areas[k], areas[k + 1], 1) end

				areas[1].spots = {{Vector(50, 50, 0), 1}}
				local t = 0
				-- a clock that costs 1 ms per read: a frame of 5 ms holds about 5 reads
				local clock = function() t = t + 0.001 return t end
				ND.Start({areas = areas, world = world({}), clock = clock, every = 1, nosave = true})
				local frames = drain(5000)
				expect(frames > 20).to.beTrue()
				expect(ND.Ready()).to.beTrue()
				expect(ND.last.worstMs < 40).to.beTrue()
			end
		},
		{
			-- fred-nav 2026-12-06 (navdata_job A red alone after a map_load: "a frame took 32 / 44 ms in the phase sniper", "68 ms in the phase reach"; measured 24 to 35 ms per frame in the
			-- sniper phase of gm_construct in 6 of 6 runs): classifySpot traced up to 300 lines for each of two eye heights between two looks at the clock, so ONE spot was one frame
			-- (a slice of 8 ms ended only AFTER the spot). The traces now look at the clock every ND.TRACE_SLICE lines.
			name = "RUNNER: the sniper phase looks at the clock inside a spot, not only between two spots (one spot of 300 lines is not one frame)",
			func = function()
				setCvar("navmeshng_navdata_cache", "0")
				setCvar("navmeshng_navprep_ms_per_frame", "5")
				setCvar("navmeshng_navdata_sniper_samples", "300")
				local areas = {}

				-- 40 x 40 areas of 100 u: a spot in the first one sees more than 300 cells between 1000 and 4000 u away
				for gx = 0, 39 do
					for gy = 0, 39 do areas[#areas + 1] = fakeArea(#areas + 1, gx * 100, gy * 100, gx * 100 + 100, gy * 100 + 100, 0) end
				end

				areas[1].spots = {{Vector(50, 50, 0), 6}} -- not a cover spot (mask 1), a spot of the flags 2 and 4
				local t = 1000
				local W = world({})
				local traced = 0
				W.ClearSniper = function(from, to)
					assert(isvector(from) and isvector(to), "ClearSniper takes two vectors")
					traced = traced + 1
					t = t + 0.0002 -- a line of sight costs 0.2 ms: the two eye heights of one spot are about 100 ms

					return false -- sees nothing: both eye heights are traced
				end
				local clock = function() t = t + 0.00001 return t end
				ND.Start({areas = areas, world = W, clock = clock, every = 100, nosave = true})
				drain(20000)
				expect(ND.Ready()).to.beTrue()
				expect(traced > 400).to.beTrue() -- the spot was really classified over its lines (2 x about 240)
				expect(ND.last.worstMs < 20).to.beTrue() -- the slice of 5 ms plus one slice of lines, never the 100 ms of a whole spot
			end
		},
		{
			name = "PathEncounters: opts.tick is called between the steps of a path (a pair of areas is not one frame)",
			func = function()
				local W = world({})
				local spots = {}

				for i = 1, 20 do spots[i] = {i = i, pos = Vector(500 + i * 10, 300, 0)} end

				local ticks = 0
				ND.PathEncounters(spots, Vector(0, 0, 54), Vector(500, 0, 54), W, {step = 50, range = 2000, tick = function() ticks = ticks + 1 end})
				expect(ticks >= 10).to.beTrue() -- 500 u in steps of 50: 11 eyes
			end
		},
		{
			name = "RUNNER: with navmeshng_navdata_enable 0 nothing starts and Ensure says why",
			func = function()
				setCvar("navmeshng_navdata_enable", "0")
				expect(ND.Start({areas = {fakeArea(1, 0, 0, 10, 10, 0)}})).to.beFalse()
				local ready, why = ND.Ensure("test")
				expect(ready).to.beFalse()
				expect(why).to.contain("navmeshng_navdata_enable")
				expect(ND.Busy()).to.beFalse()
			end
		},
		{
			name = "RUNNER: a mesh change drops the data and cancels a run; the cache is written and read back (same hash: from the cache, a changed mesh: computed again)",
			func = function()
				setCvar("navmeshng_navdata_cache", "1")
				local A, B, C = corridor()
				local W = world({}, {Spawns = function() return {Vector(50, 50, 0)} end, AreaAt = function() return A end})
				local hash = ND.MeshHash({A, B, C})
				local path = ND.CachePath(hash)
				file.Delete(path)
				local done
				ND.Start({areas = {A, B, C}, world = W, clock = fakeClock(), every = 1}, function(res) done = res end)
				drain()
				expect(done).to.exist()
				expect(ND.last.cached).to.beFalse()
				expect(file.Exists(path, "DATA")).to.beTrue()
				expect(file.Size(path, "DATA") < 100000).to.beTrue()
				-- again: read from the file (the seam would raise if it were asked)
				local boom = world({}, {Clear = function() error("the cache was not used") end, Spawns = function() error("the cache was not used") end})
				done = nil
				ND.Start({areas = {A, B, C}, world = boom, clock = fakeClock(), every = 1}, function(res) done = res end)
				drain()
				expect(done).to.exist()
				expect(ND.last.cached).to.beTrue()
				expect(ND.Get().reach[3]).to.equal(200)
				-- a changed mesh has another hash: another file, computed
				B.x1 = 190
				done = nil
				ND.Start({areas = {A, B, C}, world = W, clock = fakeClock(), every = 1, nosave = true}, function(res) done = res end)
				drain()
				expect(ND.last.cached).to.beFalse()
				-- the mesh changes under the data
				ND.MeshChanged()
				expect(ND.Ready()).to.beFalse()
				file.Delete(path)
			end
		},
		{
			-- fred-order 2026-12-06: marksman_job was red after rooms_detect_job (and in the whole battery): the job gives the engine's mesh back (NavMeshNG.JobUtil.RestoreMesh ->
			-- MeshChanged) and the mesh has the SAME area count, so Ensure answered "already tried" for the rest of the map: no sniper spot, the marksman took the fallback post.
			name = "RUNNER: a mesh change forgets that a run was tried, so the next demand starts one even on a mesh of the same size (a restore of the map's mesh)",
			func = function()
				ND.autoTried = navmesh.GetNavAreaCount()
				ND.data = nil
				ND.MeshChanged()
				expect(ND.autoTried).to.beNil()
				local _, why = ND.Ensure("test: after a restore")
				expect(why ~= "already tried").to.beTrue()
				ND.Cancel()
			end
		},
		{
			name = "RUNNER: a cache file of another code version or with a damaged body is ignored (the data is computed, not trusted)",
			func = function()
				setCvar("navmeshng_navdata_cache", "1")
				local A, B, C = corridor()
				local W = world({}, {Spawns = function() return {Vector(50, 50, 0)} end, AreaAt = function() return A end})
				local path = ND.CachePath(ND.MeshHash({A, B, C}))
				file.CreateDir("navmeshng_navdata")
				file.Write(path, "{\"version\": 999}")
				local done
				ND.Start({areas = {A, B, C}, world = W, clock = fakeClock(), every = 1, nosave = true}, function(res) done = res end)
				drain()
				expect(done).to.exist()
				expect(ND.last.cached).to.beFalse()
				file.Write(path, "garbage")
				ND.data = nil
				ND.Start({areas = {A, B, C}, world = W, clock = fakeClock(), every = 1, nosave = true}, function(res) done = res end)
				drain()
				expect(ND.last.cached).to.beFalse()
				file.Delete(path)
			end
		},
		{
			name = "QUERIES: SniperAt reads the class of the spot nearest a position; SniperSpots lists the classed spots in a radius with the height filter; LightFor answers only where the mesh has no light of its own",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				ND.data = ND.Index({spots = {{area = 1, pos = Vector(100, 0, 50), cover = false, sniper = 2, yaw = 90, far = 1800, stand = false}, {area = 1, pos = Vector(5000, 0, 0), cover = true, sniper = 0}},
					enc = {}, light = {[1] = 0.1}, reach = {}, lm = {}, stats = {}})
				local c, s = ND.SniperAt(Vector(110, 0, 50), 40)
				expect(c).to.equal(2)
				expect(s.yaw).to.equal(90)
				expect(ND.SniperAt(Vector(900, 0, 0), 40)).to.beNil()
				local list = ND.SniperSpots(Vector(0, 0, 0), 500, {minUp = 10})
				expect(#list).to.equal(1)
				expect(list[1].class).to.equal(2)
				expect(#ND.SniperSpots(Vector(0, 0, 0), 500, {minUp = 100})).to.equal(0)
				expect(#ND.SniperSpots(Vector(0, 0, 0), 500, {minClass = 2})).to.equal(1)
				local area = {GetID = function() return 1 end}
				stub(NavMeshNG.NavVis, "HasLightData", function() return false end)
				expect(ND.LightFor(area)).to.equal(0.1)
				stub(NavMeshNG.NavVis, "HasLightData", function() return true end)
				expect(ND.LightFor(area)).to.beNil() -- the engine's own value is better
				setCvar("navmeshng_navdata_light", "0")
				stub(NavMeshNG.NavVis, "HasLightData", function() return false end)
				expect(ND.LightFor(area)).to.beNil()
			end
		}
	}
})
