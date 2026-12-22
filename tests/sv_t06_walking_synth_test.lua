-- WALKING THE GENERATED MESH ON MADE-UP WORLDS (T06). GLuaTest format, server realm, pure: no map, no trace, nothing is created in the engine.
-- The other generator tests look at cells, rectangles and links. This one asks what a player of the addon asks: does a body that follows the mesh arrive? Each world is a set of boxes placed at
-- odd coordinates (never on the generator's 13 u grid). NP.PlanMesh builds the mesh with the options of the product and the real NG.ToNavMesh writes it into a stand-in of navmesh.CreateNavArea, so the
-- corners, the links and the CROUCH bit are the ones the engine would get. Then a BODY, simulated apart from the generator (a 26 u box that rests on the highest thing under it, climbs 18 u, slides
-- along what stops it), walks from area to area the way the engine's path does: through the closest point of each shared edge, 12.5 u off the ends of it when it is wide enough.
--   * every walk arrives: none is stopped by a wall, none falls;  * every area has a floor under it, within a step;  * the places that must be joined are.

local BODY, STEP, TALL, LOW = 26, 18, 72, 45
local HALF = BODY / 2
local NP, NG

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The world: solid boxes {x0, y0, z0, x1, y1, z1}. The top of a box is a floor.

local function world(boxes)
	local W = {}

	local function meets(b, x, y, z0, z1)
		return b[4] > x - HALF and b[1] < x + HALF and b[5] > y - HALF and b[2] < y + HALF and b[6] > z0 and b[3] < z1
	end

	local function free(x, y, z, top)
		for i = 1, #boxes do
			if meets(boxes[i], x, y, z + STEP, z + top) then return false end
		end

		return true
	end

	local function sweep(ax, ay, az, bx, by, bz, top)
		local n = math.max(1, math.ceil(math.max(math.abs(bx - ax), math.abs(by - ay), math.abs(bz - az)) / 2))

		for i = 0, n do
			local t = i / n

			if not free(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t + 1, top - 1) then return false end
		end

		return true
	end

	-- the first top met going down from z; nil and why when there is none, or when z is inside a box
	function W.below(x, y, z)
		local best

		for i = 1, #boxes do
			local b = boxes[i]

			if x >= b[1] and x <= b[4] and y >= b[2] and y <= b[5] then
				if b[3] < z and z < b[6] then return nil, "solid" end
				if b[6] <= z and (not best or b[6] > best) then best = b[6] end
			end
		end

		if not best then return nil, "none" end

		return best, true
	end

	function W.floor(x, y, zHint)
		local z = W.below(x, y, zHint + 20)

		return z and z >= zHint - 64 and z or nil
	end

	function W.fits(x, y, z) return free(x, y, z, TALL + 2) end
	function W.fitsLow(x, y, z) return free(x, y, z, LOW + 2) end
	function W.sweep(ax, ay, az, bx, by, bz) return sweep(ax, ay, az, bx, by, bz, TALL) end
	function W.sweepLow(ax, ay, az, bx, by, bz) return sweep(ax, ay, az, bx, by, bz, LOW) end
	function W.deep() return false end

	function W.clear(ax, ay, az, bx, by, bz)
		local n = math.max(1, math.ceil(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2 + (bz - az) ^ 2)))

		for i = 0, n do
			local t = i / n
			local x, y, z = ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t

			for k = 1, #boxes do
				local b = boxes[k]

				if x > b[1] and x < b[4] and y > b[2] and y < b[5] and z > b[3] and z < b[6] then return false end
			end
		end

		return true
	end

	function W.headroom(x, y, z, up)
		local best = up

		for i = 1, #boxes do
			local b = boxes[i]

			if x > b[1] and x < b[4] and y > b[2] and y < b[5] and b[6] > z and b[3] - z < best then best = math.max(0, b[3] - z) end
		end

		return best
	end

	-- THE WALKING BODY, not part of the seam: where a body with its feet at z stands when its middle comes to (x, y). nil = stopped; else the height its feet rest at.
	function W.stand(x, y, z, top)
		local rest

		for i = 1, #boxes do
			local b = boxes[i]

			if meets(b, x, y, -math.huge, z + STEP + 0.01) and b[6] <= z + STEP + 0.01 and (not rest or b[6] > rest) then rest = b[6] end
		end

		if not rest then return -math.huge end

		local at = math.max(rest, z - 0.01) -- the body must also pass at the height it comes from

		for i = 1, #boxes do
			local b = boxes[i]

			if b[6] > z + STEP + 0.01 and meets(b, x, y, rest + 0.01, at + top) then return nil end
		end

		return rest
	end

	return W
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The mesh, through the code of the product

local function build(W, spec)
	local plan, why = NP.PlanMesh(W, spec, NP.PlanOptions({cell = 13}, {links = true}))
	assert(plan, "no mesh: " .. tostring(why))

	local list = {}
	local was = navmesh.CreateNavArea

	navmesh.CreateNavArea = function()
		local a = {id = #list + 1, c = {}, to = {}, attr = 0}

		function a.SetCorner(_, i, v) a.c[i] = {v.x, v.y, v.z} end
		function a.ConnectTo(_, b) a.to[#a.to + 1] = b end
		function a.SetAttributes(_, m) a.attr = m end
		function a.GetAttributes() return a.attr end
		function a.GetID() return a.id end

		function a.GetCenter()
			return Vector((a.c[0][1] + a.c[2][1]) / 2, (a.c[0][2] + a.c[2][2]) / 2, (a.c[0][3] + a.c[1][3] + a.c[2][3] + a.c[3][3]) / 4)
		end

		list[#list + 1] = a

		return a
	end

	local ok, made = pcall(NG.ToNavMesh, plan.G, plan.R, plan.L, {keep = plan.keep, world = W, attributes = true})
	navmesh.CreateNavArea = was
	assert(ok, made)

	-- the links the generator says are WALKED (a fall, a climb and a jump are the bot's code)
	for i, a in pairs(made) do
		a.walks = {}

		for k in pairs(plan.L.adj[i]) do
			if made[k] then a.walks[made[k]] = true end
		end
	end

	for _, a in ipairs(list) do
		a.x0, a.y0, a.x1, a.y1 = a.c[0][1], a.c[0][2], a.c[2][1], a.c[2][2]
		a.crouch = a.attr % 2 == 1
	end

	return list
end

local function surface(a, x, y)
	return NG.SurfaceZ(a.x0, a.y0, a.x1, a.y1, a.c[0][3], a.c[1][3], a.c[2][3], a.c[3][3], x, y)
end

-- the shared edge of two areas: {along = "x" | "y", at = the fixed coordinate of each side, lo, hi}; nil when they do not touch (a jump, a gap)
local function portal(a, b)
	local function pack(axis, atA, atB, lo, hi, out)
		if hi < lo or math.abs(atA - atB) > 14 then return nil end

		return {axis = axis, a = atA, b = atB, lo = lo, hi = hi, out = out}
	end

	if b.x0 >= a.x1 - 1 then return pack("y", a.x1, b.x0, math.max(a.y0, b.y0), math.min(a.y1, b.y1), 1) end
	if b.x1 <= a.x0 + 1 then return pack("y", a.x0, b.x1, math.max(a.y0, b.y0), math.min(a.y1, b.y1), -1) end
	if b.y0 >= a.y1 - 1 then return pack("x", a.y1, b.y0, math.max(a.x0, b.x0), math.min(a.x1, b.x1), 1) end
	if b.y1 <= a.y0 + 1 then return pack("x", a.y0, b.y1, math.max(a.x0, b.x0), math.min(a.x1, b.x1), -1) end
end

-- where a path crosses it: the closest point of the shared edge, on the near side then on the far side (the engine aims 5 u past the near side, which asks more of the body's steering, not of the mesh)
local function crossing(p, x, y)
	local lo, hi = p.lo + 12.5, p.hi - 12.5
	if lo > hi then lo = (p.lo + p.hi) / 2 hi = lo end

	if p.axis == "y" then
		y = math.Clamp(y, lo, hi)

		return p.a, y, p.b, y
	end

	x = math.Clamp(x, lo, hi)

	return x, p.a, x, p.b
end

local function walkable(a, b)
	if a.walks and not a.walks[b] then return nil end

	return portal(a, b)
end

local function route(list, from, to)
	local prev, q, h = {[from] = from}, {from}, 1

	while q[h] do
		local a = q[h]
		h = h + 1

		if a == to then
			local way = {}

			while a ~= from do table.insert(way, 1, a) a = prev[a] end

			return way
		end

		for _, b in ipairs(a.to) do
			if not prev[b] and walkable(a, b) then prev[b] = a q[#q + 1] = b end
		end
	end
end

-- walks the body along the way; true, or nil and what stopped it
local function walk(W, from, way, sx, sy, gx, gy)
	local x, y, z

	-- the start: the point itself, or the nearest place within 8 u where a body stands
	for r = 0, 8, 2 do
		for _, d in ipairs({{0, 0}, {r, 0}, {-r, 0}, {0, r}, {0, -r}}) do
			local s = not z and W.stand(sx + d[1], sy + d[2], surface(from, sx, sy) + 2, from.crouch and LOW or TALL)

			if s and s > -math.huge then x, y, z = sx + d[1], sy + d[2], s end
		end
	end

	if not z then return nil, string.format("no body stands at the start %.0f %.0f", sx, sy) end

	local here = from

	local function go(tx, ty, low)
		local best, since = math.huge, 0

		while true do
			local dx, dy = tx - x, ty - y
			local d = math.sqrt(dx * dx + dy * dy)

			if d < 0.3 then return true end
			if d < best - 0.1 then best, since = d, 0 else since = since + 1 end
			if since > 20 and d < 8 then return true end -- a waypoint no body reaches, but near enough: the engine's body goes on once it is past it
			if since > 60 then return nil, string.format("STOPPED at %.1f %.1f %.1f on the way to %.1f %.1f (areas %d)", x, y, z, tx, ty, here.id) end

			local ux, uy = dx / d * math.min(2, d), dy / d * math.min(2, d)
			local top = low and LOW or TALL
			local nz, nx, ny

			-- straight, else it slides along what stops it, a whole step (the engine's body steers off an obstacle the same way: PathFollower::Avoid)
			local wx, wy = math.Clamp(dx, -1, 1), math.Clamp(dy, -1, 1)

			for _, m in ipairs({{ux, uy}, {ux, 0}, {0, uy}, {wx, 0}, {0, wy}}) do
				if math.abs(m[1]) + math.abs(m[2]) > 0.02 then
					nz = W.stand(x + m[1], y + m[2], z, top)

					if nz then nx, ny = x + m[1], y + m[2] break end
				end
			end

			-- PathFollower::Avoid: two feelers beside the body, it steers to the side that is free. Here: the least sidestep, up to 8 u, after which it can go on
			if since > 2 and not low then
				local px, py = math.abs(dy) > math.abs(dx) and 1 or 0, math.abs(dy) > math.abs(dx) and 0 or 1
				local fx, fy = py * (dx > 0 and 2 or -2), px * (dy > 0 and 2 or -2)
				local open = {true, true}

				for s = 1, 8 do
					for side = 1, 2 do
						local k = side == 1 and s or -s
						local rest = open[side] and W.stand(x + px * k, y + py * k, z, top)

						if not rest or rest < z - 60 then
							open[side] = false
						else
							local on = W.stand(x + px * k + fx, y + py * k + fy, rest, top)

							if on and on > z - 60 then nx, ny, nz = x + px * k + fx, y + py * k + fy, on break end
						end
					end

					if nz and (nx ~= x or ny ~= y) and math.abs(nx - x) + math.abs(ny - y) > s then break end
				end
			end

			if nz then
				if nz < z - 60 then return nil, string.format("FELL at %.1f %.1f %.1f on the way to %.1f %.1f (area %d)", nx, ny, z, tx, ty, here.id) end

				x, y, z = nx, ny, nz
			end
		end
	end

	for _, b in ipairs(way) do
		local ax, ay, bx, by = crossing(walkable(here, b), x, y)

		for _, c in ipairs({{ax, ay}, {bx, by}}) do
			local ok, why = go(c[1], c[2], here.crouch or b.crouch)

			if not ok then return nil, why end
		end

		here = b
	end

	return go(gx, gy, here.crouch)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The worlds. rnd(a, b): a number that depends on the seed only.

local function random(seed)
	local s = seed * 7919 + 13

	return function(a, b)
		s = (s * 1103515245 + 12345) % 2147483648

		return a + (b - a) * (s / 2147483648)
	end
end

local function room(x0, y0, x1, y1, z, high)
	return {
		{x0 - 40, y0 - 40, z - 16, x1 + 40, y1 + 40, z},
		{x0 - 40, y0 - 40, z, x0, y1 + 40, z + high}, {x1, y0 - 40, z, x1 + 40, y1 + 40, z + high},
		{x0 - 40, y0 - 40, z, x1 + 40, y0, z + high}, {x0 - 40, y1, z, x1 + 40, y1 + 40, z + high}
	}
end

local WORLDS = {}

-- pillars and crates of any size, some low enough to walk over
function WORLDS.clutter(rnd)
	local w, h = rnd(420, 560), rnd(420, 560)
	local b = room(0, 0, w, h, 0, 160)

	for _ = 1, 14 do
		local x, y, sx, sy = rnd(10, w - 70), rnd(10, h - 70), rnd(4, 60), rnd(4, 60)
		b[#b + 1] = {x, y, 0, x + sx, y + sy, rnd(0, 1) < 0.35 and rnd(4, 17) or rnd(24, 150)}
	end

	return b, {{x = w / 2, y = h / 2, any = true}}
end

-- a row of rooms behind thin walls, a door of 38 to 60 u in each (narrower ones have their own case)
function WORLDS.doors(rnd)
	local n, w, h = 4, 190, 240
	local b = room(0, 0, n * w, h, 0, 160)
	local must = {}

	for i = 1, n do
		must[i] = {x = (i - 0.5) * w, y = h / 2}

		if i < n then
			local x, y, d, t = i * w + rnd(-6, 6), rnd(30, h - 90), rnd(38, 60), rnd(2, 12)
			b[#b + 1] = {x, 0, 0, x + t, y, 160}
			b[#b + 1] = {x, y + d, 0, x + t, h, 160}
			b[#b + 1] = {x, y, 90, x + t, y + d, 160}
		end
	end

	return b, must
end

-- a straight flight of stairs in a stairwell, from one floor to the next
local function flight(riser, tread, wide, y0)
	local steps = 12
	local top, len = riser * steps, tread * steps
	local x0 = 200
	local b = room(0, 0, x0 + len + 200, 300, 0, top + 200)

	for i = 1, steps do b[#b + 1] = {x0 + (i - 1) * tread, y0, 0, x0 + len, y0 + wide, i * riser} end

	b[#b + 1] = {x0 + len, 0, 0, x0 + len + 200, 300, top}
	b[#b + 1] = {x0, 0, 0, x0 + len, y0, top + 100}
	b[#b + 1] = {x0, y0 + wide, 0, x0 + len, 300, top + 100}

	return b, {{x = 90, y = 150, z = 0}, {x = x0 + len + 100, y = 150, z = top}}
end

-- treads no shorter than a cell of the grid (shorter ones have their own case)
function WORLDS.stairs(rnd)
	return flight(rnd(7, 17.5), rnd(13.5, 34), rnd(40, 130), rnd(5, 150))
end

-- a catwalk over a pit: plates side by side, some of them holed, 300 u over the bottom
function WORLDS.pit(rnd)
	local b = room(-300, -300, 800, 800, -300, 600)
	local w, h = 500, 500
	local xs, ys = {0, rnd(90, 130), rnd(190, 230), rnd(290, 330), rnd(390, 420), w}, {0, rnd(90, 130), rnd(190, 230), rnd(290, 330), rnd(390, 420), h}

	for i = 1, 5 do
		for k = 1, 5 do
			if (i + k) % 2 == 1 or (i ~= 2 and i ~= 4) then b[#b + 1] = {xs[i], ys[k], -8, xs[i + 1], ys[k + 1], 0} end
		end
	end

	return b, {{x = 45, y = 45, z = 0}, {x = 455, y = 45, z = 0}}
end

-- a passage a body crosses crouched only, with a kerb in it
function WORLDS.crawl(rnd)
	local b = room(0, 0, 600, 220, 0, 160)
	local wide, y = rnd(38, 80), rnd(10, 120)

	b[#b + 1] = {220, 0, 0, 380, y, 160}
	b[#b + 1] = {220, y + wide, 0, 380, 220, 160}
	b[#b + 1] = {220, y, rnd(50, 68), 380, y + wide, 160}

	return b, {{x = 100, y = 110}, {x = 500, y = 110}}
end

-- a terrace: plateaus one step apart, cut at odd places, and a gentle ramp of 2 u slices up to them
function WORLDS.terrace(rnd)
	local b = room(0, 0, 560, 420, 0, 260)

	for i = 1, 5 do
		b[#b + 1] = {80 + i * rnd(50, 62), rnd(0, 60), 0, 560, 420 - rnd(0, 60), i * rnd(9, 17.5)}
	end

	return b, {{x = 40, y = 200, z = 0}}
end

-- the area at a point, or the nearest one within 20 u: two areas that touch along a part of a side only leave a band of half a cell between them (GetNearestNavArea reaches over it)
local function areaAt(list, x, y, z)
	local best, dist

	for _, a in ipairs(list) do
		local dx, dy = math.max(a.x0 - x, 0, x - a.x1), math.max(a.y0 - y, 0, y - a.y1)

		if dx <= 20 and dy <= 20 and math.abs(surface(a, x, y) - (z or 0)) < 30 then
			local d = dx + dy + math.abs(surface(a, x, y) - (z or 0))

			if not dist or d < dist then best, dist = a, d end
		end
	end

	return best
end

local function make(kind, seed)
	local boxes, must = WORLDS[kind](random(seed))
	local W = world(boxes)
	local b = boxes[1]
	local spawns = {}

	for _, m in ipairs(must) do
		if not m.any then spawns[#spawns + 1] = {m.x, m.y, (m.z or 0) + 2} end
	end

	local list = build(W, {spawns = spawns, nodes = {}, bounds = {x0 = b[1], y0 = b[2], x1 = b[4], y1 = b[5], top = 700}, spacing = 60})

	return W, list, must, boxes
end

local SEEDS = 20

local function each(fn)
	for kind in SortedPairs(WORLDS) do
		for seed = 1, SEEDS do fn(kind, seed, make(kind, seed)) end
	end
end

local function first(bad)
	return #bad == 0 and "none" or #bad .. ", first: " .. table.concat(bad, " | ", 1, math.min(#bad, 6))
end

-- two rooms of 240 u and a door in the wall between them, its near corner at (x, y)
local function twoRooms(x, y, wide, thick)
	return {
		{-40, -40, -16, 440, 280, 0}, {-40, -40, 0, 0, 280, 160}, {400, -40, 0, 440, 280, 160}, {-40, -40, 0, 440, 0, 160}, {-40, 240, 0, 440, 280, 160},
		{x, 0, 0, x + thick, y, 160}, {x, y + wide, 0, x + thick, 240, 160}, {x, y, 90, x + thick, y + wide, 160}
	}, {{x = 100, y = 120}, {x = 300, y = 120}}
end

-- the doors of one width a body cannot go through on the mesh, over every place of the wall and the door on the 13 u grid
local function doorsCut(wide)
	local cut, n, one = 0, 0

	for off = 0, 12 do
		for _, xo in ipairs({0, 3.3, 6.6, 9.9}) do
			local boxes, must = twoRooms(200 + xo, 80 + off, wide, 4)
			local W = world(boxes)
			local list = build(W, {spawns = {{100, 120, 2}, {300, 120, 2}}, nodes = {}, bounds = {x0 = -40, y0 = -40, x1 = 440, y1 = 280, top = 700}, spacing = 60})
			local a, b = areaAt(list, must[1].x, must[1].y), areaAt(list, must[2].x, must[2].y)
			local way = a and b and route(list, a, b)
			n = n + 1

			if not way or not walk(W, a, way, must[1].x, must[1].y, must[2].x, must[2].y) then
				cut = cut + 1
				one = one or string.format("wall at x %.1f, door from y %d", 200 + xo, 80 + off)
			end
		end
	end

	return cut, n, one
end

-- the same walker on a mesh that lies: what each check says of it
local function lying()
	local W = world(WORLDS.doors(random(1)))
	local function area(id, x0, y0, x1, y1, z)
		return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, c = {[0] = {x0, y0, z}, {x1, y0, z}, {x1, y1, z}, {x0, y1, z}}, to = {}, attr = 0}
	end

	return W, area
end

return ({
	groupName = "NavMeshNG a body walks the generated mesh, made-up worlds (server, pure)",
	beforeAll = function()
		NP = NavMeshNG.NavPrep
		NG = NavMeshNG.Require("NavGen")
	end,
	cases = {
		{
			name = "the walker itself: it is stopped by a wall a link crosses, it falls where an area has no floor, and it arrives over a kerb",
			timing = true,
			func = function()
				local W, area = lying()
				local a, b = area(1, 13, 13, 90, 227, 0), area(2, 90, 13, 260, 227, 0)
				a.to[1] = b
				local ok, why = walk(W, a, {b}, 30, 20, 250, 20) -- the wall between the first two rooms is there, the door is not
				expect(ok).to.beNil()
				expect(string.find(why, "STOPPED", 1, true) ~= nil).to.beTrue()

				local P = world({{0, 0, -8, 100, 100, 0}, {0, 0, -300, 400, 100, -290}})
				local c, d = area(1, 0, 0, 100, 100, 0), area(2, 100, 0, 300, 100, 0)
				ok, why = walk(P, c, {d}, 50, 50, 250, 50)
				expect(ok).to.beNil()
				expect(string.find(why, "FELL", 1, true) ~= nil).to.beTrue()

				local K = world({{0, 0, -8, 300, 100, 0}, {140, 0, 0, 150, 100, 18}})
				expect(walk(K, area(1, 0, 0, 145, 100, 0), {area(2, 145, 0, 300, 100, 0)}, 50, 50, 250, 50)).to.beTrue()
			end
		},
		{
			name = "every walk between random points of the mesh arrives: no wall in the way of a walking link, no fall",
			timing = true,
			func = function()
				local bad, n = {}, 0

				each(function(kind, seed, W, list)
					local rnd = random(seed + 1000)

					for _ = 1, 25 do
						local a, b = list[math.floor(rnd(1, #list + 0.999))], list[math.floor(rnd(1, #list + 0.999))]
						local way = a ~= b and route(list, a, b)

						if way then
							local sx, sy, gx, gy = (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2, (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2
							local ok, why = walk(W, a, way, sx, sy, gx, gy)
							n = n + 1

							if not ok then bad[#bad + 1] = string.format("%s %d: %s", kind, seed, why) end
						end
					end
				end)

				expect(n).to.beGreaterThan(600)
				expect(first(bad)).to.equal("none")
			end
		},
		{
			name = "no area hangs over a hole: half a body off its edges, there is a floor less than 60 u under it",
			timing = true,
			func = function()
				local bad, n = {}, 0

				each(function(kind, seed, W, list)
					for _, a in ipairs(list) do
						for i = 0, 4 do
							for k = 0, 4 do
								local mx, my = math.min(13, (a.x1 - a.x0) / 2), math.min(13, (a.y1 - a.y0) / 2)
								local x, y = a.x0 + mx + (a.x1 - a.x0 - 2 * mx) * i / 4, a.y0 + my + (a.y1 - a.y0 - 2 * my) * k / 4
								local z = surface(a, x, y)
								local f = W.stand(x, y, z, 0)
								n = n + 1

								if f and z - f > 60 then bad[#bad + 1] = string.format("%s %d: area %d at %.0f %.0f %.0f, a body rests at %s", kind, seed, a.id, x, y, z, tostring(f)) end
							end
						end
					end
				end)

				expect(n).to.beGreaterThan(10000)
				expect(first(bad)).to.equal("none")
			end
		},
		{
			name = "the places that must be joined are, both ways: through each door of 38 u or more, up and down the stairs, along the catwalk, under the low roof",
			timing = true,
			func = function()
				local bad = {}

				each(function(kind, seed, W, list, must)
					for i = 2, #must do
						local p, q = must[i - 1], must[i]
						local a, b = areaAt(list, p.x, p.y, p.z), areaAt(list, q.x, q.y, q.z)

						if not a or not b then
							bad[#bad + 1] = string.format("%s %d: no area at %s", kind, seed, a and i or i - 1)
						else
							for _, e in ipairs({{a, b, p, q}, {b, a, q, p}}) do
								local way = e[1] == e[2] and {} or route(list, e[1], e[2])

								if not way then
									bad[#bad + 1] = string.format("%s %d: no way from %.0f %.0f to %.0f %.0f", kind, seed, e[3].x, e[3].y, e[4].x, e[4].y)
								else
									local ok, why = walk(W, e[1], way, e[3].x, e[3].y, e[4].x, e[4].y)

									if not ok then bad[#bad + 1] = string.format("%s %d: %s", kind, seed, why) end
								end
							end
						end
					end
				end)

				expect(first(bad)).to.equal("none")
			end
		},
		{
			name = "a door a body fits in is crossed, wherever it is on the grid: 38, 44 and 48 u",
			timing = true,
			func = function()
				for _, wide in ipairs({38, 44, 48}) do
					local cut, n, one = doorsCut(wide)
					expect(string.format("%d u: %d of %d cut%s", wide, cut, n, one and ", " .. one or "")).to.equal(string.format("%d u: 0 of %d cut", wide, n))
				end
			end
		},
		{
			-- FAILS on ea6eb10 (T06): NG.SnapCorner / NG.LiftCorners raise a whole plane so that no point of it is under the floor, so a kerb or a crate at one end of an area lifts all of it
			name = "no area floats more than a step over the floor a body rests on",
			timing = true,
			func = function()
				local bad = {}

				each(function(kind, seed, W, list)
					local worst, at = STEP + 0.5, nil

					for _, a in ipairs(list) do
						for i = 0, 4 do
							for k = 0, 4 do
								local mx, my = math.min(13, (a.x1 - a.x0) / 2), math.min(13, (a.y1 - a.y0) / 2)
								local x, y = a.x0 + mx + (a.x1 - a.x0 - 2 * mx) * i / 4, a.y0 + my + (a.y1 - a.y0 - 2 * my) * k / 4
								local z = surface(a, x, y)
								local f = W.stand(x, y, z, 0)

								if f and z - f <= 60 and z - f > worst then worst, at = z - f, string.format("%s %d: %.0f u over the floor at %.0f %.0f (area %d)", kind, seed, z - f, x, y, a.id) end
							end
						end
					end

					bad[#bad + 1] = at
				end)

				expect(first(bad)).to.equal("none")
			end
		},
		{
			-- FAILS on ea6eb10 (T06): two risers fall inside one 13 u cell, so a move between two cells rises more than a step
			name = "a flight of stairs with treads of 12 u is joined, both ways: risers of 11, 13 and 16 u",
			timing = true,
			func = function()
				local bad = {}

				for _, s in ipairs({{12.8, 12.3, 116}, {15.9, 12.2, 48}, {11, 12.3, 90}}) do
					for y0 = 20, 32, 3 do
						local boxes, must = flight(s[1], s[2], s[3], y0)
						local W = world(boxes)
						local b = boxes[1]
						local list = build(W, {spawns = {{must[1].x, must[1].y, 2}, {must[2].x, must[2].y, must[2].z + 2}}, nodes = {}, bounds = {x0 = b[1], y0 = b[2], x1 = b[4], y1 = b[5], top = 700}, spacing = 60})
						local lo, hi = areaAt(list, must[1].x, must[1].y, 0), areaAt(list, must[2].x, must[2].y, must[2].z)

						if not (lo and hi and route(list, lo, hi) and route(list, hi, lo)) then bad[#bad + 1] = string.format("riser %.1f tread %.1f wide %d y %d", s[1], s[2], s[3], y0) end
					end
				end

				expect(first(bad)).to.equal("none")
			end
		},
		{
			-- FAILS on ea6eb10 (T06): the body fits (26 u), the walker of this file crosses them all, the mesh is cut at 60 % of the places of a 28 u door and at 4 % of a 34 u one. The cell in the doorway
			-- is moved aside to fit (NM-15, NG.NUDGE) but the move to it from the cell before is one straight diagonal, which clips the jamb: nothing tries the sidestep first, then the way in.
			name = "a NARROW door a body fits in is crossed, wherever it is on the grid: 28, 30, 32 and 34 u",
			timing = true,
			func = function()
				local got, want = {}, {}

				for _, wide in ipairs({28, 30, 32, 34}) do
					local cut, n, one = doorsCut(wide)
					got[#got + 1] = string.format("%d u: %d of %d cut%s", wide, cut, n, one and " (" .. one .. ")" or "")
					want[#want + 1] = string.format("%d u: 0 of %d cut", wide, n)
				end

				expect(table.concat(got, ", ")).to.equal(table.concat(want, ", "))
			end
		}
	}
})
