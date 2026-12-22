-- T01 LADDERS, the ladder brushes of the .bsp (2026-12-22): NavBsp.LadderBoxes on made-up files (compressed lumps, brushes of brush entities, lumps cut short) and on the file of the loaded map.
-- GLuaTest format, server realm, one frame.

local NL, NB
local LADDER, SOLID = 0x20000000, 1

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

-- the "LZMA" lump of the compiler: id, size, packed size, 5 bytes of properties, the data (util.Compress gives properties, size as 8 bytes, data)
local function packed(s)
	local c = util.Compress(s)

	return "LZMA" .. i32(#s) .. i32(#c - 13) .. c:sub(1, 5) .. c:sub(14)
end

-- brushes: {box = {x0, y0, z0, x1, y1, z1}, contents, model (nil = the world)}; models: the entities of the brush models 1, 2...: {class, origin}
local function bsp(brushes, opt)
	opt = opt or {}
	local models = opt.models or {}
	local planes, sides, list, np = {}, {}, {}, 0
	local leafBrushes = {}

	for i = 0, #models do leafBrushes[i] = {} end

	for i, b in ipairs(brushes) do
		local first = np

		for axis = 1, 3 do
			for s = -1, 1, 2 do
				local n = {0, 0, 0}
				n[axis] = s
				planes[#planes + 1] = f32(n[1]) .. f32(n[2]) .. f32(n[3]) .. f32(s == 1 and b.box[axis + 3] or -b.box[axis]) .. i32(0)
				sides[#sides + 1] = u16(np) .. u16(0) .. u16(-1) .. u16(0)
				np = np + 1
			end
		end

		list[#list + 1] = i32(first) .. i32(6) .. i32(b.contents)
		table.insert(leafBrushes[b.model or 0], i - 1)
	end

	-- one leaf for each model, its head node is that leaf
	local modelLump, leafLump, lbLump, nlb = {}, {}, {}, 0
	local entLump = {'{\n"classname" "worldspawn"\n}\n'}

	for m = 0, #models do
		modelLump[#modelLump + 1] = string.rep("\0", 36) .. i32(-1 - m) .. i32(0) .. i32(0)
		leafLump[#leafLump + 1] = string.rep("\0", 24) .. u16(nlb) .. u16(#leafBrushes[m]) .. string.rep("\0", 4)

		for _, k in ipairs(leafBrushes[m]) do
			lbLump[#lbLump + 1] = u16(k)
			nlb = nlb + 1
		end

		if m > 0 then
			entLump[#entLump + 1] = string.format('{\n"classname" "%s"\n"model" "*%d"\n"origin" "%s"\n}\n', models[m].class, m, models[m].origin)
		end
	end

	local lumps = {[0] = table.concat(entLump) .. "\0", [1] = table.concat(planes), [5] = "", [10] = table.concat(leafLump), [14] = table.concat(modelLump), [17] = table.concat(lbLump),
		[18] = table.concat(list), [19] = table.concat(sides)}
	local header, body, ofs = {"VBSP", i32(20)}, {}, 1036

	for n = 0, 63 do
		local s = lumps[n] or ""

		if opt.lzma and #s > 0 then s = packed(s) end

		header[#header + 1] = i32(#s > 0 and ofs or 0) .. i32(#s) .. i32(0) .. "\0\0\0\0"
		body[#body + 1] = s
		ofs = ofs + #s
	end

	local bytes = table.concat(header) .. i32(1) .. table.concat(body)

	if opt.cut then bytes = bytes:sub(1, #bytes - opt.cut) end

	return function(at, len) return bytes:sub(at + 1, at + len) end
end

local WALL_LADDER = {246, 274, 0, 250, 306, 200}

local function isConstruct() return game.GetMap():find("gm_construct", 1, true) ~= nil or game.GetMap():find("t01_gm_construct", 1, true) ~= nil end

return ({
	groupName = "NavMeshNG ladder brushes of the .bsp (T01, server)",
	beforeAll = function()
		NL, NB = NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavBsp")
	end,
	cases = {
		{
			name = "a map with compressed lumps (bspzip -repack, most Workshop maps) gives the same ladder boxes as the plain file",
			func = function()
				local brushes = {{box = {0, 0, -16, 512, 512, 0}, contents = SOLID}, {box = WALL_LADDER, contents = LADDER}, {box = {-40.5, 8, 16, -38.5, 40, 144}, contents = LADDER + SOLID}}
				local plain, pressed = NB.LadderBoxes(bsp(brushes)), NB.LadderBoxes(bsp(brushes, {lzma = true}))
				expect(#plain).to.equal(2)
				expect(#pressed).to.equal(2)

				for i = 1, 2 do
					for k = 1, 6 do expect(math.abs(plain[i][k] - pressed[i][k]) < 0.01).to.beTrue() end
				end

				expect(math.abs(pressed[1][1] - 246) < 0.01).to.beTrue()
			end
		},
		{
			name = "a ladder brush that belongs to a brush entity is stored around the entity's origin (gm_stelliferous: func_illusionary at 5248 -769 -1872): it is not a ladder at that place of the WORLD, near 0 0 0",
			func = function()
				local boxes = NB.LadderBoxes(bsp({
					{box = WALL_LADDER, contents = LADDER},
					{box = {-12, -1, -304, 12, 1, 304}, contents = LADDER, model = 1}
				}, {models = {{class = "func_illusionary", origin = "5248 -769 -1872"}}}))

				expect(boxes).to.exist()

				local ghosts = 0

				for _, b in ipairs(boxes) do
					if math.abs(b[1] + 12) < 1 and math.abs(b[2] + 1) < 1 then ghosts = ghosts + 1 end
				end

				expect(ghosts).to.equal(0)

				-- the one of the world is still there
				local world = 0

				for _, b in ipairs(boxes) do
					if math.abs(b[1] - 246) < 1 and math.abs(b[5] - 306) < 1 then world = world + 1 end
				end

				expect(world).to.equal(1)
			end
		},
		{
			name = "a map with no ladder brush: an empty list, not an error; a file cut short: nil and the reason, no error thrown",
			func = function()
				local none, why = NB.LadderBoxes(bsp({{box = {0, 0, -16, 512, 512, 0}, contents = SOLID}}))
				expect(istable(none)).to.beTrue()
				expect(#none).to.equal(0)
				expect(why).to.beNil()

				local ok, boxes, reason = pcall(NB.LadderBoxes, bsp({{box = WALL_LADDER, contents = LADDER}}, {cut = 40}))
				expect(ok).to.beTrue()
				expect(boxes).to.beNil()
				expect(isstring(reason)).to.beTrue()
			end
		},
		{
			name = "NL.Find with no list given reads the entities and the .bsp of the loaded map; when the .bsp cannot be read the entities are still used and the reason is kept",
			func = function()
				local was = NB.MapLadders
				NB.MapLadders = function() return nil, "not a Source BSP (no VBSP header)" end
				local W = NavMeshNG.Require("NavGen").TraceWorld()
				local ok, list, st = pcall(NL.Find, W)
				NB.MapLadders = was
				expect(ok).to.beTrue()
				expect(istable(list)).to.beTrue()
				expect(st.brushes).to.equal(0)
				expect(st.bspError).to.contain("VBSP")
				expect(st.entities).to.equal(#ents.FindByClass("func_useableladder"))
			end
		},
		{
			name = "gm_construct: its one ladder brush is read where the world has a ladder, and with its func_useableladder it is ONE ladder a body fits at both ends of",
			when = isConstruct,
			func = function()
				local boxes = NB.MapLadders()
				expect(#boxes).to.equal(1)

				local b = boxes[1]
				local mid = Vector((b[1] + b[4]) / 2, (b[2] + b[5]) / 2, (b[3] + b[6]) / 2)
				expect(bit.band(util.PointContents(mid), CONTENTS_LADDER) ~= 0).to.beTrue()

				local W = NavMeshNG.Require("NavGen").TraceWorld()
				local mine = {}

				-- only the map's own: another test file may have made some in this frame
				for _, e in ipairs(ents.FindByClass("func_useableladder")) do
					if e:CreatedByMap() then mine[#mine + 1] = NL.FromEntity(e) end
				end

				expect(#mine).to.equal(1)

				local list, st = NL.Find(W, {entities = mine})
				expect(st.brushes).to.equal(1)
				expect(st.same).to.equal(1)
				expect(#list).to.equal(1)

				local l = list[1]
				expect(W.fits(l.bottom[1], l.bottom[2], l.bottom[3])).to.beTrue()
				expect(W.fitsLow(l.top[1], l.top[2], l.top[3])).to.beTrue() -- a low passage: a body crouches there
				expect(l.top[3] - l.bottom[3] > 64).to.beTrue()
			end
		}
	}
})
