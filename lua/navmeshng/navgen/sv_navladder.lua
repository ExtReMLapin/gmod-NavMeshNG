-- THE LADDERS OF THE MAP (2026-12-22, ported from the soldier addon's ladder pass and extended to the brush ladders): this addon makes the engine's nav ladders (CNavLadder) itself, with no other addon.
-- Two kinds of ladder exist in a map: the entity func_useableladder (its line, and info_ladder_dismount where the player steps off), and the brush whose contents hold CONTENTS_LADDER (func_ladder and
-- the "invisible ladder" texture: vbsp leaves a brush, no entity; sv_navbsp.lua reads it from the .bsp). The func_simpleladder of Left 4 Dead is of the second kind, and tells the side it is climbed from.
-- A ladder is used twice in a build: BEFORE the areas, its two ends (the foot, the landing at the top) are seeds and a link of the generator (NG.LadderLinks), so a roof only a ladder reaches is meshed and
-- kept; AFTER, the nav ladder is created and joined both ways to the area at each end. A ladder with no area at one end is not made: no path could use it.
-- One with the spawnflag 1 is no ladder: nobody ever gets on it, it only tells the map that somebody touched it (the seat of the crane, d2_coast_04). One the map has turned off (StartDisabled) is a ladder like the others,
-- since the map turns it on: sv_navladderoff.lua says when it can be used.
-- The side a func_useableladder is climbed from is not in the entity: it is read on the ladder one sees (NL.Props, NL.FaceOf), then on the walls, then on the clips.
-- All the reading goes through the generator's world seam W (NG.TraceWorld; floor, below, fits, sweep), so the tests run it on made-up worlds.
--   NL.Find(W, opt) -> list, stats        the ladders of the map that a body can use: {kind, drop (true: it begins too high to be climbed from the floor, one only goes down it), x, y (NL.STAND behind the line: a body NL.STAND in front of the ladder is on it; nearer when the wall is), nx, ny (from the wall to the climber), width, sx, sy (the line the climber follows), bottom = {x, y, z}, top = {x, y, z}}, floor points;
--                                         an inclined one: x, y, sx, sy are those of its upper end, bx, by its wall at the lower end
--                                         A ladder with several floors along it gives one record from each floor to the next (owner, 2026-12-29), however far its own two ends go; they share the table chain
--   NL.Bridge(list, has) -> list          the same, without the floors of a chain where has(x, y, z) is false: the pieces under and over such a floor become one
--   NL.IsFake(ent) -> bool                the func_useableladder nobody gets on
--   NL.LineOf(ent) -> top, bottom | nil   the ends of the line the climber follows
--   NL.Props(opt) -> {{pos, ang, lo, hi}, ...}      the models of ladders in the map (entities and static props), with the box of the model
--   NL.FaceOf(a, b, props) -> nx, ny | nil           pure: the side a line is climbed from, by the models
--   NL.TellLandings(opt) -> number        the landings of the ladders in memory, told to the soldier addon (a .nav does not keep them)
--   NL.Placed() -> {CNavLadder...}        the nav ladders of the mesh in memory, each once
--   NL.Make(list, opt) -> stats           the nav ladders, on the areas in memory: {made, same, unjoined, oneWay, ladders}; opt.have = ladders that are there already
--   NL.Create(top, bottom, width, normal) -> CNavLadder    joined to nothing
--   NL.Join(ladder, low, high)            joins it both ways to its two areas (either may be nil); drop: down only
--   NL.AreaAt(x, y, z) -> CNavArea | nil  the area an end is joined to
--   NL.Same(a, b)                         pure: the same ladder?
--   NL.Wanted()                           the switch navmeshng_navgen_ladders

NavMeshNG = NavMeshNG or {}

local NL = {}
NavMeshNG.NavLadder = NL

NavMeshNG.AddCvar("navmeshng_navgen_ladders", "1", "1 (default) = the mesh our generator builds gets the engine's nav ladders for the ladders of the map (func_useableladder entities and ladder brushes), joined to the areas at their foot and at their top, and the floor that only a ladder reaches is kept in the mesh; 0 = no ladder is made by this addon")

NL.STAND = 18 -- u: the climber's centre in front of a ladder brush
NL.STAND_NEAR = 14 -- as near to it as the body goes (a player's is 16): in a hole that is just wide enough
NL.RISE = 10 -- a landing up to 34 u over the end of the ladder: the climber leaves it at 200 u/s and rises 33 u more (gm_chinatown3: 29 u)
NL.FOOT_DROP = 64 -- a ladder may begin this high over the floor: a player reaches it with a jump
NL.FALL = 200 -- one that begins higher, up to this, is only gone down: the fall from its end hurts nobody (gm_k9: a duct 288 u over a sewer, its ladder ends 128 u over the floor)
NL.STEP_ON = 40 -- and the floor behind the climber from which one gets on it is this near (20 to 32 u on gm_k9, gm_chinatown3 and d2_prison_01; 100 u over the void: the fence of rp_city17_build210)
NL.OVER = 100 -- a ladder may go on this far over the floor where one steps off, or end under the ceiling over that floor
NL.STOREY = 72 -- two floors along a ladder nearer than this in height are one: a crate beside the foot is no place to stop at
NL.HOP = 64 -- u past the side of the ladder: the farthest floor beside it that the climber jumps to
NL.MIN_RISE = 24 -- less than this between the two floors is a step, not a ladder
NL.DISMOUNT_REACH = 100 -- an info_ladder_dismount this near the top of the line is one of this ladder
NL.DISMOUNT_EDGE = 16 -- half a player: one whose centre is this far past the edge of a floor rests on that floor
NL.DISMOUNT_DROP = 48 -- a floor farther than this under a dismount comes after the floors behind and beside the ladder
NL.WALL_REACH = 80 -- the wall behind the line of a func_useableladder is looked for this far
NL.WALL_FAR = 48 -- a wall farther than this from the line (at its middle) is not what the ladder hangs on: it stands free
NL.MODEL_NEAR, NL.MODEL_FAR = 4, 48 -- the middle of a ladder's model is this far from the line the climber follows: nearer, the side is not sure; farther, it is another ladder
NL.MODEL_BESIDE = 16 -- and the line is in front of it, or this far beside its edge
NL.MODEL_FLAT = 0.9 -- a model deeper than this part of its width does not show its side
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
-- sides = {{nx, ny, x, y, bx, by, wx, wy}...}: the walls it may hang on (wx, wy: the wall itself, the landing is looked for behind it), the nearest first; free: it hangs on none, its side is a guess until its
-- landing is known; face: the side its model shows, one of the same records

-- the walls around the middle of the line a (top) -> b (the order of the entity's local axes does not tell the side): {n (from the wall to the climber), dist, near}, the nearest first.
-- near: the least distance at any height: the wall may come forward lower down, and the engine cuts a nav ladder where it is in a solid
local function findWalls(a, b, mask)
	local list = {}

	for _, d in ipairs({Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0)}) do
		local function distAt(t)
			local p = b + (a - b) * t
			local tr = util.TraceLine({start = p, endpos = p + d * NL.WALL_REACH, mask = mask})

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

local boxes = {}

local function modelBox(model)
	if boxes[model] == nil then
		local info = util.IsValidModel(model) and util.GetModelInfo(model) -- one the server has not would answer with the box of the ERROR model
		boxes[model] = info and isvector(info.HullMin) and isvector(info.HullMax) and {info.HullMin, info.HullMax} or false
	end

	return boxes[model]
end

function NL.Props(opt)
	local list = {}

	local function add(model, pos, ang)
		local box = modelBox(model)

		if box then list[#list + 1] = {pos = pos, ang = ang, lo = box[1], hi = box[2]} end
	end

	for _, e in ipairs(ents.FindByClass("prop_dynamic*")) do
		if string.find(string.lower(e:GetModel() or ""), "ladder", 1, true) then add(e:GetModel(), e:GetPos(), e:GetAngles()) end
	end

	for _, p in ipairs(NavMeshNG.Require("NavBsp").MapLadderProps(opt) or {}) do add(p.model, Vector(p.x, p.y, p.z), Angle(p.pitch, p.yaw, p.roll)) end

	return list
end

-- A ladder is climbed along the thinner of its two flat axes, and the line of the climber is in front of it. Of several models the nearest counts
function NL.FaceOf(a, b, props)
	local best, bestD

	for _, p in ipairs(props) do
		local half = (p.hi - p.lo) / 2
		local axes = {{p.ang:Forward(), half.x}, {-p.ang:Right(), half.y}, {p.ang:Up(), half.z}}
		local mid = p.pos

		for i, c in ipairs({(p.lo.x + p.hi.x) / 2, (p.lo.y + p.hi.y) / 2, (p.lo.z + p.hi.z) / 2}) do mid = mid + axes[i][1] * c end

		local high = 0

		for _, e in ipairs(axes) do high = high + abs(e[1].z) * e[2] end

		-- the one that stands up is the height
		table.sort(axes, function(u, v) return abs(u[1].z) < abs(v[1].z) end)

		local thin, wide = axes[1], axes[2]

		if thin[2] > wide[2] then thin, wide = wide, thin end

		if mid.z - high < a.z and mid.z + high > b.z and thin[2] < wide[2] * NL.MODEL_FLAT then
			local off = b + (a - b) * math.Clamp((mid.z - b.z) / max(a.z - b.z, 1), 0, 1) - mid
			local d, beside = off.x * thin[1].x + off.y * thin[1].y, off.x * wide[1].x + off.y * wide[1].y

			if abs(d) >= NL.MODEL_NEAR and abs(d) <= NL.MODEL_FAR and abs(beside) <= wide[2] + NL.MODEL_BESIDE and (not bestD or abs(d) < bestD) then
				best, bestD = cardinal(thin[1] * d), abs(d)
			end
		end
	end

	if best then return best.x, best.y end
end

function NL.IsFake(ent)
	return ent:HasSpawnFlags(1)
end

-- point0 and point1 are the ends of the line the climber's origin follows, local to the entity. One that is off and fixed to a sliding door is turned on when that door opens (the lower ladder of a crane, that comes down:
-- d2_coast_04, d1_canals_13): its line is where the open door holds it
function NL.LineOf(ent)
	local p0, p1 = ent:GetInternalVariable("point0"), ent:GetInternalVariable("point1")

	if not isvector(p0) or not isvector(p1) then return nil end

	local a, b = ent:LocalToWorld(p0), ent:LocalToWorld(p1)
	local door = ent:GetParent()

	if IsValid(door) and door:GetClass() == "func_door" and not IsValid(door:GetParent()) and ent:GetInternalVariable("m_bDisabled") == true then
		local _, _, open = NavMeshNG.Require("NavObstacle").DoorPlaces(door)

		if open then a, b = a + open - door:GetPos(), b + open - door:GetPos() end
	end

	if a.z < b.z then a, b = b, a end

	return a, b
end

-- a func_useableladder. props: the models of ladders of the map (NL.Props)
function NL.FromEntity(ent, props)
	if not IsValid(ent) then return nil end

	local a, b = NL.LineOf(ent)

	if not a then return nil end

	local walls = findWalls(a, b, MASK_SOLID_BRUSHONLY)

	-- at the middle: the edge of a floor may come nearer at one height
	local function none(list) return not list[1] or list[1].dist > NL.WALL_FAR end

	local free = none(walls)

	if free then
		local clips = findWalls(a, b, MASK_PLAYERSOLID_BRUSHONLY)

		if not none(clips) then walls, free = clips, false end
	end

	if not walls[1] then walls[1] = {n = cardinal(ent:LocalToWorld(Vector(0, -1, 0)) - ent:GetPos()), dist = NL.STAND, near = NL.STAND} end

	local function side(n, wall)
		local d = min(wall, NL.STAND)

		return {nx = n.x, ny = n.y, x = a.x - n.x * d, y = a.y - n.y * d, bx = b.x - n.x * d, by = b.y - n.y * d, wx = a.x - n.x * wall, wy = a.y - n.y * wall}
	end

	local sides, face = {}, nil

	for _, w in ipairs(walls) do
		if w.dist <= walls[1].dist + NL.CORNER then sides[#sides + 1] = side(w.n, free and NL.STAND or w.near - 1) end
	end

	local fx, fy = NL.FaceOf(a, b, props or {})

	if fx then
		local wall = NL.STAND

		for _, w in ipairs(walls) do
			if w.n.x == fx and w.n.y == fy then wall = w.near - 1 end
		end

		face = side(Vector(fx, fy, 0), wall)
	end

	local s, mins, maxs = sides[1], ent:OBBMins(), ent:OBBMaxs()

	return {kind = "entity", x = s.x, y = s.y, bx = s.bx, by = s.by, wx = s.wx, wy = s.wy, sx = a.x, sy = a.y, fx = b.x, fy = b.y, nx = s.nx, ny = s.ny, z0 = b.z, z1 = a.z, width = max(maxs.x - mins.x - abs(a.x - b.x), 16), sides = sides, free = free, face = face}
end

-- pure: the pieces of one ladder (boxes that touch, on the same face) become one box
function NL.MergeBoxes(boxes)
	local list = {}

	for i, b in ipairs(boxes) do
		list[i] = {unpack(b)}
		list[i].nx, list[i].ny, list[i].faces = b.nx, b.ny, b.faces
	end

	local function touch(a, b)
		if a.nx ~= b.nx or a.ny ~= b.ny or a.faces or b.faces then return false end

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

-- pure: the sides of a ladder brush a climber may be on, the widest faces first (the ends of a flat brush are no side); only the one that is told (b.nx, b.ny), if any. One that leans or is turned (b.faces): its real
-- faces, x, y at its top and bx, by at its bottom
function NL.FromBox(b)
	if b.faces then
		local list = {}

		for _, f in ipairs(b.faces) do
			local out = NL.STAND * (abs(f.nx) + abs(f.ny)) -- a body is a box along x and y

			if not b.nx or f.nx * b.nx + f.ny * b.ny > 0.5 then
				list[#list + 1] = {kind = "brush", x = f.x, y = f.y, bx = f.bx, by = f.by, sx = f.x + f.nx * out, sy = f.y + f.ny * out, fx = f.bx + f.nx * out, fy = f.by + f.ny * out,
					nx = f.nx, ny = f.ny, z0 = b[3], z1 = b[6], width = max(f.width, 16), strict = true}
			end
		end

		return list
	end

	local cx, cy = (b[1] + b[4]) / 2, (b[2] + b[5]) / 2
	local wx, wy = b[4] - b[1], b[5] - b[2]
	local list = {}

	local function add(nx, ny, x, y, width)
		local side = width * 2 >= max(wx, wy)
		if b.nx then side = nx == b.nx and ny == b.ny end

		if side then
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
	local reach = c.drop and NL.FALL or NL.FOOT_DROP

	for d = 0, 20, 10 do
		local x, y = (c.fx or c.sx) + c.nx * d, (c.fy or c.sy) + c.ny * d
		local z, walkable = W.below(x, y, (c.z0 + c.z1) / 2)

		if z and walkable and z >= c.z0 - reach and stands(W, x, y, z) then return {x, y, z} end
	end
end

-- where the climber steps off: a dismount of the map beyond the wall, another one, then the floor behind the wall, beside the ladder, behind the climber (a hatch), what a body at a dismount rests on
local function landingOf(W, c, foot, dismounts)
	local wx, wy = c.wx or c.x, c.wy or c.y
	local under = c.under or 0

	local function land(x, y, zHint, carried)
		local z = W.floor(x, y, zHint or c.z1 + 4 - under)

		if not z or z - foot[3] < NL.MIN_RISE or c.drop and z < c.z0 or under > 0 and z < c.z1 - NL.OVER or not stands(W, x, y, z) then return nil end

		-- the way over: level with that floor, or over the end of the ladder that goes on above it
		if carried or passes(W, c.sx, c.sy, z, x, y, z) or (c.z1 > z and passes(W, c.sx, c.sy, c.z1, x, y, c.z1)) then return {x, y, z} end
	end

	local near = {}

	for _, p in ipairs(dismounts or {}) do
		local d = ((p[1] - c.sx) ^ 2 + (p[2] - c.sy) ^ 2 + (p[3] - c.z1) ^ 2) ^ 0.5
		local beyond = (p[1] - wx) * c.nx + (p[2] - wy) * c.ny < 0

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
	local gap = (c.sx - wx) * c.nx + (c.sy - wy) * c.ny

	for _, d in ipairs({20, 30, 40, 50, 60, 70, 80, 90, 100, 10, 0, -10, -20, -30, -40, -50, -60}) do
		if d > 0 or gap + d >= 20 then
			local p = land(wx - c.nx * d, wy - c.ny * d)

			if p then return p end
		end
	end

	for _, d in ipairs({c.width / 2 + 20, c.width / 2 + 44}) do
		for s = -1, 1, 2 do
			local p = land(c.sx - c.ny * d * s, c.sy + c.nx * d * s)

			if p then return p end
		end
	end

	-- one that is only gone down is got on from there: no floor across the void
	for d = 20, c.drop and NL.STEP_ON or 100, 10 do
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

	-- a brush does not say which side is climbed: the one where a body goes up, from the end of the ladder (a thing may stand at its foot), as near to it as the hole in the floor above asks for,
	-- in the middle or along one side of it (gm_k9: a grate shuts the other half of the hole)
	local sx, sy = c.sx, c.sy
	local x, y, bx, by = c.x, c.y, c.bx, c.by

	if c.strict and bx then
		-- it leans: the way of the climber leans with it, between the two heights where one is on it
		local function part(z) return min(max((z - c.z0) / (c.z1 - c.z0), 0), 1) end

		local low, high, dx, dy = part(foot[3]), part(top[3]), x - bx, y - by
		x, y, bx, by = bx + dx * high, by + dy * high, bx + dx * low, by + dy * low
		local out, room = nil, false

		for _, s in ipairs({0, c.width / 3, -c.width / 3}) do
			for _, d in ipairs({NL.STAND, NL.STAND_NEAR}) do
				d = d * (abs(c.nx) + abs(c.ny))
				out = {c.nx * d - c.ny * s, c.ny * d + c.nx * s}
				room = passes(W, bx + out[1], by + out[2], c.drop and foot[3] or max(foot[3], c.z0), x + out[1], y + out[2], top[3])

				if room then break end
			end

			if room then break end
		end

		if not room then return nil, "no room to climb" end

		sx, sy = x + out[1], y + out[2]
	elseif c.strict then
		local from, room = c.drop and foot[3] or max(foot[3], c.z0), false

		for _, s in ipairs({0, c.width / 3, -c.width / 3}) do
			for _, d in ipairs({0, NL.STAND - NL.STAND_NEAR}) do
				sx, sy = c.sx - c.nx * d - c.ny * s, c.sy - c.ny * d + c.nx * s
				room = passes(W, sx, sy, from, sx, sy, top[3])

				if room then break end
			end

			if room then break end
		end

		if not room then return nil, "no room to climb" end
	elseif c.drop then
		local fx, fy = c.fx or sx, c.fy or sy

		if not (passes(W, fx, fy, foot[3], fx, fy, c.z0) and passes(W, fx, fy, c.z0, sx, sy, top[3])) then return nil, "no room to go down" end
	end

	return {kind = c.kind, drop = c.drop, x = x, y = y, bx = bx, by = by, nx = c.nx, ny = c.ny, wx = c.wx, wy = c.wy, width = c.width, sx = sx, sy = sy, bottom = foot, top = top}
end

-- the ladder of a candidate, or nil and why. The side its model shows, when a body can use it. One that stands free faces away from its landing. In a corner: the wall the landing is behind (of two, the one whose landing is nearer the height of the upper end), else the nearest one
function NL.Ends(W, c, dismounts)
	if c.face then
		local l = endsOf(W, setmetatable(c.face, {__index = c}), dismounts)

		if l then return l end
	end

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

		if l and (l.top[1] - s.wx) * l.nx + (l.top[2] - s.wy) * l.ny < 0 then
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

-- A ladder is taken as it stands first; then, when that gives none, as one whose landing is lower than its end (c.under: looked for from there, so from under the ceiling of a duct), or a little higher (-NL.RISE); then as one
-- that is too high over the floor to be climbed (c.drop)
local TRIES = {{}}

for _, drop in ipairs({false, true}) do
	for under = drop and 0 or 20, 80, 20 do TRIES[#TRIES + 1] = {under = under, drop = drop or nil} end

	TRIES[#TRIES + 1] = {under = -NL.RISE, drop = drop or nil}
end

local function firstOf(W, candidates, dismounts)
	local why

	for _, try in ipairs(TRIES) do
		for _, c in ipairs(candidates) do
			c.under, c.drop = try.under, try.drop
			local l, w = NL.Ends(W, c, dismounts)
			why = why or w

			if l then return l, nil, c end
		end
	end

	return nil, why
end

-- What else is along the ladder. The floors a climber can step off to, from lo to hi: under him, behind the wall (an opening in it), beside the ladder, behind him; the nearest way of each height, from the lowest up
local function floorsOf(W, c, sx, sy, lo, hi)
	local wx, wy = c.wx or c.x, c.wy or c.y
	local spots, found = {}, {}

	for d = 0, 20, 10 do spots[#spots + 1] = {sx + c.nx * d, sy + c.ny * d} end
	for _, d in ipairs({20, 30, 40, 50}) do spots[#spots + 1] = {wx - c.nx * d, wy - c.ny * d} end

	for _, d in ipairs({20, 44, NL.HOP}) do
		for s = -1, 1, 2 do spots[#spots + 1] = {sx - c.ny * (c.width / 2 + d) * s, sy + c.nx * (c.width / 2 + d) * s} end
	end

	for _, d in ipairs({30, 40}) do spots[#spots + 1] = {sx + c.nx * d, sy + c.ny * d} end

	-- to the ladder level with that floor, or, in front of it, over a low thing at its foot (d1_trainstation_02: a dumpster)
	local function reaches(x, y, z)
		if passes(W, sx, sy, z, x, y, z) then return true end

		return z < c.z0 and z >= c.z0 - NL.FOOT_DROP and (x - sx) * c.nx + (y - sy) * c.ny > 0 and passes(W, x, y, z, x, y, c.z0) and passes(W, sx, sy, c.z0, x, y, c.z0)
	end

	for i, p in ipairs(spots) do
		local from = hi

		while from > lo do
			local z, walkable = W.below(p[1], p[2], from)

			if z and (z < lo or z > from) then break end

			if z then
				if walkable and stands(W, p[1], p[2], z) and reaches(p[1], p[2], z) then found[#found + 1] = {p[1], p[2], z, i} end

				from = z - 8
			elseif walkable == "solid" then
				from = from - 32
			else
				break
			end
		end
	end

	table.sort(found, function(a, b)
		if a[3] ~= b[3] then return a[3] < b[3] end

		return a[4] < b[4]
	end)

	-- a step apart they are one floor
	local floors, base = {}, nil

	for _, p in ipairs(found) do
		if not base or p[3] - base > 18 then
			base = p[3]
			floors[#floors + 1] = p
		elseif p[4] < floors[#floors][4] then
			floors[#floors] = p
		end
	end

	return floors
end

local function segment(l, bottom, top, chain, drop)
	local s = {}

	for k, v in pairs(l) do s[k] = v end

	s.bottom, s.top, s.chain, s.drop = bottom, top, chain, drop or nil

	return s
end

-- the ladder l cut at each floor along it, and carried on over and under its two ends: records that follow each other (l.chain: the same table for all)
local function cutAt(W, c, l)
	local low, high = l.bottom, l.top
	local floors = floorsOf(W, c, l.sx, l.sy, l.drop and low[3] or min(low[3], c.z0 - NL.FOOT_DROP), max(high[3], c.z1 - NL.RISE + 34))
	local stops = {low}

	local function free(a, b) return passes(W, l.sx, l.sy, max(a, min(c.z0, b)), l.sx, l.sy, b) end

	for _, p in ipairs(floors) do
		if p[3] >= stops[#stops][3] + NL.STOREY and p[3] <= high[3] - NL.STOREY then stops[#stops + 1] = {p[1], p[2], p[3]} end
	end

	stops[#stops + 1] = high

	for _, p in ipairs(floors) do
		local last = stops[#stops][3]

		if p[3] >= last + NL.STOREY and free(last, p[3]) then stops[#stops + 1] = {p[1], p[2], p[3]} end
	end

	for i = l.drop and 0 or #floors, 1, -1 do
		local p = floors[i]

		if p[3] <= stops[1][3] - NL.STOREY and free(p[3], stops[1][3]) then table.insert(stops, 1, {p[1], p[2], p[3]}) end
	end

	if #stops == 2 then return {l} end

	local list, chain = {}, {}

	for i = 2, #stops do list[i - 1] = segment(l, stops[i - 1], stops[i], chain, i == 2 and l.drop) end

	return list
end

-- a ladder whose own ends lead nowhere: the floors along it that a body can climb between
local function alongOf(W, c)
	local best = {}

	for _, s in ipairs(c.strict and {0, c.width / 3, -c.width / 3} or {0}) do
		for _, d in ipairs(c.strict and {0, NL.STAND - NL.STAND_NEAR} or {0}) do
			local sx, sy = c.sx - c.nx * d - c.ny * s, c.sy - c.ny * d + c.nx * s
			local l = {kind = c.kind, x = c.x, y = c.y, bx = c.bx, by = c.by, nx = c.nx, ny = c.ny, width = c.width, sx = sx, sy = sy}
			local list, last, chain = {}, nil, nil

			for _, p in ipairs(floorsOf(W, c, sx, sy, c.z0 - NL.FALL, c.z1 - NL.RISE + 34)) do
				local z = p[3]

				if not last then
					last = {p[1], p[2], z}
				elseif z >= last[3] + NL.STOREY then
					local here, drop = {p[1], p[2], z}, last[3] < c.z0 - NL.FOOT_DROP

					if passes(W, sx, sy, drop and last[3] or max(last[3], min(c.z0, z)), sx, sy, z) then
						chain = chain or {}
						list[#list + 1] = segment(l, last, here, chain, drop)
					else
						chain = nil
					end

					last = here
				end
			end

			if #list > #best then best = list end
		end
	end

	return best
end

-- the records of one ladder (none and why)
local function pathsOf(W, candidates, dismounts)
	local l, why, c = firstOf(W, candidates, dismounts)

	if l then
		if l.bx and (abs(l.x - l.bx) > 8 or abs(l.y - l.by) > 8) then return {l} end -- an inclined one: only its two ends

		return cutAt(W, {z0 = c.z0, z1 = c.z1, x = l.x, y = l.y, wx = l.wx, wy = l.wy, nx = l.nx, ny = l.ny, width = l.width}, l)
	end

	local best = {}

	for _, q in ipairs(candidates) do
		if not q.fx or abs(q.sx - q.fx) <= 8 and abs(q.sy - q.fy) <= 8 then
			for _, side in ipairs(q.face and {q.face} or q.sides or {q}) do
				local list = alongOf(W, side == q and q or setmetatable(side, {__index = q}))

				if #list > #best then best = list end
			end
		end
	end

	return best, why
end

-- The records of a list with the floors of their chain that have no place in the mesh taken out: has(point). The ladder then goes from the floor under it to the one over it
function NL.Bridge(list, has)
	local out, i = {}, 1

	while i <= #list do
		local l = list[i]
		out[#out + 1] = l
		i = i + 1

		while l.chain and list[i] and list[i].chain == l.chain do
			local n = list[i]

			if has(out[#out].top) then
				out[#out + 1] = n
			else
				out[#out] = segment(out[#out], out[#out].bottom, n.top, l.chain, out[#out].drop)
			end

			i = i + 1
		end

		-- the lowest or the highest floor of the chain without a place: the rest of the ladder is good all the same
		if l.chain and out[#out] ~= l and not has(out[#out].top) then out[#out] = nil end
	end

	return out
end

-- the ladders of the loaded map. opt.entities (candidates), opt.boxes, opt.dismounts ({x, y, z}) replace the map's (tests); opt.yield hands the frame back
function NL.Find(W, opt)
	opt = opt or {}
	local entities, boxes, dismounts = opt.entities, opt.boxes, opt.dismounts
	local fake = 0

	if not entities then
		entities = {}

		local found = ents.FindByClass("func_useableladder")
		local props = found[1] and NL.Props(opt)

		for _, e in ipairs(found) do
			if NL.IsFake(e) then fake = fake + 1 else entities[#entities + 1] = NL.FromEntity(e, props) end
		end
	end

	if not dismounts then
		dismounts = {}

		for _, e in ipairs(ents.FindByClass("info_ladder_dismount")) do
			local p = e:GetPos()
			dismounts[#dismounts + 1] = {p.x, p.y, p.z}
		end
	end

	local list, st = {}, {entities = #entities, fake = fake, brushes = 0, usable = 0, same = 0, refused = 0, why = {}}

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
		local found, why = pathsOf(W, {c}, dismounts)

		for _, l in ipairs(found) do list[#list + 1] = l end

		if not found[1] then refuse(c.sx, c.sy, c.z0, why) end
		if opt.yield then opt.yield() end
	end

	local fromEntities = #list

	for _, b in ipairs(boxes) do
		local found, why = pathsOf(W, NL.FromBox(b))
		-- (one that leans far is not in its box)
		if b.faces and not found[1] and abs(b.faces[1].x - b.faces[1].bx) + abs(b.faces[1].y - b.faces[1].by) <= NL.STAND then
			local straight = {unpack(b)}
			straight.nx, straight.ny = b.nx, b.ny
			found = pathsOf(W, NL.FromBox(straight))
		end

		if b.nx and not found[1] then found, why = pathsOf(W, NL.FromBox({faces = b.faces, unpack(b)})) end -- the game itself lets one climb on every side

		local before, new = #list, false

		for _, l in ipairs(found) do
			local same = false

			for i = 1, before do
				if NL.Same(l, list[i]) or i <= fromEntities and onLine(b, l, list[i]) then same = true break end
			end

			if not same then list[#list + 1], new = l, true end
		end

		if not found[1] then refuse(b[1], b[2], b[3], why) elseif not new then st.same = st.same + 1 end

		if opt.yield then opt.yield() end
	end

	st.usable = #list

	return list, st
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The engine's ladders

local ENDS = {"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}

-- takes a ladder off the areas it is joined to, and off those the engine filed it in around its two ends, then took out of the ladder's own slots
local function detach(lad, top, bottom)
	for _, get in ipairs(ENDS) do
		local a = lad[get](lad)

		if IsValid(a) then
			a:Disconnect(lad)
			lad:Disconnect(a)
		end
	end

	for _, p in ipairs({top, bottom}) do
		for _, a in ipairs(navmesh.FindInBox(p - Vector(NL.STRAY, NL.STRAY, NL.STRAY), p + Vector(NL.STRAY, NL.STRAY, NL.STRAY))) do
			for _, l in ipairs(a:GetLadders()) do
				if l:GetID() == lad:GetID() then a:Disconnect(lad) end
			end
		end
	end
end

-- navmesh.CreateNavLadder joins the ladder by itself to the nearest area, however far (measured on gm_construct: 3 600 u away, on another floor): those joins are taken off
local function createAlone(top, bottom, width, normal)
	local lad = navmesh.CreateNavLadder(top, bottom, width, normal, 0)

	if lad then detach(lad, top, bottom) end

	return lad
end

-- The engine moves each end to the first height where 32 u are free in front of the ladder. On the very face of a ladder brush none is (the line starts in the brush): the nav ladder had no height at all
-- (measured on gm_construct: 0 u of 80; whole at 0.03 u from the face). A ladder that is cut is made again 1 u out of the wall, then 2 and 4 (d1_canals_05: an invisible brush 2 u thick on it).
function NL.Create(top, bottom, width, normal)
	local lad = createAlone(top, bottom, width, normal)

	for _, d in ipairs({1, 2, 4}) do
		if not lad or lad:GetLength() >= top:Distance(bottom) - 1 then break end

		local out = createAlone(top + normal * d, bottom + normal * d, width, normal)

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
function NL.Join(lad, low, high, drop)
	if low then
		lad:SetBottomArea(low)
		if not drop then low:ConnectTo(lad) end
	end

	if high then
		lad:SetTopForwardArea(high) -- the slot every path search follows, wherever the floor is around the top
		high:ConnectTo(lad)
	end
end

local function joinable(list)
	return NL.Bridge(list, function(p) return NL.AreaAt(unpack(p)) ~= nil end)
end

local function has(list, lad)
	for _, l in ipairs(list or {}) do
		if l:GetID() == lad:GetID() then return true end
	end

	return false
end

-- the nav ladder of l between the areas at its ends, or nil
local function put(l, low, high, st)
	local lad = NL.Create(Vector(l.x, l.y, l.top[3]), Vector(l.bx or l.x, l.by or l.y, l.bottom[3]), l.width, Vector(l.nx, l.ny, 0))

	if not lad then return nil end

	NL.Join(lad, low, high, l.drop)
	-- the engine files a ladder under "up" or "down" of an area by the height of the area's CENTRE: on a long slope that can be the wrong list
	if not ((l.drop or has(low:GetLaddersAtSide(0), lad)) and has(high:GetLaddersAtSide(1), lad)) then st.oneWay = st.oneWay + 1 end

	NavMeshNG.Bridge.LadderLanding(lad:GetID(), Vector(l.top[1], l.top[2], l.top[3]))
	st.made = st.made + 1
	st.ladders[st.made] = lad

	return lad
end

function NL.Make(list, opt)
	local st = {made = 0, same = 0, unjoined = 0, oneWay = 0, ladders = {}}
	local have = {}

	for i, h in ipairs(opt and opt.have or {}) do have[i] = h end

	for _, l in ipairs(joinable(list)) do
		local same = false

		for _, h in ipairs(have) do same = same or NL.Same(l, h) end

		local low, high

		if not same then low, high = NL.AreaAt(unpack(l.bottom)), NL.AreaAt(unpack(l.top)) end

		if same then
			st.same = st.same + 1
		elseif not low or not high or low == high then
			st.unjoined = st.unjoined + 1
		elseif put(l, low, high, st) then
			have[#have + 1] = l
		end

		if opt and opt.yield then opt.yield() end
	end

	return st
end

-- the nav ladders of the mesh in memory: the engine gives them by area only
function NL.Placed()
	local seen, out = {}, {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, l in ipairs(a:GetLadders() or {}) do
			if not seen[l:GetID()] then seen[l:GetID()], out[#out + 1] = true, l end
		end
	end

	return out
end

-- a nav ladder as a record of NL.Find
local function recordOf(lad)
	local top, bottom, n = lad:GetTop(), lad:GetBottom(), lad:GetNormal()

	return {x = top.x, y = top.y, nx = n.x, ny = n.y, width = lad:GetWidth(), bottom = {bottom:Unpack()}, top = {top:Unpack()}}
end

-- A mesh of ours whose ladders an older version placed (sv_navparts.lua): each ladder of the map that is not at its place is made again there, on the areas as they are, and the one it replaces goes. A nav ladder that
-- is none of the map's (a mapper's, carried over) stays. opt.list, opt.ladders (tests) as for NL.TellLandings. Returns {changed, same, unjoined (no area at an end: left as it was), made, oneWay, ladders}
function NL.Refresh(opt)
	local list = joinable(opt and opt.list or NL.Find(NavMeshNG.Require("NavGen").TraceWorld()))
	local st = {made = 0, changed = 0, same = 0, unjoined = 0, oneWay = 0, ladders = {}}

	if not list[1] then return st end

	-- the nav ladder nearest to the line of each: whatever side it was put on, it was at most this far from it
	local ladders, pairsOf = opt and opt.ladders or NL.Placed(), {}

	for i, lad in ipairs(ladders) do
		local r = recordOf(lad)

		for k, l in ipairs(list) do
			local d = math.sqrt((r.x - l.sx) ^ 2 + (r.y - l.sy) ^ 2)

			if d <= NL.WALL_FAR + NL.CORNER and level(r, l) then pairsOf[#pairsOf + 1] = {d = d, i = i, k = k, r = r} end
		end
	end

	table.sort(pairsOf, function(a, b)
		if a.d ~= b.d then return a.d < b.d end
		if a.k ~= b.k then return a.k < b.k end

		return a.i < b.i
	end)

	local mine, taken = {}, {}

	for _, p in ipairs(pairsOf) do
		if not mine[p.k] and not taken[p.i] then mine[p.k], taken[p.i] = p, true end
	end

	for k, l in ipairs(list) do
		local p = mine[k]
		local r = p and p.r

		-- 2 u: a ladder the engine cut in the face of its wall was made 1 u out of it
		if r and abs(r.x - l.x) <= 2 and abs(r.y - l.y) <= 2 and r.nx * l.nx + r.ny * l.ny > 0.99 and abs(r.top[3] - l.top[3]) <= NL.AREA_Z and abs(r.bottom[3] - l.bottom[3]) <= NL.AREA_Z then
			st.same = st.same + 1
		else
			local low, high = NL.AreaAt(unpack(l.bottom)), NL.AreaAt(unpack(l.top))

			if not low or not high or low == high then
				st.unjoined = st.unjoined + 1
			elseif put(l, low, high, st) then
				st.changed = st.changed + 1

				if p then
					detach(ladders[p.i], ladders[p.i]:GetTop(), ladders[p.i]:GetBottom()) -- the engine only takes it off the areas at the end of the frame
					ladders[p.i]:Remove()
				end
			end
		end
	end

	return st
end

-- Where the feet land at the top is not in a .nav (nor can it be told from the ladder: beside it, over a wall...). For a mesh that was read from a file it is found again in the map, and told to the soldier
-- addon under the number of the ladder there. opt.list, opt.ladders (tests) replace what NL.Find finds and the ladders in memory
function NL.TellLandings(opt)
	local list = joinable(opt and opt.list or NL.Find(NavMeshNG.Require("NavGen").TraceWorld()))
	local told = 0

	if not list[1] then return 0 end

	for _, lad in ipairs(opt and opt.ladders or NL.Placed()) do
		local mine = recordOf(lad)

		for _, l in ipairs(list) do
			if NL.Same(mine, l) then
				NavMeshNG.Bridge.LadderLanding(lad:GetID(), Vector(l.top[1], l.top[2], l.top[3]))
				told = told + 1

				break
			end
		end
	end

	return told
end

hook.Add("NavMeshNG_MeshReady", "navmeshng_navladder", function()
	if NL.Wanted() and NavMeshNG.Bridge.WantsLandings() then NL.TellLandings() end
end)

return NL
