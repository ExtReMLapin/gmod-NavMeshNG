-- A seed on a floor that the map does not draw (nodraw) starts no flood. The floor is still walked on when another seed leads to it. GLuaTest format, server realm, pure.
local NG

-- a flat floor at z = 0 in the box [0, 520] x [0, 260], not drawn for x >= from
local function world(from)
	local W = {}

	function W.fits(x, y, z) return x >= 13 and x <= 507 and y >= 13 and y <= 247 and math.abs(z) < 1 end
	function W.floor(x, y, zHint) return math.abs(zHint) < 20 and 0 or nil end
	function W.below() return 0, true end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end
	function W.hidden(x) return x >= from end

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
			name = "it is walked on from the visible floor beside it",
			func = function()
				local G = NG.Sample(world(260), {{39, 130, 0}})

				expect(NG.Find(G, math.floor(455 / G.cell + 0.5), math.floor(130 / G.cell + 0.5), 0)).to.exist()
			end
		}
	}
})
