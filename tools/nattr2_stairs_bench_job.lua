-- NATTR-2 bench 3 (audit E8: "does a STAIRS flag stop the engine follower from hopping stair risers? unverified"). Server realm, gm_construct (17 areas with NAV_MESH_STAIRS in 8 staircases),
-- lua_job timeout 900 s. Nothing is written to maps/: the flag is removed IN MEMORY (RemoveAttributes) and put back.
-- For each staircase (a connected set of STAIRS areas): a soldier (no brain) walks from the lowest neighbour area to the highest one and back, with the STAIRS flag (the map's) and without it,
-- at 120 u/s (walk) and 220 u/s (run). Counted: seconds, stalls (1 s under 12 u), AIRBORNE EPISODES (the bot leaves the ground for 2+ frames: a hop), frames with loco:IsClimbingOrJumping(),
-- and the least ground speed (a soldier that slows down on every riser).
-- args: speeds = {120, 220} (default). Returns {rows, totals}.
local A = job.args or {}
local UP = Vector(0, 0, 1)
local made = {}
local out = {rows = {}, totals = {}}
local bot

local function put(area)
	bot:SetPos(area:GetCenter() + UP * 4)
	bot:ClearLastKnownArea()
	job:wait(function() local k = bot:GetLastKnownArea() return k ~= nil and k:GetID() == area:GetID() end, 0.5)
end

local function walk(from, to, speed)
	put(from)
	job:frames(3)
	local kind = speed > 150 and "run" or "walk"
	local done, result, why = false, nil, nil
	local co = coroutine.create(function() result, why = NavMeshNG.Nav.MoveTo(bot, to:GetCenter(), {speed = speed, tolerance = 40, maxTime = 25, kind = kind}) done = true end)
	local t0 = CurTime()
	local air, airEpisodes, climbFrames, stalls = 0, 0, 0, 0
	local last, lastT = bot:GetPos(), CurTime()
	local minSpeed = 1e9
	while not done do
		local ok, e = coroutine.resume(co)
		if not ok then why = tostring(e) break end
		if not bot:IsOnGround() then
			air = air + 1
			if air == 2 then airEpisodes = airEpisodes + 1 end
		else
			air = 0
		end
		if bot.loco:IsClimbingOrJumping() then climbFrames = climbFrames + 1 end
		if CurTime() - lastT >= 1 then
			if bot:GetPos():Distance(last) < 12 then stalls = stalls + 1 end
			minSpeed = math.min(minSpeed, bot:GetPos():Distance(last))
			last, lastT = bot:GetPos(), CurTime()
		end
		job:frames(1)
	end
	return {result = result, why = why, seconds = math.Round(CurTime() - t0, 2), stalls = stalls, hops = airEpisodes, climbing_frames = climbFrames}
end

local ok, err = pcall(function()
	local p = player.GetAll()[1]
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	job:frames(3)
	bot = NavMeshNG.API.Spawn(Vector(0, 0, 0), Angle(0, 0, 0), {brain = false})
	made[#made + 1] = bot
	job:frames(5)

	local all = navmesh.GetAllNavAreas()
	local seen, comps = {}, {}
	for _, a in ipairs(all) do
		if a:HasAttributes(NAV_MESH_STAIRS) and not seen[a:GetID()] then
			local comp, queue = {}, {a}
			seen[a:GetID()] = true
			while #queue > 0 do
				local x = table.remove(queue)
				comp[#comp + 1] = x
				for _, n in ipairs(x:GetAdjacentAreas()) do
					if n:HasAttributes(NAV_MESH_STAIRS) and not seen[n:GetID()] then seen[n:GetID()] = true queue[#queue + 1] = n end
				end
				for _, n in ipairs(x:GetIncomingConnections()) do
					if n:HasAttributes(NAV_MESH_STAIRS) and not seen[n:GetID()] then seen[n:GetID()] = true queue[#queue + 1] = n end
				end
			end
			comps[#comps + 1] = comp
		end
	end
	out.staircases = #comps

	local speeds = A.speeds or {120, 220}
	local tot = {}
	local function add(key, r)
		local t = tot[key] or {n = 0, ok = 0, seconds = 0, stalls = 0, hops = 0, climbing = 0}
		t.n, t.seconds, t.stalls, t.hops, t.climbing = t.n + 1, t.seconds + r.seconds, t.stalls + r.stalls, t.hops + r.hops, t.climbing + r.climbing_frames
		if r.result == "ok" then t.ok = t.ok + 1 end
		tot[key] = t
	end

	for ci, comp in ipairs(comps) do
		-- the lowest and the highest non-stairs neighbours of the staircase
		local ids = {}
		for _, x in ipairs(comp) do ids[x:GetID()] = true end
		local nbrs = {}
		for _, x in ipairs(comp) do
			for _, n in ipairs(x:GetAdjacentAreas()) do if not ids[n:GetID()] then nbrs[n:GetID()] = n end end
			for _, n in ipairs(x:GetIncomingConnections()) do if not ids[n:GetID()] then nbrs[n:GetID()] = n end end
		end
		local lo, hi
		for _, n in pairs(nbrs) do
			if not lo or n:GetCenter().z < lo:GetCenter().z then lo = n end
			if not hi or n:GetCenter().z > hi:GetCenter().z then hi = n end
		end
		if lo and hi and hi:GetCenter().z - lo:GetCenter().z > 20 then
			for _, speed in ipairs(speeds) do
				for _, flagged in ipairs({true, false}) do
					local saved = {}
					if not flagged then
						for _, x in ipairs(comp) do saved[x] = x:GetAttributes() x:RemoveAttributes(NAV_MESH_STAIRS) end
					end
					local up = walk(lo, hi, speed)
					local down = walk(hi, lo, speed)
					for x, at in pairs(saved) do x:SetAttributes(at) end
					local key = (flagged and "flag" or "noflag") .. "_" .. speed
					add(key .. "_up", up)
					add(key .. "_down", down)
					out.rows[#out.rows + 1] = {staircase = ci, areas = #comp, rise = math.floor(hi:GetCenter().z - lo:GetCenter().z), speed = speed, flagged = flagged, up = up, down = down}
					job:step()
				end
			end
		end
		job:progress(ci, #comps, "staircase " .. ci)
	end
	out.totals = tot
end)

for _, e in ipairs(made) do if IsValid(e) then e:Remove() end end
if not ok then out.error = tostring(err) end
return out
