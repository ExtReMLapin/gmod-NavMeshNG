-- NAVRELEASE1: the INSTALL branch of the boot flow on a real server (a shipped .nav the manifest vouches for, rebuilt in memory, then written by the existing writer): the speed of the rebuild and that
-- it is the same mesh. lua_job {path = this file, clock = "game", timeout_s = 900} on a freshly loaded map of a dedicated server in benchmark mode that mounts this worktree.
-- Nothing is written to maps/: the shipped file is built from the mesh the generator just made (the layout of sv_navread.lua, the same builder as navsnap_job.lua), and the write step is a recorder.
-- Measured: the generation (from the cache when there is one), the bytes of the .nav, the rebuild time, areas and links before and after, the plan the flow chose and the calls it made.

local NB, NP, NS, NR = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavRead
local out = {}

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

-- the live mesh as .nav bytes (areas, links, hiding spots, places; no ladder: the generator's mesh of a map without ladders, and a ladder is not what is measured here)
local function liveBytes()
	local list = navmesh.GetAllNavAreas()
	local parts = {u32(0xFEEDFACE), u32(16), u32(0), u32(0), u8(1), u16(0), u8(0), u32(#list)}

	for i, a in ipairs(list) do
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
		local p = {u32(a:GetID()), u32(a:GetAttributes() or 0), f32(nw.x), f32(nw.y), f32(nw.z), f32(se.x), f32(se.y), f32(se.z), f32(ne.z), f32(sw.z)}
		local outs = a:GetAdjacentAreas()
		p[#p + 1] = u32(#outs)

		for _, nb in ipairs(outs) do p[#p + 1] = u32(nb:GetID()) end

		p[#p + 1] = u32(0) .. u32(0) .. u32(0)
		local spots, byPos = {}, {}

		for _, f in ipairs({1, 2, 4, 8}) do
			for _, v in ipairs(a:GetHidingSpots(f) or {}) do
				local key = v.x .. "," .. v.y .. "," .. v.z

				if not byPos[key] then byPos[key] = {v.x, v.y, v.z, 0} spots[#spots + 1] = byPos[key] end

				byPos[key][4] = bit.bor(byPos[key][4], f)
			end
		end

		p[#p + 1] = u8(#spots)

		for k, s in ipairs(spots) do p[#p + 1] = u32(k) .. f32(s[1]) .. f32(s[2]) .. f32(s[3]) .. u8(s[4]) end

		p[#p + 1] = u32(0) .. u16(0) .. u32(0) .. u32(0) .. f32(0) .. f32(0) .. f32(1) .. f32(1) .. f32(1) .. f32(1) .. u32(0) .. u32(0)
		parts[#parts + 1] = table.concat(p)

		if i % 2000 == 0 then job:step() end
	end

	parts[#parts + 1] = u32(0)

	return table.concat(parts)
end

local function linkCount()
	local n = 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do n = n + #a:GetAdjacentAreas() end

	return n
end

-- 1. a mesh of ours in memory
local real = NB.RealWorld()
local done, res, why
local t0 = SysTime()
GetConVar("navmeshng_nav_cache_generate"):SetString("1")
real.generate(function(r, w) done, res, why = true, r, w end)

while not done do job:yield() end

out.generate = {ok = res ~= nil, why = why, areas = res and res.areas, seconds = SysTime() - t0, fromCache = res and res.fromCache or false}

while NP.Busy() or NavMeshNG.NavSave.RealWorld().busy() do job:yield() end

local areas, links = navmesh.GetNavAreaCount(), linkCount()
out.before = {areas = areas, links = links}

-- 2. its .nav bytes and the manifest entry the farm would write
local bytes = liveBytes()
local mesh, parseWhy = NR.Parse(bytes)
out.bytes = #bytes
out.parse = mesh and {areas = #mesh.areas} or parseWhy
local hash = NS.MapHash({map = game.GetMap()})
local sha = util.SHA256(bytes)
local entry = {hash = hash, areas = areas, sha256 = sha, gen = NP.GEN_VERSION or 0}
local shipped = {bytes = bytes, sha = sha, entry = entry, vouched = true}

-- 3. the install, alone: the rebuild
local t1, f1 = SysTime(), 0
local idone, ok, iwhy
real.install(shipped, function(o, w) idone, ok, iwhy = true, o, w end)
local worst, last = 0, SysTime()

while not idone do
	job:yield()
	f1 = f1 + 1
	local now = SysTime()
	worst = math.max(worst, now - last)
	last = now
end

out.install = {ok = ok, why = iwhy, seconds = SysTime() - t1, frames = f1, worstFrameMs = math.floor(worst * 1000 + 0.5), sliceMs = NavMeshNG.SliceSeconds() * 1000, areas = navmesh.GetNavAreaCount(), links = linkCount()}
out.sameMesh = out.install.areas == areas and out.install.links == links

while NP.Busy() or NavMeshNG.NavSave.RealWorld().busy() do job:yield() end

-- 4. the flow with the install plan: the real check and the real install, the write step a recorder (no file is written), no generation
local calls = {}
local W = setmetatable({}, {__index = real})
function W.verify() return {verdict = "foreign", action = "regenerate", reason = "a test: the loaded mesh is not ours"} end
function W.shipped() return shipped end
function W.readState() return {} end
function W.writeState(s) calls[#calls + 1] = "writeState" end
function W.generate() calls[#calls + 1] = "generate" end
function W.save() calls[#calls + 1] = "save" return true, {} end
function W.announce(code) calls[#calls + 1] = "announce:" .. code end
function W.say(l) calls[#calls + 1] = "say" end
function W.busy() return false end
local cv = GetConVar("navmeshng_navboot")
local oldBoot = cv:GetString()
cv:SetString("1") -- a test server may have the flow switched off
NB.ranFor = nil
local plan = NB.Run(W)
local waitUntil = job:game_elapsed() + 120

while calls[#calls] ~= "announce:1" and job:game_elapsed() < waitUntil do job:yield() end -- the rebuild runs over frames

out.flow = {act = plan.act, calls = calls, areasAfterFlow = navmesh.GetNavAreaCount()}
NB.ranFor = nil
cv:SetString(oldBoot)

return out
