-- Tests of NAVSAVE-1 (lua/navmeshng/sv_navsave.lua, lua/navmeshng/sv_navread.lua): writing the mesh in memory to maps/<map>.nav, with a backup first.
-- GLuaTest format, server realm. EVERYTHING here runs on a made-up world (an in-memory file system and a log of the calls): nothing is written to
-- garrysmod/maps, navmesh.Save() is never called, the live mesh is never touched (the navmesh table is replaced for the rebuild cases and put back).
-- The real write, the read back and the restore are in tests/jobs/nav_save_job.lua.

local NS, NR

local savedCvars = {}
local realNavmesh = navmesh

-- a navigation mesh file as the engine writes it (version 16), built by hand: the tests of the reader need exact bytes
local function u8(n) return string.char(n % 256) end
local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(n) return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end

local function f32(x)
	if x == 0 then
		return "\0\0\0\0"
	end

	local sign = 0

	if x < 0 then
		sign, x = 1, -x
	end

	local m, e = math.frexp(x)
	local E = e + 126
	local man = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(man % 256, math.floor(man / 256) % 256, math.floor(man / 65536) % 128 + (E % 2) * 128, sign * 128 + math.floor(E / 2))
end

-- area = {id, attr, nw, se, neZ, swZ, out = {ids}, spots = {{x,y,z,flags}}, place, ladders = {ids}}
local function areaBytes(a)
	local parts = {u32(a.id), u32(a.attr or 0), f32(a.nw[1]), f32(a.nw[2]), f32(a.nw[3]), f32(a.se[1]), f32(a.se[2]), f32(a.se[3]), f32(a.neZ), f32(a.swZ)}
	local out = a.out or {}

	-- the four directions: all the links in the first one is enough for the reader (it concatenates them)
	parts[#parts + 1] = u32(#out)

	for _, id in ipairs(out) do
		parts[#parts + 1] = u32(id)
	end

	parts[#parts + 1] = u32(0) .. u32(0) .. u32(0)
	local spots = a.spots or {}
	parts[#parts + 1] = u8(#spots)

	for i, s in ipairs(spots) do
		parts[#parts + 1] = u32(i) .. f32(s[1]) .. f32(s[2]) .. f32(s[3]) .. u8(s[4])
	end

	parts[#parts + 1] = u32(1) .. u32(7) .. u8(0) .. u32(9) .. u8(1) .. u8(1) .. u32(3) .. u8(128) -- one encounter path with one spot
	parts[#parts + 1] = u16(a.place or 0)
	local lads = a.ladders or {}
	parts[#parts + 1] = u32(#lads)

	for _, id in ipairs(lads) do
		parts[#parts + 1] = u32(id)
	end

	parts[#parts + 1] = u32(0)
	parts[#parts + 1] = f32(0) .. f32(0) -- earliest occupy times
	parts[#parts + 1] = f32(1) .. f32(1) .. f32(1) .. f32(1) -- light
	parts[#parts + 1] = u32(2) .. u32(11) .. u8(1) .. u32(12) .. u8(2) .. u32(0) -- two visible areas, inherits none

	return table.concat(parts)
end

local function navBytes(mesh)
	local places = mesh.places or {}
	local parts = {u32(0xFEEDFACE), u32(mesh.version or 16), u32(0), u32(123456), u8(1), u16(#places)}

	for _, p in ipairs(places) do
		parts[#parts + 1] = u16(#p + 1) .. p .. "\0"
	end

	parts[#parts + 1] = u8(0)
	parts[#parts + 1] = u32(#mesh.areas)

	for _, a in ipairs(mesh.areas) do
		parts[#parts + 1] = areaBytes(a)
	end

	local lads = mesh.ladders or {}
	parts[#parts + 1] = u32(#lads)

	for _, l in ipairs(lads) do
		parts[#parts + 1] = u32(l.id) .. f32(l.width) .. f32(l.top[1]) .. f32(l.top[2]) .. f32(l.top[3]) .. f32(l.bottom[1]) .. f32(l.bottom[2]) .. f32(l.bottom[3]) .. f32(l.length) .. u32(l.dir)

		for _, s in ipairs(l.slots) do
			parts[#parts + 1] = u32(s)
		end
	end

	return table.concat(parts)
end

local function twoAreas()
	return {
		places = {"kitchen"},
		areas = {
			{id = 1, attr = 129, nw = {0, 0, 10}, se = {32, 32, 10.5}, neZ = 10.25, swZ = 11, out = {2}, spots = {{16, 16, 10, 1}}, place = 1, ladders = {5}},
			{id = 2, attr = 0, nw = {32, 0, 10}, se = {64, 32, 12}, neZ = 11, swZ = 12, out = {}}
		},
		ladders = {{id = 5, width = 32, top = {16, 8, 90}, bottom = {16, 8, 10}, length = 80, dir = 1, slots = {2, 0, 0, 0, 1}}}
	}
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- A made-up world. files.mod = the game folder, files.addon = what an addon or .gma ships, files.data = data/. `log` records every call that changes something.

local function fakeWorld(opt)
	opt = opt or {}
	local files = {mod = opt.mod or {}, addon = opt.addon or {}, data = opt.data or {}}
	local log = {}
	local W = {files = files, log = log, saveCalls = 0, areas = opt.areas == nil and 120 or opt.areas}
	local now = opt.now or 1798000000

	local function lookup(path, id)
		assert(isstring(path), "path must be a string")
		assert(id == "MOD" or id == "thirdparty" or id == "BSP" or id == "GAME" or id == "DATA", "unknown path id " .. tostring(id))

		if id == "MOD" then
			return files.mod[path]
		elseif id == "DATA" then
			return files.data[path]
		elseif id == "BSP" then
			return nil
		elseif id == "thirdparty" then
			return files.addon[path]
		end

		return files.addon[path] or files.mod[path]
	end

	function W.map() return opt.map or "gm_test" end
	function W.now() return now end
	function W.areaCount() return W.areas end
	function W.isLoaded() return false end
	function W.busy() return opt.busy or false end
	function W.counts() return {links = 300, spots = 4, ladders = 1} end
	function W.exists(path, id) return lookup(path, id) ~= nil end

	function W.size(path, id)
		local d = lookup(path, id)

		return d and #d or -1
	end

	function W.read(path, id) return lookup(path, id) end
	function W.mkdir(dir) assert(isstring(dir)) end

	function W.write(path, data)
		assert(isstring(path) and isstring(data), "write(path, data) takes two strings")
		log[#log + 1] = "write " .. path

		if opt.failBackup and string.find(path, ".nav.dat", 1, true) then
			files.data[path] = string.sub(data, 1, math.floor(#data / 2)) -- a truncated copy

			return
		end

		if opt.failManifest and string.find(path, ".json", 1, true) then
			return -- nothing lands
		end

		files.data[path] = data
	end

	function W.find(pattern)
		assert(isstring(pattern) and string.find(pattern, "*", 1, true), "find needs a pattern")
		local list = {}

		for path in pairs(files.data) do
			local name = string.match(path, "^navmeshng_navbackup/(.+%.json)$")

			if name then
				list[#list + 1] = name
			end
		end

		table.sort(list)

		return list
	end

	function W.sha256(s)
		assert(isstring(s), "sha256 takes a string")

		return util.SHA256(s)
	end

	function W.json(t)
		assert(istable(t))

		return util.TableToJSON(t)
	end

	function W.unjson(s)
		assert(isstring(s))

		return util.JSONToTable(s)
	end

	-- the "engine" write: puts a file of the nav format in the game folder
	function W.save(...)
		assert(select("#", ...) == 0, "navmesh.Save takes no argument")
		W.saveCalls = W.saveCalls + 1
		log[#log + 1] = "save"

		if opt.saveRaises then
			error("the engine said no", 0)
		end

		if opt.saveWritesNothing then
			return
		end

		local n = opt.savedAreas or W.areas
		local mesh = {areas = {}, ladders = {}}

		for i = 1, n do
			mesh.areas[i] = {id = i, nw = {0, 0, 0}, se = {1, 1, 0}, neZ = 0, swZ = 0}
		end

		files.mod["maps/" .. W.map() .. ".nav"] = navBytes(mesh)
	end

	function W.parse(data)
		assert(isstring(data))

		return NR.Parse(data)
	end

	function W.rebuild(mesh)
		assert(istable(mesh) and istable(mesh.areas), "rebuild takes the parsed mesh")
		log[#log + 1] = "rebuild"

		if opt.rebuildShort then
			return {areas = #mesh.areas - 1, failed = 1, links = 0, ladders = 0, spots = 0}
		end

		W.areas = #mesh.areas

		return {areas = #mesh.areas, failed = 0, links = 0, ladders = 0, spots = 0, unlinked = opt.unlinked or 0}
	end

	return W
end

local ORIGINAL = navBytes({areas = {{id = 1, nw = {0, 0, 0}, se = {32, 32, 0}, neZ = 0, swZ = 0}, {id = 2, nw = {32, 0, 0}, se = {64, 32, 0}, neZ = 0, swZ = 0}}, ladders = {}})

local function superAdmin()
	return {IsValid = function() return true end, IsSuperAdmin = function() return true end, IsListenServerHost = function() return false end, ChatPrint = function(_, s) assert(isstring(s)) end, Nick = function() return "Boss" end}
end

local function player()
	return {IsValid = function() return true end, IsSuperAdmin = function() return false end, IsListenServerHost = function() return false end, ChatPrint = function(_, s) assert(isstring(s)) end, Nick = function() return "Joe" end}
end

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function joined(lines)
	return table.concat(lines, "\n")
end

local function never(W)
	expect(W.saveCalls).to.equal(0)

	for _, l in ipairs(W.log) do
		expect(l).notTo.equal("save")
	end
end

return ({
	groupName = "NavMeshNG NAVSAVE-1: write the mesh to maps/<map>.nav with a backup (server, made-up world)",
	beforeEach = function()
		NS = NavMeshNG.NavSave
		NR = NavMeshNG.NavRead
	end,
	afterEach = function()
		navmesh = realNavmesh

		for name, value in pairs(savedCvars) do
			GetConVar(name):SetString(value)
		end

		savedCvars = {}
	end,
	cases = {
		{
			name = "the modules are there; the convar that switches the writing off exists and is 1 by default; SHA256 is the real one",
			func = function()
				expect(NS).to.exist()
				expect(NR).to.exist()
				expect(NavMeshNG.Cvar("navmeshng_nav_save_allowed")).to.equal(1)
				expect(concommand.GetTable()["navmeshng_nav_save"]).to.exist()
				expect(concommand.GetTable()["navmeshng_nav_backups"]).to.exist()
				expect(concommand.GetTable()["navmeshng_nav_restore"]).to.exist()
				-- the standard test vector of SHA-256
				expect(util.SHA256("abc")).to.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
			end
		},
		{
			name = "guard (a): no area in memory, it refuses and writes NOTHING (not even a backup or a manifest)",
			func = function()
				local W = fakeWorld({areas = 0, mod = {["maps/gm_test.nav"] = ORIGINAL}})
				local plan, why = NS.Plan(W)
				expect(plan).to.beNil()
				expect(why).to.contain("no walking areas")
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(joined(lines)).to.contain("refused")
				never(W)
				expect(#W.log).to.equal(0)
			end
		},
		{
			name = "a generation running refuses",
			func = function()
				local W = fakeWorld({busy = true})
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(joined(lines)).to.contain("generated right now")
				never(W)
			end
		},
		{
			name = "guard (c): without `confirm` it PRINTS what it would do (map, areas, links, the file and its size, the backup name) and writes nothing",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				local lines = NS.Command(superAdmin(), "save", {}, W)
				local text = joined(lines)
				expect(text).to.contain("gm_test")
				expect(text).to.contain("120 walking areas")
				expect(text).to.contain("300 links")
				expect(text).to.contain("EXISTS (game folder, " .. #ORIGINAL .. " bytes)")
				expect(text).to.contain("data/navmeshng_navbackup/gm_test_" .. NS.Stamp(1798000000) .. ".nav.dat")
				expect(text).to.contain("navmeshng_nav_save confirm")
				expect(#W.log).to.equal(0)
				never(W)
			end
		},
		{
			name = "no file yet: the preview says it would CREATE it and that there is nothing to back up; with confirm: no backup, a manifest of kind created, one Save, read back",
			func = function()
				local W = fakeWorld({})
				expect(joined(NS.Command(superAdmin(), "save", {}, W))).to.contain("would be CREATED")
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(W.saveCalls).to.equal(1)
				expect(joined(lines)).to.contain("saved 120 walking areas")
				expect(joined(lines)).to.contain("next time the map loads")
				expect(W.files.mod["maps/gm_test.nav"]).to.exist()

				for path in pairs(W.files.data) do
					expect(string.find(path, ".nav.dat", 1, true)).to.beNil() -- no backup of a file that did not exist
				end

				local name = "gm_test_" .. NS.Stamp(1798000000)
				local m = util.JSONToTable(W.files.data["navmeshng_navbackup/" .. name .. ".json"])
				expect(m.kind).to.equal("created")
				expect(m.saved.areas).to.equal(120)
				expect(m.saved.size).to.equal(#W.files.mod["maps/gm_test.nav"])
			end
		},
		{
			name = "guard (b): a file in the game folder is backed up BEFORE navmesh.Save, byte for byte, with an exact manifest",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				-- the ORDER: backup, manifest, save, manifest again
				expect(W.log[1]).to.equal("write navmeshng_navbackup/" .. base .. ".nav.dat")
				expect(W.log[2]).to.equal("write navmeshng_navbackup/" .. base .. ".json")
				expect(W.log[3]).to.equal("save")
				expect(W.log[4]).to.equal("write navmeshng_navbackup/" .. base .. ".json")
				expect(#W.log).to.equal(4)
				expect(W.files.data["navmeshng_navbackup/" .. base .. ".nav.dat"] == ORIGINAL).to.beTrue()
				local m = util.JSONToTable(W.files.data["navmeshng_navbackup/" .. base .. ".json"])
				expect(m.format).to.equal(1)
				expect(m.kind).to.equal("replaced")
				expect(m.map).to.equal("gm_test")
				expect(m.date).to.equal(os.date("%Y-%m-%d %H:%M:%S", 1798000000))
				expect(m.stamp).to.equal(NS.Stamp(1798000000))
				expect(m.size).to.equal(#ORIGINAL)
				expect(m.sha256).to.equal(util.SHA256(ORIGINAL))
				expect(m.origin).to.equal("game folder")
				expect(m.backup).to.equal("navmeshng_navbackup/" .. base .. ".nav.dat")
				expect(m.by).to.equal("Boss")
				expect(m.memory.areas).to.equal(120)
				expect(m.saved.areas).to.equal(120)
				expect(W.files.mod["maps/gm_test.nav"] ~= ORIGINAL).to.beTrue()
				expect(joined(lines)).to.contain("backed up as data/navmeshng_navbackup/" .. base)
			end
		},
		{
			name = "guard (b): a file shipped by an addon or .gma is backed up too (origin addon)",
			func = function()
				local W = fakeWorld({addon = {["maps/gm_test.nav"] = ORIGINAL}})
				local plan = NS.Plan(W)
				expect(plan.exists).to.beTrue()
				expect(plan.origin).to.equal("addon")
				expect(plan.pathId).to.equal("thirdparty") -- "GAME" can give the one packed in the map, which is not the one the engine loaded
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				expect(W.files.data["navmeshng_navbackup/" .. base .. ".nav.dat"] == ORIGINAL).to.beTrue()
				expect(util.JSONToTable(W.files.data["navmeshng_navbackup/" .. base .. ".json"]).origin).to.equal("addon")
				expect(W.log[3]).to.equal("save")
			end
		},
		{
			name = "guard (b): the backup copy is read back and compared; a truncated copy REFUSES and Save is never called, nothing lands in maps/",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, failBackup = true})
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(joined(lines)).to.contain("does not match the original")
				never(W)
				expect(W.files.mod["maps/gm_test.nav"] == ORIGINAL).to.beTrue()
			end
		},
		{
			name = "a manifest that does not land REFUSES before the write",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, failManifest = true})
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(joined(lines)).to.contain("manifest could not be written")
				never(W)
			end
		},
		{
			name = "an existing file that cannot be read cannot be backed up: refuses",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ""}})
				local lines = NS.Command(superAdmin(), "save", {"confirm"}, W)
				expect(joined(lines)).to.contain("cannot be backed up")
				never(W)
			end
		},
		{
			name = "guard (d): the engine writes nothing -> said clearly, with the backup named",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, saveWritesNothing = true})
				-- the original is still in place, so the "read back" finds the OLD file with 2 areas: that is a count mismatch, not a success
				local text = joined(NS.Command(superAdmin(), "save", {"confirm"}, W))
				expect(text).to.contain("NOT done")
				expect(text).to.contain("holds 2 areas but 120")
				expect(text).to.contain("navmeshng_nav_restore")
			end
		},
		{
			name = "guard (d): no file after the write, and a file with another number of areas, are both caught",
			func = function()
				local W = fakeWorld({saveWritesNothing = true})
				expect(joined(NS.Command(superAdmin(), "save", {"confirm"}, W))).to.contain("is not in the game folder")
				local W2 = fakeWorld({savedAreas = 119})
				expect(joined(NS.Command(superAdmin(), "save", {"confirm"}, W2))).to.contain("holds 119 areas but 120")
			end
		},
		{
			name = "navmesh.Save raising an error is reported with the name of the backup",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, saveRaises = true})
				local text = joined(NS.Command(superAdmin(), "save", {"confirm"}, W))
				expect(text).to.contain("the engine said no")
				expect(text).to.contain("backed up as navmeshng_navbackup/gm_test_")
			end
		},
		{
			name = "guard (e): nothing runs by itself: no hook, no timer carries the writing; the only entries are the three commands",
			func = function()
				local before = 0

				for _, hooks in pairs(hook.GetTable()) do
					for id in pairs(hooks) do
						if isstring(id) and string.find(id, "navsave", 1, true) then
							before = before + 1
						end
					end
				end

				expect(before).to.equal(0)
				expect(timer.Exists("navmeshng_navsave")).to.beFalse()
				-- loading the module again changes no hook count: it registers commands only (a source check of the file's text)
				local src = NavMeshNG.Read("navmeshng/sv_navsave.lua") or ""
				expect(string.find(src, "hook%.Add")).to.beNil()
				expect(string.find(src, "timer%.Create")).to.beNil()
				expect(string.find(src, "timer%.Simple")).to.beNil()
			end
		},
		{
			name = "who may: a superadmin, the listen server host and the console; an ordinary player is refused and nothing is touched",
			func = function()
				local W = fakeWorld({})
				expect(NS.Allowed(nil)).to.beTrue()
				expect(NS.Allowed(superAdmin())).to.beTrue()
				local host = player()
				host.IsListenServerHost = function() return true end
				expect(NS.Allowed(host)).to.beTrue()
				expect(NS.Allowed(player())).to.beFalse()
				expect(joined(NS.Command(player(), "save", {"confirm"}, W))).to.contain("not allowed")
				never(W)
				expect(#W.log).to.equal(0)
			end
		},
		{
			name = "navmeshng_nav_save_allowed 0 refuses the writing commands but still lists the backups",
			func = function()
				setCvar("navmeshng_nav_save_allowed", "0")
				local W = fakeWorld({})
				expect(joined(NS.Command(superAdmin(), "save", {"confirm"}, W))).to.contain("navmeshng_nav_save_allowed is 0")
				expect(joined(NS.Command(superAdmin(), "restore", {"x", "confirm"}, W))).to.contain("navmeshng_nav_save_allowed is 0")
				expect(joined(NS.Command(superAdmin(), "backups", {}, W))).to.contain("No navigation backup")
				never(W)
			end
		},
		{
			name = "two saves in the same second get two names (the first backup is never overwritten)",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local second = W.files.mod["maps/gm_test.nav"]
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				expect(W.files.data["navmeshng_navbackup/" .. base .. ".nav.dat"] == ORIGINAL).to.beTrue()
				expect(W.files.data["navmeshng_navbackup/" .. base .. "-2.nav.dat"] == second).to.beTrue()
			end
		},
		{
			name = "the list: newest first, names without extension, created saves shown as such",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				local W2 = fakeWorld({now = 1798000100, data = W.files.data, mod = W.files.mod})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				NS.Command(superAdmin(), "save", {"confirm"}, W2)
				local list = NS.List(W)
				expect(#list).to.equal(2)
				expect(list[1].name).to.equal("gm_test_" .. NS.Stamp(1798000100))
				expect(NS.BaseOf("data/navmeshng_navbackup/gm_test_x.nav.dat")).to.equal("gm_test_x")
				expect(NS.BaseOf("gm_test_x.json")).to.equal("gm_test_x")
				local text = joined(NS.Command(superAdmin(), "backups", {}, W))
				expect(text).to.contain("gm_test_" .. NS.Stamp(1798000000))
				expect(text).to.contain("restore_nav.py")
			end
		},
		{
			name = "restore: unknown name, a backup of another map, a `created` record and a backup that no longer matches its manifest are all refused, nothing is written",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				W.log = {}
				local W2 = fakeWorld({data = W.files.data, mod = W.files.mod, map = "gm_other"})
				expect(select(2, NS.PlanRestore(W, "nope"))).to.contain("no backup named nope")
				expect(select(2, NS.PlanRestore(W2, base))).to.contain("load that map first")
				-- a created record
				local W3 = fakeWorld({data = {}, areas = 5})
				NS.Command(superAdmin(), "save", {"confirm"}, W3)
				expect(select(2, NS.PlanRestore(W3, "gm_test_" .. NS.Stamp(1798000000)))).to.contain("CREATED")
				-- damaged backup
				W.files.data["navmeshng_navbackup/" .. base .. ".nav.dat"] = ORIGINAL .. "x"
				expect(select(2, NS.PlanRestore(W, base))).to.contain("does not match its manifest")
				expect(#W.log).to.equal(0)
				never(W2)
			end
		},
		{
			name = "restore: the preview writes nothing; with confirm the current file is backed up, the backup is rebuilt, then saved, in that order; the honesty line is shown",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, areas = 7})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				W.log = {}
				W.saveCalls = 0
				local W2 = fakeWorld({now = 1798000500, data = W.files.data, mod = W.files.mod, areas = 7})
				local preview = joined(NS.Command(superAdmin(), "restore", {base}, W2))
				expect(preview).to.contain("REPLACED by the 2 areas")
				expect(preview).to.contain("NOT byte for byte")
				expect(#W2.log).to.equal(0)
				local text = joined(NS.Command(superAdmin(), "restore", {base, "confirm"}, W2))
				expect(W2.log[1]).to.equal("write navmeshng_navbackup/gm_test_" .. NS.Stamp(1798000500) .. ".nav.dat")
				expect(W2.log[2]).to.equal("write navmeshng_navbackup/gm_test_" .. NS.Stamp(1798000500) .. ".json")
				expect(W2.log[3]).to.equal("rebuild")
				expect(W2.log[4]).to.equal("save")
				expect(text).to.contain("saved 2 walking areas")
				-- the file now holds the 2 areas of the restored mesh (the made-up Save wrote W2.areas = 2 after the rebuild)
				expect(#NR.Parse(W2.files.mod["maps/gm_test.nav"]).areas).to.equal(2)
				local m = util.JSONToTable(W2.files.data["navmeshng_navbackup/gm_test_" .. NS.Stamp(1798000500) .. ".json"])
				expect(m.restoredFrom).to.equal(base)
			end
		},
		{
			name = "restore: the hooks say the backup is in memory (MeshRestored, then MeshReady, not ours)",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}, areas = 7})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				local W2 = fakeWorld({now = 1798000500, data = W.files.data, mod = W.files.mod, areas = 7})
				local seen = {}

				for _, name in ipairs({"NavMeshNG_MeshRestored", "NavMeshNG_MeshReady"}) do
					hook.Add(name, "navmeshng_test_restore", function(info) seen[#seen + 1] = {name = name, info = info} end)
				end

				NS.Command(superAdmin(), "restore", {base, "confirm"}, W2)
				hook.Remove("NavMeshNG_MeshRestored", "navmeshng_test_restore")
				hook.Remove("NavMeshNG_MeshReady", "navmeshng_test_restore")
				expect(#seen).to.equal(2)
				expect(seen[1].name).to.equal("NavMeshNG_MeshRestored")
				expect(seen[1].info.areas).to.equal(2)
				expect(seen[2].name).to.equal("NavMeshNG_MeshReady")
				expect(seen[2].info.source).to.equal("restored")
				expect(seen[2].info.ours).to.beFalse()
			end
		},
		{
			name = "restore: a rebuild that is not complete is NOT saved and says the mesh in memory is incomplete",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				local W2 = fakeWorld({now = 1798000500, data = W.files.data, mod = W.files.mod, rebuildShort = true})
				local text = joined(NS.Command(superAdmin(), "restore", {base, "confirm"}, W2))
				expect(text).to.contain("NOT saved")
				expect(text).to.contain("incomplete")
				expect(W2.saveCalls).to.equal(0)
			end
		},
		{
			name = "restore: links the engine refuses to re-create are counted and SAID (not silently dropped)",
			func = function()
				local W = fakeWorld({mod = {["maps/gm_test.nav"] = ORIGINAL}})
				NS.Command(superAdmin(), "save", {"confirm"}, W)
				local base = "gm_test_" .. NS.Stamp(1798000000)
				local W2 = fakeWorld({now = 1798000500, data = W.files.data, mod = W.files.mod, unlinked = 2})
				local text = joined(NS.Command(superAdmin(), "restore", {base, "confirm"}, W2))
				expect(text).to.contain("2 links of the backup could not be re-created")
			end
		},
		-- ------------------------------------------------------------------------------------------------ the reader
		{
			name = "reader: a hand-built version 16 file is read back exactly (header, place, areas with links, spots, attributes, encounter and visibility skipped, ladder)",
			func = function()
				local mesh, why = NR.Parse(navBytes(twoAreas()))
				expect(why).to.beNil()
				expect(mesh.version).to.equal(16)
				expect(mesh.bspSize).to.equal(123456)
				expect(mesh.places[1]).to.equal("kitchen")
				expect(#mesh.areas).to.equal(2)
				local a = mesh.areas[1]
				expect(a.id).to.equal(1)
				expect(a.attr).to.equal(129)
				expect(a.nw[3]).to.equal(10)
				expect(a.se[3]).to.equal(10.5)
				expect(a.neZ).to.equal(10.25)
				expect(a.swZ).to.equal(11)
				expect(a.out[1]).to.equal(2)
				expect(#a.spots).to.equal(1)
				expect(a.spots[1][4]).to.equal(1)
				expect(a.place).to.equal(1)
				expect(a.ladders[1]).to.equal(5)
				local l = mesh.ladders[1]
				expect(l.id).to.equal(5)
				expect(l.width).to.equal(32)
				expect(l.top[3]).to.equal(90)
				expect(l.dir).to.equal(1)
				expect(l.slots[1]).to.equal(2)
				expect(l.slots[5]).to.equal(1)
				local c = NR.Counts(mesh)
				expect(c.areas).to.equal(2)
				expect(c.links).to.equal(1)
				expect(c.spots).to.equal(1)
				expect(c.ladders).to.equal(1)
			end
		},
		{
			name = "reader: floats are exact for negative and fractional values (the corner of a real map: -101.29386138916016 is a single float)",
			func = function()
				local mesh = NR.Parse(navBytes({areas = {{id = 3, nw = {-5100, 3225.5, -101.29386138916016}, se = {-3850, 4475, -100.5}, neZ = -103.25, swZ = 0.125}}}))
				expect(mesh.areas[1].nw[1]).to.equal(-5100)
				expect(mesh.areas[1].nw[2]).to.equal(3225.5)
				expect(math.abs(mesh.areas[1].nw[3] + 101.29386138916016) < 1e-5).to.beTrue()
				expect(mesh.areas[1].neZ).to.equal(-103.25)
				expect(mesh.areas[1].swZ).to.equal(0.125)
			end
		},
		{
			name = "reader: a file cut short, a wrong magic, an unknown version and a file that goes on after its last ladder are refused with a reason",
			func = function()
				local good = navBytes(twoAreas())
				local m, why = NR.Parse(string.sub(good, 1, #good - 30))
				expect(m).to.beNil()
				expect(why).to.contain("truncated")
				m, why = NR.Parse("XXXX" .. string.sub(good, 5))
				expect(m).to.beNil()
				expect(why).to.contain("not a navigation mesh")
				m, why = NR.Parse(navBytes({version = 17, areas = {}}))
				expect(m).to.beNil()
				expect(why).to.contain("version 17")
				m, why = NR.Parse(good .. "zz")
				expect(m).to.beNil()
				expect(why).to.contain("goes on")
				m, why = NR.Parse("")
				expect(m).to.beNil()
			end
		},
		{
			name = "rebuild: every area is made with the right corners, attribute, place and spots, links go from the right area to the right area, the ladder is made with its normal from its direction and its ends connected",
			func = function()
				local calls = {}
				local made = {}

				local function newArea(nw, se)
					assert(isvector(nw) and isvector(se), "CreateNavArea takes two vectors")
					local A = {nw = nw, se = se, corners = {}, spots = {}, links = {}}

					function A:SetCorner(i, v) assert(isnumber(i) and isvector(v)) self.corners[i] = v end
					function A:SetAttributes(n) assert(isnumber(n)) self.attr = n end
					function A:SetPlace(s) assert(isstring(s)) self.place = s end
					function A:AddHidingSpot(v, f) assert(isvector(v) and isnumber(f)) self.spots[#self.spots + 1] = {v, f} end
					function A:ConnectTo(o) assert(istable(o), "ConnectTo takes an area or a ladder") self.links[#self.links + 1] = o end

					function A:IsConnected(o)
						assert(istable(o), "IsConnected takes an area")

						for _, l in ipairs(self.links) do
							if l == o then
								return true
							end
						end

						return false
					end

					made[#made + 1] = A

					return A
				end

				local ladder
				navmesh = {
					Reset = function() calls[#calls + 1] = "reset" end,
					GetNavAreaCount = function() return #made end, -- NM-13: NavMeshNG.NavBlocked.Ask (called by Rebuild) counts the areas and tests them later
					GetAllNavAreas = function() return {} end,
					CreateNavArea = newArea,
					FindInBox = function() return {} end, -- NL.Create takes off the joins the engine made by itself: this one makes none
					CreateNavLadder = function(top, bottom, width, normal, kind)
						assert(isvector(top) and isvector(bottom) and isnumber(width) and isvector(normal) and isnumber(kind))
						ladder = {top = top, bottom = bottom, width = width, normal = normal, set = {}, links = {}}
						ladder.SetTopForwardArea = function(self, a) assert(istable(a)) self.set.topForward = a end
						ladder.SetTopLeftArea = function(self, a) self.set.topLeft = a end
						ladder.SetTopRightArea = function(self, a) self.set.topRight = a end
						ladder.SetTopBehindArea = function(self, a) self.set.topBehind = a end
						ladder.SetBottomArea = function(self, a) assert(istable(a)) self.set.bottom = a end
						ladder.ConnectTo = function(self, a) self.links[#self.links + 1] = a end
						ladder.GetID = function() return 5 end
						ladder.GetLength = function() return top:Distance(bottom) end

						for _, k in ipairs({"Bottom", "TopForward", "TopLeft", "TopRight", "TopBehind"}) do ladder["Get" .. k .. "Area"] = function() end end

						return ladder
					end
				}

				local mesh = NR.Parse(navBytes(twoAreas()))
				local res = NR.Rebuild(mesh)
				navmesh = realNavmesh
				expect(calls[1]).to.equal("reset") -- the mesh in memory is emptied first
				expect(res.areas).to.equal(2)
				expect(res.failed).to.equal(0)
				expect(res.links).to.equal(1)
				expect(res.ladders).to.equal(1)
				expect(res.spots).to.equal(1)
				local a = made[1]
				expect(a.corners[0]).to.equal(Vector(0, 0, 10))
				expect(a.corners[2]).to.equal(Vector(32, 32, 10.5))
				expect(a.corners[1]).to.equal(Vector(32, 0, 10.25)) -- north-east: x of the south-east corner, y of the north-west one, its own z
				expect(a.corners[3]).to.equal(Vector(0, 32, 11)) -- south-west
				expect(a.attr).to.equal(129)
				expect(a.place).to.equal("kitchen")
				expect(a.spots[1][1]).to.equal(Vector(16, 16, 10))
				expect(a.links[1]).to.equal(made[2])
				expect(made[2].attr).to.beNil() -- attribute 0 is not set
				expect(ladder.normal).to.equal(Vector(1, 0, 0)) -- direction 1 = east
				expect(ladder.width).to.equal(32)
				expect(ladder.set.topForward).to.equal(made[2])
				expect(ladder.set.bottom).to.equal(made[1])
				expect(a.links[2]).to.equal(ladder) -- area 1 is joined to the ladder 5 it lists
			end
		}
	}
})
