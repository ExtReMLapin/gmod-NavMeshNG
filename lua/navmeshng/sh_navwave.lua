-- The pure model of the shockwave (NavWave): an orange front spreads from the admin over the areas of a fresh navmesh, along the links (it does not cross walls), and leaves a cyan trail that holds,
-- then fades out. Shared file: the client (cl_navwave.lua) draws from it, tests/sh_navwave_test.lua pins it. No screen, no entity, no network here.
--   M.NewIndex(S [, ox, oy, oz]) -> idx   S = {n, cx, cy, cz [, dist]}. With S.dist (the length of the path along the links, nil when there is none) it indexes those; without, the Euclidean distance to (ox, oy, oz).
--                                      idx:Step(count) -> done indexes up to `count` more areas (resumable: a big mesh is spread over frames).
--                                      Done: idx.order[k] (an area number), idx.dist[k] (its distance), idx.start[b] (first position of bucket b, 0-based; start[nb] is one past the last), idx.reach (the farthest kept).
--                                      A bucket sort: the areas are ordered to within M.BUCKET units, in O(n). Areas at MAX_RADIUS or farther are dropped.
--   M.Range(idx, front) -> from, to    the positions of idx.order whose distance is within [0, front] (to the bucket); from > to when none; at most MAX_BAND, the ones nearest the front
--   M.Front(elapsed) -> units          M.Fade(elapsed, reach) -> 0..1 (1 until the front has left the reach, then down to 0 over FADE seconds)          M.Finished(elapsed, reach) -> true when faded out
--   M.Look(d, front, fade) -> r, g, b, a, isFront   integers 0..255; a = 0 ahead of the front, at MAX_RADIUS and when faded out. The front (FRONT_W units) is orange, the trail behind it cyan and holding.
--   M.Jitter(i, tick) -> -3..3         the tremble of the outline of the front's areas (a pure hash: the same area and tick give the same value)

NavMeshNG = NavMeshNG or {}

local M = {}
NavMeshNG.NavWaveModel = M

M.SPEED = 1500 -- units a second
M.FRONT_W = 60 -- units: the thickness of the orange front
M.FADE = 1.1 -- seconds: the trail goes out over this time once the front has left the farthest area
M.MAX_RADIUS = 6000 -- units: where the wave is gone
M.MAX_BAND = 400 -- most areas drawn at once (the front and the trail just behind it: the ones nearest the front). Measured in game on a 32 589-area mesh: 600 cost 0.66 ms on average and 2.95 ms at the worst frame, over the budget of about 2 ms; 400 keeps the worst frame near it
M.BUCKET = 20 -- units

local NB = math.ceil(M.MAX_RADIUS / M.BUCKET) -- the number of buckets: 0 .. NB - 1

local Index = {}
Index.__index = Index

function M.NewIndex(S, ox, oy, oz)
	return setmetatable({
		S = S, ox = ox, oy = oy, oz = oz, reach = 0,
		phase = 1, cursor = 1,
		bucketOf = {}, distOf = {}, count = {}, fill = {},
		order = {}, dist = {}, start = {}, done = false
	}, Index)
end

-- phase 1: the bucket and the distance of each area; phase 2: the offsets; phase 3: each area to its place. `count` areas per call across the phases.
function Index:Step(count)
	if self.done then return true end

	local S = self.S
	local budget = count

	if self.phase == 1 then
		local bucketOf, distOf, cnt = self.bucketOf, self.distOf, self.count
		local ox, oy, oz = self.ox, self.oy, self.oz
		local i = self.cursor

		while i <= S.n and budget > 0 do
			local d

			if S.dist then
				d = S.dist[i] -- the path along the links: nil when the area cannot be reached
			else
				local dx, dy, dz = S.cx[i] - ox, S.cy[i] - oy, S.cz[i] - oz
				d = math.sqrt(dx * dx + dy * dy + dz * dz)
			end

			if d and d < M.MAX_RADIUS then
				local b = math.floor(d / M.BUCKET)
				bucketOf[i], distOf[i] = b, d
				cnt[b] = (cnt[b] or 0) + 1

				if d > self.reach then self.reach = d end
			end

			i = i + 1
			budget = budget - 1
		end

		self.cursor = i

		if i <= S.n then return false end

		-- the offsets: a bucket of c areas takes c places
		local pos = 1

		for b = 0, NB - 1 do
			self.start[b] = pos
			self.fill[b] = pos
			pos = pos + (cnt[b] or 0)
		end

		self.start[NB] = pos
		self.phase, self.cursor = 2, 1
	end

	local bucketOf, distOf, fill = self.bucketOf, self.distOf, self.fill
	local i = self.cursor

	while i <= S.n and budget > 0 do
		local b = bucketOf[i]

		if b then
			local p = fill[b]
			self.order[p], self.dist[p] = i, distOf[i]
			fill[b] = p + 1
		end

		i = i + 1
		budget = budget - 1
	end

	self.cursor = i

	if i <= S.n then return false end

	self.done = true
	self.bucketOf, self.distOf, self.count, self.fill = nil, nil, nil, nil -- the work tables are not kept

	return true
end

function M.Range(idx, front)
	if front < 0 then return 1, 0 end

	local hi = math.min(NB - 1, math.floor(front / M.BUCKET))
	local from, to = idx.start[0], idx.start[hi + 1] - 1

	if to - from + 1 > M.MAX_BAND then from = to - M.MAX_BAND + 1 end

	return from, to
end

function M.Front(elapsed)
	return elapsed * M.SPEED
end

local function tEnd(reach)
	return (reach + M.FRONT_W) / M.SPEED
end

function M.Fade(elapsed, reach)
	local over = elapsed - tEnd(reach)

	if over <= 0 then return 1 end

	return math.Clamp(1 - over / M.FADE, 0, 1)
end

function M.Finished(elapsed, reach)
	return elapsed > tEnd(reach) + M.FADE
end

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function round(x)
	return math.floor(x + 0.5)
end

function M.Look(d, front, fade)
	local ahead = front - d

	if ahead < 0 or d >= M.MAX_RADIUS or fade <= 0 then return 0, 0, 0, 0, false end

	if ahead < M.FRONT_W then
		local a = 255 * (1 - 0.6 * ahead / M.FRONT_W) * fade -- the front: orange, brightest at its edge

		return 255, 140, 20, math.Clamp(round(a), 0, 255), true
	end

	local k = math.Clamp((ahead - M.FRONT_W) / 400, 0, 1)
	local a = 255 * lerp(0.8, 0.34, k) * fade -- the trail: cyan, dimmer the farther behind the front, still lit

	return 0, 230, 255, math.Clamp(round(a), 0, 255), false
end

function M.Jitter(i, tick)
	local h = math.sin(i * 127.1 + tick * 311.7) * 43758.5453

	return (h - math.floor(h) - 0.5) * 6
end
