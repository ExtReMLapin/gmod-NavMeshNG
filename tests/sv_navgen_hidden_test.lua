-- A seed on a floor that the map does not draw (nodraw) starts no flood. The floor is still walked on when another seed leads to it. GLuaTest format, server realm, pure.
local NG

-- a flat floor at z = 0 in the box [0, 520] x [0, 260], not drawn for x >= from (sky: it is the sky that closes the map)
local function world(from, sky)
	local W = {}

	function W.fits(x, y, z) return x >= 13 and x <= 507 and y >= 13 and y <= 247 and math.abs(z) < 1 end
	function W.floor(x, y, zHint) return math.abs(zHint) < 20 and 0 or nil end
	function W.below() return 0, true end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end
	function W.hidden(x) return x >= from, sky and x >= from end

	return W
end

return ({
	groupName = "NavMeshNG navmesh generator: no seed on an invisible floor",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
	end,
	cases = {
		{
			name = "a lattice seed on it starts nothing and is counted",
			func = function()
				local G = NG.Sample(world(0), {{260, 130, 0}})

				expect(G.count).to.equal(0)
				expect(G.seedsHidden).to.equal(1)
			end
		},
		{
			name = "a spawn on it starts the flood",
			func = function()
				expect(NG.Sample(world(0), {{260, 130, 0, true}}).count > 0).to.beTrue()
			end
		},
		{
			name = "a ground node under the terrain that falls to it starts nothing (gm_lakeview: a node 146 u over the slab under the map, 3700 x 740 u of mesh); a node that stands on it does, and so does a spawn over it: the player falls there",
			func = function()
				local function cells(W, spec)
					local seeds = NG.BuildSeeds(W, spec)
					expect(#seeds).to.equal(1)

					return NG.Sample(W, seeds)
				end

				local G = cells(world(0), {nodes = {{260, 130, 146}}})
				expect(G.count).to.equal(0)
				expect(G.seedsHidden).to.equal(1)
				expect(cells(world(0), {nodes = {{260, 130, 16}}}).count > 0).to.beTrue()
				expect(cells(world(0), {spawns = {{260, 130, 146}}}).count > 0).to.beTrue()
				expect(cells(world(1000), {nodes = {{260, 130, 146}}}).count > 0).to.beTrue() -- a floor one sees: as before
				expect(NavMeshNG.NavPrep.GEN_VERSION >= 22).to.beTrue()
			end
		},
		{
			name = "the sky under the map: a ground node that stands on it starts nothing (gm_fugu_lawson, 2026-12-29: its nodes were put every 256 u, on the sky too), a spawn does",
			func = function()
				local W = world(0, true)
				local G = NG.Sample(W, (NG.BuildSeeds(W, {nodes = {{260, 130, 16}}})))
				expect(G.count).to.equal(0)
				expect(G.seedsHidden).to.equal(1)
				expect(NG.Sample(W, (NG.BuildSeeds(W, {spawns = {{260, 130, 16}}}))).count > 0).to.beTrue()
			end
		},
		{
			name = "it is walked on from the visible floor beside it",
			func = function()
				local G = NG.Sample(world(260), {{39, 130, 0}})

				expect(NG.Find(G, math.floor(455 / G.cell + 0.5), math.floor(130 / G.cell + 0.5), 0)).to.exist()
			end
		},
		{
			-- d2_coast_11, 7200 -12192 2112: the engine's trace gives a terrain the flags of its texture, nodraw too, and the game draws it all the same
			name = "NG.TraceWorld: a terrain with a nodraw texture is drawn, under a clip too; a brush with it is not, and the sky stays the sky",
			func = function()
				local plain = util.TraceLine
				local texture, sky, clip = "TOOLS/TOOLSNODRAW", false, false

				util.TraceLine = function(t)
					local out = t.output
					out.StartSolid, out.Hit, out.HitNormal = false, true, Vector(0, 0, 1)
					local onClip = clip and bit.band(t.mask, CONTENTS_MONSTERCLIP) ~= 0
					out.HitPos = Vector(t.start.x, t.start.y, onClip and 100 or 99)
					out.Contents = onClip and CONTENTS_MONSTERCLIP or CONTENTS_SOLID
					out.HitTexture, out.HitNoDraw, out.HitSky = onClip and "TOOLS/TOOLSNPCCLIP" or texture, not sky, sky and not onClip

					return out
				end

				local ok, err = pcall(function()
					local W = NG.TraceWorld()

					for _, under in ipairs({false, true}) do
						clip = under
						texture, sky = "TOOLS/TOOLSNODRAW", false
						expect(W.hidden(0, 0, 100)).to.beTrue()
						texture = "**displacement**"
						expect(W.hidden(0, 0, 100)).to.beFalse()
						texture, sky = "TOOLS/TOOLSSKYBOX", true
						local hidden, isSky = W.hidden(0, 0, 100)
						expect(hidden).to.beTrue()
						expect(isSky).to.beTrue()
					end
				end)

				util.TraceLine = plain
				if not ok then error(err, 0) end
			end
		}
	}
})
