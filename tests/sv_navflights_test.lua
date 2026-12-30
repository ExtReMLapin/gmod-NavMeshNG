-- The straight flights of high steps (lua/navmeshng/navgen/sv_navgen_flights.lua): one area each, over the whole width (zs_backrooms, -1762 2165 -191: steps of 16 u, 32 u deep, were cut every 2 or 3 treads).
-- GLuaTest format, server realm, pure: made-up floors.

local NG

-- a room 234 u wide (y); along x: 104 u of floor, a flight, 130 u of floor. z(x) from the list of the treads {depth, height over the one before}
local function stairs(treads, v)
	v = v or {}
	local W, ends, x, z = {}, {}, 104, 0

	for _, t in ipairs(treads) do
		ends[#ends + 1] = {x, z}
		x, z = x + t[1], z + t[2]
	end

	local x1 = x + 130

	local function ground(px, py)
		if v.half and py < 117 then return 0 end -- the flight takes one half of the room only
		local at = 0
		for i, e in ipairs(ends) do if px > e[1] then at = e[2] + treads[i][2] end end

		return at
	end

	function W.floor(px, py, hint)
		if v.turned then px, py = py, px end
		px = px + (v.askew or 0) * py
		local h = ground(px, py)

		return h <= hint + 20 and h >= hint - 64 and h or nil
	end

	function W.fits(px, py, h)
		if v.turned then px, py = py, px end
		px = px + (v.askew or 0) * py
		if px < 13 or py < 13 or px > x1 - 13 or py > 221 or v.rail and px < v.rail and py < 26 then return false end
		if v.post and px > x - 66 and px < x + 20 and math.abs(py - v.post) < 20 then return false end -- a post on the last tread before the top

		for dx = -12.9, 12.9, 25.8 do
			for dy = -12.9, 12.9, 25.8 do if ground(px + dx, py + dy) > h + 18 then return false end end
		end

		return true
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 0, 4 do if not W.fits(ax + (bx - ax) * i / 4, ay + (by - ay) * i / 4, math.max(az, bz)) then return false end end

		return true
	end

	local G = NG.Sample(W, {v.turned and {120, 40, 0} or {40, 120, 0}})
	local before = table.Copy(G.zv)
	local n, back = NG.MarkFlights(G)
	local R = NG.Rectangles(G, {decomp = "best"})
	if v.borders ~= false then R = NG.ShortenBorders(G, R, {}) end
	back()

	-- how many rectangles stand on the treads, and the longest of them
	local on, count = {}, 0
	for c = 1, G.count do
		local px = (v.turned and G.iy or G.ix)[c] * G.cell
		if px > 104 + 13 and px < x - treads[#treads][1] - 13 and -- the last one is level with the floor at the top
			 not on[R.id[c]] then on[R.id[c]] = true count = count + 1 end
	end

	local same = true
	for c = 1, G.count do same = same and G.zv[c] == before[c] end

	local rects = {}
	for c in pairs(G.flight or {}) do rects[R.id[c]] = true end

	return {W = W, G = G, R = R, n = n, count = count, same = same, flight = rects}
end

local function even(n, depth, rise)
	local t = {}
	for i = 1, n do t[i] = {depth, rise} end

	return t
end

return ({
	groupName = "NavMeshNG flights of high steps (server)",
	beforeAll = function() NG = NavMeshNG.Require("NavGen") end,
	cases = {
		{
			name = "BUG: a straight flight of steps of 16 u, 32 u deep, is one area over its whole width (zs_backrooms), whichever way it goes; the heights of the cells are as they were afterwards",
			func = function()
				for _, turned in ipairs({false, true}) do
					local s = stairs(even(8, 32, 16), {turned = turned})

					expect(s.n).to.equal(1)
					expect(s.count).to.equal(1)
					expect(s.same).to.beTrue()
				end

				expect(stairs(even(8, 32, -16)).count).to.equal(1)
			end
		},
		{
			name = "no flight: low steps (one plane has them already), two steps only, a step of another height among them, deep steps, a landing in the middle (two flights)",
			func = function()
				expect(stairs(even(8, 26, 8)).n).to.equal(0)
				expect(stairs(even(2, 32, 16)).n).to.equal(0)
				expect(stairs(even(8, 65, 16)).n).to.equal(0)
				expect(stairs(even(12, 13, 11)).n).to.equal(0) -- a rise at each cell: a slope, a terrain, one plane has it

				local odd = even(4, 32, 16)
				odd[3] = {32, 9}
				expect(stairs(odd).n).to.equal(0)

				local landing = even(9, 32, 16)
				landing[5] = {117, 16}
				expect(stairs(landing).n).to.equal(2)
			end
		},
		{
			name = "along a rail that stands beside a part of the flight only, the line of cells that begins further on is one strip, not one piece for each tread; a tread before a lower last step belongs to the flight",
			func = function()
				local s = stairs(even(12, 32, 16), {rail = 220})
				expect(s.n).to.equal(1)
				expect(s.count < 5).to.beTrue()

				local last = even(8, 32, 16)
				last[9] = {32, 8}
				expect(stairs(last).count).to.equal(1)
			end
		},
		{
			name = "BUG: a post on the last tread does not cut a wide flight into strips (gm_everpine_mall, four of them): one flight, one area over nearly all of it",
			func = function()
				for _, rise in ipairs({16, -16}) do
					local s = stairs(even(8, 32, rise), {post = 117})

					expect(s.n).to.equal(1)
					expect(table.Count(s.flight)).to.equal(3) -- the whole width up to the post, then one on each side of it
				end
			end
		},
		{
			name = "BUG: a flight that one plane has already is left alone (rp_city_postwar: 1 area became 4): steps of 12 u, two cells deep",
			func = function()
				local s = stairs(even(8, 26, 12))

				expect(s.n).to.equal(0)
				expect(s.count).to.equal(1)
			end
		},
		{
			name = "BUG: stairs that turn are left alone: their steps go on beside, but not tread against tread (gm_concretecity: strips two cells wide)",
			func = function()
				for _, askew in ipairs({0.1, -0.1}) do expect(stairs(even(8, 32, 16), {askew = askew}).n).to.equal(0) end
			end
		},
		{
			name = "a flight beside a lower floor keeps to its own half, and nobody climbs onto it nor off it by a jump: the link would be for the whole side of the area, which is too high nearly everywhere",
			func = function()
				local s = stairs(even(8, 32, 16), {half = true})

				expect(s.n).to.equal(1)
				expect(s.same).to.beTrue()

				local L = NG.Links(s.G, s.R)
				local up = 0
				NG.JumpLinks(s.W, s.G, s.R, L)

				for a, row in pairs(L.jump) do
					for b in pairs(row) do if s.flight[a] or s.flight[b] then up = up + 1 end end
				end

				expect(up).to.equal(0)
			end
		}
	}
})
