-- NAVSOLID (2026-12-29): the map provider of the generator (sv_navsolid.lua): the questions of a body and of a line answered from the map file. Small maps built in memory, then the loaded map against the engine.
-- GLuaTest format, server realm, one frame.

local NS, NB, NG, NP
local SOLID, WINDOW, WATER = 1, 2, 0x20
local HALF, MID, HZ = 13, 45, 27 -- the standing body: 26 wide, from 18 to 72 u over its feet

local function i32(v)
	if v < 0 then v = v + 4294967296 end

	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end

local function u16(v)
	if v < 0 then v = v + 65536 end

	return string.char(v % 256, math.floor(v / 256) % 256)
end

local function f32(v)
	if v == 0 then return "\0\0\0\0" end

	local sign = 0

	if v < 0 then sign, v = 128, -v end

	local m, e = math.frexp(v)
	local exp = e + 126
	local mant = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(mant % 256, math.floor(mant / 256) % 256, (exp % 2) * 128 + math.floor(mant / 65536), sign + math.floor(exp / 2))
end

local function packed(s)
	local c = util.Compress(s)

	return "LZMA" .. i32(#s) .. i32(#c - 13) .. c:sub(1, 5) .. c:sub(14)
end

-- brushes: {x0, y0, z0, x1, y1, z1, contents = , sky = its top is sky, planes = more planes {nx, ny, nz, d, bevel}, bare = no plane but those}. disp: a displacement over the square 0..256 at z = 0, {power, lift = function(i, j) -> u, flags, removed = {[triangle] = true}}.
-- void: what is over z = 512 is out of the map. entity = n: the last n brushes are those of the brush entity *1. props: static props {version, size, {model, x, y, z, scale, solid = 6}, ...}
local function bsp(brushes, opt)
	opt = opt or {}
	local planes, sides, list, leafBrushes, np = {}, {}, {}, {}, 0

	local function plane(a, b, c, d, bevel, texture)
		planes[#planes + 1] = f32(a) .. f32(b) .. f32(c) .. f32(d) .. i32(0)
		sides[#sides + 1] = u16(np) .. u16(texture or 0) .. u16(-1) .. u16(bevel and 1 or 0)
		np = np + 1
	end

	for i, b in ipairs(brushes) do
		local first = np

		if not b.bare then
			plane(1, 0, 0, b[4]) plane(-1, 0, 0, -b[1]) plane(0, 1, 0, b[5]) plane(0, -1, 0, -b[2]) plane(0, 0, 1, b[6], b.planes ~= nil, b.sky and 1 or 0) plane(0, 0, -1, -b[3])
		end

		for _, p in ipairs(b.planes or {}) do plane(p[1], p[2], p[3], p[4], p[5]) end

		list[i] = i32(first) .. i32(np - first) .. i32(b.contents or SOLID)
		leafBrushes[i] = u16(i - 1)
	end

	local lumps = {[6] = string.rep("\0", 144 - 8) .. i32(4) .. i32(0), [14] = string.rep("\0", 36) .. i32(opt.void and 0 or -1) .. i32(0) .. i32(opt.disp and 1 or 0), [17] = table.concat(leafBrushes), [18] = table.concat(list), [19] = table.concat(sides),
		[10] = i32(0) .. string.rep("\0", 20) .. u16(0) .. u16(#brushes) .. string.rep("\0", 4)}

	if opt.entity then
		local n = #brushes - opt.entity
		lumps[10] = i32(0) .. string.rep("\0", 20) .. u16(0) .. u16(n) .. string.rep("\0", 4) .. i32(0) .. string.rep("\0", 20) .. u16(n) .. u16(opt.entity) .. string.rep("\0", 4)
		lumps[14] = lumps[14] .. string.rep("\0", 36) .. i32(-2) .. i32(0) .. i32(0)
	end

	if opt.void then
		lumps[10] = lumps[10] .. i32(SOLID) .. string.rep("\0", 28)
		planes[#planes + 1] = f32(0) .. f32(0) .. f32(1) .. f32(512) .. i32(2)
		lumps[5] = i32(np) .. i32(-2) .. i32(-1) .. string.rep("\0", 20)
	end

	if opt.disp then
		local d = opt.disp
		local n = 2 ^ d.power + 1
		local verts, tags = {}, {}

		for i = 0, n - 1 do
			for j = 0, n - 1 do verts[#verts + 1] = f32(0) .. f32(0) .. f32(1) .. f32(d.lift(i, j)) .. f32(0) end
		end

		for t = 1, 2 * (n - 1) ^ 2 do tags[t] = u16(d.removed and d.removed[t] and 32 or 0) end

		lumps[3] = f32(0) .. f32(0) .. f32(0) .. f32(0) .. f32(256) .. f32(0) .. f32(256) .. f32(256) .. f32(0) .. f32(256) .. f32(0) .. f32(0)
		lumps[12] = u16(0) .. u16(1) .. u16(1) .. u16(2) .. u16(2) .. u16(3) .. u16(3) .. u16(0)
		lumps[13] = i32(0) .. i32(1) .. i32(2) .. i32(3)
		lumps[7] = u16(4) .. "\0\0" .. i32(0) .. u16(4) .. u16(-1) .. u16(0) .. string.rep("\0", 42)
		lumps[26] = f32(0) .. f32(0) .. f32(0) .. i32(0) .. i32(0) .. i32(d.power) .. i32(d.flags and d.flags - 4294967296 or 0) .. i32(0) .. i32(SOLID) .. string.rep("\0", 140)
		lumps[33], lumps[48] = table.concat(verts), table.concat(tags)
	end

	lumps[1] = table.concat(planes)
	local header, body, ofs = {"VBSP", i32(20)}, {}, 1036

	for k = 0, 63 do
		local s = lumps[k] or ""

		if opt.lzma and #s > 0 then s = packed(s) end

		if k == 35 and opt.props then
			local p = opt.props
			local names, list = {}, {}

			for q = 3, #p do
				names[#names + 1] = p[q][1] .. string.rep("\0", 128 - #p[q][1])
				local head = f32(p[q][2]) .. f32(p[q][3]) .. f32(p[q][4]) .. string.rep("\0", 12) .. u16(q - 3) .. string.rep("\0", 4) .. string.char(p[q].solid or 6)
				list[#list + 1] = head .. string.rep("\0", p[2] - #head - 4) .. f32(p[q][5])
			end

			local data = i32(#names) .. table.concat(names) .. i32(0) .. i32(#list) .. table.concat(list)
			s = i32(1) .. i32(1936749168) .. u16(0) .. u16(p[1]) .. i32(ofs + 20) .. i32(#data) .. data
		end

		header[#header + 1] = i32(#s > 0 and ofs or 0) .. i32(#s) .. i32(0) .. "\0\0\0\0"
		body[#body + 1] = s
		ofs = ofs + #s
	end

	local bytes = table.concat(header) .. i32(1) .. table.concat(body)

	if opt.cut then bytes = bytes:sub(1, #bytes - opt.cut) end

	return function(at, len) return bytes:sub(at + 1, at + len) end
end

local GROUND = {-512, -512, -16, 512, 512, 0}
local WALL = {100, -200, 0, 116, 200, 128}

local function rest(S, x, y, z) return S.Rest(x, y, z + MID, HALF, HZ) end

local function move(S, ax, ay, az, bx, by, bz) return S.Move(ax, ay, az + MID + 1, bx, by, bz + MID + 1, HALF, HZ) end

local restore = {}
local stub

-- NS.Map on a map in memory, with no entity
local function loaded(read, opt)
	stub(NB, "WithMap", function(fn, o) return fn(read, o) end)
	stub(ents, "GetAll", function() return {} end)

	return NS.Map(opt or {entities = 2})
end

function stub(t, k, v)
	restore[#restore + 1] = {t, k, t[k]}
	t[k] = v
end

return ({
	groupName = "NavMeshNG map provider (server)",
	beforeAll = function()
		NS, NB, NG, NP = NavMeshNG.Require("NavSolid"), NavMeshNG.Require("NavBsp"), NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
	end,
	afterEach = function()
		for i = #restore, 1, -1 do restore[i][1][restore[i][2]] = restore[i][3] end

		restore = {}
	end,
	cases = {
		{
			name = "a body beside a wall is free, in it is blocked, an exact touch is a touch (as for the engine), a touch by a hair is asked; water and what stops no NPC is no wall",
			func = function()
				local S = NS.Load(bsp({GROUND, WALL, {-200, -200, 0, -100, 200, 128, contents = WATER}}))
				expect(rest(S, 0, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 80, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 90, 0, 0.03125)).to.equal(NS.BLOCKED)
				expect(rest(S, 108, 0, 0.03125)).to.equal(NS.BLOCKED)
				expect(rest(S, 87, 0, 0.03125)).to.equal(NS.BLOCKED)
				expect(rest(S, 86.995, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 87.005, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, -150, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 108, 0, 120)).to.equal(NS.FREE) -- on the wall: the feet are 18 u higher than the box
			end
		},
		{
			name = "a map with compressed lumps gives the same answers",
			func = function()
				local S = NS.Load(bsp({GROUND, WALL}, {lzma = true}))
				expect(rest(S, 80, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 90, 0, 0.03125)).to.equal(NS.BLOCKED)
			end
		},
		{
			name = "a move is stopped by a wall in its way, not by one it goes along or leaves behind; it is asked when it only brushes a corner and when it is long",
			func = function()
				local S = NS.Load(bsp({GROUND, WALL}))
				expect(move(S, 60, 0, 0, 80, 0, 0)).to.equal(NS.FREE)
				expect(move(S, 80, 0, 0, 93, 0, 0)).to.equal(NS.BLOCKED)
				expect(move(S, 80, 0, 0, 80, 26, 0)).to.equal(NS.FREE)
				expect(move(S, 90, 0, 0, 70, 0, 0)).to.equal(NS.BLOCKED) -- it starts in the wall
				expect(move(S, 77, 213, 0, 103, 239, 0)).to.equal(NS.FREE)
				expect(move(S, 80, 206, 0, 94, 220, 0)).to.equal(NS.ASK) -- in x at 87, out of y at 213: the same moment
				expect(move(S, 0, 0, 0, 60, 0, 0)).to.equal(NS.ASK)

				-- the engine stops 1/32 u before a plane: on a slope that a body hardly comes nearer to, that is half a unit of its way (gm_construct: it leaves the ramp by its side at 0.077 of the move, and touches it at 0.07)
				local a, c = 0.3939, 0.9191
				S = NS.Load(bsp({GROUND, {-100, -100, 0, 100, 0, 200, planes = {{a, 0, c, 60}}}}))
				local z = (60 + (a + 0) * HALF + c * HZ + 0.08) / c - MID - 1 -- 0.08 u over the ramp
				expect(move(S, 0, 12, z, -13, 25, z + 4.806)).to.equal(NS.ASK)
			end
		},
		{
			name = "a line down finds the first floor 1/32 u over it, with its slope; a plane that is only there for bodies stops no line; a line that starts in a brush is blocked; one at the seam of a wall is asked",
			func = function()
				-- a ramp of 45 degrees from x = 0 (z = 64) down to x = 64; its flat top is a bevel
				local r = math.sqrt(0.5)
				local S = NS.Load(bsp({GROUND, {0, -64, 0, 64, 64, 64, planes = {{r, 0, r, 64 * r}}}, WALL}))
				local how, z, up = S.Down(-50, 0, 20, -64)
				expect(how).to.equal(NS.FREE)
				expect(math.abs(z - 0.03125) < 0.00001).to.beTrue()
				expect(up).to.equal(1)

				how, z, up = S.Down(32, 0, 60, -24)
				expect(how).to.equal(NS.FREE)
				expect(math.abs(z - 32 - 0.03125 / r) < 0.001).to.beTrue()
				expect(math.abs(up - r) < 0.0001).to.beTrue()

				how, z = S.Down(-50, 0, 200, 116)
				expect(how).to.equal(NS.FREE)
				expect(z).to.beNil()
				expect((S.Down(108, 0, 100, 16))).to.equal(NS.BLOCKED)
				expect((S.Down(100, 0, 100, 16))).to.equal(NS.ASK)
				expect((S.Down(-50, 0, 84.1, 0.1))).to.equal(NS.FREE)
				expect((S.Down(-50, 0, 83.99, -0.01))).to.equal(NS.ASK) -- it hardly reaches the floor
			end
		},
		{
			name = "a line that stops on a clip is asked: whether its top is a floor depends on what is under it (ep2_outland_10a); under a real floor it is no matter, and it stops a body as any wall",
			func = function()
				local S = NS.Load(bsp({{0, 0, 0, 200, 200, 100}, {300, 0, 0, 400, 200, 100, contents = CONTENTS_MONSTERCLIP}, {500, 0, 0, 600, 200, 50, contents = CONTENTS_MONSTERCLIP}, {500, 0, 60, 600, 200, 100}}))
				expect((S.Down(100, 100, 150, 50))).to.equal(NS.FREE)
				expect((S.Down(350, 100, 150, 50))).to.equal(NS.ASK)
				expect((S.Down(550, 100, 150, 10))).to.equal(NS.FREE)
				expect((S.Rest(350, 100, 50, HALF, HZ))).to.equal(NS.BLOCKED)
			end
		},
		{
			name = "a doubt under the first floor is no doubt: the line stops before it",
			func = function()
				local S = NS.Load(bsp({GROUND, {-100, -100, 40, 0, 100, 48}}))
				local how, z = S.Down(-50, 0, 68.03, -0.01)
				expect(how).to.equal(NS.FREE)
				expect(math.abs(z - 48.03125) < 0.00001).to.beTrue()
			end
		},
		{
			name = "a bevel that cuts into its brush (the compiler makes some) stops bodies there, and no line",
			func = function()
				local S = NS.Load(bsp({GROUND, {0, 0, 0, 64, 64, 64, planes = {{1, 0, 0, 40, true}}}}))
				expect(rest(S, 60, 32, 0.03125)).to.equal(NS.FREE)
				expect((S.Down(50, 32, 40, -44))).to.equal(NS.BLOCKED)
			end
		},
		{
			name = "a displacement: a line finds the height of its triangles, a body that touches one is asked, one over it is free; the triangles the mapper removed and the flags no hull, no ray are followed",
			func = function()
				local hill = {power = 2, lift = function(i) return i * 8 end} -- it rises 8 u every 64 u along y
				local function far(o) return NS.Load(bsp({{-512, -512, -80, 512, 512, -64}}, {disp = o})) end
				local S = far(hill)
				expect(S.stats.triangles).to.equal(32)
				local how, z, up = S.Down(100, 40, 60, -30)
				expect(how).to.equal(NS.FREE)
				expect(math.abs(z - 5) < 0.001).to.beTrue()
				expect(math.abs(up - 64 / math.sqrt(64 * 64 + 8 * 8)) < 0.0001).to.beTrue()
				expect((S.Down(100, 64, 60, -30))).to.equal(NS.ASK) -- on the side of two triangles
				expect(rest(S, 100, 40, 5)).to.equal(NS.FREE)
				expect(rest(S, 100, 40, -20)).to.equal(NS.BLOCKED)
				expect(rest(S, 100, 40, 6.65 - 18)).to.equal(NS.ASK) -- by a hair: the hill is 6.625 u high under the edge of the body
				expect(move(S, 100, 40, 5, 100, 60, 7)).to.equal(NS.FREE)
				expect(move(S, 100, 40, -20, 100, 60, -18)).to.equal(NS.ASK)

				-- under a steep hill, 8 u from it: the engine's sweep takes a body behind a triangle for one that touches it
				S = far({power = 2, lift = function(i) return i * 60 end})
				expect(rest(S, 100, 60, 70)).to.equal(NS.FREE)
				expect(move(S, 100, 40, -60, 100, 44, -60)).to.equal(NS.ASK)

				local all = {}

				for t = 1, 32 do all[t] = true end

				expect(far({power = 2, lift = hill.lift, removed = all}).stats.triangles).to.equal(0)
				S = far({power = 2, lift = hill.lift, flags = 2147483648 + 4})
				expect(rest(S, 100, 40, -20)).to.equal(NS.FREE)
				expect(select(2, S.Down(100, 40, 60, -30))).to.exist()
				S = far({power = 2, lift = hill.lift, flags = 2147483648 + 8})
				expect(rest(S, 100, 40, -20)).to.equal(NS.BLOCKED)
				expect(select(2, S.Down(100, 40, 60, -30))).to.beNil()
			end
		},
		{
			name = "S.Over: is a terrain that stops lines and bodies more than 6 u over the point; only there the engine is asked whether it is the back of it (W.back), and a map without any is never asked",
			func = function()
				local function far(o) return NS.Load(bsp({{-512, -512, -80, 512, 512, -64}}, {disp = o})) end
				local function hill(i) return i * 60 end -- it rises 60 u every 64 u along y
				local S = far({power = 2, lift = hill})
				expect(S.Over(100, 100, -64)).to.beTrue()
				expect(S.Over(100, 100, 93.75)).to.beFalse() -- on the hill itself, whose triangle goes higher
				expect(S.Over(100, 100, 200)).to.beFalse()
				expect(S.Over(-100, 100, -64)).to.beFalse() -- beside it
				expect(far({power = 2, lift = hill, flags = 2147483648 + 4}).Over(100, 100, -64)).to.beFalse() -- bodies go through it: what is under it is the floor
				expect(far({power = 2, lift = hill, flags = 2147483648 + 8}).Over(100, 100, -64)).to.beFalse()

				local asked = 0
				local W = NS.World({back = function() asked = asked + 1 return true end}, S, {})
				expect(W.back(-100, 100, -64)).to.beFalse()
				expect(asked).to.equal(0)
				expect(W.back(100, 100, -64)).to.beTrue()
				expect(asked).to.equal(1)
			end
		},
		{
			name = "a zone (a prop, an obstacle) that is touched is asked, unless the map alone stops the body; lines go through one with line = false; its planes cut its box",
			func = function()
				local r = math.sqrt(0.5)
				local S = NS.Load(bsp({GROUND, WALL}), {zones = {{0, 0, 0, 40, 40, 40}, {70, 0, 0, 100, 40, 40, line = false}, {-140, 0, 0, -60, 80, 40, planes = {{-r, -r, 0, 70 * r}}}}})
				expect(rest(S, 20, 20, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 20, -20, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 90, 20, 0.03125)).to.equal(NS.BLOCKED)
				expect((S.Down(20, 20, 60, -24))).to.equal(NS.ASK)
				expect((S.Down(80, 20, 60, -24))).to.equal(NS.FREE)
				expect(rest(S, -70, 70, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, -145, 0, 0.03125)).to.equal(NS.FREE) -- in the corner of its box that the plane cuts off
			end
		},
		{
			name = "out of the map nothing is free: neither in the void its tree tells, nor beside the last brush",
			func = function()
				local S = NS.Load(bsp({GROUND, WALL}, {void = true}))
				expect(rest(S, 0, 0, 100)).to.equal(NS.FREE)
				expect(rest(S, 0, 0, 600)).to.equal(NS.ASK)
				expect(move(S, 0, 0, 600, 13, 0, 600)).to.equal(NS.ASK)
				expect((S.Down(0, 0, 620, 536))).to.equal(NS.ASK)
				expect(rest(S, 5000, 0, 0)).to.equal(NS.ASK)
				expect((S.Down(0, -5000, 20, -64))).to.equal(NS.ASK)
			end
		},
		{
			name = "a map that cannot be read, is not understood or does not fit in memory: nil and the reason, never half a map",
			func = function()
				local cases = {
					{function() return "" end}, {bsp({GROUND, WALL}, {cut = 40})}, {bsp({})}, {bsp({{0, 0, 0, 8, 8, 8, contents = WATER}})}, {bsp({GROUND, WALL}), {memMB = 0.001}},
					{bsp({GROUND}, {disp = {power = 7, lift = function() return 0 end}})}
				}

				for i, c in ipairs(cases) do
					local S, why = NS.Load(c[1], c[2])
					expect(i .. tostring(S)).to.equal(i .. "nil")
					expect(i .. type(why)).to.equal(i .. "string")
				end
			end
		},
		{
			name = "a brush without its axial planes (421 of gm_blighthouse_pr) does not refuse the map: bodies are asked as far as its other planes reach with no bevel to stop them, far over its tip; lines and the rest are answered",
			func = function()
				local c, s = math.sin(math.rad(15)), math.cos(math.rad(15))
				-- a wedge: its base at x = 100, its tip at x = 200
				local S, why = NS.Load(bsp({GROUND, {-116, -200, 0, -100, 200, 128}, {bare = true, planes = {{c, s, 0, 200 * c}, {c, -s, 0, 200 * c}, {-1, 0, 0, -100}, {0, 0, 1, 64}, {0, 0, -1, 0}}}}))
				expect(why).to.beNil()
				expect(rest(S, 150, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 255, 0, 0.03125)).to.equal(NS.ASK) -- 42 u past the tip, and the engine's planes still hold it
				expect(rest(S, 270, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 80, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, -100, 0, 0.03125)).to.equal(NS.BLOCKED)
				expect(move(S, 270, 0, 0.03125, 257, 0, 0.03125)).to.equal(NS.ASK)
				expect(move(S, 290, 0, 0.03125, 277, 0, 0.03125)).to.equal(NS.FREE)
				expect(math.abs(select(2, S.Down(150, 0, 84, 0)) - 64.03125) < 0.0001).to.beTrue()
				expect(math.abs(select(2, S.Down(230, 0, 84, -20)) - 0.03125) < 0.0001).to.beTrue()
			end
		},
		{
			name = "a brush open on one side, and one whose planes leave nothing, do not refuse the map",
			func = function()
				local S, why = NS.Load(bsp({GROUND, {bare = true, planes = {{0, 1, 0, 300}, {0, -1, 0, -280}, {0, 0, 1, 64}, {0, 0, -1, 0}, {-1, 0, 0, -100}}}, {bare = true, planes = {{1, 0, 0, -400}, {-1, 0, 0, 390}, {0, 1, 0, 9}, {0, -1, 0, 9}, {0, 0, 1, 64}}}}))
				expect(why).to.beNil()
				expect(rest(S, 450, 290, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 0, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(S, 0, 290, 0.03125)).to.equal(NS.FREE)
			end
		},
		{
			name = "static props of version 11 (gm_melancholia) are those of version 10 and a scale: asked as far as the larger of the two reaches; another size or a newer version is refused",
			func = function()
				local drum = "models/props_c17/oildrum001.mdl"

				local function load(version, size, scale)
					local read = bsp({GROUND}, {props = {version, size, {drum, 0, 0, 0, scale}}})

					return loaded(read)
				end

				local S, why = load(11, 80, 3)
				expect(why).to.beNil()
				expect(rest(S, 0, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 45, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 80, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(load(11, 80, 1), 45, 0, 0.03125)).to.equal(NS.FREE)
				expect(rest(load(11, 80, 0.1), 20, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(load(10, 72, 0), 45, 0, 0.03125)).to.equal(NS.FREE)
				expect(select(2, load(11, 76, 1))).to.equal("static props of version 11 are not understood")
				expect(select(2, load(12, 80, 1))).to.equal("static props of version 12 are not understood")
			end
		},
		{
			name = "a prop whose model is not on the server: the engine meets nothing there, only the place of the \"error\" model is asked, not 512 u around",
			func = function()
				local read = bsp({GROUND}, {props = {10, 72, {"models/navmeshng_no_such.mdl", 0, 0, 0, 0}}})
				local S = loaded(read)
				expect(rest(S, 0, 0, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 150, 0, 0.03125)).to.equal(NS.FREE)
			end
		},
		{
			name = "a prop whose model has no collision shape is asked in its own box: it does not get the shape of the model read before it",
			func = function()
				local fern = "models/props_foliage/bramble001a.mdl"
				if not file.Exists(fern, "GAME") then return end
				local read = bsp({GROUND}, {props = {10, 72, {"models/props_junk/popcan01a.mdl", -400, 0, 0, 0}, {fern, 0, 0, 0, 0}}})
				local S = loaded(read)
				expect(rest(S, 40, 0, 0.03125)).to.equal(NS.ASK) -- the can would reach 16 u
			end
		},
		{
			name = "with navmeshng_navgen_entities 0 the engine's traces have no filter and hit every entity: the map file does not know them, the engine is asked, and the console says nothing (the owner's own choice)",
			func = function()
				local said = 0
				stub(_G, "print", function() said = said + 1 end)

				for _, mode in ipairs({0, "none"}) do
					local W = NG.World({provider = "map", entities = mode ~= "none" and mode or nil})
					expect(W.provider).to.equal("trace")
					expect(W.providerWhy:find("navmeshng_navgen_entities", 1, true) ~= nil).to.beTrue()
				end

				expect(said).to.equal(0)
				expect((NS.Map({entities = 0}))).to.beNil()
				expect(NG.World({provider = "map", entities = 1}).provider).to.equal("map")
			end
		},
		{
			name = "a static prop that is solid by its box is asked in all of that box, one that reaches 833 u from its place too (bridge_middle), and not further",
			func = function()
				local bridge = "models/props_wasteland/bridge_middle.mdl"
				local e = ents.Create("prop_physics")
				e:SetModel(bridge)
				local a, b = e:GetModelBounds()
				e:Remove()
				expect(b.x > 800).to.beTrue()
				local z = (a.z + b.z) / 2 - MID
				local S = loaded(bsp({{-4096, -4096, -2016, 4096, 4096, -2000}}, {props = {10, 72, {bridge, 0, 0, 0, 0, solid = SOLID_BBOX}}}))
				expect(rest(S, a.x + 5, a.y + 5, z)).to.equal(NS.ASK)
				expect(rest(S, b.x - 5, b.y - 5, z)).to.equal(NS.ASK)
				expect(rest(S, b.x + 60, 0, z)).to.equal(NS.FREE)
				expect(rest(S, 0, b.y + 60, z)).to.equal(NS.FREE)
			end
		},
		{
			name = "the models that are read enter the table of the server, that is never full because of it: past NS.MODELS the box of the .mdl is taken, which needs no loading",
			func = function()
				local can, drum = "models/props_junk/popcan01a.mdl", "models/props_c17/oildrum001.mdl"
				local read = bsp({GROUND}, {props = {10, 72, {can, -400, 0, 0, 0}, {drum, 0, 0, 0, 0}}})
				expect(NS.MODELS <= 4096).to.beTrue() -- half of what the engine holds
				expect(rest(loaded(read), 27, 27, 0.03125)).to.equal(NS.FREE) -- beside the round drum, over the corner of its box
				stub(NS, "MODELS", 1)
				local set, meta = {}, FindMetaTable("Entity")
				local real = meta.SetModel
				stub(meta, "SetModel", function(e, m) set[#set + 1] = m return real(e, m) end)
				local S = loaded(read)
				expect(#set).to.equal(1)
				expect(rest(S, 26, 26, 0.03125)).to.equal(NS.ASK)
				expect(rest(S, 60, 0, 0.03125)).to.equal(NS.FREE)
			end
		},
		{
			name = "a brush entity is asked at its own brushes, where it stands now, not in all of its box (a func_brush of 13 000 u over gm_blighthouse_pr)",
			func = function()
				local read = bsp({GROUND, {-300, -20, 0, -280, 20, 100}, {280, -20, 0, 300, 20, 100}}, {entity = 2})
				stub(NB, "WithMap", function(fn, opt) return fn(read, opt) end)
				local model, turn, solid = "*1", Angle(0, 0, 0), SOLID_BSP
				local e = {IsValid = function() return true end, IsWorld = function() return false end, GetModel = function() return model end, GetSolid = function() return solid end, GetModelScale = function() return 1 end,
					GetPos = function() return Vector(0, 100, 0) end, GetAngles = function() return turn end, WorldSpaceAABB = function() return Vector(-400, -400, 0), Vector(400, 400, 100) end}
				stub(ents, "GetAll", function() return {e} end)
				stub(NG, "WallFilters", function() return function() return true end, function() return true end end)

				local function at(x, y) return rest(NS.Map({entities = 2}), x, y, 0.03125) end

				expect(at(290, 100)).to.equal(NS.ASK)
				expect(at(0, 100)).to.equal(NS.FREE)
				expect(at(290, 0)).to.equal(NS.FREE)
				expect((NS.Map({entities = 2}).Down(290, 100, 110, 20))).to.equal(NS.ASK)
				turn = Angle(0, 90, 0)
				expect(at(0, 390)).to.equal(NS.ASK)
				expect(at(290, 100)).to.equal(NS.FREE)
				-- turned by 45 degrees: the engine turns the body with it, which then reaches further
				turn = Angle(0, 45, 0)
				local reach = (300 + 13 * math.sqrt(2) + 5) / math.sqrt(2)
				expect(at(reach, 100 + reach)).to.equal(NS.ASK)
				turn = Angle(0, 90, 0)
				model = "*7" -- not in the file: its whole box
				expect(at(0, 0)).to.equal(NS.ASK)
				model, solid = "*1", SOLID_BBOX
				expect(at(0, 0)).to.equal(NS.ASK)
			end
		},
		{
			name = "a reading that is dropped half way (a cancelled generation) leaves no entity behind",
			func = function()
				stub(NB, "StaticProps", function()
					local list = {}

					for i, m in ipairs({"models/props_c17/oildrum001.mdl", "models/props_junk/wood_crate001a.mdl", "models/props_c17/bench01a.mdl"}) do list[i] = {model = m, x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0, solid = 6, version = 10} end

					return list
				end)

				local function count()
					local n = 0

					for _, e in ipairs(ents.GetAll()) do if not e:IsMarkedForDeletion() then n = n + 1 end end

					return n
				end

				local before, most, yields = count(), 0, 0
				local co = coroutine.create(function() return NS.Map({entities = 2, yield = coroutine.yield}) end)

				repeat
					local ok, err = coroutine.resume(co)
					expect(ok and "" or tostring(err)).to.equal("")
					most, yields = math.max(most, count() - before), yields + 1
				until coroutine.status(co) == "dead"

				expect(yields > 3).to.beTrue()
				expect(most).to.equal(0)
				-- until the end of the frame the engine still holds what was removed: it stops nobody
				local met = 0
				util.TraceHull({start = Vector(0, 0, 0), endpos = Vector(0, 0, 0), mins = Vector(-16, -16, -40), maxs = Vector(16, 16, 40), mask = MASK_PLAYERSOLID, ignoreworld = true, filter = function(e) if e:GetClass() == "prop_physics" and e:IsMarkedForDeletion() then met = met + 1 end return false end})
				expect(met).to.equal(0)
			end
		},
		{
			name = "a body that brushes past the corner of a wall set at an angle (gm_concretecity): the engine leaves a face 1/32 u before it, and misses the wall; never called blocked",
			func = function()
				local S = NS.Load(bsp({GROUND, {-121.6, -9.15, 0, 68, 56, 60, planes = {{0.965964, 0.258675, 0, 76.1719}}}}))
				local mid = 45.03125 + 1
				expect(S.Move(76, 71, mid, 81.46, 58, mid, 13, 27)).to.equal(NS.ASK)
				expect(S.Move(75.9, 71, mid, 81.36, 58, mid, 13, 27)).to.equal(NS.BLOCKED)
				expect(S.Move(76.1, 71, mid, 81.56, 58, mid, 13, 27)).to.equal(NS.FREE)
			end
		},
		{
			name = "a line that starts in a brush its leaf of the map does not name (a badly compiled map, gm_blighthouse_pr): the engine does not see that brush from there, it is asked",
			func = function()
				local S = NS.Load(bsp({GROUND, {-64, -64, 400, 64, 64, 600}}, {void = true}))
				expect((S.Down(0, 0, 450, 390))).to.equal(NS.BLOCKED)
				expect((S.Down(0, 0, 550, 390))).to.equal(NS.ASK)
			end
		},
		{
			name = "a line that starts in a brush and touches another one: the order of the engine decides, it is asked",
			func = function()
				local S = NS.Load(bsp({GROUND, {-64, -64, 176, 64, 64, 240}, {-200, -200, 160, 200, 200, 192}}))
				expect((S.Down(0, 0, 192.03125, 100))).to.equal(NS.ASK)
				expect((S.Down(0, 0, 200, 100))).to.equal(NS.BLOCKED)
			end
		},
		{
			name = "W.below is answered from the map: a floor, a roof of sky, a slope, a start in a brush, nothing; a doubt is asked",
			func = function()
				local W = {}

				for _, name in ipairs({"floor", "fits", "fitsLow", "sweep", "sweepLow", "below"}) do W[name] = function() return "engine" end end

				local S = NS.Load(bsp({GROUND, {-200, -200, 0, -100, 200, 8, sky = true}, {100, -200, 0, 200, 200, 100, planes = {{0.8, 0, 0.6, 120}}}}))
				local M = NS.World(W, S, {})

				local function is(x, y, from, z, ok)
					local a, b = M.below(x, y, from)
					expect(z == nil and a == nil or z ~= nil and math.abs(a - z) < 0.001).to.beTrue()
					expect(b).to.equal(ok)
				end

				is(0, 0, 300, 0.03125, true)
				is(-150, 0, 300, 8.03125, false)
				is(120, 0, 300, 40 + 0.03125 / 0.6, false)
				is(0, 0, -10, nil, "solid")
				is(-150, 0, -200, nil, "none")
				expect(M.counts.below.asked).to.equal(0)
				expect(M.below(-200, 0, 300)).to.equal("engine")
				expect(M.counts.below.calls).to.equal(6)
				expect(M.counts.below.asked).to.equal(1)
			end
		},
		{
			name = "NS.World answers like the world it is given, asks it only in doubt, counts both, and leaves it the other questions",
			func = function()
				local asked = {}
				local W = {traces = 7, hidden = function() return "hidden" end}

				for _, name in ipairs({"floor", "below", "fits", "fitsLow", "sweep", "sweepLow"}) do
					W[name] = function(...)
						asked[#asked + 1] = {name, ...}

						return "engine"
					end
				end

				local low = {200, -200, 60, 300, 200, 128}
				local M = NS.World(W, NS.Load(bsp({GROUND, WALL, low})), {})
				expect(M.fits(0, 0, 0.03125)).to.beTrue()
				expect(M.fits(100, 0, 0.03125)).to.beFalse()
				expect(M.fits(250, 0, 0.03125)).to.beFalse()
				expect(M.fitsLow(250, 0, 0.03125)).to.beTrue()
				expect(M.sweep(60, 0, 0, 80, 0, 0)).to.beTrue()
				expect(M.sweep(190, 0, 0, 170, 0, 0)).to.beFalse()
				expect(M.sweepLow(190, 0, 0, 170, 0, 0)).to.beTrue()
				expect(math.abs(M.floor(0, 0, 0) - 0.03125) < 0.00001).to.beTrue()
				expect(M.floor(0, 0, 200)).to.beNil()
				expect(#asked).to.equal(0)
				expect(M.fits(86.995, 0, 0.03125)).to.equal("engine")
				expect(table.concat(asked[1], " ")).to.equal("fits 86.995 0 0.03125")
				expect(M.hidden()).to.equal("hidden")
				expect(M.traces).to.equal(7)
				expect(M.provider).to.equal("map")
				expect(M.counts.fits.calls).to.equal(4)
				expect(M.counts.fits.asked).to.equal(1)
				expect(M.counts.floor.calls).to.equal(2)
				expect(M.counts.floor.asked).to.equal(0)
			end
		},
		{
			name = "the headroom, the slope and the height of the options are followed",
			func = function()
				local W = {}

				for _, name in ipairs({"floor", "fits", "fitsLow", "sweep", "sweepLow", "below"}) do W[name] = function() return "engine" end end

				local r = math.sqrt(0.5)
				local S = NS.Load(bsp({GROUND, {-100, -100, 73, 0, 100, 80}, {100, -64, 0, 164, 64, 64, planes = {{r, 0, r, 164 * r}}}}))
				expect(NS.World(W, S, {headroom = 0}).fits(-50, 0, 0.03125)).to.beTrue()
				expect(NS.World(W, S, {headroom = 2}).fits(-50, 0, 0.03125)).to.beFalse()
				expect(NS.World(W, S, {headroom = 0, height = 80}).fits(-50, 0, 0.03125)).to.beFalse()
				expect(NS.World(W, S, {}).floor(132, 0, 32)).to.exist()
				expect(NS.World(W, S, {slope = 0.8}).floor(132, 0, 32)).to.beNil()
			end
		},
		{
			name = "navmeshng_navgen_provider is 1 by default; NG.World follows it, opt.provider overrides it, and a map that cannot be read (or a Lua error in the reading) leaves the engine's traces and says why",
			func = function()
				expect(GetConVar("navmeshng_navgen_provider"):GetDefault()).to.equal("1")

				local value, said = 1, {}
				local cvar = NavMeshNG.Cvar
				stub(NavMeshNG, "Cvar", function(name) return name == "navmeshng_navgen_provider" and value or cvar(name) end)
				stub(_G, "print", function(s) said[#said + 1] = s end)
				local S = NS.Load(bsp({GROUND, WALL}))
				local map = NS.Map
				stub(NS, "Map", function() return S end)
				expect(NG.World({entities = 2}).provider).to.equal("map")
				expect(NG.World({provider = "trace", entities = 2}).provider).to.equal("trace")
				value = 0
				expect(NG.World({entities = 2}).provider).to.equal("trace")
				expect(NG.World({}).counts).to.beNil()
				expect(NG.World({entities = 2}).providerWhy).to.beNil()
				expect(NG.World({provider = "map", entities = 2}).provider).to.equal("map")
				expect(#said).to.equal(0)

				NS.Map = function() return nil, "no such file" end
				local W = NG.World({provider = "map", entities = 2})
				expect(W.provider).to.equal("trace")
				expect(W.providerWhy).to.equal("no such file")
				expect(isfunction(W.fits)).to.beTrue()
				expect(#said).to.equal(1)
				expect(said[1]:find("no such file", 1, true) ~= nil).to.beTrue()

				NS.Map = map
				stub(NB, "StaticProps", function() error("an odd lump") end)
				expect(NG.World({provider = "map", entities = 2}).provider).to.equal("trace")
				expect(NG.World({provider = "map", entities = 2}).providerWhy:find("an odd lump", 1, true) ~= nil).to.beTrue()
			end
		},
		{
			name = "a generation takes the world of the provider it is told, and its result names it",
			func = function()
				local got
				stub(NP, "PlanMesh", function(W)
					got = W.provider

					return nil, "stopped by the test"
				end)

				for _, name in ipairs({"map", "trace"}) do
					NP.Generate({cell = 26, replace = true, provider = name})
					expect(got).to.equal(name)
				end
			end
		},
		{
			name = "the reading hands the frame back",
			func = function()
				local n = 0
				local S = NS.Map({entities = 2, yield = function() n = n + 1 end})
				expect(S).to.exist()
				expect(n > 20).to.beTrue()
			end
		},
		{
			name = "THE LOADED MAP, against the engine: 300 000 questions on its floors and beside its walls, answered the same (none different on gm_construct and gm_flatgrass, 1 in 50 000 at most elsewhere)",
			timing = true,
			func = function()
				local opt = {entities = 2, provider = "map"}
				local M, T = NG.World(opt), NG.TraceWorld(opt)
				expect(M.provider).to.equal("map")
				local points = NB.MapPoints({spacing = 64})
				local stop, n, wrong, first = SysTime() + 6, 0, 0, "none"

				local function same(name, a, b, ...)
					n = n + 1

					if a ~= b and not (isnumber(a) and isnumber(b) and math.abs(a - b) < 0.01) then
						wrong = wrong + 1
						if wrong == 1 then first = table.concat({name, tostring(a), tostring(b), ...}, " ") end
					end
				end

				math.randomseed(1)

				while n < 300000 and SysTime() < stop do
					for _ = 1, 200 do
						local p = points[math.random(#points)]
						-- on the grid of the generator, and off it
						local x, y = p[1] + math.random(-120, 120), p[2] + math.random(-120, 120)
						if math.random() < 0.7 then x, y = math.floor(x / 13) * 13, math.floor(y / 13) * 13 end
						local z = T.floor(x, y, p[3])
						same("floor", z, M.floor(x, y, p[3]), x, y, p[3])

						if z then

							for _, from in ipairs({z + math.random(1, 2000), z - math.random(1, 100)}) do
								local a, ok = T.below(x, y, from)
								local b, ok2 = M.below(x, y, from)
								same("below", a, b, x, y, from)
								same("below: walkable", ok, ok2, x, y, from)
							end

							same("fits", T.fits(x, y, z), M.fits(x, y, z), x, y, z)
							same("fitsLow", T.fitsLow(x, y, z), M.fitsLow(x, y, z), x, y, z)

							for _, d in ipairs({{13, 0}, {0, 13}, {-13, 13}, {26, 0}}) do
								local bx, by = x + d[1], y + d[2]
								local bz = T.floor(bx, by, z)

								if bz then
									same("sweep", T.sweep(x, y, z, bx, by, bz), M.sweep(x, y, z, bx, by, bz), x, y, z, bx, by, bz)
									same("sweepLow", T.sweepLow(bx, by, bz, x, y, z), M.sweepLow(bx, by, bz, x, y, z), bx, by, bz, x, y, z)
								end
							end
						end
					end
				end

				math.randomseed(os.time())
				print(string.format("%d questions, %d wrong, first: %s", n, wrong, first))
				local clean = game.GetMap() == "gm_construct" or game.GetMap() == "gm_flatgrass"
				expect(n > 20000).to.beTrue()
				expect((wrong <= (clean and 0 or n / 50000)) and "same" or wrong .. " wrong of " .. n .. ", the first: " .. first).to.equal("same")
			end
		}
	}
})
