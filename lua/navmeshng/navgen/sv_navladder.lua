-- THE LADDERS OF THE MAP (2026-12-22, ported from the soldier addon's ladder pass and extended to the brush ladders): this addon makes the engine's nav ladders (CNavLadder) itself, with no other addon.
-- Two kinds of ladder exist in a map: the entity func_useableladder (its line, and info_ladder_dismount where the player steps off), and the brush whose contents hold CONTENTS_LADDER (func_ladder and
-- the "invisible ladder" texture: vbsp leaves a brush, no entity; sv_navbsp.lua reads it from the .bsp).
-- A ladder is used twice in a build: BEFORE the areas, its two ends (the foot, the landing at the top) are seeds and a link of the generator (NG.LadderLinks), so a roof only a ladder reaches is meshed and
-- kept; AFTER, the nav ladder is created and joined both ways to the area at each end. A ladder with no area at one end is not made: no path could use it.
-- All the reading goes through the generator's world seam W (NG.TraceWorld; floor, below, fits, sweep), so the tests run it on made-up worlds.
--   NL.Find(W, opt) -> list, stats        the ladders of the map that a body can use: {kind, x, y (on the wall), nx, ny (from the wall to the climber), width, sx, sy (the line the climber follows), bottom = {x, y, z}, top = {x, y, z}}, floor points;
--                                         an inclined one: x, y, sx, sy are those of its upper end, bx, by its wall at the lower end
--   NL.Make(list, opt) -> stats           the nav ladders, on the areas in memory: {made, same, unjoined, oneWay, ladders}; opt.have = ladders that are there already
--   NL.Create(top, bottom, width, normal) -> CNavLadder    joined to nothing
--   NL.Join(ladder, low, high)            joins it both ways to its two areas (either may be nil)
--   NL.AreaAt(x, y, z) -> CNavArea | nil  the area an end is joined to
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
NL.DISMOUNT_EDGE = 16 -- half a player: one whose centre is this far past the edge of a floor rests on that floor
NL.DISMOUNT_DROP = 48 -- a floor farther than this under a dismount comes after the floors behind and beside the ladder
NL.WALL_REACH = 80 -- the wall behind the line of a func_useableladder is looked for this far
NL.WALL_FAR = 48 -- a wall farther than this from the line is not what the ladder hangs on: it stands free
NL.CORNER = 12 -- in a corner the ladder may hang on a wall this much farther than the nearest one
NL.SAME = 48 -- two ladders this near (seen from above), side by side by less than their width, over the same heights, are one
NL.LINE = 32 -- a ladder brush this near the line of a func_useableladder is that ladder, whatever side is climbed
NL.AREA_REACH = 40 -- an end is joined to an area this near it (seen from above)
NL.AREA_Z = 30 -- and within this height

NL.STRAY = 200 -- the engine looks for the areas around the top of a new ladder this near it

local abs, max, min = math.abs, math.max, math.min

function NL.Wanted()
	return NavMeshNG.Cvar("navmeshng_navgen_ladders") == 1
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Candidates: {kind, x, y (the wall), sx, sy (the climber), nx, ny, z0, z1 (the ends of the ladder), width}; an inclined one: bx, by (the wall) and fx, fy (the climber) at its lower end;
-- sides = {{nx, ny, x, y, bx, by}...}: the walls it may hang on, the nearest first; free: it hangs on none, its side is a guess until its landing is known

-- the walls around the middle of the line a (top) -> b (the order of the entity's local axes does not tell the side): {n (from the wall to the climber), dist, near}, the nearest first.
-- near: the least distance at any height: the wall may come forward lower down, and the engine cuts a nav ladder where it is in a solid
local function findWalls(a, b)
	local list = {}

	for _, d in ipairs({Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0)}) do
		local function distAt(t)
			local p = b + (a - b) * t
			local tr = util.TraceLine({start = p, endpos = p + d * NL.WALL_REACH, mask = MASK_SOLID_BRUSHONLY})

			return tr.Hit and not tr.StartSolid and tr.Fraction * NL.WALL_REACH or nil
		end

		local dist = distAt(0.5)

		if dist then
			local wall = {n = -d, dist = dist, near = dist}

			for _, t in ipairs({0.05, 0.2, 0.35, 0.65, 0.8, 0.95}) do wall.near = min(wall.near, distAt(t) or dist) end

			list[#list + 1] = wall
		end
	end

	table.sort(list, function(u, v) return u.dist < v.dist end)

	return list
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

	local walls = findWalls(a, b)

	local free = not walls[1] or walls[1].near > NL.WALL_FAR

	if not walls[1] then walls[1] = {n = cardinal(ent:LocalToWorld(Vector(0, -1, 0)) - ent:GetPos()), dist = NL.STAND, near = NL.STAND} end

	local sides = {}

	for _, w in ipairs(walls) do
		if w.dist <= walls[1].dist + NL.CORNER then
			local n, d = w.n, free and NL.STAND or w.near - 1
			sides[#sides + 1] = {nx = n.x, ny = n.y, x = a.x - n.x * d, y = a.y - n.y * d, bx = b.x - n.x * d, by = b.y - n.y * d}
		end
	end

	local s, mins, maxs = sides[1], ent:OBBMins(), ent:OBBMaxs()

	return {kind = "entity", x = s.x, y = s.y, bx = s.bx, by = s.by, sx = a.x, sy = a.y, fx = b.x, fy = b.y, nx = s.nx, ny = s.ny, z0 = b.z, z1 = a.z, width = max(maxs.x - mins.x - abs(a.x - b.x), 16), sides = sides, free = free}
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
		local x, y = (c.fx or c.sx) + c.nx * d, (c.fy or c.sy) + c.ny * d
		local z, walkable = W.below(x, y, (c.z0 + c.z1) / 2)

		if z and walkable and z >= c.z0 - NL.FOOT_DROP and stands(W, x, y, z) then return {x, y, z} end
	end
end

-- where the climber steps off: a dismount of the map beyond the wall, another one, then the floor behind the wall, beside the ladder, behind the climber (a hatch), what a body at a dismount rests on
local function landingOf(W, c, foot, dismounts)
	local function land(x, y, zHint, carried)
		local z = W.floor(x, y, zHint or c.z1 + 4)

		if not z or z - foot[3] < NL.MIN_RISE or not stands(W, x, y, z) then return nil end

		-- the way over: level with that floor, or over the end of the ladder that goes on above it
		if carried or passes(W, c.sx, c.sy, z, x, y, z) or (c.z1 > z and passes(W, c.sx, c.sy, c.z1, x, y, c.z1)) then return {x, y, z} end
	end

	local near = {}

	for _, p in ipairs(dismounts or {}) do
		local d = ((p[1] - c.sx) ^ 2 + (p[2] - c.sy) ^ 2 + (p[3] - c.z1) ^ 2) ^ 0.5
		local beyond = (p[1] - c.x) * c.nx + (p[2] - c.y) * c.ny < 0

		-- the height counts twice: a dismount part of the way up is not the top
		if d < NL.DISMOUNT_REACH then near[#near + 1] = {p, d + abs(p[3] - c.z1) + (beyond and 0 or NL.DISMOUNT_REACH)} end
	end

	table.sort(near, function(a, b) return a[2] < b[2] end)

	for _, e in ipairs(near) do
		local p = land(e[1][1], e[1][2], e[1][3]) or land(e[1][1], e[1][2]) -- it may be over or under the end of the line

		-- a floor far under the dismount is not where the game puts the player: the body rests on the rim over it (gm_fork, -14848 9312: a ledge 64 u under)
		if p and p[3] >= e[1][3] - NL.DISMOUNT_DROP then return p end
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

	-- the floor a body at the dismount rests on: the highest under it, a step less at most. The dismount may be over or under the end of the line, its centre past the edge of a small ledge
	local function rest(p, carried)
		local points, high = {}, nil

		for _, r in ipairs({0, NL.DISMOUNT_EDGE / 2, NL.DISMOUNT_EDGE}) do
			for a = 0, r > 0 and 7 or 0 do
				local dx, dy = math.Round(math.cos(a * math.pi / 4)) * r, math.Round(math.sin(a * math.pi / 4)) * r
				local z = W.floor(p[1] + dx, p[2] + dy, p[3])

				if z then
					points[#points + 1] = {p[1] + dx, p[2] + dy, z}
					high = max(high or z, z)
				end
			end
		end

		for _, q in ipairs(points) do
			local l = q[3] >= high - 18 and land(q[1], q[2], q[3], carried)

			if l then return l end
		end
	end

	-- last, a place that only the game goes to: it moves a player to a dismount without collision, over the rail or the end of the ladder's own model (gm_adit, 4123 -3624 8)
	for _, carried in ipairs({false, true}) do
		for _, e in ipairs(near) do
			local p = rest(e[1], carried)

			if p then return p end
		end
	end
end

local function endsOf(W, c, dismounts)
	local foot = footOf(W, c)

	if not foot then return nil, "no floor at the foot" end

	local top = landingOf(W, c, foot, dismounts)

	if not top then return nil, "no floor at the top" end

	-- a brush does not say which side is climbed: the one where a body goes up
	if c.strict and not passes(W, c.sx, c.sy, foot[3], c.sx, c.sy, top[3]) then return nil, "no room to climb" end

	return {kind = c.kind, x = c.x, y = c.y, bx = c.bx, by = c.by, nx = c.nx, ny = c.ny, width = c.width, sx = c.sx, sy = c.sy, bottom = foot, top = top}
end

-- the ladder of a candidate, or nil and why. One that stands free faces away from its landing. In a corner: the wall the landing is behind (of two, the one whose landing is nearer the height of the upper end), else the nearest one
function NL.Ends(W, c, dismounts)
	if c.free then
		local l, w = endsOf(W, c, dismounts)

		if l then
			local n = cardinal(Vector(c.sx - l.top[1], c.sy - l.top[2], 0))
			l.nx, l.ny, l.x, l.y, l.bx, l.by = n.x, n.y, c.sx - n.x * NL.STAND, c.sy - n.y * NL.STAND, c.fx - n.x * NL.STAND, c.fy - n.y * NL.STAND
		end

		return l, w
	end

	if not c.sides or #c.sides < 2 then return endsOf(W, c, dismounts) end

	local first, best, bestDz, why

	for _, s in ipairs(c.sides) do
		local l, w = endsOf(W, setmetatable(s, {__index = c}), dismounts)
		why = why or w
		first = first or l

		if l and (l.top[1] - l.x) * l.nx + (l.top[2] - l.y) * l.ny < 0 then
			local dz = abs(l.top[3] - c.z1)

			if not best or dz < bestDz then best, bestDz = l, dz end
		end
	end

	return best or first, why
end

-- over the same heights (half of the shorter one)
local function level(a, b)
	local a0, a1, b0, b1 = a.bottom[3], a.top[3], b.bottom[3], b.top[3]

	return min(a1, b1) - max(a0, b0) >= min(a1 - a0, b1 - b0) / 2
end

-- pure: near seen from above, not side by side, over the same heights, facing the same way
function NL.Same(a, b)
	local dx, dy = a.x - b.x, a.y - b.y

	if dx ^ 2 + dy ^ 2 > NL.SAME ^ 2 or a.nx * b.nx + a.ny * b.ny < 0.5 then return false end

	return abs(dx * a.ny - dy * a.nx) < ((a.width or 32) + (b.width or 32)) / 2 and level(a, b)
end

-- pure: is the ladder l of the brush box b the func_useableladder e: its line runs in front of that brush
local function onLine(b, l, e)
	local dx, dy = max(b[1] - e.sx, e.sx - b[4], 0), max(b[2] - e.sy, e.sy - b[5], 0)

	return dx ^ 2 + dy ^ 2 <= NL.LINE ^ 2 and level(l, e)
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
			if NL.Same(l, list[i]) or i <= fromEntities and onLine(b, l, list[i]) then same = true break end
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
local function createAlone(top, bottom, width, normal)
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

-- The engine moves each end to the first height where 32 u are free in front of the ladder. On the very face of a ladder brush none is (the line starts in the brush): the nav ladder had no height at all
-- (measured on gm_construct: 0 u of 80; whole at 0.03 u from the face). A ladder that is cut is made again 1 u out of the wall.
function NL.Create(top, bottom, width, normal)
	local lad = createAlone(top, bottom, width, normal)

	if lad and lad:GetLength() < top:Distance(bottom) - 1 then
		local out = createAlone(top + normal, bottom + normal, width, normal)

		if out and out:GetLength() > lad:GetLength() then lad, out = out, lad end
		if out then out:Remove() end
	end

	-- the engine numbers the ladders again after a reset: what the soldier knew of the old one with this number is not of this one
	if lad then NavMeshNG.Bridge.LadderLanding(lad:GetID(), nil) end

	return lad
end

-- the area whose floor is at the point, or nil
function NL.AreaAt(x, y, z)
	local at = Vector(x, y, z)
	local reach = Vector(NL.AREA_REACH, NL.AREA_REACH, NL.AREA_Z)
	local best, bestD

	for _, a in ipairs(navmesh.FindInBox(at - reach, at + reach)) do
		local c = a:GetClosestPointOnArea(at)
		local flat, d = c:Distance2D(at), c:DistToSqr(at)

		if flat <= NL.AREA_REACH and abs(c.z - at.z) <= NL.AREA_Z and (not bestD or d < bestD) then best, bestD = a, d end
	end

	return best
end

-- not ladder:ConnectTo(area): the engine then chooses the slot itself, by the side the area is on
function NL.Join(lad, low, high)
	if low then
		lad:SetBottomArea(low)
		low:ConnectTo(lad)
	end

	if high then
		lad:SetTopForwardArea(high) -- the slot every path search follows, wherever the floor is around the top
		high:ConnectTo(lad)
	end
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

		if not same then low, high = NL.AreaAt(unpack(l.bottom)), NL.AreaAt(unpack(l.top)) end

		if same then
			st.same = st.same + 1
		elseif not low or not high or low == high then
			st.unjoined = st.unjoined + 1
		else
			local lad = NL.Create(Vector(l.x, l.y, l.top[3]), Vector(l.bx or l.x, l.by or l.y, l.bottom[3]), l.width, Vector(l.nx, l.ny, 0))

			if lad then
				NL.Join(lad, low, high)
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
