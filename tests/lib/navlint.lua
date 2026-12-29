-- What only the tests and the measuring jobs ask of a mesh, on top of NavMeshNG.NavLint and NavMeshNG.NavStairs (looked up at each call: the tests include them again).
-- Not under lua/: CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")() (the worktree is mounted).
--   X.Size(areas)                       areas per 1000 m2, sizes, the share of tiny ones (tools/lint_size.lua)
--   X.Lint(areas, opt) -> res           NL.Lint with res.size = X.Size (opt.size = false: not) and opt.whyGen(a, b) -> string, the generator's reason for each unlinked pair (with opt.walk)
--   X.FromPlan(G, R, L, keep)           a plan of NP.PlanMesh as lint areas
--   X.WhyUnlinked(G, R, L, ra, rb)      why the generator left two rectangles without a walking link
--   X.Analyse(areas, opt) -> flights, lint    NS.Detect with the checks of each flight
local X = {}

X.Size = CompileString(file.Read("tools/lint_size.lua", "MOD"), "tools/lint_size.lua")()
X.WAY_HOPS = 3 -- an unlinked pair with a way round of at most this many links inside its flight is a harmless cut

local abs, max = math.abs, math.max

function X.Lint(areas, opt)
	opt = opt or {}
	local res = NavMeshNG.Require("NavLint").Lint(areas, opt)

	if opt.size ~= false then res.size = X.Size(areas) end

	for _, u in ipairs(opt.whyGen and res.unlinked or {}) do
		u.gen = opt.whyGen(u.a, u.b)

		-- a link one of the stall rules cut on purpose (ng4 narrow portal, ng5 lip, ng6 riser), with a way round through at most navmeshng_navgen_prune_local
		-- areas: explained as "pruned:<rule>", counted apart from the walls (the report shows both)
		if u.why == nil and type(u.gen) == "string" and u.gen:sub(1, 4) == "cut:" then
			local bc = res.byClass[u.class]

			u.why = "pruned:" .. u.gen:sub(5)
			bc.defect, res.defects = bc.defect - 1, res.defects - 1 -- NL.Lint had counted it as one
			bc.explained, res.explained = bc.explained + 1, res.explained + 1
			bc.why[u.why] = (bc.why[u.why] or 0) + 1
		end
	end

	return res
end

-- The kept rectangles of a plan as lint areas: NG.Bounds and NG.CornerHeights (no world snap: the plan's own heights), the links of L (walk, drop, jump).
-- rectOf[index] = the rectangle number, index[rect] = the area index.
function X.FromPlan(G, R, L, keep)
	local NG = NavMeshNG.Require("NavGen")
	local areas, rectOf, index = {}, {}, {}

	for r = 1, R.count do
		if keep == nil or keep[r] then
			local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
			local zNW, zNE, zSE, zSW = NG.CornerHeights(G, R, r, L)
			local k = #areas + 1

			areas[k] = {id = r, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = zNW, zNE = zNE, zSE = zSE, zSW = zSW, attr = 0, to = {}}
			rectOf[k], index[r] = r, k
		end
	end

	for k = 1, #areas do
		local r = rectOf[k]

		for _, T in ipairs({L.adj, L.drop or false, L.jump or false}) do
			if T and T[r] then
				for b in pairs(T[r]) do
					if index[b] then areas[k].to[index[b]] = true end
				end
			end
		end
	end

	return areas, rectOf, index
end

-- A pruning pass cut the link (L.cut, NG.PrunePortals / PruneLips / PruneRisers), the flood refused every move between their cells ("refused": a cell of one is next to a cell of
-- the other, at its floor, but no move bit), or no cell of one is next to a cell of the other ("apart": the footprints meet only because a side was pushed out, NG.EdgeReach,
-- A4 I1 or NG.NudgeShift).
function X.WhyUnlinked(G, R, L, ra, rb)
	if L.adj[ra] and L.adj[ra][rb] then return "linked" end

	local cut = L.cut and ((L.cut[ra] and L.cut[ra][rb]) or (L.cut[rb] and L.cut[rb][ra]))

	if cut then return "cut:" .. cut end

	local NG = NavMeshNG.Require("NavGen")
	local DX, DY = {1, -1, 0, 0}, {0, 0, 1, -1}
	local id = R.id
	local adjacent = false

	for ix = R.x0[ra], R.x1[ra] do
		for iy = R.y0[ra], R.y1[ra] do
			local c = G.col[NG.Key(ix, iy)]

			while c do
				if id[c] == ra then
					for d = 1, 4 do
						local nc = NG.Find(G, ix + DX[d], iy + DY[d], G.zv[c])

						if nc and id[nc] == rb then
							adjacent = true

							if bit.band(G.dirs[c], bit.lshift(1, d - 1)) ~= 0 then return "linked-cells" end
						end
					end
				end

				c = G.nxt[c]
			end
		end
	end

	return adjacent and "refused" or "apart"
end

-- is `to` reachable from `from` over the flight's own links that a soldier walks (a link that climbs at most the step, any drop), in at most maxHops links (nil: no limit)? The seam height of a
-- link is read from the edge list.
local function route(flight, areas, from, to, step, maxHops)
	local rise = {}

	for _, e in ipairs(flight.edges) do
		rise[e.a * 1048576 + e.b] = e.dz -- b - a at the seam
		rise[e.b * 1048576 + e.a] = -e.dz
	end

	local member = {}

	for _, i in ipairs(flight.areas) do member[i] = true end

	local seen, q, h = {[from] = 0}, {from}, 1

	while h <= #q do
		local x = q[h]
		h = h + 1

		if x == to then return true end

		if not maxHops or seen[x] < maxHops then
			for y in pairs(areas[x].to) do
				local dz = rise[x * 1048576 + y]

				if member[y] and seen[y] == nil and (dz == nil or dz <= step) then
					seen[y] = seen[x] + 1
					q[#q + 1] = y
				end
			end
		end
	end

	return false
end

-- the flights of NS.Detect, each with: unlinked = {{ida, idb, why, dz, x, y, z, class, defect, way (a way round of WAY_HOPS links or less inside the flight)}} (touching treads a soldier could
-- walk and that have no link; opt.walk says why: nil = the body walks across: a defect), overlaps (at the same floor, with an area of the flight), cut (pairs a stall rule of OUR generator cut:
-- opt.whyGen), walkUp / walkDown (a walkable route over the flight's own links, bottom to top and back: false = a link is missing or climbs over a step), gap = the largest riser among the links of
-- the flight (u): over opt.step (18) it is a fact of the map, not of the mesh
function X.Analyse(areas, opt)
	opt = opt or {}
	local NS = NavMeshNG.NavStairs
	local flights = NS.Detect(areas, opt)
	local lint = X.Lint(areas, {walk = opt.walk, whyGen = opt.whyGen, yield = opt.yield, step = opt.step, size = false})
	local member = {}
	local step = opt.step or NS.DEFAULTS.step

	for _, f in ipairs(flights) do
		f.unlinked, f.overlaps, f.cut = {}, 0, 0

		for _, i in ipairs(f.areas) do member[i] = f end

		f.walkUp = route(f, areas, f.bottom, f.top, step)
		f.walkDown = route(f, areas, f.top, f.bottom, step)
		f.gap = 0

		for _, e in ipairs(f.edges) do
			-- a link of the flight that climbs: the riser of a walked edge
			if (areas[e.a].to[e.b] or areas[e.b].to[e.a]) then f.gap = max(f.gap, abs(e.dz)) end
		end
	end

	for _, u in ipairs(lint.unlinked) do
		local f = member[u.a]

		if f and member[u.b] == f then
			-- a way round inside the flight for each direction that is missing: a cut that leaves one is harmless to a soldier, one that leaves none breaks the flight
			local way = (not u.missAB or route(f, areas, u.a, u.b, step, X.WAY_HOPS)) and (not u.missBA or route(f, areas, u.b, u.a, step, X.WAY_HOPS))

			f.unlinked[#f.unlinked + 1] = {ida = u.ida, idb = u.idb, why = u.why, gen = u.gen, dz = u.dz, x = u.x, y = u.y, z = u.z, class = u.class, defect = u.why == nil, way = way}

			if type(u.gen) == "string" and u.gen:sub(1, 4) == "cut:" then f.cut = f.cut + 1 end
		end
	end

	for _, o in ipairs(lint.overlapList) do
		local fa, fb = member[o.a], member[o.b]

		if fa then fa.overlaps = fa.overlaps + 1 end
		if fb and fb ~= fa then fb.overlaps = fb.overlaps + 1 end
	end

	return flights, lint
end

return X
