-- Tests of the map preparation (lua/navmeshng/sv_navprep.lua; research N-2 "prepare this map" command, N-3 the map with neither .nav nor .ain),
-- GLuaTest format, server realm, one frame. Pure parts: the .nav header check ("out of date"), the report of what the map has, the pieces of a mesh,
-- the command's arguments, the coarse mesh planned over a synthetic world (the generator's seam), the snapshot as plain data. The
-- building on a real map and the command itself are in tests/jobs/navprep_job.lua. Nothing is ever written to garrysmod/maps.

local NP

local savedCvars = {}
local savedFns = {}

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function stub(tbl, key, fn)
	savedFns[#savedFns + 1] = {tbl, key, tbl[key]}
	tbl[key] = fn
end

-- a helper of tests/ (not under lua/: read from the mounted worktree)
local function lib(path)
	return CompileString(file.Read(path, "MOD"), path)()
end

-- a file reader that gives the values it was handed, in order (the real one is a file handle)
local function reader(values)
	local i = 0

	local function nxt()
		i = i + 1

		return values[i]
	end

	return {ReadLong = nxt, ReadByte = nxt, ReadShort = nxt, ReadFloat = nxt}
end

-- a flat room [0, size]^2 at height 0, walled all round: the generator's world seam
local function room(size)
	local W = {}

	local function inside(x, y, margin)
		return x - margin >= 0 and x + margin <= size and y - margin >= 0 and y + margin <= size
	end

	function W.floor(x, y, zHint)
		if inside(x, y, 0) and zHint >= -64 and zHint <= 20 then
			return 0
		end

		return nil
	end

	function W.below(x, y, zFrom)
		if inside(x, y, 0) and zFrom >= 0 then
			return 0, true
		end

		return nil, "none"
	end

	function W.fits(x, y, z)
		return inside(x, y, 13) and z == 0
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		return W.fits(ax, ay, az) and W.fits(bx, by, bz)
	end

	return W
end

return ({
	groupName = "NavMeshNG map preparation (server, pure)",
	beforeEach = function()
		NP = NavMeshNG.NavPrep
	end,
	afterEach = function()
		for i = #savedFns, 1, -1 do
			local s = savedFns[i]
			s[1][s[2]] = s[3]
		end

		savedFns = {}

		for name, value in pairs(savedCvars) do
			GetConVar(name):SetString(value)
		end

		savedCvars = {}
	end,
	cases = {
		{
			name = "a server that still has a removed decomposition noted (largest, fat) gets best, in the cover and in the cache signature",
			func = function()
				for noted, want in pairs({largest = "best", fat = "best", greedy = "greedy", best = "best", other = "best"}) do
					setCvar("navmeshng_navgen_decomp", noted)

					expect(NP.Decomp()).to.equal(want)
					expect(NP.CacheSig({map = "gm_x", bsp = 1}).decomp).to.equal(want)
				end
			end
		},
		{
			name = "the ground nodes of an .ain (NP.GroundNodes): type 2 alone, at their place; another version, a silly count and a file cut short give what is there, never an error",
			func = function()
				local function ain(version, count, nodes)
					local v = {version, 7, count}

					for _, n in ipairs(nodes) do
						for i = 1, 3 do v[#v + 1] = n[i] end -- x, y, z, then the yaw and the 10 hull offsets (skipped)

						v[#v + 1] = n[4]
					end

					local r = reader(v)
					local skipped = 0
					function r.Skip(_, n) skipped = skipped + n end

					return r, function() return skipped end
				end

				local r, skipped = ain(37, 3, {{1, 2, 3, 2}, {4, 5, 6, 3}, {7, 8, 9, 2}})
				local nodes = NP.GroundNodes(r)
				expect(#nodes).to.equal(2)
				expect(table.concat(nodes[1], " ") .. ", " .. table.concat(nodes[2], " ")).to.equal("1 2 3, 7 8 9")
				expect(skipped()).to.equal(3 * 48) -- 61 bytes a node: 12 read before, 44 skipped, the type, 4 skipped

				expect(#NP.GroundNodes((ain(36, 1, {{1, 2, 3, 2}})))).to.equal(0)
				expect(#NP.GroundNodes((ain(37, -1, {})))).to.equal(0)
				expect(#NP.GroundNodes((ain(37, 2000000000, {{1, 2, 3, 2}})))).to.equal(0)
				expect(#NP.GroundNodes((ain(37, 5, {{1, 2, 3, 2}})))).to.equal(1)
				expect(#NP.GroundNodes((ain(nil, nil, {})))).to.equal(0)
			end
		},
		{
			name = "NP.CollectSpec: the ground nodes are those of the map file, the .ain is read only for a map that has none: the game writes it after the first start (d1_canals_03, an invisible floor with nodes was left out)",
			func = function()
				local NB = NavMeshNG.Require("NavBsp")
				local mine, asked = {{1, 2, 3}}, 0
				local open = file.Open
				stub(NB, "MapNodes", function() return mine end)
				stub(NP, "GroundNodes", function() return {{7, 8, 9}} end)
				stub(file, "Open", function(path, ...)
					if not string.find(path, "%.ain$") then return open(path, ...) end
					asked = asked + 1
					return {Close = function() end}
				end)

				local function first(opts)
					opts.bspSeeds, opts.skybox = false, false
					local n = NP.CollectSpec(opts).nodes
					return n[1] and n[1][1]
				end

				expect(first({})).to.equal(1)
				expect(asked).to.equal(0)
				mine = {} -- a graph made with a tool, on a map without nodes
				expect(first({})).to.equal(7)
				mine = nil -- the file of the map cannot be read
				expect(first({})).to.equal(7)
				expect(first({noAin = true})).to.beNil()
				mine = {{1, 2, 3}}
				expect(first({noAin = true})).to.beNil()
			end
		},
		{
			name = "the ground nodes of the loaded map are the same whether its .ain is there or not",
			func = function()
				local open, there = file.Open, true
				stub(file, "Open", function(path, ...)
					if not there and string.find(path, "%.ain$") then return nil end
					return open(path, ...)
				end)

				local with = NP.CollectSpec({bspSeeds = false, skybox = false}).nodes
				there = false
				local without = NP.CollectSpec({bspSeeds = false, skybox = false}).nodes
				expect(#without).to.equal(#with)
				if game.GetMap() == "gm_construct" then expect(#without > 800).to.beTrue() end

				for i, p in ipairs(with) do
					if p[1] ~= without[i][1] or p[2] ~= without[i][2] or p[3] ~= without[i][3] then error("node " .. i .. " is not at the same place") end
				end
			end
		},
		{
			-- NAVREVIEW1-c: gm_construct with attributes ON, generated: 4 areas STAIRS (the engine 19), none of the 8 real flights; the flights are now marked after the areas are made
			name = "NAVREVIEW1-c MarkStairFlights: the treads of a staircase get STAIRS, a hillside does not, a second call marks nothing new, navmeshng_navgen_stairs_flights 0 marks nothing",
			func = function()
				local function fake(id, x0, y0, x1, y1, z, links)
					local a = {attr = 0, links = links or {}}
					local function corner(x, y) return Vector(x, y, z) end

					a.GetID = function() return id end
					a.GetCorner = function(_, k) if k == 0 then return corner(x0, y0) elseif k == 1 then return corner(x1, y0) elseif k == 2 then return corner(x1, y1) else return corner(x0, y1) end end
					a.GetAttributes = function(self) return self.attr end
					a.SetAttributes = function(self, v) self.attr = v end
					a.GetAdjacentAreas = function(self) return self.links end
					a.GetAdjacentCount = function(self) return #self.links end
					a.IsValid = function() return true end

					return a
				end

				-- 5 treads 25 u deep climbing 7 u each, then (x 300..) 6 treads climbing 3 u each
				local list = {}

				for i = 1, 5 do list[#list + 1] = fake(i, 0, (i - 1) * 25, 100, i * 25, (i - 1) * 7) end
				for i = 1, 6 do list[#list + 1] = fake(10 + i, 300, (i - 1) * 25, 400, i * 25, (i - 1) * 3) end

				for i, a in ipairs(list) do
					local nxt, prev = list[i + 1], list[i - 1]

					if nxt and nxt.GetID() - a.GetID() == 1 then a.links[#a.links + 1] = nxt end
					if prev and a.GetID() - prev.GetID() == 1 then a.links[#a.links + 1] = prev end
				end

				-- the floor under the staircase and the landing over it: a tread is between two others
				list[#list + 1] = fake(21, 0, -100, 100, 0, -7, {list[1]})
				list[#list + 1] = fake(22, 0, 125, 100, 225, 35, {list[5]})

				local function floor(x, y)
					local best

					for _, a in ipairs(list) do
						local p, q = a:GetCorner(0), a:GetCorner(2)
						if x >= p.x and x <= q.x and y >= p.y and y <= q.y then best = math.max(best or p.z, p.z) end
					end

					return best
				end

				setCvar("navmeshng_navgen_stairs_flights", 0)
				expect(NP.MarkStairFlights(list, nil, floor).marked).to.equal(0)
				setCvar("navmeshng_navgen_stairs_flights", 1)

				local res = NP.MarkStairFlights(list, nil, floor)
				expect(res.marked).to.equal(5)

				for i = 1, 5 do expect(bit.band(list[i].attr, 4096)).to.equal(4096) end
				for i = 6, 13 do expect(list[i].attr).to.equal(0) end

				expect(NP.MarkStairFlights(list, nil, floor).marked).to.equal(0)
			end
		},
		{
			name = "N-2: the module is there, with its switches off and its limits stated",
			func = function()
				expect(NP).to.exist()
				expect(NP.COARSE_CELL).to.equal(26)
				expect(NP.SAVE_DIR).to.equal("navmeshng_nav")
			end
		},
		{
			name = "N-2 .nav header: the size of the .bsp it was built for is read (version 16: magic, version, sub version, bsp size, analyzed)",
			func = function()
				local magic = bit.tobit(0xFEEDFACE)
				local h, why = NP.ParseNavHeader(reader({magic, 16, 2, 123456, 1}))
				expect(why).to.beNil()
				expect(h.version).to.equal(16)
				expect(h.subVersion).to.equal(2)
				expect(h.bspSize).to.equal(123456)
				expect(h.analyzed).to.beTrue()
				-- an older version has no sub version (< 10) and no analyzed flag (< 14)
				local old = NP.ParseNavHeader(reader({magic, 9, 777}))
				expect(old.bspSize).to.equal(777)
				expect(old.analyzed).to.beFalse()
			end
		},
		{
			name = "N-2 .nav header: not a navmesh file is refused with a reason",
			func = function()
				local h, why = NP.ParseNavHeader(reader({1234, 16, 2, 5, 0}))
				expect(h).to.beNil()
				expect(why).to.contain("not a navigation mesh")
			end
		},
		{
			name = "N-2 out of date: the .nav was made for a .bsp of another size",
			func = function()
				expect(NP.NavState({bspSize = 5000}, 5000)).to.equal("ok")
				expect(NP.NavState({bspSize = 5000}, 5100)).to.equal("out_of_date")
				expect(NP.NavState({bspSize = 5000}, nil)).to.equal("unknown")
				expect(NP.NavState(nil, 5000)).to.equal("unknown")
				expect(NP.NavState({bspSize = 5000}, -1)).to.equal("unknown")
			end
		},
		{
			name = "N-2 pieces: the number of connected pieces and the share of the biggest, from the size of each area's piece",
			func = function()
				-- areas 1..5 are one piece of 5, areas 6..7 a piece of 2, area 8 alone
				local sizes = {5, 5, 5, 5, 5, 2, 2, 1}
				local s = NP.PieceSummary(sizes)
				expect(s.areas).to.equal(8)
				expect(s.pieces).to.equal(3)
				expect(s.biggest).to.equal(5)
				expect(s.fraction).to.beBetween(0.62, 0.63)
				local none = NP.PieceSummary({})
				expect(none.areas).to.equal(0)
				expect(none.pieces).to.equal(0)
				expect(none.fraction).to.equal(0)
			end
		},
		{
			name = "N-2 report: a map with no navmesh and no node graph says so and what to do",
			func = function()
				local text = table.concat(NP.Report({map = "gm_empty", hasNavFile = false, hasAin = false, areas = 0}), "\n")
				expect(text).to.contain("gm_empty")
				expect(text).to.contain("no navmesh")
				expect(text).to.contain("no node graph")
				expect(text).to.contain("navmeshng_nav_prepare generate")
				expect(text:find("save", 1, true)).to.beNil()
			end
		},
		{
			name = "N-2 report: a map with a navmesh that is out of date gets a warning, areas and pieces are counted",
			func = function()
				local lines = NP.Report({map = "gm_old", hasNavFile = true, navState = "out_of_date", navLoaded = true, hasAin = true, areas = 1234,
					pieces = {areas = 1234, pieces = 3, biggest = 1100, fraction = 0.89}})
				local text = table.concat(lines, "\n")
				expect(text).to.contain("out of date")
				expect(text).to.contain("1234")
				expect(text).to.contain("3 pieces")
				expect(text).to.contain("89")
				expect(text).to.contain("node graph")
				expect(text:find("navmeshng_nav_prepare generate", 1, true)).to.beNil() -- it has a mesh: nothing to prepare
			end
		},
		{
			name = "N-2 report: a mesh built in memory by the addon is called that, and a good .nav gets no warning",
			func = function()
				local text = table.concat(NP.Report({map = "d1_x", hasNavFile = false, hasAin = true, areas = 900, builtBy = "node graph"}), "\n")
				expect(text).to.contain("built in memory")
				expect(text).to.contain("node graph")
				local ok = table.concat(NP.Report({map = "gm_ok", hasNavFile = true, navState = "ok", navLoaded = true, hasAin = false, areas = 50}), "\n")
				expect(ok:find("out of date", 1, true)).to.beNil()
			end
		},
		{
			name = "N-2 arguments: generate, fine; anything else is listed as unknown (never guessed)",
			func = function()
				local a = NP.ParseArgs({})
				expect(a.generate).to.beFalse()
				local b = NP.ParseArgs({"generate"})
				expect(b.generate).to.beTrue()
				-- the owner, 2026-12-13: "by default the generation is fine and from the spawns, so that it makes the most and the best areas possible"
				expect(b.fine).to.beTrue()
				expect(NP.ParseArgs({"generate", "coarse"}).fine).to.beFalse()
				local c = NP.ParseArgs({"Generate", "FINE"})
				expect(c.generate).to.beTrue()
				expect(c.fine).to.beTrue()
				local d = NP.ParseArgs({"generate", "wipe"})
				expect(d.unknown[1]).to.equal("wipe")
				-- the word of the text file that only the tests read is gone (the mesh is kept by the cache)
				local e = NP.ParseArgs({"generate", "save"})
				expect(e.unknown[1]).to.equal("save")
			end
		},
		{
			name = "O3 arguments: replace (the fine grid unless coarse), seed=mesh|engine|spawns; replace, coarse and seed= only mean something with generate",
			func = function()
				local a = NP.ParseArgs({"generate", "replace"})
				expect(a.generate).to.beTrue()
				expect(a.replace).to.beTrue()
				expect(a.fine).to.beTrue()
				expect(a.seed).to.equal("spawns") -- the owner, 2026-12-13: spawns, ground nodes, lattice and the BSP floor reach the most floor; seed=mesh stays for a replacement bounded by the loaded mesh
				expect(NP.ParseArgs({"generate", "replace", "seed=mesh"}).seed).to.equal("mesh")
				expect(#a.unknown).to.equal(0)
				local b = NP.ParseArgs({"generate", "replace", "coarse", "seed=spawns"})
				expect(b.fine).to.beFalse()
				expect(b.seed).to.equal("spawns")
				expect(NP.ParseArgs({"generate", "replace", "seed=engine"}).seed).to.equal("mesh")
				expect(NP.ParseArgs({"generate", "replace", "seed=moon"}).unknown[1]).to.equal("seed=moon")
				expect(NP.ParseArgs({"replace"}).unknown[1]).to.equal("replace")
				expect(NP.ParseArgs({"generate"}).replace).to.beFalse()
			end
		},
		{
			name = "O3 the command: a player who is not a superadmin is refused and nothing starts",
			func = function()
				local started, said = 0, {}
				stub(NP, "Start", function() started = started + 1 return true end)
				local ply = {IsValid = function() return true end, IsSuperAdmin = function() return false end, ChatPrint = function(_, s) said[#said + 1] = s end}
				expect(NP.RunCommand(ply, {"generate", "replace"})).to.equal("denied")
				expect(started).to.equal(0)
				expect(said[1]).to.contain("superadmin")
			end
		},
		{
			name = "O3 the command: refused while another generation runs; without replace a map with areas is not touched; with replace it starts from the mesh's own seeds",
			func = function()
				local started, got = 0, nil
				stub(NP, "Facts", function() return {map = "gm_x", hasNavFile = true, navState = "ok", hasAin = false, areas = 50} end)
				stub(NP, "AreaCount", function() return 50 end)
				stub(NP, "MeshSeeds", function() return {{0, 0, 0}, {100, 0, 0}}, 12345 end)
				stub(NP, "Start", function(opts) started = started + 1 got = opts return true end)
				stub(NP, "Busy", function() return true end)
				expect(NP.RunCommand(nil, {"generate", "replace"})).to.equal("busy")
				expect(started).to.equal(0)
				stub(NP, "Busy", function() return false end)
				expect(NP.RunCommand(nil, {"generate"})).to.equal("has_areas")
				expect(started).to.equal(0)
				expect(NP.RunCommand(nil, {"generate", "replace"})).to.equal("started")
				expect(started).to.equal(1)
				expect(got.replace).to.beTrue()
				expect(got.cell).to.equal(NP.FINE_CELL)
				expect(got.spec).to.beNil() -- the default is seed=spawns
				expect(NP.RunCommand(nil, {"generate", "replace", "seed=mesh"})).to.equal("started")
				expect(#got.spec.seeds).to.equal(2)
				expect(got.spec.surface).to.equal(12345)
				expect(got.updateBlocked).to.beTrue()
				expect(NP.RunCommand(nil, {"generate", "replace", "coarse", "seed=spawns"})).to.equal("started")
				expect(got.cell).to.equal(NP.COARSE_CELL)
				expect(got.spec).to.beNil() -- seed=spawns: NP.Generate collects the spawns, the nodes and the lattice itself
			end
		},
		{
			name = "O3 PlanMesh: explicit seeds (the areas of the mesh) are used as they are, the memory estimate comes from the mesh's surface",
			func = function()
				local plan = NP.PlanMesh(room(520), {seeds = {{260, 260, 0}}, surface = 520 * 520}, {cell = 26})
				expect(plan).to.exist()
				expect(plan.G.count).to.equal(361)
				local refused, why = NP.PlanMesh(room(520), {seeds = {{260, 260, 0}}, surface = 1e12}, {cell = 26, memMB = 100})
				expect(refused).to.beNil()
				expect(why).to.contain("64-bit")
			end
		},
		{
			name = "O3 cap: the cells are estimated BEFORE the flood and a map over the cap is refused at once with the numbers; cap 0 follows the memory cap (NavMem.CapMB: 10 GB on a 64-bit game)",
			func = function()
				local ticks = 0
				local plan, why = NP.PlanMesh(room(520), {bounds = {x0 = -200, y0 = -200, x1 = 720, y1 = 720, top = 500}, spacing = 200}, {cap = 300, tick = function() ticks = ticks + 1 end})
				expect(plan).to.beNil()
				expect(why).to.contain("needs about")
				expect(why).to.contain("300")
				expect(ticks).to.equal(0) -- no sampling at all
				expect(GetConVar("navmeshng_fallback_generate_cap"):GetDefault()).to.equal("0") -- the default (the value itself is archived in the shared config.cfg)
				expect(NP.CellCapFromMemory(1500)).to.equal(NavMeshNG.NavMem.CellCap(1500))
				expect(NP.CellCapFromMemory(1500)).to.beGreaterThan(3000000)
				-- cap 0: the memory's cap, the small room builds
				expect(NP.PlanMesh(room(520), {spawns = {{260, 260, 0}}}, {cap = 0})).to.exist()
			end
		},
		{
			name = "O3 E6 cache: a mesh with its attributes survives the trip to JSON when the signature fits; another .bsp, generator, cell or an edited file is refused with the reason",
			func = function()
				expect(NavMeshNG.Cvar("navmeshng_nav_cache")).to.equal(0)
				expect(NP.CachePath("gm_x")).to.equal("navmeshng_nav/gm_x_cache.json")
				local snap = {areas = {
					{id = 11, c = {0, 0, 5, 26, 0, 5, 26, 26, 6, 0, 26, 6}, to = {12}, attr = 4096},
					{id = 12, c = {26, 0, 5, 52, 0, 5, 52, 26, 5, 26, 26, 5}, to = {11}, attr = 0}
				}}
				local sig = NP.CacheSig({map = "gm_x", bsp = 1234, cell = 26})
				expect(sig.gen).to.equal(NP.GEN_VERSION)
				local t = util.JSONToTable(util.TableToJSON(NP.EncodeCache(snap, sig)))
				local back, why = NP.CheckCache(t, sig)
				expect(why).to.beNil()
				expect(#back.areas).to.equal(2)
				expect(back.areas[1].attr).to.equal(4096)
				expect(back.areas[2].to[1]).to.equal(1)
				local _, w1 = NP.CheckCache(t, NP.CacheSig({map = "gm_x", bsp = 9999, cell = 26}))
				expect(w1).to.equal("signature: bsp")
				local _, w2 = NP.CheckCache(t, NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13}))
				expect(w2).to.equal("signature: cell")
				local old = table.Copy(sig)
				old.gen = NP.GEN_VERSION - 1
				local t2 = util.JSONToTable(util.TableToJSON(NP.EncodeCache(snap, old)))
				local _, w3 = NP.CheckCache(t2, sig)
				expect(w3).to.equal("signature: gen")
				t.packed.corners = "999" .. t.packed.corners -- an edited file
				-- a big mesh: util.JSONToTable gives back 15 000 items of an array at most; the lists are text
				local big = {areas = {}}
				for i = 1, 2000 do
					big.areas[i] = {id = i, c = {i, 0, 0, i + 1, 0, 0, i + 1, 1, 0, i, 1, 0}, to = {}, attr = 0}
				end
				local bt = util.JSONToTable(util.TableToJSON(NP.EncodeCache(big, sig)))
				local bigBack = NP.CheckCache(bt, sig)
				expect(bigBack).to.exist()
				expect(#bigBack.areas).to.equal(2000)
				expect(bigBack.areas[2000].c[4]).to.equal(2001)
				local _, w4 = NP.CheckCache(t, sig)
				expect(w4).to.equal("check sum")
				local _, w5 = NP.CheckCache({sig = sig}, sig)
				expect(w5).to.equal("not a cache")
			end
		},
		{
			-- the owner, 2026-12-13: "by default the generation is fine": the map with no mesh starts on the 13 u grid; refused (memory cap), it is built once on the 26 u grid, never left with nothing
			name = "fallback generation: the 13 u grid first; when it is refused the 26 u grid is tried once; a refusal of that one ends it",
			func = function()
				local cells, dones = {}, {}
				stub(NP, "Start", function(opts, done) cells[#cells + 1] = opts.cell dones[#dones + 1] = done return true end)
				stub(NavMeshNG, "SafeTimer", function(_, _, _, fn) fn() end)
				local savedAttempt = NP.attempted
				NP.attempted = nil
				setCvar("navmeshng_nav_cache", 0)
				expect(GetConVar("navmeshng_fallback_generate_cell"):GetDefault()).to.equal("13") -- the DEFAULT (an archived config.cfg may hold an older value: the test sets its own below)
				setCvar("navmeshng_fallback_generate_cell", 13)
				expect(NP.StartFallback()).to.beTrue()
				expect(cells[1]).to.equal(13)
				dones[1](nil, "the map is too big")
				expect(cells[2]).to.equal(26)
				dones[2](nil, "still too big")
				expect(#cells).to.equal(2)
				NP.attempted = savedAttempt
			end
		},
		{
			name = "fallback generation: a run on the 13 u grid that is cancelled does not start again on the 26 u one",
			func = function()
				local cells, dones = {}, {}
				stub(NP, "Start", function(opts, done) cells[#cells + 1] = opts.cell dones[#dones + 1] = done return true end)
				stub(NavMeshNG, "SafeTimer", function(_, _, _, fn) fn() end)
				local savedAttempt = NP.attempted
				NP.attempted = nil
				setCvar("navmeshng_nav_cache", 0)
				setCvar("navmeshng_fallback_generate_cell", 13)
				expect(NP.StartFallback()).to.beTrue()
				dones[1](nil, "cancelled")
				expect(#cells).to.equal(1)
				NP.attempted = savedAttempt
			end
		},
		{
			name = "O3 E6 cache: with navmeshng_nav_cache 1 a map with no mesh reads the cache first and builds nothing; a miss builds as before",
			func = function()
				local built, loaded = 0, 0
				stub(NP, "Start", function() built = built + 1 return true end)
				stub(NP, "LoadCache", function(sig) loaded = loaded + 1 expect(sig.gen).to.equal(NP.GEN_VERSION) return 42 end)
				local NF = {}
				stub(NavMeshNG.Bridge, "Fallback", function() return NF end)
				stub(NavMeshNG, "EmitReady", function() end)
				stub(NP, "GivenUp", function() return nil end)
				local savedAttempt = NP.attempted
				NP.attempted = nil
				setCvar("navmeshng_nav_cache", 1)
				expect(NP.StartFallback()).to.beTrue()
				expect(loaded).to.equal(1)
				expect(built).to.equal(0)
				expect(NF.lastBuild.source).to.equal("generator cache")
				NP.attempted = nil
				stub(NP, "LoadCache", function() loaded = loaded + 1 return nil, "no cache file" end)
				NP.StartFallback()
				expect(built).to.equal(1)
				expect(NP.cacheMiss).to.equal("no cache file")
				NP.attempted = savedAttempt
			end
		},
		{
			name = "N-2 snapshot: areas and links survive the trip to JSON (flat numbers, links by index)",
			func = function()
				local snap = {areas = {
					{id = 11, c = {0, 0, 5, 26, 0, 5, 26, 26, 6, 0, 26, 6}, to = {12}},
					{id = 12, c = {26, 0, 5, 52, 0, 5, 52, 26, 5, 26, 26, 5}, to = {11, 13}},
					{id = 13, c = {52, 0, 5, 78, 0, 5, 78, 26, 5, 52, 26, 5}, to = {}}
				}}
				local t = NP.EncodeSnapshot(snap, {map = "gm_x", bspSize = 99})
				local json = util.TableToJSON(t)
				local back = NP.DecodeSnapshot(util.JSONToTable(json))
				expect(back.map).to.equal("gm_x")
				expect(back.bspSize).to.equal(99)
				expect(#back.areas).to.equal(3)
				expect(back.areas[2].c[4]).to.equal(52)
				expect(back.areas[1].c[9]).to.equal(6)
				-- a link to an id that is not in the snapshot is dropped, the others come back by index
				expect(#back.areas[1].to).to.equal(1)
				expect(back.areas[1].to[1]).to.equal(2)
				expect(back.areas[2].to[2]).to.equal(3)
				expect(#back.areas[3].to).to.equal(0)
			end
		},
		{
			name = "N-2 snapshot: the JSON arrays of an encoded snapshot decode back",
			func = function()
				local snap = {areas = {
					{id = 5, c = {0, 0, 0, 26, 0, 0, 26, 26, 0, 0, 26, 0}, to = {6}},
					{id = 6, c = {26, 0, 0, 52, 0, 0, 52, 26, 0, 26, 26, 0}, to = {5}}
				}}
				local back = NP.DecodeSnapshot(util.JSONToTable(util.TableToJSON(NP.EncodeSnapshot(snap, {map = "gm_x", bspSize = 1}))))
				expect(#back.areas).to.equal(2)
				expect(back.areas[2].to[1]).to.equal(1)
			end
		},
		{
			name = "by default a generation keeps no diagnostic: no summary of its seeds, no callback for the ones it rejects",
			func = function()
				local got
				stub(NP, "PlanMesh", function(_, _, opt) got = opt return nil, "stopped by the test" end)
				local res, why = NP.Generate({world = room(520), spec = {spawns = {}}, replace = true})
				expect(res).to.beNil()
				expect(why).to.equal("stopped by the test")
				expect(got.keepDiag).to.beNil()
				expect(got.onReject).to.beNil()
			end
		},
		{
			name = "tests/lib/navnote.lua: asked, a plan gives the seeds it started from and the ones the generator rejected",
			func = function()
				local note = lib("tests/lib/navnote.lua")
				local po = {}
				local diag = note.Watch(po)
				local plan = NP.PlanMesh(room(520), {spawns = {{260, 260, 0}, {900, 900, 0}}}, po)
				note.Seeds(diag, plan)
				expect(plan.diag).to.beNil()
				expect(#diag.seeds).to.equal(4)
				expect(diag.seeds[1]).to.equal(260)
				expect(diag.seeds[4]).to.equal(1) -- 1: a trusted seed (a spawn, a ground node)
				expect(table.concat(diag.rejected, " ")).to.equal("900 900 0 2") -- 2: a spawn with no floor or no room for the body
			end
		},
		{
			name = "N-3 the coarse mesh: a walled room is covered by a few big areas, from its spawn, with the progress reported",
			func = function()
				local ticks = 0
				local plan, why = NP.PlanMesh(room(520), {spawns = {{260, 260, 0}}}, {tick = function() ticks = ticks + 1 end})
				expect(why).to.beNil()
				expect(plan.G.cell).to.equal(26)
				-- centres at 26, 52 ... 494: 19 x 19
				expect(plan.G.count).to.equal(361)
				expect(plan.R.count).to.beBetween(1, 20)
				expect(plan.stats.cells).to.equal(361)
				expect(ticks).to.beGreaterThan(0)
				local kept = 0

				for i = 1, plan.R.count do
					if plan.keep[i] then
						kept = kept + 1
					end
				end

				expect(kept).to.equal(plan.R.count)
			end
		},
		{
			name = "N-3 the coarse mesh: a map too big for the cap is refused, with a reason, before it eats the memory",
			func = function()
				local plan, why = NP.PlanMesh(room(520), {spawns = {{260, 260, 0}}}, {cap = 100})
				expect(plan).to.beNil()
				expect(why).to.contain("too big")
			end
		},
		{
			name = "N-3 the coarse mesh: with no seed (no spawn, no node, no floor under the lattice) there is nothing to build, said plainly",
			func = function()
				local plan, why = NP.PlanMesh(room(520), {spawns = {}}, {})
				expect(plan).to.beNil()
				expect(why).to.contain("no walkable seed")
				-- a spawn inside a wall is no seed either
				local p2, why2 = NP.PlanMesh(room(520), {spawns = {{-500, -500, 0}}}, {})
				expect(p2).to.beNil()
				expect(why2).to.contain("no walkable seed")
			end
		},
		{
			name = "the boxes of the doors are those of the shut doors, wherever they are during the generation: the doorway has its area all the same; a door on a carrier is shut where the carrier holds it",
			func = function()
				local function door(class, pos, ang, vars, parent)
					local e = {GetClass = function() return class end, HasSpawnFlags = function() return false end, GetParent = function() return parent or NULL end, GetInternalVariable = function(_, k) return vars[k] end}
					function e.GetPos() return pos end
					function e.GetAngles() return ang end
					function e.GetLocalPos() return parent and pos - parent.GetPos() or pos end
					e.GetLocalAngles = e.GetAngles
					function e.OBBMins() return Vector(0, -2, 0) end
					function e.OBBMaxs() return Vector(48, 2, 100) end
					-- turned by a quarter or not at all
					function e.WorldSpaceAABB() if ang.y == 0 then return pos + e.OBBMins(), pos + e.OBBMaxs() end return pos + Vector(-2, 0, 0), pos + Vector(2, 48, 100) end

					return e
				end

				local function boxes(...)
					local list = {...}
					stub(ents, "GetAll", function() return list end)
					local out = {}
					for i, b in ipairs(NP.DoorBoxes()) do for k = 1, 6 do b[k] = math.Round(b[k]) end out[i] = table.concat(b, " ") end

					return table.concat(out, ", ")
				end

				local slide = {m_vecPosition1 = Vector(100, 0, 0), m_vecPosition2 = Vector(100, 0, 110)}
				local shut = "100 -2 0 148 2 100"

				for _, class in ipairs({"func_door", "func_movelinear", "momentary_door"}) do
					expect(boxes(door(class, Vector(100, 0, 0), Angle(0, 0, 0), slide))).to.equal(shut)
					expect(boxes(door(class, Vector(100, 0, 110), Angle(0, 0, 0), slide))).to.equal(shut)
				end

				for class, vars in pairs({func_door_rotating = {m_vecAngle1 = Vector(0, 0, 0), m_vecAngle2 = Vector(0, 90, 0)}, prop_door_rotating = {m_angRotationClosed = Vector(0, 0, 0), m_angRotationOpenForward = Vector(0, 90, 0)}}) do
					expect(boxes(door(class, Vector(100, 0, 0), Angle(0, 0, 0), vars))).to.equal(shut)
					expect(boxes(door(class, Vector(100, 0, 0), Angle(0, 90, 0), vars))).to.equal(shut)
				end

				local lift = {IsValid = function() return true end, GetPos = function() return Vector(100, 0, 500) end, GetAngles = function() return Angle(0, 0, 0) end}
				expect(boxes(door("func_door", Vector(160, 0, 500), Angle(0, 0, 0), {m_vecPosition1 = Vector(0, 0, 0), m_vecPosition2 = Vector(60, 0, 0)}, lift))).to.equal("100 -2 500 148 2 600")
				-- its places are not known: where it is
				expect(boxes(door("prop_door_rotating", Vector(100, 0, 0), Angle(0, 90, 0), {}), door("func_brush", Vector(0, 0, 0), Angle(0, 0, 0), {}))).to.equal("98 0 0 102 48 100")
			end
		},
		{
			name = "N-3 the lattice finds the room when no spawn is in it (bounds only)",
			func = function()
				local plan = NP.PlanMesh(room(520), {bounds = {x0 = -200, y0 = -200, x1 = 720, y1 = 720, top = 500}, spacing = 200}, {})
				expect(plan).to.exist()
				expect(plan.G.count).to.equal(361)
			end
		}
	}
})
