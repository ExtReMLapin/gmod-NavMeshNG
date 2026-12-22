-- NM-16 MESH QUALITY (agent fmesh, 2026-11-27). The owner: "the generated areas, close but not linked, often in the
-- stairs" and "on the base one it is one big rectangle for the corridor, and on the generated one it is several small ones: filthy". Three passes over the generator's cells and
-- rectangles, each behind its own convar (sv_navprep.lua), all pure over the world seam (W) like the rest of lua/navmeshng/navgen:
--   NG.MarkNoMerge(G, boxes, opt)   G.noMerge[cell] = true for the cells whose body stands in a door frame (opt.boxes of NP.CollectSpec: func_door*, prop_door_rotating); the
--                                   two passes below never grow or merge a rectangle that holds such a cell (the engine's NO_MERGE, nav_generate.cpp BuildArea)
--   NG.EdgeRows(W, G, R, opt)       -> R2, rows   the WALL STRIPS: on the 13 u grid the body row that touches a wall loses a cell or two at every door frame, skirting board
--                                   or pipe that sticks a few u out of the wall, so the greedy cover makes the big area stop one row short of the wall and leaves the wall row
--                                   as a chain of 13 u strips (a corridor of gm_lakeview: one area and 8 strips). A rectangle takes the whole row beyond one of its sides
--                                   when every cell of that row is either a cell of a strip that lies entirely in the row, or a HOLE (no cell in the column, no cell
--                                   beyond it either: the wall side, and a floor at the plane under it: only the body did not fit there) with at most opt.maxHole cells in a
--                                   run (the width of a frame: ceil(body / cell)) and at least opt.minShare (60 %) of the row present. R2.holeAt[column key] = the rectangle
--                                   whose footprint covers the hole (NG.EdgeReach skips those cells). Up to opt.rows (2) rows per side.
--   NG.MergeFlat(G, R, opt)         -> R2, merged   the engine's MergeGeneratedAreas for FLAT floor: two rectangles with the same extent on the shared side (side by side, one
--                                   right after the other) whose cells all lie within opt.mergeTol (2 u) of one plane of slope at most opt.maxSlope (0.08: 4.6 degrees; a
-- stair and a ramp never merge: the ng5 merge with the 5 u plane tolerance put stair planes 5 u off the floor), every move
--                                   across the seam accepted by the flood (no wall, no rail, no step between them), no nudged cell (NG.NudgeShift keeps their shift), no
--                                   door-frame cell, and a size within the cap (opt.maxCells per axis) become ONE rectangle; repeated until nothing changes.
--   NG.TouchLinks(W, G, R, L, keep, opt) -> n   the TOUCHING PAIRS: two kept rectangles whose final footprints (NG.Bounds) touch with a walkable height change (NL.Pairs:
--                                   within a step both ways, down to opt.maxDz one way) and no link in that direction get one when the body sweeps across the seam
--                                   (W.sweep, 16 u inside each area, the lint's own test: tests/jobs/navmesh_lint_job.lua); a link the pruning passes cut on purpose
--                                   (L.cut: ng4 portal, ng5 lip, ng6 riser) is left cut. L.touch[a][b] = true for each one made; L.clear / lo / hi / axis are filled.
-- Research read: (MergeGeneratedAreas 2106-2255, BuildArea NO_MERGE 3262) (pairwise merge, coplanarity) (the
-- ng5 merge and why it failed the gate) (decompositions measured)(coverage numbers kept).

local NG = NavMeshNG.NavGen
local D = NG.DEFAULTS
local key, find = NG.Key, NG.Find
local band = bit.band
local abs, floor, ceil, max, min = math.abs, math.floor, math.ceil, math.max, math.min

local DX = {1, -1, 0, 0}
local DY = {0, 0, 1, -1}
local BIT = {1, 2, 4, 8}

-- the cells whose body (a square of side opt.body at the cell's body position, from the floor to 72 u) meets one of the boxes {x0, y0, z0, x1, y1, z1}
function NG.MarkNoMerge(G, boxes, opt)
	local half = ((opt and opt.body) or D.body) / 2
	local nm, n = G.noMerge or {}, 0

	G.noMerge = nm

	if not boxes or #boxes == 0 then return 0 end

	for c = 1, G.count do
		local x, y = NG.CellXY(G, c)
		local z = G.zv[c]

		for i = 1, #boxes do
			local b = boxes[i]

			if x + half > b[1] and x - half < b[4] and y + half > b[2] and y - half < b[5] and z + 72 > b[3] and z < b[6] then
				nm[c] = true
				n = n + 1

				break
			end
		end
	end

	return n
end

-- a rectangle the two passes leave alone: a door-frame cell, a nudged cell (its area is moved by NG.NudgeShift)
local function frozen(G, R, r, cellsOf)
	local list = cellsOf[r]
	local nm, ox, oy = G.noMerge, G.ox, G.oy

	for k = 1, #list do
		local c = list[k]

		if (nm and nm[c]) or (ox and ox[c]) or (oy and oy[c]) then return true end
	end

	return false
end

local function cellsByRect(G, R)
	local cellsOf = {}

	for r = 1, R.count do cellsOf[r] = {} end

	for c = 1, G.count do
		local r = R.id[c]

		if r then
			local t = cellsOf[r]
			t[#t + 1] = c
		end
	end

	return cellsOf
end

-- the survivors in order (alive[r]), every cell and every hole pointing at its new number; the plane, mean height and extents are the working arrays
local function compact(G, R, W)
	local M = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}, holeAt = {}}
	local newId = {}

	for r = 1, R.count do
		if W.alive[r] then
			local k = M.count + 1

			M.count = k
			newId[r] = k
			M.x0[k], M.y0[k], M.x1[k], M.y1[k] = W.x0[r], W.y0[r], W.x1[r], W.y1[r]
			M.z[k], M.zf[k], M.gx[k], M.gy[k] = W.z[r], W.zf[r], W.x1[r] > W.x0[r] and W.gx[r] or 0, W.y1[r] > W.y0[r] and W.gy[r] or 0
		end
	end

	for c = 1, G.count do
		local r = W.id[c]

		if r ~= nil then M.id[c] = newId[r] end
	end

	for k, r in pairs(W.holeAt) do
		if newId[r] then M.holeAt[k] = newId[r] end
	end

	return M
end

local function working(G, R)
	local Wk = {alive = {}, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}, holeAt = {}, n = {}}

	for r = 1, R.count do
		Wk.alive[r] = true
		Wk.x0[r], Wk.y0[r], Wk.x1[r], Wk.y1[r] = R.x0[r], R.y0[r], R.x1[r], R.y1[r]
		Wk.z[r], Wk.zf[r], Wk.gx[r], Wk.gy[r] = R.z[r], R.zf[r], R.gx[r], R.gy[r]
	end

	for c = 1, G.count do
		local r = R.id[c]

		Wk.id[c] = r

		if r then Wk.n[r] = (Wk.n[r] or 0) + 1 end
	end

	for k, r in pairs(R.holeAt or {}) do Wk.holeAt[k] = r end

	return Wk
end

-- the cell of rectangle r in the column (ix, iy) (working ids), or nil
local function cellOf(G, ids, r, ix, iy)
	local c = G.col[key(ix, iy)]

	while c do
		if ids[c] == r then return c end

		c = G.nxt[c]
	end

	return nil
end

function NG.EdgeRows(W, G, R, opt)
	opt = opt or {}
	local tol, tolUp = opt.planeTol or D.planeTol, opt.planeTolAbove or D.planeTolAbove
	local body, cell = opt.body or D.body, G.cell
	local maxHole = opt.maxHole or ceil(body / cell)
	local minShare = opt.minShare or 0.6
	local rowsMax = opt.rows or 2
	local cap = opt.maxCells or D.maxCells
	local yield = opt.yield
	local Wk = working(G, R)
	local ids, zv, dirs = Wk.id, G.zv, G.dirs
	local cellsOf = cellsByRect(G, R)
	local isFrozen = {}

	for r = 1, R.count do isFrozen[r] = frozen(G, R, r, cellsOf) end

	-- the biggest rectangles absorb first (ties: the lower number), so a corridor takes its wall rows, not a strip its neighbour strip
	local order = {}

	for r = 1, R.count do order[r] = r end

	table.sort(order, function(a, b)
		local na, nb = #cellsOf[a], #cellsOf[b]

		if na ~= nb then return na > nb end

		return a < b
	end)

	local rows, holesMade = 0, 0
	local strips, holes = {}, {}

	for oi = 1, #order do
		local A = order[oi]

		if yield and oi % 256 == 0 then yield(oi, #order) end

		if Wk.alive[A] and not isFrozen[A] then
			for d = 1, 4 do
				for _ = 1, rowsMax do
					local x0, y0, x1, y1 = Wk.x0[A], Wk.y0[A], Wk.x1[A], Wk.y1[A]
					local alongX = d >= 3 -- the row runs along x (a side +y / -y)
					local a0, a1 = alongX and x0 or y0, alongX and x1 or y1
					local fixed = (d == 1 and x1 + 1) or (d == 2 and x0 - 1) or (d == 3 and y1 + 1) or (y0 - 1)
					local inner = (d == 1 and x1) or (d == 2 and x0) or (d == 3 and y1) or y0
					local thick = alongX and (y1 - y0 + 1) or (x1 - x0 + 1)
					local zf, gx, gy = Wk.zf[A], Wk.gx[A], Wk.gy[A]

					if thick + 1 > cap then break end

					local present, nh, run, ok = 0, 0, 0, true
					local ns = 0
					local seen = {}
					local prevCell

					for t = a0, a1 do
						local ix, iy = alongX and t or fixed, alongX and fixed or t
						local jx, jy = alongX and t or inner, alongX and inner or t
						local ze = zf + gx * (ix - x0) + gy * (iy - y0)
						local ci = cellOf(G, ids, A, jx, jy)
						local c = find(G, ix, iy, ze)

						if c ~= nil and (zv[c] - ze > tolUp or zv[c] - ze < -tol) then
							ok = false
							break
						end

						if c ~= nil then
							local S = ids[c]

							-- a cell of a strip that lies entirely in this row and inside the side's range, reached from A's cell by an accepted move, and moved to from the previous one
							if S == nil or S == A or not Wk.alive[S] or isFrozen[S] or ci == nil or band(dirs[ci], BIT[d]) == 0 then ok = false break end

							local sOk

							if alongX then
								sOk = Wk.y0[S] == fixed and Wk.y1[S] == fixed and Wk.x0[S] >= a0 and Wk.x1[S] <= a1
							else
								sOk = Wk.x0[S] == fixed and Wk.x1[S] == fixed and Wk.y0[S] >= a0 and Wk.y1[S] <= a1
							end

							if not sOk then ok = false break end
							if prevCell and band(dirs[prevCell], alongX and BIT[1] or BIT[3]) == 0 then ok = false break end

							if not seen[S] then
								seen[S] = true
								ns = ns + 1
								strips[ns] = S
							end

							present, run, prevCell = present + 1, 0, c
						else
							-- a hole: nothing in the column at this floor nor beyond it (the wall side), a floor at the plane under it (only the body did not fit)
							local bx, by = ix + DX[d], iy + DY[d]

							if find(G, bx, by, ze) ~= nil or not (W and W.floor) then ok = false break end

							local f = W.floor(ix * cell, iy * cell, ze)

							if f == nil or f - ze > tolUp or f - ze < -tol then ok = false break end

							run, nh, prevCell = run + 1, nh + 1, nil
							holes[nh] = key(ix, iy)

							if run > maxHole then ok = false break end
						end
					end

					local len = a1 - a0 + 1

					if not ok or present == 0 or present < minShare * len then break end

					-- absorb: the strips' cells become A's, the holes are A's footprint
					local sum = Wk.z[A] * (Wk.n[A] or 0)

					for s = 1, ns do
						local S = strips[s]
						local list = cellsOf[S]

						for k = 1, #list do
							local c = list[k]

							ids[c] = A
							sum = sum + zv[c]
							cellsOf[A][#cellsOf[A] + 1] = c
						end

						Wk.n[A] = (Wk.n[A] or 0) + #list
						Wk.alive[S] = false
						cellsOf[S] = {}
					end

					for h = 1, nh do Wk.holeAt[holes[h]] = A end

					Wk.z[A] = sum / max(Wk.n[A], 1)

					if d == 1 then Wk.x1[A] = fixed elseif d == 2 then Wk.x0[A] = fixed elseif d == 3 then Wk.y1[A] = fixed else Wk.y0[A] = fixed end

					-- the plane keeps its slopes; zf is the plane at the new (x0, y0) corner
					Wk.zf[A] = zf + gx * (Wk.x0[A] - x0) + gy * (Wk.y0[A] - y0)
					rows = rows + 1
					holesMade = holesMade + nh
				end
			end
		end
	end

	local M = compact(G, R, Wk)

	M.edgeRows, M.edgeHoles = rows, holesMade

	return M, rows, holesMade
end

function NG.MergeFlat(G, R, opt)
	opt = opt or {}
	local cap = opt.maxCells or D.maxCells
	local mtol = opt.mergeTol or 2
	local cell = G.cell
	local maxSlope = (opt.maxSlope or 0.08) * cell -- u per cell
	local yield = opt.yield
	local Wk = working(G, R)
	local ids, zv, dirs = Wk.id, G.zv, G.dirs
	local x0, y0, x1, y1, zf, gx, gy, alive = Wk.x0, Wk.y0, Wk.x1, Wk.y1, Wk.zf, Wk.gx, Wk.gy, Wk.alive
	local holeAt = Wk.holeAt
	local cellsOf = cellsByRect(G, R)
	local isFrozen = {}

	for r = 1, R.count do isFrozen[r] = frozen(G, R, r, cellsOf) end

	-- every cell of the union lies within mtol of the plane through a's corner with slopes px, py (a hole of a or b is skipped)
	local function planeFits(a, b, ux0, uy0, ux1, uy1, px, py)
		if abs(px) > maxSlope or abs(py) > maxSlope then return false end

		local z0 = zf[a] + gx[a] * (ux0 - x0[a]) + gy[a] * (uy0 - y0[a])

		for ix = ux0, ux1 do
			for iy = uy0, uy1 do
				local c = cellOf(G, ids, a, ix, iy) or cellOf(G, ids, b, ix, iy)

				if c == nil then
					local h = holeAt[key(ix, iy)]

					if h ~= a and h ~= b then return false end
				elseif abs(zv[c] - (z0 + px * (ix - ux0) + py * (iy - uy0))) > mtol then
					return false
				end
			end
		end

		return true
	end

	local function try(a, b, alongY)
		if isFrozen[a] or isFrozen[b] then return false end

		local ax0, ay0, ax1, ay1 = x0[a], y0[a], x1[a], y1[a]
		local bx0, by0, bx1, by1 = x0[b], y0[b], x1[b], y1[b]

		if alongY then
			if ax0 ~= bx0 or ax1 ~= bx1 or by0 ~= ay1 + 1 or by1 - ay0 + 1 > cap then return false end
		else
			if ay0 ~= by0 or ay1 ~= by1 or bx0 ~= ax1 + 1 or bx1 - ax0 + 1 > cap then return false end
		end

		-- every move across the seam that has a cell on both sides was accepted by the flood; at least one such move
		local bitN = alongY and BIT[3] or BIT[1]
		local s0, s1 = alongY and ax0 or ay0, alongY and ax1 or ay1
		local moves = 0

		for t = s0, s1 do
			local ca, cb

			if alongY then
				ca, cb = cellOf(G, ids, a, t, ay1), cellOf(G, ids, b, t, by0)
			else
				ca, cb = cellOf(G, ids, a, ax1, t), cellOf(G, ids, b, bx0, t)
			end

			if ca ~= nil and cb ~= nil then
				if band(dirs[ca], bitN) == 0 then return false end

				moves = moves + 1
			elseif ca ~= nil or cb ~= nil then
				-- a cell facing a hole of the other: a hole is only at a wall, never across a seam
				return false
			end
		end

		if moves == 0 then return false end

		-- the plane: a's slopes, else b's, else flat
		local px = (ax1 > ax0 and gx[a]) or (bx1 > bx0 and gx[b]) or 0
		local py = (ay1 > ay0 and gy[a]) or (by1 > by0 and gy[b]) or 0
		local ux1, uy1 = alongY and ax1 or bx1, alongY and by1 or ay1

		if not planeFits(a, b, ax0, ay0, ux1, uy1, px, py) then
			-- the plane through the two means (a slope of 0 across the seam)
			if not planeFits(a, b, ax0, ay0, ux1, uy1, alongY and px or 0, alongY and 0 or py) then return false end

			if alongY then py = 0 else px = 0 end
		end

		local na, nb = #cellsOf[a], #cellsOf[b]

		for _, c in ipairs(cellsOf[b]) do
			ids[c] = a
			cellsOf[a][#cellsOf[a] + 1] = c
		end

		cellsOf[b] = {}

		for k, r in pairs(holeAt) do
			if r == b then holeAt[k] = a end
		end

		Wk.z[a] = (Wk.z[a] * na + Wk.z[b] * nb) / max(na + nb, 1)
		x1[a], y1[a] = ux1, uy1
		gx[a], gy[a] = px, py
		alive[b] = false

		return true
	end

	-- the rectangle that continues a past its last row (alongY) or column, found through the cell next to its corner (or a hole there)
	local function neighbour(a, alongY)
		local ix, iy = alongY and x0[a] or x1[a] + 1, alongY and y1[a] + 1 or y0[a]
		local c = G.col[key(ix, iy)]

		while c do
			local b = ids[c]

			if b ~= nil and b ~= a and alive[b] and x0[b] == ix and y0[b] == iy then return b end

			c = G.nxt[c]
		end

		local h = holeAt[key(ix, iy)]

		if h and h ~= a and alive[h] and x0[h] == ix and y0[h] == iy then return h end

		return nil
	end

	local merged = 0

	for pass = 1, 8 do
		local changed = false

		for a = 1, R.count do
			if yield and a % 256 == 0 then yield(a + (pass - 1) * R.count, R.count * 2) end

			if alive[a] then
				for _, alongY in ipairs({true, false}) do
					while alive[a] do
						local b = neighbour(a, alongY)

						if b == nil or not try(a, b, alongY) then break end

						merged = merged + 1
						changed = true
					end
				end
			end
		end

		if not changed then break end
	end

	local M = compact(G, R, Wk)

	M.merged = merged

	return M, merged
end

-- NM-16 RELINK (navmeshng_navgen_relink): the ng4 portal rule (NG.PrunePortals) judges the shared edge of two areas on their bounds BEFORE NG.EdgeReach (NM-15, added later)
-- pushes the open sides out; measured on gm_lakeview (26 u grid), the links it cut there had a final shared edge of 13 to 32 u (430 of 547 unlinked walkable pairs).
-- After NG.EdgeReach, a link cut by that rule whose final shared edge is at least opt.minPortal u (13: half a body, the 6.5 u portals of ng4 stay cut) is put back, both
-- ways, with its clearance (the shared edge). Returns the links restored (pairs).
function NG.Relink(G, R, L, keep, opt)
	local minPortal = (opt and opt.minPortal) or 13
	local cut, n = L.cut or {}, 0
	local list = {}

	for a, row in pairs(cut) do
		for b, why in pairs(row) do
			if why == "portal" and (keep == nil or (keep[a] and keep[b])) then list[#list + 1] = a * 16777216 + b end
		end
	end

	table.sort(list)

	for i = 1, #list do
		local a, b = floor(list[i] / 16777216), list[i] % 16777216
		local w = NG.PortalWidth(G, R, L, a, b)

		if w >= minPortal and w < math.huge then
			local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, L, a)
			local bx0, by0, bx1, by1 = NG.Bounds(G, R, L, b)
			local ox = min(ax1, bx1) - max(ax0, bx0)
			local axis, lo, hi = ox > 0 and "x" or "y", nil, nil

			if axis == "x" then lo, hi = max(ax0, bx0), min(ax1, bx1) else lo, hi = max(ay0, by0), min(ay1, by1) end

			for _, p in ipairs({{a, b}, {b, a}}) do
				local u, v = p[1], p[2]

				L.adj[u][v] = true

				if L.clear and L.clear[u] then L.clear[u][v], L.lo[u][v], L.hi[u][v], L.axis[u][v] = w, lo, hi, axis end
				if cut[u] then cut[u][v] = nil end
			end

			n = n + 1
		end
	end

	return n
end

-- the height of rectangle r's plane at the world point (x, y)
local function planeZ(G, R, r, x, y)
	local cell = G.cell

	return R.zf[r] + R.gx[r] * (x / cell - R.x0[r]) + R.gy[r] * (y / cell - R.y0[r])
end

NG.PlaneZAt = planeZ

-- NM-16 CLAMP (navmeshng_navgen_shift_hold): a rectangle moved by NG.NudgeShift (its cells hold the body a few u off the grid, a strip through a narrow door) overlapped the area
-- beside it by the move (6.5 or 10.9 u on the 26 u grid: 147 overlaps on gm_lakeview, 195 on gm_funkis); two areas over the same floor confuse navmesh.GetNavArea. Once the
-- footprints are final (after NG.EdgeReach), each moved side that runs into a kept neighbour at the same level is cut back to that neighbour's edge (R.shClamp[r], read by
-- NG.Bounds); the side never goes behind its own grid position, so no floor is lost (keeping the side on the grid instead lost 8 of 1500 engine floor points on rp_downtown).
-- Returns the sides clamped.
NG.CLAMP_DZ = NG.CLAMP_DZ or 4 -- u: the neighbour's plane within this of ours where they overlap is "the same floor". Measured on rp_downtown (parity job, 1500 engine floor points): 4 u keeps 97.5 % of the engine's floor, 12 u 96.3 %, the layer (36 u) 96.9 %; on gm_lakeview 26 u, 4 u leaves 47 of the 147 overlaps (12 u: 13)

function NG.ClampShifted(G, R, L, keep)
	local shx, shy = R.shx or {}, R.shy or {}
	local B = 128
	local grid, bnd = {}, {}
	local n = 0

	for r = 1, R.count do
		if keep == nil or keep[r] then
			local a, b, c, d = NG.Bounds(G, R, L, r)

			bnd[r] = {a, b, c, d}

			for gx_ = floor(a / B), floor(c / B) do
				for gy_ = floor(b / B), floor(d / B) do
					local k = gx_ * 100003 + gy_
					local t = grid[k]

					if not t then t = {} grid[k] = t end

					t[#t + 1] = r
				end
			end
		end
	end

	local clamp = {}

	for r, f in pairs(bnd) do
		local sx, sy = shx[r] or 0, shy[r] or 0

		if sx ~= 0 or sy ~= 0 then
			local x0, y0, x1, y1 = f[1], f[2], f[3], f[4]
			local cl = {}
			local seen = {}

			for gx_ = floor(x0 / B), floor(x1 / B) do
				for gy_ = floor(y0 / B), floor(y1 / B) do
					for _, o in ipairs(grid[gx_ * 100003 + gy_] or {}) do
						if o ~= r and not seen[o] and abs(R.z[o] - R.z[r]) < G.layer then
							seen[o] = true

							local g = bnd[o]
							local ox, oy = min(x1, g[3]) - max(x0, g[1]), min(y1, g[4]) - max(y0, g[2])

							local cx, cy = (max(x0, g[1]) + min(x1, g[3])) / 2, (max(y0, g[2]) + min(y1, g[4])) / 2

							-- the same floor where they overlap (within NG.CLAMP_DZ: a neighbour much higher or lower does not cover this floor for GetNavArea's height check)
							if ox > 0.5 and oy > 0.5 and abs(NG.PlaneZAt(G, R, o, cx, cy) - NG.PlaneZAt(G, R, r, cx, cy)) <= NG.CLAMP_DZ then
								-- the moved side that runs into o: cut it back to o's edge, never behind the side's grid position
								if sy > 0 and g[2] > y0 then cl[4] = max(min(cl[4] or y1, g[2]), y1 - sy)
								elseif sy < 0 and g[4] < y1 then cl[2] = min(max(cl[2] or y0, g[4]), y0 - sy) end

								if sx > 0 and g[1] > x0 then cl[3] = max(min(cl[3] or x1, g[1]), x1 - sx)
								elseif sx < 0 and g[3] < x1 then cl[1] = min(max(cl[1] or x0, g[3]), x0 - sx) end
							end
						end
					end
				end
			end

			if next(cl) then
				clamp[r] = cl

				for _ in pairs(cl) do n = n + 1 end
			end
		end
	end

	R.shClamp = clamp

	return n
end



-- fpinkstair (navmeshng_navgen_ledge_walk, NM-16 / ng6 follow-up, found on gm_pinkhouse): can the body walk from (px, py, pz) to (tx, ty, tz) when the height change is at most one
-- step? The straight sweep first (the lint's own test). A straight line from the higher end to the lower one lowers the hull while its back edge is still over the ledge it leaves
-- (its bottom is the step clearance, 18 u, above the feet): the landing of a stair, one tread 16 u under it, was "wall" in both directions and the first floor of the Pink House was
-- cut off. A walker puts its feet on the tread, walks level to the edge and steps down: so DOWN = level at the start height, then the drop at the far end; UP = the mirror (lift
-- where we stand, then level at the high height). Both legs are body sweeps: a wall, a fence or a prop in the way still refuses it. Only ever ADDS a pair the straight sweep refused.
-- fnavrisk (review of 62b42b4): the climb lifted the body on the spot, then went level at the high height, so a kerb or planter 19 to 37 u high between the floors (not a step: the
-- body's bottom is 18 u over the feet, so it passed over a kerb that a walker cannot climb) was "walked". A walker climbs where the floor rises, when the front of its body reaches the
-- riser: the climb goes level at the LOW height up to the point where the body's front is at the seam (sx, sy; default the middle of the two points), lifts there, then goes level at
-- the high height. A point that is already past that spot (the start close to the seam: the Pink House stair, whose next riser is 13 u further) lifts on the spot, as before. A kerb
-- higher than a step in front of the body at the seam refuses it.
function NG.LedgeWalk(W, px, py, pz, tx, ty, tz, step, sx, sy)
	if W.sweep(px, py, pz, tx, ty, tz) then return true end

	local dz = tz - pz

	if dz == 0 or abs(dz) > (step or D.step) then return false end

	if dz < 0 then
		return W.sweep(px, py, pz, tx, ty, pz) and W.sweep(tx, ty, pz, tx, ty, tz)
	end

	local mx, my = sx or (px + tx) / 2, sy or (py + ty) / 2
	local ux, uy = tx - px, ty - py
	local len = math.sqrt(ux * ux + uy * uy)
	local lx, ly = px, py

	if len > 0 then
		ux, uy = ux / len, uy / len

		-- how far along the line the body must walk at the low height so that its front reaches the seam (never backwards, never past the target)
		local back = max(0, min(len, (mx - px) * ux + (my - py) * uy - D.body / 2))

		lx, ly = px + ux * back, py + uy * back
	end

	return W.sweep(px, py, pz, lx, ly, pz) and W.sweep(lx, ly, pz, lx, ly, tz) and W.sweep(lx, ly, tz, tx, ty, tz)
end

-- fsliverdoor (navmeshng_navgen_drop_slivers, NM-19 follow-up, found on gm_floot_derws): do the neighbours of kept area `i` still join each other, over at most `hops` links, without it?
-- adj[a][b] = true is the (symmetric) walking link a <-> b, keep[a] the kept rectangles. A dead end (fewer than two neighbours) is no bridge. An area that is the only link between
-- two parts of the mesh (no way round) is never dropped. Pure (the sibling of NSL.WayRound in sv_navsliver.lua, over the generator's own tables).
function NG.SliverWayRound(adj, keep, i, hops)
	local ring = {}

	for b in pairs(adj[i] or {}) do
		if keep[b] and b ~= i then ring[#ring + 1] = b end
	end

	if #ring < 2 then return true end

	table.sort(ring)

	local want = {}

	for k = 2, #ring do want[ring[k]] = true end

	local left = #ring - 1
	local seen = {[i] = true, [ring[1]] = true}
	local frontier = {ring[1]}

	for _ = 1, hops or 6 do
		local nextFrontier = {}

		for _, v in ipairs(frontier) do
			for w in pairs(adj[v] or {}) do
				if keep[w] and not seen[w] then
					seen[w] = true
					nextFrontier[#nextFrontier + 1] = w

					if want[w] then
						want[w] = nil
						left = left - 1

						if left == 0 then return true end
					end
				end
			end
		end

		frontier = nextFrontier

		if #frontier == 0 then break end
	end

	return left == 0
end

NG.SLIVER_NARROW = 32 -- u: a kept area with a side under this is narrow (the hull of the brief; NSL.HULL in sv_navsliver.lua)
NG.SLIVER_HOPS = 6 -- the way round that lets a sliver go (NSL.HOPS)

-- fsliverdoor (navmeshng_navgen_drop_slivers, a defect fix; research): a kept rectangle with a FINAL side under 32 u (NG.Bounds) that the
-- body fits at NONE of nine places of (the centre, the corners and the edge middles, each pulled in by half the body, the places of sv_navsliver.lua) and that no sweep along its
-- long axis crosses is not floor a soldier plans a walk on: it is a row of floor between a wall and the area beside it that only a nudged cell (5.5 u off the grid) could stand in, and
-- the door frame beside it (NG.MarkNoMerge) kept NG.EdgeRows from joining it to that area. Left in the mesh it was an area nothing linked after the NM-19 pass cut it (6 of the 185
-- areas of gm_floot_derws: the soldier who stood on that floor had no start area for his path; GetNearestNavArea answers the sliver). It is dropped here, when the others still reach each
-- other round it within NG.SLIVER_HOPS links (never the only bridge), and has no drop, jump or ladder link (the landing of a fall is not a sliver). keep[r] = false. Returns the number dropped
-- and the list of their rectangles.
function NG.DropSlivers(W, G, R, L, keep, opt)
	opt = opt or {}
	local narrow, hops = opt.narrow or NG.SLIVER_NARROW, opt.hops or NG.SLIVER_HOPS
	local half = (opt.body or D.body) / 2
	local yield = opt.yield
	local adj, special = {}, {}

	for a = 1, R.count do
		if keep[a] then
			adj[a] = adj[a] or {}

			for b in pairs(L.adj[a]) do
				if keep[b] then
					adj[b] = adj[b] or {}
					adj[a][b], adj[b][a] = true, true
				end
			end

			for _, T in ipairs({L.drop or false, L.jump or false, L.ladder or false}) do
				if T and T[a] then
					for b in pairs(T[a]) do
						special[a], special[b] = true, true
					end
				end
			end
		end
	end

	local dropped, list = 0, {}
	local crouchOf = NG.CrouchRects(G, R) -- NM-11: a crouch area is narrow and the standing body fits nowhere in it by definition: it is not a sliver

	for r = 1, R.count do
		if yield and r % 256 == 0 then yield(r, R.count) end

		if keep[r] and not special[r] and not crouchOf[r] then
			local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
			local w, l = x1 - x0, y1 - y0

			if math.min(w, l) < narrow then
				local ix, iy = math.min(half, w / 2), math.min(half, l / 2)
				local xs, ys = {x0 + ix, (x0 + x1) / 2, x1 - ix}, {y0 + iy, (y0 + y1) / 2, y1 - iy}
				local fits = false

				for i = 1, 3 do
					for j = 1, 3 do
						if W.fits(xs[i], ys[j], planeZ(G, R, r, xs[i], ys[j])) then fits = true break end
					end

					if fits then break end
				end

				if not fits then
					local ax, ay, bx, by

					if w >= l then
						ax, ay, bx, by = xs[1], ys[2], xs[3], ys[2]
					else
						ax, ay, bx, by = xs[2], ys[1], xs[2], ys[3]
					end

					if not W.sweep(ax, ay, planeZ(G, R, r, ax, ay), bx, by, planeZ(G, R, r, bx, by)) and NG.SliverWayRound(adj, keep, r, hops) then
						keep[r] = false
						dropped = dropped + 1
						list[#list + 1] = r

						for b in pairs(adj[r]) do adj[b][r] = nil end

						adj[r] = {}
					end
				end
			end
		end
	end

	return dropped, list
end

function NG.TouchLinks(W, G, R, L, keep, opt)
	opt = opt or {}
	local step, maxDz = opt.step or D.step, opt.maxDz or 30
	local ledge = opt.ledge -- fpinkstair: navmeshng_navgen_ledge_walk (NG.LedgeWalk)
	local gap, into = opt.gap or 2, opt.into or 16
	local yield = opt.yield
	local B = 128
	local bx0, by0, bx1, by1 = {}, {}, {}, {}
	local grid, list = {}, {}

	for r = 1, R.count do
		if keep == nil or keep[r] then
			local a, b, c, d = NG.Bounds(G, R, L, r)

			bx0[r], by0[r], bx1[r], by1[r] = a, b, c, d
			list[#list + 1] = r

			for gx_ = floor((a - gap) / B), floor((c + gap) / B) do
				for gy_ = floor((b - gap) / B), floor((d + gap) / B) do
					local k = gx_ * 100003 + gy_
					local t = grid[k]

					if not t then t = {} grid[k] = t end

					t[#t + 1] = r
				end
			end
		end
	end

	local drop = L.drop or {}
	L.drop = drop

	for r = 1, R.count do drop[r] = drop[r] or {} end
	L.touch = L.touch or {}

	local made, seen = 0, {}
	local cut = L.cut or {}

	local function link(a, b, axis, lo, hi, width)
		L.adj[a][b] = true
		L.touch[a] = L.touch[a] or {}
		L.touch[a][b] = true

		if L.clear and L.clear[a] then
			L.clear[a][b], L.lo[a][b], L.hi[a][b], L.axis[a][b] = width, lo, hi, axis
		end

		made = made + 1
	end

	for n = 1, #list do
		local a = list[n]

		if yield and n % 256 == 0 then yield(n, #list) end

		for gx_ = floor((bx0[a] - gap) / B), floor((bx1[a] + gap) / B) do
			for gy_ = floor((by0[a] - gap) / B), floor((by1[a] + gap) / B) do
				local t = grid[gx_ * 100003 + gy_]

				for i = 1, #t do
					local b = t[i]

					if b > a and not seen[a * 1048576 + b] then
						seen[a * 1048576 + b] = true

						local ox = min(bx1[a], bx1[b]) - max(bx0[a], bx0[b])
						local oy = min(by1[a], by1[b]) - max(by0[a], by0[b])
						local axis, sx, sy, width, lo, hi

						if ox <= 2 and ox >= -gap and oy >= 1 then
							axis = "y" -- the edge runs along y (NG.Links' convention: the crossing is in x)
							sx = (bx0[a] + bx1[a] < bx0[b] + bx1[b]) and (bx1[a] + bx0[b]) / 2 or (bx0[a] + bx1[b]) / 2
							lo, hi = max(by0[a], by0[b]), min(by1[a], by1[b])
							sy, width = (lo + hi) / 2, hi - lo
						elseif oy <= 2 and oy >= -gap and ox >= 1 then
							axis = "x"
							sy = (by0[a] + by1[a] < by0[b] + by1[b]) and (by1[a] + by0[b]) / 2 or (by0[a] + by1[b]) / 2
							lo, hi = max(bx0[a], bx0[b]), min(bx1[a], bx1[b])
							sx, width = (lo + hi) / 2, hi - lo
						end

						local cutAB = (cut[a] and cut[a][b]) or (cut[b] and cut[b][a])

						if axis and not cutAB then
							local za, zb = planeZ(G, R, a, sx, sy), planeZ(G, R, b, sx, sy)
							local dz = zb - za
							local needAB = not L.adj[a][b] and not (drop[a] and drop[a][b]) and (abs(dz) <= step or dz < 0)
							local needBA = not L.adj[b][a] and not (drop[b] and drop[b][a]) and (abs(dz) <= step or dz > 0)

							if abs(dz) <= maxDz and (needAB or needBA) then
								-- points `into` u inside each area (half its depth at most), on the crossing axis
								local sa = axis == "y" and ((bx0[a] + bx1[a] < bx0[b] + bx1[b]) and -1 or 1) or ((by0[a] + by1[a] < by0[b] + by1[b]) and -1 or 1)
								local da = min(into, (axis == "y" and (bx1[a] - bx0[a]) or (by1[a] - by0[a])) / 2)
								local db = min(into, (axis == "y" and (bx1[b] - bx0[b]) or (by1[b] - by0[b])) / 2)
								local ax, ay = axis == "y" and sx + sa * da or sx, axis == "y" and sy or sy + sa * da
								local qx, qy = axis == "y" and sx - sa * db or sx, axis == "y" and sy or sy - sa * db
								local az, qz = planeZ(G, R, a, ax, ay), planeZ(G, R, b, qx, qy)
								local function walks(px, py, pz, tx, ty, tz)
									if abs(tz - pz) <= step then
										if ledge then return NG.LedgeWalk(W, px, py, pz, tx, ty, tz, nil, sx, sy) end -- fpinkstair: navmeshng_navgen_ledge_walk; fnavrisk: the climb lifts at the seam

										return W.sweep(px, py, pz, tx, ty, tz)
									end

									return W.sweep(px, py, pz, tx, ty, pz) and W.sweep(tx, ty, pz, tx, ty, tz)
								end

								if abs(dz) <= step then
									if (needAB or needBA) and walks(ax, ay, az, qx, qy, qz) and walks(qx, qy, qz, ax, ay, az) then
										if needAB then link(a, b, axis, lo, hi, width) end
										if needBA then link(b, a, axis, lo, hi, width) end
									end
								elseif dz < 0 and needAB and walks(ax, ay, az, qx, qy, qz) then
									drop[a][b] = true
									NG.LeaveBy(L, a, b, axis == "y" and (sa < 0 and 1 or 2) or sa < 0 and 3 or 4)
									made = made + 1
								elseif dz > 0 and needBA and walks(qx, qy, qz, ax, ay, az) then
									drop[b][a] = true
									NG.LeaveBy(L, b, a, axis == "y" and (sa < 0 and 2 or 1) or sa < 0 and 4 or 3)
									made = made + 1
								end
							end
						end
					end
				end
			end
		end
	end

	return made
end

-- NM-16 ANCHORED BEST RECTANGLES (opt.decomp = "best", navmeshng_navgen_decomp): the greedy cover (NG.GreedyRectangles) grows from each free cell its whole first row, then adds rows
-- of that full length: on a floor with a ragged or diagonal edge (gm_lakeview's road, a room with a niche) the first row is long and the next one a cell shorter, so the cover
-- is a pile of one-cell strips (78 % of the areas of gm_lakeview at 13 u were one cell thick). Here each free cell (same column order) tries four growths (rows along +x stacked
-- towards +y and -y, columns along +y and -y stacked towards +x) and, row after row, keeps the WIDTH that still fits (the largest rectangle anchored at the cell, the histogram
-- method), and takes the largest of all (ties: the squarer). Same rules for a cell to join as the greedy cover: free, linked by the flood to the cell before it on both axes,
-- within the plane tolerances (the first step of each axis within a step). Same result fields.
-- NM-11: curCr is the kind (crouch cell or standing cell, G.cr) of the cell the rectangle grows from: only cells of that kind join it (the same rule as `pick` of sv_navgen.lua)
local curCr = false

local function pickFree(G, id, ix, iy, expected, tol, tolUp)
	local c = G.col[key(ix, iy)]
	local zv, nxt = G.zv, G.nxt
	local cr = (G.crouchCells or 0) > 0 and G.cr or nil

	while c do
		local d = zv[c] - expected

		if id[c] == nil and d <= (tolUp or tol) and d >= -tol and (cr == nil or (cr[c] or false) == curCr) then return c end

		c = nxt[c]
	end

	return nil
end

local rowPrev, rowCur = {}, {}

-- one orientation: the first axis (along) is (ax, ay), the stacking axis (sx, sy); returns the best width, rows, area, slopeA, slopeB
local function anchored(G, id, c0, ax, ay, sx, sy, tol, tolUp, step, cap)
	local dirs, zv = G.dirs, G.zv
	local ix0, iy0, z0 = G.ix[c0], G.iy[c0], zv[c0]
	local bitA = (ax == 1 and BIT[1]) or (ax == -1 and BIT[2]) or (ay == 1 and BIT[3]) or BIT[4]
	local bitS = (sx == 1 and BIT[1]) or (sx == -1 and BIT[2]) or (sy == 1 and BIT[3]) or BIT[4]
	local width, slopeA, slopeB = cap, 0, 0
	local bestArea, bestW, bestR = 0, 0, 0

	for r = 0, cap - 1 do
		local run = 0
		local prev

		for a = 0, width - 1 do
			local ix, iy = ix0 + ax * a + sx * r, iy0 + ay * a + sy * r
			local first = (a == 1 and r == 0) or (r == 1 and a == 0)
			local c

			if a == 0 and r == 0 then
				c = c0
			else
				c = pickFree(G, id, ix, iy, z0 + slopeA * a + slopeB * r, first and step or tol, first and step or tolUp)
			end

			if c == nil then break end
			if a > 0 and band(dirs[prev], bitA) == 0 then break end
			if r > 0 and band(dirs[rowPrev[a]], bitS) == 0 then break end

			if a == 1 and r == 0 then slopeA = zv[c] - z0 end
			if r == 1 and a == 0 then slopeB = zv[c] - z0 end

			rowCur[a] = c
			prev = c
			run = a + 1
		end

		if run == 0 then break end

		width = run

		local area = NG.RectScore(width, r + 1)

		if area > bestArea or (area == bestArea and math.min(width, r + 1) > math.min(bestW, bestR + 1)) then
			bestArea, bestW, bestR = area, width, r
		end

		for a = 0, width - 1 do rowPrev[a] = rowCur[a] end
	end

	return bestW, bestR, bestArea, slopeA, slopeB
end

local ORIENT = {{1, 0, 0, 1}, {1, 0, 0, -1}, {0, 1, 1, 0}, {0, -1, 1, 0}}

-- the score of a w x h rectangle (cells): its area times its squareness (min / max) to the power NG.SQUARE_POW (0 = the area alone; 1 = area x squareness)
NG.SQUARE_POW = 0.5 -- measured on the cells of gm_lakeview and gm_construct (26 u): 0.5 the fewest areas and thin areas together; 1 and 2 more areas

function NG.RectScore(w, h)
	local a = w * h

	if NG.SQUARE_POW == 0 then return a end

	return a * (math.min(w, h) / math.max(w, h)) ^ NG.SQUARE_POW
end

function NG.AnchoredRectangles(G, opt)
	local tol = (opt and opt.planeTol) or D.planeTol
	local step = (opt and opt.step) or D.step
	local cap = (opt and opt.maxCells) or D.maxCells
	local tolUp = (opt and opt.planeTolAbove) or D.planeTolAbove
	local n = G.count
	local order = NG.CellOrder(G, opt)
	local yield = opt and opt.yield
	local R = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local id, zv = R.id, G.zv

	for i = 1, n do
		local c0 = order[i]

		if yield and i % NG.YIELD_EVERY == 0 then yield(i, n) end

		if id[c0] == nil then
			local best, bo, bw, br, bsa, bsb = -1, nil, 1, 0, 0, 0

			curCr = G.cr and G.cr[c0] or false

			for o = 1, 4 do
				local O = ORIENT[o]
				local w, rr, area, sa, sb = anchored(G, id, c0, O[1], O[2], O[3], O[4], tol, tolUp, step, cap)

				if area > best or (area == best and math.min(w, rr + 1) > math.min(bw, br + 1)) then
					best, bo, bw, br, bsa, bsb = area, o, w, rr, sa, sb
				end
			end

			local O = ORIENT[bo]
			local ax, ay, sx, sy = O[1], O[2], O[3], O[4]
			local ix0, iy0, z0 = G.ix[c0], G.iy[c0], zv[c0]
			local r = R.count + 1
			local sum, cells = 0, 0

			R.count = r

			for rr = 0, br do
				for a = 0, bw - 1 do
					local ix, iy = ix0 + ax * a + sx * rr, iy0 + ay * a + sy * rr
					local c = (a == 0 and rr == 0) and c0 or pickFree(G, id, ix, iy, z0 + bsa * a + bsb * rr, tol + step)

					id[c] = r
					sum = sum + zv[c]
					cells = cells + 1
				end
			end

			-- the world extents and the plane per +1 cell in x and in y
			local ex, ey = ix0 + ax * (bw - 1) + sx * br, iy0 + ay * (bw - 1) + sy * br
			local x0, x1, y0, y1 = math.min(ix0, ex), math.max(ix0, ex), math.min(iy0, ey), math.max(iy0, ey)
			local gx = (ax ~= 0 and bsa * ax) or (sx ~= 0 and bsb * sx) or 0
			local gy = (ay ~= 0 and bsa * ay) or (sy ~= 0 and bsb * sy) or 0

			if x1 == x0 then gx = 0 end
			if y1 == y0 then gy = 0 end

			R.x0[r], R.y0[r], R.x1[r], R.y1[r] = x0, y0, x1, y1
			R.z[r] = sum / cells
			R.gx[r], R.gy[r] = gx, gy
			R.zf[r] = z0 + gx * (x0 - ix0) + gy * (y0 - iy0)
		end
	end

	return R
end

return NG
