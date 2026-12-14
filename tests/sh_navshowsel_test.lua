-- The pure choice of what the navmesh viewer draws (lua/navmeshng/sh_navshowsel.lua; the client file cl_navshow.lua calls it). GLuaTest format, server realm, no screen.
-- Ported from the choice of the old comparison view (one mesh now, no before/after), with the lessons the owner paid for on a 13 700-area mesh:
--   a. when the cap is hit the links NEAR the player are the ones kept (not the first ones of the list)
--   b. ONE distance for everything (navmeshng_navshow_radius, owner 2026-12-14: no separate height setting): a cube box of half-side radius is tested first (three comparisons, no multiplication), then the
--      squared distance with the real vertical, so an area 350 u above is out with a radius of 300 and in with 2500, and the order of the nearest is the true distance
--   c. the 2D grid chooses exactly what the brute force chooses (random meshes, random eyes, radii, caps)
--   d. the work of a selection on a mesh of about 13 700 areas: the grid READS (counted) less than half of what the brute force reads
--   e. a link is drawn between the closest edges of two areas, never from the centre and never inside an area (LinkEnds)
--   f. the quantised coordinate of the net message (Q / Unq)
--   Sel.Select(S, Lk, cfg, eye) -> {codes, n, cut, links, nl, linksCut, used, visited}; cfg = {radius, maxDraw, noGrid}

local Sel

local CELL = 128

local function newSide()
	return {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}}
end

local function addZone(S, cx, cy, cz)
	local n = S.n + 1
	S.n = n
	S.x0[n], S.y0[n], S.x1[n], S.y1[n] = cx - 32, cy - 32, cx + 32, cy + 32
	S.zNW[n], S.zNE[n], S.zSE[n], S.zSW[n] = cz, cz, cz, cz
	S.cx[n], S.cy[n], S.cz[n] = cx, cy, cz

	return n
end

local function newLinks()
	return {n = 0, i = {}, j = {}}
end

local function addLink(L, i, j)
	local n = L.n + 1
	L.n = n
	L.i[n], L.j[n] = i, j
end

-- a mesh in a grid (nx x ny areas of 128 u) on the floors zs; every area is linked to its east and its north neighbour
local function gridMesh(nx, ny, zs)
	local S, L = newSide(), newLinks()

	for f = 1, #zs do
		for iy = 0, ny - 1 do
			for ix = 0, nx - 1 do
				addZone(S, ix * CELL, iy * CELL, zs[f])
			end
		end
	end

	for f = 0, #zs - 1 do
		for iy = 0, ny - 1 do
			for ix = 0, nx - 1 do
				local i = (f * ny + iy) * nx + ix + 1

				if ix < nx - 1 then addLink(L, i, i + 1) end
				if iy < ny - 1 then addLink(L, i, i + nx) end
			end
		end
	end

	return S, L
end

local function set(list)
	local t = {}

	for _, c in ipairs(list) do t[c] = true end

	return t
end

local function sameList(a, b)
	if #a ~= #b then return false end

	for k = 1, #a do
		if a[k] ~= b[k] then return false end
	end

	return true
end

return ({
	groupName = "NavMeshNG navshow selection (shared, pure)",
	beforeEach = function()
		if not NavMeshNG.NavShowSel then NavMeshNG.Include("navmeshng/sh_navshowsel.lua") end
		Sel = NavMeshNG.NavShowSel
	end,
	cases = {
		{
			name = "e. a link is drawn between the closest edges of the two areas, never from the centre and never inside an area (LinkEnds)",
			func = function()
				local S = newSide()
				local c = addZone(S, 0, 0, 0)      -- 1: x -32..32, y -32..32
				local e = addZone(S, 64, 0, 0)     -- 2: touches c on its east edge (x = 32)
				local o = addZone(S, 64, 40, 0)    -- 3: east neighbour shifted 40 u north: shares y 8..32 with c
				local g = addZone(S, 164, 0, 0)    -- 4: a gap of 100 u east of c (x 132..196)
				local d = addZone(S, 64, 64, 0)    -- 5: diagonal: touches c at the corner (32, 32)
				local s = addZone(S, 0, 0, 100)    -- 6: right above c, 100 u higher (a drop)

				-- touching neighbours: a tick ON the shared edge (x = 32), centred on the middle of what is shared (y = 0), 12 u long
				local ax, ay, az, bx, by = Sel.LinkEnds(S, c, e, 0)
				expect(ax).to.equal(32)
				expect(bx).to.equal(32)
				expect(ay).to.equal(-6)
				expect(by).to.equal(6)

				ax, ay, az, bx, by = Sel.LinkEnds(S, e, c, 0)
				expect(ax).to.equal(32)
				expect(bx).to.equal(32)

				-- shifted neighbour: the tick is centred on the middle of the shared stretch (y 8..32 -> 20)
				ax, ay, az, bx, by = Sel.LinkEnds(S, c, o, 0)
				expect(ax).to.equal(32)
				expect(bx).to.equal(32)
				expect(ay).to.equal(14)
				expect(by).to.equal(26)

				-- a gap (a jump link): from the edge of c toward the facing edge of g (x 132), 60 % of the way: it stays in the gap
				ax, ay, az, bx, by = Sel.LinkEnds(S, c, g, 0)
				expect(ax).to.equal(32)
				expect(ay).to.equal(0)
				expect(bx).to.equal(92)
				expect(by).to.equal(0)
				ax, ay, az, bx, by = Sel.LinkEnds(S, g, c, 0)
				expect(ax).to.equal(132)
				expect(bx).to.equal(72)

				-- a diagonal: they meet at a corner, which is a point
				ax, ay, az, bx, by = Sel.LinkEnds(S, c, d, 0)
				expect(ax).to.equal(32)
				expect(ay).to.equal(32)
				expect(bx).to.equal(32)
				expect(by).to.equal(32)

				-- a drop: the line is the vertical between the two floors (c's floor 0 up to 60 % of the way to s's floor 100)
				local bz
				ax, ay, az, bx, by, bz = Sel.LinkEnds(S, c, s, 0)
				expect(ax).to.equal(0)
				expect(ay).to.equal(0)
				expect(az).to.equal(0)
				expect(bx).to.equal(0)
				expect(by).to.equal(0)
				expect(bz).to.equal(60)
			end
		},
		{
			name = "f. LinkEnds follows the slope of the area and the lift",
			func = function()
				local S = newSide()
				local lo = addZone(S, 0, 0, 0)
				local hi = addZone(S, 64, 0, 0)
				S.zNW[lo], S.zNE[lo], S.zSE[lo], S.zSW[lo] = 0, 0, 64, 64
				S.zNW[hi], S.zNE[hi], S.zSE[hi], S.zSW[hi] = 0, 0, 64, 64
				local _, ay, az, _, by, bz = Sel.LinkEnds(S, lo, hi, 2)
				-- the tick is on y -6 .. 6: the floor there is 26 .. 38, plus the lift of 2
				expect(math.abs(ay + 6) < 0.001).to.beTrue()
				expect(math.abs(az - 28) < 0.001).to.beTrue()
				expect(math.abs(by - 6) < 0.001).to.beTrue()
				expect(math.abs(bz - 40) < 0.001).to.beTrue()
			end
		},
		{
			name = "f2. the net coordinate: half a unit, clamped to the 18 bits of the message, and read back exactly",
			func = function()
				expect(Sel.Q(0)).to.equal(0)
				expect(Sel.Q(10.26)).to.equal(21) -- 10.5 u
				expect(Sel.Unq(Sel.Q(10.26))).to.equal(10.5)
				expect(Sel.Unq(Sel.Q(-16384))).to.equal(-16384)
				expect(Sel.Q(1e9)).to.equal(131071)
				expect(Sel.Q(-1e9)).to.equal(-131071)
				expect(Sel.ID_BITS).to.equal(18)
			end
		},
		{
			name = "a. the cap is hit: the links kept are the nearest to the player, not the first of the list",
			func = function()
				local S, Lk = gridMesh(40, 40, {0})
				local cfg = {radius = 3000, maxDraw = 100}
				local eye = Vector(20 * CELL, 20 * CELL, 0)
				local res = Sel.Select(S, Lk, cfg, eye)
				expect(res.nl).to.equal(300) -- 3 x the cap
				local picked = set(res.links)
				local far, near = -1, math.huge

				for k = 1, Lk.n do
					local i = Lk.i[k]
					local dx, dy = S.cx[i] - eye.x, S.cy[i] - eye.y
					local d2 = dx * dx + dy * dy

					if d2 <= 3000 * 3000 then
						if picked[k] then
							far = math.max(far, d2)
						else
							near = math.min(near, d2)
						end
					end
				end

				expect(far <= near).to.beTrue()

				-- and the link of the area under the player's feet is there
				local under = (20 * 40 + 20) + 1
				local found = false

				for k = 1, Lk.n do
					if Lk.i[k] == under and picked[k] then found = true end
				end

				expect(found).to.beTrue()
			end
		},
		{
			name = "b. one radius for the three axes: an area 350 u above is out with a radius of 300 and in with 2500; the order is the real distance (the vertical counts in full)",
			func = function()
				local S, L = newSide(), newLinks()
				local P = addZone(S, 0, 0, 0)
				local H = addZone(S, 200, 0, 0) -- 200 u aside, same floor
				local U2 = addZone(S, 0, 0, 250) -- the floor above, 250 u over his head
				local U = addZone(S, 0, 0, 350)
				local eye = Vector(0, 0, 0)

				local function drawn(cfg)
					local t = {}
					local res = Sel.Select(S, L, cfg, eye)

					for k = 1, res.n do t[res.codes[k]] = true end

					return t
				end

				local near = drawn({radius = 300, maxDraw = 50})
				expect(near[P] and near[H] and near[U2]).to.beTrue()
				expect(near[U]).to.beNil() -- 350 > 300: outside the box, whatever the horizontal distance

				local wide = drawn({radius = 2500, maxDraw = 50})
				expect(wide[U]).to.beTrue()

				-- the order: with a cap of 2 the area 200 u aside is kept before the one 250 u above (real distances: the vertical is not damped)
				local two = Sel.Select(S, L, {radius = 2500, maxDraw = 2}, eye)
				expect(two.codes[1]).to.equal(P)
				expect(two.codes[2]).to.equal(H)
			end
		},
		{
			name = "b2. the test is the exact sphere inside the box: a corner of the box is out; links follow the same rule on the start area",
			func = function()
				local S, L = newSide(), newLinks()
				local IN = addZone(S, 800, 0, 400) -- 640 000 + 160 000 = 800 000 <= 1 000 000
				local CORNER = addZone(S, 800, 0, 700) -- inside the box (|dz| 700 <= 1000) but 640 000 + 490 000 > 1 000 000
				addLink(L, IN, CORNER)
				addLink(L, CORNER, IN)
				local res = Sel.Select(S, L, {radius = 1000, maxDraw = 50}, Vector(0, 0, 0))
				expect(res.n).to.equal(1)
				expect(res.codes[1]).to.equal(IN)
				expect(res.nl).to.equal(1)
				expect(res.links[1]).to.equal(1) -- the link that starts at IN, not the one that starts at CORNER
			end
		},
		{
			name = "c. the 2D grid chooses exactly what the brute force chooses (random meshes, eyes, radii, caps)",
			func = function()
				math.randomseed(20261214)
				local usedGrid = 0

				for _ = 1, 6 do
					local S, L = newSide(), newLinks()

					for _ = 1, 700 do
						addZone(S, math.random(-9000, 9000), math.random(-9000, 9000), math.random(0, 3) * 280 + math.random(-20, 20))
					end

					for _ = 1, 1500 do
						addLink(L, math.random(1, 700), math.random(1, 700))
					end

					for _ = 1, 8 do
						local cfg = {radius = math.random(500, 7000), maxDraw = math.random(20, 900)}
						local eye = Vector(math.random(-9000, 9000), math.random(-9000, 9000), math.random(-100, 900))
						local grid = Sel.Select(S, L, cfg, eye)
						cfg.noGrid = true
						local brute = Sel.Select(S, L, cfg, eye)
						expect(brute.used).to.equal("brute")
						expect(sameList(grid.codes, brute.codes)).to.beTrue()
						expect(sameList(grid.links, brute.links)).to.beTrue()
						expect(grid.cut).to.equal(brute.cut)
						expect(grid.nl).to.equal(brute.nl)

						if grid.used == "grid" then usedGrid = usedGrid + 1 end
					end
				end

				expect(usedGrid > 0).to.beTrue()
			end
		},
		{
			name = "c2. a mesh that grows while it arrives (the net messages): the grid follows, an area added later is found, a new mesh replaces the old one",
			func = function()
				local S, L = newSide(), newLinks()

				for k = 1, 50 do addZone(S, k * 100, 0, 0) end

				local cfg = {radius = 2500, maxDraw = 500}
				local eye = Vector(0, 0, 0)
				expect(Sel.Select(S, L, cfg, eye).n).to.equal(25)
				addZone(S, 50, 0, 0)
				expect(Sel.Select(S, L, cfg, eye).n).to.equal(26)
				S = newSide() -- a new mesh (the client's reset replaces the tables)
				addZone(S, 10, 0, 0)
				expect(Sel.Select(S, L, cfg, eye).n).to.equal(1)
			end
		},
		{
			name = "d. the grid reads less than half of what the brute force reads on a mesh of 13 700 areas (times printed)",
			func = function()
				local S, L = gridMesh(83, 83, {0, 300})
				local eye = Vector(41 * CELL, 41 * CELL, 10)
				local base = {radius = 2500, maxDraw = 1500}
				local t0 = SysTime()
				local gridRes = Sel.Select(S, L, base, eye) -- the first call builds the grid
				local first = (SysTime() - t0) * 1000
				t0 = SysTime()
				gridRes = Sel.Select(S, L, base, eye)
				local gridMs = (SysTime() - t0) * 1000
				base.noGrid = true
				t0 = SysTime()
				local bruteRes = Sel.Select(S, L, base, eye)
				local bruteMs = (SysTime() - t0) * 1000
				print(string.format("NAVSHOWSEL timing: %d areas, first selection %.1f ms, grid %.2f ms, brute force %.2f ms; read %s against %s", S.n, first, gridMs, bruteMs, tostring(gridRes.visited), tostring(bruteRes.visited)))
				expect(gridRes.used).to.equal("grid")
				expect(bruteRes.used).to.equal("brute")
				expect(bruteRes.visited).to.equal(S.n + L.n)
				expect(gridRes.visited * 2 < bruteRes.visited).to.beTrue()
				expect(gridRes.n).to.equal(bruteRes.n)
			end
		}
	}
})
