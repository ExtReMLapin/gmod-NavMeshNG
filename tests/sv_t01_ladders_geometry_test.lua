-- T01 LADDERS, the edge cases (2026-12-22): what NL.Find (lua/navmeshng/navgen/sv_navladder.lua) makes of a ladder with nothing to stand on at one end, with water at its foot, inclined, in a shaft or in a
-- corner, of two ladders side by side or on the two faces of a wall. GLuaTest format, server realm, one frame. Made-up worlds (the seam of NG.TraceWorld), except the entities, which are real
-- func_useableladder. sv_navladder_test.lua has the plain cases, sv_t01_ladders_bsp_test.lua the reading of the .bsp, sv_t01_ladders_engine_test.lua the nav ladders on real areas,
-- tests/jobs/t01_ladders_*_job.lua the real maps and the path search.

local NL, NP
local HALF, STEP = 13, 18
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- solid boxes {x0, y0, x1, y1, z0, z1} on a ground at height 0 (or opt.ground(x, y) -> height, nil = a hole): their tops are floors too
local function world(solids, opt)
	local W = {}
	local ground = opt and opt.ground or function() return 0 end

	local function hull(x, y, z, top)
		local g = ground(x, y)

		if g and g > z + STEP then return false end

		for _, b in ipairs(solids) do
			if b[6] > z + STEP and b[5] < z + top and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	local function sweep(top, ax, ay, az, bx, by, bz)
		for i = 0, 40 do
			local t = i / 40

			if not hull(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t, top) then return false end
		end

		return true
	end

	function W.below(x, y, zFrom)
		local best = ground(x, y)

		if best and best > zFrom then return nil, "solid" end

		for _, b in ipairs(solids) do
			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] then
				if b[5] < zFrom and zFrom < b[6] then return nil, "solid" end
				if b[6] <= zFrom and (best == nil or b[6] > best) then best = b[6] end
			end
		end

		if best == nil then return nil, "none" end

		return best, true
	end

	function W.floor(x, y, zHint)
		local z = W.below(x, y, zHint + 20)

		return z and z >= zHint - 64 and z or nil
	end

	function W.fits(x, y, z) return hull(x, y, z, 72) end
	function W.fitsLow(x, y, z) return hull(x, y, z, 45) end
	function W.sweep(...) return sweep(72, ...) end
	function W.sweepLow(...) return sweep(45, ...) end
	W.deep = opt and opt.deep or nil

	return W
end

-- the lines NL.FromEntity looks for a wall with, in the same made-up world
local function traceIn(solids)
	return function(t)
		local d = t.endpos - t.start

		for i = 0, 160 do
			local p = t.start + d * (i / 160)

			for _, b in ipairs(solids) do
				if p.x > b[1] and p.x < b[3] and p.y > b[2] and p.y < b[4] and p.z > b[5] and p.z < b[6] then
					return {Hit = true, StartSolid = i == 0, Fraction = i / 160, HitPos = p}
				end
			end
		end

		return {Hit = false, StartSolid = false, Fraction = 1, HitPos = t.endpos}
	end
end

-- a real func_useableladder: its line goes from `a` to `b`
local function ladderEntity(a, b)
	local e = ents.Create("func_useableladder")
	undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
	e:SetKeyValue("point0", string.format("%f %f %f", a[1], a[2], a[3]))
	e:SetKeyValue("point1", string.format("%f %f %f", b[1], b[2], b[3]))
	e:SetKeyValue("origin", string.format("%f %f %f", (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2))
	e:Spawn()

	return e
end

local function find(W, opt)
	opt.entities, opt.boxes, opt.dismounts = opt.entities or {}, opt.boxes or {}, opt.dismounts or {}

	return NL.Find(W, opt)
end

local function near(a, b, tol) return math.abs(a - b) <= (tol or 0.01) end

-- a building 200 u high east of x = 250, the ladder brush on its west face, and an entity ladder at the same place
local BUILDING = {250, 0, 600, 600, 0, 200}
local BRUSH = {246, 274, 0, 250, 306, 200}

local function entity(t)
	return {kind = "entity", x = t.x, y = t.y, sx = t.sx or t.x + t.nx * 18, sy = t.sy or t.y + t.ny * 18, nx = t.nx, ny = t.ny, z0 = t.z0 or 0, z1 = t.z1 or 200, width = 24}
end

return ({
	groupName = "NavMeshNG ladders, edge cases of the geometry (T01, server)",
	beforeAll = function()
		NL, NP = NavMeshNG.Require("NavLadder"), NavMeshNG.NavPrep
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "no floor at the foot (a pit under the ladder): not a ladder, for a brush and for an entity, and the reason names the foot",
			func = function()
				local pit = {ground = function(x) return x < 240 and -400 or 0 end}
				local _, st = find(world({BUILDING}, pit), {boxes = {BRUSH}})
				expect(st.usable).to.equal(0)
				expect(st.why[1]).to.contain("no floor at the foot")

				_, st = find(world({BUILDING}, pit), {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}})
				expect(st.usable).to.equal(0)
				expect(st.refused).to.equal(1)
				expect(st.why[1]).to.contain("no floor at the foot")

				-- bottomless
				_, st = find(world({BUILDING}, {ground = function(x) return x >= 240 and 0 or nil end}), {boxes = {BRUSH}})
				expect(st.usable).to.equal(0)
			end
		},
		{
			name = "the foot is a jump under the end of the ladder at most: 64 u is one, from 65 u on one only goes down the ladder, and past 200 u it is none",
			func = function()
				local function usable(depth)
					local list = find(world({BUILDING}, {ground = function(x) return x < 240 and -depth or 0 end}), {boxes = {BRUSH}})

					return not list[1] and "none" or list[1].drop and "down" or "both"
				end

				expect(usable(64)).to.equal("both")
				expect(usable(65)).to.equal("down")
				expect(usable(200)).to.equal("down")
				expect(usable(201)).to.equal("none")
			end
		},
		{
			name = "no floor at the top (a chimney the ladder ends against): not a ladder, and the reason names the top, not the foot",
			func = function()
				-- the wall goes on 400 u over the end of the ladder
				local _, st = find(world({{250, 0, 600, 600, 0, 600}}), {boxes = {BRUSH}, entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}})
				expect(st.usable).to.equal(0)
				expect(st.refused).to.equal(2)
				expect(st.why[1]).to.contain("no floor at the top")
				expect(st.why[2]).to.contain("no floor at the top")
			end
		},
		{
			name = "a slab closes the way up over a ladder brush: no room to climb, no ladder; with a hole a body wide in the slab there is one",
			func = function()
				local slab = {150, 0, 250, 600, 120, 136}
				local _, st = find(world({BUILDING, slab}), {boxes = {BRUSH}})
				expect(st.usable).to.equal(0)
				expect(st.why[1]).to.contain("no room to climb")

				local open = world({BUILDING, {150, 0, 250, 270, 120, 136}, {150, 310, 250, 600, 120, 136}, {150, 270, 210, 310, 120, 136}})
				expect(#find(open, {boxes = {BRUSH}})).to.equal(1)
			end
		},
		{
			name = "a ladder in a closed shaft 64 u wide (walls on its four sides, the only way out is the floor at the top beside the hole): the climber's side is the inside of the shaft, both ends are in or at it",
			func = function()
				-- the shaft: x 186..250, y 258..322, from 0 to 300; a room over it from 300 up
				local W = world({{250, 0, 600, 600, 0, 300}, {0, 0, 186, 600, 0, 300}, {186, 0, 250, 258, 0, 300}, {186, 322, 250, 600, 0, 300}})
				local list = find(W, {boxes = {{246, 274, 0, 250, 306, 300}}})
				expect(#list).to.equal(1)

				local l = list[1]
				expect(l.nx).to.equal(-1)
				expect(l.bottom[1] > 186 and l.bottom[1] < 250 and l.bottom[3] == 0).to.beTrue()
				expect(l.top[3]).to.equal(300)
			end
		},
		{
			name = "a func_useableladder in a corner (its line nearer to the side wall than to the wall it hangs on): the ladder faces away from the wall its landing is behind",
			func = function()
				-- the wall it hangs on is x = 250 (the roof is behind it, 200 u); the side wall y = 300 goes up to 600
				local solids = {{250, 0, 600, 300, 0, 200}, {0, 300, 600, 600, 0, 600}}
				stub(util, "TraceLine", traceIn(solids))

				-- 24 u from the wall it hangs on, 16 u from the side wall
				local e = ladderEntity({226, 284, 200}, {226, 284, 0})
				local list = find(world(solids), {entities = {NL.FromEntity(e)}, dismounts = {{270, 280, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
				expect(list[1].nx).to.equal(-1)
				expect(list[1].ny).to.equal(0)
			end
		},
		{
			name = "an inclined func_useableladder (gm_fork: its top is 242 u beside its bottom; rp_littletown 23 u, gm_boreas 19 u): the foot is on the floor under the LOWER end of its line, the landing at the upper one",
			func = function()
				-- a bank that rises 400 u over 160 u, in steps of 10 u; the line runs 20 u in front of it
				local solids = {}

				for z = 0, 390, 10 do solids[#solids + 1] = {-300, -300, 140 - (z + 10) * 0.4, 300, z, z + 10} end

				stub(util, "TraceLine", traceIn(solids))

				local e = ladderEntity({0, 0, 400}, {160, 0, 0})
				local list, st = find(world(solids), {entities = {NL.FromEntity(e)}, dismounts = {{-60, 0, 400}}})
				expect(st.why[1] or "none refused").to.equal("none refused")
				expect(#list).to.equal(1)
				expect(near(list[1].bottom[1], 160, 40)).to.beTrue()
				expect(near(list[1].bottom[3], 0, 1)).to.beTrue()
				expect(near(list[1].top[3], 400, 1)).to.beTrue()
			end
		},
		{
			name = "a func_useableladder with its ends given top first or bottom first is the same ladder",
			func = function()
				local solids = {BUILDING}
				stub(util, "TraceLine", traceIn(solids))

				local a = NL.FromEntity(ladderEntity({232, 290, 200}, {232, 290, 4}))
				local b = NL.FromEntity(ladderEntity({232, 290, 4}, {232, 290, 200}))

				for _, c in ipairs({a, b}) do
					expect(near(c.z0, 4)).to.beTrue()
					expect(near(c.z1, 200)).to.beTrue()
					expect(c.nx).to.equal(-1)
					expect(near(c.x, 250, 1)).to.beTrue() -- the wall, not the line
				end
			end
		},
		{
			name = "a dismount that is under a roof too low, or in a wall, is passed over for the next one; one 100 u away or more is of another ladder",
			func = function()
				-- a block on the roof where the nearest dismount is
				local W = world({BUILDING, {285, 240, 330, 340, 200, 400}})
				local e = entity({x = 250, y = 290, nx = -1, ny = 0})
				local list = find(W, {entities = {e}, dismounts = {{290, 290, 200}, {262, 230, 200}, {400, 290, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[1]).to.equal(262)
				expect(list[1].top[2]).to.equal(230)

				-- the far one alone is not used: the floor behind the wall is found by itself
				list = find(world({BUILDING}), {entities = {e}, dismounts = {{400, 290, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[1] < 300).to.beTrue()
			end
		},
		{
			name = "the dismount of the map is where the game lets the climber off: one whose CENTRE is a few units past the edge of a small ledge a body rests on (d3_c17_08 at 944 503 666, d1_canals_07, gm_blighthouse_pr) is a landing",
			func = function()
				-- the wall goes on up; the ledge is beside the climber and behind him, on no line the other searches look along
				local W = world({{250, 0, 600, 600, 0, 600}, {180, 215, 215, 255, 184, 200}})
				local list = find(W, {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}, dismounts = {{198, 262, 204}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
			end
		},
		{
			name = "a dismount 26 u over the upper end of the line (gm_adit, 4123 -3624 8, dismount at 34) or 63 u under it (ep2_outland_11a, -669 -9378 -1148, floor at -1211) is a landing: the floor is looked for at the dismount",
			func = function()
				for _, roof in ipairs({226, 137}) do
					local list = find(world({{250, 0, 600, 600, 0, roof}}), {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}, dismounts = {{280, 290, roof}}})
					expect(#list).to.equal(1)
					expect(list[1].top[3]).to.equal(roof)
				end
			end
		},
		{
			name = "a dismount behind a rail no body crosses (gm_adit, 4123 -3624 8: the ladder's own model) is a landing: the game moves the player there without collision; without a dismount that floor is not one",
			func = function()
				local W = world({BUILDING, {250, 0, 256, 600, 200, 300}})
				local e = entity({x = 250, y = 290, nx = -1, ny = 0})
				local list = find(W, {entities = {e}, dismounts = {{290, 290, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[1]).to.equal(290)
				expect(list[1].top[3]).to.equal(200)
				expect(#find(W, {entities = {e}})).to.equal(0)
			end
		},
		{
			name = "of two dismounts the one at the height of the upper end is the top, not the one part of the way up, though that one is nearer",
			func = function()
				-- a wall with a niche 63 u under the roof, on the line of the ladder; the roof's dismount is farther
				local W = world({{250, 0, 600, 600, 0, 137}, {290, 0, 600, 600, 137, 200}})
				local list = find(W, {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}, dismounts = {{270, 290, 137}, {310, 290, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
			end
		},
		{
			name = "a dismount whose centre is over a ledge 63 u lower, but where the body rests on the rim beside it: the ladder ends at the rim's height, not on the ledge (gm_fork, -14848 9312: -10080 instead of -10039)",
			func = function()
				local W = world({{250, 0, 281, 600, 0, 137}, {281, 0, 600, 600, 0, 200}})
				local list = find(W, {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}, dismounts = {{266, 290, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
			end
		},
		{
			name = "a func_useableladder that stands free, 78 u before the nearest wall (d3_c17_08, 910 -136 624), with its ladder brush: one ladder, at its line and not at that wall",
			func = function()
				-- the ladder goes up to a balcony that comes out of the wall
				local solids = {{250, 0, 600, 600, 0, 200}, {192, 0, 250, 600, 184, 200}}
				stub(util, "TraceLine", traceIn(solids))

				local list = find(world(solids), {entities = {NL.FromEntity(ladderEntity({172, 290, 200}, {172, 290, 0}))}, boxes = {{186, 274, 0, 190, 306, 200}}, dismounts = {{220, 290, 200}}})
				expect(#list).to.equal(1)
				expect(math.abs(list[1].x - 172) <= 48).to.beTrue()
			end
		},
		{
			name = "a func_useableladder that stands free faces away from its landing, not from the wall 78 u beside it (d3_c17_08, 910 -136 624: it faced +x, its landing is at +y)",
			func = function()
				-- the wall is at x = 250; the balcony is at +y of the line, 184 to 200
				local solids = {{250, 0, 600, 600, 0, 400}, {100, 310, 250, 600, 184, 200}}
				stub(util, "TraceLine", traceIn(solids))

				local list = find(world(solids), {entities = {NL.FromEntity(ladderEntity({172, 290, 200}, {172, 290, 0}))}, dismounts = {{172, 330, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].nx).to.equal(0)
				expect(list[1].ny).to.equal(-1)
				expect(near(list[1].x, 172)).to.beTrue()
				expect(near(list[1].y, 308)).to.beTrue()
			end
		},
		{
			name = "a wall that comes forward at its lower part (a plinth, or a wall that leans: d1_canals_07 at 7395 2084): no height of the ladder given to the engine is in the wall (it cuts the nav ladder there: 3 u were left of 143)",
			func = function()
				local solids = {{250, 0, 600, 600, 0, 200}, {240, 0, 250, 600, 0, 60}}
				stub(util, "TraceLine", traceIn(solids))

				local list = find(world(solids), {entities = {NL.FromEntity(ladderEntity({220, 290, 200}, {220, 290, 0}))}, dismounts = {{280, 290, 200}}})
				expect(#list).to.equal(1)

				local l, inside = list[1], 0

				for z = l.bottom[3] + 2, l.top[3] - 2, 4 do
					for _, b in ipairs(solids) do
						if l.x > b[1] and l.x < b[3] and l.y > b[2] and l.y < b[4] and z > b[5] and z < b[6] then inside = inside + 1 end
					end
				end

				expect(inside).to.equal(0)
			end
		},
		{
			name = "two ladders side by side on one wall, 64 u apart: two ladders, each with its own foot and its own landing",
			func = function()
				local list, st = find(world({BUILDING}), {boxes = {BRUSH, {246, 338, 0, 250, 370, 200}}})
				expect(#list).to.equal(2)
				expect(st.same).to.equal(0)
				expect(list[1].bottom[2]).to.equal(290)
				expect(list[2].bottom[2]).to.equal(354)
				expect(list[1].top[2]).to.equal(290)
				expect(list[2].top[2]).to.equal(354)
			end
		},
		{
			name = "two ladder brushes 40 u apart with a partition wall between them (two rooms): two ladders, the second is the only way up from its room",
			func = function()
				local W = world({BUILDING, {0, 308, 250, 312, 0, 200}})
				local list = find(W, {boxes = {BRUSH, {246, 314, 0, 250, 346, 200}}})
				expect(#list).to.equal(2)
			end
		},
		{
			name = "an entity ladder on one face of a wall 32 u thick and a ladder brush on the other face: two ladders (up one side, down the other)",
			func = function()
				local W = world({{250, 0, 282, 600, 0, 200}})
				local list, st = find(W, {entities = {entity({x = 250, y = 290, nx = -1, ny = 0})}, boxes = {{282, 274, 0, 286, 306, 200}}})
				expect(st.brushes).to.equal(1)
				expect(#list).to.equal(2)
				expect(list[1].bottom[1] < 250).to.beTrue()
				expect(list[2].bottom[1] > 282).to.beTrue()
			end
		},
		{
			name = "two ladders one over the other on the same wall, with a landing between them, are two (ep2_outland_11a: 256 u each, one shaft)",
			func = function()
				local W = world({{250, 0, 600, 600, 0, 200}, {290, 0, 600, 600, 200, 400}})
				local list = find(W, {boxes = {BRUSH, {286, 274, 200, 290, 306, 400}}})
				expect(#list).to.equal(2)
				expect(list[1].top[3]).to.equal(200)
				expect(list[2].bottom[3]).to.equal(200)
				expect(list[2].top[3]).to.equal(400)
			end
		},
		{
			name = "PlanMesh, deep water at the foot: nothing under the water is in the mesh, the ladder joins nothing there and is counted as missing; in shallow water it is a ladder like another",
			func = function()
				local border = {{-20, -20, 0, 540, 0, 400}, {520, -20, 540, 540, 0, 400}, {-20, -20, 540, 0, 0, 400}, {-20, 520, 540, 540, 0, 400}, {250, 0, 520, 520, 0, 200}}

				local function plan(deep)
					local W = world(border, {deep = deep})
					local list = find(W, {boxes = {{246, 244, 0, 250, 276, 200}}})
					expect(#list).to.equal(1)

					local p, why = NP.PlanMesh(W, {spawns = {{400, 260, 200}}, ladders = list}, {cell = 26, water = true})
					expect(why).to.beNil()

					local low, high = 0, 0

					for i = 1, p.R.count do
						if p.keep[i] then
							if p.R.z[i] < 100 then low = low + 1 else high = high + 1 end
						end
					end

					return p.stats.ladders, low, high
				end

				-- the ground west of the building is a basin of deep water
				local st, low, high = plan(function(x, y, z) return x < 250 and z < 100 end)
				expect(high > 0).to.beTrue()
				expect(low).to.equal(0)
				expect(st.placed).to.equal(0)
				expect(st.missing).to.equal(1)

				st, low, high = plan(function() return false end)
				expect(high > 0).to.beTrue()
				expect(low > 0).to.beTrue()
				expect(st.placed).to.equal(1)
			end
		},
		{
			name = "a pool ladder that hangs in the water far over the bottom has no foot: no ladder",
			func = function()
				local W = world({}, {ground = function(x) return x < 250 and -300 or 0 end, deep = function(x, y, z) return z < -64 end})
				local _, st = find(W, {boxes = {{246, 274, -80, 250, 306, 0}}})
				expect(st.usable).to.equal(0)
				expect(st.why[1]).to.contain("no floor at the foot")
			end
		}
	}
})
