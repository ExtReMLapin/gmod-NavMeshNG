-- SHIPPED NAVMESHES: THE IDENTITY OF A MAP, THE MANIFEST, THE BOOT CHECK (NAVSNAP1, 2026-12-13; TODO NAVRELEASE1 / NAVFARM1).
--
-- Owner's decision (2026-12-13, after a first design that put the mesh in a Lua file): the meshes of the popular maps are plain `maps/<map>.nav` files placed inside the addon (packed in its
-- GMA), "hoping the load order puts them after". Nothing here puts a mesh in memory: the engine loads the .nav. This file answers ONE question at boot: "is the mesh that was loaded one we can trust
-- for THIS map?" ("The check the release makes at each boot").
-- Plain words: a "manifest" is the small table that the addon ships next to its .nav files and that says, for each map, the hash of the map it was made on and the SHA-256 of the .nav.
--
--   NS.MapHash(opt) -> hash (64 hex) | nil, why   cheap identity of the loaded map, from maps/<map>.bsp (GAME path); opt.yield() between 1 MB chunks, opt.fresh skips the cache, opt.map
--   NS.HashFrom(read, opt) -> hash | nil, why     the same over read(offset, length) (the tests build a small BSP in memory)
--   NS.ParseManifest(text) -> table | nil, why, bad   a manifest text, never raises; a damaged entry is dropped (and counted in `bad`)
--   NS.ManifestText(tbl) -> text                  the manifest as a Lua file text (sorted, stable)
--   NS.ManifestEntry(map, opt) -> entry | nil, why    {hash, areas, sha256, gen} of lua/navmeshng_navshipped/manifest.lua (opt.text: a text instead of the file)
--   NS.WriteManifestEntry(map, navpath, opt) -> entry, path | nil, why    for the farm, after it generated and SAVED the .nav: reads the file, parses it, adds the entry to the manifest, writes
--                                                 data/navmeshng_navshipped/manifest.txt (the farm copies it to lua/navmeshng_navshipped/manifest.lua)
--   NS.Judge(input) -> result                     PURE: the verdict of the boot check over its inputs (the tests use made-up files)
--   NS.Verify(opt) -> result                      the boot check on the real server: reads what the engine loads, the manifest, the list of meshes this addon saved, the map's hash;
--                                                 NAVGMA1: result.gma = NavMeshNG.NavGma.Judge (which mounted addon ships maps/<map>.nav, does the live mesh look like it), nil when navmeshng_navgen_gma_scan is 0; opt.scan replaces the scan
--
-- THE VERDICTS (result.verdict; result.action is "keep" or "regenerate"; result.reason says why in words):
--   ours_shipped  the file the engine loaded is the .nav the addon ships for this map, and the map's hash is the one stored: keep it
--   ours_saved    not shipped, but its SHA-256 is that of a mesh this addon saved itself on this server (data/navmeshng_navbackup/*.json, `saved`), on this version of the map (`mapHash`): keep it
--   stale_map     the file is the shipped one, or one we saved, but the map's hash is NOT the stored one (the author updated the map): the mesh is not trusted: regenerate
--   ours_old      our mesh, shipped or saved, but made by a version of the generator older than the oldest one kept (NavPrep.GEN_OLDEST), or with no version noted (the first releases): regenerate
--   foreign       a mesh that is not ours (the map's own, another addon's, a hand edit): regenerate (the release may keep it by its own setting)
--   none          garrysmod/maps holds no .nav for the map (the engine has no mesh, or an addon's): generate
-- result.ours: our generator made it (shipped, or saved here; a restored mesh or one of the map's author saved by hand is kept but is not ours), result.gen: with which version (nil: not noted)
-- navmeshng_navgen_shipped 0 turns the trust off: whatever the verdict, the action is "regenerate".
--
-- WHAT THE MAP HASH COVERS (decided from the reading of navgen/sv_navbsp.lua, which parses the same file): the header (BSP version, map revision) and the GEOMETRY lumps only, each by its
-- length and version number and by the SHA-256 of its bytes: PLANES 1, VERTEXES 3, NODES 5, EDGES 12, SURFEDGES 13, MODELS 14, LEAFBRUSHES 17, BRUSHES 18, BRUSHSIDES 19, DISPINFO 26,
-- DISP_VERTS 33. These are what the generator's traces hit (brushes and their planes, the displacements) and what sv_navbsp reads for the floor. NOT hashed, on purpose, because a map
-- changes there without a change of floor: ENTITIES 0 (stripper-style edits move spawns), PAKFILE 40 (servers repack maps), LIGHTING 8 and the light data of FACES 7 / LEAFS 10 / WORLDLIGHTS
-- (a map is re-lit: the face table holds the lightmap offsets, the leaf table the ambient cubes), GAME_LUMP 35 (static props and their lighting), VISIBILITY 4, TEXDATA / TEXINFO (texture names). The
-- OFFSETS of the lumps and the file size are NOT hashed either: they move when the pak or the lighting changes size. Known limit: a moved or added static prop (game lump) does not change the hash.
--
-- Nothing is written to maps/ and no hook or timer exists. The generator's output is not changed.

NavMeshNG = NavMeshNG or {}

local NS = {}
NavMeshNG.NavSnap = NS

NS.MANIFEST = "navmeshng_navshipped/manifest.lua" -- lua/navmeshng_navshipped/manifest.lua, what the release ships (LUA path)
NS.MANIFEST_OUT = "navmeshng_navshipped/manifest.txt" -- what WriteManifestEntry writes (DATA path)
NS.CHUNK = 1048576 -- bytes of a BSP read at a time by the hash
NS.GEOMETRY = {1, 3, 5, 12, 13, 14, 17, 18, 19, 26, 33}

NavMeshNG.AddCvar("navmeshng_navgen_shipped", "1", "NAVSNAP1: 1 (default) = a mesh that the addon ships for the loaded map (maps/<map>.nav inside the addon, listed in lua/navmeshng_navshipped/manifest.lua) is trusted when the hash of the map's geometry (planes, vertices, brushes, displacements; not entities, lighting or props) is the one stored in the manifest, so no mesh is generated for that map; a map that was edited has another hash and its shipped mesh is not trusted. 0 = nothing is trusted: whatever mesh is loaded is regenerated")

local byte, sub, concat = string.byte, string.sub, table.concat

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The identity of the map

local function i32(s, i)
	local a, b, c, d = byte(s, i, i + 3)
	local v = a + b * 256 + c * 65536 + d * 16777216

	if v >= 2147483648 then v = v - 4294967296 end

	return v
end

-- read(offset, length) -> string | nil. opt.yield called after each chunk; opt.size = the file's size (a lump past it is refused, never read)
function NS.HashFrom(read, opt)
	opt = opt or {}
	local header = read(0, 8 + 64 * 16 + 4)

	if not header or #header < 8 + 64 * 16 + 4 or sub(header, 1, 4) ~= "VBSP" then
		return nil, "not a Source BSP (no VBSP header)"
	end

	local parts = {"gns1", "v" .. i32(header, 5), "rev" .. i32(header, 8 + 64 * 16 + 1)}

	for _, n in ipairs(NS.GEOMETRY) do
		local o = 8 + n * 16 + 1
		local ofs, len, ver = i32(header, o), i32(header, o + 4), i32(header, o + 8)

		if len < 0 or ofs < 0 or (opt.size and ofs + len > opt.size) then
			return nil, "lump " .. n .. " is outside the file"
		end

		parts[#parts + 1] = n .. ":" .. len .. ":" .. ver

		local done = 0

		while done < len do
			local take = math.min(NS.CHUNK, len - done)
			local s = read(ofs + done, take)

			if not s or #s ~= take then return nil, "lump " .. n .. " could not be read" end

			parts[#parts + 1] = util.SHA256(s)
			done = done + take

			if opt.yield then opt.yield() end
		end
	end

	return util.SHA256(concat(parts, ";"))
end

NS.hashes = NS.hashes or {}

function NS.MapHash(opt)
	opt = opt or {}
	local map = opt.map or game.GetMap()
	local path = "maps/" .. map .. ".bsp"
	local size = file.Size(path, "GAME")
	local c = NS.hashes[map]

	if not opt.fresh and c and c.size == size then return c.hash end

	local f = file.Open(path, "rb", "GAME")

	if not f then return nil, path .. " could not be opened" end

	local t0 = SysTime()

	local hash, why = NS.HashFrom(function(ofs, len)
		f:Seek(ofs)

		return f:Read(len)
	end, {yield = opt.yield, size = size})

	f:Close()

	if not hash then return nil, why end

	NS.hashes[map] = {size = size, hash = hash, seconds = SysTime() - t0}

	return hash
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The manifest: one small Lua table, a text read as DATA (never trusted to run anything: its function has an empty environment)

local function isHex(s, min)
	return isstring(s) and #s >= min and #s <= 64 and string.match(s, "^%x+$") ~= nil
end

-- the table of a manifest text, with the entries that are not well formed left out. Returns table, nil, bad | nil, why
function NS.ParseManifest(text)
	if not isstring(text) or text == "" then return nil, "the manifest is empty or missing" end

	if #text > 8000000 then return nil, "the manifest is too big" end

	local fn = CompileString(text, "navshipped_manifest", false)

	if not isfunction(fn) then return nil, "the manifest does not compile" end

	setfenv(fn, {})
	local ok, t = pcall(fn)

	if not ok or type(t) ~= "table" then return nil, "the manifest does not return a table" end

	local out, bad = {}, 0

	for map, e in pairs(t) do
		if isstring(map) and #map <= 64 and istable(e) and isHex(e.hash, 16) and isHex(e.sha256, 16) and isnumber(e.areas) and e.areas > 0 and isnumber(e.gen) then
			out[map] = {hash = e.hash, areas = e.areas, sha256 = e.sha256, gen = e.gen}
		else
			bad = bad + 1
		end
	end

	return out, nil, bad
end

-- the text of a manifest table: the maps sorted, the same bytes for the same table
function NS.ManifestText(tbl)
	local maps = {}

	for map in pairs(tbl) do maps[#maps + 1] = map end

	table.sort(maps)

	local lines = {"-- The meshes the addon ships (NAVSNAP1): for each map the hash of the map's geometry it was made on, the area count, the SHA-256 of maps/<map>.nav and the generator version. Written by the farm: do not edit.\n", "return {\n"}

	for _, map in ipairs(maps) do
		local e = tbl[map]
		lines[#lines + 1] = string.format("\t[%q] = {hash = %q, areas = %d, sha256 = %q, gen = %d},\n", map, e.hash, e.areas, e.sha256, e.gen)
	end

	lines[#lines + 1] = "}\n"

	return concat(lines)
end

-- the manifest of the addon (cached by its text). opt.text: use this text. Returns table | nil, why
function NS.Manifest(opt)
	local text = opt and opt.text

	if text == nil then text = file.Read(NS.MANIFEST, "LUA") end

	if text == nil then return nil, "this addon ships no manifest (" .. NS.MANIFEST .. ")" end

	local c = NS.manifestCache

	if c and c.text == text then return c.t, c.why end

	local t, why = NS.ParseManifest(text)
	NS.manifestCache = {text = text, t = t, why = why}

	return t, why
end

function NS.ManifestEntry(map, opt)
	local t, why = NS.Manifest(opt)

	if not t then return nil, why end

	local e = t[map or game.GetMap()]

	if not e then return nil, "the manifest has no mesh for " .. tostring(map or game.GetMap()) end

	return e
end

-- The farm, after it generated and saved maps/<map>.nav on its server: adds the entry of that file. opt.pathId (default "MOD": the file the engine reads), opt.hash, opt.gen, opt.out, opt.base (a manifest text to add to;
-- default the file already written at opt.out, else the shipped manifest, else an empty one).
function NS.WriteManifestEntry(map, navpath, opt)
	opt = opt or {}
	local nav = file.Read(navpath, opt.pathId or "MOD")

	if not nav or #nav == 0 then return nil, "the file " .. tostring(navpath) .. " could not be read" end

	if not NavMeshNG.NavRead then NavMeshNG.Include("navmeshng/sv_navread.lua") end

	local mesh, why = NavMeshNG.NavRead.Parse(nav)

	if not mesh then return nil, "not a navigation mesh file: " .. tostring(why) end

	local hash, hwhy = opt.hash

	if not hash then hash, hwhy = NS.MapHash({map = map}) end

	if not hash then return nil, "the map's hash could not be computed: " .. tostring(hwhy) end

	local out = opt.out or NS.MANIFEST_OUT
	local base = opt.base or file.Read(out, "DATA") or file.Read(NS.MANIFEST, "LUA")
	local t = NS.ParseManifest(base) or {}

	t[map] = {hash = hash, areas = #mesh.areas, sha256 = util.SHA256(nav), gen = opt.gen or (NavMeshNG.NavPrep and NavMeshNG.NavPrep.GEN_VERSION) or 0}

	local text = NS.ManifestText(t)
	local dir = string.match(out, "^(.*)/[^/]+$")

	if dir then file.CreateDir(dir) end

	file.Write(out, text)

	if file.Read(out, "DATA") ~= text then return nil, "the manifest " .. out .. " could not be written completely" end

	return t[map], out
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The boot check

-- input: {map, nav = the bytes of the file the engine loads (nil: none), entry = the manifest's entry of the map (nil: none), saved = list of SHA-256 of meshes this addon saved for the map,
-- savedMaps, savedMade = the other answers of NS.SavedHashes, oldest = the oldest version of the generator whose meshes are kept (nil: all), mapHash = the map's hash (nil: could not be computed), enabled = navmeshng_navgen_shipped (default true), liveAreas, gameNav = what a GAME-path read gives (the mounted addon's file), sha = function}
function NS.Judge(inp)
	local sha = inp.sha or util.SHA256
	local map = tostring(inp.map)
	local r = {map = map}

	local function done(verdict, action, reason)
		r.verdict, r.reason = verdict, reason

		if inp.enabled == false and action == "keep" then
			action = "regenerate"
			r.reason = reason .. " (navmeshng_navgen_shipped is 0: nothing is trusted, the mesh is regenerated)"
		end

		r.action = action

		return r
	end

	-- made by a version of our generator that is not kept any more
	local function old()
		return inp.oldest ~= nil and (r.gen or 0) < inp.oldest
	end

	local function doneOld()
		return done("ours_old", "regenerate", "the loaded mesh for " .. map .. " is ours but was made by an older version of the generator (" .. (r.gen and "version " .. r.gen or "no version noted") .. ", the oldest one kept is " .. inp.oldest .. ")")
	end

	local nav = inp.nav

	if not isstring(nav) or #nav == 0 then
		if (inp.liveAreas or 0) > 0 then
			return done("none", "regenerate", "garrysmod/maps holds no " .. map .. ".nav: the mesh in memory (" .. inp.liveAreas .. " areas) comes from an addon")
		end

		return done("none", "regenerate", "the engine loaded no maps/" .. map .. ".nav")
	end

	r.sha256, r.size = sha(nav), #nav
	local e = inp.entry

	if e and e.sha256 == r.sha256 then
		-- the shipped mesh built again on this server can be byte for byte the shipped one
		local made = inp.savedMade and inp.savedMade[r.sha256]
		r.ours, r.gen, r.parts = true, math.max(e.gen, made and made.gen or 0), made and made.parts

		if not inp.mapHash then
			return done("stale_map", "regenerate", "the mesh is the one shipped for " .. map .. " but the map's hash could not be computed: it is not trusted")
		end

		if e.hash ~= inp.mapHash then
			return done("stale_map", "regenerate", "the mesh is the one shipped for " .. map .. " but the map is not the one it was made on (hash " .. string.sub(inp.mapHash, 1, 8) .. ", shipped " .. string.sub(e.hash, 1, 8) .. "): the map was updated, the shipped mesh is not trusted")
		end

		if old() then return doneOld() end

		if inp.liveAreas and inp.liveAreas ~= e.areas then
			r.warn = "the mesh in memory has " .. inp.liveAreas .. " areas, the shipped one " .. e.areas .. ": something changed it after the load"
		end

		return done("ours_shipped", "keep", "the loaded mesh is the one this addon ships for " .. map .. " (generator version " .. tostring(e.gen) .. ") and the map is the one it was made on")
	end

	for _, s in ipairs(inp.saved or {}) do
		if s == r.sha256 then
			local maps = inp.savedMaps and inp.savedMaps[s]
			local made = inp.savedMade and inp.savedMade[s]
			r.ours, r.gen, r.parts = made ~= nil, made and made.gen, made and made.parts

			-- the map was updated since the save. A save with no map hash (an older version of this addon) and a map that cannot be hashed now are trusted: else the mesh would be built at each load
			if maps and #maps > 0 and inp.mapHash and not table.HasValue(maps, inp.mapHash) then
				return done("stale_map", "regenerate", "the loaded mesh is one that this addon saved itself for " .. map .. " but the map was updated since (hash " .. string.sub(inp.mapHash, 1, 8) .. ", saved on " .. string.sub(maps[1], 1, 8) .. ")")
			end

			if r.ours and old() then return doneOld() end

			return done("ours_saved", "keep", "the loaded mesh is one that this addon saved itself for " .. map)
		end
	end

	local why = "the loaded mesh for " .. map .. " is not one of ours (not shipped, not saved by this addon)"

	if e then
		why = why .. "; the addon ships one for this map"

		if isstring(inp.gameNav) and sha(inp.gameNav) == e.sha256 then
			why = why .. " and it is mounted, but another maps/" .. map .. ".nav comes first in the search path (the file of garrysmod/maps)"
		end
	end

	return done("foreign", "regenerate", why)
end

-- the SHA-256 of every mesh this addon saved for `map` on this server (the manifests of data/navmeshng_navbackup, field `saved`), {sha256 = list of the hashes of the maps it was saved on},
-- and {sha256 = {gen}} for those our generator made (field `source`; a record of the first published version has none: the boot flow saved only our meshes, a command any mesh)
function NS.SavedHashes(map, W)
	local list, maps, made = {}, {}, {}
	local NSV = NavMeshNG.NavSave

	if not (NSV and NSV.List and (W or NSV.RealWorld)) then return list, maps, made end

	local ok, entries = pcall(function() return NSV.List(W or NSV.RealWorld()) end)

	if not ok then return list, maps, made end

	for _, e in ipairs(entries or {}) do
		local m = e.manifest

		if istable(m) and m.map == map and istable(m.saved) and isstring(m.saved.sha256) then
			local s = m.saved.sha256
			list[#list + 1] = s

			if isstring(m.mapHash) then
				maps[s] = maps[s] or {}
				maps[s][#maps[s] + 1] = m.mapHash
			end

			if NSV.MadeByUs(m) then
				made[s] = made[s] or {parts = {}}
				-- the same bytes can be saved by two versions: the newest counts, else they would be built again at each start
				local gen = tonumber(m.gen)

				if gen then made[s].gen = math.max(made[s].gen or gen, gen) end

				for name, v in pairs(istable(m.parts) and m.parts or {}) do
					if isnumber(v) then made[s].parts[name] = math.max(made[s].parts[name] or v, v) end
				end
			end
		end
	end

	return list, maps, made
end

-- the boot check on the real server. opt overrides an input by name (tests); opt.yield for the hash
function NS.Verify(opt)
	opt = opt or {}
	local map = opt.map or game.GetMap()
	local path = "maps/" .. map .. ".nav"
	local inp = {map = map, enabled = NavMeshNG.Cvar("navmeshng_navgen_shipped") ~= 0}

	inp.nav = opt.nav ~= nil and opt.nav or file.Read(path, "MOD")
	inp.gameNav = opt.gameNav ~= nil and opt.gameNav or file.Read(path, "GAME")

	if opt.entry ~= nil then
		inp.entry = opt.entry or nil
	else
		inp.entry = NS.ManifestEntry(map, {text = opt.manifestText})
	end

	inp.saved, inp.savedMaps, inp.savedMade = opt.saved, opt.savedMaps, opt.savedMade

	if not inp.saved then inp.saved, inp.savedMaps, inp.savedMade = NS.SavedHashes(map) end

	inp.oldest = NavMeshNG.NavPrep and NavMeshNG.NavPrep.GEN_OLDEST
	inp.liveAreas = opt.liveAreas or navmesh.GetNavAreaCount()

	if opt.mapHash ~= nil then
		inp.mapHash = opt.mapHash or nil
	else
		inp.mapHash = NS.MapHash({map = map, yield = opt.yield})
	end

	local r = NS.Judge(inp)

	-- NAVGMA1: the GMA files of the mounted addons say which addon ships maps/<map>.nav and whether the live mesh looks like it (navmeshng_navgen_gma_scan, the head of each GMA only)
	local NG = NavMeshNG.NavGma

	if NG and NavMeshNG.Cvar("navmeshng_navgen_gma_scan") ~= 0 then
		local scan = opt.scan or NG.Scan(map, {yield = opt.yield})
		local live = {areas = inp.liveAreas, modSha = r.sha256, modSize = r.size, saved = inp.saved}

		if r.sha256 and NavMeshNG.NavRead and NavMeshNG.NavRead.Header then
			local h = NavMeshNG.NavRead.Header(inp.nav)
			live.modAreas = h and h.areas
		end

		r.gma = NG.Judge(scan, live)

		if r.gma.verdict ~= "none_shipped" then r.reason = r.reason .. "; " .. r.gma.reason end
	end

	return r
end

return NS
