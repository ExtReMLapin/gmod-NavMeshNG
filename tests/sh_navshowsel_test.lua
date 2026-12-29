-- The pure choice of what the navmesh viewer draws (lua/navmeshng/sh_navshowsel.lua; the client file cl_navshow.lua calls it). GLuaTest format, server realm, no screen.
-- Ported from the choice of the old comparison view (one mesh now, no before/after), with the lessons the owner paid for on a 13 700-area mesh:
--   a. to d. the mesh is cut into blocks (Blocks, Grow, Near): every area within the ONE distance (three axes, owner 2026-12-14) is in a block that is drawn, the nearest blocks first, up to the cap; the choice reads
--      blocks, never areas (until 2026-12-29 the areas were sorted again twice a second: 105 ms on 63 000 of them, a stutter)
--   e. a link is drawn between the closest edges of two areas, never from the centre and never inside an area (LinkEnds)
--   f. the quantised coordinate of the net message (Q / Unq)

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
			name = "a. every area within the radius is in a block that is drawn, and no block is there that the radius does not touch (random meshes, eyes, radii); a link is in the block of the area it starts from",
			func = function()
				math.randomseed(20261214)
				local left = 0

				for _ = 1, 6 do
					local S, L = newSide(), newLinks()

					for _ = 1, 700 do addZone(S, math.random(-9000, 9000), math.random(-9000, 9000), math.random(0, 3) * 280 + math.random(-20, 20)) end
					for _ = 1, 1500 do addLink(L, math.random(1, 700), math.random(1, 700)) end

					for _ = 1, 8 do
						local cfg = {radius = math.random(500, 7000), maxDraw = 20000}
						local eye = Vector(math.random(-9000, 9000), math.random(-9000, 9000), math.random(-100, 900))
						local T = Sel.Blocks(Sel.SizeFor(cfg.radius))
						expect(Sel.Grow(T, S, L, 1e6)).to.beTrue()
						local near = Sel.Near(T, eye, cfg)
						local areas, links = {}, {}

						for k = 1, near.n do
							for _, i in ipairs(near[k].areas) do expect(areas[i]).to.beNil() areas[i] = true end
							for _, l in ipairs(near[k].links) do expect(links[l]).to.beNil() links[l] = true end
						end

						for i = 1, S.n do
							local d = Vector(S.cx[i], S.cy[i], S.cz[i]):Distance(eye)
							if d <= cfg.radius then expect(areas[i]).to.beTrue() else left = left + (areas[i] and 0 or 1) end
							if d > cfg.radius + T.size * 1.8 + 100 then expect(areas[i]).to.beNil() end -- the diagonal of a cube, and an area that sticks out of it
						end

						for l = 1, L.n do expect(links[l]).to.equal(areas[L.i[l]]) end

						expect(near.areas).to.equal(table.Count(areas))
						expect(near.links).to.equal(table.Count(links))
						expect(near.cut).to.beFalse()
					end
				end

				expect(left > 1000).to.beTrue() -- the radius does leave areas out
			end
		},
		{
			name = "b. the cap: no more areas than it, whole blocks, the nearest ones; the block under the player's feet is always there",
			func = function()
				local S, L = gridMesh(60, 60, {0})
				local T = Sel.Blocks(512)
				Sel.Grow(T, S, L, 1e6)
				local eye = Vector(30 * CELL, 30 * CELL, 0)
				local near = Sel.Near(T, eye, {radius = 3000, maxDraw = 500})
				expect(near.cut).to.beTrue()
				expect(near.areas <= 500 and near.areas > 400).to.beTrue()
				local far, picked = 0, {}

				for k = 1, near.n do
					picked[near[k]] = true
					expect(near[k].d2 >= far).to.beTrue()
					far = near[k].d2
				end

				for _, b in ipairs(T.list) do
					if not picked[b] then expect(Sel.Dist2(b, eye.x, eye.y, eye.z) >= far).to.beTrue() end
				end

				local one = Sel.Near(T, eye, {radius = 3000, maxDraw = 1})
				expect(one.n).to.equal(1)
				expect(one[1].d2).to.equal(0)
			end
		},
		{
			name = "b2. one radius for the three axes: the floor 1500 u above is out with a radius of 600 and in with 2500",
			func = function()
				local S, L = newSide(), newLinks()
				addZone(S, 0, 0, 0)
				addZone(S, 0, 0, 1500)

				for _, c in ipairs({{600, 1}, {2500, 2}}) do
					local T = Sel.Blocks(Sel.SizeFor(c[1]))
					Sel.Grow(T, S, L, 100)
					expect(Sel.Near(T, Vector(0, 0, 0), {radius = c[1], maxDraw = 50}).areas).to.equal(c[2])
				end
			end
		},
		{
			name = "c. a mesh that grows while it arrives: a little at each call, a link waits for its two areas, nothing is put twice, and once all is in a call says so",
			func = function()
				local S, L = newSide(), newLinks()
				local T = Sel.Blocks(512)
				addZone(S, 0, 0, 0)
				addLink(L, 1, 2)
				expect(Sel.Grow(T, S, L, 100)).to.beTrue()
				expect(T.nA .. " " .. T.nL).to.equal("1 0")
				expect(Sel.Grow(T, S, L, 100)).to.beFalse()
				for k = 1, 50 do addZone(S, k * 100, 0, 0) end
				expect(Sel.Grow(T, S, L, 20)).to.beTrue()
				expect(T.nA .. " " .. T.nL).to.equal("21 0")
				expect(Sel.Grow(T, S, L, 100)).to.beTrue()
				expect(T.nA .. " " .. T.nL).to.equal("51 1")
				expect(Sel.Grow(T, S, L, 100)).to.beFalse()
				local near = Sel.Near(T, Vector(0, 0, 0), {radius = 20000, maxDraw = 500})
				expect(near.areas .. " " .. near.links).to.equal("51 1")
			end
		},
		{
			name = "g. the arrow of a one-way link goes from its area into the other: through the border when they touch or are a step apart, down the drop, over the gap",
			func = function()
				local S = newSide()
				addZone(S, 0, 0, 0)
				addZone(S, 64, 0, 0) -- touches 1
				addZone(S, 0, 64, 10) -- a step up from 1
				addZone(S, 200, 0, 0) -- 104 u after 2
				addZone(S, 0, 0, -300) -- under 1

				local function arrow(i, j)
					local t = {Sel.Arrow(S, i, j, 0)}
					for k = 1, 6 do t[k] = math.Round(t[k], 2) end
					return table.concat(t, " ")
				end

				expect(arrow(1, 2)).to.equal("16 0 0 48 0 0")
				expect(arrow(2, 1)).to.equal("48 0 0 16 0 0")
				expect(arrow(1, 3)).to.equal("0 16 0 0 48 10")
				expect(arrow(2, 4)).to.equal("96 0 0 168 0 0")
				expect(arrow(1, 5)).to.equal("0 0 0 0 0 -300")

				local head = Sel.ArrowHead(Vector(0, 0, 0), Vector(100, 0, 0))
				expect(#head).to.equal(2)
				for _, q in ipairs(head) do
					expect(q[1]).to.equal(Vector(100, 0, 0)) -- the tip
					expect(q[2].x < 100 and q[4].x < 100).to.beTrue()
				end
				expect(#Sel.ArrowHead(Vector(1, 1, 1), Vector(1, 1, 1))).to.equal(0)
			end
		},
		{
			name = "g2. BUG: the head of an arrow is its own: the caller uses its two points again for the next arrow (d1_canals_12: every head was stretched across the canal to the last one)",
			func = function()
				local a, b = Vector(0, 0, 0), Vector(40, 0, 0)
				local heads = Sel.ArrowHead(a, b)
				b:SetUnpacked(5000, 5000, 5000)
				a:SetUnpacked(-5000, 0, 0)

				for _, quad in ipairs(heads) do
					for _, p in ipairs(quad) do expect(p:Distance(Vector(40, 0, 0)) <= 20).to.beTrue() end
				end

				expect(#heads).to.equal(2)
			end
		},
		{
			name = "i. the marks of an area: all of them are told, the colour is that of the first one that has one, the others are drawn with it (owner, 2026-12-29: a colour or a drawing for each flag)",
			func = function()
				local function area(flags, blocked)
					return {GetAttributes = function() return flags end, IsBlocked = function() return blocked == true end}
				end

				local B = Sel.BIT
				expect(Sel.MarksOf(area(0))).to.equal(0)
				expect(Sel.MarksOf(area(128 + 1))).to.equal(B.avoid + B.crouch)
				expect(Sel.MarksOf(area(0, true))).to.equal(B.blocked)
				expect(Sel.MarksOf(area(8192 + 16384))).to.equal(0) -- of the engine's generator: nobody needs to see them
				expect(Sel.MarksOf(area(0x40000000 + 2))).to.equal(B.elevator + B.jump)

				local all = 0
				for _, m in ipairs(Sel.MARKS) do all = all + (m.flag or 0) end
				expect(Sel.MarksOf(area(all, true))).to.equal(2 ^ #Sel.MARKS - 1)
				expect(2 ^ Sel.MARK_BITS >= 2 ^ #Sel.MARKS).to.beTrue()

				expect(Sel.ColorOf(0)).to.equal(Sel.GREEN)
				expect(Sel.ColorOf(B.jump)).to.equal(Sel.GREEN) -- a symbol, the floor is a floor like any other
				expect(Sel.ColorOf(B.avoid + B.crouch + B.cliff)).to.equal(Sel.MARKS[2].color)
				expect(Sel.ColorOf(B.cliff + B.stairs)).to.equal(Sel.ColorOf(B.stairs))
			end
		},
		{
			name = "i2. the drawing of the marks: each has its own, inside the area and on its floor, and several are drawn together",
			func = function()
				local S = newSide()
				S.marks = {}
				addZone(S, 0, 0, 10)

				local function draw(mask)
					S.marks[1] = mask
					return Sel.Hatch(S, 1)
				end

				expect(#draw(0)).to.equal(0)
				local seen, sum, together = {}, 0, 0

				for k, m in ipairs(Sel.MARKS) do
					local lines = draw(2 ^ (k - 1))

					if m.key ~= "blocked" then -- its colour is enough
						expect(#lines > 0).to.beTrue()
						local text = {}

						for _, l in ipairs(lines) do
							for q = 1, 4, 3 do
								expect(math.abs(l[q]) <= 32.01 and math.abs(l[q + 1]) <= 32.01).to.beTrue()
								expect(l[q + 2]).to.equal(10)
							end

							text[#text + 1] = string.format("%.1f %.1f %.1f %.1f", l[1], l[2], l[4], l[5])
						end

						text = table.concat(text, ",")
						expect(seen[text]).to.equal(nil) -- not the drawing of another mark
						seen[text] = m.key
					end

					sum = sum + #lines
					together = together + 2 ^ (k - 1)
				end

				expect(#draw(together)).to.equal(sum)
				-- a big area does not get thousands of lines
				S.x0[1], S.y0[1], S.x1[1], S.y1[1] = 0, 0, 4000, 4000
				expect(#draw(Sel.BIT.avoid) <= 2 * Sel.MAX_HATCH).to.beTrue()
			end
		},
		{
			name = "h. the links of an area are changed in place: fewer, more than it had, and back",
			func = function()
				local L = Sel.NewLinks()
				for _, l in ipairs({{1, 2}, {1, 3}, {2, 1}, {3, 1}}) do Sel.AddLink(L, l[1], l[2], false) end

				local function of(i)
					local out = {}
					for k = 1, L.n do if L.i[k] == i and L.j[k] ~= i then out[#out + 1] = L.j[k] .. (L.one[k] and "!" or "") end end
					return table.concat(out, " ")
				end

				Sel.SetLinks(L, 1, {{3, true}})
				expect(of(1)).to.equal("3!")
				Sel.SetLinks(L, 1, {{2, false}, {3, false}, {4, true}, {5, true}})
				expect(of(1)).to.equal("2 3 4! 5!")
				expect(L.n).to.equal(6)
				Sel.SetLinks(L, 1, {})
				Sel.SetLinks(L, 1, {{2, false}, {3, false}, {6, false}})
				expect(of(1)).to.equal("2 3 6")
				expect(L.n).to.equal(6)
				expect(of(2) .. " " .. of(3)).to.equal("1 1")
				Sel.SetLinks(L, 9, {{1, true}}) -- an area that had none
				expect(of(9)).to.equal("1!")
			end
		},
		{
			name = "d. 60 000 areas and 240 000 links: choosing the blocks sorts a few hundred of them (times printed)",
			func = function()
				local S, L = gridMesh(173, 173, {0, 300})
				local T = Sel.Blocks(Sel.SizeFor(14649))
				local t0 = SysTime()
				Sel.Grow(T, S, L, 1e7)
				local grow = (SysTime() - t0) * 1000
				t0 = SysTime()
				local near = Sel.Near(T, Vector(86 * CELL, 86 * CELL, 10), {radius = 14649, maxDraw = 15985})
				print(string.format("NAVSHOWSEL timing: %d areas, %d links in %d blocks: %.1f ms once, then %.3f ms a choice (%d blocks)", S.n, L.n, #T.list, grow, (SysTime() - t0) * 1000, near.n))
				expect(#T.list < 400).to.beTrue()
				expect(near.areas > 14000 and near.areas <= 15985).to.beTrue()
			end
		}
	}
})
