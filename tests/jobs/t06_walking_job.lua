-- REAL NAVIGATION QUALITY (T06): plain NextBots walk random pairs of points over the mesh in memory, with the engine's own PathFollower, and every area is held against the real floor.
-- gmod-mcp lua_job, realm server, clock game, any map. Nothing is saved: the mesh is the loaded one, or the generator's, built in memory in its place.
-- The bot is what a Workshop NextBot is: base_nextbot, step 18, a 26 x 26 x 72 body (45 u high while its path is in a CROUCH area: the body the generator tests there), path:Compute(self, goal) with no
-- cost function (it crosses no ladder), path:Update each tick. The doors that open are taken as open (not solid): opening one is the bot's code, not the mesh.
-- args: generate = true (build first, on the fine grid of the map-start flow; cell = 26 for the coarse one), pairs = {{x, y, z, x, y, z}, ...} (walk these; else picked at random on the mesh, each with a whole path), count (40), seed (1), minLen / maxLen (400 / 3000),
--   links = n (instead of random pairs: every nth walking link of the mesh, from just before its edge to just after; out.mixed = the links whose rise is a step at one end of the edge and a wall at the other)
--   oneWay = "gap" | "drop" (with links: the one-way links of that kind, walked only when the path takes them: walks.around counts the others)
--   climbs = true (with links: the links UP a ledge of 18 to 58 u instead; this bot does not jump by itself)
--   bots (10 at once), speed (200), walk = false (floor check only), floor = false (walks only), noProps = true (the props that can move are taken away first), list (60 rows of each defect)
-- Returns {pairs, walks = {tried, whole, ok, stuck, fell, late, rate}, fails = {...}, floor = {...}}. A walk is ok within 40 u of its goal; stuck = 5 s without getting nearer the end of its path;
-- fell = 100 u under the path; late = 3 times the time the path takes.

local opt = job.args or {}
local out = {map = game.GetMap(), pairs = {}, fails = {}}
local MINS, STAND, LOW = Vector(-13, -13, 0), Vector(13, 13, 72), Vector(13, 13, 45)
local NP = NavMeshNG.NavPrep
local undo = {}

local function f(v) return string.format("%.0f %.0f %.0f", v.x, v.y, v.z) end

if opt.generate then
	local res, why, ended
	local started, busy = NP.Start({replace = true, cell = opt.cell or NP.FINE_CELL, cacheRead = false, cacheWrite = false}, function(r, w) res, why, ended = r, w, true end)

	if not started then error("the generation did not start: " .. tostring(busy), 0) end

	job:wait(function() return ended end, 100000)

	if not res then error("the generation failed: " .. tostring(why), 0) end

	out.build = {areas = res.areas, links = res.links, seconds = math.Round(res.seconds, 1), crouch = res.crouch}
	job:frames(10)
end

math.randomseed(opt.seed or 1)

local list = navmesh.GetAllNavAreas()
table.sort(list, function(a, b) return a:GetID() < b:GetID() end)
out.areas = #list

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The floor under each area: up to 5 x 5 points kept 14 u off its edges (half a body: the edge of an area may reach over a ledge, the middle of a body may not)

local SOLID = MASK_NPCSOLID -- what a NextBot collides with, and what the generator traces

local function wall(e)
	local c = e:GetClass()

	return not (e:IsNPC() or e:IsPlayer() or e:IsNextBot() or c == "prop_physics" or c == "prop_physics_multiplayer" or c == "prop_ragdoll" or c == "func_door" or c == "func_door_rotating" or c == "prop_door_rotating")
end

local function axis(a, b)
	if b - a <= 28 then return {(a + b) / 2} end

	local n = math.Clamp(math.ceil((b - a - 28) / 40) + 1, 2, 5)
	local t = {}

	for i = 0, n - 1 do t[#t + 1] = a + 14 + (b - a - 28) * i / (n - 1) end

	return t
end

if opt.floor ~= false then
	local F = {points = 0, areas = 0, none = 0, high = 0, under = 0, rows = {}, badAreas = 0}
	out.floor = F

	for i, a in ipairs(list) do
		local lo, hi = a:GetCorner(0), a:GetCorner(2)
		local worst, kind, at, bad, n = 0, nil, nil, 0, 0
		F.areas = F.areas + 1

		for _, x in ipairs(axis(math.min(lo.x, hi.x), math.max(lo.x, hi.x))) do
			for _, y in ipairs(axis(math.min(lo.y, hi.y), math.max(lo.y, hi.y))) do
				local z = a:GetZ(Vector(x, y, 0))
				local tr = util.TraceHull({start = Vector(x, y, z + 40), endpos = Vector(x, y, z - 200), mins = Vector(-1, -1, 0), maxs = Vector(1, 1, 1), mask = SOLID, filter = wall})
				local d = z - tr.HitPos.z
				local k

				n = n + 1

				if tr.StartSolid then k, d = "under", 40
				elseif not tr.Hit then k, d = "none", 200
				elseif d > 18.5 then k = "high"
				elseif d < -18.5 then k, d = "under", -d end

				if k then
					bad = bad + 1
					F[k] = F[k] + 1

					if d > worst then worst, kind, at = d, k, Vector(x, y, z) end
				end
			end
		end

		F.points = F.points + n

		if kind then
			F.badAreas = F.badAreas + 1
			F.rows[#F.rows + 1] = {d = worst, bad = bad / n, text = string.format("%s %.0f u at %s, area %d %dx%d, %d of %d points, attr %d", kind, worst, f(at), a:GetID(), a:GetSizeX(), a:GetSizeY(), bad, n, a:GetAttributes())}
		end

		if i % 50 == 0 then job:step() end
	end

	table.sort(F.rows, function(x, y) return x.d * x.bad > y.d * y.bad end)

	local rows = {}

	for i = 1, math.min(#F.rows, opt.list or 60) do rows[i] = F.rows[i].text end

	F.rows = rows
end

if opt.walk == false then return out end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The walks

scripted_ents.Register({Type = "nextbot", Base = "base_nextbot",
	Initialize = function(s)
		s:SetModel("models/player/kleiner.mdl")
		s:SetCollisionBounds(MINS, STAND)
		s:SetNotSolid(true) -- two bots that meet head on stop each other: the walk is about the mesh. A body that is not solid still stops at walls and stands on floors
		s.loco:SetStepHeight(18)
		s.loco:SetDesiredSpeed(opt.speed or 200)
		s.loco:SetAcceleration(900)
		s.loco:SetDeceleration(900)
		s:SetHealth(1e6)
	end,
	OnInjured = function() end,
	RunBehaviour = function(s)
		while true do
			local p = s.Way

			if p and p:IsValid() then
				p:Update(s)

				if s.loco:IsStuck() then s.StuckEvents = (s.StuckEvents or 0) + 1 s.loco:ClearStuck() end
			end

			coroutine.yield()
		end
	end}, "navmeshng_t06_walker")

local function setCvar(name, v)
	local cv = GetConVar(name)

	if not cv then return end

	local was = cv:GetString()
	RunConsoleCommand(name, v)
	undo[#undo + 1] = function() RunConsoleCommand(name, was) end
end

setCvar("nb_update_framelimit", "1000") -- the time NextBots may take in a frame: in benchmark mode every bot must think as often as in a game
setCvar("nb_update_maxslide", "0")

for _, e in ipairs(ents.GetAll()) do
	local c = e:GetClass()

	if c == "prop_door_rotating" or ((c == "func_door" or c == "func_door_rotating") and not e:GetInternalVariable("m_bLocked")) then
		if e:IsSolid() then
			e:SetNotSolid(true)
			undo[#undo + 1] = function() if IsValid(e) then e:SetNotSolid(false) end end
		end
	elseif opt.noProps and string.StartWith(c, "prop_physics") and IsValid(e:GetPhysicsObject()) and e:GetPhysicsObject():IsMotionEnabled() then
		if e:IsSolid() then
			e:SetNotSolid(true)
			e:GetPhysicsObject():EnableMotion(false)
			undo[#undo + 1] = function() if IsValid(e) then e:SetNotSolid(false) if IsValid(e:GetPhysicsObject()) then e:GetPhysicsObject():EnableMotion(true) end end end
		end
	end
end

local bots, pairsLeft = {}, {}
local W = {tried = 0, noPath = 0, partial = 0, whole = 0, ok = 0, stuck = 0, fell = 0, late = 0, length = 0}
out.walks = W

local function newPath()
	local p = Path("Follow")
	p:SetMinLookAheadDistance(100)
	p:SetGoalTolerance(20)

	return p
end

local function make(at)
	local b = ents.Create("navmeshng_t06_walker")
	b:SetPos(at + Vector(0, 0, 3))
	b:Spawn()
	b:Activate()

	return b
end

local scout -- a bot that only computes paths

local function compute(b, goal)
	local p = newPath()
	local whole = p:Compute(b, goal)

	if not p:IsValid() then return nil end

	return p, whole
end

-- a point an area gives for a start or a goal: inside, half a body off the edges, and where a body stands
local function pointOf(a)
	local lo, hi = a:GetCorner(0), a:GetCorner(2)
	local w, h = hi.x - lo.x, hi.y - lo.y

	if w < 26 or h < 26 then return nil end

	local x, y = lo.x + 13 + math.random() * (w - 26), lo.y + 13 + math.random() * (h - 26)
	local p = Vector(x, y, a:GetZ(Vector(x, y, 0)))

	if a:HasAttributes(1) then return nil end
	if util.TraceHull({start = p + Vector(0, 0, 20), endpos = p + Vector(0, 0, 21), mins = MINS, maxs = Vector(13, 13, 52), mask = SOLID}).Hit then return nil end

	return p
end

local function drop(p, area)
	local tr = util.TraceHull({start = p + Vector(0, 0, 20), endpos = p - Vector(0, 0, 60), mins = MINS, maxs = Vector(13, 13, area and area:HasAttributes(1) and 25 or 52), mask = SOLID, filter = function(e) return e:GetClass() ~= "navmeshng_t06_walker" end})

	return tr.Hit and not tr.StartSolid and tr.HitPos or nil
end

local function run()
	scout = make(list[1]:GetCenter())
	bots[#bots + 1] = scout
	job:frames(5)

	if opt.pairs then
		for i, q in ipairs(opt.pairs) do pairsLeft[i] = {Vector(q[1], q[2], q[3]), Vector(q[4], q[5], q[6])} end
	elseif opt.links then
		-- every link a body should walk (opt.links = 1: all of them, n: one in n), from up to 60 u before the shared edge to up to 60 u after it, both ends where a body stands
		local n, skipped = 0, 0
		out.mixed = {}

		-- the one-way links instead: opt.oneWay = "gap" (same height, a hole or bad ground between) or "drop" (a fall of more than 40 u), from 60 u before to 60 u after
		for i, a in ipairs(opt.oneWay and list or {}) do
			for _, b in ipairs(a:GetAdjacentAreas()) do
				local a0, a2, b0, b2 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
				local apart = math.max(b0.x - a2.x, a0.x - b2.x, b0.y - a2.y, a0.y - b2.y)
				local ca, cb = a:GetCenter(), b:GetCenter()
				local p, q = a:GetClosestPointOnArea(cb), b:GetClosestPointOnArea(ca)
				local rise = q.z - p.z

				if opt.oneWay == "gap" and apart >= 14 and math.abs(rise) <= 18 or opt.oneWay == "drop" and rise < -40 then
					n = n + 1

					if n % opt.links == 0 then
						p = p + (ca - p) * math.min(1, 60 / math.max(1, p:Distance2D(ca)))
						q = q + (cb - q) * math.min(1, 60 / math.max(1, q:Distance2D(cb)))

						local s, t = drop(p, a), drop(q, b)

						if s and t and math.abs(s.z - p.z) < 30 and math.abs(t.z - q.z) < 30 then pairsLeft[#pairsLeft + 1] = {s, t, a:GetID() .. " -> " .. b:GetID(), {a:GetID(), b:GetID()}}
						else skipped = skipped + 1 end
					end
				end
			end

			if i % 20 == 0 then job:step() end
		end

		for i, a in ipairs(opt.oneWay and {} or list) do
			for _, b in ipairs(a:GetAdjacentAreas()) do
				local a0, a2, b0, b2 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
				local ca, cb = a:GetCenter(), b:GetCenter()
				local axis = (b0.x >= a2.x - 1 or b2.x <= a0.x + 1) and "x" or "y"
				local o = axis == "x" and "y" or "x"
				local lo, hi = math.max(a0[o], b0[o]), math.min(a2[o], b2[o])
				local side = cb[axis] > ca[axis] and 1 or -1
				local ea, eb = side > 0 and a2[axis] or a0[axis], side > 0 and b0[axis] or b2[axis]

				local function at(area, along, across)
					local v = Vector(0, 0, 0)
					v[axis], v[o] = along, across
					v.z = area:GetZ(v)

					return v
				end

				if hi - lo >= 1 and math.abs(ea - eb) < 14 then
					-- the rise along the shared edge: where the engine's path crosses depends on where the body comes from
					local least, most = math.huge, -math.huge
					local wide = hi - lo > 25

					for k = 0, 4 do
						local y = wide and lo + 12.5 + (hi - lo - 25) * k / 4 or (lo + hi) / 2
						local rise = at(b, eb, y).z - at(a, ea, y).z
						least, most = math.min(least, rise), math.max(most, rise)
					end

					if least <= 18 and most > 26 then
						out.mixed[#out.mixed + 1] = string.format("%d -> %d: rise %.0f to %.0f u along the edge %s %.0f, %s %.0f..%.0f z %.0f", a:GetID(), b:GetID(), least, most, axis, ea, o, lo, hi, ca.z)
					end

					if opt.climbs and least > 18 and least <= 58 or not opt.climbs and least <= 18 and most > -40 then
						n = n + 1

						if n % opt.links == 0 then
							local y = wide and math.Clamp(ca[o], lo + 12.5, hi - 12.5) or (lo + hi) / 2
							local p = at(a, ea - side * math.min(60, (a2[axis] - a0[axis]) / 2), y)
							local q = at(b, eb + side * math.min(60, (b2[axis] - b0[axis]) / 2), y)
							local s, t = drop(p, a), drop(q, b)

							if s and t and math.abs(s.z - p.z) < 30 and math.abs(t.z - q.z) < 30 then
								pairsLeft[#pairsLeft + 1] = {s, t, a:GetID() .. " -> " .. b:GetID()}
							else
								skipped = skipped + 1
								out.noBody = out.noBody or {}

								if #out.noBody < 80 then out.noBody[#out.noBody + 1] = string.format("%d -> %d: %s at %s", a:GetID(), b:GetID(), s and "no body stands after the edge" or "no body stands before the edge", f(s and q or p)) end
							end
						end
					end
				end
			end

			if i % 20 == 0 then job:step() end
		end

		out.picked = {links = n, noBody = skipped, walked = #pairsLeft}
	else
		-- by surface, so a floor counts for what it is and not for how it is cut
		local sum, acc = 0, {}

		for i, a in ipairs(list) do sum = sum + a:GetSizeX() * a:GetSizeY() acc[i] = sum end

		local function pick()
			local r, lo, hi = math.random() * sum, 1, #list

			while lo < hi do
				local m = math.floor((lo + hi) / 2)

				if acc[m] < r then lo = m + 1 else hi = m end
			end

			return list[lo]
		end

		local tries, near = 0, 0

		while #pairsLeft < (opt.count or 40) and tries < (opt.count or 40) * 200 do
			tries = tries + 1

			local a, b = pick(), pick()
			local p, q = pointOf(a), pointOf(b)

			if p and q and p:Distance(q) >= (opt.minLen or 400) and p:Distance(q) <= (opt.maxLen or 3000) then
				near = near + 1
				scout:SetPos(p + Vector(0, 0, 2))
				scout.loco:SetVelocity(vector_origin)
				job:frames(4) -- the engine starts the path at the last area the bot knew

				local way, whole = compute(scout, q)

				if way and whole then pairsLeft[#pairsLeft + 1] = {p, q} end
			end

			if tries % 5 == 0 then job:step() end
		end

		out.picked = {tries = tries, inRange = near, withPath = #pairsLeft}
	end

	for i, p in ipairs(opt.links and {} or pairsLeft) do out.pairs[i] = {math.Round(p[1].x), math.Round(p[1].y), math.Round(p[1].z), math.Round(p[2].x), math.Round(p[2].y), math.Round(p[2].z)} end

	local active, nextOne = {}, 1

	local function finish(w, how)
		W[how] = W[how] + 1

		if how ~= "ok" then
			local b, pos = w.bot, w.bot:GetPos()
			local seg = w.way:IsValid() and w.way:GetCurrentGoal() or nil
			local on = navmesh.GetNavArea(pos + Vector(0, 0, 20), 60)
			local segs = w.way:IsValid() and w.way:GetAllSegments() or {}
			local before

			for i, s in ipairs(segs) do
				if seg and s.area == seg.area and s.pos == seg.pos then before = segs[i - 1] end
			end

			local dir = seg and (seg.pos - pos) or vector_origin
			dir.z = 0
			dir:Normalize()

			local top = b.LowBody and LOW or STAND
			local tr = util.TraceHull({start = pos + Vector(0, 0, 19), endpos = pos + Vector(0, 0, 19) + dir * 30, mins = MINS, maxs = top - Vector(0, 0, 19), mask = SOLID, filter = function(e) return e:GetClass() ~= "navmeshng_t06_walker" end})

			out.fails[#out.fails + 1] = {how = how, pair = w.i, link = w.link, at = f(pos), deepest = w.drop and f(w.drop) or nil, seg = seg and string.format("type %d how %d to %s", seg.type, seg.how, f(seg.pos)) or "none",
				from = before and IsValid(before.area) and before.area:GetID(), to = seg and IsValid(seg.area) and seg.area:GetID(), toAttr = seg and IsValid(seg.area) and seg.area:GetAttributes(),
				size = seg and IsValid(seg.area) and string.format("%dx%d", seg.area:GetSizeX(), seg.area:GetSizeY()), on = IsValid(on) and on:GetID() or "none", low = b.LowBody or nil, ground = b.loco:IsOnGround(),
				before = before and f(before.pos), hit = tr.Hit and (tr.HitWorld and "world" or tostring(tr.Entity)) or "free", solid = tr.StartSolid or nil, left = math.Round(w.best), events = b.StuckEvents}
		end

		w.bot:Remove()
	end

	while nextOne <= #pairsLeft or #active > 0 do
		while #active < (opt.bots or 10) and nextOne <= #pairsLeft do
			local i = nextOne
			local p = pairsLeft[i]
			nextOne = nextOne + 1
			W.tried = W.tried + 1

			local at = drop(p[1]) or p[1]
			local b = make(at)
			bots[#bots + 1] = b
			active[#active + 1] = {i = i, bot = b, start = p[1], goal = p[2], link = p[3], via = p[4], t = CurTime(), wait = 6}
		end

		job:frames(1)

		for k = #active, 1, -1 do
			local w = active[k]
			local b = w.bot
			local how

			-- the path is asked for a few ticks after the spawn: before, the bot stands on no area and gets none
			if w.wait and IsValid(b) then
				w.wait = w.wait - 1

				if w.wait <= 0 then
					local way, whole = compute(b, w.goal)
					w.wait = nil

					-- a one-way link is judged only by a path that takes it
					local takes = not w.via

					if way and whole and w.via then
						local last

						for _, s in ipairs(way:GetAllSegments()) do
							local id = IsValid(s.area) and s.area:GetID()

							if last == w.via[1] and id == w.via[2] then takes = true end
							last = id
						end
					end

					if way and whole and not takes then
						W.around = (W.around or 0) + 1
						b:Remove()
						table.remove(active, k)
					elseif way and whole then
						W.whole = W.whole + 1
						W.length = W.length + way:GetLength()
						b.Way, w.way, w.t, w.seen, w.best, w.len = way, way, CurTime(), CurTime(), math.huge, way:GetLength()
						w.segs, w.at = way:GetAllSegments(), 1
					else
						if way then W.partial = W.partial + 1 else W.noPath = W.noPath + 1 end

						out.noWay = out.noWay or {}
						out.noWay[#out.noWay + 1] = string.format("%s: %s -> %s", w.link or w.i, f(w.start), f(w.goal))
						b:Remove()
						table.remove(active, k)
					end
				end
			elseif not IsValid(b) then
				W.removed = (W.removed or 0) + 1
				table.remove(active, k)
			else
				local pos = b:GetPos()
				-- how far the end is, by the segment the follower goes to. The follower's cursor is never moved from here: it steers by it
				local seg = w.way:IsValid() and w.way:GetCurrentGoal()
				local left = math.huge

				if seg then
					left = w.len - seg.distanceFromStart + pos:Distance2D(seg.pos)

					-- the height of the path beside the bot, between the last corner and the next (a long slope is one segment)
					while w.segs[w.at + 1] and w.segs[w.at].distanceFromStart < seg.distanceFromStart - 0.1 do w.at = w.at + 1 end

					local from = (w.segs[w.at - 1] or seg).pos
					local dx, dy = seg.pos.x - from.x, seg.pos.y - from.y
					local len = dx * dx + dy * dy
					local t = len > 1 and math.Clamp(((pos.x - from.x) * dx + (pos.y - from.y) * dy) / len, 0, 1) or 1
					local on = LerpVector(t, from, seg.pos)

					if b.loco:IsOnGround() and on.z - pos.z > 100 and w.under then how = "fell" w.drop = on end

					w.under = on.z - pos.z > 100 -- twice in a row: not the frame of a take-off
				end

				-- the body of a crouch area, from a step before it to a step after
				local low = seg and IsValid(seg.area) and seg.area:HasAttributes(1) or false

				if not low then
					local a = navmesh.GetNavArea(pos + Vector(0, 0, 20), 60)
					low = IsValid(a) and a:HasAttributes(1)
				end

				if low and not b.LowBody then b.LowBody = true b:SetCollisionBounds(MINS, LOW)
				elseif not low and b.LowBody and not util.TraceHull({start = pos + Vector(0, 0, 2), endpos = pos + Vector(0, 0, 2), mins = MINS, maxs = STAND, mask = SOLID, filter = function(e) return e:GetClass() ~= "navmeshng_t06_walker" end}).Hit then
					b.LowBody = false
					b:SetCollisionBounds(MINS, STAND)
				end

				if left < w.best - 10 then w.best, w.seen = left, CurTime() end

				if pos:Distance2D(w.goal) < 40 and math.abs(pos.z - w.goal.z) < 60 then how = "ok"
				elseif not how and CurTime() - w.seen > 5 then how = "stuck"
				elseif not how and CurTime() - w.t > 10 + 3 * w.len / (opt.speed or 200) then how = "late" end

				if how then
					finish(w, how)
					table.remove(active, k)
				end
			end
		end

		job:progress(W.tried / #pairsLeft, W.ok .. " ok of " .. W.tried)
	end

	W.rate = W.whole > 0 and math.Round(W.ok / W.whole, 4) or 0
	W.length = math.Round(W.length)
end

local ok, err = pcall(run)

for _, b in ipairs(bots) do
	if IsValid(b) then b:Remove() end
end

for i = #undo, 1, -1 do undo[i]() end

if not ok then error(err, 0) end

return out
