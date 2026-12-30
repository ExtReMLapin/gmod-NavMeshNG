-- THE MAPS OF LEFT 4 DEAD (lua/navmeshng/navgen/sv_navbsp.lua, sv_navladder.lua): the header of Left 4 Dead 2 and Contagion, whose list of lumps has its fields in another order (version, offset, length, code), and
-- the ladders of both games (func_simpleladder: a brush entity, with the side it is climbed from). No such map is here: the file of the loaded map is read as if its header had that order, and small files are made up.
-- GLuaTest format, server realm, one frame.

local NB, NL, NS, NG
local undo = {}
local LADDER, SOLID = 0x20000000, 1

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function i32(v)
	return string.char(bit.band(v, 255), bit.band(bit.rshift(v, 8), 255), bit.band(bit.rshift(v, 16), 255), bit.band(bit.rshift(v, 24), 255))
end

local function u16(v) return i32(v):sub(1, 2) end

local function f32(v)
	if v == 0 then return i32(0) end

	local m, e = math.frexp(math.abs(v))

	return i32((v < 0 and 0x80000000 or 0) + (e + 126) * 2 ^ 23 + (m * 2 - 1) * 2 ^ 23)
end

-- the fields offset, length, version, code of a lump, as a file of that game has them
local ORDERS = {
	usual = function(o, l, v, c) return o .. l .. v .. c end,
	l4d2 = function(o, l, v, c) return v .. o .. l .. c end,
	none = function(o, l, v, c) return c .. v .. l .. o end
}

local function reorder(s, order)
	local t = {s:sub(1, 8)}

	for k = 0, 63 do
		local o = 9 + k * 16
		t[k + 2] = ORDERS[order](s:sub(o, o + 3), s:sub(o + 4, o + 7), s:sub(o + 8, o + 11), s:sub(o + 12, o + 15))
	end

	return table.concat(t) .. s:sub(1033)
end

-- the file of the loaded map with its header in that order; reads = the {offset, length} asked of it
local function mapIn(order, reads)
	local open, path = file.Open, "maps/" .. game.GetMap() .. ".bsp"

	stub(file, "Open", function(name, ...)
		local f = open(name, ...)

		if not f or name ~= path then return f end

		local w = {at = 0}
		function w:Seek(o) self.at = o f:Seek(o) end
		function w:Size() return f:Size() end
		function w:Close() f:Close() end

		function w:Read(n)
			if reads then reads[#reads + 1] = {self.at, n} end

			local s = f:Read(n)

			return self.at == 0 and s and #s >= 1036 and reorder(s, order) or s
		end

		return w
	end)
end

-- a file in memory; lumps = {[number] = string}
local function bsp(lumps, order)
	local head, body, ofs = {"VBSP" .. i32(21)}, {}, 1036

	for n = 0, 63 do
		local s = lumps[n] or ""
		head[#head + 1] = ORDERS[order or "usual"](i32(ofs), i32(#s), i32(0), i32(0))
		body[#body + 1] = s
		ofs = ofs + #s
	end

	local bytes = table.concat(head) .. i32(1) .. table.concat(body)

	return function(at, len) return bytes:sub(at + 1, at + len) end
end

-- brushes: {box, contents, model = nil for the world}; models: the entities of the models 1, 2..., as {key = value}
local function mapOf(brushes, models)
	local planes, sides, list, np = {}, {}, {}, 0
	local modelLump, leafs, lb, nlb, ents = {}, {}, {}, 0, {'{\n"classname" "worldspawn"\n"message" "' .. string.rep("a map ", 200) .. '"\n}\n'}

	for i, b in ipairs(brushes) do
		list[i] = i32(np) .. i32(6) .. i32(b.contents)

		for axis = 1, 3 do
			for s = -1, 1, 2 do
				local n = {0, 0, 0}
				n[axis] = s
				planes[#planes + 1] = f32(n[1]) .. f32(n[2]) .. f32(n[3]) .. f32(s == 1 and b.box[axis + 3] or -b.box[axis]) .. i32(0)
				sides[#sides + 1] = u16(np) .. u16(0) .. u16(-1) .. u16(0)
				np = np + 1
			end
		end
	end

	for m = 0, #models do
		local n = 0

		for i, b in ipairs(brushes) do
			if (b.model or 0) == m then lb[#lb + 1], n = u16(i - 1), n + 1 end
		end

		modelLump[#modelLump + 1] = string.rep("\0", 36) .. i32(-1 - m) .. i32(0) .. i32(0)
		leafs[#leafs + 1] = string.rep("\0", 24) .. u16(nlb) .. u16(n) .. string.rep("\0", 4)
		nlb = nlb + n

		if m > 0 then
			local e = {}
			for k, v in SortedPairs(models[m]) do e[#e + 1] = string.format('"%s" "%s"', k, v) end
			ents[#ents + 1] = '{\n"model" "*' .. m .. '"\n' .. table.concat(e, "\n") .. "\n}\n"
		end
	end

	return {[0] = table.concat(ents) .. "\0", [1] = table.concat(planes), [10] = table.concat(leafs), [14] = table.concat(modelLump), [17] = table.concat(lb), [18] = table.concat(list), [19] = table.concat(sides)}
end

local function simple(keys)
	return table.Merge({classname = "func_simpleladder", ["normal.x"] = "0.000000", ["normal.y"] = "-1.000000", ["normal.z"] = "0.000000", team = "0"}, keys or {})
end

local function text(boxes)
	local t = {}

	for i, b in ipairs(boxes) do
		local c = {}
		for k = 1, 6 do c[k] = b[k] == 0 and 0 or b[k] end -- no "-0"
		t[i] = table.concat(c, " ") .. (b.nx and string.format(" from %d %d", b.nx, b.ny) or "")
	end

	table.sort(t)

	return table.concat(t, "; ")
end

-- all that is read of the loaded map
local function readAll()
	local points, st = NB.MapPoints()
	local ladders, why = NB.MapLadders()
	local tree = NB.WithMap(NB.WorldTree)
	local solid = NB.WithMap(NB.WorldBrushes, {mask = MASK_NPCSOLID})
	local props = NB.WithMap(NB.StaticProps, {find = ""})

	return {points = points and #points, surface = points and st.surface, ladders = ladders and text(ladders), root = tree and tree.root, brushes = solid and solid.n, props = props and #props}, {st, why}
end

return {
	groupName = "NavMeshNG the maps of Left 4 Dead",
	beforeAll = function()
		NB, NL, NS, NG = NavMeshNG.Require("NavBsp"), NavMeshNG.Require("NavLadder"), NavMeshNG.NavSnap, NavMeshNG.Require("NavGen")
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "the file of the loaded map with its header in the order of Left 4 Dead 2 gives the same floors, ladders, tree, brushes and props",
			timing = true,
			func = function()
				local want = readAll()
				expect(want.points > 0).to.beTrue()
				expect(want.brushes > 0).to.beTrue()

				mapIn("l4d2")
				-- the props last: the wrong numbers froze the server there
				expect(NB.WithMap(NB.WorldBrushes, {mask = MASK_NPCSOLID}).n).to.equal(want.brushes)

				local got = readAll()
				for k, v in pairs(want) do expect(got[k]).to.equal(v) end
			end
		},
		{
			name = "the identity of the map does not depend on the order of its header; one that cannot be read has none, and says why",
			timing = true,
			func = function()
				local want = NS.MapHash({fresh = true})
				expect(isstring(want)).to.beTrue()
				mapIn("l4d2")
				expect(NS.MapHash({fresh = true})).to.equal(want)

				mapIn("none")
				local hash, why = NS.MapHash({fresh = true})
				expect(hash).to.beNil()
				expect(why).to.contain("order")
			end
		},
		{
			name = "a header in neither order: nothing is read past it, each reader gives nil and the reason, and the generation asks the engine and says so once",
			func = function()
				local reads, said = {}, {}
				mapIn("none", reads)

				for _, name in ipairs({"Parse", "LadderBoxes", "WorldBrushes", "WorldTree", "StaticProps", "ModelBrushes"}) do
					local ok, res, why = pcall(NB.WithMap, NB[name], {mask = MASK_NPCSOLID, find = "", models = {}})
					expect(ok).to.beTrue()
					expect(res).to.beNil()
					expect(why).to.contain("order")
				end

				expect((NB.MapPoints())).to.beNil()
				expect((NB.MapPropBoxes())).to.beNil()
				expect(istable(NB.MapDrawnBoxes())).to.beTrue()

				for _, r in ipairs(reads) do expect(r[1]).to.equal(0) end

				stub(_G, "print", function(s) said[#said + 1] = s end)
				local W = NG.World({provider = "map", entities = 2})
				expect(W.provider).to.equal("trace")
				expect(W.providerWhy).to.contain("order")
				expect(#said).to.equal(1)
			end
		},
		{
			name = "a small file in both orders, a ladder in it: the same box; the header alone (Left 4 Dead 2 has its own version, other games share it) tells the order",
			func = function()
				local lumps = mapOf({{box = {0, 0, -16, 512, 512, 0}, contents = SOLID}, {box = {246, 274, 0, 250, 306, 200}, contents = LADDER}}, {})
				local usual, other = NB.LadderBoxes(bsp(lumps)), NB.LadderBoxes(bsp(lumps, "l4d2"))
				expect(text(usual)).to.equal("246 274 0 250 306 200")
				expect(other).to.exist()
				expect(text(other)).to.equal(text(usual))
			end
		},
		{
			name = "a lump that goes past the end of the file is not asked of it (a length of 2 GB)",
			func = function()
				local s = bsp({[1] = "planes"})(0, 2000)
				s = s:sub(1, 24) .. i32(1036) .. i32(0x7FFFFF00) .. s:sub(33)
				local asked = 0

				stub(file, "Open", function()
					local at = 0

					return {Seek = function(_, o) at = o end, Size = function() return #s end, Close = function() end, Read = function(_, n) asked = math.max(asked, n) return s:sub(at + 1, at + n) end}
				end)

				local res, why = NB.WithMap(NB.Parse)
				expect(res).to.beNil()
				expect(why).to.contain("could not be read")
				expect(asked <= #s).to.beTrue()
			end
		},
		{
			name = "a list of game lumps that says it has a billion entries is read as far as it goes",
			timing = true,
			func = function()
				local t = SysTime()
				local list = NB.StaticProps(bsp({[35] = i32(1000000000) .. string.rep("\0", 32)}), {find = ""})
				expect(istable(list)).to.beTrue()
				expect(#list).to.equal(0)
				expect(SysTime() - t < 0.5).to.beTrue()
			end
		},
		{
			name = "func_simpleladder: its ladder brushes are ladders, where the entity is, with the side it is climbed from; not the brush of another entity, nor one that hangs on something",
			func = function()
				local box = {-16, -2, -100, 16, 2, 100}
				local boxes = NB.LadderBoxes(bsp(mapOf({
					{box = {0, 0, 0, 32, 4, 128}, contents = LADDER},
					{box = {500, 100, 0, 532, 104, 128}, contents = LADDER + SOLID, model = 1},
					{box = box, contents = LADDER, model = 2},
					{box = box, contents = LADDER, model = 3},
					{box = box, contents = LADDER, model = 4},
					{box = box, contents = SOLID, model = 2}
				}, {
					simple(), -- as vbsp leaves it: no origin, the brush is where the mapper put it
					simple({origin = "1000 -2000 300", ["normal.x"] = "0.998", ["normal.y"] = "0.06"}),
					{classname = "func_illusionary", origin = "5248 -769 -1872", targetname = "func_simpleladder"},
					simple({origin = "0 0 5000", parentname = "lift"})
				})))

				expect(text(boxes)).to.equal("0 0 0 32 4 128; 500 100 0 532 104 128 from 0 -1; 984 -2002 200 1016 -1998 400 from 1 0")
			end
		},
		{
			name = "a func_simpleladder with no side (keys missing, or a normal that points up) is a ladder brush like the others",
			func = function()
				local boxes = NB.LadderBoxes(bsp(mapOf({{box = {0, 0, 0, 32, 4, 128}, contents = LADDER, model = 1}, {box = {100, 0, 0, 132, 4, 128}, contents = LADDER, model = 2}},
					{{classname = "func_simpleladder"}, simple({["normal.y"] = "0", ["normal.z"] = "1"})})))
				expect(text(boxes)).to.equal("0 0 0 32 4 128; 100 0 0 132 4 128")
				expect(#NL.FromBox(boxes[1])).to.equal(2)
			end
		},
		{
			name = "the side that is told is the only one, a narrow one too; pieces of one ladder are joined, two ladders back to back are not",
			func = function()
				local sides = NL.FromBox({0, 0, 0, 32, 4, 128, nx = 0, ny = 1})
				expect(#sides).to.equal(1)
				expect(sides[1].nx).to.equal(0)
				expect(sides[1].ny).to.equal(1)
				expect(sides[1].y).to.equal(4)

				sides = NL.FromBox({0, 0, 0, 32, 100, 128, nx = 0, ny = -1})
				expect(#sides).to.equal(1)
				expect(sides[1].y).to.equal(0)

				local function merged(...) return text(NL.MergeBoxes({...})) end

				expect(merged({0, 0, 0, 32, 4, 128, nx = 0, ny = 1}, {0, 0, 128, 32, 4, 256, nx = 0, ny = 1})).to.equal("0 0 0 32 4 256 from 0 1")
				expect(merged({0, 0, 0, 32, 4, 128, nx = 0, ny = 1}, {0, -4, 0, 32, 0, 128, nx = 0, ny = -1})).to.equal("0 -4 0 32 0 128 from 0 -1; 0 0 0 32 4 128 from 0 1")
			end
		},
		{
			name = "NL.Find: a func_simpleladder of the file gives one nav ladder record, climbed from its side",
			func = function()
				-- a thin wall with a ladder on both faces, the ground on both sides and a roof over it
				local W = {
					below = function() return 0, true end,
					floor = function(x, y, z) return z > 150 and 200 or 0 end,
					fits = function() return true end,
					sweep = function() return true end
				}

				for _, ny in ipairs({-1, 1}) do
					local boxes = NB.LadderBoxes(bsp(mapOf({{box = {-16, -2, -100, 16, 2, 100}, contents = LADDER, model = 1}}, {simple({origin = "300 400 100", ["normal.y"] = tostring(ny)})})))
					local list = NL.Find(W, {entities = {}, dismounts = {}, boxes = boxes})
					expect(#list).to.equal(1)
					expect(list[1].nx).to.equal(0)
					expect(list[1].ny).to.equal(ny)
					expect((list[1].bottom[2] - 400) * ny > 0).to.beTrue()
				end
			end
		},
		{
			name = "NL.Find: when nobody can stand on the side that is told, the other one is taken: the game lets one climb on both",
			func = function()
				local W = {
					below = function() return 0, true end,
					floor = function(x, y, z) return z > 150 and 200 or 0 end,
					fits = function(x, y, z) return z > 150 or y > 400 end,
					sweep = function() return true end
				}
				local list, st = NL.Find(W, {entities = {}, dismounts = {}, boxes = {{284, 398, 0, 316, 402, 200, nx = 0, ny = -1}}})
				expect(#list).to.equal(1)
				expect(list[1].ny).to.equal(1)
				expect(st.refused).to.equal(0)
			end
		}
	}
}
