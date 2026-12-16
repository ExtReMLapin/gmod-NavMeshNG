-- The pure model of the shockwave (lua/navmeshng/sh_navwave.lua; the client file cl_navwave.lua draws from it). GLuaTest format, server realm, no screen.
--   a. the constants
--   b. the distance index: areas farther than MAX_RADIUS dropped, the rest grouped by bucket, nearest first, built in resumable steps; b2. from S.dist (the path along the links)
--   c. the range of the wave: every position whose distance is within [0, front]: the front and the trail behind it
--   d. the cap of the range (MAX_BAND, the ones nearest the front)
--   e. the look: an orange front, then a cyan trail that holds, faded by the whole wave; integers 0..255; nothing ahead of the front or at MAX_RADIUS
--   f. the timing of the wave (the front, the fade at the end, the end) and the tremble of the front's outline
--   g. an empty store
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
				expect(M.FADE).to.equal(1.1)
				expect(M.MAX_RADIUS).to.equal(6000)
				expect(M.MAX_BAND).to.equal(400) -- measured: 600 areas cost 2.95 ms at the worst frame on a 32 589-area mesh, over the budget of about 2 ms
				expect(M.BUCKET).to.equal(20)
			end
		},
		{
			name = "b. the index drops what is past MAX_RADIUS, groups the rest by bucket nearest first, and is resumable",
			func = function()
				local S = storeAt({100, 5, 7000, 5990, 300})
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
				expect(kept[3]).to.beNil() -- 7000 u: farther than MAX_RADIUS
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
			name = "c. the range holds every area whose distance is within [0, front] (the front and the trail), and nothing ahead of the front",
			func = function()
				local idx = built(storeAt({100, 5, 7000, 5990, 300}))

				-- front 450: the areas at 5, 100 and 300; not the one at 5990
				local from, to = M.Range(idx, 450)
				local got = set(idx, from, to)
				expect(got[1]).to.beTrue()
				expect(got[5]).to.beTrue()
				expect(got[2]).to.beTrue()
				expect(got[4]).to.beNil()

				-- the front is past everything (the end of the wave, in the fade): every area that was kept
				from, to = M.Range(idx, 1e9)
				got = set(idx, from, to)
				expect(got[4]).to.beTrue()
				expect(got[1]).to.beTrue()
				expect(got[3]).to.beNil() -- 7000 u: dropped by the index

				-- the front is not born yet: an empty range
				from, to = M.Range(idx, -10)
				expect(from > to).to.beTrue()
			end
		},
		{
			name = "d. a range of more than MAX_BAND areas is cut to the MAX_BAND nearest the front",
			func = function()
				local d = {}

				for i = 1, 1000 do d[i] = 1000 + (i % 100) end -- 1000 areas between 1000 and 1099

				local idx = built(storeAt(d))
				local from, to = M.Range(idx, 1200) -- all of them are behind the front

				expect(to - from + 1).to.equal(M.MAX_BAND)
				expect(to).to.equal(#idx.order) -- the ones nearest the front: the last positions
			end
		},
		{
			name = "e. the look: an orange front, a cyan trail that holds then fades with the wave, nothing ahead of the front or at MAX_RADIUS, integers 0..255",
			func = function()
				local front = 1000
				local r0, g0, b0, a0, f0 = M.Look(1000, front, 1) -- at the front
				local rt, gt, bt, at, ft = M.Look(900, front, 1) -- 100 u behind: the trail
				local _, _, _, afar = M.Look(100, front, 1) -- far behind: dimmer, still lit
				local _, _, _, aout = M.Look(1001, front, 1) -- ahead of the front
				local _, _, _, aend = M.Look(900, front, 0) -- the wave has faded out

				expect(f0).to.beTrue()
				expect(r0).to.beGreaterThan(200) -- orange: red high, blue low
				expect(g0).to.beBetween(100, 180)
				expect(b0).to.beLessThan(80)
				expect(a0).to.beGreaterThan(200)

				expect(ft).to.beFalse()
				expect(rt).to.equal(0) -- cyan
				expect(gt).to.beGreaterThan(200)
				expect(bt).to.equal(255)
				expect(at).to.beGreaterThan(afar)
				expect(afar).to.beGreaterThan(40) -- the trail holds
				expect(aout).to.equal(0)
				expect(aend).to.equal(0)

				local _, _, _, half = M.Look(900, front, 0.5)
				expect(half).to.beGreaterThan(0)
				expect(half).to.beLessThan(at)

				local _, _, _, far = M.Look(M.MAX_RADIUS, M.MAX_RADIUS + 10, 1)
				expect(far).to.equal(0)

				for _, v in ipairs({r0, g0, b0, a0, rt, gt, bt, at, afar, half}) do
					expect(v).to.beBetween(0, 255)
					expect(v).to.equal(math.floor(v))
				end
			end
		},
		{
			name = "f. the front moves at SPEED; the trail holds until the front has passed the reach, then fades over FADE seconds, then the wave is over; the front's outline trembles",
			func = function()
				expect(M.Front(1)).to.equal(1500)

				local reach = 3000
				local tEnd = (reach + M.FRONT_W) / M.SPEED -- 2.04 s: the front has left the farthest area

				expect(M.Fade(0, reach)).to.equal(1)
				expect(M.Fade(tEnd - 0.01, reach)).to.equal(1)
				expect(M.Fade(tEnd + M.FADE / 2, reach)).to.beBetween(0.45, 0.55)
				expect(M.Fade(tEnd + M.FADE + 1, reach)).to.equal(0)

				expect(M.Finished(0, reach)).to.beFalse()
				expect(M.Finished(tEnd, reach)).to.beFalse()
				expect(M.Finished(tEnd + M.FADE - 0.01, reach)).to.beFalse()
				expect(M.Finished(tEnd + M.FADE + 0.01, reach)).to.beTrue()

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
				expect(built(storeAt({100, 5, 7000, 5990, 300})).reach).to.equal(5990)
				expect(built({n = 0, cx = {}, cy = {}, cz = {}}).reach).to.equal(0)
			end
		}
	}
})
