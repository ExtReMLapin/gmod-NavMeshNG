-- ROOMS, OPENINGS AND BUILDINGS OF A SCANNED LEVEL (pure: no engine call, no file, no entity). sv_roomscan.lua gives the World, sv_rooms.lua runs this in slices and keeps the answer.
-- The method is a flood on a grid. A CELL is one floor of one column of 16 u; a LINK joins two cells of neighbour columns when a body goes from one to the other.
--   1. what is indoors: roofed cells, without the eaves, with the holes of a roof
--   2. every door, every lintel and the top of every flight of stairs closes the flood; a border without jambs, or as wide as the place behind it, opens again
--   3. openings as high as the ceiling: rows of links that get wider at both ends (mouths)
--   4. small pieces join a neighbour; places without walls (awning, bridge, shelter, the ground under a house on piles) are outdoors
--   5. what is left between two rooms is an opening; rooms joined by feet, stairs, ladders or a drop are a building
--
--   RoomFind.Detect(world, yield, progress) -> found        the fields of both are listed at Detect and at World below
--
-- World (arrays from 1): n, g (16), x0, y0 (column of a cell: x = x0 + ix * g); per cell f, c (floor, ceiling), ix, iy, sky, fill (top of furniture), disp (floor is terrain), void (no place);
--   m links: a, b (b is at +x or +y of a), axis (0 x, 1 y), walk and see (bits 1 2 4 8: the line 20, 40, 64 u over the higher floor and 8 u under the lower ceiling is free, for the body, for the eyes),
--   door (closed leaf that crosses the link, 0 = none); doors {seg = {x0, y0, x1, y1, z0, z1}}; ladders {{x, y, z} foot, {x, y, z} head}

NavMeshNG = NavMeshNG or {}
NavMeshNG.RoomFind = NavMeshNG.RoomFind or {}

local RF = NavMeshNG.RoomFind

-- lengths in units
RF.P = {
	STEP = 56, -- two floors closer than this are the same place for the flood (steps, low furniture)
	LINTEL = 10, -- a ceiling step of this height closes a link (a door of 108 under a ceiling of 120 has 12)
	EAVE = 48, -- a roofed strip this narrow, open to the sky along its length, is outdoors
	WALLS = 0.35, -- a room has at least this share of its cells between two walls (see openAir)
	TALL = 384, -- under a ceiling this high (the median of the place) a cliff or a pile is easily taken for a wall:
	TALL_WALLS = 0.6, -- the share it needs there (the beach under a house on piles has 0.41, a hall 1)
	DEEP = 160, -- a place with one open side is a room when it is this deep, a shelter when it is not
	HOLE = 0.2, -- a piece of sky whose outline is roof for this share is a hole in the roof of the room around it
	WIDE = 0.75, -- an opening under a lintel closes when it is narrower than this share of the space behind it
	MOUTH = 0.6, -- the same share for an opening as high as the ceiling
	JAMB = 32, -- its jambs, on each side
	GATE = 192, -- the widest opening: a wider one is a bay of the same place
	DEPTH = 64, -- how far behind an opening its space is measured
	SHORT = 1.5, -- a piece between two openings is the opening itself when its length is under SHORT x its width (or 96 u)
	CRUMB = 64 * 64, -- smaller pieces join a neighbour
	BODY = 0.4, -- a piece where a player 32 wide fits on less than this share of the cells is no room
	FURN = 110, -- furniture up to this height is filled
	RISE = 96, -- a flight of stairs of this height separates two levels
	DECK = 0.5, -- a room whose outline is open to the outdoors for this share is a deck (a covered terrace, an outside stair)
	LINK = 3, -- a room between two buildings is a link when it is this many times longer than wide
}

local P = RF.P
local band, floor, abs, max, min, sqrt, sort = bit.band, math.floor, math.abs, math.max, math.min, math.sqrt, table.sort
local BATCH = 8192 -- elements between two calls of yield

local yield = function() end -- the slice of the job, set by Detect
-- working lists used again by every flood (a big map has 200 000 links): parent of components, pick = the links it joins, pass = the links a caller chose for several of them
local parent, pick, pass = {}, {}, {}

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Graph helpers

local function filled(n, value)
	local t = {}

	for i = 1, n do t[i] = value end

	return t
end

-- the number of the component of each of n nodes joined by the pairs a-b where on is true, counted in the order of their lowest node -> numbers, count
local function components(n, m, a, b, on)
	yield()

	local number, count = {}, 0

	for i = 1, n do parent[i] = i end

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		if on[e] then
			local i, j = a[e], b[e]

			while parent[i] ~= i do
				parent[i] = parent[parent[i]]
				i = parent[i]
			end

			while parent[j] ~= j do
				parent[j] = parent[parent[j]]
				j = parent[j]
			end

			if i < j then
				parent[j] = i
			elseif j < i then
				parent[i] = j
			end
		end
	end

	-- the root of a component is its lowest node
	for i = 1, n do
		if i % BATCH == 0 then yield() end

		if parent[i] == i then
			count = count + 1
			number[i] = count
		else
			number[i] = number[parent[i]]
		end
	end

	return number, count
end

-- nb[d][cell] = the cell linked in direction d (0 +x, 1 -x, 2 +y, 3 -y), 0 = a wall
local function neighbours(W, on)
	yield()

	local nb = {[0] = filled(W.n, 0), filled(W.n, 0), filled(W.n, 0), filled(W.n, 0)}
	local a, b, axis = W.a, W.b, W.axis

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		if on[e] then
			nb[2 * axis[e]][a[e]] = b[e]
			nb[2 * axis[e] + 1][b[e]] = a[e]
		end
	end

	return nb
end

-- the straight free row along axis k through each cell: its lowest and its highest coordinate
local function rows(W, on, k)
	local axis = W.axis

	for e = 1, W.m do pick[e] = on[e] and axis[e] == k end

	local row, count = components(W.n, W.m, W.a, W.b, pick)
	local t = k == 1 and W.iy or W.ix
	local lowest, highest = filled(count, math.huge), filled(count, -1)

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		local r, v = row[i], t[i]

		if v < lowest[r] then lowest[r] = v end
		if v > highest[r] then highest[r] = v end
	end

	local lo, hi = {}, {}

	for i = 1, W.n do lo[i], hi[i] = lowest[row[i]], highest[row[i]] end

	return lo, hi
end

-- the length in cells of that row
local function widths(W, on, k)
	local lo, hi = rows(W, on, k)

	for i = 1, W.n do hi[i] = hi[i] - lo[i] + 1 end

	return hi
end

local function median(list)
	sort(list)

	local n = #list

	return n % 2 == 1 and list[(n + 1) / 2] or (list[n / 2] + list[n / 2 + 1]) / 2
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- 1. What is a roofed place

-- free: a body passes; base: and it is the same floor, give or take a step or a piece of furniture (from the floor to the top of a piece of furniture, but not from there to a higher floor)
local function bodyLinks(W)
	local f, c, a, b, walk, fill = W.f, W.c, W.a, W.b, W.walk, W.fill

	W.base, W.free, W.air = {}, {}, {}

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		local i, j, w = a[e], b[e], walk[e]
		local up = f[j] - f[i]
		local gap = min(c[i], c[j]) - max(f[i], f[j])
		local free = gap >= 40 and band(w, 3) == 3 and (band(w, 4) > 0 or gap < 65)
		local same

		if fill[i] and not fill[j] then
			same = up >= -P.FURN and up <= 18
		elseif fill[j] and not fill[i] then
			same = up <= P.FURN and up >= -18
		else
			same = abs(up) <= P.STEP
		end

		W.free[e], W.base[e] = free, free and same
		W.air[e] = free or band(w, 6) == 6
	end
end

-- links where the ceiling goes down by LINTEL and comes up again within DEPTH: neither a slope, nor a higher bay, nor a lower corridor.
-- W.rise = where it only rises, once: the end of a lower corridor when the width jumps too (mouths)
local function lintelSteps(W)
	local a, b, c, nb, axis = W.a, W.b, W.c, W.nb, W.axis
	local out, rise, reach = {}, {}, floor(P.DEPTH / W.g)

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		local i, j = a[e], b[e]

		out[e], rise[e] = false, false

		if W.base[e] and abs(c[i] - c[j]) >= P.LINTEL then
			local down = c[j] < c[i]
			local low, high = down and j or i, down and i or j
			local d = 2 * axis[e] + (down and 0 or 1)
			local slope, up, s = false, false, low

			for step = 1, reach do
				s = nb[d][s]

				if s == 0 then break end
				if c[s] - c[low] >= P.LINTEL then up = true end
				if step == 1 and c[low] - c[s] >= P.LINTEL then slope = true end
			end

			s = nb[d % 2 == 0 and d + 1 or d - 1][high]

			if s > 0 and c[s] - c[high] >= P.LINTEL then slope = true end

			out[e] = up
			rise[e] = not up and not slope
		end
	end

	W.rise = rise

	return out
end

-- roofed strips between a wall and the sky, or between two skies. A doorway is as narrow, but short
local function eaves(W, roof)
	local n, m, a, b, axis, f = W.n, W.m, W.a, W.b, W.axis, W.f
	local limit = floor(P.EAVE / W.g)
	local out = filled(n, false)

	for _ = 1, 4 do
		local new, any = {}, false

		for k = 0, 1 do
			local touch = {}

			for e = 1, m do
				if e % BATCH == 0 then yield() end

				pick[e] = false

				if axis[e] == k then
					local i, j = a[e], b[e]
					local ri, rj = roof[i] and not out[i], roof[j] and not out[j]

					if W.air[e] and ri ~= rj and abs(f[i] - f[j]) <= P.STEP then touch[ri and i or j] = true end

					pick[e] = W.base[e] and ri and rj
				end
			end

			local row, count = components(n, m, a, b, pick)
			local size, open = filled(count, 0), {}

			for i = 1, n do
				if i % BATCH == 0 then yield() end

				size[row[i]] = size[row[i]] + 1

				if touch[i] then open[row[i]] = true end
			end

			for i = 1, n do
				if i % BATCH == 0 then yield() end

				if roof[i] and not out[i] and open[row[i]] and size[row[i]] <= limit then
					new[i] = true
					any = true
				end
			end
		end

		if not any then break end

		for i = 1, n do out[i] = out[i] or new[i] or false end
	end

	for e = 1, m do pick[e] = W.base[e] and out[a[e]] and out[b[e]] end

	local strip, count = components(n, m, a, b, pick)
	local x1, x2, y1, y2 = filled(count, math.huge), filled(count, -1), filled(count, math.huge), filled(count, -1)

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		local r, x, y = strip[i], W.ix[i], W.iy[i]

		x1[r], x2[r], y1[r], y2[r] = min(x1[r], x), max(x2[r], x), min(y1[r], y), max(y2[r], y)
	end

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		local r = strip[i]

		out[i] = out[i] and max(x2[r] - x1[r], y2[r] - y1[r]) + 1 >= 2 * limit
	end

	return out
end

-- pieces of sky that belong to the roofed room around them: skylights, a roof half gone
local function roofHoles(W, roof)
	local n, m, a, b, sky, nb = W.n, W.m, W.a, W.b, W.sky, W.nb

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		local l = W.base[e] and W.door[e] == 0

		pick[e] = l and sky[a[e]] and sky[b[e]]
		pass[e] = l and roof[a[e]] and roof[b[e]] and not W.soft[e]
	end

	local s, countS = components(n, m, a, b, pick)
	local r, countR = components(n, m, a, b, pass)
	local areaS, areaR, outline, contact, big = filled(countS, 0), filled(countR, 0), filled(countS, 0), filled(countS, 0), filled(countS, 0)

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		local q = s[i]

		areaS[q], areaR[r[i]] = areaS[q] + 1, areaR[r[i]] + 1

		if sky[i] then
			for d = 0, 3 do
				local v = nb[d][i]

				if v == 0 or s[v] ~= q then outline[q] = outline[q] + 1 end
			end
		end
	end

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		if W.base[e] and W.door[e] == 0 then
			local i, j = a[e], b[e]
			local u, v

			if roof[i] and sky[j] then
				u, v = j, i
			elseif roof[j] and sky[i] then
				u, v = i, j
			end

			if u then
				contact[s[u]] = contact[s[u]] + 1
				big[s[u]] = max(big[s[u]], areaR[r[v]])
			end
		end
	end

	local hole = {}

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		local q = s[i]

		hole[i] = sky[i] and contact[q] >= P.HOLE * max(outline[q], 1) and areaS[q] <= big[q]
	end

	return hole
end

-- stairs and steep ramps: runs of 5 cells that climb at every cell. W.flight = number of the flight of a cell (0 = none), W.tall = its flight separates two levels.
-- -> the links at the top of every tall flight
local function flights(W)
	local n, m, a, b, f, nb, fill, link = W.n, W.m, W.a, W.b, W.f, W.nb, W.fill, W.link
	local on, run = filled(n, false), {}

	for d = 0, 3 do
		local way = nb[d]

		for i = 1, n do
			if i % BATCH == 0 then yield() end

			local s, ok = i, true

			run[1] = i

			for step = 2, 5 do
				local t = way[s]
				local up = t > 0 and f[t] - f[s] or 0

				if up < 2 or up > 36 or W.disp[s] then
					ok = false

					break
				end

				run[step] = t
				s = t
			end

			if ok and f[s] - f[i] >= 26 then
				for step = 1, 5 do on[run[step]] = true end
			end
		end

		yield()
	end

	for e = 1, m do pick[e] = link[e] and on[a[e]] and on[b[e]] and W.door[e] == 0 end

	local c, count = components(n, m, a, b, pick)
	-- the top is the third highest cell: a post beside the landing is not the top
	local low, h1, h2, h3 = filled(count, math.huge), {}, {}, {}

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		if on[i] then
			local r, z = c[i], f[i]

			if z < low[r] then low[r] = z end

			if not h1[r] or z > h1[r] then
				h1[r], h2[r], h3[r] = z, h1[r], h2[r]
			elseif not h2[r] or z > h2[r] then
				h2[r], h3[r] = z, h2[r]
			elseif not h3[r] or z > h3[r] then
				h3[r] = z
			end
		end
	end

	local flight, tall, top, out = {}, {}, {}, {}

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		flight[i], tall[i] = 0, false

		if on[i] then
			local r = c[i]
			local high = h3[r] or low[r]

			flight[i] = r
			tall[i] = high - low[r] >= P.RISE
			top[i] = tall[i] and f[i] >= high - 20
		end
	end

	W.flight, W.tall = flight, tall

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		local i, j = a[e], b[e]

		-- not over the banister
		if on[i] and fill[j] or on[j] and fill[i] then link[e] = false end

		out[e] = link[e] and (top[i] and not on[j] or top[j] and not on[i]) or false
	end

	return out
end

-- are the cells u and v, side by side along axis k, linked?
local function linked(W, k, u, v)
	return W.nb[2 * k][u] == v or W.nb[2 * k + 1][v] == u
end

-- the parallel links of axis k side by side, in rows: q = their numbers in the World, at = place in q of the link that starts at a cell, row = the row of each, count
local function linkRows(W, on, k, nb)
	local q, at, a, b = {}, {}, W.a, W.b

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		if W.axis[e] == k and on[e] then
			q[#q + 1] = e
			at[a[e]] = #q
		end
	end

	local side, from, to, good = nb[2 - 2 * k], {}, {}, {}

	for i = 1, #q do
		local e = q[i]
		local u, v = side[a[e]], side[b[e]]
		local next = u > 0 and v > 0 and at[u]

		from[i], to[i], good[i] = i, next or i, next and b[q[next]] == v or false
	end

	local row, count = components(#q, #q, from, to, good)

	return q, at, row, count
end

-- links that a straight row must not cross: doors, and lintels under 160 u wide between two walls
local function doorLike(W)
	local a, b, nb, m = W.a, W.b, W.nb, W.m
	local stop = {}

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		stop[e] = W.door[e] > 0 or W.top[e]
		pass[e] = W.soft[e] and W.link[e]
	end

	for k = 0, 1 do
		local q, at, row, count = linkRows(W, pass, k, nb)
		local size, wide, every = filled(count, 0), {}, {}

		for i = 1, #q do size[row[i]] = size[row[i]] + 1 end
		for r = 1, count do wide[r] = size[r] * W.g > 160 end

		for e = 1, m do
			if e % BATCH == 0 then yield() end

			if W.link[e] and W.axis[e] == k then every[a[e]] = b[e] end
		end

		-- a free link beside the end that is not under the lintel: no jamb there
		for d = 2 - 2 * k, 3 - 2 * k do
			for i = 1, #q do
				local u, v = nb[d][a[q[i]]], nb[d][b[q[i]]]

				if u > 0 and v > 0 and every[u] == v and not at[u] then wide[row[i]] = true end
			end
		end

		for i = 1, #q do
			if not wide[row[i]] then stop[q[i]] = true end
		end
	end

	return stop
end

-- links, roof, eaves, holes: fills W with what every step uses
local function prepare(W)
	local n, m, a, b, axis, f = W.n, W.m, W.a, W.b, W.axis, W.f

	bodyLinks(W)
	W.nb = neighbours(W, W.base)

	local steps, soft = lintelSteps(W), {}

	for e = 1, m do soft[e] = W.base[e] and (band(W.walk[e], 8) == 0 or steps[e]) end

	W.soft = soft

	local roof = {}

	for i = 1, n do roof[i] = not W.sky[i] and not W.void[i] end

	W.eave = eaves(W, roof)

	for i = 1, n do roof[i] = roof[i] and not W.eave[i] end

	local hole, inside, link = roofHoles(W, roof), {}, {}

	for i = 1, n do inside[i] = roof[i] or hole[i] end

	-- airto[d][cell]: open to the outdoors in direction d, not over the top of a wall
	local airto = {[0] = {}, {}, {}, {}}

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		local i, j, k = a[e], b[e], axis[e]

		if hole[i] or hole[j] then soft[e] = false end

		link[e] = W.base[e] and inside[i] and inside[j]

		if W.air[e] and inside[i] ~= inside[j] then
			local up = f[j] - f[i]

			if inside[i] then
				if up <= P.STEP then airto[2 * k][i] = true end
			elseif up >= -P.STEP then
				airto[2 * k + 1][j] = true
			end
		end
	end

	W.hole, W.inside, W.link, W.airto = hole, inside, link, airto
	W.nb = neighbours(W, link)
	W.top = flights(W)

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		local i, j = a[e], b[e]

		-- the ceiling over a flight is not a lintel
		if W.flight[i] > 0 and W.flight[i] == W.flight[j] then soft[e] = false end
		if W.tall[i] or W.tall[j] then W.rise[e] = false end
	end

	W.stop = doorLike(W)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Borders between the pieces of a flood

-- closed[link]: 0 = the flood passes, 1 = lintel, 2 = mouth, 3 = door or top of a flight
local function flood(W, closed)
	for e = 1, W.m do pick[e] = W.link[e] and closed[e] == 0 end

	return components(W.n, W.m, W.a, W.b, pick)
end

-- groups the border links q that touch, sharing a cell or side by side, with the same piece in front; behind them too, unless kind is given: then one line of lintel stays one border when the
-- pieces behind it change, and only links of the same kind join. -> lists of links, in the order of their first one
local function patches(W, q, lab, kinds, kind)
	local a, b, axis, nb = W.a, W.b, W.axis, W.nb
	local L, count = kinds + 1, #q
	local parent, share, codeA, codeB = {}, {}, {}, {}

	local function root(i)
		while parent[i] ~= i do
			parent[i] = parent[parent[i]]
			i = parent[i]
		end

		return i
	end

	local function join(i, j)
		i, j = root(i), root(j)
		parent[max(i, j)] = min(i, j)
	end

	for i = 1, count do
		local e = q[i]
		local u, v = a[e], b[e]
		local lu, lv, t = lab[u], lab[v], kind and kind[i] or 0
		local ku, kv = (u * L + lv) * 2 + t, (v * L + lu) * 2 + t
		local cu, cv = (u * 2 + axis[e]) * L + lv, (v * 2 + axis[e]) * L + lu

		parent[i] = i

		if share[ku] then join(i, share[ku]) else share[ku] = i end
		if share[kv] then join(i, share[kv]) else share[kv] = i end

		codeA[cu], codeB[cv] = codeA[cu] or i, codeB[cv] or i
	end

	-- the link beside this one, seen from its a cell, then from its b cell
	for i = 1, count do
		local e = q[i]
		local k, u, v = axis[e], a[e], b[e]
		local side = nb[2 - 2 * k]
		local x = side[u]
		local p = x > 0 and codeA[(x * 2 + k) * L + lab[v]]

		if p and (kind and kind[p] == kind[i] or not kind and lab[x] == lab[u]) then join(i, p) end

		x = side[v]
		p = x > 0 and codeB[(x * 2 + k) * L + lab[u]]

		if p and (kind and kind[p] == kind[i] or not kind and lab[x] == lab[v]) then join(i, p) end
	end

	local out, place = {}, {}

	for i = 1, count do
		local r = root(i)

		if not place[r] then
			out[#out + 1] = {}
			place[r] = out[#out]
		end

		place[r][#place[r] + 1] = q[i]
	end

	return out
end

-- a straight line on a grid, at any angle, has runs of one or two sides in one of the two directions; an L or a ring has long runs in both
local function straight(W, group)
	local shortest = math.huge

	for k = 0, 1 do
		local s, long, run = {}, 0, 0
		local u, t = k == 1 and W.iy or W.ix, k == 1 and W.ix or W.iy

		for i = 1, #group do
			if W.axis[group[i]] == k then s[#s + 1] = u[W.a[group[i]]] * 100000 + t[W.a[group[i]]] end
		end

		sort(s)

		for i = 1, #s do
			run = i > 1 and s[i] - s[i - 1] == 1 and run + 1 or 1
			long = max(long, run)
		end

		shortest = min(shortest, long)
	end

	return shortest <= 2
end

-- a border is a line of grid sides: is it straight, and do its two ends touch a wall (or the border of a third piece)?
local function endsWalled(W, lab, group)
	if not straight(W, group) then return false end

	local ends, any = {}, false

	for i = 1, #group do
		local e = group[i]
		local k = W.axis[e]
		local x, y = W.ix[W.a[e]] + 1 - k, W.iy[W.a[e]] + k -- low corner of the side between a and b

		for t = 0, 1 do
			local corner = (x + t * k) * 65536 + y + t * (1 - k)

			if ends[corner] == nil then ends[corner] = {e, t == 0 and 3 - 2 * k or 2 - 2 * k} else ends[corner] = false end
		end
	end

	for _, v in pairs(ends) do
		if v then
			local u, w = W.nb[v[2]][W.a[v[1]]], W.nb[v[2]][W.b[v[1]]]

			if u > 0 and w > 0 and lab[u] == lab[w] and linked(W, W.axis[v[1]], u, w) then return false end

			any = true
		end
	end

	return any
end

-- one record per border: the two pieces la < lb, its width w, the free widths wideA, wideB behind it and the rows rowA, rowB that touch it (cells), door / mouth = what closes it
local function borders(W, lab, count, closed)
	local a, b, axis, nb, m = W.a, W.b, W.axis, W.nb, W.m
	local q, kind = {}, {}

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		if W.link[e] and lab[a[e]] ~= lab[b[e]] then
			q[#q + 1] = e
			kind[#q] = (W.door[e] > 0 or W.top[e]) and 1 or 0
		end

		pass[e] = W.link[e] and not W.stop[e] and closed[e] < 2
	end

	if #q == 0 then return {} end

	local run = {[0] = widths(W, pass, 0), widths(W, pass, 1)}
	local reach = floor(P.DEPTH / W.g)

	-- the widest row found walking up to DEPTH from a cell in direction d
	local function deep(d, s)
		local r = run[d < 2 and 1 or 0]
		local best = r[s]

		for _ = 1, reach do
			s = nb[d][s]

			if s == 0 then break end

			best = max(best, r[s])
		end

		return best
	end

	local out = patches(W, q, lab, count, kind)

	for g = 1, #out do
		local edges = out[g]
		local along, hard, mouth = 0, 0, 0

		for i = 1, #edges do
			local e = edges[i]

			along = along + axis[e]

			if W.door[e] > 0 or W.top[e] then hard = hard + 1 end
			if closed[e] == 2 then mouth = mouth + 1 end
		end

		local k = along * 2 > #edges and 1 or 0
		local t, across = k == 1 and W.ix or W.iy, run[1 - k]
		local la, lb = lab[a[edges[1]]], lab[b[edges[1]]]

		la, lb = min(la, lb), max(la, lb)

		local r = {la = la, lb = lb, w = 0, wideA = 0, wideB = 0, rowA = 0, rowB = 0, door = hard > 0.3 * #edges, mouth = mouth > 0.5 * #edges, edges = edges}
		local seen = {}

		for i = 1, #edges do
			local e = edges[i]

			if axis[e] == k then
				local u, v, du, dv = a[e], b[e], 2 * k + 1, 2 * k

				if not seen[t[u]] then
					seen[t[u]] = true
					r.w = r.w + 1
				end

				if lab[u] ~= la then u, v, du, dv = v, u, dv, du end

				r.wideA, r.wideB = max(r.wideA, deep(du, u)), max(r.wideB, deep(dv, v))
				r.rowA, r.rowB = max(r.rowA, across[u]), max(r.rowB, across[v])
			end
		end

		out[g] = r

		if g % 256 == 0 then yield() end
	end

	return out
end

-- is this border an opening for the space on one side of it, or on the other?
local function narrow(W, r)
	if r.w * W.g > P.GATE then return false end

	local wide = max(r.wideA, r.wideB)

	if r.mouth then return r.w <= P.MOUTH * wide end

	return r.w < P.WIDE * wide
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- 2, 3, 4. The pieces

-- the number of indoor cells of each piece
local function sizes(W, lab, count)
	local size = filled(count, 0)

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if W.inside[i] then size[lab[i]] = size[lab[i]] + 1 end
	end

	return size
end

-- small pieces behind doors stay apart: a closet (one neighbour, no open air) is a room, a doorstep (open air) is outdoors
local function closets(W, lab, count, size)
	local a, b, airto = W.a, W.b, W.airto
	local air, other, several, open = {}, {}, {}, {}

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if airto[0][i] or airto[1][i] or airto[2][i] or airto[3][i] then air[lab[i]] = true end
	end

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		if W.link[e] then
			local i, j = lab[a[e]], lab[b[e]]

			if i ~= j then
				if other[i] and other[i] ~= j then several[i] = true end
				if other[j] and other[j] ~= i then several[j] = true end

				other[i], other[j] = j, i

				if W.door[e] == 0 then open[i], open[j] = true, true end
			end
		end
	end

	local closet, doorstep = {}, {}

	for i = 1, count do
		if other[i] and not open[i] then
			closet[i] = not air[i] and not several[i] and size[i] >= 4
			doorstep[i] = air[i]
		end
	end

	return closet, doorstep
end

-- pieces too small for a room join the neighbour with the longest border, a real piece first, through a doorway late, through a door last
local function crumbs(W, closed)
	local a, b = W.a, W.b

	for _ = 1, 8 do
		local lab, count = flood(W, closed)
		local size = sizes(W, lab, count)
		local closet, doorstep = closets(W, lab, count, size)
		local tiny = {}

		for i = 1, count do tiny[i] = size[i] * W.g * W.g < P.CRUMB and not closet[i] and not doorstep[i] end

		-- the borders of the tiny pieces, one record per neighbour
		local of, any = {}, false

		local function add(i, j, e)
			local mine = of[i] or {}
			local r = mine[j] or {j = j, n = 0, hard = 0, edges = {}}

			of[i], mine[j] = mine, r
			r.n = r.n + 1
			r.hard = r.hard + (W.stop[e] and 1 or 0) + ((W.door[e] > 0 or W.top[e]) and 99 or 0)
			r.edges[r.n] = e
			any = true
		end

		for e = 1, W.m do
			if e % BATCH == 0 then yield() end

			if W.link[e] then
				local i, j = lab[a[e]], lab[b[e]]

				if i ~= j then
					if tiny[i] then add(i, j, e) end
					if tiny[j] then add(j, i, e) end
				end
			end
		end

		if not any then return end

		for _, mine in pairs(of) do
			local best

			for _, r in pairs(mine) do
				r.hard = r.hard / r.n

				local better = not best

				if best then
					if r.hard ~= best.hard then
						better = r.hard < best.hard
					elseif tiny[r.j] ~= tiny[best.j] then
						better = tiny[best.j]
					elseif r.n ~= best.n then
						better = r.n > best.n
					elseif size[r.j] ~= size[best.j] then
						better = size[r.j] > size[best.j]
					else
						better = r.j < best.j
					end
				end

				if better then best = r end
			end

			for i = 1, best.n do closed[best.edges[i]] = 0 end
		end
	end
end

-- first pass: every lintel and every door closes; a border without jambs, or as wide as the space, opens again
local function lintels(W)
	local closed = {}

	for e = 1, W.m do closed[e] = W.link[e] and ((W.door[e] > 0 or W.top[e]) and 3 or W.soft[e] and 1) or 0 end

	for _ = 1, 6 do
		crumbs(W, closed)

		local lab, count = flood(W, closed)
		local any = false

		for _, r in ipairs(borders(W, lab, count, closed)) do
			if not r.door and not narrow(W, r) then
				any = true

				for i = 1, #r.edges do closed[r.edges[i]] = 0 end
			end
		end

		if not any then break end
	end

	-- a beam or a door that one can walk round inside the same room
	local lab = flood(W, closed)

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		if lab[W.a[e]] == lab[W.b[e]] then closed[e] = 0 end
	end

	return closed
end

-- second pass, openings as high as the ceiling: rows of parallel links whose free row gets longer at both ends and stays longer
local function mouths(W, closed)
	for e = 1, W.m do pass[e] = W.link[e] and not W.stop[e] end

	local nb = neighbours(W, pass)
	local reach, jamb = floor(P.DEPTH / W.g), floor(P.JAMB / W.g)

	for k = 0, 1 do
		local q, _, row, count = linkRows(W, pass, k, nb)
		local lo, hi = rows(W, pass, 1 - k)
		local t = k == 1 and W.ix or W.iy
		local w, rises, first, mid, cut = filled(count, 0), filled(count, 0), filled(count, math.huge), {}, {}

		for i = 1, #q do
			local r = row[i]

			w[r] = w[r] + 1
			first[r] = min(first[r], t[W.a[q[i]]])

			if W.rise[q[i]] then rises[r] = rises[r] + 1 end
		end

		for i = 1, #q do
			local r = row[i]

			-- the boards of a shelf give several links at the same place: the row is shorter than its links, any of them will do
			if not mid[r] or t[W.a[q[i]]] == first[r] + floor(w[r] / 2) then mid[r] = q[i] end
		end

		-- does the free row grow behind the row r, walking from cell s in direction d? Where the ceiling rises too, the width alone is enough
		local function opens(r, s, d)
			local rise, p0 = rises[r] >= 0.75 * w[r], first[r]
			local p1 = p0 + w[r] - 1

			for _ = 1, reach do
				if s == 0 or w[r] > P.MOUTH * (hi[s] - lo[s] + 1) then return false end
				if not rise and (p0 - lo[s] < jamb or hi[s] - p1 < jamb) then return false end

				s = nb[d][s]
			end

			return true
		end

		for r = 1, count do cut[r] = opens(r, W.a[mid[r]], 2 * k + 1) or opens(r, W.b[mid[r]], 2 * k) end

		for i = 1, #q do
			if cut[row[i]] then closed[q[i]] = 2 end
		end
	end
end

-- decides what each piece between openings is: an alcove (joins its room), the opening itself (joins one side), or a room
local function settle(W, closed)
	for _ = 1, 24 do
		crumbs(W, closed)

		local lab, count = flood(W, closed)
		local all, size = borders(W, lab, count, closed), sizes(W, lab, count)
		local of, order, gone, host, reopen = {}, {}, {}, {}, {}

		for _, r in ipairs(all) do
			for _, i in ipairs({r.la, r.lb}) do
				if not of[i] then
					of[i] = {}
					order[#order + 1] = i
				end

				of[i][#of[i] + 1] = r
			end
		end

		sort(order, function(i, j)
			if size[i] ~= size[j] then return size[i] < size[j] end

			return i < j
		end)

		for _, i in ipairs(order) do
			local mine = of[i]
			local own, widest, other, several, mouthsOnly = 0, nil, nil, false, true

			for _, r in ipairs(mine) do
				local j = r.la == i and r.lb or r.la

				if other and other ~= j then several = true end

				other = j
				mouthsOnly = mouthsOnly and r.mouth

				-- the piece is as narrow as the opening
				if not r.door and r.w >= P.WIDE * (r.la == i and r.rowA or r.rowB) then
					own = own + 1

					if not widest or r.w > widest.w or r.w == widest.w and r.edges[1] < widest.edges[1] then widest = r end
				end
			end

			if widest then
				local short = size[i] / widest.w * W.g <= max(96, P.SHORT * widest.w * W.g)
				local join

				if #mine == 1 then
					join = short and (widest.mouth or size[i] * W.g * W.g < 4 * P.CRUMB)
				elseif not several then
					join = mouthsOnly
				else
					join = own > 1 and short
				end

				local j = widest.la == i and widest.lb or widest.la

				if join and not gone[i] and not host[i] and not gone[j] then
					gone[i], host[j] = true, true

					for _, r in ipairs(mine) do
						if r.la == j or r.lb == j then reopen[#reopen + 1] = r end
					end
				end
			end
		end

		-- a border that proved wide once the spaces are known
		if #reopen == 0 then
			for _, r in ipairs(all) do
				if not r.door and not (narrow(W, r) and endsWalled(W, lab, r.edges)) then reopen[#reopen + 1] = r end
			end
		end

		if #reopen == 0 then break end

		for _, r in ipairs(reopen) do
			for i = 1, #r.edges do closed[r.edges[i]] = 0 end
		end
	end

	return flood(W, closed)
end

-- pieces without walls (awning, bridge, terrace, shelter): a cell is indoors when the shorter of its two straight rows, along x and along y, ends at a wall on both sides, or when one of the four
-- ends alone is open and the row that leads to it is DEEP and at least half as long as the other one: three walls and a wide open side, a garage
local function openAir(W, lab, count)
	local size, open = {}, {}

	for k = 0, 1 do
		for e = 1, W.m do pick[e] = W.link[e] and W.axis[e] == k and lab[W.a[e]] == lab[W.b[e]] end

		local row, rowCount = components(W.n, W.m, W.a, W.b, pick)
		local length, one, two = filled(rowCount, 0), {}, {}

		for i = 1, W.n do
			if i % BATCH == 0 then yield() end

			local r = row[i]

			length[r] = length[r] + 1

			if W.airto[2 * k][i] then one[r] = true end
			if W.airto[2 * k + 1][i] then two[r] = true end
		end

		size[k], open[k] = {}, {}

		for i = 1, W.n do
			if i % BATCH == 0 then yield() end

			local r = row[i]

			size[k][i], open[k][i] = length[r], (one[r] and 1 or 0) + (two[r] and 1 or 0)
		end
	end

	local walled, total, airy, heights = filled(count, 0), filled(count, 0), {}, {}

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if W.inside[i] then
			local sx, sy, ox, oy = size[0][i], size[1][i], open[0][i], open[1][i]
			local ends = sx < sy and ox or sy < sx and oy or min(ox, oy)
			local deep, wide = sx, sy

			if ox == 0 then deep, wide = sy, sx end

			local r = lab[i]

			total[r] = total[r] + 1
			heights[r] = heights[r] or {}
			heights[r][total[r]] = W.c[i] - W.f[i]

			if ends == 0 or ox + oy == 1 and deep * W.g >= P.DEEP and deep * 2 >= wide then walled[r] = walled[r] + 1 end
		end
	end

	for r = 1, count do
		local share = walled[r] / max(total[r], 1)

		airy[r] = share < P.WALLS or share < P.TALL_WALLS and median(heights[r]) >= P.TALL
	end

	return airy
end

-- cells without a room inside a room (tops of high furniture) take the room beside and below them
local function fillHoles(W, lab)
	local f = W.f

	for _ = 1, 8 do
		local new, any = {}, false

		local function take(s, t)
			if lab[s] == 0 and lab[t] > 0 and W.inside[s] and not W.shelter[s] and f[s] >= f[t] - P.STEP and f[s] - f[t] <= 160 then
				new[s] = max(new[s] or 0, lab[t])
				any = true
			end
		end

		for e = 1, W.m do
			if e % BATCH == 0 then yield() end

			if W.free[e] then
				take(W.a[e], W.b[e])
				take(W.b[e], W.a[e])
			end
		end

		if not any then break end

		for s, r in pairs(new) do lab[s] = r end

		yield()
	end
end

-- Pieces where no player fits (the edge of a roof space, the top of a wall): host[piece] = the piece with the longest common side, over a ledge too, 0 = none. nil for the others
local function strips(W, lab, count, size, no)
	local nb, body = W.nb, filled(count, 0)
	local wide = {}

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		local right, up = nb[0][i], nb[2][i]
		local corner = right > 0 and up > 0 and nb[2][right] or 0

		if corner > 0 and nb[0][up] == corner and lab[i] == lab[right] and lab[i] == lab[up] and lab[i] == lab[corner] then
			wide[i], wide[right], wide[up], wide[corner] = true, true, true, true
		end
	end

	for i = 1, W.n do
		if wide[i] then body[lab[i]] = body[lab[i]] + 1 end
	end

	local slim, beside, host, any = {}, {}, {}, false

	for r = 1, count do
		if size[r] > 0 and not no[r] and body[r] < P.BODY * size[r] then slim[r], beside[r], host[r], any = true, {}, 0, true end
	end

	if not any then return host end

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		local i, j = lab[W.a[e]], lab[W.b[e]]

		if i ~= j and (slim[i] or slim[j]) and W.see[e] > 0 and W.inside[W.a[e]] and W.inside[W.b[e]] then
			if slim[i] and not slim[j] and not no[j] then beside[i][j] = (beside[i][j] or 0) + 1 end
			if slim[j] and not slim[i] and not no[i] then beside[j][i] = (beside[j][i] or 0) + 1 end
		end
	end

	for r, list in pairs(beside) do
		local most = 0

		for other, n in pairs(list) do
			if n > most or n == most and other < host[r] then most, host[r] = n, other end
		end
	end

	return host
end

-- the room of every cell (0 = none, numbered from 1 by place), count
local function rooms(W)
	prepare(W)

	local closed = lintels(W)

	mouths(W, closed)

	local lab, count = settle(W, closed)
	local size = sizes(W, lab, count)
	local airy = openAir(W, lab, count)
	local closet, doorstep = closets(W, lab, count, size)
	local new, out, n = {}, {}, 0

	W.shelter = {}

	local no = {}

	for r = 1, count do no[r] = size[r] * W.g * W.g < P.CRUMB and not closet[r] or airy[r] end

	local host = strips(W, lab, count, size, no)

	for r = 1, count do
		new[r] = 0

		if not no[r] and not host[r] then
			n = n + 1
			new[r] = n
		end
	end

	for r, other in pairs(host) do new[r] = new[other] or 0 end

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		local r = lab[i]

		out[i] = W.inside[i] and new[r] or 0
		W.shelter[i] = W.inside[i] and (airy[r] or size[r] * W.g * W.g < P.CRUMB and doorstep[r]) or false
	end

	fillHoles(W, out)

	return out, n
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- 5. Openings

-- the floor of the room round a raised cell (window sill, top of furniture)
local function ground(W, lab)
	local f, nb = W.f, W.nb

	for _ = 1, 2 do
		local new = {}

		for i = 1, W.n do
			if i % BATCH == 0 then yield() end

			local z = f[i]

			new[i] = z

			if W.fill[i] then
				local low = z

				for d = 0, 3 do
					local v = nb[d][i]

					if v > 0 and lab[v] == lab[i] then low = min(low, f[v]) end
				end

				if z - low > 18 then new[i] = low end
			end
		end

		f = new
	end

	return f
end

-- the straight pieces of a border: its grid sides put end to end from one end, cut at the farthest point while it lies over 24 u from the line between the two ends; a hatch stays whole
local function sides(W, group)
	local corners, order, from, to, left, out = {}, {}, {}, {}, {}, {}
	local x1, x2, y1, y2 = math.huge, -1, math.huge, -1

	for i = 1, #group do
		local e = group[i]
		local k = W.axis[e]
		local x, y = W.ix[W.a[e]] + 1 - k, W.iy[W.a[e]] + k

		x1, x2, y1, y2 = min(x1, x), max(x2, x), min(y1, y), max(y2, y)
		from[i], to[i], left[i] = x * 65536 + y, (x + k) * 65536 + y + 1 - k, true

		for _, v in ipairs({from[i], to[i]}) do
			if not corners[v] then
				corners[v] = {}
				order[#order + 1] = v
			end

			corners[v][#corners[v] + 1] = i
		end
	end

	local function add(E, i, j)
		local piece = {}

		for s = i, j do piece[#piece + 1] = group[E[s]] end

		out[#out + 1] = piece
	end

	-- the sides E[i..j] go through the corners C[i..j + 1]
	local function cut(C, E, i, j)
		local ax, ay, bx, by = floor(C[i] / 65536), C[i] % 65536, floor(C[j + 1] / 65536), C[j + 1] % 65536
		local length = sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
		local far, where = -1, i

		for s = i, j + 1 do
			local x, y = floor(C[s] / 65536) - ax, C[s] % 65536 - ay
			local d = length > 0 and abs(x * (by - ay) - y * (bx - ax)) / length or sqrt(x * x + y * y)

			if d > far then far, where = d, s end
		end

		if far * W.g <= 24 then
			add(E, i, j)
		else
			cut(C, E, i, where - 1)
			cut(C, E, where, j)
		end
	end

	-- the free ends first, then what is left: rings
	sort(order, function(u, v)
		local free, other = #corners[u] == 1, #corners[v] == 1

		if free ~= other then return free end

		return u < v
	end)

	for _, start in ipairs(order) do
		local C, E, at = {start}, {}, start

		while true do
			local next

			for _, i in ipairs(corners[at]) do
				if left[i] then
					next = i

					break
				end
			end

			if not next then break end

			left[next] = nil
			at = from[next] == at and to[next] or from[next]
			E[#E + 1] = next
			C[#C + 1] = at
		end

		if #E > 0 then
			if at == start and max(x2 - x1, y2 - y1) <= 6 then add(E, 1, #E) else cut(C, E, 1, #E) end
		end
	end

	return out
end

-- LuaJIT 2.1.0-beta3, the one of the game, can crash while it compiles this function (a client, gm_late, 2026-12-29: access violation in lua_shared). It costs nothing to leave it interpreted
if jit then jit.off(sides, true) end

-- the record of one straight piece of border; feet = one walks through it. nil when nobody fits
local function record(W, lab, F, edges, feet, bottom, top)
	local a, b, n, g = W.a, W.b, #edges, W.g
	local X, Y, sumX, sumY = {}, {}, 0, 0

	-- the middles of the grid sides, in half cells: whole numbers, so that two equal distances are equal
	for i = 1, n do
		if i % BATCH == 0 then yield() end

		local e = edges[i]

		X[i], Y[i] = W.ix[a[e]] + W.ix[b[e]], W.iy[a[e]] + W.iy[b[e]]
		sumX, sumY = sumX + X[i], sumY + Y[i]
	end

	local function farthest(x, y, scale)
		local best, where = -1, 1

		for i = 1, n do
			if i % BATCH == 0 then yield() end

			local d = (X[i] * scale - x) ^ 2 + (Y[i] * scale - y) ^ 2

			if d > best then best, where = d, i end
		end

		return where
	end

	local i = farthest(sumX, sumY, n)
	local j = farthest(X[i], Y[i], 1)
	local ux, uy = (X[j] - X[i]) * g / 2, (Y[j] - Y[i]) * g / 2
	local length = sqrt(ux * ux + uy * uy)

	if length < 1 then
		ux, uy = W.axis[edges[1]], 1 - W.axis[edges[1]]
	else
		ux, uy = ux / length, uy / length
	end

	local half = g / 2 * max(abs(ux), abs(uy))
	local r1, r2 = lab[a[edges[1]]], lab[b[edges[1]]]
	local o = {x0 = W.x0 + X[i] * g / 2 - ux * half, y0 = W.y0 + Y[i] * g / 2 - uy * half, x1 = W.x0 + X[j] * g / 2 + ux * half, y1 = W.y0 + Y[j] * g / 2 + uy * half, r1 = r1, r2 = r2, see = true}
	local f1, f2, lows, highs = {}, {}, {}, {}
	local door, leaves, crossed, tops, free = 0, 0, false, 0, 0

	for q = 1, n do
		local e = edges[q]
		local u, v = a[e], b[e]
		local leaf = max(W.beside[u] or 0, W.beside[v] or 0)

		if lab[u] ~= r1 then u, v = v, u end

		f1[q], f2[q], lows[q], highs[q] = F[u], F[v], bottom[e], top[e]
		door = max(door, leaf)

		if leaf > 0 then leaves = leaves + 1 end
		if W.door[e] > 0 then crossed = true end
		if W.top[e] then tops = tops + 1 end
		if W.free[e] then free = free + 1 end
	end

	local z1, z2 = median(f1), median(f2)

	o.bottom, o.top = median(lows), median(highs)
	o.sill1, o.sill2 = o.bottom - z1, o.bottom - z2
	o.width = sqrt((o.x1 - o.x0) ^ 2 + (o.y1 - o.y0) ^ 2)
	o.z = r1 > 0 and r2 > 0 and max(z1, z2) or r1 > 0 and z1 or z2

	if door > 0 and (crossed or leaves >= 0.5 * n) then o.door = door end

	local sill = min(o.sill1, o.sill2)

	if tops > 0.5 * n then
		o.kind = "stairs"
	elseif o.door and (sill <= 18 or W.doors[door].seg[5] <= max(z1, z2) + 18) then
		o.kind = "door" -- the leaf says it: a solid frame may fill the gap
		feet = true
	elseif feet then
		o.kind = "passage"
	elseif sill <= 18 and free > 0.5 * n then
		o.kind = "ledge"
	else
		o.kind = "window"
	end

	o.walk = feet

	if o.width < 32 and o.kind ~= "door" or not feet and o.top - o.bottom < 16 then return nil end

	return o
end

-- a passage as deep as a wall or more: the opening goes to the middle of it, and the leaf that hangs anywhere in it makes it a door
local function centre(W, run, edges, o)
	if o.kind ~= "passage" and o.kind ~= "door" then return end

	local k, n = W.axis[edges[1]], #edges
	local across, along = k == 1 and W.iy or W.ix, k == 1 and W.ix or W.iy
	local line = across[W.a[edges[1]]]

	for i = 1, n do
		if i % BATCH == 0 then yield() end

		if W.axis[edges[i]] ~= k or across[W.a[edges[i]]] ~= line then return end
	end

	sort(edges, function(u, v)
		if along[W.a[u]] ~= along[W.a[v]] then return along[W.a[u]] < along[W.a[v]] end

		return u < v
	end)

	local mid = edges[floor(n / 2) + 1]
	local hung = max(W.beside[W.a[mid]] or 0, W.beside[W.b[mid]] or 0)
	local limit = P.SHORT * o.width

	local function walk(s, d)
		local t = 0

		while s > 0 and run[1 - k][s] <= n + 1 and t * W.g <= limit do
			if t < 4 then hung = max(hung, W.beside[s] or 0) end

			s = W.nb[d][s]
			t = t + 1
		end

		return s > 0 and t * W.g <= limit and t or 0
	end

	local back = walk(W.a[mid], 2 * k + 1)
	local move = (walk(W.b[mid], 2 * k) - back) * W.g / 2

	if k == 0 then o.x0, o.x1 = o.x0 + move, o.x1 + move else o.y0, o.y1 = o.y0 + move, o.y1 + move end
	if hung > 0 then o.kind, o.door = "door", hung end
end

-- of two openings between the same rooms with their middles within 48 u, only the one for the feet, or the wider one, stays
local function distinct(list)
	local keep, near = {}, {}

	for i, o in ipairs(list) do o.order = i end

	sort(list, function(o, p)
		if o.walk ~= p.walk then return o.walk end
		if o.width ~= p.width then return o.width > p.width end

		return o.order < p.order
	end)

	for _, o in ipairs(list) do
		local key = min(o.r1, o.r2) * 65536 + max(o.r1, o.r2)
		local x, y, double = (o.x0 + o.x1) / 2, (o.y0 + o.y1) / 2, false

		near[key] = near[key] or {}

		for _, p in ipairs(near[key]) do
			if abs(p.z - o.z) < 48 and ((p.x0 + p.x1) / 2 - x) ^ 2 + ((p.y0 + p.y1) / 2 - y) ^ 2 < 48 * 48 then
				double = true

				break
			end
		end

		o.order = nil

		if not double then
			keep[#keep + 1] = o
			near[key][#near[key] + 1] = o
		end
	end

	return keep
end

-- the room around a point (the end of a ladder)
local function roomNear(W, lab, p)
	local best, room = math.huge, 0

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if lab[i] > 0 then
			local dx, dy, dz = abs(W.x0 + W.ix[i] * W.g - p[1]), abs(W.y0 + W.iy[i] * W.g - p[2]), abs(W.f[i] - p[3])

			if dx < 56 and dy < 56 and dz < 72 and dx + dy + dz < best then best, room = dx + dy + dz, lab[i] end
		end
	end

	return room
end

-- deck[room]: most of its outline is open to the outdoors, over a drop too. Its open sides are no windows and no ledges
local function decks(W, lab, count)
	local a, b, f = W.a, W.b, W.f
	local side = {[0] = {}, {}, {}, {}} -- [direction][cell]: 1 = goes on inside, 2 = the outdoors, nil = a wall

	for e = 1, W.m do
		if e % BATCH == 0 then yield() end

		local i, j, k = a[e], b[e], 2 * W.axis[e]

		if lab[i] > 0 and lab[j] > 0 then
			if lab[i] ~= lab[j] or W.air[e] then side[k][i], side[k + 1][j] = 1, 1 end
		elseif W.air[e] then
			if lab[i] > 0 and f[j] - f[i] <= P.STEP then side[k][i] = side[k][i] or 2 end
			if lab[j] > 0 and f[i] - f[j] <= P.STEP then side[k + 1][j] = side[k + 1][j] or 2 end
		end
	end

	local open, edge, deck = filled(count, 0), filled(count, 0), {}

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		local r = lab[i]

		for d = 0, r > 0 and 3 or -1 do
			local s = side[d][i]

			if s ~= 1 then edge[r] = edge[r] + 1 end
			if s == 2 then open[r] = open[r] + 1 end
		end
	end

	for r = 1, count do deck[r] = open[r] >= P.DECK * max(edge[r], 1) end

	return deck
end

-- one record per straight patch of links that cross from a room to another one or to the outdoors, with the feet or only with the eyes
local function openings(W, lab, count)
	local n, m, a, b, f, c, sky, see = W.n, W.m, W.a, W.b, W.f, W.c, W.sky, W.see
	local F = ground(W, lab)
	local feet, eyes, bottom, top, known = {}, {}, {}, {}, {}

	W.nb = neighbours(W, W.base)
	W.beside = {}
	W.deck = decks(W, lab, count)

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		if W.door[e] > 0 then W.beside[a[e]] = W.door[e] end
	end

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		if W.door[e] > 0 then W.beside[b[e]] = W.door[e] end
	end

	-- only the eyes reach a nook that is no room (the ledge outside a pane)
	for i = 1, n do known[i] = lab[i] > 0 or sky[i] or W.eave[i] or W.shelter[i] end

	for e = 1, m do
		if e % BATCH == 0 then yield() end

		local i, j = a[e], b[e]

		-- two cells under the open sky with a wall's height between them: over the top of a wall
		if lab[i] ~= lab[j] and (lab[i] > 0 or not W.void[i]) and (lab[j] > 0 or not W.void[j]) and not (sky[i] and sky[j] and abs(f[i] - f[j]) > 64) then
			local hi, lo, s = max(f[i], f[j]), min(c[i], c[j]), see[e]
			local up = hi - min(F[i], F[j]) -- from the floor of the room, not from the sill
			local flight = W.flight[i] > 0 or W.flight[j] > 0
			local bare = (lab[i] == 0 or lab[j] == 0) and W.deck[lab[i] + lab[j]] -- the open side of a deck: only what one walks through or hops down from counts

			if W.free[e] then
				if known[i] and known[j] then
					bottom[e], top[e] = hi, lo

					if (up <= 18 or abs(f[i] - f[j]) <= 36 and flight) and lo - hi >= 64 then
						feet[#feet + 1] = e
					elseif not bare or abs(f[i] - f[j]) <= P.FURN then
						eyes[#eyes + 1] = e
					end
				end
			elseif band(s, 6) > 0 and lo - hi >= 40 and not bare then
				bottom[e] = hi + (band(s, 1) > 0 and 0 or band(s, 2) > 0 and 32 or 52)
				top[e] = band(s, 8) > 0 and lo or max((hi + 64 + lo) / 2, bottom[e] + 16)
				eyes[#eyes + 1] = e
			end
		end
	end

	local run = {[0] = widths(W, W.base, 0), widths(W, W.base, 1)}
	local list = {}

	for pass = 1, 2 do
		for _, group in ipairs(patches(W, pass == 1 and feet or eyes, lab, count)) do
			for _, edges in ipairs(sides(W, group)) do
				local o = record(W, lab, F, edges, pass == 1, bottom, top)

				if o then
					centre(W, run, edges, o)
					list[#list + 1] = o
				end
			end

			yield()
		end
	end

	list = distinct(list)

	for _, l in ipairs(W.ladders) do
		local foot, head = l[1], l[2]

		list[#list + 1] = {x0 = foot[1], y0 = foot[2], x1 = head[1], y1 = head[2], z = foot[3], width = 32, bottom = foot[3], top = head[3], sill1 = 0, sill2 = 0, kind = "ladder", walk = true, see = true,
			r1 = roomNear(W, lab, foot), r2 = roomNear(W, lab, head)}
	end

	return list
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- 6. Buildings

-- does this opening put its two rooms in the same building? By feet, stairs or ladder, or by a drop from one to the other: a hole in a floor (the owner's choice, 2026-12-24)
function RF.Joins(o)
	return o.r1 > 0 and o.r2 > 0 and (o.walk or o.kind == "ledge")
end

-- length / width of every room: the width is the median of the shortest free row through its cells
local function slimness(W, lab, count)
	local short, cells = {}, {}

	for e = 1, W.m do pass[e] = W.link[e] and lab[W.a[e]] == lab[W.b[e]] end

	local rx, ry = widths(W, pass, 0), widths(W, pass, 1)

	for r = 1, count do cells[r] = {} end

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if lab[i] > 0 then cells[lab[i]][#cells[lab[i]] + 1] = min(rx[i], ry[i]) end
	end

	for r = 1, count do short[r] = #cells[r] > 0 and #cells[r] / max(1, median(cells[r])) ^ 2 or 1 end

	return short
end

-- the share of the outline of the wanted rooms behind which, within 48 u, there is another room of the same level
local function flanked(W, lab, wanted)
	local column, after, hit, total = {}, {}, {}, {}
	local key = function(x, y) return (x + 8) * 65536 + y + 8 end

	for i = 1, W.n do
		if i % BATCH == 0 then yield() end

		if lab[i] > 0 then
			local k = key(W.ix[i], W.iy[i])

			after[i], column[k] = column[k], i
		end
	end

	for d = 0, 3 do
		local dx, dy = d == 0 and 1 or d == 1 and -1 or 0, d == 2 and 1 or d == 3 and -1 or 0

		for i = 1, W.n do
			if i % BATCH == 0 then yield() end

			local r = lab[i]

			if r > 0 and wanted[r] and W.nb[d][i] == 0 then
				local near = false

				for t = 2, 4 do
					local v = column[key(W.ix[i] + t * dx, W.iy[i] + t * dy)]

					while v and not near do
						near = lab[v] ~= r and abs(W.f[v] - W.f[i]) < 72
						v = after[v]
					end
				end

				total[r] = (total[r] or 0) + 1

				if near then hit[r] = (hit[r] or 0) + 1 end
			end
		end
	end

	return function(r) return (hit[r] or 0) / max(total[r] or 0, 1) end
end

-- the groups of rooms, and the links: a long room alone between two groups that can live without it, and no deck: that one is part of the house
local function buildings(W, lab, count, list)
	local next, exits, degree = {}, {}, {}

	for r = 1, count do next[r], degree[r] = {}, 0 end

	for _, o in ipairs(list) do
		if RF.Joins(o) and o.r1 ~= o.r2 then
			if not next[o.r1][o.r2] then degree[o.r1], degree[o.r2] = degree[o.r1] + 1, degree[o.r2] + 1 end

			next[o.r1][o.r2], next[o.r2][o.r1] = true, true
		elseif o.walk and min(o.r1, o.r2) == 0 then
			exits[max(o.r1, o.r2)] = true
		end
	end

	-- the rooms reached from one without crossing those of without; has = one of them leads outdoors
	local function part(start, without)
		local seen, todo, has = {[start] = true}, {start}, false

		while #todo > 0 do
			local r = table.remove(todo)

			has = has or exits[r] or false

			for v in pairs(next[r]) do
				if not seen[v] and not without[v] then
					seen[v] = true
					todo[#todo + 1] = v
				end
			end
		end

		return seen, has
	end

	local slim, wanted, order, isLink, links = slimness(W, lab, count), {}, {}, {}, {}

	for r = 1, count do
		if degree[r] == 2 and slim[r] >= P.LINK and not W.deck[r] then
			wanted[r] = true
			order[#order + 1] = r
		end
	end

	if #order > 0 then
		local side = flanked(W, lab, wanted)

		sort(order, function(r, s)
			if slim[r] ~= slim[s] then return slim[r] > slim[s] end

			return r < s
		end)

		for _, r in ipairs(order) do
			if side(r) <= 0.25 then
				local x = pairs(next[r])(next[r])
				local y = pairs(next[r])(next[r], x)

				isLink[r] = true

				local one, oneOut = part(x, isLink)
				local _, twoOut = part(y, isLink)

				if one[y] or not oneOut or not twoOut then isLink[r] = nil end
			end
		end
	end

	local out, done = {}, {}

	for r = 1, count do
		if isLink[r] then
			links[#links + 1] = r
		elseif not done[r] then
			local mine = {}

			for v in pairs((part(r, isLink))) do
				done[v] = true
				mine[#mine + 1] = v
			end

			sort(mine)
			out[#out + 1] = mine
		end
	end

	return out, links
end

-- ---------------------------------------------------------------------------------------------------------------------------------------

-- Detect(world, slice, progress) -> {count = number of rooms, label = {room of each cell, 0 = none},
--   openings = {{x0, y0, x1, y1, z, width, bottom, top, sill1, sill2, kind, walk, see, r1, r2, door}} (r1, r2 = rooms, 0 = outdoors; door = place in world.doors),
--   buildings = {{room, ...}}, links = {room, ...}}. slice() is called often: it may yield; progress(done, total) twice, between its parts. The world gets working fields and is not to be used again
function RF.Detect(world, slice, progress)
	yield, progress = slice or function() end, progress or function() end

	local lab, count = rooms(world)
	progress(6, 10)
	local list = openings(world, lab, count)
	progress(9, 10)
	local groups, links = buildings(world, lab, count, list)

	parent, pick, pass, yield = {}, {}, {}, nil

	return {count = count, label = lab, openings = list, buildings = groups, links = links}
end
