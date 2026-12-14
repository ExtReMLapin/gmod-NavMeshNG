-- mesh_hash_job.lua (NAVSPEED2 / NAVSPEED4): a hash of the live mesh that does not depend on area ids: the proof that a speed change leaves the mesh byte-identical.
-- Every area becomes one line: its four corners (4 decimals), its attribute bits, the blocked flag, its place name, and the sorted corner keys of the areas it links to.
-- The lines are sorted and hashed (SHA256), so two meshes with the same areas, corners, attributes and links give the same hash whatever the engine's area ids.
-- args:
--   action   "generate" (default): the product path `navmeshng_nav_prepare generate replace` (NP.Generate, cell 13, product options), then the hash; the mesh is given back at the end
--            "hash": only hash the mesh that is loaded now (no generation, nothing changed)
--            "cache": generate, SaveCache, navmesh.Reset, LoadCache with the SAME signature, hash before and after (the cache round trip must give the same mesh)
--   dump     a file name under data/: the sorted lines are written there (to diff two runs line by line when the hashes differ)
-- Result: the hash, the counts, the seconds and the engine-trace count of the world seam (W.traces; floor / below / clear counted apart).
-- Writes nothing in maps/ (the mesh is given back with NavMeshNG.JobUtil.RestoreMesh).
-- Run: lua_job path=<worktree>\tools\navmesh\mesh_hash_job.lua clock="game" timeout_s=900 async=true args={action="generate", dump="navmeshng_hash_new.txt"}  (a freshly loaded map)
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
local cvars = NavMeshNG.JobUtil.Cvars()
local out = {map = game.GetMap(), action = A.action or "generate"}

local function key(v)
	return string.format("%.3f,%.3f,%.3f", v.x, v.y, v.z)
end

local function hashMesh()
	local areas = navmesh.GetAllNavAreas()
	local lines = {}
	local keyOf = {}

	for _, a in ipairs(areas) do
		keyOf[a:GetID()] = key(a:GetCorner(0)) .. ">" .. key(a:GetCorner(2))
	end

	for _, a in ipairs(areas) do
		local ks = {}

		for _, b in ipairs(a:GetAdjacentAreas()) do ks[#ks + 1] = keyOf[b:GetID()] end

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

	local links = 0
	for _, a in ipairs(areas) do links = links + #a:GetAdjacentAreas() end

	return {sha = util.SHA256(table.concat(parts)), areas = #areas, links = links}, lines
end

local lastW
local origTW = NG.TraceWorld
local counts = {below = 0, clear = 0}

NG.TraceWorld = function(o)
	local W = origTW(o)
	lastW = W
	local b, c = W.below, W.clear

	if b then W.below = function(...) counts.below = counts.below + 1 return b(...) end end
	if c then W.clear = function(...) counts.clear = counts.clear + 1 return c(...) end end

	return W
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)

	-- every generator option at its shipped default (the test server's config.cfg is shared and may hold ARCHIVED stale values: decomp largest, water 1, attributes 0 ...)
	out.options = {}

	for _, d in ipairs(NavMeshNG.CONVARS) do
		if string.sub(d[1], 1, 12) == "navmeshng_navgen_" or d[1] == "navmeshng_fallback_generate_links" then
			cvars.Set(d[1], tostring(d[2]))
			out.options[#out.options + 1] = d[1] .. "=" .. tostring(d[2])
		end
	end

	table.sort(out.options)
	out.options = table.concat(out.options, " ")

	cvars.Set("navmeshng_navprep_ms_per_frame", 100)
	job:frames(2)

	if out.action == "hash" then
		out.hash, out.lines = hashMesh()
	else
		collectgarbage("collect")
		local t0 = SysTime()
		local opts = {replace = true, cell = 13, cap = 0, updateBlocked = true, say = function() end}
		local co = coroutine.create(function() return NP.Generate(opts) end)
		local sliceEnd = 0
		opts.tick = function() if SysTime() > sliceEnd then coroutine.yield() end end
		local okc, res

		repeat
			sliceEnd = SysTime() + 0.1
			okc, res = coroutine.resume(co)
			assert(okc, tostring(res))
			if coroutine.status(co) ~= "dead" then job:yield() end
		until coroutine.status(co) == "dead"

		out.seconds = math.Round(SysTime() - t0, 2)
		out.generated = res and {areas = res.areas, links = res.links, cells = res.cells} or tostring(res)
		out.traces = lastW and {total = lastW.traces, floor = lastW.floorTraces, below = counts.below, clear = counts.clear} or nil
		job:frames(2)
		out.hash, out.lines = hashMesh()

		if out.action == "cache" then
			local sig = NP.CacheSig({cell = 13})
			local saved, serr = NP.SaveCache(sig)
			out.cacheSaved = saved and "ok" or tostring(serr)
			navmesh.Reset()
			job:frames(2)
			local n, why = NP.LoadCache(sig)
			out.cacheLoaded = n or tostring(why)
			job:frames(2)
			out.hashAfterCache = hashMesh()
			out.cacheSame = out.hashAfterCache.sha == out.hash.sha
		end
	end

	if A.dump and out.lines then
		local f = file.Open(A.dump, "wb", "DATA")

		if f then
			f:Write(table.concat(out.lines, "\n"))
			f:Close()
		end
	end

	out.lines = nil
end)

NG.TraceWorld = origTW
cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()

if not ok then out.error = tostring(err) end

return out
