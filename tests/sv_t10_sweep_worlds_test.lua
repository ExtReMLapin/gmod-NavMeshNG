-- T10 ROBUSTNESS SWEEP (2026-12-22): the plan of the product (NP.PlanMesh with every option of the map-start flow) over worlds drawn at random, then what a mesh must be whatever the map.
-- The sweep over real maps (tests/jobs/t10_sweep_job.lua) says that a problem exists; here a world of a few boxes says which one. Pure: the seam of sv_navgen_test.lua (floor, below, fits,
-- sweep), no map, no trace. The worlds come from a fixed seed, so a failure is the same at every run and its message names the world (the number of WORLD(n)).
--   a world = a square floor at height 0 with holes, raised pads (a step, a ledge, a roof), walls, low ceilings, in a ring of walls
-- GLuaTest format, server realm.

local NG, NP, X -- X = tests/lib/navlint.lua
local HALF, STEP = 13, 18
local SIZE = 780
local WORLDS = 12 -- the first case plans them all, and the runner stops a case at 10 s (20 worlds took 8.9 s on a busy machine)

-- the numbers of a world: a small generator of its own (math.random is shared with the game)
local function rng(seed)
	local s = seed * 7919 + 17

	return function(a, b)
		s = (s * 1103515245 + 12345) % 2147483648

		return a + math.floor(s / 65536) % (b - a + 1)
	end
end

-- boxes {x0, y0, x1, y1, z0, z1}: solid, their top is a floor; holes {x0, y0, x1, y1}: no ground there
local function build(n)
	local r = rng(n)
	local solids, holes = {
		{-40, -40, 0, SIZE + 40, -500, 400}, {SIZE, -40, SIZE + 40, SIZE + 40, -500, 400},
		{-40, -40, SIZE + 40, 0, -500, 400}, {-40, SIZE, SIZE + 40, SIZE + 40, -500, 400}
	}, {}

	local function rect(lo, hi)
		local w, h = r(lo, hi), r(lo, hi)
		local x, y = r(0, SIZE - w), r(0, SIZE - h)

		return x, y, x + w, y + h
	end

	for _ = 1, r(1, 4) do -- walls
		local x0, y0, x1, y1 = rect(8, 300)
		if r(0, 1) == 0 then x1 = x0 + 10 else y1 = y0 + 10 end
		solids[#solids + 1] = {x0, y0, x1, y1, 0, 200}
	end

	for _ = 1, r(1, 4) do -- pads: a step, a kerb, a ledge
		local x0, y0, x1, y1 = rect(30, 260)
		solids[#solids + 1] = {x0, y0, x1, y1, 0, ({6, 12, 17, 30, 55, 90})[r(1, 6)]}
	end

	for _ = 1, r(0, 2) do -- low ceilings, over a crouched body or not
		local x0, y0, x1, y1 = rect(60, 240)
		local z = ({40, 50, 60, 80})[r(1, 4)]
		solids[#solids + 1] = {x0, y0, x1, y1, z, z + 10}
	end

	for _ = 1, r(0, 2) do
		local x0, y0, x1, y1 = rect(40, 200)
		holes[#holes + 1] = {x0, y0, x1, y1}
	end

	return solids, holes, {{r(30, SIZE - 30), r(30, SIZE - 30), 0}, {r(30, SIZE - 30), r(30, SIZE - 30), 0}}
end

local function world(solids, holes)
	local W = {}

	-- the highest floor at or under zFrom; "solid" when the point is inside a box
	local function top(x, y, zFrom)
		local best = zFrom >= 0 and 0 or nil

		for _, h in ipairs(holes) do
			if x > h[1] and x < h[3] and y > h[2] and y < h[4] then best = nil end
		end

		for _, b in ipairs(solids) do
			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] then
				if b[5] < zFrom and zFrom < b[6] then return nil, "solid" end
				if b[6] <= zFrom and (best == nil or b[6] > best) then best = b[6] end
			end
		end

		if best == nil then return nil, "none" end

		return best, true
	end

	W.top = top
	W.below = top

	function W.floor(x, y, zHint)
		local z = top(x, y, zHint + 20)

		if type(z) == "number" and z >= zHint - 64 then return z end

		return nil
	end

	local function hull(x, y, z, high)
		for _, b in ipairs(solids) do
			if b[6] > z + STEP and b[5] < z + high and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	local function sweep(high, ax, ay, az, bx, by, bz)
		for i = 0, 8 do
			local t = i / 8
			if not hull(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t, high) then return false end
		end

		return true
	end

	function W.fits(x, y, z) return hull(x, y, z, 72) end
	function W.fitsLow(x, y, z) return hull(x, y, z, 45) end
	function W.sweep(...) return sweep(72, ...) end
	function W.sweepLow(...) return sweep(45, ...) end
	function W.headroom(x, y, z, up)
		for _, b in ipairs(solids) do
			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] and b[5] >= z and b[5] < z + up then up = b[5] - z end
		end

		return up
	end
	function W.clear() return true end

	return W
end

-- the plan of world n, its areas as the lint reads them ({x0, y0, x1, y1, zNW, zNE, zSE, zSW, to}) and the world
local function build1(n)
	local solids, holes, spawns = build(n)
	local W = world(solids, holes)
	local seeds = {}

	for _, s in ipairs(spawns) do
		local z = W.top(s[1], s[2], 300)
		if z and W.fits(s[1], s[2], z) then seeds[#seeds + 1] = {s[1], s[2], z} end
	end

	local spec = {spawns = seeds, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = SIZE, y1 = SIZE, top = 390}, spacing = 100}
	local plan, why = NP.PlanMesh(W, spec, {cell = 13, decomp = "best", links = true, edgeReach = true, nudge = true, stepSweep = true, crouch = true, edgeRows = true, mergeFlat = true, touchLinks = true,
		shiftHold = true, relink = true, stairExempt = true, ledge = true, dropSlivers = true, pruneHops = 2, memMB = 4000})

	if not plan then return nil, why, W, seeds end

	return X.FromPlan(plan.G, plan.R, plan.L, plan.keep), plan, W, seeds
end

-- the plan of a world is made once and read by every case (the runner gives a case 10 s)
local ready = {}

local function made(n)
	if not ready[n] then ready[n] = {build1(n)} end

	return unpack(ready[n], 1, 4)
end

local function zAt(a, x, y)
	local u, v = (x - a.x0) / math.max(a.x1 - a.x0, 0.001), (y - a.y0) / math.max(a.y1 - a.y0, 0.001)

	return (a.zNW * (1 - u) + a.zNE * u) * (1 - v) + (a.zSW * (1 - u) + a.zSE * u) * v
end

local function eachWorld(fn)
	local bad, first, areas = 0, "", 0

	for n = 1, WORLDS do
		local list, plan, W, seeds = made(n)

		if list then
			areas = areas + #list

			local count, what = fn(list, plan, W, seeds)

			if count > 0 then
				bad = bad + count
				if first == "" then first = "world " .. n .. ": " .. what end
			end
		end
	end

	expect(areas).to.beGreaterThan(WORLDS * 3) -- the worlds do have a mesh

	return bad, first
end

-- fails with the number and the first case in the message
local function none(bad, first)
	expect(bad == 0 and "none" or (bad .. ", " .. first)).to.equal("none")
end

local function box(a) return string.format("%.1f %.1f .. %.1f %.1f at %.1f", a.x0, a.y0, a.x1, a.y1, zAt(a, (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2)) end

return {
	groupName = "T10 sweep: random worlds, what every mesh must be (server, pure)",
	beforeAll = function()
		if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end

		NG, NP, X = NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep, CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()
	end,
	cases = {
		{
			name = "every area has a finite footprint of at least half a cell each way",
			func = function()
				none(eachWorld(function(list)
					local bad, what = 0, ""

					for _, a in ipairs(list) do
						local w, h = a.x1 - a.x0, a.y1 - a.y0
						local z = a.zNW + a.zNE + a.zSE + a.zSW

						if not (w >= 6.4 and h >= 6.4 and w < 1e5 and h < 1e5 and z == z and math.abs(z) < 1e5) then
							bad = bad + 1
							if what == "" then what = box(a) end
						end
					end

					return bad, what
				end))
			end
		},
		{
			name = "a body stands on the middle of every area: a floor under its feet, less than a step from the area, and room for it crouched",
			func = function()
				none(eachWorld(function(list, _, W)
					local bad, what = 0, ""

					for _, a in ipairs(list) do
						local x, y = (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2
						local z, floor = zAt(a, x, y), nil

						-- the feet: nine points of the body
						for i = -1, 1 do
							for j = -1, 1 do
								local f = W.top(x + i * HALF * 0.95, y + j * HALF * 0.95, z + STEP)
								if type(f) == "number" and math.abs(f - z) <= STEP and (not floor or f > floor) then floor = f end
							end
						end

						-- the body may stand up to half a cell beside the middle: a strip along a wall holds bodies off its centre line (NM-15 nudge)
						local room = false

						-- (every unit of it: a passage of 28 u leaves the body a window of 2 u)
						for i = -6.5, 6.5 do
							for j = -6.5, 6.5 do room = room or floor and W.fitsLow(x + i, y + j, math.max(z, floor)) end
						end

						if not room then
							bad = bad + 1
							if what == "" then what = box(a) .. (floor and " (no room)" or " (no floor)") end
						end
					end

					return bad, what
				end))
			end
		},
		{
			name = "two areas never cover the same floor by more than 2 u each way",
			func = function()
				none(eachWorld(function(list)
					local bad, what = 0, ""

					for i = 2, #list do
						for j = 1, i - 1 do
							local a, b = list[i], list[j]
							local x0, x1, y0, y1 = math.max(a.x0, b.x0), math.min(a.x1, b.x1), math.max(a.y0, b.y0), math.min(a.y1, b.y1)

							if x1 - x0 > 2 and y1 - y0 > 2 and math.abs(zAt(a, (x0 + x1) / 2, (y0 + y1) / 2) - zAt(b, (x0 + x1) / 2, (y0 + y1) / 2)) < 5 then
								bad = bad + 1
								if what == "" then what = box(a) .. " and " .. box(b) end
							end
						end
					end

					return bad, what
				end))
			end
		},
		{
			name = "every spawn a body fits at has an area under it (within a cell)",
			func = function()
				none(eachWorld(function(list, _, _, seeds)
					local bad, what = 0, ""

					for _, s in ipairs(seeds) do
						local found = false

						for _, a in ipairs(list) do
							if s[1] >= a.x0 - 13 and s[1] <= a.x1 + 13 and s[2] >= a.y0 - 13 and s[2] <= a.y1 + 13 and math.abs(zAt(a, math.Clamp(s[1], a.x0, a.x1), math.Clamp(s[2], a.y0, a.y1)) - s[3]) <= STEP then found = true end
						end

						if not found then
							bad = bad + 1
							if what == "" then what = "spawn " .. table.concat(s, " ", 1, 3) end
						end
					end

					return bad, what
				end))
			end
		},
		{
			name = "a link joins two areas that touch (6.5 u apart at most) and never goes up more than a step",
			func = function()
				none(eachWorld(function(list, plan)
					local bad, what = 0, ""
					local byRect = {}

					for _, a in ipairs(list) do byRect[a.id] = a end

					for _, a in ipairs(list) do
						for j in pairs(plan.L.adj[a.id]) do -- the walking links alone, not the drops and the jumps
							local b = byRect[j] or a -- an area that was dropped after its links were made has none
							local gx, gy = math.max(a.x0, b.x0) - math.min(a.x1, b.x1), math.max(a.y0, b.y0) - math.min(a.y1, b.y1)
							local x, y = (math.max(a.x0, b.x0) + math.min(a.x1, b.x1)) / 2, (math.max(a.y0, b.y0) + math.min(a.y1, b.y1)) / 2
							local rise = zAt(b, math.Clamp(x, b.x0, b.x1), math.Clamp(y, b.y0, b.y1)) - zAt(a, math.Clamp(x, a.x0, a.x1), math.Clamp(y, a.y0, a.y1))

							if gx > 6.6 or gy > 6.6 or rise > STEP + 1 then
								bad = bad + 1
								if what == "" then what = string.format("%s -> %s, gap %.1f %.1f, rise %.1f", box(a), box(b), gx, gy, rise) end
							end
						end
					end

					return bad, what
				end))
			end
		},
		{
			name = "the same world gives the same mesh twice",
			func = function()
				for n = 1, 8 do
					local a, b = made(n), (build1(n))
					expect(#a).to.equal(#b)

					for i = 1, #a do expect(box(a[i])).to.equal(box(b[i])) end
				end
			end
		}
	}
}
