-- Reads a navigation mesh file (.nav, version 10 to 16: the format the engine writes, Garry's Mod's is 16) from a string, and rebuilds it in memory.
--
-- NAVSAVE-1 ("Ce qui survit a Save/Load"): Lua cannot write into garrysmod/maps, only navmesh.Save can, and the engine
-- loads maps/<map>.nav from the game folder BEFORE any addon's copy (measured 2026-12-22 for a folder addon, a Workshop .gma and a .gma mounted with game.MountGMA: each is ignored by navmesh.Load() once
-- a file sits in the game folder). So the only way a backup of a .nav can become the live mesh again, from Lua, is to read the file ourselves and rebuild
-- the areas with navmesh.CreateNavArea (navmeshng_nav_restore): that is what this file does. The layout was checked by parsing gm_construct.nav (7.2 MB, 2271
-- areas) and a file written by navmesh.Save(): both end exactly at the last byte.
--
--   NR.Parse(data) -> mesh | nil, reason     {version, subVersion, bspSize, analyzed, places = {name...}, areas = {...}, ladders = {...}}
--       an area: {id, attr, nw = {x,y,z}, se = {x,y,z}, neZ, swZ, out = {ids it leads to}, side = {the side of each: 0 -y, 1 +x, 2 +y, 3 -x}, spots = {{x,y,z,flags}...}, place (id, 0 = none), ladders = {ids}}
--       a ladder: {id, width, top = {x,y,z}, bottom = {x,y,z}, length, dir, slots = {topForward, topLeft, topRight, topBehind, bottom}}
--   NR.Rebuild(mesh, opt) -> {areas, links, ladders, spots, failed, unlinked}  navmesh.Reset() first; each link on its side (NG.Reconnect); `unlinked` = links the engine did not make; visibility, encounter paths are not in the
--                                                                  file's data we can set (see NR.LOST). The blocked marks are asked of the engine at the end (console command nav_update_blocked, one frame
--                                                                  later; opt.keepBlocked = true: not asked)
--   NR.Counts(mesh) -> {areas, links, ladders, spots}
--   NR.Attributes(data, yield) -> {[area id] = attributes} | nil, reason     no area is kept; yield() every 64 areas
--   NR.Header(data) -> {version, subVersion, bspSize, analyzed, places, areas (the count)} | nil, reason     NAVGMA1: the header only, no area is parsed
--
-- Not read back into the mesh (the Lua API cannot set them): the visibility data of version 16, the encounter paths (older versions), the light
-- intensities and the earliest occupy times. A restored mesh therefore walks the same but is not the same BYTES as the original: tools/restore_nav.py
-- copies the backup back byte for byte.

NavMeshNG = NavMeshNG or {}

local NR = {}
NavMeshNG.NavRead = NR

NR.MIN_VERSION, NR.MAX_VERSION = 10, 16
NR.LOST = "visibility data, encounter paths, light intensities, earliest occupy times"

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Little-endian reader over a string.

local byte = string.byte

local function reader(data)
	local r = {pos = 1, n = #data}

	local function need(k)
		if r.pos + k - 1 > r.n then
			error("truncated at byte " .. r.pos, 0)
		end
	end

	function r.u8()
		need(1)
		local v = byte(data, r.pos)
		r.pos = r.pos + 1

		return v
	end

	function r.u16()
		need(2)
		local a, b = byte(data, r.pos, r.pos + 1)
		r.pos = r.pos + 2

		return a + b * 256
	end

	function r.u32()
		need(4)
		local a, b, c, d = byte(data, r.pos, r.pos + 3)
		r.pos = r.pos + 4

		return a + b * 256 + c * 65536 + d * 16777216
	end

	-- IEEE 754 single
	function r.f32()
		need(4)
		local b1, b2, b3, b4 = byte(data, r.pos, r.pos + 3)
		r.pos = r.pos + 4
		local sign = b4 >= 128 and -1 or 1
		local exp = (b4 % 128) * 2 + math.floor(b3 / 128)
		local man = (b3 % 128) * 65536 + b2 * 256 + b1

		if exp == 0 then
			return sign * man * 2 ^ -149
		elseif exp == 255 then
			return man == 0 and sign * math.huge or 0
		end

		return sign * (1 + man / 8388608) * 2 ^ (exp - 127)
	end

	function r.skip(k)
		need(k)
		r.pos = r.pos + k
	end

	function r.str(k)
		need(k)
		local s = string.sub(data, r.pos, r.pos + k - 1)
		r.pos = r.pos + k

		return s
	end

	return r
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Parsing.

local function parseHeader(r)
	if r.u32() ~= 0xFEEDFACE then
		error("not a navigation mesh file", 0)
	end

	local h = {version = r.u32(), subVersion = 0, analyzed = false, places = {}}

	if h.version < NR.MIN_VERSION or h.version > NR.MAX_VERSION then
		error("navigation mesh file version " .. h.version .. " (this reader knows " .. NR.MIN_VERSION .. " to " .. NR.MAX_VERSION .. ")", 0)
	end

	h.subVersion = r.u32()
	h.bspSize = r.u32()
	h.analyzed = h.version >= 14 and r.u8() ~= 0

	for i = 1, r.u16() do
		local s = r.str(r.u16())
		h.places[i] = (string.gsub(s, "%z+$", ""))
	end

	if h.version > 11 then
		r.u8() -- "has unnamed areas"
	end

	return h
end

local function parseArea(r, version)
	local a = {id = r.u32()}
	a.attr = version >= 13 and r.u32() or r.u16()
	a.nw = {r.f32(), r.f32(), r.f32()}
	a.se = {r.f32(), r.f32(), r.f32()}
	a.neZ, a.swZ = r.f32(), r.f32()
	a.out, a.side = {}, {}

	for d = 0, 3 do
		for _ = 1, r.u32() do
			a.out[#a.out + 1], a.side[#a.side + 1] = r.u32(), d
		end
	end

	a.spots = {}

	for _ = 1, r.u8() do
		r.u32() -- the spot's own id
		a.spots[#a.spots + 1] = {r.f32(), r.f32(), r.f32(), r.u8()}
	end

	if version < 15 then
		r.skip(14 * r.u8()) -- approach areas
	end

	for _ = 1, r.u32() do -- encounter paths
		r.skip(10)
		r.skip(5 * r.u8())
	end

	a.place = r.u16()
	a.ladders = {}

	for _ = 0, 1 do
		for _ = 1, r.u32() do
			a.ladders[#a.ladders + 1] = r.u32()
		end
	end

	r.skip(8) -- earliest occupy times
	if version >= 11 then
		r.skip(16) -- light intensity, 4 corners
	end

	if version >= 16 then
		r.skip(5 * r.u32()) -- visible areas: id + attributes
		r.skip(4) -- the area whose visibility this one inherits
	end

	return a
end

local function parseLadder(r)
	local l = {id = r.u32(), width = r.f32()}
	l.top = {r.f32(), r.f32(), r.f32()}
	l.bottom = {r.f32(), r.f32(), r.f32()}
	l.length = r.f32()
	l.dir = r.u32()
	l.slots = {r.u32(), r.u32(), r.u32(), r.u32(), r.u32()} -- top forward, left, right, behind, bottom

	return l
end

function NR.Parse(data)
	if type(data) ~= "string" or #data < 16 then
		return nil, "empty or too short to be a navigation mesh file"
	end

	local ok, res = pcall(function()
		local r = reader(data)
		local mesh = parseHeader(r)
		mesh.areas, mesh.ladders = {}, {}

		for i = 1, r.u32() do
			mesh.areas[i] = parseArea(r, mesh.version)
		end

		for i = 1, r.u32() do
			mesh.ladders[i] = parseLadder(r)
		end

		if r.pos <= r.n then
			error("the file goes on after the last ladder (" .. (r.n - r.pos + 1) .. " bytes): a layout this reader does not know", 0)
		end

		return mesh
	end)

	if not ok then
		return nil, tostring(res)
	end

	return res
end

-- NAVGMA1: the header and the area count of a .nav, without reading the areas (a 6.6 MB mesh of 13 600 areas costs a few microseconds, not a full parse).
-- Returns {version, subVersion, bspSize, analyzed, places, areas = the area count} | nil, reason
function NR.Header(data)
	if type(data) ~= "string" or #data < 16 then
		return nil, "empty or too short to be a navigation mesh file"
	end

	local ok, res = pcall(function()
		local r = reader(data)
		local h = parseHeader(r)
		h.areas = r.u32()

		return h
	end)

	if not ok then
		return nil, tostring(res)
	end

	return res
end

function NR.Attributes(data, yield)
	local out = {}

	local ok, why = pcall(function()
		local r = reader(data)
		local version = parseHeader(r).version

		for i = 1, r.u32() do
			local a = parseArea(r, version)
			out[a.id] = a.attr

			if yield and i % 64 == 0 then yield() end
		end
	end)

	if not ok then return nil, tostring(why) end

	return out
end

function NR.Counts(mesh)
	local c = {areas = #mesh.areas, ladders = #mesh.ladders, links = 0, spots = 0}

	for _, a in ipairs(mesh.areas) do
		c.links = c.links + #a.out
		c.spots = c.spots + #a.spots
	end

	return c
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Rebuilding (the engine). Normal of a ladder from its direction (the engine's NavDirType: north 0 = -y, east 1 = +x, south 2 = +y, west 3 = -x).

local DIR_NORMAL = {[0] = {0, -1, 0}, {1, 0, 0}, {0, 1, 0}, {-1, 0, 0}}

local function vec(t)
	return Vector(t[1], t[2], t[3])
end

-- opt.yield: called every few hundred areas (a job passes job.step); opt.noLadders; opt.waitFrame + opt.fitGrid: the old mesh goes and the engine's grid is sized as in NG.ClearMesh (sv_navgen.lua)
function NR.Rebuild(mesh, opt)
	opt = opt or {}
	local NG = NavMeshNG.Require("NavGen")

	if opt.waitFrame then
		local add = NG.NewExtent()

		for _, r in ipairs(mesh.areas) do
			add(r.nw[1], r.nw[2])
			add(r.se[1], r.se[2])
		end

		NG.ClearMesh({waitFrame = opt.waitFrame, fitGrid = opt.fitGrid, extent = add()})
	else
		navmesh.Reset()
	end

	NavMeshNG.Bridge.Changed("navread rebuild") -- roomkey1 (B9): this path reset no cache at all before
	local res = {areas = 0, links = 0, ladders = 0, spots = 0, failed = 0, unlinked = 0}
	local byId, box = {}, {}

	for i, r in ipairs(mesh.areas) do
		local a = navmesh.CreateNavArea(vec(r.nw), vec(r.se))

		if a then
			a:SetCorner(0, vec(r.nw))
			a:SetCorner(2, vec(r.se))
			a:SetCorner(1, Vector(r.se[1], r.nw[2], r.neZ))
			a:SetCorner(3, Vector(r.nw[1], r.se[2], r.swZ))

			if r.attr ~= 0 then
				a:SetAttributes(r.attr)
			end

			if r.place ~= 0 and mesh.places[r.place] then
				a:SetPlace(mesh.places[r.place])
			end

			for _, s in ipairs(r.spots) do
				a:AddHidingSpot(Vector(s[1], s[2], s[3]), s[4])
				res.spots = res.spots + 1
			end

			byId[r.id] = a
			box[r.id] = {r.nw[1], r.nw[2], r.se[1], r.se[2], r.nw[3], r.neZ, r.se[3], r.swZ}
			res.areas = res.areas + 1
		else
			res.failed = res.failed + 1
		end

		if opt.yield and i % 300 == 0 then
			opt.yield()
		end
	end

	for i, r in ipairs(mesh.areas) do
		local a = byId[r.id]

		if a then
			for k, id in ipairs(r.out) do
				if byId[id] then
					NG.Reconnect(a, byId[id], r.side and r.side[k], box[r.id], box[id])

					-- a link the engine refuses is counted, not hidden (ConnectTo alone refused those between areas that only touch at a corner, gm_construct: 2 of 11 446)
					if a:IsConnected(byId[id]) then
						res.links = res.links + 1
					else
						res.unlinked = res.unlinked + 1
					end
				end
			end
		end

		if opt.yield and i % 300 == 0 then
			opt.yield()
		end
	end

	local ladderById = {}

	for _, l in ipairs(mesh.ladders) do
		local n = DIR_NORMAL[l.dir] or DIR_NORMAL[0]
		local lad = NavMeshNG.Require("NavLadder").Create(vec(l.top), vec(l.bottom), l.width, Vector(n[1], n[2], n[3]))

		if lad then
			ladderById[l.id] = lad
			res.ladders = res.ladders + 1
			local setters = {"SetTopForwardArea", "SetTopLeftArea", "SetTopRightArea", "SetTopBehindArea", "SetBottomArea"}

			for k, setter in ipairs(setters) do
				local area = byId[l.slots[k]]

				if area then lad[setter](lad, area) end -- not lad:ConnectTo(area): the engine then chooses the slot itself, by the side the area is on
			end
		end
	end

	for _, r in ipairs(mesh.areas) do
		local a = byId[r.id]

		for _, id in ipairs(r.ladders) do
			if a and ladderById[id] then
				a:ConnectTo(ladderById[id])
			end
		end
	end

	-- BLOCKED-1: the blocked marks of the engine (areas whose centre is in solid: gm_construct has 10) are run-time state, not in the file; a mesh built here starts with none,
	-- the paths then cross them. The console command is the engine's own test of every area, it runs one frame later (a caller that measures waits job:frames(3)).
	if not opt.keepBlocked then
		local NBK = NavMeshNG.Require("NavBlocked")

		if NBK then NBK.Ask("restore") else RunConsoleCommand("nav_update_blocked") end -- NM-13: sliced above 10 000 areas
	end

	return res
end
