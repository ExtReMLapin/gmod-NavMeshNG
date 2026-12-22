-- T10 ROBUSTNESS SWEEP (2026-12-22): the generation hands the frame back often enough. Over 60 maps the longest piece of work of a frame was 40 to 180 ms for a budget of 8 (30 with nobody on
-- the server), nearly always in the phase "edges", also on maps of 4 to 50 areas: a loop that offers the frame back every 64 rectangles, or only when a cell is made, never does it there.
-- Measured in body tests and floor lines (what costs time), not in milliseconds: the same on every machine. Pure: the seam of sv_navgen_test.lua. GLuaTest format, server realm.

local NG, NP
local MOST = 3000 -- traces between two offers to hand the frame back (about 10 ms at the 3 to 4 u per trace measured by tools/trace_vector_bench_job.lua)

-- a ground at height 0 where floorAt(x, y) is true; every call counts as one trace
local function world(floorAt, fitsAt)
	local W = {n = 0}

	local function count() W.n = W.n + 1 end

	function W.floor(x, y, zHint) count() return floorAt(x, y) and zHint < 64 and zHint > -20 and 0 or nil end
	function W.below(x, y) count() if floorAt(x, y) then return 0, true end return nil, "none" end
	function W.fits(x, y) count() return fitsAt(x, y) end
	function W.sweep(ax, ay, _, bx, by) count() return fitsAt(ax, ay) and fitsAt(bx, by) end

	return W
end

-- the most traces between two calls of the function it returns, the end included
local function meter(W)
	local last, most, calls = W.n, 0, 0

	local function offer()
		most, last, calls = math.max(most, W.n - last), W.n, calls + 1
	end

	return offer, function() most = math.max(most, W.n - last) return most, calls end
end

return {
	groupName = "T10 sweep: the frame is handed back inside every loop (server, pure)",
	beforeAll = function()
		if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end

		NG, NP = NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
	end,
	cases = {
		{
			name = "EdgeReach: 20 long platforms (fewer than 64 areas) are not one piece of work",
			func = function()
				-- platforms of 2600 x 26 u, 104 u apart, the body fits up to 9 u past the last cell
				local function on(x, y) return x >= -9 and x <= 2609 and y >= -9 and y <= 2080 and (y + 9) % 104 <= 44 end

				local W = world(on, on)
				local seeds = {}
				for k = 0, 19 do seeds[#seeds + 1] = {1300, k * 104 + 13, 0} end

				local G = NG.Sample(W, seeds, {cell = 13})
				local R = NG.Rectangles(G, {})
				local L = NG.Links(G, R, {})
				expect(R.count).to.beGreaterThan(19)
				expect(R.count).to.beLessThan(64)

				local offer, result = meter(W)
				local pushed = NG.EdgeReach(W, G, R, L, {yield = offer})
				local most = result()
				expect(pushed).to.beGreaterThan(39) -- the pass did its work
				expect(most).to.beLessThan(MOST)
			end
		},
		{
			name = "Sample: thousands of seeds where no body fits (roof tops, slots, the floor under a prop) are not one piece of work",
			func = function()
				-- a small room, and 20 000 floor points of the map beside it, each on a floor with no room for a body
				local W = world(function() return true end, function(x, y) return x >= 0 and x <= 260 and y >= 0 and y <= 260 end)
				local seeds = {{130, 130, 0, true}}
				for k = 1, 20000 do seeds[#seeds + 1] = {1000 + (k % 200) * 26, 1000 + math.floor(k / 200) * 26, 0, false, true} end

				local offer, result = meter(W)
				local G = NG.Sample(W, seeds, {cell = 13, nudge = true, tick = offer})
				local most = result()
				expect(G.count).to.beGreaterThan(300)
				expect(G.seedsRejected).to.equal(20000)
				expect(most).to.beLessThan(MOST)
			end
		}
	}
}
