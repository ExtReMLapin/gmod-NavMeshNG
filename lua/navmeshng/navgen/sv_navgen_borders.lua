-- THE BORDERS OF A COVER: NG.ShortenBorders(G, R, opt), run on the cover before the wall rows and the merges (opt.borders of NG.Rectangles).
-- Why. A bot that crosses the border of two areas gets one more point on its path, and PathFollower::Update traces towards every point within its look-ahead (300 u) each tick: most of the CPU time of
-- a walking bot. How many borders a straight walk crosses goes with the LENGTH of the borders per surface of floor (2 / pi times it, measured on gm_construct and gm_lakeview), not with the number of
-- areas. The shortest cover of a floor with holes cannot be found in a useful time (NP-hard), so an existing cover is improved piece by piece.
-- How. For a rectangle and its neighbours (those the body walks to and from, of the same kind, kindsOf), the lines of their sides cut their union in a few boxes. Every full box of that small
-- grid is taken first in turn, the rest is filled with the largest boxes left; the cut with the smallest cost (width + height of each rectangle, plus NG.BORDER_AREA cells per rectangle: a search of a path
-- goes over the areas one by one) replaces the old one when it is cheaper. What was changed is looked at again, NG.BORDER_PASSES times at most.
-- A side that is walked along a part of it only (a step here, too high there) would send a bot against the high part: a cut that makes more of them is refused (mixed).
-- The rules of a rectangle: a full box of cells, every inner move accepted both ways, one kind, one plane (planeTol / planeTolAbove), the size cap.

local NG = NavMeshNG.NavGen
local D = NG.DEFAULTS
local find, key = NG.Find, NG.Key
local band = bit.band
local abs, floor, min, max = math.abs, math.floor, math.min, math.max

NG.BORDER_AREA = 4 -- what one more rectangle costs, in cells of border
NG.BORDER_NEAR = 6 -- the neighbours cut again with a rectangle: those with the longest shared side
NG.BORDER_PASSES = 6
NG.BORDER_FIRST = 16 -- the boxes tried as the first one of a new cut (the largest ones)
NG.BORDER_TRIES = 4 -- cuts of one cluster tried when the first is refused (mixed)

function NG.BorderLength(R)
	local s = 0

	for r = 1, R.count do s = s + R.x1[r] - R.x0[r] + R.y1[r] - R.y0[r] + 2 end

	return s
end

local X0, Y0, X1, Y1, ZF, GX, GY, MZ, ID, CELLS -- the cover being worked on; CELLS[r] = its cells row by row, false when it is not a full box
local GG, KIND, CAPN, TOL, TOLUP
local REACH = 64 -- u: a cell of the next column this far up or down is beside the side of a rectangle (more is another floor)

-- the kind of each cell, or nil when all cells are of one kind: 1 crouch (NM-11), 2 door frame (G.noMerge), "hurt ..." in a damage zone (G.hurt), "flight ..." (G.flight)
local function kindsOf(G)
	local n = G.count
	local cr = (G.crouchCells or 0) > 0 and G.cr or nil
	local nm = G.noMerge

	if nm and next(nm) == nil then nm = nil end

	if not (cr or nm or G.hurt or G.flight) then return nil end

	local kind = {}

	for c = 1, n do
		local k = 0

		if cr and cr[c] then k = 1 end
		if nm and nm[c] then k = k + 2 end

		kind[c] = cr and cr[c] and cr[c] ~= true and cr[c] or k -- a crouch cell with the body off its centre: with those of the same offset only
		if G.hurt and G.hurt[c] then kind[c] = "hurt " .. G.hurt[c] .. "/" .. kind[c] end
		if G.flight and G.flight[c] then kind[c] = "flight " .. G.flight[c] .. "/" .. kind[c] end
	end

	return kind
end

-- the neighbours of rectangle a that the body walks to and from, the longest shared side first
local function neighbours(a, most)
	local ix, iy, zv, dirs = GG.ix, GG.iy, GG.zv, GG.dirs
	local cells = CELLS[a]
	local w, h = X1[a] - X0[a] + 1, Y1[a] - Y0[a] + 1
	local touch, list = {}, {}

	local function side(c, dx, dy, go, back)
		if band(dirs[c], go) == 0 then return end

		local nc = find(GG, ix[c] + dx, iy[c] + dy, zv[c])

		if nc == nil or band(dirs[nc], back) == 0 or (KIND and KIND[nc] ~= KIND[c]) then return end

		local b = ID[nc]

		if b == nil or b == a or not CELLS[b] then return end

		if touch[b] == nil then
			touch[b] = 0
			list[#list + 1] = b
		end

		touch[b] = touch[b] + 1
	end

	for x = 1, w do
		side(cells[x], 0, -1, 8, 4)
		side(cells[(h - 1) * w + x], 0, 1, 4, 8)
	end

	for y = 1, h do
		side(cells[(y - 1) * w + 1], -1, 0, 2, 1)
		side(cells[y * w], 1, 0, 1, 2)
	end

	table.sort(list, function(p, q)
		if touch[p] ~= touch[q] then return touch[p] > touch[q] end

		return p < q
	end)

	if most then
		for i = #list, most + 1, -1 do list[i] = nil end
	end

	return list
end

-- how much of the sides of a rectangle is shut although another part of the same side, towards the same rectangle, is walked: in cells, each way counted. `cells` = its cells row by row, w wide.
local acc, ref, seen = {}, {}, {}

local function mixed(a, cells, w)
	local ix, iy, zv, dirs, col, nxt = GG.ix, GG.iy, GG.zv, GG.dirs, GG.col, GG.nxt
	local h = #cells / w
	local total = 0

	local function side(first, step, count, dx, dy, go, back)
		local ns = 0

		for i = 0, count - 1 do
			local c = cells[first + i * step]
			local q = col[key(ix[c] + dx, iy[c] + dy)]

			while q do
				local b = ID[q]

				if b ~= nil and b ~= a and abs(zv[q] - zv[c]) <= REACH then
					if acc[b] == nil then
						ns = ns + 1
						seen[ns] = b
						acc[b], ref[b], acc[-b], ref[-b] = 0, 0, 0, 0
					end

					if band(dirs[c], go) ~= 0 then acc[b] = acc[b] + 1 else ref[b] = ref[b] + 1 end
					if band(dirs[q], back) ~= 0 then acc[-b] = acc[-b] + 1 else ref[-b] = ref[-b] + 1 end
				end

				q = nxt[q]
			end
		end

		for i = 1, ns do
			local b = seen[i]

			if acc[b] > 0 then total = total + ref[b] end
			if acc[-b] > 0 then total = total + ref[-b] end

			acc[b], acc[-b] = nil, nil
		end
	end

	side(1, 1, w, 0, -1, 8, 4)
	side((h - 1) * w + 1, 1, w, 0, 1, 4, 8)
	side(1, w, h, -1, 0, 2, 1)
	side(w, w, h, 1, 0, 1, 2)

	return total
end

-- the small grid of the cluster: the sorted lines, the owner of each box
local lx, ly, own = {}, {}, {}
local nlx, nly = 0, 0

local function lines(out, members, lo, hi)
	local n = 0

	for i = 1, #members do
		n = n + 1
		out[n] = lo[members[i]]
		n = n + 1
		out[n] = hi[members[i]] + 1
	end

	for i = n + 1, #out do out[i] = nil end

	table.sort(out)

	local k = 1

	for i = 2, n do
		if out[i] ~= out[k] then
			k = k + 1
			out[k] = out[i]
		end
	end

	return k
end

-- the full boxes of the small grid: columns bx0..bx1, rows by0..by1
local bx0, by0, bx1, by1, bA, bH, bOK, order = {}, {}, {}, {}, {}, {}, {}, {}
local bGx, bGy, bZf, bMean = {}, {}, {}, {}
local cellAt, zAt = {}, {}

local function cellOf(r, x, y)
	return CELLS[r][(y - Y0[r]) * (X1[r] - X0[r] + 1) + x - X0[r] + 1]
end

-- may box k be ONE rectangle? (asked once per box) Leaves its plane in bGx, bGy, bZf, bMean.
local function fits(k)
	local ok = bOK[k]

	if ok ~= nil then return ok end

	bOK[k] = false

	local ax, ay, zx, zy = lx[bx0[k]], ly[by0[k]], lx[bx1[k] + 1] - 1, ly[by1[k] + 1] - 1
	local w, h = zx - ax + 1, zy - ay + 1
	local r0 = own[(by0[k] - 1) * nlx + bx0[k]]

	if ax >= X0[r0] and zx <= X1[r0] and ay >= Y0[r0] and zy <= Y1[r0] then
		-- a part of one old rectangle: its plane is good
		local sum = 0

		for y = ay, zy do
			for x = ax, zx do sum = sum + GG.zv[cellOf(r0, x, y)] end
		end

		bGx[k], bGy[k], bMean[k] = GX[r0], GY[r0], sum / (w * h)
		bZf[k] = ZF[r0] + GX[r0] * (ax - X0[r0]) + GY[r0] * (ay - Y0[r0])
		bOK[k] = true

		return true
	end

	local zv, dirs = GG.zv, GG.dirs
	local band5 = (TOL + TOLUP) * 2

	-- quick refusals: no plane is close enough to the four corners, or to the middle of a side
	local z00 = zv[cellOf(r0, ax, ay)]
	local z10 = zv[cellOf(own[(by0[k] - 1) * nlx + bx1[k]], zx, ay)]
	local z01 = zv[cellOf(own[(by1[k] - 1) * nlx + bx0[k]], ax, zy)]
	local z11 = zv[cellOf(own[(by1[k] - 1) * nlx + bx1[k]], zx, zy)]

	if abs(z00 + z11 - z10 - z01) > band5 then return false end

	-- the cells of the box, in rows
	for j = by0[k], by1[k] do
		for i = bx0[k], bx1[k] do
			local r = own[(j - 1) * nlx + i]
			local cells, rw = CELLS[r], X1[r] - X0[r] + 1

			for y = ly[j], ly[j + 1] - 1 do
				local from, to = (y - Y0[r]) * rw - X0[r] + 1, (y - ay) * w - ax + 1

				for x = lx[i], lx[i + 1] - 1 do cellAt[to + x] = cells[from + x] end
			end
		end
	end

	-- the moves across the old borders
	for i = bx0[k] + 1, bx1[k] do
		local x = lx[i] - ax

		for y = 0, h - 1 do
			local c, nc = cellAt[y * w + x], cellAt[y * w + x + 1]

			if ID[c] ~= ID[nc] and (band(dirs[c], 1) == 0 or band(dirs[nc], 2) == 0 or find(GG, GG.ix[c] + 1, GG.iy[c], zv[c]) ~= nc or (KIND and KIND[c] ~= KIND[nc])) then return false end
		end
	end

	for j = by0[k] + 1, by1[k] do
		local y = ly[j] - ay

		for x = 1, w do
			local c, nc = cellAt[(y - 1) * w + x], cellAt[y * w + x]

			if ID[c] ~= ID[nc] and (band(dirs[c], 4) == 0 or band(dirs[nc], 8) == 0 or find(GG, GG.ix[c], GG.iy[c] + 1, zv[c]) ~= nc or (KIND and KIND[c] ~= KIND[nc])) then return false end
		end
	end

	-- the least squares plane of a full box, moved to the middle of the allowed band
	local xm, ym = (w - 1) / 2, (h - 1) / 2
	local sz, sxz, syz = 0, 0, 0

	for y = 0, h - 1 do
		local base, row = y * w + 1, 0

		for x = 0, w - 1 do
			local z = zv[cellAt[base + x]]

			zAt[base + x] = z
			row = row + z
			sxz = sxz + (x - xm) * z
		end

		sz = sz + row
		syz = syz + (y - ym) * row
	end

	local mean = sz / (w * h)
	local gx = w > 1 and sxz / (h * w * (w * w - 1) / 12) or 0
	local gy = h > 1 and syz / (w * h * (h * h - 1) / 12) or 0
	local lo, hi = 1e30, -1e30

	for y = 0, h - 1 do
		local base = y * w + 1
		local pz = mean + gy * (y - ym)

		for x = 0, w - 1 do
			local d = zAt[base + x] - (pz + gx * (x - xm))

			if d < lo then lo = d end
			if d > hi then hi = d end
		end

		if hi - lo > TOL + TOLUP then return false end
	end

	bGx[k], bGy[k], bMean[k] = gx, gy, mean
	bZf[k] = mean + ((hi - TOLUP) + (lo + TOL)) / 2 - gx * xm - gy * ym
	bOK[k] = true

	return true
end

local function bigger(p, q)
	if bA[p] ~= bA[q] then return bA[p] > bA[q] end
	if bH[p] ~= bH[q] then return bH[p] < bH[q] end

	return p < q
end

local taken, best = {}, {}

local nBox, nFull = 0, 0

-- the small grid of the cluster and its full boxes, the largest first
local function gridOf(members)
	nlx, nly = lines(lx, members, X0, X1), lines(ly, members, Y0, Y1)

	local full = 0

	for i = 1, nlx * nly do own[i] = 0 end

	for m = 1, #members do
		local r = members[m]

		full = full + (X1[r] - X0[r] + 1) * (Y1[r] - Y0[r] + 1)

		for j = 1, nly - 1 do
			if ly[j] >= Y0[r] and ly[j] <= Y1[r] then
				for i = 1, nlx - 1 do
					if lx[i] >= X0[r] and lx[i] <= X1[r] then own[(j - 1) * nlx + i] = r end
				end
			end
		end
	end

	local n = 0

	for j0 = 1, nly - 1 do
		for i0 = 1, nlx - 1 do
			local reach = nlx - 1

			for j1 = j0, nly - 1 do
				local h = ly[j1 + 1] - ly[j0]

				if h > CAPN then break end

				local i = i0

				while i <= reach and own[(j1 - 1) * nlx + i] ~= 0 and lx[i + 1] - lx[i0] <= CAPN do i = i + 1 end

				reach = i - 1

				if reach < i0 then break end

				for i1 = i0, reach do
					local w = lx[i1 + 1] - lx[i0]

					n = n + 1
					bx0[n], by0[n], bx1[n], by1[n], bA[n], bH[n], bOK[n], order[n] = i0, j0, i1, j1, w * h, w + h, nil, n
				end
			end
		end
	end

	for i = n + 1, #order do order[i] = nil end

	table.sort(order, bigger)
	nBox, nFull = n, full
end

-- the cheapest cut of the cluster, in best[1..n]; nil when none is cheaper than `cost`
local function recut(cost, areaCost)
	local n, full = nBox, nFull
	local found

	for first = 1, min(n, NG.BORDER_FIRST) do
		local nt, sum, left = 0, 0, full
		local at = first
		local from = 1

		while left > 0 do
			local k = order[at]
			local free = bA[k] <= left

			for t = 1, nt do
				if not free then break end

				local o = taken[t]

				if bx0[k] <= bx1[o] and bx1[k] >= bx0[o] and by0[k] <= by1[o] and by1[k] >= by0[o] then free = false end
			end

			if free and sum + bH[k] + areaCost < cost and fits(k) then
				nt = nt + 1
				taken[nt] = k
				sum = sum + bH[k] + areaCost
				left = left - bA[k]
			elseif at == first and nt == 0 then
				break -- this box cannot be the first
			end

			if left > 0 then
				at = from
				from = from + 1

				if at > n then break end
			end
		end

		if left == 0 and sum < cost then
			cost, found = sum, nt

			for t = 1, nt do best[t] = taken[t] end
		end
	end

	return found
end

function NG.ShortenBorders(G, R, opt)
	opt = opt or {}

	local n = G.count
	local areaCost = opt.areaCost or NG.BORDER_AREA
	local near, passes, yield = opt.near or NG.BORDER_NEAR, opt.passes or NG.BORDER_PASSES, opt.yield

	GG, KIND = G, kindsOf(G)
	CAPN, TOL, TOLUP = opt.maxCells or D.maxCells, opt.planeTol or D.planeTol, opt.planeTolAbove or D.planeTolAbove
	X0, Y0, X1, Y1, ZF, GX, GY, MZ, ID, CELLS = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}

	local count = R.count
	local dirty, had = {}, {}

	for r = 1, count do
		X0[r], Y0[r], X1[r], Y1[r] = R.x0[r], R.y0[r], R.x1[r], R.y1[r]
		ZF[r], GX[r], GY[r], MZ[r] = R.zf[r], R.gx[r], R.gy[r], R.z[r]
		CELLS[r], dirty[r], had[r] = {}, true, 0
	end

	for c = 1, n do
		local r = R.id[c]

		ID[c] = r

		if r then
			CELLS[r][(G.iy[c] - Y0[r]) * (X1[r] - X0[r] + 1) + G.ix[c] - X0[r] + 1] = c
			had[r] = had[r] + 1
		end
	end

	for r = 1, count do
		if had[r] ~= (X1[r] - X0[r] + 1) * (Y1[r] - Y0[r] + 1) then CELLS[r] = false end -- two floors, or a hole: left as it is
	end

	local before = NG.BorderLength(R)
	local cuts, looked, refused = 0, 0, 0

	for pass = 1, passes do
		local changed = false
		local todo = count

		for a = 1, todo do
			if yield and a % 64 == 0 then yield(1 - 0.6 ^ (pass - 1 + a / todo), 1) end -- each pass has less to do than the one before (measured: about 0.6 of what was left)

			if dirty[a] and CELLS[a] then
				dirty[a] = false
				looked = looked + 1

				local around = neighbours(a, near)
				local members = {a}

				-- one floor only: a neighbour over another one of the cluster is left out
				for i = 1, #around do
					local b = around[i]
					local clash = false

					for m = 1, #members do
						local o = members[m]

						if X0[b] <= X1[o] and X1[b] >= X0[o] and Y0[b] <= Y1[o] and Y1[b] >= Y0[o] then clash = true break end
					end

					if not clash then members[#members + 1] = b end
				end

				local cost = 0

				for m = 1, #members do
					local r = members[m]

					cost = cost + X1[r] - X0[r] + Y1[r] - Y0[r] + 2 + areaCost
				end

				local made, nt

				if #members > 1 then
					local was = 0

					for m = 1, #members do was = was + mixed(members[m], CELLS[members[m]], X1[members[m]] - X0[members[m]] + 1) end

					gridOf(members)

					for _ = 1, NG.BORDER_TRIES do
						nt = recut(cost, areaCost)

						if nt == nil then break end

						-- the new rectangles, their cells read through the old ones
						made = {}

						for t = 1, nt do
							local k = best[t]
							local ax, ay, zx, zy = lx[bx0[k]], ly[by0[k]], lx[bx1[k] + 1] - 1, ly[by1[k] + 1] - 1
							local cells, m = {}, 0

							for j = by0[k], by1[k] do
								for y = ly[j], ly[j + 1] - 1 do
									for i = bx0[k], bx1[k] do
										local r = own[(j - 1) * nlx + i]
										local old, base = CELLS[r], (y - Y0[r]) * (X1[r] - X0[r] + 1) - X0[r] + 1

										for x = lx[i], lx[i + 1] - 1 do
											m = m + 1
											cells[m] = old[base + x]
										end
									end
								end
							end

							made[t] = {ax, ay, zx, zy, bZf[k], zx > ax and bGx[k] or 0, zy > ay and bGy[k] or 0, bMean[k], cells, k}
						end

						-- the old numbers are used again, new ones after the last
						for t = 1, nt do
							local r = members[t] or count + t - #members
							local cells = made[t][9]

							for i = 1, #cells do ID[cells[i]] = r end
						end

						local is, worst, most = 0, 1, -1

						for t = 1, nt do
							local x = mixed(members[t] or count + t - #members, made[t][9], made[t][3] - made[t][1] + 1)

							is = is + x

							if x > most then worst, most = t, x end
						end

						if is <= was then break end

						-- refused: the cells go back, the box with the most of it is not taken again
						for m = 1, #members do
							local cells = CELLS[members[m]]

							for i = 1, #cells do ID[cells[i]] = members[m] end
						end

						bOK[made[worst][10]] = false
						made, nt = nil, nil
						refused = refused + 1
					end
				end

				if nt then
					for m = 1, #members do CELLS[members[m]] = false end

					for t = 1, nt do
						local r = members[t]

						if r == nil then
							count = count + 1
							r = count
						end

						local q = made[t]

						X0[r], Y0[r], X1[r], Y1[r], ZF[r], GX[r], GY[r], MZ[r], CELLS[r] = q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9]
						members[t] = r
					end

					for t = nt + 1, #members do X0[members[t]] = nil end -- gone

					for t = 1, nt do
						dirty[members[t]] = true

						for _, b in ipairs(neighbours(members[t])) do dirty[b] = true end
					end

					cuts = cuts + 1
					changed = true
				end
			end
		end

		if not changed then break end
	end

	-- the survivors in order (a rectangle that is gone has no X0)
	local M = NG.CompactRects(G, {count = count}, {alive = X0, x0 = X0, y0 = Y0, x1 = X1, y1 = Y1, z = MZ, zf = ZF, gx = GX, gy = GY, id = ID, holeAt = {}})

	GG, KIND, X0, Y0, X1, Y1, ZF, GX, GY, MZ, ID, CELLS = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
	cellAt, zAt = {}, {}

	return M, {before = before, after = NG.BorderLength(M), areaCost = areaCost, cuts = cuts, looked = looked, refused = refused}
end

return NG
