-- THE BORDERS OF A COVER (NG.ShortenBorders, lua/navmeshng/navgen/sv_navgen_borders.lua). A bot that crosses a border gets one more point on its path, and the engine traces towards every point near the
-- bot each tick: the cost of following a path goes with the length of the borders between the areas. The pass cuts a rectangle and its neighbours again and keeps the cut only when it is shorter.
-- GLuaTest format, server realm, pure: synthetic worlds, no map, no trace. The invariants are those of any cover (check below).

local NG
local BODY = 26
local HALF = BODY / 2
local STEP = 18

-- the synthetic world of sv_navgen_test.lua (boxes {x0, y0, x1, y1, z0, z1} on a floor of height heightAt(x, y); `floors` = a list or a function (x, y) -> list of floors)
local function world(walls, heightAt, floors)
	heightAt = heightAt or function() return 0 end

	local W = {}

	function W.fits(x, y, z)
		for i = 1, #walls do
			local b = walls[i]

			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then
				return false
			end
		end

		return true
	end

	function W.floor(x, y, zHint)
		if floors then
			local best
			local list = type(floors) == "function" and floors(x, y) or floors

			for i = 1, #list do
				local f = list[i]

				if f <= zHint + 20 and f >= zHint - 64 and (not best or f > best) then best = f end
			end

			return best
		end

		local z = heightAt(x, y)

		if z > zHint + 20 or z < zHint - 64 then return nil end

		return z
	end

	function W.below(x, y, zFrom)
		local list = floors and (type(floors) == "function" and floors(x, y) or floors) or {heightAt(x, y)}
		local best

		for i = 1, #list do
			if list[i] <= zFrom and (not best or list[i] > best) then best = list[i] end
		end

		if best == nil then return nil, "none" end

		return best, true
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5

			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then return false end
		end

		return true
	end

	return W
end

local function ring(x0, y0, x1, y1)
	return {
		{x0 - 20, y0 - 20, x0, y1 + 20, -500, 200},
		{x1, y0 - 20, x1 + 20, y1 + 20, -500, 200},
		{x0 - 20, y0 - 20, x1 + 20, y0, -500, 200},
		{x0 - 20, y1, x1 + 20, y1 + 20, -500, 200}
	}
end

local BITX, BITY = 1, 4

-- the invariants of any cover; returns the number of rectangles with a short side of one cell
local function check(G, R, cap, tol)
	tol = tol or 5
	local per, thin = {}, 0

	for c = 1, G.count do
		local i = R.id[c]

		expect(i).to.exist()
		expect(G.ix[c] >= R.x0[i] and G.ix[c] <= R.x1[i] and G.iy[c] >= R.y0[i] and G.iy[c] <= R.y1[i]).to.beTrue()

		local plane = R.zf[i] + R.gx[i] * (G.ix[c] - R.x0[i]) + R.gy[i] * (G.iy[c] - R.y0[i])

		expect(math.abs(G.zv[c] - plane) <= tol + 1e-6).to.beTrue()
		per[i] = (per[i] or 0) + 1
	end

	for i = 1, R.count do
		local w, h = R.x1[i] - R.x0[i] + 1, R.y1[i] - R.y0[i] + 1

		expect(per[i]).to.equal(w * h) -- a full box: no gap, no overlap
		expect(w <= (cap or 96) and h <= (cap or 96)).to.beTrue()

		if math.min(w, h) == 1 then thin = thin + 1 end
	end

	-- no refused move inside a rectangle
	for c = 1, G.count do
		local i = R.id[c]

		for _, k in ipairs({1, 3}) do
			local mask = k == 1 and BITX or BITY
			local nx, ny = G.ix[c] + (k == 1 and 1 or 0), G.iy[c] + (k == 3 and 1 or 0)

			if nx <= R.x1[i] and ny <= R.y1[i] then
				expect(bit.band(G.dirs[c], mask) ~= 0).to.beTrue()
			end
		end
	end

	return thin
end


-- a cover cut by hand: at(ix, iy) names the rectangle of a cell (full boxes only), flat planes
local function handCut(G, at)
	local R = {count = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, z = {}, zf = {}, gx = {}, gy = {}, id = {}}
	local num = {}

	for c = 1, G.count do
		local name = at(G.ix[c], G.iy[c])
		local r = num[name]

		if r == nil then
			r = R.count + 1
			num[name], R.count = r, r
			R.x0[r], R.y0[r], R.x1[r], R.y1[r] = G.ix[c], G.iy[c], G.ix[c], G.iy[c]
			R.z[r], R.zf[r], R.gx[r], R.gy[r] = G.zv[c], G.zv[c], 0, 0
		end

		R.id[c] = r
		R.x0[r], R.y0[r] = math.min(R.x0[r], G.ix[c]), math.min(R.y0[r], G.iy[c])
		R.x1[r], R.y1[r] = math.max(R.x1[r], G.ix[c]), math.max(R.y1[r], G.iy[c])
	end

	return R
end

local function pillars(n, w, h, seed)
	local walls = ring(0, 0, w, h)

	math.randomseed(seed)

	for _ = 1, n do
		local x, y = math.random(40, w - 80), math.random(40, h - 80)

		walls[#walls + 1] = {x, y, x + math.random(10, 60), y + math.random(10, 60), -500, 200}
	end

	return walls
end

return ({
	groupName = "NavMeshNG borders of a cover (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "borders: NG.BorderLength is the sum of width + height over the rectangles, in cells",
			func = function()
				expect(NG.BorderLength({count = 2, x0 = {1, 5}, y0 = {1, 1}, x1 = {4, 5}, y1 = {3, 1}})).to.equal(4 + 3 + 1 + 1)
			end
		},
		{
			name = "borders: an open room cut in strips by hand becomes one rectangle",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 169, 169)), {{65, 65, 0}})
				local R = handCut(G, function(ix) return ix end)

				expect(G.count).to.equal(144)
				expect(R.count).to.equal(12)

				local M, st = NG.ShortenBorders(G, R)

				check(G, M)
				expect(M.count).to.equal(1)
				expect(st.before).to.equal(12 * 13)
				expect(st.after).to.equal(24)
				expect(R.count).to.equal(12) -- the cover given is not changed
			end
		},
		{
			name = "borders: an L shaped room where the largest rectangle first leaves the longer cut gets the shorter one",
			func = function()
				local walls = ring(0, 0, 195, 143)

				walls[#walls + 1] = {65, 52, 300, 300, -500, 200} -- 4 cells wide and 10 high, 14 wide and 3 high: 42 cells across (cut 4 long) or 40 cells up (cut 3 long)

				local G = NG.Sample(world(walls), {{26, 26, 0}})
				local R = handCut(G, function(ix, iy) return iy <= 3 and "across" or "up" end)

				expect(G.count).to.equal(70)
				expect(NG.BorderLength(R)).to.equal(28)

				local M = NG.ShortenBorders(G, R)

				check(G, M)
				expect(M.count).to.equal(2)
				expect(NG.BorderLength(M)).to.equal(27)
			end
		},
		{
			name = "borders: rooms full of pillars: a valid cover, never a longer border than before, shorter on the whole, the same result twice",
			func = function()
				local was, is = 0, 0

				for seed = 1, 6 do
					local G = NG.Sample(world(pillars(14, 780, 780, seed)), {{20, 20, 0}})
					local R = NG.AnchoredRectangles(G)
					local M, st = NG.ShortenBorders(G, R)
					local M2 = NG.ShortenBorders(G, R)

					check(G, M)
					expect(st.before).to.equal(NG.BorderLength(R))
					expect(st.after).to.equal(NG.BorderLength(M))
					expect(st.after + st.areaCost * M.count <= st.before + st.areaCost * R.count).to.beTrue()
					expect(M2.count).to.equal(M.count)

					for c = 1, G.count do expect(M2.id[c]).to.equal(M.id[c]) end

					was, is = was + st.before, is + st.after
				end

				expect(is).to.beLessThan(was)
			end
		},
		{
			name = "borders: on a hill every cell stays within the tolerance of the plane of its rectangle",
			func = function()
				local function hill(x, y) return 30 * math.sin(x / 90) + 24 * math.cos(y / 70) end

				local G = NG.Sample(world(ring(0, 0, 780, 780), hill), {{390, 390, hill(390, 390)}})
				local R = NG.AnchoredRectangles(G)
				local M, st = NG.ShortenBorders(G, R)

				expect(G.count).to.beGreaterThan(1000)
				check(G, M)
				expect(st.after <= st.before).to.beTrue()
			end
		},
		{
			name = "borders: the size cap holds",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})
				local M = NG.ShortenBorders(G, handCut(G, function(ix) return ix end), {maxCells = 19})

				check(G, M, 19)
				expect(M.count).to.equal(1)
				check(G, NG.ShortenBorders(G, NG.AnchoredRectangles(G, {maxCells = 5}), {maxCells = 5}), 5)
			end
		},
		{
			name = "borders: a door-frame cell never joins a rectangle of ordinary cells",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				G.noMerge = {}

				for c = 1, G.count do if G.ix[c] == 9 and G.iy[c] >= 4 and G.iy[c] <= 8 then G.noMerge[c] = true end end

				-- the frame's cells are a rectangle of their own, the floor around it in four
				local M = NG.ShortenBorders(G, handCut(G, function(ix, iy) return ix < 9 and "w" or ix > 9 and "e" or iy < 4 and "s" or iy > 8 and "n" or "frame" end))
				local kind = {}

				check(G, M)

				for c = 1, G.count do
					local k = G.noMerge[c] or false

					if kind[M.id[c]] == nil then kind[M.id[c]] = k end

					expect(kind[M.id[c]]).to.equal(k)
				end
			end
		},
		{
			name = "borders: two landings side by side, one within a step of the floor before them and one too high, do not become one rectangle: the bot would walk against the high one",
			func = function()
				-- the floor at 0 (y < 130); behind it a landing at 15 (x >= 130, a step) and one at 24 (x < 130, too high from the floor, a step from the other landing)
				local W = world(ring(0, 0, 260, 260), function(x, y) return y < 130 and 0 or x < 130 and 24 or 15 end)
				local G = NG.Sample(W, {{65, 65, 0}, {195, 195, 15}, {65, 195, 24}})
				local R = handCut(G, function(ix, iy) return (iy < 10 and "low" or ix < 10 and "high" or "step") .. (iy >= 10 and iy or 0) end)

				expect(G.count).to.equal(361)

				local M = NG.ShortenBorders(G, R)

				check(G, M)
				expect(NG.BorderLength(M)).to.beLessThan(NG.BorderLength(R))

				local kind = {}

				for c = 1, G.count do
					if G.iy[c] == 10 then -- the row beside the floor
						local k = G.ix[c] < 10

						if kind[M.id[c]] == nil then kind[M.id[c]] = k end

						expect(kind[M.id[c]]).to.equal(k)
					end
				end
			end
		},
		{
			name = "borders: every mesh made before the new cut and the tops of the props is generated once again (owner, 2026-12-29)",
			func = function()
				expect(NavMeshNG.NavPrep.GEN_VERSION >= 21).to.beTrue()
				expect(NavMeshNG.NavPrep.GEN_OLDEST >= 21).to.beTrue()
				expect(NavMeshNG.NavParts.Old("mesh", 20)).to.beTrue()
			end
		},
		{
			name = "borders: the plan of the product has the pass (navmeshng_navgen_borders, on), and its floor is cut with shorter borders",
			func = function()
				local NP = NavMeshNG.Require("NavPrep")

				expect(GetConVar("navmeshng_navgen_borders"):GetDefault()).to.equal("1")
				expect(NP.PlanOptions({borders = true}).borders).to.beTrue()
				expect(NP.PlanOptions({borders = false}).borders).to.beFalse()

				local walls = pillars(14, 780, 780, 3)
				local function planned(on)
					local p = NP.PlanMesh(world(walls), {seeds = {{20, 20, 0}}, bounds = {0, 0, 780, 780}}, {cell = 13, decomp = "best", edgeRows = true, mergeFlat = true, borders = on, memMB = 2000})

					return NG.BorderLength(p.R)
				end

				expect(planned(true)).to.beLessThan(planned(false))
			end
		},
		{
			name = "the passes of a step follow each other on the bar: the parts of the sampling, the rectangles, the links and the edges go from 0 to the end of the step and never back",
			func = function()
				local NP = NavMeshNG.Require("NavPrep")
				local walls = pillars(14, 780, 780, 3)
				local last, back, parts = {}, {}, {}

				local function tick(done, total, phase, from, to)
					from, to = from or 0, to or 1
					local share = from + (to - from) * (total > 0 and math.min(done / total, 1) or 0)
					-- 0 of 1: a pass that only starts. 0.06: the part of the first pass over the rectangles, which has several loops inside
					if total > 1 and share < (last[phase] or 0) - 0.06 then back[#back + 1] = phase end
					last[phase] = math.max(last[phase] or 0, share)
					parts[phase] = parts[phase] or {}
					parts[phase][from .. "-" .. to] = true
				end

				local plan = NP.PlanMesh(world(walls), {seeds = {{20, 20, 0}}, bounds = {0, 0, 780, 780}}, {cell = 13, decomp = "best", edgeRows = true, mergeFlat = true, borders = true, edgeReach = true,
					touchLinks = true, dropSlivers = true, links = true, memMB = 2000, tick = tick})
				expect(plan).to.exist()
				expect(table.concat(back, " ")).to.equal("")
				expect(parts.sampling["0.1-0.8"]).to.beTrue() -- the cells; the seeds before, the slabs after
				for _, phase in ipairs({"rectangles", "links", "jumps", "edges"}) do expect(phase .. " " .. tostring(table.Count(parts[phase] or {}) > 1)).to.equal(phase .. " true") end
				for _, phase in ipairs({"rectangles", "edges"}) do expect(last[phase] > 0.9).to.beTrue() end
			end
		},
		{
			name = "borders: two floors over each other stay apart",
			func = function()
				local W = world({}, nil, function(x, y)
					if x < 0 or y < 0 or x > 520 or y > 260 then return {} end

					return {0, 160}
				end)
				local G = NG.Sample(W, {{130, 130, 0}, {130, 130, 160}})
				local M = NG.ShortenBorders(G, handCut(G, function(ix, iy) return ix end))

				-- the hand cut puts both floors in one strip: not a full box, so nothing is touched
				expect(G.count).to.beGreaterThan(1000)

				local ok = NG.ShortenBorders(G, NG.AnchoredRectangles(G))

				check(G, ok)
				expect(ok.count).to.equal(2)
				expect(M.count).to.beGreaterThan(2)
			end
		}
	}
})
