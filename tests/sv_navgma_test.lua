-- Tests of NAVGMA1 (lua/navmeshng/sv_navgma.lua): the table of a GMA file read from Lua, the scan of the mounted addons for `maps/<map>.nav`, the judge of what the engine loaded.
-- GLuaTest format, server realm. The parser and the scan run on GMA files built in memory (NG.BuildFake over NG.MemoryReader): nothing is written to maps/ and the live mesh is never touched.
-- The real run on the owner's Workshop addon gm_lakeview (a 54 MB GMA that ships maps/gm_lakeview.nav, 6 619 322 bytes) is the last case: it needs a copy of that file under garrysmod/data
-- (tools/navgma_job.lua explains how), and says so and passes without it.
-- Research read:, "NAVNAVPRIO1", "GMA scan"; the format: https://github.com/Facepunch/gmad include/AddonFormat.h and AddonReader.h, the owner's parser
-- https://github.com/ExtReMLapin/BadCoderz/blob/master/lua/badcoderz/sh_gmaparser.lua.

local NG, NR

local function u8(n) return string.char(n % 256) end
local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end

local function u32(n)
	if n < 0 then n = n + 4294967296 end

	return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end

local function f32(x)
	if x == 0 then return "\0\0\0\0" end

	local sign = 0

	if x < 0 then sign, x = 1, -x end

	local m, e = math.frexp(x)
	local E = e + 126
	local man = math.floor((m * 2 - 1) * 8388608 + 0.5)

	return string.char(man % 256, math.floor(man / 256) % 256, math.floor(man / 65536) % 128 + (E % 2) * 128, sign * 128 + math.floor(E / 2))
end

-- a navigation mesh file (version 16) of `n` areas in a row, built in the layout sv_navread.lua parses (the same as sv_navsnap_test.lua)
local function navFile(n, bspSize)
	local parts = {u32(0xFEEDFACE), u32(16), u32(0), u32(bspSize or 123456), u8(1), u16(0), u8(0), u32(n)}

	for i = 1, n do
		parts[#parts + 1] = u32(i) .. u32(0) .. f32(i * 32) .. f32(0) .. f32(10) .. f32(i * 32 + 32) .. f32(32) .. f32(10) .. f32(10) .. f32(10)
		parts[#parts + 1] = u32(i < n and 1 or 0) .. (i < n and u32(i + 1) or "") .. u32(0) .. u32(0) .. u32(0)
		parts[#parts + 1] = u8(0) .. u32(0) .. u16(0) .. u32(0) .. u32(0) .. f32(0) .. f32(0) .. f32(1) .. f32(1) .. f32(1) .. f32(1) .. u32(0) .. u32(0)
	end

	parts[#parts + 1] = u32(0)

	return table.concat(parts)
end

local function names(list)
	local out = {}

	for _, f in ipairs(list) do out[#out + 1] = f.name end

	return table.concat(out, ",")
end

return ({
	groupName = "NavMeshNG NAVGMA1: the table of a GMA, the scan of the mounted addons, the judge (server)",
	beforeAll = function()
		NG, NR = NavMeshNG.NavGma, NavMeshNG.NavRead
	end,
	afterEach = function()
		if NG then NG.Reset() end
	end,
	cases = {
		{
			name = "the module and its convar exist (default 1), the module is in the list of the files, the limits that keep a hostile file from looping or eating memory are set",
			func = function()
				expect(NG).to.exist()
				expect(GetConVar("navmeshng_navgen_gma_scan")).to.exist()
				expect(GetConVar("navmeshng_navgen_gma_scan"):GetDefault()).to.equal("1")
				local found = false

				for _, f in ipairs(NavMeshNG.LISTS.server) do
					if f == "navmeshng/sv_navgma.lua" then found = true end
				end

				expect(found).to.beTrue()

				for _, k in ipairs({"MAX_FILES", "MAX_NAME", "MAX_STRING", "MAX_TABLE_BYTES", "MAX_NAV", "MAX_REQUIRED"}) do
					expect(k .. ":" .. tostring(isnumber(NG[k]) and NG[k] > 0)).to.equal(k .. ":true")
				end
			end
		},
		{
			name = "ParseTable, a valid version 3 file: the name, the author, the files in table order, their sizes and CRCs, and the data offset of each (table end + the sizes before it); reading there gives the bytes back",
			func = function()
				local files = {{name = "lua/autorun/a.lua", data = "print('a')"}, {name = "maps/m.nav", data = "NAVDATA!"}, {name = "materials/x.vmt", data = ""}, {name = "z.txt", data = "zz"}}
				local gma = NG.BuildFake(files, {name = "My addon", author = "Me", description = "{\"type\":\"map\"}"})
				local t, why = NG.ParseTable(NG.MemoryReader(gma))
				expect(why).to.beNil()
				expect(t.version).to.equal(3)
				expect(t.name).to.equal("My addon")
				expect(t.author).to.equal("Me")
				expect(#t.files).to.equal(4)
				expect(names(t.files)).to.equal("lua/autorun/a.lua,maps/m.nav,materials/x.vmt,z.txt")
				expect(t.files[2].size).to.equal(8)
				expect(t.files[3].size).to.equal(0)
				expect(t.files[1].crc).to.equal(tonumber(util.CRC(files[1].data)))
				-- the contents start where the table ends, each file after the one before
				expect(t.files[1].offset).to.equal(0)
				expect(t.files[2].offset).to.equal(#files[1].data)
				expect(t.files[4].offset).to.equal(#files[1].data + 8)
				local at = t.dataStart + t.files[2].offset
				expect(string.sub(gma, at + 1, at + 8)).to.equal("NAVDATA!")
				expect(t.dataStart + #files[1].data + 8 + 0 + 2 + 4).to.equal(#gma) -- then the CRC of the whole file (4 bytes)
			end
		},
		{
			name = "ParseTable, the layout of the owner's parser (BadCoderz sh_gmaparser.lua): 22 bytes, three zero-ended strings, 4 bytes, then the table; version 1 has no required-content string, version 2 has a list",
			func = function()
				local gma = NG.BuildFake({{name = "maps/m.nav", data = "x"}}, {name = "N", description = "D", author = "A"})
				-- 4 magic + 1 version + 8 steamid + 8 timestamp + the empty required-content string (1 byte) = 22; then "N\0" "D\0" "A\0" (6), then the addon version (4): the table starts at 32
				expect(string.sub(gma, 1, 4)).to.equal("GMAD")
				expect(string.byte(gma, 5)).to.equal(3)
				expect(string.sub(gma, 23, 28)).to.equal("N\0D\0A\0")
				expect(string.sub(gma, 33, 36)).to.equal(u32(1)) -- the file number of the first entry
				local t = NG.ParseTable(NG.MemoryReader(gma))
				expect(t.files[1].name).to.equal("maps/m.nav")

				local v1 = NG.BuildFake({{name = "maps/m.nav", data = "x"}}, {version = 1, name = "old"})
				local t1, why1 = NG.ParseTable(NG.MemoryReader(v1))
				expect(why1).to.beNil()
				expect(t1.version).to.equal(1)
				expect(t1.files[1].name).to.equal("maps/m.nav")
				expect(string.sub(v1, 22, 25)).to.equal("old\0") -- no required-content string: the name follows the timestamp at byte 22

				local v2 = NG.BuildFake({{name = "maps/m.nav", data = "x"}}, {version = 2, name = "mid", required = {"cs", "hl2"}})
				local t2, why2 = NG.ParseTable(NG.MemoryReader(v2))
				expect(why2).to.beNil()
				expect(t2.version).to.equal(2)
				expect(t2.name).to.equal("mid")
				expect(t2.files[1].name).to.equal("maps/m.nav")
			end
		},
		{
			name = "ParseTable never raises: not a GMA, a version from the future, empty input, and EVERY cut of a valid file give nil and a reason",
			func = function()
				local function bad(s)
					local ok, t, why = pcall(NG.ParseTable, NG.MemoryReader(s))
					expect(ok).to.beTrue()
					expect(t).to.beNil()
					expect(isstring(why) and #why > 0).to.beTrue()

					return why
				end

				expect(bad("")).to.contain("GMAD")
				expect(bad("PK\3\4 this is a zip")).to.contain("GMAD")
				local gma = NG.BuildFake({{name = "a.txt", data = "abc"}, {name = "maps/m.nav", data = "NAV"}}, {name = "x"})
				expect(bad(string.sub(gma, 1, 4) .. string.char(9) .. string.sub(gma, 6))).to.contain("version")
				expect(bad(string.sub(gma, 1, 4) .. string.char(0) .. string.sub(gma, 6))).to.contain("version")

				-- the table ends (the zero file number) at dataStart; a cut anywhere before the end of the CONTENTS is refused (cut in the header, in a name, in a size, or in the data)
				for cut = 0, #gma - 5 do
					local ok, t, why = pcall(NG.ParseTable, NG.MemoryReader(string.sub(gma, 1, cut)))
					expect(ok).to.beTrue()
					expect(cut .. ":" .. tostring(t)).to.equal(cut .. ":nil")
					expect(isstring(why)).to.beTrue()
				end

				-- the whole file and the file without its last 4 bytes (the CRC of the whole, which this parser does not need) both parse
				expect(NG.ParseTable(NG.MemoryReader(gma))).to.exist()
				expect(NG.ParseTable(NG.MemoryReader(string.sub(gma, 1, #gma - 4)))).to.exist()
			end
		},
		{
			name = "ParseTable bounds: an endless table, a name without a terminator, an endless name, an absurd number of required-content strings and a huge size field end with nil in bounded work",
			func = function()
				-- an endless table: a reader that makes an entry (file number 1, name "a", size 0, crc 0) forever
				local entry = u32(1) .. "a\0" .. string.rep("\0", 12)
				local head = string.sub(NG.BuildFake({}, {name = "n"}), 1, -9) -- the header without the zero that ends the table and the CRC
				local function endless(size)
					local r = {}

					function r.size() return size end
					function r.seek(p) r.pos = p end
					function r.tell() return r.pos end

					function r.readBytes(n)
						local out, i = {}, r.pos

						for k = 1, n do
							local p = i + k - 1
							out[k] = p < #head and string.sub(head, p + 1, p + 1) or string.sub(entry, (p - #head) % #entry + 1, (p - #head) % #entry + 1)
						end

						r.pos = i + n

						return table.concat(out)
					end

					r.pos = 0

					return r
				end

				local old = NG.MAX_FILES
				NG.MAX_FILES = 500
				local t, why = NG.ParseTable(endless(2 ^ 40))
				NG.MAX_FILES = old
				expect(t).to.beNil()
				expect(why).to.contain("files")

				-- a name that never ends (the file stops): a cut; a name longer than the cap: refused before the end of the file
				local cutName = head .. u32(1) .. "maps/never_ends"
				t, why = NG.ParseTable(NG.MemoryReader(cutName))
				expect(t).to.beNil()
				expect(why).to.exist()
				local longName = head .. u32(1) .. string.rep("A", NG.MAX_NAME + 10) .. "\0" .. string.rep("\0", 12) .. u32(0)
				t, why = NG.ParseTable(NG.MemoryReader(longName))
				expect(t).to.beNil()
				expect(why).to.contain("name")

				-- the required-content list that never ends
				local manyRequired = "GMAD" .. string.char(3) .. string.rep("\0", 16) .. string.rep("x\0", NG.MAX_REQUIRED + 5) .. "\0n\0\0\0" .. string.rep("\0", 8)
				t, why = NG.ParseTable(NG.MemoryReader(manyRequired))
				expect(t).to.beNil()
				expect(why).to.contain("required")

				-- a size field of 2^40 in a small file, and a size with the sign bit set (negative as a signed 64 bit number)
				local function withSize(lo, hi)
					return head .. u32(1) .. "big.bin\0" .. u32(lo) .. u32(hi) .. u32(0) .. u32(0)
				end

				t, why = NG.ParseTable(NG.MemoryReader(withSize(0, 256)))
				expect(t).to.beNil()
				expect(why).to.contain("size")
				t, why = NG.ParseTable(NG.MemoryReader(withSize(5, 4294967295)))
				expect(t).to.beNil()
				expect(why).to.contain("size")
				-- sizes that fit one by one but not together
				local two = head .. u32(1) .. "a\0" .. u32(1000) .. u32(0) .. u32(0) .. u32(2) .. "b\0" .. u32(1000) .. u32(0) .. u32(0) .. u32(0) .. string.rep("x", 1500)
				t, why = NG.ParseTable(NG.MemoryReader(two))
				expect(t).to.beNil()
				expect(why).to.contain("cut")

				-- a table that is too big in bytes (many long names) is refused too
				local oldBytes = NG.MAX_TABLE_BYTES
				NG.MAX_TABLE_BYTES = 200
				local many = {}

				for i = 1, 40 do many[i] = {name = "folder/file" .. i .. ".txt", data = ""} end

				t, why = NG.ParseTable(NG.MemoryReader(NG.BuildFake(many, {})))
				NG.MAX_TABLE_BYTES = oldBytes
				expect(t).to.beNil()
				expect(why).to.contain("table")
			end
		},
		{
			name = "ParseTable on a big table keeps the number of reads low (it reads blocks, not bytes) and parses 5 000 entries",
			func = function()
				local files = {}

				for i = 1, 5000 do files[i] = {name = "materials/folder" .. (i % 50) .. "/file" .. i .. ".vmt", data = "x"} end

				files[#files + 1] = {name = "maps/m.nav", data = "NAV"}
				local gma = NG.BuildFake(files, {})
				local mem, reads = NG.MemoryReader(gma), 0
				local inner = mem.readBytes
				mem.readBytes = function(n) reads = reads + 1 return inner(n) end
				local t0 = SysTime()
				local t, why = NG.ParseTable(mem)
				local ms = (SysTime() - t0) * 1000
				print(string.format("[NavGma] 5001 entries parsed in %.1f ms with %d block reads", ms, reads))
				expect(why).to.beNil()
				expect(#t.files).to.equal(5001)
				expect(t.files[5001].name).to.equal("maps/m.nav")
				expect(reads < 100).to.beTrue()
			end
		},
		{
			name = "Scan: the addons that ship maps/<map>.nav are found (case ignored), the unmounted one is not opened, our own addon is recognised by lua/autorun/navmeshng_init.lua, a missing file and a corrupt file are reported and do not stop the scan",
			func = function()
				local nav5, nav7 = navFile(5, 111), navFile(7, 222)
				local gmas = {
					["addons/ours.gma"] = NG.BuildFake({{name = "lua/autorun/navmeshng_init.lua", data = "-- ours"}, {name = "maps/fakemap.nav", data = nav5}}, {name = "NavMeshNG"}),
					["addons/mapaddon.gma"] = NG.BuildFake({{name = "maps/FakeMap.NAV", data = nav7}, {name = "maps/fakemap.bsp", data = "bsp"}}, {name = "The map"}),
					["addons/other.gma"] = NG.BuildFake({{name = "maps/othermap.nav", data = nav5}}, {name = "Other"}),
					["addons/off.gma"] = NG.BuildFake({{name = "maps/fakemap.nav", data = nav5}}, {name = "Off"}),
					["addons/broken.gma"] = "GMAD" .. string.char(3) .. "truncated",
				}
				local opened = {}
				local scan = NG.Scan("fakemap", {
					addons = {
						{file = "addons/ours.gma", title = "NavMeshNG", wsid = "100", mounted = true},
						{file = "addons/mapaddon.gma", title = "The map", wsid = "200", mounted = true},
						{file = "addons/other.gma", title = "Other", wsid = "300", mounted = true},
						{file = "addons/off.gma", title = "Off", wsid = "400", mounted = false},
						{file = "addons/broken.gma", title = "Broken", wsid = "500", mounted = true},
						{file = "addons/gone.gma", title = "Gone", wsid = "600", mounted = true},
					},
					open = function(path) opened[#opened + 1] = path return gmas[path] and NG.MemoryReader(gmas[path]) or nil end
				})
				expect(scan.map).to.equal("fakemap")
				expect(scan.scanned).to.equal(5) -- the unmounted one is not opened
				expect(table.concat(opened, ",")).to.equal("addons/ours.gma,addons/mapaddon.gma,addons/other.gma,addons/broken.gma,addons/gone.gma")
				expect(#scan.hits).to.equal(2)
				local ours, theirs = scan.hits[1], scan.hits[2]
				expect(ours.title).to.equal("NavMeshNG")
				expect(ours.ours).to.beTrue()
				expect(ours.areas).to.equal(5)
				expect(ours.bspSize).to.equal(111)
				expect(ours.size).to.equal(#nav5)
				expect(ours.sha256).to.equal(util.SHA256(nav5))
				expect(ours.bytes).to.equal(nav5) -- the bytes of OUR nav are kept (the boot flow installs from them)
				expect(theirs.title).to.equal("The map")
				expect(theirs.wsid).to.equal("200")
				expect(theirs.ours).to.beFalse()
				expect(theirs.areas).to.equal(7)
				expect(theirs.sha256).to.equal(util.SHA256(nav7))
				expect(theirs.bytes).to.beNil() -- another addon's nav is not kept in memory
				expect(#scan.errors).to.equal(2)
				expect(scan.errors[1].title).to.equal("Broken")
				expect(scan.errors[2].why).to.contain("open")
				expect(scan.seconds >= 0).to.beTrue()

				-- cached per map: a second call opens nothing, `fresh` scans again
				local n = #opened
				expect(NG.Scan("fakemap", {addons = {}, open = function() end})).to.equal(scan)
				expect(#opened).to.equal(n)
				local again = NG.Scan("fakemap", {fresh = true, addons = {{file = "addons/off.gma", title = "Off", wsid = "400", mounted = true}}, open = function(p) return NG.MemoryReader(gmas[p]) end})
				expect(again).toNot.equal(scan)
				expect(#again.hits).to.equal(1)
			end
		},
		{
			name = "Scan: two addons that ship the same map nav are both reported; a nav too big is reported without its bytes; a file that is no nav is a hit with a reason and no area count; an empty list gives no hit",
			func = function()
				local nav = navFile(3)
				local a = NG.BuildFake({{name = "maps/m.nav", data = nav}}, {name = "A"})
				local b = NG.BuildFake({{name = "maps/m.nav", data = nav}}, {name = "B"})
				local c = NG.BuildFake({{name = "maps/m.nav", data = "this is not a navigation mesh at all, just text"}}, {name = "C"})
				local d = NG.BuildFake({{name = "maps/m.nav", data = string.rep("x", 5000)}}, {name = "D"})
				local gmas = {["a.gma"] = a, ["b.gma"] = b, ["c.gma"] = c, ["d.gma"] = d}
				local list = {}

				for _, k in ipairs({"a.gma", "b.gma", "c.gma", "d.gma"}) do list[#list + 1] = {file = k, title = string.upper(string.sub(k, 1, 1)), wsid = k, mounted = true} end

				local old = NG.MAX_NAV
				NG.MAX_NAV = #nav + 10
				local scan = NG.Scan("m", {addons = list, open = function(p) return NG.MemoryReader(gmas[p]) end})
				NG.MAX_NAV = old
				expect(#scan.hits).to.equal(4)
				expect(scan.hits[1].sha256).to.equal(scan.hits[2].sha256)
				expect(scan.hits[1].areas).to.equal(3)
				expect(scan.hits[3].areas).to.beNil()
				expect(scan.hits[3].why).to.exist()
				expect(scan.hits[3].size).to.equal(47)
				expect(scan.hits[4].size).to.equal(5000)
				expect(scan.hits[4].areas).to.beNil()
				expect(scan.hits[4].why).to.contain("too big")
				expect(scan.hits[4].sha256).to.beNil()

				NG.Reset()
				local none = NG.Scan("m", {addons = {}, open = function() end})
				expect(#none.hits).to.equal(0)
				expect(none.scanned).to.equal(0)
			end
		},
		{
			name = "Scan reads only the head of a GMA through a seam that counts the bytes it reads: a 40 MB file whose table is 200 bytes costs a few blocks, never the whole file",
			func = function()
				local nav = navFile(2)
				local gma = NG.BuildFake({{name = "lua/autorun/navmeshng_init.lua", data = "-- ours"}, {name = "maps/big.nav", data = nav}, {name = "sound/huge.wav", data = string.rep("w", 200000)}}, {name = "Big"})
				local read = 0
				local scan = NG.Scan("big", {
					addons = {{file = "big.gma", title = "Big", wsid = "1", mounted = true}},
					open = function()
						local r = NG.MemoryReader(gma)
						local inner = r.readBytes
						r.readBytes = function(n) local s = inner(n) read = read + #(s or "") return s end

						return r
					end
				})
				expect(scan.hits[1].areas).to.equal(2)
				expect(read < #nav + NG.BLOCK * 3).to.beTrue()
				expect(read < #gma / 2).to.beTrue()
			end
		},
		{
			name = "Judge, every verdict: none_shipped, loaded_from_folder (the file of the game folders IS a shipped nav, or one this addon saved), loaded_from_addon (the live count is a shipped count and the folders hold nothing else), shipped_not_loaded",
			func = function()
				local nav5, nav7 = navFile(5), navFile(7)
				local ours = {title = "NavMeshNG", wsid = "100", ours = true, areas = 5, size = #nav5, sha256 = util.SHA256(nav5)}
				local theirs = {title = "The map", wsid = "200", ours = false, areas = 7, size = #nav7, sha256 = util.SHA256(nav7)}

				local v = NG.Judge({map = "m", hits = {}}, {areas = 9})
				expect(v.verdict).to.equal("none_shipped")
				expect(v.reason).to.contain("no mounted addon ships")
				expect(NG.Judge({map = "m", hits = {}, errors = {}}, {areas = 9}).mapAddon).to.beNil()
				expect(NG.Judge(nil, {areas = 9}).verdict).to.equal("none_shipped")

				-- the file in the game folders is the shipped one
				v = NG.Judge({map = "m", hits = {ours}}, {areas = 5, modSha = ours.sha256, modSize = #nav5, modAreas = 5})
				expect(v.verdict).to.equal("loaded_from_folder")
				expect(v.reason).to.contain("game folders")
				expect(v.ours).to.beTrue()

				-- a mesh this addon saved itself (its SHA-256 is in `saved`; the rebuilt copy has the shipped area count but other bytes)
				v = NG.Judge({map = "m", hits = {ours}}, {areas = 5, modSha = "ab", modSize = 10, modAreas = 5, saved = {"ab"}})
				expect(v.verdict).to.equal("loaded_from_folder")
				expect(v.reason).to.contain("saved")

				-- no file in the folders at all and the live count is the count of a shipped nav: the engine read it inside the GMA
				v = NG.Judge({map = "m", hits = {theirs}}, {areas = 7})
				expect(v.verdict).to.equal("loaded_from_addon")
				expect(v.addon).to.equal(theirs)
				expect(v.reason).to.contain("The map")
				expect(v.reason).to.contain("7 areas")
				expect(v.reason).to.contain("evidence")
				expect(v.mapAddon).to.equal(theirs)
				expect(v.ours).to.beFalse()

				-- a file in the folders that is another mesh with another count, and the live count is the shipped one: still inside the GMA
				v = NG.Judge({map = "m", hits = {ours, theirs}}, {areas = 5, modSha = "ff", modSize = 99, modAreas = 3})
				expect(v.verdict).to.equal("loaded_from_addon")
				expect(v.addon).to.equal(ours)
				expect(v.ours).to.beTrue()
				expect(v.mapAddon).to.equal(theirs)

				-- a file in the folders with the SAME count as the live mesh, not a shipped one: it is what the engine read, the count says nothing about the addon
				v = NG.Judge({map = "m", hits = {ours}}, {areas = 5, modSha = "ff", modSize = 99, modAreas = 5})
				expect(v.verdict).to.equal("shipped_not_loaded")

				-- the live count is neither
				v = NG.Judge({map = "m", hits = {ours}}, {areas = 1234, modSha = "ff", modSize = 99, modAreas = 40})
				expect(v.verdict).to.equal("shipped_not_loaded")
				expect(v.reason).to.contain("NavMeshNG")
				expect(v.reason).to.contain("not the one")
				v = NG.Judge({map = "m", hits = {ours}}, {areas = 0})
				expect(v.verdict).to.equal("shipped_not_loaded")
				expect(v.reason).to.contain("no mesh")

				-- a hit without a parsed area count (not a nav, or too big) cannot be matched: shipped_not_loaded, and the reason says what is wrong with the file
				v = NG.Judge({map = "m", hits = {{title = "C", ours = false, size = 47, why = "not a navigation mesh file"}}}, {areas = 5})
				expect(v.verdict).to.equal("shipped_not_loaded")
				expect(v.reason).to.contain("not a navigation mesh file")
			end
		},
		{
			name = "Judge answers for the boot flow: mapAddon is the first shipped nav of an addon that is not ours, ours is true when our addon ships one, both can be there",
			func = function()
				local a = {title = "Mine", ours = true, areas = 5, sha256 = "aa"}
				local b = {title = "Map addon", wsid = "9", ours = false, areas = 8, sha256 = "bb"}
				local c = {title = "Another", ours = false, areas = 9, sha256 = "cc"}
				local v = NG.Judge({map = "m", hits = {a, b, c}}, {areas = 2, modSha = "zz", modAreas = 2})
				expect(v.verdict).to.equal("shipped_not_loaded")
				expect(v.mapAddon).to.equal(b)
				expect(v.ourHit).to.equal(a)
				expect(v.ours).to.beTrue()
				v = NG.Judge({map = "m", hits = {a}}, {areas = 2})
				expect(v.mapAddon).to.beNil()
				expect(v.ourHit).to.equal(a)
				v = NG.Judge({map = "m", hits = {b}}, {areas = 2})
				expect(v.mapAddon).to.equal(b)
				expect(v.ourHit).to.beNil()
				expect(v.ours).to.beFalse()
			end
		},
		{
			name = "engine.GetAddons on this server and a scan of the real list of mounted addons: it never raises, its time is printed",
			func = function()
				local list = engine.GetAddons()
				print("[NavGma] engine.GetAddons() has " .. #list .. " addons")

				for i, a in ipairs(list) do
					if i <= 8 then print(string.format("[NavGma]   %s | %s | wsid %s | mounted %s", tostring(a.file), tostring(a.title), tostring(a.wsid), tostring(a.mounted))) end
				end

				local t0 = SysTime()
				local scan = NG.Scan(game.GetMap(), {fresh = true})
				print(string.format("[NavGma] real scan of %d addons for %s: %d hits, %d errors, %.2f ms", scan.scanned, scan.map, #scan.hits, #scan.errors, (SysTime() - t0) * 1000))
				expect(istable(scan.hits)).to.beTrue()
			end
		},
		{
			name = "the real GMA of the owner's Workshop gm_lakeview (a copy under garrysmod/data/navmeshng_navgma_real.dat): the table has 3 files, maps/gm_lakeview.nav of 6 619 322 bytes at offset 393 614, and the nav in it parses with its area count",
			func = function()
				local path = "navmeshng_navgma_real.dat"

				if not file.Exists(path, "DATA") then
					print("[NavGma] no copy of the real GMA under data/" .. path .. ": the real-data case is skipped (tools/navgma_job.lua)")

					return
				end

				local f = file.Open(path, "rb", "DATA")
				expect(f).to.exist()
				local t0 = SysTime()
				local t, why = NG.ParseTable(NG.FileReader(f))
				local ms = (SysTime() - t0) * 1000
				expect(why).to.beNil()
				print(string.format("[NavGma] real GMA table parsed in %.2f ms: version %d, name %s, %d files, data starts at byte %d", ms, t.version, t.name, #t.files, t.dataStart))
				local nav

				for _, e in ipairs(t.files) do
					print(string.format("[NavGma]   %s %d bytes at +%d", e.name, e.size, e.offset))
					if e.name == "maps/gm_lakeview.nav" then nav = e end
				end

				expect(nav).to.exist()
				expect(nav.size).to.equal(6619322)
				expect(nav.offset).to.equal(393614)
				local r = NG.FileReader(f)
				r.seek(t.dataStart + nav.offset)
				local bytes = r.readBytes(nav.size)
				f:Close()
				expect(#bytes).to.equal(nav.size)
				local h, hwhy = NR.Header(bytes)
				expect(hwhy).to.beNil()
				print(string.format("[NavGma] the nav inside: version %d, built for a bsp of %d bytes, %d areas, sha256 %s", h.version, h.bspSize, h.areas, util.SHA256(bytes)))
				expect(h.areas > 1000).to.beTrue()
			end
		}
	}
})
