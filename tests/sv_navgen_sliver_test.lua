-- fsliverdoor (2026-12-04): the DOOR-FRAME SLIVER of the mesh generator (navmeshng_navgen_drop_slivers, NG.DropSlivers).
-- Found on the Workshop map gm_floot_derws: 6 of the 185 generated areas had no link at all (zones 29: 228 x 8 u, 49: 8 x 39 u, 120, 161, 180,
-- 182), and a soldier that ended on that floor (soldier 42: 30 s at (106, -1214, 240); soldier 44 pushed four times in 6 s) had no start area for his path. Cause: a row of floor
-- between a wall and the big area beside it, where the 26 u body fits ONLY off the grid (a cell nudged 5.5 u, seeded by the map's floor faces; a door frame stops the row from joining
-- its neighbour: NG.EdgeRows never touches a nudged or door-frame rectangle). The area's footprint is the 8 to 13 u row, the body's place (a nudged cell) is not inside the points the
-- later passes test, so the NM-19 sliver pass (sv_navsliver.lua "isolate") cut ALL its links and LEFT the area in the mesh: GetNearestNavArea of anyone standing there answers it.
-- The generator now drops such an area itself (a narrow kept rectangle the body fits at none of nine places of, with no walk along it, that the others still reach round) so the nearest
-- area of that floor is the big one beside it. Pure: a synthetic world (the seam of sv_navgen_test.lua), the plan of NP.PlanMesh.
-- Research used: (NM-19 isolate rule), NM-16 (EdgeRows / frozen rectangles); ids NM-19, NM-16.

local NG, NP
local HALF, STEP = 13, 18

local function world(walls, heightAt)
	local W = {}

	function W.fits(x, y, z)
		for i = 1, #walls do
			local b = walls[i]

			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	function W.floor(x, y, zHint)
		local z = heightAt(x, y)

		if z == nil or z > zHint + 20 or z < zHint - 64 then return nil end

		return z
	end

	function W.below(x, y, zFrom)
		local z = heightAt(x, y)

		if z ~= nil and z <= zFrom then return z, true end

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

-- a room (x 0..400, y -100..139) whose north wall (face at y = 139) has a door 40 u wide at x 180..220 with a corridor behind it; the door frame posts are 12 u thick and stick 4 u out of
-- the wall into the room (the lab's frames). The wall face is chosen so that the body (26 u) fits at the row centre y = 130 + nudge -5.46 (the generator's 0.42 cell offset) and nowhere else
-- on that row: a 9 u strip of floor between the room's big area and the wall.
local YW = 139

local function houseWorld()
	local walls = {
		{0, YW, 168, YW + 30, -500, 300}, {232, YW, 400, YW + 30, -500, 300}, -- the wall either side of the door
		{168, YW - 4, 180, YW + 30, -500, 300}, {220, YW - 4, 232, YW + 30, -500, 300} -- the door frame posts, 4 u proud of the wall
	}

	return world(walls, function(x, y)
		if x >= 0 and x <= 400 and y >= -100 and y <= YW + 30 then return 0 end
		if x >= 168 and x <= 232 and y > 0 and y <= 300 then return 0 end

		return nil
	end), walls
end

-- the floor seeds the generator gets from the map's floor faces (G.seedsUsed): one in the strip along the wall, which only the nudge lets the body stand at
local SEEDS = {{200, 20, 0, true}, {50, 130, 0, false, true}, {100, 130, 0, false, true}}
local DOORS = {{180, YW - 6, 0, 220, YW + 8, 72}}
local ON = {edgeReach = true, nudge = true, links = true, edgeRows = true, mergeFlat = true, touchLinks = true, shiftHold = true, relink = true, pruneHops = 2, decomp = "best"}

local function plan(W, extra, seeds, doors)
	local po = {cell = 13, memMB = 100000, cap = 10000000}

	for k, v in pairs(ON) do po[k] = v end
	for k, v in pairs(extra or {}) do po[k] = v end

	return assert(NP.PlanMesh(W, {seeds = seeds or SEEDS, doors = doors or DOORS}, po))
end

-- the kept rectangles as {i, x0, y0, x1, y1, z, w, l, fit}: fit = places of nine (the centre, the corners and the edge middles, each pulled in by half the body, as sv_navsliver.lua
-- tries them) where the body fits
local function areas(P, W)
	local out = {}

	for r = 1, P.R.count do
		if P.keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(P.G, P.R, P.L, r)
			local ix, iy = math.min(HALF, (x1 - x0) / 2), math.min(HALF, (y1 - y0) / 2)
			local xs, ys = {x0 + ix, (x0 + x1) / 2, x1 - ix}, {y0 + iy, (y0 + y1) / 2, y1 - iy}
			local fit = 0

			for i = 1, 3 do
				for j = 1, 3 do
					if W.fits(xs[i], ys[j], NG.PlaneZAt(P.G, P.R, r, xs[i], ys[j])) then fit = fit + 1 end
				end
			end

			out[#out + 1] = {i = r, x0 = x0, y0 = y0, x1 = x1, y1 = y1, w = x1 - x0, l = y1 - y0, fit = fit}
		end
	end

	return out
end

local function dead(list)
	local n = {}

	for _, a in ipairs(list) do
		if math.min(a.w, a.l) < 32 and a.fit == 0 then n[#n + 1] = a end
	end

	return n
end

return ({
	groupName = "NavMeshNG navgen door-frame sliver (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")

		if not NavMeshNG.NavPrep then NavMeshNG.Include("navmeshng/sv_navprep.lua") end

		NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
	end,
	cases = {
		{
			name = "setup: the made-up house gives the strip of gm_floot_derws (a kept area under 32 u wide the body fits at none of nine places of) when the drop is off",
			func = function()
				local W = houseWorld()
				local P = plan(W, {dropSlivers = false})
				local list = areas(P, W)
				local bad = dead(list)

				for _, a in ipairs(bad) do print(string.format("strip r%d x[%.1f..%.1f] y[%.1f..%.1f] %.1f x %.1f", a.i, a.x0, a.x1, a.y0, a.y1, a.w, a.l)) end

				expect(#bad).to.equal(1)
				expect(bad[1].w > 100).to.beTrue()
				expect(bad[1].l < 12).to.beTrue()
				expect(#list).to.equal(4)
			end
		},
		{
			name = "no kept area narrower than 32 u has the body fitting at none of nine places (an area laid in the wall), and the rest of the house is as before",
			func = function()
				local W = houseWorld()
				local P = plan(W, {dropSlivers = true})
				local list = areas(P, W)

				for _, a in ipairs(dead(list)) do print(string.format("STRIP LEFT r%d x[%.1f..%.1f] y[%.1f..%.1f]", a.i, a.x0, a.x1, a.y0, a.y1)) end

				expect(#dead(list)).to.equal(0)
				expect(#list).to.equal(3)

				-- the room, the doorway and the corridor behind it are still one piece over links both ways
				local live = {}

				for _, a in ipairs(list) do live[#live + 1] = a.i end

				local seen, q, h = {[live[1]] = true}, {live[1]}, 1

				while h <= #q do
					for b in pairs(P.L.adj[q[h]]) do
						if P.keep[b] and not seen[b] and P.L.adj[b][q[h]] then seen[b] = true q[#q + 1] = b end
					end

					h = h + 1
				end

				expect(#q).to.equal(#live)
			end
		},
		{
			name = "the drop leaves the plan alone when the option is off (the same rectangles as before the option existed)",
			func = function()
				local W = houseWorld()
				local a, b = plan(W, {dropSlivers = false}), plan(W, {})

				local n1, n2 = 0, 0

				for r = 1, a.R.count do if a.keep[r] then n1 = n1 + 1 end end
				for r = 1, b.R.count do if b.keep[r] then n2 = n2 + 1 end end

				expect(n1).to.equal(4)
				expect(n2).to.equal(4)
			end
		},
		{
			name = "a straight stair of 25 u treads and a corridor of 26 u (the stair of the Pink House) lose nothing to the drop: every narrow area has the body in it",
			func = function()
				local function stairHeight(x)
					if x < -33 then return 64 end
					if x < -18 then return 48 end
					if x < 7 then return 32 end
					if x < 33 then return 16 end

					return 0
				end

				local walls = {
					{-150, 130, 120, 150, -500, 300}, {-150, 200, 120, 220, -500, 300},
					{-170, 130, -150, 220, -500, 300}, {120, 130, 140, 220, -500, 300},
					{-150, 150, -33, 200, -500, 64}
				}
				local W = world(walls, function(x) return stairHeight(x) end)
				local seeds = {{-100, 175, 64}, {40, 175, 0}}

				for _, on in ipairs({false, true}) do
					local P = plan(W, {dropSlivers = on, ledge = true}, seeds, {})
					local list = areas(P, W)

					expect(#list).to.equal(5)
					expect(#dead(list)).to.equal(0)
				end
			end
		},
		{
			name = "NG.SliverWayRound: the neighbours of an area still join each other without it within the hops, else the area is a bridge and stays",
			func = function()
				-- a ring 1-2-3-1 with the area 4 hung on 1 and 2 (the way round exists), and a chain 5-6-7 (6 is the only bridge)
				local adj = {[1] = {[2] = true, [3] = true, [4] = true}, [2] = {[1] = true, [3] = true, [4] = true}, [3] = {[1] = true, [2] = true},
					[4] = {[1] = true, [2] = true}, [5] = {[6] = true}, [6] = {[5] = true, [7] = true}, [7] = {[6] = true}}
				local keep = {true, true, true, true, true, true, true}

				expect(NG.SliverWayRound(adj, keep, 4, 6)).to.beTrue()
				expect(NG.SliverWayRound(adj, keep, 6, 6)).to.beFalse()
				-- a dead end (one neighbour) is no bridge
				expect(NG.SliverWayRound(adj, keep, 5, 6)).to.beTrue()
				-- the way round must be short: 1 to 3 without 2 goes through 4? no: 1-3 are linked directly, so a longer one is not needed; a ring of 8 needs the hops
				local ring = {}

				for i = 1, 8 do ring[i] = {[i % 8 + 1] = true, [(i + 6) % 8 + 1] = true} end

				local k8 = {true, true, true, true, true, true, true, true}

				expect(NG.SliverWayRound(ring, k8, 1, 6)).to.beTrue()
				expect(NG.SliverWayRound(ring, k8, 1, 3)).to.beFalse()
			end
		},
		{
			name = "the convar navmeshng_navgen_drop_slivers (1) reaches NP.PlanOptions, an explicit option wins, and the cache key of the mesh changes with it",
			func = function()
				local po = NP.PlanOptions({cell = 26})

				expect(po.dropSlivers ~= nil).to.beTrue()
				expect(NP.PlanOptions({cell = 26, dropSlivers = false}).dropSlivers).to.beFalse()

				local cv = GetConVar("navmeshng_navgen_drop_slivers")

				expect(cv ~= nil).to.beTrue()
				expect(cv:GetDefault()).to.equal("1")

				local old = cv:GetInt()
				local ok, a, b = pcall(function()
					cv:SetInt(1)
					local s1 = NP.CacheSig({})

					cv:SetInt(0)

					return util.TableToJSON(s1), util.TableToJSON(NP.CacheSig({}))
				end)

				cv:SetInt(old)
				expect(ok).to.beTrue()
				expect(a ~= b).to.beTrue()
			end
		}
	}
})
