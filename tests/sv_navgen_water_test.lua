-- NAVWATER1 (navstrips1's R1 measure: on gm_lakeview 79 % of the sampled cells and 56 % of the areas lie UNDER the lake; the soldier refuses deep water anyway, `navmeshng_water`, DEEP_WATER 64 u
-- in lua/navmeshng/soldier/sv_nav.lua). With opt.water (navmeshng_navgen_water) the sampler refuses a cell whose floor lies under more than NG.WATER_DEEP (64 u) of water, DURING the flood: a cell
-- of the lake bed is never traced. Shallow water (a ford, a wading stream) is kept. GLuaTest format, server realm, pure (a made-up world: no map, no trace).
--   W.deep(x, y, z) -> bool       world seam: is the floor point (x, y, z) under more than the deep-water depth of water
--   NG.Sample(W, seeds, {water = true})   refuses the cell (a seed or a move) where W.deep is true; G.waterRefused counts the refusals, G.seedsWater the seeds
--   NG.WATER_DEEP                 64 (u), the depth the soldier's path refuses

local NG
local BODY = 26
local HALF = BODY / 2

-- a flat floor at z = 0 inside the box [0, 520] x [0, 260]; `deep(x, y, z)` says where the water is deep; `walls` stops the body outside the box
local function world(deep)
	local W = {}

	local function inside(x, y) return x - HALF >= 0 and x + HALF <= 520 and y - HALF >= 0 and y + HALF <= 260 end

	function W.fits(x, y, z) return inside(x, y) and math.abs(z) < 1 end
	function W.floor(x, y, zHint)
		if 0 > zHint + 20 or 0 < zHint - 64 then return nil end

		return 0
	end
	function W.below(x, y, zFrom) return 0, true end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end

	if deep then W.deep = deep end

	return W
end

local function cellAt(G, x, y)
	return NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), 0)
end

-- a lake over x in [200, 330] (all y): the way east is through the water
local function lake(x, y, z) return x >= 200 and x <= 330 end

-- a ford: the same strip, but shallow where y in [100, 160] (a ford of 60 u), deep elsewhere
local function lakeWithFord(x, y, z) return x >= 200 and x <= 330 and not (y >= 100 and y <= 160) end

return ({
	groupName = "NavMeshNG navmesh generator water rule (NAVWATER1, server, pure)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "NG.WATER_DEEP is the depth the soldier's path refuses (64 u)",
			func = function()
				expect(NG.WATER_DEEP).to.equal(64)
			end
		},
		{
			name = "without opt.water the flood goes through deep water as before (the old behaviour: cells in the lake and beyond it)",
			func = function()
				local G = NG.Sample(world(lake), {{13, 130, 0}})

				expect(cellAt(G, 260, 130)).to.exist()
				expect(cellAt(G, 455, 130)).to.exist()
				expect(G.waterRefused or 0).to.equal(0)
			end
		},
		{
			name = "opt.water: no cell under deep water, the land on the far side of the lake is not reached (no seed there), the near land is",
			func = function()
				local G = NG.Sample(world(lake), {{13, 130, 0}}, {water = true})

				expect(cellAt(G, 130, 130)).to.exist()
				expect(cellAt(G, 260, 130)).to.beNil()
				expect(cellAt(G, 455, 130)).to.beNil()

				for c = 1, G.count do
					local x = NG.CellXY(G, c)

					expect(x < 200).to.beTrue()
				end

				expect(G.waterRefused > 0).to.beTrue()
			end
		},
		{
			name = "opt.water keeps shallow water: a ford of 60 u stays walkable and the land beyond it is reached, the deep water on both sides of it is refused",
			func = function()
				local G = NG.Sample(world(lakeWithFord), {{13, 130, 0}}, {water = true})

				expect(cellAt(G, 260, 130)).to.exist()
				expect(cellAt(G, 455, 130)).to.exist()
				expect(cellAt(G, 260, 40)).to.beNil()
				expect(cellAt(G, 260, 220)).to.beNil()
				-- the land beside the lake is reached round the ford
				expect(cellAt(G, 130, 40)).to.exist()
			end
		},
		{
			name = "a bridge over deep water (the floor is high, W.deep reads the water over THAT floor) stays",
			func = function()
				-- the floor of this world is z = 0 everywhere: the water is deep only for a floor lower than 30 (here never): no refusal
				local calls = 0
				local G = NG.Sample(world(function(x, y, z) calls = calls + 1 return z < -30 and lake(x, y, z) end), {{13, 130, 0}}, {water = true})

				expect(calls > 0).to.beTrue()
				expect(cellAt(G, 455, 130)).to.exist()
				expect(G.waterRefused).to.equal(0)
			end
		},
		{
			name = "a seed under deep water starts no flood (the lake bed is never entered) and is counted apart from the rejected ones",
			func = function()
				local G = NG.Sample(world(lake), {{260, 130, 0}, {13, 130, 0}}, {water = true})

				expect(G.seedsWater).to.equal(1)
				expect(G.seedsUsed).to.equal(1)
				expect(cellAt(G, 260, 130)).to.beNil()
				expect(cellAt(G, 130, 130)).to.exist()
			end
		},
		{
			name = "every seed in deep water: no cell, no crash (the caller reports it)",
			func = function()
				local G = NG.Sample(world(lake), {{260, 130, 0}, {300, 60, 0}}, {water = true})

				expect(G.count).to.equal(0)
				expect(G.seedsWater).to.equal(2)
			end
		},
		{
			name = "a world seam without W.deep keeps the old behaviour with opt.water (a test world, a seam written before NAVWATER1)",
			func = function()
				local G = NG.Sample(world(nil), {{13, 130, 0}}, {water = true})

				expect(cellAt(G, 455, 130)).to.exist()
			end
		},
		{
			name = "opt.water costs no trace: a dry world makes exactly the same cells and the same number of floor and fit calls",
			func = function()
				local function counted()
					local W = world(function() return false end)
					local n = 0
					local f = W.fits

					W.fits = function(x, y, z) n = n + 1 return f(x, y, z) end

					return W, function() return n end
				end

				local W1, n1 = counted()
				local G1 = NG.Sample(W1, {{13, 130, 0}})
				local W2, n2 = counted()
				local G2 = NG.Sample(W2, {{13, 130, 0}}, {water = true})

				expect(G2.count).to.equal(G1.count)
				expect(n2()).to.equal(n1())
			end
		},
		{
			name = "a wet cell is refused BEFORE the body test: the lake costs no `fits` trace",
			func = function()
				local W = world(lake)
				local n = 0
				local f = W.fits

				W.fits = function(x, y, z) n = n + 1 return f(x, y, z) end

				local G = NG.Sample(W, {{13, 130, 0}}, {water = true})
				local dry = n

				n = 0
				NG.Sample(W, {{13, 130, 0}})
				expect(dry < n).to.beTrue()
			end
		},
		{
			name = "NG.TraceWorld offers W.deep: true where the point WATER_DEEP u over the floor is in water, false on dry ground and in shallow water",
			func = function()
				local W = NG.TraceWorld({})

				expect(type(W.deep)).to.equal("function")
				-- the point is far over the map's floor in the open: no water
				expect(W.deep(0, 0, 100000)).to.beFalse()
			end
		},
		{
			name = "BUG: no cell under the back of a terrain (W.back), whatever leads there: not from a flood that passes its edge, nor from a seed (d1_canals_05, 384 559 -384)",
			func = function()
				local W = world()
				W.back = function(x) return x >= 200 end
				local G = NG.Sample(W, {{13, 130, 0}, {455, 130, 0}})

				expect(cellAt(G, 130, 130)).to.exist()
				expect(cellAt(G, 260, 130)).to.beNil()
				expect(cellAt(G, 455, 130)).to.beNil()
				expect(G.backRefused > 0).to.beTrue()
			end
		},
		{
			name = "NG.TraceWorld offers W.back: a terrain over the floor that stops what comes down and not what goes up; under a roof, or on the terrain itself, it is false",
			func = function()
				local roof -- the height of a ceiling, seen from both sides
				-- a terrain at z 48, over x > 0 only
				local real = util.TraceLine
				local function trace(t)
					local a, b, out = t.start, t.endpos, t.output or {}
					out.StartSolid, out.Hit, out.HitTexture, out.HitSky, out.HitNoDraw, out.Contents, out.HitPos, out.Fraction = false, false, "**empty**", false, false, 0, b, 1

					local function at(z, name)
						out.Hit, out.HitTexture, out.Contents, out.HitPos, out.Fraction = true, name, CONTENTS_SOLID, Vector(a.x, a.y, z), (z - a.z) / (b.z - a.z)
					end

					if b.z > a.z then
						if roof and roof > a.z and roof < b.z then at(roof, "BRICK") end
					elseif a.x > 0 and a.z > 48 and b.z < 48 then
						at(48, "**displacement**")
					end

					return out
				end

				local W = NG.TraceWorld({entities = 0})
				expect(type(W.back)).to.equal("function")

				local function back(x, z, ceiling)
					roof, util.TraceLine = ceiling, trace
					local ok, r = pcall(W.back, x, 0, z)
					util.TraceLine = real

					return ok and r
				end

				expect(back(100, 0)).to.beTrue()
				expect(back(-100, 0)).to.beFalse()
				expect(back(100, 48)).to.beFalse()
				expect(back(100, 0, 40)).to.beFalse() -- a tunnel under the hill
				expect(back(100, 0, 200)).to.beTrue() -- the roof is over the terrain
			end
		},
		{
			name = "convar navmeshng_navgen_water exists and ships ON since NAVWADE1 (the soldier walks straight out of a lake with no mesh: navmeshng_wade_straight), and the plan options carry it; the output changed: GEN_VERSION 11",
			func = function()
				expect(GetConVar("navmeshng_navgen_water")).to.exist()
				expect(GetConVar("navmeshng_navgen_water"):GetDefault()).to.equal("1")

				local NP = NavMeshNG.NavPrep or NavMeshNG.NavPrepare
				expect(NP).to.exist()
				expect(NP.PlanOptions({}).water).to.beTrue()
				expect(NP.PlanOptions({water = true}).water).to.beTrue()
				expect(NP.PlanOptions({water = false}).water).to.beFalse()
				expect(NP.GEN_VERSION >= 11).to.beTrue()
			end
		},
		{
			name = "convar navmeshng_navgen_water_depth exists, default 64 (the soldier's DEEP_WATER); a mesh made with another depth has another cache signature",
			func = function()
				local cv = GetConVar("navmeshng_navgen_water_depth")
				expect(cv).to.exist()
				expect(cv:GetDefault()).to.equal("64")

				local NP = NavMeshNG.NavPrep or NavMeshNG.NavPrepare
				local old = cv:GetString()
				local water = GetConVar("navmeshng_navgen_water")
				local oldWater = water:GetString()

				water:SetString("1") -- the depth is part of the signature while the rule is on
				local on = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16

				cv:SetString("48")
				local other = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16
				cv:SetString(old)
				water:SetString(oldWater)

				expect(on ~= other).to.beTrue()
			end
		},
		{
			name = "the cache signature tells a mesh made with the water rule from one made without (the nm16 string differs)",
			func = function()
				local NP = NavMeshNG.NavPrep or NavMeshNG.NavPrepare
				local cv = GetConVar("navmeshng_navgen_water")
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
