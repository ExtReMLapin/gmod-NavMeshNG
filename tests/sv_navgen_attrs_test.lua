-- O3 / E8: the navmesh GENERATOR writes the attributes of its areas (lua/navmeshng/navgen/sv_navgen_attrs.lua):
-- STAIRS (a rise of more than a step made of steps, not a ramp), PRECISE (a strip between two walls the body barely fits: no avoidance side-step there),
-- NO_JUMP (a ceiling so low that even a step-high jump hits it) and CLIFF (an edge over a drop of 300 u or more), the concepts of the engine's TestStairs /
-- CheckCliff (SDK nav_generate.cpp 1300-1450, 1900-1930: read only, never copied) on the generator's own world seam. GLuaTest format, server realm, pure
-- (synthetic worlds: no map, no trace).
--   NG.StairsProfile(zs, step, minStep)            -> "yes" | "no" | "maybe"  floor heights along a line, every 2 u
--   NG.AreaAttributes(W, a, opt)                   -> mask, why                a = {x0, y0, x1, y1, zNW, zNE, zSE, zSW, precise}
--   NG.PreciseRect(G, R, i)                        -> boolean                  a strip at most 3 cells wide with walls along both long sides
--   NG.ATTR                                        the engine's bits (NAV_MESH_PRECISE 4, NO_JUMP 8, STAIRS 4096, CLIFF 32768)

local NG

-- a world of floors: floorAt(x, y) -> z or nil (a hole), walls {x0, y0, x1, y1, z0, z1}, ceiling(x, y) -> z or nil
local function world(floorAt, walls, ceiling)
	walls = walls or {}
	local W = {}

	local function inWall(x, y, z)
		for _, b in ipairs(walls) do
			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] and z >= b[5] and z <= b[6] then
				return true
			end
		end

		return false
	end

	function W.floor(x, y, zHint)
		local z = floorAt(x, y)

		if z == nil or z > zHint + 20 or z < zHint - 64 then
			return nil
		end

		return z
	end

	function W.below(x, y, zFrom)
		if inWall(x, y, zFrom) then
			return nil, "solid"
		end

		local z = floorAt(x, y)

		if z == nil or z > zFrom then
			return nil, "none"
		end

		return z, true
	end

	-- a line is clear when none of 8 points along it is inside a wall
	function W.clear(ax, ay, az, bx, by, bz)
		for i = 0, 8 do
			local t = i / 8

			if inWall(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then
				return false
			end
		end

		return true
	end

	function W.headroom(x, y, z, maxUp)
		local c = ceiling and ceiling(x, y)

		if c == nil or c - z > maxUp then
			return maxUp
		end

		return c - z
	end

	-- the generator's sampler: the body (26 x 26, from 18 to 72 u) clear of the walls
	function W.fits(x, y, z)
		for _, b in ipairs(walls) do
			if b[6] > z + 18 and b[5] < z + 72 and x + 13 > b[1] and x - 13 < b[3] and y + 13 > b[2] and y - 13 < b[4] then
				return false
			end
		end

		return true
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5

			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then
				return false
			end
		end

		return true
	end

	return W
end

local flat = function() return 0 end

return ({
	groupName = "NavMeshNG navmesh generator attributes (O3 E8, server, pure)",
	beforeEach = function()
		if not NavMeshNG.NavGen or not NavMeshNG.NavGen.AreaAttributes then
			NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		end

		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "the engine's bits",
			func = function()
				expect(NG.ATTR).to.exist()
				expect(NG.ATTR.PRECISE).to.equal(4)
				expect(NG.ATTR.NO_JUMP).to.equal(8)
				expect(NG.ATTR.STAIRS).to.equal(4096)
				expect(NG.ATTR.CLIFF).to.equal(32768)
			end
		},
		{
			name = "StairsProfile: steps of 8 u every 12 u are stairs, a ramp of the same rise is not, a jump over the step height is not",
			func = function()
				local stairs, ramp, wall = {}, {}, {}

				for i = 0, 40 do
					local x = i * 2
					stairs[#stairs + 1] = math.floor(x / 12) * 8
					ramp[#ramp + 1] = x * 0.6
					wall[#wall + 1] = x < 40 and 0 or 30
				end

				expect(NG.StairsProfile(stairs, 18, 3)).to.equal("yes")
				expect(NG.StairsProfile(ramp, 18, 3)).to.equal("no")
				expect(NG.StairsProfile(wall, 18, 3)).to.equal("no")
				expect(NG.StairsProfile({0, 0, 4, 4, 8}, 18, 3)).to.equal("maybe") -- a rise under the step: no verdict
				expect(NG.StairsProfile({0, 0, nil, 4}, 18, 3)).to.equal("no") -- a hole
			end
		},
		{
			name = "AreaAttributes: a flight of stairs gets STAIRS, a ramp and a flat floor do not",
			func = function()
				local stairsW = world(function(x) return math.max(0, math.min(96, math.floor(x / 12) * 8)) end)
				local rampW = world(function(x) return math.max(0, math.min(96, x * 0.6)) end)
				local a = {x0 = 0, y0 = 0, x1 = 156, y1 = 52, zNW = 0, zNE = 96, zSE = 96, zSW = 0}
				local m = NG.AreaAttributes(stairsW, a, {})
				expect(bit.band(m, NG.ATTR.STAIRS)).to.equal(NG.ATTR.STAIRS)
				expect(bit.band(NG.AreaAttributes(rampW, a, {}), NG.ATTR.STAIRS)).to.equal(0)
				local f = {x0 = 0, y0 = 0, x1 = 100, y1 = 100, zNW = 0, zNE = 0, zSE = 0, zSW = 0}
				expect(NG.AreaAttributes(world(flat), f, {})).to.equal(0)

				-- a side of the area hangs past the side of the steps (d1_trainstation_03, 2026-12-29): stairs still; not when only one line of three has steps
				local function beside(from) return world(function(x, y) return y < from and math.max(0, math.min(96, math.floor(x / 12) * 8)) or 0 end) end
				expect(bit.band(NG.AreaAttributes(beside(45), a, {}), NG.ATTR.STAIRS)).to.equal(NG.ATTR.STAIRS)
				expect(bit.band(NG.AreaAttributes(beside(20), a, {}), NG.ATTR.STAIRS)).to.equal(0)
			end
		},
		{
			name = "BUG: a smooth slope with a rim is no STAIRS: the steps must make at least half of the climb (gm_white_forest_valley: the roof at -4088 -4289 326, the railway at -6200 275 -210)",
			func = function()
				-- the roof: a beam of 3 u, 94 u of sheet metal at 1.1 u for 2 u, the ridge of 6 u and the start of the other side
				local function roof(x) return x < 6 and 201 or x < 10 and 204 or x < 180 and 203.6 + (x - 10) * 0.553 or x < 188 and 303.6 + (x - 180) * 0.553 or 308 - (x - 188) * 0.553 end
				-- the railway: sleepers and rails up and down again on a slope of 39 u
				local function rails(x) return x * 0.186 + (x >= 60 and x < 110 and 8 or 0) + ((x >= 70 and x < 74 or x >= 96 and x < 100) and 5 or 0) end
				local function marked(f, x1)
					local a = {x0 = 0, y0 = 0, x1 = x1, y1 = 104, zNW = f(1), zNE = f(x1 - 1), zSE = f(x1 - 1), zSW = f(1)}

					return bit.band(NG.AreaAttributes(world(f), a, {}), NG.ATTR.STAIRS) ~= 0
				end

				expect(marked(roof, 198)).to.beFalse()
				expect(marked(function(x) return roof(198 - x) end, 198)).to.beFalse() -- the other side, down
				expect(marked(rails, 210)).to.beFalse()
				-- worn steps: 6 u of riser, 4 u of slope on each tread, up and down
				local function worn(x) return math.floor(x / 14) * 6 + x * 4 / 14 end
				expect(marked(worn, 140)).to.beTrue()
				expect(marked(function(x) return worn(140 - x) end, 140)).to.beTrue()
				-- the same with more slope than steps
				expect(marked(function(x) return math.floor(x / 14) * 4 + x * 6 / 14 end, 140)).to.beFalse()
			end
		},
		{
			name = "AreaAttributes: an edge over a 400 u drop is CLIFF; behind a wall, or over a 100 u drop, it is not",
			func = function()
				local roof = function(x) return x <= 130 and 0 or -400 end
				local a = {x0 = 0, y0 = 0, x1 = 104, y1 = 104, zNW = 0, zNE = 0, zSE = 0, zSW = 0}
				expect(bit.band(NG.AreaAttributes(world(roof), a, {}), NG.ATTR.CLIFF)).to.equal(NG.ATTR.CLIFF)
				local walled = world(roof, {{110, -50, 130, 160, -10, 200}})
				expect(bit.band(NG.AreaAttributes(walled, a, {}), NG.ATTR.CLIFF)).to.equal(0)
				local ledge = world(function(x) return x <= 130 and 0 or -100 end)
				expect(bit.band(NG.AreaAttributes(ledge, a, {}), NG.ATTR.CLIFF)).to.equal(0)
				local void = world(function(x) return x <= 130 and 0 or nil end) -- nothing below at all: a pit of the map
				expect(bit.band(NG.AreaAttributes(void, a, {}), NG.ATTR.CLIFF)).to.equal(NG.ATTR.CLIFF)
			end
		},
		{
			name = "BUG: behind a railing no body falls: not CLIFF, although a line at the knee passes under its bar (gm_late, -194 388 288); with a gap a body passes, or over a low kerb, it is",
			func = function()
				local roof = function(x) return x <= 130 and 0 or -400 end
				local a = {x0 = 0, y0 = 0, x1 = 104, y1 = 104, zNW = 0, zNE = 0, zSE = 0, zSW = 0}
				local function cliff(walls) return bit.band(NG.AreaAttributes(world(roof, walls), a, {}), NG.ATTR.CLIFF) ~= 0 end

				expect(cliff({{118, -100, 121, 200, 24, 38}})).to.beFalse()
				expect(cliff({{118, -100, 121, 20, 24, 38}, {118, 84, 121, 200, 24, 38}})).to.beTrue()
				expect(cliff({{118, -100, 121, 200, -10, 10}})).to.beTrue()
				-- a little floor more, then the railing: it stops the body before it is over the drop (gm_late, -4 392 192)
				expect(cliff({{140, -100, 143, 200, 24, 38}})).to.beFalse()
				-- a shaft with a wall behind it: a body falls between the two
				local shaft = world(function(x) return x <= 110 and 0 or -400 end, {{144, -100, 160, 200, -500, 200}})
				expect(bit.band(NG.AreaAttributes(shaft, a, {}), NG.ATTR.CLIFF)).to.equal(NG.ATTR.CLIFF)
				-- a gap narrower than the body between the end of the floor and the railing: it stays on the rim (gm_late, -4 392 192)
				local slit = world(function(x) return x <= 118 and 0 or -400 end, {{-200, -200, 118, 300, -10, 0}, {140, -100, 143, 200, 24, 38}})
				expect(bit.band(NG.AreaAttributes(slit, a, {}), NG.ATTR.CLIFF)).to.equal(0)
				-- the same rim with nothing behind it
				local rim = world(function(x) return x <= 124 and 0 or -400 end, {{-200, -200, 124, 300, -10, 0}})
				expect(bit.band(NG.AreaAttributes(rim, a, {}), NG.ATTR.CLIFF)).to.equal(NG.ATTR.CLIFF)
				-- a wall along the side of the area, which the body standing 6 u from the corner would touch, hides no drop
				expect(cliff({{-100, 116, 300, 140, -400, 200}, {-100, -36, 300, -12, -400, 200}})).to.beTrue()
			end
		},
		{
			name = "NAVSPEED2: the cliff test asks `below` first and `clear` only on a drop: same CLIFF bit as the old order on 300 worlds, no `clear` call over a floor",
			func = function()
				-- the OLD order (clear, then below), kept here as the reference the new code must equal
				local function oldCliffAt(W, x, y, z, ox, oy)
					if W.clear and not W.clear(x, y, z + 12, ox, oy, z + 12) then return false end

					local below, why = W.below(ox, oy, z + 12)

					if below == nil then return why == "none" end

					return z - below >= NG.CLIFF_DROP
				end

				local function oldIsCliff(W, a)
					local dx, dy = a.x1 - a.x0, a.y1 - a.y0
					local out = NG.CLIFF_OUT
					local edges = {{a.x0, a.y0, a.x1, a.y0, 0, -1}, {a.x1, a.y0, a.x1, a.y1, 1, 0}, {a.x0, a.y1, a.x1, a.y1, 0, 1}, {a.x0, a.y0, a.x0, a.y1, -1, 0}}

					for _, e in ipairs(edges) do
						local len = (e[5] == 0) and dx or dy
						local n = math.max(2, math.ceil(len / 26))

						for i = 0, n do
							local t = i / n
							local x, y = e[1] + (e[3] - e[1]) * t, e[2] + (e[4] - e[2]) * t

							if e[5] == 0 then x = math.Clamp(x, a.x0 + 6, a.x1 - 6) else y = math.Clamp(y, a.y0 + 6, a.y1 - 6) end

							local z = NG.SurfaceZ(a.x0, a.y0, a.x1, a.y1, a.zNW, a.zNE, a.zSE, a.zSW, x, y)

							if oldCliffAt(W, x - e[5] * 4, y - e[6] * 4, z, x + e[5] * out, y + e[6] * out) then return true end
						end
					end

					return false
				end

				local function counting(W)
					local C = {below = 0, clear = 0}
					local b, c = W.below, W.clear

					W.below = function(...) C.below = C.below + 1 return b(...) end
					W.clear = function(...) C.clear = C.clear + 1 return c(...) end

					return W, C
				end

				-- a deterministic pseudo-random generator (no engine random: the table of cases never changes)
				local seed = 12345
				local function rnd(n)
					seed = (seed * 1103515245 + 12345) % 2147483648

					return math.floor(seed / 65536) % n
				end

				local cliffs, nocliffs, slits, drops = 0, 0, 0, {-50, -150, -299, -300, -301, -400, -2000}

				for case = 1, 300 do
					local edgeX = 60 + rnd(120) -- where the floor ends (east side)
					local drop = drops[1 + rnd(#drops)]
					local kind = rnd(4) -- 0 drop to a floor, 1 void, 2 drop behind a wall, 3 a wall that is solid at the start point
					local wallAt = 100 + rnd(60)
					local floorAt = function(x, y)
						if x <= edgeX then return 0 end
						if kind == 1 then return nil end

						return drop
					end
					local walls = {}

					if kind == 2 then walls[1] = {wallAt - 10, -50, wallAt, 200, -10, 200} end
					if kind == 3 then walls[1] = {edgeX, -50, edgeX + 40, 200, -400, 400} end

					local a = {x0 = 0, y0 = 0, x1 = 78 + rnd(40), y1 = 52 + rnd(60), zNW = 0, zNE = 0, zSE = 0, zSW = 0}
					local W1 = counting(world(floorAt, walls))
					local W2 = counting(world(floorAt, walls))
					local old = oldIsCliff(W2, a)
					local new = bit.band(NG.AreaAttributes(W1, a, {}), NG.ATTR.CLIFF) ~= 0

					-- the body (2026-12-30) takes off a cliff in one case only: a gap narrower than itself before a wall; it never adds one
					local narrow = kind == 2 and wallAt - 10 - edgeX < 26

					if narrow then slits = slits + (old ~= new and 1 or 0) else expect(new).to.equal(old) end

					expect(new and not old).to.beFalse()
					-- without a body, the same bit everywhere
					W1.fits, W1.sweep = nil, nil
					expect(bit.band(NG.AreaAttributes(W1, a, {}), NG.ATTR.CLIFF) ~= 0).to.equal(old)

					if old then cliffs = cliffs + 1 else nocliffs = nocliffs + 1 end
				end

				-- both outcomes really occur in the table (a table of one answer proves nothing)
				expect(cliffs > 20).to.equal(true)
				expect(nocliffs > 20).to.equal(true)
				expect(slits > 0).to.equal(true)

				-- a flat world whose floor never ends: `below` finds floor everywhere, so `clear` must never be asked
				local flatW, C = counting(world(function() return 0 end))
				local a = {x0 = 0, y0 = 0, x1 = 104, y1 = 104, zNW = 0, zNE = 0, zSE = 0, zSW = 0}
				expect(NG.AreaAttributes(flatW, a, {})).to.equal(0)
				expect(C.below > 0).to.equal(true)
				expect(C.clear).to.equal(0)

				-- a real drop is asked for `clear` (the wall test still runs there)
				local pit, C2 = counting(world(function(x) return x <= 130 and 0 or -400 end))
				expect(bit.band(NG.AreaAttributes(pit, a, {}), NG.ATTR.CLIFF)).to.equal(NG.ATTR.CLIFF)
				expect(C2.clear > 0).to.equal(true)
			end
		},
		{
			name = "BUG: a flat area that passes a little under a rounded top (a container, d1_canals_12) is not NO_JUMP: the height is measured from the floor, not from inside the thing",
			func = function()
				local a = {x0 = 0, y0 = 0, x1 = 100, y1 = 100, zNW = 0, zNE = 0, zSE = 0, zSW = 0}

				local function rounded(ceiling)
					local W = world(function() return 6 end, nil, ceiling and function() return ceiling end)
					local real = W.headroom
					W.headroom = function(x, y, z, up) return z < 6 and 0 or real(x, y, z, up) end -- the engine: starts in a solid

					return W
				end

				expect(bit.band(NG.AreaAttributes(rounded(), a, {}), NG.ATTR.NO_JUMP)).to.equal(0)
				expect(bit.band(NG.AreaAttributes(rounded(86), a, {}), NG.ATTR.NO_JUMP)).to.equal(NG.ATTR.NO_JUMP)
			end
		},
		{
			name = "BUG: a flat area whose middle lies on the foot of a slope too steep to be a floor (the canal bank of d1_canals_12, 1066 x 13 u under the open sky) is not NO_JUMP: the height is measured from the slope, not from inside it",
			func = function()
				local a = {x0 = 0, y0 = 0, x1 = 100, y1 = 13, zNW = 0, zNE = 0, zSE = 0, zSW = 0}

				local function bank(ceiling, height)
					local W = world(function() return height or 3 end, nil, ceiling and function() return ceiling end)
					local real = W.headroom
					W.floor = function() return nil end -- too steep
					W.below = function(x, y, z) return height or 3, false end
					W.headroom = function(x, y, z, up) return z < (height or 3) and 0 or real(x, y, z, up) end

					return W
				end

				expect(bit.band(NG.AreaAttributes(bank(), a, {}), NG.ATTR.NO_JUMP)).to.equal(0)
				expect(bit.band(NG.AreaAttributes(bank(83), a, {}), NG.ATTR.NO_JUMP)).to.equal(NG.ATTR.NO_JUMP)
				-- nothing near under the area: its own height counts, not the one of a floor far below
				expect(bit.band(NG.AreaAttributes(bank(80, -100), a, {}), NG.ATTR.NO_JUMP)).to.equal(NG.ATTR.NO_JUMP)
			end
		},
		{
			name = "AreaAttributes: a ceiling 80 u above the floor is NO_JUMP, one at 120 u is not; a.precise gives PRECISE",
			func = function()
				local a = {x0 = 0, y0 = 0, x1 = 52, y1 = 52, zNW = 0, zNE = 0, zSE = 0, zSW = 0}
				expect(bit.band(NG.AreaAttributes(world(flat, nil, function() return 80 end), a, {}), NG.ATTR.NO_JUMP)).to.equal(NG.ATTR.NO_JUMP)
				expect(bit.band(NG.AreaAttributes(world(flat, nil, function() return 120 end), a, {}), NG.ATTR.NO_JUMP)).to.equal(0)
				a.precise = true
				expect(bit.band(NG.AreaAttributes(world(flat), a, {}), NG.ATTR.PRECISE)).to.equal(NG.ATTR.PRECISE)
			end
		},
		{
			name = "O3 coarse grid on stairs (the lead's find, gm_construct (-5650,-2930,206)): a stair rising 12 u every 13 u is walked from cell to cell at 26 u (24 u a cell, over the step), a wall of 24 u is not",
			func = function()
				-- a stair along x from 0 to 260, 52 u wide; a 26 u cell rises 24 u: one cell move is two steps of 12
				local stair = function(x, y)
					if x < 0 or x > 260 or y < 0 or y > 52 then return nil end
					return math.floor(x / 13) * 12
				end
				local G = NG.Sample(world(stair), {{26, 26, 24}}, {cell = 26})
				local maxX = 0

				for c = 1, G.count do
					if G.ix[c] * 26 > maxX then maxX = G.ix[c] * 26 end
				end

				expect(maxX).to.beGreaterThan(200) -- the flood climbed the stair
				-- the same rise in ONE riser (a ledge 24 u high in the middle of a cell move) is not a stair
				local ledge = function(x, y)
					if x < 0 or x > 260 or y < 0 or y > 52 then return nil end
					return x < 117 and 0 or 24
				end
				local G2 = NG.Sample(world(ledge), {{26, 26, 0}}, {cell = 26})
				local maxX2 = 0

				for c = 1, G2.count do
					if G2.ix[c] * 26 > maxX2 then maxX2 = G2.ix[c] * 26 end
				end

				expect(maxX2 < 117).to.beTrue()
				-- the fine grid is unchanged: a move over the step height is refused there as before (13 u cells: 12 u a cell on the stair, walked)
				local G3 = NG.Sample(world(stair), {{26, 26, 24}}, {cell = 13})
				expect(G3.count).to.beGreaterThan(50)
			end
		},
		{
			name = "PreciseRect: a corridor 52 u wide between two walls is precise, the room it opens into is not",
			func = function()
				-- a room 0..260 x 0..260 and a corridor 260..520 along x, free between y 0 and 52 (the body centres fit at y 13, 26 and 39: three cells)
				local walls = {
					{-20, -20, 0, 280, -10, 200}, {-20, -20, 540, 0, -10, 200}, {-20, 260, 260, 280, -10, 200},
					{260, 52, 540, 280, -10, 200}, {520, -20, 540, 280, -10, 200}
				}
				local W = world(flat, walls)
				local G = NG.Sample(W, {{130, 130, 0}}, {})
				local R = NG.Rectangles(G, {decomp = "best"})
				local function rectAt(x, y)
					local c = NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), 0)

					return c and R.id[c]
				end
				local corridor, room = rectAt(442, 26), rectAt(130, 130)

				expect(corridor).to.exist()
				expect(room).to.exist()
				expect(corridor).notTo.equal(room)
				expect(NG.PreciseRect(G, R, corridor)).to.beTrue()
				expect(NG.PreciseRect(G, R, room)).to.beFalse()
			end
		}
	}
})
