-- The pure model of the shockwave (NavWave): a ring that spreads from the admin over the areas of a fresh navmesh, then fades. Shared file: the client (cl_navwave.lua) draws from it,
-- tests/sh_navwave_test.lua pins it. No screen, no entity, no network here.
--   M.NewIndex(S, ox, oy, oz) -> idx   S = {n, cx, cy, cz} (the centres of the areas). idx:Step(count) -> done indexes up to `count` more areas (resumable: a big mesh is spread over frames).
--                                      Done: idx.order[k] (an area number), idx.dist[k] (its distance), idx.start[b] (first position of bucket b, 0-based; start[nb] is one past the last).
--                                      A bucket sort: the areas are ordered to within M.BUCKET units, in O(n), and the band is found by the offsets of the buckets. Areas farther than MAX_RADIUS are dropped.
--   M.Range(idx, front) -> from, to    the positions of idx.order whose distance is within [front - WIDTH, front] (to the bucket); from > to when none; at most MAX_BAND, the ones nearest the front
--   M.Front(elapsed) -> units          M.Finished(elapsed) -> true once the tail of the wave has passed MAX_RADIUS
--   M.Style(d, front) -> r, g, b, a    integers 0..255; a = 0 outside the band and at MAX_RADIUS: white-cyan at the front, cyan, then deep blue and transparent in the tail

NavMeshNG = NavMeshNG or {}

local M = {}
NavMeshNG.NavWaveModel = M

M.SPEED = 1500 -- units a second
M.WIDTH = 400 -- units: the thickness of the ring
M.MAX_RADIUS = 6000 -- units: where the wave is gone
M.MAX_BAND = 400 -- most areas drawn at once. Measured in game on a 32 589-area mesh: 600 cost 0.66 ms on average and 2.95 ms at the worst frame, over the budget of about 2 ms; 400 keeps the worst frame near it
M.BUCKET = 20 -- units

local NB = math.ceil(M.MAX_RADIUS / M.BUCKET) -- the number of buckets: 0 .. NB - 1

local Index = {}
Index.__index = Index

function M.NewIndex(S, ox, oy, oz)
	return setmetatable({
		S = S, ox = ox, oy = oy, oz = oz,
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
			local dx, dy, dz = S.cx[i] - ox, S.cy[i] - oy, S.cz[i] - oz
			local d = math.sqrt(dx * dx + dy * dy + dz * dz)

			if d < M.MAX_RADIUS then
				local b = math.floor(d / M.BUCKET)
				bucketOf[i], distOf[i] = b, d
				cnt[b] = (cnt[b] or 0) + 1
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
	local lo = math.max(0, math.floor((front - M.WIDTH) / M.BUCKET))
	local hi = math.min(NB - 1, math.floor(front / M.BUCKET))

	if front < 0 or lo > hi then return 1, 0 end

	local from, to = idx.start[lo], idx.start[hi + 1] - 1

	if to - from + 1 > M.MAX_BAND then from = to - M.MAX_BAND + 1 end

	return from, to
end

function M.Front(elapsed)
	return elapsed * M.SPEED
end

function M.Finished(elapsed)
	return M.Front(elapsed) - M.WIDTH > M.MAX_RADIUS
end

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function round(x)
	return math.floor(x + 0.5)
end

-- the colour along the ring: t = 0 at the front, 1 at the end of the tail
local function ramp(t)
	if t < 0.35 then
		local k = t / 0.35

		return lerp(255, 0, k), lerp(255, 230, k), 255 -- white to cyan
	end

	local k = (t - 0.35) / 0.65

	return lerp(0, 20, k), lerp(230, 60, k), 255 -- cyan to deep blue
end

function M.Style(d, front)
	local t = (front - d) / M.WIDTH

	if t < 0 or t > 1 or d >= M.MAX_RADIUS then return 0, 0, 0, 0 end

	local r, g, b = ramp(t)
	local a = 255 * (1 - t) * (1 - t) * (1 - d / M.MAX_RADIUS)

	return round(r), round(g), round(b), math.Clamp(round(a), 0, 255)
end
