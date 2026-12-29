-- The tops of the static props as seeds of the flood (owner, 2026-12-29, gm_white_forest_valley: a tower, a rock of 180 x 500 u and the second of two rocks had floor and no area). They are in no face of the map,
-- so only a probe of the lattice (every 400 u) or a walk from the floor beside them found them. NavBsp.PropBoxes: the boxes of the props with room for a group that NG.Keep keeps; NG.BuildSeeds spec.propSource:
-- lines down in each box. Pure (a fake world), but the last case.

local NG, NB, NP
local HALF, STEP = 13, 18
local undo = {}

local function stub(t, name, fn)
	undo[#undo + 1] = {t, name, t[name]}
	t[name] = fn
end

-- floors {x0, y0, x1, y1, z, steep}: the highest one under the line; walls {x0, y0, z0, x1, y1, z1}: a body does not fit in them, a line that starts in one is in solid
local function world(floors, walls, below)
	local W = {lines = 0}

	local function top(x, y, hi, lo)
		local best

		for _, f in ipairs(floors) do
			if x >= f[1] and x <= f[3] and y >= f[2] and y <= f[4] and f[5] <= hi and f[5] >= lo and (not best or f[5] > best[5]) then best = f end
		end

		return best
	end

	function W.floor(x, y, z)
		local f = top(x, y, z + 20, z - 64)

		return f and not f.steep and f[5] or nil
	end

	function W.below(x, y, from)
		W.lines = W.lines + 1

		for _, b in ipairs(walls or {}) do
			if x > b[1] and x < b[4] and y > b[2] and y < b[5] and from > b[3] and from < b[6] then return nil, "solid" end
		end

		local f = top(x, y, from, -1e9)
		if not f then return nil, "none" end

		return f[5], not f.steep
	end

	-- the body is stopped by a wall, and by the side of a floor that is higher than a step
	function W.fits(x, y, z)
		for _, b in ipairs(walls or {}) do
			if b[6] > z + STEP and b[3] < z + 72 and x + HALF > b[1] and x - HALF < b[4] and y + HALF > b[2] and y - HALF < b[5] then return false end
		end

		for _, f in ipairs(floors) do
			if f[5] > z + STEP and (f.bottom or -1e9) < z + 72 and x + HALF > f[1] and x - HALF < f[3] and y + HALF > f[2] and y - HALF < f[4] then return false end
		end

		return true
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 0, 8 do
			local t = i / 8

			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + 1 + (bz - az) * t) then return false end
		end

		return true
	end

	return W
end

local function at(G, x, y, z) return NG.Find(G, math.floor(x / G.cell + 0.5), math.floor(y / G.cell + 0.5), z) end

local function source(boxes) return function() return boxes, {props = #boxes} end end

local function build(W, spec, opt)
	opt = opt or {cell = 13}
	local seeds, st = NG.BuildSeeds(W, spec, opt)

	return NG.Sample(W, seeds, opt), seeds, st
end

local GROUND = {-200, -200, 600, 600, 0}

-- one static prop, as NB.StaticProps gives it
local function prop(t)
	local p = {model = "a.mdl", x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0, solid = 6, version = 10}
	for k, v in pairs(t) do p[k] = v end

	return p
end

local function boxesOf(list, lo, hi)
	stub(NB, "StaticProps", function() return list end)

	return NB.PropBoxes(function() end, {box = function() return lo, hi end})
end

return {
	groupName = "seeds on the tops of the static props",
	beforeAll = function()
		NG, NB, NP = NavMeshNG.Require("NavGen"), NavMeshNG.Require("NavBsp"), NavMeshNG.NavPrep
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i][1][undo[i][2]] = undo[i][3] end

		undo = {}
	end,
	cases = {
		{
			name = "a tower that nothing walks onto has floor cells once its box is given, none before; the ground is the same",
			func = function()
				local W = world({GROUND, {300, 300, 420, 420, 500}})
				local spec = {spawns = {{0, 0, 0}}}
				local before = build(W, spec)
				expect(at(before, 360, 360, 500)).to.beNil()

				spec.propSource = source({{300, 300, -10, 420, 420, 500}})
				local G, _, st = build(W, spec)
				expect(at(G, 360, 360, 500)).to.exist()
				expect(st.props > 0).to.beTrue()
				expect(st.propStats.props).to.equal(1)

				-- the cells of the other seeds come first and are the same ones
				for c = 1, before.count do
					expect(G.ix[c] == before.ix[c] and G.iy[c] == before.iy[c] and G.zv[c] == before.zv[c] and G.dirs[c] == before.dirs[c]).to.beTrue()
				end
			end
		},
		{
			name = "a top of 52 x 52 u, the smallest that is kept, is found wherever it lies on the grid",
			func = function()
				for k = 0, 51, 3 do
					local x, y = 300 + k, 300 + (k * 7) % 52
					local W = world({{x, y, x + 52, y + 52, 500}})
					local G = build(W, {propSource = source({{x, y, 0, x + 52, y + 52, 500}})})
					local n = 0

					for c = 1, G.count do n = n + (G.zv[c] == 500 and 1 or 0) end

					-- the cell centres on it: 4 a side, 5 when both edges are on one
					local nx, ny = math.floor((x + 52) / 13) - math.ceil(x / 13) + 1, math.floor((y + 52) / 13) - math.ceil(y / 13) + 1
					expect(nx >= 4 and ny >= 4).to.beTrue()
					expect(n).to.equal(nx * ny)
				end
			end
		},
		{
			name = "the seeds are not trusted (NG.Keep still drops a small group) and are extra ones (not in the memory estimate); one per column and floor",
			func = function()
				local W = world({GROUND, {300, 300, 420, 420, 500}})
				local box = {300, 300, 0, 420, 420, 500}
				local _, seeds, st = build(W, {propSource = source({box, box})})
				expect(#seeds).to.equal(st.props)
				expect(st.duplicates).to.equal(st.props)

				for _, s in ipairs(seeds) do
					expect(s[3]).to.equal(500)
					expect(s[4]).to.equal(false)
					expect(s[5]).to.equal(true)
				end
			end
		},
		{
			name = "no seed on a slope, on the ground under the box, in the room of the 3D skybox, nor on a top under deep water",
			func = function()
				local steep = {300, 300, 420, 420, 500}
				steep.steep = true
				local _, seeds = build(world({GROUND, steep}), {propSource = source({{300, 300, 0, 420, 420, 500}})})
				expect(#seeds).to.equal(0)

				_, seeds = build(world({GROUND}), {propSource = source({{300, 300, 200, 420, 420, 500}})})
				expect(#seeds).to.equal(0)

				local W = world({GROUND, {300, 300, 420, 420, 500}})
				local spec = {propSource = source({{300, 300, 0, 420, 420, 500}}), exclude = {{200, 200, 400, 600, 600, 700}}}
				local G, inRoom, st = build(W, spec, {cell = 13, exclude = spec.exclude})
				expect(#inRoom).to.equal(0)
				expect(st.excluded > 0).to.beTrue()
				expect(G.count).to.equal(0)

				W.deep = function(_, _, z) return z > 400 end
				spec.exclude = nil
				G = build(W, spec, {cell = 13, water = true})
				expect(G.count).to.equal(0)
				expect(G.seedsWater > 0).to.beTrue()
			end
		},
		{
			name = "the box of a prop that goes into a ceiling: the line starts under it; one buried in the map costs a few lines and no seed",
			func = function()
				local W = world({GROUND, {300, 300, 420, 420, 500}}, {{0, 0, 580, 900, 900, 700}})
				local _, seeds = build(W, {propSource = source({{300, 300, 0, 420, 420, 590}})})
				expect(#seeds > 0).to.beTrue()

				W = world({GROUND}, {{0, 0, -5000, 900, 900, 5000}})
				_, seeds = build(W, {propSource = source({{300, 300, -4000, 351, 351, 4000}})})
				expect(#seeds).to.equal(0)
				expect(W.lines <= 8).to.beTrue()
			end
		},
		{
			name = "a top that only its own seeds find and that nothing leads to: kept with a square of 4 x 4 cells, dropped when it is narrow (a fence, a trunk), however long it is",
			func = function()
				local W = world({GROUND, {300, 300, 326, 700, 500}, {500, 300, 560, 360, 500}})
				local boxes = {{300, 300, 0, 326, 700, 500}, {500, 300, 0, 560, 360, 500}}

				local function kept(spec)
					local seeds = NG.BuildSeeds(W, spec, {cell = 13})
					local G = NG.Sample(W, seeds, {cell = 13})
					local R = NG.Rectangles(G, {})
					local L = NG.Links(G, R, {})
					NG.JumpLinks(W, G, R, L)
					local keep = NG.Keep(G, R, L, {seeds = seeds})
					local function has(x, y, z) local c = at(G, x, y, z) return c ~= nil and keep[R.id[c]] == true end

					return has(312, 500, 500), has(533, 333, 500), has(0, 0, 0), G
				end

				local fence, tower, ground, G = kept({spawns = {{0, 0, 0}}, propSource = source(boxes)})
				expect(at(G, 312, 500, 500)).to.exist()
				expect(fence).to.beFalse()
				expect(tower).to.beTrue()
				expect(ground).to.beTrue()

				-- the same fence found by the map's own floor points: as it was before
				fence = kept({spawns = {{0, 0, 0}}, floorPoints = {{312, 500, 502}}, propSource = source(boxes)})
				expect(fence).to.beTrue()

				-- a floor 40 u under it, from where a body climbs on it: a way over, kept
				W = world({GROUND, {300, 300, 326, 700, 500}, {500, 300, 560, 360, 500}, {339, 300, 480, 700, 460}})
				fence = kept({spawns = {{0, 0, 0}, {400, 500, 460}}, propSource = source(boxes)})
				expect(fence).to.beTrue()
			end
		},
		{
			name = "a very large prop: a point every 130 u at most, not one every 52 u, and the frame is handed back",
			func = function()
				local W, yields = world({{0, 0, 2600, 2600, 100}}), 0
				local _, st = NG.BuildSeeds(W, {propSource = source({{0, 0, 0, 2600, 2600, 100}})}, {cell = 13, yield = function() yields = yields + 1 end})
				expect(W.lines).to.equal(21 * 21)
				expect(st.props).to.equal(21 * 21)
				expect(yields > 3).to.beTrue()
			end
		},
		{
			name = "NavBsp.PropBoxes: the box of each solid prop with room for 16 cells, turned and scaled as the prop is; not a lamp post, a fence, a prop nobody touches nor one with no model",
			func = function()
				local lo, hi = {-50, -20, 0}, {50, 20, 30}
				local b = boxesOf({prop({x = 100, z = 10})}, lo, hi)
				expect(#b).to.equal(1)
				for i, v in ipairs({50, -20, 10, 150, 20, 40}) do expect(math.abs(b[1][i] - v) < 0.01).to.beTrue() end

				b = boxesOf({prop({yaw = 90})}, lo, hi)
				for i, v in ipairs({-20, -50, 0, 20, 50, 30}) do expect(math.abs(b[1][i] - v) < 0.01).to.beTrue() end

				b = boxesOf({prop({version = 11, scale = 2})}, lo, hi)
				for i, v in ipairs({-100, -40, 0, 100, 40, 60}) do expect(math.abs(b[1][i] - v) < 0.01).to.beTrue() end

				expect(#boxesOf({prop({solid = 0})}, lo, hi)).to.equal(0)
				expect(#boxesOf({prop({})}, {-10, -10, 0}, {10, 10, 300})).to.equal(0) -- a post
				expect(#boxesOf({prop({yaw = 45})}, {-200, -2, 0}, {200, 2, 100})).to.equal(0) -- a fence: its box in the world is 285 x 285 u, itself 400 x 4
				expect(#boxesOf({prop({roll = 90})}, {-10, -40, 0}, {10, 40, 300})).to.equal(1) -- a post laid down on its side is a beam of 20 x 300 u
				expect(#boxesOf({prop({})}, nil, nil)).to.equal(0)
			end
		},
		{
			name = "PropBoxes with all: the models that stop nobody come too, each box tells whether it is solid; MapDrawnBoxes adds the brushes and models one sees and walks through, not the hidden ones",
			func = function()
				stub(NB, "StaticProps", function() return {prop({}), prop({solid = 0, x = 500})} end)
				local b = NB.PropBoxes(function() end, {all = true, box = function() return {-50, -50, 0}, {50, 50, 30} end})
				expect(#b).to.equal(2)
				expect(b[1].solid).to.beTrue()
				expect(b[2].solid).to.beFalse()
				expect(math.abs(b[2][1] - 450) < 0.01).to.beTrue()

				local function thing(class, solid, hidden)
					return {GetClass = function() return class end, IsSolid = function() return solid end, GetNoDraw = function() return hidden end, WorldSpaceAABB = function() return Vector(-1, -2, -3), Vector(4, 5, 6) end}
				end

				stub(NB, "WithMap", function() return {} end)
				stub(ents, "GetAll", function() return {thing("func_illusionary", false, false), thing("func_brush", true, false), thing("prop_dynamic", false, true), thing("trigger_multiple", false, false)} end)
				b = NB.MapDrawnBoxes()
				expect(#b).to.equal(1)
				expect(b[1][3]).to.equal(-3)
				expect(b[1].solid).to.beFalse()
				expect(isfunction(NP.CollectSpec({bspSeeds = true}).drawnSource)).to.beTrue()
			end
		},
		{
			name = "NavPrep.CollectSpec: the props follow navmeshng_navgen_bsp_seeds, as the floors of the map do",
			func = function()
				expect(isfunction(NP.CollectSpec({bspSeeds = true}).propSource)).to.beTrue()
				expect(NP.CollectSpec({bspSeeds = false}).propSource).to.beNil()
			end
		},
		{
			name = "the fixed prop_dynamic of the map get seeds on their tops too (a boat of gm_lakeview): their boxes come with those of the static props, one with no room is left out, and both providers find the top",
			func = function()
				local NO = NavMeshNG.Require("NavObstacle")
				local spawn = ents.FindByClass("info_player_start")[1]
				local up = util.TraceLine({start = spawn:GetPos() + Vector(0, 0, 40), endpos = spawn:GetPos() + Vector(0, 0, 16000), mask = MASK_SOLID_BRUSHONLY})
				local at = LerpVector(0.5, spawn:GetPos(), up.HitPos)
				local made, was = {}, NO.IsFloor

				for i, model in ipairs({"models/props_vehicles/truck001a.mdl", "models/props_c17/signpole001.mdl"}) do
					local e = ents.Create("prop_dynamic")
					made[i] = e
					e:SetModel(model)
					e:SetPos(at)
					e:SetKeyValue("solid", "6")
					e:Spawn()
				end

				NO.IsFloor = function(e) return e == made[1] or e == made[2] end
				local fixed = NO.IsFixed
				NO.IsFixed = function(e) return e == made[1] or fixed(e) end
				local created = FindMetaTable("Entity").CreatedByMap
				FindMetaTable("Entity").CreatedByMap = function(e) return e == made[1] or created(e) end

				local ok, err = pcall(function()
					local all = NP.CollectSpec({bspSeeds = true}).propSource()
					local own = #NB.MapPropBoxes({})
					expect(#all).to.equal(own + 1)
					local a, b = made[1]:WorldSpaceAABB()
					for k = 1, 3 do expect(math.abs(all[own + 1][k] - a[k]) < 3 and math.abs(all[own + 1][k + 3] - b[k]) < 3).to.beTrue() end

					for _, name in ipairs({"map", "trace"}) do
						local seeds = NG.BuildSeeds(NG.World({provider = name, entities = 2}), {propSource = source({all[own + 1]})}, {cell = 13})
						expect(name .. tostring(#seeds > 0)).to.equal(name .. "true")
						for _, s in ipairs(seeds) do expect(s[3] >= a.z - 1 and s[3] <= b.z + 1).to.beTrue() end
					end
				end)

				NO.IsFloor, NO.IsFixed, FindMetaTable("Entity").CreatedByMap = was, fixed, created
				for _, e in ipairs(made) do e:Remove() end
				if not ok then error(err, 0) end
			end
		},
		{
			name = "THE LOADED MAP: its props are read, and both providers give the same seeds",
			func = function()
				local boxes, st = NB.MapPropBoxes({})
				expect(istable(boxes)).to.beTrue()
				expect(st.boxes).to.equal(#boxes)
				local list = {}

				for i, name in ipairs({"map", "trace"}) do
					local seeds = NG.BuildSeeds(NG.World({provider = name, entities = 2}), {propSource = source(boxes)}, {cell = 13})
					local t = {}
					for k, s in ipairs(seeds) do t[k] = string.format("%d %d %.1f", s[1], s[2], s[3]) end
					list[i] = table.concat(t, ";")
				end

				expect(list[1] == list[2]).to.beTrue()
			end
		}
	}
}
