-- NAVREVIEW1-c / NM-11 ( E): CROUCH areas of the navmesh GENERATOR. The engine's own generator marks an area CROUCH where a standing body
-- does not fit (the ceiling is under the standing height) and a crouched one does (nav_node.cpp CheckCrouch, read only). Ours sampled only where the standing body fits, so a low
-- passage (a crawl under a stair, a duct, a lintel) had no area and the mesh was cut there. With opt.crouch (navmeshng_navgen_crouch) the sampler also accepts a cell where the CROUCHED
-- body fits (the same hull from the step height up to NG.CROUCH_HEIGHT), moves that touch such a cell are swept with the low body, the rectangles never mix the two kinds of cell, and
-- NG.ToNavMesh writes CROUCH (1) on every area that holds one. GLuaTest format, server realm, pure (synthetic worlds: no map, no trace).
--   NG.CROUCH_HEIGHT                         the top of the crouched body (u over the floor)
--   NG.Sample(W, seeds, {crouch = true})     G.cr[cell] = true for a cell only the crouched body fits in (also G.noMerge[cell]); needs W.fitsLow and W.sweepLow
--   NG.CrouchRects(G, R)                     -> set {[rect] = true} of the rectangles that hold a crouch cell
--   NG.ToNavMesh                             writes the attribute bit NG.ATTR.CROUCH on those areas (stats.crouch counts them)

local NG
local BODY = 26
local HALF = BODY / 2
local STEP = 18

-- boxes {x0, y0, x1, y1, z0, z1} over a flat floor at z = 0. The body (a square of side BODY) fits when no box meets the slab [z + STEP, z + top] over its footprint.
local function world(walls)
	local W = {}

	local function fitsTop(x, y, z, top)
		for i = 1, #walls do
			local b = walls[i]

			if b[6] > z + STEP and b[5] < z + top and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then
				return false
			end
		end

		return true
	end

	function W.fits(x, y, z) return fitsTop(x, y, z, 72) end
	function W.fitsLow(x, y, z) return fitsTop(x, y, z, NG.CROUCH_HEIGHT) end

	function W.floor(x, y, zHint)
		if 0 > zHint + 20 or 0 < zHint - 64 then return nil end

		return 0
	end

	function W.below(x, y, zFrom)
		return 0, true
	end

	local function sweepWith(fn, ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5

			if not fn(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then return false end
		end

		return true
	end

	function W.sweep(ax, ay, az, bx, by, bz) return sweepWith(W.fits, ax, ay, az, bx, by, bz) end
	function W.sweepLow(ax, ay, az, bx, by, bz) return sweepWith(W.fitsLow, ax, ay, az, bx, by, bz) end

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

-- a room 520 u long (x) and 130 wide with a ceiling slab over x in [200, 330] at the height `ceil` (its underside), 40 u thick
local function crawl(ceil)
	local walls = ring(0, 0, 520, 130)

	walls[#walls + 1] = {200, 0, 330, 130, ceil, ceil + 40}

	return walls
end

-- a fake navmesh that records what ToNavMesh asks of it
local function withFakeMesh(fn)
	local original, made = navmesh.CreateNavArea, {}

	navmesh.CreateNavArea = function(nw, se)
		local a = {corners = {}, attrs = 0, to = {}}

		function a:SetCorner(i, v) self.corners[i] = v end
		function a:ConnectTo(o) self.to[o] = true end
		function a:SetAttributes(m) self.attrs = m end
		function a:GetAttributes() return self.attrs end

		made[#made + 1] = a

		return a
	end

	local ok, err = pcall(fn, made)

	navmesh.CreateNavArea = original
	assert(ok, err)
end

local function cellAt(G, x, y)
	return NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), 0)
end

return ({
	groupName = "NavMeshNG navmesh generator CROUCH areas (NM-11, server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "without opt.crouch a ceiling the standing body cannot pass cuts the flood (the old behaviour: no cell under it, none beyond it)",
			func = function()
				local G = NG.Sample(world(crawl(55)), {{13, 65, 0}})

				expect(cellAt(G, 13, 65)).to.exist()
				expect(cellAt(G, 260, 65)).to.beNil()
				expect(cellAt(G, 455, 65)).to.beNil()
				expect(next(G.cr)).to.beNil()
			end
		},
		{
			name = "opt.crouch: a ceiling at 55 u (under the standing 72, over the crouched body) is sampled: the cells under it are crouch cells, the room beyond it is reached, the rest is standing",
			func = function()
				expect(NG.CROUCH_HEIGHT).to.beGreaterThan(36)

				local G = NG.Sample(world(crawl(55)), {{13, 65, 0}}, {crouch = true})
				local under, outside = 0, 0

				for c = 1, G.count do
					local x = NG.CellXY(G, c)

					if G.cr[c] then
						under = under + 1
						-- a cell is crouch where its standing body would meet the slab: the slab spans x 200..330, the body is 13 u either side
						expect(x).to.beBetween(200 - HALF - 1e-6, 330 + HALF + 1e-6)
						expect(G.noMerge[c]).to.beTrue()
					else
						outside = outside + 1
						expect(x < 200 - HALF + 1e-6 or x > 330 + HALF - 1e-6).to.beTrue()
					end
				end

				expect(under).to.beGreaterThan(0)
				expect(outside).to.beGreaterThan(0)
				expect(cellAt(G, 455, 65)).to.exist() -- the room beyond the low part
				expect(cellAt(G, 260, 65)).to.exist()
				expect(G.cr[cellAt(G, 260, 65)]).to.beTrue()
				expect(G.cr[cellAt(G, 455, 65)]).to.beNil()
				expect(G.cr[cellAt(G, 13, 65)]).to.beNil()
			end
		},
		{
			name = "opt.crouch: a ceiling at 36 u (under the crouched body, NG.CROUCH_HEIGHT) is still a wall: nothing is sampled under it",
			func = function()
				local G = NG.Sample(world(crawl(36)), {{13, 65, 0}}, {crouch = true})

				expect(cellAt(G, 260, 65)).to.beNil()
				expect(cellAt(G, 455, 65)).to.beNil()
				expect(next(G.cr)).to.beNil()
			end
		},
		{
			-- the owner, 2026-12-27, gm_k9: the air ducts are 44 u high and 40 u wide, a player goes through them crouched (36 u) and jumps in them; the mesh asked for 45 u, and for a cell centre in the 14 u
			-- where the body fits. 2026-12-29, gm_late: the ducts are 40 u high and 40 u wide, the player goes through them too
			name = "an air duct of 44 or 40 u is crossed crouched, with the free air the real worlds ask for; so is one 40 u wide that no cell centre falls in, long or as thin as a wall, along x and along y",
			func = function()
				for _, high in ipairs({44, 40}) do
					local G = NG.Sample(world(crawl(high)), {{13, 65, 0}}, {crouch = true})
					expect(cellAt(G, 455, 65)).to.exist()
					expect(G.cr[cellAt(G, 260, 65)]).to.beTrue()
				end

				expect(NG.CROUCH_HEIGHT + NG.DEFAULTS.headroom < 39.9).to.beTrue()
				expect(NG.CROUCH_HEIGHT + NG.DEFAULTS.headroom < 38.9).to.beTrue() -- those of d2_prison_03 have 39.0 u: a body that just touches the ceiling is in it for a trace

				for _, deep in ipairs({130, 24}) do
					for _, turned in ipairs({false, true}) do
						-- a wall from x = 200 with a hole from y = 42 to 82: a body centre fits from 55 to 69, the grid has 52 and 78
						local walls = turned and ring(0, 0, 130, 520) or ring(0, 0, 520, 130)

						for _, b in ipairs({{200, 0, 200 + deep, 42, -500, 200}, {200, 82, 200 + deep, 130, -500, 200}, {200, 42, 200 + deep, 82, 44, 200}}) do
							walls[#walls + 1] = turned and {b[2], b[1], b[4], b[3], b[5], b[6]} or b
						end

						local D = NG.Sample(world(walls), {turned and {52, 26, 0} or {26, 52, 0}}, {crouch = true, nudge = true, cell = 26})
						local far, low = turned and cellAt(D, 52, 468) or cellAt(D, 468, 52), 0

						for c = 1, D.count do
							local x, y = NG.CellXY(D, c)
							local along = turned and y or x
							if D.cr[c] then low = low + 1 end
							expect(D.cr[c] ~= nil).to.equal(along > 200 - HALF and along < 200 + deep + HALF)
						end

						expect(low > 0).to.beTrue()
						expect(far).to.exist()

						-- one can walk there and back in the links
						local R = NG.Rectangles(D)
						local L = NG.Links(D, R)
						local seen, queue, h = {[R.id[1]] = true}, {R.id[1]}, 1

						while h <= #queue do
							for b in pairs(L.adj[queue[h]]) do
								if not seen[b] then seen[b] = true queue[#queue + 1] = b end
							end

							h = h + 1
						end

						expect(seen[R.id[far]]).to.beTrue()
					end
				end
			end
		},
		{
			name = "gm_construct: the secret room (the doll, the table, the couch) is joined to the terrain, both ways, by the hole of 48 u in its wall, crouched, and its ladder",
			func = function()
				if game.GetMap() ~= "gm_construct" then return end

				local NP, W, far = NavMeshNG.NavPrep, NG.TraceWorld(), 20000
				local ladders = {}

				for _, l in ipairs((NavMeshNG.Require("NavLadder").Find(W))) do
					if math.abs(l.bottom[1] + 2950) < 200 and math.abs(l.bottom[2] + 1125) < 325 then ladders[#ladders + 1] = l end
				end

				expect(#ladders).to.equal(1)

				-- this corner of the map only
				local plan = NP.PlanMesh(W, {spawns = {}, nodes = {}, seeds = {{-2840, -900, 20}}, ladders = ladders, exclude = {{-far, -far, -far, -3140, far, far}, {-2780, -far, -far, far, far, far},
					{-3140, -far, -far, -2780, -1420, far}, {-3140, -850, -far, -2780, far, far}}}, {cell = 13, decomp = "best", links = true, edgeReach = true, nudge = true, stepSweep = true, crouch = true,
					edgeRows = true, mergeFlat = true, touchLinks = true, shiftHold = true, relink = true, ledge = true, dropSlivers = true, pruneHops = 2, memMB = 2000})
				expect(plan).to.exist()

				local G, L = plan.G, plan.L

				local function areaAt(x, y, z)
					local best, dist

					for c = 1, G.count do
						local cx, cy = NG.CellXY(G, c)
						local d = (cx - x) ^ 2 + (cy - y) ^ 2 + (G.zv[c] - z) ^ 2
						if plan.keep[plan.R.id[c]] and (not dist or d < dist) then best, dist = plan.R.id[c], d end
					end

					expect(dist < 400).to.beTrue()

					return best
				end

				local function reached(a, b)
					local seen, queue, h = {[a] = true}, {a}, 1

					while h <= #queue do
						for _, links in ipairs({L.adj[queue[h]] or {}, L.ladder[queue[h]] or {}}) do
							for n in pairs(links) do
								if not seen[n] then seen[n] = true queue[#queue + 1] = n end
							end
						end

						h = h + 1
					end

					return seen[b] == true
				end

				local room, hole, out = areaAt(-2940, -1200, -96), areaAt(-2920, -1036, -16), areaAt(-2920, -950, -22)
				expect(reached(out, hole)).to.beTrue()
				expect(reached(hole, room)).to.beTrue()
				expect(reached(room, out)).to.beTrue()
			end
		},
		{
			name = "opt.crouch with a world that has no W.fitsLow does nothing (the unit worlds of the other tests, a seam of an older tool)",
			func = function()
				local W = world(crawl(55))

				W.fitsLow, W.sweepLow = nil, nil

				local G = NG.Sample(W, {{13, 65, 0}}, {crouch = true})

				expect(cellAt(G, 260, 65)).to.beNil()
			end
		},
		{
			name = "opt.crouch changes nothing on a mesh without a low ceiling: the same cells and the same moves (DirsHash), no crouch cell",
			func = function()
				local walls = ring(0, 0, 260, 260)
				local a = NG.Sample(world(walls), {{130, 130, 0}})
				local b = NG.Sample(world(walls), {{130, 130, 0}}, {crouch = true})

				expect(b.count).to.equal(a.count)
				expect(NG.DirsHash(b)).to.equal(NG.DirsHash(a))
				expect(next(b.cr)).to.beNil()
			end
		},
		{
			name = "a crouch cell is reached from a standing one and left to a standing one by a low sweep; the standing sweep alone would refuse both moves",
			func = function()
				local G = NG.Sample(world(crawl(55)), {{13, 65, 0}}, {crouch = true})
				local standing, low = cellAt(G, 160, 65), cellAt(G, 195, 65)
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)

				expect(standing).to.exist()
				expect(low).to.exist()

				-- a way from the west room to the east room exists in the links of the rectangles
				local from, to = R.id[cellAt(G, 13, 65)], R.id[cellAt(G, 507, 65)]
				local seen, queue, h = {[from] = true}, {from}, 1

				while h <= #queue do
					for b in pairs(L.adj[queue[h]]) do
						if not seen[b] then seen[b] = true queue[#queue + 1] = b end
					end

					h = h + 1
				end

				expect(seen[to]).to.beTrue()
			end
		},
		{
			name = "no rectangle mixes a crouch cell with a standing one, in any decomposition (best, greedy), and the crouch cells of one low passage join each other",
			func = function()
				for _, decomp in ipairs({"best", "greedy"}) do
					local G = NG.Sample(world(crawl(55)), {{13, 65, 0}}, {crouch = true})
					local R = NG.Rectangles(G, {decomp = decomp})
					local kind = {}

					for c = 1, G.count do
						local r = R.id[c]

						expect(r).to.exist()

						local k = G.cr[c] and 1 or 0

						if kind[r] == nil then kind[r] = k end

						expect(kind[r]).to.equal(k)
					end

					local set = NG.CrouchRects(G, R)
					local n = 0

					for _ in pairs(set) do n = n + 1 end

					expect(n).to.beGreaterThan(0)
					expect(n).to.beLessThan(5) -- one block of floor under the slab: a cover that forgets the kind made one area per crouch cell
					expect(n < R.count).to.beTrue()
				end
			end
		},
		{
			name = "ToNavMesh writes CROUCH (1) on the areas of crouch cells and on no other, keeps the other attributes, counts them in stats.crouch; no crouch cell = no change",
			func = function()
				local G = NG.Sample(world(crawl(55)), {{13, 65, 0}}, {crouch = true})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local set = NG.CrouchRects(G, R)

				withFakeMesh(function(made)
					local areas, stats = NG.ToNavMesh(G, R, L)
					local flagged = 0

					for i = 1, R.count do
						local a = areas[i]

						expect(bit.band(a.attrs, NG.ATTR.CROUCH) ~= 0).to.equal(set[i] == true)

						if set[i] then flagged = flagged + 1 end
					end

					expect(flagged).to.beGreaterThan(0)
					expect(stats.crouch).to.equal(flagged)
				end)

				local plain = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}}, {crouch = true})
				local PR = NG.Rectangles(plain)
				local PL = NG.Links(plain, PR)

				withFakeMesh(function(made)
					local areas, stats = NG.ToNavMesh(plain, PR, PL)

					for i = 1, PR.count do expect(areas[i].attrs).to.equal(0) end

					expect(stats.crouch or 0).to.equal(0)
				end)
			end
		},
		{
			name = "NG.ATTR.CROUCH is the engine's bit 1",
			func = function()
				expect(NG.ATTR.CROUCH).to.equal(1)
			end
		},
		{
			name = "a narrow crouch strip is not dropped as a sliver (the standing body fits nowhere in it, by definition)",
			func = function()
				-- the passage under the slab, 26 u wide (one cell): a side under 32 u, a standing body fits nowhere, the standing sweep refuses: DropSlivers would take it when another way exists
				local walls = ring(0, 0, 520, 26)

				walls[#walls + 1] = {200, 0, 330, 26, 55, 95}

				local W = world(walls)
				local G = NG.Sample(W, {{13, 13, 0}}, {crouch = true})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local keep = {}

				for i = 1, R.count do keep[i] = true end

				local set = NG.CrouchRects(G, R)

				expect(next(set)).to.exist()

				local dropped = NG.DropSlivers(W, G, R, L, keep, {})

				for i in pairs(set) do expect(keep[i]).to.beTrue() end

				expect(dropped).to.equal(0)
			end
		},
		{
			name = "NAV-CROUCHGATE: a corner of a CROUCH area over a floor that falls away is pulled down to it (NG.CROUCH_SNAP_DOWN), a standing area's corner is not (the ng6 rule: a floor below the plane never pulls a corner)",
			func = function()
				local G = NG.Sample(world(crawl(55)), {{13, 65, 0}}, {crouch = true})
				local R = NG.Rectangles(G)
				local L = NG.Links(G, R)
				local set = NG.CrouchRects(G, R)
				-- the world the areas are snapped to: the floor is 3 u UNDER the cells' height from x = 150 to 400, wider than the low passage (a ramp the cells did not see)
				local Wb = world(crawl(55))
				local floorFlat = Wb.floor

				function Wb.floor(x, y, zHint)
					if x >= 150 and x <= 400 then return -3 end

					return floorFlat(x, y, zHint)
				end

				local function lowestCorner(areas, wantCrouch)
					local lowest = 0

					for i = 1, R.count do
						if (set[i] == true) == wantCrouch and areas[i] then
							for k = 0, 3 do lowest = math.min(lowest, areas[i].corners[k].z) end
						end
					end

					return lowest
				end

				withFakeMesh(function(made)
					local areas = NG.ToNavMesh(G, R, L, {world = Wb})

					expect(lowestCorner(areas, true)).to.equal(-3)
					expect(lowestCorner(areas, false)).to.equal(0)
				end)

				local old = NG.CROUCH_SNAP_DOWN

				NG.CROUCH_SNAP_DOWN = 0

				withFakeMesh(function(made)
					local areas = NG.ToNavMesh(G, R, L, {world = Wb})

					expect(lowestCorner(areas, true)).to.equal(0)
				end)

				NG.CROUCH_SNAP_DOWN = old
			end
		},
		{
			name = "convar navmeshng_navgen_crouch exists, default 1, and the plan options carry it",
			func = function()
				expect(GetConVar("navmeshng_navgen_crouch")).to.exist()
				expect(GetConVar("navmeshng_navgen_crouch"):GetDefault()).to.equal("1")

				local NP = NavMeshNG.NavPrep or NavMeshNG.NavPrepare
				expect(NP).to.exist()
				expect(NP.PlanOptions({}).crouch).to.beTrue()
				expect(NP.PlanOptions({crouch = false}).crouch).to.beFalse()
			end
		}
	}
})
