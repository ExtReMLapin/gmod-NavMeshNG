-- NAV DATA (agent fnavdata, 2026-11-27/navmesh/NAVDATA.md, NM-17).
--
-- WHY. The engine's own generator does NOT compute some analysis data in a stock build: the encounter spots and the sniper flags are skipped by `nav_quicksave 1` (the default),
-- the light of an area is stubbed to 1.0 on a dedicated server, the earliest occupy times are 0 outside Counter-Strike. GLua cannot write those tables into the engine's mesh
-- (read-only: visibility, light, encounter paths, occupy times), so this module computes OUR OWN versions, in memory, and caches them on disk for the map. The soldiers read them
-- (soldier-side consumers: sv_navdata_use.lua).
--
-- WHAT IT COMPUTES, per map, after the mesh is final (the engine's mesh at the first demand, ours after a generation / restore):
--   spots     every hiding spot of the mesh (GetHidingSpots(15)) with `sniper` 0 none / 1 good / 2 ideal, `stand` (the best view needed the standing eye), `yaw` and `far` (the
--             direction and the range of the farthest cell it sees). The engine's rule (ClassifySniperSpot, SDK nav_area.cpp:3852): an eye at 64 u (stand) or 37 u (crouch), a
--             line of sight to the cells of the mesh at their ground + 36 u, the cells seen from 1000 u or more are the "snipable area"; IDEAL when that area is at least 200 x 200
--             u or the farthest seen is 1500 u or more, else GOOD. Differences: the cells are SAMPLED (the centre of each area plus a stride grid in big areas, at most
--             `navmeshng_navdata_sniper_samples` per spot, spread evenly), the span covers EVERY seen cell from 1000 u (the engine only widens it at a new record, an order-dependent quirk
--             that a sampling cannot reproduce), and both eyes are tried (the engine picks one by the STAND attribute).
--   enc       the ENCOUNTERS, per area: for each pair (link in, link out) of an area, the hiding spots IN_COVER that BECOME visible from the line of travel through the area within
--             2000 u, with `t` = position along the path (0..1, stored 0..255). The engine's rule (AddSpotEncounters, nav_area.cpp:3995): an eye walks from the portal of the
--             entering link to the portal of the leaving link at 64 u, a spot is kept when it sees... NOTE the engine's `dot` test keeps the spots to the SIDE of the path (the angle
--             between the path and the spot is 45 to 135 degrees: `dot < 0.7071 && dot > -0.7071`), and drops the ones in front of or behind the walker; the spots already seen at
--             the start of the path are marked and never added (only the ones that BECOME visible). Differences: our own line trace (MASK_NPCSOLID_BRUSHONLY), a step of
--             `navmeshng_navdata_enc_step` (50 u, the engine's 25), at most MAX_PER_PAIR spots per pair, and a cheap prefilter (3 eye points of the area must see the spot at all).
--   light     per area 0..1: no server-side light query exists in GLua (render.ComputeLighting is client-only), so it is ESTIMATED from the map's light_environment (sun direction:
--             a line from the area's centre to the sun hits the sky = sunlit; four lines up and tilted = the share of open sky) and the map's lamps (light / light_spot / ... with a
-- clear line within 600 u), calibrated on the engine's own readings on gm_construct. Limits are stated there.
--   reach     per area the travel distance (u) from the nearest SPAWN (a multi-source Dijkstra over the links, the ladders included), the proxy of the engine's "earliest occupy
--             time" (reach / speed = seconds). Plus K landmark distances (farthest-point landmarks): with them `ND.LowerBound(a, b)` is a SOUND lower bound of the walking
--             distance a -> b (triangle inequality: d(a, b) >= d(L, b) - d(L, a)), times a slack of 0.7 because the polyline of area centres is longer than a real walk.
--
-- A RUN is time-sliced (the budget `navmeshng_navprep_ms_per_frame`, a Think hook that exists only while it runs, a phase "navdata" in the progress bar, every loop yields) and is
-- started on DEMAND (a consumer asks `ND.Ready()`/`ND.Ensure()`, the console command, the Navigation tools): nothing runs on a map where no soldier needs it. The result is cached in
-- data/navmeshng_navdata/<map>_<meshhash>_v<VERSION>.json (invalidated by a hash of the mesh and by ND.VERSION; the owner's data/navmeshng_nav caches are never touched).
--
--   pure (tests): ND.AreaZ(a, x, y)  ND.EncounterSide(dot)  ND.PathEncounters(spots, p0, p1, W, opts)  ND.SniperClass(seen)  ND.Dijkstra(graph, sources)  ND.LightFrom(s)  ND.Encode(D)  ND.Decode(json)
--   analysis:     ND.Analyse(areas, W, opts) -> D (a coroutine-friendly run: opts.yield(phase, done, total))   ND.MeshHash(areas, yield)
--   runner:       ND.Ensure(reason) -> ready, why   ND.Start(opts, onDone)   ND.Step()   ND.Busy()   ND.Status()   ND.Cancel()   ND.Ready()   ND.MeshChanged()   ND.Summary(D)
--   queries:      ND.Get()  ND.SpotsOf(areaId)  ND.SniperAt(pos, radius)  ND.SniperSpots(center, radius, opts)  ND.Overlooking(route)  ND.EncountersOf(areaId)  ND.LightOf(areaId)
--                 ND.LightFor(area)  ND.ReachOf(areaId)  ND.LowerBound(fromId, toId)  ND.EarliestOccupy(areaId, speed)

NavMeshNG = NavMeshNG or {}

local ND = NavMeshNG.NavData or {}
NavMeshNG.NavData = ND

ND.VERSION = 1 -- the code version of the cache: raise it whenever the rules above change

NavMeshNG.AddCvar("navmeshng_navdata_enable", "1", "NAVDATA (NM-17): 1 = the addon computes, once per map and on demand, its own navmesh analysis the engine skips: the sniper class of each hiding spot (good / ideal), the encounter spots of each path through an area, the light of each area and the walking distance from the spawns, time-sliced over frames (navmeshng_navprep_ms_per_frame) and cached in data/navmeshng_navdata. It changes nothing by itself: the options navmeshng_navdata_ambush, _sniper, _search and _light below make the soldiers use it. 0 = nothing is computed")
NavMeshNG.AddCvar("navmeshng_navdata_cache", "1", "NAVDATA: 1 = the analysis is saved in data/navmeshng_navdata/<map>_<mesh hash>_v<version>.json and read back instead of computed again when the mesh is the same (a changed mesh gets a new file; the owner's data/navmeshng_nav is never touched); 0 = computed at every map start")
NavMeshNG.AddCvar("navmeshng_navdata_enc_range", "2000", "NAVDATA: units: a hiding spot further than this from the line of travel is not an encounter (the engine's 2000)")
NavMeshNG.AddCvar("navmeshng_navdata_enc_step", "50", "NAVDATA: units between two eye points along a path through an area when the encounters are computed (the engine uses 25; 50 halves the cost)")
NavMeshNG.AddCvar("navmeshng_navdata_sniper_samples", "300", "NAVDATA: the most cells of the mesh whose line of sight is traced from one hiding spot to classify it as a sniper spot (spread evenly; the engine traces all of them)")
NavMeshNG.AddCvar("navmeshng_navdata_sniper_range", "4000", "NAVDATA: units: the cells further than this from a hiding spot are not looked at when it is classified as a sniper spot")

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- constants of the engine's rules

ND.EYE_STAND, ND.EYE_CROUCH, ND.HALF = 64, 37, 36 -- HumanEyeHeight, HumanCrouchEyeHeight, HalfHumanHeight
ND.SNIPER_MIN = 1000 -- a cell seen from this far makes a sniper spot
ND.SNIPER_LONG = 1500 -- the farthest seen from this far: IDEAL
ND.SNIPER_AREA = 200 * 200 -- the span of the seen cells, units squared: IDEAL
ND.SIDE_COS = 0.7071 -- |dot| under this: the spot is to the side of the path
ND.MAX_PER_PAIR = 8
ND.MAX_PAIRS = 48 -- pairs (in, out) looked at per area
ND.MAX_CAND = 60 -- candidate spots per area, the nearest
ND.GRID = 512 -- the cell of the spatial hash of spots and cells
ND.TRACE_SLICE = 16 -- lines of sight between two looks at the clock inside one spot of the sniper phase or one path of the encounters (fred-nav: a spot was one frame, 24 to 35 ms of a budget of 8)
ND.LANDMARKS = 3
ND.SLACK = 0.7 -- the lower bound of a walking distance is scaled by this (the polyline of the centres is longer than a walk)
ND.CELL_STRIDE = 160 -- a big area gives a sample cell every this many units

local STAND_ATTR = 1024 -- NAV_MESH_STAND

local function cvar(name, default)
	local v = NavMeshNG.Cvar(name)

	if v == nil then return default end

	return v
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- pure helpers

-- the ground height of an area at (x, y): bilinear over the four corners (0 NW = (lo.x, lo.y), 1 NE, 2 SE, 3 SW)
function ND.AreaZ(a, x, y)
	local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
	local w, h = se.x - nw.x, se.y - nw.y
	local u = w > 0 and math.Clamp((x - nw.x) / w, 0, 1) or 0
	local v = h > 0 and math.Clamp((y - nw.y) / h, 0, 1) or 0

	return nw.z * (1 - u) * (1 - v) + ne.z * u * (1 - v) + se.z * u * v + sw.z * (1 - u) * v
end

-- the engine keeps a spot that is to the SIDE of the path (nav_area.cpp:4087), not in front of or behind the walker
function ND.EncounterSide(dot)
	return dot < ND.SIDE_COS and dot > -ND.SIDE_COS
end

-- the middle of the edge of `a` that faces its neighbour `n` on side d (0 north = low y, 1 east = high x, 2 south = high y, 3 west = low x), on a's own edge
function ND.Portal(a, n, d)
	local alo, ahi = a:GetCorner(0), a:GetCorner(2)
	local nlo, nhi = n:GetCorner(0), n:GetCorner(2)

	if d == 0 or d == 2 then
		local lo, hi = math.max(alo.x, nlo.x), math.min(ahi.x, nhi.x)

		if lo > hi then lo, hi = alo.x, ahi.x end

		return (lo + hi) * 0.5, d == 0 and alo.y or ahi.y
	end

	local lo, hi = math.max(alo.y, nlo.y), math.min(ahi.y, nhi.y)

	if lo > hi then lo, hi = alo.y, ahi.y end

	return d == 3 and alo.x or ahi.x, (lo + hi) * 0.5
end

-- The spots that BECOME visible along the path p0 -> p1 (eye points, z included). spots: {{pos = Vector, i = index}, ...} (cover spots, the candidates). W.Clear(from, to) -> bool.
-- Returns {{i, t}, ...} in the order met. opts: step, range, max.
function ND.PathEncounters(spots, p0, p1, W, opts)
	opts = opts or {}
	local step, range, max = opts.step or 50, opts.range or 2000, opts.max or ND.MAX_PER_PAIR
	local out = {}
	local dir = p1 - p0
	local length = dir:Length()

	if length < 1 then return out end

	dir:Normalize()
	local marked = {}
	local along, done = 0, false
	local eyeH = ND.EYE_STAND

	while not done do
		if along >= length then
			along, done = length, true
		end

		local eye = p0 + dir * along

		for _, s in ipairs(spots) do
			if not marked[s.i] then
				local pos = s.pos
				local dx, dy, dz = pos.x - eye.x, pos.y - eye.y, pos.z + eyeH - eye.z
				local len = math.sqrt(dx * dx + dy * dy + dz * dz)

				if len <= range and W.Clear(eye, Vector(pos.x, pos.y, pos.z + ND.HALF)) then
					marked[s.i] = true

					if len > 0 and along > 0 and #out < max then
						local dot = (dir.x * dx + dir.y * dy + dir.z * dz) / len

						if ND.EncounterSide(dot) then out[#out + 1] = {s.i, along / length} end
					end
				end
			end
		end

		along = along + step

		-- fred-nav: a path of 500 u over 60 candidates is some 600 lines; the caller's slice looks at the clock between two steps
		if opts.tick then opts.tick() end
	end

	return out
end

-- The class of a sniper spot from what it sees: seen = {{x, y, rangeSq}, ...} the cells in line of sight. 0 none, 1 good, 2 ideal.
function ND.SniperClass(seen)
	local minSq, farSq = ND.SNIPER_MIN * ND.SNIPER_MIN, 0
	local lox, loy, hix, hiy
	local found = false

	for _, c in ipairs(seen) do
		if c[3] >= minSq then
			if not found then
				lox, loy, hix, hiy, found = c[1], c[2], c[1], c[2], true
			else
				if c[1] < lox then lox = c[1] end
				if c[1] > hix then hix = c[1] end
				if c[2] < loy then loy = c[2] end
				if c[2] > hiy then hiy = c[2] end
			end

			if c[3] > farSq then farSq = c[3] end
		end
	end

	if not found then return 0 end

	if (hix - lox) * (hiy - loy) >= ND.SNIPER_AREA or farSq >= ND.SNIPER_LONG * ND.SNIPER_LONG then return 2 end

	return 1
end

-- Dijkstra over graph = {ids = {id...}, nbrs = {[id] = {{to, cost}...}}} from the list of source ids (distance 0). Returns {[id] = distance} (unreachable ids absent).
-- opts.yield(done, total) is called every opts.every pops (a sliced run).
function ND.Dijkstra(graph, sources, opts)
	opts = opts or {}
	local dist = {}
	local heap, n = {}, 0

	local function push(d, id)
		n = n + 1
		local i = n
		heap[i] = {d, id}

		while i > 1 do
			local p = math.floor(i / 2)

			if heap[p][1] <= heap[i][1] then break end

			heap[p], heap[i] = heap[i], heap[p]
			i = p
		end
	end

	local function pop()
		local top = heap[1]
		heap[1] = heap[n]
		heap[n] = nil
		n = n - 1
		local i = 1

		while true do
			local l, r, m = i * 2, i * 2 + 1, i

			if l <= n and heap[l][1] < heap[m][1] then m = l end
			if r <= n and heap[r][1] < heap[m][1] then m = r end
			if m == i then break end

			heap[m], heap[i] = heap[i], heap[m]
			i = m
		end

		return top
	end

	for _, s in ipairs(sources) do
		if graph.nbrs[s] and dist[s] == nil then
			dist[s] = 0
			push(0, s)
		end
	end

	local pops, every = 0, opts.every or 200

	while n > 0 do
		local top = pop()
		local d, id = top[1], top[2]

		if d <= dist[id] then
			for _, e in ipairs(graph.nbrs[id]) do
				local nd = d + e[2]

				if dist[e[1]] == nil or nd < dist[e[1]] then
					dist[e[1]] = nd
					push(nd, e[1])
				end
			end
		end

		pops = pops + 1

		if opts.yield and pops % every == 0 then opts.yield(pops, #graph.ids) end
	end

	return dist
end

-- The light of an area, 0..1, from what a server can measure: s = {sun = bool, open = 0..1 (the share of the open sky), lamp = 0..1, env = bool (the map has a light_environment)}.
-- Calibrated on gm_construct against the engine's own readings.
ND.LIGHT_BASE, ND.LIGHT_SUN, ND.LIGHT_SKY = 0.12, 0.45, 0.43
function ND.LightFrom(s)
	local v = ND.LIGHT_BASE

	if s.env then
		if s.sun then v = v + ND.LIGHT_SUN end

		v = v + ND.LIGHT_SKY * math.Clamp(s.open or 0, 0, 1)
	end

	v = v + 0.35 * math.Clamp(s.lamp or 0, 0, 1)

	return math.Clamp(v, 0, 1)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the graph of a mesh (links and ladders) for the walking distances

function ND.BuildGraph(areas, yield)
	local graph = {ids = {}, nbrs = {}, pos = {}}

	for _, a in ipairs(areas) do
		local id = a:GetID()
		graph.ids[#graph.ids + 1] = id
		graph.nbrs[id] = {}
		graph.pos[id] = a:GetCenter()
	end

	for ai, a in ipairs(areas) do
		if yield and ai % 40 == 0 then yield("reach", ai, #areas) end

		local id, c = a:GetID(), a:GetCenter()

		for _, n in ipairs(a:GetAdjacentAreas()) do
			local nid = n:GetID()

			if graph.nbrs[nid] then
				local e = graph.nbrs[id]
				e[#e + 1] = {nid, c:Distance(n:GetCenter())}
			end
		end

		-- the ladders join two areas both ways: a walk may use them (a bound that ignored them would not be a bound)
		if a.GetLadders then
			for _, l in ipairs(a:GetLadders() or {}) do
				local ok, bottom = pcall(l.GetBottomArea, l)

				if ok and bottom and bottom.GetID then
					local len = 0
					local okLen, v = pcall(l.GetLength, l)

					if okLen and isnumber(v) then len = v end

					for _, getter in ipairs({"GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}) do
						local okT, top = pcall(l[getter], l)

						if okT and top and top.GetID and graph.nbrs[top:GetID()] and graph.nbrs[bottom:GetID()] then
							local b, t = bottom:GetID(), top:GetID()
							local eb, et = graph.nbrs[b], graph.nbrs[t]
							eb[#eb + 1] = {t, len + 1}
							et[#et + 1] = {b, len + 1}
						end
					end
				end
			end
		end
	end

	return graph
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the world seam: how the analysis touches the game (tests give their own)

local trEnc = {mask = MASK_NPCSOLID_BRUSHONLY}
local trEncOut = {}
trEnc.output = trEncOut
local trSn = {mask = bit.bor(CONTENTS_SOLID or 1, CONTENTS_MOVEABLE or 0x4000, CONTENTS_PLAYERCLIP or 0x10000)}
local trSnOut = {}
trSn.output = trSnOut

ND.World = {
	-- is the line from `from` to `to` free of the world (kind "enc" the engine's mask for the encounters, "sniper" the sniper rule's)
	Clear = function(from, to)
		trEnc.start, trEnc.endpos = from, to
		util.TraceLine(trEnc)

		return trEncOut.Fraction == 1 and not trEncOut.StartSolid
	end,
	ClearSniper = function(from, to)
		trSn.start, trSn.endpos = from, to
		util.TraceLine(trSn)

		return trSnOut.Fraction == 1 and not trSnOut.StartSolid
	end,
	-- the positions of the spawn entities
	Spawns = function()
		local out = {}

		for _, e in ipairs(ents.GetAll()) do
			local c = e:GetClass()

			if c:sub(1, 11) == "info_player" or c == "gmod_player_start" then out[#out + 1] = e:GetPos() end
		end

		return out
	end,
	-- the nav area nearest to a position (nil: none within 300 u)
	AreaAt = function(pos)
		local a = navmesh.GetNearestNavArea(pos, false, 300, false, true)

		return IsValid(a) and a or nil
	end
}

-- the light measurements of the real world at a point (the area's centre, 36 u up)
local skyTr = {mask = MASK_OPAQUE}
local skyOut = {}
skyTr.output = skyOut
local LAMPS = {"light", "light_spot", "light_dynamic", "point_spotlight", "env_projectedtexture", "gmod_lamp", "gmod_light"}

function ND.World.LightEnv()
	local sun = ents.FindByClass("env_sun")[1]
	local env = ents.FindByClass("light_environment")[1]

	if not IsValid(sun) and not IsValid(env) then return nil end

	-- the direction TOWARD the sun: env_sun gives it (sun_dir); light_environment keeps its pitch out of reach of the server, so its yaw and a pitch of -45 are used
	local dir

	if IsValid(sun) then
		local kv = sun:GetKeyValues() or {}

		if isvector(kv.sun_dir) then dir = Vector(kv.sun_dir) end
	end

	if not dir and IsValid(env) then
		dir = Angle(-45, (env:GetAngles() or Angle(0, 0, 0)).y, 0):Forward()
	end

	return {dir = dir or Vector(0, 0, 1)}
end

function ND.World.Lamps()
	local out = {}

	for _, class in ipairs(LAMPS) do
		for _, e in ipairs(ents.FindByClass(class)) do
			local off = (e.GetOn and e:GetOn() == false) or (e.GetKeyValues and e:GetKeyValues().pattern == "a")

			if not off then out[#out + 1] = e:GetPos() end
		end
	end

	return out
end

local function toSky(from, dir)
	skyTr.start, skyTr.endpos = from, from + dir * 16384
	util.TraceLine(skyTr)

	return skyOut.HitSky or not skyOut.Hit
end

local UPS = {Vector(0, 0, 1), Vector(0.7, 0, 0.7), Vector(-0.7, 0, 0.7), Vector(0, 0.7, 0.7), Vector(0, -0.7, 0.7)}

function ND.World.LightAt(p, env, lamps)
	local from = p + Vector(0, 0, ND.HALF)
	local s = {env = env ~= nil, sun = false, open = 0, lamp = 0}

	if env then
		s.sun = toSky(from, env.dir)
		local n = 0

		for _, d in ipairs(UPS) do
			if toSky(from, d) then n = n + 1 end
		end

		s.open = n / #UPS
	end

	local best = 0

	for _, lp in ipairs(lamps or {}) do
		local d = lp:Distance(from)

		if d < 600 and 1 - d / 600 > best then
			skyTr.start, skyTr.endpos = lp, from
			util.TraceLine(skyTr)

			if not skyOut.Hit then best = 1 - d / 600 end
		end
	end

	s.lamp = best

	return s
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the analysis (a plain function: the runner calls it inside a coroutine, tests call it directly)

local function area3(a)
	local c = a:GetCenter()

	return c
end

-- a hash of the mesh: ids, the extent, the number of links and of hiding spots of every area; the same mesh gives the same hash, a changed one does not
function ND.MeshHash(areas, yield)
	local crc = tostring(#areas)
	local parts = {}

	for i, a in ipairs(areas) do
		local lo, hi = a:GetCorner(0), a:GetCorner(2)
		parts[#parts + 1] = string.format("%d:%d,%d,%d,%d,%d,%d:%d:%d", a:GetID(), lo.x, lo.y, lo.z, hi.x, hi.y, hi.z, #a:GetAdjacentAreas(), #a:GetHidingSpots(15))

		if i % 256 == 0 then
			crc = util.CRC(crc .. table.concat(parts, "|"))
			parts = {}

			if yield then yield("hash", i, #areas) end
		end
	end

	crc = util.CRC(crc .. table.concat(parts, "|"))

	return crc
end

local function sampleCells(areas, W, yield)
	-- the cells a spot looks at: the centre of each area (+36 u) and a stride grid inside the big ones
	local cells, grid = {}, {}
	local G = ND.GRID

	local function add(x, y, z)
		local c = {x, y, z + ND.HALF}
		cells[#cells + 1] = c
		local key = math.floor(x / G) .. "," .. math.floor(y / G)
		local b = grid[key]

		if not b then b = {}; grid[key] = b end

		b[#b + 1] = c
	end

	for ai, a in ipairs(areas) do
		if yield and ai % 100 == 0 then yield("spots", ai, #areas) end

		local lo, hi = a:GetCorner(0), a:GetCorner(2)
		local w, h = hi.x - lo.x, hi.y - lo.y
		local nx, ny = math.max(1, math.floor(w / ND.CELL_STRIDE)), math.max(1, math.floor(h / ND.CELL_STRIDE))

		for i = 0, nx - 1 do
			for j = 0, ny - 1 do
				local x, y = lo.x + (i + 0.5) * w / nx, lo.y + (j + 0.5) * h / ny
				add(x, y, ND.AreaZ(a, x, y))
			end
		end
	end

	return cells, grid
end

-- the class of one spot: the cells within [SNIPER_MIN, range] of its eye, evenly sampled, the lines traced; returns class, stand (needed the standing eye), yaw, farthest range
local function classifySpot(spot, grid, W, standAttr, maxSamples, range, tick)
	local G = ND.GRID
	local best = {0, false, 0, 0}

	for _, eyeH in ipairs(standAttr and {ND.EYE_STAND} or {ND.EYE_CROUCH, ND.EYE_STAND}) do
		local eye = Vector(spot.x, spot.y, spot.z + eyeH)
		local cand = {}
		local cx, cy = math.floor(spot.x / G), math.floor(spot.y / G)
		local reach = math.ceil(range / G)

		for gx = cx - reach, cx + reach do
			if tick then tick() end

			for gy = cy - reach, cy + reach do
				local b = grid[gx .. "," .. gy]

				if b then
					for _, c in ipairs(b) do
						local dx, dy, dz = c[1] - eye.x, c[2] - eye.y, c[3] - eye.z
						local d2 = dx * dx + dy * dy + dz * dz

						if d2 >= ND.SNIPER_MIN * ND.SNIPER_MIN and d2 <= range * range then cand[#cand + 1] = {c, d2} end
					end
				end
			end
		end

		local stride = math.max(1, math.ceil(#cand / maxSamples))
		local seen, farSq, farYaw = {}, 0, 0

		local sliceAt = ND.TRACE_SLICE

		for i = 1, #cand, stride do
			local c, d2 = cand[i][1], cand[i][2]

			-- fred-nav: the clock is looked at every TRACE_SLICE lines, not once per spot (a spot of two eye heights is up to 600 lines = 24 to 35 ms in one frame)
			if tick and (i - 1) % (stride * sliceAt) == 0 then tick() end

			if (W.ClearSniper or W.Clear)(eye, Vector(c[1], c[2], c[3])) then
				seen[#seen + 1] = {c[1], c[2], d2}

				if d2 > farSq then
					farSq = d2
					farYaw = math.deg(math.atan2(c[2] - eye.y, c[1] - eye.x))
				end
			end
		end

		local cls = ND.SniperClass(seen)

		if cls > best[1] then
			best = {cls, eyeH == ND.EYE_STAND and not standAttr and cls > 0 and true or false, math.floor((farYaw + 360) % 360 + 0.5), math.floor(math.sqrt(farSq))}
		end

		if best[1] == 2 then break end
	end

	return best[1], best[2], best[3], best[4]
end

-- Analyse(areas, W, opts) -> D. W is the world seam (ND.World, or a test's). opts: yield(phase, done, total), every, spots (false: skip), enc, sniper, light, reach, hash.
function ND.Analyse(areas, W, opts)
	opts = opts or {}
	W = W or ND.World
	local yield = opts.yield or function() end
	local every = opts.every or 10
	local D = {version = ND.VERSION, map = game.GetMap(), areas = #areas, spots = {}, spotsByArea = {}, enc = {}, light = {}, reach = {}, lm = {}, stats = {}}
	local t0 = SysTime()

	-- 1. the spots
	local byId = {}

	for i, a in ipairs(areas) do
		local id = a:GetID()
		byId[id] = a
		local cover = {}

		for _, p in ipairs(a:GetHidingSpots(1)) do cover[#cover + 1] = p end

		local flagged = {}

		for _, p in ipairs(a:GetHidingSpots(6)) do flagged[#flagged + 1] = p end

		for _, p in ipairs(a:GetHidingSpots(15)) do
			local isCover = false

			for _, c in ipairs(cover) do
				if c:DistToSqr(p) < 1 then isCover = true break end
			end

			local engine = 0

			for _, f in ipairs(flagged) do
				if f:DistToSqr(p) < 1 then engine = 1 break end
			end

			local s = {area = id, pos = Vector(p), cover = isCover, sniper = 0, engine = engine == 1}
			D.spots[#D.spots + 1] = s
			D.spotsByArea[id] = D.spotsByArea[id] or {}
			D.spotsByArea[id][#D.spotsByArea[id] + 1] = #D.spots
		end

		if i % every == 0 then yield("spots", i, #areas) end
	end

	D.stats.spots, D.stats.cover = #D.spots, 0

	for _, s in ipairs(D.spots) do
		if s.cover then D.stats.cover = D.stats.cover + 1 end
	end

	-- 2. the sniper classes
	if opts.sniper ~= false and #D.spots > 0 then
		local cells, grid = sampleCells(areas, W, yield)
		local maxS, range = opts.sniperSamples or cvar("navmeshng_navdata_sniper_samples", 300), opts.sniperRange or cvar("navmeshng_navdata_sniper_range", 4000)
		local counts = {0, 0}
		local spotNow = 0
		local tick = function() yield("sniper", spotNow, #D.spots) end

		for i, s in ipairs(D.spots) do
			local a = byId[s.area]
			local standAttr = a:HasAttributes(STAND_ATTR)
			spotNow = i
			s.sniper, s.stand, s.yaw, s.far = classifySpot(s.pos, grid, W, standAttr, maxS, range, tick)

			if s.sniper > 0 then counts[s.sniper] = counts[s.sniper] + 1 end

			yield("sniper", i, #D.spots)
		end

		D.stats.good, D.stats.ideal = counts[1], counts[2]
	end

	-- 3. the encounters
	if opts.enc ~= false and D.stats.cover > 0 then
		local G = ND.GRID
		local sgrid = {}

		for i, s in ipairs(D.spots) do
			if s.cover then
				local key = math.floor(s.pos.x / G) .. "," .. math.floor(s.pos.y / G)
				sgrid[key] = sgrid[key] or {}
				sgrid[key][#sgrid[key] + 1] = {pos = s.pos, i = i}
			end
		end

		local range, step = opts.encRange or cvar("navmeshng_navdata_enc_range", 2000), opts.encStep or cvar("navmeshng_navdata_enc_step", 50)
		local total, entries = 0, 0
		local areaNow = 0
		local etick = function() yield("encounters", areaNow, #areas) end

		for ai, a in ipairs(areas) do
			areaNow = ai
			local id = a:GetID()
			local c = a:GetCenter()
			local lo, hi = a:GetCorner(0), a:GetCorner(2)
			local half = math.sqrt((hi.x - lo.x) ^ 2 + (hi.y - lo.y) ^ 2) * 0.5
			local reach = range + half
			local cx, cy, rg = math.floor(c.x / G), math.floor(c.y / G), math.ceil(reach / G)
			local cand = {}

			-- the neighbours of each side (the pairs)
			local sides = {}
			local nsides = 0

			for d = 0, 3 do
				sides[d] = a:GetAdjacentAreasAtSide(d)
				nsides = nsides + #sides[d]
			end

			if nsides >= 2 then
				for gx = cx - rg, cx + rg do
					for gy = cy - rg, cy + rg do
						for _, s in ipairs(sgrid[gx .. "," .. gy] or {}) do
							local d2 = s.pos:DistToSqr(c)

							if d2 <= reach * reach then cand[#cand + 1] = {s = s, d2 = d2} end
						end
					end
				end

				table.sort(cand, function(x, y) return x.d2 < y.d2 end)
				yield("encounters", ai, #areas)

				-- the prefilter: a spot that none of 3 eye points of the area sees at all is no encounter of any path through it
				local probes = {Vector(c.x, c.y, ND.AreaZ(a, c.x, c.y) + ND.EYE_STAND)}
				local inset = 12.5

				for _, p in ipairs({{lo.x + inset, lo.y + inset}, {hi.x - inset, hi.y - inset}}) do
					probes[#probes + 1] = Vector(p[1], p[2], ND.AreaZ(a, p[1], p[2]) + ND.EYE_STAND)
				end

				local seeing = {}

				for k = 1, math.min(#cand, ND.MAX_CAND) do
					if k % 12 == 0 then yield("encounters", ai, #areas) end

					local s = cand[k].s
					local tgt = Vector(s.pos.x, s.pos.y, s.pos.z + ND.HALF)

					for _, pr in ipairs(probes) do
						if W.Clear(pr, tgt) then seeing[#seeing + 1] = s break end
					end
				end

				if #seeing > 0 then
					local list, pairsDone = {}, 0

					for df = 0, 3 do
						for _, f in ipairs(sides[df]) do
							for dt = 0, 3 do
								for _, t in ipairs(sides[dt]) do
									if f:GetID() ~= t:GetID() and pairsDone < ND.MAX_PAIRS then
										pairsDone = pairsDone + 1
										local fx, fy = ND.Portal(a, f, df)
										local tx, ty = ND.Portal(a, t, dt)
										local p0 = Vector(fx, fy, ND.AreaZ(a, fx, fy) + ND.EYE_STAND)
										local p1 = Vector(tx, ty, ND.AreaZ(a, tx, ty) + ND.EYE_STAND)
										local found = ND.PathEncounters(seeing, p0, p1, W, {step = step, range = range, tick = etick})
										yield("encounters", ai, #areas) -- one pair is a few hundred lines of sight: a frame never holds more

										for _, e in ipairs(found) do
											list[#list + 1] = f:GetID()
											list[#list + 1] = t:GetID()
											list[#list + 1] = e[1]
											list[#list + 1] = math.Clamp(math.floor(e[2] * 255 + 0.5), 0, 255)
											entries = entries + 1
										end
									end
								end
							end
						end
					end

					if #list > 0 then D.enc[id] = list end
				end
			end

			total = total + 1

			if ai % every == 0 then yield("encounters", ai, #areas) end
		end

		D.stats.entries = entries
	end

	-- 4. the light
	if opts.light ~= false then
		local env = W.LightEnv and W.LightEnv() or nil
		local lamps = W.Lamps and W.Lamps() or {}
		local dark = 0

		for i, a in ipairs(areas) do
			local c = a:GetCenter()
			local v = ND.LightFrom(W.LightAt(c, env, lamps))
			D.light[a:GetID()] = math.floor(v * 100 + 0.5) / 100

			if v < 0.25 then dark = dark + 1 end

			if i % (every * 5) == 0 then yield("light", i, #areas) end
		end

		D.stats.dark, D.stats.env, D.stats.lamps = dark, env ~= nil, #lamps
	end

	-- 5. the walking distances
	if opts.reach ~= false then
		local graph = ND.BuildGraph(areas, yield)
		local sources = {}

		for _, p in ipairs(W.Spawns()) do
			local a = W.AreaAt(p)

			if a then sources[#sources + 1] = a:GetID() end
		end

		if #sources == 0 and #graph.ids > 0 then sources[1] = graph.ids[1] end

		D.sources = sources
		local dy = function(done, total) yield("reach", done, total) end
		local dist = ND.Dijkstra(graph, sources, {yield = dy, every = 400})

		for id, d in pairs(dist) do D.reach[id] = math.floor(d + 0.5) end

		-- landmarks: the farthest from the sources and from each other (sound lower bounds need them far from the clue)
		local nearest = dist

		for k = 1, ND.LANDMARKS do
			local lm, lmd = nil, -1

			for id, d in pairs(nearest) do
				if d > lmd then lm, lmd = id, d end
			end

			if not lm or lmd <= 0 then break end

			local ld = ND.Dijkstra(graph, {lm}, {yield = dy, every = 400})
			local packed = {}

			for id, d in pairs(ld) do packed[id] = math.floor(d + 0.5) end

			D.lm[#D.lm + 1] = {id = lm, dist = packed}
			local merged = {}

			for id, d in pairs(nearest) do merged[id] = math.min(d, ld[id] or d) end

			nearest = merged
		end

		D.stats.sources, D.stats.landmarks = #sources, #D.lm
	end

	D.stats.ms = (SysTime() - t0) * 1000

	return ND.Index(D)
end

-- builds the lookups of a data table (after an Analyse or a Decode)
function ND.Index(D)
	D.spotsByArea = {}
	D.spotAreas = {}
	D.sniperList = {} -- the classed spots (the dominant-spot queries read only these), with plain numbers: a Vector field read is slow in a hot loop

	for i, s in ipairs(D.spots) do
		D.spotsByArea[s.area] = D.spotsByArea[s.area] or {}
		table.insert(D.spotsByArea[s.area], i)
		s.x, s.y, s.z = s.pos.x, s.pos.y, s.pos.z

		if (s.sniper or 0) > 0 then D.sniperList[#D.sniperList + 1] = s end
	end

	for areaId, list in pairs(D.enc) do
		for j = 3, #list, 4 do
			local sp = list[j]
			D.spotAreas[sp] = D.spotAreas[sp] or {}
			D.spotAreas[sp][areaId] = true
		end
	end

	return D
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the file: flat strings (a JSON of a few strings is fast to write and to read)

local function numbers(list, from, to)
	local t = {}

	for i = from, to do t[#t + 1] = list[i] end

	return table.concat(t, " ")
end

local function packMap(map, fmt)
	local ids = {}

	for id in pairs(map) do ids[#ids + 1] = id end

	table.sort(ids)

	local parts = {}

	for i, id in ipairs(ids) do parts[i] = id .. " " .. string.format(fmt, map[id]) end

	return table.concat(parts, " ")
end

local function unpackMap(str, out)
	local k
	local expectId = true

	for w in string.gmatch(str or "", "%S+") do
		if expectId then
			k = tonumber(w)
			expectId = false
		else
			out[k] = tonumber(w)
			expectId = true
		end
	end

	return out
end

function ND.Encode(D, hash)
	local sp, e = {}, {}

	for i, s in ipairs(D.spots) do
		sp[i] = string.format("%d %.1f %.1f %.1f %d %d %d %d %d", s.area, s.pos.x, s.pos.y, s.pos.z, s.cover and 1 or 0, s.sniper or 0, s.stand and 1 or 0, s.yaw or 0, s.far or 0)
	end

	local ids = {}

	for id in pairs(D.enc) do ids[#ids + 1] = id end

	table.sort(ids)

	for _, id in ipairs(ids) do
		local list = D.enc[id]
		e[#e + 1] = id .. " " .. (#list / 4) .. " " .. numbers(list, 1, #list)
	end

	local lm = {}

	for _, l in ipairs(D.lm) do lm[#lm + 1] = {id = l.id, dist = packMap(l.dist, "%d")} end

	return util.TableToJSON({version = ND.VERSION, map = D.map, hash = hash, areas = D.areas, spots = table.concat(sp, " "), nspots = #D.spots, enc = table.concat(e, " "),
		light = packMap(D.light, "%.2f"), reach = packMap(D.reach, "%d"), lm = lm, sources = D.sources, stats = D.stats})
end

function ND.Decode(json, yield)
	local t = util.JSONToTable(json or "")

	if not t or t.version ~= ND.VERSION then return nil, "version" end

	local D = {version = t.version, map = t.map, hash = t.hash, areas = t.areas, spots = {}, enc = {}, light = {}, reach = {}, lm = {}, sources = t.sources, stats = t.stats or {}}
	local n = 0
	local f = {}

	for w in string.gmatch(t.spots or "", "%S+") do
		f[#f + 1] = tonumber(w)

		if #f == 9 then
			D.spots[#D.spots + 1] = {area = f[1], pos = Vector(f[2], f[3], f[4]), cover = f[5] == 1, sniper = f[6], stand = f[7] == 1, yaw = f[8], far = f[9]}
			f = {}
			n = n + 1

			if yield and n % 500 == 0 then yield("load", n, t.nspots or n) end
		end
	end

	if t.nspots and #D.spots ~= t.nspots then return nil, "spots" end

	-- encounters: areaId count then 4 numbers per entry
	local state, id, count, buf = "id", nil, 0, {}
	local read = 0

	for w in string.gmatch(t.enc or "", "%S+") do
		local v = tonumber(w)

		if state == "id" then
			id, state = v, "count"
		elseif state == "count" then
			count, state = v, "data"
			buf = {}
		else
			buf[#buf + 1] = v

			if #buf == count * 4 then
				D.enc[id] = buf
				state = "id"
			end
		end

		read = read + 1

		if yield and read % 20000 == 0 then yield("load", read, read + 1) end
	end

	unpackMap(t.light, D.light)
	unpackMap(t.reach, D.reach)

	for _, l in ipairs(t.lm or {}) do D.lm[#D.lm + 1] = {id = l.id, dist = unpackMap(l.dist, {})} end

	return ND.Index(D)
end

function ND.CachePath(hash)
	return string.format("navmeshng_navdata/%s_%s_v%d.json", game.GetMap(), hash, ND.VERSION)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the runner

ND.data = ND.data
ND.last = ND.last

local running

function ND.Get() return ND.data end
function ND.Busy() return running ~= nil end

function ND.Ready()
	return ND.data ~= nil
end

function ND.Wanted() return cvar("navmeshng_navdata_enable", 0) == 1 end

function ND.Status()
	if not running then return nil end

	return {reason = running.reason, phase = running.phase, done = running.done, total = running.total, frames = running.frames, pct = math.floor(running.progress:Pct() * 100)}
end

function ND.Summary(D, extra)
	if not D then return "navdata: nothing computed" end

	local s = D.stats or {}
	local light = 0

	for _ in pairs(D.light) do light = light + 1 end

	return string.format("navdata: %d areas, %d hiding spots (%d cover; %d good + %d ideal sniper), %d encounters in %d areas, light for %d areas (%d dark), reach from %d spawns + %d landmarks, %s",
		D.areas or 0, s.spots or #D.spots, s.cover or 0, s.good or 0, s.ideal or 0, s.entries or 0, table.Count(D.enc), light, s.dark or 0, s.sources or 0, s.landmarks or #D.lm,
		extra or string.format("computed in %.1f s", (s.ms or 0) / 1000))
end

local function finish(res, why, cached)
	local job = running
	running = nil
	hook.Remove("Think", "navmeshng_navdata_run")

	if not job then return end

	local NP = NavMeshNG.NavPrep

	if res then
		res.stats.worstMs, res.stats.frames = job.worstMs, job.frames
		ND.data = res
		ND.lastFail = nil
		-- the soldiers' own tables that read this data are about the same mesh: nothing to reset, they ask at use
	else
		ND.lastFail = tostring(why)
	end

	ND.last = {ok = res ~= nil, why = why, cached = cached, ms = (job.clock() - job.t0) * 1000, frames = job.frames, worstMs = job.worstMs, worstPhase = job.worstPhase}
	job.progress:Finish(res ~= nil, res and ND.Summary(res, cached and "from the cache" or nil) or tostring(why))

	if job.shown and NP and NP.SendProgress then pcall(NP.SendProgress, job, true) end

	if job.onDone then job.onDone(res, why) end
end

-- NAVREVIEW1-a: areas in memory, whoever made them. navmesh.IsLoaded() is only the engine's "a .nav file was loaded" flag: false for a mesh made in Lua (this addon's generator), where
-- the analysis then refused to run ("no walking area") and the light, sniper, ambush and walking-distance data were never computed.
local function areasAlive()
	return navmesh.GetNavAreaCount() > 0
end

ND.AreasAlive = areasAlive

-- Starts a run over the mesh in memory. opts: clock, reason, to (a player: the bar goes to him), force (ignore the cache), world (a seam), areas (tests), every.
function ND.Start(opts, onDone)
	opts = opts or {}

	if running then return false, "a navdata run is already under way" end

	if not ND.Wanted() and not opts.force_on then return false, "navmeshng_navdata_enable is 0" end

	local areas = opts.areas or (areasAlive() and navmesh.GetAllNavAreas() or nil)

	if not areas or #areas == 0 then return false, "no walking area" end

	local NPG = NavMeshNG.NavProgress
	local clock = opts.clock or SysTime
	local job = {clock = clock, frames = 0, worstMs = 0, done = 0, total = 1, phase = "hash", onDone = onDone, reason = opts.reason or "?", sendAt = 0, to = opts.to, sliceEnd = 0,
		count = opts.areas and #opts.areas or navmesh.GetNavAreaCount(), key = NavMeshNG.Bridge.Key(), fixed = opts.areas ~= nil, areas = areas}
	job.progress = NPG.New({navdata = 1})
	job.t0 = clock()

	-- the share of the bar of each phase of the run: {start, width}
	local PH = {hash = {0, 0.02}, load = {0.02, 0.9}, spots = {0.02, 0.05}, sniper = {0.07, 0.33}, encounters = {0.4, 0.45}, light = {0.85, 0.05}, reach = {0.9, 0.1}}

	local function y(phase, done, total)
		job.phase, job.done, job.total = phase, done, total
		local now = clock()
		local ph = PH[phase] or {0, 0}
		job.progress:Update("navdata", ph[1] + ph[2] * (total > 0 and math.min(done / total, 1) or 0), 1, now)

		-- a run that lasts shows its bar (a fast one never flashes it)
		if now - job.t0 > 2 then job.shown = true end

		if job.shown and now >= job.sendAt then
			local NP = NavMeshNG.NavPrep

			if NP and NP.SendProgress then pcall(NP.SendProgress, job) end
		end

		if now >= job.sliceEnd then coroutine.yield() end
	end

	job.co = coroutine.create(function()
		local hash = ND.MeshHash(areas, y)

		if cvar("navmeshng_navdata_cache", 1) == 1 and not opts.force then
			local json = file.Read(ND.CachePath(hash), "DATA")

			if json then
				local D = ND.Decode(json, y)

				if D and D.hash == hash then return D, true end
			end
		end

		local D = ND.Analyse(areas, opts.world or ND.World, {yield = y, every = opts.every or 10})
		D.hash = hash

		if cvar("navmeshng_navdata_cache", 1) == 1 and not opts.nosave then
			file.CreateDir("navmeshng_navdata")
			file.Write(ND.CachePath(hash), ND.Encode(D, hash))
		end

		return D, false
	end)

	running = job
	NavMeshNG.Fault.Hook("Think", "navmeshng_navdata_run", ND.Step)

	return true
end

function ND.Step()
	local job = running

	if not job then return end

	local t0 = job.clock()
	job.sliceEnd = t0 + NavMeshNG.SliceSeconds()

	-- a generation or a restore replaced the mesh under the run: the areas in hand are gone
	if not job.fixed and NavMeshNG.Bridge.Key() ~= job.key then -- roomkey1 (B9): the identity of the mesh, not its size (a restore keeps the size)
		return finish(nil, "the mesh changed while the analysis ran")
	end

	local ok, res, cached = coroutine.resume(job.co)
	job.frames = job.frames + 1
	local ms = (job.clock() - t0) * 1000

	if ms > job.worstMs then job.worstMs, job.worstPhase = ms, job.phase end

	if not ok then
		finish(nil, "error: " .. tostring(res))
		ErrorNoHalt("[NavMeshNG] navdata: " .. tostring(res) .. "\n")
	elseif coroutine.status(job.co) == "dead" then
		finish(res, nil, cached)
	end
end

function ND.Cancel()
	if running then finish(nil, "cancelled") end
end

-- The mesh is another one (a generation, a restore, a node-graph mesh): what was computed is about the old mesh. Nothing runs by itself: the next demand starts a run.
function ND.MeshChanged()
	ND.data = nil
	ND.last = nil

	if running then ND.Cancel() end

	-- fred-order 2026-12-06: "the next demand starts a run" holds for a mesh of the SAME size too (a restore of the map's own mesh: the test restore of the mesh loads the same .nav
	-- again): `autoTried` is the area count of the last demand, so with the count unchanged Ensure answered "already tried" until the map changed and the marksman had no sniper
	-- spot (marksman_job red after rooms_detect_job)
	ND.autoTried = nil
end

-- A consumer asks for the data: true when it is there; else a run is started (once per map and mesh) and false, why.
function ND.Ensure(reason)
	if ND.data then return true end

	if not ND.Wanted() then return false, "navmeshng_navdata_enable is 0" end

	if running then return false, "computing" end

	if ND.autoTried == NavMeshNG.Bridge.Key() then return false, "already tried" end -- roomkey1 (B9): once per mesh (its identity), not once per size

	if not areasAlive() then return false, "no walking area" end

	ND.autoTried = NavMeshNG.Bridge.Key()
	local ok, why = ND.Start({reason = reason or "demand"}, function(res, w)
		if res then
			print("[NavMeshNG] " .. ND.Summary(res, (ND.last and ND.last.cached) and "from the cache" or nil))
		elseif w ~= "cancelled" then
			print("[NavMeshNG] navdata not computed: " .. tostring(w))
		end
	end)

	return false, ok and "started" or why
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- queries

function ND.SpotsOf(areaId)
	local D = ND.data

	if not D or not D.spotsByArea[areaId] then return {} end

	local out = {}

	for _, i in ipairs(D.spotsByArea[areaId]) do out[#out + 1] = D.spots[i] end

	return out
end

-- the sniper class (0 none / 1 good / 2 ideal) of the hiding spot nearest to pos within radius (default 40 u); nil when no data or no spot
function ND.SniperAt(pos, radius)
	local D = ND.data

	if not D then return nil end

	radius = radius or 40
	local px, py, pz = pos.x, pos.y, pos.z
	local best, bd = nil, radius * radius

	for _, s in ipairs(D.spots) do
		local dx, dy, dz = s.x - px, s.y - py, s.z - pz
		local d = dx * dx + dy * dy + dz * dz

		if d <= bd then best, bd = s, d end
	end

	return best and best.sniper or nil, best
end

-- the sniper-classed spots within radius of center: {{pos, class, yaw, far, stand, area}}; opts.minClass (1), opts.minUp / maxUp (height above center.z), opts.limit
function ND.SniperSpots(center, radius, opts)
	local D = ND.data

	if not D then return nil end

	opts = opts or {}
	local out = {}
	local r2 = radius * radius
	local minUp, maxUp = opts.minUp or -math.huge, opts.maxUp or math.huge
	local minClass = opts.minClass or 1
	local cx, cy, cz = center.x, center.y, center.z

	for _, s in ipairs(D.sniperList) do
		if s.sniper >= minClass then
			local dx, dy = s.x - cx, s.y - cy
			local dz = s.z - cz

			if dx * dx + dy * dy <= r2 and dz >= minUp and dz <= maxUp then
				out[#out + 1] = {pos = s.pos, class = s.sniper, yaw = s.yaw, far = s.far, stand = s.stand, area = s.area}
			end
		end
	end

	return out
end

function ND.EncountersOf(areaId)
	local D = ND.data

	return D and D.enc[areaId] or nil
end

-- The cover spots that overlook a route: route = {areaId...} in the order walked. For each area the entries whose (link in, link out) are the route's neighbours (an end of the route
-- accepts any link on its open side). Returns {{spot = index, votes = n, areas = {areaId...}}} best first (votes, then the nearest to the route's start).
function ND.Overlooking(route)
	local D = ND.data

	if not D then return nil end

	local votes, order = {}, {}

	for k, id in ipairs(route) do
		local list = D.enc[id]

		if list then
			local prev, nxt = route[k - 1], route[k + 1]

			for j = 1, #list, 4 do
				local f, t, s = list[j], list[j + 1], list[j + 2]

				if (prev == nil or f == prev) and (nxt == nil or t == nxt) then
					local v = votes[s]

					if not v then
						v = {spot = s, votes = 0, areas = {}, first = k}
						votes[s] = v
						order[#order + 1] = v
					end

					if v.areas[#v.areas] ~= id then
						v.votes = v.votes + 1
						v.areas[#v.areas + 1] = id
					end
				end
			end
		end
	end

	table.sort(order, function(a, b)
		if a.votes ~= b.votes then return a.votes > b.votes end

		return a.first < b.first
	end)

	return order
end

function ND.LightOf(areaId)
	local D = ND.data

	return D and D.light[areaId] or nil
end

-- The stored light of a nav area, ONLY where the mesh itself carries none (the engine's value is better when it has one); nil otherwise (the caller reads the area as before).
function ND.LightFor(area)
	if not NavMeshNG.Bridge.LightEnabled() or not area or not area.GetID then return nil end

	if not ND.data then
		ND.Ensure("light")

		return nil
	end

	if NavMeshNG.Bridge.HasLightData() then return nil end

	return ND.data.light[area:GetID()]
end

function ND.ReachOf(areaId)
	local D = ND.data

	return D and D.reach[areaId] or nil
end

function ND.EarliestOccupy(areaId, speed)
	local r = ND.ReachOf(areaId)

	return r and r / math.max(speed or 200, 1) or nil
end

-- A lower bound of the walking distance from area `fromId` to area `toId` (0 when nothing is known): max over the landmarks L of (d(L, to) - d(L, from)) and over the reach
-- (d(S, to) - d(S, from)), times SLACK. Never negative. Sound for a graph that holds every way a walker can go (links, ladders).
function ND.LowerBound(fromId, toId)
	local D = ND.data

	if not D then return 0 end

	local best = 0
	local rf, rt = D.reach[fromId], D.reach[toId]

	if rf and rt and rt - rf > best then best = rt - rf end

	for _, l in ipairs(D.lm) do
		local lf, lt = l.dist[fromId], l.dist[toId]

		if lf and lt and lt - lf > best then best = lt - lf end
	end

	return best * ND.SLACK
end

return ND
