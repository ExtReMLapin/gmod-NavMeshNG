-- LOOKING INSIDE THE GMA FILES OF THE MOUNTED ADDONS FOR maps/<map>.nav (NAVGMA1, 2026-12-13).
--
-- The question (owner, 2026-12-13): the engine loads maps/<map>.nav through the MOD search path, and a GMA mounted from Lua (game.MountGMA) is not seen by that loader (measured, NAVNAVPRIO1).
-- What a REAL Workshop addon does is not known. So: read the file table of every mounted addon, from Lua, and see (1) whether an addon ships maps/<map>.nav, which one, how big, how many areas,
-- (2) whether the mesh that is live looks like that file. Plain words: a GMA is the archive file of an addon (a header, then a table of the files inside with their sizes, then the bytes of the files).
--
--   NG.ParseTable(reader) -> {version, name, author, description, dataStart, files = {{name, size, crc, offset, number}...}} | nil, why
--                           PURE over a reader seam, never raises. `offset` is where the bytes of the file start, counted from `dataStart` (the end of the table).
--   NG.MemoryReader(string) / NG.FileReader(file handle)   the two readers of the seam: readByte, readLong (signed 32 bit), readBytes(n), skip(n), seek(pos), tell(), size()
--   NG.BuildFake(files, opt) -> string               a GMA in memory for the tests: files = {{name, data}...}; opt {version (1..3), name, description, author, required = {names}}
--   NG.Scan(map, opt) -> {map, scanned, hits = {...}, errors = {...}, seconds}   the mounted addons (engine.GetAddons) that ship maps/<map>.nav, cached per map (NG.Reset clears)
--                           a hit: {title, wsid, file, ours, size, offset, sha256, areas, bspSize, why (when the file could not be judged), bytes (OUR addon's nav only)}
--                           opt.addons (a list instead of engine.GetAddons), opt.open(path) -> reader | nil, opt.fresh (skip the cache), opt.yield() between two addons
--   NG.Judge(scan, live) -> {verdict, reason, addon, mapAddon, ourHit, ours, hits}   PURE: what the engine loaded, from the scan and the live facts
--
-- THE FORMAT (Facepunch/gmad include/AddonFormat.h and AddonReader.h, read 2026-12-13): "GMAD", version (1 byte, 1 to 3), steamid (8), timestamp (8), the required-content strings (version 2 and up:
-- zero-ended strings, the list ends with an empty one), name, description, author (zero-ended), addon version (int32); then the table: {file number (uint32, 0 ends the table), name (zero-ended), size (int64),
-- CRC (uint32)} per file; then the bytes of the files in table order; then the CRC of the whole file. The owner's parser (ExtReMLapin/BadCoderz sh_gmaparser.lua) skips 22 bytes, three strings, 4 bytes:
-- the same, for a file whose required-content list is empty.
--
-- Hostile or damaged files: every string, the number of required strings, of files and the bytes of the table are bounded (NG.MAX_*), the sizes must fit in the file, a cut file gives nil and a reason.
-- Only the head of the file is read (blocks of NG.BLOCK bytes), then the one nav that is wanted: a 200 MB GMA costs a few blocks.
-- No hook, no timer, nothing written. The mesh is never touched.

NavMeshNG = NavMeshNG or {}

local NG = NavMeshNG.NavGma or {}
NavMeshNG.NavGma = NG

NavMeshNG.AddCvar("navmeshng_navgen_gma_scan", "1", "NAVGMA1: 1 (default) = at the boot check the addon reads the file table of every mounted addon's GMA (the head of the file only, never the whole archive), finds the ones that ship maps/<map>.nav (which addon, how big, how many areas) and says in the check's console line whether the mesh that is loaded looks like that file (the equal area count is strong evidence, not a proof). 0 = the GMA files are not opened and the check is the same as before")

NG.BLOCK = 65536 -- bytes read at a time from the head of a GMA
NG.MAX_FILES = 250000 -- files in one GMA (the biggest content packs hold tens of thousands)
NG.MAX_NAME = 1024 -- bytes of a file name
NG.MAX_STRING = 65536 -- bytes of the addon's name, description, author and of a required-content string
NG.MAX_REQUIRED = 64 -- required-content strings
NG.MAX_TABLE_BYTES = 33554432 -- bytes of the header and the file table together (32 MB)
NG.MAX_NAV = 67108864 -- bytes of a nav read from an addon (the biggest shipped mesh is 6.6 MB)
NG.MAX_ENTRY = 1099511627776 -- 2^40: a size field above this is not a size
NG.OURS = "lua/autorun/navmeshng_init.lua" -- the entry that says an addon is ours (the autorun of this addon)

local byte, sub, find, lower, gsub = string.byte, string.sub, string.find, string.lower, string.gsub

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The readers of the seam

function NG.MemoryReader(s)
	local r, pos = {}, 0

	function r.size() return #s end
	function r.tell() return pos end
	function r.seek(p) pos = p end

	function r.readBytes(n)
		if n < 0 or pos + n > #s then return nil end

		local out = sub(s, pos + 1, pos + n)
		pos = pos + n

		return out
	end

	function r.readByte()
		local b = byte(s, pos + 1)

		if b then pos = pos + 1 end

		return b
	end

	function r.readLong()
		local a, b, c, d = byte(s, pos + 1, pos + 4)

		if not d then return nil end

		pos = pos + 4
		local v = a + b * 256 + c * 65536 + d * 16777216

		return v >= 2147483648 and v - 4294967296 or v
	end

	function r.skip(n)
		if pos + n > #s then return false end

		pos = pos + n

		return true
	end

	return r
end

-- a file handle of file.Open ("rb"): reads past the end are refused here (the engine answers 0 or an empty string instead of failing)
function NG.FileReader(f)
	local r, size = {}, f:Size()

	function r.size() return size end
	function r.tell() return f:Tell() end
	function r.seek(p) f:Seek(p) end

	function r.readBytes(n)
		if n < 0 or f:Tell() + n > size then return nil end

		local s = f:Read(n)

		if not s or #s ~= n then return nil end

		return s
	end

	function r.readByte()
		if f:Tell() + 1 > size then return nil end

		return f:ReadByte()
	end

	function r.readLong()
		if f:Tell() + 4 > size then return nil end

		return f:ReadLong()
	end

	function r.skip(n)
		if f:Tell() + n > size then return false end

		f:Skip(n)

		return true
	end

	return r
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- A cursor over a reader that reads blocks and serves bytes, numbers and zero-ended strings from the block (a table of 30 000 files is a few block reads, not 3 million calls)

local function cursor(rd)
	local c = {pos = 0, buf = "", base = 0, size = rd.size and rd.size() or nil}

	-- at least n bytes from c.pos in the buffer
	function c.need(n)
		local rel = c.pos - c.base

		if #c.buf - rel >= n then return true end

		local want = math.max(n, NG.BLOCK)

		if c.size then want = math.min(want, c.size - c.pos) end

		if want < n then return false end

		rd.seek(c.pos)
		local s = rd.readBytes(want)

		if not s or #s < n then return false end

		c.buf, c.base = s, c.pos

		return true
	end

	function c.skip(n)
		if not c.need(n) then return false end

		c.pos = c.pos + n

		return true
	end

	function c.byte()
		if not c.need(1) then return nil end

		local b = byte(c.buf, c.pos - c.base + 1)
		c.pos = c.pos + 1

		return b
	end

	-- unsigned 32 bit
	function c.u32()
		if not c.need(4) then return nil end

		local a, b, cc, d = byte(c.buf, c.pos - c.base + 1, c.pos - c.base + 4)
		c.pos = c.pos + 4

		return a + b * 256 + cc * 65536 + d * 16777216
	end

	-- a zero-ended string of at most `max` bytes: s | nil, "long" | nil, "cut"
	function c.string(max)
		while true do
			local rel = c.pos - c.base
			local z = find(c.buf, "\0", rel + 1, true)

			if z then
				local len = z - rel - 1

				if len > max then return nil, "long" end

				local s = sub(c.buf, rel + 1, z - 1)
				c.pos = c.pos + len + 1

				return s
			end

			local have = #c.buf - rel

			if have > max then return nil, "long" end

			if not c.need(have + 1) then return nil, "cut" end
		end
	end

	return c
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The table

local function parse(rd)
	local c = cursor(rd)

	if not c.need(5) or sub(c.buf, 1, 4) ~= "GMAD" then return nil, "not a GMA file (no GMAD magic)" end

	c.pos = 4
	local version = c.byte()

	if version < 1 or version > 3 then return nil, "unsupported GMA version " .. version end

	if not c.skip(16) then return nil, "the file is cut inside its header" end -- steamid and timestamp

	local t = {version = version, files = {}}

	if version > 1 then
		local n = 0

		while true do
			local s, e = c.string(NG.MAX_STRING)

			if not s then return nil, e == "cut" and "the file is cut inside its required-content list" or "a required-content string is too long" end

			if s == "" then break end

			n = n + 1

			if n > NG.MAX_REQUIRED then return nil, "too many required-content strings (more than " .. NG.MAX_REQUIRED .. ")" end
		end
	end

	for _, k in ipairs({"name", "description", "author"}) do
		local s, e = c.string(NG.MAX_STRING)

		if not s then return nil, e == "cut" and "the file is cut inside its header" or "the addon's " .. k .. " is too long" end

		t[k] = s
	end

	if not c.skip(4) then return nil, "the file is cut inside its header" end -- the addon version

	local files, total = t.files, 0

	while true do
		local number = c.u32()

		if not number then return nil, "the file is cut inside its file table" end

		if number == 0 then break end

		if #files >= NG.MAX_FILES then return nil, "too many files (more than " .. NG.MAX_FILES .. ")" end

		if c.pos > NG.MAX_TABLE_BYTES then return nil, "the file table is bigger than " .. NG.MAX_TABLE_BYTES .. " bytes" end

		local name, e = c.string(NG.MAX_NAME)

		if not name then return nil, e == "cut" and "the file is cut inside a file name" or "a file name is longer than " .. NG.MAX_NAME .. " bytes" end

		local lo, hi, crc = c.u32(), c.u32(), c.u32()

		if not crc then return nil, "the file is cut inside the file table" end

		if hi >= 2147483648 or lo + hi * 4294967296 >= NG.MAX_ENTRY then return nil, "the size field of " .. name .. " is not a size" end

		local size = lo + hi * 4294967296

		if c.size and total + size > c.size then return nil, "the file is cut: the table says more bytes of contents than the file holds" end

		files[#files + 1] = {name = name, size = size, crc = crc, offset = total, number = number}
		total = total + size
	end

	t.dataStart = c.pos

	if c.size and t.dataStart + total > c.size then return nil, "the file is cut: its contents end " .. (t.dataStart + total - c.size) .. " bytes after the end of the file" end

	return t
end

function NG.ParseTable(rd)
	local ok, t, why = pcall(parse, rd)

	if not ok then return nil, "the reader failed: " .. tostring(t) end

	return t, why
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- A GMA built in memory (the tests)

local function le32(n)
	return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end

function NG.BuildFake(files, opt)
	opt = opt or {}
	local version = opt.version or 3
	local out = {"GMAD", string.char(version), string.rep("\1", 8), string.rep("\2", 8)}

	if version > 1 then
		for _, s in ipairs(opt.required or {}) do out[#out + 1] = s .. "\0" end

		out[#out + 1] = "\0"
	end

	out[#out + 1] = (opt.name or "Fake") .. "\0" .. (opt.description or "") .. "\0" .. (opt.author or "Author") .. "\0" .. le32(1)

	for i, f in ipairs(files) do
		out[#out + 1] = le32(i) .. f.name .. "\0" .. le32(#f.data % 4294967296) .. le32(math.floor(#f.data / 4294967296)) .. le32(tonumber(util.CRC(f.data)) or 0)
	end

	out[#out + 1] = le32(0)

	for _, f in ipairs(files) do out[#out + 1] = f.data end

	out[#out + 1] = le32(0)

	return table.concat(out)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The scan

NG.cache = NG.cache or {}

function NG.Reset()
	NG.cache = {}
end

local function defaultOpen(path)
	local f = file.Open(path, "rb", "GAME")

	if not f then return nil end

	local r = NG.FileReader(f)
	r.close = function() f:Close() end

	return r
end

local function norm(name)
	return lower((gsub(name, "\\", "/")))
end

local function navHeader(bytes)
	local NR = NavMeshNG.NavRead

	if not NR then NavMeshNG.Include("navmeshng/sv_navread.lua") NR = NavMeshNG.NavRead end

	if not (NR and NR.Header) then return nil, "the nav reader is not loaded" end

	return NR.Header(bytes)
end

-- the hit of one entry of one addon: reads the nav and judges its header
local function readHit(rd, t, e, a, ours)
	local hit = {title = a.title, wsid = a.wsid, file = a.file, ours = ours, size = e.size, offset = e.offset}

	if e.size > NG.MAX_NAV then
		hit.why = "too big to be read (" .. e.size .. " bytes, the limit is " .. NG.MAX_NAV .. ")"

		return hit
	end

	rd.seek(t.dataStart + e.offset)
	local bytes = rd.readBytes(e.size)

	if not bytes then
		hit.why = "the bytes of the file could not be read (the GMA is cut)"

		return hit
	end

	hit.sha256 = util.SHA256(bytes)
	local h, why = navHeader(bytes)

	if h then
		hit.areas, hit.bspSize, hit.version = h.areas, h.bspSize, h.version
	else
		hit.why = "not a navigation mesh file: " .. tostring(why)
	end

	if ours then hit.bytes = bytes end

	return hit
end

function NG.Scan(map, opt)
	opt = opt or {}
	map = lower(tostring(map or game.GetMap()))

	if not opt.fresh and NG.cache[map] then return NG.cache[map] end

	local t0 = SysTime()
	local scan = {map = map, scanned = 0, hits = {}, errors = {}}
	local target = "maps/" .. map .. ".nav"
	local open = opt.open or defaultOpen
	local list = opt.addons or engine.GetAddons()

	for _, a in ipairs(list) do
		if a.mounted ~= false and isstring(a.file) then
			scan.scanned = scan.scanned + 1
			local rd = open(a.file)

			if not rd then
				scan.errors[#scan.errors + 1] = {title = a.title, wsid = a.wsid, file = a.file, why = "could not open " .. a.file}
			else
				local ok, err = pcall(function()
					local t, why = NG.ParseTable(rd)

					if not t then
						scan.errors[#scan.errors + 1] = {title = a.title, wsid = a.wsid, file = a.file, why = why}

						return
					end

					local entry, ours

					for _, e in ipairs(t.files) do
						local n = norm(e.name)

						if n == target and not entry then entry = e end

						if n == NG.OURS then ours = true end
					end

					if entry then scan.hits[#scan.hits + 1] = readHit(rd, t, entry, a, ours == true) end
				end)

				if not ok then scan.errors[#scan.errors + 1] = {title = a.title, wsid = a.wsid, file = a.file, why = "raised an error: " .. tostring(err)} end

				if rd.close then rd.close() end
			end

			if opt.yield then opt.yield() end
		end
	end

	scan.seconds = SysTime() - t0
	NG.cache[map] = scan

	return scan
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The judge

local function describe(hit)
	return string.format("%s (%s)", tostring(hit.title or hit.file or "an addon"), hit.ours and "this addon" or "not this addon")
end

-- scan: the result of NG.Scan (nil: nothing known). live: {areas = the live mesh's area count, modSha / modSize / modAreas = the file maps/<map>.nav read through the MOD path (nil: none), saved = SHA-256 of the meshes this addon saved}
function NG.Judge(scan, live)
	live = live or {}
	local hits = scan and scan.hits or {}
	local r = {map = scan and scan.map, hits = hits}

	for _, h in ipairs(hits) do
		if h.ours then r.ourHit = r.ourHit or h elseif not r.mapAddon then r.mapAddon = h end
	end

	r.ours = r.ourHit ~= nil

	if #hits == 0 then
		r.verdict, r.reason = "none_shipped", "no mounted addon ships a maps/" .. tostring(r.map or "<map>") .. ".nav"

		return r
	end

	local map = tostring(r.map or "<map>")

	if live.modSha then
		for _, h in ipairs(hits) do
			if h.sha256 == live.modSha then
				r.verdict, r.addon = "loaded_from_folder", h
				r.reason = "the file maps/" .. map .. ".nav in the game folders is the one that " .. describe(h) .. " ships: the engine loads it from the game folders"

				return r
			end
		end

		for _, s in ipairs(live.saved or {}) do
			if s == live.modSha then
				r.verdict, r.addon = "loaded_from_folder", r.ourHit or hits[1]
				r.reason = "the file maps/" .. map .. ".nav in the game folders is a mesh this addon saved itself: the engine loads it from the game folders"

				return r
			end
		end
	end

	local areas = live.areas or 0
	local folderIsLive = live.modSha ~= nil and live.modAreas ~= nil and live.modAreas == areas

	if areas > 0 and not folderIsLive then
		for _, h in ipairs(hits) do
			if h.areas == areas then
				r.verdict, r.addon = "loaded_from_addon", h
				r.reason = string.format("the live mesh has %d areas, as many as the maps/%s.nav that %s ships, and the game folders hold no such file: the engine most likely read it inside the addon (an equal area count is strong evidence, not a proof)", areas, map, describe(h))

				return r
			end
		end
	end

	r.verdict = "shipped_not_loaded"
	local h = r.mapAddon or hits[1]
	local first = r.ourHit or h

	if areas == 0 then
		r.reason = string.format("%s ships a maps/%s.nav and the engine has no mesh", describe(first), map)
	elseif folderIsLive then
		r.reason = string.format("%s ships a maps/%s.nav but the game folders hold another file with as many areas as the live mesh (%d): the engine read that one, not the addon's", describe(first), map, areas)
	elseif first.why and not first.areas then
		r.reason = string.format("%s ships a maps/%s.nav that cannot be compared with the live mesh (%s)", describe(first), map, first.why)
	else
		r.reason = string.format("%s ships a maps/%s.nav (%s areas) and the live mesh (%d areas) is not the one", describe(first), map, tostring(first.areas), areas)
	end

	return r
end

return NG
