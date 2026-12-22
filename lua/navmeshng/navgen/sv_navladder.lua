-- THE LADDERS OF THE MAP (2026-12-22, ported from the soldier addon's ladder pass and extended to the brush ladders): this addon makes the engine's nav ladders (CNavLadder) itself, with no other addon.
-- Two kinds of ladder exist in a map: the entity func_useableladder (its line, and info_ladder_dismount where the player steps off), and the brush whose contents hold CONTENTS_LADDER (func_ladder and
-- the "invisible ladder" texture: vbsp leaves a brush, no entity; sv_navbsp.lua reads it from the .bsp).
-- A ladder is used twice in a build: BEFORE the areas, its two ends (the foot, the landing at the top) are seeds and a link of the generator (NG.LadderLinks), so a roof only a ladder reaches is meshed and
-- kept; AFTER, the nav ladder is created and joined both ways to the area at each end. A ladder with no area at one end is not made: no path could use it.
-- All the reading goes through the generator's world seam W (NG.TraceWorld; floor, below, fits, sweep), so the tests run it on made-up worlds.
--   NL.Find(W, opt) -> list, stats        the ladders of the map that a body can use: {kind, x, y (on the wall), nx, ny (from the wall to the climber), width, sx, sy (the line the climber follows), bottom = {x, y, z}, top = {x, y, z}}, floor points
--   NL.Make(list, opt) -> stats           the nav ladders, on the areas in memory: {made, same, unjoined, oneWay, ladders}; opt.have = ladders that are there already
--   NL.Create(top, bottom, width, normal) -> CNavLadder    joined to nothing
--   NL.Same(a, b)                         pure: the same ladder?
--   NL.Wanted()                           the switch navmeshng_navgen_ladders

NavMeshNG = NavMeshNG or {}

local NL = {}
NavMeshNG.NavLadder = NL

NavMeshNG.AddCvar("navmeshng_navgen_ladders", "1", "1 (default) = the mesh our generator builds gets the engine's nav ladders for the ladders of the map (func_useableladder entities and ladder brushes), joined to the areas at their foot and at their top, and the floor that only a ladder reaches is kept in the mesh; 0 = no ladder is made by this addon")

NL.STAND = 18 -- u: the climber's centre in front of a ladder brush
NL.FOOT_DROP = 64 -- a ladder may begin this high over the floor: a player reaches it with a jump
NL.MIN_RISE = 24 -- less than this between the two floors is a step, not a ladder
NL.DISMOUNT_REACH = 100 -- an info_ladder_dismount this near the top of the line is one of this ladder
NL.WALL_REACH = 80 -- the wall behind the line of a func_useableladder is looked for this far
NL.SAME = 48 -- two ladders this near (seen from above), over the same heights, are one
NL.AREA_REACH = 40 -- an end is joined to an area this near it (seen from above)
NL.AREA_Z = 30 -- and within this height

NL.STRAY = 200 -- the engine looks for the areas around the top of a new ladder this near it

local abs, max, min = math.abs, math.max, math.min

function NL.Wanted()
	return NavMeshNG.Cvar("navmeshng_navgen_ladders") == 1
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Candidates: {kind, x, y (the wall), sx, sy (the climber), nx, ny, z0, z1 (the ends of the ladder), width}

-- the nearest wall around the middle of a line: the direction from it to the climber and its distance (the order of the entity's local axes does not tell the side)
local function findWall(mid)
	local best, bestDist

	for _, d in ipairs({Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0)}) do
		local tr = util.TraceLine({start = mid, endpos = mid + d * NL.WALL_REACH, mask = MASK_SOLID_BRUSHONLY})

		if tr.Hit and not tr.StartSolid and (not bestDist or tr.Fraction * NL.WALL_REACH < bestDist) then
			best, bestDist = -d, tr.Fraction * NL.WALL_REACH
		end
	end

	return best, bestDist
end

local function cardinal(v)
	if abs(v.x) > abs(v.y) then return Vector(v.x > 0 and 1 or -1, 0, 0) end

	return Vector(0, v.y > 0 and 1 or -1, 0)
end

-- a func_useableladder: point0 and point1 are the ends of the line the climber's origin follows, local to the entity
function NL.FromEntity(ent)
	if not IsValid(ent) then return nil end

	local p0, p1 = ent:GetInternalVariable("point0"), ent:GetInternalVariable("point1")

	if not isvector(p0) or not isvector(p1) then return nil end

	local a, b = ent:LocalToWorld(p0), ent:LocalToWorld(p1)

	if a.z < b.z then a, b = b, a end

	local n, dist = findWall((a + b) / 2)

	if not n then n, dist = cardinal(ent:LocalToWorld(Vector(0, -1, 0)) - ent:GetPos()), NL.STAND end

	local mins, maxs = ent:OBBMins(), ent:OBBMaxs()

	return {kind = "entity", x = a.x - n.x * dist, y = a.y - n.y * dist, sx = a.x, sy = a.y, nx = n.x, ny = n.y, z0 = b.z, z1 = a.z, width = max(maxs.x - mins.x, 16)}
end

-- pure: the pieces of one ladder (boxes that touch, on the same face) become one box
function NL.MergeBoxes(boxes)
	local list = {}

	for i, b in ipairs(boxes) do list[i] = {unpack(b)} end

	local function touch(a, b)
		for k = 1, 3 do
			if a[k] > b[k + 3] + 4 or b[k] > a[k + 3] + 4 then return false end
		end

		-- the same thickness at the same place, along x or along y
		return (abs(a[1] - b[1]) <= 4 and abs(a[4] - b[4]) <= 4) or (abs(a[2] - b[2]) <= 4 and abs(a[5] - b[5]) <= 4)
	end

	local i = 1

	while i <= #list do
		local joined = false

		for j = #list, i + 1, -1 do
			if touch(list[i], list[j]) then
				for k = 1, 3 do
					list[i][k], list[i][k + 3] = min(list[i][k], list[j][k]), max(list[i][k + 3], list[j][k + 3])
				end

				table.remove(list, j)
				joined = true
			end
		end

		if not joined then i = i + 1 end
	end

	return list
end

-- pure: the sides of a ladder brush a climber may be on, the widest faces first (the ends of a flat brush are no side)
function NL.FromBox(b)
	local cx, cy = (b[1] + b[4]) / 2, (b[2] + b[5]) / 2
	local wx, wy = b[4] - b[1], b[5] - b[2]
	local list = {}

	local function add(nx, ny, x, y, width)
		if width * 2 >= max(wx, wy) then
			list[#list + 1] = {kind = "brush", x = x, y = y, sx = x + nx * NL.STAND, sy = y + ny * NL.STAND, nx = nx, ny = ny, z0 = b[3], z1 = b[6], width = max(width, 16), strict = true}
		end
	end

	local function alongX() add(0, -1, cx, b[2], wx) add(0, 1, cx, b[5], wx) end
	local function alongY() add(-1, 0, b[1], cy, wy) add(1, 0, b[4], cy, wy) end

	if wx >= wy then alongX() alongY() else alongY() alongX() end

	return list
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The two ends

local function stands(W, x, y, z)
	return W.fits(x, y, z) or (W.fitsLow ~= nil and W.fitsLow(x, y, z))
end

local function passes(W, ax, ay, az, bx, by, bz)
	return W.sweep(ax, ay, az, bx, by, bz) or (W.sweepLow ~= nil and W.sweepLow(ax, ay, az, bx, by, bz))
end

-- the floor under the climber, seen from the middle of the ladder (a brush may be sunk in the floor)
local function footOf(W, c)
	for d = 0, 20, 10 do
		local x, y = c.sx + c.nx * d, c.sy + c.ny * d
		local z, walkable = W.below(x, y, (c.z0 + c.z1) / 2)

		if z and walkable and z >= c.z0 - NL.FOOT_DROP and stands(W, x, y, z) then return {x, y, z} end
	end
end

-- where the climber steps off: a dismount of the map beyond the wall, another one, then the floor behind the wall, beside the ladder, behind the climber (a hatch)
local function landingOf(W, c, foot, dismounts)
	local function land(x, y)
		local z = W.floor(x, y, c.z1 + 4)

		if not z or z - foot[3] < NL.MIN_RISE or not stands(W, x, y, z) then return nil end

		-- the way over: level with that floor, or over the end of the ladder that goes on above it
		if passes(W, c.sx, c.sy, z, x, y, z) or (c.z1 > z and passes(W, c.sx, c.sy, c.z1, x, y, c.z1)) then return {x, y, z} end
	end

	local near = {}

	for _, p in ipairs(dismounts or {}) do
		local d = ((p[1] - c.sx) ^ 2 + (p[2] - c.sy) ^ 2 + (p[3] - c.z1) ^ 2) ^ 0.5
		local beyond = (p[1] - c.x) * c.nx + (p[2] - c.y) * c.ny < 0

		if d < NL.DISMOUNT_REACH then near[#near + 1] = {p, d + (beyond and 0 or NL.DISMOUNT_REACH)} end
	end

	table.sort(near, function(a, b) return a[2] < b[2] end)

	for _, e in ipairs(near) do
		local p = land(e[1][1], e[1][2])

		if p then return p end
	end

	-- behind the wall, then between the wall and the climber (a ledge that comes out of it, 20 u or more from him: nearer, it is the edge of a thin fence)
	local gap = (c.sx - c.x) * c.nx + (c.sy - c.y) * c.ny

	for _, d in ipairs({20, 30, 40, 50, 60, 70, 80, 90, 100, 10, 0, -10, -20, -30, -40, -50, -60}) do
		if d > 0 or gap + d >= 20 then
			local p = land(c.x - c.nx * d, c.y - c.ny * d)

			if p then return p end
		end
	end

	for _, d in ipairs({c.width / 2 + 20, c.width / 2 + 44}) do
		for s = -1, 1, 2 do
			local p = land(c.sx - c.ny * d * s, c.sy + c.nx * d * s)

			if p then return p end
		end
	end

	for d = 20, 100, 10 do
		local p = land(c.sx + c.nx * d, c.sy + c.ny * d)

		if p then return p end
	end
end

-- the ladder of a candidate, or nil and why
function NL.Ends(W, c, dismounts)
	local foot = footOf(W, c)

	if not foot then return nil, "no floor at the foot" end

	local top = landingOf(W, c, foot, dismounts)

	if not top then return nil, "no floor at the top" end

	-- a brush does not say which side is climbed: the one where a body goes up
	if c.strict and not passes(W, c.sx, c.sy, foot[3], c.sx, c.sy, top[3]) then return nil, "no room to climb" end

	return {kind = c.kind, x = c.x, y = c.y, nx = c.nx, ny = c.ny, width = c.width, sx = c.sx, sy = c.sy, bottom = foot, top = top}
end

-- pure: near seen from above, over the same heights (half of the shorter one), facing the same way
function NL.Same(a, b, anySide)
	if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 > NL.SAME ^ 2 then return false end
	if not anySide and a.nx * b.nx + a.ny * b.ny < 0.5 then return false end

	local a0, a1, b0, b1 = a.bottom[3], a.top[3], b.bottom[3], b.top[3]

	return min(a1, b1) - max(a0, b0) >= min(a1 - a0, b1 - b0) / 2
end

-- the ladders of the loaded map. opt.entities (candidates), opt.boxes, opt.dismounts ({x, y, z}) replace the map's (tests); opt.yield hands the frame back
function NL.Find(W, opt)
	opt = opt or {}
	local entities, boxes, dismounts = opt.entities, opt.boxes, opt.dismounts

	if not entities then
		entities = {}

		for _, e in ipairs(ents.FindByClass("func_useableladder")) do entities[#entities + 1] = NL.FromEntity(e) end
	end

	if not dismounts then
		dismounts = {}

		for _, e in ipairs(ents.FindByClass("info_ladder_dismount")) do
			local p = e:GetPos()
			dismounts[#dismounts + 1] = {p.x, p.y, p.z}
		end
	end

	local list, st = {}, {entities = #entities, brushes = 0, usable = 0, same = 0, refused = 0, why = {}}

	if not boxes then
		local NB = NavMeshNG.Require("NavBsp")
		boxes, st.bspError = NB.MapLadders(opt)
		boxes = boxes or {}
	end

	boxes = NL.MergeBoxes(boxes)
	st.brushes = #boxes

	local function refuse(x, y, z, why)
		st.refused = st.refused + 1
		st.why[#st.why + 1] = string.format("%d %d %d: %s", x, y, z, why)
	end

	for _, c in ipairs(entities) do
		local l, why = NL.Ends(W, c, dismounts)

		if l then list[#list + 1] = l else refuse(c.sx, c.sy, c.z0, why) end
		if opt.yield then opt.yield() end
	end

	local fromEntities = #list

	for _, b in ipairs(boxes) do
		local l, why

		for _, c in ipairs(NL.FromBox(b)) do
			local w
			l, w = NL.Ends(W, c)
			why = why or w

			if l then break end
		end

		local same = false

		for i = 1, l and #list or 0 do
			if NL.Same(l, list[i], i <= fromEntities) then same = true break end
		end

		if same then
			st.same = st.same + 1
		elseif l then
			list[#list + 1] = l
		else
			refuse(b[1], b[2], b[3], why)
		end

		if opt.yield then opt.yield() end
	end

	st.usable = #list

	return list, st
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The engine's ladders

local ENDS = {"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}

-- navmesh.CreateNavLadder joins the ladder by itself to the nearest area, however far (measured on gm_construct: 3 600 u away, on another floor): those joins are taken off
function NL.Create(top, bottom, width, normal)
	local lad = navmesh.CreateNavLadder(top, bottom, width, normal, 0)

	if not lad then return nil end

	for _, get in ipairs(ENDS) do
		local a = lad[get](lad)

		if IsValid(a) then
			a:Disconnect(lad)
			lad:Disconnect(a)
		end
	end

	-- and the areas it filed the ladder in, then took out of the ladder's own slots
	for _, p in ipairs({top, bottom}) do
		for _, a in ipairs(navmesh.FindInBox(p - Vector(NL.STRAY, NL.STRAY, NL.STRAY), p + Vector(NL.STRAY, NL.STRAY, NL.STRAY))) do
			for _, l in ipairs(a:GetLadders()) do
				if l:GetID() == lad:GetID() then a:Disconnect(lad) end
			end
		end
	end

	return lad
end

-- the area whose floor is at the point p, or nil
local function areaAt(p)
	local at = Vector(p[1], p[2], p[3])
	local reach = Vector(NL.AREA_REACH, NL.AREA_REACH, NL.AREA_Z)
	local best, bestD

	for _, a in ipairs(navmesh.FindInBox(at - reach, at + reach)) do
		local c = a:GetClosestPointOnArea(at)
		local flat, d = c:Distance2D(at), c:DistToSqr(at)

		if flat <= NL.AREA_REACH and abs(c.z - at.z) <= NL.AREA_Z and (not bestD or d < bestD) then best, bestD = a, d end
	end

	return best
end

local function has(list, lad)
	for _, l in ipairs(list or {}) do
		if l:GetID() == lad:GetID() then return true end
	end

	return false
end

function NL.Make(list, opt)
	local st = {made = 0, same = 0, unjoined = 0, oneWay = 0, ladders = {}}
	local have = {}

	for i, h in ipairs(opt and opt.have or {}) do have[i] = h end

	for _, l in ipairs(list) do
		local same = false

		for _, h in ipairs(have) do same = same or NL.Same(l, h) end

		local low, high

		if not same then low, high = areaAt(l.bottom), areaAt(l.top) end

		if same then
			st.same = st.same + 1
		elseif not low or not high or low == high then
			st.unjoined = st.unjoined + 1
		else
			local lad = NL.Create(Vector(l.x, l.y, l.top[3]), Vector(l.x, l.y, l.bottom[3]), l.width, Vector(l.nx, l.ny, 0))

			if lad then
				lad:SetBottomArea(low)
				lad:SetTopForwardArea(high) -- the slot every path search follows, wherever the floor is around the top
				low:ConnectTo(lad)
				high:ConnectTo(lad)
				-- the engine files a ladder under "up" or "down" of an area by the height of the area's CENTRE: on a long slope that can be the wrong list
				if not (has(low:GetLaddersAtSide(0), lad) and has(high:GetLaddersAtSide(1), lad)) then st.oneWay = st.oneWay + 1 end

				NavMeshNG.Bridge.LadderLanding(lad:GetID(), Vector(l.top[1], l.top[2], l.top[3]))
				st.made = st.made + 1
				st.ladders[st.made] = lad
				have[#have + 1] = l
			end
		end

		if opt and opt.yield then opt.yield() end
	end

	return st
end

return NL
