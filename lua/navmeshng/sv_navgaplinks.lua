-- THE UPWARD LINKS OF A STAIR FLIGHT THE ENGINE MESH LACKS (agent fstairs1620, 2026-11-29; flab's lab: "the landing of the 16 x 20 flight is NEVER reached").
--
-- WHAT THE PLAYER SEES. On a map whose stairs have 16 u risers and 20 u treads (the lab map grylab_stairs, and the kind real maps have) a soldier below the flight cannot climb it:
-- the walk is refused ("no path to the goal"), he stays on the floor or goes round for a way that does not exist, while a soldier on the landing comes down without trouble.
--
-- MEASURED (lab map grylab_stairs, engine mesh, 2026-11-29). The flight is made of 5 areas that the engine's generator laid every 25 u (its sampling step): 19 floor, 27 (x 50..100, z 0..32),
-- 54 (x 125..200, z 64..112), 82 (x 225..250, z 144..160), 21 landing. The areas are 25 u APART (the generator skips the treads between its samples) and the ground from one to the next
-- climbs 32 u = TWO risers of 16 u. The generator links a climb only up to its step (18 u) and a drop up to its jump height, so 54 > 27 and 82 > 54 exist and 27 > 54 and 54 > 82 do
-- not (CNavArea:GetIncomingConnections of 27 and 54 name 54 and 82). Path:Compute therefore finds no way up, MoveTo answers "no path to the goal" in 0.3 s (stairs_climb_job: reached 0 of 2).
-- It is NOT the soldier (his StepHeight is 20 u, the riser is 16) and NOT sv_pathstairs.lua (that judge refuses nothing here: there is no plan to judge): the MESH has the link one way.
-- The repair of sv_navrepair.lua (NM-18) did not see it either: it links areas that TOUCH (within 2 u), these are 25 u apart.
-- SECOND FINDING (same day): a plain ConnectTo 27 > 54 is not enough. The engine's path then has a CLIMB_UP segment (type 2: the height change at the link is 32 u, over the step) and a
-- NextBot does not climb by itself: the follower waits for a jump that the soldier's hop rule (NavFlags) forbids on a STAIRS area (NATTR-2: no hop on a stair): "stuck at 100 323 48" after
-- 15 s (stairs_climb_job, 0 of 2). So the gap is FILLED with a BRIDGE AREA (navmesh.CreateNavArea, in memory) that joins the two seams at their own heights: 27 > bridge and bridge > 54
-- are flat links (type 0), the soldier walks the real steps under it (StepHeight 20 > riser 16) as he does a flight of 8 u risers.
--
-- THE RULE (pure parts testable without the game; Research read: staircase rows and (the riser rule), the
-- header of sv_pathstairs.lua (the ground judge, STAIR_STEP 20), sv_navrepair.lua (the pass pattern, in memory only)):
--   a ONE-WAY link A > B (B has no link back to A) between two areas at most GAP (40 u) apart, whose two ends are more than a step apart in height (18 u: what the engine
--   would have linked otherwise) and at most MAX_CLIMB (64 u), gets the link B > A when
--     * the GROUND sampled every SAMPLE (6 u) along the segment from the end of B to the end of A is continuous: no hole, no change over STEP (20 u: the soldier's StepHeight)
--       between two samples (a ledge or the flank of a flight, where the ground falls at once, is NOT a stair and is left one way);
--     * that ground is the areas' own: at each end within STEP of the area's height (an upper area that hangs over the low floor is a ledge, and its gap is all flat ground);
--     * the body's sweep (the repair's own walk: a wall, a locked door, a pane, a breakable) passes between every two samples, at the height of the higher one;
--     * neither area is blocked, underwater or NAV_MESH_AVOID;
--     * the gap is a clean strip: the areas are apart on ONE axis (at least MIN_GAP 4 u) and overlap on the other by at least MIN_WIDTH (26 u, the body): a corner or a narrow
--       overlap is left alone.
--   The BRIDGE is the strip between the two facing edges, at the height of each edge. Nothing is written to maps/: sv_navrepair.lua creates the bridge in memory (CNavArea made by
--   navmesh.CreateNavArea, its corners set one by one, the STAIRS attribute of its neighbours) in the same pass as its own links and joins it both ways to both areas; the links are
--   recorded with class "stairs", navmeshng_navrepair_undo takes the links back and removes the bridge areas.
--
--   NG.Enabled() -> bool                               the convar navmeshng_navrepair_stairgap
--   NG.Judge(floors) -> ok, why                        pure: ground heights every sample along a walk (false = no ground): continuous and every change <= STEP
--   NG.Ends(A, B) -> ax, ay, bx, by, gap, width        pure: where the walk from A to B starts and ends, the distance between the footprints, the width of their overlap
--   NG.Bridge(B, A) -> spec | nil, why                  pure: the strip between the facing edges of B and A: {x0, y0, x1, y1, zNW, zNE, zSE, zSW}; why = "corner" | "narrow" | "seam"
--   NG.Plan(areas, opt) -> {links, pairs, refused}      pure given opt.ground(x, y, top, bottom) -> z | false, opt.walk(ax, ay, az, bx, by, bz) -> nil | reason, opt.planned (set "a:b"
--                                                      of the links already planned), opt.skip(idB, idA) -> bool (a bridge exists already), opt.yield(); links as NR.Plan's:
--                                                      {a, b, ida, idb, class = "stairs", dz, width, x, y, z, bridge = spec} (a > b)
--   NG.State.Ground(x, y, top, bottom) -> z | false     the world's floor under (x, y): a line trace of the brushes, down from top to bottom (test seam)

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navrepair_stairgap", "1", "fstairs1620, a bug fix (lab map grylab_stairs: a flight of 16 u risers was linked DOWN only by the engine generator, its landing was unreachable): the runtime repair of the map's own navmesh also adds the link UP between two areas up to 40 u apart that the engine linked one way only, when the ground between them is continuous (no change over 20 u, no hole) and the body walks it (in memory only, navmeshng_navrepair_undo takes it back; needs navmeshng_navrepair 1). 0 = never")

local NG = NavMeshNG.NavGapLinks or {}
NavMeshNG.NavGapLinks = NG

NG.GAP = 40 -- u: the footprints of the two areas are at most this far apart (the engine samples every 25 u: one skipped sample = 25 u, 40 leaves room for a diagonal)
NG.MIN_DZ = 18 -- u: a pair whose ends are at most this far apart in height is the engine's own to link (what the repair of sv_navrepair.lua decides)
NG.MAX_CLIMB = 64 -- u: the engine's JumpCrouchHeight; a higher pair is a ledge, not a flight
NG.STEP = 20 -- u: the largest change of ground between two samples (the soldier's StepHeight, measured: loco:GetStepHeight() = 20)
NG.SAMPLE = 6 -- u between two samples of the ground (a tread is 12 u deep or more: two samples a riser)
NG.LIFT = 24 -- u: the ground trace starts this high over the higher end (a step up is ground, not a wall)
NG.DEEP = 48 -- u: and ends this far under the lower end
NG.AVOID = 128 -- NAV_MESH_AVOID
NG.STAIRS = 4096 -- NAV_MESH_STAIRS
NG.MIN_GAP = 4 -- u: under this the areas touch: the engine's own business (a climb over a seam is a hop the walker may not make on a stair)
NG.MIN_WIDTH = 26 -- u: the overlap of the two footprints must hold the body
NG.State = {}

local abs, max, min, sqrt, ceil = math.abs, math.max, math.min, math.sqrt, math.ceil

function NG.Enabled()
	return (NavMeshNG.Cvar("navmeshng_navrepair_stairgap") or 0) > 0 and NavMeshNG.Require("NavLint") ~= nil -- NAVSPLIT1: the lint is in the addon navmeshng (nav/)
end

-- PURE. floors: the ground height at every sample of a walk (false = no ground). ok, why ("hole" | "step")
function NG.Judge(floors)
	local prev

	for i = 1, #floors do
		local f = floors[i]

		if f == false or f == nil then return false, "hole" end

		if prev and abs(f - prev) > NG.STEP then return false, "step" end

		prev = f
	end

	return true
end

-- the distance between two intervals on an axis (0 when they overlap) and the point the walk uses on each: the middle of the overlap, or the edge that faces the other area
local function axis(a0, a1, b0, b1)
	local lo, hi = max(a0, b0), min(a1, b1)

	if hi > lo then
		local m = (lo + hi) / 2

		return 0, m, m, hi - lo
	end

	if a1 <= b0 then return b0 - a1, a1, b0, 0 end

	return a0 - b1, a0, b1, 0
end

-- PURE. The walk from area A to area B: (ax, ay) in A, (bx, by) in B, the distance between the footprints and the width of their overlap (0 when they only meet in a corner)
function NG.Ends(A, B)
	local gx, ax, bx, wx = axis(A.x0, A.x1, B.x0, B.x1)
	local gy, ay, by, wy = axis(A.y0, A.y1, B.y0, B.y1)
	local width = gx > 0 and wy or (gy > 0 and wx or max(wx, wy))

	return ax, ay, bx, by, sqrt(gx * gx + gy * gy), width
end

local function zAt(A, x, y)
	return NavMeshNG.Require("NavLint").ZAt(A, x, y)
end

local ground = {start = Vector(), endpos = Vector(), mask = MASK_NPCSOLID_BRUSHONLY, output = {}}

NG.State.Ground = function(x, y, top, bottom)
	ground.start:SetUnpacked(x, y, top)
	ground.endpos:SetUnpacked(x, y, bottom)

	local tr = util.TraceLine(ground)

	if tr.StartSolid or not tr.Hit then return false end

	return tr.HitPos.z
end

-- PURE. The strip between the facing edges of B and A (areas of NR.Read): the footprints are apart on one axis and overlap on the other.
function NG.Bridge(B, A)
	local gx, bx, ax, wx = axis(B.x0, B.x1, A.x0, A.x1)
	local gy, by, ay, wy = axis(B.y0, B.y1, A.y0, A.y1)

	if gx > 0 and gy > 0 then return nil, "corner" end

	if max(gx, gy) < NG.MIN_GAP then return nil, "seam" end

	if gx > 0 then
		if wy < NG.MIN_WIDTH then return nil, "narrow" end

		local ylo, yhi = max(B.y0, A.y0), min(B.y1, A.y1)
		local bn, bs = zAt(B, bx, ylo), zAt(B, bx, yhi)
		local an, as = zAt(A, ax, ylo), zAt(A, ax, yhi)

		if bx < ax then return {x0 = bx, x1 = ax, y0 = ylo, y1 = yhi, zNW = bn, zSW = bs, zNE = an, zSE = as} end

		return {x0 = ax, x1 = bx, y0 = ylo, y1 = yhi, zNW = an, zSW = as, zNE = bn, zSE = bs}
	end

	if wx < NG.MIN_WIDTH then return nil, "narrow" end

	local xlo, xhi = max(B.x0, A.x0), min(B.x1, A.x1)
	local bw, be = zAt(B, xlo, by), zAt(B, xhi, by)
	local aw, ae = zAt(A, xlo, ay), zAt(A, xhi, ay)

	if by < ay then return {x0 = xlo, x1 = xhi, y0 = by, y1 = ay, zNW = bw, zNE = be, zSW = aw, zSE = ae} end

	return {x0 = xlo, x1 = xhi, y0 = ay, y1 = by, zNW = aw, zNE = ae, zSW = bw, zSE = be}
end

-- the world (test seams): the strip as a navigation area, in memory; nil when the engine refuses it
NG.State.CreateArea = function(spec, attr)
	local a = navmesh.CreateNavArea(Vector(spec.x0, spec.y0, spec.zNW), Vector(spec.x1, spec.y1, spec.zSE))

	if not IsValid(a) then return nil end

	a:SetCorner(0, Vector(spec.x0, spec.y0, spec.zNW))
	a:SetCorner(1, Vector(spec.x1, spec.y0, spec.zNE))
	a:SetCorner(2, Vector(spec.x1, spec.y1, spec.zSE))
	a:SetCorner(3, Vector(spec.x0, spec.y1, spec.zSW))

	if attr and attr ~= 0 and a.SetAttributes then a:SetAttributes(attr) end

	return a
end

NG.State.RemoveArea = function(area)
	if IsValid(area) then area:Remove() end
end

local noop = function() end

-- the reason the walk A > B is refused, nil when it is walkable. Samples the ground along the segment, then sweeps the body between two samples.
local function judge(A, B, opt)
	local ax, ay, bx, by, gap = NG.Ends(A, B)

	if gap > NG.GAP then return "gap" end

	local za, zb = zAt(A, ax, ay), zAt(B, bx, by)
	local dz = abs(zb - za)

	if dz <= NG.MIN_DZ then return "level" end -- the engine's own pair

	if dz > NG.MAX_CLIMB then return "height" end

	local len = sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
	local n = max(1, ceil(len / NG.SAMPLE))
	local top, bottom = max(za, zb) + NG.LIFT, min(za, zb) - NG.DEEP
	local xs, ys, zs = {}, {}, {}
	local groundOf = opt.ground or NG.State.Ground

	for k = 0, n do
		local t = k / n
		xs[k + 1], ys[k + 1] = ax + (bx - ax) * t, ay + (by - ay) * t
		zs[k + 1] = groundOf(xs[k + 1], ys[k + 1], top, bottom)
	end

	-- the two ends are the mesh's own height: the ground there must be within a step of it (else the area floats over nothing, the repair's "nofloor")
	local ok = NG.Judge(zs)

	if not ok or abs(zs[1] - za) > NG.STEP or abs(zs[n + 1] - zb) > NG.STEP then return "ground" end

	if opt.walk then
		for k = 1, n do
			local z = max(zs[k], zs[k + 1])
			local why = opt.walk(xs[k], ys[k], z, xs[k + 1], ys[k + 1], z)

			if why then return why end
		end
	end

	local bridge, whyBridge = NG.Bridge(A, B)

	if not bridge then return whyBridge end

	return nil, dz, (ax + bx) / 2, (ay + by) / 2, (za + zb) / 2, bridge
end

-- Plan: the links that the pairs of one-way links get. areas: the lint areas (NR.Read: id, x0, y0, x1, y1, zNW, zNE, zSE, zSW, attr, to {[index] = true}, blocked, water).
function NG.Plan(areas, opt)
	opt = opt or {}

	local yield = opt.yield or noop
	local planned = opt.planned or {}
	local plan = {links = {}, pairs = 0, refused = {}}
	local checked = 0

	for i = 1, #areas do
		local A = areas[i]
		local list = {}

		for j in pairs(A.to or {}) do list[#list + 1] = j end

		table.sort(list)

		for _, j in ipairs(list) do
			local B = areas[j]

			-- A > B exists, B > A does not: the missing link is B > A
			if B and not (B.to and B.to[i]) and not planned[j .. ":" .. i] and not (opt.skip and opt.skip(B.id, A.id)) then
				checked = checked + 1

				if checked % 8 == 0 then yield() end

				local why, dz, x, y, z, bridge

				if A.blocked or B.blocked or A.water or B.water then
					why = "blocked"
				elseif bit.band(A.attr or 0, NG.AVOID) ~= 0 or bit.band(B.attr or 0, NG.AVOID) ~= 0 then
					why = "avoid"
				else
					-- the walk goes from B up (or down) to A
					local err, d, mx, my, mz, br = judge(B, A, opt)
					why, dz, x, y, z, bridge = err, d, mx, my, mz, br
				end

				if why then
					if string.sub(why, 1, 7) == "entity:" then why = "entity" end

					-- "level" is not a refusal: the pair is the engine's / the repair's own
					if why ~= "level" then plan.refused[why] = (plan.refused[why] or 0) + 1 end
				else
					local _, _, _, _, _, width = NG.Ends(B, A)

					plan.pairs = plan.pairs + 1
					plan.links[#plan.links + 1] = {a = j, b = i, ida = B.id, idb = A.id, class = "stairs", dz = dz, width = width, x = x, y = y, z = z, bridge = bridge}
				end
			end
		end
	end

	return plan
end
