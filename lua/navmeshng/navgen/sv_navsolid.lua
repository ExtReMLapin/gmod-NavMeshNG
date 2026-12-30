-- NAVSOLID (2026-12-29): THE MAP PROVIDER. The generator asks its world (W, NG.TraceWorld) millions of times whether a body fits, whether it passes and where the floor is; most of the price of a trace is the
-- call into the engine, not the geometry. Here the map file is read once (sv_navbsp.lua: the brushes, the displacements, the static props) into flat arrays, and those questions are answered in Lua.
-- THE RULE: IN DOUBT, ASK THE ENGINE. A contact by a hair, a displacement that is touched, a prop, an obstacle entity, a place out of the map, a long move: the trace of W is asked, so the mesh is the same.
-- What is answered here follows the engine: a body or a line is stopped by a brush when it is inside all its planes (pushed out by the half size of the body), and stops 1/32 u before it.
--
--   NS.Load(read, opt) -> S | nil, why     read(offset, length) -> string, as in sv_navbsp.lua; opt = {mask, zones, yield}. zones = {{x0, y0, z0, x1, y1, z1, planes = {{nx, ny, nz, d}, ...}, line = false}, ...}:
--        a body or a line that touches one is left to the engine (line = false: lines go through it)
--   NS.Map(opt) -> S | nil, why            the loaded map with its static props and, with opt.entities, what stops a body there (the filters of NG.TraceWorld)
--   NS.World(W, S, opt) -> W2              W, with floor, below, fits, fitsLow, sweep and sweepLow answered from S when they can be; opt as NG.TraceWorld; W.counts[name] = {calls, asked}
--   S.Rest / S.Move / S.Down / S.Over      the questions (below); S.stats = {brushes, triangles, zones, items, mb, seconds}

local NS = {}
NavMeshNG.NavSolid = NS

NS.SIZE = 52 -- u: the side of a bucket
NS.REACH = 31 -- u: a bucket lists what is within this of it: half a body and half its move
NS.MODELS = 4096 -- the table of models of the server is not filled further than this (half of what the engine holds)
NS.NO_FILTER = "with navmeshng_navgen_entities 0 the engine's traces stop on every entity, which the map file does not know"
NS.TALL = 40 -- u: half the height of the tallest body that is answered
NS.HAIR = 0.01 -- u: closer to a face than this, the engine's single precision decides
NS.LINE_HAIR = 0.05 -- u: the same for a line: the engine finds the brushes of a line by the halves of the map it crosses
NS.PROP_PAD = 0.5 -- u: how much larger a prop is taken
NS.PROP_PLANES = 16 -- of one piece of a prop
NS.PROP_PIECES = 32 -- a prop of more pieces is taken as its box
NS.EDGE = 16384 -- u: the map cannot be larger
NS.MEM_SHARE = 8 -- of the memory the generator may use (NavMem.CapMB), the map gets one part in this many

local FREE, BLOCKED, ASK = 1, 0, 2
NS.FREE, NS.BLOCKED, NS.ASK = FREE, BLOCKED, ASK

local STOP = 0.03125 -- DIST_EPSILON: how far before a face the engine stops a body, and how far before one it says that the body has left (at the face itself for a brush of six straight sides): the two are told apart from PAD before to HAIR after
local PAD = STOP + NS.HAIR
local STEEP = 0.1 -- a triangle that looks up less than this is left to the engine: its height is not precise, or it is seen from behind
local SKIN = 0.05 -- u: a triangle and a body closer than this, or less deep in one another, are left to the engine
local LIFT = 0.0012 -- a triangle this part of a line's length over its start is still met by the engine (it takes 0.001)
local FLAT = 0.001 -- a side whose axis is that of the face says nothing more than the face
local floor, ceil, abs, max, min, sqrt, huge = math.floor, math.ceil, math.abs, math.max, math.min, math.sqrt, math.huge
local band, rshift, tobit = bit.band, bit.rshift, bit.tobit

local single = NavMeshNG.Require("NavBsp").Single

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Reading

-- the triangles of the displacements that stop something: their corners in vx, vy, vz, and for each the three numbers of its corners; hull, ray: does it stop a body, a line
local function triangles(read, opt)
	local NB = NavMeshNG.Require("NavBsp")
	local bsp, why = NB.Parse(read, opt)

	if not bsp then return nil, why end

	local T = {n = 0, nv = 0, vx = {}, vy = {}, vz = {}, a = {}, b = {}, c = {}, hull = {}, ray = {}}
	local tags = NB.Lump(read, 48)

	if not tags then return nil, "the displacement triangles could not be read (or decompressed)" end

	local byte = string.byte

	for _, f in ipairs(bsp.faces) do
		local d = f.disp >= 0 and bsp.disp[f.disp]

		if d and band(d.contents, opt.mask) ~= 0 then
			local n, x, y, z = NB.DispGrid(bsp, f)

			if not n or (d.tstart + 2 * (n - 1) ^ 2) * 2 > #tags then return nil, "a displacement is not understood" end

			-- the top bit says that this field holds flags: no hull 4, no ray 8
			local flags = d.flags >= 2147483648 and d.flags or 0
			local hull, ray = band(flags, 4) == 0, band(flags, 8) == 0
			local base, tag = T.nv, d.tstart

			for k = 0, n * n - 1 do
				T.nv = T.nv + 1
				T.vx[T.nv], T.vy[T.nv], T.vz[T.nv] = x[k], y[k], z[k]
			end

			local function add(a, b, c)
				-- 32: the mapper's tool removed this triangle
				if band(byte(tags, tag * 2 + 1), 32) == 0 then
					local i = T.n + 1
					T.n, T.a[i], T.b[i], T.c[i], T.hull[i], T.ray[i] = i, base + a + 1, base + b + 1, base + c + 1, hull, ray
				end

				tag = tag + 1
			end

			-- two triangles a square, cut along one diagonal then the other, as a draughtboard
			for i = 0, n - 2 do
				for j = 0, n - 2 do
					local k = i * n + j

					if k % 2 == 1 then
						add(k, k + n, k + 1)
						add(k + 1, k + n, k + n + 1)
					else
						add(k, k + n, k + n + 1)
						add(k, k + n + 1, k + 1)
					end
				end
			end

			if opt.yield then opt.yield() end
		end
	end

	return T
end

-- the box of a brush: its axial planes, which the compiler gives every brush (its own, or bevels). Of two for one side the outer one: a bevel can cut into the brush (gm_lakeview, by 1.5 u), and lines do not see it
local function boxOf(B, i)
	local x0, y0, z0, x1, y1, z1 = huge, huge, huge, -huge, -huge, -huge

	for p = B.first[i], B.first[i] + B.count[i] - 1 do
		local a, b, c, d = B.nx[p], B.ny[p], B.nz[p], B.nd[p]

		if a == 1 then x1 = max(x1, d) elseif a == -1 then x0 = min(x0, -d)
		elseif b == 1 then y1 = max(y1, d) elseif b == -1 then y0 = min(y0, -d)
		elseif c == 1 then z1 = max(z1, d) elseif c == -1 then z0 = min(z0, -d) end
	end

	return x0, y0, z0, x1, y1, z1
end

-- The box of a brush that lacks an axial plane (gm_blighthouse_pr has 421), or of one that is turned with its entity; sides = {{nx, ny, nz, d}, ...}. With no bevel to stop them its planes, pushed out by the size of a body, meet far past its corners: this box holds all they can hold then,
-- so it is too large, never too small (the planes themselves are tested after it). From its corners: three planes that meet in a point no other plane cuts off; the map's edges are among them, for a brush open on a side
local function pushedBox(sides, yield)
	local E = NS.EDGE
	local planes = {{1, 0, 0, E}, {-1, 0, 0, E}, {0, 1, 0, E}, {0, -1, 0, E}, {0, 0, 1, E}, {0, 0, -1, E}}

	for _, p in ipairs(sides) do planes[#planes + 1] = {p[1], p[2], p[3], p[4] + (abs(p[1]) + abs(p[2])) * NS.REACH + abs(p[3]) * NS.TALL} end

	local x0, y0, z0, x1, y1, z1 = huge, huge, huge, -huge, -huge, -huge

	for u = 1, #planes - 2 do
		local p = planes[u]

		for v = u + 1, #planes - 1 do
			local q = planes[v]
			local cx, cy, cz = p[2] * q[3] - p[3] * q[2], p[3] * q[1] - p[1] * q[3], p[1] * q[2] - p[2] * q[1]

			for w = v + 1, #planes do
				local r = planes[w]
				local det = cx * r[1] + cy * r[2] + cz * r[3]

				if abs(det) > 1e-6 then
					local x = (p[4] * (q[2] * r[3] - q[3] * r[2]) + q[4] * (r[2] * p[3] - r[3] * p[2]) + r[4] * cx) / det
					local y = (p[4] * (q[3] * r[1] - q[1] * r[3]) + q[4] * (r[3] * p[1] - r[1] * p[3]) + r[4] * cy) / det
					local z = (p[4] * (q[1] * r[2] - q[2] * r[1]) + q[4] * (r[1] * p[2] - r[2] * p[1]) + r[4] * cz) / det
					local cut = false

					for _, t in ipairs(planes) do
						if t[1] * x + t[2] * y + t[3] * z - t[4] > 0.1 then cut = true break end
					end

					if not cut then x0, y0, z0, x1, y1, z1 = min(x0, x), min(y0, y), min(z0, z), max(x1, x), max(y1, y), max(z1, z) end
				end
			end
		end

		if yield then yield() end
	end

	if x0 > x1 then return 0, 0, 0, 0, 0, 0 end -- its planes leave nothing, even pushed out: nothing is ever inside them

	return x0 - 1, y0 - 1, z0 - 1, x1 + 1, y1 + 1, z1 + 1
end

-- buckets: FIRST[k] .. FIRST[k + 1] - 1 = where the items of bucket k are in ITEM. each(fn) calls fn(item, x0, y0, x1, y1) for every item; margin = how far from a bucket an item is still listed
local function buckets(each, g, margin, yield)
	local FIRST, ITEM, total = {}, {}, 0
	local SIZE, NX, NY = NS.SIZE, g.nx, g.ny

	for k = 1, NX * NY + 1 do FIRST[k] = 0 end

	local function cells(fn)
		each(function(i, x0, y0, x1, y1)
			local a, b = max(floor((x0 - margin - g.x) / SIZE), 0), min(floor((x1 + margin - g.x) / SIZE), NX - 1)
			local c, d = max(floor((y0 - margin - g.y) / SIZE), 0), min(floor((y1 + margin - g.y) / SIZE), NY - 1)

			for ix = a, b do
				for k = ix * NY + c + 1, ix * NY + d + 1 do fn(k, i) end
			end

			if yield and i % 256 == 0 then yield() end
		end)
	end

	cells(function(k) FIRST[k] = FIRST[k] + 1 total = total + 1 end)

	if total > g.most then return nil, total end

	for i = 1, total do
		ITEM[i] = 0
		if yield and i % 65536 == 0 then yield() end
	end

	local at = 1

	for k = 1, NX * NY + 1 do
		at = at + FIRST[k]
		FIRST[k] = at
	end

	cells(function(k, i)
		FIRST[k] = FIRST[k] - 1
		ITEM[FIRST[k]] = i
	end)

	return FIRST, ITEM, total
end

-- ---------------------------------------------------------------------------------------------------------------------------------------

function NS.Load(read, opt)
	opt = opt or {}
	local t0 = SysTime()
	local yield = opt.yield
	local NB = NavMeshNG.Require("NavBsp")
	local o = {mask = opt.mask or MASK_NPCSOLID_BRUSHONLY, yield = yield}
	local B, why = NB.WorldBrushes(read, o)

	if not B then return nil, why end
	if B.n == 0 then return nil, "the map has no solid brush" end

	local T, whyNot = triangles(read, o)

	if not T then return nil, whyNot end

	local V, noTree = NB.WorldTree(read, o)

	if not V then return nil, noTree end

	-- the items: 1 .. nb the brushes, .. nz the zones, .. ni the triangles
	local FIRST, COUNT, NX, NY, NZ, ND, BEVEL, SKY = B.first, B.count, B.nx, B.ny, B.nz, B.nd, B.bevel, B.sky
	local X0, Y0, Z0, X1, Y1, Z1, noLine = {}, {}, {}, {}, {}, {}, {}
	local CLIP = {} -- the brushes that only keep somebody out: whether their top is a floor is for the engine's side to say (NG.TraceWorld)
	local isClip = NavMeshNG.Require("NavGen").IsClip
	local ODD = {} -- the brushes that lack an axial plane: a body their planes hold is asked, the engine tries them only from some leafs of the map. A line meets no bevel: it is answered
	local nb = B.n
	local g = {x = huge, y = huge}
	local gx1, gy1 = -huge, -huge

	for i = 1, nb do
		local x0, y0, z0, x1, y1, z1 = boxOf(B, i)
		CLIP[i] = isClip(B.contents[i])

		if not (x1 > x0 and y1 > y0 and z1 > z0) then
			local sides = {}

			for p = FIRST[i], FIRST[i] + COUNT[i] - 1 do sides[#sides + 1] = {NX[p], NY[p], NZ[p], ND[p]} end

			x0, y0, z0, x1, y1, z1 = pushedBox(sides, yield)
			ODD[i] = true
		end

		X0[i], Y0[i], Z0[i], X1[i], Y1[i], Z1[i] = x0, y0, z0, x1, y1, z1
		g.x, g.y, gx1, gy1 = min(g.x, x0), min(g.y, y0), max(gx1, x1), max(gy1, y1)
	end

	local ni = nb

	for _, z in ipairs(opt.zones or {}) do
		ni = ni + 1
		X0[ni], Y0[ni], Z0[ni], X1[ni], Y1[ni], Z1[ni] = z[1], z[2], z[3], z[4], z[5], z[6]
		FIRST[ni], COUNT[ni] = #NX + 1, z.planes and #z.planes or 0
		noLine[ni] = z.line == false

		for _, p in ipairs(z.planes or {}) do
			local q = #NX + 1
			NX[q], NY[q], NZ[q], ND[q], BEVEL[q], SKY[q] = p[1], p[2], p[3], p[4], false, false
		end
	end

	local nz = ni

	for t = 1, T.n do
		local a, b, c = T.a[t], T.b[t], T.c[t]
		ni = ni + 1
		X0[ni], X1[ni] = min(T.vx[a], T.vx[b], T.vx[c]), max(T.vx[a], T.vx[b], T.vx[c])
		Y0[ni], Y1[ni] = min(T.vy[a], T.vy[b], T.vy[c]), max(T.vy[a], T.vy[b], T.vy[c])
		Z0[ni], Z1[ni] = min(T.vz[a], T.vz[b], T.vz[c]), max(T.vz[a], T.vz[b], T.vz[c])
		if yield and t % 4096 == 0 then yield() end
	end

	local TA, TB, TC, THULL, TRAY, VX, VY, VZ = T.a, T.b, T.c, T.hull, T.ray, T.vx, T.vy, T.vz
	local SIZE, REACH = NS.SIZE, NS.REACH
	g.x, g.y = floor(max(g.x, -NS.EDGE) / SIZE) * SIZE, floor(max(g.y, -NS.EDGE) / SIZE) * SIZE
	g.nx, g.ny = ceil((min(gx1, NS.EDGE) - g.x) / SIZE), ceil((min(gy1, NS.EDGE) - g.y) / SIZE)

	-- the memory: 8 bytes a number, and an array that grows is copied to one twice its size
	local share = (opt.memMB or NavMeshNG.NavMem and NavMeshNG.NavMem.CapMB() / NS.MEM_SHARE or 1024) * 1048576
	local held = (ni * 6 + nz * 2 + #NX * 6 + T.n * 5 + T.nv * 3 + g.nx * g.ny * 2 + #V.nx * 6 + #V.open * 3 + #V.brush) * 8
	g.most = floor((share - held) / 32)

	local function each(fn)
		for i = 1, ni do fn(i, X0[i], Y0[i], X1[i], Y1[i]) end
	end

	local function eachLine(fn)
		for i = 1, ni do
			if not noLine[i] then fn(i, X0[i], Y0[i], X1[i], Y1[i]) end
		end
	end

	local BF, BI, nbody = buckets(each, g, REACH, yield) -- what a body may meet
	local LF, LI, nline = nil, nil, 0
	if BF then LF, LI, nline = buckets(eachLine, g, 1, yield) end -- what a line may meet: five times less

	if not LF then return nil, string.format("the map is too large to be read in memory (%d MB at most here)", share / 1048576) end

	local S = {stats = {brushes = nb, zones = nz - nb, triangles = T.n, items = nbody + nline, mb = (held + (nbody + nline) * 8) / 1048576, seconds = SysTime() - t0}}
	local GX, GY, CX, CY = g.x, g.y, g.nx, g.ny
	local HAIR, LINE_HAIR = NS.HAIR, NS.LINE_HAIR

	-- Does an axis keep the box (centre x, y, z, half sides h, h, hz, made larger by pad) apart from the triangle t, all along its move (-dx, -dy, -dz) .. (dx, dy, dz)? The axes of the engine's test: the face, and each
	-- side against x, y and z; x, y and z themselves are for the caller. The engine's sweep does not take a body behind a face (under a hillside), nor beyond the corner that is not of a side, for one apart from it:
	-- nor does this, unless geometry = true
	local function apart(t, x, y, z, h, hz, dx, dy, dz, pad, geometry)
		local a, b, c = TA[t], TB[t], TC[t]
		local ax, ay, az, bx, by, bz, cx, cy, cz = VX[a] - x, VY[a] - y, VZ[a] - z, VX[b] - x, VY[b] - y, VZ[b] - z, VX[c] - x, VY[c] - y, VZ[c] - z
		h, hz = h + pad, hz + pad
		local ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
		local nx, ny, nz1 = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx

		local front, reach = nx * ax + ny * ay + nz1 * az, (abs(nx) + abs(ny)) * h + abs(nz1) * hz + abs(nx * dx + ny * dy + nz1 * dz)

		if front > reach or geometry and -front > reach then return true end

		for _ = 1, 3 do
			-- the side a -> b (u) and the corner c, against x, y, z
			local p, q = ay * uz - az * uy, cy * uz - cz * uy
			local r = abs(uz) * h + abs(uy) * hz + abs(dy * uz - dz * uy)
			if p > r and (q > p + r * FLAT or geometry and q > r) or p < -r and (q < p - r * FLAT or geometry and q < -r) then return true end
			p, q = az * ux - ax * uz, cz * ux - cx * uz
			r = abs(uz) * h + abs(ux) * hz + abs(dz * ux - dx * uz)
			if p > r and (q > p + r * FLAT or geometry and q > r) or p < -r and (q < p - r * FLAT or geometry and q < -r) then return true end
			p, q = ax * uy - ay * ux, cx * uy - cy * ux
			r = (abs(uy) + abs(ux)) * h + abs(dx * uy - dy * ux)
			if p > r and (q > p + r * FLAT or geometry and q > r) or p < -r and (q < p - r * FLAT or geometry and q < -r) then return true end
			ax, ay, az, bx, by, bz, cx, cy, cz = bx, by, bz, cx, cy, cz, ax, ay, az
			ux, uy, uz = bx - ax, by - ay, bz - az
		end

		return false
	end

	local PX, PY, PZ, PD, CHILD, ROOT, OPEN = V.nx, V.ny, V.nz, V.nd, V.child, V.root, V.open

	local function leafAt(x, y, z)
		local n = ROOT

		while n >= 0 do
			-- the bit of the sign, not an "if": the compiler of LuaJIT gives a trace to each way through the tree
			n = CHILD[n * 2 + rshift(tobit((PX[n] * x + PY[n] * y + PZ[n] * z - PD[n]) * 1024), 31)]
		end

		return -1 - n
	end

	-- Is the point in the open air of the map? The void around it holds no brush, and the engine lets no body stand there: FREE is only said in the open air
	local function open(x, y, z) return OPEN[leafAt(x, y, z)] end

	-- does the leaf of the point name brush i? In a badly compiled map (gm_blighthouse_pr) it can be left out, and the engine does not see it from there
	local function named(i, x, y, z)
		local l = leafAt(x, y, z)

		for k = V.first[l], V.first[l] + V.count[l] - 1 do
			if V.brush[k] == B.id[i] then return true end
		end

		return false
	end

	-- does the box stand free at (x, y, z)
	function S.Rest(x, y, z, h, hz)
		local ix, iy = floor((x - GX) / SIZE), floor((y - GY) / SIZE)

		if ix < 0 or iy < 0 or ix >= CX or iy >= CY or h > REACH or hz > NS.TALL then return ASK end

		local k = ix * CY + iy + 1
		local ask = false

		for q = BF[k], BF[k + 1] - 1 do
			local i = BI[q]

			if z - hz > Z1[i] + HAIR or z + hz < Z0[i] - HAIR or x - h > X1[i] + HAIR or x + h < X0[i] - HAIR or y - h > Y1[i] + HAIR or y + h < Y0[i] - HAIR then
				-- far from it
			elseif i > nz then
				if THULL[i - nz] and not apart(i - nz, x, y, z, h, hz, 0, 0, 0, SKIN, false) then
					-- deep in it on every axis
					if z - hz < Z1[i] - SKIN and z + hz > Z0[i] + SKIN and x - h < X1[i] - SKIN and x + h > X0[i] + SKIN and y - h < Y1[i] - SKIN and y + h > Y0[i] + SKIN
						and not apart(i - nz, x, y, z, h, hz, 0, 0, 0, -SKIN, true) then return BLOCKED end

					ask = true
				end
			else
				local miss, doubt = false, i > nb or ODD[i]

				for p = FIRST[i], FIRST[i] + COUNT[i] - 1 do
					local a, b, c = NX[p], NY[p], NZ[p]
					local d = a * x + b * y + c * z - ND[p] - (abs(a) + abs(b)) * h - abs(c) * hz

					if d > HAIR then miss = true break end
					if d > -HAIR and d ~= 0 then doubt = true end -- 0: whole numbers, exact in the engine too, and a touch
				end

				if not miss then
					if not doubt then return BLOCKED end

					ask = true
				end
			end
		end

		return (ask or not open(x, y, z)) and ASK or FREE
	end

	-- does the box go from a to b
	function S.Move(ax, ay, az, bx, by, bz, h, hz)
		local mx, my, mz, dx, dy, dz = (ax + bx) / 2, (ay + by) / 2, (az + bz) / 2, (bx - ax) / 2, (by - ay) / 2, (bz - az) / 2
		local rx, ry, rz = h + abs(dx) + HAIR, h + abs(dy) + HAIR, hz + abs(dz) + HAIR
		local ix, iy = floor((mx - GX) / SIZE), floor((my - GY) / SIZE)

		if ix < 0 or iy < 0 or ix >= CX or iy >= CY or rx > REACH or ry > REACH or hz > NS.TALL then return ASK end

		local k = ix * CY + iy + 1
		local ask = false

		for q = BF[k], BF[k + 1] - 1 do
			local i = BI[q]

			if mz - rz > Z1[i] or mz + rz < Z0[i] or mx - rx > X1[i] or mx + rx < X0[i] or my - ry > Y1[i] or my + ry < Y0[i] then
				-- far from it
			elseif i > nz then
				if not ask and THULL[i - nz] and not apart(i - nz, mx, my, mz, h, hz, dx, dy, dz, SKIN, false) then ask = true end
			else
				-- when it enters and when it leaves the brush, as parts of the way: the soonest and the latest
				local enter0, enter1, leave0, leave1, out, doubt, miss = 0, 0, 1, 1, false, i > nb or ODD[i], false

				for p = FIRST[i], FIRST[i] + COUNT[i] - 1 do
					local a, b, c = NX[p], NY[p], NZ[p]
					local r = ND[p] + (abs(a) + abs(b)) * h + abs(c) * hz
					local d1, d2 = a * ax + b * ay + c * az - r, a * bx + b * by + c * bz - r

					if d1 > HAIR and d2 > HAIR then miss = true break end

					if d1 < HAIR and d1 > -HAIR and d1 ~= 0 or d1 > 0 and d2 < HAIR and d2 > -HAIR and d2 ~= 0 then doubt = true end

					if d1 > 0 then
						out = true
						if d2 <= 0 then enter0, enter1 = max(enter0, (d1 - PAD) / (d1 - d2)), max(enter1, (d1 + HAIR) / (d1 - d2)) end
					elseif d2 > 0 then
						leave0, leave1 = min(leave0, (d1 + PAD) / (d1 - d2)), min(leave1, (d1 - HAIR) / (d1 - d2))
					end
				end

				if not miss and (not out or enter0 <= leave1) then
					if not doubt and (not out or enter1 < leave0) then return BLOCKED end

					ask = true
				end
			end
		end

		return (ask or not open(mx, my, mz)) and ASK or FREE
	end

	-- a line straight down (x, y, start, and way < 0 below it) and the triangle t: the height where they meet, or -huge; the z of its normal; the height from which the engine must be asked, or -huge
	local function meet(t, x, y, start, way, over)
		local a, b, c = TA[t], TB[t], TC[t]
		local ax, ay, az, bx, by, bz, cx, cy, cz = VX[a], VY[a], VZ[a], VX[b], VY[b], VZ[b], VX[c], VY[c], VZ[c]
		local ux, uy, vx, vy, wx, wy = bx - ax, by - ay, cx - bx, cy - by, ax - cx, ay - cy
		-- on which side of each side the line falls, and how close to it
		local e0, e1, e2 = ux * (y - ay) - uy * (x - ax), vx * (y - by) - vy * (x - bx), wx * (y - cy) - wy * (x - cx)
		local g0, g1, g2 = LINE_HAIR * (abs(ux) + abs(uy)), LINE_HAIR * (abs(vx) + abs(vy)), LINE_HAIR * (abs(wx) + abs(wy))

		if not (e0 >= -g0 and e1 >= -g1 and e2 >= -g2 or e0 <= g0 and e1 <= g1 and e2 <= g2) then return -huge, 0, -huge end

		-- two sides from the first corner, and the normal
		local px, py, pz, qx, qy, qz = single(cx - ax), single(cy - ay), single(cz - az), single(bx - ax), single(by - ay), single(bz - az)
		local nx, ny, up = py * qz - pz * qy, pz * qx - px * qz, px * qy - py * qx
		local n = up / sqrt(nx * nx + ny * ny + up * up)

		if not (n > STEEP or n < -STEEP) then return -huge, 0, min(max(az, bz, cz), start) end

		-- the engine's own steps (Moeller-Trumbore), each rounded as there: the same number gives the same mesh
		local dx, dy = -single(way * qy), single(way * qx)
		local inverse = single(1 / single(single(dx * px) + single(dy * py)))
		local ox, oy, oz = single(single(x) - ax), single(single(y) - ay), single(start - az)
		local kx, ky, kz = single(single(oy * pz) - single(oz * py)), single(single(oz * px) - single(ox * pz)), single(single(ox * py) - single(oy * px))
		local part = single(single(single(single(kx * qx) + single(ky * qy)) + single(kz * qz)) * inverse)
		local z = single(start + single(way * part))
		local bottom = start + way

		-- near a side the height is that of the next triangle; the engine meets one that is a little over the start (LIFT)
		if abs(e0) <= g0 or abs(e1) <= g1 or abs(e2) <= g2 then return -huge, 0, z < start + over and z > bottom - 1 and z + 1 or -huge end
		if z >= start + over or z <= bottom - LINE_HAIR then return -huge, 0, -huge end
		if z > start - LINE_HAIR or z < bottom + LINE_HAIR or n < 0 then return -huge, 0, z end

		return z, n, -huge
	end

	-- what a line straight down from (x, y, top) to bottom meets first: FREE, its height, the z of its normal and whether it is sky; FREE and nil: nothing; BLOCKED: it starts in a brush; ASK
	function S.Down(x, y, top, bottom)
		local ix, iy = floor((x - GX) / SIZE), floor((y - GY) / SIZE)

		if ix < 0 or iy < 0 or ix >= CX or iy >= CY then return ASK end

		local k = ix * CY + iy + 1
		local best, up, sky, solid = -huge, 0, false, false
		local ask = -huge -- the height from which the engine must be asked: what is under the first floor does not count
		local start = single(top)
		local way = single(single(bottom) - start)
		local over = 1 - way * LIFT

		for q = LF[k], LF[k + 1] - 1 do
			local i = LI[q]
			local z, nz1, roof = -huge, 0, false

			if bottom > Z1[i] + LINE_HAIR or top + over < Z0[i] or x > X1[i] + LINE_HAIR or x < X0[i] - LINE_HAIR or y > Y1[i] + LINE_HAIR or y < Y0[i] - LINE_HAIR then
				-- far from it
			elseif i > nz then
				if TRAY[i - nz] then
					local doubt
					z, nz1, doubt = meet(i - nz, x, y, start, way, over)
					ask = max(ask, doubt)
				end
			else
				-- the heights where it enters and leaves the brush: the first and the last possible; where it stops; from which height the brush may matter
				local enter0, enter1, leave0, leave1, stop, out, doubt, miss, at, from = top, top, bottom, bottom, top, false, i > nb, false, 0, top

				for p = FIRST[i], FIRST[i] + COUNT[i] - 1 do
					if not BEVEL[p] then
						local c = NZ[p]
						local s = NX[p] * x + NY[p] * y - ND[p]
						local d1, d2 = s + c * top, s + c * bottom

						if d1 > LINE_HAIR and d2 > LINE_HAIR then miss = true break end
						if d1 < LINE_HAIR and d1 > -LINE_HAIR or d1 > 0 and d2 > -LINE_HAIR then doubt = true end

						if d1 > 0 then
							out = true
							if d1 > LINE_HAIR then from = min(from, top - d1 / c) end

							if d2 <= 0 then
								enter0, enter1 = min(enter0, top - (d1 - PAD) / c), min(enter1, top - (d1 + HAIR) / c)
								local z1 = top - (d1 - STOP) / c
								if z1 < stop then stop, at = z1, p end
							end
						elseif d2 > 0 then
							leave0, leave1 = max(leave0, top - (d1 + PAD) / c), max(leave1, top - (d1 - HAIR) / c)
						end
					end
				end

				if not miss and (not out or enter0 >= leave1) then
					if doubt or out and enter1 <= leave0 then ask = max(ask, from + 1)
					elseif not out then
						if named(i, x, y, top) then solid = true else ask = top + 1 end
					else
						-- the engine's own steps again: how far over the plane it starts and ends, the part of the way, the height
						local flat, c = single(single(NX[at] * x) + single(NY[at] * y)), NZ[at]
						local d1, d2 = single(single(flat + single(c * start)) - ND[at]), single(single(flat + single(c * single(bottom))) - ND[at])
						z, nz1 = single(start + single(single(single(d1 - STOP) * single(1 / single(d1 - d2))) * way)), c
						roof = SKY[at]
						if CLIP[i] then ask = max(ask, z) end
					end
				end
			end

			if z > -huge then
				-- two floors at one height that are not alike: the order of the engine decides
				if abs(z - best) < LINE_HAIR and (abs(nz1 - up) > 0.001 or roof ~= sky) then ask = max(ask, z) end
				if z > best then best, up, sky = z, nz1, roof end
			end
		end

		-- it starts in a brush; another one met there may be told instead
		if solid then return max(ask, best) > top - 1 and ASK or BLOCKED end
		if ask > -huge and ask >= best or not open(x, y, top) then return ASK end
		if best == -huge then return FREE end

		return FREE, best, up, sky
	end

	-- is a terrain that stops lines and bodies more than 6 u over the point, or perhaps (a triangle on its edge, a place out of the map)
	function S.Over(x, y, z)
		local ix, iy = floor((x - GX) / SIZE), floor((y - GY) / SIZE)

		if ix < 0 or iy < 0 or ix >= CX or iy >= CY then return true end

		local k = ix * CY + iy + 1

		for q = LF[k], LF[k + 1] - 1 do
			local i = LI[q]
			local t = i - nz

			if t > 0 and TRAY[t] and THULL[t] and Z1[i] > z + 6 and x <= X1[i] + LINE_HAIR and x >= X0[i] - LINE_HAIR and y <= Y1[i] + LINE_HAIR and y >= Y0[i] - LINE_HAIR then
				local a, b, c = TA[t], TB[t], TC[t]
				local ax, ay, ux, uy, vx, vy = VX[a], VY[a], VX[b] - VX[a], VY[b] - VY[a], VX[c] - VX[a], VY[c] - VY[a]
				local det = ux * vy - uy * vx

				if abs(det) < 1 then return true end -- upright

				local v, w = ((x - ax) * vy - (y - ay) * vx) / det, ((y - ay) * ux - (x - ax) * uy) / det

				if v > -0.01 and w > -0.01 and v + w < 1.01 and VZ[a] + v * (VZ[b] - VZ[a]) + w * (VZ[c] - VZ[a]) > z + 5.9 then return true end
			end
		end

		return false
	end

	return S
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The loaded map

-- A piece of a model, in its own space: {verts = {{x, y, z}, ...}, planes = {{nx, ny, nz, d}, ...}}, the planes turned out. Fewer planes than the piece has make it larger, never smaller: more is asked, nothing is missed.
-- the box of a model (the header of the .mdl: the larger of its two boxes) as one piece, or nil
local function boxPiece(name)
	local lo, hi = NavMeshNG.Require("NavBsp").ModelBox(name)

	if not lo then return nil end

	local piece = {verts = {}, planes = {}}

	for k = 0, 2 do
		piece.planes[k * 2 + 1] = {k == 0 and 1 or 0, k == 1 and 1 or 0, k == 2 and 1 or 0, hi[k + 1]}
		piece.planes[k * 2 + 2] = {k == 0 and -1 or 0, k == 1 and -1 or 0, k == 2 and -1 or 0, -lo[k + 1]}
	end

	for k = 0, 7 do piece.verts[k + 1] = {k % 2 == 0 and lo[1] or hi[1], k % 4 < 2 and lo[2] or hi[2], k < 4 and lo[3] or hi[3]} end

	return piece
end

-- a convex of the collision model, from its triangles (three points each), or nil
local function convexPiece(points)
	local piece, seen = {verts = {}, planes = {}}, {}

	for _, q in ipairs(points) do
		local p = q.pos or q
		local key = p.x .. " " .. p.y .. " " .. p.z

		if not seen[key] then
			seen[key] = true
			piece.verts[#piece.verts + 1] = {p.x, p.y, p.z}
		end
	end

	for i = 1, #points - 2, 3 do
		if #piece.planes >= NS.PROP_PLANES then break end

		local a, b, c = points[i].pos or points[i], points[i + 1].pos or points[i + 1], points[i + 2].pos or points[i + 2]
		local n = (b - a):Cross(c - a)

		if n:Length() > 0.001 then
			n:Normalize()
			local lo, hi, twin = huge, -huge, false

			for _, v in ipairs(piece.verts) do
				local d = n.x * v[1] + n.y * v[2] + n.z * v[3]
				lo, hi = min(lo, d), max(hi, d)
			end

			-- the side of the face where nothing is left
			local at = n:Dot(a)
			local sign = hi - at <= at - lo and 1 or -1

			for _, p in ipairs(piece.planes) do twin = twin or (p[1] * n.x + p[2] * n.y + p[3] * n.z) * sign > 0.999 end

			if not twin then piece.planes[#piece.planes + 1] = {n.x * sign, n.y * sign, n.z * sign, (sign == 1 and hi or -lo) + NS.PROP_PAD} end
		end
	end

	return #piece.planes > 3 and piece or nil
end

-- the pieces of the collision model of a static prop, or nil. Only a physics object tells them: that of `maker`, an entity that is never spawned
local function convexPieces(maker, name)
	maker:PhysicsInit(SOLID_VPHYSICS)

	local phys = maker:GetPhysicsObject()
	local mesh = IsValid(phys) and phys:GetMeshConvexes()

	if not mesh or #mesh == 0 or #mesh > NS.PROP_PIECES then return nil end

	local pieces = {}

	for i, points in ipairs(mesh) do
		pieces[i] = convexPiece(points)
		if not pieces[i] then return nil end
	end

	return pieces
end

-- a piece set down in the world, scale times its size, as a zone
local function place(piece, pos, ang, scale)
	local f, l, u = ang:Forward(), -ang:Right(), ang:Up()
	local zone = {huge, huge, huge, -huge, -huge, -huge, planes = {}}
	local pad = NS.PROP_PAD

	for _, v in ipairs(piece.verts) do
		local w = pos + (f * v[1] + l * v[2] + u * v[3]) * scale

		for i = 1, 3 do zone[i], zone[i + 3] = min(zone[i], w[i] - pad), max(zone[i + 3], w[i] + pad) end
	end

	for i, p in ipairs(piece.planes) do
		local n = f * p[1] + l * p[2] + u * p[3]
		zone.planes[i] = {n.x, n.y, n.z, (p[4] - pad) * scale + pad + n:Dot(pos)}
	end

	return zone
end

-- the collision model of an entity of the map where it stands, as brushes (planes {nx, ny, nz, d} turned out, box x0 .. z1), or nil
function NS.EntityBrushes(e)
	local phys = e:GetPhysicsObject()
	local mesh = IsValid(phys) and phys:GetMeshConvexes()

	if not mesh or #mesh == 0 or #mesh > NS.PROP_PIECES then return nil end

	local list, pad = {}, NS.PROP_PAD

	for i, points in ipairs(mesh) do
		local piece = convexPiece(points)
		if not piece then return nil end

		local z = place(piece, e:GetPos(), e:GetAngles(), 1)
		local s = {x0 = z[1] + pad, y0 = z[2] + pad, z0 = z[3] + pad, x1 = z[4] - pad, y1 = z[5] - pad, z1 = z[6] - pad}
		for k, p in ipairs(z.planes) do s[k] = {p[1], p[2], p[3], p[4] - pad} end
		list[i] = s
	end

	return list
end

-- the pieces of a model, each model read once: get(name, box) -> pieces, or {} (it cannot be read); box = true: its box alone. A model that is not on this server stops nothing in the engine: the place of the "error"
-- one is told. The entity that tells the pieces is made and removed here, between two yields: a generation can be dropped at any of them (NP.Cancel), and nobody can walk into it.
-- SetModel puts the model in the table of the server (most static props are not in it), which goes to every client, never gets smaller and stops the game at 8192 models: past NS.MODELS no more are loaded, the box
-- of the .mdl file is taken. It holds the pieces, so more is asked and the mesh is the same
local function pieceReader()
	local models, last = {}, 0 -- last: the highest place in that table seen here, that of the last model that entered it

	return function(name, box)
		local key = box and name .. "|" or name

		if not models[key] then
			local maker = not box and last < NS.MODELS and file.Exists(name, "GAME") and ents.Create("prop_physics") or NULL
			local ok, pieces = false, nil

			if IsValid(maker) then
				maker:SetModel(name)
				last = max(last, maker:GetInternalVariable("m_nModelIndex") or 0)
				ok, pieces = pcall(convexPieces, maker, name)
				maker:Remove()
			end

			models[key] = ok and pieces or {boxPiece(name) or boxPiece("models/error.mdl")}
		end

		return models[key]
	end
end

local function propZones(read, yield, zones, get)
	local props, why = NavMeshNG.Require("NavBsp").StaticProps(read, {find = "", yield = yield})

	if not props then return nil, why end

	for _, p in ipairs(props) do
		if p.solid ~= 0 then
			if p.version > 10 and not p.scale then return nil, "static props of version " .. p.version .. " are not understood" end

			local shaped = p.solid == SOLID_VPHYSICS
			local pieces = get(p.model, not shaped)
			local pos, ang = Vector(p.x, p.y, p.z), Angle(p.pitch, p.yaw, p.roll)

			for _, piece in ipairs(pieces) do
				zones[#zones + 1] = place(piece, pos, ang, 1)
				-- whichever the engine takes: a scale, and a box that does not turn with the prop
				if (p.scale or 1) ~= 1 then zones[#zones + 1] = place(piece, pos, ang, p.scale) end
				if not shaped then zones[#zones + 1] = place(piece, pos, angle_zero, p.scale or 1) end
			end

			if #pieces == 0 then return nil, "no box can be read for " .. p.model end
		end

		if yield then yield() end -- the first prop of a model reads it: some ms
	end

	return zones
end

-- what stops a body besides the map, now: a brush entity as its brushes, turned and moved as it is, a prop as its pieces, anything else as its box
local function obstacleZones(read, body, line, yield, zones, get)
	local list, models = {}, {}

	for _, e in ipairs(ents.GetAll()) do
		if IsValid(e) and not e:IsWorld() and body(e) then
			list[#list + 1] = e
			local m = tonumber(string.match(e:GetModel() or "", "^%*(%d+)$"))
			if m then models[m] = true end
		end
	end

	local brushes = next(models) and NavMeshNG.Require("NavBsp").ModelBrushes(read, {models = models}) or {}

	for _, e in ipairs(list) do
		if IsValid(e) then
			local stops, solid, first = line(e) == true, e:GetSolid(), #zones + 1
			local model = e:GetModel() or ""
			local m = tonumber(string.match(model, "^%*(%d+)$"))

			if m and (solid == SOLID_BSP or solid == SOLID_VPHYSICS) then
				-- the engine turns the body with the entity: aslant it reaches up to 22 u further (from half its width, 13, to its corner, 35)
				local ang = e:GetAngles()
				local pad = ang.p == 0 and ang.r == 0 and ang.y % 90 == 0 and NS.PROP_PAD or 24

				for _, brush in ipairs(brushes[m] or {}) do
					local planes = place({verts = {}, planes = brush}, e:GetPos(), ang, 1).planes
					for _, p in ipairs(planes) do p[4] = p[4] + pad end
					local zone = {pushedBox(planes, yield)}
					zone.planes = planes
					zones[#zones + 1] = zone
				end
			elseif not m and solid == SOLID_VPHYSICS and e:GetModelScale() == 1 then
				for _, piece in ipairs(get(model)) do zones[#zones + 1] = place(piece, e:GetPos(), e:GetAngles(), 1) end
			end

			if #zones < first then
				local a, b = e:WorldSpaceAABB()
				zones[first] = {a.x - 2, a.y - 2, a.z - 2, b.x + 2, b.y + 2, b.z + 2}
			end

			for k = first, #zones do zones[k].line = stops end
		end

		if yield then yield() end
	end
end

function NS.Map(opt)
	opt = opt or {}
	local yield = opt.yield
	local body, line = NavMeshNG.Require("NavGen").WallFilters(opt.entities)

	if not body then return nil, NS.NO_FILTER end

	local zones = {}
	local get = pieceReader()

	local ok, S, why = pcall(function()
		return NavMeshNG.Require("NavBsp").WithMap(function(read)
			obstacleZones(read, body, line, yield, zones, get)
			local all, whyNot = propZones(read, yield, zones, get)

			if not all then return nil, whyNot end

			return NS.Load(read, {mask = MASK_NPCSOLID, zones = all, yield = yield, memMB = opt.memMB})
		end)
	end)

	if not ok then return nil, "Lua error: " .. tostring(S) end

	return S, why
end

-- ---------------------------------------------------------------------------------------------------------------------------------------

function NS.World(W, S, opt)
	local half, step, height, slope, room, low = NavMeshNG.Require("NavGen").BodyOf(opt)
	local counts = {}
	local W2 = setmetatable({}, {__index = W, __newindex = W})
	local Rest, Move, Down = S.Rest, S.Move, S.Down

	local function count(name)
		counts[name] = {calls = 0, asked = 0}

		return counts[name], W[name]
	end

	local function rest(name, top)
		local n, ask = count(name)
		local mid, hz = (step + top) / 2, (top - step) / 2

		rawset(W2, name, function(x, y, z)
			n.calls = n.calls + 1
			local r = Rest(x, y, z + mid, half, hz)

			if r == ASK then
				n.asked = n.asked + 1

				return ask(x, y, z)
			end

			return r == FREE
		end)
	end

	-- 1 u higher than the body stands, as the trace
	local function move(name, top)
		local n, ask = count(name)
		local mid, hz = (step + top) / 2 + 1, (top - step) / 2

		rawset(W2, name, function(ax, ay, az, bx, by, bz)
			n.calls = n.calls + 1
			local r = Move(ax, ay, az + mid, bx, by, bz + mid, half, hz)

			if r == ASK then
				n.asked = n.asked + 1

				return ask(ax, ay, az, bx, by, bz)
			end

			return r == FREE
		end)
	end

	rest("fits", height + room)
	rest("fitsLow", low + room)
	move("sweep", height)
	move("sweepLow", low)

	local n, ask = count("floor")

	rawset(W2, "floor", function(x, y, zHint)
		n.calls = n.calls + 1
		local r, z, up = Down(x, y, zHint + 20, zHint - 64)

		if r == ASK then
			n.asked = n.asked + 1

			return ask(x, y, zHint)
		end

		if r == BLOCKED or z == nil or up < slope then return nil end

		return z
	end)

	local m, engine = count("below")

	rawset(W2, "below", function(x, y, zFrom)
		m.calls = m.calls + 1
		local r, z, up, sky = Down(x, y, zFrom, zFrom - 16384)

		if r == ASK then
			m.asked = m.asked + 1

			return engine(x, y, zFrom)
		end

		if r == BLOCKED then return nil, "solid" end
		if z == nil then return nil, "none" end

		return z, up >= slope and not sky
	end)

	if W.back then
		local b, look = count("back")

		rawset(W2, "back", function(x, y, z)
			b.calls = b.calls + 1

			if not S.Over(x, y, z) then return false end

			b.asked = b.asked + 1

			return look(x, y, z)
		end)
	end

	W.provider, W.counts = "map", counts

	return W2
end

return NS
