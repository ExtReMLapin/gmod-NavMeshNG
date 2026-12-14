-- fpinkstair (2026-12-04): the LEDGE WALK of the mesh generator (navmeshng_navgen_ledge_walk, NG.LedgeWalk).
-- Found on the Workshop map gm_pinkhouse: the first step below the landing of a straight stair (a tread 16 u under the landing,
-- the next tread 16 u lower again) was linked neither up nor down: the first floor was cut off. Cause: the body sweep of a move between two touching areas is a straight line from
-- the high end to the low end, so while the hull comes down 16 u the hull's back edge is still over the landing's edge and its bottom (the step clearance of 18 u above the feet)
-- is under the landing's top: "wall". A walker puts its feet on the tread, walks to the edge and steps down. NG.LedgeWalk tries that way (level first, then the drop; the climb is
-- its mirror) when the straight line fails. Pure: a synthetic world (the seam of sv_navgen_test.lua), the plan of NP.PlanMesh.
-- Research read: (the lint's "walks" test), sv_navlint_test.lua NM-16 (touch links); ids NM-16, ng6.

local NG, NP, NL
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

-- the stair of gm_pinkhouse in a corridor 50 u wide: a landing (top 64, a block that ends at x = -33), then treads of 16 u: 48 (to x -18), 32 (to x 7), 16 (to x 33), the floor
local function stairHeight(x)
	if x < -33 then return 64 end
	if x < -18 then return 48 end
	if x < 7 then return 32 end
	if x < 33 then return 16 end

	return 0
end

local function stairWorld(extraWalls)
	local walls = {
		{-150, 130, 120, 150, -500, 300}, {-150, 200, 120, 220, -500, 300}, -- the two side walls of the corridor
		{-170, 130, -150, 220, -500, 300}, {120, 130, 140, 220, -500, 300},
		{-150, 150, -33, 200, -500, 64} -- the landing block: its top is the floor of the landing
	}

	for _, w in ipairs(extraWalls or {}) do walls[#walls + 1] = w end

	return world(walls, function(x) return stairHeight(x) end)
end

-- fnavrisk: two floors, x < 0 at 0 and x >= 0 at `high` (default 18), a kerb of `kerb` u over the LOW floor across the seam (x -2..2); the walls of the corridor as the stair's
local function kerbWorld(kerb, high)
	local walls = {
		{-150, 130, 120, 150, -500, 300}, {-150, 200, 120, 220, -500, 300},
		{-170, 130, -150, 220, -500, 300}, {120, 130, 140, 220, -500, 300},
		{-2, 150, 2, 200, -500, kerb}
	}

	return world(walls, function(x) return x < 0 and 0 or (high or 18) end)
end

-- the kept rectangles whose cells stand on the floor at z 0 (lo) and on a floor over 10 u (hi), and how many pairs of them are linked (either way)
local function floorsOf(P)
	local lo, hi, seenLo, seenHi = {}, {}, {}, {}

	for c = 1, P.G.count do
		local r = P.R.id[c]

		if r and P.keep[r] then
			if math.abs(P.G.zv[c]) < 1 then
				if not seenLo[r] then seenLo[r] = true lo[#lo + 1] = r end
			elseif P.G.zv[c] > 10 and not seenHi[r] then
				seenHi[r] = true
				hi[#hi + 1] = r
			end
		end
	end

	return lo, hi
end

local function pairsLinked(P, lo, hi)
	local n = 0

	for _, a in ipairs(lo) do
		for _, b in ipairs(hi) do
			if P.L.adj[a][b] or P.L.adj[b][a] then n = n + 1 end
		end
	end

	return n
end

local ON = {edgeReach = true, nudge = true, links = true, edgeRows = true, mergeFlat = true, touchLinks = true, shiftHold = true, relink = true, pruneHops = 2, decomp = "best",
	-- NAVREVIEW1 (navmeshng_navgen_step_sweep, ON by default) fixes the same refused diagonal sweep at the cell level, so the "without the ledge walk" baseline below needs it OFF to isolate THIS feature;
	-- the case "the step sweep alone" at the end pins the sibling fix
	stepSweep = false}

local function plan(W, seeds, extra)
	local po = {cell = 13, memMB = 100000, cap = 10000000}

	for k, v in pairs(ON) do po[k] = v end
	for k, v in pairs(extra or {}) do po[k] = v end

	return assert(NP.PlanMesh(W, {seeds = seeds}, po))
end

-- the rectangle that holds the cell at (x, y) whose floor is z
local function rectAt(P, x, y, z)
	local G, R, cell = P.G, P.R, P.G.cell

	for c = 1, G.count do
		if G.ix[c] * cell == x and G.iy[c] * cell == y and math.abs(G.zv[c] - z) < 1 then return R.id[c] end
	end

	return nil
end

local SEEDS = {{-100, 175, 64}, {40, 175, 0}}

return ({
	groupName = "NavMeshNG navgen ledge walk (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

		if not NavMeshNG.NavPrep then NavMeshNG.Include("navmeshng/sv_navprep.lua") end

		NG, NP, NL = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.NavLint
	end,
	cases = {
		{
			name = "ledge walk: the first tread under a landing and the tread after it are linked both ways (gm_pinkhouse's stair); without the ledge walk they are not",
			func = function()
				local W = stairWorld()

				-- the setup: the straight sweep between the two treads is refused (the back of the hull is over the landing's edge), the stand-at-both-ends is fine
				expect(W.fits(-26, 175, 48)).to.beTrue()
				expect(W.fits(-13, 175, 32)).to.beTrue()
				expect(W.sweep(-26, 175, 48, -13, 175, 32)).to.beFalse()

				for _, on in ipairs({false, true}) do
					local P = plan(W, SEEDS, {ledge = on})
					local top, next_ = rectAt(P, -26, 169, 48), rectAt(P, -13, 169, 32)

					expect(top ~= nil).to.beTrue()
					expect(next_ ~= nil).to.beTrue()
					expect(top ~= next_).to.beTrue()

					local down, up = P.L.adj[top][next_] == true, P.L.adj[next_][top] == true

					print("ledge " .. tostring(on) .. ": tread 48 -> tread 32 " .. tostring(down) .. ", back " .. tostring(up))
					expect(down).to.equal(on)
					expect(up).to.equal(on)
				end
			end
		},
		{
			name = "NAVREVIEW1 step sweep alone (ledge walk OFF): the same stair is linked both ways and in one piece, because the flood crosses the 16 u riser level with the higher tread",
			func = function()
				local W = stairWorld()
				local P = plan(W, SEEDS, {ledge = false, stepSweep = true})
				local top, next_ = rectAt(P, -26, 169, 48), rectAt(P, -13, 169, 32)

				expect(top ~= nil and next_ ~= nil).to.beTrue()
				-- the two treads are now ONE sloped rectangle (the flood reached both, the cover merged them), or two rectangles linked both ways: never two pieces
				expect(top == next_ or (P.L.adj[top][next_] == true and P.L.adj[next_][top] == true)).to.beTrue()
			end
		},
		{
			name = "ledge walk: the landing, the stair and the floor are one piece over links walked both ways (two pieces without it)",
			func = function()
				local W = stairWorld()

				for _, on in ipairs({false, true}) do
					local P = plan(W, SEEDS, {ledge = on})
					local live = {}

					for r = 1, P.R.count do if P.keep[r] then live[#live + 1] = r end end

					-- every kept rectangle reaches every other one over links that exist both ways (a breadth-first search)
					local seen, q, h = {[live[1]] = true}, {live[1]}, 1

					while h <= #q do
						for b in pairs(P.L.adj[q[h]]) do
							if P.keep[b] and not seen[b] and P.L.adj[b][q[h]] then seen[b] = true q[#q + 1] = b end
						end

						h = h + 1
					end

					print("ledge " .. tostring(on) .. ": " .. #live .. " areas, " .. #q .. " reached from the first")
					expect(#live).to.equal(5)
					expect(#q == #live).to.equal(on)
				end
			end
		},
		{
			-- fnavrisk: the old version of this case sat under `if top and next_ and top ~= next_` and tested NOTHING: a wall between the two treads (x -19..-17) leaves no cell on either
			-- tread (a body 26 wide does not fit at the cell of the first tread nor at the one of the next), so the plan has no such rectangles. The wall is now judged where it can be:
			-- by NG.LedgeWalk between two places the body fits at, and by the plan (the rectangles exist, no link crosses the wall).
			name = "ledge walk: a full-height wall between two floors 18 u apart still cuts them (the ledge walk judges the body, it does not link what a wall separates)",
			func = function()
				-- a corridor 100 u wide (NG.Keep drops a group of fewer than 16 cells: the high side must be big enough to stay)
				local walls = {
					{-150, 100, 120, 125, -500, 300}, {-150, 225, 120, 250, -500, 300},
					{-170, 100, -150, 250, -500, 300}, {120, 100, 140, 250, -500, 300},
					{-2, 125, 2, 225, -500, 300}
				}
				local W = world(walls, function(x) return x < 0 and 0 or 18 end)

				expect(W.fits(-20, 175, 0)).to.beTrue()
				expect(W.fits(20, 175, 18)).to.beTrue()
				expect(NG.LedgeWalk(W, -20, 175, 0, 20, 175, 18)).to.beFalse()
				expect(NG.LedgeWalk(W, 20, 175, 18, -20, 175, 0)).to.beFalse()

				local P = plan(W, {{-100, 175, 0}, {40, 175, 18}}, {ledge = true})
				local lo, hi = floorsOf(P)

				print("wall: " .. #lo .. " low areas, " .. #hi .. " high areas")
				expect(#lo >= 1).to.beTrue()
				expect(#hi >= 1).to.beTrue()
				expect(pairsLinked(P, lo, hi)).to.equal(0)
			end
		},
		{
			name = "ledge walk: NG.LedgeWalk is the straight sweep first, then level-then-drop (down) or lift-then-level (up)",
			func = function()
				local W = stairWorld()

				expect(NG.LedgeWalk ~= nil).to.beTrue()
				-- down and up between the two treads: the straight line fails, the ledge way passes
				expect(NG.LedgeWalk(W, -26, 175, 48, -13, 175, 32)).to.beTrue()
				expect(NG.LedgeWalk(W, -13, 175, 32, -26, 175, 48)).to.beTrue()
				-- a free level move is the plain sweep
				expect(NG.LedgeWalk(W, 40, 175, 0, 50, 175, 0)).to.beTrue()
			end
		},
		{
			-- fnavrisk RISK 1 (found by the review of 62b42b4): the lift-then-level climb tested the body only from 18 u above the feet, at the HIGH height, so a kerb or a planter of 30 u
			-- between a floor and the floor 18 u higher (a step of 18 is a step; a 30 u kerb is not) was "walked" over: lifted on the spot, then level over the kerb.
			name = "ledge walk: a 30 u kerb between a floor and the one 18 u higher is no step (no climb over it), the way down stays",
			func = function()
				local W = kerbWorld(30)

				-- the setup: the straight line hits the kerb, the body standing at either end is free
				expect(W.fits(-16, 175, 0)).to.beTrue()
				expect(W.fits(16, 175, 18)).to.beTrue()
				expect(W.sweep(-16, 175, 0, 16, 175, 18)).to.beFalse()
				expect(NG.LedgeWalk(W, -16, 175, 0, 16, 175, 18)).to.beFalse() -- UP over a kerb of 30 u: refused
				expect(NG.LedgeWalk(W, 16, 175, 18, -16, 175, 0)).to.beTrue() -- DOWN: the walker steps on the kerb (12 u over his floor) and off it: kept
			end
		},
		{
			name = "ledge walk: a 16 u kerb between the two floors IS a step (the climb stays)",
			func = function()
				local W = kerbWorld(16)

				expect(NG.LedgeWalk(W, -16, 175, 0, 16, 175, 16, 16)).to.beTrue()
				expect(NG.LedgeWalk(W, 16, 175, 16, -16, 175, 0, 16)).to.beTrue()
			end
		},
		{
			name = "ledge walk: in the plan, floors 18 u apart with a 30 u kerb between them are linked neither way (the kerb is not a step); with a 16 u kerb they are",
			func = function()
				for _, kerb in ipairs({30, 16}) do
					local W = kerbWorld(kerb, kerb == 16 and 16 or 18)
					local P = plan(W, {{-100, 175, 0}, {40, 175, kerb == 16 and 16 or 18}}, {ledge = true})
					local lo, hi = floorsOf(P)
					local joined = pairsLinked(P, lo, hi)
					local nLo, nHi = #lo, #hi

					print("kerb " .. kerb .. ": " .. nLo .. " low areas, " .. nHi .. " high areas, " .. joined .. " pairs linked")
					expect(nLo >= 1).to.beTrue()
					expect(nHi >= 1).to.beTrue()
					expect(joined > 0).to.equal(kerb == 16)
				end
			end
		},
		{
			name = "ledge walk: the convar navmeshng_navgen_ledge_walk (1) reaches NP.PlanOptions and an explicit option wins",
			func = function()
				local po = NP.PlanOptions({cell = 26})

				expect(po.ledge ~= nil).to.beTrue()
				expect(NP.PlanOptions({cell = 26, ledge = false}).ledge).to.beFalse()

				if GetConVar("navmeshng_navgen_ledge_walk") then
					expect(GetConVar("navmeshng_navgen_ledge_walk"):GetDefault()).to.equal("1")
				end
			end
		}
	}
})
