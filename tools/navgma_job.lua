-- NAVGMA1 measurement (lua/navmeshng/sv_navgma.lua), run on a benchmark srcds, on a freshly loaded map:
--   python: copy a real Workshop GMA that ships a map's .nav to <server>/garrysmod/data/navmeshng_navgma_real.dat (nothing else is needed; delete it afterwards), e.g. the owner's gm_lakeview
--           (D:\SteamLibrary\steamapps\workshop\content\4000\3536905594\gmpublisher.gma, 54 MB, ships maps/gm_lakeview.nav of 6 619 322 bytes, 2174 areas)
--   lua_job path=<worktree>\tools\navmesh\navgma_job.lua timeout_s=120
-- It reports: what engine.GetAddons() returns on this server (on a srcds it is usually empty: the Workshop is not mounted), the time of the table parse alone, the time of a scan that
-- reads and hashes the nav of the real GMA (two copies of the addon in the list), and the verdict of the judge for a live mesh of the same area count / of another one.
local NG = NavMeshNG.NavGma
local path = "data/navmeshng_navgma_real.dat" -- read through the GAME path, like engine.GetAddons().file
local out = {addons = #engine.GetAddons()}

if not file.Exists(path, "GAME") then return {error = "no copy of a real GMA at garrysmod/" .. path} end

local f = file.Open(path, "rb", "GAME")
local t0 = SysTime()
local t, why = NG.ParseTable(NG.FileReader(f))
out.table_ms = (SysTime() - t0) * 1000
f:Close()

if not t then return {error = why} end

out.name, out.files = t.name, {}

for _, e in ipairs(t.files) do out.files[#out.files + 1] = e.name .. " " .. e.size .. " B at +" .. e.offset end

local map
for _, e in ipairs(t.files) do map = map or string.match(e.name, "^maps/([^/]+)%.nav$") end

if not map then return {error = "the GMA ships no maps/<map>.nav", files = out.files} end

t0 = SysTime()
local scan = NG.Scan(map, {fresh = true, addons = {{file = path, title = t.name, wsid = "1", mounted = true}, {file = path, title = "second copy", wsid = "2", mounted = true}}})
out.scan_ms = (SysTime() - t0) * 1000
out.errors = scan.errors
out.hits = {}

for _, h in ipairs(scan.hits) do out.hits[#out.hits + 1] = {title = h.title, size = h.size, areas = h.areas, bspSize = h.bspSize, sha256 = h.sha256, why = h.why} end

local areas = scan.hits[1] and scan.hits[1].areas or 0
out.judge_same_count = NG.Judge(scan, {areas = areas}).verdict
out.judge_other_count = NG.Judge(scan, {areas = areas + 1, modSha = "x", modAreas = areas + 1}).verdict
out.real_list = NG.Scan(game.GetMap(), {fresh = true}).scanned

return out
