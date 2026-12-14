-- NAVSNAP1 measurement (lua/navmeshng/sv_navsnap.lua), run on a benchmark srcds, on a freshly loaded map:
--   lua_job path=<worktree>\tools\navmesh\navsnap_job.lua clock=game timeout_s=600 args={size=true}
-- 1. the cost of the map hash (cold: the first read of the file; warm: the file is in the system cache), the size of the BSP and the bytes the hash really reads;
-- 2. the boot check (NavMeshNG.NavSnap.Verify) on the real map: with the engine's own file it must answer `foreign`;
-- 3. args.size = true: the size of the .nav our generator would ship for this map. The map's mesh is generated (`navmeshng_nav_prepare generate replace`), then the bytes of a version 16 .nav file are
--    BUILT HERE from the mesh in memory with the layout of lua/navmeshng/sv_navread.lua (the same the engine writes: a Lua-made mesh has no encounter path and no visibility list), parsed back
--    with NavMeshNG.NavRead.Parse (same area, link, spot and ladder counts) and compressed with util.Compress (LZMA, what a GMA gets on the Workshop). NOTHING IS WRITTEN: navmesh.Save() would write
--    garrysmod/maps, which is forbidden; to check the builder against a real file, the layout is applied to the .nav the server already has for the map (parsed, rebuilt, sizes compared).
-- The mesh in memory is the generated one at the end: load the map again afterwards (map_load).
local A = (job and job.args) or {}
local NS = NavMeshNG.NavSnap
local NP = NavMeshNG.NavPrep
local NR = NavMeshNG.NavRead
local map = game.GetMap()
local out = {map = map, gen = NP and NP.GEN_VERSION}

-- 1. the hash
local bsp = "maps/" .. map .. ".bsp"
out.bspBytes = file.Size(bsp, "GAME")

do
	local f = file.Open(bsp, "rb", "GAME")
	local bytes = 0

	if f then
		f:Seek(0)
		local head = f:Read(8 + 64 * 16 + 4)
		f:Close()

		for _, n in ipairs(NS.GEOMETRY) do
			local o = 8 + n * 16 + 1
			local a, b, c, d = string.byte(head, o + 4, o + 7)
			bytes = bytes + a + b * 256 + c * 65536 + d * 16777216
		end
	end

	out.hashedBytes = bytes
end

local t0 = SysTime()
local hash, why = NS.MapHash({fresh = true})
out.hashFirstMs = math.Round((SysTime() - t0) * 1000, 1)
out.hash = hash and hash:sub(1, 16) or why
local runs = {}

for i = 1, 5 do
	t0 = SysTime()
	NS.MapHash({fresh = true})
	runs[i] = (SysTime() - t0) * 1000
end

table.sort(runs)
out.hashMedianMs = math.Round(runs[3], 1)
out.hashMaxMs = math.Round(runs[5], 1)

-- the same, spread over frames (yield each MB): the frames it takes and the longest one
do
	local frames, longest, last = 0, 0, SysTime()
	NS.MapHash({fresh = true, yield = function()
		local now = SysTime()
		longest = math.max(longest, now - last)
		frames = frames + 1
		job:yield()
		last = SysTime()
	end})
	out.hashSlicedYields = frames
	out.hashSlicedLongestChunkMs = math.Round(longest * 1000, 1)
end

-- the worst case: every byte of the file read and hashed in 1 MB chunks (what the hash would cost if the whole BSP were geometry): the cost per MB, to scale to a 200 MB file
do
	local f = file.Open(bsp, "rb", "GAME")

	if f then
		local t1, n = SysTime(), 0

		while n < out.bspBytes do
			local s = f:Read(math.min(NS.CHUNK, out.bspBytes - n))

			if not s or #s == 0 then break end

			util.SHA256(s)
			n = n + #s
		end

		f:Close()
		out.wholeFileHashMs = math.Round((SysTime() - t1) * 1000, 1)
		out.wholeFileMsPerMB = math.Round((SysTime() - t1) * 1000 / (n / 1048576), 2)
	end
end

-- 2. the boot check on the engine's own file
local v = NS.Verify()
out.verify = {verdict = v.verdict, action = v.action, reason = v.reason, navBytes = v.size, sha256 = v.sha256 and v.sha256:sub(1, 16)}

if not A.size then return out end

-- 3. the .nav bytes of a mesh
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

-- mesh = {places = {names}, areas = {{id, attr, nw, se, neZ, swZ, out = {ids}, spots = {{x, y, z, flags}}, place = index, ladders = {ids}, visible = n}}, ladders = {{id, width, top, bottom, length, dir, slots}}}
local function navBytes(mesh)
	local places = mesh.places
	local parts = {u32(0xFEEDFACE), u32(16), u32(0), u32(mesh.bspSize or 0), u8(1), u16(#places)}

	for _, p in ipairs(places) do parts[#parts + 1] = u16(#p + 1) .. p .. "\0" end

	parts[#parts + 1] = u8(0)
	parts[#parts + 1] = u32(#mesh.areas)

	for i, a in ipairs(mesh.areas) do
		local p = {u32(a.id), u32(a.attr), f32(a.nw[1]), f32(a.nw[2]), f32(a.nw[3]), f32(a.se[1]), f32(a.se[2]), f32(a.se[3]), f32(a.neZ), f32(a.swZ), u32(#a.out)}

		for _, id in ipairs(a.out) do p[#p + 1] = u32(id) end

		p[#p + 1] = u32(0) .. u32(0) .. u32(0)
		p[#p + 1] = u8(#a.spots)

		for k, s in ipairs(a.spots) do p[#p + 1] = u32(k) .. f32(s[1]) .. f32(s[2]) .. f32(s[3]) .. u8(s[4]) end

		p[#p + 1] = u32(0) -- encounter paths: none on a Lua-made mesh
		p[#p + 1] = u16(a.place or 0)
		p[#p + 1] = u32(#a.ladders)

		for _, id in ipairs(a.ladders) do p[#p + 1] = u32(id) end

		p[#p + 1] = u32(0) .. f32(0) .. f32(0) -- the other ladder list, earliest occupy times
		p[#p + 1] = f32(1) .. f32(1) .. f32(1) .. f32(1) -- light
		p[#p + 1] = u32(a.visible or 0) .. string.rep("\0\0\0\0\0", a.visible or 0) .. u32(0)
		parts[#parts + 1] = table.concat(p)

		if i % 2000 == 0 then job:step() end
	end

	parts[#parts + 1] = u32(#mesh.ladders)

	for _, l in ipairs(mesh.ladders) do
		parts[#parts + 1] = u32(l.id) .. f32(l.width) .. f32(l.top[1]) .. f32(l.top[2]) .. f32(l.top[3]) .. f32(l.bottom[1]) .. f32(l.bottom[2]) .. f32(l.bottom[3]) .. f32(l.length) .. u32(l.dir)

		for _, s in ipairs(l.slots) do parts[#parts + 1] = u32(s) end
	end

	return table.concat(parts)
end

local function liveMesh()
	local mesh = {places = {}, areas = {}, ladders = {}}
	local placeIdx, ladderSeen = {}, {}

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
		local r = {id = a:GetID(), attr = a:GetAttributes() or 0, nw = {nw.x, nw.y, nw.z}, se = {se.x, se.y, se.z}, neZ = ne.z, swZ = sw.z, out = {}, spots = {}, ladders = {}}

		for _, nb in ipairs(a:GetAdjacentAreas()) do r.out[#r.out + 1] = nb:GetID() end

		local byPos = {}

		for _, f in ipairs({1, 2, 4, 8}) do
			for _, p in ipairs(a:GetHidingSpots(f) or {}) do
				local key = p.x .. "," .. p.y .. "," .. p.z
				local s = byPos[key]

				if not s then
					s = {p.x, p.y, p.z, 0}
					byPos[key] = s
					r.spots[#r.spots + 1] = s
				end

				s[4] = bit.bor(s[4], f)
			end
		end

		local place = a:GetPlace() or ""

		if place ~= "" then
			if not placeIdx[place] then
				mesh.places[#mesh.places + 1] = place
				placeIdx[place] = #mesh.places
			end

			r.place = placeIdx[place]
		end

		for _, l in ipairs(a:GetLadders() or {}) do
			r.ladders[#r.ladders + 1] = l:GetID()

			if not ladderSeen[l:GetID()] then
				ladderSeen[l:GetID()] = true
				local top, bottom, n = l:GetTop(), l:GetBottom(), l:GetNormal()
				local dir = math.abs(n.x) > math.abs(n.y) and (n.x > 0 and 1 or 3) or (n.y > 0 and 2 or 0)
				local slots = {}

				for k, getter in ipairs({"GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea", "GetBottomArea"}) do
					local o = l[getter](l)
					slots[k] = IsValid(o) and o:GetID() or 0
				end

				mesh.ladders[#mesh.ladders + 1] = {id = l:GetID(), width = l:GetWidth(), top = {top.x, top.y, top.z}, bottom = {bottom.x, bottom.y, bottom.z}, length = top:Distance(bottom), dir = dir, slots = slots}
			end
		end

		mesh.areas[i] = r

		if i % 2000 == 0 then job:step() end
	end

	return mesh
end

local function measure(bytes)
	local lz = util.Compress(bytes)

	return {bytes = #bytes, lzmaBytes = #lz, ratio = math.Round(#lz / #bytes, 3)}
end

-- the builder checked against the real file of the server (parsed, then rebuilt with the same layout; the real file also holds what the engine computed: visibility, encounters)
do
	local real = file.Read("maps/" .. map .. ".nav", "MOD")

	if real then
		local mesh = NR.Parse(real)

		if mesh then
			local rebuilt = {places = mesh.places, areas = {}, ladders = mesh.ladders, bspSize = mesh.bspSize}

			for i, a in ipairs(mesh.areas) do
				rebuilt.areas[i] = {id = a.id, attr = a.attr, nw = a.nw, se = a.se, neZ = a.neZ, swZ = a.swZ, out = a.out, spots = a.spots, place = a.place, ladders = a.ladders}
			end

			local b = navBytes(rebuilt)
			local counts = NR.Counts(mesh)
			out.calibration = {realFileBytes = #real, areas = counts.areas, links = counts.links, spots = counts.spots, rebuiltWithoutVisibilityBytes = #b, note = "the real file minus what the engine computed (visibility lists, encounter paths) is what the builder makes"}
		end
	end
end

-- generate OUR mesh, build its .nav bytes
local g0 = job:game_elapsed()
game.ConsoleCommand("navmeshng_nav_prepare generate replace\n")
job:sleep_game(1)

while NP.Busy() do job:yield() end

local HD = NavMeshNG.Require("NavHiding")

while HD and HD.Busy() do job:yield() end

out.generateGameSeconds = math.Round(job:game_elapsed() - g0, 1)
local live = liveMesh()
local bytes = navBytes(live)
local parsed, perr = NR.Parse(bytes)

out.navFile = measure(bytes)
out.navFile.areas = #live.areas
out.navFile.parsedBack = parsed and NR.Counts(parsed) or perr

local links, spots = 0, 0

for _, a in ipairs(live.areas) do
	links = links + #a.out
	spots = spots + #a.spots
end

out.navFile.links, out.navFile.spots, out.navFile.ladders = links, spots, #live.ladders
out.navFile.bytesPerArea = math.Round(#bytes / #live.areas, 1)
out.navFile.lzmaBytesPerArea = math.Round(out.navFile.lzmaBytes / #live.areas, 1)

-- without the hiding spots (the engine computes them again? no: a Lua mesh keeps them only in memory; the file may leave them out): what they cost
local noSpots = {places = live.places, areas = {}, ladders = live.ladders}

for i, a in ipairs(live.areas) do
	noSpots.areas[i] = {id = a.id, attr = a.attr, nw = a.nw, se = a.se, neZ = a.neZ, swZ = a.swZ, out = a.out, spots = {}, place = a.place, ladders = a.ladders}
end

out.navFileWithoutSpots = measure(navBytes(noSpots))

return out
