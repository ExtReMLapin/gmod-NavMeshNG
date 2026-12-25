-- Tests of NAVSNAP1 (lua/navmeshng/sv_navsnap.lua): the hash of a map, the manifest of the shipped meshes, the boot check (every verdict).
-- GLuaTest format, server realm. The hash cases run on a BSP built in memory (header, lump table, a few lumps); the boot check runs on made-up file contents; the manifest writer on a navigation mesh
-- file built by hand (the layout of sv_navread.lua). Nothing is written to maps/, the live mesh is never touched. Files written go to data/navmeshng_navshipped/ and are deleted at the end.
-- The timings on the real maps and the sizes of the .nav files: tools/navsnap_job.lua.
-- Research read:, "Owner's answers" (the check at each boot), "The build of a release"; lua/navmeshng/navgen/sv_navbsp.lua (the BSP layout).

local NS
local made = {}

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

-- a navigation mesh file (version 16) of `n` areas in a row, each linked to the next: what the farm's save leaves in maps/<map>.nav, in the layout sv_navread.lua parses
local function navFile(n)
	local parts = {u32(0xFEEDFACE), u32(16), u32(0), u32(123456), u8(1), u16(0), u8(0), u32(n)}

	for i = 1, n do
		parts[#parts + 1] = u32(i) .. u32(0) .. f32(i * 32) .. f32(0) .. f32(10) .. f32(i * 32 + 32) .. f32(32) .. f32(10) .. f32(10) .. f32(10)
		parts[#parts + 1] = u32(i < n and 1 or 0) .. (i < n and u32(i + 1) or "") .. u32(0) .. u32(0) .. u32(0)
		parts[#parts + 1] = u8(0) .. u32(0) .. u16(0) .. u32(0) .. u32(0) .. f32(0) .. f32(0) .. f32(1) .. f32(1) .. f32(1) .. f32(1) .. u32(0) .. u32(0)
	end

	parts[#parts + 1] = u32(0)

	return table.concat(parts)
end

-- a BSP in memory: lumps = {[index] = string}; pad = bytes put before the first lump (moves every offset); revision = the map revision
local function makeBsp(lumps, pad, revision)
	local head = {"VBSP", u32(20)}
	local body, ofs = {string.rep("\0", pad or 0)}, 8 + 64 * 16 + 4 + (pad or 0)

	for i = 0, 63 do
		local c = lumps[i]

		if c then
			head[#head + 1] = u32(ofs) .. u32(#c) .. u32(0) .. u32(0)
			body[#body + 1] = c
			ofs = ofs + #c
		else
			head[#head + 1] = u32(0) .. u32(0) .. u32(0) .. u32(0)
		end
	end

	head[#head + 1] = u32(revision or 7)

	return table.concat(head) .. table.concat(body)
end

local function reader(s)
	return function(o, n) return string.sub(s, o + 1, o + n) end
end

local function geometry()
	return {[1] = string.rep("plane", 100), [3] = string.rep("vert", 300), [5] = "nodes", [12] = "edges!", [13] = "surf", [14] = "models", [17] = "lb", [18] = string.rep("brush", 50), [19] = "bs", [26] = "disp", [33] = string.rep("dv", 40)}
end

local function withExtra(extra)
	local l = geometry()

	for k, v in pairs(extra) do l[k] = v end

	return l
end

local function track(path)
	made[#made + 1] = path

	return path
end

local HASH_A = string.rep("ab", 32)
local HASH_B = string.rep("cd", 32)

-- the inputs of a boot check where the engine loaded exactly the shipped file of a map made on HASH_A
local function shippedInput()
	local nav = navFile(3)

	return {map = "fakemap", nav = nav, entry = {hash = HASH_A, areas = 3, sha256 = util.SHA256(nav), gen = 12}, saved = {}, mapHash = HASH_A, liveAreas = 3}
end

return ({
	groupName = "NavMeshNG NAVSNAP1: the hash of a map, the manifest of the shipped meshes, the boot check (server)",
	beforeAll = function()
		NS = NavMeshNG.NavSnap
	end,
	afterEach = function()
		GetConVar("navmeshng_navgen_shipped"):SetString("1")
	end,
	afterAll = function()
		for _, p in ipairs(made) do file.Delete(p) end

		made = {}
	end,
	cases = {
		{
			name = "the module and the convar exist; the convar is 1 by default and the module is in the list of the files; the module has no dead restore code",
			func = function()
				expect(NS).to.exist()
				expect(GetConVar("navmeshng_navgen_shipped")).to.exist()
				expect(GetConVar("navmeshng_navgen_shipped"):GetDefault()).to.equal("1")
				local found = false

				for _, f in ipairs(NavMeshNG.LISTS.server) do
					if f == "navmeshng/sv_navsnap.lua" then found = true end
				end

				expect(found).to.beTrue()
				expect(NS.Restore).to.beNil() -- the owner dropped the Lua-file snapshot (2026-12-13): the .nav is shipped as it is
				expect(NS.Encode).to.beNil()
			end
		},
		{
			name = "the hash is 64 hex characters and does not change with the entities, the packed files, the lighting, the game lump, nor with the offsets of the lumps",
			func = function()
				local base = NS.HashFrom(reader(makeBsp(geometry(), 0)))
				expect(#base).to.equal(64)
				expect(base:match("^%x+$")).to.exist()

				local variants = {
					makeBsp(withExtra({[0] = "{ \"origin\" \"1 2 3\" }"}), 0),
					makeBsp(withExtra({[40] = string.rep("pak", 5000)}), 123),
					makeBsp(withExtra({[8] = string.rep("light", 900), [7] = "faces re-lit", [10] = "leafs with ambient cubes"}), 1),
					makeBsp(withExtra({[35] = "props moved", [43] = "x", [4] = "vis"}), 4096)
				}

				for i, bsp in ipairs(variants) do
					expect(i .. ":" .. NS.HashFrom(reader(bsp))).to.equal(i .. ":" .. base)
				end
			end
		},
		{
			name = "the hash changes with one byte of a geometry lump, with the map revision, with the length of a lump; each of the lumps counts",
			func = function()
				local base = NS.HashFrom(reader(makeBsp(geometry(), 0)))
				local seen = {[base] = true}

				for _, n in ipairs(NS.GEOMETRY) do
					local l = geometry()
					l[n] = string.sub(l[n], 1, 1) == "X" and ("Y" .. string.sub(l[n], 2)) or ("X" .. string.sub(l[n], 2))
					local h = NS.HashFrom(reader(makeBsp(l, 0)))
					expect("lump " .. n .. " " .. tostring(seen[h])).to.equal("lump " .. n .. " nil")
					seen[h] = true
				end

				local rev = NS.HashFrom(reader(makeBsp(geometry(), 0, 8)))
				expect(seen[rev]).to.beNil()
				local longer = geometry()
				longer[1] = longer[1] .. "!"
				expect(seen[NS.HashFrom(reader(makeBsp(longer, 0)))]).to.beNil()
			end
		},
		{
			name = "a lump read in several chunks is handed to yield and gives a hash, the whole read is repeatable, a file that is not a BSP or is cut is refused",
			func = function()
				local lumps = geometry()
				lumps[18] = string.rep("0123456789abcdef", 100)
				local bsp = makeBsp(lumps, 0)
				local whole = NS.HashFrom(reader(bsp))
				local old = NS.CHUNK
				NS.CHUNK = 1000
				local yields = 0
				local small = NS.HashFrom(reader(bsp), {yield = function() yields = yields + 1 end})
				NS.CHUNK = old
				expect(yields > 5).to.beTrue()
				expect(#small).to.equal(64)
				expect(NS.HashFrom(reader(bsp))).to.equal(whole)

				local h, why = NS.HashFrom(reader("not a bsp at all"))
				expect(h).to.beNil()
				expect(why).to.contain("VBSP")
				h, why = NS.HashFrom(reader(string.sub(bsp, 1, 2000)), {size = 2000})
				expect(h).to.beNil()
				expect(why).to.exist()
			end
		},
		{
			name = "the hash of the loaded map is computed from maps/<map>.bsp, is the same twice (cached and fresh), and its cost is printed",
			func = function()
				local t0 = SysTime()
				local h = NS.MapHash({fresh = true})
				local seconds = SysTime() - t0
				expect(h).to.exist()
				expect(#h).to.equal(64)
				expect(NS.MapHash()).to.equal(h)
				expect(NS.MapHash({fresh = true})).to.equal(h)
				print(string.format("[navsnap] MapHash(%s) = %s in %.1f ms (bsp %d bytes)", game.GetMap(), string.sub(h, 1, 16), seconds * 1000, file.Size("maps/" .. game.GetMap() .. ".bsp", "GAME")))
				expect(seconds < 2).to.beTrue()
				local none, why = NS.MapHash({map = "no_such_map_anywhere"})
				expect(none).to.beNil()
				expect(why).to.contain("could not be opened")
			end
		},
		{
			name = "the manifest text is stable and reads back: the same table gives the same bytes, ParseManifest gives the table, the maps are sorted",
			func = function()
				local t = {zeta = {hash = HASH_A, areas = 5, sha256 = HASH_B, gen = 12}, alpha = {hash = HASH_B, areas = 9, sha256 = HASH_A, gen = 11}}
				local text = NS.ManifestText(t)
				expect(NS.ManifestText(t)).to.equal(text)
				expect(string.find(text, "alpha", 1, true) < string.find(text, "zeta", 1, true)).to.beTrue()
				local back, why, bad = NS.ParseManifest(text)
				expect(tostring(why)).to.equal("nil")
				expect(bad).to.equal(0)
				expect(back.zeta.hash).to.equal(HASH_A)
				expect(back.alpha.areas).to.equal(9)
				expect(back.alpha.gen).to.equal(11)
				expect(NS.ManifestText(back)).to.equal(text)
				local e = NS.ManifestEntry("zeta", {text = text})
				expect(e.sha256).to.equal(HASH_B)
				local none, w = NS.ManifestEntry("other", {text = text})
				expect(none).to.beNil()
				expect(w).to.contain("no mesh for other")
				expect(NS.ParseManifest("return {}")).to.exist()
			end
		},
		{
			name = "a damaged manifest gives no Lua error: a syntax error, a number, a call, a cut file, empty, nil; a bad entry is dropped and counted, the good ones stay",
			func = function()
				local good = NS.ManifestText({fakemap = {hash = HASH_A, areas = 3, sha256 = HASH_B, gen = 12}})

				for label, text in pairs({syntax = "return {{{", number = "return 5", call = "return os.execute('x')", env = "return {a = print}", cut = string.sub(good, 1, #good - 30), empty = "", nilvalue = nil}) do
					local ok, t, why = pcall(NS.ParseManifest, text)
					expect(label .. " raised " .. tostring(ok and "" or t)).to.equal(label .. " raised ")

					if label ~= "env" then
						expect(label .. " " .. tostring(t)).to.equal(label .. " nil")
						expect(isstring(why)).to.beTrue()
					end
				end

				local ok, t = pcall(NS.ParseManifest, nil)
				expect(ok).to.beTrue()
				expect(t).to.beNil()

				local mixed = [[return {
					good = {hash = "]] .. HASH_A .. [[", areas = 3, sha256 = "]] .. HASH_B .. [[", gen = 12},
					shortsha = {hash = "]] .. HASH_A .. [[", areas = 3, sha256 = "ab", gen = 12},
					negative = {hash = "]] .. HASH_A .. [[", areas = -4, sha256 = "]] .. HASH_B .. [[", gen = 12},
					notatable = 7,
					nothex = {hash = "zz]] .. string.rep("z", 30) .. [[", areas = 3, sha256 = "]] .. HASH_B .. [[", gen = 12},
				}]]
				local parsed, _, bad = NS.ParseManifest(mixed)
				expect(parsed.good).to.exist()
				expect(parsed.shortsha).to.beNil()
				expect(parsed.negative).to.beNil()
				expect(parsed.nothex).to.beNil()
				expect(bad).to.equal(4)

				-- a manifest with no entry for the map says so (no raise) through the same entry point the boot check uses
				local e, why = NS.ManifestEntry("fakemap", {text = "return {{{"})
				expect(e).to.beNil()
				expect(isstring(why)).to.beTrue()
			end
		},
		{
			name = "WriteManifestEntry reads the saved .nav, counts its areas, adds the entry (the others stay), writes the text; a file that is not a mesh or is missing writes nothing",
			func = function()
				local nav3, nav5 = navFile(3), navFile(5)
				local p3, p5 = track("navmeshng_navshipped/test_three.dat"), track("navmeshng_navshipped/test_five.dat")
				local out = track("navmeshng_navshipped/test_manifest.txt")
				file.CreateDir("navmeshng_navshipped")
				file.Write(p3, nav3)
				file.Write(p5, nav5)
				file.Delete(out)

				local e, path = NS.WriteManifestEntry("mapone", p3, {pathId = "DATA", hash = HASH_A, gen = 12, out = out, base = ""})
				expect(tostring(path)).to.equal(out)
				expect(e.areas).to.equal(3)
				expect(e.sha256).to.equal(util.SHA256(nav3))
				expect(e.hash).to.equal(HASH_A)
				expect(e.gen).to.equal(12)

				e = NS.WriteManifestEntry("maptwo", p5, {pathId = "DATA", hash = HASH_B, gen = 13, out = out})
				expect(e.areas).to.equal(5)

				local back = NS.ParseManifest(file.Read(out, "DATA"))
				expect(back.mapone.areas).to.equal(3)
				expect(back.mapone.sha256).to.equal(util.SHA256(nav3))
				expect(back.maptwo.areas).to.equal(5)
				expect(back.maptwo.gen).to.equal(13)

				-- a second write for the same map replaces its entry, nothing else changes
				e = NS.WriteManifestEntry("mapone", p5, {pathId = "DATA", hash = HASH_B, out = out})
				back = NS.ParseManifest(file.Read(out, "DATA"))
				expect(back.mapone.areas).to.equal(5)
				expect(back.maptwo.hash).to.equal(HASH_B)

				local before = file.Read(out, "DATA")
				local junk = track("navmeshng_navshipped/test_junk.dat")
				file.Write(junk, "this is not a navigation mesh at all, just text")
				local none, why = NS.WriteManifestEntry("mapthree", junk, {pathId = "DATA", hash = HASH_A, out = out})
				expect(none).to.beNil()
				expect(why).to.contain("not a navigation mesh")
				none, why = NS.WriteManifestEntry("mapthree", "navmeshng_navshipped/does_not_exist.dat", {pathId = "DATA", hash = HASH_A, out = out})
				expect(none).to.beNil()
				expect(why).to.contain("could not be read")
				expect(file.Read(out, "DATA")).to.equal(before)
			end
		},
		{
			name = "boot check, ours_shipped: the loaded file is the shipped one and the map is the one it was made on: keep, with a reason and the SHA-256",
			func = function()
				local inp = shippedInput()
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_shipped")
				expect(r.action).to.equal("keep")
				expect(r.sha256).to.equal(inp.entry.sha256)
				expect(r.reason).to.contain("ships")
				expect(r.warn).to.beNil()

				inp.liveAreas = 99
				r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_shipped")
				expect(r.warn).to.contain("99 areas")
			end
		},
		{
			name = "boot check, stale_map: the shipped file but another hash of the map (or none): not trusted, regenerate",
			func = function()
				local inp = shippedInput()
				inp.mapHash = HASH_B
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("stale_map")
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("updated")

				inp.mapHash = nil
				r = NS.Judge(inp)
				expect(r.verdict).to.equal("stale_map")
				expect(r.action).to.equal("regenerate")
			end
		},
		{
			name = "boot check, ours_saved: not shipped but the SHA-256 is one of a mesh this addon saved for the map: keep",
			func = function()
				local inp = shippedInput()
				inp.nav = navFile(4)
				inp.saved = {string.rep("0", 64), util.SHA256(inp.nav)}
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_saved")
				expect(r.action).to.equal("keep")

				-- without the shipped entry too
				inp.entry = nil
				expect(NS.Judge(inp).verdict).to.equal("ours_saved")
			end
		},
		{
			name = "boot check, a mesh this addon saved, on a map that was updated since: stale_map, regenerate; kept when the save noted no map hash (saved by an older version) or when the map's hash cannot be computed now",
			func = function()
				local nav = navFile(4)
				local sha = util.SHA256(nav)
				local function judge(maps, hash) return NS.Judge({map = "m", nav = nav, saved = {sha}, savedMaps = maps, mapHash = hash}) end

				expect(judge({[sha] = {HASH_A}}, HASH_A).verdict).to.equal("ours_saved")

				local other = string.rep("b", 64)
				local r = judge({[sha] = {HASH_A}}, other)
				expect(r.verdict).to.equal("stale_map")
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("the map was updated")

				expect(judge({[sha] = {HASH_A, other}}, other).verdict).to.equal("ours_saved") -- the same bytes saved again on the new map
				expect(judge({}, other).verdict).to.equal("ours_saved")
				expect(judge(nil, other).verdict).to.equal("ours_saved")
				expect(judge({[sha] = {HASH_A}}, nil).verdict).to.equal("ours_saved") -- else a map that cannot be hashed is generated at each load
			end
		},
		{
			name = "boot check, who made the mesh: r.ours and r.gen, for a shipped mesh and for the saves of our generator, kept or stale; not for a save of another mesh",
			func = function()
				local inp = shippedInput()
				expect(NS.Judge(inp).ours).to.beTrue()
				expect(NS.Judge(inp).gen).to.equal(inp.entry.gen)

				local nav = navFile(4)
				local sha = util.SHA256(nav)

				for _, hash in ipairs({HASH_A, HASH_B}) do
					local made = {map = "m", nav = nav, saved = {sha}, savedMaps = {[sha] = {HASH_A}}, mapHash = hash, savedMade = {[sha] = {gen = 7}}}
					expect(NS.Judge(made).ours).to.beTrue()
					expect(NS.Judge(made).gen).to.equal(7)
					made.savedMade = {}
					expect(NS.Judge(made).ours).to.beFalse()
				end

				expect(NS.Judge({map = "m", nav = nav}).ours).toNot.beTrue()
			end
		},
		{
			name = "boot check, ours_old: our mesh, shipped or saved, of a generator older than `oldest` or with no version noted is made again; the newest record of the same bytes counts; a mesh that is not our generator's has no version to check",
			func = function()
				local inp = shippedInput() -- generator version 12
				inp.oldest = 12
				expect(NS.Judge(inp).verdict).to.equal("ours_shipped")
				inp.oldest = 13
				local r = NS.Judge(inp)
				expect(r.verdict .. " " .. r.action).to.equal("ours_old regenerate")
				expect(r.reason).to.contain("older version")
				expect(r.reason).to.contain("12")
				inp.savedMade = {[inp.entry.sha256] = {gen = 13}} -- built again here, the same bytes as the shipped file
				expect(NS.Judge(inp).action).to.equal("keep")

				local nav = navFile(4)
				local sha = util.SHA256(nav)

				local function judge(made, hash)
					return NS.Judge({map = "m", nav = nav, saved = {sha}, savedMaps = {[sha] = {HASH_A}}, savedMade = {[sha] = made}, mapHash = hash or HASH_A, oldest = 13})
				end

				expect(judge({gen = 13}).verdict).to.equal("ours_saved")
				expect(judge({gen = 12}).verdict .. " " .. judge({gen = 12}).action).to.equal("ours_old regenerate")
				expect(judge({}).verdict).to.equal("ours_old")
				expect(judge({}).reason).to.contain("no version")
				expect(judge(nil).verdict).to.equal("ours_saved")
				expect(judge({gen = 12}, HASH_B).verdict).to.equal("stale_map") -- another map is said first
			end
		},
		{
			name = "SavedHashes: the same bytes saved by two versions of the generator are of the newest one, whatever the order of the records",
			func = function()
				local sha = string.rep("c", 64)

				for _, gens in ipairs({{16, 17}, {17, 16}, {false, 17}, {17, false}}) do
					local list = {}
					for i, gen in ipairs(gens) do list[i] = {name = "r" .. i, manifest = {map = "m", saved = {sha256 = sha}, source = "generator", gen = gen or nil}} end

					local real = NavMeshNG.NavSave.List
					NavMeshNG.NavSave.List = function() return list end
					local ok, _, _, made = pcall(NS.SavedHashes, "m", {})
					NavMeshNG.NavSave.List = real
					expect(ok).to.beTrue()
					expect(made[sha].gen).to.equal(17)
				end
			end
		},
		{
			name = "boot check, no file in garrysmod/maps but a mesh in memory: the reason says that it comes from an addon",
			func = function()
				local r = NS.Judge({map = "m", nav = nil, liveAreas = 2174})
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("2174 areas")
				expect(r.reason).to.contain("addon")
				expect(NS.Judge({map = "m", nav = nil, liveAreas = 0}).reason).toNot.contain("addon")
			end
		},
		{
			name = "boot check, foreign: neither shipped nor saved: regenerate; says when the addon's own file is mounted but another one comes first",
			func = function()
				local inp = shippedInput()
				inp.nav = navFile(7)
				inp.saved = {string.rep("1", 64)}
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("foreign")
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("not one of ours")
				expect(r.reason).to.contain("ships one for this map")
				expect(r.reason).notTo.contain("comes first")

				inp.gameNav = shippedInput().nav
				r = NS.Judge(inp)
				expect(r.verdict).to.equal("foreign")
				expect(r.reason).to.contain("comes first in the search path")

				inp.entry = nil
				inp.gameNav = nil
				r = NS.Judge(inp)
				expect(r.verdict).to.equal("foreign")
				expect(r.reason).notTo.contain("ships one")
			end
		},
		{
			name = "boot check, none: no file loaded (nil, empty): generate",
			func = function()
				local inp = shippedInput()
				inp.nav = nil
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("none")
				expect(r.action).to.equal("regenerate")
				expect(r.sha256).to.beNil()
				inp.nav = ""
				expect(NS.Judge(inp).verdict).to.equal("none")
			end
		},
		{
			name = "navmeshng_navgen_shipped 0 (enabled = false): the verdict stays the same, the action is regenerate whatever it is, and the reason says the switch is off",
			func = function()
				local inp = shippedInput()
				inp.enabled = false
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_shipped")
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("navmeshng_navgen_shipped is 0")

				inp.nav = navFile(4)
				inp.saved = {util.SHA256(inp.nav)}
				r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_saved")
				expect(r.action).to.equal("regenerate")
			end
		},
		{
			name = "Verify on the real server: the inputs can be replaced one by one; the convar is read; on the loaded map the answer is a known verdict with a reason and no Lua error",
			func = function()
				local nav = navFile(3)
				local text = NS.ManifestText({[game.GetMap()] = {hash = HASH_A, areas = 3, sha256 = util.SHA256(nav), gen = NavMeshNG.NavPrep.GEN_VERSION}})
				local r = NS.Verify({nav = nav, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 3})
				expect(r.verdict).to.equal("ours_shipped")
				local before = NS.ManifestText({[game.GetMap()] = {hash = HASH_A, areas = 3, sha256 = util.SHA256(nav), gen = NavMeshNG.NavPrep.GEN_OLDEST - 1}})
				expect(NS.Verify({nav = nav, manifestText = before, saved = {}, mapHash = HASH_A, liveAreas = 3}).verdict).to.equal("ours_old")
				expect(r.action).to.equal("keep")

				GetConVar("navmeshng_navgen_shipped"):SetString("0")
				r = NS.Verify({nav = nav, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 3})
				expect(r.verdict).to.equal("ours_shipped")
				expect(r.action).to.equal("regenerate")
				GetConVar("navmeshng_navgen_shipped"):SetString("1")

				r = NS.Verify({nav = nav, manifestText = "return {{{", saved = {}, mapHash = HASH_A})
				expect(r.verdict).to.equal("foreign")

				-- the real file the engine loaded for this map and the real manifest (the addon ships none yet or an empty one): a verdict, never an error
				local real = NS.Verify()
				local known = {ours_shipped = true, ours_saved = true, foreign = true, none = true, stale_map = true, ours_old = true}
				expect(known[real.verdict]).to.beTrue()
				expect(isstring(real.reason) and #real.reason > 10).to.beTrue()
				print("[navsnap] Verify(" .. game.GetMap() .. ") = " .. real.verdict .. ": " .. real.reason)
			end
		},
		{
			name = "NAVGMA1, Verify gets a field `gma`: the judge of the GMA scan over the live facts (area count, the file read through the MOD path, the meshes this addon saved); the reason line names it; none_shipped adds nothing to the reason",
			func = function()
				local nav, other = navFile(3), navFile(5)
				local text = NS.ManifestText({[game.GetMap()] = {hash = HASH_A, areas = 3, sha256 = util.SHA256(nav), gen = NavMeshNG.NavPrep.GEN_VERSION}})
				local map = game.GetMap()

				-- the map's own addon ships a mesh of 5 areas, the folders hold nothing, the live mesh has 5 areas: the engine read it inside the addon
				local scan = {map = map, hits = {{title = "The map", wsid = "77", ours = false, areas = 5, size = #other, sha256 = util.SHA256(other)}}, errors = {}}
				local r = NS.Verify({nav = "", manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 5, scan = scan})
				expect(r.gma).to.exist()
				expect(r.gma.verdict).to.equal("loaded_from_addon")
				expect(r.gma.mapAddon.title).to.equal("The map")
				expect(r.reason).to.contain("The map")
				expect(r.reason).to.contain("inside the addon")

				-- the file of the folders is the shipped one (same bytes)
				scan.hits[1].sha256 = util.SHA256(nav)
				scan.hits[1].areas = 3
				r = NS.Verify({nav = nav, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 3, scan = scan})
				expect(r.gma.verdict).to.equal("loaded_from_folder")

				-- shipped and not what is loaded: the verdict says so, the boot check's own verdict is unchanged
				r = NS.Verify({nav = other, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 5, scan = {map = map, hits = {{title = "T", ours = true, areas = 9, sha256 = "ab"}}, errors = {}}})
				expect(r.verdict).to.equal("foreign")
				expect(r.gma.verdict).to.equal("shipped_not_loaded")

				-- no shipped nav: a field, no words added
				r = NS.Verify({nav = nav, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 3, scan = {map = map, hits = {}, errors = {}}})
				expect(r.gma.verdict).to.equal("none_shipped")
				expect(r.reason).toNot.contain("; ")

				-- navmeshng_navgen_gma_scan 0: no scan at all, no field
				GetConVar("navmeshng_navgen_gma_scan"):SetString("0")
				local touched = false
				local real = NavMeshNG.NavGma.Scan
				NavMeshNG.NavGma.Scan = function() touched = true return {hits = {}} end
				r = NS.Verify({nav = nav, manifestText = text, saved = {}, mapHash = HASH_A, liveAreas = 3})
				NavMeshNG.NavGma.Scan = real
				GetConVar("navmeshng_navgen_gma_scan"):SetString("1")
				expect(touched).to.beFalse()
				expect(r.gma).to.beNil()
				expect(r.verdict).to.equal("ours_shipped")
			end
		}
	}
})
