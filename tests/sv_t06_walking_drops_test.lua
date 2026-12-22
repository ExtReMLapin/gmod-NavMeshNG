-- THE ONE-WAY LINKS OF THE GENERATED MESH, AS A PATH TAKES THEM (T06). GLuaTest format, server realm. Made-up worlds of boxes, no trace; the links are made in the real engine (a few areas far over
-- the map, removed at once), because the ENGINE decides by which side of the area a link leaves, and a path goes out by that side.
-- Measured with real NextBots by tests/jobs/t06_walking_job.lua (args {generate = true, links = 1, oneWay = "drop" | "gap"}) on gm_lakeview: 554 of 1301 falls leave by a side with no edge
-- and half of those stop the bot, against 3 % of the others; 187 gap links go through a wall and half of those stop it, against 1 %.

local STEP, TALL, LOW = 18, 72, 45
local HALF = 13
local UP = 9000 -- how high over the map the areas are made
local NP, NG

local function world(boxes)
	local W = {}

	local function meets(b, x, y, z0, z1)
		return b[4] > x - HALF and b[1] < x + HALF and b[5] > y - HALF and b[2] < y + HALF and b[6] > z0 and b[3] < z1
	end

	local function free(x, y, z, top, passed)
		for i = 1, #boxes do
			if not (passed and passed[i]) and meets(boxes[i], x, y, z + STEP, z + top) then return false end
		end

		return true
	end

	local function sweep(ax, ay, az, bx, by, bz, top)
		local n = math.max(1, math.ceil(math.max(math.abs(bx - ax), math.abs(by - ay), math.abs(bz - az)) / 2))

		local passed = {} -- the displacements the hull touches at the start

		for i = 1, #boxes do
			passed[i] = boxes[i][7] and meets(boxes[i], ax, ay, az + 1 + STEP, az + top) or nil
		end

		for i = 0, n do
			local t = i / n

			if not free(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t + 1, top - 1, passed) then return false end
		end

		return true
	end

	-- the first top met going down from z; nil and why when there is none, or when z is inside a box
	function W.below(x, y, z)
		local best

		for i = 1, #boxes do
			local b = boxes[i]

			if x >= b[1] and x <= b[4] and y >= b[2] and y <= b[5] then
				if b[3] < z and z < b[6] then return nil, "solid" end
				if b[6] <= z and (not best or b[6] > best) then best = b[6] end
			end
		end

		if not best then return nil, "none" end

		return best, true
	end

	function W.floor(x, y, zHint)
		local z = W.below(x, y, zHint + 20)

		return z and z >= zHint - 64 and z or nil
	end

	function W.fits(x, y, z) return free(x, y, z, TALL + 2) end
	function W.fitsLow(x, y, z) return free(x, y, z, LOW + 2) end
	function W.sweep(ax, ay, az, bx, by, bz) return sweep(ax, ay, az, bx, by, bz, TALL) end
	function W.sweepLow(ax, ay, az, bx, by, bz) return sweep(ax, ay, az, bx, by, bz, LOW) end
	function W.deep() return false end

	function W.clear(ax, ay, az, bx, by, bz)
		local n = math.max(1, math.ceil(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2 + (bz - az) ^ 2)))

		for i = 0, n do
			local t = i / n
			local x, y, z = ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t

			for k = 1, #boxes do
				local b = boxes[k]

				if x > b[1] and x < b[4] and y > b[2] and y < b[5] and z > b[3] and z < b[6] then return false end
			end
		end

		return true
	end

	function W.headroom(x, y, z, up)
		local best = up

		for i = 1, #boxes do
			local b = boxes[i]

			if x > b[1] and x < b[4] and y > b[2] and y < b[5] and b[6] > z and b[3] - z < best then best = math.max(0, b[3] - z) end
		end

		return best
	end

	return W
end

local function plan(W, spec)
	local p, why = NP.PlanMesh(W, spec, NP.PlanOptions({cell = 13}, {links = true}))
	assert(p, "no mesh: " .. tostring(why))

	return p
end

-- makes the areas of the plan in the engine and calls fn(areas) with them; they are gone after, whatever happens
local function inEngine(p, W, fn)
	local ok, areas = pcall(NG.ToNavMesh, p.G, p.R, p.L, {keep = p.keep, world = W, attributes = true})
	assert(ok, areas)
	local good, err = pcall(fn, areas)

	for _, a in pairs(areas) do
		if IsValid(a) then a:Remove() end
	end

	if not good then error(err, 0) end
end

local OUT = {[0] = {"y", -1}, {"x", 1}, {"y", 1}, {"x", -1}} -- NORTH, EAST, SOUTH, WEST

-- the falls of the mesh that leave by a side where the roof (x0, y0, x1, y1) goes on: number of falls, list of the wrong ones
local function falls(boxes, roof, spawns)
	local W = world(boxes)
	local p = plan(W, {spawns = spawns, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = 900, y1 = 900, top = UP + 400}, spacing = 60})
	local n, bad = 0, {}

	inEngine(p, W, function(areas)
		for a, row in pairs(p.L.drop) do
			for b in pairs(row) do
				for side = 0, areas[a] and areas[b] and 3 or -1 do
					for _, x in ipairs(areas[a]:GetAdjacentAreasAtSide(side)) do
						if x == areas[b] then
							local axis, out = OUT[side][1], OUT[side][2]
							local edge = areas[a]:GetCorner(out > 0 and 2 or 0)[axis]
							local lip = axis == "x" and roof[out > 0 and 3 or 1] or roof[out > 0 and 4 or 2]
							n = n + 1

							-- the path leaves by that side: the edge of the roof must be there, less than a body away
							if (lip - edge) * out > 26 then bad[#bad + 1] = string.format("from %s by side %d, where the roof goes on for %d u", tostring(areas[a]:GetCenter()), side, (lip - edge) * out) end
						end
					end
				end
			end
		end
	end)

	return n, #bad == 0 and "none" or string.format("%d of %d falls, first: %s", #bad, n, bad[1])
end

-- a roof whose edge goes in steps, over a floor that runs on under it: its areas are strips, each a little longer than the next, and the middle of the floor is nowhere near the fall
local function stepped(x, y)
	local boxes = {{0, 0, UP - 16, 900, 900, UP}}

	for i = 0, 7 do boxes[i + 2] = {x - 26 * i, y + 13 * i, UP + 112, x + 60 - 26 * i, y + 13 * (i + 1), UP + 128} end

	local W = world(boxes)

	return W, plan(W, {spawns = {{800, 800, UP + 2}, {x + 20, y + 6, UP + 130}}, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = 900, y1 = 900, top = UP + 400}, spacing = 60})
end

-- two rooms with a wall between them from end to end, at x on the grid's odd places: 0.4 u thick, 8 u further east for the second half. shell: it is a displacement, whose surface a hull that
-- already touches it at the start of a trace does not meet (measured on rp_downtown_v4c_v2, the wall at x 1184, y -7105..-6617: from x 1196 the body goes through, from x 1209 it does not)
local function split(x, shell)
	return world({
		{0, 0, -16, 520, 400, 0}, {-40, 0, 0, 0, 400, 160}, {520, 0, 0, 560, 400, 160}, {0, -40, 0, 520, 0, 160}, {0, 400, 0, 520, 440, 160},
		{x, 0, 0, x + 0.4, 200, 160, shell}, {x, 200, 0, x + 8.4, 200.4, 160, shell}, {x + 8, 200, 0, x + 8.4, 400, 160, shell}
	})
end

local function across(W, x)
	local p = plan(W, {spawns = {{100, 200, 2}, {420, 200, 2}}, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = 520, y1 = 400, top = 700}, spacing = 60})
	local cell, n = p.G.cell, 0
	local function east(r) return (p.R.x0[r] + p.R.x1[r]) / 2 * cell > x + 4 end

	for a, row in pairs(p.L.jump) do
		for b in pairs(row) do
			if east(a) ~= east(b) then n = n + 1 end
		end
	end

	return n
end

return ({
	groupName = "NavMeshNG one-way links of the generated mesh, as a path takes them (server)",
	beforeAll = function()
		NP = NavMeshNG.NavPrep
		NG = NavMeshNG.Require("NavGen")
	end,
	cases = {
		{
			name = "a roof with the floor beside it only: it has falls, and each leaves by the edge of the roof",
			timing = true,
			func = function()
				local n, bad = falls({{0, 0, UP - 16, 290, 900, UP}, {300, 0, UP + 120, 600, 900, UP + 128}}, {300, 0, 600, 900}, {{100, 450, UP + 2}, {450, 450, UP + 130}})
				expect(n).to.beGreaterThan(0)
				expect(bad).to.equal("none")
			end
		},
		{
			-- FAILS on ea6eb10 (T06): NG.DropLinks knows the direction of a fall, NG.ToNavMesh gives it to a plain ConnectTo, and the engine works the side out from the middles of the two areas. With the floor
			-- running on UNDER the roof that is often a side where the roof goes on: the path walks across the roof and the bot waits there for a fall that is not there
			name = "a roof with the floor running on under it: each fall leaves by the edge of the roof too",
			timing = true,
			func = function()
				-- strips of 40 u, each 12 u over the one before (a sloped roof makes such areas): a strip falls by its two ends only
				local boxes, roof = {{0, 0, UP - 16, 900, 900, UP}}, {200, 200, 500, 440}

				for i = 0, 5 do boxes[i + 2] = {roof[1], roof[2] + 40 * i, UP + 80, roof[3], roof[2] + 40 * (i + 1), UP + 100 + 12 * i} end

				local n, bad = falls(boxes, roof, {{800, 800, UP + 2}, {350, 340, UP + 138}})
				expect(n).to.beGreaterThan(0)
				expect(bad).to.equal("none")
			end
		},
		{
			name = "a roof whose edge goes in steps: each fall leaves by a side with the fall beside it",
			timing = true,
			func = function()
				local n, bad = 0, {}

				for _, at in ipairs({{300, 300}, {600, 300}, {300, 600}, {600, 600}, {800, 420}}) do
				local W, p = stepped(at[1], at[2])

				inEngine(p, W, function(areas)
					for a, row in pairs(p.L.drop) do
						for b in pairs(row) do
							local at

							for side = 0, areas[a] and areas[b] and 3 or -1 do
								for _, x in ipairs(areas[a]:GetAdjacentAreasAtSide(side)) do
									if x == areas[b] then at = side end
								end
							end

							if areas[a] and areas[b] then
								local lo, hi, open = areas[a]:GetCorner(0), areas[a]:GetCorner(2), false
								n = n + 1

								-- somewhere along that side, a body away from it, there is no roof
								if at then
									local axis, out = OUT[at][1], OUT[at][2]
									local u, along = (out > 0 and hi or lo)[axis] + 26 * out, axis == "x" and "y" or "x"

									for v = lo[along], hi[along], 2 do
										local z = axis == "x" and W.below(u, v, UP + 140) or axis == "y" and W.below(v, u, UP + 140)
										if not z or z < UP + 100 then open = true end
									end
								end

								if not open then bad[#bad + 1] = tostring(areas[a]:GetCenter()) .. " by side " .. tostring(at) end
							end
						end
					end
				end)
				end

				expect(n).to.beGreaterThan(0)
				expect(#bad .. " of " .. n .. ": " .. tostring(bad[1])).to.equal("0 of " .. n .. ": nil")
			end
		},
		{
			-- the engine's own choice: the side of the range (x or y) the two areas share, NO link when they share neither, another rule when they share both (measured)
			name = "NG.ConnectBy: a link leaves by the side asked for, wherever the other area is, with its true length, and the areas do not move",
			timing = true,
			func = function()
				local seed = 11
				local function r(lo, hi)
					seed = (seed * 1103515245 + 12345) % 2147483648
					return lo + math.floor(seed / 65536) % (hi - lo + 1)
				end

				local bad = {}

				for i = 1, 300 do
					local w, h, x, y = r(1, 12) * 13, r(1, 12) * 13, r(-20, 20) * 13, r(-20, 20) * 13
					local a = navmesh.CreateNavArea(Vector(0, 0, UP), Vector(r(1, 8) * 13, r(1, 8) * 13, UP))
					local b = navmesh.CreateNavArea(Vector(x, y, UP - 90), Vector(x + w, y + h, UP - 80))
					local d, was = i % 4 + 1, {}

					for k = 0, 3 do was[k] = b:GetCorner(k) end

					NG.ConnectBy(a, b, d)

					local l = a:GetAdjacentAreaDistances()
					local side = ({1, 3, 2, 0})[d] -- 1 +x, 2 -x, 3 +y, 4 -y
					local ok = #l == 1 and l[1].dir == side and math.abs(l[1].dist - a:GetCenter():Distance(b:GetCenter())) < 3

					for k = 0, 3 do ok = ok and b:GetCorner(k) == was[k] end

					if not ok then bad[#bad + 1] = string.format("pair %d: %s", i, l[1] and ("side " .. l[1].dir .. " for " .. side .. ", " .. l[1].dist .. " u") or "no link") end

					a:Remove()
					b:Remove()
				end

				expect(#bad .. ": " .. tostring(bad[1])).to.equal("0: nil")
			end
		},
		{
			-- the engine keeps the length of a link when it is made, and a path pays that length
			name = "the engine's length of each link is the distance between the middles of its two areas",
			timing = true,
			func = function()
				local W, p = stepped(300, 300)
				local n, bad = 0, {}

				inEngine(p, W, function(areas)
					for _, a in pairs(areas) do
						for _, l in ipairs(a:GetAdjacentAreaDistances()) do
							local real = a:GetCenter():Distance(l.area:GetCenter())
							n = n + 1
							if math.abs(l.dist - real) > 4 then bad[#bad + 1] = string.format("%d for %d", l.dist, real) end
						end
					end
				end)

				expect(n).to.beGreaterThan(0)
				expect(#bad .. " of " .. n .. ": " .. tostring(bad[1])).to.equal("0 of " .. n .. ": nil")
			end
		},
		{
			name = "no jump goes through a wall of brushes, wherever it is on the grid; a hole of 50 u in the floor is jumped",
			timing = true,
			func = function()
				for off = 0, 12 do expect(off .. ": " .. across(split(250 + off, false), 250 + off)).to.equal(off .. ": 0") end

				expect(across(world({{0, 0, -16, 230, 400, 0}, {280, 0, -16, 520, 400, 0}}), 255)).to.beGreaterThan(0)
			end
		},
		{
			-- FAILS on ea6eb10 (T06): NG.JumpLinks sweeps from the grid centre of a cell, not from where the body stands in it (NG.CellXY, the NM-15 nudge): the centre of a nudged cell touches the wall
			name = "no jump goes through a displacement wall, wherever it is on the grid",
			timing = true,
			func = function()
				local bad = {}

				for off = 0, 12 do
					local n = across(split(250 + off, true), 250 + off)

					if n > 0 then bad[#bad + 1] = string.format("wall at x %d: %d", 250 + off, n) end
				end

				expect(table.concat(bad, ", ")).to.equal("")
			end
		}
	}
})
