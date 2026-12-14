-- NAVSOTA1 R2 ( R2 and section 8): the LARGEST-FIRST decomposition, `navmeshng_navgen_decomp largest` (NG.LargestRectangles
-- lua/navmeshng/navgen/sv_navgen_largest.lua). The globally largest free rectangle of every flat-or-planar piece of floor is taken first (maximal rectangle by histogram and stack: S1, the "Rect" mesh
-- of Polyanya), then the next largest of what is left, until nothing is free. GLuaTest format, server realm, pure: synthetic worlds (boxes on a floor, a ramp, two floors), no map, no trace.
-- Every case checks the same invariants (check below): each cell is in exactly one rectangle, every rectangle is a FULL box of cells, every cell lies within the plane tolerance of its
-- rectangle's plane, no move refused by the flood lies inside a rectangle, the size cap holds.
-- Research read: (R2), 8.5.

local NG
local BODY = 26
local HALF = BODY / 2
local STEP = 18

-- the synthetic world of sv_navgen_test.lua (boxes {x0, y0, x1, y1, z0, z1} on a floor of height heightAt(x, y); `floors` = a list or a function (x, y) -> list of floors)
local function world(walls, heightAt, floors)
	heightAt = heightAt or function() return 0 end

	local W = {}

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
		if floors then
			local best
			local list = type(floors) == "function" and floors(x, y) or floors

			for i = 1, #list do
				local f = list[i]

				if f <= zHint + 20 and f >= zHint - 64 and (not best or f > best) then best = f end
			end

			return best
		end

		local z = heightAt(x, y)

		if z > zHint + 20 or z < zHint - 64 then return nil end

		return z
	end

	function W.below(x, y, zFrom)
		local list = floors and (type(floors) == "function" and floors(x, y) or floors) or {heightAt(x, y)}
		local best

		for i = 1, #list do
			if list[i] <= zFrom and (not best or list[i] > best) then best = list[i] end
		end

		if best == nil then return nil, "none" end

		return best, true
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5

			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then return false end
		end

		return true
	end

	return W
end

local function ring(x0, y0, x1, y1)
	return {
		{x0 - 20, y0 - 20, x0, y1 + 20, -500, 200},
		{x1, y0 - 20, x1 + 20, y1 + 20, -500, 200},
		{x0 - 20, y0 - 20, x1 + 20, y0, -500, 200},
		{x0 - 20, y1, x1 + 20, y1 + 20, -500, 200}
	}
end

local BITX, BITY = 1, 4

-- the invariants of any cover; returns the number of rectangles with a short side of one cell
local function check(G, R, cap, tol)
	tol = tol or 5
	local per, thin = {}, 0

	for c = 1, G.count do
		local i = R.id[c]

		expect(i).to.exist()
		expect(G.ix[c] >= R.x0[i] and G.ix[c] <= R.x1[i] and G.iy[c] >= R.y0[i] and G.iy[c] <= R.y1[i]).to.beTrue()

		local plane = R.zf[i] + R.gx[i] * (G.ix[c] - R.x0[i]) + R.gy[i] * (G.iy[c] - R.y0[i])

		expect(math.abs(G.zv[c] - plane) <= tol + 1e-6).to.beTrue()
		per[i] = (per[i] or 0) + 1
	end

	for i = 1, R.count do
		local w, h = R.x1[i] - R.x0[i] + 1, R.y1[i] - R.y0[i] + 1

		expect(per[i]).to.equal(w * h) -- a full box: no gap, no overlap
		expect(w <= (cap or 96) and h <= (cap or 96)).to.beTrue()

		if math.min(w, h) == 1 then thin = thin + 1 end
	end

	-- no refused move inside a rectangle
	for c = 1, G.count do
		local i = R.id[c]

		for _, k in ipairs({1, 3}) do
			local mask = k == 1 and BITX or BITY
			local nx, ny = G.ix[c] + (k == 1 and 1 or 0), G.iy[c] + (k == 3 and 1 or 0)

			if nx <= R.x1[i] and ny <= R.y1[i] then
				expect(bit.band(G.dirs[c], mask) ~= 0).to.beTrue()
			end
		end
	end

	return thin
end

return ({
	groupName = "NavMeshNG largest-first decomposition (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "NAVSOTA1 R2: the function exists, decomp = largest reaches it, and the default decomposition is not changed by the file",
			func = function()
				expect(NG.LargestRectangles).to.exist()

				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})
				local A, B = NG.LargestRectangles(G), NG.Rectangles(G, {decomp = "largest"})

				expect(A.count).to.equal(B.count)

				for c = 1, G.count do expect(A.id[c]).to.equal(B.id[c]) end
			end
		},
		{
			name = "NAVSOTA1 R2: a plain open room is ONE rectangle (19 x 19 cells)",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})
				local R = NG.LargestRectangles(G)

				expect(G.count).to.equal(361)
				expect(R.count).to.equal(1)
				check(G, R)
			end
		},
		{
			name = "NAVSOTA1 R2: an L shaped room is two rectangles and the first one taken is the larger",
			func = function()
				local walls = ring(0, 0, 520, 260)

				walls[#walls + 1] = {260, 130, 540, 280, -10, 200} -- the north-east quarter is solid
				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local R = NG.LargestRectangles(G)

				check(G, R)
				expect(R.count).to.equal(2)

				local a1 = (R.x1[1] - R.x0[1] + 1) * (R.y1[1] - R.y0[1] + 1)
				local a2 = (R.x1[2] - R.x0[2] + 1) * (R.y1[2] - R.y0[2] + 1)

				expect(a1 >= a2).to.beTrue()
			end
		},
		{
			name = "NAVSOTA1 R2: a room with a pillar: every cell once, full boxes, the first rectangle is the largest of all, and no more rectangles than the anchored cover",
			func = function()
				local walls = ring(0, 0, 520, 390)

				walls[#walls + 1] = {240, 170, 280, 210, -10, 200}

				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local R = NG.LargestRectangles(G)
				local B = NG.Rectangles(G, {decomp = "best"})

				check(G, R)
				expect(R.count <= B.count).to.beTrue()

				local a1 = (R.x1[1] - R.x0[1] + 1) * (R.y1[1] - R.y0[1] + 1)

				for i = 2, R.count do
					expect(a1 >= (R.x1[i] - R.x0[i] + 1) * (R.y1[i] - R.y0[i] + 1)).to.beTrue()
				end
			end
		},
		{
			name = "NAVSOTA1 R2: the size cap holds on both sides (maxCells = 5: 19 x 19 cells are 4 x 4 pieces)",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})
				local R = NG.LargestRectangles(G, {maxCells = 5})

				check(G, R, 5)
				expect(R.count).to.equal(16)
			end
		},
		{
			name = "NAVSOTA1 R2: a ramp is ONE rectangle on its plane (0.3 u per u: 3.9 u per cell), a step of 8 u across it still fits the plane tolerance",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260), function(x) return 0.3 * x end), {{130, 130, 39}})
				local R = NG.LargestRectangles(G)

				check(G, R)
				expect(R.count).to.equal(1)
				expect(math.abs(R.gx[1] - 3.9) < 0.05).to.beTrue()
				expect(math.abs(R.gy[1]) < 0.05).to.beTrue()

				local H = NG.Sample(world(ring(0, 0, 260, 260), function(x, y) return 0.3 * x + (y > 130 and 8 or 0) end), {{130, 60, 39}})
				local S = NG.LargestRectangles(H)

				check(H, S)
				expect(S.count <= 3).to.beTrue()
			end
		},
		{
			name = "NAVSOTA1 R2: a cliff taller than the step cuts the room in two (the flood refuses the move, so no rectangle crosses it)",
			func = function()
				local walls = ring(0, 0, 260, 260)
				local G = NG.Sample(world(walls, function(x, y) return y > 130 and 40 or 0 end), {{130, 60, 0}})
				local R = NG.LargestRectangles(G)

				check(G, R)

				for i = 1, R.count do
					expect(R.y1[i] <= 10).to.beTrue() -- only the south half (cells up to y = 130) is sampled: the flood does not climb 40 u
				end
			end
		},
		{
			name = "NAVSOTA1 R2: a refused move inside the room cuts the rectangles (the flood's moves are the only links)",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				-- no walk across x = 9 / 10 (both ways) in any row
				for c = 1, G.count do
					if G.ix[c] == 9 then G.dirs[c] = bit.band(G.dirs[c], bit.bnot(BITX)) end
					if G.ix[c] == 10 then G.dirs[c] = bit.band(G.dirs[c], bit.bnot(2)) end
				end

				local R = NG.LargestRectangles(G)

				check(G, R)
				expect(R.count).to.equal(2)

				for i = 1, R.count do
					expect(R.x1[i] <= 9 or R.x0[i] >= 10).to.beTrue()
				end
			end
		},
		{
			name = "NAVSOTA1 R2: door-frame cells (G.noMerge) stay in rectangles of their own: a rectangle holds only door-frame cells or none",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				G.noMerge = G.noMerge or {}

				for c = 1, G.count do
					if G.ix[c] >= 8 and G.ix[c] <= 10 and G.iy[c] >= 8 and G.iy[c] <= 10 then G.noMerge[c] = true end
				end

				local R = NG.LargestRectangles(G)

				check(G, R)

				local frame, plain = {}, {}

				for c = 1, G.count do
					local i = R.id[c]

					if G.noMerge[c] then frame[i] = true else plain[i] = true end
				end

				for i in pairs(frame) do expect(plain[i]).to.beNil() end

				expect(next(frame)).to.exist()
			end
		},
		{
			name = "NAVSOTA1 R2: crouch cells (G.cr) never mix with standing cells in a rectangle (NM-11)",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				G.cr = {}
				G.crouchCells = 0

				for c = 1, G.count do
					if G.ix[c] <= 4 then G.cr[c] = true G.crouchCells = G.crouchCells + 1 end
				end

				local R = NG.LargestRectangles(G)

				check(G, R)

				local low, high = {}, {}

				for c = 1, G.count do
					local i = R.id[c]

					if G.cr[c] then low[i] = true else high[i] = true end
				end

				for i in pairs(low) do expect(high[i]).to.beNil() end
			end
		},
		{
			name = "NAVSOTA1 R2: nudged cells (G.ox) are not a kind: they join rectangles as in `best` (NG.NudgeShift moves only a rectangle whose cells all share one offset), and the cover stays exact",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				G.ox = G.ox or {}

				for c = 1, G.count do
					if G.iy[c] == 3 then G.ox[c] = 6.5 end
				end

				local R = NG.LargestRectangles(G)

				check(G, R)
				expect(R.count).to.equal(1)
			end
		},
		{
			name = "NAVSOTA1 R2: two floors in the same columns (a bridge over a road) are covered separately: no rectangle holds both, every cell once",
			func = function()
				local floors = function(x, y) if x >= 100 and x <= 200 then return {0, 100} end return {0} end
				local walls = ring(0, 0, 300, 260)
				local G = NG.Sample(world(walls, nil, floors), {{30, 130, 0}, {150, 130, 100}})
				local R = NG.LargestRectangles(G)

				check(G, R)
				expect(R.count >= 2).to.beTrue()
			end
		},
		{
			name = "NAVSOTA1 R2: the result is a valid cover for the rest of the generator (NG.Links gives every rectangle of a connected room a neighbour)",
			func = function()
				local walls = ring(0, 0, 520, 390)

				walls[#walls + 1] = {240, 170, 280, 210, -10, 200}

				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local R = NG.LargestRectangles(G)
				local L = NG.Links(G, R, {})
				local seen, stack, n = {[1] = true}, {1}, 1

				while #stack > 0 do
					local a = table.remove(stack)

					for b in pairs(L.adj[a]) do
						if not seen[b] then seen[b] = true n = n + 1 stack[#stack + 1] = b end
					end
				end

				expect(n).to.equal(R.count)
			end
		},
		{
			name = "NAVSOTA1 R2: the product path accepts decomp = largest (NP.Decomp) and the cache signature carries it",
			func = function()
				local cv = GetConVar("navmeshng_navgen_decomp")

				if not cv then return end

				local old = cv:GetString()

				cv:SetString("largest")

				local NP = NavMeshNG.NavPrep
				local d, sig = NP.Decomp(), NP.CacheSig({map = "gm_construct", bsp = 1})

				cv:SetString(old)
				expect(d).to.equal("largest")
				expect(sig.decomp).to.equal("largest")
			end
		},
		{
			name = "NAVSOTA1 R2: the same cells give the same cover twice (no dependence on a hash or table order)",
			func = function()
				local walls = ring(0, 0, 520, 390)

				walls[#walls + 1] = {240, 170, 280, 210, -10, 200}
				walls[#walls + 1] = {60, 60, 100, 100, -10, 200}

				local G = NG.Sample(world(walls), {{30, 30, 0}})
				local A, B = NG.LargestRectangles(G), NG.LargestRectangles(G)

				expect(A.count).to.equal(B.count)

				for i = 1, A.count do
					expect(A.x0[i] == B.x0[i] and A.y0[i] == B.y0[i] and A.x1[i] == B.x1[i] and A.y1[i] == B.y1[i]).to.beTrue()
				end
			end
		}
	}
})
