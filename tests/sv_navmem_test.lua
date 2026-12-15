-- MEM-1 the MEMORY of the navmesh tools (lua/navmeshng/sv_navmem.lua and the memory side of lua/navmeshng/navgen/sv_navgen.lua). GLuaTest format, server realm, pure except
-- the last cases (data/ files of our own, made and removed by the test). Research read: (the measures: bytes per cell, the real limit),
-- (the 5.8 M cell build) (1.07 GB on gm_flatgrass) (LuaJIT rules).
-- Plain words: "Lua memory" = the memory the game's scripts can use. The generator estimates it BEFORE it builds and refuses above the memory cap with a message
-- that says what to do, instead of filling the machine.

local NG, NM, NP

local BODY, HALF, STEP = 26, 13, 18

-- a flat floor at z = 0 with walls {x0, y0, x1, y1, z0, z1}
local function world(walls)
	local W = {}

	function W.fits(x, y, z)
		for _, b in ipairs(walls) do
			if b[6] > z + STEP and b[5] < z + 72 and x + HALF > b[1] and x - HALF < b[3] and y + HALF > b[2] and y - HALF < b[4] then
				return false
			end
		end

		return true
	end

	function W.floor(x, y, zHint)
		if 0 > zHint + 20 or 0 < zHint - 64 then return nil end

		return 0
	end

	function W.sweep(ax, ay, az, bx, by, bz)
		for i = 1, 5 do
			local t = i / 5
			if not W.fits(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t) then return false end
		end

		return true
	end

	function W.below(x, y, zFrom)
		for _, b in ipairs(walls) do
			if x >= b[1] and x <= b[3] and y >= b[2] and y <= b[4] and b[5] < zFrom and zFrom < b[6] then return nil, "solid" end
		end

		return 0, true
	end

	return W
end

local function ring(x0, y0, x1, y1)
	return {{x0 - 20, y0 - 20, x0, y1 + 20, -500, 200}, {x1, y0 - 20, x1 + 20, y1 + 20, -500, 200}, {x0 - 20, y0 - 20, x1 + 20, y0, -500, 200}, {x0 - 20, y1, x1 + 20, y1 + 20, -500, 200}}
end

return ({
	groupName = "NavMeshNG navmesh memory (MEM-1)",
	beforeAll = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
		NM = NavMeshNG.NavMem
		NP = NavMeshNG.NavPrep
	end,
	cases = {
		{
			name = "MEM-1 the sampled cells keep no world-position arrays (x, y are ix * cell, iy * cell): NG.CellXY gives them",
			func = function()
				local G = NG.Sample(world(ring(0, 0, 260, 260)), {{130, 130, 0}})

				expect(G.count).to.equal(361)
				expect(G.x).to.beNil()
				expect(G.y).to.beNil()
				expect(NG.CellXY).to.exist()

				for c = 1, G.count do
					local x, y = NG.CellXY(G, c)
					expect(x).to.equal(G.ix[c] * G.cell)
					expect(y).to.equal(G.iy[c] * G.cell)
					expect(x).to.beBetween(13 - 1e-6, 247 + 1e-6)
				end
			end
		},
		{
			name = "MEM-1 NG.CellOrder gives the cells in the order of the old key sort (column, then floor height), with no hash of a key per cell",
			func = function()
				expect(NG.CellOrder).to.exist()

				-- three floors stacked in one region and a pillar: columns with several cells
				-- walls up to z = 600 so that every floor is closed (a floor above the walls would be an endless plane)
				local walls = ring(0, 0, 400, 300)
				for _, w in ipairs(walls) do w[6] = 600 end
				local W = world(walls)
				local floors = {0, 120, 260}
				W.floor = function(x, y, zHint)
					local best
					for _, f in ipairs(floors) do
						if f <= zHint + 20 and f >= zHint - 64 and (not best or f > best) then best = f end
					end
					return best
				end
				local G = NG.Sample(W, {{100, 100, 0}, {100, 100, 120}, {300, 200, 260}})
				expect(G.count > 1000).to.beTrue()

				-- the oracle: the order the generator used until MEM-1 (a sort of column key * 100000 + floor(z + 50000))
				local keys, owner = {}, {}
				for c = 1, G.count do
					local k = NG.Key(G.ix[c], G.iy[c]) * 100000 + math.floor(G.zv[c] + 50000)
					keys[c] = k
					owner[k] = c
				end
				table.sort(keys)

				local order = NG.CellOrder(G)
				expect(#order).to.equal(G.count)
				for i = 1, G.count do
					expect(order[i]).to.equal(owner[keys[i]])
				end
			end
		},
		{
			name = "MEM-1 NG.Sample with opt.cellCap stops past the cap and says why; under the cap the mesh is the same",
			func = function()
				local W = world(ring(0, 0, 260, 260))
				local G, why = NG.Sample(W, {{130, 130, 0}}, {cellCap = 100})

				expect(G).to.beNil()
				expect(tostring(why)).to.contain("cap")

				local G2 = NG.Sample(W, {{130, 130, 0}}, {cellCap = 400})
				local G3 = NG.Sample(W, {{130, 130, 0}})

				expect(G2.count).to.equal(361)
				expect(NG.DirsHash(G2)).to.equal(NG.DirsHash(G3))
			end
		},
		{
			name = "MEM-1 NM.EstimateCells: from a mesh surface (surface / cell^2) and from the lattice seeds (each lattice floor stands for spacing^2 of floor)",
			func = function()
				expect(NM).to.exist()
				expect(NM.EstimateCells).to.exist()

				-- gm_construct: the shipped mesh covers 99 202 685 u2, the generator sampled 590 441 cells of 13 u
				local c = NM.EstimateCells({surface = 99202685, cell = 13})
				expect(c).to.beBetween(590441 * 0.9, 590441 * 1.1)

				-- gm_flatgrass, world seeds: 5 929 lattice seeds every 400 u gave 5 585 563 cells
				local f = NM.EstimateCells({lattice = 5929, spacing = 400, trusted = 285, cell = 13})
				expect(f).to.beBetween(5585563 * 0.8, 5585563 * 1.25)

				-- a coarser cell (26) is a quarter of the cells
				expect(NM.EstimateCells({surface = 99202685, cell = 26})).to.beBetween(c / 4 - 1, c / 4 + 1)
			end
		},
		{
			name = "MEM-1 the memory cap is not a setting: 10 GB on a 64-bit game, 1.5 GB on a 32-bit one, read from jit.arch (no convar)",
			func = function()
				expect(NM.CapMBFor("x64")).to.equal(10240)
				expect(NM.CapMBFor("x86")).to.equal(1500)
				expect(NM.CapMBFor(nil)).to.equal(1500)
				expect(NM.CapMB()).to.equal(NM.CapMBFor(jit and jit.arch))
				expect(GetConVar("navmeshng_navgen_mem_mb")).to.beNil()
				expect(NavMeshNG.CONVARS and NavMeshNG.CvarFlagsOf and NavMeshNG.CvarFlagsOf.navmeshng_navgen_mem_mb).to.beNil()
			end
		},
		{
			name = "MEM-1 NM.EstimateMB and NM.Check: above the memory cap the build is refused with what to do (coarser grid, a region, the engine generator --grid)",
			func = function()
				expect(NM.EstimateMB).to.exist()
				local small = NM.EstimateMB(590441)
				local big = NM.EstimateMB(5585563)

				expect(small > 20 and small < 400).to.beTrue()
				expect(big > small * 9).to.beTrue()

				local ok, msg = NM.Check(5585563, 100)
				expect(ok).to.beFalse()
				expect(msg).to.contain("64-bit")
				expect(msg).to.contain("--grid")
				expect(msg).to.contain("26")
				expect(msg).to.contain("MB")

				expect(NM.Check(590441, 100000)).to.beTrue()
				expect(NM.CellCap(100)).to.beBetween(1, 5585563)
				expect(NM.EstimateMB(NM.CellCap(100))).to.beBetween(99, 101)
			end
		},
		{
			-- fboreas 2026-12-04: the header of sv_navmem.lua claimed, from a calculation (not a run), that 260 B a cell did NOT cover gm_boreas (339-415 B). Three real runs of
			-- tools/mem_bench_job.lua on gm_boreas (4 651 754 cells) gave the same peak each time, 967.0 / 967.1 / 967.2 MB = 218.0 B a cell (the peak of that map is in the
			-- LINKS phase, where the collector timing that moves gm_construct's cells phase between 189 and 244 B counts for nothing) and 732.7 MB held = 165.2 B a cell once built.
			-- This pins the worst reading measured of each map under what the estimator counts: a figure changed without a new measure turns it red.
			name = "MEM-1 the bytes per cell the estimator counts cover the worst measured reading of gm_construct and gm_boreas (peak and steady), and the default cap lets both build",
			func = function()
				local measured = {
					{map = "gm_construct", cells = 590441, peak = 244, steady = 114}, -- 8 runs of navmem_job, BATTERY-5 (the 243.6 and 238 ones: the collector ended a cycle late)
					{map = "gm_boreas", cells = 4651754, peak = 218.0, steady = 165.2}, -- 3 runs of mem_bench_job, fboreas 2026-12-04
				}

				for _, m in ipairs(measured) do
					expect(NM.PEAK_BYTES >= m.peak).to.beTrue()
					expect(NM.STEADY_BYTES >= m.steady).to.beTrue()
					expect(NM.EstimateMB(m.cells) >= m.cells * m.peak / NM.MB).to.beTrue()
					expect(NM.Check(m.cells, 1500)).to.beTrue() -- memory cap 1500: both maps are allowed to build
				end
			end
		},
		{
			name = "MEM-1 the coarse mesh of sv_navprep is refused BEFORE sampling when its estimate passes the memory cap (no cell sampled)",
			func = function()
				local W = world(ring(0, 0, 2600, 2600))
				local samples = 0
				local fits = W.fits
				W.fits = function(...) samples = samples + 1 return fits(...) end

				local plan, why = NP.PlanMesh(W, {spawns = {{1300, 1300, 0}}, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = 2600, y1 = 2600, top = 100}, spacing = 400}, {cell = 26, memMB = 0.01})

				expect(plan).to.beNil()
				expect(tostring(why)).to.contain("64-bit")
				-- the seeds were probed (a few fits tests each, about 64 probes), the flood never ran (it would test about 10 000 cells)
				expect(samples < 1000).to.beTrue()

				local plan2 = NP.PlanMesh(W, {spawns = {{1300, 1300, 0}}, nodes = {}, bounds = {x0 = 0, y0 = 0, x1 = 2600, y1 = 2600, top = 100}, spacing = 400}, {cell = 26, memMB = 10000})
				expect(plan2).to.exist()
			end
		},
		{
			name = "MEM-1 NM.CleanupPlan deletes only OUR files older than the age, keeps the newest backups of each map whatever their age, never a path outside our folders",
			func = function()
				expect(NM.CleanupPlan).to.exist()
				local day = 86400
				local now = 100 * day
				local files = {
					{path = "navmeshng_navbackup/gm_construct_20260101-000000.nav.dat", time = now - 90 * day, size = 7000000},
					{path = "navmeshng_navbackup/gm_construct_20260101-000000.json", time = now - 90 * day, size = 300},
					{path = "navmeshng_navbackup/gm_construct_20260201-000000.nav.dat", time = now - 60 * day, size = 7000000},
					{path = "navmeshng_navbackup/gm_construct_20260201-000000.json", time = now - 60 * day, size = 300},
					{path = "navmeshng_navbackup/gm_construct_20260301-000000.nav.dat", time = now - 40 * day, size = 7000000},
					{path = "navmeshng_navbackup/gm_construct_20260401-000000.nav.dat", time = now - 35 * day, size = 7000000},
					{path = "navmeshng_navdiff/old.json", time = now - 45 * day, size = 900000},
					{path = "navmeshng_navdiff/new.json", time = now - 2 * day, size = 900000},
					{path = "gsol_navfallback/d1_canals_01.json", time = now - 99 * day, size = 500000},
					{path = "gsol_traces/old_journal.json", time = now - 99 * day, size = 1000},
					{path = "navmeshng_membench/gm_construct.json", time = now - 50 * day, size = 20000},
					{path = "../maps/gm_construct.nav", time = now - 400 * day, size = 7000000},
					{path = "somebody_else/file.txt", time = now - 400 * day, size = 10}
				}

				-- NGFIX N1: the folders of the SOLDIER addon (its fallback caches, its journals) are named by the bridge, from the host: no host, no such folder is ours
				local savedHost = NavMeshNG.Host

				local ok, err = pcall(function()
				NavMeshNG.Host = nil

				local noHost = NM.CleanupPlan(files, now, {days = 30, keepBackups = 2, caches = true})
				local delNoHost = {}
				for _, f in ipairs(noHost.delete) do delNoHost[f.path] = true end

				expect(delNoHost["gsol_navfallback/d1_canals_01.json"]).to.beNil()
				expect(delNoHost["gsol_traces/old_journal.json"]).to.beNil()
				expect(delNoHost["navmeshng_membench/gm_construct.json"]).to.beTrue()

				NavMeshNG.Host = {Module = function() return nil end, Cvar = function() return nil end}

				local plan = NM.CleanupPlan(files, now, {days = 30, keepBackups = 2})
				local del = {}
				for _, f in ipairs(plan.delete) do del[f.path] = true end

				-- the two newest backups of gm_construct are kept (35 and 40 days old), the two older ones and their manifests go
				expect(del["navmeshng_navbackup/gm_construct_20260101-000000.nav.dat"]).to.beTrue()
				expect(del["navmeshng_navbackup/gm_construct_20260101-000000.json"]).to.beTrue()
				expect(del["navmeshng_navbackup/gm_construct_20260201-000000.nav.dat"]).to.beTrue()
				expect(del["navmeshng_navbackup/gm_construct_20260301-000000.nav.dat"]).to.beNil()
				expect(del["navmeshng_navbackup/gm_construct_20260401-000000.nav.dat"]).to.beNil()
				expect(del["navmeshng_navdiff/old.json"]).to.beTrue()
				expect(del["navmeshng_navdiff/new.json"]).to.beNil()
				expect(del["navmeshng_membench/gm_construct.json"]).to.beTrue()
				-- the fallback caches are what makes the next load of an HL2 map fast: kept unless asked (they are small)
				expect(del["gsol_navfallback/d1_canals_01.json"]).to.beNil()
				expect(del["../maps/gm_construct.nav"]).to.beNil()
				expect(del["somebody_else/file.txt"]).to.beNil()
				expect(del["gsol_traces/old_journal.json"]).to.beTrue()
				expect(plan.bytes).to.equal(7000000 * 2 + 300 * 2 + 900000 + 20000 + 1000)

				local all = NM.CleanupPlan(files, now, {days = 30, keepBackups = 2, caches = true})
				local del2 = {}
				for _, f in ipairs(all.delete) do del2[f.path] = true end
				expect(del2["gsol_navfallback/d1_canals_01.json"]).to.beTrue()
				end)

				NavMeshNG.Host = savedHost

				if not ok then error(err, 0) end
			end
		},
		{
			name = "MEM-1 the model of rooms is refused above navmeshng_rooms_mem_mb (Rooms.MemCheck: the estimate per area, a message that says what to do)",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local R = NavMeshNG.Rooms
				expect(R.MemCheck).to.exist()

				-- gm_boreas, 66 989 areas: measured peak 130 MB; the estimate must cover it and stay under the default cap
				expect(R.RoomsEstimateMB(66989) >= 130).to.beTrue()
				expect(R.RoomsEstimateMB(66989) < 600).to.beTrue()
				expect(R.MemCheck(66989, 600)).to.beTrue()

				local ok, msg = R.MemCheck(66989, 50)
				expect(ok).to.beFalse()
				expect(msg).to.contain("navmeshng_rooms_mem_mb")
				expect(msg).to.contain("distance rings")
			end
		},
		{
			-- gm_boreas: the graph's 172 729 link records were 46 MB of the model's 72 MB, and nothing reads them once the rooms are cut (R.Of needs byId only)
			name = "MEM-1 the built room model drops the graph's links and area list (only byId stays) and still answers Rooms.Of",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			when = navmesh.GetNavAreaCount() > 0,
			func = function()
				local R = NavMeshNG.Rooms
				local had = R.Model
				expect(R.BuildNow()).to.beTrue()
				local m = R.Model
				expect(m.g.links).to.beNil()
				expect(m.g.areas).to.beNil()
				expect(m.g.byId).to.exist()

				local a = navmesh.GetAllNavAreas()[1]
				local id = m.g.byId[a:GetID()]
				expect(id).to.exist()
				-- an area that is in a room answers its room by its position
				local found = 0
				for i, rid in pairs(m.res.roomOf) do
					if found >= 5 then break end
					found = found + 1
					expect(rid).to.beGreaterThan(0)
				end
				expect(found > 0).to.beTrue()
				R.Model = had
			end
		},
		{
			name = "MEM-1 NM.ListOurFiles reads only our folders of data/ (a file of ours is found with its size and time)",
			func = function()
				file.CreateDir("navmeshng_membench")
				file.Write("navmeshng_membench/navmem_test_probe.json", "{}")

				local found
				for _, f in ipairs(NM.ListOurFiles()) do
					expect(string.find(f.path, "..", 1, true)).to.beNil()
					if f.path == "navmeshng_membench/navmem_test_probe.json" then found = f end
				end

				file.Delete("navmeshng_membench/navmem_test_probe.json")

				expect(found).to.exist()
				expect(found.size).to.equal(2)
				expect(found.time > 0).to.beTrue()
			end
		}
	}
})
