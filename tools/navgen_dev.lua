-- What only the development scripts and the tests ask of the generator, not shipped: NG.StrongComponents, NG.Connectivity, NG.GatherLadders. Load it after sv_navgen.lua:
--   RunString(file.Read("tools/navgen_dev.lua", "MOD"), "tools/navgen_dev.lua")
local NG = NavMeshNG.NavGen

-- The ladders of the loaded map for NG.LadderLinks (the build job; the product path reads them in NP.Generate). Returns the list and the counts of NL.Find.
function NG.GatherLadders()
	return NavMeshNG.Require("NavLadder").Find(NG.TraceWorld())
end

-- The strongly connected components of a directed graph: out[v] is the array of the nodes v points to (1..n), `live` (optional) the set of nodes that exist. An iterative Tarjan
-- over flat arrays (no recursion: an engine mesh has tens of thousands of areas). Returns scc[v] (1..count; nil for a node that is not live) and count.
function NG.StrongComponents(out, n, live)
	local index, low, onStack, scc = {}, {}, {}, {}
	local stack, sp = {}, 0
	local call, edgeAt, cp = {}, {}, 0
	local counter, count = 0, 0

	for root = 1, n do
		if index[root] == nil and (live == nil or live[root]) then
			cp = 1
			call[1] = root
			edgeAt[1] = 1
			counter = counter + 1
			index[root], low[root] = counter, counter
			sp = sp + 1
			stack[sp] = root
			onStack[root] = true

			while cp > 0 do
				local v = call[cp]
				local o = out[v]
				local e = edgeAt[cp]

				if e <= #o then
					edgeAt[cp] = e + 1

					local w = o[e]

					if live == nil or live[w] then
						if index[w] == nil then
							counter = counter + 1
							index[w], low[w] = counter, counter
							sp = sp + 1
							stack[sp] = w
							onStack[w] = true
							cp = cp + 1
							call[cp] = w
							edgeAt[cp] = 1
						elseif onStack[w] and index[w] < low[v] then
							low[v] = index[w]
						end
					end
				else
					if low[v] == index[v] then
						count = count + 1

						repeat
							local w = stack[sp]

							sp = sp - 1
							onStack[w] = false
							scc[w] = count
						until w == v
					end

					cp = cp - 1

					if cp > 0 then
						local u = call[cp]

						if low[v] < low[u] then low[u] = low[v] end
					end
				end
			end
		end
	end

	return scc, count
end

-- CONNECTIVITY (94.9 % strongly connected against 100 % for the engine). The strongly connected components of the rectangle
-- graph, its edges being the two-way links (L.adj) and the one-way drops (L.drop), by NG.StrongComponents. `main` is the one with the most cells.
-- keep (optional): the rectangles NG.Keep kept; the others are ignored. C = {rects, cells, scc[rect] (the component of each rectangle), main, mainRects, mainCells, fractionRects, fractionCells,
--      outside = {{id, rects, cells, kind, rect, x, y, z}, ...} biggest first}
-- kind of a component outside the main one: "trap" (the main part can reach it, it cannot come back: a pocket under a drop), "source" (it can reach the main part, nothing
-- enters it: a ledge nobody falls from), "island" (no way to or from the main part: a floating piece, a closed room). x, y, z: the centre of its biggest rectangle.
function NG.Connectivity(G, R, L, keep)
	local n = R.count
	local live = 0
	local out, rev = {}, {}

	for r = 1, n do
		out[r], rev[r] = {}, {}

		if keep == nil or keep[r] then live = live + 1 end
	end

	local function edge(a, b)
		if keep and not (keep[a] and keep[b]) then return end -- only the rectangles NG.Keep kept exist (the analyser sees the mesh after it)

		out[a][#out[a] + 1] = b
		rev[b][#rev[b] + 1] = a
	end

	for a = 1, n do
		for b in pairs(L.adj[a]) do edge(a, b) end

		if L.drop then
			for b in pairs(L.drop[a]) do edge(a, b) end
		end

		if L.jump then
			for b in pairs(L.jump[a]) do edge(a, b) end
		end

		if L.ladder then
			for b in pairs(L.ladder[a]) do edge(a, b) end
		end
	end

	local scc, sccCount = NG.StrongComponents(out, n, keep)
	local rectsOf, cellsOf = {}, {}

	for r = 1, n do
		local id = scc[r]

		if id ~= nil then
			rectsOf[id] = (rectsOf[id] or 0) + 1
			cellsOf[id] = (cellsOf[id] or 0) + (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1)
		end
	end

	local main = 0

	for id = 1, sccCount do
		if main == 0 or cellsOf[id] > cellsOf[main] then main = id end
	end

	local C = {rects = live, cells = 0, scc = scc, main = main, mainRects = main > 0 and rectsOf[main] or 0, mainCells = main > 0 and cellsOf[main] or 0, outside = {}}

	for id = 1, sccCount do
		C.cells = C.cells + cellsOf[id]
	end

	C.fractionRects = live > 0 and C.mainRects / live or 0
	C.fractionCells = C.cells > 0 and C.mainCells / C.cells or 0

	-- what the main part reaches (fromMain) and what reaches it (toMain): two breadth-first walks, the second over the reversed edges
	local function reach(adjacency)
		local seen, queue, h = {}, {}, 1

		for r = 1, n do
			if scc[r] == main then
				seen[r] = true
				queue[#queue + 1] = r
			end
		end

		while h <= #queue do
			local a = adjacency[queue[h]]

			for i = 1, #a do
				local b = a[i]

				if not seen[b] then
					seen[b] = true
					queue[#queue + 1] = b
				end
			end

			h = h + 1
		end

		return seen
	end

	local fromMain, toMain = reach(out), reach(rev)
	local info, best = {}, {}

	for r = 1, n do
		local id = scc[r]

		if id ~= nil and id ~= main then
			local cells = (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1)

			if info[id] == nil then
				info[id] = {id = id, rects = rectsOf[id], cells = cellsOf[id], kind = "island", rect = r}
				best[id] = cells
				C.outside[#C.outside + 1] = info[id]
			elseif cells > best[id] then
				best[id], info[id].rect = cells, r
			end

			if fromMain[r] then info[id].kind = "trap" elseif toMain[r] then info[id].kind = "source" end
		end
	end

	for _, o in ipairs(C.outside) do
		local r, c = o.rect, G.cell

		o.x, o.y, o.z = (R.x0[r] + R.x1[r]) / 2 * c, (R.y0[r] + R.y1[r]) / 2 * c, R.z[r]
	end

	table.sort(C.outside, function(a, b)
		if a.cells ~= b.cells then return a.cells > b.cells end

		return a.id < b.id
	end)

	return C
end
