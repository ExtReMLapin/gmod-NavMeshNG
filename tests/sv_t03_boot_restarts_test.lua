-- THE BOOT FLOW OVER SEVERAL STARTS OF ONE SERVER (T03, 2026-12-22): what one map load leaves on the disk is what the next one decides on. GLuaTest format, server realm.
-- sv_navboot_test.lua looks at one run at a time, with an answer of the check given by hand. Here nothing is given: the decision (NB.Run, NB.Plan), the check (NavSnap.Verify, SavedHashes), the writer with its
-- backups (NavSave) and the reader (NavRead.Parse) are the real ones, over a disk made of two tables. Only the engine is made up: the generator (it writes the two-area file of NG.FitGrid, then "makes" a mesh of
-- the floor of the map) and navmesh.Save. A start of the server = new Lua state = NB.ranFor and NB.kept forgotten.
-- Nothing is written to garrysmod/maps, the live mesh is not touched; one cache file of a made-up map is written to data/navmeshng_nav/ and deleted.
-- The same story on a real map with the real engine: tests/jobs/boot_flow_job.lua and sv_t03_boot_live_test.lua.

local NB, NP, NS, NSV, NR, NM
local MAP, PATH = "t03_boot_fakemap", "maps/t03_boot_fakemap.nav"
local DIR = "navmeshng_navbackup/"
local DAY = 86400
local real = {}

local function u8(n) return string.char(n % 256) end
local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(n) return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end

local function f32(x)
	if x == 0 then return "\0\0\0\0" end

	local m, e = math.frexp(x)
	local E = e + 126
	local man = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(man % 256, math.floor(man / 256) % 256, math.floor(man / 65536) % 128 + (E % 2) * 128, math.floor(E / 2))
end

-- a .nav file (version 16, the layout of the engine) of n areas in a row at the height z, with the attributes attr[i]
local function navFile(n, z, attr)
	local parts = {u32(0xFEEDFACE), u32(16), u32(0), u32(123456), u8(1), u16(0), u8(0), u32(n)}

	for i = 1, n do
		parts[#parts + 1] = u32(i) .. u32(attr and attr[i] or 0) .. f32(i * 32) .. f32(0) .. f32(z) .. f32(i * 32 + 32) .. f32(32) .. f32(z) .. f32(z) .. f32(z)
		parts[#parts + 1] = u32(i < n and 1 or 0) .. (i < n and u32(i + 1) or "") .. u32(0) .. u32(0) .. u32(0)
		parts[#parts + 1] = u8(0) .. u32(0) .. u16(0) .. u32(0) .. u32(0) .. f32(0) .. f32(0) .. f32(1) .. f32(1) .. f32(1) .. f32(1) .. u32(0) .. u32(0)
	end

	parts[#parts + 1] = u32(0)

	return table.concat(parts)
end

local TINY = navFile(2, 1)

-- the server: disk.mod = garrysmod/, disk.addon = what a mounted addon ships, disk.data = data/ ({text, time}); floor = the height of the map's floor, hash = the identity of the map
local function newServer(o)
	local S = {mod = {}, addon = {}, data = {}, floor = 10, hash = string.rep("a1", 32), clock = 1790000000, built = 0, saves = 1}

	for k, v in pairs(o or {}) do S[k] = v end

	local W = {}
	S.disk = W

	local function get(path, id)
		if id == "DATA" then return S.data[path] and S.data[path].text end
		if id == "GAME" then return S.mod[path] or S.addon[path] end

		return S.mod[path]
	end

	function W.map() return MAP end
	function W.now() return S.clock end
	function W.areaCount() local m = S.mem and NR.Parse(S.mem) return m and #m.areas or 0 end
	function W.isLoaded() return S.mem ~= nil end
	function W.busy() return false end
	function W.counts() return NR.Counts(NR.Parse(S.mem)) end
	function W.exists(path, id) return get(path, id) ~= nil end
	function W.size(path, id) local d = get(path, id) return d and #d or -1 end
	W.read = get
	function W.mkdir() end
	function W.write(path, text) S.data[path] = {text = text, time = S.clock} end

	function W.find()
		local out = {}

		for p in pairs(S.data) do
			local name = string.match(p, "^" .. DIR .. "(.*%.json)$")

			if name then out[#out + 1] = name end
		end

		return out
	end

	function W.sha256(s) return util.SHA256(s) end
	function W.mapHash() return S.hash end
	function W.json(t) return util.TableToJSON(t) end
	function W.unjson(s) return util.JSONToTable(s) end
	function W.save() if not S.diskFull then S.mod[PATH] = S.mem end end
	function W.parse(d) return NR.Parse(d) end
	function W.meshOrigin() return NP.MeshOrigin() end

	function W.rebuild(mesh)
		S.mem = navFile(#mesh.areas, mesh.areas[1].nw[3])

		return {areas = #mesh.areas, failed = 0}
	end

	-- what NP.MeshSource asks the engine
	game.GetMap = function() return MAP end
	navmesh.GetNavAreaCount = W.areaCount

	return S
end

-- what the end of a generation notes (NP.Start)
local function generated()
	local NF = NavMeshNG.Bridge.Fallback()
	NF.builtFor, NF.lastBuild = MAP, {areas = 5, source = "generator"}
	NP.MarkReplaced("generator", 5)
end

-- one start of the server on the map. stopAt: "grid" = the level changes just after the tiny file of NG.FitGrid was written, "sampling" = before anything was written. Returns the plan of the run.
local function start(S, stopAt)
	NB.ranFor, NB.kept, NB.last = nil, nil, nil
	NP.ClearReplaced()
	NavMeshNG.Bridge.Fallback().builtFor = nil
	S.clock = S.clock + 60
	S.mem = S.mod[PATH] or S.addon[PATH] -- what the engine loads
	S.info, S.verdict, S.said = nil, nil, {}

	local W = {}

	function W.map() return MAP end
	function W.cvar(name) return ({navmeshng_navboot = 1, navmeshng_navboot_save = S.saves})[name] end
	function W.busy() return false end

	function W.verify()
		local saved, savedMaps, savedMade = NS.SavedHashes(MAP, S.disk)
		local v = NS.Judge({map = MAP, nav = S.mod[PATH], saved = saved, savedMaps = savedMaps, savedMade = savedMade, mapHash = S.hash, liveAreas = S.disk.areaCount(), oldest = NP.GEN_OLDEST})
		S.verdict = v.verdict

		return v
	end

	function W.say(text) S.said[#S.said + 1] = text end
	function W.after(_, fn) fn() end
	function W.announce(info) S.info = info end
	function W.save() return NB.SaveMesh(S.disk) end

	function W.generate(done, save)
		S.built = S.built + 1

		if stopAt == "sampling" then return end

		if save and NB.KeepOriginal(S.disk) then S.mod[PATH] = TINY end

		if stopAt == "grid" then return end

		S.mem = navFile(5, S.floor)
		generated()
		done({areas = 5, seconds = 1})
	end

	return NB.Run(W)
end

local function backups(S)
	local out = {}

	for p, f in pairs(S.data) do
		if string.EndsWith(p, ".nav.dat") then out[#out + 1] = f.text end
	end

	return out
end

-- navmeshng_nav_cleanup confirm, on the disk of the server
local function cleanup(S)
	local files = {}

	for p, f in pairs(S.data) do files[#files + 1] = {path = p, time = f.time, size = #f.text} end

	local plan = NM.CleanupPlan(files, S.clock, {days = 30, keepBackups = 3})

	for _, f in ipairs(plan.delete) do S.data[f.path] = nil end

	return #plan.delete
end

local FOREIGN = navFile(7, 99)

local function command(S, kind, ...)
	S.clock = S.clock + 60

	return NSV.Command(nil, kind, {...}, S.disk)
end

-- the records of the saves changed as change(record), the way another version of the addon wrote them
local function rewrite(S, change)
	for p, f in pairs(S.data) do
		if string.EndsWith(p, ".json") then
			local m = util.JSONToTable(f.text)
			change(m)
			f.text = util.TableToJSON(m)
		end
	end
end

-- one start that must keep the file: whose mesh it is for NavRepair and the carry
local function kept(S)
	expect(start(S).act).to.equal("keep")

	return NP.MeshSource()
end

local function rebuildLines(S)
	local out = {}

	for _, text in ipairs(S.said) do
		if string.find(text, "navmeshng_nav_prepare", 1, true) then out[#out + 1] = text end
	end

	return out
end

return ({
	groupName = "NavBoot over several starts of one server (T03, server, made-up disk)",
	beforeAll = function()
		NB, NP, NS, NSV, NR, NM = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavSave, NavMeshNG.NavRead, NavMeshNG.NavMem
		real.oldest = NP.GEN_OLDEST
		real.ranFor, real.kept, real.last, real.saveLast = NB.ranFor, NB.kept, NB.last, NSV.last
		real.replaced = NP.Replaced()
		real.builtFor, real.lastBuild = NavMeshNG.Bridge.Fallback().builtFor, NavMeshNG.Bridge.Fallback().lastBuild
		real.GetMap, real.GetNavAreaCount = game.GetMap, navmesh.GetNavAreaCount
	end,
	afterEach = function()
		game.GetMap, navmesh.GetNavAreaCount = real.GetMap, real.GetNavAreaCount
		NP.GEN_OLDEST = real.oldest
		NP.ClearReplaced()
		NB.ranFor, NB.kept, NB.last, NSV.last = real.ranFor, real.kept, real.last, real.saveLast
		NavMeshNG.Bridge.Fallback().builtFor, NavMeshNG.Bridge.Fallback().lastBuild = real.builtFor, real.lastBuild

		if real.replaced then NP.MarkReplaced(real.replaced.source, real.replaced.areas) end

		file.Delete(NP.CachePath(MAP))
		NS.hashes[MAP] = nil
	end,
	cases = {
		{
			name = "a map with no .nav: the first start builds and saves, every later start keeps that file and builds nothing",
			func = function()
				local S = newServer()
				expect(start(S).act).to.equal("generate")
				expect(S.verdict).to.equal("none")
				expect(S.info.saved).to.equal("saved")
				expect(S.mod[PATH]).to.equal(navFile(5, 10))
				expect(#backups(S)).to.equal(0)

				for _ = 1, 3 do
					expect(start(S).act).to.equal("keep")
					expect(S.verdict).to.equal("ours_saved")
				end

				expect(S.built).to.equal(1)
				expect(S.mod[PATH]).to.equal(navFile(5, 10))
			end
		},
		{
			name = "the map is updated: one new build on the new floor, then kept; the mesh of the old version is in the backups; the old version of the map put back is a change too",
			func = function()
				local S = newServer()
				start(S)
				local first = S.hash
				S.hash, S.floor = string.rep("b2", 32), 50
				expect(start(S).act).to.equal("generate")
				expect(S.verdict).to.equal("stale_map")
				expect(S.mod[PATH]).to.equal(navFile(5, 50))
				expect(backups(S)[1]).to.equal(navFile(5, 10))
				expect(start(S).act).to.equal("keep")

				S.hash, S.floor = first, 10
				expect(start(S).act).to.equal("generate")
				expect(S.verdict).to.equal("stale_map")
				expect(start(S).act).to.equal("keep")
				expect(S.built).to.equal(3)
			end
		},
		{
			name = "a .nav that is not ours (a file of maps/, a file an addon ships, ours edited by hand outside of the addon): replaced once, its bytes in the backups, then kept",
			func = function()
				for _, case in ipairs({"maps", "addon", "edited"}) do
					local S = newServer()

					if case == "maps" then
						S.mod[PATH] = FOREIGN
					elseif case == "addon" then
						S.addon[PATH] = FOREIGN
					else
						start(S)
						S.mod[PATH] = FOREIGN
						S.built = 0
					end

					expect(case .. ":" .. start(S).act).to.equal(case .. ":generate")
					expect(case .. ":" .. S.verdict).to.equal(case .. ":" .. (case == "addon" and "none" or "foreign"))
					expect(#backups(S)).to.equal(1)
					expect(backups(S)[1]).to.equal(FOREIGN)
					expect(start(S).act).to.equal("keep")
					expect(S.built).to.equal(1)
				end
			end
		},
		{
			name = "a mesh edited in the game and written with navmeshng_nav_save confirm is ours: the next start keeps the edit",
			func = function()
				local S = newServer()
				start(S)
				S.mem = navFile(6, 10)
				NSV.Command(nil, "save", {"confirm"}, S.disk)
				expect(S.mod[PATH]).to.equal(navFile(6, 10))
				expect(start(S).act).to.equal("keep")
				expect(S.built).to.equal(1)
			end
		},
		{
			name = "navmeshng_navboot_save 0: every start builds, no byte is written anywhere, the file that is there stays; back to 1, the next start saves",
			func = function()
				local S = newServer({saves = 0})
				S.mod[PATH] = FOREIGN

				for i = 1, 3 do
					expect(start(S).act).to.equal("generate")
					expect(S.info.saved).to.equal("off")
					expect(S.built).to.equal(i)
					expect(S.mod[PATH]).to.equal(FOREIGN)
					expect(next(S.data)).to.beNil()
				end

				S.saves = 1
				start(S)
				expect(S.info.saved).to.equal("saved")
				expect(start(S).act).to.equal("keep")
			end
		},
		{
			name = "the level changes before anything is written: the next start builds, nothing was lost",
			func = function()
				local S = newServer()
				S.mod[PATH] = FOREIGN
				start(S, "sampling")
				expect(S.info).to.beNil()
				expect(S.mod[PATH]).to.equal(FOREIGN)
				expect(start(S).act).to.equal("generate")
				expect(S.info.saved).to.equal("saved")
				expect(start(S).act).to.equal("keep")
			end
		},
		{
			name = "the level changes when maps/ holds the tiny file of the lookup grid, twice in a row: it is never taken for a mesh, the original is still in the backups, the third start ends the work",
			func = function()
				for _, original in ipairs({FOREIGN, false}) do
					local S = newServer()
					S.mod[PATH] = original or nil
					start(S, "grid")
					expect(S.mod[PATH]).to.equal(TINY)
					expect(S.info).to.beNil()
					expect(start(S, "grid").act).to.equal("generate")
					expect(start(S).act).to.equal("generate")
					expect(S.info.saved).to.equal("saved")
					expect(S.mod[PATH]).to.equal(navFile(5, 10))
					expect(table.HasValue(backups(S), FOREIGN)).to.equal(original ~= false)
					expect(start(S).act).to.equal("keep")
					expect(S.built).to.equal(3)
				end
			end
		},
		{
			name = "the disk refuses the write: the end message says so, nothing is recorded as ours, the next start tries again",
			func = function()
				local S = newServer({diskFull = true})
				start(S)
				expect(S.info.ok).to.beTrue()
				expect(S.info.saved).to.equal("failed")
				S.diskFull = false
				expect(start(S).act).to.equal("generate")
				expect(S.info.saved).to.equal("saved")
				expect(start(S).act).to.equal("keep")
			end
		},
		{
			name = "navmeshng_nav_cleanup 40 days after a mesh REPLACED a file: the record of the mesh in use stays, the next start keeps it",
			func = function()
				local S = newServer()
				S.mod[PATH] = FOREIGN
				start(S)
				S.clock = S.clock + 40 * DAY
				cleanup(S)
				expect(start(S).act).to.equal("keep")
			end
		},
		{
			name = "navmeshng_nav_cleanup 40 days after a mesh was CREATED on a map that had none: the record of the mesh in use stays, the next start keeps it",
			func = function()
				local S = newServer()
				start(S)
				S.clock = S.clock + 40 * DAY
				cleanup(S)
				local plan = start(S)
				expect(S.verdict).to.equal("ours_saved") -- "foreign" when the only record of our own file (a .json with no .nav.dat beside it) was deleted
				expect(plan.act).to.equal("keep")
				expect(S.built).to.equal(1)
			end
		},
		{
			name = "a mesh the addon generated is ours at every later start, also once an admin edited it and wrote it with navmeshng_nav_save; the record says who made it and with which version",
			func = function()
				local S = newServer()
				S.mod[PATH] = FOREIGN
				start(S)
				expect(kept(S)).to.equal("generator")
				S.mem = navFile(6, 10)
				command(S, "save", "confirm")
				expect(NP.MeshSource()).to.equal("generator")
				expect(kept(S)).to.equal("generator")
				rewrite(S, function(m)
					expect(m.source).to.equal("generator")
					expect(m.gen).to.equal(NP.GEN_VERSION)
				end)
			end
		},
		{
			name = "a mesh that was restored is not ours: neither after the restore, nor saved again, nor at the later starts, though the addon generated one before it in the same session",
			func = function()
				local S = newServer()
				S.mod[PATH] = FOREIGN
				start(S)
				local base

				for p in pairs(S.data) do base = string.match(p, "([^/]+)%.nav%.dat$") or base end

				command(S, "restore", base, "confirm")
				expect(S.mod[PATH]).to.equal(FOREIGN)
				expect(NP.MeshSource()).to.equal("engine")
				expect(kept(S)).to.equal("engine")

				-- edited and saved, at the later start and in the session of a generation
				S.mem = navFile(8, 99)
				command(S, "save", "confirm")
				expect(kept(S)).to.equal("engine")
				generated()
				command(S, "restore", base, "confirm")
				S.mem = navFile(9, 99)
				command(S, "save", "confirm")
				expect(kept(S)).to.equal("engine")
				expect(S.built).to.equal(1)
			end
		},
		{
			name = "a mesh of the map's author that an admin edited and saved by hand (navmeshng_navboot 0) is kept and is not ours",
			func = function()
				local S = newServer()
				S.mod[PATH], S.mem = FOREIGN, navFile(8, 99)
				NB.last = {map = MAP}
				NP.ClearReplaced()
				NavMeshNG.Bridge.Fallback().builtFor = nil
				command(S, "save", "confirm")
				expect(kept(S)).to.equal("engine")
			end
		},
		{
			name = "a record of the published version has no source: ours when the boot flow wrote it (by navboot) and it restored nothing",
			func = function()
				NP.GEN_OLDEST = 0 -- who made it, not which version (the case of the versions is below)

				for _, case in ipairs({{"navboot", nil, "generator"}, {"console", nil, "engine"}, {"Boss", "x_20260101-000000", "engine"}, {"navboot", "x_20260101-000000", "engine"}}) do
					local S = newServer()
					start(S)
					rewrite(S, function(m) m.source, m.gen, m.by, m.restoredFrom = nil, nil, case[1], case[2] end)
					expect(case[1] .. " " .. kept(S)).to.equal(case[1] .. " " .. case[3])
				end
			end
		},
		{
			name = "a mesh of ours made by a generator older than NP.GEN_OLDEST, or by one that noted no version (owner, 2026-12-25): built again ONCE, the old file is copied first; the next starts keep the new one, also when it is byte for byte the old one",
			func = function()
				expect(NP.GEN_OLDEST).to.beA("number")
				expect(NP.GEN_OLDEST <= NP.GEN_VERSION).to.beTrue()

				for _, gen in ipairs({NP.GEN_OLDEST - 1, false, "published"}) do -- "published": the records of the first release, neither a source nor a version
					for _, floor in ipairs({10, 12}) do -- 10: the new generator makes the very same bytes, 12: another mesh
						local S = newServer()
						start(S)
						local old = S.mod[PATH]

						rewrite(S, function(m)
							m.gen = tonumber(gen)

							if gen == "published" then m.source = nil end
						end)

						S.floor = floor

						expect(start(S).act).to.equal("generate")
						expect(S.verdict).to.equal("ours_old")
						expect(S.said[1]).to.contain("older version")
						expect(S.info.ok).to.beTrue()
						expect(S.built).to.equal(2)
						expect(S.mod[PATH] == old).to.equal(floor == 10)
						expect(table.HasValue(backups(S), old)).to.beTrue()

						for _ = 1, 3 do expect(kept(S)).to.equal("generator") end

						expect(S.built).to.equal(2)
					end
				end
			end
		},
		{
			name = "the version decides for our meshes only: one of the map's author that an admin saved by hand has none and is kept",
			func = function()
				local S = newServer()
				start(S)
				rewrite(S, function(m) m.source, m.gen = "engine", nil end)
				expect(kept(S)).to.equal("engine")
				expect(S.built).to.equal(1)
			end
		},
		{
			name = "a kept mesh of ours made by an older generator that is still accepted (NP.GEN_OLDEST): ONE line at each start with the two commands, nothing is built; none for a mesh of this version or one that is not ours",
			func = function()
				NP.GEN_OLDEST = NP.GEN_VERSION - 2
				local S = newServer()
				start(S)
				expect(#rebuildLines(S)).to.equal(0)
				kept(S)
				expect(#rebuildLines(S)).to.equal(0)

				for _, gen in ipairs({NP.GEN_VERSION - 1, NP.GEN_VERSION - 2}) do
					rewrite(S, function(m) m.gen = gen end)
					kept(S)
					local lines = rebuildLines(S)
					expect(#lines).to.equal(1)
					expect(lines[1]).to.contain("navmeshng_nav_prepare generate replace")
					expect(lines[1]).to.contain("navmeshng_nav_save confirm")
				end

				-- saved again as it is: still the old generator's
				S.mem = navFile(6, 10)
				command(S, "save", "confirm")
				kept(S)
				expect(#rebuildLines(S)).to.equal(1)
				expect(S.built).to.equal(1)

				-- the two commands
				S.mem = navFile(5, 12)
				generated()
				command(S, "save", "confirm")
				kept(S)
				expect(#rebuildLines(S)).to.equal(0)

				rewrite(S, function(m) m.source, m.gen = "engine", nil end)
				kept(S)
				expect(#rebuildLines(S)).to.equal(0)
			end
		},
		{
			name = "NavRepair is told that a kept mesh of ours is ours, as after the build: every start of it is treated like the first; a kept mesh that is not ours is repaired like the map's own",
			when = navmesh.GetNavAreaCount() > 0, -- the live mesh is only counted, never changed
			func = function()
				local map = game.GetMap()
				NavMeshNG.Bridge.Fallback().builtFor = nil -- a new start of the server: no build of this session (the tests that ran before this one may have left one)

				local function run(ours)
					NP.ClearReplaced()
					NB.ranFor, NB.last = nil, nil
					NB.Run({map = function() return map end, cvar = function() return 1 end, busy = function() return false end, say = function() end, verify = function() return {verdict = "ours_saved", action = "keep", reason = "test", ours = ours} end})

					return NavMeshNG.NavRepair.State.Source()
				end

				NP.ClearReplaced()
				NB.ranFor, NB.last = nil, nil
				expect(NavMeshNG.NavRepair.State.Source()).to.equal("engine") -- no boot flow (navmeshng_navboot 0): the mesh is the map's

				expect(run(true)).toNot.equal("engine") -- measured on a copy of gm_construct: 82 links added at the second start, none at the first
				expect(run(nil)).to.equal("engine")
			end
		},
		{
			name = "the engine drops the STAIRS marks it does not find itself when it loads a .nav (gm_construct: 21 of 25): a kept mesh gets those of its file back, and nothing else changes",
			func = function()
				local asked = 0

				for _, case in ipairs({{"keep", 1}, {"regenerate", 0}}) do
					NB.ranFor, asked = nil, 0
					NB.Run({map = function() return MAP end, cvar = function() return 1 end, busy = function() return false end, say = function() end, announce = function() end, generate = function(done) done(nil, "test") end,
						stairs = function() asked = asked + 1 end, verify = function() return {verdict = "x", action = case[1], reason = "test"} end})
					expect(case[1] .. " " .. asked).to.equal(case[1] .. " " .. case[2])
				end

				-- the file: 1 and 3 are stairs (3 crouched too), 2 and 4 are not. In memory: 1 and 3 lost it, 4 has one the file has not, 5 is gone, 99 is not in the file
				local list, byId = {}, {}

				for i, a in ipairs({{1, 0}, {2, 1}, {3, 1}, {4, 4096 + 8}, {5, 0, true}, {99, 4096}}) do
					list[i] = {IsValid = function() return not a[3] end, GetID = function() assert(not a[3], "a removed area") return a[1] end, GetAttributes = function() return a[2] end, SetAttributes = function(_, v) a[2] = v end}
					byId[a[1]] = a
				end

				local yields = 0
				local file = navFile(70, 0, {4096, 1, 4097, 8, 4096}) -- hands the frame back every 64 areas
				expect(NB.PutStairs(file, list, function() yields = yields + 1 end)).to.equal(3)
				expect(byId[1][2]).to.equal(4096)
				expect(byId[2][2]).to.equal(1)
				expect(byId[3][2]).to.equal(4097)
				expect(byId[4][2]).to.equal(8)
				expect(byId[99][2]).to.equal(4096)
				expect(yields > 0).to.beTrue()
				expect(NB.PutStairs(file, list)).to.equal(0)
				expect(NB.PutStairs("not a mesh", list)).to.equal(0)
			end
		},
		{
			name = "an area the engine takes for stairs loses EVERY other mark when it loads a .nav (rp_downtown_v4c_v2: 46 areas): all those of the file come back, ours and a person's, those of the game stay as they are now",
			func = function()
				-- {the file, after the load, wanted}
				local COST, BLOCKER = 536870912, 2147483648 -- NAV_MESH_FUNC_COST, NAV_MESH_NAV_BLOCKER
				local all = {
					{4096 + 4 + 32768, 4096, 4096 + 4 + 32768}, -- our stairs, precise and at a drop
					{1 + 8 + 128 + 512, 4096, 1 + 8 + 128 + 512}, -- not stairs for us: crouch, no jump, and "avoid" and "do not hide" of a person
					{4096 + 1, 4096 + 128, 4096 + 1 + 128}, -- a damage zone was turned on meanwhile
					{4 + COST + BLOCKER, 4096, 4}, -- what a brush of the map did on the day of the save
					{4, 4 + COST, 4 + COST}, -- and what one does today
				}
				local attr, list, now = {}, {}, {}

				for i, c in ipairs(all) do
					attr[i], now[i] = c[1], c[2]
					list[i] = {IsValid = function() return true end, GetID = function() return i end, GetAttributes = function() return now[i] end, SetAttributes = function(_, v) now[i] = v end}
				end

				expect(NB.PutStairs(navFile(5, 0, attr), list)).to.equal(4)
				for i, c in ipairs(all) do expect(i .. ": " .. now[i]).to.equal(i .. ": " .. c[3]) end
			end
		},
		{
			name = "the marks of the file come back with the boot flow off too, when there is a mesh",
			func = function()
				for _, areas in ipairs({0, 5}) do
					local asked = 0
					NB.ranFor = nil
					local plan = NB.Run({map = function() return MAP end, cvar = function() return 0 end, busy = function() return false end, liveAreas = function() return areas end, stairs = function() asked = asked + 1 end})
					expect(plan.act).to.equal("off")
					expect(areas .. " " .. asked).to.equal(areas .. " " .. (areas > 0 and 1 or 0))
				end
			end
		},
		{
			name = "a loaded mesh that is made again has the marks of its file back before the new one takes a person's from it; a mesh made again by hand is taken as it is",
			func = function()
				local saved = {start = NP.StartFineThenCoarse, put = NB.PutStairs, timer = NavMeshNG.SafeTimer}
				local log, tick = {}, nil

				local ok, why = pcall(function()
					NP.StartFineThenCoarse = function() log[#log + 1] = "generate" end
					NB.PutStairs = function() log[#log + 1] = "marks" return 0 end
					NavMeshNG.SafeTimer = function(_, _, _, fn) tick = fn end
					local W = NB.RealWorld()
					W.generate(function() end, true)
					if tick then tick() end
					expect(table.concat(log, " ")).to.equal("marks generate")
					log, tick = {}, nil
					W.generate(function() end, true, true)
					expect(table.concat(log, " ")).to.equal("generate")
				end)

				NP.StartFineThenCoarse, NB.PutStairs, NavMeshNG.SafeTimer = saved.start, saved.put, saved.timer
				if not ok then error(why, 0) end
			end
		},
		{
			name = "the mesh cache is for ONE version of the map: a map updated to another geometry with the same file size does not get the mesh of the old one back",
			func = function()
				-- the check (NavSnap.MapHash) sees such an update and asks for a new mesh; the build then reads data/navmeshng_nav/<map>_cache.json when its signature fits
				local size = file.Size("maps/" .. MAP .. ".bsp", "GAME")
				local snap = {areas = {{id = 1, c = {0, 0, 10, 26, 0, 10, 26, 26, 10, 0, 26, 10}, to = {}, attr = 0}}}
				NS.hashes[MAP] = {size = size, hash = string.rep("a1", 32), seconds = 0}
				expect(NS.MapHash({map = MAP})).to.equal(string.rep("a1", 32))
				NP.WriteCache(snap, NP.CacheSig({map = MAP, cell = 13}), {jumps = {}})
				expect(NP.ReadCache(NP.CacheSig({map = MAP, cell = 13}))).to.exist() -- the same map: read

				NS.hashes[MAP] = {size = size, hash = string.rep("b2", 32), seconds = 0}
				expect(NS.MapHash({map = MAP})).to.equal(string.rep("b2", 32))
				local old = NP.ReadCache(NP.CacheSig({map = MAP, cell = 13}))
				expect(old).to.beNil()
			end
		},
	}
})
