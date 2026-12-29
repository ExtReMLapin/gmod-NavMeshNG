-- NAVSKY1 (navwater1's NAVISLAND1 measure: on gm_construct 30 812 of the 33 418 areas of the product mesh, 92 %, are in the toy 3D skybox, a sealed miniature of the map that
-- nobody can walk to). `navmeshng_navgen_skybox` 1 (default) leaves the room of the 3D skybox out of the generation:
--   ES.ShellBox(p, trace)                   the box of the sealed room around the sky_camera at p, from six lines that go THROUGH what is inside the room (toy walls, displacements)
--                                           to the sky brush that closes it; also answers `sealed` (all six lines ended on a sky brush)
--   NP.SkyboxBoxes(box, trusted)            the boxes the generation excludes: none when there is no box, or when a spawn or a ground node (a trusted point) lies inside it
--   NG.BuildSeeds(W, {exclude = {box}})     a lattice probe or a floor point inside a box is not a seed (a spawn and a ground node always are); the probe skips the box's height
--   NG.Sample(W, seeds, {exclude = {box}})  no cell and no seed inside a box (G.skyRefused, G.seedsSky), BEFORE the body test, so it costs no trace
-- GLuaTest format, server realm, pure (a made-up world: no map, no trace).

local NG, NP, ES
local BODY = 26
local HALF = BODY / 2

-- a flat floor at z = 0 inside [0, 520] x [0, 260]
local function world()
	local W = {}

	local function inside(x, y) return x - HALF >= 0 and x + HALF <= 520 and y - HALF >= 0 and y + HALF <= 260 end

	function W.fits(x, y, z) return inside(x, y) and math.abs(z) < 1 end
	function W.floor(x, y, zHint)
		if 0 > zHint + 20 or 0 < zHint - 64 then return nil end

		return 0
	end
	function W.below(x, y, zFrom) return 0, true end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end

	return W
end

-- two floors in every column: the map's at z = 0 and a toy one at z = 1000 (a lattice probe from above meets the toy first)
local function twoFloors()
	local W = world()

	function W.fits(x, y, z) return x - HALF >= 0 and x + HALF <= 520 and y - HALF >= 0 and y + HALF <= 260 and (math.abs(z) < 1 or math.abs(z - 1000) < 1) end
	function W.floor(x, y, zHint)
		local f = zHint > 500 and 1000 or 0

		if f > zHint + 20 or f < zHint - 64 then return nil end

		return f
	end
	function W.below(x, y, zFrom)
		if zFrom >= 1000 then return 1000, true end
		if zFrom >= 0 then return 0, true end

		return nil, "none"
	end

	return W
end

local function cellAt(G, x, y)
	return NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), 0)
end

-- a fake line trace: walls = {{axis = "x" | "y" | "z", at = number, sky = bool, tex = text}}; the line from `from` to `to` meets the nearest wall that lies ahead of `from`
local function fakeTrace(walls)
	return function(from, to)
		local d = to - from
		local best

		for _, w in ipairs(walls) do
			local dc = d[w.axis]
			local t = dc ~= 0 and (w.at - from[w.axis]) / dc or nil

			if t and t > 0 and t <= 1 and (not best or t < best.t) then best = {t = t, w = w} end
		end

		if not best then return {Hit = false, HitPos = to, HitSky = false, HitTexture = "**empty**"} end

		return {Hit = true, HitPos = from + d * best.t, HitSky = best.w.sky or false, HitTexture = best.w.tex or (best.w.sky and "TOOLS/TOOLSSKYBOX" or "WALL")}
	end
end

return ({
	groupName = "NavMeshNG navmesh generator: no mesh in the 3D skybox (NAVSKY1, server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_engineseeds.lua")
		NG = NavMeshNG.NavGen
		NP = NavMeshNG.NavPrep
		ES = NavMeshNG.EngineSeeds
	end,
	cases = {
		{
			name = "ES.ShellBox goes THROUGH the toy walls inside the room to the sky brush: the box is the whole sealed room, not the first toy wall (gm_construct: the first wall was 300 u from the camera, the room is 30 000 u wide)",
			func = function()
				local walls = {
					{axis = "x", at = -300, tex = "TOY/WALL"}, {axis = "x", at = 400, tex = "TOY/WALL"}, {axis = "y", at = 250, tex = "TOY/WALL"},
					{axis = "x", at = -5000, sky = true}, {axis = "x", at = 6000, sky = true}, {axis = "y", at = -7000, sky = true}, {axis = "y", at = 8000, sky = true},
					{axis = "z", at = -118, tex = "TOY/GROUND"}, {axis = "z", at = -600, sky = true}, {axis = "z", at = 4000, sky = true}
				}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), fakeTrace(walls))

				expect(sealed).to.beTrue()
				expect(box[1] <= -5000 and box[1] >= -5002).to.beTrue()
				expect(box[4] >= 6000 and box[4] <= 6002).to.beTrue()
				expect(box[2] <= -7000 and box[2] >= -7002).to.beTrue()
				expect(box[5] >= 8000 and box[5] <= 8002).to.beTrue()
				expect(box[3] <= -600).to.beTrue()
				expect(box[6] >= 4000 and box[6] <= 4002).to.beTrue()
			end
		},
		{
			name = "ES.ShellBox: a direction that never meets a sky brush falls back to its first wall (the box of before), and the box is NOT sealed",
			func = function()
				local walls = {
					{axis = "x", at = -300, tex = "TOY/WALL"}, {axis = "x", at = 400, sky = true}, {axis = "y", at = -250, sky = true}, {axis = "y", at = 250, sky = true},
					{axis = "z", at = -118, sky = true}, {axis = "z", at = 900, sky = true}
				}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), fakeTrace(walls))

				expect(sealed).to.beFalse()
				expect(box[1] <= -300 and box[1] >= -302).to.beTrue()
				expect(box[4] >= 400).to.beTrue()
			end
		},
		{
			name = "ES.ShellBox: a displacement terrain in the way is passed (gm_flatgrass: the camera is 800 u over the toy's ground) as before",
			func = function()
				local walls = {
					{axis = "z", at = -800, tex = "**displacement**"}, {axis = "z", at = -1500, sky = true}, {axis = "z", at = 900, sky = true},
					{axis = "x", at = -2000, sky = true}, {axis = "x", at = 2000, sky = true}, {axis = "y", at = -2000, sky = true}, {axis = "y", at = 2000, sky = true}
				}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), fakeTrace(walls))

				expect(sealed).to.beTrue()
				expect(box[3] <= -1500).to.beTrue()
			end
		},
		{
			name = "ES.ShellBox: a nodraw slab under the toy's displacement ground closes the room too (gm_flatgrass measured: displacement at -800, nodraw at -831, sky on the four sides and the top)",
			func = function()
				local walls = {
					{axis = "z", at = -800, tex = "**displacement**"}, {axis = "z", at = -831, tex = "TOOLS/TOOLSNODRAW"}, {axis = "z", at = 900, sky = true},
					{axis = "x", at = -2000, sky = true}, {axis = "x", at = 2000, sky = true}, {axis = "y", at = -2000, sky = true}, {axis = "y", at = 2000, sky = true}
				}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), fakeTrace(walls))

				expect(sealed).to.beTrue()
				expect(box[3] <= -831 and box[3] >= -895).to.beTrue()
			end
		},
		{
			name = "ES.ShellBox: a direction with no hit at all gives no box (nothing to exclude)",
			func = function()
				expect(ES.ShellBox(Vector(0, 0, 0), fakeTrace({{axis = "x", at = 100, sky = true}}))).to.beNil()
			end
		},
		{
			name = "NP.SkyboxBoxes: no box = no exclusion; a box with no trusted point inside is kept; a spawn or a ground node inside drops it (a map that plays IN its sky room keeps it), and says why",
			func = function()
				local box = {-100, -100, 900, 100, 100, 1100}

				expect(NP.SkyboxBoxes(nil, {{0, 0, 0}})).to.beNil()

				local kept = NP.SkyboxBoxes(box, {{500, 500, 0}, {0, 0, 0}})

				expect(#kept).to.equal(1)
				expect(kept[1][3]).to.equal(900)

				local none, why = NP.SkyboxBoxes(box, {{500, 500, 0}, {0, 0, 1000}})

				expect(none).to.beNil()
				expect(type(why)).to.equal("string")
				expect(#NP.SkyboxBoxes(box, {})).to.equal(1)
			end
		},
		{
			name = "NP.CollectSpec: the ground nodes in the room of the 3D skybox keep it only on a map with no spawn (gm_fugu_lawson, 2026-12-29: 1 669 nodes of a graph made by a machine, 215 areas in the toy)",
			func = function()
				local real, spawns, nodes, open = ES.SkyboxBox, NP.SpawnPoints, NP.GroundNodes, file.Open
				local box = {-100, -100, 900, 100, 100, 1100}
				local ok, err = pcall(function()
					ES.SkyboxBox = function() return box, true end
					NP.GroundNodes = function() return {{0, 0, 1000}} end
					file.Open = function() return {Close = function() end} end

					NP.SpawnPoints = function() return {{500, 500, 0}} end
					expect((NP.CollectSpec({skybox = true, bspSeeds = false}).exclude or {})[1]).to.equal(box)
					NP.SpawnPoints = function() return {{0, 0, 1000}} end
					expect(NP.CollectSpec({skybox = true, bspSeeds = false}).exclude).to.beNil()
					NP.SpawnPoints = function() return {} end
					expect(NP.CollectSpec({skybox = true, bspSeeds = false}).exclude).to.beNil()
				end)

				ES.SkyboxBox, NP.SpawnPoints, NP.GroundNodes, file.Open = real, spawns, nodes, open
				assert(ok, err)
			end
		},
		{
			name = "NP.SkyboxFor: the engine's box and its `sealed` flag are both read (a sealed box is used, an unsealed one is not), opts.skybox = false and the convar at 0 give none",
			func = function()
				local real = ES.SkyboxBox
				local cv = GetConVar("navmeshng_navgen_skybox")
				local old = cv:GetString()
				local box = {-100, -100, 900, 100, 100, 1100}
				local ok, err = pcall(function()
					ES.SkyboxBox = function() return box, true end

					local used = NP.SkyboxFor({skybox = true}, {{500, 500, 0}})

					expect(used and used[1]).to.equal(box)

					ES.SkyboxBox = function() return box, false end

					local no, why = NP.SkyboxFor({skybox = true}, {})

					expect(no).to.beNil()
					expect(why).to.exist()

					ES.SkyboxBox = function() return box, true end
					expect(NP.SkyboxFor({skybox = false}, {})).to.beNil()
					cv:SetString("0")
					expect(NP.SkyboxFor({}, {})).to.beNil()
					cv:SetString("1")
					expect(NP.SkyboxFor({}, {})).to.exist()
				end)

				ES.SkyboxBox = real
				cv:SetString(old)
				assert(ok, err)
			end
		},
		{
			name = "NG.Sample without opt.exclude is what it was: the same cells and the same number of body tests; an exclusion box far from the floor changes nothing and refuses nothing",
			func = function()
				local function counted()
					local W = world()
					local n = 0
					local f = W.fits

					W.fits = function(x, y, z) n = n + 1 return f(x, y, z) end

					return W, function() return n end
				end

				local W1, n1 = counted()
				local G1 = NG.Sample(W1, {{13, 130, 0}})
				local W2, n2 = counted()
				local G2 = NG.Sample(W2, {{13, 130, 0}}, {exclude = {{-9000, -9000, 5000, 9000, 9000, 6000}}})

				expect(G2.count).to.equal(G1.count)
				expect(n2()).to.equal(n1())
				expect(G2.skyRefused).to.equal(0)
				expect(G2.seedsSky).to.equal(0)
			end
		},
		{
			name = "NG.Sample refuses the cells inside a box: the flood stops at its wall (cells x < 260 only), the refusals are counted, and the seeds inside start no flood",
			func = function()
				local box = {260, -50, -10, 600, 400, 10}
				local G = NG.Sample(world(), {{13, 130, 0}}, {exclude = {box}})

				expect(cellAt(G, 130, 130)).to.exist()
				expect(cellAt(G, 455, 130)).to.beNil()

				for c = 1, G.count do
					expect(NG.CellXY(G, c) < 260).to.beTrue()
				end

				expect(G.skyRefused > 0).to.beTrue()

				local G2 = NG.Sample(world(), {{400, 130, 0}, {13, 130, 0}}, {exclude = {box}})

				expect(G2.seedsSky).to.equal(1)
				expect(G2.seedsUsed).to.equal(1)
				expect(cellAt(G2, 455, 130)).to.beNil()
			end
		},
		{
			name = "NG.Sample: a box that holds every seed gives no cell and no crash (the caller reports it)",
			func = function()
				local G = NG.Sample(world(), {{400, 130, 0}, {300, 60, 0}}, {exclude = {{200, -50, -10, 600, 400, 10}}})

				expect(G.count).to.equal(0)
				expect(G.seedsSky).to.equal(2)
			end
		},
		{
			name = "NG.Sample: a box is only a box: the floor above or below it (another z) is still meshed",
			func = function()
				local G = NG.Sample(world(), {{13, 130, 0}}, {exclude = {{-9000, -9000, 500, 9000, 9000, 1500}}})

				expect(cellAt(G, 455, 130)).to.exist()
				expect(G.skyRefused).to.equal(0)
			end
		},
		{
			name = "NG.Sample: the world the later passes see (G.sampleWorld) refuses the box too",
			func = function()
				local G = NG.Sample(world(), {{13, 130, 0}}, {exclude = {{260, -50, -10, 600, 400, 10}}})

				expect(G.sampleWorld).to.exist()
				expect(G.sampleWorld.fits(455, 130, 0)).to.beFalse()
				expect(G.sampleWorld.fits(130, 130, 0)).to.beTrue()
			end
		},
		{
			name = "NG.BuildSeeds with exclude: the floor points (BSP) and the lattice probes inside a box are not seeds, a spawn inside one still is, the count is in stats.excluded",
			func = function()
				local box = {300, -50, -10, 600, 400, 10}
				local seeds, st = NG.BuildSeeds(world(), {
					spawns = {{400, 130, 0}},
					floorPoints = {{100, 130, 0}, {450, 130, 0}, {500, 200, 0}},
					exclude = {box}
				})
				local inBox, outBox = 0, 0

				for _, s in ipairs(seeds) do
					if s[1] >= 300 then inBox = inBox + 1 else outBox = outBox + 1 end
				end

				expect(inBox).to.equal(1) -- the spawn only
				expect(outBox).to.equal(1)
				expect(st.excluded).to.equal(2)
			end
		},
		{
			name = "NG.BuildSeeds: without exclude the same call keeps every floor point (stats.excluded 0)",
			func = function()
				local seeds, st = NG.BuildSeeds(world(), {floorPoints = {{100, 130, 0}, {450, 130, 0}, {500, 200, 0}}})

				expect(#seeds).to.equal(3)
				expect(st.excluded).to.equal(0)
			end
		},
		{
			name = "NG.GridSeeds with exclude: the toy floor (z 1000, in the box) is no seed, the map's floor under it is still found, and the stats count the toy floors left out",
			func = function()
				local bounds = {x0 = 0, y0 = 0, x1 = 520, y1 = 260, top = 2000}
				local plain = NG.GridSeeds(twoFloors(), bounds, {spacing = 200, maxFloors = 2})
				local skipped, st = NG.GridSeeds(twoFloors(), bounds, {spacing = 200, maxFloors = 2, exclude = {{-9000, -9000, 900, 9000, 9000, 1100}}})
				local top, low = 0, 0

				for _, s in ipairs(plain) do if s[3] > 500 then top = top + 1 else low = low + 1 end end

				expect(top > 0).to.beTrue()
				expect(low > 0).to.beTrue()

				for _, s in ipairs(skipped) do
					expect(s[3] < 500).to.beTrue()
				end

				expect(#skipped).to.equal(low)
				expect(st.excluded).to.equal(top)
			end
		},
		{
			name = "NG.GridSeeds with exclude: the toy still uses up the probe's floor budget as before (maxFloors 1: the toy floor is the probe's one floor, the map's floor under it is not looked for), so the real map's lattice seeds are what they were",
			func = function()
				local bounds = {x0 = 0, y0 = 0, x1 = 520, y1 = 260, top = 2000}
				local plain = NG.GridSeeds(twoFloors(), bounds, {spacing = 200, maxFloors = 1})
				local skipped, st = NG.GridSeeds(twoFloors(), bounds, {spacing = 200, maxFloors = 1, exclude = {{-9000, -9000, 900, 9000, 9000, 1100}}})

				expect(#plain > 0).to.beTrue()

				for _, s in ipairs(plain) do expect(s[3] > 500).to.beTrue() end

				expect(#skipped).to.equal(0)
				expect(st.excluded).to.equal(#plain)
			end
		},
		{
			name = "NP.PlanMesh with spec.exclude: the plan of a world with a toy floor in a box has no cell in the box, and fewer cells and areas than the same plan without the exclusion",
			func = function()
				local W = twoFloors()
				local spec = {spawns = {{13, 130, 0}}, floorPoints = {{300, 130, 1000}, {260, 130, 0}}}
				local plain = NP.PlanMesh(W, spec, {cell = 26})
				local spec2 = {spawns = {{13, 130, 0}}, floorPoints = {{300, 130, 1000}, {260, 130, 0}}, exclude = {{-9000, -9000, 900, 9000, 9000, 1100}}}
				local cut = NP.PlanMesh(W, spec2, {cell = 26})

				expect(plain).to.exist()
				expect(cut).to.exist()
				expect(cut.stats.cells < plain.stats.cells).to.beTrue()
				expect(cut.stats.seedsSky).to.exist()

				for c = 1, cut.G.count do
					expect(cut.G.zv[c] < 500).to.beTrue()
				end
			end
		},
		{
			name = "convar navmeshng_navgen_skybox exists, default 1 (ON: nobody walks in the toy room; the numbers are in its help); a mesh made without it has another cache signature; the output changed: GEN_VERSION 10",
			func = function()
				local cv = GetConVar("navmeshng_navgen_skybox")

				expect(cv).to.exist()
				expect(cv:GetDefault()).to.equal("1")
				expect(NP.GEN_VERSION >= 10).to.beTrue()

				local old = cv:GetString()

				cv:SetString("1")
				local on = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16
				cv:SetString("0")
				local off = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16
				cv:SetString(old)

				expect(on ~= off).to.beTrue()
			end
		}
	}
})
