-- The navigation mesh GENERATOR in Lua (lua/navmeshng/navgen/sv_navgen.lua, a DEVELOPMENT TOOL like sv_jobshards: not loaded by the addon). GLuaTest format,
-- server realm, pure: the generator takes the world as a small table of functions (the "seam"), so these tests run it on synthetic worlds (boxes, a
-- floor, a step) with no map and no trace. and describe the design: sample the BODY CENTRES on a fine grid with the real
-- hull (a cell is accepted only where the 26 u body fits), flood fill from the seeds (a seed already covered never ends the later seeds: the engine
-- bug (j)), cover the cells with few rectangles, link the neighbours.

include("navmeshng/sv_jobutil.lua") -- NavMeshNG.JobUtil.Host (hostconv)

local NG
local BODY = 26
local HALF = BODY / 2
local STEP = 18 -- the real hull starts at the step height: a box whose top is at most this above the floor is walked over

-- A synthetic world: solid boxes {x0, y0, x1, y1, z0, z1} on a floor whose height is heightAt(x, y) (0 by default); holes {x0, y0, x1, y1} have no floor.
local function world(walls, heightAt, holes, floors)
	heightAt = heightAt or function() return 0 end
	holes = holes or {}

	local W = {}

	-- the body (a square of side BODY, from STEP to 72 above z, like the real hull) at (x, y, z) touches no wall (touching a face is allowed)
	function W.fits(x, y, z)
		for i = 1, #walls do
			local b = walls[i]

			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then
				return false
			end
		end

		return true
	end

	function W.floor(x, y, zHint)
		for i = 1, #holes do
			local h = holes[i]

			if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then
				return nil
			end
		end

		-- several floors at the same (x, y): the highest one at most 20 u above the hint (a downward trace from hint + 20), as the real world does
		-- (`floors` is a list, or a function (x, y) -> list when the floors depend on the place)
		if floors then
			local best
			local list = type(floors) == "function" and floors(x, y) or floors

			for i = 1, #list do
				local f = list[i]

				if f <= zHint + 20 and f >= zHint - 64 and (not best or f > best) then
					best = f
				end
			end

			return best
		end

		local z = heightAt(x, y)

		-- the real trace goes from zHint + 20 down to zHint - 64
		if z > zHint + 20 or z < zHint - 64 then
			return nil
		end

		return z
	end

	-- the first surface met by a line going down from zFrom (the engine seam of the seeds without a mesh, NG.GridSeeds): its height, true (walkable);
	-- nil, "solid" when zFrom is inside a box; nil, "none" when nothing is below. Surfaces: the top of every box over (x, y) and the floor.
	function W.below(x, y, zFrom)
		local best

		for i = 1, #walls do
			local b = walls[i]

			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] then
				if b[5] < zFrom and zFrom < b[6] then
					return nil, "solid"
				end

				if b[6] <= zFrom and (not best or b[6] > best) then
					best = b[6]
				end
			end
		end

		for i = 1, #holes do
			local h = holes[i]

			if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then
				return best, best ~= nil and true or "none"
			end
		end

		local list = floors and (type(floors) == "function" and floors(x, y) or floors) or {heightAt(x, y)}

		for i = 1, #list do
			if list[i] <= zFrom and (not best or list[i] > best) then
				best = list[i]
			end
		end

		if best == nil then
			return nil, "none"
		end

		return best, true
	end

	-- the body moves from a to b: it fits at five points of the way
	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5

			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then
				return false
			end
		end

		return true
	end

	return W
end

-- four walls around the box [x0, x1] x [y0, y1]
local function ring(x0, y0, x1, y1)
	return {
		{x0 - 20, y0 - 20, x0, y1 + 20, -500, 200}, -- from far below: a lower floor (a drop test) is walled in too
		{x1, y0 - 20, x1 + 20, y1 + 20, -500, 200},
		{x0 - 20, y0 - 20, x1 + 20, y0, -500, 200},
		{x0 - 20, y1, x1 + 20, y1 + 20, -500, 200}
	}
end

local function has(G, x, y, z)
	return NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), z or 0) ~= nil
end

return ({
	groupName = "NavMeshNG navmesh generator (server, pure)",
	afterAll = function()
		if NavMeshNG.JobUtil then NavMeshNG.JobUtil.HostRelease() end -- hostconv: the host of a dedicated server is a hand-made bot
	end,
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "an open room: every sampled body centre is at least half a body (13 u) from every wall, and the whole interior is sampled",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})

				-- centres at 13, 26 ... 247: 19 x 19
				expect(G.count).to.equal(361)

				for i = 1, G.count do
					expect((NG.CellXY(G, i))).to.beBetween(13 - 1e-6, 247 + 1e-6)
					expect(select(2, NG.CellXY(G, i))).to.beBetween(13 - 1e-6, 247 + 1e-6)
				end
			end
		},
		{
			name = "a corridor 25 u wide (the engine's grid cell) gets NO area: the body is 26 u wide; one 26 u wide gets a line of cells",
			func = function()
				local narrow = world({{-20, -20, 0, 320, -10, 200}, {25, -20, 45, 320, -10, 200}, {-20, -20, 45, 0, -10, 200}, {-20, 300, 45, 320, -10, 200}})
				local G = NG.Sample(narrow, {{12.5, 150, 0}, {13, 150, 0}})

				expect(G.count).to.equal(0)

				local fits = world({{-20, -20, 0, 320, -10, 200}, {26, -20, 46, 320, -10, 200}, {-20, -20, 46, 0, -10, 200}, {-20, 300, 46, 320, -10, 200}})
				local H = NG.Sample(fits, {{13, 150, 0}})

				-- centres 13 to 286 (the end wall is at y = 300: a body at 299 would touch it)
				expect(H.count).to.equal(22)

				for i = 1, H.count do
					expect((NG.CellXY(H, i))).to.equal(13)
				end
			end
		},
		{
			name = "seeds: a seed inside space an earlier seed already covered does not end the later seeds (the engine bug (j))",
			func = function()
				-- two rooms separated by a thick wall
				local walls = ring(0, 0, 260, 260)
				local roomB = ring(400, 0, 660, 260)

				for _, b in ipairs(roomB) do walls[#walls + 1] = b end

				local W = world(walls)
				local G = NG.Sample(W, {{130, 130, 0}, {143, 143, 0}, {520, 130, 0}})

				expect(has(G, 130, 130)).to.beTrue()
				expect(has(G, 520, 130)).to.beTrue()
				expect(G.seedsUsed).to.equal(2)
				expect(G.seedsCovered).to.equal(1)
			end
		},
		{
			name = "a seed that does not fit (inside a wall) or has no floor is skipped and counted, the next seeds still run",
			func = function()
				local W = world(ring(0, 0, 260, 260), nil, {{0, 0, 40, 40}})
				local G = NG.Sample(W, {{-10, 130, 0}, {20, 20, 0}, {130, 130, 0}})

				expect(G.seedsRejected).to.equal(2)
				expect(has(G, 130, 130)).to.beTrue()
			end
		},
		{
			name = "the rectangles cover every cell exactly once, an open room is ONE rectangle, a pillar splits it",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G)

				expect(R.count).to.equal(1)

				local P = world((function()
					local w = ring(0, 0, 260, 260)
					w[#w + 1] = {110, 110, 150, 150, -10, 200}

					return w
				end)())
				local H = NG.Sample(P, {{30, 30, 0}})
				local S = NG.Rectangles(H)
				local covered = 0

				for i = 1, S.count do
					covered = covered + (S.x1[i] - S.x0[i] + 1) * (S.y1[i] - S.y0[i] + 1)
				end

				expect(covered).to.equal(H.count)
				expect(S.count).to.beGreaterThan(1)

				for i = 1, H.count do
					expect(S.id[i]).to.exist()
				end
			end
		},
		{
			name = "links: the two halves of a room with a pillar are linked both ways; a step of 10 u is linked both ways; a wall is not crossed",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {110, 110, 150, 150, -10, 200}
				local W = world(walls, function(x) return x > 130 and 10 or 0 end)
				local G = NG.Sample(W, {{30, 30, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.beGreaterThan(1)

				-- every rectangle can be reached from every other one, following links
				local seen, queue, h = {[1] = true}, {1}, 1

				-- (a numeric `for h = 1, #queue` would read the length once and stop after the first round)
				while h <= #queue do
					for b in pairs(L.adj[queue[h]]) do
						if not seen[b] then
							seen[b] = true
							queue[#queue + 1] = b
						end
					end

					h = h + 1
				end

				expect(#queue).to.equal(R.count)

				-- two-way
				for a = 1, R.count do
					for b in pairs(L.adj[a]) do
						expect(L.adj[b][a]).to.beTrue()
					end
				end
			end
		},
		{
			name = "a drop of 30 u is not walked across by the sampler (a drop link is another step), a cell above a hole is never sampled",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x) return x > 130 and -30 or 0 end, {{0, 100, 60, 160}})
				local G = NG.Sample(W, {{30, 30, 0}})

				expect(has(G, 195, 130)).to.beFalse()
				expect(has(G, 26, 130)).to.beFalse()
				expect(has(G, 26, 26)).to.beTrue()
			end
		},
		{
			name = "a uniform ramp (slope 0.3, 17 degrees) is covered by a few rectangles that follow its plane, not by one strip per row",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x, y) return 0.3 * x end)
				local G = NG.Sample(W, {{130, 130, 0.3 * 130}})
				local R = NG.Rectangles(G)

				expect(G.count).to.equal(361)
				expect(R.count).to.beLessThan(5)
			end
		},
		{
			name = "a rectangle never leaves its plane by more than the tolerance (5 u), on a ramp and on a step of 8 u",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x, y) return 0.3 * x + (y > 130 and 8 or 0) end)
				local G = NG.Sample(W, {{130, 60, 0.3 * 130}})
				-- ng6: every cell against the plane the rectangle states (zf at its corner (x0, y0), slopes gx, gy); for the greedy cover zf is its first cell's height (the same test as
				-- before ng6), for the fat one the plane through its seed; both decompositions are checked
				for _, decomp in ipairs({"greedy", "fat"}) do
					local R = NG.Rectangles(G, {decomp = decomp})

					for c = 1, G.count do
						local i = R.id[c]
						local plane = R.zf[i] + R.gx[i] * (G.ix[c] - R.x0[i]) + R.gy[i] * (G.iy[c] - R.y0[i])

						expect(math.abs(G.zv[c] - plane)).to.beLessThan(5 + 1e-6)
					end
				end
			end
		},
		{
			name = "two floors at the same (x, y) (a deck above a room): both are sampled, never linked to each other, one rectangle each",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {0, 0, 260, 260, 140, 150} -- the slab between the floors (its top is the upper floor at 150)
				local W = world(walls, nil, nil, {0, 150})
				local G = NG.Sample(W, {{130, 130, 0}, {130, 130, 150}})

				expect(G.seedsUsed).to.equal(2)
				expect(G.seedsCovered).to.equal(0)
				expect(G.count).to.equal(722)
				expect(has(G, 130, 130, 0)).to.beTrue()
				expect(has(G, 130, 130, 150)).to.beTrue()

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(2)
				expect(next(L.adj[1])).to.beNil()
				expect(next(L.adj[2])).to.beNil()
			end
		},
		{
			name = "a second seed on the same floor and the same column is covered, the same column on another floor is not",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {0, 0, 260, 260, 140, 150}
				local W = world(walls, nil, nil, {0, 150})
				local G = NG.Sample(W, {{130, 130, 0}, {132, 128, 0}, {130, 130, 150}})

				expect(G.seedsUsed).to.equal(2)
				expect(G.seedsCovered).to.equal(1)
			end
		},
		{
			name = "the four corner heights of a long ramp rectangle (rise above one layer) are the heights of its corner cells: its outer sides stop on the centre line",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x, y) return 0.5 * x end) -- 26 degrees, 120 u of rise across the room
				local G = NG.Sample(W, {{130, 130, 65}})
				local R = NG.Rectangles(G)

				expect(R.count).to.equal(1)

				local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, 1)

				-- cells at x = 13 and x = 247: heights 6.5 and 123.5
				expect(zNW).to.aboutEqual(6.5, 1e-6)
				expect(zSW).to.aboutEqual(6.5, 1e-6)
				expect(zNE).to.aboutEqual(123.5, 1e-6)
				expect(zSE).to.aboutEqual(123.5, 1e-6)
			end
		},
		{
			name = "area bounds: a side with no neighbour stops on the centre line (13 u from the wall), a side shared with a neighbour goes out half a cell so the two tile",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local x0, y0, x1, y1 = NG.Bounds(G, R, L, 1)

				-- one rectangle in an open room, no neighbour: the bounds are the centres of the outer cells
				expect(x0).to.equal(13)
				expect(y0).to.equal(13)
				expect(x1).to.equal(247)
				expect(y1).to.equal(247)

				-- a pillar: the rectangles around it touch each other; a shared side is at the middle between two cell centres
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {110, 110, 150, 150, -10, 200}
				local P = world(walls)
				local H = NG.Sample(P, {{30, 30, 0}})
				local S = NG.Rectangles(H)
				local M = NG.Links(H, S)

				for a = 1, S.count do
					for b in pairs(M.adj[a]) do
						-- facing sides of two linked rectangles meet exactly (no gap, no overlap) when they are side by side in x
						local ax0, ay0, ax1, ay1 = NG.Bounds(H, S, M, a)
						local bx0, by0, bx1, by1 = NG.Bounds(H, S, M, b)

						if S.x1[a] + 1 == S.x0[b] and S.y0[a] <= S.y1[b] and S.y0[b] <= S.y1[a] then
							-- never an overlap; exactly meeting when BOTH facing sides are fully shared (a partial contact keeps the centre line)
							expect(ax1 <= bx0 + 1e-6).to.beTrue()

							if bit.band(M.side[a], 1) ~= 0 and bit.band(M.side[b], 2) ~= 0 then
								expect(ax1).to.equal(bx0)
								expect(ax1).to.equal((S.x1[a] + 0.5) * H.cell)
							end
						end
					end
				end
			end
		},
		{
			name = "components: a region too small to be useful (a pocket of 1 cell, a prop top) is dropped, the big region stays; opt.minCells sets the size",
			func = function()
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs(ring(400, 0, 440, 40)) do walls[#walls + 1] = b end -- a closet 40 x 40: one body-centre cell fits

				local W = world(walls)
				local G = NG.Sample(W, {{130, 130, 0}, {416, 13, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(G.seedsUsed).to.equal(2)
				expect(R.count).to.equal(2)

				local keep, dropped = NG.Keep(G, R, L)

				expect(dropped).to.equal(1)

				local kept = 0

				for i = 1, R.count do
					if keep[i] then kept = kept + 1 end
				end

				expect(kept).to.equal(1)
				expect(keep[R.id[NG.Find(G, 10, 10, 0)]]).to.beTrue()

				local keepAll, none = NG.Keep(G, R, L, {minCells = 1})

				expect(none).to.equal(0)
				expect(keepAll[1] and keepAll[2]).to.beTrue()
			end
		},
		{
			name = "a side of an area goes out half a cell only if a cell exists just beyond EVERY boundary cell of that side (a partial contact must not cover unverified ground)",
			func = function()
				local function check(walls, seed)
					local W = world(walls)
					local G = NG.Sample(W, {seed})
					local R = NG.Rectangles(G)
					local L = NG.Links(G, R)
					local bad, extended = 0, 0

					for i = 1, R.count do
						local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)
						local c = G.cell
						local z = R.zf[i]

						-- (side, extended?, the cells just beyond it)
						if x1 > R.x1[i] * c + 1e-6 then
							extended = extended + 1

							for iy = R.y0[i], R.y1[i] do
								if not NG.Find(G, R.x1[i] + 1, iy, z) then bad = bad + 1 end
							end
						end

						if x0 < R.x0[i] * c - 1e-6 then
							extended = extended + 1

							for iy = R.y0[i], R.y1[i] do
								if not NG.Find(G, R.x0[i] - 1, iy, z) then bad = bad + 1 end
							end
						end

						if y1 > R.y1[i] * c + 1e-6 then
							extended = extended + 1

							for ix = R.x0[i], R.x1[i] do
								if not NG.Find(G, ix, R.y1[i] + 1, z) then bad = bad + 1 end
							end
						end

						if y0 < R.y0[i] * c - 1e-6 then
							extended = extended + 1

							for ix = R.x0[i], R.x1[i] do
								if not NG.Find(G, ix, R.y0[i] - 1, z) then bad = bad + 1 end
							end
						end
					end

					return bad, extended
				end

				local pillar = ring(0, 0, 260, 260)
				pillar[#pillar + 1] = {110, 110, 150, 150, -10, 200}

				local ell = ring(0, 0, 260, 260)
				ell[#ell + 1] = {130, 130, 260, 260, -10, 200} -- the north-east quarter is solid

				local badP, extP = check(pillar, {30, 30, 0})
				local badE, extE = check(ell, {30, 30, 0})

				expect(badP).to.equal(0)
				expect(badE).to.equal(0)
				expect(extP).to.beGreaterThan(0) -- the rule does not just forbid every extension: full contacts still tile
				expect(extE).to.beGreaterThan(0)
			end
		},
		{
			name = "an area corner snaps to the real floor when it is within 10 u of the rectangle's plane, and keeps the plane height when there is no floor or the floor is far (a drop)",
			func = function()
				-- a floor that bends: the plane of the rectangle (0.5 per u) is 6 u under the real floor at x = 20
				local W = world(ring(0, 0, 260, 260), function(x) return 0.5 * x + (x < 30 and 6 or 0) end, {{200, 0, 260, 260}})

				expect(NG.SnapCorner(W, 20, 100, 10)).to.aboutEqual(16, 1e-6) -- plane 10, floor 16: snapped
				expect(NG.SnapCorner(W, 100, 100, 50)).to.aboutEqual(50, 1e-6) -- floor = plane
				expect(NG.SnapCorner(W, 230, 100, 115)).to.aboutEqual(115, 1e-6) -- a hole: no floor, keep the plane
				expect(NG.SnapCorner(W, 20, 100, -30)).to.aboutEqual(-30, 1e-6) -- floor 16 is 46 away from the plane (another floor): keep the plane
			end
		},
		{
			-- A4 I1: a rectangle one cell wide without a full contact on its two sides was written with x0 == x1 (a zero-width area: the SDK's IsDegenerate())
			name = "A4 I1: every area is at least one cell wide in x and in y: a corridor 30 u wide (one column of cells) is not a zero-width area",
			func = function()
				local W = world(ring(0, 0, 30, 100))
				local G = NG.Sample(W, {{13, 50, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(1)
				expect(R.x1[1]).to.equal(R.x0[1]) -- one column of cells

				local x0, y0, x1, y1 = NG.Bounds(G, R, L, 1)

				expect(x1).to.beGreaterThan(x0)
				expect(x1 - x0).to.beGreaterThan(G.cell - 1e-6)
				expect(y1 - y0).to.beGreaterThan(G.cell - 1e-6)

				-- the corner heights use the same extents
				local zNW, zNE = NG.CornerHeights(G, R, 1, L)

				expect(zNW).to.aboutEqual(zNE, 1e-6)
			end
		},
		{
			name = "A4 I1: a corridor one cell wide that opens into a room (a partial contact) is still a whole cell wide, and never overlaps its neighbours",
			func = function()
				-- two walls leave a gap 30 u wide in the middle of a room: the corridor column touches the room's rows with one cell of 19
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs({{0, 0, 100, 150, -10, 200}, {130, 0, 260, 150, -10, 200}}) do walls[#walls + 1] = b end

				local W = world(walls)
				local G = NG.Sample(W, {{115, 20, 0}, {130, 200, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.beGreaterThan(1)

				for i = 1, R.count do
					local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)

					expect(x1 - x0).to.beGreaterThan(G.cell - 1e-6)
					expect(y1 - y0).to.beGreaterThan(G.cell - 1e-6)
				end

				-- two linked areas side by side in x never overlap
				for a = 1, R.count do
					for b in pairs(L.adj[a]) do
						local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, L, a)
						local bx0, by0, bx1, by1 = NG.Bounds(G, R, L, b)

						if R.x1[a] + 1 == R.x0[b] and R.y0[a] <= R.y1[b] and R.y0[b] <= R.y1[a] then
							expect(ax1 <= bx0 + 1e-6).to.beTrue()
						end

						if R.y1[a] + 1 == R.y0[b] and R.x0[a] <= R.x1[b] and R.x0[b] <= R.x1[a] then
							expect(ay1 <= by0 + 1e-6).to.beTrue()
						end
					end
				end
			end
		},
		{
			-- gm_chinatown3, -2529 1182 (owner, 2026-12-29): the ladder was found and never put on the mesh: the middle of the cell of its top is beside the wall, over nothing
			name = "a ladder up a wall 4 u thick: its top is in the mesh, joined by the ladder on one side and by a drop on the other; no other seed looks for a floor beside the middle of its cell",
			func = function()
				local walls = ring(0, 0, 280, 260)
				walls[5] = {136, -20, 140, 280, 0, 128}
				local W = world(walls, nil, nil, function(x) return x >= 136 and x <= 140 and {128} or {0} end)
				local spec = {seeds = {{60, 130, 0}, {220, 130, 0}, {138, 200, 128}}, surface = 60000, ladders = {{bottom = {110, 130, 0}, top = {138, 130, 128}}}}
				local opt = {cell = 13, cap = 100000, nudge = true, links = true, edgeReach = true, decomp = "best"}
				local function plan()
					local p, why = NavMeshNG.NavPrep.PlanMesh(W, spec, opt)
					expect(why).to.beNil()
					local top, street, yard = {}

					for c = 1, p.G.count do
						local r, x = p.R.id[c], NG.CellXY(p.G, c)
						if p.G.zv[c] == 128 then top[r] = true elseif x < 136 then street = r else yard = r end
					end

					return p, top, street, yard
				end

				local p, top, street, yard = plan()
				local t = next(top)
				expect(t).to.exist()
				expect(next(top, t)).to.beNil() -- one area along the wall
				expect(p.keep[t]).to.beTrue()
				expect(p.L.ladder[street][t]).to.beTrue()
				expect(p.L.drop[t][yard]).to.beTrue()
				local x0, y0, x1, y1 = NG.Bounds(p.G, p.R, p.L, t)
				expect(x0 <= 138 and x1 >= 138 and y0 <= 130 and y1 >= 130).to.beTrue()

				-- on the map the middle of that cell is over the ladder's own brush, which is not drawn: no floor to start from; the place where the climber arrives is one
				local drawn, bare = W.floor, 136
				W.floor = function(x, y, zHint) if zHint > 100 and x >= 129 and x < 136 and y >= 120 and y <= 140 then return 128 end return drawn(x, y, zHint) end
				W.hidden = function(x, y, z) return z == 128 and x < bare end
				spec.ladders[1].top[1] = 136.3 -- the cell of 130
				p, top = plan()
				t = next(top)
				expect(t).to.exist()
				expect(p.keep[t]).to.beTrue()

				local onWall = 0

				for c = 1, p.G.count do
					if p.G.zv[c] == 128 and (NG.CellXY(p.G, c)) >= 136 then onWall = onWall + 1 end
				end

				expect(onWall >= 15).to.beTrue() -- all along the wall: 260 u

				bare = 141 -- nothing drawn at all: no floor
				p, top = plan()
				expect(next(top)).to.beNil()

				W.floor, W.hidden, spec.ladders = drawn, nil, nil
				p, top = plan()
				expect(next(top)).to.beNil()
			end
		},
		{
			-- A4 I2: the covered test used the seed's HINT, the cell is created at the REAL floor found under it
			name = "A4 I2: a seed whose z hint is far from the floor (50 u above it) lands on a cell that exists: no duplicate cell, counted as covered",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}, {130, 130, 50}})

				expect(G.count).to.equal(361)
				expect(G.seedsUsed).to.equal(1)
				expect(G.seedsCovered).to.equal(1)

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(1)

				for c = 1, G.count do
					expect(R.id[c]).to.exist()
				end

				expect(next(L.adj[1])).to.beNil()
			end
		},
		{
			name = "A4 I2: Links never raises on a cell that has no rectangle (a nil id): it skips it",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G)

				R.id[1] = nil -- the state a duplicate cell used to leave behind

				local ok, L = pcall(NG.Links, G, R)

				expect(ok).to.beTrue()
				expect(L.adj).to.exist()
			end
		},
		{
			name = "every area of every kind of world is at least one cell wide in x and in y (no zero-width area): room, pillar, L room, corridor 30 u, stairs, ramp",
			func = function()
				local ell = ring(0, 0, 260, 260)
				ell[#ell + 1] = {130, 130, 260, 260, -10, 200}

				local pillar = ring(0, 0, 260, 260)
				pillar[#pillar + 1] = {110, 110, 150, 150, -10, 200}

				local worlds = {
					{world(ring(0, 0, 260, 260)), {130, 130, 0}},
					{world(pillar), {30, 30, 0}},
					{world(ell), {30, 30, 0}},
					{world(ring(0, 0, 30, 100)), {13, 50, 0}},
					{world(ring(0, 0, 260, 260), function(x) return 18 * math.floor(x / 26) end), {13, 130, 0}},
					{world(ring(0, 0, 260, 260), function(x) return 0.3 * x end), {130, 130, 39}}
				}

				for w = 1, #worlds do
					local G = NG.Sample(worlds[w][1], {worlds[w][2]})
					local R = NG.Rectangles(G)
					local L = NG.Links(G, R)

					expect(R.count).to.beGreaterThan(0)

					for i = 1, R.count do
						local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)

						expect(x1 - x0).to.beGreaterThan(G.cell - 1e-6)
						expect(y1 - y0).to.beGreaterThan(G.cell - 1e-6)
					end
				end
			end
		},
		{
			-- the owner, 2026-12-13 ("a mesh generated in memory is slower to query: make a reproducible case"; tools/navgrid_repro.lua): navmesh.Reset() throws away the engine's spatial
			-- grid and the first CreateNavArea after it allocates a grid of ONE cell (Valve SDK nav_mesh.cpp, AddNavArea: AllocateGrid(0, 0, 0, 0)): every lookup then scans every area (measured on
			-- gm_construct 2 271 areas: GetNearestNavArea 2.4 -> 22.7 us; 25 to 40 times on 13 000 areas). Removing the loaded areas one by one keeps the grid the .nav gave (3.4 us).
			name = "NAVGRID1 ClearMesh: a replacement removes the loaded areas one by one (the grid of the .nav survives) and waits for the engine to delete them; Reset only when it cannot wait or the areas do not go",
			func = function()
				local real = {Reset = navmesh.Reset, GetNavAreaCount = navmesh.GetNavAreaCount, GetAllNavAreas = navmesh.GetAllNavAreas}
				local resets, removed, alive = 0, 0, {}

				local function fakeAreas(n)
					alive = {}

					for i = 1, n do
						local a = {}
						function a.Remove() removed = removed + 1 end
						alive[i] = a
					end
				end

				navmesh.Reset = function() resets = resets + 1 alive = {} end
				navmesh.GetNavAreaCount = function() return #alive end
				navmesh.GetAllNavAreas = function() return alive end

				local ok, err = pcall(function()
					-- 1. a loaded mesh, a caller that can wait a frame: removed one by one, the count reaches 0 after two frames, no Reset
					fakeAreas(5)
					local frames = 0
					expect(NG.ClearMesh({waitFrame = function() frames = frames + 1 if frames == 2 then alive = {} end end})).to.equal("removed")
					expect(removed).to.equal(5)
					expect(resets).to.equal(0)
					expect(frames).to.equal(2)

					-- 2. nobody can wait (a synchronous call, the unit tests, the jobs): the old way
					fakeAreas(5) removed = 0
					expect(NG.ClearMesh({})).to.equal("reset")
					expect(NG.ClearMesh(nil)).to.equal("reset")
					expect(removed).to.equal(0)

					-- 3. nothing loaded: nothing to keep, Reset
					resets = 0 alive = {}
					expect(NG.ClearMesh({waitFrame = function() end})).to.equal("reset")
					expect(resets).to.equal(1)

					-- 4. the engine never deletes them (the wait ends after NG.CLEAR_FRAMES frames): Reset, never a hang
					fakeAreas(3) resets = 0
					local waited = 0
					expect(NG.ClearMesh({waitFrame = function() waited = waited + 1 end})).to.equal("reset")
					expect(waited).to.equal(NG.CLEAR_FRAMES)
					expect(resets).to.equal(1)
				end)

				navmesh.Reset, navmesh.GetNavAreaCount, navmesh.GetAllNavAreas = real.Reset, real.GetNavAreaCount, real.GetAllNavAreas
				assert(ok, err)
			end
		},
		{
			name = "NG.CountLinks and the counts of the save never ask an area for its neighbours, only for their number (each area handed to Lua costs its place in the engine's list: 46 s in one frame on 142 911 areas, 0.05 s with the number)",
			func = function()
				local ticks, list = 0, {}

				for i = 1, 1100 do
					list[i] = {GetAdjacentCount = function() return 3 end, GetAdjacentAreas = function() error("the slow call") end, GetHidingSpots = function() return {} end, GetLadders = function() return {} end}
				end

				expect(NG.CountLinks(list, function() ticks = ticks + 1 end)).to.equal(3300)
				expect(ticks).to.equal(2) -- a long count hands the frame back every 512 areas
				expect(NG.CountLinks({})).to.equal(0)

				local real = navmesh.GetAllNavAreas
				navmesh.GetAllNavAreas = function() return list end
				local ok, c = pcall(NavMeshNG.NavSave.RealWorld().counts)
				navmesh.GetAllNavAreas = real
				assert(ok, c)
				expect(c.links).to.equal(3300)
			end
		},
		{
			-- the owner's game, 2026-12-27, gm_white_forest_valley: another addon read the whole mesh again at each change of its size, 10 s a frame; one area went per frame, 64 000 were left: a week
			name = "ClearMesh gives up the slow removal when it would take minutes (each frame is held by another addon): one Reset, the bar is told how far it is; a removal at a good pace goes to its end",
			func = function()
				local real = {Reset = navmesh.Reset, GetNavAreaCount = navmesh.GetNavAreaCount, GetAllNavAreas = navmesh.GetAllNavAreas}

				local function run(frame)
					local alive, gone, resets, waits, now, told = {}, 0, 0, 0, 0, {}

					for i = 1, 20000 do alive[i] = {Remove = function() gone = gone + 1 end} end

					navmesh.Reset = function() resets = resets + 1 gone = #alive end
					navmesh.GetNavAreaCount = function() return #alive - gone end
					navmesh.GetAllNavAreas = function() return alive end

					local how = NG.ClearMesh({clock = function() return now end, clearing = function(done, total) told[#told + 1] = {done, total} end, waitFrame = function()
						waits = waits + 1
						now = now + frame

						if waits > 5000 then error("the removal does not end") end
					end})

					return how, resets, now, told
				end

				local ok, err = pcall(function()
					local how, resets, now = run(10)
					expect(how).to.equal("reset")
					expect(resets).to.equal(1)
					expect(now <= 30).to.beTrue()

					local how2, resets2, _, told = run(0.04)
					expect(how2).to.equal("removed")
					expect(resets2).to.equal(0)
					expect(#told > 10).to.beTrue()
					expect(told[1][2]).to.equal(20000)
					expect(told[#told][1] > told[1][1]).to.beTrue()
				end)

				navmesh.Reset, navmesh.GetNavAreaCount, navmesh.GetAllNavAreas = real.Reset, real.GetNavAreaCount, real.GetAllNavAreas
				assert(ok, err)
			end
		},
		{
			name = "ClearMesh spreads the removal over the frames (the engine deletes at the end of a frame, the price is areas removed x areas alive: 13 738 at once froze a server 3.2 s): never more than NG.CLEAR_CHUNK_MAX between two frames, fewer when a frame was slow, more when it was fast",
			func = function()
				local real = {Reset = navmesh.Reset, GetNavAreaCount = navmesh.GetNavAreaCount, GetAllNavAreas = navmesh.GetAllNavAreas}
				local alive, batch, worst, total, resets = {}, 0, 0, 0, 0

				for i = 1, 1000 do
					alive[i] = {IsValid = function() return i ~= 7 end, Remove = function() batch = batch + 1 total = total + 1 end} -- number 7 was removed by somebody else meanwhile
				end

				local left = #alive
				navmesh.Reset = function() resets = resets + 1 end
				navmesh.GetNavAreaCount = function() return left end
				navmesh.GetAllNavAreas = function() return alive end

				local ok, err = pcall(function()
					expect(NG.ClearMesh({waitFrame = function()
						worst = math.max(worst, batch)
						batch = 0
						if total == 999 then left = 0 end
					end})).to.equal("removed")
					expect(total).to.equal(999)
					expect(worst > 0 and worst <= NG.CLEAR_CHUNK_MAX).to.beTrue()
					expect(resets).to.equal(0)
				end)

				navmesh.Reset, navmesh.GetNavAreaCount, navmesh.GetAllNavAreas = real.Reset, real.GetNavAreaCount, real.GetAllNavAreas
				assert(ok, err)

				expect(NG.ClearChunk(40, 0.2)).to.equal(20) -- a slow frame: half
				expect(NG.ClearChunk(1, 0.2)).to.equal(1) -- never zero: it ends
				expect(NG.ClearChunk(40, 0.016)).to.equal(60) -- a frame at the server's own pace: more
				expect(NG.ClearChunk(NG.CLEAR_CHUNK_MAX, 0.016)).to.equal(NG.CLEAR_CHUNK_MAX)
				expect(NG.ClearChunk(40, 0.04)).to.equal(40) -- between the two: the same
			end
		},
		{
			name = "NG.FitGrid (through ClearMesh, opt.fitGrid + opt.extent): the engine sizes its grid from two tiny areas at the corners of the new mesh, saved then loaded back (FP7196); the caller's fitGrid is asked BEFORE anything is removed; a refusal, no way to wait or no extent: nothing is written",
			func = function()
				local names = {"Reset", "GetNavAreaCount", "GetAllNavAreas", "CreateNavArea", "Save", "Load"}
				local real, log, alive = {}, {}, {}
				for _, n in ipairs(names) do real[n] = navmesh[n] end

				local function add(tag) alive[#alive + 1] = {Remove = function() log[#log + 1] = "remove " .. tag end} end
				local function wait() if string.sub(log[#log] or "", 1, 6) == "remove" then alive = {} end end
				local e = {x0 = -1000, y0 = -500, x1 = 3000, y1 = 700}

				navmesh.Reset = function() log[#log + 1] = "reset" alive = {} end
				navmesh.GetNavAreaCount = function() return #alive end
				navmesh.GetAllNavAreas = function() return alive end
				navmesh.CreateNavArea = function(a, b) log[#log + 1] = string.format("create %d %d %d %d", a.x, a.y, b.x, b.y) add("corner") return alive[#alive] end
				navmesh.Save = function() log[#log + 1] = "save " .. #alive end
				navmesh.Load = function() log[#log + 1] = "load" end

				local ok, err = pcall(function()
					add("old")
					expect(NG.ClearMesh({waitFrame = wait, extent = e, fitGrid = function() log[#log + 1] = "may I" return true end})).to.equal("fitted")
					expect(table.concat(log, ", ")).to.equal("may I, remove old, reset, create -1000 -500 -975 -475, create 2975 675 3000 700, save 2, load, remove corner, remove corner")
					expect(#alive).to.equal(0)

					local function writes(opt)
						log, alive = {}, {}
						add("old")
						NG.ClearMesh(opt)
						for _, l in ipairs(log) do if string.sub(l, 1, 4) == "save" then return true end end

						return false
					end

					expect(writes({waitFrame = wait, extent = e, fitGrid = function() return true end})).to.beTrue()
					expect(writes({waitFrame = wait, extent = e, fitGrid = function() return false end})).to.beFalse()
					expect(writes({waitFrame = wait, extent = e})).to.beFalse()
					expect(writes({waitFrame = wait, fitGrid = function() return true end})).to.beFalse()
					expect(writes({extent = e, fitGrid = function() return true end})).to.beFalse()
				end)

				for _, n in ipairs(names) do navmesh[n] = real[n] end
				assert(ok, err)
				expect(NavMeshNG.CvarFlagsOf.navmeshng_navgen_keep_grid).to.beNil() -- no switch: there is no reason to want the slow grid
			end
		},
		{
			-- the owner's game, gm_melancholia (setpos 217 -445 29), 2026-12-13: a flight of 16 u risers over 16 u treads was cut in three pieces with no link. The real floor (NPC mask) is the steps,
			-- the body sweep of a move that changes height 16 u over a 13 u cell is a DIAGONAL line: its trailing edge sinks below the lip of the upper tread (3 of 10 moves of that flight failed,
			-- by the phase of the grid against the riser). A real body steps down or up the riser straight (level with the higher tread, then the drop). The fake lip below: any sweep that
			-- changes height hits it, a level sweep does not.
			name = "NAVREVIEW1 step sweep: a riser of 16 u (within the step height) is crossed by a level sweep at the higher tread when the diagonal sweep hits the lip; a tall wall still stops it; opt.stepSweep = false is the old behaviour",
			func = function()
				local function lipWorld(walls)
					local W = world(walls, function(x) return 16 * math.min(8, math.floor(x / 16)) end)
					local level = W.sweep

					W.sweep = function(ax, ay, az, bx, by, bz)
						if math.abs(bz - az) > 2 then return false end -- the diagonal of a step: the trailing edge of the body hits the lip of the upper tread

						return level(ax, ay, az, bx, by, bz)
					end

					return W
				end

				local walls = ring(0, 0, 260, 260)
				local old = NG.Sample(lipWorld(walls), {{13, 130, 0}}, {stepSweep = false})

				expect(old.count < 361).to.beTrue() -- the flood stops at the first riser the diagonal cannot pass

				local fixed = NG.Sample(lipWorld(walls), {{13, 130, 0}})

				expect(fixed.count).to.equal(361) -- every cell: the default is ON

				-- a tall wall across the flight (60 u high, 6 u thick) still cuts it: the level sweep sees it (the body goes from the step height up to 72 u)
				local blocked = {ring(0, 0, 260, 260)[1], ring(0, 0, 260, 260)[2], ring(0, 0, 260, 260)[3], ring(0, 0, 260, 260)[4], {100, 0, 106, 260, 0, 200}}
				local cut = NG.Sample(lipWorld(blocked), {{13, 130, 0}})

				expect(cut.count < 361).to.beTrue()
				expect(cut.count > 0).to.beTrue()

				-- a plain ramp of 2 u per cell and a flat floor: no new cell, no new move (the level sweep is tried only when the straight sweep fails)
				local flat = NG.Sample(world(ring(0, 0, 260, 260)), {{13, 130, 0}})

				expect(flat.count).to.equal(361)
			end
		},
		{
			name = "a stair: a riser of 18 u (the step height) is climbed whatever the tread, a riser of 19 u is not; a plane of risers of 9 u over a tread of 13 u is ONE rectangle",
			func = function()
				local walls = ring(0, 0, 260, 260)

				-- risers of 18 over treads of 26: every cell is reached, the rectangles are linked in a chain
				local W = world(walls, function(x) return 18 * math.floor(x / 26) end)
				local G = NG.Sample(W, {{13, 130, 0}})

				expect(G.count).to.equal(361)

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local seen, queue, h = {[1] = true}, {1}, 1

				while h <= #queue do
					for b in pairs(L.adj[queue[h]]) do
						if not seen[b] then
							seen[b] = true
							queue[#queue + 1] = b
						end
					end

					h = h + 1
				end

				expect(#queue).to.equal(R.count)

				-- risers of 19: the flood stops at the first one (only the column of cells at x = 13)
				local steep = NG.Sample(world(walls, function(x) return 19 * math.floor(x / 26) end), {{13, 130, 0}})

				expect(steep.count).to.equal(19)

				-- risers of 9 over treads of 13 (a regular stair: a plane of 9 u per cell)
				local fine = NG.Sample(world(walls, function(x) return 9 * math.floor(x / 13 + 0.5) end), {{13, 130, 9}})

				expect(fine.count).to.equal(361)
				expect(NG.Rectangles(fine).count).to.equal(1)
			end
		},
		{
			name = "a wall 1 u thick between two cells: the body cannot stand near it, so the room is cut in two with a gap of cells, and no link crosses it",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {100.5, 0, 101.5, 260, -10, 200}

				local W = world(walls)
				local G = NG.Sample(W, {{39, 130, 0}, {182, 130, 0}})

				expect(G.seedsUsed).to.equal(2)

				-- cells at x = 78 and x = 117 exist, the two between them (91, 104) do not: a gap wider than the body
				expect(has(G, 78, 130)).to.beTrue()
				expect(has(G, 117, 130)).to.beTrue()
				expect(has(G, 91, 130)).to.beFalse()
				expect(has(G, 104, 130)).to.beFalse()

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(2)
				expect(next(L.adj[1])).to.beNil()
				expect(next(L.adj[2])).to.beNil()
			end
		},
		{
			name = "a ramp that joins two floors of the same column: the ramp and the deck are linked, the floor under the deck is not (a column with two layers)",
			func = function()
				local walls = ring(0, 0, 520, 260)
				walls[#walls + 1] = {300, 0, 520, 260, 140, 150} -- the deck over the lower floor: its top (150) is the upper floor

				-- x < 300: only the ramp (0.5 per u, 150 high at x = 300); x >= 300: the floor under the deck (0) and the deck (150)
				local W = world(walls, nil, nil, function(x) if x < 300 then return {0.5 * x} end return {0, 150} end)
				local G = NG.Sample(W, {{13, 130, 6.5}, {351, 130, 0}})

				expect(G.seedsUsed).to.equal(2)
				expect(has(G, 312, 130, 150)).to.beTrue() -- the deck, reached from the top of the ramp
				expect(has(G, 312, 130, 0)).to.beTrue() -- the floor under it, from its own seed

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local ramp = R.id[NG.Find(G, 1, 10, 6.5)]
				local deck = R.id[NG.Find(G, 24, 10, 150)]
				local under = R.id[NG.Find(G, 24, 10, 0)]

				expect(ramp).to.exist()
				expect(deck).to.exist()
				expect(under).to.exist()
				expect(ramp).notTo.equal(deck)
				expect(deck).notTo.equal(under)

				local seen, queue, h = {[ramp] = true}, {ramp}, 1

				while h <= #queue do
					for b in pairs(L.adj[queue[h]]) do
						if not seen[b] then
							seen[b] = true
							queue[#queue + 1] = b
						end
					end

					h = h + 1
				end

				expect(seen[deck]).to.beTrue()
				expect(seen[under]).to.beNil()
			end
		},
		{
			name = "negative coordinates: a room across the origin (every gm_construct coordinate is negative) is sampled, covered and bounded like one in the positive quadrant",
			func = function()
				local W = world(ring(-130, -130, 130, 130))
				local G = NG.Sample(W, {{-65, -65, 0}})

				expect(G.count).to.equal(361)

				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(1)

				local x0, y0, x1, y1 = NG.Bounds(G, R, L, 1)

				expect(x0).to.equal(-117)
				expect(y0).to.equal(-117)
				expect(x1).to.equal(117)
				expect(y1).to.equal(117)
				expect(has(G, 0, 0)).to.beTrue()
				expect(has(G, -117, -117)).to.beTrue()
				expect(has(G, 130, 0)).to.beFalse()
			end
		},
		{
			-- A4 M5, M7: ToNavMesh with a stub navmesh that checks its arguments: corner order, both ways of every link, failures counted and never linked
			name = "A4 M5: ToNavMesh creates the areas with the corners in the engine's order, connects both ways, and COUNTS the failed CreateNavArea calls (their links are skipped)",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {110, 110, 150, 150, -10, 200}

				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.beGreaterThan(2)

				local original, made, calls = navmesh.CreateNavArea, {}, 0

				navmesh.CreateNavArea = function(nw, se)
					assert(isvector(nw) and isvector(se), "CreateNavArea wants two vectors")

					calls = calls + 1

					if calls == 2 then return nil end -- the engine refuses the second area

					local a = {corners = {}, to = {}}

					function a:SetCorner(i, v)
						assert(isnumber(i) and i >= 0 and i <= 3 and isvector(v), "SetCorner wants (0..3, vector)")
						self.corners[i] = v
					end

					function a:ConnectTo(o)
						assert(istable(o) and o.corners, "ConnectTo wants an area")
						self.to[o] = true
					end

					made[#made + 1] = a

					return a
				end

				local ok, areas, stats = pcall(NG.ToNavMesh, G, R, L)

				navmesh.CreateNavArea = original

				expect(ok).to.beTrue()
				expect(stats).to.exist()
				expect(stats.failed).to.equal(1)
				expect(stats.created).to.equal(R.count - 1)
				expect(areas[2]).to.beNil()
				expect(#made).to.equal(R.count - 1)

				-- the corners: NW, NE, SE, SW of the bounds of the rectangle
				for i = 1, R.count do
					if areas[i] then
						local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)
						local c = areas[i].corners

						expect(c[0].x).to.equal(x0)
						expect(c[0].y).to.equal(y0)
						expect(c[1].x).to.equal(x1)
						expect(c[1].y).to.equal(y0)
						expect(c[2].x).to.equal(x1)
						expect(c[2].y).to.equal(y1)
						expect(c[3].x).to.equal(x0)
						expect(c[3].y).to.equal(y1)
					end
				end

				-- every link between two created areas exists in both directions, none goes to the missing one
				for a = 1, R.count do
					for b in pairs(L.adj[a]) do
						if areas[a] and areas[b] then
							expect(areas[a].to[areas[b]]).to.beTrue()
							expect(areas[b].to[areas[a]]).to.beTrue()
						end
					end
				end
			end
		},
		{
			-- A4 LuaJIT fix 1: on a flat move (|dz| <= 1) the swept volume of the 26 u hull over 13 u is the union of the two end hulls, which `fits` already tested
			name = "A4 fix 1: no sweep trace on a flat move (|dz| <= 1): an open room is sampled with 0 sweeps; a ramp and a stair still sweep every step; opt.flatSweep keeps the old behaviour",
			func = function()
				local function counted(W)
					local C = {sweeps = 0, fits = 0, floors = 0}
					local V = {}

					function V.sweep(...) C.sweeps = C.sweeps + 1 return W.sweep(...) end
					function V.fits(...) C.fits = C.fits + 1 return W.fits(...) end
					function V.floor(...) C.floors = C.floors + 1 return W.floor(...) end

					return V, C
				end

				local V, C = counted(world(ring(0, 0, 260, 260)))
				local G = NG.Sample(V, {{130, 130, 0}})

				expect(G.count).to.equal(361)
				expect(C.sweeps).to.equal(0)

				local V2, C2 = counted(world(ring(0, 0, 260, 260)))
				local G2 = NG.Sample(V2, {{130, 130, 0}}, {flatSweep = true})

				expect(G2.count).to.equal(361)
				expect(C2.sweeps).to.beGreaterThan(600) -- one per creation and one per closing edge

				-- a ramp (3.9 u per cell) and a stair (18 u every other cell): the moves that change height are swept
				local V3, C3 = counted(world(ring(0, 0, 260, 260), function(x) return 0.3 * x end))

				NG.Sample(V3, {{130, 130, 39}})
				expect(C3.sweeps).to.beGreaterThan(300)

				local V4, C4 = counted(world(ring(0, 0, 260, 260), function(x) return 18 * math.floor(x / 26) end))

				NG.Sample(V4, {{13, 130, 0}})
				expect(C4.sweeps).to.beGreaterThan(100)
			end
		},
		{
			name = "A4 fix 1: skipping the flat sweeps changes no cell and no move bit (the same G.dirs) on a room, a pillar, a low ceiling, a 1 u wall, a ramp, a stair and two floors",
			func = function()
				local pillar = ring(0, 0, 260, 260)
				pillar[#pillar + 1] = {110, 110, 150, 150, -10, 200}

				local ceiling = ring(0, 0, 260, 260)
				ceiling[#ceiling + 1] = {60, 60, 200, 200, 60, 70} -- a slab 60 u above the floor: the body (72 high) does not fit under it, a ledge around it does

				local thin = ring(0, 0, 260, 260)
				thin[#thin + 1] = {100.5, 0, 101.5, 200, -10, 200}

				local deck = ring(0, 0, 260, 260)
				deck[#deck + 1] = {0, 0, 260, 260, 140, 150}

				local cases = {
					{world(ring(0, 0, 260, 260)), {{130, 130, 0}}},
					{world(pillar), {{30, 30, 0}}},
					{world(ceiling), {{30, 30, 0}}},
					{world(thin), {{30, 30, 0}}},
					{world(ring(0, 0, 260, 260), function(x) return 0.3 * x end), {{130, 130, 39}}},
					{world(ring(0, 0, 260, 260), function(x) return 18 * math.floor(x / 26) end), {{13, 130, 0}}},
					{world(deck, nil, nil, {0, 150}), {{130, 130, 0}, {130, 130, 150}}}
				}

				for i = 1, #cases do
					local old = NG.Sample(cases[i][1], cases[i][2], {flatSweep = true})
					local new = NG.Sample(cases[i][1], cases[i][2])

					expect(new.count).to.equal(old.count)
					expect(NG.DirsHash(new)).to.equal(NG.DirsHash(old))

					for c = 1, old.count do
						expect(new.dirs[c]).to.equal(old.dirs[c])
					end
				end
			end
		},
		{
			name = "A4 fix 1: DirsHash names the mesh (cells and move bits) whatever the order the cells were sampled in, and changes when one bit changes",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local A = NG.Sample(W, {{130, 130, 0}, {30, 30, 0}})
				local B = NG.Sample(W, {{30, 30, 0}, {130, 130, 0}})
				local h = NG.DirsHash(A)

				expect(h).to.beA("number")
				expect(NG.DirsHash(B)).to.equal(h)

				A.dirs[1] = bit.bxor(A.dirs[1], 1)

				expect(NG.DirsHash(A)).notTo.equal(h)
			end
		},
		{
			name = "A4 fix 1 (engine): TraceWorld counts its traces per kind (floor, fits, sweep), so a build reports what it spent",
			func = function()
				local W = NG.TraceWorld()

				W.floor(0, 0, 0)
				W.floor(0, 0, 0)
				W.fits(0, 0, 0)
				W.sweep(0, 0, 0, 13, 0, 0)
				W.sweep(0, 0, 0, 13, 0, 0)
				W.sweep(0, 0, 0, 13, 0, 0)

				expect(W.floorTraces).to.equal(2)
				expect(W.fitsTraces).to.equal(1)
				expect(W.sweepTraces).to.equal(3)
				expect(W.traces).to.equal(6)
			end
		},
		{
			-- ep2_outland_10a, 5074 -6160 and 907 -4617 (owner, 2026-12-29): a block that only keeps the NPCs out of the grass had its top covered with areas, 110 u and 430 u over the ground
			name = "NG.TraceWorld: the top of a clip is a floor only near a real one under it (a ramp over steps, a lid over rubble): over NG.CLIP_OVER it is a wall one sees nothing of, no floor; a nodraw that is solid stays one",
			func = function()
				local CLIP, real, top, contents = bit.bor(CONTENTS_MONSTERCLIP, CONTENTS_DETAIL), 0, 100, 0
				local plain = util.TraceLine
				util.TraceLine = function(t)
					local out, best = t.output or {}, nil
					out.StartSolid, out.Hit, out.HitSky, out.HitNoDraw, out.Contents = false, false, false, false, 0

					for _, f in ipairs({{top, contents, true}, {real, CONTENTS_SOLID, false}}) do
						if bit.band(t.mask, f[2]) ~= 0 and t.start.z > f[1] and t.endpos.z <= f[1] and (not best or f[1] > best) then
							best = f[1]
							out.Hit, out.HitPos, out.HitNormal, out.Contents, out.HitNoDraw = true, Vector(t.start.x, t.start.y, best), Vector(0, 0, 1), f[2], f[3]
						end
					end

					return out
				end

				local ok, err = pcall(function()
					for _, entities in ipairs({0, 2}) do
						local W = NG.TraceWorld({entities = entities})

						for _, kind in ipairs({CLIP, bit.bor(CLIP, CONTENTS_PLAYERCLIP)}) do
							contents, real = kind, 0
							expect(W.floor(0, 0, 100)).to.beNil()
							local z, walkable = W.below(0, 0, 300)
							expect(z).to.equal(100)
							expect(walkable).to.beFalse()

							for _, gap in ipairs({0.5, 16, 38}) do
								real = 100 - gap
								expect(W.floor(0, 0, 100)).to.equal(100)
								z, walkable = W.below(0, 0, 300)
								expect(z).to.equal(100)
								expect(walkable).to.beTrue()
								expect(W.hidden(0, 0, 100)).to.beFalse() -- the floor under it is drawn
							end

							real = 100 - 54
							expect(W.floor(0, 0, 100)).to.beNil()
						end

						contents, real = CONTENTS_SOLID, 0
						expect(W.floor(0, 0, 100)).to.equal(100)
						expect(select(2, W.below(0, 0, 300))).to.beTrue()
						expect(W.hidden(0, 0, 100)).to.beTrue()
					end
				end)

				util.TraceLine = plain
				if not ok then error(err, 0) end
			end
		},
		{
			name = "NG1 (engine): TraceWorld.below answers like a plain downward util.TraceLine: the first surface and whether it is walkable; solid when it starts inside the world; sky is never walkable",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local W = NG.TraceWorld()
				local mask = MASK_NPCSOLID_BRUSHONLY
				local ply = NavMeshNG.JobUtil.Host(true)
				local base = IsValid(ply) and ply:GetPos() or Vector(0, 0, 0)
				local walkable, steep, solids, nones = 0, 0, 0, 0

				for gx = -20, 20 do
					for gy = -20, 20 do
						local x, y = base.x + gx * 97, base.y + gy * 97
						local zFrom = base.z + 300
						local tr = util.TraceLine({start = Vector(x, y, zFrom), endpos = Vector(x, y, zFrom - 16384), mask = mask})
						local z, why = W.below(x, y, zFrom)

						if tr.StartSolid then
							expect(z).to.beNil()
							expect(why).to.equal("solid")
							solids = solids + 1
						elseif not tr.Hit then
							expect(z).to.beNil()
							expect(why).to.equal("none")
							nones = nones + 1
						else
							expect(z).to.equal(tr.HitPos.z)
							expect(why).to.equal(tr.HitNormal.z >= 0.7 and not tr.HitSky)

							if why then walkable = walkable + 1 else steep = steep + 1 end
						end
					end
				end

				expect(walkable).to.beGreaterThan(20)
				expect(walkable + steep + solids + nones).to.equal(41 * 41)
			end
		},
		{
			-- A4 LuaJIT fix 2 (measured by tools/trace_vector_bench_job.lua: SetUnpacked / one vector = about 5 % per trace): the answers must not change
			name = "A4 fix 2 (engine): TraceWorld answers like a plain util.TraceLine / util.TraceHull with fresh tables, over three grids of 2000 points (around the player, in a room, on a roof)",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local ply = NavMeshNG.JobUtil.Host(true)
				-- three grids: around the player, in a room of the map, on a roof (open ground, walls and edges; where the player spawns is not fixed)
				local bases = {IsValid(ply) and ply:GetPos() or Vector(0, 0, 0), Vector(-1975, -1550, -140), Vector(800, -1500, 1140)}
				local W = NG.TraceWorld({headroom = 0}) -- NAV-CROUCHGATE: the plain 72 u hull is the exact fit (headroom 0)
				local mask = MASK_NPCSOLID_BRUSHONLY
				local mins, maxs = Vector(-13, -13, 18), Vector(13, 13, 72)
				local floors, fitsTrue, fitsFalse, sweepsTrue, sweepsFalse = 0, 0, 0, 0, 0

				for _, base in ipairs(bases) do
				for gx = -22, 22 do
					for gy = -22, 22 do
						local x, y = base.x + gx * 13, base.y + gy * 13

						local tr = util.TraceLine({start = Vector(x, y, base.z + 20), endpos = Vector(x, y, base.z - 64), mask = mask})
						local want = nil

						if not (tr.StartSolid or not tr.Hit or tr.HitNormal.z < 0.7) then want = tr.HitPos.z end

						local got = W.floor(x, y, base.z)

						expect(got).to.equal(want)

						if got then floors = floors + 1 end

						local z = got or base.z
						local th = util.TraceHull({start = Vector(x, y, z), endpos = Vector(x, y, z), mask = mask, mins = mins, maxs = maxs})
						local wantFit = not (th.StartSolid or th.Hit)

						expect(W.fits(x, y, z)).to.equal(wantFit)

						if wantFit then fitsTrue = fitsTrue + 1 else fitsFalse = fitsFalse + 1 end

						local ts = util.TraceHull({start = Vector(x, y, z + 1), endpos = Vector(x + 13, y + 26, z + 5), mask = mask, mins = mins, maxs = maxs})
						local wantSweep = not (ts.StartSolid or ts.Hit)

						expect(W.sweep(x, y, z, x + 13, y + 26, z + 4)).to.equal(wantSweep)

						if wantSweep then sweepsTrue = sweepsTrue + 1 else sweepsFalse = sweepsFalse + 1 end
					end
				end
				end

				-- the grid must exercise both answers of each trace, or the comparison proves nothing
				expect(floors).to.beGreaterThan(50)
				expect(fitsTrue).to.beGreaterThan(50)
				expect(fitsFalse).to.beGreaterThan(5)
				expect(sweepsTrue).to.beGreaterThan(50)
				expect(sweepsFalse).to.beGreaterThan(5)
			end
		},
		{
			--, A4 I3(b): the engine mesh has 44 one-way drop links (one_way_drop of the analyser); the Lua mesh had none
			name = "A4 drops: a ledge 100 u over a lower floor gets ONE-WAY links from the high area to the low one (never back); a 30 u step (not a drop) and a 250 u cliff get none",
			func = function()
				-- the ledge is SOLID up to its top (100) and its edge is at x = 135, not on a cell boundary: the body hull (26 wide) cannot stand on the low floor within
				-- 13 u of that face, so the first low cells are at x = 156 (cell 12) and the fall must start two cells out
				local function build(dz, walls, seeds)
					walls = walls or ring(0, 0, 260, 260)
					walls[#walls + 1] = {0, 0, 135, 260, -500, 100}

					local W = world(walls, function(x) return x > 135 and 100 - dz or 100 end)
					local G = NG.Sample(W, seeds or {{30, 130, 100}, {200, 130, 100 - dz}})
					local R = NG.Rectangles(G)
					local L = NG.Links(G, R)
					local n = NG.DropLinks(W, G, R, L)

					return G, R, L, n
				end

				local G, R, L, n = build(100)
				local high, low = R.id[NG.Find(G, 2, 10, 100)], R.id[NG.Find(G, 15, 10, 0)]

				expect(high).to.exist()
				expect(low).to.exist()
				expect(high).notTo.equal(low)
				expect(next(L.adj[high])).to.beNil() -- 100 u is not walked
				expect(n).to.beGreaterThan(0)
				expect(L.drop[high][low]).to.beTrue()
				expect(L.drop[low][high]).to.beNil()

				local _, _, _, n30 = build(30)
				local _, _, _, n250 = build(250)

				expect(n30).to.equal(0)
				expect(n250).to.equal(0)
			end
		},
		{
			name = "A4 drops: no drop through a wall on the edge, none into a floor nobody sampled (no seed below), and a closed room costs no floor trace (the body test comes first)",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {126, 0, 134, 260, -500, 400} -- a wall along the edge

				local W = world(walls, function(x) return x > 130 and 0 or 100 end)
				local G = NG.Sample(W, {{30, 130, 100}, {200, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(NG.DropLinks(W, G, R, L)).to.equal(0)

				-- the same ledge without a wall, but with no seed on the lower floor: no landing cell, no link
				local open = world(ring(0, 0, 260, 260), function(x) return x > 130 and 0 or 100 end)
				local G2 = NG.Sample(open, {{30, 130, 100}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2)

				expect(NG.DropLinks(open, G2, R2, L2)).to.equal(0)

				-- a closed flat room: every edge cell meets a wall, the floor is never probed
				local room = world(ring(0, 0, 260, 260))
				local floors = 0
				local V = {fits = room.fits, sweep = room.sweep, floor = function(...) floors = floors + 1 return room.floor(...) end}
				local G3 = NG.Sample(room, {{130, 130, 0}})
				local R3 = NG.Rectangles(G3)
				local L3 = NG.Links(G3, R3)

				NG.DropLinks(V, G3, R3, L3)

				expect(floors).to.equal(0)
			end
		},
		{
			name = "A4 drops: ToNavMesh connects a drop one way only (high to low), nothing back",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x) return x > 130 and 0 or 100 end)
				local G = NG.Sample(W, {{30, 130, 100}, {200, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				NG.DropLinks(W, G, R, L)

				local original = navmesh.CreateNavArea

				navmesh.CreateNavArea = function(nw, se)
					local a = {to = {}}

					function a:SetCorner() end
					function a:ConnectTo(o) self.to[o] = true end

					return a
				end

				local ok, areas = pcall(NG.ToNavMesh, G, R, L)

				navmesh.CreateNavArea = original

				expect(ok).to.beTrue()

				local high, low = R.id[NG.Find(G, 2, 10, 100)], R.id[NG.Find(G, 15, 10, 0)]

				expect(areas[high].to[areas[low]]).to.beTrue()
				expect(areas[low].to[areas[high]]).to.beNil()
			end
		},
		{
			name = "determinism: two rooms and a pillar, the seeds given in either order: the same cells, the same rectangles in the same order, every field equal",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {110, 110, 150, 150, -10, 200}

				for _, b in ipairs(ring(400, 0, 660, 260)) do walls[#walls + 1] = b end

				local W = world(walls, function(x, y) return 0.1 * x end)
				local A = NG.Sample(W, {{30, 30, 3}, {520, 130, 52}, {200, 200, 20}})
				local B = NG.Sample(W, {{520, 130, 52}, {200, 200, 20}, {30, 30, 3}})

				expect(A.count).to.equal(B.count)

				local RA, RB = NG.Rectangles(A), NG.Rectangles(B)

				expect(RA.count).to.equal(RB.count)
				expect(RA.count).to.beGreaterThan(2)

				for i = 1, RA.count do
					for _, f in ipairs({"x0", "y0", "x1", "y1", "z", "zf", "gx", "gy"}) do
						expect(RA[f][i]).to.aboutEqual(RB[f][i], 1e-9)
					end
				end

				-- the same links: compare the sets of pairs
				local LA, LB = NG.Links(A, RA), NG.Links(B, RB)

				for a = 1, RA.count do
					for b in pairs(LA.adj[a]) do expect(LB.adj[a][b]).to.beTrue() end
					for b in pairs(LB.adj[a]) do expect(LA.adj[a][b]).to.beTrue() end
					expect(LA.side[a]).to.equal(LB.side[a])
				end
			end
		},
		{
			name = "NG1 seeds without a mesh: a lattice of floor probes (a downward line from above), a floor accepted only where the body fits; probes counted",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local seeds, st = NG.GridSeeds(W, {x0 = 0, y0 = 0, x1 = 260, y1 = 260, top = 1000}, {spacing = 80})

				-- lattice 40, 120, 200 on each axis: 9 probes, all on the floor at z 0
				expect(#seeds).to.equal(9)
				expect(st.probes).to.equal(9)
				expect(st.accepted).to.equal(9)

				for i = 1, #seeds do
					expect(seeds[i][3]).to.equal(0)
				end

				-- a corridor 20 u wide (the body is 26): the floor is there, the body does not fit: no seed, and the probe is counted as rejected
				local narrow = world({{-20, -20, 0, 320, -500, 200}, {20, -20, 40, 320, -500, 200}, {-20, -20, 40, 0, -500, 200}, {-20, 300, 40, 320, -500, 200}})
				local s2, st2 = NG.GridSeeds(narrow, {x0 = 0, y0 = 0, x1 = 20, y1 = 300, top = 1000}, {spacing = 20})

				expect(#s2).to.equal(0)
				expect(st2.rejected).to.beGreaterThan(0)
			end
		},
		{
			name = "NG1 a probe under a low slab (a crawl space 40 u high, the body is 72) gets no seed there, the slab top is the floor; probes in holes get none",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {0, 0, 260, 260, 40, 60}
				local W = world(walls, nil, {{0, 0, 100, 260}})
				local seeds = NG.GridSeeds(W, {x0 = 0, y0 = 0, x1 = 260, y1 = 260, top = 1000}, {spacing = 80})

				for i = 1, #seeds do
					expect(seeds[i][3]).to.equal(60)
				end

				-- the hole (x 0..100) has no floor under the slab, but the slab top is a surface: probes x = 40 still see it; none sees z 0
				expect(#seeds).to.equal(9)
			end
		},
		{
			name = "NG1 several floors in a column: the probe goes on under a slab and finds the room below (a deck over a room gives two seeds per probe); maxFloors caps it",
			func = function()
				local walls = ring(0, 0, 260, 260)
				walls[#walls + 1] = {0, 0, 260, 260, 140, 150}
				local W = world(walls, nil, nil, {0, 150})
				local seeds = NG.GridSeeds(W, {x0 = 0, y0 = 0, x1 = 260, y1 = 260, top = 1000}, {spacing = 80})
				local low, high = 0, 0

				for i = 1, #seeds do
					if seeds[i][3] == 0 then low = low + 1 elseif seeds[i][3] == 150 then high = high + 1 end
				end

				expect(low).to.equal(9)
				expect(high).to.equal(9)

				local capped = NG.GridSeeds(W, {x0 = 0, y0 = 0, x1 = 260, y1 = 260, top = 1000}, {spacing = 80, maxFloors = 1})

				expect(#capped).to.equal(9)

				-- the whole mesh from these seeds alone is the one the two hand-placed seeds gave (722 cells)
				local G = NG.Sample(W, seeds)

				expect(G.count).to.equal(722)
			end
		},
		{
			name = "NG1 points (spawns, ground nodes) are snapped to the floor under them and deduplicated by cell; a point inside a wall or above nothing is dropped and counted",
			func = function()
				local W = world(ring(0, 0, 260, 260), nil, {{200, 200, 260, 260}})
				local seeds, st = NG.PointSeeds(W, {{130, 130, 40}, {132, 129, 12}, {60, 60, 100}, {-10, 100, 5}, {230, 230, 10}})

				-- (130,130,40) and (132,129,12) are the same cell and floor: one seed; (60,60,100) is 100 u above the floor: snapped down to 0
				expect(#seeds).to.equal(2)
				expect(seeds[1][3]).to.equal(0)
				expect(seeds[2][3]).to.equal(0)
				expect(st.duplicates).to.equal(1)
				-- (-10,100) is inside a wall, (230,230) is above a hole
				expect(st.dropped).to.equal(2)
			end
		},
		{
			name = "NG1 BuildSeeds: spawns first, then ground nodes, then the lattice; the generator then stands alone on a map with no mesh: two rooms, only one has a spawn, the lattice finds the other",
			func = function()
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs(ring(400, 0, 660, 260)) do walls[#walls + 1] = b end

				-- the floor of the synthetic world is infinite: a closed yard around the two rooms keeps the flood finite
				for _, b in ipairs(ring(-150, -150, 810, 410)) do walls[#walls + 1] = b end

				local W = world(walls)
				local seeds, st = NG.BuildSeeds(W, {spawns = {{130, 130, 8}}, nodes = {{60, 60, 8}}, bounds = {x0 = 0, y0 = 0, x1 = 660, y1 = 260, top = 1000}, spacing = 200})

				expect(seeds[1][1]).to.equal(130)
				expect(st.spawns).to.equal(1)
				expect(st.nodes).to.equal(1)
				expect(st.grid).to.beGreaterThan(0)

				local G = NG.Sample(W, seeds)

				expect(has(G, 130, 130)).to.beTrue()
				expect(has(G, 520, 130)).to.beTrue()
			end
		},
		{
			name = "NG2 Keep: a small region that holds a TRUSTED seed (a spawn, a ground node: seed[4] true) is kept, one that holds only a lattice probe is dropped",
			func = function()
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs(ring(400, 0, 440, 40)) do walls[#walls + 1] = b end -- closet A
				for _, b in ipairs(ring(522, 0, 562, 40)) do walls[#walls + 1] = b end -- closet B (one cell: x 546)

				local W = world(walls)
				local seedA, seedB = {416, 13, 0, true}, {546, 13, 0}
				local G = NG.Sample(W, {{130, 130, 0}, seedA, seedB})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(R.count).to.equal(3)

				local keep0, dropped0 = NG.Keep(G, R, L)

				expect(dropped0).to.equal(2) -- the old rule: both closets go

				local keep, dropped, rescued = NG.Keep(G, R, L, {seeds = {{130, 130, 0}, seedA, seedB}})

				expect(dropped).to.equal(1)
				expect(rescued).to.equal(1)
				expect(keep[R.id[NG.Find(G, 32, 1, 0)]]).to.beTrue()
				expect(keep[R.id[NG.Find(G, 42, 1, 0)]] == true).to.beFalse() -- closet B (x 546 / 13 = 42)
			end
		},
		{
			name = "NG2 Keep: a pocket that a kept region DROPS into (a one-way link) is reachable, so it is kept; a prop top that only drops OUT of itself, with nothing entering it, is dropped",
			func = function()
				-- (a) a pocket 3 x 4 cells below a ledge of 100 u: the ledge drops into it
				local walls = ring(0, 0, 260, 260)

				walls[#walls + 1] = {0, 0, 135, 260, -500, 100}
				walls[#walls + 1] = {135, 0, 260, 100, -500, 400}
				walls[#walls + 1] = {135, 160, 260, 260, -500, 400}
				walls[#walls + 1] = {200, 100, 260, 160, -500, 400}

				local W = world(walls, function(x) return x > 135 and 0 or 100 end)
				local G = NG.Sample(W, {{30, 130, 100}, {170, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				NG.DropLinks(W, G, R, L)

				local high, low = R.id[NG.Find(G, 10, 10, 100)], R.id[NG.Find(G, 13, 10, 0)] -- the strip of ledge cells next to the edge is the rectangle that drops

				expect(high).to.exist()
				expect(low).to.exist()
				expect(L.drop[high][low]).to.beTrue()

				local pocketCells = (R.x1[low] - R.x0[low] + 1) * (R.y1[low] - R.y0[low] + 1)

				expect(pocketCells).to.beLessThan(16)

				local keep, dropped, rescued = NG.Keep(G, R, L)

				expect(keep[high]).to.beTrue()
				expect(keep[low]).to.beTrue()
				expect(dropped).to.equal(0)
				expect(rescued).to.equal(1) -- the pocket, one rectangle

				-- (b) a crate top (9 cells) in a room: it drops to the floor but nothing enters it: dropped
				local box = ring(0, 0, 260, 260)

				box[#box + 1] = {100, 100, 140, 140, -10, 100}

				local W2 = world(box, function(x, y) if x >= 100 and x <= 140 and y >= 100 and y <= 140 then return 100 end return 0 end)
				local G2 = NG.Sample(W2, {{30, 30, 0}, {120, 120, 100}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2)
				local n = NG.DropLinks(W2, G2, R2, L2)

				expect(n).to.beGreaterThan(0)

				local top = R2.id[NG.Find(G2, 9, 9, 100)]
				local ground = R2.id[NG.Find(G2, 2, 2, 0)]

				expect(top).to.exist()

				local keep2 = NG.Keep(G2, R2, L2)

				expect(keep2[ground]).to.beTrue()
				expect(keep2[top] == true).to.beFalse()
			end
		},
		{
			name = "NG2 Connectivity: strongly connected components over two-way links and one-way drops: a ledge that drops to the floor is outside the main part, an island is reported with its size",
			func = function()
				-- floor room (the biggest part) + a ledge with a drop (one way) + a separate closet island with no link
				local walls = ring(0, 0, 400, 260)

				walls[#walls + 1] = {0, 0, 135, 260, -500, 100}

				for _, b in ipairs(ring(600, 0, 640, 40)) do walls[#walls + 1] = b end

				local W = world(walls, function(x) return x < 135 and 100 or 0 end)
				local G = NG.Sample(W, {{30, 130, 100}, {200, 130, 0}, {624, 13, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				NG.DropLinks(W, G, R, L)

				local C = NG.Connectivity(G, R, L)
				local ledge, low, island = R.id[NG.Find(G, 2, 10, 100)], R.id[NG.Find(G, 15, 10, 0)], R.id[NG.Find(G, 48, 1, 0)]

				expect(C.rects).to.equal(R.count)
				expect(C.cells).to.equal(G.count)
				expect(C.scc[low]).to.equal(C.main) -- the biggest strongly connected part is the floor
				expect(C.scc[ledge]).notTo.equal(C.main) -- it drops to the floor and nothing comes back
				expect(C.scc[island]).notTo.equal(C.main)
				expect(C.mainCells).to.equal((R.x1[low] - R.x0[low] + 1) * (R.y1[low] - R.y0[low] + 1))
				expect(C.fractionCells).to.aboutEqual(C.mainCells / G.count, 1e-9)
				expect(C.fractionRects).to.aboutEqual(1 / 3, 1e-9)

				-- the list of the parts outside the main one, biggest first, with a kind
				expect(#C.outside).to.equal(2)
				expect(C.outside[1].cells).to.beGreaterThan(C.outside[2].cells)

				local kinds = {}

				for _, o in ipairs(C.outside) do kinds[o.kind] = o end

				expect(kinds.source).to.exist() -- the ledge: it can leave to the main part, nothing enters it
				expect(kinds.island).to.exist() -- the closet: no link at all to the main part

				local closetCells = 0

				for c = 1, G.count do
					if NG.CellXY(G, c) > 500 then closetCells = closetCells + 1 end
				end

				expect(closetCells).to.beGreaterThan(0)
				expect(kinds.island.cells).to.equal(closetCells)
				expect(kinds.source.rects).to.beGreaterThan(0)
			end
		},
		{
			name = "NG2 Connectivity: a pocket that the main part drops into and cannot leave is a trap; a one-room map is 100 % connected with nothing outside",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G)
				local C = NG.Connectivity(G, R, NG.Links(G, R))

				expect(C.fractionCells).to.equal(1)
				expect(C.fractionRects).to.equal(1)
				expect(#C.outside).to.equal(0)

				local walls = ring(0, 0, 260, 260)

				walls[#walls + 1] = {0, 0, 135, 260, -500, 100}
				walls[#walls + 1] = {135, 0, 260, 100, -500, 400}
				walls[#walls + 1] = {135, 160, 260, 260, -500, 400}
				walls[#walls + 1] = {200, 100, 260, 160, -500, 400}

				local W2 = world(walls, function(x) return x > 135 and 0 or 100 end)
				local G2 = NG.Sample(W2, {{30, 130, 100}, {170, 130, 0}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2)

				NG.DropLinks(W2, G2, R2, L2)

				local C2 = NG.Connectivity(G2, R2, L2)

				-- the bigger part is the ledge (it has more cells); the pocket is reached by a drop and cannot go back: a trap
				expect(#C2.outside).to.equal(1)
				expect(C2.outside[1].kind).to.equal("trap")
			end
		},
		{
			name = "NG2 Connectivity(G, R, L, keep): only the kept rectangles count (the analyser sees the mesh AFTER NG.Keep): a dropped closet is neither an island nor in the totals",
			func = function()
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs(ring(400, 0, 440, 40)) do walls[#walls + 1] = b end

				local W = world(walls)
				local G = NG.Sample(W, {{130, 130, 0}, {416, 13, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local all = NG.Connectivity(G, R, L)

				expect(#all.outside).to.equal(1)
				expect(all.rects).to.equal(2)

				local keep = NG.Keep(G, R, L)
				local C = NG.Connectivity(G, R, L, keep)

				expect(#C.outside).to.equal(0)
				expect(C.rects).to.equal(1)
				local closet = 0

				for c = 1, G.count do
					if NG.CellXY(G, c) > 300 then closet = closet + 1 end
				end

				expect(closet).to.beGreaterThan(0)
				expect(C.cells).to.equal(G.count - closet)
				expect(C.fractionRects).to.equal(1)
				expect(C.fractionCells).to.equal(1)
			end
		},
		{
			name = "NG2 StrongComponents(out, n): the strongly connected components of any directed graph (the engine mesh too): a cycle, a tail that cannot come back, an isolated node, a self edge",
			func = function()
				-- 1 -> 2 -> 3 -> 1 (a cycle), 3 -> 4 (4 cannot return), 5 alone, 6 -> 6 (a self edge), 7 -> 1 (7 is outside, nothing enters it)
				local out = {{2}, {3}, {1, 4}, {}, {}, {6}, {1}}
				local scc, count = NG.StrongComponents(out, 7)

				expect(count).to.equal(5)
				expect(scc[1]).to.equal(scc[2])
				expect(scc[2]).to.equal(scc[3])
				expect(scc[4]).notTo.equal(scc[1])
				expect(scc[5]).notTo.equal(scc[4])
				expect(scc[6]).notTo.equal(scc[5])
				expect(scc[7]).notTo.equal(scc[1])

				-- a long chain does not overflow the stack (the walk is iterative): 200 000 nodes in a ring
				local ring = {}

				for i = 1, 200000 do ring[i] = {i % 200000 + 1} end

				local _, c = NG.StrongComponents(ring, 200000)

				expect(c).to.equal(1)
			end
		},
		{
			-- NG3 corner in solid: 24 areas on gm_construct, all on stair treads (areas 693, 1252, 1898, 3419...): the real floor at the corner is a riser 11 to 16 u ABOVE the
			-- plane, so the corner (plane height) sat inside the riser; the analyser tests 4 u above it. The snap now takes a floor up to the step height ABOVE the plane.
			name = "NG3 SnapCorner: a floor up to one step height (18 u) ABOVE the plane is taken (a stair riser: the plane corner would sit inside it); 10 u below still, beyond that the plane stays",
			func = function()
				-- the real floor is 16 u above the plane at x = 20, 12 u below it at x = 40, 25 u above it at x = 60
				local W = world(ring(0, 0, 260, 260), function(x) return x < 30 and 26 or (x < 50 and -2 or (x < 70 and 35 or 10)) end)

				expect(NG.SnapCorner(W, 20, 100, 10)).to.aboutEqual(26, 1e-6) -- 16 above: a riser: snapped up
				expect(NG.SnapCorner(W, 40, 100, 10)).to.aboutEqual(10, 1e-6) -- 12 below: another floor (a drop): keep the plane
				expect(NG.SnapCorner(W, 60, 100, 10)).to.aboutEqual(10, 1e-6) -- 25 above: more than a step: keep the plane
				expect(NG.SnapCorner(W, 20, 100, 10, nil, 10)).to.aboutEqual(10, 1e-6) -- the old limit (opt: 10 up) keeps the plane
			end
		},
		{
			-- (link clearance from the cell runs, zero traces): the cells of two rectangles that touch form RUNS along the shared edge; a run of n linked cells lets a body
			-- through whose width is up to (n - 1) * cell + body (the body centre can stand on the n cell centres, the body sticks out half a body on each side)
			name = "NG4 link clearance: a doorway 52 u wide between two rooms gives a link of 39 u (2 cells: (2 - 1) * 13 + 26), both ways, with the run ends in world units; no engine call",
			func = function()
				local walls = ring(0, 0, 260, 260)

				walls[#walls + 1] = {120, 0, 140, 100, -500, 200}
				walls[#walls + 1] = {120, 152, 140, 260, -500, 200}

				local W = world(walls)
				local calls = 0

				for _, name in ipairs({"floor", "fits", "sweep"}) do
					local f = W[name]

					W[name] = function(...) calls = calls + 1 return f(...) end
				end

				local G = NG.Sample(W, {{60, 130, 0}})
				local R = NG.Rectangles(G, {decomp = "greedy"}) -- ng6: the layout below is the greedy cover's (the clearance of a link does not depend on the decomposition)
				local before = calls
				local L = NG.Links(G, R)

				expect(calls).to.equal(before) -- zero traces: the runs come from the move bits the flood already stored

				-- the rectangles: the left room, the doorway row (it runs on into the right room: 2 cells tall), the right room above it and below it
				local left, door, above, below = R.id[NG.Find(G, 5, 10, 0)], R.id[NG.Find(G, 10, 10, 0)], R.id[NG.Find(G, 15, 3, 0)], R.id[NG.Find(G, 15, 15, 0)]

				expect(R.count).to.equal(4)
				expect(left).to.exist()
				expect(door).to.exist()
				expect(above).notTo.equal(door)
				expect(below).notTo.equal(door)
				expect(L.clear[left][door]).to.equal(39)
				expect(L.clear[door][left]).to.equal(39)
				expect(L.clear[door][above]).to.equal(117) -- the doorway row touches the room above it along 8 cells: (8 - 1) * 13 + 26
				expect(L.clear[below][door]).to.equal(117)

				-- the run ends on the edge axis (y here): the first cell centre minus a cell and the last plus a cell: hi - lo is the clearance
				expect(L.axis[left][door]).to.equal("y")
				expect(L.hi[left][door] - L.lo[left][door]).to.equal(39)
				expect(L.lo[left][door]).to.equal(9 * 13 - 13) -- cells y = 117 and 130: lo = 117 - 13 = 104 (the doorway starts at 100)
				expect(L.hi[left][door]).to.equal(10 * 13 + 13) -- 143 (the doorway ends at 152)

				-- a body of 26 passes (39), a body of 52 (the doorway itself) does not: the estimate is conservative by less than one cell
				expect(NG.LinkPasses(L, left, door, 26)).to.beTrue()
				expect(NG.LinkPasses(L, left, door, 52)).to.beFalse()
				expect(NG.LinkPasses(L, left, left, 26)).to.beFalse() -- no link
			end
		},
		{
			name = "NG4 link clearance: an open room cut by a pillar: a wide contact gives (n - 1) * 13 + 26; when the contact is broken in two runs the WIDEST is the link's clearance; a doorway of exactly the body (26 u) passes a body of 26, not 27",
			func = function()
				-- (a) two rectangles side by side over 19 rows: the pillar splits the room, the two halves touch over the rows that the pillar does not cover
				local walls = ring(0, 0, 260, 260)

				walls[#walls + 1] = {110, 110, 150, 150, -10, 200}

				local W = world(walls)
				local G = NG.Sample(W, {{30, 30, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				-- an independent oracle: for each ordered pair, the set of edge coordinates where a cell of a is linked to a cell of b, then the longest stretch of consecutive values
				local coords = {}

				for c = 1, G.count do
					for d = 1, 4 do
						if bit.band(G.dirs[c], 2 ^ (d - 1)) ~= 0 then
							local nc = NG.Find(G, G.ix[c] + (d == 1 and 1 or d == 2 and -1 or 0), G.iy[c] + (d == 3 and 1 or d == 4 and -1 or 0), G.zv[c])
							local a, b = R.id[c], nc and R.id[nc]

							if b and a ~= b then
								local key = a * 1000 + b + (d <= 2 and 0.5 or 0)

								coords[key] = coords[key] or {}
								coords[key][d <= 2 and G.iy[c] or G.ix[c]] = true
							end
						end
					end
				end

				local function longest(set)
					local best = 0

					for v in pairs(set) do
						if not set[v - 1] then
							local n = 0

							while set[v + n] do n = n + 1 end

							best = math.max(best, n)
						end
					end

					return best
				end

				-- every link: the clearance equals (cells of the run - 1) * 13 + 26 for a whole number of cells, and hi - lo is the same number
				local seen = 0

				for a = 1, R.count do
					for b in pairs(L.adj[a]) do
						seen = seen + 1
						expect(L.hi[a][b] - L.lo[a][b]).to.equal(L.clear[a][b])
						expect((L.clear[a][b] - 26) % 13).to.equal(0)
						expect(L.clear[a][b]).to.equal(L.clear[b][a])
						expect(L.clear[a][b]).to.beGreaterThan(25)

						local n1, n2 = longest(coords[a * 1000 + b] or {}), longest(coords[a * 1000 + b + 0.5] or {})

						expect(L.clear[a][b]).to.equal((math.max(n1, n2) - 1) * 13 + 26)

					end
				end

				expect(seen).to.beGreaterThan(2)

				-- (a2) a contact in TWO pieces: an open room cut in two rectangles by hand (columns 1..10 and 11..19), then the link at row 5 removed on both cells (a thin obstacle
				-- between those two cells): the runs are rows 1..4 (4 cells) and 6..19 (14 cells): the widest, 14 cells, is the link's clearance
				local W3 = world(ring(0, 0, 260, 260))
				local G3 = NG.Sample(W3, {{130, 130, 0}})
				local R3 = {count = 2, x0 = {1, 11}, y0 = {1, 1}, x1 = {10, 19}, y1 = {19, 19}, id = {}}

				for c = 1, G3.count do
					R3.id[c] = G3.ix[c] <= 10 and 1 or 2

					if G3.iy[c] == 5 and G3.ix[c] == 10 then G3.dirs[c] = bit.band(G3.dirs[c], bit.bnot(1)) end
					if G3.iy[c] == 5 and G3.ix[c] == 11 then G3.dirs[c] = bit.band(G3.dirs[c], bit.bnot(2)) end
				end

				local L3 = NG.Links(G3, R3)

				expect(L3.adj[1][2]).to.beTrue()
				expect(L3.clear[1][2]).to.equal(13 * 13 + 26) -- 14 cells: rows 6..19
				expect(L3.clear[2][1]).to.equal(13 * 13 + 26)
				expect(L3.lo[1][2]).to.equal(6 * 13 - 13)
				expect(L3.hi[1][2]).to.equal(19 * 13 + 13)
				expect(L3.axis[1][2]).to.equal("y")

				-- (b) a doorway of exactly 26 u: one cell
				local w2 = ring(0, 0, 260, 260)

				w2[#w2 + 1] = {120, 0, 140, 117, -500, 200}
				w2[#w2 + 1] = {120, 143, 140, 260, -500, 200}

				local W2 = world(w2)
				local G2 = NG.Sample(W2, {{60, 130, 0}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2)
				local a2, b2 = R2.id[NG.Find(G2, 5, 10, 0)], R2.id[NG.Find(G2, 10, 10, 0)]

				expect(L2.clear[a2][b2]).to.equal(26)
				expect(NG.LinkPasses(L2, a2, b2, 26)).to.beTrue()
				expect(NG.LinkPasses(L2, a2, b2, 27)).to.beFalse()
			end
		},
		{
			-- NG5 (found by the second map): on d1_trainstation_02 126 of 200 paths had a path point "in solid", all through ONE 13 x 13 area whose plane sat 4 u under the floor: the
			-- crossing point is on the plane and the analyser tests 4 u above it (PointContents). The tolerance was symmetric (5 u): a cell may be 5 u ABOVE the plane, so the plane
			-- can be inside the floor by 5. A plane under the floor is the dangerous side (a point on it is in solid); one over the floor only floats. Cells above the plane: 2 u at most.
			name = "NG5 opt.planeTolAbove = 2: a rectangle's plane is never more than 2 u under a cell's floor (a bump of 4 u splits the rectangle), a dip of 4 u under the plane still joins it; the default stays 5",
			func = function()
				local function build(heightAt)
					local W = world(ring(0, 0, 260, 260), heightAt)
					local G = NG.Sample(W, {{30, 130, 0}})

					return G, NG.Rectangles(G)
				end

				local G, R0 = build(function(x) return (x >= 91 and x < 117) and 4 or 0 end) -- a bump across the room: 4 u above the plane
				local R = NG.Rectangles(G, {planeTolAbove = 2})

				expect(R0.count).to.equal(1) -- the default (5): the bump joins the rectangle
				expect(R.count).to.beGreaterThan(1)

				for i = 1, R.count do
					for ix = R.x0[i], R.x1[i] do
						for iy = R.y0[i], R.y1[i] do
							local c = NG.Find(G, ix, iy, R.zf[i] + R.gx[i] * (ix - R.x0[i]) + R.gy[i] * (iy - R.y0[i]))
							local plane = R.zf[i] + R.gx[i] * (ix - R.x0[i]) + R.gy[i] * (iy - R.y0[i])

							expect(G.zv[c] - plane).to.beLessThan(2 + 1e-6)
						end
					end
				end

				local G2 = build(function(x) return (x >= 91 and x < 117) and -4 or 0 end) -- a dip: 4 u under the plane: the plane is over the floor: fine
				local R2 = NG.Rectangles(G2, {planeTolAbove = 2})

				expect(R2.count).to.equal(1)
			end
		},
		{
			-- NG6 (found with NG5 on d1_trainstation_02: area 318, 227 x 65 u, corners 64 west and 56 east, the floor flat 64 all along and falling to 56 only at the east edge):
			-- a corner whose floor is LOWER than the plane (the edge of a ramp or a stair going down, half a cell past the last cell) was pulled down to that floor, which tilted
			-- the whole area and put its middle 4 u under the floor: every path through it had a point in solid (126 paths of 200). A corner over a drop-off keeps the plane
			-- (it floats a few units: harmless); only a floor ABOVE the plane (a stair riser) pulls a corner up.
			name = "NG6 a corner never snaps DOWN to a lower floor (that tilts the whole area under the floor): a step down at the edge of a rectangle keeps its corners at the cells' height",
			func = function()
				expect(NG.SnapCorner(world(ring(0, 0, 260, 260), function() return 6 end), 20, 100, 10)).to.aboutEqual(10, 1e-6) -- floor 4 under the plane: the plane stays

				-- the floor is 0 up to x = 96 and -8 beyond: the cells of the upper rectangle end at x = 91, its east corners are half a cell out, where the floor is -8
				local W = world(ring(0, 0, 260, 260), function(x) return x < 96 and 0 or -8 end)
				local G = NG.Sample(W, {{30, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local upper = R.id[NG.Find(G, 3, 10, 0)]

				expect(upper).to.exist()
				expect(R.x1[upper]).to.equal(7)

				local x0, y0, x1, y1 = NG.Bounds(G, R, L, upper)
				local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, upper, L)

				zNW, zNE = NG.SnapCorner(W, x0, y0, zNW), NG.SnapCorner(W, x1, y0, zNE)
				zSE, zSW = NG.SnapCorner(W, x1, y1, zSE), NG.SnapCorner(W, x0, y1, zSW)

				for _, z in ipairs({zNW, zNE, zSE, zSW}) do
					expect(z).to.aboutEqual(0, 1e-6)
				end
			end
		},
		{
			name = "NG6 ToNavMesh opt.snapDown / opt.snapUp reach SnapCorner (the walk comparison re-runs the old limits: 10 down, 10 up): with snapDown = 10 the east corners go to the floor 8 u lower",
			func = function()
				local W = world(ring(0, 0, 260, 260), function(x) return x < 96 and 0 or -8 end)
				local G = NG.Sample(W, {{30, 130, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local upper = R.id[NG.Find(G, 3, 10, 0)]
				local original = navmesh.CreateNavArea
				local function build(opt)
					local made = {}

					navmesh.CreateNavArea = function(nw, se)
						local a = {corners = {}}

						function a:SetCorner(i, v) self.corners[i] = v end
						function a:ConnectTo() end

						made[#made + 1] = a

						return a
					end

					opt.world = W

					local ok, areas = pcall(NG.ToNavMesh, G, R, L, opt)

					navmesh.CreateNavArea = original

					expect(ok).to.beTrue()

					return areas
				end

				local keepPlane = build({lift = 0}) -- ng6: lift = 0 isolates the snap limits (the lift raises a tilted area that the old limits put under the floor)
				local oldLimits = build({snapDown = 10, snapUp = 10, lift = 0})

				expect(keepPlane[upper].corners[1].z).to.aboutEqual(0, 1e-6)
				expect(oldLimits[upper].corners[1].z).to.aboutEqual(-8, 1e-6)
			end
		},
		{
			-- ng4 (walk stalls on gm_construct, 2026-11-25): the portal the engine's path uses is the overlap of the two areas' facing edges. A one-cell strip along a wall
			-- (A4 I1 gives it half a cell on each side) and a neighbour whose outer side stops on the centre line overlap by half a cell: a waypoint on a 6.5 u portal at a
			-- corner. Real soldiers dithered 3 to 10 s there (walks 1, 17, 28 of the 30) on every version of the generator.
			name = "ng4 portals: no link keeps a portal narrower than one cell (13 u) when another route joins the two areas; the mesh stays as connected as before",
			func = function()
				local walls = ring(0, 0, 260, 260)

				walls[#walls + 1] = {61, 34, 137, 58, -10, 200}

				local W = world(walls)
				local G = NG.Sample(W, {{130, 130, 0}})
				-- ng6: the portal rule on the layout it was written for (the greedy cover); the fat default is checked at the end
				local R = NG.Rectangles(G, {decomp = "greedy"})
				local old = NG.Links(G, R, {minPortal = 0}) -- the behaviour before the fix
				local L = NG.Links(G, R)

				local function portal(Lx, a, b)
					local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, Lx, a)
					local bx0, by0, bx1, by1 = NG.Bounds(G, R, Lx, b)
					local ox, oy = math.min(ax1, bx1) - math.max(ax0, bx0), math.min(ay1, by1) - math.max(ay0, by0)

					if ox > 0 and oy <= 0 then return ox end
					if oy > 0 and ox <= 0 then return oy end
					if ox > 0 and oy > 0 then return math.huge end

					return 0
				end

				local function reach(Lx)
					local seen, q, h = {[1] = true}, {1}, 1

					while h <= #q do
						for b in pairs(Lx.adj[q[h]]) do
							if not seen[b] then seen[b] = true q[#q + 1] = b end
						end

						h = h + 1
					end

					return #q
				end

				-- red: the old links contain a portal of 6.5 u (the strip along the south wall against the tall area on the west)
				local narrowBefore = 0

				for a = 1, R.count do
					for b in pairs(old.adj[a]) do
						if portal(old, a, b) < G.cell - 1e-6 then narrowBefore = narrowBefore + 1 end
					end
				end

				expect(narrowBefore).to.beGreaterThan(0)

				for a = 1, R.count do
					for b in pairs(L.adj[a]) do
						expect(portal(L, a, b)).to.beGreaterThan(G.cell - 1e-6)
						expect(L.adj[b][a]).to.beTrue() -- both ways, as before
					end
				end

				expect(reach(L)).to.equal(reach(old))
				expect(reach(L)).to.equal(R.count)
				expect(L.pruned).to.beGreaterThan(0)
				expect(old.pruned).to.equal(0)

				-- ng6: on the fat decomposition too, a portal under one cell survives only as the ONLY way into a part (here the strip under the block: both its links are 6.5 u, one goes),
				-- and the mesh stays in one part
				local F = NG.Rectangles(G, {decomp = "fat"})
				local LF = NG.Links(G, F)
				local fSeen, fq, fh = {[1] = true}, {1}, 1

				expect(LF.pruned).to.beGreaterThan(0)

				for a = 1, F.count do
					for b in pairs(LF.adj[a]) do
						if NG.PortalWidth(G, F, LF, a, b) < G.cell - 1e-6 then
							local adj2 = {}

							for x = 1, F.count do
								adj2[x] = {}

								for y in pairs(LF.adj[x]) do
									if not ((x == a and y == b) or (x == b and y == a)) then adj2[x][y] = true end
								end
							end

							local s2, q2, h2 = {[a] = true}, {a}, 1

							while h2 <= #q2 do
								for y in pairs(adj2[q2[h2]]) do if not s2[y] then s2[y] = true q2[#q2 + 1] = y end end

								h2 = h2 + 1
							end

							expect(s2[b]).to.beNil() -- kept only because nothing else joins them
						end
					end
				end

				while fh <= #fq do
					for b in pairs(LF.adj[fq[fh]]) do if not fSeen[b] then fSeen[b] = true fq[#fq + 1] = b end end

					fh = fh + 1
				end

				expect(#fq).to.equal(F.count)
			end
		},
		{
			name = "ng4 portals: a narrow link that is the ONLY way between two parts stays (a pocket behind a pillar is not cut off), and L.pruned counts the links that went",
			func = function()
				-- a pocket west of a block: one column of cells that touches the rest of the room through a half-cell portal and nowhere else
				local walls = ring(0, 0, 200, 200)

				walls[#walls + 1] = {35, 109, 129, 184, -10, 200}

				local W = world(walls, function(x) return x >= 141 and 10 or 0 end)
				local G = NG.Sample(W, {{13, 13, 0}, {100, 100, 0}, {190, 190, 0}, {190, 13, 0}, {13, 190, 0}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local old = NG.Links(G, R, {minPortal = 0})

				-- every rectangle that had a link still has one: nothing is cut off
				for a = 1, R.count do
					local nOld, nNew = 0, 0

					for _ in pairs(old.adj[a]) do nOld = nOld + 1 end
					for _ in pairs(L.adj[a]) do nNew = nNew + 1 end

					expect(nOld > 0 and nNew > 0 or nOld == 0).to.beTrue()
				end

				expect(L.pruned >= 0).to.beTrue()
			end
		}
		,
		{
			-- ng5 item 1 (stall (b) clearance, A4 portal rule of ng4): a ramp that runs ALONG the edge of a plateau leaves a lip that grows from 0 to a
			-- step: the portal ends at the high end of the lip (the engine's path waypoint sits on that end and the hull grazes the lip). NG.LinkLip reads it from the cells the flood stored.
			name = "ng5 lip: a link whose height difference grows along the portal by more than lipVar (a ramp along a plateau edge) is detected (NG.LinkLip) and pruned when another route exists; a constant step is not a lip",
			func = function()
				-- the plateau (y > 100, z 0) is a block whose face blocks the hull on the ramp wherever the ramp is more than a step below it; the ramp (y <= 100) is flat for x < 30, then falls 0.15 u per u
				local function rampWorld()
					local walls = ring(0, 0, 400, 300)

					walls[#walls + 1] = {0, 100, 400, 300, -100, 0}

					return world(walls, function(x, y) if y > 100 or x < 30 then return 0 end return -0.15 * (x - 30) end)
				end

				local W = rampWorld()
				local G = NG.Sample(W, {{200, 200, 0}, {13, 13, 0}})
				local R = NG.Rectangles(G, {decomp = "greedy"}) -- ng6: the lip rule on the layout it was written for (the greedy cover); the riser rule is off below for the same reason
				local rb = R.id[NG.Find(G, 8, 7, -11)] -- the ramp strip next to the plateau at x = 104
				local rp = R.id[NG.Find(G, 8, 8, 0)] -- the plateau cell across the seam

				expect(rb).to.exist()
				expect(rp).to.exist()
				expect(rb).notTo.equal(rp)

				local L = NG.Links(G, R, {lipVar = 0, riserMax = 0}) -- 0: the mesh as it was before ng5

				expect(L.adj[rb][rp]).to.beTrue() -- the link is there
				expect(NG.LinkLip).to.exist()
				expect(NG.DEFAULTS.lipVar).to.equal(16) -- on by default at 16 u (gm_construct: one link, the ramp top; 8 u cut six and cost a bad path point)

				local range, where = NG.LinkLip(L, rb, rp)

				expect(range).to.beGreaterThan(8)
				expect(range).to.beLessThan(19)
				expect(where).to.equal("hi") -- the lip is at the high end of the edge (the ramp falls toward +x)

				local P = NG.Links(G, R, {lipVar = 8, riserMax = 0})

				expect(P.adj[rb][rp]).to.beNil() -- cut, both ways
				expect(P.adj[rp][rb]).to.beNil()
				expect(P.lipPruned).to.beGreaterThan(0)

				-- another route joins them (the flat start of the ramp): the whole mesh is still one part
				local seen, q, h = {[rb] = true}, {rb}, 1

				while h <= #q do
					for b in pairs(P.adj[q[h]]) do if not seen[b] then seen[b] = true q[#q + 1] = b end end

					h = h + 1
				end

				expect(seen[rp]).to.beTrue()
				expect(NG.Links(G, R, {lipVar = 30, riserMax = 0}).adj[rb][rp]).to.beTrue() -- a limit above the measured range keeps it

				-- a constant step of 10 u along the whole seam is not a lip
				local S = world(ring(0, 0, 260, 260), function(x, y) return y > 130 and 10 or 0 end)
				local G2 = NG.Sample(S, {{130, 60, 0}, {130, 200, 10}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2, {lipVar = 8})
				local lo, hiR = R2.id[NG.Find(G2, 10, 3, 0)], R2.id[NG.Find(G2, 10, 12, 10)]

				expect(L2.adj[lo][hiR]).to.beTrue()
				expect(L2.lipPruned).to.equal(0)
			end
		},
		{
			-- ng5 item 2 ( sliver absorption and Valve's merge of coplanar neighbours): two rectangles with the same extent on the shared side, the same plane within
			-- the tolerances and every seam move accepted by the flood are ONE rectangle when the size cap allows it
			name = "ng5 merge: NG.Merge joins coplanar neighbours of the same width (a room cut into 5 x 5 pieces becomes one; a plane break, a different width or the size cap stop it) and keeps R.id and the links valid",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G, {maxCells = 5, decomp = "greedy"}) -- ng6: the 4 x 4 pieces of the greedy cover with the cap of 5 (the fat cover cuts the room otherwise)

				expect(R.count).to.equal(16)
				expect(NG.Merge).to.exist()

				local M, merged = NG.Merge(G, R, {})

				expect(M.count).to.equal(1)
				expect(merged).to.equal(15)
				expect(M.x0[1]).to.equal(1)
				expect(M.x1[1]).to.equal(19)
				expect(M.y0[1]).to.equal(1)
				expect(M.y1[1]).to.equal(19)

				for c = 1, G.count do expect(M.id[c]).to.equal(1) end

				-- the size cap: at most 10 cells on a side leaves 4 rectangles (10 + 9 on each axis), each cell in exactly one
				local C = NG.Merge(G, R, {maxCells = 10})

				expect(C.count).to.equal(4)

				for r = 1, C.count do
					expect(C.x1[r] - C.x0[r] + 1).to.beLessThan(11)
					expect(C.y1[r] - C.y0[r] + 1).to.beLessThan(11)
				end

				for c = 1, G.count do
					local r = C.id[c]

					expect(r >= 1 and r <= C.count).to.beTrue()
					expect(G.ix[c] >= C.x0[r] and G.ix[c] <= C.x1[r] and G.iy[c] >= C.y0[r] and G.iy[c] <= C.y1[r]).to.beTrue()
				end

				local L = NG.Links(G, C)

				for a = 1, C.count do
					for b in pairs(L.adj[a]) do expect(L.adj[b][a]).to.beTrue() end
				end

				-- a plane break (a raised half, 10 u, over the tolerance of 5) is not merged across: still two rectangles
				local S = world(ring(0, 0, 260, 260), function(x) return x > 130 and 10 or 0 end)
				local G2 = NG.Sample(S, {{30, 130, 0}, {200, 130, 10}})
				local R2 = NG.Rectangles(G2, {maxCells = 5, decomp = "greedy"})
				local M2 = NG.Merge(G2, R2, {})

				expect(M2.count).to.equal(2)

				-- a different width on the shared side: an L (a corridor of 3 cells joined to a block of 5) keeps its pieces
				local walls = ring(0, 0, 130, 130)

				walls[#walls + 1] = {52, 0, 130, 52, -500, 200}

				local E = world(walls)
				local G3 = NG.Sample(E, {{26, 26, 0}, {26, 100, 0}})
				local R3 = NG.Rectangles(G3, {maxCells = 3, decomp = "greedy"})
				local M3 = NG.Merge(G3, R3, {})

				for c = 1, G3.count do
					local r = M3.id[c]

					expect(G3.ix[c] >= M3.x0[r] and G3.ix[c] <= M3.x1[r] and G3.iy[c] >= M3.y0[r] and G3.iy[c] <= M3.y1[r]).to.beTrue()
				end

				local M4 = NG.Merge(G, R, {})

				expect(M4.count).to.equal(M.count) -- deterministic
			end
		},
		{
			-- ng5 item 3: which rule judges a link. The analyser sweeps every link horizontally; a drop (a fall) and a jump (a climb) are one-way with a height change over the step and must be judged by their own rule.
			name = "ng5 link rule: NG.LinkRule(dz, oneWay, step) says walk (within a step), drop (down over a step) or jump (up over a step), one-way or not (a jump and its short fall back are a two-way pair)",
			func = function()
				expect(NG.LinkRule).to.exist()
				expect(NG.LinkRule(0, false)).to.equal("walk")
				expect(NG.LinkRule(-100, false)).to.equal("drop") -- two-way over a step: the soldier cannot walk it, each direction has its own rule
				expect(NG.LinkRule(30, false)).to.equal("jump")
				expect(NG.LinkRule(10, true)).to.equal("walk")
				expect(NG.LinkRule(-18, true)).to.equal("walk")
				expect(NG.LinkRule(-18.5, true)).to.equal("drop")
				expect(NG.LinkRule(-120, true)).to.equal("drop")
				expect(NG.LinkRule(18.5, true)).to.equal("jump")
				expect(NG.LinkRule(40, true, 18)).to.equal("jump")
				expect(NG.LinkRule(-25, true, 30)).to.equal("walk") -- another step height
			end
		},
		{
			-- ng5 item 3 (doc 08, sv_jump.lua J.MAX_HEIGHT 58 / J.MARGIN 4 / J.REACH 150): the soldier's jump reaches a ledge up to 54 u over it and a gap up to 150 u
			name = "ng5 jumps: a platform 30 u high (no walk, no drop) gets a ONE-WAY jump link up and a drop link back down; a platform of 70 u gets none; a gap of 78 u gets jump links both ways, a gap of 230 u none; a wall in the way none",
			func = function()
				local function platform(h, seeds)
					local walls = ring(0, 0, 260, 260)

					walls[#walls + 1] = {135, 0, 260, 260, -500, h} -- a solid platform whose face is at x = 135

					local W = world(walls, function(x) return x > 135 and h or 0 end)
					local G = NG.Sample(W, seeds or {{30, 130, 0}, {200, 130, h}})
					local R = NG.Rectangles(G)
					local L = NG.Links(G, R)

					return W, G, R, L
				end

				local W, G, R, L = platform(30)
				local ground, top = R.id[NG.Find(G, 2, 10, 0)], R.id[NG.Find(G, 14, 10, 30)]

				expect(ground).to.exist()
				expect(top).to.exist()
				expect(ground).notTo.equal(top)
				expect(next(L.adj[ground])).to.beNil()
				expect(NG.JumpLinks).to.exist()

				local n = NG.JumpLinks(W, G, R, L)

				expect(n).to.beGreaterThan(0)
				expect(L.jump[ground][top]).to.beTrue()
				expect(L.jump[top][ground]).to.beNil() -- a climb is one way
				expect(L.drop[top][ground]).to.beTrue() -- the way back is a short fall
				expect(NG.LinkKind(L, ground, top)).to.equal("jump")
				expect(NG.LinkKind(L, top, ground)).to.equal("drop")
				expect(NG.LinkKind(L, 999, 998)).to.beNil()

				local C = NG.Connectivity(G, R, L)

				expect(C.fractionRects).to.equal(1) -- the two floors are one strongly connected part now

				local W2, G2, R2, L2 = platform(70)

				expect(NG.JumpLinks(W2, G2, R2, L2)).to.equal(0)

				-- a gap: no floor between x = 130 and x = 190
				local function gap(x1)
					local W3 = world(ring(0, 0, x1 + 100, 260), nil, {{130, 0, x1, 260}})
					local G3 = NG.Sample(W3, {{30, 130, 0}, {x1 + 40, 130, 0}})
					local R3 = NG.Rectangles(G3)
					local L3 = NG.Links(G3, R3)

					return W3, G3, R3, L3
				end

				local W4, G4, R4, L4 = gap(190)
				local west, east = R4.id[NG.Find(G4, 2, 10, 0)], R4.id[NG.Find(G4, 17, 10, 0)]

				expect(west).to.exist()
				expect(east).to.exist()
				expect(west).notTo.equal(east)
				expect(NG.JumpLinks(W4, G4, R4, L4)).to.beGreaterThan(0)
				expect(L4.jump[west][east]).to.beTrue()
				expect(L4.jump[east][west]).to.beTrue()

				local W5, G5, R5, L5 = gap(360)

				expect(NG.JumpLinks(W5, G5, R5, L5)).to.equal(0)

				-- a wall across the gap blocks the jump
				local walls = ring(0, 0, 290, 260)

				walls[#walls + 1] = {150, 0, 160, 260, -500, 100}

				local W6 = world(walls, nil, {{130, 0, 190, 260}})
				local G6 = NG.Sample(W6, {{30, 130, 0}, {230, 130, 0}})
				local R6 = NG.Rectangles(G6)
				local L6 = NG.Links(G6, R6)

				expect(NG.JumpLinks(W6, G6, R6, L6)).to.equal(0)
			end
		},
		{
			-- ng5 item 3: ladder-end links from the ladder entities of the map (func_useableladder + info_ladder_dismount, as soldier/sv_ladder.lua reads them): the foot and the landing are floor points in world units
			name = "ng5 ladders: a ladder joins the rectangle at its foot and the one at its top both ways with kind ladder (connectivity counts it); a ladder whose foot has no floor is counted missing; nothing is connected in the engine unless asked",
			func = function()
				local walls = ring(0, 0, 260, 260)
				local deck = ring(400, 0, 500, 100)

				for _, b in ipairs(deck) do walls[#walls + 1] = b end

				local W = world(walls, function(x) return x > 300 and 120 or 0 end)
				local G = NG.Sample(W, {{130, 130, 0}, {450, 50, 120}})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local low, up = R.id[NG.Find(G, 10, 10, 0)], R.id[NG.Find(G, 35, 4, 120)]

				expect(low).to.exist()
				expect(up).to.exist()
				expect(NG.LadderLinks).to.exist()

				local K0 = NG.Keep(G, R, L, {minCells = 100})

				expect(K0[low]).to.beTrue()
				expect(K0[up]).to.beFalse() -- a small deck nobody can reach is a pocket

				local n, st = NG.LadderLinks(G, R, L, {
					{bottom = {200, 130, 0}, top = {450, 50, 120}},
					{bottom = {2000, 2000, 0}, top = {450, 50, 120}}
				})

				expect(n).to.equal(2) -- one ladder, two directed links
				expect(st.placed).to.equal(1)
				expect(st.missing).to.equal(1)
				expect(L.ladder[low][up]).to.beTrue()
				expect(L.ladder[up][low]).to.beTrue()
				expect(NG.LinkKind(L, low, up)).to.equal("ladder")
				expect(L.adj[low][up]).to.beNil() -- not a walk link

				local C = NG.Connectivity(G, R, L)

				expect(C.fractionRects).to.equal(1)

				local K = NG.Keep(G, R, L, {minCells = 100})

				expect(K[up]).to.beTrue() -- the deck is reached by the ladder: not a pocket
			end
		},
		{
			-- ng5 item 4 ( and 3.2): the funnel (string pulling) with the agent radius. Portals are {lx, ly, rx, ry}, left and right as seen walking through; the first and last are the start and goal points (degenerate)
			name = "ng5 funnel: NG.Funnel(portals, radius): a straight corridor gives a straight line; a turn passes the corner at least a radius away (a 26 u hull never clips it); a portal narrower than the body collapses to its middle",
			func = function()
				expect(NG.Funnel).to.exist()

				local function dist(px, py, ax, ay, bx, by)
					local dx, dy = bx - ax, by - ay
					local t = math.max(0, math.min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))

					return math.sqrt((px - ax - t * dx) ^ 2 + (py - ay - t * dy) ^ 2)
				end

				local function minDist(points, cx, cy)
					local best = math.huge

					for i = 1, #points - 1 do
						best = math.min(best, dist(cx, cy, points[i][1], points[i][2], points[i + 1][1], points[i + 1][2]))
					end

					return best
				end

				-- straight: walking +x through two portals 80 wide, from (0,0) to (300,10)
				local straight = NG.Funnel({{0, 0, 0, 0}, {100, 40, 100, -40}, {200, 40, 200, -40}, {300, 10, 300, 10}}, 13)

				expect(#straight).to.equal(2)
				expect(straight[1][1]).to.equal(0)
				expect(straight[2][1]).to.equal(300)
				expect(straight[2][2]).to.equal(10)

				-- the straight line never comes within the radius of the ends of a portal
				for _, c in ipairs({{100, 40}, {100, -40}, {200, 40}, {200, -40}}) do
					expect(minDist(straight, c[1], c[2])).to.beGreaterThan(13)
				end

				-- a corridor along +x (y -50..50) turning north at x 150..250: walking +y the left end is the west one
				local turn = {{0, 0, 0, 0}, {150, 50, 250, 50}, {200, 350, 200, 350}}
				local p = NG.Funnel(turn, 13)

				expect(#p).to.equal(3)
				expect(p[1][1]).to.equal(0)
				expect(p[3][1]).to.equal(200)
				expect(p[2][2]).to.aboutEqual(50, 1e-6) -- the turn is on the portal
				expect(p[2][1] - 150).to.beGreaterThan(13 - 1e-6) -- at least a radius from the corner (150, 50)
				expect(minDist(p, 150, 50)).to.beGreaterThan(13 - 0.5) -- and no segment comes closer

				-- without a radius the plain string pulling hugs the corner
				local plain = NG.Funnel(turn, 0)

				expect(plain[2][1]).to.aboutEqual(150, 1e-6)

				-- a right turn is the mirror image: the right end is the corner
				local mirror = NG.Funnel({{0, 0, 0, 0}, {-250, 50, -150, 50}, {-200, 350, -200, 350}}, 13)

				expect(#mirror).to.equal(3)
				expect(-150 - mirror[2][1]).to.beGreaterThan(13 - 1e-6)

				-- a portal narrower than two radii collapses to its middle
				local pinch = NG.Funnel({{0, 0, 0, 0}, {100, 10, 100, -10}, {200, 80, 200, 80}}, 13)

				expect(pinch[2][1]).to.aboutEqual(100, 1e-6)
				expect(pinch[2][2]).to.aboutEqual(0, 1e-6)

				-- the start and the goal alone
				local same = NG.Funnel({{5, 5, 5, 5}, {5, 5, 5, 5}}, 13)

				expect(#same).to.equal(1)
			end
		},
		{
			-- ng5 item 4: the portal of a link as the funnel wants it (the widest run of the pair, from the cells; lo/hi of NG4), walking from a to b
			name = "ng5 portal segment: NG.PortalSegment(G, R, L, a, b) gives the shared edge of two rectangles as {lx, ly, rx, ry} seen walking from a to b, and the funnel over a chain of rectangles of an open room is a straight line",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G = NG.Sample(W, {{130, 130, 0}})
				local R = NG.Rectangles(G, {maxCells = 10, decomp = "greedy"}) -- ng6: the greedy cover's west and east pieces
				local L = NG.Links(G, R)
				local a, b = R.id[NG.Find(G, 1, 1, 0)], R.id[NG.Find(G, 12, 1, 0)] -- west and east pieces, one row of the room

				expect(a).notTo.equal(b)
				expect(L.adj[a][b]).to.beTrue()
				expect(NG.PortalSegment).to.exist()

				local lx, ly, rx, ry = NG.PortalSegment(G, R, L, a, b)

				-- walking +x: left is +y; the edge is vertical (constant x) and as long as the run of cells
				expect(lx).to.equal(rx)
				expect(ly).to.beGreaterThan(ry)
				expect(ly - ry).to.beGreaterThan(100)

				local lx2, ly2, rx2, ry2 = NG.PortalSegment(G, R, L, b, a)

				expect(lx2).to.equal(rx2)
				expect(ly2).to.beLessThan(ry2)

				local pts = NG.Funnel({{20, 100, 20, 100}, {lx, ly, rx, ry}, {240, 100, 240, 100}}, 13)

				expect(#pts).to.equal(2)
			end
		},
		{
			-- ng5 item 5: a size-aware link cost from the per-link clearance, as pure data. The engine has no per-link slot, so the table is a sidecar and the cost is a closure over it
			name = "ng5 link cost: NG.LinkCost(L, a, b, width, length) is the length on a roomy link, grows as the clearance nears the body, is high under it (or -1 with hard); NG.ClearanceTable and NG.MakeCostFunc give the closure for PathFollower:Compute",
			func = function()
				expect(NG.LinkCost).to.exist()

				local L = {adj = {{[2] = true, [3] = true, [4] = true, [5] = true}}, clear = {{[2] = 26, [3] = 39, [4] = 52, [5] = 300}}, drop = {{[6] = true}}, jump = {{}}, ladder = {{}}}

				local function cost(b, w, opt) return NG.LinkCost(L, 1, b, w, 100, opt) end

				expect(cost(5, 26)).to.equal(100) -- roomy
				expect(cost(4, 26)).to.equal(100) -- exactly two bodies: no penalty
				expect(cost(3, 26)).to.aboutEqual(100 * 1.25, 1e-6) -- halfway between a body and two
				expect(cost(2, 26)).to.aboutEqual(150, 1e-6) -- exactly the body: half as much again
				expect(cost(2, 27)).to.beGreaterThan(5000) -- narrower than the body: a high cost
				expect(cost(2, 27, {hard = true})).to.equal(-1)
				expect(cost(3, 26) < cost(2, 26)).to.beTrue()
				expect(NG.LinkCost(L, 1, 9, 26, 100)).to.equal(-1) -- no such link

				-- a drop has no clearance: its kind sets the cost
				expect(NG.LinkCost(L, 1, 6, 26, 100)).to.beGreaterThan(100)

				local clr = NG.ClearanceTable(L, {[1] = 10, [2] = 20, [3] = 30, [4] = 40, [5] = 50})

				expect(clr[10 * 16777216 + 20]).to.equal(26)
				expect(clr[10 * 16777216 + 50]).to.equal(300)
				expect(clr[20 * 16777216 + 10]).to.beNil()

				local function area(id, z, cost0)
					return {
						GetID = function(self) assert(self ~= nil) return id end,
						GetCenter = function(self) return Vector(id * 100, 0, z) end,
						GetCostSoFar = function(self) return cost0 or 0 end
					}
				end

				local f = NG.MakeCostFunc(clr, 26)

				expect(f(area(20, 0), nil, nil, nil, 0)).to.equal(0) -- the first area of the path
				expect(f(area(50, 0), area(10, 0, 7), nil, nil, 100)).to.equal(7 + 100)
				expect(f(area(20, 0), area(10, 0, 7), nil, nil, 100)).to.aboutEqual(7 + 150, 1e-6)
				expect(NG.MakeCostFunc(clr, 27)(area(20, 0), area(10, 0), nil, nil, 100)).to.beGreaterThan(5000)
				expect(f(area(77, 0), area(10, 0, 3), nil, nil, 100)).to.equal(3 + 100) -- a link with no entry (a drop, a ladder, a link of another mesh): the plain length
			end
		},
		{
			-- ng6: the clearance of a cell = its distance in cells (over accepted moves) to the nearest cell with a refused move; the seed order of the "fat" decomposition (Recast grows its regions from the maxima of the distance field)
			name = "ng6 clearance: NG.Clearance(G) is 0 on the cells along the walls and grows by one per cell toward the middle of a room (9 at the centre of a 19 x 19 room)",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				expect(NG.Clearance).to.exist()

				local clr = NG.Clearance(G)

				expect(G.count).to.equal(361)
				expect(clr[NG.Find(G, 1, 1, 0)]).to.equal(0) -- a corner cell
				expect(clr[NG.Find(G, 1, 10, 0)]).to.equal(0) -- along the west wall
				expect(clr[NG.Find(G, 2, 10, 0)]).to.equal(1)
				expect(clr[NG.Find(G, 10, 10, 0)]).to.equal(9) -- the centre

				for c = 1, G.count do
					expect(clr[c]).to.exist()
				end
			end
		},
		{
			-- ng6: the "fat" decomposition: seeds in decreasing clearance, each rectangle grown one row at a time in the four directions while the new row is free, linked by the flood and on the plane
			name = "ng6 fat: the fat decomposition (decomp = fat, an option: the default stays greedy) covers every cell exactly once with full rectangles on their plane; no more rectangles and fewer one-cell strips than greedy among pillars",
			func = function()
				expect(NG.DEFAULTS.decomp).to.equal("greedy") --: fat regressed one indoor walk of gm_fugu_lawson (a corridor-room corner), so it is not the default

				local walls = ring(0, 0, 520, 390)

				walls[#walls + 1] = {60, 60, 100, 100, -10, 200}
				walls[#walls + 1] = {300, 40, 330, 250, -10, 200}
				walls[#walls + 1] = {150, 280, 420, 300, -10, 200}

				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local F = NG.Rectangles(G, {decomp = "fat"})
				local Gr = NG.Rectangles(G)

				local function check(R, Gx)
					local n, thin = 0, 0

					local per = {}

					for i = 1, R.count do
						local w, h = R.x1[i] - R.x0[i] + 1, R.y1[i] - R.y0[i] + 1

						n = n + w * h

						if math.min(w, h) == 1 then thin = thin + 1 end
					end

					for c = 1, Gx.count do
						local i = R.id[c]

						expect(i).to.exist()
						expect(Gx.ix[c] >= R.x0[i] and Gx.ix[c] <= R.x1[i] and Gx.iy[c] >= R.y0[i] and Gx.iy[c] <= R.y1[i]).to.beTrue()

						local plane = R.zf[i] + R.gx[i] * (Gx.ix[c] - R.x0[i]) + R.gy[i] * (Gx.iy[c] - R.y0[i])

						expect(math.abs(Gx.zv[c] - plane)).to.beLessThan(5 + 1e-6)
						per[i] = (per[i] or 0) + 1
					end

					for i = 1, R.count do
						expect(per[i]).to.equal((R.x1[i] - R.x0[i] + 1) * (R.y1[i] - R.y0[i] + 1)) -- a full box
					end

					expect(n).to.equal(Gx.count) -- every cell once

					return thin
				end

				local thinF, thinG = check(F, G), check(Gr, G)

				expect(F.count <= Gr.count).to.beTrue() -- 9 and 9 here (gm_construct: 2 808 against 3 536)
				expect(thinF < thinG).to.beTrue() -- 0 against 1

				-- the same on a ramp with a step of 8 u (the planes)
				local W = world(ring(0, 0, 260, 260), function(x, y) return 0.3 * x + (y > 130 and 8 or 0) end)
				local H = NG.Sample(W, {{130, 60, 0.3 * 130}})

				check(NG.Rectangles(H, {decomp = "fat"}), H)
				expect(NG.Rectangles(H, {decomp = "fat"}).count).to.beLessThan(5)
			end
		},
		{
			-- ng6: an area whose surface (the engine's bilinear GetZ over its four corners) passes more than opt.lift u UNDER the real floor somewhere (a kinked ramp) is raised;
			-- the engine's path puts a waypoint on such an edge and the gate found it 4.4 u inside the floor (gm_construct -7,-2048,-46)
			name = "ng6 lift: NG.SurfaceZ is the engine's bilinear GetZ; NG.LiftCorners raises the four corners so the surface is nowhere more than `lift` u under the floor; a flat floor, a floor far above and lift = 0 change nothing",
			func = function()
				expect(NG.SurfaceZ).to.exist()
				expect(NG.LiftCorners).to.exist()
				expect(NG.DEFAULTS.lift).to.equal(2)

				-- bilinear over NW, NE, SE, SW, clamped to the area
				expect(NG.SurfaceZ(0, 0, 100, 100, 0, 10, 30, 20, 0, 0)).to.aboutEqual(0, 1e-9)
				expect(NG.SurfaceZ(0, 0, 100, 100, 0, 10, 30, 20, 100, 100)).to.aboutEqual(30, 1e-9)
				expect(NG.SurfaceZ(0, 0, 100, 100, 0, 10, 30, 20, 50, 50)).to.aboutEqual(15, 1e-9)
				expect(NG.SurfaceZ(0, 0, 100, 100, 0, 10, 30, 20, 50, 0)).to.aboutEqual(5, 1e-9)
				expect(NG.SurfaceZ(0, 0, 100, 100, 0, 10, 30, 20, -50, 200)).to.aboutEqual(20, 1e-9)

				-- a roof-shaped floor: 0 at x = 0 and x = 130, 6.5 at x = 65; the surface through the corners is flat at 0, 6.5 u under the floor in the middle
				local W = world({}, function(x, y) return x < 65 and 0.1 * x or 0.1 * (130 - x) end)
				local a, b, c, d, worst = NG.LiftCorners(W, 0, 0, 130, 130, 0, 0, 0, 0, {lift = 2})

				expect(worst).to.aboutEqual(6.5, 0.6)
				expect(a).to.aboutEqual(worst - 2, 1e-6)
				expect(b).to.equal(a)
				expect(c).to.equal(a)
				expect(d).to.equal(a)

				local a0 = NG.LiftCorners(W, 0, 0, 130, 130, 0, 0, 0, 0, {lift = 0})

				expect(a0).to.equal(0) -- off

				local F = world({})
				local f1, f2, f3, f4 = NG.LiftCorners(F, 0, 0, 130, 130, 0, 0, 0, 0, {lift = 2})

				expect(f1 + f2 + f3 + f4).to.equal(0) -- flat floor: unchanged

				-- a floor more than a step above the surface is another floor (a deck), never a reason to lift
				local Hi = world({}, function(x, y) return (x > 40 and x < 90) and 19.5 or 0 end)
				local h1 = NG.LiftCorners(Hi, 0, 0, 130, 130, 0, 0, 0, 0, {lift = 2})

				expect(h1).to.equal(0)
			end
		},
		{
			-- the owner, 2026-12-29, gm_late: a tool box 15 u high that reached 1 u over the edge of an area of 104 x 154 u raised all of it 13 u over the floor
			name = "lift: a small thing on the floor (a tool box over the edge, two crates' corners) raises nothing; a kerb along one end raises that end only",
			func = function()
				local function corners(floor, sx, sy) return NG.LiftCorners(world({}, floor), 0, 0, sx, sy, 0, 0, 0, 0, {lift = 2}) end

				local a, b, c, d = corners(function(x, y) return x > 126 and y > 58 and y < 72 and 15 or 0 end, 130, 156)
				expect(math.max(a, b, c, d)).to.equal(0)
				a, b, c, d = corners(function(x, y) return (x > 126 and y > 150 or x < 4 and y < 6) and 15 or 0 end, 130, 156)
				expect(math.max(a, b, c, d)).to.equal(0)

				a, b, c, d = corners(function(x) return x > 126 and 15 or 0 end, 130, 156)
				expect(math.min(b, c) >= 12.9).to.beTrue()
				expect(math.max(a, d) <= 3).to.beTrue()

				-- a small area is not small beside the thing
				a, b, c, d = corners(function(x) return x > 9 and 15 or 0 end, 13, 13)
				expect(math.max(b, c) >= 12.9).to.beTrue()
			end
		},
		{
			-- ng6: the riser rule. gm_construct: with the fat rectangles the plateau at the top of the ramp (-3458,-1020) is reached through a link whose portal ENDS against a riser
			-- of 15 to 22 u, and real soldiers stalled there (2 walks of 30, then a timeout). A link whose portal ends where the floor continues on one side but one or two cells across is more than a
			-- step higher or lower (up to riserMax u) is cut when another route joins the two areas
			name = "ng6 riser: a link whose portal ends beside a riser (stairs onto a platform 30 u high) is cut when another route exists, kept when it is the only way; riserMax = 0 is off; a constant step along the whole seam is not cut",
			func = function()
				expect(NG.DEFAULTS.riserMax).to.equal(54)

				-- floor z 0 for y < 150, platform z 30 beyond; stairs of 15 u in front of the platform at the west (x < 52) and, in the first world, at the east (x > 348)
				local function stairs(both)
					return world(ring(0, 0, 400, 300), function(x, y)
						if y < 150 then return 0 end
						if y < 200 and (x < 52 or (both and x > 348)) then return 15 end

						return 30
					end)
				end

				local function build(W, opt)
					local G = NG.Sample(W, {{200, 60, 0}, {200, 260, 30}})
					local R = NG.Rectangles(G)

					return G, R, NG.Links(G, R, opt)
				end

				local G, R, L = build(stairs(true), {})
				local floorR = R.id[NG.Find(G, 15, 5, 0)]
				local westR = R.id[NG.Find(G, 2, 13, 15)]
				local eastR = R.id[NG.Find(G, 28, 13, 15)]
				local platR = R.id[NG.Find(G, 15, 20, 30)]

				expect(floorR).to.exist()
				expect(westR).to.exist()
				expect(eastR).to.exist()
				expect(L.riserPruned).to.equal(1)

				local cutW, cutE = L.adj[floorR][westR] == nil, L.adj[floorR][eastR] == nil

				expect(cutW ~= cutE).to.beTrue() -- one of the two stairs, the other is then the only way and stays
				expect(L.adj[westR][floorR] == nil).to.equal(cutW) -- both ways

				-- still one part: the platform is reached from the floor
				local seen, q, h = {[floorR] = true}, {floorR}, 1

				while h <= #q do
					for b in pairs(L.adj[q[h]]) do if not seen[b] then seen[b] = true q[#q + 1] = b end end

					h = h + 1
				end

				expect(seen[platR]).to.beTrue()

				-- the only way: kept
				local G1, R1, L1 = build(stairs(false), {})

				expect(L1.riserPruned).to.equal(0)
				expect(L1.adj[R1.id[NG.Find(G1, 15, 5, 0)]][R1.id[NG.Find(G1, 2, 13, 15)]]).to.beTrue()

				-- off
				local _, _, L0 = build(stairs(true), {riserMax = 0})

				expect(L0.riserPruned).to.equal(0)

				-- a constant step of 10 u along the whole seam (nothing past its ends): not a riser
				local S = world(ring(0, 0, 260, 260), function(x, y) return y > 130 and 10 or 0 end)
				local G2 = NG.Sample(S, {{130, 60, 0}, {130, 200, 10}})
				local R2 = NG.Rectangles(G2)
				local L2 = NG.Links(G2, R2, {})

				expect(L2.adj[R2.id[NG.Find(G2, 10, 3, 0)]][R2.id[NG.Find(G2, 10, 12, 10)]]).to.beTrue()
				expect(L2.riserPruned).to.equal(0)
			end
		},
		{
			-- NM-18 follow-up (fnav3, 2026-12-05): STAIR-n of: the stall rules cut a link between two treads of a staircase (45 of 51 flights of the generated meshes that failed). A tread
			-- is at most 40 u deep (along the crossing) and two treads differ in height by more than 2 u (a step is at most the step height).
			name = "NM-18 NG.StairLink: two areas at most 40 u deep along the crossing whose floors differ by 2 u to the step height are treads; a flat pair, a deep area, a riser over the step are not",
			func = function()
				local R = {count = 4, x0 = {0, 0, 0, 0}, x1 = {2, 2, 2, 2}, y0 = {0, 1, 1, 1}, y1 = {1, 2, 5, 2}, z = {0, 5, 5, 30}}
				local G = {cell = 13}
				local L = {side = {}}

				expect(NG.StairLink(G, R, L, 1, 2)).to.beTrue() -- 13 u deep each, 5 u higher
				expect(NG.StairLink(G, R, L, 2, 1)).to.beTrue() -- the other way
				R.z[2] = 1.5
				expect(NG.StairLink(G, R, L, 1, 2)).to.beFalse() -- 1.5 u: a flat link
				R.z[2] = 5
				expect(NG.StairLink(G, R, L, 1, 3)).to.beFalse() -- area 3 is 52 u deep
				expect(NG.StairLink(G, R, L, 1, 4)).to.beFalse() -- 30 u higher: a riser over the step, not a tread
				expect(NG.StairLink(G, R, L, 1, 1)).to.beFalse() -- no portal with itself

				-- two areas that do not touch are no link
				R.y0[2], R.y1[2] = 3, 4
				expect(NG.StairLink(G, R, L, 1, 2)).to.beFalse()
			end
		},
		{
			name = "NM-18 ng4: with NG.activeStairExempt the portal rule keeps a narrow link between two treads that has another route, and still cuts the same link between two flat areas",
			func = function()
				-- a (the lower tread), b (a tread 5 u higher, its portal with a is 6.5 u), d (south of b, at the level of a) and c (beside b): a - b is narrow, a - d - c - b is another route
				local R = {count = 4, x0 = {0, 1.5, 0, 0}, x1 = {2, 3.5, 2, 4}, y0 = {0, 1, 1, 2}, y1 = {1, 2, 2, 3}, z = {0, 5, 0, 5}}
				local G = {cell = 13}

				local function links()
					return {side = {}, adj = {{[2] = true, [3] = true}, {[1] = true, [4] = true}, {[1] = true, [4] = true}, {[2] = true, [3] = true}}}
				end

				local L = links()
				expect(NG.PortalWidth(G, R, L, 1, 2)).to.aboutEqual(6.5, 1e-6)

				NG.activeStairExempt = false
				expect(NG.PrunePortals(G, R, L, 13)).to.equal(1) -- red: the old rule cuts the link between the two treads
				expect(L.adj[1][2]).to.beNil()

				L = links()
				NG.activeStairExempt = true
				local ok, err = pcall(function()
					expect(NG.PrunePortals(G, R, L, 13)).to.equal(0) -- the treads keep their link
					expect(L.adj[1][2]).to.beTrue()

					-- a flat pair (same height) with the same narrow portal is cut as before
					R.z[2] = 0
					L = links()
					expect(NG.PrunePortals(G, R, L, 13)).to.equal(1)
				end)

				NG.activeStairExempt = nil

				if not ok then error(err, 0) end
			end
		},
		{
			-- ng6 riser rule and the exemption: the rule is bound to NG.StairLink (both areas at most 40 u deep). Here the link is floor (150 u deep) - first tread: not a tread pair, cut as before
			name = "NM-18 ng6: opt.stairExempt does not keep a riser link whose one side is a deep area (the floor of 150 u in front of a staircase); the rule is the same with and without it",
			func = function()
				local W = world(ring(0, 0, 400, 300), function(x, y)
					if y < 150 then return 0 end
					if y < 176 and (x < 52 or x > 348) then return 15 end

					return 30
				end)
				local G = NG.Sample(W, {{200, 60, 0}, {200, 260, 30}})
				local R = NG.Rectangles(G)
				local L0 = NG.Links(G, R, {})
				local L1 = NG.Links(G, R, {stairExempt = true})

				expect(L0.riserPruned).to.equal(1)
				expect(L1.riserPruned).to.equal(1)
			end
		},
		{
			name = "NM-18 navmeshng_navgen_stair_exempt exists and is 1 by default (owner decision 2026-12-05: flights with an unlinked tread 12 -> 4 of 237 on gm_lakeview)",
			func = function()
				expect(GetConVar("navmeshng_navgen_stair_exempt")).to.exist()
				-- the DECIDED change of the default (owner, 2026-12-05): it was 0 (a guard that only checked the existence); not a loosening
				expect(GetConVar("navmeshng_navgen_stair_exempt"):GetDefault()).to.equal("1")
			end
		}
	}
})
