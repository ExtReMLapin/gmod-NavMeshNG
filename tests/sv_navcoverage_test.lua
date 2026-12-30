-- NM-15 (agent fcoverage, 2026-11-27): the floor our generator misses with seed=spawns. Measured on rp_downtown (tests/jobs/navmesh_coverage_causes_job.lua): of the engine's
-- floor points our mesh missed, half were within one cell of one of our areas (the area stopped on its last cell centre: NG.EdgeReach) and half were rooms and storeys no seed
-- reached (the BSP floor faces as the last seeds: NavMeshNG.NavBsp, NG.BuildSeeds spec.floorPoints). Pure: synthetic worlds (the seam of sv_navgen_test.lua) and a BSP built in memory.

local NG, NP, NB, NM
local HALF, STEP = 13, 18

-- walls {x0, y0, x1, y1, z0, z1} on a flat floor at height 0, except the boxes `pads` {x0, y0, x1, y1, z}: a raised floor (a drop around it); `holes` have no floor
local function world(walls, pads, holes)
	pads, holes = pads or {}, holes or {}
	local W = {}

	local function floorAt(x, y, zHint)
		for _, h in ipairs(holes) do
			if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return nil end
		end

		local best

		for _, p in ipairs(pads) do
			if x >= p[1] and x <= p[3] and y >= p[2] and y <= p[4] and p[5] <= zHint + 20 and p[5] >= zHint - 64 then best = p[5] end
		end

		if best then return best end
		if 0 <= zHint + 20 and 0 >= zHint - 64 then return 0 end

		return nil
	end

	function W.fits(x, y, z)
		for _, b in ipairs(walls) do
			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	W.floor = floorAt

	function W.below(x, y, zFrom)
		local z = floorAt(x, y, zFrom - 20)

		if z then return z, true end

		return nil, "none"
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

local function plan(W, seeds)
	local G = NG.Sample(W, seeds, {cell = 26})
	local R = NG.Rectangles(G, {})
	local L = NG.Links(G, R, {})

	return G, R, L
end

-- the rectangle of R that holds the cell at (x, y) (floor 0)
local function rectAt(G, R, x, y, z)
	local c = NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), z or 0)

	return c and R.id[c]
end

-- little-endian writers for a BSP built in memory
local function i32(v)
	if v < 0 then v = v + 4294967296 end

	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end

local function u16(v) if v < 0 then v = v + 65536 end return string.char(v % 256, math.floor(v / 256) % 256) end

local function f32(v)
	if v == 0 then return "\0\0\0\0" end

	local sign = 0

	if v < 0 then sign, v = 128, -v end

	local m, e = math.frexp(v)
	local exp = e + 126
	local mant = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(mant % 256, math.floor(mant / 256) % 256, (exp % 2) * 128 + math.floor(mant / 65536), sign + math.floor(exp / 2))
end

-- a BSP with lumps {[n] = string}; returns the file as a string
local function bspFile(lumps)
	local header, body, ofs = {"VBSP", i32(20)}, {}, 1036

	for n = 0, 63 do
		local s = lumps[n] or ""
		header[#header + 1] = i32(#s > 0 and ofs or 0) .. i32(#s) .. i32(0) .. "\0\0\0\0"
		body[#body + 1] = s
		ofs = ofs + #s
	end

	header[#header + 1] = i32(1)

	return table.concat(header) .. table.concat(body)
end

local function reader(s)
	return function(ofs, len) return s:sub(ofs + 1, ofs + len) end
end

-- faces: {verts = {{x, y, z}, ...}, normal = {nx, ny, nz}, dist, side, flags, disp}; disps: {start, power, verts = {{vx, vy, vz, dist}, ...}}
-- own: how many of the last faces are not the world's but those of model 1, a brush entity
local function makeBsp(faces, disps, own)
	local planes, verts, edges, surf, texinfo, flist, dinfo, dverts = {}, {}, {i32(0)}, {}, {}, {}, {}, {}
	local nv, ne = 0, 1

	for k, f in ipairs(faces) do
		planes[#planes + 1] = f32(f.normal[1]) .. f32(f.normal[2]) .. f32(f.normal[3]) .. f32(f.dist) .. i32(0)
		texinfo[#texinfo + 1] = string.rep("\0", 64) .. i32(f.flags or 0) .. i32(0)
		local first = #surf

		for i, v in ipairs(f.verts) do
			verts[#verts + 1] = f32(v[1]) .. f32(v[2]) .. f32(v[3])
			local a, b = nv + i - 1, nv + (i % #f.verts)
			edges[#edges + 1] = u16(a) .. u16(b)
			surf[#surf + 1] = i32(ne)
			ne = ne + 1
		end

		nv = nv + #f.verts
		flist[#flist + 1] = u16(k - 1) .. string.char(f.side or 0) .. "\0" .. i32(first) .. u16(#f.verts) .. u16(k - 1) .. u16(f.disp or -1) .. u16(0) .. string.rep("\0", 40)
	end

	local vstart = 0

	for _, d in ipairs(disps or {}) do
		dinfo[#dinfo + 1] = f32(d.start[1]) .. f32(d.start[2]) .. f32(d.start[3]) .. i32(vstart) .. i32(0) .. i32(d.power) .. string.rep("\0", 176 - 24)

		for _, v in ipairs(d.verts) do
			dverts[#dverts + 1] = f32(v[1]) .. f32(v[2]) .. f32(v[3]) .. f32(v[4]) .. f32(0)
		end

		vstart = vstart + #d.verts
	end

	local L = NB.LUMP
	own = own or 0
	local model = string.rep("\0", 36) .. i32(0) .. i32(0) .. i32(#faces - own)
	if own > 0 then model = model .. string.rep("\0", 36) .. i32(0) .. i32(#faces - own) .. i32(own) end

	return bspFile({[L.PLANES] = table.concat(planes), [L.VERTEXES] = table.concat(verts), [L.EDGES] = table.concat(edges), [L.SURFEDGES] = table.concat(surf),
		[L.TEXINFO] = table.concat(texinfo), [L.FACES] = table.concat(flist), [L.MODELS] = model, [L.DISPINFO] = table.concat(dinfo), [L.DISP_VERTS] = table.concat(dverts)})
end

local function square(x0, y0, x1, y1, z)
	return {{x0, y0, z}, {x1, y0, z}, {x1, y1, z}, {x0, y1, z}}
end

return ({
	groupName = "NM-15 navmesh coverage (edge reach, BSP floor seeds)",
	beforeAll = function()
		if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
		if not NavMeshNG.NavBsp then NavMeshNG.Include("navmeshng/navgen/sv_navbsp.lua") end

		NG, NP, NB, NM = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.NavBsp, NavMeshNG.NavMem
	end,
	cases = {
		{
			name = "NM-15 EdgeReach: an open side next to a wall reaches the last place the body fits (13 u from the wall), not only its outer cell centre",
			func = function()
				-- a room 0..260 x 0..104: the body fits for x in [13, 247]; the cell centres are 26..234, so before the fix the area ends at x = 234 (13 u short) and x = 26
				local W = world(ring(0, 0, 260, 104))
				local G, R, L = plan(W, {{130, 52, 0}})
				local r = rectAt(G, R, 130, 52)
				local x0, _, x1 = NG.Bounds(G, R, L, r)

				expect(x1).to.equal(234)
				expect(x0).to.equal(26)

				local pushed = NG.EdgeReach(W, G, R, L, {})
				x0, _, x1 = NG.Bounds(G, R, L, r)

				expect(pushed).to.beGreaterThan(0)
				-- 0.9 and 0.6 of a cell put the body in the wall, 0.3 (7.8 u) fits: 241.8 and 18.2
				expect(x1).to.beBetween(241, 247)
				expect(x0).to.beBetween(13, 19)
				-- the band along the wall is now inside the area, and no edge is in the wall's half body
				expect(x1 <= 247 and x0 >= 13).to.beTrue()
			end
		},
		{
			name = "T10 EdgeReach: along a brink the body stands beside the line of the area; a side goes no further where that line has no floor",
			func = function()
				-- the floor starts at y = 5 up to x = 100, at the wall after it: the cells of the row y = 0 hold the body at y = 6.5 there, on their centre further on
				local W = world(ring(0, -60, 260, 104), nil, {{-100, -100, 100, 5}})
				local G = NG.Sample(W, {{180, 52, 0}}, {cell = 26, nudge = true})
				local R = NG.Rectangles(G, {})
				local L = NG.Links(G, R, {})
				local nudged, bad = 0, {}

				for c = 1, G.count do nudged = nudged + (G.oy[c] and 1 or 0) end

				expect(nudged).to.beGreaterThan(0)
				NG.EdgeReach(W, G, R, L, {})

				for i = 1, R.count do
					for d = 1, 4 do
						local e = R.rch[(i - 1) * 4 + d]

						for c = 1, e and G.count or 0 do
							local out = ({R.x1[i], R.x0[i], R.y1[i], R.y0[i]})[d]

							if R.id[c] == i and (d <= 2 and G.ix[c] or G.iy[c]) == out then
								local x, y = (G.ix[c] + ({1, -1, 0, 0})[d] * e) * 26, (G.iy[c] + ({0, 0, 1, -1})[d] * e) * 26
								if W.floor(x, y, 0) == nil then bad[#bad + 1] = x .. " " .. y end
							end
						end
					end
				end

				expect(#bad .. ": " .. tostring(bad[1])).to.equal("0: nil")
			end
		},
		{
			name = "NM-15 EdgeReach: a side over a drop, and a side with a cell beyond it (a partial neighbour), are left where they were",
			func = function()
				-- a pad 0..130 x 0..104 at 0 inside a room whose floor beyond x = 130 is a hole (a drop): the east side of the pad must not reach over the void
				local walls = ring(0, 0, 260, 104)
				local W = world(walls, nil, {{131, -50, 300, 200}})
				local G, R, L = plan(W, {{52, 52, 0}})
				local r = rectAt(G, R, 52, 52)
				local _, _, x1 = NG.Bounds(G, R, L, r)
				NG.EdgeReach(W, G, R, L, {})
				local _, _, x1b = NG.Bounds(G, R, L, r)

				-- the floor goes on to the edge of the void (x = 131): the side may reach it, never past it
				expect(x1).to.equal(130)
				expect(x1b <= 131).to.beTrue()

				-- an L-shaped room (a block fills the north-west quarter): a side with a cell beyond part of it goes half a cell at most (the neighbour's area starts there)
				local walls2 = ring(0, 0, 260, 260)
				walls2[#walls2 + 1] = {0, 130, 130, 260, -500, 200}
				local W2 = world(walls2)
				local G3, R3, L3 = plan(W2, {{200, 52, 0}})
				NG.EdgeReach(W2, G3, R3, L3, {})
				local partial = 0

				for i = 1, R3.count do
					for d = 1, 4 do
						local e = R3.rch[(i - 1) * 4 + d]

						if e then
							local x0, y0, xx1, y1 = R3.x0[i], R3.y0[i], R3.x1[i], R3.y1[i]
							local dx, dy = ({1, -1, 0, 0})[d], ({0, 0, 1, -1})[d]
							local beyond = false

							if d <= 2 then
								for y = y0, y1 do if NG.Find(G3, (d == 1 and xx1 or x0) + dx, y, 0) then beyond = true end end
							else
								for x = x0, xx1 do if NG.Find(G3, x, (d == 3 and y1 or y0) + dy, 0) then beyond = true end end
							end

							if beyond then
								partial = partial + 1
								expect(e <= 0.5).to.beTrue()
							end
						end
					end
				end

				-- and no pushed edge puts a body centre in the block or a wall: every area corner is a place where the body fits
				for i = 1, R3.count do
					local x0, y0, x1, y1 = NG.Bounds(G3, R3, L3, i)

					for _, p in ipairs({{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}) do expect(W2.fits(p[1], p[2], 0)).to.beTrue() end
				end
			end
		},
		{
			name = "NM-15 PlanMesh: opt.edgeReach pushes the open sides; without it the plan is the same as before (no R.rch)",
			func = function()
				local W = world(ring(0, 0, 520, 260))
				local spec = {spawns = {{260, 130, 0}}, nodes = {}}
				local off = NP.PlanMesh(W, spec, {cell = 26, memMB = 100000, cap = 100000})
				local on = NP.PlanMesh(W, spec, {cell = 26, memMB = 100000, cap = 100000, edgeReach = true})

				expect(off.R.rch).to.beNil()
				expect(on.stats.edges).to.beGreaterThan(0)
				expect(on.R.count).to.equal(off.R.count)
			end
		},
		{
			name = "NM-15 BuildSeeds: the floor points come LAST, one per column and floor, untrusted and marked extra (seed[5]); a closed room no spawn reaches is sampled from them",
			func = function()
				local walls = ring(0, 0, 260, 260)

				for _, b in ipairs(ring(400, 0, 660, 260)) do walls[#walls + 1] = b end

				local W = world(walls)
				local seeds, st = NG.BuildSeeds(W, {spawns = {{130, 130, 0}}, floorPoints = {{520, 130, 2}, {522, 131, 2}, {130, 130, 2}}}, {cell = 26})

				expect(seeds[1][1]).to.equal(130)
				-- (130, 130) is the spawn's column and floor: a duplicate; (522, 131) the same cell as (520, 130)
				expect(st.floor).to.equal(1)
				expect(st.duplicates).to.equal(2)

				local last = seeds[#seeds]
				expect(last[1]).to.equal(520)
				expect(last[4]).to.beFalse()
				expect(last[5]).to.beTrue()

				local G = NG.Sample(W, seeds, {cell = 26})
				expect(NG.Find(G, 20, 5, 0)).notTo.beNil() -- (520, 130): the closed room is sampled
				-- the memory estimate does not count an extra seed as lattice floor
				expect(NM.SeedSpec(seeds, 400, 26).lattice).to.equal(0)
			end
		},
		{
			name = "NM-15 BuildSeeds: spec.floorSource(yield) is called once when there are no points, and its stats are kept",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local calls = 0
				local _, st = NG.BuildSeeds(W, {spawns = {{130, 130, 0}}, floorSource = function(yield)
					calls = calls + 1

					return {{52, 52, 2}}, {faces = 1}
				end}, {cell = 26})

				expect(calls).to.equal(1)
				expect(st.floor).to.equal(1)
				expect(st.floorStats.faces).to.equal(1)
			end
		},
		{
			name = "NM-15 NavBsp: a floor face gives its centre and the 128 u grid points inside it; a wall, a sky face and a tiny face give none",
			func = function()
				local s = makeBsp({
					{verts = square(0, 0, 256, 256, 64), normal = {0, 0, 1}, dist = 64},
					{verts = {{0, 0, 0}, {0, 256, 0}, {0, 256, 128}, {0, 0, 128}}, normal = {1, 0, 0}, dist = 0},
					{verts = square(1000, 1000, 1256, 1256, 0), normal = {0, 0, 1}, dist = 0, flags = 0x4},
					{verts = square(2000, 2000, 2010, 2010, 0), normal = {0, 0, 1}, dist = 0}
				})
				local bsp = NB.Parse(reader(s))

				expect(bsp).notTo.beNil()
				expect(bsp.version).to.equal(20)
				expect(#bsp.faces).to.equal(4)

				local pts, st = NB.FloorPoints(bsp, {})

				expect(st.floorFaces).to.equal(1)
				-- the centre + the 9 grid points of [0, 256]^2 (0, 128, 256 on both axes)
				expect(#pts).to.equal(10)
				expect(pts[1][1]).to.aboutEqual(128, 0.01)
				expect(pts[1][3]).to.aboutEqual(66, 0.01) -- 2 u above the face
				expect(st.surface).to.aboutEqual(256 * 256, 1)

				for _, p in ipairs(pts) do expect(p[1] <= 256 and p[2] <= 256).to.beTrue() end
			end
		},
		{
			name = "BUG: the top of a round pipe is made of long faces 4 u wide, each smaller than a body: they give their centre too (d1_canals_05, 4303 3991 -312)",
			func = function()
				local s = makeBsp({
					{verts = square(0, 0, 93, 4, 64), normal = {0, 0, 1}, dist = 64},
					{verts = square(1000, 0, 1040, 4, 64), normal = {0, 0, 1}, dist = 64} -- the edge of a crate: short
				})
				local pts, st = NB.FloorPoints(NB.Parse(reader(s)), {})
				local long, short = 0, 0

				for _, p in ipairs(pts) do if p[1] < 500 then long = long + 1 else short = short + 1 end end

				expect(long > 0).to.beTrue()
				expect(short).to.equal(0)
				expect(st.floorFaces).to.equal(1)
			end
		},
		{
			name = "NM-15 NavBsp: a face whose plane looks down or is steeper than 0.7 is not a floor",
			func = function()
				local s = makeBsp({
					{verts = square(0, 0, 256, 256, 100), normal = {0, 0, -1}, dist = -100},
					{verts = square(0, 0, 256, 256, 0), normal = {0, 0.8, 0.6}, dist = 0}
				})
				local pts, st = NB.FloorPoints(NB.Parse(reader(s)), {})

				expect(st.floorFaces).to.equal(0)
				expect(#pts).to.equal(0)
			end
		},
		{
			name = "NM-15 NavBsp: the plane of a face looks out of the solid whatever the face's side: the slab under a ceiling is no floor, a ramp stored with side 1 is one",
			func = function()
				-- as vbsp writes them (side = planenum & 1): the four faces of real maps that have their plane within 0.7 of the vertical
				local s = makeBsp({
					{verts = square(0, 0, 256, 256, 0), normal = {0, 0, 1}, dist = 0, side = 0}, -- a floor
					{verts = square(0, 0, 256, 256, 200), normal = {0, 0, -1}, dist = -200, side = 1}, -- a ceiling
					{verts = {{1000, 0, 0}, {1256, 0, 0}, {1256, 256, 192}, {1000, 256, 192}}, normal = {0, -0.6, 0.8}, dist = 0, side = 1}, -- a ramp
					{verts = {{2000, 0, 200}, {2256, 0, 200}, {2256, 256, 392}, {2000, 256, 392}}, normal = {0, 0.6, -0.8}, dist = -160, side = 0} -- under a ramp
				})
				local pts, st = NB.FloorPoints(NB.Parse(reader(s)), {})
				local floor, ceiling, ramp, under = 0, 0, 0, 0

				for _, p in ipairs(pts) do
					if p[1] >= 2000 then under = under + 1 elseif p[1] >= 1000 then ramp = ramp + 1 elseif p[3] > 100 then ceiling = ceiling + 1 else floor = floor + 1 end
				end

				expect("floor " .. floor .. ", ramp " .. ramp .. ", ceiling " .. ceiling .. ", under " .. under).to.equal("floor 10, ramp 7, ceiling 0, under 0")
				expect(st.floorFaces).to.equal(2)
			end
		},
		{
			name = "BUG: a catwalk that is a func_brush gave no seed (d1_canals_01, 668 -995 208): the faces of the brush entities asked for give theirs, where the entity stands and as it is turned; not a face nobody sees",
			func = function()
				local s = makeBsp({
					{verts = square(0, 0, 256, 256, 64), normal = {0, 0, 1}, dist = 64}, -- the world
					{verts = square(0, 0, 200, 60, 8), normal = {0, 0, 1}, dist = 8}, -- the catwalk, around its own origin
					{verts = square(0, 0, 200, 60, 0), normal = {0, 0, -1}, dist = 0}, -- its underside
					{verts = square(500, 0, 700, 60, 8), normal = {0, 0, 1}, dist = 8, flags = 0x80} -- nodraw
				}, nil, 3)

				local function points(at)
					local pts, st = NB.BrushPoints(NB.Parse(reader(s), {brushes = at}), at, {})
					local t = {}
					for _, p in ipairs(pts) do t[#t + 1] = string.format("%d %d %d", math.Round(p[1]), math.Round(p[2]), math.Round(p[3])) end

					return table.concat(t, ", "), st
				end

				expect(#NB.FloorPoints(NB.Parse(reader(s)), {})).to.equal(10) -- the world alone, as before
				expect(#NB.FloorPoints(NB.Parse(reader(s), {brushes = {{model = 1, pos = Vector(), ang = Angle()}}}), {})).to.equal(10)

				-- its centre, and the points of the world's grid of 128 u that are on it
				expect((points({{model = 1, pos = Vector(1000, 2000, 300), ang = Angle()}}))).to.equal("1100 2030 310, 1024 2048 310, 1152 2048 310")
				expect((points({{model = 1, pos = Vector(1000, 2000, 300), ang = Angle(0, 90, 0)}}))).to.equal("970 2100 310")
				expect((points({{model = 1, pos = Vector(1000, 2000, 300), ang = Angle(90, 0, 0)}}))).to.equal("") -- on its side: its top is a wall
				expect((points({{model = 1, pos = Vector(1000, 2000, 300), ang = Angle(0, 0, 180)}}))).to.equal("1100 1970 302") -- upside down: its underside is its top
				expect((points({{model = 1, pos = Vector(), ang = Angle()}, {model = 1, pos = Vector(0, 0, 100), ang = Angle()}}))).to.equal("100 30 10, 0 0 10, 128 0 10, 100 30 110, 0 0 110, 128 0 110")
				expect((points({{model = 7, pos = Vector(), ang = Angle()}}))).to.equal("") -- no such model
			end
		},
		{
			name = "NavBsp.BrushPoints: a railing, a beam or a truss (func_wall, func_brush) gives no seed however long it is and however it lies; a floor as wide as a body does, aslant too. The same beam in the world gives one, as before",
			func = function()
				local function count(verts)
					local face = {verts = verts, normal = {0, 0, 1}, dist = 64}
					local at = {{model = 1, pos = Vector(), ang = Angle()}}
					local world = #NB.FloorPoints(NB.Parse(reader(makeBsp({face}))), {})

					return #NB.BrushPoints(NB.Parse(reader(makeBsp({face}, nil, 1)), {brushes = at}), at, {}), world
				end

				local function strip(long, wide) return {{8, 8, 64}, {8 + long, 8, 64}, {8 + long, 8 + wide, 64}, {8, 8 + wide, 64}} end

				-- the same, turned by 45 degrees
				local function aslant(long, wide)
					local t = strip(long, wide)
					for _, v in ipairs(t) do v[1], v[2] = (v[1] - v[2]) * math.sqrt(0.5), (v[1] + v[2]) * math.sqrt(0.5) end

					return t
				end

				for _, wide in ipairs({1, 8, 13, 20, 24}) do
					for _, shape in ipairs({strip, aslant}) do
						local brush, world = count(shape(496, wide))
						expect(wide .. ": " .. brush).to.equal(wide .. ": 0")
						expect(world > 0).to.beTrue()
					end
				end

				for _, size in ipairs({{28, 28}, {60, 40}, {256, 60}, {1000, 26}, {26, 1000}}) do
					expect((count(strip(size[1], size[2]))) > 0).to.beTrue()
					expect((count(aslant(size[1], size[2]))) > 0).to.beTrue()
				end
			end
		},
		{
			name = "NavBsp.FixedBrushes: the brush entities that stay where they are and that one sees; not a door, a pane, a prop, a brush that is switched off, that is carried by a lift, nor an invisible one",
			func = function()
				local function fake(class, t)
					t = t or {}

					return {name = t.name, IsValid = function() return true end, GetClass = function() return class end, GetParent = function() return t.parent end, GetModel = function() return t.model or "*3" end,
						GetPos = function() return Vector(1, 2, 3) end, GetAngles = function() return Angle(0, 90, 0) end, GetNoDraw = function() return t.off == true end, IsSolid = function() return not t.off end,
						GetRenderMode = function() return t.mode or RENDERMODE_NORMAL end, GetColor = function() return Color(255, 255, 255, t.alpha or 255) end, GetInternalVariable = function() return 0 end, Health = function() return 1 end,
						GetName = function() return "" end}
				end

				local was, list = ents.GetAll, {
					fake("func_brush"), fake("func_wall", {model = "*12"}), fake("func_brush", {mode = RENDERMODE_TRANSCOLOR, alpha = 120}),
					fake("func_door"), fake("func_breakable"), fake("prop_dynamic", {model = "models/a.mdl"}), fake("func_brush", {model = "models/a.mdl"}), fake("func_brush", {off = true}),
					fake("func_brush", {parent = fake("func_tracktrain")}), fake("func_brush", {mode = RENDERMODE_NONE}), fake("func_brush", {mode = RENDERMODE_TRANSTEXTURE, alpha = 0})
				}
				ents.GetAll = function() return list end
				local ok, found = pcall(NB.FixedBrushes)
				ents.GetAll = was
				if not ok then error(found, 0) end

				expect(#found).to.equal(3)
				expect(found[1].model).to.equal(3)
				expect(found[2].model).to.equal(12)
				expect(found[1].pos == Vector(1, 2, 3) and found[1].ang == Angle(0, 90, 0)).to.beTrue()
			end
		},
		{
			name = "a generation of the loaded map starts from the tops of its fixed brush entities too, one that hangs in the air included; not with navmeshng_navgen_entities 0",
			func = function()
				local slab

				for _, e in ipairs(ents.GetAll()) do
					local m = string.match(e:GetModel() or "", "^%*%d+$")
					local size = m and e:OBBMaxs() - e:OBBMins()
					if m and size.x >= 60 and size.y >= 60 and #NB.BrushPoints(NB.WithMap(NB.Parse, {brushes = {{model = tonumber(m:sub(2)), pos = Vector(), ang = Angle()}}}), {{model = tonumber(m:sub(2)), pos = Vector(), ang = Angle()}}, {}) > 0 then slab = m break end
				end

				if not slab then return end -- a map with no large brush that one sees

				local spawn = ents.FindByClass("info_player_start")[1]:GetPos()
				local e = ents.Create("func_brush")
				e:SetModel(slab)
				e:Spawn()
				e:SetPos(e:GetPos() + spawn + Vector(0, 0, 5000) - e:WorldSpaceCenter())
				local a, b = e:WorldSpaceAABB()
				local cvar = NavMeshNG.Cvar
				local entities = 2
				NavMeshNG.Cvar = function(name) if name == "navmeshng_navgen_entities" then return entities end return cvar(name) end

				local function count()
					local n = 0
					for _, p in ipairs((NP.CollectSpec({bspSeeds = true, noAin = true, skybox = false}).floorSource())) do
						if p[1] >= a.x and p[1] <= b.x and p[2] >= a.y and p[2] <= b.y and p[3] >= a.z and p[3] <= b.z + 3 then n = n + 1 end
					end

					return n
				end

				local ok, on, off = pcall(function()
					local n = count()
					entities = 0

					return n, count()
				end)
				NavMeshNG.Cvar = cvar
				e:Remove()
				if not ok then error(on, 0) end
				expect(on > 0).to.beTrue()
				expect(off).to.equal(0)
			end
		},
		{
			name = "NM-15 NavBsp: a displacement gives its own vertices (base quad + offset vector x distance), every 2nd one",
			func = function()
				local verts = {}

				for i = 1, 25 do verts[i] = {0, 0, 1, 10 + i} end -- power 2: 5 x 5 vertices, each raised by its distance

				local s = makeBsp({{verts = square(0, 0, 256, 256, 0), normal = {0, 0, 1}, dist = 0, disp = 0}}, {{start = {0, 0, 0}, power = 2, verts = verts}})
				local pts, st = NB.FloorPoints(NB.Parse(reader(s)), {})

				expect(st.disp).to.equal(1)
				expect(#pts).to.equal(9)
				-- vertex (0, 0) is the start corner: raised by 11, plus the 2 u
				expect(pts[1][1]).to.aboutEqual(0, 0.01)
				expect(pts[1][2]).to.aboutEqual(0, 0.01)
				expect(pts[1][3]).to.aboutEqual(13, 0.01)
				-- the last one is vertex (4, 4) = index 25, at the corner opposite the start
				expect(pts[9][3]).to.aboutEqual(37, 0.01)
			end
		},
		{
			name = "NavBsp: a displacement with a nodraw texture is drawn in the game: it gives its points (d2_coast_11); a flat face with it gives none, nor does one of the sky",
			func = function()
				local verts = {}

				for i = 1, 25 do verts[i] = {0, 0, 1, 0} end

				local function points(flags, disp)
					local s = makeBsp({{verts = square(0, 0, 256, 256, 0), normal = {0, 0, 1}, dist = 0, flags = flags, disp = disp and 0 or nil}}, {{start = {0, 0, 0}, power = 2, verts = verts}})

					return #NB.FloorPoints(NB.Parse(reader(s)), {})
				end

				expect(points(0x480, true)).to.equal(9)
				expect(points(0x480, false)).to.equal(0)
				expect(points(0x4, true)).to.equal(0)
			end
		},
		{
			name = "NM-15 NavBsp: an LZMA lump (the engine tools' header) is unpacked; a file that is not a BSP is refused",
			func = function()
				local plain = string.rep("floor ", 200)
				local packed = util.Compress(plain)
				-- util.Compress: 5 property bytes, 8 bytes of size, the data -> the lump layout: "LZMA", actual size, compressed size, properties, data
				local data = packed:sub(14)
				local lump = "LZMA" .. i32(#plain) .. i32(#data) .. packed:sub(1, 5) .. data

				expect(NB.Lzma(lump)).to.equal(plain)
				expect(NB.Lzma("abcd")).to.equal("abcd")

				local bsp, why = NB.Parse(reader(string.rep("x", 2000)))
				expect(bsp).to.beNil()
				expect(why).to.contain("VBSP")
			end
		},
		{
			name = "NavBsp.GroundNodes: the NPC nodes that the mapper put on the ground, in the order of the file: not those of the air, of a climb or of a hint alone; a value may hold a brace",
			func = function()
				local function ent(class, origin, more)
					return "{\n" .. (more or "") .. '"origin" "' .. origin .. '"\n"classname" "' .. class .. '"\n}\n'
				end

				local text = ent("worldspawn", "0 0 0", '"message" "a } and a { in a value"\n') .. ent("info_node", "875 -1961.5 -768") .. ent("info_node_air", "1 1 1") .. ent("info_node_climb", "2 2 2")
					.. ent("info_hint", "3 3 3") .. ent("Info_Node_Hint", "1e2 0.1 -5", '"nodeid" "7"\n') .. ent("info_node_link", "4 4 4") .. '{\n"classname" "info_node"\n}\n\0'
				local nodes = NB.GroundNodes(reader(bspFile({[0] = text})))
				expect(#nodes).to.equal(2)
				expect(table.concat(nodes[1], " ")).to.equal("875 -1961.5 -768")
				expect(nodes[2][1]).to.equal(100)
				expect(nodes[2][2]).to.equal(NB.Single(0.1)) -- the game keeps a place in single precision
				expect(nodes[2][3]).to.equal(-5)

				local c = util.Compress(text)
				local packed = "LZMA" .. i32(#text) .. i32(#c - 13) .. c:sub(1, 5) .. c:sub(14)
				expect(#NB.GroundNodes(reader(bspFile({[0] = packed})))).to.equal(2)

				expect(#NB.GroundNodes(reader(bspFile({})))).to.equal(0)
				local none, why = NB.GroundNodes(reader("not a map"))
				expect(none).to.beNil()
				expect(isstring(why)).to.beTrue()
				none, why = NB.GroundNodes(reader(bspFile({[0] = text}):sub(1, 1100)))
				expect(none).to.beNil()
				expect(isstring(why)).to.beTrue()
			end
		},
		{
			name = "NavBsp.Fired: what the outputs of the map do to each name; a star at the end takes all the names that begin so, letters in any case; both separators; a value that is no output says nothing",
			func = function()
				local text = '{\n"classname" "trigger_once"\n"OnTrigger" "Wall_1,Break,,0,1"\n"OnTrigger" "wall_1,EnableMotion,,0.1,-1"\n}\n'
					.. '{\n"classname" "logic_relay"\n"OnTrigger" "board*\27Kill\27\0270\27-1"\n"message" "one, two"\n"origin" "1 2 3"\n}\n\0'
				local fired = NB.Fired(reader(bspFile({[0] = text})))
				local function of(name) return table.concat(table.GetKeys(fired(name)), " ") end
				expect(fired("WALL_1")["break"]).to.beTrue()
				expect(fired("wall_1").enablemotion).to.beTrue()
				expect(of("Board_7")).to.equal("kill")
				expect(of("boar")).to.equal("")
				expect(of("one")).to.equal("")
				expect(of("")).to.equal("")

				local none, why = NB.Fired(reader("not a map"))
				expect(none).to.beNil()
				expect(isstring(why)).to.beTrue()
			end
		},
		{
			name = "NavBsp.ByTouch: does somebody who comes near open the door of this name, straight or over relays; a button does not count",
			func = function()
				local function ent(class, name, ...)
					local t = '{\n"classname" "' .. class .. '"\n"targetname" "' .. name .. '"\n'
					for _, o in ipairs({...}) do t = t .. '"OnX" "' .. o .. ',,0,-1"\n' end
					return t .. "}\n"
				end

				local text = ent("trigger_multiple", "", "auto*,Open") .. ent("func_button", "", "garage,Open", "loop,Trigger") .. ent("trigger_once", "", "relay,Trigger", "music,PlaySound", "shut,Close")
					.. ent("logic_relay", "relay", "far,Toggle") .. ent("logic_relay", "loop", "loop,Trigger", "garage,Open") .. "\0"
				local touch = NB.ByTouch(reader(bspFile({[0] = text})))
				expect(touch("Auto_1")).to.beTrue()
				expect(touch("far")).to.beTrue()
				for _, name in ipairs({"garage", "shut", "music", "nobody", ""}) do expect(name .. tostring(touch(name))).to.equal(name .. "false") end

				local none, why = NB.ByTouch(reader("not a map"))
				expect(none).to.beNil()
				expect(isstring(why)).to.beTrue()
			end
		},
		{
			name = "NM-15 NavBsp: the loaded map's file is read (GAME path) and gives floor points",
			func = function()
				local pts, st = NB.MapPoints({})

				expect(pts).notTo.beNil()
				expect(#pts).to.beGreaterThan(100)
				expect(st.floorFaces).to.beGreaterThan(10)
			end
		},
		{
			name = "NM-15 NavBsp: the floor points of the loaded map are above its floors, not in the slabs over its ceilings (the engine says what is solid)",
			func = function()
				local pts = NB.MapPoints({})
				local solid = 0

				for _, p in ipairs(pts) do
					if bit.band(util.PointContents(Vector(p[1], p[2], p[3])), CONTENTS_SOLID) ~= 0 then solid = solid + 1 end
				end

				-- brushes that overlap and the terrain bury some: 1 to 8 % on five maps; with the ceilings 31 % on gm_construct
				expect(solid / #pts).to.beLessThan(0.15)
			end
		},
		{
			name = "NM-15 nudge: a door 40 u wide whose body window (133..147) holds no grid row of the 26 u grid is crossed when the cell may hold the body 6.5 u off its centre",
			func = function()
				-- room A 0..260, a wall 260..280 with a door for y in [120, 160], room B 280..540 (all 0..300 in y)
				local walls = ring(0, 0, 540, 300)
				walls[#walls + 1] = {260, -20, 280, 120, -500, 200}
				walls[#walls + 1] = {260, 160, 280, 320, -500, 200}
				local W = world(walls)
				local off = NG.Sample(W, {{130, 130, 0}}, {cell = 26})
				local on = NG.Sample(W, {{130, 130, 0}}, {cell = 26, nudge = true})

				-- before: room B is never reached (the rows at y 130 and 156 do not fit in the door)
				expect(NG.Find(off, 16, 5, 0)).to.beNil()
				expect(NG.Find(on, 16, 5, 0)).notTo.beNil()

				-- the door cells hold the body inside the door, and every cell's body position fits
				local nudged = 0

				for c = 1, on.count do
					local x, y = NG.CellXY(on, c)

					expect(W.fits(x, y, on.zv[c])).to.beTrue()

					if on.ox[c] or on.oy[c] then nudged = nudged + 1 end
				end

				expect(nudged).to.beGreaterThan(0)
				-- off: no offsets at all (the generator is unchanged without the option)
				expect(next(off.ox)).to.beNil()
				expect(next(off.oy)).to.beNil()
			end
		},
		{
			name = "NM-15 nudge: a seed in a corridor 40 u wide is nudged too, and NudgeShift moves the corridor's area onto the real body line",
			func = function()
				-- a closed corridor y in [120, 160], x in [0, 520]: the body line is y = 140; the grid rows 130 and 156 do not fit
				local W = world(ring(0, 120, 520, 160))
				local G = NG.Sample(W, {{260, 140, 0}}, {cell = 26, nudge = true})

				expect(G.count).to.beGreaterThan(10)

				local R = NG.Rectangles(G, {})
				local L = NG.Links(G, R, {})
				local moved = NG.NudgeShift(G, R)

				expect(moved).to.beGreaterThan(0)

				for i = 1, R.count do
					local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)

					-- the area lies inside the corridor (the body centre band [133, 147] and half a cell around it), not on the grid row at 130 or 156
					expect(y0 >= 120 and y1 <= 160).to.beTrue()
				end

				-- without the option, the seed is rejected
				local G0 = NG.Sample(W, {{260, 140, 0}}, {cell = 26})
				expect(G0.count).to.equal(0)
				expect(G0.seedsRejected).to.equal(1)
			end
		},
		{
			name = "NM-15 convars: navmeshng_navgen_edge_reach, navmeshng_navgen_bsp_seeds, navmeshng_navgen_nudge default 1, navmeshng_navgen_entities default 2",
			func = function()
				expect(GetConVar("navmeshng_navgen_edge_reach"):GetDefault()).to.equal("1")
				expect(GetConVar("navmeshng_navgen_bsp_seeds"):GetDefault()).to.equal("1")
				expect(GetConVar("navmeshng_navgen_nudge"):GetDefault()).to.equal("1")
				expect(GetConVar("navmeshng_navgen_entities"):GetDefault()).to.equal("2")
			end
		}
	}
})
