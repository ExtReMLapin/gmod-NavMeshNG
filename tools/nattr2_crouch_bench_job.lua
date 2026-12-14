-- NATTR-2 bench 2 (audit C13, the other half: a REAL crouch walk through a low passage). Server realm, gm_construct, lua_job timeout 600 s. Measured BEFORE any code.
-- gm_construct has CROUCH areas whose ceiling is 47..71 u high (areas 2269, 2270, 2271 at (-2920,-1040,-16): 47..51 u; a standing soldier is 72 u tall, hull 26x26x72).
-- Questions:
--   Q1  with the stock hull (72), does a soldier walk through a passage whose ceiling is 50 u? (expected: no, it stalls at the lintel)
--   Q2  with the hull cut to a crouch (SetCollisionBounds, maxs.z = 36), does the engine's follower walk it? how long? does the path (Compute) differ? stalls?
--   Q3  what changes in the locomotion when the bounds change: GetStepHeight, GetMaxJumpHeight, GetDeathDropHeight, the body's hull as the engine reads it (loco:IsAreaTraversable on the area)
--   Q4  standing up again: the hull put back to 72 where there is headroom (a hull trace), nowhere else; does a soldier stand up inside the ceiling (stuck)?
--   Q5  the activity: ACT_WALK_CROUCH_RIFLE ("crouch_walk") plays, moving at what speed; does GetVelocity follow
-- args: none. Returns the table. Removes its soldiers.
local UP = Vector(0, 0, 1)
local out = {}
local made = {}
local MASKS = MASK_NPCSOLID_BRUSHONLY

local function ceilingAt(pos)
	local tr = util.TraceLine({start = pos + UP * 2, endpos = pos + UP * 200, mask = MASKS})
	return tr.Hit and (tr.HitPos.z - pos.z) or 200
end

local function standsAt(pos)
	local tr = util.TraceHull({start = pos + UP * 2, endpos = pos + UP * 2, mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 72), mask = MASKS})
	return not tr.StartSolid
end

local function idsOf(path)
	local ids, last = {}, nil
	for _, s in ipairs(path:GetAllSegments()) do
		local id = IsValid(s.area) and s.area:GetID() or nil
		if id and id ~= last then ids[#ids + 1] = id last = id end
	end
	return ids
end

local bot
local function put(area)
	bot:SetPos(area:GetCenter() + UP * 4)
	bot:ClearLastKnownArea()
	job:wait(function() local k = bot:GetLastKnownArea() return k ~= nil and k:GetID() == area:GetID() end, 0.5)
end

local function walk(from, toPos, hullZ, kind)
	put(from)
	local mins, maxs = bot:GetCollisionBounds()
	local newMaxs = Vector(maxs.x, maxs.y, hullZ)
	bot:SetCollisionBounds(mins, newMaxs)
	NavMeshNG.Body.SetMoveActivity(bot, kind or "walk")
	job:frames(2)
	local t0, minProgress = CurTime(), 1e9
	local result, why
	local done = false
	local co = coroutine.create(function() result, why = NavMeshNG.Nav.MoveTo(bot, toPos, {speed = 120, tolerance = 40, maxTime = 20, kind = kind or "walk"}) done = true end)
	local stalls, last, lastT = 0, bot:GetPos(), CurTime()
	local maxSpeed = 0
	while not done do
		local ok, e = coroutine.resume(co)
		if not ok then why = tostring(e) break end
		maxSpeed = math.max(maxSpeed, bot.loco:GetVelocity():Length2D())
		if CurTime() - lastT >= 1 then
			if bot:GetPos():Distance(last) < 12 then stalls = stalls + 1 end
			last, lastT = bot:GetPos(), CurTime()
		end
		job:frames(1)
	end
	local r = {result = result, why = why, seconds = math.Round(CurTime() - t0, 2), stalls = stalls, max_speed = math.floor(maxSpeed), end_dist = math.floor(bot:GetPos():Distance2D(toPos)), bounds_after = {bot:GetCollisionBounds()}}
	bot:SetCollisionBounds(mins, maxs)
	return r
end

local ok, err = pcall(function()
	local p = player.GetAll()[1]
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	job:frames(3)
	bot = NavMeshNG.API.Spawn(Vector(0, 0, 0), Angle(0, 0, 0), {brain = false})
	made[#made + 1] = bot
	job:frames(5)

	local mins, maxs = bot:GetCollisionBounds()
	out.stock = {mins = mins, maxs = maxs, step = bot.loco:GetStepHeight(), jump = bot.loco:GetMaxJumpHeight(), drop = bot.loco:GetDeathDropHeight(), crouch_act = bot:GetSequenceActivityName(bot:LookupSequence("crouch_walk")), hull_gm = bot.loco.GetHullHeight and bot.loco:GetHullHeight() or "n/a"}

	-- the low passage: a path n1 -> n2 through a CROUCH area with a low ceiling
	local low = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:HasAttributes(NAV_MESH_CROUCH) then
			local c = a:GetCenter()
			local lo = math.min(ceilingAt(c), ceilingAt(c + Vector(a:GetSizeX() / 4, 0, 0)), ceilingAt(c - Vector(a:GetSizeX() / 4, 0, 0)))
			low[#low + 1] = {area = a, ceiling = lo}
		end
	end
	table.sort(low, function(x, y) return x.ceiling < y.ceiling end)
	out.lowest = {}
	for i = 1, math.min(4, #low) do out.lowest[i] = {id = low[i].area:GetID(), ceiling = low[i].ceiling, stands = standsAt(low[i].area:GetCenter())} end

	-- Part A, the real mesh: the low area 2270 only has links OUT of it (a trip into it is "no path"), so trips go from the low area to a neighbour, hull 72 then hull 36
	local trials = {}
	for _, l in ipairs(low) do
		if l.ceiling < 56 then
			for _, n in ipairs(l.area:GetAdjacentAreas()) do
				trials[#trials + 1] = {from = l.area, to = n, ceiling = l.ceiling}
			end
		end
	end
	out.trials_found = #trials
	out.walks = {}
	for k = 1, math.min(4, #trials) do
		local t = trials[k]
		local row = {from = t.from:GetID(), to = t.to:GetID(), ceiling = t.ceiling}
		row.hull72 = walk(t.from, t.to:GetCenter(), 72, "walk")
		row.hull36 = walk(t.from, t.to:GetCenter(), 36, "crouch_walk")
		out.walks[#out.walks + 1] = row
		job:step()
	end

	-- Part B, a synthetic roof (props: nothing is written to the map): a straight flat walk of 600..1000 u, two 4x4 plates 50 u over the floor in the middle
	math.randomseed(777)
	local all = navmesh.GetAllNavAreas()
	local pick
	for _ = 1, 2500 do
		local a, b = all[math.random(#all)], all[math.random(#all)]
		local d = a:GetCenter():Distance2D(b:GetCenter())
		if d > 500 and d < 1100 and math.abs(a:GetCenter().z - b:GetCenter().z) < 12 and not a:IsUnderwater() and not b:IsUnderwater() then
			put(a)
			local path = Path("Follow")
			if NavMeshNG.Nav.Compute(bot, path, b:GetCenter()) then
				local segs = path:GetAllSegments()
				local straight = #segs <= 8
				local clear = true
				local tr = util.TraceHull({start = a:GetCenter() + UP * 20, endpos = b:GetCenter() + UP * 20, mins = Vector(-30, -30, 8), maxs = Vector(30, 30, 100), mask = MASKS})
				if straight and not tr.Hit then pick = {a = a, b = b} break end
			end
		end
		if _ % 20 == 0 then job:step() end
	end

	out.roof = {found = pick ~= nil}
	if pick then
		local A, B = pick.a:GetCenter(), pick.b:GetCenter()
		local dir = (B - A):GetNormalized()
		local mid = (A + B) / 2
		local ang = dir:Angle()
		local plates = {}
		for _, off in ipairs({-95, 95}) do
			local e = ents.Create("prop_physics")
			e:SetModel("models/hunter/plates/plate4x4.mdl")
			e:SetPos(mid + dir * off + UP * 50)
			e:SetAngles(Angle(0, ang.y, 0))
			e:Spawn()
			e:GetPhysicsObject():EnableMotion(false)
			made[#made + 1] = e
			plates[#plates + 1] = e
		end
		job:frames(3)
		local rtr = util.TraceHull({start = mid + dir * 0 + UP * 4, endpos = mid + UP * 4, mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 72), mask = MASK_NPCSOLID})
		out.roof.stand_blocked_at_middle = rtr.StartSolid
		rtr = util.TraceHull({start = mid + UP * 4, endpos = mid + UP * 4, mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 36), mask = MASK_NPCSOLID})
		out.roof.crouch36_free_at_middle = not rtr.StartSolid
		out.roof.plate_bounds = {plates[1]:WorldSpaceAABB()}
		out.roof.length = math.floor(A:Distance2D(B))
		local ctl = {}
		put(pick.a)
		out.roof.hull72 = walk(pick.a, B, 72, "walk")
		out.roof.hull36 = walk(pick.a, B, 36, "crouch_walk")
		out.roof.hull40 = walk(pick.a, B, 40, "crouch_walk")
		out.roof.hull72_again = walk(pick.a, B, 72, "walk")
		for _, e in ipairs(plates) do if IsValid(e) then e:Remove() end end
		job:frames(3)
		out.roof.no_roof_hull72 = walk(pick.a, B, 72, "walk")
	end

	-- Q4: headroom at the end of the real trips
	out.q4 = {}

	-- Q5: the speed of crouch_walk with a hull of 36 on open floor: the activity's ground speed
	local flat = navmesh.GetNearestNavArea(Vector(0, 0, 0), false, 500, false, false)
	out.crouch_walk_sequence_speed = nil
	if flat then
		local seq = bot:LookupSequence("crouch_walk")
		out.crouch_walk_sequence_speed = seq > 0 and bot:GetSequenceGroundSpeed(seq) or nil
		local walkSeq = bot:SelectWeightedSequence(ACT_WALK_RIFLE)
		out.walk_sequence_speed = walkSeq > 0 and bot:GetSequenceGroundSpeed(walkSeq) or nil
		local cSeq = bot:SelectWeightedSequence(ACT_WALK_CROUCH_RIFLE)
		out.act_walk_crouch_rifle = {seq = cSeq, name = cSeq >= 0 and bot:GetSequenceName(cSeq) or nil, speed = cSeq > 0 and bot:GetSequenceGroundSpeed(cSeq) or nil}
	end
end)

for _, e in ipairs(made) do if IsValid(e) then e:Remove() end end
if not ok then out.error = tostring(err) end
return out
