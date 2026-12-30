-- NM-15 (agent fcoverage, 2026-11-27): SEEDS FROM THE MAP'S OWN FLOOR. The generator finds floor by flooding from seeds (spawns, .ain ground nodes, a lattice of probes
-- every 400 u), so a floor no seed reaches and no walk enters is never meshed (rp_downtown: a sixth of the engine's floor). The BSP already lists every floor: the world's
-- faces whose plane looks up (normal z >= nav_slope_limit 0.7) and the displacements (outdoor terrain). A point on each of them, every NB.SPACING u, is a seed; the
-- generator's own tests (W.floor, W.fits, the flood) decide what is walkable, exactly as for any other seed.
-- The idea came to the owner from a Discord user ("how Nak creates an outside floor mesh with NikNaks"). NikNaks (Nak2/NikNaks, BSD-3 with a clause that forbids
-- redistribution on the Workshop) was NOT copied, nor read for code: this is written from the public format (Valve Developer Community, "Source BSP File Format"):
-- the header (ident "VBSP", version, 64 lumps of {offset, length, version, fourCC}; Left 4 Dead 2 and Contagion: {version, offset, length, fourCC}, NB.Header), the lumps PLANES 1, TEXDATA 2, VERTEXES 3, TEXINFO 6, FACES 7, EDGES 12, SURFEDGES 13,
-- MODELS 14, DISPINFO 26, DISP_VERTS 33, and the LZMA lump header ("LZMA", actual size, compressed size, 5 property bytes).
-- Pure over a byte string (the tests build a small BSP in memory); the file is read once, lump by lump; the parse hands the frame back through opt.yield.
--   NavMeshNG.NavBsp.Parse(read, opt) -> bsp {version, planes, verts, faces, ...} | nil, why     read(offset, length) -> string (a file or a string)
--   NavMeshNG.NavBsp.FloorPoints(bsp, opt) -> points {{x, y, z}, ...}, stats {faces, floorFaces, disp, points, surface}
--   NavMeshNG.NavBsp.BrushPoints(bsp, list, opt) -> points                                    the same, of brush entities {{model, pos, ang}, ...} (bsp parsed with opt.brushes = list); FixedBrushes() -> those of the map
--   NavMeshNG.NavBsp.MapPoints(opt) -> points, stats | nil, why                              the loaded map's file (maps/<map>.bsp, GAME path: the Workshop copy too); opt.brushes: their points too
--   NavMeshNG.NavBsp.GroundNodes(read) / MapNodes(opt) -> {{x, y, z}, ...} | nil, why      the NPC nodes that the mapper put on the ground (lump ENTITIES 0)
--   NavMeshNG.NavBsp.Fired(read) / MapFired(opt) -> function(name) -> {[input] = true} | nil, why     what the outputs of the map do to the things of this name
--   NavMeshNG.NavBsp.ByTouch(read) / MapByTouch(opt) -> function(name) -> bool | nil, why     does a trigger open the door of this name for whoever comes near
--   NavMeshNG.NavBsp.Header(read) -> the header, its lumps in the usual order | nil, why
--   NavMeshNG.NavBsp.LadderBoxes(read) -> {{x0, y0, z0, x1, y1, z1}, ...} | nil, why               the brushes of the world whose contents hold CONTENTS_LADDER (lumps BRUSHES 18, BRUSHSIDES 19), and those of the
--                                                                                           func_simpleladder of Left 4 Dead, with nx, ny = the side it is climbed from. faces = the real faces of one that leans or is turned
--   NavMeshNG.NavBsp.MapLadders(opt) -> boxes | nil, why                                    the same, of the loaded map
--   NavMeshNG.NavBsp.PropBoxes(read, opt) / MapPropBoxes(opt)     the boxes of the static props with room for an area on top (seeds: NG.PropSeeds); ModelBox(model)
--   NavMeshNG.NavBsp.StaticProps(read, {find}) / MapLadderProps()                             the static props whose model has that word in its name (the ladders one sees: sv_navladder.lua)
--   NavMeshNG.NavBsp.ModelBrushes(read, {models}) / MapBrushes({models})                     the solid brushes of brush entities, as planes (sv_navwalkway.lua)
--   NavMeshNG.NavBsp.WorldBrushes(read, {mask}) / WorldTree(read) / DispGrid(bsp, face) / WithMap(fn, opt)     the brushes of the world and its tree as flat arrays, the vertices of a displacement, the loaded map's file (sv_navsolid.lua)
--   NavMeshNG.NavBsp.F32(s, i), NavMeshNG.NavBsp.Lzma(s), NavMeshNG.NavBsp.Single(x)                                          helpers (tests)

NavMeshNG = NavMeshNG or {}

local NB = {}
NavMeshNG.NavBsp = NB

NB.SPACING = 128 -- u between two seeds on one face (aligned on the world grid, so a face split in pieces gives the same points); every face also gives its centre
NB.MIN_AREA = 26 * 26 -- a face smaller than a body gives no seed (a window sill, a step's tread split by the BSP still has its neighbours)
NB.LONG = 64 -- u: one at least this long gives its centre all the same: the top of a round pipe is made of faces 4 u wide, and has no larger neighbour
NB.WIDE = 26 -- u: a face of a brush entity gives a seed when it is as wide as a body: not a railing, a beam nor a truss, of which these entities are full
NB.SLOPE = 0.7 -- nav_slope_limit
NB.DISP_STEP = 2 -- every 2nd vertex of a displacement (a power-3 displacement has 9 x 9 vertices over its face)
NB.MAX_POINTS = 400000
-- texinfo flags of a face that is not a floor: SKY2D 0x2, SKY 0x4, WARP (water) 0x8, TRIGGER 0x40, NODRAW 0x80, HINT 0x100, SKIP 0x200
NB.SKIP_FLAGS = 0x2 + 0x4 + 0x8 + 0x40 + 0x80 + 0x100 + 0x200
NB.SKIP_TERRAIN = NB.SKIP_FLAGS - 0x80 -- a displacement is drawn whatever its texture says, nodraw too
NB.LUMP = {PLANES = 1, TEXDATA = 2, VERTEXES = 3, TEXINFO = 6, FACES = 7, EDGES = 12, SURFEDGES = 13, MODELS = 14, DISPINFO = 26, DISP_VERTS = 33}


local byte, sub, floor, huge = string.byte, string.sub, math.floor, math.huge
local abs, max, min = math.abs, math.max, math.min
local band = bit.band

local function u8(s, i) return byte(s, i) end
local function u16(s, i) local a, b = byte(s, i, i + 1) return a + b * 256 end
local function i16(s, i) local v = u16(s, i) if v >= 32768 then v = v - 65536 end return v end
local function u32(s, i) local a, b, c, d = byte(s, i, i + 3) return a + b * 256 + c * 65536 + d * 16777216 end
local function i32(s, i) local v = u32(s, i) if v >= 2147483648 then v = v - 4294967296 end return v end

-- an IEEE 754 single, little endian, at byte i of s
local function f32(s, i)
	local b1, b2, b3, b4 = byte(s, i, i + 3)
	local sign = b4 >= 128 and -1 or 1
	local e = (b4 % 128) * 2 + floor(b3 / 128)
	local m = ((b3 % 128) * 256 + b2) * 256 + b1

	if e == 0 then
		return m == 0 and 0 or sign * m * 2 ^ -149
	elseif e == 255 then
		return 0 -- NaN or infinity: never a coordinate of a sane map
	end

	return sign * (1 + m / 8388608) * 2 ^ (e - 127)
end

-- x in single precision, as the engine keeps every number
local function single(x)
	local big = x * (2 ^ 29 + 1)

	return big - (big - x)
end

NB.Single = single

-- A lump compressed by the engine's tools: "LZMA", actual size (u32), compressed size (u32), 5 property bytes, then the data. util.Decompress reads the "LZMA alone"
-- layout (5 property bytes, the actual size as 8 bytes, the data): rebuilt here.
function NB.Lzma(s)
	if sub(s, 1, 4) ~= "LZMA" then return s end

	local actual, packed = u32(s, 5), u32(s, 9)
	local size = string.char(actual % 256, floor(actual / 256) % 256, floor(actual / 65536) % 256, floor(actual / 16777216) % 256, 0, 0, 0, 0)
	local out = util.Decompress(sub(s, 13, 17) .. size .. sub(s, 18, 17 + packed))

	return out
end

local function lumpOf(read, header, n)
	local o = 8 + n * 16 + 1
	local ofs, len = i32(header, o), i32(header, o + 4)

	if len <= 0 then return "" end

	local s = read(ofs, len)

	if not s or #s < len then return nil end

	return NB.Lzma(s)
end

-- The header, its lumps as {offset, length, version, fourCC}. Those of Left 4 Dead 2 and Contagion are {version, offset, length, fourCC}: the game knows them, as here, by the third number of the first lump (the
-- entities), over 1000 (their length; in the usual order a version, 0) and moves the three numbers (engine.dll, "Applying lump data fix for L4D2 maps"). The version of the file does not tell: other games have 21 too
local function headerOf(read)
	local size = 8 + 64 * 16 + 4
	local header = read(0, size)

	if not header or #header < size or sub(header, 1, 4) ~= "VBSP" then return nil, "not a Source BSP (no VBSP header)" end

	if i32(header, 17) > 1000 then
		local lumps = {sub(header, 1, 8)}

		for o = 9, size - 4, 16 do lumps[#lumps + 1] = sub(header, o + 4, o + 11) .. sub(header, o, o + 3) .. sub(header, o + 12, o + 15) end

		header = table.concat(lumps) .. sub(header, size - 3)
	end

	for o = 9, size - 4, 16 do
		local ofs, len = i32(header, o), i32(header, o + 4)

		if len < 0 or len > 0 and ofs < size then return nil, "the list of the lumps of this BSP is in no known order" end
	end

	return header
end

NB.Header = headerOf

-- one lump of the file, or nil
function NB.Lump(read, n)
	local header = headerOf(read)

	return header and lumpOf(read, header, n)
end

local GROUND = {info_node = true, info_node_hint = true}

-- the text of the entities of the map; or nil and why
local function entitiesOf(read)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local s = lumpOf(read, header, 0)

	if not s then return nil, "the entities of the map could not be read (or decompressed)" end

	return s
end

-- the NPC nodes that the mapper put on the ground: {{x, y, z}, ...}, in the order of the file; or nil and why. They are no entities once the map has started
function NB.GroundNodes(read)
	local s, why = entitiesOf(read)

	if not s then return nil, why end

	local nodes = {}

	-- the brace that ends an entity begins its line: a value may hold braces
	for e in string.gmatch(s, "{(.-)\n%s*}") do
		if GROUND[string.lower(string.match(e, '"classname"%s+"([^"]*)"') or "")] then
			local x, y, z = string.match(e, '"origin"%s+"(%S+)%s+(%S+)%s+([^%s"]+)')
			x, y, z = tonumber(x), tonumber(y), tonumber(z)
			if x and y and z then nodes[#nodes + 1] = {single(x), single(y), single(z)} end
		end
	end

	return nodes
end

-- what the outputs of the map do to the things it names: a function(name) -> {[input] = true}, small letters; or nil and why. An output = "target,input,parameter,delay,times", with commas or the character 27
function NB.Fired(read)
	local s, why = entitiesOf(read)

	if not s then return nil, why end

	local names, stars = {}, {}

	for target, input, rest in string.gmatch(s, '"([^",\27]+)[,\27]([%w_]+)[,\27]([^"]*)"') do
		if string.find(rest, "[,\27]%s*%-?[%d%.]+[,\27]%s*%-?%d+%s*$") then
			target = string.lower(target)
			local star = string.match(target, "^(.*)%*$")
			local list = star and stars or names
			list[star or target] = list[star or target] or {}
			list[star or target][string.lower(input)] = true
		end
	end

	local known = {[""] = {}} -- asked for each thing a trace meets

	return function(name)
		if known[name] then return known[name] end

		local low = string.lower(name)
		local all = table.Copy(names[low] or {})

		for star, inputs in pairs(stars) do
			if string.sub(low, 1, #star) == star then table.Merge(all, inputs) end
		end

		known[name] = all

		return all
	end
end

-- Parse the lumps the floor needs. read(offset, length) -> string. opt.yield() is called every few thousand records. opt.brushes = {{model = n}, ...}: the faces of these models too, in bsp.models[n].
function NB.Parse(read, opt)
	local yield = opt and opt.yield
	local header, whyNot = headerOf(read)

	if not header then return nil, whyNot end

	local bsp = {version = i32(header, 5)}
	local L = NB.LUMP
	local raw = {}

	for name, n in pairs(L) do
		raw[name] = lumpOf(read, header, n)

		if raw[name] == nil then return nil, "lump " .. name .. " could not be read (or decompressed)" end
	end

	local function tick(i) if yield and i % 2048 == 0 then yield() end end

	local s = raw.PLANES
	local planes = {}

	for k = 0, floor(#s / 20) - 1 do
		local o = k * 20 + 1
		planes[k] = {f32(s, o), f32(s, o + 4), f32(s, o + 8), f32(s, o + 12)}
		tick(k)
	end

	s = raw.VERTEXES
	local vx, vy, vz = {}, {}, {}

	for k = 0, floor(#s / 12) - 1 do
		local o = k * 12 + 1
		vx[k], vy[k], vz[k] = f32(s, o), f32(s, o + 4), f32(s, o + 8)
		tick(k)
	end

	local edges, surf = raw.EDGES, raw.SURFEDGES
	s = raw.TEXINFO
	local texFlags = {}

	for k = 0, floor(#s / 72) - 1 do
		texFlags[k] = i32(s, k * 72 + 65)
	end

	s = raw.FACES

	local function facesOf(first, count)
		local faces = {}

		for k = first, first + count - 1 do
			local o = k * 56 + 1

			if o + 55 <= #s then
				local pl = u16(s, o)
				local fe, ne = i32(s, o + 4), i16(s, o + 8)
				local ti, di = i16(s, o + 10), i16(s, o + 12)
				local poly = {}

				for e = fe, fe + ne - 1 do
					local se = i32(surf, e * 4 + 1)
					local v

					if se >= 0 then v = u16(edges, se * 4 + 1) else v = u16(edges, -se * 4 + 3) end

					poly[#poly + 1] = v
				end

				faces[#faces + 1] = {plane = pl, poly = poly, flags = ti >= 0 and texFlags[ti] or 0, disp = di}
			end

			tick(k)
		end

		return faces
	end

	-- the world is model 0: its faces are [firstface, firstface + numfaces); the other models are brush entities (doors, func_brush...): floor for those that stay where they are (opt.brushes)
	local models = raw.MODELS
	local faces = #models >= 48 and facesOf(i32(models, 41), i32(models, 45)) or facesOf(0, floor(#s / 56))
	bsp.models = {}

	for _, b in ipairs(opt and opt.brushes or {}) do
		local o = b.model * 48

		if not bsp.models[b.model] and #models >= o + 48 then bsp.models[b.model] = facesOf(i32(models, o + 41), i32(models, o + 45)) end
	end

	-- displacements: start position, first vertex, power
	s = raw.DISPINFO
	local disp = {}

	for k = 0, floor(#s / 176) - 1 do
		local o = k * 176 + 1
		disp[k] = {sx = f32(s, o), sy = f32(s, o + 4), sz = f32(s, o + 8), vstart = i32(s, o + 12), tstart = i32(s, o + 16), power = i32(s, o + 20), flags = u32(s, o + 24), contents = i32(s, o + 32)}
	end

	bsp.planes, bsp.vx, bsp.vy, bsp.vz, bsp.faces, bsp.disp, bsp.dispVerts = planes, vx, vy, vz, faces, disp, raw.DISP_VERTS

	return bsp
end

-- the width of the convex polygon (xs, ys) seen from above: the least room between one of its sides and the corner the furthest from it
local function widthOf(xs, ys, n)
	local width = huge

	for i = 1, n do
		local j = i % n + 1
		local dx, dy = xs[j] - xs[i], ys[j] - ys[i]
		local long, far = math.sqrt(dx * dx + dy * dy), 0

		if long > 0.1 then
			for k = 1, n do far = math.max(far, math.abs(dx * (ys[k] - ys[i]) - dy * (xs[k] - xs[i])) / long) end

			width = math.min(width, far)
		end
	end

	return width
end

-- is (x, y) inside the convex polygon (xs, ys) projected on the floor (either winding)
local function inside(xs, ys, n, x, y)
	local pos, neg = false, false

	for i = 1, n do
		local j = i % n + 1
		local c = (xs[j] - xs[i]) * (y - ys[i]) - (ys[j] - ys[i]) * (x - xs[i])

		if c > 1e-6 then pos = true elseif c < -1e-6 then neg = true end
		if pos and neg then return false end
	end

	return true
end

-- The vertices of the displacement of a face, or nil: n, x, y, z = n x n of them, [i * n + j] from 0. The base quad is taken with its corner nearest the start position first; a vertex is the bilinear point
-- of the quad + its offset vector x distance, rounded as the engine does
function NB.DispGrid(bsp, f)
	local d, dv = bsp.disp[f.disp], bsp.dispVerts

	if not d or #f.poly ~= 4 or d.power < 2 or d.power > 4 then return nil end

	local vx, vy, vz = bsp.vx, bsp.vy, bsp.vz
	local n = 2 ^ d.power + 1

	if d.vstart < 0 or (d.vstart + n * n) * 20 > #dv then return nil end

	local c, best = 1, huge

	for i = 1, 4 do
		local v = f.poly[i]
		local dd = (vx[v] - d.sx) ^ 2 + (vy[v] - d.sy) ^ 2 + (vz[v] - d.sz) ^ 2

		if dd < best then best, c = dd, i end
	end

	local p = {}

	for i = 0, 3 do p[i] = f.poly[(c - 1 + i) % 4 + 1] end

	local x, y, z = {}, {}, {}

	-- along one axis (v = vx, vy or vz; at = where the axis is in the lump), with the engine's own rounding: the two edges p0 -> p1 and p3 -> p2, the point between them, the offset
	local function axis(v, at, out)
		local a, b = v[p[0]], v[p[3]]
		local left, right = single(single(v[p[1]] - a) / (n - 1)), single(single(v[p[2]] - b) / (n - 1))

		for i = 0, n - 1 do
			local l, r = single(a + single(left * i)), single(b + single(right * i))
			local step = single(single(r - l) / (n - 1))

			for j = 0, n - 1 do
				local k = i * n + j
				local o = (d.vstart + k) * 20 + 1
				out[k] = single(single(l + single(step * j)) + single(f32(dv, o + at) * f32(dv, o + 12)))
			end
		end
	end

	axis(vx, 0, x)
	axis(vy, 4, y)
	axis(vz, 8, z)

	return n, x, y, z
end

-- The floor points of a parsed BSP: on every up-facing world face, the grid points every opt.spacing u inside it and its centre; on every displacement every
-- NB.DISP_STEP-th vertex. opt.wide: only the faces at least that wide (NB.WIDE). Each point is 2 u above the surface. stats.surface = the floor surface of the up-facing faces (u^2, projected).
function NB.FloorPoints(bsp, opt)
	local spacing = (opt and opt.spacing) or NB.SPACING
	local slope = (opt and opt.slope) or NB.SLOPE
	local minArea = (opt and opt.minArea) or NB.MIN_AREA
	local maxPoints = (opt and opt.maxPoints) or NB.MAX_POINTS
	local yield = opt and opt.yield
	local pts, st = {}, {faces = #bsp.faces, floorFaces = 0, disp = 0, points = 0, surface = 0, skipped = 0}
	local vx, vy, vz = bsp.vx, bsp.vy, bsp.vz
	local xs, ys = {}, {}

	local function add(x, y, z)
		if #pts < maxPoints then pts[#pts + 1] = {x, y, z + 2} end
	end

	for k, f in ipairs(bsp.faces) do
		if yield and k % 512 == 0 then yield() end

		if f.disp >= 0 and bsp.disp[f.disp] and #f.poly == 4 and band(f.flags, NB.SKIP_TERRAIN) == 0 then
			local n, x, y, z = NB.DispGrid(bsp, f)

			if n then
				st.disp = st.disp + 1

				for i = 0, n - 1, NB.DISP_STEP do
					for j = 0, n - 1, NB.DISP_STEP do add(x[i * n + j], y[i * n + j], z[i * n + j]) end
				end
			end
		else
			local pl = bsp.planes[f.plane]

			-- the plane as it is, whatever the face's side: vbsp gives a face the plane of the pair that looks out of the solid and writes side = planenum & 1, so the side is in the plane already.
			-- Turned again by the side, the slabs over the ceilings are floor and the ramps on the odd plane are not
			if pl and pl[3] >= slope and band(f.flags, NB.SKIP_FLAGS) == 0 and #f.poly >= 3 then
				local m = #f.poly
				local area, cx, cy, x0, y0, x1, y1 = 0, 0, 0, huge, huge, -huge, -huge

				for i = 1, m do
					local v = f.poly[i]
					xs[i], ys[i] = vx[v], vy[v]
					if xs[i] < x0 then x0 = xs[i] end
					if xs[i] > x1 then x1 = xs[i] end
					if ys[i] < y0 then y0 = ys[i] end
					if ys[i] > y1 then y1 = ys[i] end
				end

				for i = 1, m do
					local j = i % m + 1
					local cr = xs[i] * ys[j] - xs[j] * ys[i]
					area = area + cr
					cx, cy = cx + (xs[i] + xs[j]) * cr, cy + (ys[i] + ys[j]) * cr
				end

				area = area / 2

				for i = m + 1, #xs do xs[i], ys[i] = nil, nil end

				local enough = math.abs(area) >= minArea or math.abs(area) > 1 and math.max(x1 - x0, y1 - y0) >= NB.LONG

				if enough and (not opt or not opt.wide or widthOf(xs, ys, m) >= opt.wide - 0.1) then
					st.floorFaces = st.floorFaces + 1
					st.surface = st.surface + math.abs(area)
					cx, cy = cx / (6 * area), cy / (6 * area)
					local a, b, c, dist = pl[1], pl[2], pl[3], pl[4]

					add(cx, cy, (dist - a * cx - b * cy) / c)

					for x = math.ceil(x0 / spacing) * spacing, x1, spacing do
						for y = math.ceil(y0 / spacing) * spacing, y1, spacing do
							if inside(xs, ys, m, x, y) then add(x, y, (dist - a * x - b * y) / c) end
						end
					end
				else
					st.skipped = st.skipped + 1
				end
			end
		end
	end

	st.points = #pts
	st.capped = #pts >= maxPoints

	return pts, st
end

-- The floor points of brush entities, list = {{model, pos, ang}, ...}: the file keeps their faces around the origin of the entity. A face nobody sees (nodraw) gives none, so an invisible lid gives no seed, nor does a narrow one
function NB.BrushPoints(bsp, list, opt)
	local pts = {}
	opt = setmetatable({wide = NB.WIDE}, {__index = opt})

	for _, b in ipairs(list) do
		local at = {planes = {}, vx = {}, vy = {}, vz = {}, disp = {}, faces = bsp.models[b.model] or {}}

		for _, f in ipairs(at.faces) do
			local pl = bsp.planes[f.plane]

			if pl and not at.planes[f.plane] then
				local n = Vector(pl[1], pl[2], pl[3])
				n:Rotate(b.ang)
				at.planes[f.plane] = {n.x, n.y, n.z, pl[4] + n:Dot(b.pos)}
			end

			for _, v in ipairs(f.poly) do
				if not at.vx[v] then
					local p = Vector(bsp.vx[v], bsp.vy[v], bsp.vz[v])
					p:Rotate(b.ang)
					at.vx[v], at.vy[v], at.vz[v] = p.x + b.pos.x, p.y + b.pos.y, p.z + b.pos.z
				end
			end
		end

		for _, p in ipairs((NB.FloorPoints(at, opt))) do pts[#pts + 1] = p end
	end

	return pts
end

-- the brush entities of the map that stay where they are (a catwalk, a floor made of a func_brush: NO.KindOf) and that one sees: {{model, pos, ang}, ...}
function NB.FixedBrushes()
	local list = {}

	for _, e in ipairs(ents.GetAll()) do
		local m = tonumber(string.match(e:GetModel() or "", "^%*(%d+)$"))

		if m and e:IsSolid() and NavMeshNG.Bridge.ObstacleKind(e) == "fixed" then
			local mode = e:GetRenderMode()
			local unseen = e:GetNoDraw() or mode == RENDERMODE_NONE or mode ~= RENDERMODE_NORMAL and e:GetColor().a == 0
			if not unseen then list[#list + 1] = {model = m, pos = e:GetPos(), ang = e:GetAngles()} end
		end
	end

	return list
end

-- the brushes of the brush entities (the models but the world, 0; world = true: those of the world), as {brush index = its model}, or nil and why: a model's tree of NODES ends in LEAFS (written as -1 - leaf),
-- that name their LEAFBRUSHES
local function modelBrushes(read, header, world)
	local models, nodes, leafs, list = lumpOf(read, header, NB.LUMP.MODELS), lumpOf(read, header, 5), lumpOf(read, header, 10), lumpOf(read, header, 17)

	if not (models and nodes and leafs and list) then return nil, "a model lump could not be read (or decompressed)" end

	local size = i32(header, 5) >= 20 and 32 or 56 -- of a leaf: before version 20 it holds its light
	local set = {}

	for m = world and 0 or 1, world and 0 or floor(#models / 48) - 1 do
		local stack = {i32(models, m * 48 + 37)}

		while #stack > 0 do
			local n = table.remove(stack)

			if n >= 0 then
				stack[#stack + 1], stack[#stack + 2] = i32(nodes, n * 32 + 5), i32(nodes, n * 32 + 9)
			else
				local o = (-1 - n) * size + 25

				for k = u16(leafs, o), u16(leafs, o) + u16(leafs, o + 2) - 1 do set[u16(list, k * 2 + 1)] = m end
			end
		end
	end

	return set
end

-- The func_simpleladder of the map (Left 4 Dead: what its compiler makes of a func_ladder; the game takes it for a func_brush): {[model] = {x, y, z, nx, ny}}, its place and the side it is climbed from (nil: not told).
-- Not one that hangs on something: it moves
local function simpleLadders(read, header)
	local found = {}

	for block in string.gmatch(lumpOf(read, header, 0) or "", "{%s*\n(.-)\n}") do
		if string.find(string.lower(block), "func_simpleladder", 1, true) then
			local keys = {}
			for k, v in string.gmatch(block, '"([^"\n]*)" "([^"\n]*)"') do keys[string.lower(k)] = v end

			local model = tonumber(string.match(keys.model or "", "^%*(%d+)$"))

			if model and string.lower(keys.classname or "") == "func_simpleladder" and (keys.parentname or "") == "" then
				local x, y, z = string.match(keys.origin or "", "(%S+)%s+(%S+)%s+(%S+)")
				local nx, ny = tonumber(keys["normal.x"]) or 0, tonumber(keys["normal.y"]) or 0
				local alongX = math.abs(nx) > math.abs(ny)
				local n = alongX and nx or ny
				local side = math.abs(n) >= 0.5 and (n > 0 and 1 or -1) or nil
				found[model] = {tonumber(x) or 0, tonumber(y) or 0, tonumber(z) or 0, side and (alongX and side or 0), side and (alongX and 0 or side)}
			end
		end
	end

	return found
end

-- The faces of a ladder brush that one climbs, when its widest one leans or is turned: {{nx, ny (level), over (it looks up), x, y (its middle at the top), bx, by (at the bottom), width}, ...}, those that look up first;
-- nil when that face is straight along x or y: its box says it all. ps = its planes {nx, ny, nz, d}
local function leaningFaces(ps)
	local pts = {}

	for i = 1, #ps - 2 do
		for j = i + 1, #ps - 1 do
			for k = j + 1, #ps do
				local a, b, c = ps[i], ps[j], ps[k]
				local ux, uy, uz = b[2] * c[3] - b[3] * c[2], b[3] * c[1] - b[1] * c[3], b[1] * c[2] - b[2] * c[1]
				local det = a[1] * ux + a[2] * uy + a[3] * uz

				if abs(det) > 1e-4 then
					local vx, vy, vz = c[2] * a[3] - c[3] * a[2], c[3] * a[1] - c[1] * a[3], c[1] * a[2] - c[2] * a[1]
					local wx, wy, wz = a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1]
					local x, y, z = (a[4] * ux + b[4] * vx + c[4] * wx) / det, (a[4] * uy + b[4] * vy + c[4] * wy) / det, (a[4] * uz + b[4] * vz + c[4] * wz) / det
					local inside = true

					for _, p in ipairs(ps) do
						if p[1] * x + p[2] * y + p[3] * z > p[4] + 0.1 then inside = false break end
					end

					if inside then pts[#pts + 1] = {x, y, z} end
				end
			end
		end
	end

	local z0, z1 = huge, -huge
	for _, v in ipairs(pts) do z0, z1 = min(z0, v[3]), max(z1, v[3]) end

	local faces = {}

	for _, p in ipairs(ps) do
		local level = (p[1] ^ 2 + p[2] ^ 2) ^ 0.5

		if level > 0.5 then
			local nx, ny = p[1] / level, p[2] / level
			local on, f0, f1 = {}, huge, -huge

			for _, v in ipairs(pts) do
				if abs(p[1] * v[1] + p[2] * v[2] + p[3] * v[3] - p[4]) < 0.1 then
					on[#on + 1] = {v[2] * nx - v[1] * ny, v[3]} -- across the face, and the height
					f0, f1 = min(f0, v[3]), max(f1, v[3])
				end
			end

			local low, high, cs, ch = {huge, -huge}, {huge, -huge}, 0, 0

			for _, v in ipairs(on) do
				local e = v[2] < f0 + 1 and low or v[2] > f1 - 1 and high
				if e then e[1], e[2] = min(e[1], v[1]), max(e[2], v[1]) end
				cs, ch = cs + v[1] / #on, ch + v[2] / #on
			end

			-- its surface, for its height one: how wide it is
			table.sort(on, function(a, b) return math.atan2(a[2] - ch, a[1] - cs) < math.atan2(b[2] - ch, b[1] - cs) end)
			local wide = 0
			for i, v in ipairs(on) do local n = on[i % #on + 1] wide = wide + (v[1] * n[2] - n[1] * v[2]) / 2 / level / (z1 - z0) end

			local width = f1 - f0 > (z1 - z0) * 0.75 and min(low[2] - low[1], high[2] - high[1]) or 0

			if wide > 1 then
				local f = {nx = nx, ny = ny, over = p[3] > 0.001, width = width, wide = wide, straight = max(abs(p[1]), abs(p[2])) > 0.999}

				if width > 1 then
					local function mid(e, z)
						local s, d = (e[1] + e[2]) / 2, (p[4] - p[3] * z) / level

						return nx * d - ny * s, ny * d + nx * s
					end

					f.x, f.y = mid(high, z1)
					f.bx, f.by = mid(low, z0)
				end

				faces[#faces + 1] = f
			end
		end
	end

	table.sort(faces, function(a, b) return a.wide > b.wide end)

	if not faces[1] or faces[1].straight then return nil end

	local list = {}

	for _, up in ipairs({true, false}) do
		for _, f in ipairs(faces) do
			if f.over == up and f.width > 1 and f.wide * 2 >= faces[1].wide then list[#list + 1] = f end
		end
	end

	return list[1] and list
end

-- The ladder brushes: func_ladder and the invisible-ladder texture leave no entity in a compiled map, only a brush with CONTENTS_LADDER. The box comes from the axial planes, which the compiler gives every
-- brush (its own, or bevels). Not those of a brush entity (a grate of a lift, a func_illusionary, a func_physbox): they are stored around its origin, and most of them move or stop nobody. But for a func_simpleladder
function NB.LadderBoxes(read, opt)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local yield = opt and opt.yield
	local brushes, sides, planes = lumpOf(read, header, 18), lumpOf(read, header, 19), lumpOf(read, header, NB.LUMP.PLANES)

	if not (brushes and sides and planes) then return nil, "a brush lump could not be read (or decompressed)" end

	local owned, whyNot = modelBrushes(read, header)

	if not owned then return nil, whyNot end

	local boxes, simple = {}, nil

	for k = 0, floor(#brushes / 12) - 1 do
		local o = k * 12 + 1
		local ladder, owner = band(i32(brushes, o + 8), CONTENTS_LADDER) ~= 0, owned[k]

		if ladder and owner then
			simple = simple or simpleLadders(read, header)
			owner = simple[owner]
			ladder = owner ~= nil
		end

		if ladder then
			local first, count = i32(brushes, o), i32(brushes, o + 4)
			local b, all, aslant = {}, {}, false

			for s = first, first + count - 1 do
				local p = u16(sides, s * 8 + 1) * 20 + 1
				local q = {f32(planes, p), f32(planes, p + 4), f32(planes, p + 8), f32(planes, p + 12)}
				all[#all + 1] = q
				aslant = aslant or max(abs(q[1]), abs(q[2]), abs(q[3])) < 0.999

				for axis = 0, 2 do
					local n = f32(planes, p + axis * 4)

					if n > 0.999 then b[axis + 4] = f32(planes, p + 12) elseif n < -0.999 then b[axis + 1] = -f32(planes, p + 12) end
				end
			end

			if b[1] and b[2] and b[3] and b[4] and b[5] and b[6] then
				b.faces = aslant and leaningFaces(all) or nil

				if owner then
					for _, f in ipairs(b.faces or {}) do f.x, f.y, f.bx, f.by = f.x + owner[1], f.y + owner[2], f.bx + owner[1], f.by + owner[2] end
					for i = 1, 6 do b[i] = b[i] + owner[(i - 1) % 3 + 1] end
					b.nx, b.ny = owner[4], owner[5]
				end

				boxes[#boxes + 1] = b
			end
		end

		if yield and k % 2048 == 0 then yield() end
	end

	return boxes
end

-- The solid brushes (what stops an NPC) of the models opt.models = {[n] = true} (the entity whose model is "*n"), around the origin of the model: {[n] = {{{nx, ny, nz, d}, ...}, ...}}, or nil and why
function NB.ModelBrushes(read, opt)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local brushes, sides, planes = lumpOf(read, header, 18), lumpOf(read, header, 19), lumpOf(read, header, NB.LUMP.PLANES)

	if not (brushes and sides and planes) then return nil, "a brush lump could not be read (or decompressed)" end

	local owned, whyNot = modelBrushes(read, header)

	if not owned then return nil, whyNot end

	local out = {}

	for k, m in SortedPairs(owned) do
		local o = k * 12 + 1

		if opt.models[m] and band(i32(brushes, o + 8), MASK_NPCSOLID) ~= 0 then
			local first, count = i32(brushes, o), i32(brushes, o + 4)
			local brush = {}

			for s = first, first + count - 1 do
				local p = u16(sides, s * 8 + 1) * 20 + 1
				brush[#brush + 1] = {f32(planes, p), f32(planes, p + 4), f32(planes, p + 8), f32(planes, p + 12)}
			end

			out[m] = out[m] or {}
			table.insert(out[m], brush)
		end
	end

	return out
end

-- The brushes of the world whose contents hold a bit of opt.mask, in flat arrays (a big map has 30 000 of them), or nil and why: {n = brushes, first = {}, count = {} (the planes of each), id = {} (its number in the file),
-- nx, ny, nz, nd = {} (the planes, turned out of the brush), bevel = {} (true: a plane the compiler added for bodies, no line meets it), sky = {} (true: a face of the sky)}
function NB.WorldBrushes(read, opt)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local yield = opt.yield
	local brushes, sides, planes, textures = lumpOf(read, header, 18), lumpOf(read, header, 19), lumpOf(read, header, NB.LUMP.PLANES), lumpOf(read, header, 6)

	if not (brushes and sides and planes and textures) then return nil, "a brush lump could not be read (or decompressed)" end

	local set, whyNot = modelBrushes(read, header, true)

	if not set then return nil, whyNot end

	local first, count, nx, ny, nz, nd, bevel, sky, id, contents = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	local n, np = 0, 0

	for k = 0, floor(#brushes / 12) - 1 do
		local o = k * 12 + 1

		if set[k] and band(i32(brushes, o + 8), opt.mask) ~= 0 then
			local from, num = i32(brushes, o), i32(brushes, o + 4)
			n = n + 1
			first[n], count[n], id[n], contents[n] = np + 1, num, k, i32(brushes, o + 8)

			for s = from, from + num - 1 do
				local p = u16(sides, s * 8 + 1) * 20 + 1
				np = np + 1
				nx[np], ny[np], nz[np], nd[np], bevel[np] = f32(planes, p), f32(planes, p + 4), f32(planes, p + 8), f32(planes, p + 12), u8(sides, s * 8 + 7) ~= 0
				local t = u16(sides, s * 8 + 3) * 72 + 65 -- the flags of its texture
				sky[np] = t + 3 <= #textures and band(i32(textures, t), SURF_SKY + SURF_SKY2D) ~= 0
			end
		end

		if yield and k % 512 == 0 then yield() end
	end

	return {n = n, first = first, count = count, nx = nx, ny = ny, nz = nz, nd = nd, bevel = bevel, sky = sky, id = id, contents = contents}
end

-- The tree of the map: {nx, ny, nz, nd = {} (the plane of node n, from 0), child = {} ([2 n] = what is in front of it, [2 n + 1] = behind), root, open = {}, first = {}, count = {}, brush = {}}, or nil and why.
-- A child below 0 is an end, the leaf -1 - child: open[leaf] = the open air of the map (false: solid, or the void around the map); brush[first[leaf]] and the count[leaf] - 1 after it = the numbers of the brushes it names
function NB.WorldTree(read, opt)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local nodes, leafs, planes, models, list = lumpOf(read, header, 5), lumpOf(read, header, 10), lumpOf(read, header, NB.LUMP.PLANES), lumpOf(read, header, NB.LUMP.MODELS), lumpOf(read, header, 17)

	if not (nodes and leafs and planes and models and list) or #models < 48 then return nil, "the tree of the map could not be read (or decompressed)" end

	local size = i32(header, 5) >= 20 and 32 or 56
	local T = {nx = {}, ny = {}, nz = {}, nd = {}, child = {}, open = {}, first = {}, count = {}, brush = {}}

	for l = 0, floor(#leafs / size) - 1 do
		local o = l * size + 1
		T.open[l], T.first[l], T.count[l] = band(i32(leafs, o), CONTENTS_SOLID) == 0, u16(leafs, o + 24), u16(leafs, o + 26)

		if opt and opt.yield and l % 1024 == 0 then opt.yield() end
	end

	for k = 0, floor(#list / 2) - 1 do
		T.brush[k] = u16(list, k * 2 + 1)
		if opt and opt.yield and k % 4096 == 0 then opt.yield() end
	end

	for n = 0, floor(#nodes / 32) - 1 do
		local o = n * 32 + 1
		local p = i32(nodes, o) * 20 + 1
		T.nx[n], T.ny[n], T.nz[n], T.nd[n] = f32(planes, p), f32(planes, p + 4), f32(planes, p + 8), f32(planes, p + 12)
		T.child[n * 2], T.child[n * 2 + 1] = i32(nodes, o + 4), i32(nodes, o + 8)

		if opt and opt.yield and n % 1024 == 0 then opt.yield() end
	end

	T.root = i32(models, 37)

	return T
end

-- The static props whose model name holds opt.find: {{model, x, y, z, pitch, yaw, roll}, ...}, or nil and why. They are no entities, and one that is not solid stops no trace: only the file has them.
-- GAME_LUMP 35: a count, then {id, flags, version, offset in the file, length}; "sprp" holds the names (128 bytes each), the leafs (2 bytes each), then the props, whose first 26 bytes are the same in every version
function NB.StaticProps(read, opt)
	local header, why = headerOf(read)

	if not header then return nil, why end

	local ofs, len = i32(header, 35 * 16 + 9), i32(header, 35 * 16 + 13)
	local list = {}

	if len < 4 then return list end

	local cut = "the static props could not be read (or decompressed)"
	local dir = read(ofs, len)

	if not dir or #dir < len then return nil, cut end

	local s, version = "", 0

	for k = 0, math.min(i32(dir, 1), floor((#dir - 4) / 16)) - 1 do
		local o = k * 16 + 5

		if i32(dir, o) == 1936749168 and i32(dir, o + 12) > 0 then
			local at, size = i32(dir, o + 8), i32(dir, o + 12)
			version = u16(dir, o + 6)

			-- a compressed one: the length is that of the plain data, its own header has the length in the file
			if band(u16(dir, o + 4), 1) ~= 0 then
				local h = read(at, 17)

				if not h or #h < 17 then return nil, cut end

				size = 17 + u32(h, 9)
			end

			s = read(at, size)

			if not s or #s < size then return nil, cut end

			s = NB.Lzma(s)
		end
	end

	if s == "" then return list end
	if not s or #s < 4 then return nil, cut end

	local names, o = i32(s, 1), 5
	local wanted = {}

	if #s < 4 + names * 128 + 4 then return nil, cut end

	for k = 0, names - 1 do
		local name = string.lower(string.match(sub(s, o + k * 128, o + k * 128 + 127), "^[^%z]*"))

		if string.find(name, opt.find, 1, true) then wanted[k] = name end
	end

	o = o + names * 128
	o = o + 4 + i32(s, o) * 2

	if #s < o + 3 then return nil, cut end

	local count = i32(s, o)
	o = o + 4

	local size = count > 0 and floor((#s - o + 1) / count) or 0

	if count > 0 and size < 26 then return nil, cut end

	for k = 0, count - 1 do
		local p = o + k * size
		local name = wanted[u16(s, p + 24)]

		if name then
			list[#list + 1] = {model = name, x = f32(s, p), y = f32(s, p + 4), z = f32(s, p + 8), pitch = f32(s, p + 12), yaw = f32(s, p + 16), roll = f32(s, p + 20), solid = u8(s, p + 30), version = version,
				scale = version == 11 and size == 80 and f32(s, p + 76) or nil} -- version 11 is version 10 and a scale (gm_melancholia)
		end

		if opt.yield and k % 2048 == 0 then opt.yield() end
	end

	return list
end

-- the box of a model, in its own space (the header of the .mdl: the larger of its two boxes, and 1 u), as two corners {x, y, z}, or nil
function NB.ModelBox(name)
	local f = file.Open(name, "rb", "GAME")

	if not f then return nil end

	local h = f:Read(152)
	f:Close()

	if not h or #h < 152 or sub(h, 1, 4) ~= "IDST" then return nil end

	local lo, hi = {}, {}

	for k = 0, 2 do
		lo[k + 1] = math.min(f32(h, 105 + k * 4), f32(h, 129 + k * 4)) - 1
		hi[k + 1] = math.max(f32(h, 117 + k * 4), f32(h, 141 + k * 4)) + 1
	end

	return lo, hi
end

NB.PROP_ROOM = 16 * 13 * 13 -- u^2: the floor of the smallest group of areas that is kept (NG.Keep: 16 cells)

-- The box in the world of a prop whose own box is lo .. hi, or nil when it has no room for such a floor. What counts is the shadow of the prop's own box under the sky, not that of the box around it: a fence set at
-- an angle has none
function NB.PropBox(lo, hi, mid, ang, s)
	local axes, half, size = {ang:Forward(), -ang:Right(), ang:Up()}, {0, 0, 0}, {}

	for k = 1, 3 do
		size[k] = (hi[k] - lo[k]) * s
		mid = mid + axes[k] * ((hi[k] + lo[k]) / 2 * s)
		for i = 1, 3 do half[i] = half[i] + math.abs(axes[k][i]) * size[k] / 2 end
	end

	local shadow = size[1] * size[2] * math.abs(axes[3].z) + size[2] * size[3] * math.abs(axes[1].z) + size[1] * size[3] * math.abs(axes[2].z)

	return shadow >= NB.PROP_ROOM and {mid.x - half[1], mid.y - half[2], mid.z - half[3], mid.x + half[1], mid.y + half[2], mid.z + half[3]} or nil
end

-- The solid static props that may carry such a floor, as their boxes in the world {{x0, y0, z0, x1, y1, z1}, ...} and {props = read, boxes = given}, or nil and why. They are in no face of the map, so NB.FloorPoints
-- does not know their tops (owner, 2026-12-29: a tower and rocks of gm_white_forest_valley with no area).
-- opt.box(model) -> two corners | nil (NB.ModelBox)
function NB.PropBoxes(read, opt)
	local yield, boxOf = opt and opt.yield, opt and opt.box or NB.ModelBox
	local props, why = NB.StaticProps(read, {find = "", yield = yield})

	if not props then return nil, why end

	local boxes, models = {}, {}

	for _, p in ipairs(props) do
		if p.solid ~= 0 or opt and opt.all then
			local m = models[p.model]

			if not m then
				local lo, hi = boxOf(p.model)
				m = {lo = lo, hi = hi}
				models[p.model] = m
				if yield then yield() end
			end

			if m.lo then
				local b = NB.PropBox(m.lo, m.hi, Vector(p.x, p.y, p.z), Angle(p.pitch, p.yaw, p.roll), p.scale or 1)
				if b and opt and opt.all then b.solid = p.solid ~= 0 end
				boxes[#boxes + 1] = b
			end
		end
	end

	return boxes, {props = #props, boxes = #boxes}
end

-- the same boxes for the entities one walks on (a boat that is a prop_dynamic: NO.IsFloor), added to the list
function NB.AddFloorEntities(boxes)
	for _, e in ipairs(ents.FindByClass("prop_dynamic*")) do
		if NavMeshNG.Bridge.PropFloor(e) then boxes[#boxes + 1] = NB.PropBox(e:OBBMins(), e:OBBMaxs(), e:GetPos(), e:GetAngles(), 1) end
	end

	return boxes
end

function NB.MapPropBoxes(opt)
	return NB.WithMap(NB.PropBoxes, opt)
end

-- what is drawn over a floor and is in no face of the world: the static props, each box with solid = does it stop a body, and the brushes and models one walks through (NG.DropSlabs). A map whose props cannot be read: the entities alone
function NB.MapDrawnBoxes(opt)
	local boxes = NB.WithMap(NB.PropBoxes, {all = true, yield = opt and opt.yield}) or {}

	for _, e in ipairs(ents.GetAll()) do
		local c = e:GetClass()

		if (c:sub(1, 5) == "func_" or c:sub(1, 5) == "prop_") and not e:IsSolid() and not e:GetNoDraw() then
			local lo, hi = e:WorldSpaceAABB()
			boxes[#boxes + 1] = {lo.x, lo.y, lo.z, hi.x, hi.y, hi.z, solid = false}
		end
	end

	return boxes
end

-- fn(read, opt) over the loaded map's file (maps/<map>.bsp on the GAME path: a Workshop map is read from its mounted addon)
function NB.WithMap(fn, opt)
	local f = file.Open("maps/" .. game.GetMap() .. ".bsp", "rb", "GAME")

	if not f then return nil, "maps/" .. game.GetMap() .. ".bsp could not be opened" end

	local size = f:Size()

	local res, why = fn(function(ofs, len)
		if ofs < 0 or ofs + len > size then return nil end -- a length of 2 GB would be asked of the memory first

		f:Seek(ofs)

		return f:Read(len)
	end, opt)

	f:Close()

	return res, why
end

-- does somebody who only comes near open the door of this name: an output of a trigger, straight or over relays (a button is no relay) -> function(name) -> bool; or nil and why
local OPENS = {open = true, toggle = true, setposition = true}

function NB.ByTouch(read)
	local s, why = entitiesOf(read)

	if not s then return nil, why end

	local list = {}

	for e in string.gmatch(s, "{(.-)\n%s*}") do
		local class = string.lower(string.match(e, '"classname"%s+"([^"]*)"') or "")
		local touch = string.sub(class, 1, 8) == "trigger_"

		if touch or string.sub(class, 1, 6) == "logic_" then
			for target, input in string.gmatch(e, '"([^",\27]+)[,\27]([%w_]+)[,\27][^"]*[,\27][^"]*"') do
				list[#list + 1] = {touch = touch, name = string.lower(string.match(e, '"targetname"%s+"([^"]*)"') or ""), target = string.lower(target), input = string.lower(input)}
			end
		end
	end

	local function reached(name, relay, seen)
		if name == "" or seen[name] then return false end
		seen[name] = true

		for _, o in ipairs(list) do
			local star = string.match(o.target, "^(.*)%*$")

			if (o.target == name or star and string.sub(name, 1, #star) == star) and (relay or OPENS[o.input]) and (o.touch or reached(o.name, true, seen)) then return true end
		end

		return false
	end

	return function(name) return reached(string.lower(name), false, {}) end
end

function NB.MapByTouch(opt)
	return NB.WithMap(NB.ByTouch, opt)
end

function NB.MapFired(opt)
	return NB.WithMap(NB.Fired, opt)
end

function NB.MapNodes(opt)
	return NB.WithMap(NB.GroundNodes, opt)
end

function NB.MapLadders(opt)
	return NB.WithMap(NB.LadderBoxes, opt)
end

function NB.MapLadderProps(opt)
	return NB.WithMap(NB.StaticProps, {find = "ladder", yield = opt and opt.yield})
end

function NB.MapBrushes(opt)
	return NB.WithMap(NB.ModelBrushes, opt)
end

-- The loaded map's floor points. opt as FloorPoints, plus opt.yield and opt.brushes (NB.FixedBrushes: the tops of the brush entities, after the floors of the world).
function NB.MapPoints(opt)
	local t0 = SysTime()
	local bsp, why = NB.WithMap(NB.Parse, opt)

	if not bsp then return nil, why end

	local pts, st = NB.FloorPoints(bsp, opt)

	if opt and opt.brushes then
		local more = NB.BrushPoints(bsp, opt.brushes, opt)
		for _, p in ipairs(more) do pts[#pts + 1] = p end
		st.brushes, st.brushPoints, st.points = #opt.brushes, #more, #pts
	end

	st.version = bsp.version
	st.ms = math.floor((SysTime() - t0) * 1000)

	return pts, st
end

return NB
