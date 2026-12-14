-- NAVMESH QUALITY ANALYSER (NavMeshNG research). Read-only: it never changes the navmesh or the map.
-- Run with gmod-mcp:  lua_job realm=server path=<worktree>\tools\navmesh\analyse.lua timeout_s=900 slice_ms=30
--   args (all optional): {tag = "stock", pairs = 200, spots = {{x,y,z,name}, ...}, out = true, hull = 13, height = 72, step = 18, jump = 58}
-- It measures, for the navmesh loaded on the current map (the engine's .nav, or areas built at run time):
--   AREAS   center_solid   the point 4 u above the area center is inside world solid (PointContents & MASK_NPCSOLID_BRUSHONLY)
--           corner_solid   same for a corner (count of corners per area)
--           center_hull    a standing soldier hull (26x26, from step height 18 to 72 above the floor) does not fit at the center
--           corner_hull    the same hull, moved 13 u inside each corner, does not fit (count per area: the soldier cannot stand there)
--           buried         the floor trace down from 20 u above the center starts in solid (area under rock / inside a wall)
--           z_off          the floor under the center is more than 8 u away from the area's own z (above: area sunk; below: floating)
--           hanging        no floor within 64 u under the center (area in the air)
--           corner_z_off   worst |floor - area z| at the 4 corners (planar approximation of a slope / an edge over a drop)
--           sliver         min(size x, size y) < 26 (narrower than the soldier), tiny = both < 26
--           overlap        two areas whose XY rectangles overlap by > 1 u and whose z at the overlap differ by < 50 u
--           dead_end       one neighbour (in or out); isolated: none
--   LINKS   (every outgoing connection A -> B, through the portal: pB = closest point of B to A's center, pA = closest point of A to pB)
--           walk_fail      a soldier hull swept center(A) -> pA -> pB -> center(B) (bottom raised by the step height; a rise above the step
--                          is climbed first) hits world solid: through a wall, under a ceiling...
--           cross_fail     the short sweep pA -> pB alone hits (the link itself crosses a wall / terrain edge); NOT counted for a DROP (one-way, down over a step): ng5, a fall is
--                          judged by its own rule, drop_fail (hull across at the ledge height, then straight down onto B, see dropFail), and link_drop / link_jump count the kinds
--           one_way        B is not connected back to A; one_way_flat = the height change is under the step height (should be two-way),
--                          one_way_jumpable = a rise <= jump height back (a nextbot could come back), else a real drop
--           missing        an edge point of A has another area B within 14 or 40 u outside the edge, at the same height (<= step), with a
--                          free hull sweep AND continuous floor (a trace every 8 u), and A is not connected to B (missing link across an
--                          opening); missing_14 / missing_40 split it by reach (a first version without the floor test counted gaps over drops)
--   GRAPH   components (undirected, ladders included), main component size; from the area nearest a player spawn: areas it cannot reach
--           (forward) and TRAPS (areas reachable from it from which it cannot be reached back)
--   PATHS   `pairs` random start/goal points in the main strongly connected part (scc_main); engine Path("Follow") computed for a non-thinking soldier (NavMeshNG) or
--           any nextbot (default cost); every path point tested (in solid, hull fit) and every leg between two points swept with the hull.
-- Result: a summary table (returned) and the full detail written to data/navmeshng_navmesh_research/<map>_<tag>.json (copy it out and delete it:
-- data/ is shared with the owner's game). Masks: world only (MASK_NPCSOLID_BRUSHONLY): props are ignored on purpose (they move).

local A = (job and job.args) or {}
local TAG = A.tag or "stock"
local HALF = A.hull or 13
local HEIGHT = A.height or 72
local STEP = A.step or 18
local JUMP = A.jump or 58
local PAIRS = A.pairs or 200
local MASK = MASK_NPCSOLID_BRUSHONLY
local MAXLIST = A.maxlist or 400
local UP = Vector(0, 0, 1)

local function step()
	if job then job:step() end
end

local function progress(d, t, m)
	if job then job:progress(d, t, m) end
end

local tr = {}
local trH = {mask = MASK, output = tr, mins = Vector(-HALF, -HALF, STEP), maxs = Vector(HALF, HALF, HEIGHT)}
local trL = {mask = MASK, output = tr}

local function hullAt(p)
	trH.start = p
	trH.endpos = p
	util.TraceHull(trH)
	return tr.StartSolid or tr.Hit
end

local function sweep(a, b)
	-- returns nil when free, else "start" (starts in solid) or the hit fraction
	local dz = b.z - a.z

	if dz > STEP then -- climb first, then go across
		local up = Vector(a.x, a.y, b.z)
		trH.start, trH.endpos = a, up
		util.TraceHull(trH)
		if tr.StartSolid then return "start", tr.HitPos end
		if tr.Hit then return tr.Fraction, tr.HitPos end
		a = up
	end

	trH.start, trH.endpos = a, b
	util.TraceHull(trH)
	if tr.StartSolid then return "start", tr.HitPos end
	if tr.Hit then return tr.Fraction, tr.HitPos end
	return nil
end

local function solidAt(p)
	return bit.band(util.PointContents(p), MASK) ~= 0
end

-- ng5 item 3: which rule judges a link (NG.LinkRule: two-way or within a step = walk; one-way down over a step = drop; one-way up over a step = jump). The walk rule sweeps pA -> pB
-- horizontally, which a fall is not: a drop is judged by its own rule below (dropFail). A jump up is already judged right by sweep(): it climbs first, then crosses at the landing height.
local NGR = NavMeshNG and NavMeshNG.NavGen
if not NGR and include then
	pcall(include, "navmeshng/navgen/sv_navgen.lua")
	NGR = NavMeshNG and NavMeshNG.NavGen
end

local function ruleOf(dz, oneWay)
	if A.rule == false then return "walk" end -- args.rule = false: judge every link by the walk rule, as before ng5 (to compare)
	if NGR and NGR.LinkRule then return NGR.LinkRule(dz, oneWay, STEP) end
	if not oneWay or math.abs(dz) <= STEP then return "walk" end

	return dz < 0 and "drop" or "jump"
end

-- A DROP: the soldier walks off the ledge and falls onto B. The landing is the point of B nearest to the spot one body (26 u) past the edge point pA in the direction of B (the generator
-- lands the fall two cells out for the same reason: the 26 u hull still overlaps the ledge face at one cell); the hull must cross at the ledge height from pA to above the landing, then fall
-- straight down onto it. Returns nil when the fall is free, else why: "off" (B has no floor within 13 u of that spot) or "blocked".
local function dropFail(b, pA, pB)
	local dx, dy = pB.x - pA.x, pB.y - pA.y
	local len = math.sqrt(dx * dx + dy * dy)

	-- the two areas overlap in plan (a ledge over a lower floor, stacked decks): the fall is straight down
	if len < 1 then return sweep(pA, pB) and "blocked" or nil end

	local q = Vector(pA.x + dx / len * 26, pA.y + dy / len * 26, pB.z)
	local land = b:GetClosestPointOnArea(q)

	if math.sqrt((land.x - q.x) ^ 2 + (land.y - q.y) ^ 2) > 13 then return "off" end

	local above = Vector(land.x, land.y, pA.z)

	if sweep(pA, above) or sweep(above, land) then return "blocked" end

	return nil
end

local function floorUnder(p)
	trL.start = p + UP * 20
	trL.endpos = p - UP * 64
	util.TraceLine(trL)
	if tr.StartSolid then return "buried" end
	if not tr.Hit then return nil end
	return tr.HitPos.z
end

local function v3(p)
	return {math.Round(p.x), math.Round(p.y), math.Round(p.z)}
end

local map = game.GetMap()
local t0 = SysTime()
local areas = navmesh.GetAllNavAreas()
local n = #areas
local idx = {}

for i, a in ipairs(areas) do
	idx[a:GetID()] = i
end

local S = {map = map, tag = TAG, areas = n, loaded = navmesh.IsLoaded(), hull = {HALF * 2, HEIGHT, STEP}, counts = {}, lists = {}}
local C = S.counts

local function count(k, v)
	C[k] = (C[k] or 0) + (v or 1)
end

local function list(k, item)
	local l = S.lists[k]

	if not l then
		l = {}
		S.lists[k] = l
	end

	if #l < MAXLIST then
		l[#l + 1] = item
	end
end

-- per-area defect flags, for the spot analysis
local flags = {}

local function flag(i, k)
	local f = flags[i]

	if not f then
		f = {}
		flags[i] = f
	end

	f[k] = (f[k] or 0) + 1
end

-- 1. AREAS ------------------------------------------------------------------------------------------------------------------------
local minSizeHist = {["<13"] = 0, ["13-25"] = 0, ["25-26"] = 0, ["26-50"] = 0, ["50-100"] = 0, [">=100"] = 0}
local totalArea = 0

for i, a in ipairs(areas) do
	local c = a:GetCenter()
	local sx, sy = a:GetSizeX(), a:GetSizeY()
	local mn = math.min(sx, sy)
	totalArea = totalArea + sx * sy
	local bucket = mn < 13 and "<13" or mn < 25 and "13-25" or mn < 26 and "25-26" or mn < 50 and "26-50" or mn < 100 and "50-100" or ">=100"
	minSizeHist[bucket] = minSizeHist[bucket] + 1

	if mn < HALF * 2 then
		count("sliver")
		flag(i, "sliver")
		list("sliver", {a:GetID(), v3(c), math.Round(sx), math.Round(sy)})

		if math.max(sx, sy) < HALF * 2 then
			count("tiny")
		end
	end

	if solidAt(c + UP * 4) then
		count("center_solid")
		flag(i, "center_solid")
		list("center_solid", {a:GetID(), v3(c)})
	end

	if hullAt(c) then
		count("center_hull")
		flag(i, "center_hull")
		list("center_hull", {a:GetID(), v3(c), math.Round(sx), math.Round(sy)})
	end

	local cs, ch, worstZ = 0, 0, 0

	for k = 0, 3 do
		local p = a:GetCorner(k)

		if solidAt(p + UP * 4) then
			cs = cs + 1
		end

		-- the soldier's center can come no closer than HALF to the area's corner when it stands inside the area
		local q = Vector(p.x + math.Clamp(c.x - p.x, -HALF, HALF), p.y + math.Clamp(c.y - p.y, -HALF, HALF), 0)
		q.z = a:GetZ(q)

		if hullAt(q) then
			ch = ch + 1
		end

		local inset = Vector(p.x + math.Clamp(c.x - p.x, -1, 1), p.y + math.Clamp(c.y - p.y, -1, 1), 0)
		inset.z = a:GetZ(inset)
		local f = floorUnder(inset)

		if isnumber(f) then
			worstZ = math.max(worstZ, math.abs(f - inset.z))
		elseif f == nil then
			worstZ = math.max(worstZ, 64)
		end
	end

	if cs > 0 then
		count("corner_solid")
		count("corner_solid_corners", cs)
		flag(i, "corner_solid")
		list("corner_solid", {a:GetID(), v3(c), cs})
	end

	if ch > 0 then
		count("corner_hull")
		count("corner_hull_corners", ch)
		flag(i, "corner_hull")

		if ch == 4 then
			count("corner_hull_all4")
		end
	end

	if worstZ > 16 then
		count("corner_z_off")
		flag(i, "corner_z_off")
		list("corner_z_off", {a:GetID(), v3(c), math.Round(worstZ)})
	end

	local f = floorUnder(c)

	if f == "buried" then
		count("buried")
		flag(i, "buried")
		list("buried", {a:GetID(), v3(c)})
	elseif f == nil then
		if not a:IsUnderwater() then
			count("hanging")
			flag(i, "hanging")
			list("hanging", {a:GetID(), v3(c)})
		end
	else
		local dz = f - c.z

		if math.abs(dz) > 8 then
			count("z_off")
			flag(i, "z_off")
			list("z_off", {a:GetID(), v3(c), math.Round(dz)})
		end
	end

	if i % 200 == 0 then
		progress(i, n, "areas")
	end

	step()
end

S.min_size_hist = minSizeHist
S.total_area_su = math.Round(totalArea)

-- 2. LINKS ----------------------------------------------------------------------------------------------------------------------
local nLinks = 0
local undirected = {}

for i = 1, n do
	undirected[i] = {}
end

for i, a in ipairs(areas) do
	local ca = a:GetCenter()

	for _, b in ipairs(a:GetAdjacentAreas()) do
		local j = idx[b:GetID()]

		if j then
			nLinks = nLinks + 1
			undirected[i][j] = true
			undirected[j][i] = true
			local cb = b:GetCenter()
			local pB = b:GetClosestPointOnArea(ca)
			local pA = a:GetClosestPointOnArea(pB)
			local oneWayLink = not b:IsConnected(a)
			local rule = ruleOf(pB.z - pA.z, oneWayLink)
			local cross

			if rule == "drop" then
				count("link_drop")

				local why = dropFail(b, pA, pB)

				if why then
					count("drop_fail")
					flag(i, "drop_fail")
					list("drop_fail", {a:GetID(), b:GetID(), v3(pA), v3(pB), why})
				end
			else
				if rule == "jump" then count("link_jump") end

				cross = sweep(pA, pB)
			end

			if cross then
				count("cross_fail")
				flag(i, "cross_fail")
				list("cross_fail", {a:GetID(), b:GetID(), v3(pA), v3(pB), cross == "start" and "start" or math.Round(cross, 2)})
			end

			local w1 = sweep(ca, pA)
			local w3 = not w1 and sweep(pB, cb)

			if w1 or w3 or cross then
				count("walk_fail")
				flag(i, "walk_fail")

				if (w1 == "start") or (w3 == "start") then
					count("walk_fail_startsolid")
				end
			end

			if oneWayLink then
				count("one_way")
				local dz = pB.z - pA.z -- height change going A -> B

				if math.abs(dz) <= STEP then
					count("one_way_flat")
					flag(i, "one_way_flat")
					list("one_way_flat", {a:GetID(), b:GetID(), v3(pA), math.Round(dz)})
				elseif dz < 0 and -dz <= JUMP then
					count("one_way_jumpable")
				else
					count("one_way_drop")
					list("one_way_drop", {a:GetID(), b:GetID(), v3(pA), math.Round(dz)}) -- positions, so delta.py can match the drops of two meshes (A4 I3)
				end
			end
		end
	end

	-- ladders count as links for the graph
	for _, lad in ipairs(a:GetLadders()) do
		for _, other in ipairs({lad:GetTopForwardArea(), lad:GetTopLeftArea(), lad:GetTopRightArea(), lad:GetTopBehindArea(), lad:GetBottomArea()}) do
			if IsValid(other) then
				local j = idx[other:GetID()]

				if j and j ~= i then
					undirected[i][j] = true
					undirected[j][i] = true
				end
			end
		end
	end

	if i % 200 == 0 then
		progress(i, n, "links")
	end

	step()
end

S.links = nLinks

-- the floor is continuous from a to b (a trace down every 8 u finds ground within the step height of the straight line): no gap, no drop
local function floorAlong(a, b)
	local d = b - a
	local n = math.max(1, math.ceil(d:Length2D() / 8))

	for k = 0, n do
		local p = a + d * (k / n)
		local f = floorUnder(p)

		if not isnumber(f) or math.abs(f - p.z) > STEP then
			return false
		end
	end

	return true
end

-- 3. MISSING LINKS --------------------------------------------------------------------------------------------------------------
local missingSeen = {}
local DIRS = {[0] = Vector(0, -1, 0), Vector(1, 0, 0), Vector(0, 1, 0), Vector(-1, 0, 0)} -- NORTH (-y), EAST, SOUTH, WEST

for i, a in ipairs(areas) do
	local nw, se = a:GetCorner(0), a:GetCorner(2)

	for d = 0, 3 do
		local dir = DIRS[d]
		local horizontal = d == 0 or d == 2
		local from = horizontal and nw.x or nw.y
		local to = horizontal and se.x or se.y
		local fixed = (d == 0 and nw.y) or (d == 2 and se.y) or (d == 1 and se.x) or nw.x
		local len = to - from
		local nSamples = math.max(1, math.floor(len / 25))

		for s = 1, nSamples do
			local t = from + len * (s - 0.5) / nSamples
			local e = horizontal and Vector(t, fixed, 0) or Vector(fixed, t, 0)
			e.z = a:GetZ(e)

			for _, reach in ipairs({14, 40}) do
				local q = e + dir * reach
				local b = navmesh.GetNavArea(q + UP * (STEP + 2), STEP + 40)

				if b and b ~= a and not a:IsConnected(b) then
					local j = idx[b:GetID()]
					local key = j and (i * 100000 + j)

					if j and not missingSeen[key] then
						q.z = b:GetZ(q)

						if math.abs(q.z - e.z) <= STEP and not sweep(e - dir * HALF + UP, q + dir * HALF + UP) and floorAlong(e, q) then
							missingSeen[key] = true
							count("missing")
							count("missing_" .. reach)
							flag(i, "missing")
							list("missing", {a:GetID(), b:GetID(), v3(e), reach})
						end
					end

					break
				end
			end
		end
	end

	if i % 200 == 0 then
		progress(i, n, "missing links")
	end

	step()
end

-- 4. OVERLAPS -------------------------------------------------------------------------------------------------------------------
local CELL = 256
local grid = {}

for i, a in ipairs(areas) do
	local nw, se = a:GetCorner(0), a:GetCorner(2)

	for gx = math.floor(nw.x / CELL), math.floor(se.x / CELL) do
		for gy = math.floor(nw.y / CELL), math.floor(se.y / CELL) do
			local k = gx * 65536 + gy
			local cell = grid[k]

			if not cell then
				cell = {}
				grid[k] = cell
			end

			cell[#cell + 1] = i
		end
	end
end

local overlapSeen = {}

for _, cell in pairs(grid) do
	for x = 1, #cell do
		local i = cell[x]
		local a = areas[i]
		local anw, ase = a:GetCorner(0), a:GetCorner(2)

		for y = x + 1, #cell do
			local j = cell[y]
			local key = math.min(i, j) * 100000 + math.max(i, j)

			if not overlapSeen[key] then
				local b = areas[j]
				local bnw, bse = b:GetCorner(0), b:GetCorner(2)
				local ox = math.min(ase.x, bse.x) - math.max(anw.x, bnw.x)
				local oy = math.min(ase.y, bse.y) - math.max(anw.y, bnw.y)

				if ox > 1 and oy > 1 then
					overlapSeen[key] = true
					local m = Vector((math.min(ase.x, bse.x) + math.max(anw.x, bnw.x)) / 2, (math.min(ase.y, bse.y) + math.max(anw.y, bnw.y)) / 2, 0)

					if math.abs(a:GetZ(m) - b:GetZ(m)) < 50 then
						count("overlap")
						flag(i, "overlap")
						flag(j, "overlap")
						list("overlap", {a:GetID(), b:GetID(), v3(Vector(m.x, m.y, a:GetZ(m))), math.Round(ox), math.Round(oy)})
					end
				end
			end
		end

		step()
	end
end

-- 5. GRAPH ----------------------------------------------------------------------------------------------------------------------
local comp = {}
local comps = {}

for i = 1, n do
	if not comp[i] then
		local id = #comps + 1
		local size = 0
		local stack = {i}
		comp[i] = id

		while #stack > 0 do
			local k = table.remove(stack)
			size = size + 1

			for j in pairs(undirected[k]) do
				if not comp[j] then
					comp[j] = id
					stack[#stack + 1] = j
				end
			end
		end

		comps[id] = size
	end

	step()
end

local mainId, mainSize = 1, 0

for id, size in ipairs(comps) do
	if size > mainSize then
		mainId, mainSize = id, size
	end
end

local deg = {}

for i = 1, n do
	local d = 0

	for _ in pairs(undirected[i]) do
		d = d + 1
	end

	deg[i] = d

	if d == 0 then
		count("isolated")
		flag(i, "isolated")
	elseif d == 1 then
		count("dead_end")
		flag(i, "dead_end")
	end
end

local sizes = {}

for _, size in ipairs(comps) do
	sizes[#sizes + 1] = size
end

table.sort(sizes, function(x, y) return x > y end)
S.components = #comps
S.main_component = mainSize
S.outside_main = n - mainSize
S.component_sizes_top = {unpack(sizes, 1, math.min(10, #sizes))}

-- directed reachability. Ladders count both ways.
local function outs(a)
	local t = a:GetAdjacentAreas()

	for _, lad in ipairs(a:GetLadders()) do
		for _, o in ipairs({lad:GetTopForwardArea(), lad:GetTopLeftArea(), lad:GetTopRightArea(), lad:GetTopBehindArea(), lad:GetBottomArea()}) do
			if IsValid(o) then t[#t + 1] = o end
		end
	end

	return t
end

local function ins(a)
	local t = a:GetIncomingConnections()

	for _, b in ipairs(a:GetAdjacentAreas()) do
		if b:IsConnected(a) then t[#t + 1] = b end
	end

	for _, lad in ipairs(a:GetLadders()) do
		for _, o in ipairs({lad:GetTopForwardArea(), lad:GetTopLeftArea(), lad:GetTopRightArea(), lad:GetTopBehindArea(), lad:GetBottomArea()}) do
			if IsValid(o) then t[#t + 1] = o end
		end
	end

	return t
end

local function bfs(s, getter)
	local set = {[s] = true}
	local queue, head = {s}, 1

	while head <= #queue do
		local k = queue[head]
		head = head + 1

		for _, b in ipairs(getter(areas[k])) do
			local j = idx[b:GetID()]

			if j and not set[j] then
				set[j] = true
				queue[#queue + 1] = j
			end
		end

		step()
	end

	return set
end

-- (a) from the area under the first player spawn: how much it reaches, and the TRAPS (reached, but no way back)
local spawn = ents.FindByClass("info_player_start")[1] or ents.FindByClass("info_player_deathmatch")[1] or player.GetAll()[1]
local seedArea = IsValid(spawn) and navmesh.GetNearestNavArea(spawn:GetPos(), false, 400, false, false)

if seedArea and idx[seedArea:GetID()] then
	local s = idx[seedArea:GetID()]
	local fwd, back = bfs(s, outs), bfs(s, ins)
	local nf, traps = 0, 0

	for i = 1, n do
		if fwd[i] then
			nf = nf + 1

			if not back[i] then
				traps = traps + 1
				flag(i, "trap")
				list("trap", {areas[i]:GetID(), v3(areas[i]:GetCenter())})
			end
		end
	end

	S.seed_area = seedArea:GetID()
	S.reachable_from_spawn = nf
	S.traps = traps
end

-- (b) the strongly connected part around the best-linked area of the main component ("hub"): every area of it can reach every other.
-- Random path pairs are drawn from it, so a failed path means the PATH SEARCH refused a way the graph has.
local hub, hubDeg = nil, -1

for i = 1, n do
	if comp[i] == mainId and deg[i] > hubDeg and not areas[i]:IsUnderwater() then
		hub, hubDeg = i, deg[i]
	end
end

local scc = {}

if hub then
	local f, b = bfs(hub, outs), bfs(hub, ins)
	local size = 0

	for i in pairs(f) do
		if b[i] then
			scc[i] = true
			size = size + 1
		end
	end

	S.scc_main = size
	S.scc_main_pct = math.Round(100 * size / math.max(n, 1), 1)
end


-- 6. PATHS ----------------------------------------------------------------------------------------------------------------------
local P = {pairs = 0, computed = 0, failed = 0, bad_paths = 0, bad_points = 0, bad_legs = 0, points = 0, legs = 0, length = 0}
local bot

if PAIRS > 0 then
	if NavMeshNG and NavMeshNG.API and NavMeshNG.API.Spawn then
		bot = NavMeshNG.API.Spawn(areas[1]:GetCenter(), Angle(0, 0, 0), {brain = false})
	end

	if IsValid(bot) then
		local mainList = {}

		for i = 1, n do
			if scc[i] and not areas[i]:IsUnderwater() then
				mainList[#mainList + 1] = i
			end
		end

		local path = Path("Follow")
		math.randomseed(A.seed or 12345)

		for p = 1, PAIRS do
			local sa = areas[mainList[math.random(#mainList)]]
			local ga = areas[mainList[math.random(#mainList)]]
			local sp, gp = sa:GetCenter(), ga:GetCenter()
			if not IsValid(bot) then -- killed by the map (a trigger_hurt, a fall): take another one
				bot = NavMeshNG.API.Spawn(sp + UP * 2, Angle(0, 0, 0), {brain = false})
				P.respawned = (P.respawned or 0) + 1
				if job then job:frames(3) end
			end

			bot:SetPos(sp + UP * 2)
			bot:ClearLastKnownArea()
			if job then
				job:frames(2)
				-- the path starts from the bot's LAST KNOWN area: wait until it is the start area (a stale one gives another path)
				job:wait(function() return IsValid(bot) and bot:GetLastKnownArea() == sa end, 1)
			end
			if not IsValid(bot) then P.failed = P.failed + 1 continue end
			if bot:GetLastKnownArea() ~= sa then P.stale_start = (P.stale_start or 0) + 1 end
			P.pairs = P.pairs + 1
			local ok = path:Compute(bot, gp)

			if ok and path:IsValid() then
				P.computed = P.computed + 1
				P.length = P.length + path:GetLength()
				local segs = path:GetAllSegments()
				local bad = false
				local prev

				for k, seg in ipairs(segs) do
					local pos = seg.pos
					P.points = P.points + 1

					if solidAt(pos + UP * 4) or hullAt(pos) then
						P.bad_points = P.bad_points + 1
						bad = true

						if #(S.lists.path_point or {}) < MAXLIST then
							list("path_point", {v3(pos), IsValid(seg.area) and seg.area:GetID() or -1, seg.type, solidAt(pos + UP * 4) and "solid" or "hull"})
						end
					end

					if prev and seg.type == 0 and prev.type == 0 then -- ON_GROUND legs only (no jump, ladder, drop)
						P.legs = P.legs + 1

						if sweep(prev.pos, pos) then
							P.bad_legs = P.bad_legs + 1
							bad = true
							list("path_leg", {v3(prev.pos), v3(pos), IsValid(seg.area) and seg.area:GetID() or -1})
						end
					end

					prev = seg
				end

				if bad then
					P.bad_paths = P.bad_paths + 1
				end
			else
				P.failed = P.failed + 1
				list("path_failed", {sa:GetID(), ga:GetID()})
			end

			progress(p, PAIRS, "paths")
		end

		if IsValid(bot) then bot:Remove() end
	else
		P.note = "no nextbot to compute paths with (NavMeshNG not loaded)"
	end
end

P.length = math.Round(P.length)
S.paths = P

-- 7. SPOTS: what is wrong around given points -----------------------------------------------------------------------------------
S.spots = {}

for _, spot in ipairs(A.spots or {}) do
	local pos = Vector(spot[1], spot[2], spot[3])
	local near = {}

	for i, a in ipairs(areas) do
		local d = a:GetClosestPointOnArea(pos):Distance(pos)

		if d < (spot[5] or 200) then
			near[#near + 1] = {id = a:GetID(), d = math.Round(d), c = v3(a:GetCenter()), size = {math.Round(a:GetSizeX()), math.Round(a:GetSizeY())}, flags = flags[i] or {}}
		end
	end

	table.sort(near, function(x, y) return x.d < y.d end)
	S.spots[#S.spots + 1] = {name = spot[4] or tostring(pos), pos = v3(pos), areas = near}
	step()
end

-- rates in % of areas / links
S.rates = {}

for k, v in pairs(C) do
	local base = (k:find("^one_way") or k:find("fail") or k == "missing") and math.max(nLinks, 1) or math.max(n, 1)
	S.rates[k] = math.Round(100 * v / base, 2)
end

S.seconds = math.Round(SysTime() - t0, 1)

if A.out ~= false then
	file.CreateDir("navmeshng_navmesh_research")
	S.file = "data/navmeshng_navmesh_research/" .. map .. "_" .. TAG .. ".json"
	file.Write("navmeshng_navmesh_research/" .. map .. "_" .. TAG .. ".json", util.TableToJSON(S, true))
end

local summary = table.Copy(S)
summary.lists = nil
summary.spots = nil

for name, l in pairs(S.lists) do
	summary["n_" .. name] = #l
end

return summary
