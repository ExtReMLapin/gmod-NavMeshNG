-- Tests of NAVSNAP1 (lua/navmeshng/sv_navsnap.lua): the hash of a map and the boot check (every verdict).
-- GLuaTest format, server realm. The hash cases run on a BSP built in memory (header, lump table, a few lumps); the boot check runs on made-up file contents, navigation mesh files built by hand
-- (the layout of sv_navread.lua). Nothing is written to maps/, the live mesh is never touched.
-- The timings on the real maps: tools/navsnap_job.lua.
-- Research read:, "Owner's answers" (the check at each boot), "The build of a release"; lua/navmeshng/navgen/sv_navbsp.lua (the BSP layout).

local NS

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

-- a navigation mesh file (version 16) of `n` areas in a row, each linked to the next: what a save leaves in maps/<map>.nav, in the layout sv_navread.lua parses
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

local HASH_A = string.rep("ab", 32)
local HASH_B = string.rep("cd", 32)

-- the inputs of a boot check where the engine loaded exactly the file this addon saved on a map of HASH_A, with generator version 12
local function savedInput()
	local nav = navFile(3)
	local sha = util.SHA256(nav)

	return {map = "fakemap", nav = nav, saved = {sha}, savedMaps = {[sha] = {HASH_A}}, savedMade = {[sha] = {gen = 12}}, mapHash = HASH_A, liveAreas = 3}
end

return ({
	groupName = "NavMeshNG NAVSNAP1: the hash of a map, the boot check (server)",
	beforeAll = function()
		NS = NavMeshNG.NavSnap
	end,
	cases = {
		{
			name = "the module exists and is in the list of the files; it has no dead restore code",
			func = function()
				expect(NS).to.exist()
				local found = false

				for _, f in ipairs(NavMeshNG.LISTS.server) do
					if f == "navmeshng/sv_navsnap.lua" then found = true end
				end

				expect(found).to.beTrue()
				expect(NS.Restore).to.beNil() -- the owner dropped the Lua-file snapshot (2026-12-13)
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
			name = "boot check, ours_saved: the SHA-256 is one of a mesh this addon saved for the map: keep",
			func = function()
				local inp = savedInput()
				inp.nav = navFile(4)
				inp.saved = {string.rep("0", 64), util.SHA256(inp.nav)}
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("ours_saved")
				expect(r.action).to.equal("keep")
				expect(r.sha256).to.equal(inp.saved[2])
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
			name = "boot check, who made the mesh: r.ours and r.gen, for the saves of our generator, kept or stale; not for a save of another mesh",
			func = function()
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
			name = "boot check, ours_old: our mesh of a generator older than `oldest` or with no version noted is made again; a mesh that is not our generator's has no version to check",
			func = function()
				local nav = navFile(4)
				local sha = util.SHA256(nav)

				local function judge(made, hash)
					return NS.Judge({map = "m", nav = nav, saved = {sha}, savedMaps = {[sha] = {HASH_A}}, savedMade = {[sha] = made}, mapHash = hash or HASH_A, oldest = 13})
				end

				expect(judge({gen = 13}).verdict).to.equal("ours_saved")
				expect(judge({gen = 12}).verdict .. " " .. judge({gen = 12}).action).to.equal("ours_old regenerate")
				expect(judge({gen = 12}).reason).to.contain("older version")
				expect(judge({gen = 12}).reason).to.contain("12")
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
			name = "boot check, foreign: not saved by this addon: regenerate",
			func = function()
				local inp = savedInput()
				inp.nav = navFile(7)
				local r = NS.Judge(inp)
				expect(r.verdict).to.equal("foreign")
				expect(r.action).to.equal("regenerate")
				expect(r.reason).to.contain("not one of ours")
			end
		},
		{
			name = "boot check, none: no file loaded (nil, empty): generate",
			func = function()
				local inp = savedInput()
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
			name = "Verify on the real server: the inputs can be replaced one by one; on the loaded map the answer is a known verdict with a reason and no Lua error",
			func = function()
				local nav = navFile(3)
				local sha = util.SHA256(nav)

				local function verify(saved, gen)
					return NS.Verify({nav = nav, saved = saved, savedMade = {[sha] = {gen = gen}}, mapHash = HASH_A, liveAreas = 3})
				end

				local r = verify({sha}, NavMeshNG.NavPrep.GEN_VERSION)
				expect(r.verdict).to.equal("ours_saved")
				expect(r.action).to.equal("keep")
				expect(verify({sha}, NavMeshNG.NavPrep.GEN_OLDEST - 1).verdict).to.equal("ours_old")
				expect(verify({}).verdict).to.equal("foreign")

				-- the real file the engine loaded for this map and the real records of this server: a verdict, never an error
				local real = NS.Verify()
				local known = {ours_saved = true, foreign = true, none = true, stale_map = true, ours_old = true}
				expect(known[real.verdict]).to.beTrue()
				expect(isstring(real.reason) and #real.reason > 10).to.beTrue()
				print("[navsnap] Verify(" .. game.GetMap() .. ") = " .. real.verdict .. ": " .. real.reason)
			end
		},
		{
			name = "NAVGMA1, Verify gets a field `gma`: the judge of the GMA scan over the live facts (area count, the file read through the MOD path, the meshes this addon saved); the reason line names it; none_shipped adds nothing to the reason",
			func = function()
				local nav, other = navFile(3), navFile(5)
				local map = game.GetMap()

				-- the map's own addon ships a mesh of 5 areas, the folders hold nothing, the live mesh has 5 areas: the engine read it inside the addon
				local scan = {map = map, hits = {{title = "The map", wsid = "77", ours = false, areas = 5, size = #other, sha256 = util.SHA256(other)}}, errors = {}}
				local r = NS.Verify({nav = "", saved = {}, mapHash = HASH_A, liveAreas = 5, scan = scan})
				expect(r.gma).to.exist()
				expect(r.gma.verdict).to.equal("loaded_from_addon")
				expect(r.gma.mapAddon.title).to.equal("The map")
				expect(r.reason).to.contain("The map")
				expect(r.reason).to.contain("inside the addon")

				-- the file of the folders is the shipped one (same bytes)
				scan.hits[1].sha256 = util.SHA256(nav)
				scan.hits[1].areas = 3
				r = NS.Verify({nav = nav, saved = {}, mapHash = HASH_A, liveAreas = 3, scan = scan})
				expect(r.gma.verdict).to.equal("loaded_from_folder")

				-- shipped and not what is loaded: the verdict says so, the boot check's own verdict is unchanged
				r = NS.Verify({nav = other, saved = {}, mapHash = HASH_A, liveAreas = 5, scan = {map = map, hits = {{title = "T", ours = true, areas = 9, sha256 = "ab"}}, errors = {}}})
				expect(r.verdict).to.equal("foreign")
				expect(r.gma.verdict).to.equal("shipped_not_loaded")

				-- no shipped nav: a field, no words added
				r = NS.Verify({nav = nav, saved = {}, mapHash = HASH_A, liveAreas = 3, scan = {map = map, hits = {}, errors = {}}})
				expect(r.gma.verdict).to.equal("none_shipped")
				expect(r.reason).toNot.contain("; ")

				-- navmeshng_navgen_gma_scan 0: no scan at all, no field
				GetConVar("navmeshng_navgen_gma_scan"):SetString("0")
				local touched = false
				local real = NavMeshNG.NavGma.Scan
				NavMeshNG.NavGma.Scan = function() touched = true return {hits = {}} end
				r = NS.Verify({nav = nav, saved = {util.SHA256(nav)}, mapHash = HASH_A, liveAreas = 3})
				NavMeshNG.NavGma.Scan = real
				GetConVar("navmeshng_navgen_gma_scan"):SetString("1")
				expect(touched).to.beFalse()
				expect(r.gma).to.beNil()
				expect(r.verdict).to.equal("ours_saved")
			end
		}
	}
})
