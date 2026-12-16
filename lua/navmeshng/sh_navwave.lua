-- The pure model of the shockwave (NavWave): a halo spreads from the admin over the areas of a fresh navmesh, along the links (it does not cross walls): an orange front, a cyan trail behind it that
-- fades out to nothing over HALO_W units, and a short lead ahead of the front that fades in. Shared file: the client (cl_navwave.lua) draws from it, tests/sh_navwave_test.lua pins it.
-- No screen, no entity, no network here.
--   M.NewIndex(S [, ox, oy, oz]) -> idx   S = {n, cx, cy, cz [, dist]}. With S.dist (the length of the path along the links, nil when there is none) it indexes those; without, the Euclidean distance to (ox, oy, oz).
--                                      idx:Step(count) -> done indexes up to `count` more areas (resumable: a big mesh is spread over frames).
--                                      Done: idx.order[k] (an area number), idx.dist[k] (its distance), idx.start[b] (first position of bucket b, 0-based; start[nb] is one past the last), idx.reach (the farthest kept).
--                                      A bucket sort: the areas are ordered to within M.BUCKET units, in O(n). Areas at MAX_RADIUS or farther are dropped.
--   M.Range(idx, front) -> from, to    the positions of idx.order whose distance is within [front - HALO_W, front + LEAD] (to the bucket); from > to when none; at most MAX_BAND, the farthest ones (the newest)
--   M.Front(elapsed) -> units          M.Finished(elapsed, reach) -> true once the whole halo has passed the reach
--   M.Look(d, front) -> r, g, b, a, isFront, glitch   integers 0..255; glitch 0..1 (1 from the lead to the front, fading to 0 at GLITCH_W behind it); a = 0 outside [front - HALO_W, front + LEAD] and at MAX_RADIUS. Orange from the lead to FRONT_W behind the front, cyan fading out behind.
--   M.Jitter(i, tick) -> -3..3         a pure hash: the same area and tick give the same value
--   M.Glitch(i, tick, g) -> split, jx, jy   the doubled outline: the red one is shifted by -split, the cyan one by +split on x, both by (jx, jy); bursts now and then (about one area in five) make it three times wider

NavMeshNG = NavMeshNG or {}

local M = {}
NavMeshNG.NavWaveModel = M

M.SPEED = 1500 -- units a second
M.FRONT_W = 60 -- units: the thickness of the orange front
M.HALO_W = 1500 -- units: how far behind the front the trail reaches before it is out
M.GLITCH_W = 300 -- units: how far behind the front the glitch (the doubled, trembling outline) still shows, fading out
M.LEAD = 120 -- units: how far ahead of the front the first light shows (it fades in)
M.MAX_RADIUS = 10000 -- units: where the wave is gone
M.MAX_BAND = 4000 -- most areas the client looks at a frame (the newest ones of the halo); it draws at most MAX_DRAWN of those, the ones in view
M.MAX_DRAWN = 500 -- most areas drawn at once. Measured in game on a 32 589-area mesh with the earlier effect: 600 cost 0.66 ms on average and 2.95 ms at the worst frame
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
	local lo = math.max(0, math.floor((front - M.HALO_W) / M.BUCKET))
	local hi = math.min(NB - 1, math.floor((front + M.LEAD) / M.BUCKET))

	if front + M.LEAD < 0 or lo > hi then return 1, 0 end

	local from, to = idx.start[lo], idx.start[hi + 1] - 1

	if to - from + 1 > M.MAX_BAND then from = to - M.MAX_BAND + 1 end

	return from, to
end

function M.Front(elapsed)
	return elapsed * M.SPEED
end

function M.Finished(elapsed, reach)
	return M.Front(elapsed) - M.HALO_W > reach
end

local function round(x)
	return math.floor(x + 0.5)
end

function M.Look(d, front)
	local ahead = front - d

	if ahead < -M.LEAD or ahead > M.HALO_W or d >= M.MAX_RADIUS then return 0, 0, 0, 0, false, 0 end

	if ahead < 0 then
		local t = 1 + ahead / M.LEAD -- the lead: fades in up to the front

		return 255, 140, 20, math.Clamp(round(255 * t * t), 0, 255), true, 1
	end

	if ahead < M.FRONT_W then
		local a = 255 * (1 - 0.4 * ahead / M.FRONT_W) -- the front: orange

		return 255, 140, 20, math.Clamp(round(a), 0, 255), true, 1
	end

	local k = (ahead - M.FRONT_W) / (M.HALO_W - M.FRONT_W)
	local a = 255 * 0.8 * (1 - k) * (1 - k) -- the trail: cyan, fading out to nothing at the old edge

	return 0, 230, 255, math.Clamp(round(a), 0, 255), false, math.max(0, 1 - ahead / M.GLITCH_W)
end

function M.Jitter(i, tick)
	local h = math.sin(i * 127.1 + tick * 311.7) * 43758.5453

	return (h - math.floor(h) - 0.5) * 6
end

function M.Glitch(i, tick, g)
	local burst = math.abs(M.Jitter(i, tick + 0.5)) > 2.4 and 3 or 1 -- about one area in five

	return 7 * g * (burst > 1 and 2 or 1), M.Jitter(i, tick) * g * burst, M.Jitter(i + 7919, tick) * g
end
