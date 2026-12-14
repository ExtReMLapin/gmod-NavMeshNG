-- PATH PROBE (navmesh research): computes the engine Path("Follow") for a non-thinking soldier between args.from and args.to and dumps
-- every segment: position, area id, how/type, whether the point is inside world solid, whether a soldier hull (26x26, 18..72) fits there,
-- the distance from the point to the nearest wall at hull height (8 rays), and whether the leg from the previous point is free.
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\path_probe.lua args={from={x,y,z}, to={x,y,z}}. Read-only (removes its soldier).
local A = job.args
local from = Vector(A.from[1], A.from[2], A.from[3])
local to = Vector(A.to[1], A.to[2], A.to[3])
local MASK = MASK_NPCSOLID_BRUSHONLY
local HALF = A.hull or 13

local function hullAt(p)
	local tr = util.TraceHull({start = p, endpos = p, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72), mask = MASK})
	return tr.StartSolid or tr.Hit
end

local function wallDist(p)
	local best = 999

	for k = 0, 7 do
		local a = math.rad(k * 45)
		local tr = util.TraceLine({start = p + Vector(0, 0, 36), endpos = p + Vector(math.cos(a) * 64, math.sin(a) * 64, 36), mask = MASK})

		if tr.StartSolid then return 0 end
		if tr.Hit then best = math.min(best, tr.Fraction * 64) end
	end

	return math.Round(best, 1)
end

local bot = NavMeshNG.API.Spawn(from, Angle(0, 0, 0), {brain = false})
job:frames(5)
local path = Path("Follow")
local ok = path:Compute(bot, to)
local out = {ok = ok, valid = path:IsValid(), length = math.Round(path:GetLength()), bot_hull_width = bot:BoundingRadius(), segs = {}}
local prev

for i, s in ipairs(path:GetAllSegments()) do
	local p = s.pos
	local leg

	if prev then
		local tr = util.TraceHull({start = prev + Vector(0, 0, 1), endpos = p + Vector(0, 0, 1), mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72), mask = MASK})
		leg = tr.StartSolid and "startsolid" or tr.Hit and ("hit " .. math.Round(tr.Fraction, 2) .. " at " .. math.Round(tr.HitPos.x) .. " " .. math.Round(tr.HitPos.y) .. " " .. math.Round(tr.HitPos.z)) or "free"
	end

	local tr = util.TraceLine({start = p + Vector(0, 0, 20), endpos = p - Vector(0, 0, 200), mask = MASK})
	out.segs[i] = {
		pos = {math.Round(p.x), math.Round(p.y), math.Round(p.z)},
		area = IsValid(s.area) and s.area:GetID() or -1,
		how = s.how, type = s.type,
		solid = bit.band(util.PointContents(p + Vector(0, 0, 4)), MASK) ~= 0,
		hull_blocked = hullAt(p),
		floor_dz = tr.StartSolid and "buried" or tr.Hit and math.Round(tr.HitPos.z - p.z) or "none",
		wall = wallDist(p),
		leg = leg
	}
	prev = p
end

bot:Remove()
return out
