-- Seeds for the ENGINE generator (navmesh.BeginGeneration) planned by lua/navmeshng/navgen/sv_engineseeds.lua (a development tool like sv_navgen.lua, not loaded by
-- the addon; used by tools/gen_start.lua and the headless pipeline). GLuaTest format, server realm, pure: the world is a small table of functions.
-- Why (fg1): every spawn of gm_flatgrass stands on a concrete platform 2048 u wide and 512 u above the grass field; the
-- engine floods only from its seeds and never drops more than DeathDrop (200 u), so the field (99.6 % of the map) is never sampled: 52 areas instead of 853.
-- A lattice of floor probes over the world bounds (mode "starts+grid", option) seeds the field too.

local ES, NG

-- the gm_flatgrass shape, scaled: a field at z = 0 from -4000 to 4000, a solid platform [-1024, 1024] x [-1024, 1024] from z = 0 to 512 on it
local PLAT = {-1024, -1024, 1024, 1024, 0, 512}

local function inside(b, x, y)
	return x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4]
end

local function flatgrass()
	local W = {}

	-- the highest floor at most 20 u above the hint and at most 64 u below it (the real seam's window)
	function W.floor(x, y, zHint)
		local z = inside(PLAT, x, y) and PLAT[6] or 0

		if z > zHint + 20 or z < zHint - 64 then
			return nil
		end

		return z
	end

	function W.fits(x, y, z)
		return not (inside(PLAT, x, y) and z < PLAT[6])
	end

	function W.below(x, y, zFrom)
		if inside(PLAT, x, y) then
			if zFrom > PLAT[5] and zFrom < PLAT[6] then
				return nil, "solid"
			end

			if zFrom >= PLAT[6] then
				return PLAT[6], true
			end

			return nil, "none" -- under the platform: the field is inside the box
		end

		if zFrom >= 0 then
			return 0, true
		end

		return nil, "none"
	end

	return W
end

local SPAWNS = {{-512, 0, 513}, {0, 0, 513}, {512, 0, 513}}
local BOUNDS = {x0 = -4000, y0 = -4000, x1 = 4000, y1 = 4000, top = 600}

-- a stand-in for the navmesh library that checks its arguments and records the calls
local function stubNav()
	local S = {calls = {}}

	function S.ClearWalkableSeeds()
		S.calls[#S.calls + 1] = {"clear"}
	end

	function S.AddWalkableSeed(pos, normal)
		assert(isvector(pos), "AddWalkableSeed: pos is not a Vector")
		assert(isvector(normal), "AddWalkableSeed: normal is not a Vector")
		S.calls[#S.calls + 1] = {"add", pos, normal}
	end

	return S
end

local function countAt(seeds, z)
	local n = 0

	for i = 1, #seeds do
		if math.abs(seeds[i][3] - z) < 0.5 then n = n + 1 end
	end

	return n
end

return ({
	groupName = "NavMeshNG engine generator seeds (server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_engineseeds.lua")
		NG, ES = NavMeshNG.NavGen, NavMeshNG.EngineSeeds
	end,
	cases = {
		{
			name = "fg1 the gm_flatgrass cause: spawn seeds all land on the platform, none on the field below it",
			func = function()
				local seeds, st = ES.Plan(flatgrass(), {mode = "starts", spawns = SPAWNS})

				expect(#seeds).to.equal(3)
				expect(countAt(seeds, 512)).to.equal(3)
				expect(countAt(seeds, 0)).to.equal(0)
				expect(st.spawns).to.equal(3)
				expect(st.grid).to.equal(0)
			end
		},
		{
			name = "fg1 mode starts+grid: the spawns first (the engine floods from the first seed), then lattice seeds on the field AND on the platform",
			func = function()
				local seeds, st = ES.Plan(flatgrass(), {mode = "starts+grid", spawns = SPAWNS, bounds = BOUNDS, spacing = 1000})

				for i = 1, 3 do
					expect(seeds[i][1]).to.equal(SPAWNS[i][1])
					expect(seeds[i][3]).to.equal(512)
				end

				-- 8 x 8 probes at -3500 .. 3500: 4 of them on the platform (+-500), 60 on the field
				expect(st.probes).to.equal(64)
				expect(countAt(seeds, 0)).to.equal(60)
				expect(countAt(seeds, 512)).to.equal(3 + 4)
				expect(st.grid).to.equal(64)
			end
		},
		{
			name = "fg1 mode grid alone has no spawn seed; ain and both still read the nodes; an unknown mode is refused",
			func = function()
				local W = flatgrass()
				local g = ES.Plan(W, {mode = "grid", spawns = SPAWNS, bounds = BOUNDS, spacing = 1000})

				expect(#g).to.equal(64)
				expect(countAt(g, 0)).to.equal(60)

				local nodes = {{2000, 2000, 1}, {-3000, 100, 1}}
				local a, sa = ES.Plan(W, {mode = "ain", spawns = SPAWNS, nodes = nodes})

				expect(#a).to.equal(2)
				expect(sa.nodes).to.equal(2)
				expect(sa.spawns).to.equal(0)

				local b = ES.Plan(W, {mode = "both", spawns = SPAWNS, nodes = nodes})

				expect(#b).to.equal(5)

				local bad, why = ES.Plan(W, {mode = "everything"})

				expect(bad).to.beNil()
				expect(why).to.equal("unknown seed mode: everything")
			end
		},
		{
			name = "fg1 a lattice with no bounds is refused (the caller must give the world bounds); spacing under 50 u is refused (millions of seeds)",
			func = function()
				local W = flatgrass()
				local s1, w1 = ES.Plan(W, {mode = "starts+grid", spawns = SPAWNS})

				expect(s1).to.beNil()
				expect(w1).to.equal("grid seeds need bounds")

				local s2, w2 = ES.Plan(W, {mode = "grid", bounds = BOUNDS, spacing = 10})

				expect(s2).to.beNil()
				expect(w2).to.equal("grid spacing must be at least 50")
			end
		},
		{
			name = "fg1 spec.exclude boxes drop the LATTICE seeds inside them (the 3D skybox: gm_flatgrass has displacement terrain at z = -15840) but never a spawn seed",
			func = function()
				-- a box around the field quarter x > 0, y > 0 (z from -10 to 10) and one around the middle spawn
				local ex = {{0, 0, -10, 4000, 4000, 10}, {-100, -100, 400, 100, 100, 600}}
				local all = ES.Plan(flatgrass(), {mode = "starts+grid", spawns = SPAWNS, bounds = BOUNDS, spacing = 1000})
				local seeds, st = ES.Plan(flatgrass(), {mode = "starts+grid", spawns = SPAWNS, bounds = BOUNDS, spacing = 1000, exclude = ex})

				-- probes at x, y in {500, 1500, 2500, 3500}: 16, of which (500, 500) is on the platform (z = 512, above the box)
				expect(st.excluded).to.equal(15)
				expect(#seeds).to.equal(#all - 15)
				expect(countAt(seeds, 512)).to.equal(7)

				for i = 1, 3 do
					expect(seeds[i][1]).to.equal(SPAWNS[i][1])
				end

				for i = 4, #seeds do
					local s = seeds[i]

					expect(s[1] > 0 and s[2] > 0 and s[3] < 10).to.beFalse()
				end
			end
		},
		{
			name = "fg1 Apply clears the engine's seed list first, then adds every seed in order as Vectors with an up normal",
			func = function()
				local S = stubNav()
				local n = ES.Apply({{1, 2, 3}, {4, 5, 6}}, S)

				expect(n).to.equal(2)
				expect(#S.calls).to.equal(3)
				expect(S.calls[1][1]).to.equal("clear")
				expect(S.calls[2][2]).to.equal(Vector(1, 2, 3))
				expect(S.calls[3][2]).to.equal(Vector(4, 5, 6))
				expect(S.calls[2][3]).to.equal(Vector(0, 0, 1))
			end
		}
	}
})
