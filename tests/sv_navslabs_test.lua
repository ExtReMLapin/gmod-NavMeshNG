-- NG.DropSlabs (sv_navgen_slabs.lua): no mesh on the large solid blocks a map does not draw (ep2_outland_10a, ep2_outland_12: owner, 2026-12-29), and what is kept all the same. GLuaTest format, server realm, one frame.

local NG

-- a street of 200 x 400 u one sees, then a slab nobody sees to x = far
local function world(far, wide)
	local W = {}
	W.floor = function(x, y, z) if x >= 0 and y >= 0 and x <= far and y <= 400 and (x < 200 or y <= (wide or 400)) and math.abs(z) < 60 then return 0 end end
	W.fits = function(x, y) return W.floor(x, y, 0) ~= nil end
	W.sweep = function() return true end
	W.hidden = function(x) return x >= 200, false end

	return W
end

local function sample(W, more, boxes)
	local seeds = {{60, 60, 0, true}}

	for _, s in ipairs(more or {}) do seeds[#seeds + 1] = s end

	local G = NG.Sample(W, seeds, {cell = 13})
	local all = G.count
	local st = NG.DropSlabs(W, G, {seeds = seeds, boxes = boxes})

	return G, st, all
end

return {
	groupName = "NavMeshNG slabs that are not drawn (server)",
	beforeAll = function() NG = NavMeshNG.Require("NavGen") end,
	cases = {
		{
			name = "the slab goes, the street stays whole: no hole in the cells, no move towards the slab, no body fits there for the passes after the flood",
			func = function()
				local W = world(900)
				local G, st, all = sample(W)
				expect(st.dropped).to.equal(1)
				expect(G.count).to.equal(16 * 31)
				expect(all).to.equal(70 * 31)
				expect(st.cells).to.equal(all - G.count)

				for c = 1, G.count do
					expect(G.ix[c] * 13 < 200).to.beTrue()
					expect(NG.Find(G, G.ix[c], G.iy[c], 0)).to.equal(c)
					expect(bit.band(G.dirs[c], 1) == 0).to.equal(G.ix[c] == 15)
				end

				expect(G.ix[G.count + 1]).to.beNil()
				expect(G.sampleWorld.fits(100, 100, 0)).to.beTrue()
				expect(G.sampleWorld.fits(300, 100, 0)).to.beFalse()
				expect(NG.Rectangles(G).count).to.equal(1)
			end
		},
		{
			name = "the tables that know few cells (crouch, no merge) are written for these cells only: a write of nothing into a full one makes the game count it again, 22 s in one frame on ep2_outland_12",
			func = function()
				local W, seeds, empty = world(900), {{60, 60, 0, true}}, 0
				local G = NG.Sample(W, seeds, {cell = 13})
				local first, last = NG.Find(G, 5, 5, 0), NG.Find(G, 60, 5, 0)
				G.cr = setmetatable({[first] = true, [last] = true}, {__newindex = function(t, k, v) if v == nil then empty = empty + 1 else rawset(t, k, v) end end})
				NG.DropSlabs(W, G, {seeds = seeds})
				expect(empty).to.equal(0)
				expect(table.Count(G.cr)).to.equal(1)
				expect(G.cr[NG.Find(G, 5, 5, 0)]).to.beTrue()
				expect(G.crouchCells).to.equal(1)
			end
		},
		{
			name = "a real floor of this material is kept: a small one, one with enough spawns or nodes on it, one with something drawn over half of it",
			func = function()
				local function kept(W, more, boxes) return (select(2, sample(W, more, boxes))).dropped == 0 end
				local W = world(900)
				local node, other = {500, 200, 0, true}, {700, 200, 0, true}
				expect(kept(world(300, 120))).to.beTrue()
				expect(kept(W, {node, other})).to.beTrue()
				expect(kept(W, {node})).to.beFalse() -- 283 000 u^2 for one
				expect(kept(W, {node, {700, 200, 0, true, nil, nil, true}})).to.beFalse() -- a node that fell there
				expect(kept(W, nil, {{190, -10, -20, 700, 500, 0}})).to.beTrue()
				expect(kept(W, nil, {{190, -10, -20, 400, 500, 0}})).to.beFalse()
				expect(kept(W, nil, {{190, -10, -20, 700, 500, 200, solid = true}})).to.beFalse() -- a tree
				expect(kept(W, nil, {{190, -10, -20, 700, 500, -2, solid = true}})).to.beTrue() -- a floor made of a model
				expect(kept(W, nil, {{190, -10, 300, 700, 500, 400}})).to.beFalse() -- far over it

				local drawn = {}

				for x = 264, 700, 128 do
					for y = 64, 400, 128 do drawn[#drawn + 1] = {x, y, -2, false, true} end
				end

				expect(kept(W, drawn)).to.beTrue()
			end
		},
		{
			name = "NP.PlanMesh: no area on the slab; a world that does not tell what is drawn is left as it was",
			func = function()
				local W = world(900)
				local spec = {seeds = {{60, 60, 0, true}}, surface = 400000}
				local opt = {cell = 13, cap = 100000, nudge = true, edgeReach = true, edgeRows = true, decomp = "best"}
				local p, why = NavMeshNG.NavPrep.PlanMesh(W, spec, opt)
				expect(why).to.beNil()

				for r = 1, p.R.count do
					local _, _, x1 = NG.Bounds(p.G, p.R, p.L, r)
					expect(x1 < 215).to.beTrue()
				end

				expect(p.stats.slabCells > 1000).to.beTrue()
				W.hidden = nil
				p = NavMeshNG.NavPrep.PlanMesh(W, spec, opt)
				expect(p.G.count).to.equal(70 * 31)
			end
		},
	}
}
