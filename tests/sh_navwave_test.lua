-- The pure model of the shockwave (lua/navmeshng/sh_navwave.lua; the client file cl_navwave.lua draws from it). GLuaTest format, server realm, no screen.
--   a. the constants
--   b. the distance index: areas farther than MAX_RADIUS dropped, the rest grouped by bucket, nearest first, built in resumable steps; b2. from S.dist (the path along the links)
--   c. the range of the wave: the positions whose distance is within [front - HALO_W, front + LEAD]
--   d. the cap of the range (MAX_BAND, the newest)
--   e. the look: an orange front that fades in ahead of itself, a cyan trail that fades out behind it; integers 0..255; nothing outside the halo or at MAX_RADIUS
--   f. the timing of the wave (the front, the end) and the tremble of the front's outline
--   g. an empty store
--   i. the glitch: Look says how strong it is (full from the lead to the front, out at GLITCH_W behind), Glitch gives the doubled outline's split and tremble, with bursts
--   h. the reach of an index: the farthest distance it kept

local M

-- a store of areas whose centres lie on the x axis at the given distances
local function storeAt(dists)
	local S = {n = #dists, cx = {}, cy = {}, cz = {}}

	for i, d in ipairs(dists) do
		S.cx[i], S.cy[i], S.cz[i] = d, 0, 0
	end

	return S
end

local function finish(idx)
	local guard = 0

	while not idx:Step(1000) do
		guard = guard + 1
		if guard > 1000 then error("the index never finished") end
	end

	return idx
end

local function built(S)
	return finish(M.NewIndex(S, 0, 0, 0))
end

local function set(idx, from, to)
	local t = {}

	for k = from, to do t[idx.order[k]] = true end

	return t
end

return ({
	groupName = "NavMeshNG navwave (model)",
	beforeEach = function()
		if not NavMeshNG.NavWaveModel then NavMeshNG.Include("navmeshng/sh_navwave.lua") end
		M = NavMeshNG.NavWaveModel
	end,
	cases = {
		{
			name = "a. the constants are the ones of the design",
			func = function()
				expect(M).to.exist()
				expect(M.SPEED).to.equal(1500)
				expect(M.FRONT_W).to.equal(60)
				expect(M.HALO_W).to.equal(1500)
				expect(M.GLITCH_W).to.equal(300)
				expect(M.LEAD).to.equal(120)
				expect(M.MAX_DRAWN).to.equal(500)
				expect(M.MAX_RADIUS).to.equal(10000)
				expect(M.MAX_BAND).to.equal(4000) -- the areas looked at; only MAX_DRAWN of them, the ones in view, are drawn
				expect(M.BUCKET).to.equal(20)
			end
		},
		{
			name = "b. the index drops what is past MAX_RADIUS, groups the rest by bucket nearest first, and is resumable",
			func = function()
				local S = storeAt({100, 5, 11000, 5990, 300})
				local idx = M.NewIndex(S, 0, 0, 0)

				expect(idx:Step(2)).to.beFalse()

				local done, guard = false, 0

				while not done and guard < 100 do
					done = idx:Step(10)
					guard = guard + 1
				end

				expect(done).to.beTrue()
				expect(#idx.order).to.equal(4)
				expect(idx.order[1]).to.equal(2)

				for k = 1, #idx.order - 1 do
					expect(idx.dist[k + 1] >= idx.dist[k] - M.BUCKET).to.beTrue()
				end

				local kept = set(idx, 1, #idx.order)
				expect(kept[1]).to.beTrue()
				expect(kept[2]).to.beTrue()
				expect(kept[4]).to.beTrue()
				expect(kept[5]).to.beTrue()
				expect(kept[3]).to.beNil() -- 11000 u: farther than MAX_RADIUS
			end
		},
		{
			name = "b2. an index of a store that has S.dist uses those distances (the path along the links) and drops the areas that have none",
			func = function()
				local S = storeAt({1, 2, 3, 4})
				S.dist = {[1] = 0, [2] = 100, [4] = 5990} -- the area 3 is behind a wall: no path; the Euclidean distances are ignored
				local idx = finish(M.NewIndex(S))

				expect(#idx.order).to.equal(3)
				local kept = set(idx, 1, 3)
				expect(kept[1]).to.beTrue()
				expect(kept[2]).to.beTrue()
				expect(kept[4]).to.beTrue()
				expect(kept[3]).to.beNil()
				expect(idx.dist[1]).to.equal(0)
				expect(idx.dist[3]).to.equal(5990)
			end
		},
		{
			name = "c. the range holds the areas whose distance is within [front - HALO_W, front + LEAD]: the lead ahead, the front, the trail; nothing older or farther",
			func = function()
				local idx = built(storeAt({100, 5, 11000, 5990, 300}))

				-- front 450: the band is [-1050, 570]: the areas at 5, 100 and 300; not the one at 5990
				local from, to = M.Range(idx, 450)
				local got = set(idx, from, to)
				expect(got[1]).to.beTrue()
				expect(got[5]).to.beTrue()
				expect(got[2]).to.beTrue()
				expect(got[4]).to.beNil()

				-- front 7000: the band is [5500, 7120]: the area at 5990 only, the ones near the origin are out (too old)
				from, to = M.Range(idx, 7000)
				got = set(idx, from, to)
				expect(got[4]).to.beTrue()
				expect(got[1]).to.beNil()
				expect(got[2]).to.beNil()

				-- the lead: the front is at 5900, the area at 5990 is 90 u ahead of it, inside the lead (120)
				from, to = M.Range(idx, 5900)
				expect(set(idx, from, to)[4]).to.beTrue()

				-- the front is not born yet (its lead does not reach any area), or is long gone: an empty range
				from, to = M.Range(idx, -200)
				expect(from > to).to.beTrue()
				from, to = M.Range(idx, 1e9)
				expect(from > to).to.beTrue()
			end
		},
		{
			name = "d. a range of more than MAX_BAND areas is cut to the MAX_BAND newest (the farthest)",
			func = function()
				local d = {}

				for i = 1, 5000 do d[i] = 1000 + (i % 100) end -- 5000 areas between 1000 and 1099

				local idx = built(storeAt(d))
				local from, to = M.Range(idx, 1200) -- all of them are in the halo

				expect(to - from + 1).to.equal(M.MAX_BAND)
				expect(to).to.equal(#idx.order) -- the newest: the last positions
			end
		},
		{
			name = "e. the look: an orange front that fades in ahead of itself, a cyan trail that fades out to nothing behind it, nothing outside the halo or at MAX_RADIUS, integers 0..255",
			func = function()
				local front = 1000
				local r0, g0, b0, a0, f0 = M.Look(1000, front) -- at the front
				local _, _, _, alead, flead = M.Look(1060, front) -- 60 u ahead: the lead, half way in
				local rt, gt, bt, at, ft = M.Look(880, front) -- 120 u behind: the trail
				local _, _, _, amid = M.Look(500, front) -- 500 u behind: dimmer
				local _, _, _, aold = M.Look(-499, front + 1000) -- 1499 u behind: nearly out

				expect(f0).to.beTrue()
				expect(r0).to.beGreaterThan(200) -- orange: red high, blue low
				expect(g0).to.beBetween(100, 180)
				expect(b0).to.beLessThan(80)
				expect(a0).to.beGreaterThan(200)

				expect(flead).to.beTrue()
				expect(alead).to.beBetween(1, a0 - 1) -- fading in
				expect(M.Look(1000 + M.LEAD - 1, front)).to.beGreaterThan(-1)
				expect(select(4, M.Look(1000 + M.LEAD + 1, front))).to.equal(0) -- beyond the lead: dark

				expect(ft).to.beFalse()
				expect(rt).to.equal(0) -- cyan
				expect(gt).to.beGreaterThan(200)
				expect(bt).to.equal(255)
				expect(at).to.beGreaterThan(amid)
				expect(amid).to.beGreaterThan(aold) -- fading out behind
				expect(aold).to.beLessThan(5)
				expect(select(4, M.Look(0, front + M.HALO_W + 1))).to.equal(0) -- older than the halo: out

				expect(select(4, M.Look(M.MAX_RADIUS, M.MAX_RADIUS + 10))).to.equal(0)

				for _, v in ipairs({r0, g0, b0, a0, alead, rt, gt, bt, at, amid, aold}) do
					expect(v).to.beBetween(0, 255)
					expect(v).to.equal(math.floor(v))
				end
			end
		},
		{
			name = "f. the front moves at SPEED; the wave is over once the whole halo has passed the reach; the front's outline trembles",
			func = function()
				expect(M.Front(1)).to.equal(1500)

				local reach = 3000 -- the halo has passed it when front - HALO_W > 3000: 3 s at 1500 u/s

				expect(M.Finished(0, reach)).to.beFalse()
				expect(M.Finished(2.99, reach)).to.beFalse()
				expect(M.Finished(3.01, reach)).to.beTrue()

				-- the tremble: the same area at the same tick always the same, within +-3 u, and not the same for every area or tick
				expect(M.Jitter(5, 7)).to.equal(M.Jitter(5, 7))

				local seen = {}

				for i = 1, 20 do
					local j = M.Jitter(i, 3)
					expect(j).to.beBetween(-3, 3)
					seen[math.floor(j * 1000)] = true
				end

				expect(table.Count(seen) > 10).to.beTrue()
				expect(M.Jitter(5, 7) ~= M.Jitter(5, 8)).to.beTrue()
			end
		},
		{
			name = "g. an empty store: the index is done at the first step and the band is empty",
			func = function()
				local S = {n = 0, cx = {}, cy = {}, cz = {}}
				local idx = M.NewIndex(S, 0, 0, 0)

				expect(idx:Step(10)).to.beTrue()

				local from, to = M.Range(idx, 500)
				expect(from > to).to.beTrue()
			end
		},
		{
			name = "h. the reach of an index is the farthest distance it kept (0 for none): the wave ends from it",
			func = function()
				expect(built(storeAt({100, 5, 11000, 5990, 300})).reach).to.equal(5990)
				expect(built({n = 0, cx = {}, cy = {}, cz = {}}).reach).to.equal(0)
			end
		},
		{
			name = "i. the glitch is full from the lead to the front and fades out over GLITCH_W behind it; its split and tremble are pure, nil when off, and now and then burst wider",
			func = function()
				local front = 1000
				expect(select(6, M.Look(1000, front))).to.equal(1) -- at the front
				expect(select(6, M.Look(1060, front))).to.equal(1) -- in the lead
				expect(select(6, M.Look(850, front))).to.beBetween(0.4, 0.6) -- half way out
				expect(select(6, M.Look(700, front))).to.equal(0) -- GLITCH_W behind: out (the trail itself goes on)
				expect(select(6, M.Look(100, front))).to.equal(0)
				expect(select(6, M.Look(1500, front))).to.equal(0) -- ahead of the lead: nothing at all

				local split, jx, jy = M.Glitch(4, 9, 0)
				expect(split).to.equal(0)
				expect(jx).to.equal(0)
				expect(jy).to.equal(0)

				local s1, x1, y1 = M.Glitch(4, 9, 1)
				local s2, x2, y2 = M.Glitch(4, 9, 1)
				expect(s1).to.equal(s2) -- pure
				expect(x1).to.equal(x2)
				expect(y1).to.equal(y2)

				local widest, bursts, narrowest = 0, 0, math.huge

				for i = 1, 300 do
					local sp, jx2 = M.Glitch(i, 5, 1)
					expect(sp >= 7).to.beTrue() -- never less than the split of the design
					if sp > 7 then bursts = bursts + 1 end
					if sp < narrowest then narrowest = sp end
					if math.abs(jx2) > widest then widest = math.abs(jx2) end
				end

				expect(narrowest).to.equal(7)
				expect(bursts > 20).to.beTrue() -- bursts happen
				expect(bursts < 150).to.beTrue() -- but are not the rule
				expect(widest > 3).to.beTrue() -- a burst trembles wider than the plain jitter
			end
		}
	}
})
