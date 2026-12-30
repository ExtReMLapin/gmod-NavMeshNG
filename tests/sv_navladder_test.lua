-- NAVLADDER (2026-12-22): the nav ladders (CNavLadder) of the map, made by this addon alone (lua/navmeshng/navgen/sv_navladder.lua): the func_useableladder entities and the ladder brushes of the BSP
-- (CONTENTS_LADDER). GLuaTest format, server realm, one frame. The geometry is tested on made-up worlds (the seam of sv_navgen_test.lua: floor, below, fits, sweep...), the engine part on a few areas made
-- high above the map and removed at the end. The real maps (ladders found, joined, climbed, still there after a reload) are in tests/jobs/navladder_job.lua.

local NL, NB, NG, NP
local HALF, STEP = 13, 18
local savedCvars, undo = {}, {}

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- solid boxes {x0, y0, x1, y1, z0, z1} on a ground at height 0: their tops are floors too
local function world(solids)
	local W = {}

	local function hull(x, y, z, top)
		for _, b in ipairs(solids) do
			if b[6] > z + STEP and b[5] < z + top and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
		end

		return true
	end

	local function sweep(top, ax, ay, az, bx, by, bz)
		for i = 0, 20 do
			local t = i / 20

			if not hull(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t, top) then return false end
		end

		return true
	end

	function W.below(x, y, zFrom)
		local best = zFrom >= 0 and 0 or nil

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

	return W
end

-- a building 200 u high east of x = 250, and the ladder brush on its west face
local BUILDING = {250, 0, 600, 600, 0, 200}
local BRUSH = {246, 274, 0, 250, 306, 200}

local function i32(v)
	if v < 0 then v = v + 4294967296 end

	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end

local function u16(v) if v < 0 then v = v + 65536 end return string.char(v % 256, math.floor(v / 256) % 256) end

local function f32(v)
	if v == 0 then return "\0\0\0\0" end

	local sign = 0

	if v < 0 then sign, v = 128, -v end

	local m, e = math.frexp(v)
	local exp = e + 126
	local mant = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(mant % 256, math.floor(mant / 256) % 256, (exp % 2) * 128 + math.floor(mant / 65536), sign + math.floor(exp / 2))
end

-- a BSP that holds only brushes: {box = {x0, y0, z0, x1, y1, z1}, contents}; returns read(offset, length)
-- b.more: planes {nx, ny, nz, d} beside the six of the box
local function brushBsp(brushes)
	local planes, sides, list, np = {}, {}, {}, 0

	for _, b in ipairs(brushes) do
		local first = np

		for _, p in ipairs(b.more or {}) do
			planes[#planes + 1] = f32(p[1]) .. f32(p[2]) .. f32(p[3]) .. f32(p[4]) .. i32(0)
			sides[#sides + 1] = u16(np) .. u16(0) .. u16(-1) .. u16(0)
			np = np + 1
		end

		for axis = 1, 3 do
			for s = -1, 1, 2 do
				local n = {0, 0, 0}
				n[axis] = s
				planes[#planes + 1] = f32(n[1]) .. f32(n[2]) .. f32(n[3]) .. f32(s == 1 and b.box[axis + 3] or -b.box[axis]) .. i32(0)
				sides[#sides + 1] = u16(np) .. u16(0) .. u16(-1) .. u16(0)
				np = np + 1
			end
		end

		list[#list + 1] = i32(first) .. i32(np - first) .. i32(b.contents)
	end

	local lumps = {[1] = table.concat(planes), [18] = table.concat(list), [19] = table.concat(sides)}
	local header, body, ofs = {"VBSP", i32(20)}, {}, 1036

	for n = 0, 63 do
		local s = lumps[n] or ""
		header[#header + 1] = i32(#s > 0 and ofs or 0) .. i32(#s) .. i32(0) .. "\0\0\0\0"
		body[#body + 1] = s
		ofs = ofs + #s
	end

	local bytes = table.concat(header) .. i32(1) .. table.concat(body)

	return function(at, len) return bytes:sub(at + 1, at + len) end
end

-- the best ladder of a box, as NL.Find sees it
local function find(W, opt)
	opt.entities, opt.boxes, opt.dismounts = opt.entities or {}, opt.boxes or {}, opt.dismounts or {}

	return NL.Find(W, opt)
end

local function near(a, b, tol) return math.abs(a - b) <= (tol or 0.01) end

return ({
	groupName = "NavMeshNG ladders of the map (NAVLADDER, server)",
	beforeAll = function()
		NL, NB, NG, NP = NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavBsp"), NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
	end,
	beforeEach = function()
		expect(NL).to.exist()
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}

		for name, v in pairs(savedCvars) do GetConVar(name):SetString(v) end

		savedCvars = {}
	end,
	cases = {
		{
			name = "one switch, navmeshng_navgen_ladders, ON by default; a mesh made with it at 0 has another cache signature, and the generator's version moved (its output changed)",
			func = function()
				expect(GetConVar("navmeshng_navgen_ladders")).to.exist()
				expect(GetConVar("navmeshng_navgen_ladders"):GetDefault()).to.equal("1")
				setCvar("navmeshng_navgen_ladders", 1)
				expect(NL.Wanted()).to.beTrue()

				local on = NP.CacheSig({map = "gm_x", bsp = 1, cell = 13})
				setCvar("navmeshng_navgen_ladders", 0)
				expect(NL.Wanted()).to.beFalse()
				expect((NP.SigEqual(on, NP.CacheSig({map = "gm_x", bsp = 1, cell = 13})))).to.beFalse()
				expect(NP.GEN_VERSION >= 13).to.beTrue()
			end
		},
		{
			name = "NavBsp.LadderBoxes: only the brushes whose contents hold CONTENTS_LADDER, as their box; a file that is not a BSP is refused",
			func = function()
				local LADDER = 0x20000000
				local boxes = NB.LadderBoxes(brushBsp({
					{box = {0, 0, 0, 512, 512, 16}, contents = 1},
					{box = {-2932, -1058, -144, -2908, -1056, -16}, contents = 0x30000008},
					{box = {100.5, 20, 0, 102.5, 52, 128}, contents = LADDER}
				}))
				expect(#boxes).to.equal(2)

				for k, v in ipairs({-2932, -1058, -144, -2908, -1056, -16}) do expect(near(boxes[1][k], v)).to.beTrue() end

				expect(near(boxes[2][1], 100.5)).to.beTrue()
				expect(near(boxes[2][6], 128)).to.beTrue()

				local none, why = NB.LadderBoxes(function() return string.rep("x", 2000) end)
				expect(none).to.beNil()
				expect(why).to.contain("VBSP")
			end
		},
		{
			name = "NavBsp.LadderBoxes: a ladder that leans or that is turned gives its real faces, their middle at the top and at the bottom; one whose wide face is straight gives its box alone (a wedge, a bevelled edge)",
			func = function()
				local LADDER = 0x20000000
				-- 8 u thick, 32 wide, 100 high, the top 100 u further along x: 45 degrees
				local k = 1 / math.sqrt(2)
				local leans = {box = {0, 0, 0, 108, 32, 100}, contents = LADDER, more = {{-k, 0, k, 0}, {k, 0, -k, 8 * k}}}
				-- 32 wide, 4 thick, its face towards (-0.6, -0.8), seen from above
				local turned = {box = {-20, -20, 0, 40, 40, 128}, contents = LADDER, more = {{-0.6, -0.8, 0, 0}, {0.6, 0.8, 0, 4}, {0.8, -0.6, 0, 16}, {-0.8, 0.6, 0, 16}}}
				local wedge = {box = {0, 0, 0, 100, 4, 100}, contents = LADDER, more = {{-k, 0, k, 0}}}
				local boxes = NB.LadderBoxes(brushBsp({leans, turned, wedge, {box = {0, 0, 0, 32, 4, 128}, contents = LADDER}}))
				expect(#boxes).to.equal(4)
				expect(boxes[3].faces).to.beNil()
				expect(boxes[4].faces).to.beNil()
				expect(#boxes[1].faces).to.equal(2)

				local up, under = boxes[1].faces[1], boxes[1].faces[2]
				expect(up.nx).to.equal(-1) -- the side one climbs from first: the one that looks up
				expect(under.nx).to.equal(1)
				expect(near(up.x, 100, 0.1) and near(up.y, 16, 0.1) and near(up.bx, 0, 0.1) and near(up.by, 16, 0.1)).to.beTrue()
				expect(near(up.width, 32, 0.1)).to.beTrue()
				expect(#boxes[2].faces).to.equal(2)

				-- a straight one that the mapper turned as a whole: its ends lean too (zs_backrooms, 2118 496 96)
				local c, s = math.cos(math.rad(12)), math.sin(math.rad(12))
				local whole = NB.LadderBoxes(brushBsp({{box = {0, 0, -9 * s, 8 * c + 168 * s, 24, 168 * c}, contents = LADDER, more = {{-c, 0, s, 0}, {c, 0, -s, 8}, {s, 0, c, 168}, {-s, 0, -c, 0}}}}))
				expect(whole[1].faces).to.exist()
				expect(#whole[1].faces).to.equal(2)
				expect(near(whole[1].faces[1].x - whole[1].faces[1].bx, (168 * c + 9 * s) * s / c, 1)).to.beTrue()
				expect(near(whole[1].faces[1].width, 24, 0.1)).to.beTrue()

				for _, f in ipairs(boxes[2].faces) do
					local s = f.nx < 0 and -1 or 1
					expect(near(f.nx, 0.6 * s, 0.001) and near(f.ny, 0.8 * s, 0.001) and near(f.width, 32, 0.1)).to.beTrue()
					expect(near(f.x, s < 0 and 0 or 2.4, 0.1) and near(f.y, s < 0 and 0 or 3.2, 0.1) and near(f.bx, f.x, 0.1)).to.beTrue()
				end
			end
		},
		{
			name = "a ladder brush that leans (zs_backrooms: 18 u; one at 45 degrees): the ladder follows it from the floor at its foot to the one at its top; a turned one looks where its face does",
			func = function()
				-- the wall begins at x = 200, its roof at 200
				local W = world({{200, -200, 600, 200, 0, 200}})
				local function face(x, bx) return {nx = -1, ny = 0, x = x, y = 0, bx = bx, by = 0, width = 32, over = true} end
				local list = find(W, {boxes = {{0, -16, 0, 200, 16, 200, faces = {face(192, 0), {nx = 1, ny = 0, x = 200, y = 0, bx = 8, by = 0, width = 32}}}}})
				expect(#list).to.equal(1)
				expect(list[1].nx).to.equal(-1)
				expect(near(list[1].x, 192) and near(list[1].bx, 0)).to.beTrue()
				expect(list[1].bottom[1] < 0).to.beTrue()
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)
				-- it goes on 100 u over the roof: its upper end is where it passes the roof
				list = find(W, {boxes = {{0, -16, 0, 300, 16, 300, faces = {face(290, -10)}}}})
				expect(#list).to.equal(1)
				expect(near(list[1].x, 190) and near(list[1].bx, -10)).to.beTrue()
				-- a slab over the way up
				expect(#find(world({{200, -200, 600, 200, 0, 200}, {60, -200, 120, 200, 120, 130}}), {boxes = {{0, -16, 0, 200, 16, 200, faces = {face(192, 0)}}}})).to.equal(0)

				-- a body is a box along x and y: aslant to it, it stands farther
				local c = NL.FromBox({180, -10, 0, 200, 10, 200, faces = {{nx = -0.6, ny = -0.8, x = 190, y = 0, bx = 190, by = 0, width = 32}}})
				expect(#c).to.equal(1)
				expect(near(c[1].sx, 190 - 0.6 * 1.4 * NL.STAND) and near(c[1].sy, -0.8 * 1.4 * NL.STAND)).to.beTrue()

				-- when its real faces give no way (here they are in the wall), its box is tried as before
				list = find(world({BUILDING}), {boxes = {{246, 274, 0, 250, 306, 200, faces = {{nx = 1, ny = 0, x = 260, y = 290, bx = 256, by = 290, width = 32}}}}})
				expect(#list).to.equal(1)
				expect(list[1].nx).to.equal(-1)
			end
		},
		{
			name = "a ladder brush on a wall: the ladder faces the open side, its foot is on the ground in front of it, its landing on the roof behind the wall",
			func = function()
				local list, st = find(world({BUILDING}), {boxes = {BRUSH}})
				expect(#list).to.equal(1)
				expect(st.brushes).to.equal(1)

				local l = list[1]
				expect(l.nx).to.equal(-1)
				expect(l.ny).to.equal(0)
				expect(l.x).to.equal(246) -- on the face of the brush
				expect(l.y).to.equal(290)
				expect(l.width).to.equal(32)
				expect(l.bottom[3]).to.equal(0)
				expect(l.bottom[1] < 246).to.beTrue()
				expect(l.top[3]).to.equal(200)
				expect(l.top[1] >= 250).to.beTrue()
			end
		},
		{
			name = "no floor at the top, or no floor within a jump of the foot, or a brush no higher than a step: no ladder, and the reason is counted",
			func = function()
				-- a fence 4 u thick and 200 u high: nothing to stand on at its top
				local list, st = find(world({{250, 0, 254, 600, 0, 200}}), {boxes = {BRUSH}})
				expect(#list).to.equal(0)
				expect(st.refused).to.equal(1)

				-- the brush begins 240 u over the ground: too high to fall from
				expect(#find(world({{250, 0, 600, 600, 0, 400}}), {boxes = {{246, 274, 240, 250, 306, 400}}})).to.equal(0)
				-- 60 u over it: a player reaches it with a jump
				list = find(world({BUILDING}), {boxes = {{246, 274, 58, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].drop == true).to.beFalse()
				expect(#find(world({{250, 0, 600, 600, 0, 16}}), {boxes = {{246, 274, 0, 250, 306, 16}}})).to.equal(0)
			end
		},
		{
			name = "a brush sunk in the ground gives the foot on the ground (gm_construct: 48 u under the floor), one that stops under the roof or goes on over it as a rail gives the landing on the roof",
			func = function()
				local W = world({BUILDING})

				for _, z in ipairs({{-48, 200}, {0, 180}, {0, 240}}) do
					local list = find(W, {boxes = {{246, 274, z[1], 250, 306, z[2]}}})
					expect(#list).to.equal(1)
					expect(list[1].bottom[3]).to.equal(0)
					expect(list[1].top[3]).to.equal(200)
				end
			end
		},
		{
			name = "a hatch: the ladder goes up a shaft and the floor at the top is on the climber's side or beside the ladder, not behind the wall",
			func = function()
				-- a wall at x >= 250 up to z 600; a floor at 200 with a hole x 190..250, y 260..320
				local wall = {250, 0, 600, 600, 0, 600}
				local W = world({wall, {0, 0, 190, 600, 184, 200}, {190, 0, 250, 260, 184, 200}, {190, 320, 250, 600, 184, 200}})
				local list = find(W, {boxes = {BRUSH}})
				expect(#list).to.equal(1)
				expect(list[1].nx).to.equal(-1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)
				expect(list[1].top[1] < 250).to.beTrue()
			end
		},
		{
			name = "a ladder that ends under the ceiling of a duct, or goes on 96 u over the floor where one steps off: the landing is that floor, not the top of the ceiling (gm_k9: 7 of 11 ladders were missing)",
			func = function()
				-- the shaft of the hatch above, in a duct 49 u high: its floor at 200, its ceiling at 249
				local wall, slab = {250, 0, 600, 600, 0, 600}, {{0, 0, 190, 600, 184, 200}, {190, 0, 250, 260, 184, 200}, {190, 320, 250, 600, 184, 200}}

				for _, roof in ipairs({{0, 0, 250, 600, 249, 253}, {0, 0, 250, 600, 249, 400}, {0, 0, 250, 600, 330, 400}}) do
					local W = world({wall, slab[1], slab[2], slab[3], roof})
					local list = find(W, {boxes = {{246, 274, 0, 250, 306, math.min(roof[5], 296)}}})
					expect(#list).to.equal(1)
					expect(list[1].bottom[3]).to.equal(0)
					expect(list[1].top[3]).to.equal(200)
				end

				-- 120 u over the floor: the end of the ladder leads nowhere, the floor on the way does (owner, 2026-12-29: the floors along a ladder count, not its ends)
				local list = find(world({wall, slab[1], slab[2], slab[3], {0, 0, 250, 600, 400, 420}}), {boxes = {{246, 274, 0, 250, 306, 320}}})
				expect(#list).to.equal(1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)
			end
		},
		{
			name = "a ladder that begins too high to be reached from the floor (gm_k9: 128 u, under a duct) is one way: down",
			func = function()
				local list = find(world({BUILDING}), {boxes = {{246, 274, 120, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].drop).to.beTrue()
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)

				-- the generator's link, and the engine's ladder
				local G = {cell = 13, col = {}, nxt = {}, ix = {0, 5}, iy = {0, 0}, zv = {0, 200}}
				G.col[NG.Key(0, 0)], G.col[NG.Key(5, 0)] = 1, 2
				local L = {}
				expect((NG.LadderLinks(G, {id = {1, 2}, count = 2}, L, {{bottom = {0, 0, 0}, top = {65, 0, 200}, drop = true}}))).to.equal(1)
				expect(L.ladder[2][1]).to.beTrue()
				expect(L.ladder[1][2]).to.beNil()

				local z = 11000
				local low, high = navmesh.CreateNavArea(Vector(9000, 9000, z), Vector(9100, 9100, z)), navmesh.CreateNavArea(Vector(9110, 9000, z + 200), Vector(9210, 9100, z + 200))
				local st = NL.Make({{kind = "brush", x = 9105, y = 9050, nx = -1, ny = 0, width = 32, bottom = {9080, 9050, z}, top = {9130, 9050, z + 200}, drop = true}})
				undo[#undo + 1] = function()
					for _, l in ipairs(st.ladders) do if l:IsValid() then l:Remove() end end

					low:Remove()
					high:Remove()
				end
				expect(st.made).to.equal(1)
				expect(st.oneWay).to.equal(0)
				expect(st.ladders[1]:GetBottomArea():GetID()).to.equal(low:GetID())
				expect(#high:GetLaddersAtSide(1)).to.equal(1)
				expect(#low:GetLadders()).to.equal(0)
			end
		},
		{
			name = "BUG: one that is only gone down needs a floor from which one gets on it: not a ledge 100 u behind it, over the void (the fence of rp_city17_build210), nor a sill under its lower end (d2_prison_02)",
			func = function()
				local WALL = {250, 0, 600, 600, 0, 400}
				local function count(ledge, brush) return #find(world({WALL, ledge}), {boxes = {brush}}) end
				local grate = {246, 274, 110, 250, 306, 180}
				expect(count({40, 250, 200, 330, 100, 120}, grate)).to.equal(1) -- 28 u from the climber
				expect(count({40, 250, 128, 330, 100, 120}, grate)).to.equal(0)

				local window = {249, 274, 88, 250, 338, 112}
				expect(count({200, 360, 250, 420, 0, 24}, window)).to.equal(0)
				expect(count({200, 360, 250, 420, 0, 96}, window)).to.equal(1)
			end
		},
		{
			name = "a ladder in a hole a player just goes through, one with a thing at its foot, one that ends 29 u under the roof: all are found (gm_chinatown3, rp_downtown_v2)",
			func = function()
				-- the hole is 32 u deep: a body 18 u from the brush touches its edge, nearer it goes through
				local tight = {BUILDING, {0, 0, 218, 600, 184, 200}, {218, 0, 250, 260, 184, 200}, {218, 320, 250, 600, 184, 200}}
				local list = find(world(tight), {boxes = {{246, 274, 0, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
				expect(list[1].sx).to.beBetween(246 - 16, 246 - 13)

				-- a grate shuts one side of the hole: the climber goes up along the other side of the ladder (gm_k9, 148 -79 -232)
				list = find(world({BUILDING, {190, 296, 250, 330, 184, 200}}), {boxes = {{246, 278, 0, 250, 302, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].sy).to.beBetween(278, 283)
				expect(#find(world({BUILDING, {190, 270, 250, 330, 184, 200}}), {boxes = {{246, 278, 0, 250, 302, 200}}})).to.equal(0)

				-- a thing 28 u high at the foot, the ladder begins over it
				list = find(world({BUILDING, {236, 250, 246, 330, 0, 28}}), {boxes = {{246, 274, 28, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].drop == true).to.beFalse()

				-- the climber leaves the end of the ladder at 200 u/s: he rises 33 u more
				list = find(world({BUILDING}), {boxes = {{246, 274, 0, 250, 306, 171}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
				expect(#find(world({BUILDING}), {boxes = {{246, 274, 0, 250, 306, 150}}})).to.equal(0)
			end
		},
		{
			name = "a ladder behind a dumpster is climbed from the floor in front of it (d1_trainstation_02)",
			func = function()
				-- 28 u deep and 54 u high, 58 u under the first rung
				local bin, ground = world({BUILDING, {219, 200, 247, 400, 0, 54}}), world({BUILDING})
				bin.below, bin.floor = ground.below, ground.floor -- a frozen prop_physics stops a body, its top is no floor
				list = find(bin, {boxes = {{246, 274, 58, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].bottom[1] <= 206).to.beTrue()
				expect(list[1].drop == true).to.beFalse()

				-- in front of it only: a ledge behind the ladder, under its first rung and shut by a curb, is not on the way (d1_canals_11)
				list = find(world({{250, 200, 254, 400, 0, 125}, {254, 200, 330, 400, 0, 104}, {330, 0, 600, 600, 0, 200}}), {entities = {{kind = "entity", x = 246, y = 290, sx = 228, sy = 290, wx = 250, wy = 290, nx = -1, ny = 0, z0 = 140, z1 = 200, width = 32}}})
				expect(#list).to.equal(1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)

				-- a wall in front of it is no thing to climb over
				expect(#find(world({BUILDING, {219, 200, 221, 400, 0, 300}}), {boxes = {{246, 274, 58, 250, 306, 200}}})).to.equal(0)
			end
		},
		{
			name = "the floors along a ladder are joined one to the next, wherever its two ends are: a very long ladder used between two platforms, one that serves three floors (owner, 2026-12-29)",
			func = function()
				-- a wall 1600 u high, the ladder from 400 to 1500, a platform beside it at 700 and another at 1200: the ends of the ladder lead nowhere
				local wall, low, high = {250, 0, 600, 600, 0, 1600}, {200, 310, 250, 360, 690, 700}, {200, 310, 250, 360, 1190, 1200}
				local box = {246, 274, 400, 250, 306, 1500}
				local list, st = find(world({wall, low, high}), {boxes = {box}})
				expect(#list).to.equal(1)
				expect(st.refused).to.equal(0)
				expect(list[1].bottom[3]).to.equal(700)
				expect(list[1].top[3]).to.equal(1200)
				expect(list[1].drop == true).to.beFalse()

				-- one platform only, or a ceiling between the two: nothing to join
				list, st = find(world({wall, low}), {boxes = {box}})
				expect(#list).to.equal(0)
				expect(st.refused).to.equal(1)
				expect(#find(world({wall, low, high, {150, 200, 250, 360, 900, 1190}}), {boxes = {box}})).to.equal(0)

				-- the ground, a platform half way and the roof
				list = find(world({{250, 0, 600, 600, 0, 400}, {200, 310, 250, 360, 190, 200}}), {boxes = {{246, 274, 0, 250, 306, 400}}})
				expect(#list).to.equal(2)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(200)
				expect(list[2].bottom[3]).to.equal(200)
				expect(list[2].top[3]).to.equal(400)
				expect(list[1].top[2] > 306).to.beTrue()

				-- a thing 40 u high beside the foot is no floor to stop at
				expect(#find(world({BUILDING, {200, 310, 250, 360, 0, 40}}), {boxes = {BRUSH}})).to.equal(1)
			end
		},
		{
			name = "a platform the climber jumps to, 30 u past the side of the ladder (gm_chinatown3, -1598 693)",
			func = function()
				local W = world({{250, 0, 600, 600, 0, 600}, {150, 352, 250, 500, 80, 88}})
				local list = find(W, {boxes = {{246, 280, 0, 250, 300, 110}}})
				expect(#list).to.equal(1)
				expect(list[1].bottom[3]).to.equal(0)
				expect(list[1].top[3]).to.equal(88)
			end
		},
		{
			name = "a floor on the way that got no area is passed: the ladder joins the floor under it to the one over it, in the mesh and in the generator's links",
			func = function()
				local z = 10000
				local low, high = navmesh.CreateNavArea(Vector(9000, 9000, z), Vector(9100, 9100, z)), navmesh.CreateNavArea(Vector(9110, 9000, z + 400), Vector(9210, 9100, z + 400))
				local made = {}
				undo[#undo + 1] = function()
					for _, l in ipairs(made) do if l:IsValid() then l:Remove() end end

					low:Remove()
					high:Remove()
				end

				local chain = {}
				local function part(a, b) return {kind = "brush", x = 9105, y = 9050, nx = -1, ny = 0, width = 32, bottom = a, top = b, chain = chain} end
				local stops = {{9080, 9050, z}, {9080, 9300, z + 200}, {9130, 9050, z + 400}}
				local st = NL.Make({part(stops[1], stops[2]), part(stops[2], stops[3])})
				made = st.ladders
				expect(st.made).to.equal(1)
				expect(st.unjoined).to.equal(0)
				expect(st.ladders[1]:GetBottomArea():GetID()).to.equal(low:GetID())
				expect(st.ladders[1]:GetTopForwardArea():GetID()).to.equal(high:GetID())
				expect(near(st.ladders[1]:GetTop().z, z + 400, 1)).to.beTrue()

				local G = {cell = 13, col = {}, nxt = {}, ix = {0, 5}, iy = {0, 0}, zv = {0, 400}}
				G.col[NG.Key(0, 0)], G.col[NG.Key(5, 0)] = 1, 2
				local L = {}
				local n, ls = NG.LadderLinks(G, {id = {1, 2}, count = 2}, L, {{bottom = {0, 0, 0}, top = {500, 0, 200}, chain = chain}, {bottom = {500, 0, 200}, top = {65, 0, 400}, chain = chain}})
				expect(n).to.equal(2)
				expect(ls.placed).to.equal(1)
				expect(L.ladder[1][2]).to.beTrue()
			end
		},
		{
			name = "a func_useableladder that begins 66 to 200 u over the floor is gone down (d3_c17_03, d2_prison_01), not when the way under it is shut",
			func = function()
				local function line() return {kind = "entity", x = 250, y = 290, bx = 250, by = 290, wx = 250, wy = 290, sx = 232, sy = 290, fx = 232, fy = 290, nx = -1, ny = 0, z0 = 70, z1 = 200, width = 32} end
				local list = find(world({BUILDING}), {entities = {line()}, boxes = {}})
				expect(#list).to.equal(1)
				expect(list[1].drop).to.beTrue()
				expect(list[1].bottom[3]).to.equal(0)
				expect(#find(world({BUILDING, {200, 250, 250, 330, 60, 64}}), {entities = {line()}, boxes = {}}) == 1 and "found" or "none").to.equal("found") -- a shelf 6 u under it is its floor
				expect(#find(world({BUILDING, {240, 250, 250, 330, 50, 64}}), {entities = {line()}, boxes = {}})).to.equal(0) -- a rail in the way of the body
			end
		},
		{
			name = "the pieces of one ladder (brushes stacked or side by side on the same face) are one ladder; two ladders apart stay two",
			func = function()
				local W = world({BUILDING})
				local list = find(W, {boxes = {{246, 274, 0, 250, 306, 90}, {246, 274, 90, 250, 306, 200}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(200)
				expect(#find(W, {boxes = {{246, 274, 0, 250, 290, 200}, {246, 290, 0, 250, 306, 200}}})).to.equal(1)
				expect(#find(W, {boxes = {BRUSH, {246, 474, 0, 250, 506, 200}}})).to.equal(2)
			end
		},
		{
			name = "an entity ladder with a ladder brush at the same place (gm_construct) is one ladder, the entity's; its landing is the info_ladder_dismount beyond the wall when there is one",
			func = function()
				local W = world({BUILDING})
				local ent = {kind = "entity", x = 246, y = 290, sx = 228, sy = 290, nx = -1, ny = 0, z0 = -8, z1 = 210, width = 24}
				local list, st = find(W, {entities = {ent}, boxes = {BRUSH}, dismounts = {{310, 320, 210}, {200, 290, 5}}})
				expect(#list).to.equal(1)
				expect(st.same).to.equal(1)
				expect(list[1].kind).to.equal("entity")
				expect(list[1].top[1]).to.equal(310)
				expect(list[1].top[2]).to.equal(320)
				expect(list[1].top[3]).to.equal(200)

				-- without a dismount the roof behind the wall is found all the same
				expect(find(W, {entities = {ent}})[1].top[3]).to.equal(200)
			end
		},
		{
			name = "a crawl space whose ledge begins before the wall the line hangs from (gm_lakeview, the crawl space at -342 -218 320): the landing is on that ledge",
			func = function()
				-- the wall is 42 u behind the line; over z 120 a ledge 40 u deep comes out of it, under a roof 50 u over it, a wall behind
				local W = world({{-20, -200, -2, 200, 0, 400}, {0, -200, 40, 200, 60, 120}, {-2, -200, 40, 200, 170, 400}})
				local list = find(W, {entities = {{kind = "entity", x = 0, y = 0, sx = 60, sy = 0, nx = 1, ny = 0, z0 = 0, z1 = 125, width = 32}}})
				expect(#list).to.equal(1)
				expect(list[1].top[3]).to.equal(120)
				expect(list[1].top[1] > 0 and list[1].top[1] < 40).to.beTrue()
			end
		},
		{
			name = "FromEntity: a func_useableladder gives its line, the side the climber stands on and its two heights",
			func = function()
				local e = ents.Create("func_useableladder")
				undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
				local pos = Vector(1000, 2000, 5100)
				e:SetKeyValue("point0", "1000 1976 5188")
				e:SetKeyValue("point1", "1000 1976 5092")
				e:SetKeyValue("origin", "1000 2000 5100")
				e:Spawn()

				local c = NL.FromEntity(e)
				expect(c).to.exist()
				expect(near(c.z1, 5188)).to.beTrue()
				expect(near(c.z0, 5092)).to.beTrue()
				expect(near(c.sx, 1000)).to.beTrue()
				expect(near(c.sy, 1976)).to.beTrue()
				expect(c.nx).to.equal(0)
				expect(c.ny).to.equal(-1) -- no wall near: the entity's own -Y
				expect(NL.FromEntity(NULL)).to.beNil()
				expect(pos:Distance(e:GetPos()) < 1).to.beTrue()
			end
		},
		{
			name = "PlanMesh: a small roof that only a ladder reaches is meshed (the ends of a ladder are seeds) and kept (not dropped as a pocket); without the ladder it is not in the mesh",
			func = function()
				local W = world({{-20, -20, 0, 540, 0, 400}, {520, -20, 540, 540, 0, 400}, {-20, -20, 540, 0, 0, 400}, {-20, 520, 540, 540, 0, 400}, {250, 250, 330, 330, 0, 200}})

				local function roof(ladders)
					local plan = NP.PlanMesh(W, {spawns = {{100, 100, 0}}, ladders = ladders}, {cell = 26})
					local n = 0

					for i = 1, plan.R.count do
						if plan.keep[i] and plan.R.z[i] > 150 then n = n + 1 end
					end

					return n, plan
				end

				expect((roof(nil))).to.equal(0)

				local list = find(W, {boxes = {{246, 274, 0, 250, 306, 200}}})
				expect(#list).to.equal(1)

				local n, plan = roof(list)
				expect(n > 0).to.beTrue()
				expect(plan.stats.ladders.placed).to.equal(1)
			end
		},
		{
			name = "Make (engine): the ladder is joined both ways to the area at its foot and to the one at its top, and to nothing else; a ladder with no area at one end is not made; a ladder already there is not made twice",
			func = function()
				local z = 9000
				local low, high = navmesh.CreateNavArea(Vector(9000, 9000, z), Vector(9100, 9100, z)), navmesh.CreateNavArea(Vector(9110, 9000, z + 200), Vector(9210, 9100, z + 200))
				local made = {}
				undo[#undo + 1] = function()
					for _, l in ipairs(made) do if l:IsValid() then l:Remove() end end

					low:Remove()
					high:Remove()
				end

				local l = {kind = "brush", x = 9105, y = 9050, nx = -1, ny = 0, width = 32, bottom = {9080, 9050, z}, top = {9130, 9050, z + 200}}
				local st = NL.Make({l, table.Copy(l), {kind = "brush", x = 9205, y = 9050, nx = 1, ny = 0, width = 32, bottom = {9600, 9050, z}, top = {9190, 9050, z + 200}}})
				made = st.ladders
				expect(st.made).to.equal(1)
				expect(st.same).to.equal(1)
				expect(st.unjoined).to.equal(1)
				expect(#st.ladders).to.equal(1)

				local lad = st.ladders[1]
				expect(lad:GetBottomArea():GetID()).to.equal(low:GetID())
				expect(lad:GetTopForwardArea():GetID()).to.equal(high:GetID())
				expect(IsValid(lad:GetTopLeftArea()) or IsValid(lad:GetTopRightArea()) or IsValid(lad:GetTopBehindArea())).to.beFalse()
				expect(#low:GetLaddersAtSide(0)).to.equal(1) -- up
				expect(#low:GetLaddersAtSide(1)).to.equal(0)
				expect(#high:GetLaddersAtSide(1)).to.equal(1) -- down
				expect(#high:GetLaddersAtSide(0)).to.equal(0)
				expect(near(lad:GetTop().z, z + 200, 1)).to.beTrue()
				expect(near(lad:GetBottom().z, z, 1)).to.beTrue()
				expect(lad:GetNormal()).to.equal(Vector(-1, 0, 0))

				-- a second pass over the same list with the ladders that are there makes none
				expect(NL.Make({l}, {have = {l}}).made).to.equal(0)
			end
		},
		{
			name = "BUG: a thing in front of the wall (an invisible brush 2 u thick) does not shorten the nav ladder: it is made again further out (d1_canals_05, 3468 6410: 2 u high instead of 102)",
			func = function()
				local create, made = navmesh.CreateNavLadder, 0

				-- the engine moves an end to the first height where the line in front of it is free: none within 2 u of the wall
				navmesh.CreateNavLadder = function(top, bottom, width, normal, height)
					made = made + 1
					return create(top.x < 12002 and bottom + Vector(0, 0, 2) or top, bottom, width, normal, height)
				end

				local before = #navmesh.GetAllNavAreas()
				local ok, lad = pcall(NL.Create, Vector(12000, 12000, 9100), Vector(12000, 12000, 9000), 32, Vector(1, 0, 0))
				navmesh.CreateNavLadder = create

				expect(ok).to.beTrue()
				local long, x = lad:GetLength(), lad:GetTop().x
				lad:Remove()
				expect(math.Round(long)).to.equal(100)
				expect(x).to.equal(12002) -- no further than needed
				expect(made).to.equal(3)
				expect(#navmesh.GetAllNavAreas()).to.equal(before)
			end
		},
		{
			name = "the engine joins a new ladder to the nearest area however far it is: NL.Create gives a ladder joined to nothing",
			func = function()
				local lad = NL.Create(Vector(12000, 12000, 9100), Vector(12000, 12000, 9000), 32, Vector(1, 0, 0))
				undo[#undo + 1] = function() lad:Remove() end
				expect(IsValid(lad:GetBottomArea())).to.beFalse()
				expect(IsValid(lad:GetTopForwardArea())).to.beFalse()
			end
		},
		{
			name = "the engine files a new ladder in the list of an area it then takes out of the ladder's own slots (gm_pinkhouse: the floor behind the climber, joined to the one beside him): NL.Create takes that off too",
			func = function()
				local z = 9000
				local list = {
					navmesh.CreateNavArea(Vector(9006, 8983, z), Vector(9045, 9009, z)),
					navmesh.CreateNavArea(Vector(9006, 9022, z + 120), Vector(9089, 9048, z + 120)), -- beside the climber
					navmesh.CreateNavArea(Vector(9032, 8983, z + 120), Vector(9089, 9009, z + 120)) -- behind him
				}
				undo[#undo + 1] = function() for _, a in ipairs(list) do a:Remove() end end
				list[2]:ConnectTo(list[3])
				list[3]:ConnectTo(list[2])

				local lad = NL.Create(Vector(9000, 9000, z + 120), Vector(9000, 9000, z), 24, Vector(1, 0, 0))
				undo[#undo + 1] = function() lad:Remove() end

				for _, a in ipairs(list) do expect(#a:GetLadders()).to.equal(0) end
			end
		},
		{
			name = "the carried ladders: one our own pass made is not made again, though the engine's own top and bottom are elsewhere on the same wall; the one opposite on a thin wall is another ladder",
			func = function()
				local NC = NavMeshNG.Require("NavCarry")
				local ours = {top = Vector(246, 290, 200), bottom = Vector(246, 290, 0), normal = Vector(-1, 0, 0)}
				expect(NC.SameLadder({top = Vector(248, 288, 140), bottom = Vector(248, 288, -60), normal = Vector(-1, 0, 0)}, {ours})).to.beTrue()
				expect(NC.SameLadder({top = Vector(254, 290, 100), bottom = Vector(254, 290, -100), normal = Vector(1, 0, 0)}, {ours})).to.beFalse()
				expect(NC.SameLadder({top = Vector(246, 290, 500), bottom = Vector(246, 290, 260), normal = Vector(-1, 0, 0)}, {ours})).to.beFalse() -- the next one up
			end
		},
		{
			name = "with the soldier addon there: its ladder pass is not run after a build (no ladder twice) and it is told where our ladders let off; with navmeshng_navgen_ladders 0 its own pass runs as before",
			func = function()
				local passes, landing = 0, {}
				stub(NavMeshNG, "Host", {
					Module = function(name) return name == "Ladder" and {BuildNavLadders = function() passes = passes + 1 return 1 end, landing = landing} or nil end,
					Cvar = function(name) return name == "gsol_ladders" and 1 or 250 end,
					Changed = function() end, Key = function() return "k" end
				})
				stub(NP, "Generate", function() error("the generator must not run in this test") end)
				stub(NavMeshNG.NavWave, "OnGenerated", function() end)

				local fallback = NavMeshNG.Bridge.ownFallback
				local builtFor, lastBuild, last = fallback.builtFor, fallback.lastBuild, NP.last
				undo[#undo + 1] = function() fallback.builtFor, fallback.lastBuild, NP.last = builtFor, lastBuild, last end

				local function build()
					expect(NP.Start({cell = 26}, function() end)).to.beTrue()
					NP.finishJob({areas = 3, seconds = 0.5, ladders = {made = 2}}, nil)
				end

				setCvar("navmeshng_navgen_ladders", 1)
				build()
				expect(passes).to.equal(0)
				expect(fallback.lastBuild.ladders).to.equal(2)

				setCvar("navmeshng_navgen_ladders", 0)
				build()
				expect(passes).to.equal(1)

				NavMeshNG.Bridge.LadderLanding(7, Vector(1, 2, 3))
				expect(landing[7]).to.equal(Vector(1, 2, 3))
				NavMeshNG.Host = nil
				NavMeshNG.Bridge.LadderLanding(7, Vector(1, 2, 3)) -- nobody there: nothing happens
			end
		},
		{
			name = "ClearMesh: the ladders of the old mesh go with its areas (the engine keeps a ladder whose areas are gone, and would save it)",
			func = function()
				local alive, gone = {}, {}
				local ladder = {GetID = function() return 5 end, IsValid = function() return not gone[5] end, Remove = function() gone[5] = (gone[5] or 0) + 1 end}

				for i = 1, 3 do
					alive[i] = {Remove = function() end, GetLadders = function() return i < 3 and not gone[5] and {ladder} or {} end}
				end

				stub(navmesh, "Reset", function() end)
				stub(navmesh, "GetNavAreaCount", function() return #alive end)
				stub(navmesh, "GetAllNavAreas", function() return alive end)
				expect(NG.ClearMesh({waitFrame = function() alive = {} end})).to.equal("removed")
				expect(gone[5]).to.equal(1)
			end
		}
	}
})
