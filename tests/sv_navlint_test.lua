-- NM-16 (agent fmesh, 2026-11-27): the QUALITY of the mesh our generator builds. The owner: "the generated areas, close but not linked, often in the stairs"
-- and "on the base one it is one big rectangle for the corridor, on the generated one several small ones". NavMeshNG.NavLint (lua/navmeshng/navgen/sv_navlint.lua) measures a mesh; the
-- generator's NM-16 passes (lua/navmeshng/navgen/sv_navgen_quality.lua, NG.Relink, the riser and prune rules of sv_navgen.lua) fix what it found on gm_lakeview:
--   links the portal rule cut on the bounds BEFORE NG.EdgeReach pushed the sides (628 on gm_lakeview, 26 u), the riser rule taking a stair tread for a riser, a moved strip
--   overlapping its neighbour (147), touching areas with no grid move between them, and the greedy cover's strips (gm_construct 26 u: 61 % of the areas thin).
-- Pure: hand-made areas and synthetic worlds (the seam of sv_navgen_test.lua), the plan of NP.PlanMesh.

local NG, NP, NL, X -- X = tests/lib/navlint.lua
local HALF, STEP = 13, 18

-- walls {x0, y0, x1, y1, z0, z1} on a floor heightAt(x, y) (0); holes {x0, y0, x1, y1} have no floor
local function world(walls, heightAt, holes)
	heightAt = heightAt or function() return 0 end
	holes = holes or {}

	local W = {}

	function W.fits(x, y, z)
		for i = 1, #walls do
			local b = walls[i]

			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	function W.floor(x, y, zHint)
		for i = 1, #holes do
			local h = holes[i]

			if x >= h[1] and x <= h[3] and y >= h[2] and y <= h[4] then return nil end
		end

		local z = heightAt(x, y)

		if z > zHint + 20 or z < zHint - 64 then return nil end

		return z
	end

	function W.below(x, y, zFrom)
		local z = heightAt(x, y)

		if z <= zFrom then return z, true end

		return nil, "none"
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

-- every NM-16 pass on (the defaults of the product), or every one off (the generator before NM-16)
local ON = {edgeReach = true, nudge = true, links = true, edgeRows = true, mergeFlat = true, touchLinks = true, shiftHold = true, relink = true, pruneHops = 2, decomp = "best"}
local OFF = {edgeReach = true, nudge = true, links = true, decomp = "greedy"}

local function plan(W, seeds, cell, base, extra)
	local po = {cell = cell, memMB = 100000, cap = 10000000}

	for k, v in pairs(base) do po[k] = v end
	for k, v in pairs(extra or {}) do po[k] = v end

	local P = assert(NP.PlanMesh(W, {seeds = seeds, doors = extra and extra.doors}, po))
	local areas, rectOf = X.FromPlan(P.G, P.R, P.L, P.keep)
	local lint = X.Lint(areas, {walk = function(ax, ay, az, bx, by, bz) if W.sweep(ax, ay, az, bx, by, bz) then return nil end return "wall" end,
		whyGen = function(a, b) return X.WhyUnlinked(P.G, P.R, P.L, rectOf[a], rectOf[b]) end})

	return P, areas, lint
end

-- every cell in exactly one rectangle, inside its extents
local function exactCover(G, R)
	local n = 0

	for r = 1, R.count do
		n = n + (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1)
	end

	for c = 1, G.count do
		local r = R.id[c]

		if not r then return false, "cell " .. c .. " has no rectangle" end
		if G.ix[c] < R.x0[r] or G.ix[c] > R.x1[r] or G.iy[c] < R.y0[r] or G.iy[c] > R.y1[r] then return false, "cell " .. c .. " outside its rectangle" end
	end

	local holes = 0

	for _ in pairs(R.holeAt or {}) do holes = holes + 1 end

	return n == G.count + holes, "cells " .. G.count .. " + holes " .. holes .. " against rectangle cells " .. n
end

local function A(x0, y0, x1, y1, z, to, attr)
	return {id = 0, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = z, zNE = z, zSE = z, zSW = z, to = to or {}, attr = attr or 0}
end

return ({
	groupName = "NavMeshNG navmesh quality NM-16 (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

		if not NavMeshNG.NavPrep then NavMeshNG.Include("navmeshng/sv_navprep.lua") end

		NG, NP, NL = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.NavLint
		X = CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()
	end,
	cases = {
		{
			name = "NM-16 lint: two flat areas side by side with no link are ONE flat defect when the body walks between them; linked both ways none; a wall between them explains it",
			func = function()
				local free = function() return nil end
				local r = NL.Lint({A(0, 0, 100, 100, 0), A(100, 0, 200, 100, 0)}, {walk = free})

				expect(r.pairs).to.equal(1)
				expect(r.defects).to.equal(1)
				expect(r.byClass.flat.defect).to.equal(1)

				local linked = NL.Lint({A(0, 0, 100, 100, 0, {[2] = true}), A(100, 0, 200, 100, 0, {[1] = true})}, {walk = free})

				expect(linked.defects).to.equal(0)
				expect(linked.linked).to.equal(1)

				-- one way only: the way back is missing
				local oneWay = NL.Lint({A(0, 0, 100, 100, 0, {[2] = true}), A(100, 0, 200, 100, 0)}, {walk = free})

				expect(oneWay.defects).to.equal(1)
				expect(oneWay.unlinked[1].missBA).to.beTrue()

				local wall = NL.Lint({A(0, 0, 100, 100, 0), A(101.5, 0, 200, 100, 0)}, {walk = function(ax, ay, az, bx, by, bz)
					expect(isnumber(ax) and isnumber(bz)).to.beTrue()

					return "wall"
				end})

				expect(wall.defects).to.equal(0)
				expect(wall.explained).to.equal(1)
				expect(wall.byClass.flat.why.wall).to.equal(1)

				-- 3 u apart: not touching; touching at a corner only: not a pair
				expect(NL.Lint({A(0, 0, 100, 100, 0), A(103, 0, 200, 100, 0)}).pairs).to.equal(0)
				expect(NL.Lint({A(0, 0, 100, 100, 0), A(100, 100, 200, 200, 0)}).pairs).to.equal(0)
			end
		},
		{
			name = "NM-16 lint: a 25 u drop needs only the link down; 40 u is not a pair; a step of 12 u is walked both ways; an overlap on one floor is a defect, a deck 100 u above is not",
			func = function()
				local free = function() return nil end
				local down = NL.Lint({A(0, 0, 100, 100, 25, {[2] = true}), A(100, 0, 200, 100, 0)}, {walk = free})

				expect(down.pairs).to.equal(1)
				expect(down.defects).to.equal(0)
				expect(down.byClass.drop.pairs).to.equal(1)

				local up = NL.Lint({A(0, 0, 100, 100, 25), A(100, 0, 200, 100, 0, {[1] = true})}, {walk = free})

				expect(up.defects).to.equal(1)

				expect(NL.Lint({A(0, 0, 100, 100, 40), A(100, 0, 200, 100, 0)}).pairs).to.equal(0)

				local step = NL.Lint({A(0, 0, 100, 100, 12, {[2] = true}), A(100, 0, 200, 100, 0)}, {walk = free})

				expect(step.defects).to.equal(1)
				expect(step.byClass.step.pairs).to.equal(1)

				expect(NL.Lint({A(0, 0, 100, 100, 0), A(50, 50, 150, 150, 5)}).overlaps).to.equal(1)
				expect(NL.Lint({A(0, 0, 100, 100, 0), A(50, 50, 150, 150, 100)}).overlaps).to.equal(0)
			end
		},
		{
			name = "NM-16 lint: sizes: areas per 1000 m2 and the share of areas with a side of 30 u or less; a pair of 26 u treads is stairs, a STAIRS flag is stairs",
			func = function()
				local s = X.Size({A(0, 0, 100, 100, 0), A(0, 100, 20, 200, 0)})

				expect(s.areas).to.equal(2)
				expect(s.tiny).to.equal(1)
				expect(s.tinyShare).to.aboutEqual(0.5, 1e-9)
				expect(s.per1000m2).to.aboutEqual(2 / (12000 * 0.0254 * 0.0254 / 1000), 1e-6)

				local treads = NL.Lint({A(0, 0, 100, 26, 0, {[2] = true}), A(0, 26, 100, 52, 8, {[1] = true})})

				expect(treads.byClass.stairs.pairs).to.equal(1)

				local flagged = NL.Lint({A(0, 0, 100, 100, 0), A(100, 0, 200, 100, 0, nil, 4096)})

				expect(flagged.byClass.stairs.pairs).to.equal(1)
			end
		},
		{
			name = "NM-16 connectivity (RED before): a link the portal rule cut on the bounds BEFORE the edge reach is put back when the final shared edge is 13 u or more (NG.Relink)",
			func = function()
				-- a room with four pillars (found by a search of random rooms: the ng4 rule leaves two touching pairs unlinked here)
				local walls = ring(0, 0, 520, 520)

				for _, b in ipairs({{145, 387, 199, 447}, {92, 425, 157, 476}, {59, 400, 119, 424}, {40, 84, 76, 141}}) do
					walls[#walls + 1] = {b[1], b[2], b[3], b[4], -10, 200}
				end

				local W = world(walls)
				local seeds = {{20, 20, 0}, {500, 500, 0}, {20, 500, 0}, {500, 20, 0}}
				local base = {edgeReach = true, nudge = true, decomp = "greedy"}
				local _, _, before = plan(W, seeds, 26, base)
				local P, _, after = plan(W, seeds, 26, base, {relink = true})

				print("relink: unlinked before " .. #before.unlinked .. " after " .. #after.unlinked .. ", relinked " .. tostring(P.stats.quality and P.stats.quality.relinked))

				-- before: touching pairs the body walks across, left unlinked by the portal rule (the lint calls them "pruned:portal")
				local cutBefore, cutAfter = 0, 0

				for _, u in ipairs(before.unlinked) do if u.gen == "cut:portal" then cutBefore = cutBefore + 1 end end
				for _, u in ipairs(after.unlinked) do if u.gen == "cut:portal" then cutAfter = cutAfter + 1 end end

				expect(cutBefore).to.beGreaterThan(0)
				expect(cutAfter).to.equal(0)
				expect(after.defects).to.equal(0)
				expect(P.stats.quality.relinked).to.beGreaterThan(0)

				-- every relinked pair carries its clearance (the cost of a path reads it)
				for a, row in pairs(P.L.adj) do
					for b in pairs(row) do expect(P.L.clear[a][b]).to.exist() end
				end
			end
		},
		{
			name = "NM-16 connectivity (RED before): the riser rule (ng6) still cuts a ONE-cell link that ends against a riser, but keeps a link three cells wide (navmeshng_navgen_relink)",
			func = function()
				-- the world of the ng6 test: floor z 0 for y < 150, a platform z 30 beyond, stairs of 15 u in front of it at the west and at the east (13 u grid)
				local function stairs(westW)
					return world(ring(0, 0, 400, 300), function(x, y)
						if y < 150 then return 0 end
						if y < 200 and (x < westW or x > 348) then return 15 end

						return 30
					end)
				end

				local function build(W, opt)
					local G = NG.Sample(W, {{200, 60, 0}, {200, 260, 30}})
					local R = NG.Rectangles(G)

					return G, R, NG.Links(G, R, opt)
				end

				-- 3 cells wide (x 13, 26, 39): cut before, kept with relink
				local G, R, L = build(stairs(52), {})

				expect(L.riserPruned).to.equal(1)

				local _, _, Lr = build(stairs(52), {relink = true})

				expect(Lr.riserPruned).to.equal(0)

				-- one cell wide at the west (x 13): still cut when the east stair is the way round
				local _, _, L1 = build(stairs(27), {relink = true})

				expect(L1.riserPruned).to.equal(1)
			end
		},
		{
			name = "NM-16 fragmentation (RED before): a corridor with door frames sticking 4 u out of both walls every 260 u is ONE area along its length on the 13 u grid, not one area and a chain of 13 u strips (NG.EdgeRows)",
			func = function()
				local walls = ring(0, 0, 1000, 104)

				for x = 130, 900, 260 do
					walls[#walls + 1] = {x, 0, x + 8, 4, -10, 200}
					walls[#walls + 1] = {x, 100, x + 8, 104, -10, 200}
				end

				local W = world(walls)
				local P0, a0 = plan(W, {{500, 52, 0}}, 13, OFF)
				local P, a = plan(W, {{500, 52, 0}}, 13, ON)

				print("corridor: areas before " .. #a0 .. " after " .. #a)

				expect(#a0).to.beGreaterThan(4)
				expect(#a <= 2).to.beTrue()

				local ok, why = exactCover(P.G, P.R)

				expect(ok).to.beTrue()

				-- the big area runs wall to wall in y (within half a cell of each wall's body line)
				local big = a[1]

				for i = 2, #a do
					if (a[i].x1 - a[i].x0) * (a[i].y1 - a[i].y0) > (big.x1 - big.x0) * (big.y1 - big.y0) then big = a[i] end
				end

				expect(big.y1 - big.y0).to.beGreaterThan(70)
				expect(big.x1 - big.x0).to.beGreaterThan(800)
			end
		},
		{
			name = "NM-16 fragmentation (RED before): a room whose floor is a diagonal band (a road at 45 degrees) is covered by fewer, squarer areas: no more areas than the greedy cover, fewer one-cell strips",
			func = function()
				-- the band: |x - y| < 150 inside a 1040 square; outside it a wall
				local walls = ring(0, 0, 1040, 1040)

				for k = 0, 1040, 26 do
					walls[#walls + 1] = {k, k + 150, k + 26, 1040, -10, 200}
					walls[#walls + 1] = {k + 150, 0, 1040, k, -10, 200}
				end

				local W = world(walls)
				local P0, a0 = plan(W, {{520, 520, 0}}, 26, OFF)
				local P, a = plan(W, {{520, 520, 0}}, 26, ON)
				local function thin(list)
					local t = 0

					for _, x in ipairs(list) do
						if math.min(x.x1 - x.x0, x.y1 - x.y0) <= 30 then t = t + 1 end
					end

					return t
				end

				print(string.format("diagonal band: areas %d -> %d, thin %d -> %d", #a0, #a, thin(a0), thin(a)))

				expect(#a <= #a0).to.beTrue()
				expect(thin(a)).to.beLessThan(thin(a0))
				expect((exactCover(P.G, P.R))).to.beTrue()
			end
		},
		{
			name = "NM-16 decomposition best: an open room is ONE area, a pillar splits it in a few, every cell is covered exactly once, determinism on two runs",
			func = function()
				local W = world(ring(0, 0, 520, 520))
				local G = NG.Sample(W, {{260, 260, 0}}, {cell = 26})
				local R = NG.Rectangles(G, {decomp = "best"})

				expect(R.count).to.equal(1)

				local walls = ring(0, 0, 520, 520)
				walls[#walls + 1] = {230, 230, 290, 290, -10, 200}
				local P = world(walls)
				local H = NG.Sample(P, {{60, 60, 0}}, {cell = 26})
				local S = NG.Rectangles(H, {decomp = "best"})
				local S2 = NG.Rectangles(H, {decomp = "best"})

				expect((exactCover(H, S))).to.beTrue()
				expect(S.count).to.beBetween(4, 8)
				expect(S2.count).to.equal(S.count)

				for r = 1, S.count do
					expect(S2.x0[r]).to.equal(S.x0[r])
					expect(S2.y1[r]).to.equal(S.y1[r])
				end
			end
		},
		{
			name = "NM-16 merge: two flat pieces of one width merge; a step of 8 u, a ramp, a door-frame cell or a refused move between them does not (NG.MergeFlat)",
			func = function()
				-- a corridor 78 u wide cut in pieces of 10 cells by the size cap, then merged with a bigger cap
				local function pieces(heightAt, doors, walls)
					local W = world(walls or ring(0, 0, 780, 78), heightAt)
					local G = NG.Sample(W, {{390, 39, heightAt and heightAt(390, 39) or 0}}, {cell = 13})

					if doors then NG.MarkNoMerge(G, doors) end

					local R = NG.Rectangles(G, {maxCells = 10})
					local M = NG.MergeFlat(G, R, {maxCells = 96})

					return R, M, G
				end

				local R, M, G = pieces()

				expect(R.count).to.beGreaterThan(4)
				expect(M.count).to.equal(1)
				expect((exactCover(G, M))).to.beTrue()

				-- a step of 8 u at x = 390: two levels
				local _, Ms = pieces(function(x) return x < 390 and 0 or 8 end)

				expect(Ms.count).to.beGreaterThan(1)

				-- a ramp (slope 0.2): never merged
				local Rr, Mr = pieces(function(x) return x * 0.2 end)

				expect(Mr.count).to.equal(Rr.count)

				-- a door across the corridor at x = 390: the pieces either side stay apart from the door piece
				local Rd, Md = pieces(nil, {{385, 0, -10, 395, 78, 100}})

				expect(Md.count).to.beGreaterThan(1)
				expect(Md.count < Rd.count).to.beTrue()
			end
		},
		{
			name = "NM-16 touch links: two areas the flood could not join (a crack 1 u wide in the floor on a cell centre line) but whose sides reach each other get a link both ways when the body sweeps across; a pane that stops the sweep gets none",
			func = function()
				local walls = ring(0, 0, 520, 104)
				local W = world(walls, nil, {{259.5, 0, 260.5, 104}})
				-- without the jump links (a jump would cross a 1 u crack): only the walking links are judged
				local P0, _, l0 = plan(W, {{100, 52, 0}, {400, 52, 0}}, 26, OFF, {links = false})
				local P, _, l1 = plan(W, {{100, 52, 0}, {400, 52, 0}}, 26, ON, {links = false})

				print("crack: defects before " .. l0.defects .. " after " .. l1.defects .. ", touch links " .. tostring(P.stats.touchLinks))

				expect(l0.defects).to.beGreaterThan(0)
				expect(l1.defects).to.equal(0)
				expect(P.stats.touchLinks).to.beGreaterThan(0)

				-- a pane: the sweep across x = 260 fails (and the crack keeps the flood out)
				local Wp = world(walls, nil, {{259.5, 0, 260.5, 104}})
				local sweep = Wp.sweep

				Wp.sweep = function(ax, ay, az, bx, by, bz)
					if (ax - 260) * (bx - 260) < 0 then return false end

					return sweep(ax, ay, az, bx, by, bz)
				end

				local Pp, _, lp = plan(Wp, {{100, 52, 0}, {400, 52, 0}}, 26, ON, {links = false})

				expect(Pp.stats.touchLinks).to.equal(0)
				expect(lp.defects).to.equal(0)
				expect(lp.explained).to.beGreaterThan(0)
			end
		},
		{
			name = "NM-16 shift hold: a strip moved through a narrow door (the nudge) never overlaps the area beside it; without the hold it does",
			func = function()
				-- a wall across a room with a door 37 u wide whose window misses the 26 u grid centres (found by a search of random doors: this one overlaps with the offsets of T06 and with the
				-- four of before; the first door, 33 u at x 231, is met straight on since T06 and moves no strip), a pillar before it
				local walls = ring(0, 0, 520, 400)

				walls[#walls + 1] = {0, 254, 224, 274, -10, 200}
				walls[#walls + 1] = {261, 254, 520, 274, -10, 200}
				walls[#walls + 1] = {181, 249, 224, 292, -10, 200}
				local W = world(walls)
				local _, _, l0 = plan(W, {{100, 60, 0}, {100, 380, 0}}, 26, ON, {shiftHold = false})
				local _, _, l1 = plan(W, {{100, 60, 0}, {100, 380, 0}}, 26, ON)

				print("door: overlaps before " .. l0.overlaps .. " after " .. l1.overlaps)

				expect(l0.overlaps).to.beGreaterThan(0)
				expect(l1.overlaps).to.equal(0)
				expect(l1.defects).to.equal(0)
			end
		},
		{
			name = "NM-16 plan of the product: the convars navmeshng_navgen_decomp (best), edge_rows, merge, touch_links, relink, shift_hold (1) and prune_local (2) reach NP.PlanOptions",
			func = function()
				local po = NP.PlanOptions({cell = 26})

				expect(po.decomp).to.equal(NP.Decomp())
				expect(po.edgeRows ~= nil and po.mergeFlat ~= nil and po.touchLinks ~= nil and po.relink ~= nil and po.shiftHold ~= nil).to.beTrue()

				local off = NP.PlanOptions({cell = 26, edgeRows = false, mergeFlat = false, touchLinks = false, relink = false, shiftHold = false, pruneHops = 0, decomp = "greedy"})

				expect(off.edgeRows).to.beFalse()
				expect(off.decomp).to.equal("greedy")
				expect(off.pruneHops).to.equal(0)

				if GetConVar("navmeshng_navgen_decomp") then
					expect(GetConVar("navmeshng_navgen_decomp"):GetDefault()).to.equal("best")
					expect(GetConVar("navmeshng_navgen_edge_rows"):GetDefault()).to.equal("1")
					expect(GetConVar("navmeshng_navgen_merge"):GetDefault()).to.equal("1")
					expect(GetConVar("navmeshng_navgen_touch_links"):GetDefault()).to.equal("1")
					expect(GetConVar("navmeshng_navgen_relink"):GetDefault()).to.equal("1")
					expect(GetConVar("navmeshng_navgen_shift_hold"):GetDefault()).to.equal("1")
					expect(GetConVar("navmeshng_navgen_prune_local"):GetDefault()).to.equal("2")
				end
			end
		}
	}
})
