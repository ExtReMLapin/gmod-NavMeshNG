-- THE SIDE, THE PLACE AND THE WAY OFF OF A LADDER (2026-12-27, the seven ladders of gm_lakeview): a func_useableladder does not say from which side it is climbed. What the player sees does: the ladder's model
-- (a prop_dynamic, or a prop_static that no trace touches and that only the .bsp names). Then the walls, then the clips. The nav ladder is NL.STAND behind the line of the entity, so that a body NL.STAND in
-- front of it is on that line. GLuaTest format, server realm, one frame, made-up worlds and files with the numbers of the map.

local NL, NB, NP
local HALF, STEP = 13, 18
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- solid boxes {x0, y0, x1, y1, z0, z1, clip = true: a player clip} on a ground at height 0 (or opt.ground(x, y) -> height, nil = a hole)
local function world(solids, opt)
	local W = {}
	local ground = opt and opt.ground or function() return 0 end

	local function hull(x, y, z, top)
		for _, b in ipairs(solids) do
			if not b.clip and b[6] > z + STEP and b[5] < z + top and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then return false end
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

		for _, b in ipairs(solids) do
			if not b.clip and x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] then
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

-- the lines NL.FromEntity looks for a wall with, in the same made-up world: a clip stops only a mask that holds it
local function traceIn(solids)
	return function(t)
		local d = t.endpos - t.start
		local clips = bit.band(t.mask or 0, CONTENTS_PLAYERCLIP) ~= 0

		for i = 0, 800 do
			local p = t.start + d * (i / 800)

			for _, b in ipairs(solids) do
				if (clips or not b.clip) and p.x > b[1] and p.x < b[3] and p.y > b[2] and p.y < b[4] and p.z > b[5] and p.z < b[6] then
					return {Hit = true, StartSolid = i == 0, Fraction = i / 800, HitPos = p}
				end
			end
		end

		return {Hit = false, StartSolid = false, Fraction = 1, HitPos = t.endpos}
	end
end

-- a real func_useableladder: its line goes from a to b
local function ladderEntity(a, b)
	local e = ents.Create("func_useableladder")
	undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
	e:SetKeyValue("point0", string.format("%f %f %f", a[1], a[2], a[3]))
	e:SetKeyValue("point1", string.format("%f %f %f", b[1], b[2], b[3]))
	e:SetKeyValue("origin", string.format("%f %f %f", (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2))
	e:Spawn()

	return e
end

-- the model of a ladder, as NL.Props gives it: metalladder001 (6.6 u thin along its x, 24.4 u wide), 200 u high from its origin
local function prop(x, y, yaw, z)
	return {pos = Vector(x, y, z or 0), ang = Angle(0, yaw or 0, 0), lo = Vector(-3.3, -12.2, 0), hi = Vector(3.3, 12.2, 200)}
end

-- the one ladder of a line at 0 0 from the ground to 200, in the world of the solids
local function one(solids, dismounts, props, opt)
	stub(util, "TraceLine", traceIn(solids))

	local c = NL.FromEntity(ladderEntity({0, 0, 200}, {0, 0, 2}), props)
	local list, st = NL.Find(world(solids, opt), {entities = {c}, boxes = {}, dismounts = dismounts or {}})
	expect(st.why[1] or "none refused").to.equal("none refused")
	expect(#list).to.equal(1)

	return list[1]
end

local function near(a, b, tol) return math.abs(a - b) <= (tol or 0.01) end

local function faces(l, nx, ny)
	expect(l.nx).to.equal(nx)
	expect(l.ny).to.equal(ny)
end

-- a body NL.STAND in front of the nav ladder is on the line of the entity
local function onTheLine(l, tol)
	expect(near(l.x + l.nx * NL.STAND, 0, tol or 1)).to.beTrue()
	expect(near(l.y + l.ny * NL.STAND, 0, tol or 1)).to.beTrue()
end

local function i32(v)
	if v < 0 then v = v + 4294967296 end

	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end

local function u16(v) return string.char(v % 256, math.floor(v / 256) % 256) end

local function f32(v)
	if v == 0 then return "\0\0\0\0" end

	local sign = 0

	if v < 0 then sign, v = 128, -v end

	local m, e = math.frexp(v)
	local exp = e + 126
	local mant = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(mant % 256, math.floor(mant / 256) % 256, (exp % 2) * 128 + math.floor(mant / 65536), sign + math.floor(exp / 2))
end

-- a BSP that holds only static props {model, x, y, z, pitch, yaw, roll, solid}. opt.size: the bytes of one (60 to 80 by the version); opt.lzma: compressed as bspzip does (the list then gives the size of the
-- plain data, not of what is in the file); opt.cut: the file ends that many bytes early
local function propBsp(props, opt)
	opt = opt or {}
	local names, index, recs = {}, {}, {}

	for _, p in ipairs(props) do
		if not index[p[1]] then
			index[p[1]] = #names
			names[#names + 1] = p[1] .. string.rep("\0", 128 - #p[1])
		end

		local r = f32(p[2]) .. f32(p[3]) .. f32(p[4]) .. f32(p[5]) .. f32(p[6]) .. f32(p[7]) .. u16(index[p[1]]) .. u16(0) .. u16(0) .. string.char(p[8] or 0)
		recs[#recs + 1] = r .. string.rep("\1", (opt.size or 64) - #r)
	end

	local plain = i32(#names) .. table.concat(names) .. i32(3) .. u16(1) .. u16(2) .. u16(3) .. i32(#recs) .. table.concat(recs)
	local data = plain

	if opt.lzma then
		local c = util.Compress(plain)
		data = "LZMA" .. i32(#plain) .. i32(#c - 13) .. c:sub(1, 5) .. c:sub(14)
	end

	-- a first game lump that is not the props
	local list = i32(2) .. i32(1685089906) .. u16(0) .. u16(4) .. i32(1036) .. i32(0) .. i32(1936749168) .. u16(opt.lzma and 1 or 0) .. u16(6) .. i32(1036 + 36) .. i32(#plain)
	local header = {"VBSP", i32(20)}

	for n = 0, 63 do header[#header + 1] = i32(n == 35 and not opt.none and 1036 or 0) .. i32(n == 35 and not opt.none and #list or 0) .. i32(0) .. "\0\0\0\0" end

	local bytes = table.concat(header) .. i32(1) .. list .. data

	if opt.cut then bytes = bytes:sub(1, #bytes - opt.cut) end

	return function(at, len) return bytes:sub(at + 1, at + len) end
end

return ({
	groupName = "NavMeshNG ladders: the side, the place and the way off (server)",
	beforeAll = function()
		NL, NB, NP = NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavBsp"), NavMeshNG.NavPrep
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "NavBsp.StaticProps: the static props whose model has the word, with their place and their angles, whatever the size of a record and compressed or not",
			func = function()
				local list = {{"models/props_c17/oildrum001.mdl", 1, 2, 3, 0, 0, 0, 6}, {"models/props_c17/metalladder002b.mdl", -443, 359, -224.5, 0, 180, 0, 0}, {"models/props_c17/metalladder002b.mdl", -443, 359, -352, 10, 90, -5, 6}}

				for _, opt in ipairs({{}, {size = 60}, {size = 72}, {size = 80}, {lzma = true}}) do
					local got, why = NB.StaticProps(propBsp(list, opt), {find = "ladder"})
					expect(why).to.beNil()
					expect(#got).to.equal(2)
					expect(got[1].model).to.equal("models/props_c17/metalladder002b.mdl")
					expect(near(got[1].x, -443) and near(got[1].y, 359) and near(got[1].z, -224.5)).to.beTrue()
					expect(near(got[1].yaw, 180)).to.beTrue()
					expect(near(got[2].pitch, 10) and near(got[2].yaw, 90) and near(got[2].roll, -5)).to.beTrue()
				end
			end
		},
		{
			name = "NavBsp.StaticProps: a map with no static prop gives an empty list; a file cut short or that is no BSP gives nil and the reason, no error",
			func = function()
				for _, read in ipairs({propBsp({}, {none = true}), propBsp({})}) do
					local got, why = NB.StaticProps(read, {find = "ladder"})
					expect(why).to.beNil()
					expect(#got).to.equal(0)
				end

				local list = {{"models/a_ladder.mdl", 1, 2, 3, 0, 0, 0, 0}}

				for _, read in ipairs({propBsp(list, {cut = 10}), propBsp(list, {cut = 300}), propBsp(list, {lzma = true, cut = 10}), function() return string.rep("x", 2000) end}) do
					local ok, got, why = pcall(NB.StaticProps, read, {find = "ladder"})
					expect(ok).to.beTrue()
					expect(got).to.beNil()
					expect(isstring(why)).to.beTrue()
				end
			end
		},
		{
			name = "FaceOf: the climber is on the side of the thin axis of the model where the line is; turned models give the nearest of the four sides",
			func = function()
				local a, b = Vector(0, 0, 200), Vector(0, 0, 2)

				for _, c in ipairs({{-21, 0, 0, 1, 0}, {21, 0, 0, -1, 0}, {21, 0, 180, -1, 0}, {0, 21, 90, 0, -1}, {0, -21, 90, 0, 1}, {8, 30, -105, 0, -1}}) do
					local nx, ny = NL.FaceOf(a, b, {prop(c[1], c[2], c[3])})
					expect(nx).to.equal(c[4])
					expect(ny).to.equal(c[5])
				end

				-- the hull may begin at the origin of the model (metalladder002: x from 0 to 9.5)
				local half = {pos = Vector(24, 0, 0), ang = Angle(0, 180, 0), lo = Vector(0, -12.3, 0), hi = Vector(9.5, 12.3, 128)}
				expect((NL.FaceOf(a, b, {half}))).to.equal(-1)
			end
		},
		{
			name = "FaceOf: a model that is not of this line says nothing (too far, beside it, over or under it, the line runs through it, as deep as wide); of two the nearest counts",
			func = function()
				local a, b = Vector(0, 0, 200), Vector(0, 0, 2)
				expect(NL.FaceOf(a, b, {})).to.beNil()
				expect(NL.FaceOf(a, b, {prop(-60, 0)})).to.beNil()
				expect(NL.FaceOf(a, b, {prop(-21, 40)})).to.beNil()
				expect(NL.FaceOf(a, b, {prop(-21, 0, 0, 260)})).to.beNil()
				expect(NL.FaceOf(a, b, {prop(-21, 0, 0, -260)})).to.beNil()
				expect(NL.FaceOf(a, b, {prop(-1, 0)})).to.beNil()
				expect(NL.FaceOf(a, b, {{pos = Vector(-21, 0, 0), ang = Angle(0, 0, 0), lo = Vector(-12, -12, 0), hi = Vector(12, 12, 200)}})).to.beNil()
				expect((NL.FaceOf(a, b, {prop(-40, 0), prop(21, 0)}))).to.equal(-1)
			end
		},
		{
			name = "the outside stairs of gm_lakeview (-474 358): the wall 70 u beside the line and the edge of a floor 42 u beside it are not what the ladder hangs on: the model is, 26 u in front",
			func = function()
				local solids = {{-300, -300, 300, -70, 0, 400}, {-300, -300, 300, -42, 60, 80}, {29, -60, 200, 60, 184, 200}}
				local l = one(solids, {{42, 0, 200}}, {prop(26, 0, 180)})
				faces(l, -1, 0)
				onTheLine(l)
				expect(l.top[1]).to.equal(42)
				expect(l.top[3]).to.equal(200)
			end
		},
		{
			name = "the same with no model: one edge near the line at one height does not make a wall, the ladder stands free and faces away from its landing",
			func = function()
				local l = one({{-300, -300, 300, -70, 0, 400}, {-300, -300, 300, -42, 60, 80}, {29, -60, 200, 60, 184, 200}}, {{42, 0, 200}})
				faces(l, -1, 0)
				onTheLine(l)
			end
		},
		{
			name = "a wall 37 u behind the line (gm_lakeview, -528 325): the nav ladder is at the line, not on the wall; its landing on the roof is still found, with and without a dismount",
			func = function()
				for _, dismounts in ipairs({{{0, -52, 200}}, {}}) do
					for _, props in ipairs({{prop(0, -15, 91.5)}, {}}) do
						local l = one({{-300, -400, 300, -37, 0, 200}}, dismounts, props)
						faces(l, 0, 1)
						onTheLine(l)
						expect(l.top[3]).to.equal(200)
						expect(l.top[2] < -37).to.beTrue()
					end
				end
			end
		},
		{
			name = "a wall nearer than a body's place: the nav ladder stays out of the wall",
			func = function()
				local l = one({{-300, -400, 300, -12, 0, 200}}, {{0, -40, 200}})
				faces(l, 0, 1)
				expect(l.y > -12).to.beTrue()
			end
		},
		{
			name = "a corner where the player steps off sideways, over the other wall (gm_lakeview, 471 -280): the model says which wall, not the landing",
			func = function()
				local l = one({{-300, -300, -23.5, 300, 0, 400}, {-23.5, 24, 300, 300, 0, 200}}, {{0, 40, 200}}, {prop(-21, 0)})
				faces(l, 1, 0)
				onTheLine(l)
				expect(l.top[2]).to.equal(40)
				expect(l.top[3]).to.equal(200)
			end
		},
		{
			name = "no model, no wall, but a player clip behind the line (gm_lakeview, -912 48): the ladder hangs on the clip, though its landing is beside it",
			func = function()
				local l = one({{-300, -300, -22, 300, 0, 400, clip = true}, {-20, 50, 40, 90, 0, 190}}, {{-50, -6, 195}})
				faces(l, 1, 0)
				onTheLine(l)
				expect(l.top[3]).to.equal(190)
			end
		},
		{
			name = "a clip does not take the place of a real wall (clips on both sides of a ladder keep the player on it)",
			func = function()
				local l = one({{-300, -400, 300, -20, 0, 200}, {-300, -20, -14, 300, 0, 400, clip = true}, {14, -20, 300, 300, 0, 400, clip = true}}, {{0, -40, 200}})
				faces(l, 0, 1)
				onTheLine(l)
			end
		},
		{
			name = "the side of the model has no floor to climb from: the walls decide as before, the ladder is not lost",
			func = function()
				local l = one({{30, -300, 300, 300, 0, 200}}, {{45, 0, 200}}, {prop(-21, 0)}, {ground = function(x) return x < 1 and x < -5 and 0 or nil end})
				faces(l, -1, 0)
			end
		},
		{
			name = "NL.Find gives the models of the map to its entities (NL.Props: the prop_dynamic and the static props whose name has \"ladder\", with the box of the model)",
			func = function()
				local e = ents.Create("prop_dynamic")
				undo[#undo + 1] = function() if IsValid(e) then e:Remove() end end
				e:SetModel("models/props_c17/metalladder001.mdl")
				e:SetPos(Vector(3000, 3000, 5000))
				e:SetAngles(Angle(0, 90, 0))
				e:Spawn()
				stub(NB, "MapLadderProps", function() return {{model = "models/props_c17/metalladder001.mdl", x = 10, y = 20, z = 30, pitch = 0, yaw = 45, roll = 0}, {model = "models/no_such_ladder_anywhere.mdl", x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0}} end)

				local dynamic, static, unknown = false, false, false

				for _, p in ipairs(NL.Props()) do
					local thin = p.hi.x - p.lo.x < 10 and p.hi.y - p.lo.y > 20
					if p.pos:Distance(Vector(3000, 3000, 5000)) < 1 then dynamic = thin and near(p.ang.y, 90) end
					if p.pos:Distance(Vector(10, 20, 30)) < 1 then static = thin and near(p.ang.y, 45) end
					if p.pos:Length() < 1 then unknown = true end
				end

				expect(dynamic).to.beTrue()
				expect(static).to.beTrue()
				expect(unknown).to.beFalse()

				-- the .bsp cannot be read: the props that are entities are still there, and Find does not fail
				stub(NB, "MapLadderProps", function() return nil, "no file" end)
				expect(#NL.Props() >= 1).to.beTrue()
			end
		},
		{
			name = "a mesh read back from its file: the soldier is told again where each ladder lets off (the .nav keeps no such point), by the place and the side of the ladder; one of another side is not told",
			func = function()
				local landing = {}
				stub(NavMeshNG, "Host", {Module = function(name) return name == "Ladder" and {landing = landing} or nil end, Cvar = function() return 1 end, Changed = function() end, Key = function() return "k" end})

				local function lad(id, x, y, nx, ny)
					return {GetID = function() return id end, GetTop = function() return Vector(x, y, 198) end, GetBottom = function() return Vector(x, y, 2) end, GetNormal = function() return Vector(nx, ny, 0) end, GetWidth = function() return 32 end}
				end

				local list = {{x = 18, y = 0, nx = -1, ny = 0, width = 32, bottom = {0, 0, 0}, top = {42, 5, 200}}, {x = 500, y = 0, nx = 0, ny = 1, width = 32, bottom = {500, 18, 0}, top = {500, -40, 200}}}
				local n = NL.TellLandings({list = list, ladders = {lad(4, 18, 0, -1, 0), lad(9, 500, 1, 0, 1), lad(11, 18, 0, 0, 1), lad(12, 900, 900, 1, 0)}})
				expect(n).to.equal(2)
				expect(landing[4]).to.equal(Vector(42, 5, 200))
				expect(landing[9]).to.equal(Vector(500, -40, 200))
				expect(landing[11]).to.beNil()
				expect(landing[12]).to.beNil()
			end
		},
		{
			name = "when a mesh is ready the landings are told; with no soldier, or with navmeshng_navgen_ladders 0, the map is not even read",
			func = function()
				local ready = (hook.GetTable().NavMeshNG_MeshReady or {}).navmeshng_navladder
				expect(isfunction(ready)).to.beTrue()

				local found, landing = 0, {}
				stub(NL, "Find", function() found = found + 1 return {}, {} end)
				stub(NavMeshNG, "Host", nil)
				ready({source = "loaded"})
				expect(found).to.equal(0)

				NavMeshNG.Host = {Module = function(name) return name == "Ladder" and {landing = landing} or nil end, Cvar = function() return 1 end, Changed = function() end, Key = function() return "k" end}
				ready({source = "loaded"})
				expect(found).to.equal(1)

				stub(NL, "Wanted", function() return false end)
				ready({source = "loaded"})
				expect(found).to.equal(1)
			end
		},
		{
			name = "the ladders have a version of their own: theirs moved, not the one of the mesh (its areas did not change, no map is generated again for this)",
			func = function()
				expect(NavMeshNG.NavParts.LIST.ladders.version >= 3).to.beTrue()
				expect(NP.GEN_OLDEST).to.equal(43) -- 43: the straight flights of high steps; 42: the floor under a grate wedged in its hole; 40: the areas on stairs, the floor under a gate; 39: the doors that stand open, the buildings of func_lod; 38: the sills of windows, the floors that floated, the trapdoors; 37: the way of the trains that kill; 36: what only the map takes away, the ducts of 39 u; 35: what one can break, the damage zones, the catwalks; 34: no cliff behind a railing; 33: the back of the terrains; 30: the floors under water that moves; 29: the clips and the slabs nobody sees; 28: the floors under a locked hatch; 27: the planks one can break; 26: owner, 2026-12-29, every floor along a ladder; 25: owner, 2026-12-29, the ducts of 40 u, the areas over a tool box; 24: the shorter borders, the tops of the props, the invisible floor under the terrain, the boats, the ladders of the ducts -- 19 for the areas (the ducts, the invisible floor), not for the ladders
			end
		}
	}
})
