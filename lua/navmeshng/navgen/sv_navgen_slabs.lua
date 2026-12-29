-- THE SLABS NOBODY SEES: NG.DropSlabs(W, G, opt), run after the flood (NG.Sample). A mapper closes a map with large solid blocks he does not draw (nodraw): over a silo, under a forest, behind the last
-- hill. The flood walks onto them where the terrain touches them: 5 059 of the 27 235 areas of ep2_outland_10a, a lid of 3.9 M u^2 over the silo of ep2_outland_12 (owner, 2026-12-29).
-- A floor of this material can be a real one all the same: small, or with something drawn there (a model or a brush that stops nobody, a face beside it), or a place where the game puts somebody.
-- Measured on 21 maps: these are told apart by what is below. No size alone, no name of a map or of a model.
--
--   opt.seeds   the seeds of the flood: the trusted ones (sd[4], a spawn or a ground node) that did not fall there (sd[7]) stand on their floor; those of the map's faces (sd[5]) are places that are drawn
--   opt.boxes   {{x0, y0, z0, x1, y1, z1, solid = bool}, ...}: the models and brushes that are drawn (NB.MapDrawnBoxes), or a function(yield) that gives them, called once when needed; opt.yield(done, total)
--   -> G.slabs = {hidden = cells on a floor that is not drawn, groups, dropped = groups taken away, cells = cells taken away}; G.sampleWorld = a world where no body fits there (for the passes after the flood)

local NG = NavMeshNG.NavGen
local band, bor = bit.band, bit.bor
local abs, floor, max, min = math.abs, math.floor, math.max, math.min

NG.SLAB = 128 * 128 -- u^2: a group no larger is kept: a sill, a strip along a wall
NG.SLAB_POINT = 512 * 512 -- u^2: the surface one spawn or ground node answers for (one node on 23 M u^2 of ep2_outland_06 proves nothing)
NG.SLAB_SEEN = 0.5 -- the part of a group that must have something drawn on it
NG.SLAB_NEAR = 96 -- u: a drawn face this near, at that height (40 u), is the floor one sees
NG.SLAB_PROBES = 2000 -- places of one group that are looked at

local DX, DY = {1, -1, 0, 0}, {0, 0, 1, -1}
local OPP, BIT = {2, 1, 4, 3}, {1, 2, 4, 8}

-- near(x, y, z): is a drawn face of the map there
local function faces(seeds)
	local size, grid = NG.SLAB_NEAR, {}

	for i = 1, #seeds do
		local sd = seeds[i]

		if sd[5] and not sd[6] and not sd.ladder then
			local k = NG.Key(floor(sd[1] / size), floor(sd[2] / size))
			local t = grid[k]
			if not t then t = {} grid[k] = t end
			t[#t + 1] = sd
		end
	end

	return function(x, y, z)
		local gx, gy = floor(x / size), floor(y / size)

		for i = gx - 1, gx + 1 do
			for j = gy - 1, gy + 1 do
				for _, p in ipairs(grid[NG.Key(i, j)] or {}) do
					if abs(p[1] - x) < size and abs(p[2] - y) < size and abs(p[3] - z) < 40 then return true end
				end
			end
		end

		return false
	end
end

-- takes the cells dead[c] out of G: the arrays stay without holes, no move leads to them
local function compact(G, dead)
	local map, m = {}, 0

	for c = 1, G.count do
		if not dead[c] then
			m = m + 1
			map[c] = m
		end
	end

	for c = 1, G.count do
		if dead[c] then
			for d = 1, 4 do
				local n = NG.Find(G, G.ix[c] + DX[d], G.iy[c] + DY[d], G.zv[c])

				if n and not dead[n] then
					local keep = bit.bnot(BIT[OPP[d]])
					G.dirs[n] = band(G.dirs[n], keep)
					if G.bent[n] then G.bent[n] = band(G.bent[n], keep) end
				end
			end
		end
	end

	local from = G.propFrom

	if from then
		while from <= G.count and dead[from] do from = from + 1 end

		G.propFrom = map[from] or m + 1
	end

	for _, name in ipairs({"ix", "iy", "zv", "dirs", "ox", "oy", "bent", "cr", "noMerge"}) do
		local t = G[name]

		if t then
			for c = 1, G.count do
				local v = t[c]
				t[c] = nil
				if map[c] then t[map[c]] = v end
			end
		end
	end

	G.count, G.col, G.nxt, G.crouchCells = m, {}, {}, 0

	for c = 1, m do
		local k = NG.Key(G.ix[c], G.iy[c])
		G.nxt[c], G.col[k] = G.col[k], c
		if G.cr and G.cr[c] then G.crouchCells = G.crouchCells + 1 end
	end
end

function NG.DropSlabs(W, G, opt)
	local st = {hidden = 0, groups = 0, dropped = 0, cells = 0}
	G.slabs = st

	if not W.hidden then return st end

	local yield, seeds = opt and opt.yield, opt and opt.seeds or {}
	local cell, hid = G.cell, {}

	for c = 1, G.count do
		local x, y = NG.CellXY(G, c)

		if (W.hidden(x, y, G.zv[c])) then
			hid[c] = true
			st.hidden = st.hidden + 1
		end

		if yield and c % 256 == 0 then yield(c, G.count) end
	end

	if st.hidden * cell * cell <= NG.SLAB then return st end

	local stand = {}

	for i = 1, #seeds do
		local sd = seeds[i]

		if sd[4] and not sd[7] then
			local x, y = floor(sd[1] / cell + 0.5), floor(sd[2] / cell + 0.5)
			local c = NG.Find(G, x, y, W.floor(x * cell, y * cell, sd[3]) or sd[3])
			if c then stand[c] = (stand[c] or 0) + 1 end
		end
	end

	local near = faces(seeds)
	local all = opt and opt.boxes
	local seen, dead, refused = {}, {}, {}

	for first = 1, G.count do
		if hid[first] and not seen[first] then
			local list, h, points = {first}, 1, 0
			local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
			seen[first] = true

			while h <= #list do
				local c = list[h]
				local ix, iy, bits = G.ix[c], G.iy[c], bor(G.dirs[c], G.bent[c] or 0)
				points = points + (stand[c] or 0)
				x0, y0, x1, y1 = min(x0, ix * cell), min(y0, iy * cell), max(x1, ix * cell), max(y1, iy * cell)

				for d = 1, 4 do
					local n = band(bits, BIT[d]) ~= 0 and NG.Find(G, ix + DX[d], iy + DY[d], G.zv[c])

					if n and hid[n] and not seen[n] then
						seen[n] = true
						list[#list + 1] = n
					end
				end

				h = h + 1
				if yield and h % 1024 == 0 then yield(first, G.count) end
			end

			local surface = #list * cell * cell
			st.groups = st.groups + 1

			if surface > max(NG.SLAB, points * NG.SLAB_POINT) then
				if isfunction(all) then all = all(yield) end

				local boxes = {}

				for _, b in ipairs(all or {}) do
					if b[1] <= x1 and b[4] >= x0 and b[2] <= y1 and b[5] >= y0 then boxes[#boxes + 1] = b end
				end

				local step, looked, drawn = max(1, floor(#list / NG.SLAB_PROBES)), 0, 0

				for i = 1, #list, step do
					local x, y = NG.CellXY(G, list[i])
					local z = G.zv[list[i]]
					local is = near(x, y, z)

					for k = 1, is and 0 or #boxes do
						local b = boxes[k]

						-- one that stops bodies is not what lies under them, unless its top is that floor (a tree stands on it)
						if x > b[1] and x < b[4] and y > b[2] and y < b[5] and (b.solid and abs(b[6] - z) < 24 or not b.solid and z > b[3] - 8 and z < b[6] + 40) then is = true break end
					end

					looked, drawn = looked + 1, drawn + (is and 1 or 0)
					if yield and looked % 32 == 0 then yield(first, G.count) end
				end

				if drawn < looked * NG.SLAB_SEEN then
					st.dropped, st.cells = st.dropped + 1, st.cells + #list

					for _, c in ipairs(list) do
						local k = NG.Key(G.ix[c], G.iy[c])
						dead[c], refused[k] = true, refused[k] or {}
						table.insert(refused[k], G.zv[c])
					end
				end
			end
		end
	end

	if st.cells == 0 then return st end

	compact(G, dead)

	local under, layer = G.sampleWorld or W, G.layer
	local V = setmetatable({}, {__index = under})

	for _, name in ipairs({"fits", "fitsLow"}) do
		local ask = under[name]

		if ask then
			V[name] = function(x, y, z)
				for _, at in ipairs(refused[NG.Key(floor(x / cell + 0.5), floor(y / cell + 0.5))] or {}) do
					if abs(at - z) < layer then return false end
				end

				return ask(x, y, z)
			end
		end
	end

	G.sampleWorld = V

	return st
end
