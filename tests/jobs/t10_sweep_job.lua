-- ROBUSTNESS SWEEP (T10, 2026-12-22): one generation of the product on the map that is loaded, in memory (nothing is saved, no cache read or written), then a sanity check of the mesh that came out,
-- judged by the engine alone (util.TraceLine / TraceHull on the world without its entities, never the generator's own functions). gmod-mcp lua_job, realm server, any map, no player needed. It asserts nothing: it
-- returns the figures, so that a run over many maps shows the outliers (tests/sv_t10_sweep_*_test.lua hold the cases found with it).
-- The options are those of the map-start flow (NB: the grid of navmeshng_fallback_generate_cell, the 26 u grid once when that one is refused).
-- args: maxSeconds (600), memCapMB (2500: the build is cancelled above it), links (1500: links swept with a body), list (6 examples kept per problem), cell (another grid)
-- Returns: areas, links, ladders, seconds, frame = {gap, phase, work} (ms: the longest frame of the server, the phase it fell in, the longest piece of work of the runner), luaMB = {start, peak, after},
--   reach = {spawns, onMesh, share, surface} (areas and floor surface a body reaches from the spawns by the directed links), pieces, biggest, isolated,
--   bad = {zero, notANumber, noFloor, high, buried, solid, outside, deep, sky, toy, overlap, hole, linkBlocked} counts, examples per kind.
--   noFloor = no floor within 64 u under the middle of the area nor within 40 u under a body there (ledge = the middle hangs over a void, a body still has a foot on the floor; onEntity = the floor is
--   an entity); high = the area is more than 18 u above it, whole body; buried = the middle lies inside a brush 18 u over the area; solid = a crouched body
--   (26 x 26 x 45, from 18 u up) does not fit in the middle; deep = more than 64 u of water over the middle; sky = inside the room of the 3D skybox; overlap = two areas on the same floor.

local A = (job and job.args) or {}
local NP, NB = NavMeshNG.NavPrep, NavMeshNG.NavBoot
local LIST = A.list or 6
local out = {map = game.GetMap(), bad = {}, examples = {}, luaMB = {}}
local STEP = 18

local function mb() return math.floor(collectgarbage("count") / 1024) end

local function bad(kind, fmt, ...)
	out.bad[kind] = (out.bad[kind] or 0) + 1

	if out.bad[kind] <= LIST then
		out.examples[kind] = out.examples[kind] or {}
		table.insert(out.examples[kind], string.format(fmt, ...))
	end
end

if NB and NB.Working and NB.Working() then return {map = out.map, error = "the map-start flow is running: navmeshng_navboot must be 0"} end

-- 1. the generation ---------------------------------------------------------------------------------------------------------------------------------
collectgarbage()
collectgarbage()
out.luaMB.start = mb()
out.areasBefore = navmesh.GetNavAreaCount()

local res, why
local peak, gap, gapPhase, work, workPhase, last = 0, 0, nil, 0, nil, SysTime()

local function go(cell)
	local ended
	local started, busy = NP.Start({cell = cell, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true}, function(r, w) res, why, ended = r, w, true end)

	if not started then why = busy return end

	local t0 = SysTime()

	while not ended do
		job:yield()
		local now, m = SysTime(), mb()

		if (now - last) * 1000 > gap then
			local st = NP.Status()
			gap, gapPhase = (now - last) * 1000, st and st.phase or "end"
		end

		last = now
		if m > peak then peak = m end

		if not ended and (now - t0 > (A.maxSeconds or 600) or m > (A.memCapMB or 2500)) then
			out.stopped = m > (A.memCapMB or 2500) and "memory" or "time"
			NP.Cancel()
			job:wait(function() return ended end, 60)
		end
	end
end

last = SysTime()
go(A.cell or NavMeshNG.Cvar("navmeshng_fallback_generate_cell") or NP.FINE_CELL)

if not res and not out.stopped and (A.cell or 13) < NP.COARSE_CELL then
	out.refused = tostring(why)
	go(NP.COARSE_CELL)
end

out.frame = {gap = math.floor(gap), phase = gapPhase, work = res and res.worstFrameMs, workPhase = res and res.worstFramePhase}
out.luaMB.peak = peak

if not res then
	out.error = tostring(why)

	return out
end

-- the passes that follow a generation (blocked marks, slivers, hiding spots) run on the next frames
job:sleep(2)
job:wait(function()
	local NSL, NBK, NR = NavMeshNG.NavSliver, NavMeshNG.NavBlocked, NavMeshNG.NavRepair

	return not (NSL and NSL.Running() or NBK and NBK.Busy() or NR and NR.Running())
end, 60)
job:frames(5)
collectgarbage()
collectgarbage()
out.luaMB.after = mb()
out.cell, out.cells, out.seconds, out.created, out.failed = res.cell, res.cells, math.Round(res.seconds or 0, 2), res.created, res.failed
out.ladders = res.ladders and {found = res.ladders.found, made = res.ladders.made, unjoined = res.ladders.unjoined, refused = res.ladders.refused}
out.seeds = {used = res.seedsUsed, rejected = res.diag and res.diag.seedsRejected, floor = res.seeds and res.seeds.floor, ms = res.seeds and res.seeds.floorStats and res.seeds.floorStats.ms, error = res.seeds and res.seeds.floorStats and res.seeds.floorStats.error}
res = nil

-- 2. the mesh ---------------------------------------------------------------------------------------------------------------------------------------
local list = navmesh.GetAllNavAreas()
local n = #list
out.areas = n

if n == 0 then return out end

local index, adj, hasIn, size = {}, {}, {}, {}
local parent = {}

for i, a in ipairs(list) do index[a:GetID()], parent[i] = i, i end

local function find(x)
	while parent[x] ~= x do parent[x] = parent[parent[x]] x = parent[x] end

	return x
end

out.links = 0

for i, a in ipairs(list) do
	local o = {}

	for _, b in ipairs(a:GetAdjacentAreas()) do
		local j = index[b:GetID()]

		if j then
			o[#o + 1] = j
			hasIn[j] = true
			local ri, rj = find(i), find(j)
			if ri ~= rj then parent[ri] = rj end
		end
	end

	adj[i] = o
	out.links = out.links + #o
	if i % 200 == 0 then job:step() end
end

-- a nav ladder joins its two ends
for i, a in ipairs(list) do
	for _, l in ipairs(a:GetLaddersAtSide(0)) do
		local top = l:GetTopForwardArea()
		local j = IsValid(top) and index[top:GetID()]

		if j then
			adj[i][#adj[i] + 1] = j
			local ri, rj = find(i), find(j)
			if ri ~= rj then parent[ri] = rj end
		end
	end

	if i % 500 == 0 then job:step() end
end

-- the world alone (its brushes, displacements and static props): a door is no wall and no floor
local function world(e) return e:IsWorld() end

local function brushFloor(p, from, to)
	return util.TraceLine({start = p + Vector(0, 0, from), endpos = p - Vector(0, 0, to), mask = MASK_NPCSOLID_BRUSHONLY, filter = world})
end

local lowMins, lowMaxs = Vector(-13, -13, 0), Vector(13, 13, 45 - STEP)

-- the floor under a whole body, not only under its middle: a body stands on a ledge with a foot
local function bodyFloor(p, from, to, any)
	return util.TraceHull({start = p + Vector(0, 0, from), endpos = p - Vector(0, 0, to), mins = lowMins, maxs = Vector(13, 13, 1), mask = MASK_NPCSOLID_BRUSHONLY, filter = not any and world or nil})
end

local function fitsCrouched(p)
	local tr = util.TraceHull({start = p + Vector(0, 0, STEP), endpos = p + Vector(0, 0, STEP), mins = lowMins, maxs = lowMaxs, mask = MASK_NPCSOLID_BRUSHONLY, filter = world})

	return not (tr.StartSolid or tr.Hit)
end

local ES = NavMeshNG.Require("EngineSeeds")
local sky, sealed
if ES and ES.SkyboxBox then sky, sealed = ES.SkyboxBox() end
if not sealed then sky = nil end
out.skybox = sky ~= nil

-- the room of the 3D skybox as the sky brushes alone close it (a nodraw brush of the toy's own buildings is no wall of the room): the areas in it that the generator's box left in
local room
do
	local cam = ents.FindByClass("sky_camera")[1]
	local ends = {}

	for k, v in ipairs(IsValid(cam) and {Vector(-1, 0, 0), Vector(0, -1, 0), Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1)} or {}) do
		local from = cam:GetPos()

		for _ = 1, 64 do
			local tr = util.TraceLine({start = from, endpos = cam:GetPos() + v * 32768, mask = MASK_NPCSOLID_BRUSHONLY, filter = world})

			if not tr.Hit then break end
			if tr.HitSky or string.find(string.lower(tr.HitTexture), "toolsskybox", 1, true) then ends[k] = tr.HitPos break end

			from = tr.HitPos + v * 2
		end
	end

	if ends[1] and ends[2] and ends[3] and ends[4] and ends[5] then
		room = {ends[1].x, ends[2].y, cam:GetPos().z - 1024, ends[3].x, ends[4].y, ends[5].z}
		out.skyRoom = string.format("%d x %d, the box of the generator %s", room[4] - room[1], room[5] - room[2], sky and string.format("%d x %d", sky[4] - sky[1], sky[5] - sky[2]) or "none")

		-- a player who starts in it: the map is played in there, it is no toy
		for _, p in ipairs(NP.SpawnPoints()) do
			if p[1] > room[1] and p[1] < room[4] and p[2] > room[2] and p[2] < room[5] and p[3] > room[3] and p[3] < room[6] then room = nil break end
		end
	end
end
local surface = {}

for i, a in ipairs(list) do
	local c = a:GetCenter()
	local w, h = a:GetSizeX(), a:GetSizeY()
	surface[i] = w * h
	local at = string.format("area %d at %d %d %d (%.1f x %.1f)", a:GetID(), c.x, c.y, c.z, w, h)
	local r = find(i)
	size[r] = (size[r] or 0) + 1

	if not (c.x == c.x and c.y == c.y and c.z == c.z and w == w and h == h) then
		bad("notANumber", "%s", at)
	elseif w < 1 or h < 1 then
		bad("zero", "%s", at)
	else
		local tr = brushFloor(c, STEP, 64)

		if tr.StartSolid then
			bad("buried", "%s", at)
		elseif not tr.Hit then
			-- the middle over a void with a foot on the ledge; a brush entity that is a wall for the generator is a floor for it as well (func_brush): not the world's, still a floor
			if bodyFloor(c, STEP, 40).Hit then out.ledge = (out.ledge or 0) + 1 elseif bodyFloor(c, STEP, 40, true).Hit then out.onEntity = (out.onEntity or 0) + 1 else bad("noFloor", "%s", at) end
		else
			local dz = c.z - tr.HitPos.z
			if dz > STEP and not bodyFloor(c, STEP, STEP).Hit then bad("high", "%s, %.1f u over the floor", at, dz) end
			if not fitsCrouched(Vector(c.x, c.y, math.max(c.z, tr.HitPos.z))) then bad("solid", "%s", at) end
		end

		if not util.IsInWorld(c + Vector(0, 0, 30)) then bad("outside", "%s", at) end
		if bit.band(util.PointContents(c + Vector(0, 0, 66)), MASK_WATER) ~= 0 then bad("deep", "%s", at) end
		if sky and c.x > sky[1] and c.x < sky[4] and c.y > sky[2] and c.y < sky[5] and c.z > sky[3] and c.z < sky[6] then bad("sky", "%s", at) end
		if room and c.x > room[1] and c.x < room[4] and c.y > room[2] and c.y < room[5] and c.z > room[3] and c.z < room[6] then bad("toy", "%s", at) end
	end

	if #adj[i] == 0 and not hasIn[i] then
		out.isolated = (out.isolated or 0) + 1
		out.examples.isolated = out.examples.isolated or {}
		if out.isolated % 97 == 1 and #out.examples.isolated < LIST then table.insert(out.examples.isolated, at) end
	end

	if i % 50 == 0 then job:step() end
end

out.isolated = out.isolated or 0
out.pieces, out.biggest = 0, 0
for _, s in pairs(size) do out.pieces = out.pieces + 1 out.biggest = math.max(out.biggest, s / n) end
out.biggest = math.Round(out.biggest, 3)

-- 3. two areas on the same floor ---------------------------------------------------------------------------------------------------------------------
do
	local BOX, grid = 256, {}

	for i, a in ipairs(list) do
		local p, q = a:GetCorner(0), a:GetCorner(2)

		for gx = math.floor(p.x / BOX), math.floor(q.x / BOX) do
			for gy = math.floor(p.y / BOX), math.floor(q.y / BOX) do
				local k = gx .. " " .. gy
				local g = grid[k]
				if not g then g = {} grid[k] = g end

				for _, j in ipairs(g) do
					local b = list[j]
					local p2, q2 = b:GetCorner(0), b:GetCorner(2)
					local x0, x1, y0, y1 = math.max(p.x, p2.x), math.min(q.x, q2.x), math.max(p.y, p2.y), math.min(q.y, q2.y)

					-- each pair once: in the box that holds the corner of the common part
					if x1 - x0 > 2 and y1 - y0 > 2 and math.floor(x0 / BOX) == gx and math.floor(y0 / BOX) == gy then
						local m = Vector((x0 + x1) / 2, (y0 + y1) / 2, 0)
						local dz = math.abs(a:GetZ(m) - b:GetZ(m))
						if dz < STEP then bad("overlap", "areas %d and %d at %d %d %d, %.1f x %.1f, %.1f u apart", a:GetID(), b:GetID(), m.x, m.y, a:GetZ(m), x1 - x0, y1 - y0, dz) end
					end
				end

				g[#g + 1] = i
			end
		end

		if i % 50 == 0 then job:step() end
	end
end

-- 4. the reach from the spawns -----------------------------------------------------------------------------------------------------------------------
do
	local seen, queue, qh, on = {}, {}, 1, 0
	local spawns = {}

	for _, e in ipairs(ents.GetAll()) do
		local c = e:GetClass()
		if string.StartWith(c, "info_player_") or c == "gmod_player_start" then spawns[#spawns + 1] = e:GetPos() end
	end

	for _, p in ipairs(spawns) do
		local tr = util.TraceLine({start = p + Vector(0, 0, 8), endpos = p - Vector(0, 0, 4000), mask = MASK_SOLID_BRUSHONLY})
		local q = tr.Hit and not tr.StartSolid and tr.HitPos or p
		local a = navmesh.GetNavArea(q + Vector(0, 0, 8), 40) or navmesh.GetNearestNavArea(q + Vector(0, 0, 8), false, 80, false, true)
		local i = a and index[a:GetID()]

		if i then
			on = on + 1
			if not seen[i] then seen[i] = true queue[#queue + 1] = i end
		else
			out.examples.spawnOff = out.examples.spawnOff or {}
			if #out.examples.spawnOff < LIST then table.insert(out.examples.spawnOff, string.format("%d %d %d", p.x, p.y, p.z)) end
		end
	end

	local reached, total = 0, 0

	while qh <= #queue do
		local i = queue[qh]
		qh = qh + 1
		reached = reached + surface[i]

		for _, j in ipairs(adj[i]) do
			if not seen[j] then seen[j] = true queue[#queue + 1] = j end
		end

		if qh % 400 == 0 then job:step() end
	end

	for i = 1, n do total = total + surface[i] end

	out.reach = {spawns = #spawns, onMesh = on, share = on > 0 and math.Round(#queue / n, 3) or nil, surface = on > 0 and math.Round(reached / total, 3) or nil}
end

-- 5. a strip of walkable floor that no area covers between two areas that are linked (each pair once): bad.hole, and the floor they leave open (u^2)
for i, a in ipairs(list) do
	for _, j in ipairs(adj[i]) do
		local b = list[j]
		local p, q, p2, q2 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
		local gx, gy = math.max(p.x, p2.x) - math.min(q.x, q2.x), math.max(p.y, p2.y) - math.min(q.y, q2.y)

		if j > i and math.max(gx, gy) > 7 and math.max(gx, gy) < 20 and math.min(gx, gy) < -7 then
			local m = Vector((math.max(p.x, p2.x) + math.min(q.x, q2.x)) / 2, (math.max(p.y, p2.y) + math.min(q.y, q2.y)) / 2, 0)
			m.z = a:GetZ(m)
			local tr = brushFloor(m, STEP, STEP)

			if tr.Hit and not tr.StartSolid and fitsCrouched(tr.HitPos) and math.abs(b:GetZ(m) - m.z) <= STEP and not navmesh.GetNavArea(tr.HitPos + Vector(0, 0, 4), 30) then
				out.holeFloor = math.floor((out.holeFloor or 0) + gx * gy * -1)
				bad("hole", "areas %d and %d at %d %d %d, %.1f u wide, %.1f long", a:GetID(), b:GetID(), m.x, m.y, m.z, math.max(gx, gy), -math.min(gx, gy))
			end
		end
	end

	if i % 50 == 0 then job:step() end
end

-- 6. a body across the links, a sample -------------------------------------------------------------------------------------------------------------
do
	local pairsOf, k = {}, 0
	for i = 1, n do for _, j in ipairs(adj[i]) do k = k + 1 pairsOf[k] = {i, j} end end
	local want, stepBy = A.links or 1500, 1
	if k > want then stepBy = k / want end
	local tested = 0
	local hull = {mask = MASK_NPCSOLID_BRUSHONLY, mins = Vector(-13, -13, STEP), maxs = Vector(13, 13, 45), filter = world}

	for s = 1, k, stepBy do
		local a, b = list[pairsOf[math.floor(s)][1]], list[pairsOf[math.floor(s)][2]]
		local p, q, p2, q2 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
		local x0, x1, y0, y1 = math.max(p.x, p2.x), math.min(q.x, q2.x), math.max(p.y, p2.y), math.min(q.y, q2.y)
		local alongX = x1 - x0 > y1 - y0
		local lo, hi = alongX and x0 or y0, alongX and x1 or y1

		if hi - lo >= 1 and math.max(alongX and y0 - y1 or x0 - x1, 0) < 2 then
			local at = alongX and (y0 + y1) / 2 or (x0 + x1) / 2
			local dir = alongX and (b:GetCenter().y > a:GetCenter().y and 1 or -1) or (b:GetCenter().x > a:GetCenter().x and 1 or -1)
			local free, flat = false, true

			for t = 1, 9 do
				local v = lo + (hi - lo) * t / 10
				local from = alongX and Vector(v, at - dir * 13, 0) or Vector(at - dir * 13, v, 0)
				local to = alongX and Vector(v, at + dir * 13, 0) or Vector(at + dir * 13, v, 0)
				from.z, to.z = a:GetZ(from) + 1, b:GetZ(to) + 1
				if math.abs(from.z - to.z) > STEP then flat = false break end
				hull.start, hull.endpos = from, to
				local tr = util.TraceHull(hull)
				if not (tr.Hit or tr.StartSolid) then free = true break end
			end

			if flat then
				tested = tested + 1
				if not free then bad("linkBlocked", "areas %d -> %d at %s, edge %.1f u", a:GetID(), b:GetID(), tostring(a:GetClosestPointOnArea(b:GetCenter())), hi - lo) end
			end
		end

		job:step()
	end

	out.linksTested = tested
end

out.finished = true

return out
