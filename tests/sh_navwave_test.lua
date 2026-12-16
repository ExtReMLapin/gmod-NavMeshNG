-- The pure model of the shockwave (lua/navmeshng/sh_navwave.lua; the client file cl_navwave.lua draws from it). GLuaTest format, server realm, no screen.
--   a. the constants
--   b. the distance index: areas farther than MAX_RADIUS dropped, the rest grouped by bucket, nearest first, built in resumable steps
--   c. the band of the wave: the positions whose distance is within [front - WIDTH, front]
--   d. the cap of the band (MAX_BAND, the ones nearest the front)
--   e. the colour: front bright, tail faint, nothing outside the band or at MAX_RADIUS, integers 0..255
--   f. the timing of the wave
--   g. an empty store

local M

-- a store of areas whose centres lie on the x axis at the given distances
local function storeAt(dists)
	local S = {n = #dists, cx = {}, cy = {}, cz = {}}

	for i, d in ipairs(dists) do
		S.cx[i], S.cy[i], S.cz[i] = d, 0, 0
	end

	return S
end

local function built(S)
	local idx = M.NewIndex(S, 0, 0, 0)
	local guard = 0

	while not idx:Step(1000) do
		guard = guard + 1
		if guard > 1000 then error("the index never finished") end
	end

	return idx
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
				expect(M.WIDTH).to.equal(400)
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
			name = "c. the band holds the areas whose distance is within [front - WIDTH, front], and nothing otherwise",
			func = function()
				local idx = built(storeAt({100, 5, 7000, 5990, 300}))

				-- front 450: the band is [50, 450]: the areas at 100 and 300, not the one at 5
				local from, to = M.Range(idx, 450)
				local got = set(idx, from, to)
				expect(got[1]).to.beTrue()
				expect(got[5]).to.beTrue()
				expect(got[2]).to.beNil()
				expect(got[4]).to.beNil()

				-- front 6190: the band is [5790, 6190]: the area at 5990 only
				from, to = M.Range(idx, 6190)
				got = set(idx, from, to)
				expect(got[4]).to.beTrue()
				expect(got[1]).to.beNil()

				-- the front is not born yet, or is gone: an empty range
				from, to = M.Range(idx, -10)
				expect(from > to).to.beTrue()
				from, to = M.Range(idx, 1e9)
				expect(from > to).to.beTrue()
			end
		},
		{
			name = "d. a band of more than MAX_BAND areas is cut to the MAX_BAND nearest the front",
			func = function()
				local d = {}

				for i = 1, 1000 do d[i] = 1000 + (i % 100) end -- 1000 areas between 1000 and 1099: one band

				local idx = built(storeAt(d))
				local from, to = M.Range(idx, 1200) -- the band [800, 1200] holds all of them

				expect(to - from + 1).to.equal(M.MAX_BAND)
				expect(to).to.equal(#idx.order)
			end
		},
		{
			name = "e. the colour: bright at the front, fading to the tail, nothing outside the band or at MAX_RADIUS, integers 0..255",
			func = function()
				local front = 1000
				local r0, g0, b0, a0 = M.Style(1000, front) -- t = 0
				local _, _, _, a5 = M.Style(800, front) -- t = 0.5
				local _, _, _, a1 = M.Style(600, front) -- t = 1

				expect(r0 >= 200).to.beTrue()
				expect(a0).to.beGreaterThan(a5)
				expect(a5).to.beGreaterThan(a1)
				expect(a1).to.equal(0)

				local _, _, _, ahead = M.Style(1001, front)
				local _, _, _, behind = M.Style(599, front)
				expect(ahead).to.equal(0)
				expect(behind).to.equal(0)

				local _, _, _, far = M.Style(M.MAX_RADIUS, M.MAX_RADIUS)
				expect(far).to.equal(0)

				for _, v in ipairs({r0, g0, b0, a0, a5}) do
					expect(v).to.beBetween(0, 255)
					expect(v).to.equal(math.floor(v))
				end
			end
		},
		{
			name = "f. the front moves at SPEED and the wave is over once its tail has passed MAX_RADIUS",
			func = function()
				expect(M.Front(1)).to.equal(1500)
				expect(M.Finished(0)).to.beFalse()
				expect(M.Finished(4)).to.beFalse()
				expect(M.Finished(4.3)).to.beTrue()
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
		}
	}
})
