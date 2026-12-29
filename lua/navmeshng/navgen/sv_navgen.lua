-- NAVIGATION MESH GENERATOR in Lua: a DEVELOPMENT TOOL like sv_jobshards, not loaded by the addon. Design:
--   1. SAMPLE  the BODY CENTRES on a fine grid (13 u) with the real hull: a cell is accepted only where the whole body fits, so every mesh edge stays
--              half a body from the walls and no area can be narrower than the body (the engine tests a 0.9 u hull on a 25 u grid and builds 25 u strips).
--              Flood fill from the seeds; a seed inside space already covered is counted and skipped, it never ends the later seeds (engine bug (j),
--              fixed in the shipped binary, doc 08, but the generator must not have it). A column (ix, iy) holds one cell per FLOOR: a deck above a
--              room, a 3D skybox over the map, stairs over stairs.
--   2. RECTANGLES  cover the cells exactly once with few axis-aligned rectangles that follow a plane (greedy, both growth orders, size cap, a cell
--              joins only if the flood linked it to the previous one and it lies within a tolerance of the plane).
--   3. LINKS   rectangles that touch through an accepted step are linked; the portal is the overlap of the two facing edges (as Source computes it).
-- The WORLD is a seam: a table of three functions, so the tests run the generator on synthetic geometry and production passes util.TraceHull ones:
--   W.floor(x, y, zHint) -> z or nil      the floor under (x, y): the highest one at most 20 u above the hint (a downward trace)
--   W.fits(x, y, z)      -> boolean       the body (a square of side `body`, standing height) fits at that point
--   W.sweep(ax, ay, az, bx, by, bz) -> boolean   the body can move from a to b
-- LuaJIT: the compute phases touch only numbers and flat arrays (no Vector, no closure, no engine call in a loop); the world functions are the only
-- engine boundary and are called once per cell edge.
--
-- A CELL is an integer index 1..G.count. Per cell: G.ix[], G.iy[] (grid; the world centre is ix * cell, iy * cell: NG.CellXY), G.zv[] (floor height), G.dirs[] (4-bit mask of
-- the accepted moves +x -x +y -y). G.col[columnKey] is the first cell of a column and G.nxt[cell] the next one in it.
-- MEM-1: a cell costs about 120 bytes of Lua memory (four arrays of numbers that grow by doubling, and the column hash); the arrays
-- G.x / G.y of the world centre were dropped (they were ix * cell and iy * cell: 2 arrays of 7 for nothing), the rectangles no longer hash a key per cell (NG.CellOrder).
--   NavMeshNG.NavGen.Sample(W, seeds, opt)     -> G {cell, count, ix[], iy[], zv[], dirs[], col{}, nxt[], seedsUsed, seedsCovered, seedsRejected}; opt.cellCap: nil, reason past it
--   NavMeshNG.NavGen.CellXY(G, c)              -> x, y   the body position of a cell: its grid centre (moved by its NM-15 nudge if any)
--   NavMeshNG.NavGen.CellOrder(G)              -> cells in a numeric order that does not depend on the sampling order: column key, then floor height
--   NavMeshNG.NavGen.Find(G, ix, iy, z)        -> the cell of the column (ix, iy) whose floor is within one layer of z, or nil
--   NavMeshNG.NavGen.Rectangles(G, opt)        -> R {count, x0[], y0[], x1[], y1[] (cell indices, inclusive), z[] (mean), zf[] (first cell), gx[], gy[] (height change per cell), id[cell]}
--   NavMeshNG.NavGen.Footprint(G, R, i)        -> x0, y0, x1, y1 in world units: the rectangle dilated by half a body
--   NavMeshNG.NavGen.Links(G, R)               -> L {adj[a][b] = true}
--   NavMeshNG.NavGen.Key(ix, iy)               -> the number that names a column
--   NavMeshNG.NavGen.BuildSeeds / GridSeeds / PointSeeds / PropSeeds  seeds without an engine mesh (spawns, ground nodes, a lattice of floor probes, the tops of the static props; W.below is their seam function)
--   NavMeshNG.NavGen.Keep(G, R, L, {seeds})    -> keep[], dropped, rescued (a trusted seed or a drop from a kept region keeps a small region)
--   NavMeshNG.NavGen.StrongComponents / Connectivity  strongly connected parts of the mesh (trap, source, island); Links also gives L.clear / lo / hi / axis (link clearance)
-- ng5: Links also gives L.lip / lipEnd (the height change across a seam varies along its run: a ramp along a plateau edge; NG.LinkLip, NG.PruneLips, on by default at 16 u),
--   NG.Merge(G, R, opt) -> R2, merged (coplanar neighbours of the same width become one rectangle; option, off), NG.LinkRule / LinkKind (walk, drop, jump, ladder),
--   NG.JumpLinks(W, G, R, L, opt) (climbs up to 54 u and gaps up to 150 u, option), NG.LadderLinks(G, R, L, ladders) / NG.GatherLadders() (ladder ends, option),
--   NG.Funnel(portals, radius) (string pulling with the agent radius, pure, for the soldier's path follower later), NG.PortalSegment, NG.LinkCost / ClearanceCost / ClearanceTable / MakeCostFunc.

NavMeshNG = NavMeshNG or {}

local NG = {}
NavMeshNG.NavGen = NG

NG.DEFAULTS = {
	cell = 13, -- sampling grid: half the default body
	body = 26, -- HULL_HUMAN, the standard Source NPC body
	step = 18, -- StepHeight: a rise up to this is walked
	planeTol = 5, -- cells of one rectangle are within this of its plane
	maxCells = 96, -- a rectangle is at most this many cells long (about 1250 u, Valve's nav_area_max_size 50 cells of 25 u)
	planeTolAbove = 5, -- NG5: a cell may be this far ABOVE its rectangle's plane, planeTol below it; 2 keeps the plane off the floor but costs 37 % more areas for no clear gain
	layer = 36, -- two floors of one column closer than this are the same floor (floors are at least a body height apart)
	lipVar = 16, -- ng5: a link whose height change across the seam varies by this much along its run is a lip and goes when another route exists (0 = off); see NG.PruneLips
	-- ng6. The generator before ng6 is {decomp = "greedy", lift = 0, riserMax = 0}. "fat" on gm_construct: 3 536 -> 2 808 areas, slivers 1 049 -> 573, missing links
	-- 5 821 -> 2 444, the gate and the 30 walks green, but one indoor walk of gm_fugu_lawson stalls at a corridor-room corner (3 runs of 3): an option, not the default.
	decomp = "greedy", -- "greedy": the lexicographic cover with two growth orders; "fat": seeds in decreasing clearance, rectangles grown in the four directions (NG.FatRectangles)
	lift = 2, -- an area is raised until its surface is nowhere more than this many u UNDER the real floor (NG.LiftCorners, in NG.ToNavMesh with opt.world); 0 = off
	headroom = 2, -- NAV-CROUCHGATE: more free air (u) over the body in the `fits` tests (NG.TraceWorld), see there; 0 = the generator before it (navmeshng_navgen_headroom)
	riserMax = 54 -- a link whose portal ends beside a riser or a ledge up to this high goes when another route exists (NG.PruneRisers); 0 = off
}

local D = NG.DEFAULTS
local OFFSET = 32768

-- NM-11 (opt.crouch of NG.Sample, navmeshng_navgen_crouch): the top of the CROUCHED body, u over the floor. The soldier's own crouch hull is 36 u (sv_navflags.lua F.HULL), a player's too; the body is
-- tested from the step height up to here, so with the headroom of 2 u a ceiling at 39 u or more is passed. It was 45: the air ducts of 44 u were shut (owner, 2026-12-27, gm_k9); then 41: those of 40 u (2026-12-29, gm_late). The engine's own rule is the same idea (nav_node.cpp
-- CheckCrouch: a 55 u box fits, the 71 u one does not), but its 13 areas on gm_construct have ceilings of 45 to 62 u over the floor (measured, tools/crouch_probe_job.lua).
NG.CROUCH_HEIGHT = 37
NG.CROUCH_SNAP_DOWN = 4 -- NAV-CROUCHGATE: how far a corner of a CROUCH area is pulled down to a floor under it (u), NG.ToNavMesh
local floor, abs, ceil, max, min = math.floor, math.abs, math.ceil, math.max, math.min
local band, bor = bit.band, bit.bor

-- the number that names the column (ix, iy): both indices are small integers (|i| < 32768)
local function key(ix, iy)
	return (ix + OFFSET) * 65536 + (iy + OFFSET)
end

NG.Key = key

local DX = {1, -1, 0, 0}
local DY = {0, 0, 1, -1}
local OPP = {2, 1, 4, 3}
local BIT = {1, 2, 4, 8}

-- the cell of the column (ix, iy) whose floor is within `layer` of z
local function find(G, ix, iy, z)
	local c = G.col[key(ix, iy)]
	local zv, nxt, layer = G.zv, G.nxt, G.layer

	while c do
		if abs(zv[c] - z) < layer then
			return c
		end

		c = nxt[c]
	end

	return nil
end

NG.Find = find

-- NAVNOTE: the optional retained diagnostics. `diag` = {n = numbers kept so far, max = the hard cap, truncated, <list> = flat arrays}; a push never changes what the
-- generator computes, it only copies a few numbers into the lists when the caller passed a diag table (opt.diag), up to the cap.
local function diagPush(diag, list, a, b, c, d)
	if diag.n + 4 > diag.max then
		diag.truncated = true

		return
	end

	local t = diag[list]
	local k = #t

	t[k + 1], t[k + 2], t[k + 3], t[k + 4] = a, b, c, d
	diag.n = diag.n + 4
end

NG.DiagPush = diagPush

local function addCell(G, ix, iy, z)
	local c = G.count + 1
	local k = key(ix, iy)

	G.count = c
	G.ix[c], G.iy[c], G.zv[c], G.dirs[c] = ix, iy, z, 0
	G.nxt[c] = G.col[k]
	G.col[k] = c

	return c
end

-- Floods the cells reachable from one accepted seed cell. Flat arrays, no allocation in the loop except the growth of the arrays themselves.
-- `dirs[cell]` is a 4-bit mask of the moves that were accepted from that cell (+x, -x, +y, -y); a link is recorded on BOTH cells as soon as it is
-- accepted, so two cells that were both queued before either was processed still get their link.
-- O3 (the lead's find in the owner's game: gm_construct, the stair to (-5650,-2930,206), world seeds, 26 u grid: three slabs of stairs with NO link at all, the 13 u grid and the
-- engine link them): a cell move of 26 u on a stair rises two steps (24 u for steps of 12 every 13 u), more than the step height, and was refused. A coarse grid now walks a move
-- of up to G.rise (step x cell / 13: 36 u at 26 u, the step height itself at 13 u, so the fine grid is unchanged) when the floor half way is within a step of both ends and
-- the body sweeps both halves: a stair, not a ledge (a single riser of 24 u has no floor half way within a step).
local function stairMove(W, x, y, z, wx, wy, fz, step)
	local mx, my = (x + wx) / 2, (y + wy) / 2
	local mz = W.floor(mx, my, (z + fz) / 2 + 10)

	return mz ~= nil and abs(mz - z) <= step and abs(fz - mz) <= step and W.sweep(x, y, z, mx, my, mz) and W.sweep(mx, my, mz, wx, wy, fz)
end

-- NAVREVIEW1 (the owner's game, gm_melancholia, 2026-12-13: a flight of 16 u risers over 16 u treads was cut in three pieces with no link between them): the body sweep of a move that
-- changes height is a straight DIAGONAL, and over a 13 u cell its trailing edge sinks below the lip of the higher tread before it has left it (measured there: 3 of the 10 moves of
-- one flight failed, which ones depending on the phase of the grid against the riser). A body steps a riser straight: it stays level with the HIGHER tread, then drops (or rises) at the
-- end, where the `fits` test already proved the room. So a height change within the step that the diagonal refuses gets a second try: the sweep at the level of the higher end.
-- (opt.stepSweep = false of NG.Sample, navmeshng_navgen_step_sweep 0, is the old behaviour.) A wall over the step height still stops it: the level sweep sees it.
local function levelSweep(W, G, x, y, z, wx, wy, fz)
	return W.sweep(x, y, z, wx, wy, fz) or (G.stepSweep and abs(fz - z) > 1 and W.sweep(x, y, z > fz and z or fz, wx, wy, z > fz and z or fz))
end

-- NM-11: the same two tries with the CROUCHED body (W.sweepLow), for a move that has a crouch cell at one end
local function levelSweepLow(W, G, x, y, z, wx, wy, fz)
	return W.sweepLow(x, y, z, wx, wy, fz) or (G.stepSweep and abs(fz - z) > 1 and W.sweepLow(x, y, z > fz and z or fz, wx, wy, z > fz and z or fz))
end

-- NM-15 NUDGE (agent fcoverage; opt.nudge of NG.Sample, navmeshng_navgen_nudge): on the 26 u grid a passage only a little wider than the body (a door 40 to 60 u wide, an alley
-- between two props) holds a body centre in a window narrower than the grid step, so it is missed when no grid centre falls in that window (rp_downtown: most of the paths the
-- engine has and our coarse mesh lacked). When the cell ahead has no room for the body at its centre, the flood tries the same cell with its body moved ACROSS the move by
-- G.nudge fractions of a cell (0.25 and 0.42 each way: every window at least 4 u wide is then met), the current cell's own offset first (a corridor keeps its line). The offset
-- is kept per cell in the sparse G.ox / G.oy (world units; nil = the centre): the next moves start from the real body position, and NG.NudgeShift moves the area of a strip
-- whose cells all carry the same offset. A nudged move is always swept (the two end hulls do not cover a move that is not straight).
-- T06 (a door of 28 to 34 u was cut or not with its place on the grid): the straight line to a body moved aside clips the jamb. A body steps aside first and then goes in, or goes out
-- first and then steps aside: the two legs around one corner of the move, with a floor at that corner. Such a move is kept in G.bent (the same bits as G.dirs), which NG.Links reads and the
-- rectangles do not: a body cannot cross it in a straight line, so the two cells are linked and never in one area. It is tried after the straight moves (G.later), and only where no cell beside
-- the far one leads on: a door frame that sticks out of the wall of a corridor stays a hole of the wall row (NG.EdgeRows), not a chain of small areas.
local function bentSweep(W, x, y, z, wx, wy, fz, step)
	if x == wx or y == wy then return false end

	for k = 1, 2 do
		local mx, my = k == 1 and x or wx, k == 1 and wy or y
		local mz = W.floor(mx, my, z > fz and z or fz)

		if mz ~= nil and abs(mz - z) <= step and abs(fz - mz) <= step and W.sweep(x, y, z, mx, my, mz) and W.sweep(mx, my, mz, wx, wy, fz) then return true end
	end

	return false
end

local function tryNudge(W, G, head, d, x, y, z, nx, ny, step, around)
	local cell, nudge = G.cell, G.nudge
	local wx, wy = nx * cell, ny * cell
	local along = d <= 2 -- a move along x: the body is moved in y
	local own = G.ox[head]
	if along then own = G.oy[head] end

	local ax, ay = along and 0 or NG.NUDGE_ROOM, along and NG.NUDGE_ROOM or 0
	local n, held = #nudge, false

	for k = own and 0 or 1, n do
		local o = (k == 0) and own or nudge[k] * cell
		local tx, ty = along and wx or wx + o, along and wy + o or wy
		local fz = W.floor(tx, ty, z)

		if fz ~= nil and abs(fz - z) <= step and W.fits(tx, ty, fz) and W.fits(tx + ax, ty + ay, fz) and W.fits(tx - ax, ty - ay, fz) then
			local ok

			if around then ok = bentSweep(W, x, y, z, tx, ty, fz, step) else ok = W.sweep(x, y, z, tx, ty, fz) end

			if ok then
				local nc = addCell(G, nx, ny, fz)

				if along then G.oy[nc] = o else G.ox[nc] = o end

				return nc
			end

			held = true
		end
	end

	return nil, held -- held: a place fits, only the straight move to it does not go
end

-- T06 (stairs of 12 u treads and 11 to 16 u risers were cut on the 13 u grid): under the middle of a cell that ends on the last units of a tread the floor is one tread lower than the one the
-- front of the body rests on, and the second riser ahead is over the step: the body does not fit there. The same cell, the body moved ALONG the move, on the tread before or after.
local function tryTread(W, G, d, x, y, z, nx, ny, step, rise)
	local cell, nudge = G.cell, G.nudge

	for k = 1, #nudge do
		local o = nudge[k] * cell
		local ox, oy = d <= 2 and o or 0, d <= 2 and 0 or o
		local tx, ty = nx * cell + ox, ny * cell + oy
		local fz = W.floor(tx, ty, z)
		if fz == nil or z - fz > rise then fz = W.floor(tx, ty, z + rise - 20) end

		if fz ~= nil and abs(fz - z) > 1 and abs(fz - z) <= rise and find(G, nx, ny, fz) == nil and W.fits(tx, ty, fz)
			and (abs(fz - z) <= step and levelSweep(W, G, x, y, z, tx, ty, fz) or stairMove(W, x, y, z, tx, ty, fz, step)) then
			local nc = addCell(G, nx, ny, fz)
			G.ox[nc], G.oy[nc] = ox ~= 0 and ox or nil, oy ~= 0 and oy or nil

			return nc
		end
	end

	return nil
end

local function bend(bent, a, b, d)
	bent[a] = bor(bent[a] or 0, BIT[d])
	bent[b] = bor(bent[b] or 0, BIT[OPP[d]])
end

-- a cell the crouched body was put in: a CROUCH cell unless there is room to stand
local function markLow(W, G, c)
	local x, y = NG.CellXY(G, c)

	if W.fits(x, y, G.zv[c]) then return end

	-- its kind says where the body is: a rectangle takes one kind only, so its cells share their offset and the area lies where the body goes (NG.NudgeShift), not in the wall beside the duct
	local ox, oy = G.ox[c], G.oy[c]
	G.cr[c], G.noMerge[c] = (ox or oy) and (ox or 0) .. "/" .. (oy or 0) or true, true
	G.crouchCells = G.crouchCells + 1
end

-- the crouched body beside the centre of the cell ahead (moves = {cell * 8 + direction}), only where no cell beside that one leads on; new cells wait in G for the flood
local function goLow(W, G, step, moves, later, tick)
	for i = 1, #moves do
		if tick and i % 64 == 0 then tick(0, G.count) end

		local c, d = floor(moves[i] / 8), moves[i] % 8
		local nx, ny, z = G.ix[c] + DX[d], G.iy[c] + DY[d], G.zv[c]
		local sx, sy = d > 2 and 1 or 0, d > 2 and 0 or 1

		if band(bor(G.dirs[c], G.bent[c] or 0), BIT[d]) == 0 and not find(G, nx, ny, z) and not find(G, nx + sx, ny + sy, z) and not find(G, nx - sx, ny - sy, z) then
			local x, y = NG.CellXY(G, c)
			local nc, held = tryNudge(G.low, G, c, d, x, y, z, nx, ny, step)

			if nc then
				markLow(W, G, nc)
				G.dirs[c] = bor(G.dirs[c], BIT[d])
				G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
			elseif held then
				later[#later + 1] = c * 8 + d
			end
		end
	end
end

-- the moves of `later` ({cell * 8 + direction}) around a corner; new cells wait in G for the flood
local function goAround(W, G, step, later, tick)
	local cell, low = G.cell, G.nudge and G.low

	for i = 1, #later do
		if tick and i % 64 == 0 then tick(0, G.count) end

		local c, d = floor(later[i] / 8), later[i] % 8
		local nx, ny, z = G.ix[c] + DX[d], G.iy[c] + DY[d], G.zv[c]
		local sx, sy = d > 2 and 1 or 0, d > 2 and 0 or 1

		if band(bor(G.dirs[c], G.bent[c] or 0), BIT[d]) == 0 and not find(G, nx + sx, ny + sy, z) and not find(G, nx - sx, ny - sy, z) then
			local x, y = NG.CellXY(G, c)
			local nc = find(G, nx, ny, z)

			if nc == nil then
				nc = tryNudge(W, G, c, d, x, y, z, nx, ny, step, true)

				if nc == nil and low then
					nc = tryNudge(low, G, c, d, x, y, z, nx, ny, step, true)
					if nc then markLow(W, G, nc) end
				end
			else
				local wx, wy = NG.CellXY(G, nc)
				local body = low and (G.cr[c] or G.cr[nc]) and low or W
				if abs(G.zv[nc] - z) > step or not bentSweep(body, x, y, z, wx, wy, G.zv[nc], step) then nc = nil end
			end

			if nc then bend(G.bent, c, nc, d) end
		end
	end
end

-- T06 (the cafe of rp_downtown_v4c_v2, a doorway of 48 u set at 45 degrees, was an island on the 26 u grid): the body goes through it along the diagonal only, in a lane 16 u wide, and a grid move of 26 u
-- along x or y leaves the lane. From a cell with both moves of a corner refused, the body steps onto the lane (up to 10 u across), then goes straight to the cell at the corner. That cell
-- and the one beside it that the diagonal crosses hold the body where it really is. The 13 u grid needs none of it. corners = {cell * 8 + quadrant}
local LANES = {0, 5, -5, 10, -10}

local function goDiagonal(W, G, step, corners, tick)
	local cell, S = G.cell, math.sqrt(0.5)

	for i = 1, #corners do
		if tick and i % 64 == 0 then tick(0, G.count) end

		local c, k = floor(corners[i] / 8), corners[i] % 8
		local qx, qy = k < 2 and 1 or -1, k % 2 == 0 and 1 or -1
		local ix, iy, z = G.ix[c], G.iy[c], G.zv[c]
		local bx, by = ix + qx, iy

		if find(G, bx, by, z) then bx, by = ix, iy + qy end

		if band(bor(G.dirs[c], G.bent[c] or 0), bor(BIT[qx > 0 and 1 or 2], BIT[qy > 0 and 3 or 4])) == 0 then
			local x, y = NG.CellXY(G, c)
			local beside = find(G, bx, by, z) -- both cells beside the diagonal are there, moved out of the wall: the lane joins one of them
			local far = find(G, ix + qx, iy + qy, z)

			for t = 1, #LANES do
				local px, py = x - qy * S * LANES[t], y + qx * S * LANES[t]
				local tx, ty = px + qx * cell, py + qy * cell
				if far then tx, ty = NG.CellXY(G, far) end
				local mx, my = (px + tx) / 2, (py + ty) / 2
				local pz, mz, tz = W.floor(px, py, z), W.floor(mx, my, z), W.floor(tx, ty, z)

				if pz and mz and tz and abs(pz - z) <= step and abs(mz - pz) <= step and abs(tz - mz) <= step and W.fits(tx, ty, tz)
					and W.sweep(x, y, z, px, py, pz) and W.sweep(px, py, pz, mx, my, mz) and W.sweep(mx, my, mz, tx, ty, tz) then
					local m, n = beside or addCell(G, bx, by, mz), far or addCell(G, ix + qx, iy + qy, tz)
					local first = by == iy and (qx > 0 and 1 or 2) or (qy > 0 and 3 or 4)
					local second = by == iy and (qy > 0 and 3 or 4) or (qx > 0 and 1 or 2)

					if not beside then G.ox[m], G.oy[m] = mx - bx * cell, my - by * cell end
					if not far then G.ox[n], G.oy[n] = tx - (ix + qx) * cell, ty - (iy + qy) * cell end
					bend(G.bent, c, m, first)
					bend(G.bent, m, n, second)

					break
				end
			end
		end
	end
end

local function flood(W, G, step, start, tick, skipFlat, cap)
	local cell, bent, later = G.cell, G.bent, {}
	local corner = G.nudge and cell > 13 and {} or nil
	local head = start
	local rise = G.rise or step
	local ox, oy, nudge = G.ox, G.oy, G.nudge
	local lowOn, cr = G.crouchOn, G.cr -- NM-11: a cell the standing body does not fit in but the crouched one does (G.cr[cell] = true)
	local low, tight = nudge and G.low, {} -- the world of the crouched body, and the moves it may do beside the cell centre

	while head <= G.count do
		if cap and G.count > cap then
			return false -- MEM-1: opt.cellCap passed (the memory cap of the caller): stop at once
		end

		local ix, iy, z = G.ix[head], G.iy[head], G.zv[head]
		local x, y = ix * cell, iy * cell
		local moved = false -- NM-15: this cell's body is off its centre
		local crHead = lowOn and cr[head] or false

		if nudge and (ox[head] or oy[head]) then
			x, y, moved = x + (ox[head] or 0), y + (oy[head] or 0), true
		end

		for d = 1, 4 do
			if band(G.dirs[head], BIT[d]) == 0 and band(bent[head] or 0, BIT[d]) == 0 then
				local nx, ny = ix + DX[d], iy + DY[d]
				local wx, wy = nx * cell, ny * cell
				local nc = find(G, nx, ny, z)

				if nc == nil then
					local fz = W.floor(wx, wy, z)

					-- O3: a coarse grid looks for a floor up to G.rise above too (W.floor sees 20 u up from its hint)
					-- (only when no walkable floor was found: none, or one far below, the floor under an open stair)
					if rise > step and (fz == nil or z - fz > step) then
						local up = W.floor(wx, wy, z + rise - 20)

						if up ~= nil and up - z > step and up - z <= rise then fz = up end
					end

					-- A4 fix 1: on a flat move (|dz| <= 1) the swept volume of the hull (26 wide, moved by 13) is the union of the two end hulls: `fits` has
					-- tested the far one, the near one is a cell. No sweep trace there (about 45 % of all the traces).
					if fz ~= nil and abs(fz - z) <= step and W.fits(wx, wy, fz) and ((skipFlat and not moved and abs(fz - z) <= 1) or levelSweep(W, G, x, y, z, wx, wy, fz)) then
						nc = addCell(G, nx, ny, fz)
						G.dirs[head] = bor(G.dirs[head], BIT[d])
						G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
					elseif fz ~= nil and abs(fz - z) > step and abs(fz - z) <= rise and find(G, nx, ny, fz) == nil and W.fits(wx, wy, fz) and stairMove(W, x, y, z, wx, wy, fz, step) then
						nc = addCell(G, nx, ny, fz)
						G.dirs[head] = bor(G.dirs[head], BIT[d])
						G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
					elseif nudge then
						-- NM-15: no room at the centre (or no floor there): the same cell with the body moved across the move
						local held
						nc, held = tryNudge(W, G, head, d, x, y, z, nx, ny, step)
						if held then later[#later + 1] = head * 8 + d end
						if nc == nil and fz ~= nil and abs(fz - z) > 1 and abs(fz - z) <= rise and (abs(fz - z) > step or not W.fits(wx, wy, fz)) then nc = tryTread(W, G, d, x, y, z, nx, ny, step, rise) end

						if nc then
							G.dirs[head] = bor(G.dirs[head], BIT[d])
							G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
						end
					end

					-- NM-11 (navmeshng_navgen_crouch): still nothing, and a move with a crouched end is allowed: the crouched body at the cell's centre (a ceiling too low to stand under, a standing
					-- body that did not fit anywhere: a CROUCH cell), or the standing body there when this cell is a crouch cell and only the move needs the low sweep (a step up or down)
					if nc == nil and lowOn and fz ~= nil and abs(fz - z) <= step then
						local st = W.fits(wx, wy, fz)

						if (st and crHead) or (not st and W.fitsLow(wx, wy, fz)) then
							if (skipFlat and not moved and abs(fz - z) <= 1) or levelSweepLow(W, G, x, y, z, wx, wy, fz) then
								nc = addCell(G, nx, ny, fz)

								if not st then
									cr[nc] = true
									G.noMerge[nc] = true
									G.crouchCells = G.crouchCells + 1
								end

								G.dirs[head] = bor(G.dirs[head], BIT[d])
								G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
							end
						end
					end

					-- the crouched body beside the centre: an air duct 40 u wide leaves it a window of 14 u
					-- (tried when all the rest is walked, goLow: where a cell centre fits, a second row along the wall is of no use)
					if nc == nil and low then tight[#tight + 1] = head * 8 + d end
				else
					local nmoved = false

					if nudge and (ox[nc] or oy[nc]) then
						wx, wy, nmoved = wx + (ox[nc] or 0), wy + (oy[nc] or 0), true
					end

					if abs(G.zv[nc] - z) > step and abs(G.zv[nc] - z) <= rise and stairMove(W, x, y, z, wx, wy, G.zv[nc], step) then
						-- O3: a known neighbour one stair move away
						G.dirs[head] = bor(G.dirs[head], BIT[d])
						G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
					elseif abs(G.zv[nc] - z) <= step and ((skipFlat and not moved and not nmoved and abs(G.zv[nc] - z) <= 1) or levelSweep(W, G, x, y, z, wx, wy, G.zv[nc])) then
						-- a known neighbour: only the move itself is left to test (it fits there, it has a floor)
						G.dirs[head] = bor(G.dirs[head], BIT[d])
						G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
					elseif lowOn and (crHead or cr[nc]) and abs(G.zv[nc] - z) <= step and levelSweepLow(W, G, x, y, z, wx, wy, G.zv[nc]) then
						-- NM-11: a move with a crouch cell at one end: the crouched body sweeps it
						G.dirs[head] = bor(G.dirs[head], BIT[d])
						G.dirs[nc] = bor(G.dirs[nc], BIT[OPP[d]])
					elseif (moved or nmoved) and abs(G.zv[nc] - z) <= step then
						later[#later + 1] = head * 8 + d
					end
				end
			end
		end

		if corner and not crHead then
			local open = bor(G.dirs[head], bent[head] or 0)

			for k = 0, 3 do
				if band(open, bor(BIT[k < 2 and 1 or 2], BIT[k % 2 == 0 and 3 or 4])) == 0 then corner[#corner + 1] = head * 8 + k end
			end
		end

		head = head + 1

		if tick and head % 128 == 0 then
			tick(head, G.count)
		end

		if head > G.count and #tight > 0 then
			local moves = tight
			tight = {}
			goLow(W, G, step, moves, later, tick)
		end

		if head > G.count and #later > 0 then
			local moves = later
			later = {}
			goAround(W, G, step, moves, tick)
		end

		if corner and head > G.count and #corner > 0 then
			local moves = corner
			corner = {}
			goDiagonal(W, G, step, moves, tick)
		end
	end

	return true
end

-- NAVWATER1 (navmeshng_navgen_water; navstrips1's R1 measure 8.1: gm_lakeview has 79 % of its cells and 56 % of its areas under the lake, gm_construct 1.9 %
-- of its cells): the soldier refuses an area under more than DEEP_WATER (64 u, lua/navmeshng/soldier/sv_nav.lua) of water, a wade of at most that depth is walked. With opt.water the sampler refuses a
-- cell whose floor lies under more than NG.WATER_DEEP of water, in the flood itself, BEFORE the body test, so the lake bed is never traced. W.deep(x, y, z) is the world seam (NG.TraceWorld:
-- the contents at z + WATER_DEEP). A seed under deep water starts no flood (G.seedsWater). A world without W.deep is not filtered. A shallow ford is a cell like any other.
NG.WATER_DEEP = 64

local function waterWorld(W, G)
	local deep, fits, fitsLow = W.deep, W.fits, W.fitsLow
	local V = setmetatable({}, {__index = W})

	V.fits = function(x, y, z)
		if deep(x, y, z) then
			G.waterRefused = G.waterRefused + 1

			return false
		end

		return fits(x, y, z)
	end

	if fitsLow then
		V.fitsLow = function(x, y, z)
			if deep(x, y, z) then
				G.waterRefused = G.waterRefused + 1

				return false
			end

			return fitsLow(x, y, z)
		end
	end

	return V
end

-- NAVSKY1 (navmeshng_navgen_skybox): opt.exclude = {{x0, y0, z0, x1, y1, z1}, ...}, the room of the 3D skybox (the toy copy of the map that nobody walks to: 92 % of the areas of gm_construct
-- were in it). The box that holds the point, or nil. Plain comparisons, no engine call.
local function boxAt(boxes, x, y, z)
	for i = 1, #boxes do
		local b = boxes[i]

		if x >= b[1] and x <= b[4] and y >= b[2] and y <= b[5] and z >= b[3] and z <= b[6] then return b end
	end

	return nil
end

NG.BoxAt = boxAt

-- does the seed sd lie on a floor the map does not draw, that it says nothing of? The sky that closes the map from below is no place even for a ground node: a graph made by a machine has nodes on it
local function onHidden(W, sd, x, y, z)
	local hidden, sky = W.hidden(x, y, z)

	return hidden and (sky or not sd[4] or sd[7] == true)
end

-- the world the flood sees: the body does not fit inside a box (the same seam trick as the water rule: BEFORE the trace of the real test)
local function skyWorld(W, G, boxes)
	local fits, fitsLow = W.fits, W.fitsLow
	local V = setmetatable({}, {__index = W})

	V.fits = function(x, y, z)
		if boxAt(boxes, x, y, z) then
			G.skyRefused = G.skyRefused + 1

			return false
		end

		return fits(x, y, z)
	end

	if fitsLow then
		V.fitsLow = function(x, y, z)
			if boxAt(boxes, x, y, z) then
				G.skyRefused = G.skyRefused + 1

				return false
			end

			return fitsLow(x, y, z)
		end
	end

	return V
end

function NG.Sample(W, seeds, opt)
	local cell = (opt and opt.cell) or D.cell
	local step = (opt and opt.step) or D.step
	local skipFlat = not (opt and opt.flatSweep) -- opt.flatSweep = true: sweep every move, as before A4 fix 1 (the build job compares the two)
	local tick = opt and opt.tick -- called every 128 cells and every 32 seeds: a lua_job passes `function() job:step() end` so the flood shares the frames
	local cap = opt and opt.cellCap -- MEM-1: most cells the caller can hold (NM.CellCap of NavMem.CapMB); nil = no cap
	local G = {cell = cell, layer = (opt and opt.layer) or D.layer, count = 0, ix = {}, iy = {}, zv = {}, dirs = {}, col = {}, nxt = {},
		seedsUsed = 0, seedsCovered = 0, seedsRejected = 0, stepSweep = not (opt and opt.stepSweep == false), waterRefused = 0, seedsWater = 0, skyRefused = 0, seedsSky = 0, seedsHidden = 0}
	local deepAt = opt and opt.water and W.deep or nil -- NAVWATER1: nil = no water rule (off, or a world seam without W.deep)
	local sky = opt and opt.exclude and #opt.exclude > 0 and opt.exclude or nil -- NAVSKY1: nil = no box

	if deepAt then W = waterWorld(W, G) G.waterWorld = W end -- G.waterWorld: the same world for the later passes (edge rows, ledge walk, drop links...): deep water is not open floor to them either
	if sky then W = skyWorld(W, G, sky) end
	if deepAt or sky then G.sampleWorld = W end -- NAVSKY1: the world as the flood saw it (water and boxes), for the passes after it
	-- NM-11: opt.crouch (navmeshng_navgen_crouch) = also accept a cell where only the CROUCHED body fits (the world seam must offer W.fitsLow and W.sweepLow: a seam without them keeps the old behaviour)
	G.cr, G.crouchCells = {}, 0

	if opt and opt.crouch and W.fitsLow and W.sweepLow then
		G.crouchOn, G.noMerge = true, G.noMerge or {}
		G.low = setmetatable({fits = W.fitsLow, sweep = W.sweepLow}, {__index = W})
	end

	-- O3: the rise of one stair move (opt.rise; by default one step for every 13 u of cell: the fine grid is unchanged)
	G.rise = (opt and opt.rise) or step * math.max(2, cell / 13)
	-- NM-15: opt.nudge = true (NG.NUDGE) or a list of fractions of a cell: a cell may hold the body off its centre, across the move (tryNudge); G.ox / G.oy the offsets
	G.ox, G.oy, G.bent = {}, {}, {}

	if opt and opt.nudge then
		G.nudge = type(opt.nudge) == "table" and opt.nudge or NG.NUDGE
	end

	for s = 1, #seeds do
		if tick and s % 32 == 0 then tick(0, G.count) end -- T10: a seed with no room for a body costs up to 38 traces and starts no flood

		local sd = seeds[s]
		local ix, iy = floor(sd[1] / cell + 0.5), floor(sd[2] / cell + 0.5)

		if sd[6] and not G.propFrom then G.propFrom = G.count + 1 end -- the cells from this one on are those that only the tops of the props gave (their seeds are the last ones)

		if find(G, ix, iy, sd[3]) ~= nil then
			-- engine bug (j): a covered seed ends all the later seeds. Here it is only counted.
			G.seedsCovered = G.seedsCovered + 1
		else
			local x, y = ix * cell, iy * cell
			local z = W.floor(x, y, sd[3])
			local ox, oy

			-- the end of a ladder is a place where a body stands (NL.Find). When the middle of its cell is not on that floor, the cell holds the body at that very place: the top of a wall 4 u thick is beside the
			-- middle of the cell, which is over the ladder's own brush or over nothing (gm_chinatown3, -2529 1182)
			if sd.ladder and G.nudge and not (z ~= nil and abs(z - sd[3]) <= step and (W.fits(x, y, z) or G.crouchOn and W.fitsLow(x, y, z)) and not (W.hidden and onHidden(W, sd, x, y, z))) then
				ox, oy = sd[1] - x, sd[2] - y
				x, y = sd[1], sd[2]
				z = W.floor(x, y, sd[3])
			end

			local function placed(c)
				if ox then G.ox[c], G.oy[c] = ox, oy end

				return c
			end

			if z ~= nil and find(G, ix, iy, z) ~= nil then
				-- A4 I2: the hint was far from the floor; the cell of that floor exists (the first test used the hint): covered, never a second cell
				G.seedsCovered = G.seedsCovered + 1
			elseif z ~= nil and sky and boxAt(sky, x, y, z) then
				G.seedsSky = G.seedsSky + 1 -- NAVSKY1: a seed in the room of the 3D skybox starts no flood
			elseif z ~= nil and deepAt and deepAt(x, y, z) then
				G.seedsWater = G.seedsWater + 1 -- NAVWATER1: a seed on the lake bed starts no flood
			elseif z ~= nil and (not sd[4] or sd[7] or sd[8]) and W.hidden and onHidden(W, sd, x, y, z) then
				-- no flood starts on a floor that the map does not draw (owner, 2026-12-27): the lattice finds the one that closes the map under the terrain (gm_white_forest_valley: 60 % of the surface of the mesh).
				-- A real floor of this material, hidden under a model, is still reached on foot, or from a spawn or a ground node (sd[4]) that stands on it: a node under the terrain that falls to it (sd[7]) says nothing of it (gm_lakeview)
				G.seedsHidden = G.seedsHidden + 1
			elseif z ~= nil and W.fits(x, y, z) then
				G.seedsUsed = G.seedsUsed + 1

				if not flood(W, G, step, placed(addCell(G, ix, iy, z)), tick, skipFlat, cap) then
					return nil, "cell cap passed: more than " .. cap .. " cells (" .. G.count .. " sampled when it stopped)"
				end
			elseif z ~= nil and G.nudge and NG.NudgeSeed(W, G, ix, iy, sd[3]) then
				-- NM-15: the seed's cell holds the body off its centre (a seed in a narrow corridor or a doorway)
				G.seedsUsed = G.seedsUsed + 1

				if not flood(W, G, step, G.count, tick, skipFlat, cap) then
					return nil, "cell cap passed: more than " .. cap .. " cells (" .. G.count .. " sampled when it stopped)"
				end
			elseif z ~= nil and G.crouchOn and W.fitsLow(x, y, z) then
				-- NM-11: the seed stands where only the crouched body fits (a seed of the loaded mesh in a CROUCH area)
				G.seedsUsed = G.seedsUsed + 1

				local c = placed(addCell(G, ix, iy, z))

				G.cr[c], G.noMerge[c] = true, true
				G.crouchCells = G.crouchCells + 1

				if not flood(W, G, step, c, tick, skipFlat, cap) then
					return nil, "cell cap passed: more than " .. cap .. " cells (" .. G.count .. " sampled when it stopped)"
				end
			else
				G.seedsRejected = G.seedsRejected + 1
				if opt and opt.diag and not sd[5] then diagPush(opt.diag, "rejected", sd[1], sd[2], sd[3], 3) end -- NM-15: an extra seed (the BSP floor) is not listed -- NAVNOTE: why 3 = the flood's seed had no floor or no room for the body
			end
		end
	end

	return G
end

NG.NUDGE = {0.25, -0.25, 0.42, -0.42, 0.125, -0.125, 0.34, -0.34, 0.5} -- NM-15: the offsets a nudged cell tries, in fractions of a cell; T06: at most 1.63 u apart on the 13 u grid, so a door of 28 u (a window of 2 u) is met
NG.NUDGE_ROOM = 0.18 -- u: the free room a body moved aside has on each side: a slot of 26.2 u is no way (no path steers a body that well)

-- NM-15: a seed whose cell has no room for the body at its centre tries the G.nudge offsets along x, then along y; returns the new cell (the last one of G) or nil
function NG.NudgeSeed(W, G, ix, iy, zHint)
	local cell = G.cell
	local x, y = ix * cell, iy * cell

	for k = 1, #G.nudge do
		local o = G.nudge[k] * cell

		for axis = 1, 2 do
			local tx, ty = axis == 1 and x + o or x, axis == 1 and y or y + o
			local tz = W.floor(tx, ty, zHint)

			if tz ~= nil and find(G, ix, iy, tz) == nil and W.fits(tx, ty, tz) then
				local c = addCell(G, ix, iy, tz)

				if axis == 1 then G.ox[c] = o else G.oy[c] = o end

				return c
			end
		end
	end

	return nil
end

-- the body position of a cell: its grid centre, moved by its nudge (NM-15) if it has one
function NG.CellXY(G, c)
	return G.ix[c] * G.cell + (G.ox and G.ox[c] or 0), G.iy[c] * G.cell + (G.oy and G.oy[c] or 0)
end

-- MEM-1: the cells in the order the rectangles are grown from: column key (NG.Key), then floor height. Until MEM-1 this was a sort of `key * 100000 + floor(z + 50000)`
-- with a hash from that number to the cell (24 to 48 bytes a cell, 200 MB on gm_flatgrass); the same order comes from sorting the COLUMN keys (one number per column, no
-- hash) and the few cells of each column by height (the floors of a column are at least a layer apart, so floor(z + 50000) never ties and orders like z).
-- O3 (the owner: "the computation must not freeze the game"): opt.yield(done, total) is called every NG.YIELD_EVERY steps of the long loops of the generator (the cells'
-- order, the rectangles, the clearance, the links and their pruning, the keep, the areas), so NP.Start's coroutine can hand the frame back; nil = no call (the tools, the tests).
-- The one sort of the column keys (a table.sort of up to millions of numbers: one block) is done by rows of x (the keys of one row sorted together, the rows in order): the
-- same order, in pieces.
NG.YIELD_EVERY = 1024
NG.BLOCKED_MAX = 10000 -- O3: the engine's nav_update_blocked (one console command, one frame) is asked after a build only up to this many areas

function NG.CellOrder(G, opt)
	local yield = opt and opt.yield
	local rows, xs, nx, n = {}, {}, 0, 0

	for k in pairs(G.col) do
		n = n + 1
		local kx = floor(k / 65536)
		local row = rows[kx]

		if row == nil then
			row = {}
			rows[kx] = row
			nx = nx + 1
			xs[nx] = kx
		end

		row[#row + 1] = k

		if yield and n % NG.YIELD_EVERY == 0 then yield(n, G.count) end
	end

	table.sort(xs)

	local cols, ci = {}, 0

	for i = 1, nx do
		local row = rows[xs[i]]
		table.sort(row)

		for j = 1, #row do
			ci = ci + 1
			cols[ci] = row[j]
		end

		rows[xs[i]] = nil

		if yield and i % 32 == 0 then yield(ci, n) end
	end

	local order, m = {}, 0
	local col, nxt, zv = G.col, G.nxt, G.zv

	for i = 1, n do
		local c = col[cols[i]]

		if nxt[c] == nil then
			m = m + 1
			order[m] = c
		else
			local first = m + 1

			while c do
				-- insertion by height (a column holds a handful of floors)
				local j = m
				m = m + 1

				while j >= first and zv[order[j]] > zv[c] do
					order[j + 1] = order[j]
					j = j - 1
				end

				order[j + 1] = c
				c = nxt[c]
			end
		end

		cols[i] = nil -- the column keys are freed as they are used

		if yield and i % NG.YIELD_EVERY == 0 then yield(i, n) end
	end

	return order
end

-- SEEDS WITHOUT AN ENGINE MESH. Until now the build seeded from the centres of the engine's own nav areas, so it could not run on a map with
-- no .nav. Three sources, all pure over the world seam plus one more function:
--   W.below(x, y, zFrom) -> z, true      the first surface a line meets going down from zFrom (z) and whether it is walkable (flat enough, not sky)
--                        -> nil, "solid" zFrom is inside solid (the caller steps down and tries again)
--                        -> nil, "none"  nothing below
-- (1) SPAWNS (info_player_*, gmod_player_start...) and (2) GROUND NODES (the .ain file): NG.PointSeeds snaps a point to the floor under it and keeps it only where the body
-- fits; (3) a LATTICE of floor probes over the map bounds (NG.GridSeeds, every `spacing` u, 400 by default): a downward line from above, then on under every surface found
-- (a deck over a room, a bridge over a street: up to `maxFloors` per probe), a floor accepted only where the body fits. A room narrower than the spacing may hold no
-- probe: spawns and nodes cover what they can, and the generator reports the seeds it used and rejected.
-- Returns seeds {{x, y, z}, ...} and a stats table {probes, accepted, rejected}.
function NG.GridSeeds(W, bounds, opt)
	local spacing = (opt and opt.spacing) or 400
	local maxFloors = (opt and opt.maxFloors) or 4
	local below, fits = W.below, W.fits
	local seeds, probes, rejected, excluded = {}, 0, 0, 0
	local exclude = opt and opt.exclude and #opt.exclude > 0 and opt.exclude or nil -- NAVSKY1: the room of the 3D skybox: a floor inside it is no seed (it still counts toward maxFloors, as before)
	local x = bounds.x0 + spacing / 2

	while x < bounds.x1 do
		local y = bounds.y0 + spacing / 2

		while y < bounds.y1 do
			probes = probes + 1

			if opt and opt.yield and probes % 64 == 0 then opt.yield(0, 1) end -- O3: the lattice of a big map is thousands of lines (1 s in one frame measured on gm_construct)

			local zFrom, found, attempts = bounds.top, 0, 0

			while found < maxFloors and attempts < 64 do
				attempts = attempts + 1

				local z, why = below(x, y, zFrom)
				if z == nil then
					if why ~= "solid" then break end

					zFrom = zFrom - 16 -- inside a slab or a prop: step down until the line is in air again
				else
					if why == true then
						if fits(x, y, z) then
							-- NAVSKY1: a floor in the room of the 3D skybox is no seed, but it still counts as one of the probe's `maxFloors`: the toy had 4 floors in nearly every column, so a probe never went on to
							-- the real map's lower floors (gm_construct: 9 lattice seeds on the real map, not 648). Freeing that budget would add 379 areas, nodraw gap floors among them (51 bad path points of 400
							-- against 1): that is another change (NAVLATTICE1), this one only leaves the toy out
							if exclude and boxAt(exclude, x, y, z) then
								excluded = excluded + 1
							else
								seeds[#seeds + 1] = {x, y, z}
							end

							found = found + 1
						else
							rejected = rejected + 1
							if opt and opt.diag then diagPush(opt.diag, "rejected", x, y, z, 1) end -- NAVNOTE: why 1 = the body did not fit at a lattice probe
						end
					end

					zFrom = z - 1
				end
			end

			y = y + spacing
		end

		x = x + spacing
	end

	return seeds, {probes = probes, accepted = #seeds, rejected = rejected, excluded = excluded}
end

-- The floor under a point (a spawn, a ground node) as a seed: the floor within reach of the point's own height (the engine's window), else the first walkable surface below
-- it; dropped when there is none or the body does not fit there. Two points on the same floor of the same cell are one seed. `seen` (optional, a set shared between calls)
-- carries the deduplication across the three sources. Returns the seeds and {dropped, duplicates}.
function NG.PointSeeds(W, points, opt, seen)
	local cell = (opt and opt.cell) or D.cell
	local layer = (opt and opt.layer) or D.layer
	local seeds, dropped, dups = {}, 0, 0

	seen = seen or {}

	for i = 1, #points do
		local p = points[i]
		local z = W.floor(p[1], p[2], p[3])
		local fell = z == nil

		if fell then
			local zb, ok = W.below(p[1], p[2], p[3])

			if ok == true then z = zb end
		end

		if z == nil or not W.fits(p[1], p[2], z) then
			dropped = dropped + 1
			if opt and opt.diag then diagPush(opt.diag, "rejected", p[1], p[2], z or p[3], 2) end -- NAVNOTE: why 2 = a spawn or ground node with no floor or no room for the body
		else
			local k = key(floor(p[1] / cell + 0.5), floor(p[2] / cell + 0.5))
			local list = seen[k]
			local dup = false

			if list then
				for j = 1, #list do
					if abs(list[j] - z) < layer then dup = true break end
				end
			else
				list = {}
				seen[k] = list
			end

			if dup then
				dups = dups + 1
			else
				list[#list + 1] = z
				seeds[#seeds + 1] = {p[1], p[2], z}
				if fell then seeds[#seeds][7] = true end -- the point was not at the height of this floor
			end
		end
	end

	return seeds, {dropped = dropped, duplicates = dups}
end

-- The tops of the static props (NavMeshNG.NavBsp.PropBoxes): lines down in each box, from its top. A point every 4 cells, so that one falls on every top of 4 x 4 cells (what NG.Keep keeps), wherever it lies on the
-- grid; further apart on a large prop, 10 cells at most (the 128 u of the map's own floors). Points on the grid of the cells: NG.Sample finds a top that is walked already with a table look-up, and rocks that
-- lie on one another do not ask twice as many. What a line finds under the box is the floor of something else: no seed. Returns points {x, y, z} on walkable floors.
function NG.PropSeeds(W, boxes, opt)
	local cell = (opt and opt.cell) or D.cell
	local yield, below = opt and opt.yield, W.below
	local out, n = {}, 0

	for i = 1, #boxes do
		local b = boxes[i]
		local every = max(4, min(10, ceil(max(b[4] - b[1], b[5] - b[2]) / cell / 16)))

		for ix = ceil(b[1] / cell / every) * every, floor(b[4] / cell), every do
			for iy = ceil(b[2] / cell / every) * every, floor(b[5] / cell), every do
				local x, y, from = ix * cell, iy * cell, b[6] + 1
				local z, ok = below(x, y, from)

				-- the top of the box is in a ceiling or in another prop: under it, four times at most
				for _ = 1, 4 do
					if z ~= nil or ok ~= "solid" or from - 16 < b[3] then break end

					from = from - 16
					z, ok = below(x, y, from)
				end

				if z ~= nil and ok == true and z >= b[3] then out[#out + 1] = {x, y, z} end

				n = n + 1
				if yield and n % 64 == 0 then yield(0, 1) end
			end
		end
	end

	return out
end

-- All the seeds of a map with no mesh: spec = {spawns = points, nodes = points, bounds = {x0, y0, x1, y1, top}, spacing, maxFloors}. Order: spawns, nodes, lattice (a spawn is
-- the most reliable floor, the lattice the least). Returns seeds and {spawns, nodes, grid, dropped, duplicates, probes, rejected} (counts of the seeds each source kept).
function NG.BuildSeeds(W, spec, opt)
	local seen, all = {}, {}
	local st = {spawns = 0, nodes = 0, grid = 0, dropped = 0, duplicates = 0, probes = 0, rejected = 0, excluded = 0}
	-- NAVSKY1: spec.exclude = the room(s) of the 3D skybox {x0, y0, z0, x1, y1, z1}: a lattice probe or a floor point inside one is not a seed; a spawn and a ground node always are
	-- (the caller, NP.SkyboxBoxes, drops a box that holds one of them)
	local exclude = spec.exclude and #spec.exclude > 0 and spec.exclude or nil

	-- a spawn and a ground node are TRUSTED seeds (seed[4] = true: NG.Keep keeps the small region around one); a lattice probe is not
	local function add(list, name)
		for i = 1, #list do
			if name ~= "grid" then list[i][4] = true end
			list[i][8] = name == "nodes" or nil
			if name == "spawns" then list[i][7] = nil end -- a player who spawns in the air does fall to that floor

			all[#all + 1] = list[i]
		end

		st[name] = #list
	end

	if spec.spawns then
		local s, c = NG.PointSeeds(W, spec.spawns, opt, seen)

		add(s, "spawns")
		st.dropped, st.duplicates = st.dropped + c.dropped, st.duplicates + c.duplicates
	end

	if spec.nodes then
		local s, c = NG.PointSeeds(W, spec.nodes, opt, seen)

		add(s, "nodes")
		st.dropped, st.duplicates = st.dropped + c.dropped, st.duplicates + c.duplicates
	end

	if spec.bounds then
		local g, c = NG.GridSeeds(W, spec.bounds, {spacing = spec.spacing, maxFloors = spec.maxFloors, yield = opt and opt.yield, diag = opt and opt.diag, exclude = exclude})
		local s, c2 = NG.PointSeeds(W, g, opt, seen) -- dedupe against the spawns and the nodes (already on a floor: fits again, same answer)

		add(s, "grid")
		st.probes, st.rejected = c.probes, c.rejected
		st.excluded = st.excluded + (c.excluded or 0)
		st.dropped, st.duplicates = st.dropped + c2.dropped, st.duplicates + c2.duplicates
	end

	-- NM-15: (4) the map's own floor (NavMeshNG.NavBsp: a point every 128 u on every up-facing face of the BSP and on the terrain), LAST: only the floor the other seeds and
	-- their floods did not reach costs a trace (NG.Sample skips a seed already covered with a table look-up). spec.floorPoints = the points, or spec.floorSource(yield)
	-- -> points, stats (the map's file, read in slices). Not tested here (no trace): one seed per column and floor, marked seed[5] = true (an EXTRA seed: untrusted, not
	-- counted by the memory estimate as lattice floor, not listed as rejected by the diagnostics).
	local cell = (opt and opt.cell) or D.cell
	local layer = (opt and opt.layer) or D.layer

	-- returns how many of the points became seeds; prop: they are tops of static props (seed[6], NG.Keep)
	local function extra(fp, prop)
		local n0 = #all

		for i = 1, #fp do
			local p = fp[i]
			local k = key(floor(p[1] / cell + 0.5), floor(p[2] / cell + 0.5))
			local list = seen[k]
			local dup = false
			local room = exclude and boxAt(exclude, p[1], p[2], p[3])

			if list then
				for j = 1, #list do
					if abs(list[j] - p[3]) < layer then dup = true break end
				end
			elseif not room then
				list = {}
				seen[k] = list
			end

			if room then
				st.excluded = st.excluded + 1
			elseif dup then
				st.duplicates = st.duplicates + 1
			else
				list[#list + 1] = p[3]
				all[#all + 1] = {p[1], p[2], p[3], false, true, prop}
			end

			if opt and opt.yield and i % 4096 == 0 then opt.yield(0, 1) end
		end

		return #all - n0
	end

	local fp, fst = spec.floorPoints, nil

	if not fp and spec.floorSource then fp, fst = spec.floorSource(opt and opt.yield) end

	if fp then st.floor, st.floorStats = extra(fp), fst end

	-- (5) the tops of the static props, which are in no face of the map: spec.propSource(yield) -> boxes, stats (NavMeshNG.NavBsp.MapPropBoxes). After all the others: the cells they gave are the same
	if spec.propSource then
		local boxes, pst = spec.propSource(opt and opt.yield)

		if boxes then st.props = extra(NG.PropSeeds(W, boxes, opt), true) end

		st.propStats = pst
	end

	return all, st
end

-- A number that names the sampled mesh: every cell (column, height) with its move bits, summed, so it does not depend on the ORDER the cells were sampled in.
-- A job compares it before and after a change that must not change the mesh (A4 fix 1). Values stay far below 2^53.
function NG.DirsHash(G)
	local m = 4294967291
	local h = G.count % m
	local dirs, ix, iy, zv = G.dirs, G.ix, G.iy, G.zv

	for c = 1, G.count do
		h = (h + (dirs[c] + 1) * ((ix[c] + OFFSET) * 100003 + (iy[c] + OFFSET) * 1009 + floor(zv[c] * 1024 + 20000000))) % m
	end

	return h
end

-- The cell of the column (ix, iy) whose floor is closest to `expected` within `tol` below it and `tolUp` above it (default tol), and free (not in a rectangle yet); nil if none.
-- NM-11: while a rectangle grows from a cell, only cells of its own kind join: a crouch cell (G.cr) with crouch cells, a standing one with standing ones (the engine's own rule, every node
-- of an area has the same crouch state, nav_generate.cpp TestArea 3034). curCr is the kind of the cell the growth started from; G.crouchCells is 0 on every mesh without a low ceiling.
local curCr = false

local function pick(G, id, ix, iy, expected, tol, tolUp)
	local c = G.col[key(ix, iy)]
	local zv, nxt = G.zv, G.nxt
	local cr = (G.crouchCells or 0) > 0 and G.cr or nil

	while c do
		local d = zv[c] - expected

		if id[c] == nil and d <= (tolUp or tol) and d >= -tol and (cr == nil or (cr[c] or false) == curCr) then
			return c
		end

		c = nxt[c]
	end

	return nil
end

local rowA, rowB = {}, {}

-- Grows a rectangle from the cell c0 over a PLANE: the height expected at the cell (a, b) cells away along the two growth axes is
-- z0 + slopeA * a + slopeB * b, the slopes being the height change of the first step along each axis. A cell joins when it exists, is free, was linked
-- by the flood to the cell before it, lies within `tol` of that plane and the size cap allows it; a ramp is then ONE rectangle, not a strip per row.
-- The first axis grows first, then rows (or columns) of the other axis. Returns the far corner, the area and the slopes along x and y.
local function grow(G, id, c0, firstX, tol, step, cap, tolUp)
	local ix0, iy0, z0 = G.ix[c0], G.iy[c0], G.zv[c0]
	local dxa, dya, dxb, dyb = 1, 0, 0, 1
	local bitA, bitB = BIT[1], BIT[3]

	if not firstX then
		dxa, dya, dxb, dyb = 0, 1, 1, 0
		bitA, bitB = BIT[3], BIT[1]
	end

	local dirs = G.dirs
	local na, slopeA = 0, 0
	local prev = c0

	rowA[0] = c0

	while na + 1 < cap do
		local nc = pick(G, id, ix0 + dxa * (na + 1), iy0 + dya * (na + 1), z0 + slopeA * (na + 1), na == 0 and step or tol, na == 0 and step or tolUp)

		if nc == nil or band(dirs[prev], bitA) == 0 then break end

		if na == 0 then
			slopeA = G.zv[nc] - z0
		end

		na = na + 1
		rowA[na] = nc
		prev = nc
	end

	local nb, slopeB = 0, 0

	while nb + 1 < cap do
		local r = nb + 1
		local ok = true

		for a = 0, na do
			local nc = pick(G, id, ix0 + dxa * a + dxb * r, iy0 + dya * a + dyb * r, z0 + slopeA * a + slopeB * r, (nb == 0 and a == 0) and step or tol, (nb == 0 and a == 0) and step or tolUp)

			if nc == nil or band(dirs[rowA[a]], bitB) == 0 then
				ok = false

				break
			end

			if nb == 0 and a == 0 then
				slopeB = G.zv[nc] - z0
			end

			rowB[a] = nc
		end

		if not ok then break end

		for a = 0, na do
			rowA[a] = rowB[a]
		end

		nb = nb + 1
	end

	local ex, ey = ix0 + dxa * na + dxb * nb, iy0 + dya * na + dyb * nb

	if firstX then
		return ex, ey, (na + 1) * (nb + 1), slopeA, slopeB
	end

	return ex, ey, (na + 1) * (nb + 1), slopeB, slopeA
end

-- ng6: NG.Rectangles(G, opt) builds with opt.decomp (default NG.DEFAULTS.decomp): "fat" (NG.FatRectangles) or "greedy" (NG.GreedyRectangles, the cover before ng6). Same result fields.
function NG.Rectangles(G, opt)
	local decomp = (opt and opt.decomp) or D.decomp

	if decomp == "greedy" then
		return NG.GreedyRectangles(G, opt)
	end

	if decomp == "best" then
		return NG.AnchoredRectangles(G, opt) -- NM-16 (sv_navgen_quality.lua)
	end

	if decomp == "largest" then
		return NG.LargestRectangles(G, opt) -- NAVSOTA1 R2 (sv_navgen_largest.lua)
	end

	return NG.FatRectangles(G, opt)
end

-- NM-11: the rectangles that hold a crouch cell {[rect] = true} (the cells of a rectangle are all of one kind in the "best" and "greedy" decompositions; any one of them makes the area CROUCH
-- in the others, "fat": the soldier crouches in an area that is partly standing, never the other way round)
function NG.CrouchRects(G, R)
	local set = {}

	if G.crouchCells == nil or G.crouchCells == 0 then return set end

	for c in pairs(G.cr) do
		local r = R.id[c]

		if r then set[r] = true end
	end

	return set
end

function NG.GreedyRectangles(G, opt)
	local tol = (opt and opt.planeTol) or D.planeTol
	local step = (opt and opt.step) or D.step
	local cap = (opt and opt.maxCells) or D.maxCells
	local tolUp = (opt and opt.planeTolAbove) or D.planeTolAbove
	local n = G.count
	-- a numeric order of the cells that does not depend on the order they were sampled in: column, then floor height (MEM-1: NG.CellOrder, no hash per cell)
	local order = NG.CellOrder(G, opt)
	local yield = opt and opt.yield

	local R = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local id = R.id

	for i = 1, n do
		local c0 = order[i]

		if yield and i % NG.YIELD_EVERY == 0 then yield(i, n) end

		if id[c0] == nil then
			local ix0, iy0, z0 = G.ix[c0], G.iy[c0], G.zv[c0]

			curCr = G.cr and G.cr[c0] or false

			local ex, ey, area, gx, gy = grow(G, id, c0, true, tol, step, cap, tolUp)
			local ex2, ey2, area2, gx2, gy2 = grow(G, id, c0, false, tol, step, cap, tolUp)

			if area2 > area then
				ex, ey, gx, gy = ex2, ey2, gx2, gy2
			end

			local r = R.count + 1
			local sum, cells = 0, 0

			R.count = r

			for xx = ix0, ex do
				for yy = iy0, ey do
					local c = pick(G, id, xx, yy, z0 + gx * (xx - ix0) + gy * (yy - iy0), tol + step)

					id[c] = r
					sum = sum + G.zv[c]
					cells = cells + 1
				end
			end

			R.x0[r], R.y0[r], R.x1[r], R.y1[r], R.z[r], R.zf[r], R.gx[r], R.gy[r] = ix0, iy0, ex, ey, sum / cells, z0, ex > ix0 and gx or 0, ey > iy0 and gy or 0
		end
	end

	return R
end

-- ng6 CLEARANCE (Recast's distance field): clr[cell] = the number of accepted moves from the cell to the nearest cell with a REFUSED move (a wall, a drop,
-- a riser, the edge of the sampled region: that cell is 0). A breadth-first walk over the flood's own moves, no trace. The fat decomposition grows its rectangles from the largest values
-- first, as Recast grows its regions from the maxima of the distance field (its watershed partition).
function NG.Clearance(G, opt)
	local n, dirs, ix, iy, zv = G.count, G.dirs, G.ix, G.iy, G.zv
	local clr, q, qh, qt = {}, {}, 1, 0
	local yield = opt and opt.yield

	for c = 1, n do
		if dirs[c] ~= 15 then
			clr[c] = 0
			qt = qt + 1
			q[qt] = c
		end
	end

	while qh <= qt do
		local c = q[qh]
		local d = clr[c] + 1

		qh = qh + 1

		if yield and qh % NG.YIELD_EVERY == 0 then yield(qh, n) end

		for k = 1, 4 do
			if band(dirs[c], BIT[k]) ~= 0 then
				local nc = find(G, ix[c] + DX[k], iy[c] + DY[k], zv[c])

				if nc ~= nil and clr[nc] == nil then
					clr[nc] = d
					qt = qt + 1
					q[qt] = nc
				end
			end
		end
	end

	for c = 1, n do
		if clr[c] == nil then clr[c] = 0 end -- every cell of a region with no refused move at all (cannot happen on a finite map; a synthetic torus)
	end

	return clr
end

-- the cell of rectangle r in the column (ix, iy), or nil (a column holds one cell per floor)
local function cellIn(G, id, r, ix, iy)
	local c = G.col[key(ix, iy)]

	while c do
		if id[c] == r then return c end

		c = G.nxt[c]
	end

	return nil
end

local strip = {}

-- tries to add one row (k = 1 +x, 2 -x: a column of cells; 3 +y, 4 -y: a row) to the rectangle r = [x0, x1] x [y0, y1] growing on the plane z0 + gx * (x - ix0) + gy * (y - iy0):
-- every new cell exists, is free, lies on the plane within the tolerances, is linked by the flood to the cell of the rectangle next to it AND to the previous new cell
-- (a rectangle never holds two cells with a refused move between them along its growth). Returns the number of new cells (left in `strip`), 0 when the row cannot be added.
local function growRow(G, id, r, k, x0, y0, x1, y1, ix0, iy0, z0, gx, gy, tol, tolUp)
	local dirs = G.dirs
	local ns = 0

	if k <= 2 then
		local xn, xo = k == 1 and x1 + 1 or x0 - 1, k == 1 and x1 or x0

		for yy = y0, y1 do
			local nc = pick(G, id, xn, yy, z0 + gx * (xn - ix0) + gy * (yy - iy0), tol, tolUp)

			if nc == nil then return 0 end

			local oc = cellIn(G, id, r, xo, yy)

			if oc == nil or band(dirs[oc], BIT[k]) == 0 then return 0 end
			if ns > 0 and band(dirs[strip[ns]], BIT[3]) == 0 then return 0 end

			ns = ns + 1
			strip[ns] = nc
		end
	else
		local yn, yo = k == 3 and y1 + 1 or y0 - 1, k == 3 and y1 or y0

		for xx = x0, x1 do
			local nc = pick(G, id, xx, yn, z0 + gx * (xx - ix0) + gy * (yn - iy0), tol, tolUp)

			if nc == nil then return 0 end

			local oc = cellIn(G, id, r, xx, yo)

			if oc == nil or band(dirs[oc], BIT[k]) == 0 then return 0 end
			if ns > 0 and band(dirs[strip[ns]], BIT[1]) == 0 then return 0 end

			ns = ns + 1
			strip[ns] = nc
		end
	end

	return ns
end

-- the slope along one axis at the seed: the mean of the two linked free neighbours, else the one there is, else 0
local function seedSlope(G, id, c0, kPlus, kMinus)
	local dirs, zv = G.dirs, G.zv
	local ix0, iy0, z0 = G.ix[c0], G.iy[c0], zv[c0]
	local p, m

	if band(dirs[c0], BIT[kPlus]) ~= 0 then
		p = find(G, ix0 + DX[kPlus], iy0 + DY[kPlus], z0)

		if p ~= nil and id[p] ~= nil then p = nil end
	end

	if band(dirs[c0], BIT[kMinus]) ~= 0 then
		m = find(G, ix0 + DX[kMinus], iy0 + DY[kMinus], z0)

		if m ~= nil and id[m] ~= nil then m = nil end
	end

	if p and m then return (zv[p] - zv[m]) / 2 end
	if p then return zv[p] - z0 end
	if m then return z0 - zv[m] end

	return 0
end

-- ng6 THE FAT DECOMPOSITION (the default): the cells are taken in decreasing clearance (NG.Clearance; ties in the column order of the greedy cover, so the result does not
-- depend on the order the cells were sampled in). A free cell opens a rectangle on the plane through it (slopes from its free linked neighbours), which then grows ONE ROW AT A TIME
-- in turn to +x, -x, +y, -y while the row fits (growRow); a direction that fails once is closed; the size cap holds on each axis. Big open floors become one rectangle from their
-- middle, and what is left along the walls is cut by the walls themselves, not by the scan order: on gm_construct 2 808 rectangles against 3 536, 573 slivers against 1 049, on the same
-- cells. Same result fields as NG.GreedyRectangles; zf is the plane at the corner (x0, y0).
function NG.FatRectangles(G, opt)
	local tol = (opt and opt.planeTol) or D.planeTol
	local tolUp = (opt and opt.planeTolAbove) or D.planeTolAbove
	local cap = (opt and opt.maxCells) or D.maxCells
	local n = G.count
	local zv = G.zv
	local yield = opt and opt.yield
	local clr = NG.Clearance(G, opt)
	local maxC = 0

	for c = 1, n do
		if clr[c] > maxC then maxC = clr[c] end
	end

	local order = NG.CellOrder(G, opt) -- MEM-1: the column order without a hash per cell
	local done = 0

	local buckets = {}

	for d = 0, maxC do buckets[d] = {} end

	for i = 1, n do
		local c = order[i]
		local b = buckets[clr[c]]

		b[#b + 1] = c
	end

	local R = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local id = R.id

	for d = maxC, 0, -1 do
		local b = buckets[d]

		for i = 1, #b do
			local c0 = b[i]

			done = done + 1
			if yield and done % NG.YIELD_EVERY == 0 then yield(done, n) end

			if id[c0] == nil then
				curCr = G.cr and G.cr[c0] or false -- NM-11: a rectangle takes the cells of its seed's kind only

				local r = R.count + 1
				local ix0, iy0, z0 = G.ix[c0], G.iy[c0], zv[c0]
				local gx, gy = seedSlope(G, id, c0, 1, 2), seedSlope(G, id, c0, 3, 4)
				local x0, y0, x1, y1 = ix0, iy0, ix0, iy0
				local sum, cells = z0, 1
				local o1, o2, o3, o4 = true, true, true, true

				R.count = r
				id[c0] = r

				while o1 or o2 or o3 or o4 do
					for k = 1, 4 do
						local open = (k == 1 and o1) or (k == 2 and o2) or (k == 3 and o3) or (k == 4 and o4)

						if open then
							local ns = 0

							if (k <= 2 and x1 - x0 + 1 < cap) or (k > 2 and y1 - y0 + 1 < cap) then
								ns = growRow(G, id, r, k, x0, y0, x1, y1, ix0, iy0, z0, gx, gy, tol, tolUp)
							end

							if ns > 0 then
								for s = 1, ns do
									local c = strip[s]

									id[c] = r
									sum = sum + zv[c]
								end

								cells = cells + ns

								if k == 1 then x1 = x1 + 1 elseif k == 2 then x0 = x0 - 1 elseif k == 3 then y1 = y1 + 1 else y0 = y0 - 1 end
							elseif k == 1 then o1 = false
							elseif k == 2 then o2 = false
							elseif k == 3 then o3 = false
							else o4 = false
							end
						end
					end
				end

				local sx, sy = x1 > x0 and gx or 0, y1 > y0 and gy or 0

				R.x0[r], R.y0[r], R.x1[r], R.y1[r] = x0, y0, x1, y1
				R.z[r] = sum / cells
				R.gx[r], R.gy[r] = sx, sy
				R.zf[r] = z0 + sx * (x0 - ix0) + sy * (y0 - iy0)
			end
		end
	end

	return R
end

-- The rectangle dilated by half a body: the floor the soldier can really stand on, which is what the "narrower than the body" probe judges.
function NG.Footprint(G, R, i, opt)
	local half = ((opt and opt.body) or D.body) / 2
	local cell = G.cell

	return R.x0[i] * cell - half, R.y0[i] * cell - half, R.x1[i] * cell + half, R.y1[i] * cell + half
end

-- How far (in cells: 0 or 0.5) each side of rectangle i reaches beyond its outer cell centres: a side fully shared with neighbouring rectangles goes out half a
-- cell so the two tile exactly; a side with NO neighbour stops on the centre line of its outer cells, the verified body positions (13 u from the wall), not
-- 6.5 u past them over ground nobody checked. Order: west (-x), east (+x), north (-y), south (+y).
local function extents(R, L, i)
	local m = L and L.side[i] or 0
	local ew, ee, en, es = band(m, BIT[2]) ~= 0 and 0.5 or 0, band(m, BIT[1]) ~= 0 and 0.5 or 0, band(m, BIT[4]) ~= 0 and 0.5 or 0, band(m, BIT[3]) ~= 0 and 0.5 or 0

	-- A4 I1: an area is at least one cell wide on each axis. A rectangle one cell wide has its two outer cell centres on one line: with no full contact on a side the
	-- area would have x0 == x1 (a degenerate area for the engine, IsDegenerate() of the SDK). The unshared side(s) go out half a cell (the body hull already covers
	-- 13 u around each centre, so the 6.5 u are clear of solid; SnapCorner looks the floor up).
	if R.x1[i] == R.x0[i] and ew + ee < 1 then
		ew, ee = 0.5, 0.5
	end

	if R.y1[i] == R.y0[i] and en + es < 1 then
		en, es = 0.5, 0.5
	end

	-- NM-15 (NG.EdgeReach): a side with no neighbour reaches out to the farthest body position measured there (a fraction of a cell), not only to its outer cell centres
	local rch = R.rch

	if rch then
		local b = (i - 1) * 4

		if band(m, BIT[1]) == 0 and (rch[b + 1] or 0) > ee then ee = rch[b + 1] end
		if band(m, BIT[2]) == 0 and (rch[b + 2] or 0) > ew then ew = rch[b + 2] end
		if band(m, BIT[3]) == 0 and (rch[b + 3] or 0) > es then es = rch[b + 3] end
		if band(m, BIT[4]) == 0 and (rch[b + 4] or 0) > en then en = rch[b + 4] end
	end

	return ew, ee, en, es
end

-- NM-15 EDGE REACH (agent fcoverage, measured on rp_downtown: half of the engine's floor points our mesh missed were within one cell of one of our areas, at its height:
-- 122 of 248). A side with no neighbour stopped on the centre line of its outer cells: the last grid position where the body was tested. On a 26 u grid that line is 0 to
-- 26 u short of the last place the body really fits (13 u from the wall), so a band along every wall, curb and doorway had no area. For each side with no cell beyond it
-- (an open side next to a wall or a drop), the side is pushed out by the largest fraction of a cell (a binary search, opt.iters halvings, 5 by default: 0.8 u at 26 u) where,
-- at EVERY outer cell of that side, the floor is within a step of the cell's floor, the body fits and the body sweeps there from the cell centre. A side with a cell beyond
-- some of its cells (a partial neighbour) goes half a cell at most: the neighbour's own area starts there, so two areas never overlap. A fully shared side is not touched
-- (links and portals do not change). Returns the sides pushed out; R.rch[(i - 1) * 4 + d] (d: 1 +x, 2 -x, 3 +y, 4 -y) = the fraction, read by extents.
-- opt: keep (only those rectangles), iters, yield(done, total).
function NG.EdgeReach(W, G, R, L, opt)
	local cell, step = G.cell, (opt and opt.step) or D.step
	local iters = (opt and opt.iters) or 5
	local keep, yield = opt and opt.keep, opt and opt.yield
	local rch = {}
	local zv, ox, oy = G.zv, G.ox or {}, G.oy or {}
	local pushed, tried = 0, 0

	for i = 1, R.count do
		if yield and i % 64 == 0 then yield(i, R.count) end

		if keep == nil or keep[i] then
			local m = L and L.side[i] or 0
			local x0, y0, x1, y1 = R.x0[i], R.y0[i], R.x1[i], R.y1[i]
			local z0, gx, gy = R.zf[i], R.gx[i], R.gy[i]
			local sx, sy = R.shx and R.shx[i] or 0, R.shy and R.shy[i] or 0 -- a strip moved by NG.NudgeShift: its body line, not the grid

			for d = 1, 4 do
				if band(m, BIT[d]) == 0 then
					-- the outer cells of side d: a fixed ix (east / west) or iy (south / north), the other index running along the side
					local fixed = (d == 1 and x1) or (d == 2 and x0) or (d == 3 and y1) or y0
					local a, b = (d <= 2) and y0 or x0, (d <= 2) and y1 or x1
					local cells, open, top = {}, true, 1

					for k = a, b do
						local ix, iy = (d <= 2) and fixed or k, (d <= 2) and k or fixed
						local c = find(G, ix, iy, z0 + gx * (ix - x0) + gy * (iy - y0))
						local hole = c == nil and R.holeAt and R.holeAt[key(ix, iy)] == i -- NM-16 (NG.EdgeRows): a hole of a wall row: no body position to test there

						if not hole then
							if c == nil or R.id[c] ~= i then
								open = false

								break
							end

							-- a cell beyond (a partial neighbour, a step): the side may go half way at most, where the neighbour's own area starts
							if find(G, ix + DX[d], iy + DY[d], zv[c]) ~= nil then top = 0.5 end

							cells[#cells + 1] = c
						end
					end

					if open and #cells > 0 then
						-- the largest fraction e of a cell (binary search, `iters` halvings: 26 / 2^5 = 0.8 u on the coarse grid) where every outer cell's body can stand;
						-- the first try is the cap itself
						local lo, hi = 0, top

						for it = 1, iters + 1 do
							local e = (it == 1 and top < 1) and top or (lo + hi) / 2
							local all = true

							for k = 1, #cells do
								local c = cells[k]
								-- T10: from where the body stands in the cell (its own nudge, NG.CellXY) to the edge the area would have: at the grid centre of a nudged cell the body does not fit, and a
								-- strip of open floor up to a cell wide stayed without an area
								local bx, by, z = ox[c] or sx, oy[c] or sy, zv[c]
								local x, y = G.ix[c] * cell + bx, G.iy[c] * cell + by
								local px = d <= 2 and G.ix[c] * cell + sx + DX[d] * e * cell or x
								local py = d > 2 and G.iy[c] * cell + sy + DY[d] * e * cell or y

								tried = tried + 1
								if yield and tried % 128 == 0 then yield(i, R.count) end -- T10: a long side is thousands of traces, on a map of four areas too

								local fz = W.floor(px, py, z)

								-- the line of the area itself has a floor too: along a brink the body stands beside it
								if fz ~= nil and (bx ~= sx or by ~= sy) then
									local az = W.floor(d <= 2 and px or G.ix[c] * cell + sx, d > 2 and py or G.iy[c] * cell + sy, z)
									if az == nil or abs(az - z) > step then fz = nil end
								end

								if fz == nil or abs(fz - z) > step or not W.fits(px, py, fz) or not W.sweep(x, y, z, px, py, fz) then
									all = false

									break
								end
							end

							if all then lo = e else hi = e end
							if lo == top then break end
						end

						if lo > 0 then
							rch[(i - 1) * 4 + d] = lo
							pushed = pushed + 1
						end
					end
				end
			end
		end
	end

	R.rch = rch

	return pushed
end

-- The world rectangle of area i: x0, y0, x1, y1 (moved by NG.NudgeShift's R.shx / R.shy when its cells all hold the body off their centres the same way, NM-15).
function NG.Bounds(G, R, L, i)
	local c = G.cell
	local ew, ee, en, es = extents(R, L, i)
	local sx, sy = R.shx and R.shx[i] or 0, R.shy and R.shy[i] or 0
	local cl = R.shClamp and R.shClamp[i] -- NM-16 (NG.ClampShifted): a moved strip's side stops where the area beside it starts

	if cl then
		return cl[1] or ((R.x0[i] - ew) * c + sx), cl[2] or ((R.y0[i] - en) * c + sy), cl[3] or ((R.x1[i] + ee) * c + sx), cl[4] or ((R.y1[i] + es) * c + sy)
	end

	return (R.x0[i] - ew) * c + sx, (R.y0[i] - en) * c + sy, (R.x1[i] + ee) * c + sx, (R.y1[i] + es) * c + sy
end

-- NM-15: a rectangle whose cells ALL carry the same nudge (G.ox or G.oy, tryNudge: a strip through a narrow door or alley) is moved by it, so its area lies over the real body
-- positions instead of the grid centres the body did not fit at. A rectangle with mixed offsets stays on the grid. Returns the rectangles moved.
-- NM-16 (fmesh): measured on gm_lakeview, every one of the 147 areas whose footprint overlapped another's at the same height was a moved strip pushed 6.5 or 10.9 u (the
-- nudge) into the area beside it: NG.ClampShifted (sv_navgen_quality.lua, navmeshng_navgen_shift_hold) cuts such a side back to that area's edge once the footprints are final.
function NG.NudgeShift(G, R, opt)
	local ox, oy, id = G.ox, G.oy, R.id
	local fx, fy, okx, oky = {}, {}, {}, {}

	if not (ox and oy) then return 0 end

	for c = 1, G.count do
		local r = id[c]

		if r then
			local vx, vy = ox[c] or 0, oy[c] or 0

			if fx[r] == nil then
				fx[r], fy[r], okx[r], oky[r] = vx, vy, true, true
			else
				if fx[r] ~= vx then okx[r] = false end
				if fy[r] ~= vy then oky[r] = false end
			end
		end
	end

	local shx, shy, moved = {}, {}, 0

	for r, v in pairs(fx) do
		local any = false

		if okx[r] and v ~= 0 then shx[r], any = v, true end
		if oky[r] and fy[r] ~= 0 then shy[r], any = fy[r], true end
		if any then moved = moved + 1 end
	end

	R.shx, R.shy = shx, shy


	return moved
end

-- The heights of the four corners (NW, NE, SE, SW) of area i: the height of the corner cell, found along the PLANE of the rectangle (a long ramp rises by
-- more than one layer between its ends), plus the plane's slope over the half cell a shared side reaches out.
function NG.CornerHeights(G, R, i, L)
	local z0, gx, gy = R.zf[i], R.gx[i], R.gy[i]
	local nx, ny = R.x1[i] - R.x0[i], R.y1[i] - R.y0[i]
	local x0, y0, x1, y1 = R.x0[i], R.y0[i], R.x1[i], R.y1[i]
	local eNW, eNE, eSE, eSW = z0, z0 + gx * nx, z0 + gx * nx + gy * ny, z0 + gy * ny
	local cNW, cNE, cSE, cSW = find(G, x0, y0, eNW), find(G, x1, y0, eNE), find(G, x1, y1, eSE), find(G, x0, y1, eSW)
	local zNW, zNE, zSE, zSW = cNW and G.zv[cNW] or eNW, cNE and G.zv[cNE] or eNE, cSE and G.zv[cSE] or eSE, cSW and G.zv[cSW] or eSW
	local ew, ee, en, es = extents(R, L, i)

	return zNW - gx * ew - gy * en, zNE + gx * ee - gy * en, zSE + gx * ee + gy * es, zSW - gx * ew + gy * es
end

-- The height of an area corner at (x, y): the REAL floor there when it is up to `maxUp` (18 u, the step height) ABOVE the rectangle's plane, else the plane height. NG3: a floor
-- up to a step above the plane is a stair riser, and the 24 corners in solid of gm_construct were all on stair treads (the corner sat inside the riser). NG6: a floor BELOW the
-- plane no longer pulls the corner down (`maxDown`, 0 by default; it was 10): that floor is the edge of a ramp or a stair going down, half a cell past the last cell, and
-- lowering one corner tilted the whole area under the floor of its own cells (d1_trainstation_02: 126 of 200 paths had a point in solid through one such area). A corner
-- over a drop-off floats a few units; no floor at all (a hole, a deck over a room: another floor) keeps the plane as well.
function NG.SnapCorner(W, x, y, zPlane, maxDown, maxUp)
	local f = W.floor(x, y, zPlane)

	if f ~= nil then
		local d = f - zPlane

		if d <= (maxUp or D.step) and d >= -(maxDown or 0) then
			return f
		end
	end

	return zPlane
end

-- Links also annotates every link with its CLEARANCE, from the cell runs the flood already stored, with zero traces: the cells of rectangle a that
-- have a linked cell of rectangle b beyond them form RUNS along the shared edge (consecutive cells on the axis of the edge). A run of n cells lets a body through whose width
-- is up to (n - 1) * cell + body: its centre can stand on the n cell centres and the body sticks out half a body on each side (never more than the true gap, short of it by
-- less than one cell). The widest run of the pair is the link's: L.clear[a][b] (u), L.lo[a][b] and L.hi[a][b] (the run's ends in world units on the edge axis, hi - lo = clear:
-- the portal a funnel with radius r shrinks to [lo + r, hi - r]), L.axis[a][b] ("x": the edge runs along x, the crossing is in y; "y": the opposite). Drop links carry none.
function NG.Links(G, R, opt)
	local adj = {}

	local side = {} -- side[r]: 4-bit mask of the sides of rectangle r that touch other rectangles along their WHOLE length (+x -x +y -y, as the move bits)
	local cnt = {} -- cnt[r][d]: number of boundary cells of side d of rectangle r that have a cell of another rectangle beyond

	for r = 1, R.count do
		adj[r] = {}
		side[r] = 0
		cnt[r] = {0, 0, 0, 0}
	end

	local id, dirs, bent = R.id, G.dirs, G.bent or {}
	local runs = {} -- runs[a][b] = {{coordinates along y of the cells that cross in x}, {along x of those that cross in y}}

	for r = 1, R.count do
		runs[r] = {}
	end

	local yield = opt and opt.yield -- O3: NG.YIELD_EVERY

	for c = 1, G.count do
		local a = id[c]
		local bits = bor(dirs[c], bent[c] or 0)

		if yield and c % NG.YIELD_EVERY == 0 then yield(c, G.count) end

		if bits ~= 0 and a ~= nil then -- a cell without a rectangle is skipped (A4 I2: never an index of nil)
			local ix, iy, z = G.ix[c], G.iy[c], G.zv[c]

			for d = 1, 4 do
				if band(bits, BIT[d]) ~= 0 then
					local nc = find(G, ix + DX[d], iy + DY[d], z)
					local b = nc and id[nc]

					if b ~= nil and b ~= a then
						adj[a][b] = true
						cnt[a][d] = cnt[a][d] + 1

						local pair = runs[a][b]

						if pair == nil then
							pair = {false, false} -- MEM-1: a list is made only for an axis that has a crossing (most pairs cross on one axis: one table less each)
							runs[a][b] = pair
						end

						local k = d <= 2 and 1 or 2
						local list = pair[k]

						if not list then
							list = {}
							pair[k] = list
						end

						-- ng5 (lip): the entry is coordinate * 1024 + (height change to the cell across, in quarter units, + 512): the sort keeps the order along the edge and the run
						-- keeps its heights (the dz of an accepted move is at most the step height, 18 u: 72 quarter units)
						local dzc = floor((G.zv[nc] - z) * 4 + 0.5) + 512

						if dzc < 0 then dzc = 0 elseif dzc > 1023 then dzc = 1023 end

						list[#list + 1] = (d <= 2 and iy or ix) * 1024 + dzc
					end
				end
			end
		end
	end

	-- a side is FULL when every one of its boundary cells has a neighbour cell beyond it: only then may it go out half a cell (the strip is then over
	-- cells that exist); a partial contact leaves the side on the centre line of its cells
	for r = 1, R.count do
		local lenX, lenY = R.y1[r] - R.y0[r] + 1, R.x1[r] - R.x0[r] + 1

		if cnt[r][1] >= lenX then side[r] = bor(side[r], BIT[1]) end
		if cnt[r][2] >= lenX then side[r] = bor(side[r], BIT[2]) end
		if cnt[r][3] >= lenY then side[r] = bor(side[r], BIT[3]) end
		if cnt[r][4] >= lenY then side[r] = bor(side[r], BIT[4]) end
	end


	-- the widest run of each pair (the lists are short: a sort per pair is fine)
	local cell, half = G.cell, ((opt and opt.body) or D.body) / 2
	local clear, lo, hi, axis, lip, lipEnd = {}, {}, {}, {}, {}, {}

	for a = 1, R.count do
		clear[a], lo[a], hi[a], axis[a], lip[a], lipEnd[a] = {}, {}, {}, {}, {}, {}

		if yield and a % 256 == 0 then yield(a, R.count) end

		for b, pair in pairs(runs[a]) do
			local bestN, bestFirst, bestAxis = 0, 0, nil
			local bestRange, bestEnd = 0, "lo"

			for k = 1, 2 do
				local list = pair[k]

				if list and #list > 0 then
					table.sort(list)

					local first, n, prev = floor(list[1] / 1024), 0, nil
					local dzMin, dzMax, dzFirst = math.huge, -math.huge, 0

					for i = 1, #list do
						local coord = floor(list[i] / 1024)

						if coord ~= prev then -- a coordinate can repeat when two floors of a column touch the same rectangle: count it once
							local dz = (list[i] - coord * 1024 - 512) / 4

							if prev ~= nil and coord ~= prev + 1 then
								first, n = coord, 0
								dzMin, dzMax = math.huge, -math.huge
							end

							n = n + 1
							prev = coord

							if n == 1 then dzFirst = dz end
							if dz < dzMin then dzMin = dz end
							if dz > dzMax then dzMax = dz end

							if n > bestN then
								bestN, bestFirst, bestAxis = n, first, k == 1 and "y" or "x"
								-- ng5 (lip): how much the height change across the seam varies along the widest run, and at which end it is the larger
								bestRange, bestEnd = dzMax - dzMin, abs(dz) > abs(dzFirst) and "hi" or "lo"
							end
						end
					end
				end
			end

			clear[a][b] = (bestN - 1) * cell + half * 2
			lo[a][b] = bestFirst * cell - half
			hi[a][b] = (bestFirst + bestN - 1) * cell + half
			axis[a][b] = bestAxis
			lip[a][b], lipEnd[a][b] = bestRange, bestEnd
		end

		runs[a] = nil -- MEM-1: the cell lists of a rectangle are garbage once its links are measured (on gm_boreas they were 270 MB at the peak of Links)
	end

	local L = {adj = adj, side = side, clear = clear, lo = lo, hi = hi, axis = axis, lip = lip, lipEnd = lipEnd, pruned = 0, lipPruned = 0}

	-- ng4: the portal of a link (the overlap of the two areas' facing edges, what the engine's path walks through) is at least one cell wide, or the link goes
	local minPortal = (opt and opt.minPortal) or cell

	NG.activeYield = yield -- O3: the three pruning passes below hand the frame back too (they look for another route for every candidate link)
	NG.activeStairAware = opt and opt.relink -- NM-16: the riser rule keeps a wide link (NG.PruneRisers)
	NG.activePruneHops = opt and opt.pruneHops -- NM-16: nil = any other route (ng4 / ng5 / ng6 as measured then); a number = a route of at most that many links
	NG.activeStairExempt = opt and opt.stairExempt -- NM-18 (navmeshng_navgen_stair_exempt): the portal and riser rules keep a link between two treads of a staircase (NG.StairLink)

	if minPortal > 0 then
		L.pruned = NG.PrunePortals(G, R, L, minPortal)
	end

	-- ng5 (stall (b)): see NG.PruneLips. ON by default at 16 u: gm_construct has ONE such link (the ramp top, range 18) and cutting it takes the stalls of the walks over that ramp
	-- 10 of 20 to 0 of 20 with the gate unchanged; 8 u cuts 6 links and costs a bad path point (gate RED), so the default is the safe 16. opt.lipVar = 0 builds the mesh as it was before ng5.
	local lipVar = opt and opt.lipVar

	if lipVar == nil then lipVar = D.lipVar end

	if lipVar > 0 then
		L.lipPruned = NG.PruneLips(G, R, L, lipVar)
	end

	-- ng6: a link whose portal ends beside a riser or a ledge goes when another route exists; opt.riserMax = 0 builds the mesh as it was before ng6
	local riserMax = opt and opt.riserMax

	if riserMax == nil then riserMax = D.riserMax end

	L.riserPruned = 0

	if riserMax > 0 then
		L.riserPruned = NG.PruneRisers(G, R, L, {riserMax = riserMax, step = opt and opt.step, body = opt and opt.body})
	end

	NG.activeYield = nil
	NG.activePruneHops = nil
	NG.activeStairAware = nil
	NG.activeStairExempt = nil

	return L
end

-- The width of the portal of the link a - b as the engine sees it: the overlap of the two areas' extents along their shared edge (the other axis: a gap or a touch).
-- 0 when the two touch only at a corner, math.huge when the areas overlap in both axes (a stacked pair is not a portal).
function NG.PortalWidth(G, R, L, a, b)
	local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, L, a)
	local bx0, by0, bx1, by1 = NG.Bounds(G, R, L, b)
	local ox, oy = math.min(ax1, bx1) - math.max(ax0, bx0), math.min(ay1, by1) - math.max(ay0, by0)

	if ox > 0 and oy <= 0 then return ox end
	if oy > 0 and ox <= 0 then return oy end
	if ox > 0 and oy > 0 then return math.huge end

	return 0
end

-- NM-18 follow-up (fnav3, 2026-12-05; STAIR-n ): is the link a - b a step of a staircase? Both areas are at most NG.STAIR_DEPTH (40 u) deep ALONG the crossing (a tread)
-- their floors differ by more than NG.STAIR_MIN_DZ (2 u: a flat link is no step) up to the step height (a walkable step). The stall rules ng4 (narrow portal) and ng6 (riser beside the
-- portal) were put in against the stalls of fat rectangles on ramps and plateaus; on a flight of stairs they cut the link between two treads when a way round exists (the next
-- tread, the one beside), so the flight lost a step (45 of the 51 flights the stairs job found wrong on the generated meshes). With NG.activeStairExempt (opt.stairExempt of NG.Links) the two
-- rules leave such a link alone. Pure over the bounds: false for a pair that does not touch along one axis only (a corner, a gap, stacked areas).
NG.STAIR_DEPTH = 40
NG.STAIR_MIN_DZ = 2
NG.STAIR_GAP = 3 -- u: the facing edges of two linked areas touch (a gap this small is a rounding of the strips)

function NG.StairLink(G, R, L, a, b, opt)
	if a == b then return false end

	local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, L, a)
	local bx0, by0, bx1, by1 = NG.Bounds(G, R, L, b)
	local ox, oy = math.min(ax1, bx1) - math.max(ax0, bx0), math.min(ay1, by1) - math.max(ay0, by0)
	local da, db

	if ox > 0 and oy <= 0 and oy >= -NG.STAIR_GAP then -- the edge runs along x: the crossing is in y
		da, db = ay1 - ay0, by1 - by0
	elseif oy > 0 and ox <= 0 and ox >= -NG.STAIR_GAP then
		da, db = ax1 - ax0, bx1 - bx0
	else
		return false
	end

	local dz = abs(R.z[a] - R.z[b])

	return da <= NG.STAIR_DEPTH + 1e-6 and db <= NG.STAIR_DEPTH + 1e-6 and dz > NG.STAIR_MIN_DZ and dz <= ((opt and opt.step) or D.step) + 1e-6
end

-- ng4 (the walk stalls of gm_construct, 2026-11-25): a link whose portal is narrower than one cell is removed, both ways, when the two areas stay joined by another
-- route (a search of at most 4000 areas; a pocket that this link alone joins to the rest keeps it, nothing is ever cut off). A one-cell strip along a wall (A4 I1 gives it
-- half a cell on each side) next to an area whose outer side stops on the centre line overlaps it by half a cell: the path put a waypoint on that 6.5 u portal at a corner
-- and real soldiers dithered there for 3 to 10 s, on every version of the generator (32 such links on gm_construct, 31 of them with another route; the walk across one of them stalled 4 runs in 4, and none since).
-- The pairs go in increasing order of (a, b) so two runs give the same mesh. Returns the number of links removed.
-- is b still reachable from a when the link a - b is ignored? a breadth-first search of at most 4000 areas
-- NM-16 (fmesh; NG.activePruneHops, opt.pruneHops of NG.Links, navmeshng_navgen_prune_local): with a number H the other route must be SHORT: at most H links (a corner beside the
-- narrow portal: a - c - b is 2). Measured on gm_lakeview (tests/jobs/navmesh_lint_job.lua): with any route at all (up to 4000 areas, the ng4 rule) the three pruning passes left
-- 459 of the 603 unlinked touching pairs a soldier walks (26 u grid, seed=spawns), mostly between the treads of stairs and between thin strips: the owner's "areas
-- close but not linked, often in the stairs". The way round was often the whole staircase or the whole room.
local function joinedWithout(adj, a, b)
	local hops = NG.activePruneHops
	local seen, q, h = {[a] = true}, {a}, 1
	local depth = hops and {[a] = 0} or nil

	while h <= #q and h <= 4000 do
		local x = q[h]

		h = h + 1

		if not depth or depth[x] < hops then
			for y in pairs(adj[x]) do
				if not (x == a and y == b) and not seen[y] then
					if y == b then return true end

					seen[y] = true
					q[#q + 1] = y

					if depth then depth[y] = depth[x] + 1 end
				end
			end
		end
	end

	return false
end

local LINK_KEYS = {"clear", "lo", "hi", "axis", "lip", "lipEnd"}

-- NM-16: L.cut[a][b] = why ("portal", "lip", "riser") the pruning passes cut it, for the mesh lint (NG.WhyUnlinked); nothing reads it back
local function cutLink(L, a, b, why)
	L.adj[a][b], L.adj[b][a] = nil, nil
	L.cut = L.cut or {}
	L.cut[a] = L.cut[a] or {}
	L.cut[a][b] = why or "cut"

	for _, k in ipairs(LINK_KEYS) do
		if L[k] then L[k][a][b], L[k][b][a] = nil, nil end
	end
end

function NG.PrunePortals(G, R, L, minPortal)
	local adj, removed = L.adj, 0
	local yield = NG.activeYield

	for a = 1, R.count do
		local list = {}

		if yield and a % 256 == 0 then yield(a, R.count) end

		for b in pairs(adj[a]) do
			if b > a and adj[b][a] then list[#list + 1] = b end
		end

		table.sort(list)

		for _, b in ipairs(list) do
			if NG.PortalWidth(G, R, L, a, b) < minPortal - 1e-6 and not (NG.activeStairExempt and NG.StairLink(G, R, L, a, b)) and joinedWithout(adj, a, b) then
				cutLink(L, a, b, "portal")
				removed = removed + 1
			end
		end
	end

	return removed
end

-- ng5 item 1 (stall (b): the lip at the top of the ramp 465 -> 454 at -3458,-1020). A link whose height change across the seam varies along the
-- widest run of cells by `lipVar` u or more is a lip: a ramp that runs along the edge of a plateau meets it at a step that grows from nothing to the step height, and the point
-- of the portal at the high end of the lip is where the engine's path puts its waypoint (on an area edge) and where the 26 u hull grazes the lip (real soldiers stalled there
-- one walk in three). NG.LinkLip(L, a, b) -> range (u), "lo" | "hi" (the end of the edge where the height change is the larger, along its axis). NG.PruneLips cuts such a link, both
-- ways, when the two areas stay joined by another route (the same rule as NG.PrunePortals: nothing is ever cut off); L.lipPruned counts them. Off unless opt.lipVar is given.
function NG.LinkLip(L, a, b)
	local r = L.lip and L.lip[a] and L.lip[a][b]

	if r == nil then return nil end

	return r, L.lipEnd[a][b]
end

function NG.PruneLips(G, R, L, lipVar)
	local adj, removed = L.adj, 0
	local yield = NG.activeYield

	for a = 1, R.count do
		local list = {}

		if yield and a % 256 == 0 then yield(a, R.count) end

		for b in pairs(adj[a]) do
			if b > a and adj[b][a] and (L.lip[a][b] or 0) >= lipVar - 1e-6 then list[#list + 1] = b end
		end

		table.sort(list)

		for _, b in ipairs(list) do
			if joinedWithout(adj, a, b) then
				cutLink(L, a, b, "lip")
				removed = removed + 1
			end
		end
	end

	return removed
end

-- Can a body of this width cross the link a -> b? (false when there is no link)
function NG.LinkPasses(L, a, b, width)
	local c = L.clear[a] and L.clear[a][b]

	return c ~= nil and c >= width
end

-- T06: L.leave[a][b] = the side (1 +x, 2 -x, 3 +y, 4 -y) by which the link a -> b leaves area a, for NG.ToNavMesh. Two areas that touch need none (NG.LeaveSide)
local function leaveBy(L, a, b, d)
	L.leave = L.leave or {}
	L.leave[a] = L.leave[a] or {}
	L.leave[a][b] = d
end

NG.LeaveBy = leaveBy

-- the side by which a link leaves area a: the one written with it; for two areas that touch, the axis of their shared edge and which of the two comes first; nil when neither says
function NG.LeaveSide(R, L, a, b)
	local d = L.leave and L.leave[a] and L.leave[a][b]
	if d then return d end

	local axis = L.axis and L.axis[a] and L.axis[a][b]

	if axis == "y" then
		if R.x0[b] > R.x1[a] then return 1 elseif R.x1[b] < R.x0[a] then return 2 end
	elseif axis == "x" then
		if R.y0[b] > R.y1[a] then return 3 elseif R.y1[b] < R.y0[a] then return 4 end
	end

	return nil
end

-- DROP LINKS (the engine mesh has them: the analyser's one_way_drop, 44 on gm_construct). A cell on a ledge whose neighbour column holds
-- no floor of its height, with a floor 40 to 200 u LOWER two cells out that the body reaches by walking off the edge and falling, gets a ONE-WAY link from its
-- rectangle to the rectangle of the cell it lands on (L.drop[a][b] = true; ToNavMesh connects a to b only). Nothing back: a soldier does not climb 100 u.
-- The body lands TWO cells out (26 u): its hull is 26 wide, so at one cell (13 u) it still overlaps the edge of the ledge and the straight fall would hit the
-- ledge's face (measured: 0 drops on gm_construct with one cell out).
-- Order of the tests, cheapest and most selective first, so that a wall costs one trace: (1) the body fits at the SAME height one and two cells out (free air,
-- no wall: two hull traces); (2) a floor 40 to 200 u lower under the far one (one or two line traces: floor() looks from hint + 20 to hint - 64); (3) the landing
-- cell exists (a sampled cell: no trace); (4) the fall is free (one sweep straight down). opt.dropMin (40) and opt.dropMax (200) are the heights.
-- Returns the number of drop links (pairs of rectangles). Engine calls only through W; the rest is arithmetic on the flat arrays.
function NG.DropLinks(W, G, R, L, opt)
	local dropMin, dropMax = (opt and opt.dropMin) or 40, (opt and opt.dropMax) or 200
	local drop, n = L.drop or {}, 0 -- ng5: NG.JumpLinks may have started the table (its short falls)
	local id, dirs, ix, iy, zv, cell = R.id, G.dirs, G.ix, G.iy, G.zv, G.cell
	local floorFn, fitsFn, sweepFn = W.floor, W.fits, W.sweep
	local hintA = dropMin + 20 -- the window of one probe is [hint - 64, hint + 20]: z - 60 covers 40..124 lower, z - dropMax + 64 covers 116..200

	for r = 1, R.count do
		drop[r] = drop[r] or {}
	end

	local yield = opt and opt.yield -- O3

	for c = 1, G.count do
		local a = id[c]

		if yield and c % 256 == 0 then yield(c, G.count) end

		if a ~= nil then
			local cx, cy, z = ix[c], iy[c], zv[c]
			local x, y = NG.CellXY(G, c) -- T06: where the body stands, not the middle of the cell (NG.JumpLinks)

			for d = 1, 4 do
				if band(dirs[c], BIT[d]) == 0 then
					local nx, ny = cx + DX[d], cy + DY[d]
					local fx, fy = cx + 2 * DX[d], cy + 2 * DY[d]

					if find(G, nx, ny, z) == nil and find(G, fx, fy, z) == nil then
						local wx, wy = x + 2 * DX[d] * cell, y + 2 * DY[d] * cell

						if fitsFn(x + DX[d] * cell, y + DY[d] * cell, z) and fitsFn(wx, wy, z) then
							for probe = 1, 2 do
								local fz = floorFn(wx, wy, probe == 1 and z - hintA or z - dropMax + 64)

								if fz ~= nil and z - fz >= dropMin and z - fz <= dropMax then
									local lc = find(G, fx, fy, fz)
									local b = lc and id[lc]

									if b ~= nil and b ~= a and not drop[a][b] and L.adj[a][b] == nil and sweepFn(wx, wy, z, wx, wy, fz) then
										drop[a][b] = true
										leaveBy(L, a, b, d)
										n = n + 1
									end

									if lc ~= nil then break end
								end
							end
						end
					end
				end
			end
		end
	end

	L.drop = drop

	return n
end

-- ng5 item 2 (the sliver absorption ; Valve's MergeGeneratedAreas): two
-- rectangles with the SAME extent on the shared side (side by side, one right after the other), a plane that fits all their cells within the tolerances of NG.Rectangles, every
-- move across the seam accepted by the flood and a merged size within the cap are ONE rectangle. Repeated until nothing changes (a row of rectangles of one width becomes one).
-- A pure pass over the cells and the rectangles (no engine call), run BEFORE NG.Links. Returns a NEW rectangle set (same fields as NG.Rectangles, ids renumbered in order) and the
-- number of merges. opt.maxCells / planeTol / planeTolAbove as for NG.Rectangles. Off in the jobs unless args.merge is set.
local function cellOf(G, R, r, ix, iy)
	local c = G.col[key(ix, iy)]
	local id = R.id

	while c do
		if id[c] == r then return c end

		c = G.nxt[c]
	end

	return nil
end

function NG.Merge(G, R, opt)
	local cap = (opt and opt.maxCells) or D.maxCells
	local tol = (opt and opt.planeTol) or D.planeTol
	local tolUp = (opt and opt.planeTolAbove) or D.planeTolAbove
	local n = R.count
	local x0, y0, x1, y1, zm, zf, gx, gy, id = {}, {}, {}, {}, {}, {}, {}, {}, {}
	local alive = {}
	local dirs, zv = G.dirs, G.zv
	local Rid = {id = id}

	for r = 1, n do
		x0[r], y0[r], x1[r], y1[r], zm[r], zf[r], gx[r], gy[r], alive[r] = R.x0[r], R.y0[r], R.x1[r], R.y1[r], R.z[r], R.zf[r], R.gx[r], R.gy[r], true
	end

	for c = 1, G.count do id[c] = R.id[c] end

	-- the plane of the merged rectangle (first cell of a, slopes px and py) holds every cell of both parts within the tolerances
	local function fits(a, b, ya0, ya1, xa0, xa1, px, py)
		local z0 = zf[a]

		for ix = xa0, xa1 do
			for iy = ya0, ya1 do
				local c = cellOf(G, Rid, a, ix, iy) or cellOf(G, Rid, b, ix, iy)

				if c == nil then return false end

				local d = zv[c] - (z0 + px * (ix - xa0) + py * (iy - ya0))

				if d > tolUp or d < -tol then return false end
			end
		end

		return true
	end

	local function try(a, b, alongY)
		-- extents: a then b along the growth axis, equal on the other
		local ax0, ay0, ax1, ay1 = x0[a], y0[a], x1[a], y1[a]
		local bx0, by0, bx1, by1 = x0[b], y0[b], x1[b], y1[b]

		if alongY then
			if ax0 ~= bx0 or ax1 ~= bx1 or by0 ~= ay1 + 1 or by1 - ay0 + 1 > cap then return false end
		else
			if ay0 ~= by0 or ay1 ~= by1 or bx0 ~= ax1 + 1 or bx1 - ax0 + 1 > cap then return false end
		end

		local bit = alongY and BIT[3] or BIT[1]
		local seam0, seam1 = alongY and ax0 or ay0, alongY and ax1 or ay1

		-- every move across the seam was accepted by the flood
		for t = seam0, seam1 do
			local ca, cb

			if alongY then
				ca, cb = cellOf(G, Rid, a, t, ay1), cellOf(G, Rid, b, t, by0)
			else
				ca, cb = cellOf(G, Rid, a, ax1, t), cellOf(G, Rid, b, bx0, t)
			end

			if ca == nil or cb == nil or band(dirs[ca], bit) == 0 then return false end
		end

		local rowsA, colsA = ay1 > ay0, ax1 > ax0
		local rowsB, colsB = by1 > by0, bx1 > bx0
		local px, py

		-- the slope along the growth axis: a's, else b's, else the step across the seam; across it: the one a rectangle has (they share it)
		if alongY then
			px = colsA and gx[a] or (colsB and gx[b] or 0)

			local seamStep = zv[cellOf(G, Rid, b, ax0, by0)] - zv[cellOf(G, Rid, a, ax0, ay1)]

			local cands = {}

			if rowsA then cands[#cands + 1] = gy[a] end
			if rowsB then cands[#cands + 1] = gy[b] end

			cands[#cands + 1] = seamStep

			for _, py0 in ipairs(cands) do
				if fits(a, b, ay0, by1, ax0, ax1, px, py0) then
					py = py0
					break
				end
			end

			if py == nil then return false end
		else
			py = rowsA and gy[a] or (rowsB and gy[b] or 0)

			local seamStep = zv[cellOf(G, Rid, b, bx0, ay0)] - zv[cellOf(G, Rid, a, ax1, ay0)]

			local cands = {}

			if colsA then cands[#cands + 1] = gx[a] end
			if colsB then cands[#cands + 1] = gx[b] end

			cands[#cands + 1] = seamStep

			for _, px0 in ipairs(cands) do
				if fits(a, b, ay0, ay1, ax0, bx1, px0, py) then
					px = px0
					break
				end
			end

			if px == nil then return false end
		end

		-- merge b into a
		local na, nb = (ax1 - ax0 + 1) * (ay1 - ay0 + 1), (bx1 - bx0 + 1) * (by1 - by0 + 1)

		for ix = bx0, bx1 do
			for iy = by0, by1 do
				local c = cellOf(G, Rid, b, ix, iy)

				id[c] = a
			end
		end

		if alongY then y1[a] = by1 else x1[a] = bx1 end

		zm[a] = (zm[a] * na + zm[b] * nb) / (na + nb)
		gx[a] = x1[a] > x0[a] and px or 0
		gy[a] = y1[a] > y0[a] and py or 0
		alive[b] = false

		return true
	end

	-- the rectangle that continues a past its last row (alongY) or column: found through the cell next to its corner
	local function neighbour(a, alongY)
		local ix, iy = alongY and x0[a] or x1[a] + 1, alongY and y1[a] + 1 or y0[a]
		local c = G.col[key(ix, iy)]

		while c do
			local b = id[c]

			if b ~= nil and b ~= a and alive[b] and (alongY and x0[b] == x0[a] and y0[b] == iy or not alongY and y0[b] == y0[a] and x0[b] == ix) then return b end

			c = G.nxt[c]
		end

		return nil
	end

	local merged = 0

	for _ = 1, 8 do
		local changed = false

		for a = 1, n do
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

	-- compact: the survivors in order, every cell pointing at its new number
	local M = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local newId = {}

	for r = 1, n do
		if alive[r] then
			local k = M.count + 1

			M.count = k
			newId[r] = k
			M.x0[k], M.y0[k], M.x1[k], M.y1[k], M.z[k], M.zf[k], M.gx[k], M.gy[k] = x0[r], y0[r], x1[r], y1[r], zm[r], zf[r], gx[r], gy[r]
		end
	end

	for c = 1, G.count do
		if id[c] ~= nil then M.id[c] = newId[id[c]] end
	end

	return M, merged
end

-- ng6 RISER RULE (gm_construct, fat rectangles: the plateau at the top of the ramp -3458,-1020 was reached through one-cell portals ending against a riser of 15 to 22 u,
-- and real soldiers stalled there, then timed out: the engine's path puts its waypoint on the portal and the path follower walks the body along the riser). For every link,
-- the cells of its widest run (L.lo / L.hi) on the near side: past each END of the run, one cell further along the seam, does the floor continue on the near side (a cell within a
-- step) while one or two cells across the seam the floor is more than a step higher or lower (up to riserMax u)? Then the portal ends against a riser or a ledge. Such a link is cut,
-- both ways, when another route joins the two areas (the same rule as NG.PrunePortals and NG.PruneLips: nothing is ever cut off); the pairs go in increasing order so two runs give
-- the same mesh. No trace. Returns the number of links removed. On gm_construct: 19 links (14 with the greedy cover).
local function riserBeside(G, sx, sy, z, ddx, ddy, step, riserMax)
	local c = find(G, sx, sy, z)

	if c == nil or abs(G.zv[c] - z) > step then return false end

	local zc = G.zv[c]

	for k = 1, 2 do
		local col = G.col[key(sx + ddx * k, sy + ddy * k)]

		while col do
			local dz = abs(G.zv[col] - zc)

			if dz > step and dz <= riserMax then return true end

			col = G.nxt[col]
		end

		local same = find(G, sx + ddx * k, sy + ddy * k, zc)

		if same ~= nil and abs(G.zv[same] - zc) <= step then return false end
	end

	return false
end

function NG.PruneRisers(G, R, L, opt)
	local step = (opt and opt.step) or D.step
	local riserMax = (opt and opt.riserMax) or D.riserMax
	local half = ((opt and opt.body) or D.body) / 2
	local cell = G.cell
	local marked, list = {}, {}
	local yield = NG.activeYield

	for a = 1, R.count do
		if yield and a % 256 == 0 then yield(a, R.count) end

		for b in pairs(L.adj[a]) do
			local axis = L.axis[a] and L.axis[a][b]

			if axis ~= nil then
				local ddx, ddy, seam = 0, 0, nil

				if axis == "y" then -- the edge runs along y: the crossing is in x
					ddx = (R.x0[b] + R.x1[b] > R.x0[a] + R.x1[a]) and 1 or -1
					seam = ddx > 0 and R.x1[a] or R.x0[a]
				else
					ddy = (R.y0[b] + R.y1[b] > R.y0[a] + R.y1[a]) and 1 or -1
					seam = ddy > 0 and R.y1[a] or R.y0[a]
				end

				local t0 = floor((L.lo[a][b] + half) / cell + 0.5)
				local t1 = floor((L.hi[a][b] - half) / cell + 0.5)
				local c0 = axis == "y" and cellOf(G, R, a, seam, t0) or cellOf(G, R, a, t0, seam)
				local c1 = axis == "y" and cellOf(G, R, a, seam, t1) or cellOf(G, R, a, t1, seam)
				local hit = false

				if c0 ~= nil then
					if axis == "y" then hit = riserBeside(G, seam, t0 - 1, G.zv[c0], ddx, ddy, step, riserMax) else hit = riserBeside(G, t0 - 1, seam, G.zv[c0], ddx, ddy, step, riserMax) end
				end

				if not hit and c1 ~= nil then
					if axis == "y" then hit = riserBeside(G, seam, t1 + 1, G.zv[c1], ddx, ddy, step, riserMax) else hit = riserBeside(G, t1 + 1, seam, G.zv[c1], ddx, ddy, step, riserMax) end
				end

				-- NM-16 (navmeshng_navgen_relink): ng6 found the stall on ONE-cell portals ending against a riser; a wide shared edge (a run of 3 cells or more) leaves the
				-- path room beside the riser and keeps its link (gm_lakeview, 26 u grid: 82 such links of 26 to 481 u were cut)
				if hit and NG.activeStairAware and (L.clear[a][b] or 0) > 2 * half + cell + 1e-6 then hit = false end

				-- NM-18 (navmeshng_navgen_stair_exempt): a step between two treads of a staircase is kept (NG.StairLink)
				if hit and NG.activeStairExempt and NG.StairLink(G, R, L, a, b, opt) then hit = false end

				if hit then
					local lo, hi = a < b and a or b, a < b and b or a
					local k = lo * 16777216 + hi

					if not marked[k] then
						marked[k] = true
						list[#list + 1] = k
					end
				end
			end
		end
	end

	table.sort(list)

	local removed = 0

	for i = 1, #list do
		local a, b = floor(list[i] / 16777216), list[i] % 16777216

		if L.adj[a][b] and joinedWithout(L.adj, a, b) then
			cutLink(L, a, b, "riser")
			removed = removed + 1
		end
	end

	return removed
end

-- ng5 item 3: WHICH RULE judges a link. The analyser sweeps every link horizontally from the closest point of one area to the other; a link with a height change over the step is a fall
-- (down) or a climb by a jump (up) and is judged by its own rule (tools/analyse.lua uses this function), WHETHER OR NOT the way back exists: a soldier cannot walk 30 u up or
-- down, so the two directions of a "two-way" link of a jump and a short fall (the engine mesh has such pairs, and so does NG.JumpLinks) are judged each by its own rule. dz is the
-- height change going a -> b; `oneWay` is given for the caller's records and does not change the answer.
function NG.LinkRule(dz, oneWay, step)
	step = step or D.step

	if abs(dz) <= step then return "walk" end

	return dz < 0 and "drop" or "jump"
end

-- The kind of the link a -> b: "ladder", "jump", "drop" (one-way links of NG.LadderLinks / NG.JumpLinks / NG.DropLinks) or "walk" (a two-way touch, L.adj); nil when there is none.
function NG.LinkKind(L, a, b)
	if L.ladder and L.ladder[a] and L.ladder[a][b] then return "ladder" end
	if L.jump and L.jump[a] and L.jump[a][b] then return "jump" end
	if L.drop and L.drop[a] and L.drop[a][b] then return "drop" end
	if L.adj[a] and L.adj[a][b] then return "walk" end

	return nil
end

local function oneWayTable(L, name, count)
	if L[name] == nil then L[name] = {} end

	for r = 1, count do
		if L[name][r] == nil then L[name][r] = {} end
	end

	return L[name]
end

-- ng5 item 3 JUMP LINKS (sv_jump.lua: J.MAX_HEIGHT 58 less J.MARGIN 4 = 54 u of climb, J.REACH 150 u of flat gap; the engine mesh has "two-way links of 32 u" and one_way_jumpable 4, the Lua
-- mesh had none). From a cell whose move in some direction the flood refused, look outward column by column up to `reach` u: the first column that holds a cell
--   within the step of the cell's floor ........ k = 1: the move was refused by a wall or a sweep: no jump; k >= 2: a GAP at the same level, a jump across it (one-way each way: both ends find it)
--   more than a step above, up to jumpMax ...... a CLIMB onto a ledge: a ONE-WAY link up (L.jump[a][b]) and the way back down a short fall (L.drop[b][a], never below the step)
--   more than a step below, up to jumpMax ...... the same from the high side (the fall; it is the drop link of the pair above when that one is processed first)
-- is a candidate, tested with the body hull (W.sweep): up, the hull rises straight up over the launch cell to the landing height then crosses at that height; level or down, it crosses at its own
-- height then comes straight down. A wall, a pillar or a low ceiling in the way fails the sweep. Pairs already joined by a walk, a drop or a jump are skipped. Returns the number of directed
-- links added; opt.jumpMax (54), opt.reach (150), opt.step (18).
function NG.JumpLinks(W, G, R, L, opt)
	local step = (opt and opt.step) or D.step
	local jumpMax = (opt and opt.jumpMax) or 54
	local reach = (opt and opt.reach) or 150
	local cell = G.cell
	local maxK = floor(reach / cell)
	local jump, drop = oneWayTable(L, "jump", R.count), oneWayTable(L, "drop", R.count)
	local id, dirs, ix, iy, zv = R.id, G.dirs, G.ix, G.iy, G.zv
	local sweepFn = W.sweep
	local n = 0
	local yield = opt and opt.yield -- O3

	for c = 1, G.count do
		local a = id[c]

		if yield and c % 256 == 0 then yield(c, G.count) end

		if a ~= nil then
			local cx, cy, z = ix[c], iy[c], zv[c]
			local x, y = NG.CellXY(G, c) -- T06: where the body stands, not the middle of the cell: that of a cell moved aside touches the wall, and a sweep that starts in a displacement goes through it

			for d = 1, 4 do
				if band(dirs[c], BIT[d]) == 0 then
					local k, done = 1, false

					while k <= maxK and not done do
						local col = G.col[key(cx + DX[d] * k, cy + DY[d] * k)]
						local walkable, cand = false, nil

						while col do
							local dz = zv[col] - z

							if abs(dz) <= step then
								walkable = true
								if k >= 2 and id[col] ~= nil then cand = col end
							elseif abs(dz) <= jumpMax and id[col] ~= nil then
								cand = col
							end

							col = G.nxt[col]
						end

						if k == 1 and walkable then break end -- the flood refused a move to a walkable cell: a wall, not a gap

						if cand ~= nil then
							local b = id[cand]
							local fz = zv[cand]
							local dz = fz - z
							local wx, wy = NG.CellXY(G, cand)

							done = true -- the nearest landing is the only one tried in this direction

							if b ~= a and L.adj[a][b] == nil and not jump[a][b] and not drop[a][b] then
								local ok

								if dz > step then
									ok = sweepFn(x, y, z, x, y, fz) and sweepFn(x, y, fz, wx, wy, fz)
								else
									ok = sweepFn(x, y, z, wx, wy, z) and (dz > -1e-3 and dz < 1e-3 or sweepFn(wx, wy, z, wx, wy, fz))
								end

								if ok then
									leaveBy(L, a, b, d)

									if dz > step then
										jump[a][b] = true
										n = n + 1

										-- the way back down is a short fall (the high side finds it too when its own cell looks this way; it is added here so a ledge with no cell on its face still gets it)
										if not drop[b][a] and not jump[b][a] and L.adj[b][a] == nil then
											drop[b][a] = true
											leaveBy(L, b, a, OPP[d])
											n = n + 1
										end
									elseif dz < -step then
										drop[a][b] = true
										n = n + 1
									else
										jump[a][b] = true
										n = n + 1
									end
								end
							end
						end

						if walkable and k >= 2 then break end

						k = k + 1
					end
				end
			end
		end
	end

	return n
end

-- ng5 item 3 LADDER LINKS: the map's ladders (sv_navladder.lua: NL.Find) as links between the rectangle at the foot and
-- the one at the top, both ways (down only when it begins too high to be climbed: drop), kind "ladder" (L.ladder[a][b]); NG.Connectivity and NG.Keep count them, NG.ToNavMesh connects them in the engine only with opt.ladders (the engine's own
-- ladder object is what a path climbs: NL.Make makes it). ladders = {{bottom = {x, y, z}, top = {x, y, z}}, ...}: floor points (the foot of the ladder, the landing at its
-- top). A point is snapped to the nearest cell within two cells (a ladder lies on a wall, its foot is not on a cell centre) and 30 u of height. Returns the number of directed links
-- and {placed, missing (an end with no cell), same (both ends in one rectangle)}.
function NG.LadderLinks(G, R, L, ladders, opt)
	local reach = (opt and opt.reach) or 2
	local zTol = (opt and opt.zTol) or 30
	local lad = oneWayTable(L, "ladder", R.count)
	local cell = G.cell
	local n, st = 0, {placed = 0, missing = 0, same = 0}

	local function rectNear(p)
		local cx, cy = floor(p[1] / cell + 0.5), floor(p[2] / cell + 0.5)
		local best, bestD

		for dx = -reach, reach do
			for dy = -reach, reach do
				local c = G.col[key(cx + dx, cy + dy)]

				while c do
					if abs(G.zv[c] - p[3]) <= zTol and R.id[c] ~= nil then
						local dist = (G.ix[c] * G.cell - p[1]) ^ 2 + (G.iy[c] * G.cell - p[2]) ^ 2 + (G.zv[c] - p[3]) ^ 2

						if bestD == nil or dist < bestD then best, bestD = R.id[c], dist end
					end

					c = G.nxt[c]
				end
			end
		end

		return best
	end

	ladders = NavMeshNG.Require("NavLadder").Bridge(ladders, rectNear)

	for i = 1, #ladders do
		local a, b = rectNear(ladders[i].bottom), rectNear(ladders[i].top)

		if a == nil or b == nil then
			st.missing = st.missing + 1
		elseif a == b then
			st.same = st.same + 1
		else
			st.placed = st.placed + 1

			if not lad[a][b] and not ladders[i].drop then lad[a][b] = true n = n + 1 end
			if not lad[b][a] then lad[b][a] = true n = n + 1 end
		end
	end

	return n, st
end

-- The ladders of the loaded map for NG.LadderLinks (the build job; the product path reads them in NP.Generate). Returns the list and the counts of NL.Find.
function NG.GatherLadders()
	return NavMeshNG.Require("NavLadder").Find(NG.TraceWorld())
end

-- Which rectangles to keep: the connected groups of rectangles (by the links) with fewer than `minCells` cells (default 16: about 52 x 52 u of floor) are
-- dropped: the top of a prop, a pocket a body just fits in. They are useless to path through and are the isolated areas and dead ends of the analyser.
-- Two rescues (NG2): (1) a small group that holds a TRUSTED seed is kept (opt.seeds = the seed list, a seed is trusted when its fourth
-- field is true: a spawn, a ground node; a lattice probe is not: it may sit on a prop). A closet with a spawn in it is a place the game puts people. (2) a small group
-- that a KEPT group DROPS into (L.drop, one-way links) is reachable, so it is kept; a prop top that only drops OUT of itself, with nothing entering it, still goes.
-- A group that only the seeds on the props found (G.propFrom) is big enough when it holds a square of 4 x 4 cells (the root of minCells), not by its cells alone: the top of a fence, a trunk or a railing is long and
-- narrow (gm_lakeview: 31 of the 172 groups that the props gave go, 226 areas). The two rescues hold for it too: one that a body climbs or falls on is a way.
-- Returns keep[i] (boolean per rectangle), the number of rectangles dropped and the number kept only by these two rescues.
function NG.Keep(G, R, L, opt)
	local minCells = (opt and opt.minCells) or 16
	local keep, comp, dropped = {}, {}, 0
	local groups, groupCells = {}, {}
	local yield = opt and opt.yield -- O3

	for r = 1, R.count do
		if yield and r % 256 == 0 then yield(r, R.count) end

		if comp[r] == nil then
			local queue, h, cells = {r}, 1, 0

			comp[r] = r

			while h <= #queue do
				local a = queue[h]

				cells = cells + (R.x1[a] - R.x0[a] + 1) * (R.y1[a] - R.y0[a] + 1)

				for b in pairs(L.adj[a]) do
					if comp[b] == nil then
						comp[b] = r
						queue[#queue + 1] = b
					end
				end

				h = h + 1
			end

			groups[r], groupCells[r] = queue, cells
		end
	end

	local ok, big = {}, {}
	local narrow = {} -- the groups of prop cells alone in which no square was found

	if G.propFrom and G.propFrom <= G.count then
		local id, ix, iy = R.id, G.ix, G.iy
		local side = floor(minCells ^ 0.5)

		for c = G.propFrom, G.count do
			if id[c] then narrow[comp[id[c]]] = true end
		end

		for c = 1, G.propFrom - 1 do
			if id[c] then narrow[comp[id[c]]] = nil end
			if yield and c % 65536 == 0 then yield(c, G.count) end
		end

		-- is there a cell of the group in every column of the square whose low corner is c
		local function square(c, g)
			for a = 0, side - 1 do
				for b = 0, side - 1 do
					local n = G.col[key(ix[c] + a, iy[c] + b)]

					while n and not (id[n] and comp[id[n]] == g) do n = G.nxt[n] end

					if not n then return false end
				end
			end

			return true
		end

		for c = G.propFrom, G.count do
			local g = id[c] and comp[id[c]]

			if g and narrow[g] and square(c, g) then narrow[g] = nil end
			if yield and c % 1024 == 0 then yield(c, G.count) end
		end
	end

	for g, cells in pairs(groupCells) do
		big[g] = cells >= minCells and not narrow[g]
		ok[g] = big[g]
	end

	-- (1) a trusted seed keeps its group
	local seeds = opt and opt.seeds

	if seeds then
		local cell = G.cell

		for i = 1, #seeds do
			local sd = seeds[i]

			if sd[4] then
				local c = find(G, floor(sd[1] / cell + 0.5), floor(sd[2] / cell + 0.5), sd[3])
				local r = c and R.id[c]

				if r ~= nil then ok[comp[r]] = true end
			end
		end
	end

	-- (2) a drop, a jump or a ladder from a kept group into another group keeps that one (repeated until nothing changes: a chain of ledges)
	do
		local tables = {L.drop, L.jump, L.ladder}
		local queue, h = {}, 1

		for g in pairs(ok) do
			if ok[g] then queue[#queue + 1] = g end
		end

		while h <= #queue do
			local g = queue[h]
			local q = groups[g]

			for i = 1, #q do
				for t = 1, 3 do
					local T = tables[t]

					if T then
						for b in pairs(T[q[i]]) do
							local gb = comp[b]

							if not ok[gb] then
								ok[gb] = true
								queue[#queue + 1] = gb
							end
						end
					end
				end
			end

			h = h + 1
		end
	end

	local rescued = 0

	for g, queue in pairs(groups) do
		for i = 1, #queue do
			keep[queue[i]] = ok[g]
		end

		if not ok[g] then
			dropped = dropped + #queue
		elseif not big[g] then
			rescued = rescued + #queue
		end
	end

	return keep, dropped, rescued
end

-- The strongly connected components of a directed graph: out[v] is the array of the nodes v points to (1..n), `live` (optional) the set of nodes that exist. An iterative Tarjan
-- over flat arrays (no recursion: an engine mesh has tens of thousands of areas). Returns scc[v] (1..count; nil for a node that is not live) and count.
function NG.StrongComponents(out, n, live)
	local index, low, onStack, scc = {}, {}, {}, {}
	local stack, sp = {}, 0
	local call, edgeAt, cp = {}, {}, 0
	local counter, count = 0, 0

	for root = 1, n do
		if index[root] == nil and (live == nil or live[root]) then
			cp = 1
			call[1] = root
			edgeAt[1] = 1
			counter = counter + 1
			index[root], low[root] = counter, counter
			sp = sp + 1
			stack[sp] = root
			onStack[root] = true

			while cp > 0 do
				local v = call[cp]
				local o = out[v]
				local e = edgeAt[cp]

				if e <= #o then
					edgeAt[cp] = e + 1

					local w = o[e]

					if live == nil or live[w] then
						if index[w] == nil then
							counter = counter + 1
							index[w], low[w] = counter, counter
							sp = sp + 1
							stack[sp] = w
							onStack[w] = true
							cp = cp + 1
							call[cp] = w
							edgeAt[cp] = 1
						elseif onStack[w] and index[w] < low[v] then
							low[v] = index[w]
						end
					end
				else
					if low[v] == index[v] then
						count = count + 1

						repeat
							local w = stack[sp]

							sp = sp - 1
							onStack[w] = false
							scc[w] = count
						until w == v
					end

					cp = cp - 1

					if cp > 0 then
						local u = call[cp]

						if low[v] < low[u] then low[u] = low[v] end
					end
				end
			end
		end
	end

	return scc, count
end

-- CONNECTIVITY (94.9 % strongly connected against 100 % for the engine). The strongly connected components of the rectangle
-- graph, its edges being the two-way links (L.adj) and the one-way drops (L.drop), by NG.StrongComponents. `main` is the one with the most cells.
-- keep (optional): the rectangles NG.Keep kept; the others are ignored. C = {rects, cells, scc[rect] (the component of each rectangle), main, mainRects, mainCells, fractionRects, fractionCells,
--      outside = {{id, rects, cells, kind, rect, x, y, z}, ...} biggest first}
-- kind of a component outside the main one: "trap" (the main part can reach it, it cannot come back: a pocket under a drop), "source" (it can reach the main part, nothing
-- enters it: a ledge nobody falls from), "island" (no way to or from the main part: a floating piece, a closed room). x, y, z: the centre of its biggest rectangle.
function NG.Connectivity(G, R, L, keep)
	local n = R.count
	local live = 0
	local out, rev = {}, {}

	for r = 1, n do
		out[r], rev[r] = {}, {}

		if keep == nil or keep[r] then live = live + 1 end
	end

	local function edge(a, b)
		if keep and not (keep[a] and keep[b]) then return end -- only the rectangles NG.Keep kept exist (the analyser sees the mesh after it)

		out[a][#out[a] + 1] = b
		rev[b][#rev[b] + 1] = a
	end

	for a = 1, n do
		for b in pairs(L.adj[a]) do edge(a, b) end

		if L.drop then
			for b in pairs(L.drop[a]) do edge(a, b) end
		end

		if L.jump then
			for b in pairs(L.jump[a]) do edge(a, b) end
		end

		if L.ladder then
			for b in pairs(L.ladder[a]) do edge(a, b) end
		end
	end

	local scc, sccCount = NG.StrongComponents(out, n, keep)
	local rectsOf, cellsOf = {}, {}

	for r = 1, n do
		local id = scc[r]

		if id ~= nil then
			rectsOf[id] = (rectsOf[id] or 0) + 1
			cellsOf[id] = (cellsOf[id] or 0) + (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1)
		end
	end

	local main = 0

	for id = 1, sccCount do
		if main == 0 or cellsOf[id] > cellsOf[main] then main = id end
	end

	local C = {rects = live, cells = 0, scc = scc, main = main, mainRects = main > 0 and rectsOf[main] or 0, mainCells = main > 0 and cellsOf[main] or 0, outside = {}}

	for id = 1, sccCount do
		C.cells = C.cells + cellsOf[id]
	end

	C.fractionRects = live > 0 and C.mainRects / live or 0
	C.fractionCells = C.cells > 0 and C.mainCells / C.cells or 0

	-- what the main part reaches (fromMain) and what reaches it (toMain): two breadth-first walks, the second over the reversed edges
	local function reach(adjacency)
		local seen, queue, h = {}, {}, 1

		for r = 1, n do
			if scc[r] == main then
				seen[r] = true
				queue[#queue + 1] = r
			end
		end

		while h <= #queue do
			local a = adjacency[queue[h]]

			for i = 1, #a do
				local b = a[i]

				if not seen[b] then
					seen[b] = true
					queue[#queue + 1] = b
				end
			end

			h = h + 1
		end

		return seen
	end

	local fromMain, toMain = reach(out), reach(rev)
	local info, best = {}, {}

	for r = 1, n do
		local id = scc[r]

		if id ~= nil and id ~= main then
			local cells = (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1)

			if info[id] == nil then
				info[id] = {id = id, rects = rectsOf[id], cells = cellsOf[id], kind = "island", rect = r}
				best[id] = cells
				C.outside[#C.outside + 1] = info[id]
			elseif cells > best[id] then
				best[id], info[id].rect = cells, r
			end

			if fromMain[r] then info[id].kind = "trap" elseif toMain[r] then info[id].kind = "source" end
		end
	end

	for _, o in ipairs(C.outside) do
		local r, c = o.rect, G.cell

		o.x, o.y, o.z = (R.x0[r] + R.x1[r]) / 2 * c, (R.y0[r] + R.y1[r]) / 2 * c, R.z[r]
	end

	table.sort(C.outside, function(a, b)
		if a.cells ~= b.cells then return a.cells > b.cells end

		return a.id < b.id
	end)

	return C
end

-- ng5 item 4 FUNNEL WITH AGENT RADIUS ( and 3.2; Mononen's simple stupid funnel algorithm, re-implemented). A pure function over a list of PORTALS in the order they are crossed:
-- portals[i] = {lx, ly, rx, ry}, the left and the right end seen walking through (left is the counter-clockwise side: walking +x it is +y); the first portal is the start point and the
-- last the goal, each as a degenerate portal (both ends the same). Returns the corner points {{x, y}, ...} of the shortest path through them, a body of radius `radius` wide:
--   1. every portal is shrunk by the radius at both ends (a portal narrower than two radii collapses to its middle: the body passes there or not at all, the link clearance of NG.Links says which)
--   2. plain string pulling over the shrunk portals
--   3. a path that crosses a portal at a shallow angle still passes nearer than the radius to its end (the doc's caveat: a turn passes exactly r from the corner, the straight bits after
--      it may clip). So every end that the path comes nearer to than the radius is shrunk further, by radius / sin(angle of the segment to the portal), and the pull is done again, up to
--      `opt.iterations` times (6): the final path keeps a body of that radius off every end of every portal it crosses (a 26 u hull never clips a corner).
-- XY only (the caller interpolates z from the corner heights, and breaks the portal list at a jump, a drop or a ladder). No traces, no engine call: arithmetic on numbers. Intended for the
-- soldier's path follower to call later; nothing in sv_nav.lua uses it yet.
local FUNNEL_EPS = 1e-9

local function side(ax, ay, bx, by)
	-- the sign of the cross product a x b, 0 when the two directions are the same within a relative 1e-9
	local c = ax * by - ay * bx
	local m = math.sqrt((ax * ax + ay * ay) * (bx * bx + by * by))

	if m == 0 or abs(c) <= FUNNEL_EPS * m then return 0 end

	return c > 0 and 1 or -1
end

local function pull(lx, ly, rx, ry, n)
	local pts, idx = {{lx[1], ly[1]}}, {1}
	local np = 1
	local ax, ay, aI = lx[1], ly[1], 1
	local Lx, Ly, lI, Rx, Ry, rI = ax, ay, 1, ax, ay, 1
	local i, guard = 2, 0

	while i <= n and guard < 200000 do
		guard = guard + 1

		local nlx, nly, nrx, nry = lx[i], ly[i], rx[i], ry[i]
		local restart = false

		-- the right bound moves inward (counter-clockwise: toward the left) when the new right end is on its left or on it
		if side(Rx - ax, Ry - ay, nrx - ax, nry - ay) >= 0 then
			if (Rx == ax and Ry == ay) or side(Lx - ax, Ly - ay, nrx - ax, nry - ay) <= 0 then
				Rx, Ry, rI = nrx, nry, i
			else
				-- the right bound crossed the left one: the left end is a corner of the path
				ax, ay, aI = Lx, Ly, lI
				np = np + 1
				pts[np], idx[np] = {ax, ay}, aI
				Lx, Ly, lI, Rx, Ry, rI = ax, ay, aI, ax, ay, aI
				i = aI + 1
				restart = true
			end
		end

		if not restart and side(Lx - ax, Ly - ay, nlx - ax, nly - ay) <= 0 then
			if (Lx == ax and Ly == ay) or side(Rx - ax, Ry - ay, nlx - ax, nly - ay) >= 0 then
				Lx, Ly, lI = nlx, nly, i
			else
				ax, ay, aI = Rx, Ry, rI
				np = np + 1
				pts[np], idx[np] = {ax, ay}, aI
				Lx, Ly, lI, Rx, Ry, rI = ax, ay, aI, ax, ay, aI
				i = aI + 1
				restart = true
			end
		end

		if not restart then i = i + 1 end
	end

	local gx, gy = lx[n], ly[n]

	if abs(pts[np][1] - gx) > 1e-9 or abs(pts[np][2] - gy) > 1e-9 then
		np = np + 1
		pts[np], idx[np] = {gx, gy}, n
	end

	return pts, idx
end

local function segDist(px, py, ax, ay, bx, by)
	local dx, dy = bx - ax, by - ay
	local len2 = dx * dx + dy * dy
	local t = len2 > 0 and math.max(0, math.min(1, ((px - ax) * dx + (py - ay) * dy) / len2)) or 0
	local ex, ey = px - ax - t * dx, py - ay - t * dy

	return math.sqrt(ex * ex + ey * ey)
end

function NG.Funnel(portals, radius, opt)
	local n = #portals
	local r = radius or 0

	if n == 0 then return {} end

	local iters = (opt and opt.iterations) or 6
	local sl, sr, width = {}, {}, {}

	for i = 1, n do
		local p = portals[i]
		local dx, dy = p[3] - p[1], p[4] - p[2]

		width[i] = math.sqrt(dx * dx + dy * dy)
		sl[i], sr[i] = r, r
	end

	local pts, idx

	for it = 0, iters do
		local lx, ly, rx, ry = {}, {}, {}, {}

		for i = 1, n do
			local p = portals[i]
			local w = width[i]

			if w < 1e-9 then
				lx[i], ly[i], rx[i], ry[i] = p[1], p[2], p[3], p[4]
			elseif sl[i] + sr[i] >= w then
				-- narrower than the body: the middle
				local mx, my = (p[1] + p[3]) / 2, (p[2] + p[4]) / 2

				lx[i], ly[i], rx[i], ry[i] = mx, my, mx, my
			else
				local ux, uy = (p[3] - p[1]) / w, (p[4] - p[2]) / w

				lx[i], ly[i] = p[1] + ux * sl[i], p[2] + uy * sl[i]
				rx[i], ry[i] = p[3] - ux * sr[i], p[4] - uy * sr[i]
			end
		end

		pts, idx = pull(lx, ly, rx, ry, n)

		if r <= 0 or it == iters then break end

		-- an end the path comes nearer to than the radius is shrunk further, by radius / sin of the angle between the segment and the portal
		local changed = false

		for k = 1, #pts - 1 do
			local px, py, qx, qy = pts[k][1], pts[k][2], pts[k + 1][1], pts[k + 1][2]
			local sx, sy = qx - px, qy - py
			local sl2 = math.sqrt(sx * sx + sy * sy)

			if sl2 > 1e-9 then
				for i = idx[k], idx[k + 1] do
					local w = width[i]

					if w >= 1e-9 and sl[i] + sr[i] < w then
						local p = portals[i]
						local sinA = abs(sx * (p[4] - p[2]) - sy * (p[3] - p[1])) / (sl2 * w)

						if sinA < 0.05 then sinA = 0.05 end

						local need = r / sinA

						if segDist(p[1], p[2], px, py, qx, qy) < r - 1e-6 and need > sl[i] + 1e-6 then
							sl[i], changed = math.min(need, w), true
						end

						if segDist(p[3], p[4], px, py, qx, qy) < r - 1e-6 and need > sr[i] + 1e-6 then
							sr[i], changed = math.min(need, w), true
						end
					end
				end
			end
		end

		if not changed then break end
	end

	return pts
end

-- The portal of the link a -> b as the funnel wants it: {lx, ly, rx, ry}, left and right seen walking from a to b. The edge is the widest run of cells of the pair (NG.Links: L.lo and L.hi
-- on the axis of the edge, the centre of the body can be anywhere from lo + radius to hi - radius), on the line between the two rectangles' facing sides. nil when there is no walk link.
function NG.PortalSegment(G, R, L, a, b)
	local axis = L.axis[a] and L.axis[a][b]

	if axis == nil then return nil end

	local lo, hi = L.lo[a][b], L.hi[a][b]
	local ax0, ay0, ax1, ay1 = NG.Bounds(G, R, L, a)
	local bx0, by0, bx1, by1 = NG.Bounds(G, R, L, b)

	if axis == "y" then
		-- the edge runs along y (a vertical edge in x); walking +x the left end is the high-y one
		if R.x0[b] + R.x1[b] > R.x0[a] + R.x1[a] then
			local ex = (ax1 + bx0) / 2

			return ex, hi, ex, lo
		end

		local ex = (ax0 + bx1) / 2

		return ex, lo, ex, hi
	end

	-- the edge runs along x; walking +y the left end is the low-x one
	if R.y0[b] + R.y1[b] > R.y0[a] + R.y1[a] then
		local ey = (ay1 + by0) / 2

		return lo, ey, hi, ey
	end

	local ey = (ay0 + by1) / 2

	return hi, ey, lo, ey
end

-- ng5 item 5 SIZE-AWARE LINK COST (HAA*: a link passes a body of width W when its clearance is at least W). Pure data and arithmetic over L.clear from NG.Links.
-- NG.ClearanceCost(c, width, length, opt) -> the cost of crossing `length` u of a link whose clearance is c: the length on a roomy link (c >= 2 * width), up to half as much again as the
-- clearance falls to the body (c = width), and HIGH under the body (length * 10 + opt.narrow (10000)); opt.hard = true returns -1 there instead (forbidden).
function NG.ClearanceCost(c, width, length, opt)
	if c < width then
		if opt and opt.hard then return -1 end

		return length * 10 + ((opt and opt.narrow) or 10000)
	end

	if c >= 2 * width then return length end

	return length * (1 + 0.5 * (2 * width - c) / width)
end

NG.KIND_COST = {drop = 1.5, jump = 3, ladder = 4} -- a link with no clearance costs this many times its length (a fall hurts a little, a jump and a ladder slow the soldier down)

-- the cost of the link a -> b of a body `width` wide over `length` u; -1 when there is no link (or, with opt.hard, when the body does not pass)
function NG.LinkCost(L, a, b, width, length, opt)
	local kind = NG.LinkKind(L, a, b)

	if kind == nil then return -1 end

	if kind ~= "walk" then return length * (((opt and opt.kindCost) or NG.KIND_COST)[kind] or 1) end

	local c = L.clear[a] and L.clear[a][b]

	if c == nil then return length end

	return NG.ClearanceCost(c, width, length, opt)
end

-- The engine has no per-link slot (a .nav keeps attributes per area, not per link; the CNavArea Lua class has no user data), so the clearance travels as a sidecar table:
-- clr[fromId * 16777216 + toId] = clearance in u, where ids[rectangle] = the engine area ID (areas[i]:GetID() after NG.ToNavMesh). util.TableToJSON can save it next to the map.
function NG.ClearanceTable(L, ids)
	local clr = {}

	for a, row in pairs(L.clear) do
		if ids[a] then
			for b, c in pairs(row) do
				if ids[b] then clr[ids[a] * 16777216 + ids[b]] = c end
			end
		end
	end

	return clr
end

-- The cost function for PathFollower:Compute (wiki: it gets area, fromArea, ladder, elevator, length and returns a cost or -1): the cost so far plus the clearance cost of the link
-- fromArea -> area for a body `width` wide. A link with no entry in the table costs its plain length (the soldier's own ladder cost stays in sv_ladder.lua).
function NG.MakeCostFunc(clr, width, opt)
	return function(area, fromArea, ladder, elevator, length)
		if not fromArea or (fromArea.IsValid and not fromArea:IsValid()) then return 0 end

		local len = (length and length > 0) and length or fromArea:GetCenter():Distance(area:GetCenter())
		local c = clr[fromArea:GetID() * 16777216 + area:GetID()]
		local cost = c == nil and len or NG.ClearanceCost(c, width, len, opt)

		if cost < 0 then return -1 end

		return fromArea:GetCostSoFar() + cost
	end
end

-- the hull the real worlds test, from the options of NG.TraceWorld: half its width, the step, its height, the steepest floor, the free air over it (opt.headroom), the height of the crouched one
function NG.BodyOf(opt)
	opt = opt or {}

	return (opt.body or D.body) / 2, opt.step or D.step, opt.height or 72, opt.slope or 0.7, opt.headroom or D.headroom or 0, opt.crouchHeight or NG.CROUCH_HEIGHT
end

-- GLASS-1: opt.entities makes the body hulls (the sweeps and the `fits` test) see the entities nobody can cross: 1 = a locked func_door*, a named or
-- non-glass func_breakable*, a func_wall / func_brush (the obstacle kinds of sv_navobstacle.lua: "locked", "breakable", "fixed"), a prop the map fixed in place, 2 = and a pane of breakable glass too. nil / false / 0 = the world only,
-- as the engine's generator does (it ignores every entity: that is how a stock .nav comes to cross a glass wall).
-- seam.doors = true: a locked door stops nothing (W.OpenDoors).
-- Returns what stops a body and what stops a line (two filters of a trace), or nil: only the world does
function NG.WallFilters(entMode, seam)
	if not entMode or entMode == 0 then return nil end

	local function lineFilter(ent)
		if ent:IsWorld() then
			return true
		end

		local kind = NavMeshNG.Bridge.ObstacleKind(ent)

		if kind == "glass" then
			return entMode == 2
		end

		return kind ~= nil and not (kind == "locked" and seam and seam.doors)
	end

	-- the lines, which look for the floors, stop at a fixed prop one walks on (a boat); the bodies at any prop the map fixed in place, never at one somebody spawned, whatever the soldier's rule says of it (the mesh is saved)
	return function(ent)
		return lineFilter(ent) or (ent:CreatedByMap() and NavMeshNG.Bridge.PropFixed(ent))
	end, function(ent)
		return lineFilter(ent) or (ent:CreatedByMap() and NavMeshNG.Bridge.PropFloor(ent))
	end
end

-- THE REAL WORLD: the three seam functions over util.TraceLine / util.TraceHull with the world-only mask the engine's generator uses. The body hull is
-- tested from the step height up to its standing height, as tools/analyse.lua does, so the two measure the same thing. Scratch vectors and
-- trace tables are reused (no allocation per call).
NG.CLIP_OVER = 40 -- u: a clip (what the map does not show and only stops NPCs or players) is a floor when a real one is this near under its top: the ramps over steps and the lids over rubble are 0 to 38 u over it, the walls 54 u and more (14 maps measured)
local CLIPS = bit.bor(CONTENTS_PLAYERCLIP, CONTENTS_MONSTERCLIP)
local THINGS = bit.bor(CONTENTS_SOLID, CONTENTS_WINDOW, CONTENTS_GRATE)

-- does what a trace met only keep somebody out
function NG.IsClip(contents)
	return band(contents, CLIPS) ~= 0 and band(contents, THINGS) == 0
end

function NG.TraceWorld(opt)
	local half, step, height, slope, room, lowTop = NG.BodyOf(opt) -- slope: nav_slope_limit, a floor steeper than this is not walkable
	local mask = MASK_NPCSOLID_BRUSHONLY
	local out = {}
	local from, to, stay = Vector(0, 0, 0), Vector(0, 0, 0), Vector(0, 0, 0)
	local lineT = {start = from, endpos = to, mask = mask, output = out}
	local seam = {doors = false}
	local entFilter, lineFilter = NG.WallFilters(opt and opt.entities, seam)
	local entMode = entFilter ~= nil
	local entMask = entMode and MASK_NPCSOLID or mask

	local hullT = {start = from, endpos = to, mask = entMask, filter = entFilter, output = out, mins = Vector(-half, -half, step), maxs = Vector(half, half, height)}

	-- O3 E14: with opt.entities the FLOOR lines see the same entities as the hulls: a vertical line that starts inside a closed func_door that opens (8 u thick, a cell centre in it
	-- one time in two) found "no floor" there, so the cells of the doorway were missing and the door still cut the mesh (3 door links more of 50 with entities 2 on funkis);
	-- it now goes through the door to the floor under it. The tops of the fixed props are floors since version 23 (owner, 2026-12-29; NO.IsFloor), as those of the static props.
	if entMode then
		lineT.mask, lineT.filter = entMask, lineFilter
	end
	-- A4 fix 2, measured (tools/trace_vector_bench_job.lua): a SetUnpacked call instead of three field writes per point, and ONE vector as both start and
	-- endpos of the `fits` trace: about 5 % less per trace (3.40 -> 3.21 us for fits, 3.29 -> 3.11 us for the floor line)
	-- NAV-CROUCHGATE: the body is proved at the CELL CENTRE on the floor, the area made of the cell reaches half a cell further and its plane floats up to the lift above the floor; under a roof
	-- that leaves a hand's breadth the area edge has no room (opt.headroom, NG.DEFAULTS.headroom u more of free air over the body in the `fits` tests: standing and crouched)
	local stayT = {start = stay, endpos = stay, mask = entMask, filter = entFilter, output = out, mins = Vector(-half, -half, step), maxs = Vector(half, half, height + room)}
	local W = {traces = 0, floorTraces = 0, fitsTraces = 0, sweepTraces = 0} -- per kind: the build job reports what a build spent (A4 M9)
	-- NM-11: the CROUCHED body, the same hull from the step height up to opt.crouchHeight (NG.CROUCH_HEIGHT), for a cell where the standing one does not fit
	local lowFrom, lowTo = Vector(0, 0, 0), Vector(0, 0, 0)
	local lowStay = Vector(0, 0, 0)
	local lowStayT = {start = lowStay, endpos = lowStay, mask = entMask, filter = entFilter, output = out, mins = Vector(-half, -half, step), maxs = Vector(half, half, lowTop + room)}
	local lowHullT = {start = lowFrom, endpos = lowTo, mask = entMask, filter = entFilter, output = out, mins = Vector(-half, -half, step), maxs = Vector(half, half, lowTop)}

	-- the ladders: somebody may unlock the hatch over one (rp_downtown_v2; owner, 2026-12-29). The caller shuts them again
	function W.OpenDoors(on) seam.doors = on end

	-- the top of a wall that keeps the NPCs out of a place is no floor (ep2_outland_10a: areas 110 u and 430 u over the grass): is the floor the line has just met one of them
	local under, bare = Vector(0, 0, 0), {}
	local bareT = {start = from, endpos = under, mask = band(lineT.mask, bit.bnot(CLIPS)), filter = lineT.filter, output = bare}

	local function onWall()
		if not NG.IsClip(out.Contents) then return false end

		local x, y, z = out.HitPos:Unpack()
		from:SetUnpacked(x, y, z)
		under:SetUnpacked(x, y, z - NG.CLIP_OVER)
		util.TraceLine(bareT)
		W.traces = W.traces + 1
		W.floorTraces = W.floorTraces + 1

		return not bare.Hit
	end

	function W.floor(x, y, zHint)
		from:SetUnpacked(x, y, zHint + 20)
		to:SetUnpacked(x, y, zHint - 64)
		util.TraceLine(lineT)
		W.traces = W.traces + 1
		W.floorTraces = W.floorTraces + 1

		if out.StartSolid or not out.Hit or out.HitNormal.z < slope or onWall() then
			return nil
		end

		return out.HitPos.z
	end

	-- NG1: the first surface a line meets going down from zFrom (the seeds of a map with no mesh). Sky brushes are never walkable (the roof of the map).
	function W.below(x, y, zFrom)
		from:SetUnpacked(x, y, zFrom)
		to:SetUnpacked(x, y, zFrom - 16384)
		util.TraceLine(lineT)
		W.traces = W.traces + 1
		W.floorTraces = W.floorTraces + 1

		if out.StartSolid then
			return nil, "solid"
		end

		if not out.Hit then
			return nil, "none"
		end

		return out.HitPos.z, out.HitNormal.z >= slope and not out.HitSky and not onWall()
	end

	-- is the floor point (x, y, z) on a face the map does not draw (nodraw, or the sky)? The second answer: it is the sky
	function W.hidden(x, y, z)
		from:SetUnpacked(x, y, z + 2)
		to:SetUnpacked(x, y, z - 4)
		util.TraceLine(lineT)
		W.traces = W.traces + 1
		W.floorTraces = W.floorTraces + 1

		local met = out

		-- under a clip, the floor it lies on tells
		if out.Hit and NG.IsClip(out.Contents) then
			if onWall() then return true, false end

			met = bare
		end

		return met.Hit and (met.HitNoDraw == true or met.HitSky == true), met.Hit and met.HitSky == true
	end

	function W.fits(x, y, z)
		stay:SetUnpacked(x, y, z)
		util.TraceHull(stayT)
		W.traces = W.traces + 1
		W.fitsTraces = W.fitsTraces + 1

		return not (out.StartSolid or out.Hit)
	end

	-- NAVWATER1: is the floor point (x, y, z) under more than opt.waterDepth (NG.WATER_DEEP, the soldier's DEEP_WATER) of water: the contents of the point that high over the floor. One engine call, no trace.
	local deepV, deepUp = Vector(0, 0, 0), (opt and opt.waterDepth) or NG.WATER_DEEP

	function W.deep(x, y, z)
		deepV:SetUnpacked(x, y, z + deepUp)

		return band(util.PointContents(deepV), MASK_WATER) ~= 0
	end

	function W.fitsLow(x, y, z)
		lowStay:SetUnpacked(x, y, z)
		util.TraceHull(lowStayT)
		W.traces = W.traces + 1
		W.fitsTraces = W.fitsTraces + 1

		return not (out.StartSolid or out.Hit)
	end

	function W.sweepLow(ax, ay, az, bx, by, bz)
		lowFrom:SetUnpacked(ax, ay, az + 1)
		lowTo:SetUnpacked(bx, by, bz + 1)
		util.TraceHull(lowHullT)
		W.traces = W.traces + 1
		W.sweepTraces = W.sweepTraces + 1

		return not (out.StartSolid or out.Hit)
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		from:SetUnpacked(ax, ay, az + 1)
		to:SetUnpacked(bx, by, bz + 1)
		util.TraceHull(hullT)
		W.traces = W.traces + 1
		W.sweepTraces = W.sweepTraces + 1

		return not (out.StartSolid or out.Hit)
	end

	-- O3 E8 (sv_navgen_attrs.lua): a line a -> b meets nothing (the CLIFF test: a wall between an edge and the drop), and the free height over a point (NO_JUMP)
	function W.clear(ax, ay, az, bx, by, bz)
		from:SetUnpacked(ax, ay, az)
		to:SetUnpacked(bx, by, bz)
		util.TraceLine(lineT)
		W.traces = W.traces + 1

		return not (out.StartSolid or out.Hit)
	end

	function W.headroom(x, y, z, maxUp)
		from:SetUnpacked(x, y, z)
		to:SetUnpacked(x, y, z + maxUp)
		util.TraceLine(lineT)
		W.traces = W.traces + 1

		if out.StartSolid then return 0 end

		return out.Hit and out.Fraction * maxUp or maxUp
	end

	return W
end

-- THE WORLD OF A GENERATION, from one of two PROVIDERS: "map" reads the map file and asks the engine in doubt (sv_navsolid.lua), "trace" is NG.TraceWorld alone. Same questions, same answers: the generator does not
-- know which one it has. opt = that of NG.TraceWorld, plus provider (nil = navmeshng_navgen_provider) and yield (reading the map takes up to a second or two). W.provider = the one in use, W.providerWhy = why the map was not read
function NG.World(opt)
	local W = NG.TraceWorld(opt)
	local want = opt and opt.provider or NavMeshNG.Cvar("navmeshng_navgen_provider") == 0 and "trace" or "map"
	W.provider = "trace"

	if want ~= "map" then return W end

	local NS = NavMeshNG.Require("NavSolid")
	local S, why = NS.Map(opt)

	if S then return NS.World(W, S, opt) end

	W.providerWhy = tostring(why)

	if why == NS.NO_FILTER then return W end -- a setting, not a fault

	print("[NavMeshNG] the map file is not read for this generation, the engine's traces are used (same mesh, slower): " .. W.providerWhy)

	return W
end

-- ng6 the engine's height of an area at (x, y): bilinear over its four corners NW, NE, SE, SW, (x, y) clamped to the area (CNavArea::GetZ, SDK nav_area.cpp 2141-2175, read only).
function NG.SurfaceZ(x0, y0, x1, y1, zNW, zNE, zSE, zSW, x, y)
	if x1 <= x0 or y1 <= y0 then return zNE end

	local u, v = (x - x0) / (x1 - x0), (y - y0) / (y1 - y0)

	if u < 0 then u = 0 elseif u > 1 then u = 1 end
	if v < 0 then v = 0 elseif v > 1 then v = 1 end

	local north = zNW + u * (zNE - zNW)
	local south = zSW + u * (zSE - zSW)

	return north + v * (south - north)
end

-- ng6 LIFT (the gate's bad point at -7,-2048,-46 on the fat mesh: an area over a kinked ramp whose surface passed 4.4 u UNDER the floor at the middle of its west edge,
-- where the engine's path puts a waypoint). The real floor (W.floor) is read along the four edges every half cell (0.5 u inside) and inside every two cells; where it is above
-- the surface by more than opt.lift (NG.DEFAULTS.lift, 2 u) and at most a step (a floor higher than that is another floor: a deck, a box top), the four corners are raised by
-- the largest excess, so the surface is nowhere more than `lift` u under the floor (it may float above it elsewhere: a waypoint in the air is harmless, one inside the floor is not).
-- T06: a kerb or a crate at one end of an area raised all of it, and the other end floated 19 to 25 u: over NG.FLOAT only the corners near it are raised (NG.TiltCorners). A small thing raises nothing (NG.BUMP_SIZE).
-- Returns the four corners and the worst sink found (u). opt.lift = 0: no trace, the corners as given.
-- P = the floor points of NG.LiftCorners {u, v, floor, ...} (u, v: 0 to 1 across the area), a, b, c, d = the corners NW, NE, SE, SW as they came. The point deepest under the floor raises the corners by
-- their share in the height there, until none is more than `lift` u under it. Returns the four corners and how high the surface is at most over a floor point.
function NG.TiltCorners(P, a, b, c, d, step, lift)
	local z1, z2, z3, z4 = a, b, c, d
	local over

	for turn = 1, 40 do
		local worst, at = lift + 0.01, nil
		over = 0

		for p = 1, #P, 3 do
			local under = P[p + 2] - NG.SurfaceZ(0, 0, 1, 1, z1, z2, z3, z4, P[p], P[p + 1])

			if -under > over then over = -under end
			if under > worst and P[p + 2] - NG.SurfaceZ(0, 0, 1, 1, a, b, c, d, P[p], P[p + 1]) <= step then worst, at = under, p end
		end

		if at == nil then return z1, z2, z3, z4, over end

		local u, v = P[at], P[at + 1]
		local w1, w2, w3, w4 = (1 - u) * (1 - v), u * (1 - v), u * v, (1 - u) * v
		local k = (worst - lift) / (w1 * w1 + w2 * w2 + w3 * w3 + w4 * w4)
		z1, z2, z3, z4 = z1 + k * w1, z2 + k * w2, z3 + k * w3, z4 + k * w4
	end

	return z1, z2, z3, z4, math.huge -- not settled: the caller raises the whole plane
end

NG.BUMP = 7 -- u: a floor point this high over the surface is no ramp: no cell of the area stands there (planeTolAbove)
NG.BUMP_SIZE = 26 -- a thing no larger than a body, seen from above,
NG.BUMP_SHARE = 0.1 -- on at most this share of the floor points of the area, raises nothing: the body walks past it or over it, and the area would float over all its floor (gm_late: a tool box, 13 u on 104 x 154)
NG.FLOAT = 8 -- a plane that would float more than this somewhere is raised at the corners near the high floor only

-- P as for NG.TiltCorners, under[i] = how far its i-th point is over the surface: the points of the small things that stand on the floor are taken out of P. Returns what is left of P and the worst of the others up to a step
local function withoutBumps(P, under, sx, sy, step)
	local high, group = {}, {}

	for i, d in ipairs(under) do
		if d > NG.BUMP and d <= step then high[#high + 1] = i end
	end

	local out = {}

	if #high > 0 and #high <= #under * NG.BUMP_SHARE then
		for k in ipairs(high) do
			if not group[k] then
				local list, h = {k}, 1
				local u0, u1, v0, v1 = math.huge, -math.huge, math.huge, -math.huge
				group[k] = true

				while list[h] do
					local p = high[list[h]] * 3
					local u, v = P[p - 2] * sx, P[p - 1] * sy
					u0, u1, v0, v1 = min(u0, u), max(u1, u), min(v0, v), max(v1, v)

					for j, i in ipairs(high) do
						if not group[j] and abs(P[i * 3 - 2] * sx - u) <= 10 and abs(P[i * 3 - 1] * sy - v) <= 10 then group[j], list[#list + 1] = true, j end
					end

					h = h + 1
				end

				if u1 - u0 <= NG.BUMP_SIZE and v1 - v0 <= NG.BUMP_SIZE then
					for _, j in ipairs(list) do out[high[j]] = true end
				end
			end
		end
	end

	local worst, Q = 0, {}

	for i, d in ipairs(under) do
		if not out[i] then
			if d > worst and d <= step then worst = d end

			local n = #Q
			Q[n + 1], Q[n + 2], Q[n + 3] = P[i * 3 - 2], P[i * 3 - 1], P[i * 3]
		end
	end

	return Q, worst
end

function NG.LiftCorners(W, x0, y0, x1, y1, zNW, zNE, zSE, zSW, opt)
	local lift = opt and opt.lift

	if lift == nil then lift = D.lift end
	if lift <= 0 then return zNW, zNE, zSE, zSW, 0 end

	local step = (opt and opt.step) or D.step
	local half = ((opt and opt.cell) or D.cell) / 2
	local sx, sy = x1 - x0, y1 - y0
	local nx, ny = math.max(1, math.ceil(sx / half)), math.max(1, math.ceil(sy / half))
	local worst, high = 0, 0
	local P, under = {}, {}
	local floorFn = W.floor

	for i = 0, nx do
		for j = 0, ny do
			if i == 0 or j == 0 or i == nx or j == ny or (i % 4 == 0 and j % 4 == 0) then
				local x, y = x0 + sx * i / nx, y0 + sy * j / ny

				if x < x0 + 0.5 then x = x0 + 0.5 elseif x > x1 - 0.5 then x = x1 - 0.5 end
				if y < y0 + 0.5 then y = y0 + 0.5 elseif y > y1 - 0.5 then y = y1 - 0.5 end

				local z = NG.SurfaceZ(x0, y0, x1, y1, zNW, zNE, zSE, zSW, x, y)
				local f = floorFn(x, y, z)

				if f ~= nil then
					local d = f - z
					under[#under + 1] = d

					if d > worst and d <= step then worst = d end

					local n = #P
					P[n + 1], P[n + 2], P[n + 3] = (x - x0) / sx, (y - y0) / sy, f
					if -d > high then high = -d end
				end
			end
		end
	end

	if worst > NG.BUMP then P, worst = withoutBumps(P, under, sx, sy, step) end

	local up = worst > lift and worst - lift or 0

	if up > 0 and high + up > NG.FLOAT then
		local a, b, c, d, over = NG.TiltCorners(P, zNW, zNE, zSE, zSW, step, lift)

		if over < high + up then return a, b, c, d, worst end
	end

	return zNW + up, zNE + up, zSE + up, zSW + up, worst
end

-- NAVGRID1 (the owner, 2026-12-13; repro: tools/navgrid_repro.lua): the engine indexes its areas in a spatial grid. navmesh.Reset() destroys that grid, and the first
-- navmesh.CreateNavArea after it allocates a grid of ONE cell (Valve SDK nav_mesh.cpp, CNavMesh::AddNavArea: AllocateGrid(0, 0, 0, 0)): every GetNearestNavArea / Find / GetNavArea then scans
-- every area (measured: 2.4 -> 22.7 us on 2 271 areas of gm_construct, 25 to 40 times slower on 13 000; the engine's own path search 3 times; a Lua path cost is NOT changed by it,
--). The loader of a .nav sizes the grid from the
-- real extent, and nothing reachable from Lua does it again. So a replacement of a LOADED mesh removes the old areas one by one (area:Remove(): the grid stays) and waits until the engine
-- has deleted them (at the end of the frame); opt.waitFrame hands the frame back (a coroutine of NP.Start). Without a way to wait (a synchronous call), with nothing loaded, or when the areas do not go
-- after NG.CLEAR_FRAMES frames, it is the old navmesh.Reset(). Returns "removed", "reset" or "fitted".
-- That kept grid has the size of the OLD mesh, and a map with no .nav has none. opt.fitGrid (with opt.extent, NG.FitGrid) gives the grid the size of the NEW mesh. opt.fitGrid() is asked before anything is removed:
-- it answers true when maps/<map>.nav may be written now (the caller copied the file that is there and will save the mesh at the end), false: nothing is written.
NG.CLEAR_FRAMES = 200
-- The removal is spread over the frames: the engine deletes at the end of the frame and each deletion walks the whole mesh, so the price of a frame is (areas removed in it) x (areas alive). 13 738 areas removed at
-- once froze a server 3.2 s; 11 129 by 200 a frame: 84 ms at worst, 2.2 s in all. The number follows the frame time (NG.ClearChunk), because it costs more on a bigger mesh.
NG.CLEAR_CHUNK = 50
NG.CLEAR_CHUNK_MAX = 200
NG.CLEAR_SLOW = 0.05 -- seconds: a frame longer than this halves the number
NG.CLEAR_FAST = 0.03 -- a shorter one raises it by half

-- But the frames may be held by somebody else: an addon that reads the whole mesh again at each change of its size (10 s a frame, one area removed in each: a week for 64 000). So after CLEAR_JUDGE seconds, a
-- removal that would last more than CLEAR_LIMIT at its pace is given up for one navmesh.Reset() (64 000 areas: 41 s in one frame).
NG.CLEAR_JUDGE = 10
NG.CLEAR_LIMIT = 300

function NG.ClearChunk(chunk, seconds)
	if seconds > NG.CLEAR_SLOW then return math.max(1, math.floor(chunk / 2)) end

	if seconds < NG.CLEAR_FAST then return math.min(NG.CLEAR_CHUNK_MAX, math.ceil(chunk * 1.5)) end

	return chunk
end

NG.FIT_SIZE = 25 -- u: a side of the two areas NG.FitGrid makes (the engine's own grid step)

local function waitEmpty(wait)
	for _ = 1, NG.CLEAR_FRAMES do
		wait()

		if navmesh.GetNavAreaCount() == 0 then return true end
	end

	return false
end

-- The engine sizes its grid only when it loads a .nav (Facepunch issue 7196): so it is given a tiny one, two areas at the corners of the extent (234 bytes), saved and loaded back at once (2 ms, whatever the size
-- of the mesh to come: loading the finished mesh back would cost the square of its areas, issue 7201). The two areas then go, the grid stays. Measured, navmesh.GetNavArea on 2 500 areas: 4.75 -> 0.14 us.
-- The mesh in memory must be empty. Writes maps/<map>.nav: a server stopped before the final save finds this file at its next start, does not know it, and builds the mesh.
function NG.FitGrid(e, wait)
	local s = NG.FIT_SIZE

	navmesh.Reset()
	navmesh.CreateNavArea(Vector(e.x0, e.y0, 0), Vector(e.x0 + s, e.y0 + s, 0))
	navmesh.CreateNavArea(Vector(e.x1 - s, e.y1 - s, 0), Vector(e.x1, e.y1, 0))
	navmesh.Save()
	navmesh.Load()

	for _, a in ipairs(navmesh.GetAllNavAreas()) do a:Remove() end

	return waitEmpty(wait)
end

function NG.ClearMesh(opt)
	local wait = opt and opt.waitFrame
	local fit = wait and opt.extent and opt.fitGrid and opt.fitGrid() -- before anything is removed
	local how = "reset"

	if wait and navmesh.GetNavAreaCount() > 0 then
		local clock = opt.clock or SysTime
		local chunk, n, since = NG.CLEAR_CHUNK, 0, clock()
		local start, gone, slow = since, 0, false
		local old = navmesh.GetAllNavAreas()

		for _, a in ipairs(old) do
			if n >= chunk then
				wait()
				local now = clock()
				gone = gone + n
				chunk, n, since = NG.ClearChunk(chunk, now - since), 0, now

				if opt.clearing then opt.clearing(gone, #old) end

				local spent = now - start
				slow = spent >= NG.CLEAR_JUDGE and spent / gone * (#old - gone) > NG.CLEAR_LIMIT

				if slow then break end
			end

			if a.IsValid == nil or a:IsValid() then
				-- the engine keeps a ladder whose areas are gone, and would save it with the new mesh
				for _, l in ipairs(a.GetLadders and a:GetLadders() or {}) do
					if l:IsValid() then l:Remove() end
				end

				a:Remove()
				n = n + 1
			end
		end

		if not slow and waitEmpty(wait) then how = "removed" end
	end

	if fit then
		if NG.FitGrid(opt.extent, wait) then return "fitted" end

		how = "reset"
	end

	if how == "reset" then navmesh.Reset() end

	return how
end

-- the links of a list of areas. GetAdjacentCount, never #GetAdjacentAreas(): each area handed to Lua costs its place in the engine's list (142 911 areas: 46 s, against 0.05 s). tick: called every 512 areas.
function NG.CountLinks(areas, tick)
	local n = 0

	for i, a in ipairs(areas) do
		n = n + a:GetAdjacentCount()

		if tick and i % 512 == 0 then tick() end
	end

	return n
end

-- the box of a list of points: add(x, y) for each, then the extent (nil: no point)
function NG.NewExtent()
	local e = {}

	return function(x, y)
		if x == nil then return e.x0 and e or nil end

		if not e.x0 then e.x0, e.y0, e.x1, e.y1 = x, y, x, y return end

		if x < e.x0 then e.x0 = x elseif x > e.x1 then e.x1 = x end
		if y < e.y0 then e.y0 = y elseif y > e.y1 then e.y1 = y end
	end
end

-- The "blocked" marks of a mesh the addon just made (NG.ToNavMesh with opt.updateBlocked, and NP.GenerateFromCache for a mesh read back from the cache).
-- (measured: on 39 561 areas, gm_construct world seeds 26 u, the command froze the game 6.6 s in one frame: it runs only up to NG.BLOCKED_MAX areas; stats.blockedSkipped says so)
function NG.MarkBlocked(stats)
	if NavMeshNG.NavBlocked and NavMeshNG.NavBlocked.AfterMesh then NavMeshNG.NavBlocked.AfterMesh("generate") end -- NM-14: the func_nav_* brushes mark the new areas (the engine marks only when a brush spawns or gets an input)

	if navmesh.GetNavAreaCount() <= NG.BLOCKED_MAX then
		RunConsoleCommand("nav_update_blocked")
	elseif NavMeshNG.NavBlocked and NavMeshNG.NavBlocked.Wanted() then
		-- NM-13: the same hull test as the engine's, a few hundred areas a frame (sv_navblocked.lua)
		stats.blockedSliced = NavMeshNG.NavBlocked.Schedule("generate") == true
		stats.blockedSkipped = not stats.blockedSliced
	else
		stats.blockedSkipped = true
	end
end

-- the box of an engine area: {x0, y0, x1, y1, then the heights NW, NE, SE, SW}
function NG.AreaBox(a)
	local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)

	return {nw.x, nw.y, se.x, se.y, nw.z, ne.z, se.z, sw.z}
end

local function setBox(a, box)
	a:SetCorner(0, Vector(box[1], box[2], box[5]))
	a:SetCorner(1, Vector(box[3], box[2], box[6]))
	a:SetCorner(2, Vector(box[3], box[4], box[7]))
	a:SetCorner(3, Vector(box[1], box[4], box[8]))
end

-- T06: links area a to area b (engine areas) by the side d of a (1 +x, 2 -x, 3 +y, 4 -y). ConnectTo works the side out by itself, and a path goes out by that side: with the floor running on under
-- a roof that was often one where the roof goes on (554 of 1301 falls of gm_lakeview; half of those stopped the bot), and two areas that share no range of x nor of y got no link at all. So b is
-- put straight out of side d while the link is made, then back: at its true distance, because the engine keeps the length of a link from that moment and a path pays it.
-- Two areas that share a range on the axis of the side alone need none of this. p, q = the boxes of a and b (NG.AreaBox), read from the areas when not given. Returns true when b was moved.
function NG.ConnectBy(a, b, d, p, q)
	p, q = p or NG.AreaBox(a), q or NG.AreaBox(b)

	local shareX, shareY = q[1] < p[3] and q[3] > p[1], q[2] < p[4] and q[4] > p[2]
	local dx, dy = (q[1] + q[3] - p[1] - p[3]) / 2, (q[2] + q[4] - p[2] - p[4]) / 2
	local plain = shareX and not shareY and (dy > 0 and 3 or 4) or shareY and not shareX and (dx > 0 and 1 or 2)

	if not d or plain == d then
		a:ConnectTo(b)

		return false
	end

	local far = math.max(2, math.sqrt(dx * dx + dy * dy))
	local x, y = (p[1] + p[3]) / 2 + DX[d] * far, (p[2] + p[4]) / 2 + DY[d] * far

	setBox(b, {x - 1, y - 1, x + 1, y + 1, q[5], q[6], q[7], q[8]})
	a:ConnectTo(b)
	setBox(b, q)

	return true
end

-- a link made again as it was: side = the engine's number of the side (0 -y, 1 +x, 2 +y, 3 -x: CNavArea:GetAdjacentAreasAtSide, the lists of a .nav); nil (a file that does not say): the engine chooses
local BY_SIDE = {[0] = 4, 1, 3, 2}

function NG.Reconnect(a, b, side, p, q)
	return NG.ConnectBy(a, b, side and BY_SIDE[side], p, q)
end

-- Builds the rectangles as nav areas of the engine, in memory (nothing is saved here: navmesh.Save() is a separate, opt-in step with the backup rule
-- ). Neighbouring rectangles meet half a cell from their last cell centres (no gap, no overlap); a side with no neighbour stops on
-- the centre line of its outer cells, at least 13 u from every wall (see NG.Bounds). opt.replace empties the loaded mesh first. Returns the areas and
-- {created, failed}: the number of areas the engine made and of CreateNavArea calls that returned nil.
function NG.ToNavMesh(G, R, L, opt)
	if opt and opt.replace then
		if opt.fitGrid then
			local add = NG.NewExtent()

			for i = 1, R.count do
				if opt.keep == nil or opt.keep[i] then
					local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)
					add(x0, y0)
					add(x1, y1)
				end
			end

			opt.extent = add()
		end

		NG.ClearMesh(opt)
		NavMeshNG.Bridge.Changed("generate replace") -- roomkey1 (B9): the mesh that was there is gone, with the same area count it may be
	end

	local areas, box = {}, {}
	local keep = opt and opt.keep
	local stats = {created = 0, failed = 0, lifted = 0} -- A4 M5: a CreateNavArea that returns nil is counted, never silent; ng6: lifted = areas raised by NG.LiftCorners
	-- O3 E8 (sv_navgen_attrs.lua): opt.attributes = true (with opt.world) writes STAIRS / CLIFF / NO_JUMP / PRECISE on the areas; stats.attr counts each
	local attrW = opt and opt.attributes and opt.world
	if attrW then stats.attr = {STAIRS = 0, CLIFF = 0, NO_JUMP = 0, PRECISE = 0} end
	-- NM-11 (opt.crouch of NG.Sample, navmeshng_navgen_crouch): the areas that hold a crouch cell get CROUCH, whatever opt.attributes says (the bit is what lets the soldier cross the area crouched)
	local crouchOf = NG.CrouchRects(G, R)
	stats.crouch = 0
	local yield = opt and opt.yield -- O3: at every area (each one costs traces: the snap, the lift, the attributes; the caller's yield looks at the clock itself)

	for i = 1, R.count do
		if yield then yield(i, R.count) end

		if keep == nil or keep[i] then
			local x0, y0, x1, y1 = NG.Bounds(G, R, L, i)
			local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, i, L)

			if opt and opt.world then
				local W = opt.world

				local dn, up = opt.snapDown, opt.snapUp -- nil: the defaults of NG.SnapCorner
				-- NAV-CROUCHGATE: a corner of a CROUCH area over a floor that falls away (a ramp under a low roof) is pulled down to it, up to NG.CROUCH_SNAP_DOWN: under a roof 45 to 47 u over
				-- the floor a corner that floats 3 u has no room for the body; the lift pass below still keeps the surface from sinking under the floor of the cells
				if crouchOf[i] and (dn == nil or dn < NG.CROUCH_SNAP_DOWN) then dn = NG.CROUCH_SNAP_DOWN end

				zNW, zNE, zSE, zSW = NG.SnapCorner(W, x0, y0, zNW, dn, up), NG.SnapCorner(W, x1, y0, zNE, dn, up), NG.SnapCorner(W, x1, y1, zSE, dn, up), NG.SnapCorner(W, x0, y1, zSW, dn, up)

				-- ng6: no surface more than opt.lift (NG.DEFAULTS.lift) u under the real floor
				local sink
				zNW, zNE, zSE, zSW, sink = NG.LiftCorners(W, x0, y0, x1, y1, zNW, zNE, zSE, zSW, {lift = opt.lift})

				if sink > ((opt.lift == nil and D.lift) or opt.lift) and ((opt.lift == nil and D.lift) or opt.lift) > 0 then stats.lifted = stats.lifted + 1 end
			end

			local a = navmesh.CreateNavArea(Vector(x0, y0, zNW), Vector(x1, y1, zSE))

			if a then
				box[i] = {x0, y0, x1, y1, zNW, zNE, zSE, zSW}
				setBox(a, box[i])
				stats.created = stats.created + 1

				-- COVER-G (sv_covergeo.lua): the engine's analysis puts hiding spots beside the walls, a mesh built here had none (opt.hideSpots, gsol_navgen_hidespots)
				if opt and opt.hideSpots and opt.world and NavMeshNG.Bridge.Soldier() then
					stats.hidespots = (stats.hidespots or 0) + NavMeshNG.Bridge.AddHidingSpots(a)
				end

				local crouch = crouchOf[i] and NG.ATTR.CROUCH or 0

				if crouch ~= 0 then stats.crouch = stats.crouch + 1 end

				if attrW then
					local mask = NG.AreaAttributes(attrW, {x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = zNW, zNE = zNE, zSE = zSE, zSW = zSW, precise = NG.PreciseRect(G, R, i)}, opt)

					if mask ~= 0 then
						for name, b in pairs(NG.ATTR) do
							if name ~= "CROUCH" and band(mask, b) ~= 0 then stats.attr[name] = stats.attr[name] + 1 end
						end
					end

					mask = bor(mask, crouch)

					if mask ~= 0 then a:SetAttributes(mask) end
				elseif crouch ~= 0 then
					a:SetAttributes(crouch)
				end
			else
				stats.failed = stats.failed + 1
			end

			areas[i] = a
		end
	end

	local function connect(a, b)
		if NG.ConnectBy(areas[a], areas[b], NG.LeaveSide(R, L, a, b), box[a], box[b]) then stats.turned = (stats.turned or 0) + 1 end
	end

	for a = 1, R.count do
		if yield and a % 256 == 0 then yield(a, R.count) end

		if areas[a] then
			for b in pairs(L.adj[a]) do
				if areas[b] then connect(a, b) end
			end

			-- drop links (NG.DropLinks) and jump links (NG.JumpLinks): one way, from the ledge to the floor below, or up onto a ledge / across a gap
			for _, T in ipairs({L.drop or false, L.jump or false}) do
				if T then
					for b in pairs(T[a]) do
						if areas[b] then connect(a, b) end
					end
				end
			end

			-- ladder links (NG.LadderLinks) only on request: the engine climbs a ladder through its own nav ladder object, an area link would walk the soldier into the wall
			if opt and opt.ladders and L.ladder then
				for b in pairs(L.ladder[a]) do
					if areas[b] then
						areas[a]:ConnectTo(areas[b])
					end
				end
			end
		end
	end

	-- O3 E7 (tools/linkwalk_job.lua): the engine's path gives a climb link of this mesh the segment type ON_GROUND, not CLIMB_UP, so its follower never
	-- jumps there: 4 of 10 climbs failed (the soldier stayed under a 32 u ledge; 9 of 10 with the jump). opt.jumpEdges hands the climb links (not the falls: those are DROP_DOWN and walk)
	-- to the take-off of the node-graph fallback (the jump edges of its fallback table, read by NF.JumpAhead in every MoveTo: the soldier jumps at the take-off). stats.jumpEdges counts them.
	-- Only the CLIMBS (the far area higher than a step): the gaps were measured worse with the jump (4 of 10 against 10 of 10 walking: the gaps of gm_construct's roof
	-- are skylights, the jump fell through them and the soldier ended 300 u below).
	if opt and opt.jumpEdges and L.jump then
		local E, n = {}, 0
		local stepH = (opt.step or D.step)

		for a, row in pairs(L.jump) do
			if areas[a] then
				for b in pairs(row) do
					if areas[b] and areas[b]:GetCenter().z - areas[a]:GetCenter().z > stepH then
						local ia, ib = areas[a]:GetID(), areas[b]:GetID()
						E[ia] = E[ia] or {}
						E[ia][ib] = true
						n = n + 1
					end
				end
			end
		end

		-- NAVSPEED4: stats.jumpList = the climb links by engine area id, kept by the cache (the soldier's follower jumps at their take-off)
		if NavMeshNG.Bridge.SetJumpEdges(E, n) then stats.jumpEdges, stats.jumpList = n, E end
	end

	-- O3 (bm1 left it here): a mesh built in memory starts with none of the engine's "blocked" marks (an area whose centre is in solid, a func_nav_blocker); the engine's
	-- own test of every area, one frame later (opt.updateBlocked: NP.Generate asks for it; the tools that compare meshes do not). NG.MarkBlocked (NAVSPEED4: shared with the mesh read back from the cache).
	if opt and opt.updateBlocked then
		NG.MarkBlocked(stats)
	end

	return areas, stats
end

NavMeshNG.Include("navmeshng/navgen/sv_navgen_attrs.lua") -- O3 E8: NG.ATTR, NG.AreaAttributes, NG.PreciseRect, NG.StairsProfile
NavMeshNG.Include("navmeshng/navgen/sv_navgen_quality.lua") -- NM-16: NG.MarkNoMerge, NG.EdgeRows, NG.MergeFlat, NG.TouchLinks
NavMeshNG.Include("navmeshng/navgen/sv_navgen_largest.lua") -- NAVSOTA1 R2: NG.LargestRectangles (decomp = "largest")
NavMeshNG.Include("navmeshng/navgen/sv_navgen_borders.lua") -- NG.ShortenBorders, NG.BorderLength
NavMeshNG.Include("navmeshng/navgen/sv_navgen_slabs.lua") -- NG.DropSlabs

return NG
