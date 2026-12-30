-- O3 / E8 (SOTA_GAP_AUDIT_2 E8): the GENERATOR writes the attributes of its areas, as the engine's own
-- generator does for some of them. The concepts are the engine's (SDK nav_generate.cpp: CNavArea::TestStairs / IsStairs 1300-1450, CheckCliff 1900-1930 and
-- PostProcessCliffAreas 4905-4950; NextBotPathFollow.cpp 914: PRECISE turns the avoidance side-step off; 1226: no climb-jump on STAIRS; read only, never copied),
-- re-done on the generator's world seam (W.floor, W.below, W.clear, W.headroom) so the tests run them on synthetic worlds:
--   STAIRS   a rise of more than a step along the slope of the area made of STEPS: floor heights read every 2 u along three lines show a jump of 3 u or more between two
--            samples (steeper than any walkable ramp, whose rise over 2 u is at most 2 u at the slope limit) and none above the step height; a ramp has no jump. The jumps
--            make at least half of the rise (NG.STAIR_SHARE): a smooth roof with a rim and a ridge is no stairs.
--   CLIFF    an edge of the area over a drop of NG.CLIFF_DROP (300 u, the engine's CliffHeight) or more, or over nothing at all: a point 32 u past the edge, reached
--            by a clear line at knee height (a wall in between is not a cliff) and by a body (nor is a railing), with no floor within 300 u below.
--   NO_JUMP  a ceiling so low that even a jump of one step hits it: less than 72 + 18 u of headroom at the centre and the middle of two edges.
--   PRECISE  a strip at most 3 cells (39 u of body centres) wide whose two long sides are walls along 80 % of their length (NG.PreciseRect): a corridor the body
--            barely fits; the engine's path follower does not side-step other bots there.
-- The engine CLEARS the STAIRS bit and the blocked mark when it loads a .nav, and every other mark of an area it finds to be stairs itself (bm1, nsave1: sv_navsave.lua writes, navmesh.Load
-- reads): NB.PutStairs (sv_navboot.lua) puts those of the file back. The attributes live in memory on the mesh NG.ToNavMesh builds (opt.attributes), and NP.Generate asks for them with navmeshng_navgen_attributes.
--   NG.ATTR, NG.StairsProfile(zs, step, minStep), NG.AreaAttributes(W, a, opt), NG.PreciseRect(G, R, i)

local NG = NavMeshNG.NavGen

NG.ATTR = {CROUCH = 1, PRECISE = 4, NO_JUMP = 8, STAIRS = 4096, CLIFF = 32768} -- NavAttributeType of the engine (nav.h; the GMod wiki NAV_MESH_* enums)
NG.CLIFF_DROP = 300
NG.CLIFF_OUT = 32 -- how far past the edge the drop is looked for
NG.STAIR_INC = 2 -- the floor is read every this many u along a stair test line
NG.STAIR_MIN = 3 -- a jump of this much between two samples is a step (a 45 degree ramp rises 2 u over 2 u)
NG.STAIR_SHARE = 0.5 -- the steps make at least this share of the climb: a roof with a rim and a ridge, a railway up a hill are slopes (gm_white_forest_valley)
NG.NOJUMP_HEADROOM = 72 + 18

local band, bor = bit.band, bit.bor
local cellOf = NG.CellOf

-- zs: floor heights along a line, NG.STAIR_INC apart. "yes": a rise of more than `step` made of steps; "no": a hole, a jump above the step, or a rise of more
-- than a step that is smooth (a ramp) for more than half (what goes up and down again, a rail, is no step); "maybe": the rise is under the step (nothing to say).
function NG.StairsProfile(zs, step, minStep)
	step = step or 18
	minStep = minStep or NG.STAIR_MIN
	local n = #zs

	for i = 1, n do
		if zs[i] == nil then return "no" end
	end

	-- a hole in the middle of the list (a nil) is not seen by #: count the keys
	local keys = 0

	for _ in pairs(zs) do keys = keys + 1 end

	if keys ~= n or n < 2 then return "no" end

	local rise = zs[n] - zs[1]

	if math.abs(rise) <= step then return "maybe" end

	local steps, climbed = 0, 0

	for i = 2, n do
		local d = zs[i] - zs[i - 1]
		local dz = math.abs(d)

		if dz > step then return "no" end
		if dz >= minStep then steps, climbed = steps + 1, climbed + d end
	end

	return steps >= 2 and climbed / rise >= NG.STAIR_SHARE and "yes" or "no"
end

local function surface(a, x, y)
	return NG.SurfaceZ(a.x0, a.y0, a.x1, a.y1, a.zNW, a.zNE, a.zSE, a.zSW, x, y)
end

-- the floor heights along (x0, y0) -> (x1, y1), every NG.STAIR_INC u, each read under the area's surface (W.floor looks 20 u up and 64 u down); nil when one is missing
local function profile(W, a, x0, y0, x1, y1)
	local len = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
	local n = math.max(1, math.floor(len / NG.STAIR_INC))
	local zs, whole = {}, true

	for i = 0, n do
		local t = i / n
		local x, y = x0 + (x1 - x0) * t, y0 + (y1 - y0) * t
		zs[i + 1] = W.floor(x, y, surface(a, x, y) + 10)
		whole = whole and zs[i + 1] ~= nil
	end

	return whole and zs or nil
end

local function isStairs(W, a, step)
	local zs = {a.zNW, a.zNE, a.zSE, a.zSW}
	local lo, hi = math.min(zs[1], zs[2], zs[3], zs[4]), math.max(zs[1], zs[2], zs[3], zs[4])

	if hi - lo <= step then return false end

	-- the slope runs along x when the east and west edges differ more than the north and south ones
	local alongX = math.abs((a.zNE + a.zSE) - (a.zNW + a.zSW)) >= math.abs((a.zSW + a.zSE) - (a.zNW + a.zNE))
	local inset = 5
	local yes, no = 0, 0

	for k = 0, 2 do
		local zsLine

		if alongX then
			local y = k == 0 and a.y0 + inset or k == 1 and (a.y0 + a.y1) / 2 or a.y1 - inset
			zsLine = profile(W, a, a.x0 + 1, y, a.x1 - 1, y)
		else
			local x = k == 0 and a.x0 + inset or k == 1 and (a.x0 + a.x1) / 2 or a.x1 - inset
			zsLine = profile(W, a, x, a.y0 + 1, x, a.y1 - 1)
		end

		local v = zsLine and NG.StairsProfile(zsLine, step) or "no"

		if v == "no" then no = no + 1 end
		if v == "yes" then yes = yes + 1 end
	end

	-- a side line may run past the side of the steps (d1_trainstation_03)
	return yes > 0 and no == 0 or yes == 2
end

-- is there a drop under the point (x, y): NG.CLIFF_DROP or more, or nothing at all (a start in solid is a wall)
local function dropAt(W, x, y, z)
	local below, why = W.below(x, y, z + 12)

	if below == nil then return why == "none" end

	return z - below >= NG.CLIFF_DROP
end

-- an edge point (x, y, z) whose outward point (ox, oy) is over a drop of NG.CLIFF_DROP or more, or over nothing, with a clear line to it at knee height
-- NAVSPEED2: the drop test comes FIRST and the wall test (`clear`) only runs when the drop test says "cliff". The answer is the same
-- as with the old order (clear false -> no cliff; below "not a drop" -> no cliff; cliff needs both), but 99.7 % of the points are not a drop, so 538 000 traces of
-- gm_lakeview (6 % of all) are never made. The traces are pure (the world is static), so the order cannot change a result.
local function cliffAt(W, x, y, z, ox, oy)
	return dropAt(W, ox, oy, z) and (not W.clear or W.clear(x, y, z + 12, ox, oy, z + 12))
end

-- does something stop a body before it is over the drop past the edge at (x, y), in the direction (ux, uy): a railing, under whose bar the line at the knee passes (gm_late). It starts a little inside the area, or nearer its middle, where it has room; there is none: nobody can tell, false
local function heldBack(W, a, x, y, ux, uy)
	if not W.fits or not W.sweep then return false end

	local cx, cy = (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2
	local deep = math.abs(ux) * (a.x1 - a.x0) + math.abs(uy) * (a.y1 - a.y0)

	-- never from further in: a wall inside the area is no railing
	for _, back in ipairs({math.min(8, deep), math.min(16, deep)}) do
		for _, aside in ipairs({0, 8}) do
			-- along the edge, towards the middle
			local sx = x - ux * back + (ux == 0 and math.Clamp(cx - x, -aside, aside) or 0)
			local sy = y - uy * back + (uy == 0 and math.Clamp(cy - y, -aside, aside) or 0)
			local z = surface(a, sx, sy)
			z = W.floor(sx, sy, z) or z
			local sweep = W.fits(sx, sy, z) and W.sweep or W.fitsLow and W.sweepLow and W.fitsLow(sx, sy, z) and W.sweepLow

			if sweep then
				-- each 6 or 7 u from the place where its front is where the line ended to the one where its back is
				for out = NG.CLIFF_OUT - 13, NG.CLIFF_OUT + 13, 6.5 do
					local ox, oy = sx + ux * (back + out), sy + uy * (back + out)

					if not sweep(sx, sy, z, ox, oy, z) then break end
					-- the whole body goes down, not its middle only: a gap narrower than itself holds it
					if dropAt(W, ox, oy, z) and sweep(ox, oy, z, ox, oy, z - NG.CLIFF_DROP + 18) then return false end
				end

				return true
			end
		end
	end

	return false
end

local function isCliff(W, a)
	local dx, dy = a.x1 - a.x0, a.y1 - a.y0
	local out = NG.CLIFF_OUT
	-- the four edges: a point every 26 u (at least the two ends 6 u in and the middle), the outward point `out` past it
	local edges = {
		{a.x0, a.y0, a.x1, a.y0, 0, -1}, {a.x1, a.y0, a.x1, a.y1, 1, 0}, {a.x0, a.y1, a.x1, a.y1, 0, 1}, {a.x0, a.y0, a.x0, a.y1, -1, 0}
	}

	for _, e in ipairs(edges) do
		local len = (e[5] == 0) and dx or dy
		local n = math.max(2, math.ceil(len / 26))

		for i = 0, n do
			local t = i / n
			local x, y = e[1] + (e[3] - e[1]) * t, e[2] + (e[4] - e[2]) * t

			-- 6 u inside the corners
			if e[5] == 0 then x = math.Clamp(x, a.x0 + 6, a.x1 - 6) else y = math.Clamp(y, a.y0 + 6, a.y1 - 6) end

			local z = surface(a, x, y)

			if cliffAt(W, x - e[5] * 4, y - e[6] * 4, z, x + e[5] * out, y + e[6] * out) and not heldBack(W, a, x, y, e[5], e[6]) then
				return true
			end
		end
	end

	return false
end

local function isNoJump(W, a)
	if not W.headroom then return false end

	local cx, cy = (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2
	local pts = {{cx, cy}, {(a.x0 + cx) / 2, cy}, {(a.x1 + cx) / 2, cy}}

	for _, p in ipairs(pts) do
		local z = surface(a, p[1], p[2])
		-- an area is flat, its floor is not always: measured from under the floor there is no room at all. A slope too steep to be a floor (the foot of a bank) counts when it comes out over the area
		z = W.floor(p[1], p[2], z) or math.max(z, W.below(p[1], p[2], z + 20) or z)

		if W.headroom(p[1], p[2], z + 1, 200) >= NG.NOJUMP_HEADROOM then return false end
	end

	return true
end

-- The attribute mask of one area a = {x0, y0, x1, y1 (world units), zNW, zNE, zSE, zSW, precise (from NG.PreciseRect)}; opt.step (18). Returns the mask and the list of
-- the names set (for the build's report).
function NG.AreaAttributes(W, a, opt)
	local step = (opt and opt.step) or NG.DEFAULTS.step
	local mask = 0

	if a.precise then mask = bor(mask, NG.ATTR.PRECISE) end
	if isStairs(W, a, step) then mask = bor(mask, NG.ATTR.STAIRS) end
	if isCliff(W, a) then mask = bor(mask, NG.ATTR.CLIFF) end
	if isNoJump(W, a) then mask = bor(mask, NG.ATTR.NO_JUMP) end

	return mask
end

local BIT_X_PLUS, BIT_X_MINUS, BIT_Y_PLUS, BIT_Y_MINUS = 1, 2, 4, 8

-- A strip at most 3 cells wide whose two long sides are walls (the outward move of the cell refused) along at least 80 % of its length.
function NG.PreciseRect(G, R, i)
	local x0, y0, x1, y1 = R.x0[i], R.y0[i], R.x1[i], R.y1[i]
	local w, h = x1 - x0 + 1, y1 - y0 + 1
	local alongX

	if h <= 3 and w > h then alongX = true elseif w <= 3 and h > w then alongX = false elseif w <= 3 and h <= 3 then return false else return false end

	local len, walled = alongX and w or h, 0

	for k = 0, len - 1 do
		local cA, cB, bitA, bitB

		if alongX then
			cA, cB, bitA, bitB = cellOf(G, R.id, i, x0 + k, y0), cellOf(G, R.id, i, x0 + k, y1), BIT_Y_MINUS, BIT_Y_PLUS
		else
			cA, cB, bitA, bitB = cellOf(G, R.id, i, x0, y0 + k), cellOf(G, R.id, i, x1, y0 + k), BIT_X_MINUS, BIT_X_PLUS
		end

		if cA and cB and band(G.dirs[cA], bitA) == 0 and band(G.dirs[cB], bitB) == 0 then
			walled = walled + 1
		end
	end

	return walled >= 0.8 * len
end

return NG
