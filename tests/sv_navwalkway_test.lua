-- NAVWALKWAY (2026-12-25): the moving pieces of a map one walks on (folding stairs, a drawbridge, a hatch) get their floor in the mesh, in the position where they are a way, wherever they are during the
-- generation (lua/navmeshng/navgen/sv_navwalkway.lua). GLuaTest format, server realm. Made-up worlds (the seam of sv_navgen_test.lua) and made-up pieces; the real map is gm_lakeview (README).

local NW, NB, NG, NP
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

-- solid boxes {x0, y0, z0, x1, y1, z1} on a ground at height 0
local function world(solids)
	local W = {}

	local function hull(x, y, z, top)
		for _, b in ipairs(solids) do
			if b[6] > z + STEP and b[3] < z + top and x + HALF > b[1] and x - HALF < b[4] and y + HALF > b[2] and y - HALF < b[5] then return false end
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
			if x >= b[1] and x <= b[4] and y >= b[2] and y <= b[5] then
				if b[3] < zFrom and zFrom < b[6] then return nil, "solid" end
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

-- a brush: the planes {nx, ny, nz, d} of a box
local function box(x0, y0, z0, x1, y1, z1)
	return {{1, 0, 0, x1}, {-1, 0, 0, -x0}, {0, 1, 0, y1}, {0, -1, 0, -y0}, {0, 0, 1, z1}, {0, 0, -1, -z0}}
end

local STILL = {pos = Vector(0, 0, 0), ang = Angle(0, 0, 0)}

local function placed(...) return NW.Place({...}, STILL.pos, STILL.ang) end

-- two platforms 200 u high, 200 u apart
local GAP = {{0, 0, 0, 200, 300, 200}, {400, 0, 0, 600, 300, 200}}

-- a board 200 long, 100 wide, 10 thick that stands on its hinge at (200, 150, 195), and lies over the gap once turned by 90
local function drawbridge()
	return {name = "bridge", class = "func_door_rotating", parts = {{model = 7, pos = Vector(0, 0, 0), ang = Angle(0, 0, 0)}},
		poses = {{pos = Vector(200, 150, 195), ang = Angle(0, 0, 0)}, {pos = Vector(200, 150, 195), ang = Angle(90, 0, 0)}}}
end

local BOARD = {[7] = {box(-5, -50, 0, 5, 50, 200)}}

local function u16(v) if v < 0 then v = v + 65536 end return string.char(v % 256, math.floor(v / 256) % 256) end

local function i32(v)
	if v < 0 then v = v + 4294967296 end

	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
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

-- a BSP whose model m (0 = the world) is one leaf that holds the brushes models[m + 1] = {{box = {x0, y0, z0, x1, y1, z1}, contents}, ...}
local function modelBsp(models)
	local planes, sides, brushes, leafs, list, heads, np, nb = {}, {}, {}, {}, {}, {}, 0, 0

	for m, of in ipairs(models) do
		leafs[m] = string.rep("\0", 24) .. u16(nb) .. u16(#of) .. string.rep("\0", 4)
		heads[m] = string.rep("\0", 36) .. i32(-m) .. i32(0) .. i32(0)

		for _, b in ipairs(of) do
			brushes[#brushes + 1] = i32(np) .. i32(6) .. i32(b.contents)
			list[#list + 1] = u16(nb)
			nb = nb + 1

			for _, p in ipairs(box(unpack(b.box))) do
				planes[#planes + 1] = f32(p[1]) .. f32(p[2]) .. f32(p[3]) .. f32(p[4]) .. i32(0)
				sides[#sides + 1] = u16(np) .. u16(0) .. u16(-1) .. u16(0)
				np = np + 1
			end
		end
	end

	local lumps = {[1] = table.concat(planes), [5] = string.rep("\0", 32), [10] = table.concat(leafs), [14] = table.concat(heads), [17] = table.concat(list), [18] = table.concat(brushes), [19] = table.concat(sides)}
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

local function mover(class, vars, pos)
	return {
		GetClass = function() return class end,
		GetPos = function() return pos or Vector(0, 0, 0) end,
		GetLocalPos = function() return pos or Vector(0, 0, 0) end,
		GetLocalAngles = function() return Angle(0, 0, 0) end,
		HasSpawnFlags = function() return false end,
		GetInternalVariable = function(_, k) return vars[k] end,
	}
end

return ({
	groupName = "NavMeshNG moving pieces one walks on (NAVWALKWAY, server)",
	beforeAll = function()
		NW, NB, NG, NP = NavMeshNG.Require("NavWalkway"), NavMeshNG.Require("NavBsp"), NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
	end,
	beforeEach = function()
		expect(NW).to.exist()
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}

		for name, v in pairs(savedCvars) do GetConVar(name):SetString(v) end

		savedCvars = {}
	end,
	cases = {
		{
			name = "one switch, navmeshng_navgen_walkways, ON by default; at 0 the mesh has another cache signature, and the generator's version moved",
			func = function()
				expect(GetConVar("navmeshng_navgen_walkways"):GetDefault()).to.equal("1")
				setCvar("navmeshng_navgen_walkways", 1)
				expect(NW.Wanted()).to.beTrue()
				local on = NP.CacheSig({map = "gm_x", bsp = 1, cell = 13})
				setCvar("navmeshng_navgen_walkways", 0)
				expect(NW.Wanted()).to.beFalse()
				expect((NP.SigEqual(on, NP.CacheSig({map = "gm_x", bsp = 1, cell = 13})))).to.beFalse()
				expect(NP.GEN_VERSION >= 17).to.beTrue()
			end
		},
		{
			name = "NavBsp.ModelBrushes: the solid brushes of the models asked for, as their planes; no water, no other model",
			func = function()
				local read = modelBsp({{{box = {0, 0, 0, 512, 512, 16}, contents = 1}}, {{box = {-5, -50, 0, 5, 50, 200}, contents = 1}, {box = {0, 0, 0, 9, 9, 9}, contents = 0x20}}, {{box = {1, 1, 1, 2, 2, 2}, contents = 1}}})
				local got = NB.ModelBrushes(read, {models = {[1] = true}})
				expect(#got[1]).to.equal(1)
				expect(#got[1][1]).to.equal(6)
				expect(got[1][1][1][1]).to.equal(1)
				expect(got[1][1][1][4]).to.equal(5)
				expect(got[1][1][5][4]).to.equal(200)
				expect(got[2]).to.beNil()
				expect(got[0]).to.beNil()

				local none, why = NB.ModelBrushes(function() return string.rep("x", 2000) end, {models = {[1] = true}})
				expect(none).to.beNil()
				expect(why).to.contain("VBSP")
			end
		},
		{
			name = "the floor of a piece as a line down sees it: turned with its hinge, nothing beside it, nothing from inside it, no floor on a steep side",
			func = function()
				local lying = NW.Place(BOARD[7], Vector(200, 150, 195), Angle(90, 0, 0))
				expect(math.abs(NW.Floor(lying, 300, 150, 260, 100) - 200) < 0.01).to.beTrue()
				expect(NW.Floor(lying, 300, 210, 260, 100)).to.beNil()
				expect(NW.Floor(lying, 300, 150, 196, 100)).to.beNil()
				expect(NW.Floor(lying, 300, 150, 260, 220)).to.beNil()
				local steep = NW.Place(BOARD[7], Vector(200, 150, 195), Angle(30, 0, 0))
				expect(NW.Floor(steep, 250, 150, 500, 100)).to.beNil()
			end
		},
		{
			name = "a piece is a way when a body crosses the void on it from one floor to another",
			func = function()
				local W = world(GAP)
				expect(NW.Crosses(placed(box(200, 100, 190, 400, 200, 200)), W)).to.beTrue()
				-- stairs down to the ground, 12 u a step
				local steps = {}
				for i = 0, 15 do steps[#steps + 1] = box(200 + i * 20, 100, 180 - i * 12, 220 + i * 20, 200, 188 - i * 12) end
				expect(NW.Crosses(placed(unpack(steps)), world({GAP[1]}))).to.beTrue()
				-- a hatch over a shaft
				expect(NW.Crosses(placed(box(100, 100, 190, 160, 160, 200)), world({{0, 0, 0, 100, 300, 200}, {160, 0, 0, 300, 300, 200}, {100, 0, 0, 160, 100, 200}, {100, 160, 0, 160, 300, 200}}))).to.beTrue()
			end
		},
		{
			name = "no way: a dead end, a board as narrow as the top of a door, a plate on the floor, a piece under a low roof, one that nothing reaches",
			func = function()
				local W = world(GAP)
				expect(NW.Crosses(placed(box(200, 100, 190, 340, 200, 200)), W)).to.beFalse()
				expect(NW.Crosses(placed(box(200, 100, 190, 400, 104, 200)), W)).to.beFalse()
				expect(NW.Crosses(placed(box(50, 100, 200, 150, 200, 204)), W)).to.beFalse()
				expect(NW.Crosses(placed(box(200, 100, 290, 400, 200, 300)), W)).to.beFalse()
				expect(NW.Crosses(placed(box(200, 100, 190, 400, 200, 200)), world({GAP[1], GAP[2], {200, 0, 240, 400, 300, 260}}))).to.beFalse()
			end
		},
		{
			name = "the two positions of a door that turns or slides; a locked one too; none for a lift, any other thing",
			func = function()
				local turn = NW.Poses(mover("func_door_rotating", {m_vecAngle1 = Vector(0, 0, 0), m_vecAngle2 = Vector(90, 0, 0)}, Vector(1, 2, 3)))
				expect(#turn).to.equal(2)
				expect(turn[2].ang.p).to.equal(90)
				expect(turn[2].pos.z).to.equal(3)
				local slide = NW.Poses(mover("func_movelinear", {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(200, 0, 0)}))
				expect(#slide).to.equal(2)
				expect(slide[2].pos.x).to.equal(200)
				expect(#NW.Poses(mover("func_door", {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(0, 0, 300)}))).to.equal(0)
				expect(#NW.Poses(mover("func_door", {m_bLocked = true, m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(200, 0, 0)}))).to.equal(2)
				expect(#NW.Poses(mover("func_tracktrain", {}))).to.equal(0)
				expect(#NW.Poses(mover("momentary_door", {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(200, 0, 0)}))).to.equal(2) -- a func_movelinear under another name
			end
		},
		{
			name = "the pieces of the map: each kind of door made of brushes, with the brushes and the doors it carries, never one that another carries nor a prop",
			func = function()
				local function piece(class, model, parent)
					local e = mover(class, {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(200, 0, 0), m_vecAngle1 = Vector(0, 0, 0), m_vecAngle2 = Vector(90, 0, 0)})
					e.children = {}
					for name, v in pairs({IsValid = true, CreatedByMap = true, IsSolid = true, GetModel = model, GetName = class, GetAngles = Angle(0, 0, 0), GetParent = parent or NULL, GetChildren = e.children}) do e[name] = function() return v end end
					function e.GetModelBounds() return Vector(-5, -5, -5), Vector(5, 5, 5) end
					if parent then table.insert(parent.children, e) end

					return e
				end

				for _, class in ipairs({"func_door_rotating", "func_door", "func_movelinear", "momentary_door"}) do
					local door = piece(class, "*1")
					local all = {door, piece("func_brush", "*2", door), piece("func_door", "*3", door), piece("momentary_door", "*4", door), piece("prop_door_rotating", "models/x.mdl", door), piece("func_breakable", "*5", door)}
					stub(ents, "FindByClass", function(c)
						local found = {}
						for _, e in ipairs(all) do if e.GetClass() == c then found[#found + 1] = e end end

						return found
					end)
					local list = NW.State.Pieces()
					expect(class .. #list).to.equal(class .. 1)
					expect(#list[1].poses).to.equal(2)
					local models = {}
					for i, part in ipairs(list[1].parts) do models[i] = part.model end
					table.sort(models)
					expect(table.concat(models, " ")).to.equal("1 2 3 4")
				end
			end
		},
		{
			name = "Find keeps the position where the piece is a way, wherever it is now, and reads the map file only when a piece could be one",
			func = function()
				local reads = 0
				stub(NW.State, "Brushes", function() reads = reads + 1 return BOARD end)
				stub(NW.State, "Pieces", function() return {drawbridge()} end)
				local list, st = NW.Find(world(GAP))
				expect(#list).to.equal(1)
				expect(list[1].name).to.equal("bridge")
				expect(st.pieces).to.equal(1)
				expect(reads).to.equal(1)
				expect(#NW.Find(world({GAP[1]}))).to.equal(0)
				stub(NW.State, "Pieces", function() return {} end)
				expect(#NW.Find(world(GAP))).to.equal(0)
				expect(reads).to.equal(2)
				-- a map file that cannot be read is no error
				stub(NW.State, "Pieces", function() return {drawbridge()} end)
				stub(NW.State, "Brushes", function() return nil, "no file" end)
				local none, why = NW.Find(world(GAP))
				expect(#none).to.equal(0)
				expect(why.why).to.equal("no file")
			end
		},
		{
			name = "the generator walks over it: the two platforms are joined, and the ground under it stays",
			func = function()
				stub(NW.State, "Brushes", function() return BOARD end)
				stub(NW.State, "Pieces", function() return {drawbridge()} end)
				local W = world(GAP)

				local function far(w)
					local G = NG.Sample(w, {{100, 150, 200}}, {cell = 13, cellCap = 60000, bounds = {-50, -50, 650, 350}})
					local over, over2, under = false, false, false

					for i = 1, G.count do
						local x, y = NG.CellXY(G, i)
						if x > 420 and x < 580 and G.zv[i] > 190 then over = true end
						if x > 280 and x < 320 and y > 120 and y < 180 and G.zv[i] > 190 then over2 = true end
						if x > 280 and x < 320 and y > 120 and y < 180 and G.zv[i] < 10 then under = true end
					end

					return over, over2, under
				end

				local a, b = far(W)
				expect(a).to.beFalse()
				expect(b).to.beFalse()
				a, b = far(NW.World(W, (NW.Find(W))))
				expect(a).to.beTrue()
				expect(b).to.beTrue()
				expect(NW.World(W, (NW.Find(W))).floor(300, 150, 0)).to.equal(0)
				expect(NW.World(W, {})).to.equal(W)
			end
		},
		{
			name = "a gap narrower than a body between the piece and the floor stops nobody (14 u at the foot of the stairs of gm_lakeview); a wider one does",
			func = function()
				local W = world(GAP)

				local function crossed(x1)
					local solids = placed(box(200, 100, 190, x1, 200, 200))
					local G = NG.Sample(NW.World(W, {{name = "x", solids = solids}}), {{100, 150, 200}}, {cell = 13, cellCap = 60000})
					local over = false

					for i = 1, G.count do
						if NG.CellXY(G, i) > 420 and G.zv[i] > 190 then over = true end
					end

					return NW.Crosses(solids, W), over
				end

				for _, case in ipairs({{400, true}, {386, true}, {380, true}, {360, false}, {340, false}}) do
					local way, over = crossed(case[1])
					expect(case[1] .. " " .. tostring(way) .. " " .. tostring(over)).to.equal(case[1] .. " " .. tostring(case[2]) .. " " .. tostring(case[2]))
				end

				-- beside the piece the void stays a void
				local w = NW.World(W, {{name = "x", solids = placed(box(200, 100, 190, 386, 200, 200))}})
				expect(w.floor(300, 206, 200)).to.beNil()
				expect(w.floor(392, 250, 200)).to.beNil()
			end
		},
		{
			name = "NP.Generate gives this floor to the generator, and does not ask for it with the switch at 0",
			func = function()
				local asked, z = 0, nil
				stub(NW, "Find", function() asked = asked + 1 return {{name = "x", solids = placed(box(9000, 9000, 8990, 9100, 9100, 9000))}}, {pieces = 1} end)
				stub(NP, "PlanMesh", function(W) z = W.floor(9050, 9050, 9000) return nil, "stopped by the test" end)
				setCvar("navmeshng_navgen_walkways", 1)
				local r, why = NP.Generate({cell = 26, replace = true})
				expect(r).to.beNil()
				expect(why).to.equal("stopped by the test")
				expect(asked).to.equal(1)
				expect(math.abs(z - 9000) < 0.01).to.beTrue()
				setCvar("navmeshng_navgen_walkways", 0)
				NP.Generate({cell = 26, replace = true})
				expect(asked).to.equal(1)
				expect(z).to.beNil()
			end
		},
	}
})
