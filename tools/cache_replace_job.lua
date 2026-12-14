-- cache_replace_job.lua (NAVSPEED4): `navmeshng_nav_prepare generate replace` reads the mesh cache. The proof on the loaded map (gm_lakeview: 14 591 areas, about 65 s to build):
--   A  generate replace, no cache file          -> built, the cache file is written; hash of the mesh H1 (areas, corners, attribute bits, blocked flag, place, sorted links; no area id)
--   B  generate replace again                   -> "read from the cache", seconds, the same climb links (the soldier's jump edges), the same area and link counts; the hash equals D's (same replaced mesh)
--   C  the signature: every option / GEN_VERSION that changes the mesh makes NP.ReadCache refuse the real file with "signature: <field>" (no build needed)
--   D  generate replace fresh                   -> built again although the file fits, cache written again; its hash must equal B's: cache read == fresh build from the same replaced mesh.
--      (A may differ from B and D by a few attribute bits: A replaced the ENGINE's mesh, B and D replace OUR mesh, and the carry-over of mapper marks matches by area centre.)
--   E  an option changed (navmeshng_navgen_crouch 0) -> NOT read ("signature: nm16"), built, a different mesh; the option is given back
-- It uses the real command (NP.RunCommand with the server console as the asker). The mesh is given back at the end (NavMeshNG.JobUtil.RestoreMesh) and the cache file of the map is deleted
-- (data/navmeshng_nav only; nothing is written to maps/). args: dump = a file name under data/ where the hash lines of A and B are written (to diff them when the hashes differ); skipE = true.
-- Run: lua_job path=<worktree>\tools\navmesh\cache_replace_job.lua clock="game" timeout_s=900 async=true  (a freshly loaded map; about 4 minutes on a benchmark server)
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
local NB, HD = NavMeshNG.Require("NavBlocked"), NavMeshNG.Require("NavHiding")
local cvars = NavMeshNG.JobUtil.Cvars()
local out = {map = game.GetMap(), steps = {}}

local function key(v) return string.format("%.3f,%.3f,%.3f", v.x, v.y, v.z) end

local function hashMesh()
	local areas = navmesh.GetAllNavAreas()
	local lines, keyOf, links = {}, {}, 0

	for _, a in ipairs(areas) do keyOf[a:GetID()] = key(a:GetCorner(0)) .. ">" .. key(a:GetCorner(2)) end

	for _, a in ipairs(areas) do
		local ks = {}

		for _, b in ipairs(a:GetAdjacentAreas()) do ks[#ks + 1] = keyOf[b:GetID()] end

		links = links + #ks
		table.sort(ks)

		local c = {}

		for i = 0, 3 do
			local v = a:GetCorner(i)
			c[#c + 1] = string.format("%.4f,%.4f,%.4f", v.x, v.y, v.z)
		end

		lines[#lines + 1] = table.concat(c, ";") .. "|" .. a:GetAttributes() .. "|" .. (a:IsBlocked() and 1 or 0) .. "|" .. (a:GetPlace() or "") .. "|" .. table.concat(ks, ",")
	end

	table.sort(lines)

	local parts, i = {}, 1

	while i <= #lines do
		local j = math.min(i + 999, #lines)
		parts[#parts + 1] = util.SHA256(table.concat(lines, "\n", i, j))
		i = j + 1
	end

	return {sha = util.SHA256(table.concat(parts)), areas = #areas, links = links}, lines
end

-- the climb links the generator (or the cache) gave the soldier's follower, as corner keys (area ids differ between two meshes)
local jumpSet
local realSet = NavMeshNG.Bridge.SetJumpEdges

NavMeshNG.Bridge.SetJumpEdges = function(E, n)
	local lines = {}

	for ia, row in pairs(E or {}) do
		local a = navmesh.GetNavAreaByID(ia)

		for ib in pairs(row) do
			local b = navmesh.GetNavAreaByID(ib)

			if a and b then lines[#lines + 1] = key(a:GetCorner(0)) .. ">" .. key(b:GetCorner(0)) end
		end
	end

	table.sort(lines)
	jumpSet = {n = n, sha = util.SHA256(table.concat(lines, "\n")), lines = #lines}

	return realSet(E, n)
end

local function run(args)
	jumpSet = nil
	local t0 = SysTime()
	local ret = NP.RunCommand(nil, args)

	if ret ~= "started" then error("the command answered " .. tostring(ret)) end

	job:yield()

	while NP.Busy() and SysTime() - t0 < 800 do job:yield() end

	-- the sliced passes that follow a mesh (blocked marks, hiding spots) end before the hash
	local guard = 0

	while (NB.Busy() or HD.Busy()) and guard < 4000 do job:yield() guard = guard + 1 end

	job:frames(4)
	local res = NP.last
	local h, lines = hashMesh()

	return {fromCache = res and res.fromCache or false, seconds = res and math.Round(res.seconds or 0, 2), wall = math.Round(SysTime() - t0, 2), hash = h, jumps = jumpSet, cacheSaved = res and res.cacheSaved,
		cacheNote = res and res.cacheNote, miss = NP.cacheMiss, areasBefore = res and res.areasBefore, frames = guard}, lines
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)

	for _, d in ipairs(NavMeshNG.CONVARS) do
		if string.sub(d[1], 1, 12) == "navmeshng_navgen_" or d[1] == "navmeshng_fallback_generate_links" or d[1] == "navmeshng_nav_cache_generate" then cvars.Set(d[1], tostring(d[2])) end
	end

	cvars.Set("navmeshng_navprep_ms_per_frame", 100)
	job:frames(2)
	local path = NP.CachePath(game.GetMap())
	file.Delete(path)
	out.cacheFileBefore = file.Exists(path, "DATA")

	-- A
	local a, linesA = run({"generate", "replace"})
	a.cacheFileAfter = file.Exists(path, "DATA")
	a.cacheBytes = file.Size(path, "DATA")
	out.steps.A_build = a

	-- B
	local b, linesB = run({"generate", "replace"})
	out.steps.B_cache = b
	out.sameHashAB = a.hash.sha == b.hash.sha
	out.sameJumps = a.jumps ~= nil and b.jumps ~= nil and a.jumps.sha == b.jumps.sha and a.jumps.n == b.jumps.n
	out.speedup = b.seconds and b.seconds > 0 and math.Round(a.seconds / b.seconds, 1) or nil

	if A.dump then
		local f = file.Open(A.dump .. "_A.txt", "wb", "DATA") if f then f:Write(table.concat(linesA, "\n")) f:Close() end
		f = file.Open(A.dump .. "_B.txt", "wb", "DATA") if f then f:Write(table.concat(linesB, "\n")) f:Close() end
	end

	-- C: the real file against changed signatures
	local sigRows = {}
	local base = NP.CacheSig({cell = 13})
	local _, why0 = NP.ReadCache(base)
	sigRows.unchanged = why0 == nil and "read" or tostring(why0)

	for _, o in ipairs({{"navmeshng_navgen_water", "1"}, {"navmeshng_navgen_skybox", "0"}, {"navmeshng_navgen_crouch", "0"}, {"navmeshng_navgen_decomp", "greedy"}, {"navmeshng_navgen_entities", "0"}, {"navmeshng_navgen_bsp_seeds", "0"},
		{"navmeshng_navgen_attributes", "0"}, {"navmeshng_navgen_merge", "0"}, {"navmeshng_navgen_edge_reach", "0"}}) do
		local was = GetConVar(o[1]):GetString()
		GetConVar(o[1]):SetString(o[2])
		local snap, why = NP.ReadCache(NP.CacheSig({cell = 13}))
		sigRows[o[1] .. "=" .. o[2]] = snap and "READ (wrong)" or tostring(why)
		GetConVar(o[1]):SetString(was)
	end

	local genWas = NP.GEN_VERSION
	NP.GEN_VERSION = genWas + 1
	local snapG, whyG = NP.ReadCache(NP.CacheSig({cell = 13}))
	NP.GEN_VERSION = genWas
	sigRows["GEN_VERSION+1"] = snapG and "READ (wrong)" or tostring(whyG)
	local snapC, whyC = NP.ReadCache(NP.CacheSig({cell = 26}))
	sigRows["cell=26"] = snapC and "READ (wrong)" or tostring(whyC)
	out.steps.C_signatures = sigRows

	-- D
	local d, linesD = run({"generate", "replace", "fresh"})
	-- B and D start from the same replaced mesh (the one A made), so they must be the same mesh. A started from the engine's mesh: the carry-over (place names and mapper marks, matched by area centre) can
	-- differ on a map whose mesh has overlapping areas, and that is the carry, not the cache.
	d.sameAsA = d.hash.sha == a.hash.sha
	d.sameAsCacheRead = d.hash.sha == b.hash.sha
	out.cacheReadEqualsFresh = d.hash.sha == b.hash.sha and d.jumps ~= nil and b.jumps ~= nil and d.jumps.sha == b.jumps.sha
	out.steps.D_fresh = d

	-- E
	if not A.skipE then
		local was = GetConVar("navmeshng_navgen_crouch"):GetString()
		GetConVar("navmeshng_navgen_crouch"):SetString("0")
		local e = run({"generate", "replace"})
		e.differsFromA = e.hash.sha ~= a.hash.sha
		GetConVar("navmeshng_navgen_crouch"):SetString(was)
		out.steps.E_option_changed = e
	end
end)

NavMeshNG.Bridge.SetJumpEdges = realSet
file.Delete(NP.CachePath(game.GetMap()))
cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()

if not ok then out.error = tostring(err) end

return out
