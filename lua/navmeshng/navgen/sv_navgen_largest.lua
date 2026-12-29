-- NAVSOTA1 R2 ( R2, section 8): THE LARGEST-FIRST DECOMPOSITION (opt.decomp = "largest", navmeshng_navgen_decomp).
-- Plain words. The generator has sampled a grid of 13 u cells of floor; a COVER is a set of rectangles of cells that holds every cell exactly once. The cover "best" (NG.AnchoredRectangles)
-- walks the cells in scan order and, at each free cell, grows the best rectangle from it: an open road is cut by whatever cell is met first, which leaves long thin strips side by side.
-- Here the order is the size: the globally LARGEST free rectangle is taken first, then the next largest of what is left, and so on (the "Rect" mesh of Polyanya, IJCAI 2017, S1; the
-- research: gm_construct 33 708 -> 21 834 areas, the cost of a path search -69 %, upper bounds measured offline on the stored cells, section 8.5).
--
-- How (flat arrays, no closure and no Vector in a loop):
--  1. The cells are split into pieces of floor by the flood's own moves (a breadth-first walk, no trace): a PIECE is a set of cells joined by moves, and in a column that holds two floors
--     (a bridge over a road) the cells get layers 0, 1... that follow the moves, so the road and the bridge never share a grid.
--  2. Each piece (one layer of one component) gets a DENSE window: three flat arrays over its bounding box (cell, free, links east / north). A link between two neighbours exists only if the
--     flood accepted the move BOTH ways and the two cells are of the same KIND: a crouch cell (NM-11) and a door-frame cell (G.noMerge, the engine's NO_MERGE: such a cell never merges,
--     NM-16) keep rectangles of their own kind, so the passes that follow (EdgeRows, MergeFlat) leave a door-frame rectangle alone as they do with `best`. A nudged cell (G.ox / G.oy) is NOT a
--     kind: making it one moved 650 strips by NG.NudgeShift instead of 79 and tripled the overlaps (lint, gm_construct 26 u), so nudged cells join rectangles as they do in `best`.
--  3. The maximal free rectangles of a window are listed by the histogram and stack method (O(cells)), the biggest first (area, then the squarer, then the lower row and column) in a max-heap.
--     The best one is taken: it is cut to the largest piece that is a FULL box on one PLANE (every cell within planeTol below and planeTolAbove over it: the same rule as `best`, the plane
--     is the least-squares plane of the box, centred) with every inner move accepted, and stamped; the free cells of the box it came from are listed again. A candidate that an earlier
--     stamp has cut is listed again inside its own box: only the touched rows and columns are looked at again, never the whole window.
--  4. The leftovers 1 cell wide beside a big block are absorbed by the passes that run after every cover, NG.MergeFlat (the engine's MergeGeneratedAreas test: same extent on the shared side,
--     coplanar within 2 u, same attributes, size cap) and NG.EdgeRows. A "flat floor only" variant (the sloped cells left to `best`) was built and measured WORSE (gm_construct 26 u grid:
--     5 050 areas against 3 236 for `best`; 13 u product plan 50 499 against 34 336) and was removed.
-- Tie-break by the plane error (research R2 text) is NOT done: two candidates of equal area and squareness are ordered by position (see the report of NAVDECOMP1).
-- Result fields: as NG.GreedyRectangles, plus R.largest = {windows, cands, pops, relists, cuts, stray} for the jobs.
-- Research read: (R2), 8.5; the Python prototype tools/strips_lib.py (largest_first, _candidates).

local NG = NavMeshNG.NavGen
local D = NG.DEFAULTS
local key, find = NG.Key, NG.Find
local band, bor = bit.band, bit.bor
local abs, floor = math.abs, math.floor

local DX = {1, -1, 0, 0}
local DY = {0, 0, 1, -1}
local BIT = {1, 2, 4, 8}

NG.LARGEST_WINDOW = 4000000 -- most slots of one dense window; a bigger piece of floor is cut into tiles of NG.LARGEST_TILE cells
NG.LARGEST_TILE = 1024

-- the scratch of the window being solved (one at a time)
local wCell, wFree, wLk = {}, {}, {} -- per slot (y - 1) * width + x: the cell (0 = none), 1 when free, link bits (1 = to the east cell, 2 = to the north cell)
local wW = 0
local ZV

-- the candidates: the trimmed rectangle (cx..cy, at most cap on a side), the box it was cut from (ux..uy), the priority (cp1: area, then squareness; cp2: lower row, then column)
local cx0, cy0, cx1, cy1, ux0, uy0, ux1, uy1, cp1, cp2 = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local nCand = 0
local heap, hn = {}, 0
local hh, stX, stH = {}, {}, {}
local CAP = 96

local function hless(a, b)
	local pa, pb = cp1[a], cp1[b]

	if pa ~= pb then return pa < pb end

	return cp2[a] < cp2[b]
end

local function hpush(k)
	hn = hn + 1

	local i = hn

	while i > 1 do
		local p = floor(i / 2)

		if hless(heap[p], k) then
			heap[i] = heap[p]
			i = p
		else
			break
		end
	end

	heap[i] = k
end

local function hpop()
	local top = heap[1]
	local last = heap[hn]

	hn = hn - 1

	if hn > 0 then
		local i = 1

		while true do
			local l = i * 2

			if l > hn then break end

			local m = l

			if l + 1 <= hn and hless(heap[l], heap[l + 1]) then m = l + 1 end

			if hless(last, heap[m]) then
				heap[i] = heap[m]
				i = m
			else
				break
			end
		end

		heap[i] = last
	end

	return top
end

-- a maximal free rectangle: columns sx..right, rows y - sh + 1 .. y of the window. Not kept when every column could go on one row down (it is listed from the next row).
local function addCand(sx, right, sh, y, yb)
	local W = wW

	if y < yb then
		local b1, b2 = (y - 1) * W, y * W
		local grow = true

		for x = sx, right do
			if wFree[b2 + x] ~= 1 or band(wLk[b1 + x], 2) == 0 or (x < right and band(wLk[b2 + x], 1) == 0) then
				grow = false

				break
			end
		end

		if grow then return end
	end

	local tw, th = right - sx + 1, sh

	if tw > CAP then tw = CAP end
	if th > CAP then th = CAP end

	nCand = nCand + 1

	local k = nCand
	local sq = abs(tw - th)

	if sq > 127 then sq = 127 end

	cx0[k], cx1[k], cy1[k], cy0[k] = sx, sx + tw - 1, y, y - th + 1
	ux0[k], ux1[k], uy0[k], uy1[k] = sx, right, y - sh + 1, y
	cp1[k] = tw * th * 128 + (127 - sq)
	cp2[k] = (65535 - cy0[k]) * 65536 + (65535 - cx0[k])
	hpush(k)
end

-- the maximal free rectangles inside the box [xa, xb] x [ya, yb] of the window, by the histogram and the stack: a bar grows while the cell below is free and linked north, a run breaks where two
-- neighbours are not both free and linked east
local function listBox(xa, ya, xb, yb)
	local W = wW

	for x = xa, xb do hh[x] = 0 end

	for y = ya, yb do
		local base = (y - 1) * W

		for x = xa, xb do
			local s = base + x

			if wFree[s] == 1 then
				if y > ya and wFree[s - W] == 1 and band(wLk[s - W], 2) ~= 0 then hh[x] = hh[x] + 1 else hh[x] = 1 end
			else
				hh[x] = 0
			end
		end

		local top = 0

		for x = xa, xb + 1 do
			local cur = x <= xb and hh[x] or 0

			if x > xa and not (x <= xb and cur > 0 and hh[x - 1] > 0 and band(wLk[base + x - 1], 1) ~= 0) then
				-- a break between x - 1 and x: every bar on the stack ends at x - 1
				while top > 0 do
					if stH[top] > 0 then addCand(stX[top], x - 1, stH[top], y, yb) end

					top = top - 1
				end
			end

			if x <= xb then
				local start = x

				while top > 0 and stH[top] >= cur do
					if stH[top] > cur and stH[top] > 0 then addCand(stX[top], x - 1, stH[top], y, yb) end

					start = stX[top]
					top = top - 1
				end

				top = top + 1
				stX[top], stH[top] = start, cur
			end
		end

		-- the bars left at the end of the row were flushed by the break test at x = xb + 1
	end
end

local fGx, fGy, fZc, fMean = 0, 0, 0, 0

-- is the box [x0, x1] x [y0, y1] of free cells a valid rectangle: every inner move accepted (the link bits) and one plane within `tol` below and `tolUp` over every cell? The plane is the least
-- squares plane of the box (a full box: the normal equations are diagonal), moved to the middle of the allowed band. Leaves its slopes per cell in fGx, fGy, its height at the box centre in fZc
-- and the mean cell height in fMean.
local function fit(x0, y0, x1, y1, tol, tolUp)
	local w, h = x1 - x0 + 1, y1 - y0 + 1
	local W = wW
	local xm, ym = (w - 1) / 2, (h - 1) / 2
	local sz, sxz, syz = 0, 0, 0

	for y = y0, y1 do
		local base = (y - 1) * W
		local dy = y - y0 - ym

		for x = x0, x1 do
			local s = base + x
			local lk = wLk[s]

			if x < x1 and band(lk, 1) == 0 then return false end
			if y < y1 and band(lk, 2) == 0 then return false end

			local z = ZV[wCell[s]]

			sz = sz + z
			sxz = sxz + (x - x0 - xm) * z
			syz = syz + dy * z
		end
	end

	local mean = sz / (w * h)
	local gx = w > 1 and sxz / (h * w * (w * w - 1) / 12) or 0
	local gy = h > 1 and syz / (w * h * (h * h - 1) / 12) or 0
	local lo, hi = 1e30, -1e30

	for y = y0, y1 do
		local base = (y - 1) * W
		local pz = mean + gy * (y - y0 - ym)

		for x = x0, x1 do
			local d = ZV[wCell[base + x]] - (pz + gx * (x - x0 - xm))

			if d < lo then lo = d end
			if d > hi then hi = d end
		end
	end

	if hi - lo > tol + tolUp then return false end

	fGx, fGy, fMean = gx, gy, mean
	fZc = mean + ((hi - tolUp) + (lo + tol)) / 2

	return true
end

local sx0, sy0, sx1, sy1 = {}, {}, {}, {}
local pX0, pY0, pX1, pY1, pGx, pGy, pZc, pMean = 0, 0, 0, 0, 0, 0, 0, 0

-- the largest valid piece of the box (the box itself when it is valid, else the better half of it, found by halving the longer side). Returns its area; the piece is in pX0.. and its plane in pGx..
local function bestPart(x0, y0, x1, y1, tol, tolUp)
	local top = 1
	local bestA = 0

	sx0[1], sy0[1], sx1[1], sy1[1] = x0, y0, x1, y1

	while top > 0 do
		local ax0, ay0, ax1, ay1 = sx0[top], sy0[top], sx1[top], sy1[top]
		local w, h = ax1 - ax0 + 1, ay1 - ay0 + 1

		top = top - 1

		if w * h > bestA then
			if fit(ax0, ay0, ax1, ay1, tol, tolUp) then
				bestA = w * h
				pX0, pY0, pX1, pY1, pGx, pGy, pZc, pMean = ax0, ay0, ax1, ay1, fGx, fGy, fZc, fMean
			elseif w >= h and w > 1 then
				local m = ax0 + floor(w / 2)

				top = top + 1
				sx0[top], sy0[top], sx1[top], sy1[top] = m, ay0, ax1, ay1
				top = top + 1
				sx0[top], sy0[top], sx1[top], sy1[top] = ax0, ay0, m - 1, ay1
			elseif h > 1 then
				local m = ay0 + floor(h / 2)

				top = top + 1
				sx0[top], sy0[top], sx1[top], sy1[top] = ax0, m, ax1, ay1
				top = top + 1
				sx0[top], sy0[top], sx1[top], sy1[top] = ax0, ay0, ax1, m - 1
			end
		end
	end

	return bestA
end

-- covers one piece of floor: `list[1..cnt]` the cells (one layer of one component), the box [minx, maxx] x [miny, maxy] their bounding box, S the shared state of the run
local function solveWindow(S, list, cnt, minx, miny, maxx, maxy)
	local G, R, id = S.G, S.R, S.R.id
	local ix, iy, zv, dirs = G.ix, G.iy, G.zv, G.dirs
	local kind = S.kind
	local tol, tolUp = S.tol, S.tolUp
	local Wd, Hd = maxx - minx + 1, maxy - miny + 1
	local N = Wd * Hd

	wW, ZV, CAP = Wd, zv, S.cap

	for s = 1, N do
		wCell[s], wFree[s], wLk[s] = 0, 0, 0
	end

	for i = 1, cnt do
		local c = list[i]
		local s = (iy[c] - miny) * Wd + ix[c] - minx + 1

		wCell[s], wFree[s] = c, 1
	end

	-- the links: both ways accepted by the flood, same kind
	for i = 1, cnt do
		local c = list[i]
		local s = (iy[c] - miny) * Wd + ix[c] - minx + 1
		local d = dirs[c]
		local kc = kind and kind[c]

		if ix[c] < maxx and band(d, 1) ~= 0 then
			local nc = find(G, ix[c] + 1, iy[c], zv[c])

			if nc and wCell[s + 1] == nc and band(dirs[nc], 2) ~= 0 and (kind == nil or kind[nc] == kc) then wLk[s] = bor(wLk[s], 1) end
		end

		if iy[c] < maxy and band(d, 4) ~= 0 then
			local nc = find(G, ix[c], iy[c] + 1, zv[c])

			if nc and wCell[s + Wd] == nc and band(dirs[nc], 8) ~= 0 and (kind == nil or kind[nc] == kc) then wLk[s] = bor(wLk[s], 2) end
		end
	end

	local left = 0

	for s = 1, N do
		if wFree[s] == 1 then left = left + 1 end
	end

	if left == 0 then return end

	S.windows = S.windows + 1
	nCand, hn = 0, 0
	listBox(1, 1, Wd, Hd)

	local yield = S.yield
	local tail = 0

	while hn > 0 do
		local k = hpop()
		local free = true

		S.pops = S.pops + 1

		for y = cy0[k], cy1[k] do
			local base = (y - 1) * Wd

			for x = cx0[k], cx1[k] do
				if wFree[base + x] ~= 1 then
					free = false

					break
				end
			end

			if not free then break end
		end

		if not free then
			-- an earlier stamp cut it: the free cells of the box it came from are listed again
			S.relists = S.relists + 1
			listBox(ux0[k], uy0[k], ux1[k], uy1[k])
		else
			local area = bestPart(cx0[k], cy0[k], cx1[k], cy1[k], tol, tolUp)
			local w, h = pX1 - pX0 + 1, pY1 - pY0 + 1
			local r = R.count + 1

			R.count = r

			if area < (cx1[k] - cx0[k] + 1) * (cy1[k] - cy0[k] + 1) then S.cuts = S.cuts + 1 end

			for y = pY0, pY1 do
				local base = (y - 1) * Wd

				for x = pX0, pX1 do
					local s = base + x

					id[wCell[s]] = r
					wFree[s] = 0
				end
			end

			left = left - area

			local gx, gy = w > 1 and pGx or 0, h > 1 and pGy or 0

			R.x0[r], R.y0[r], R.x1[r], R.y1[r] = minx + pX0 - 1, miny + pY0 - 1, minx + pX1 - 1, miny + pY1 - 1
			R.z[r], R.gx[r], R.gy[r] = pMean, gx, gy
			R.zf[r] = pZc - gx * (w - 1) / 2 - gy * (h - 1) / 2

			if area < (ux1[k] - ux0[k] + 1) * (uy1[k] - uy0[k] + 1) then
				S.relists = S.relists + 1
				listBox(ux0[k], uy0[k], ux1[k], uy1[k])
			end

			S.done = S.done + area
			tail = tail + area

			if yield and tail >= NG.YIELD_EVERY then
				tail = 0
				yield(S.done, S.n)
			end
		end
	end

	S.cands = S.cands + nCand

	if left > 0 then
		-- cannot happen (every free cell is in a listed rectangle); one cell boxes, never an uncovered cell
		for y = 1, Hd do
			local base = (y - 1) * Wd

			for x = 1, Wd do
				local s = base + x

				if wFree[s] == 1 then
					local c = wCell[s]
					local r = R.count + 1

					R.count = r
					id[c] = r
					wFree[s] = 0
					R.x0[r], R.y0[r], R.x1[r], R.y1[r] = ix[c], iy[c], ix[c], iy[c]
					R.z[r], R.gx[r], R.gy[r], R.zf[r] = zv[c], 0, 0, zv[c]
					S.stray = S.stray + 1
				end
			end
		end
	end
end

-- a piece of floor: its bounding box, in tiles when the box has too many slots
local function runList(S, list, cnt)
	local ix, iy = S.G.ix, S.G.iy
	local minx, miny, maxx, maxy = 1e9, 1e9, -1e9, -1e9

	for i = 1, cnt do
		local c = list[i]
		local x, y = ix[c], iy[c]

		if x < minx then minx = x end
		if x > maxx then maxx = x end
		if y < miny then miny = y end
		if y > maxy then maxy = y end
	end

	if (maxx - minx + 1) * (maxy - miny + 1) > NG.LARGEST_WINDOW and cnt > 0 then
		local T = NG.LARGEST_TILE
		local subs, keys = {}, {}

		for i = 1, cnt do
			local c = list[i]
			local k = floor((ix[c] - minx) / T) * 65536 + floor((iy[c] - miny) / T)
			local t = subs[k]

			if t == nil then
				t = {n = 0}
				subs[k] = t
				keys[#keys + 1] = k
			end

			t.n = t.n + 1
			t[t.n] = c
		end

		table.sort(keys)

		for i = 1, #keys do
			local t = subs[keys[i]]

			runList(S, t, t.n)
		end

		return
	end

	solveWindow(S, list, cnt, minx, miny, maxx, maxy)
end

-- the kind of each cell, or nil when all cells are of one kind: 1 crouch (NM-11), 2 door frame (G.noMerge)
local function kindsOf(G)
	local n = G.count
	local cr = (G.crouchCells or 0) > 0 and G.cr or nil
	local nm = G.noMerge

	if nm and next(nm) == nil then nm = nil end

	if not (cr or nm) then return nil end

	local kind = {}

	for c = 1, n do
		local k = 0

		if cr and cr[c] then k = 1 end
		if nm and nm[c] then k = k + 2 end

		kind[c] = cr and cr[c] and cr[c] ~= true and cr[c] or k -- a crouch cell with the body off its centre: with those of the same offset only
	end

	return kind
end

NG.CellKinds = kindsOf -- sv_navgen_borders.lua

function NG.LargestRectangles(G, opt)
	opt = opt or {}

	local n = G.count
	local ix, iy, zv, dirs = G.ix, G.iy, G.zv, G.dirs
	local R = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local yield = opt.yield
	local S = {G = G, R = R, kind = kindsOf(G),
		tol = opt.planeTol or D.planeTol, tolUp = opt.planeTolAbove or D.planeTolAbove, cap = opt.maxCells or D.maxCells, yield = yield, n = n, done = 0,
		windows = 0, cands = 0, pops = 0, relists = 0, cuts = 0, stray = 0}
	local order = NG.CellOrder(G, opt)
	local lay, queue = {}, {}
	local visited = 0
	local col, nxt = G.col, G.nxt

	for c = 1, n do lay[c] = -1 end -- the layer of a cell, -1 = not reached yet (an array, not a hash)

	for oi = 1, n do
		local c0 = order[oi]

		if lay[c0] < 0 then
			-- one component: the cells reached by the flood's moves from c0, each in the layer of the cell it was reached from (the next free layer of its column when that is taken)
			local occ = {} -- the layers taken in the columns that hold more than one floor (a column with one cell cannot clash)
			local qh, qt, top = 1, 1, 0

			queue[1] = c0
			lay[c0] = 0

			if nxt[col[key(ix[c0], iy[c0])]] ~= nil then occ[key(ix[c0], iy[c0]) * 64] = true end

			while qh <= qt do
				local c = queue[qh]
				local L = lay[c]
				local d = dirs[c]

				qh = qh + 1
				visited = visited + 1

				if yield and visited % NG.YIELD_EVERY == 0 then yield(visited, n) end

				for k = 1, 4 do
					if band(d, BIT[k]) ~= 0 then
						local nc = find(G, ix[c] + DX[k], iy[c] + DY[k], zv[c])

						if nc ~= nil and lay[nc] < 0 then
							local kk = key(ix[nc], iy[nc])
							local l2 = L

							if nxt[col[kk]] ~= nil then
								kk = kk * 64

								while occ[kk + l2] do l2 = l2 + 1 end

								occ[kk + l2] = true
							end

							lay[nc] = l2

							if l2 > top then top = l2 end

							qt = qt + 1
							queue[qt] = nc
						end
					end
				end
			end

			if top == 0 then
				runList(S, queue, qt)
			else
				local lists = {}

				for i = 1, qt do
					local c = queue[i]
					local t = lists[lay[c]]

					if t == nil then
						t = {n = 0}
						lists[lay[c]] = t
					end

					t.n = t.n + 1
					t[t.n] = c
				end

				for L = 0, top do
					local t = lists[L]

					if t then runList(S, t, t.n) end
				end
			end
		end
	end

	-- the scratch is not kept between runs
	wCell, wFree, wLk, hh, stX, stH = {}, {}, {}, {}, {}, {}
	heap, hn, nCand = {}, 0, 0
	cx0, cy0, cx1, cy1, ux0, uy0, ux1, uy1, cp1, cp2 = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	ZV = nil

	R.largest = {windows = S.windows, cands = S.cands, pops = S.pops, relists = S.relists, cuts = S.cuts, stray = S.stray}

	return R
end

return NG
