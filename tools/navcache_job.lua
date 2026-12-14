-- O3 E6 (navmeshng_nav_cache): the generator's mesh written to data/navmeshng_nav/<map>_cache.json and read back. On the map loaded (it HAS
-- a mesh: the job builds ours in its place, like `navmeshng_nav_prepare generate replace`, coarse 26 u), then: NP.SaveCache, navmesh.Reset, NP.LoadCache with the same signature (time,
-- areas, links, attributes the same), with another signature (refused, nothing laid), and the file edited (refused). The shipped mesh comes back (RestoreMesh); the cache file
-- of the job is deleted. Result: {build_s, load_s, areas, areasBack, links, linksBack, refusedSig, refusedEdit}.
include("navmeshng/sv_jobutil.lua")
local NP = NavMeshNG.NavPrep
local out = {map = game.GetMap()}

local function count()
	local links = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do links = links + #a:GetAdjacentAreas() end
	return navmesh.GetNavAreaCount(), links
end

local sig = NP.CacheSig({cell = 26, map = game.GetMap() .. "_o3job"})
local path = NP.CachePath(sig.map)

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)
	local seeds, surface = NP.MeshSeeds()
	local res, why
	local t0 = SysTime()
	assert(NP.Start({replace = true, cell = 26, cap = 0, spec = {seeds = seeds, surface = surface}, attributes = true, say = function() end}, function(r, w) res, why = r or false, w end))
	job:wait(function() return res ~= nil end, 300)
	assert(res, "build failed: " .. tostring(why))
	out.build_s = math.Round(SysTime() - t0, 2)
	out.areas, out.links = count()
	local attrs = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:GetAttributes() ~= 0 then attrs = attrs + 1 end end
	out.withAttributes = attrs

	assert(NP.SaveCache(sig))
	navmesh.Reset()
	job:frames(2)
	local t1 = SysTime()
	local n, w = NP.LoadCache(sig)
	out.load_s = math.Round(SysTime() - t1, 3)
	assert(n, "load refused: " .. tostring(w))
	job:frames(2)
	out.areasBack, out.linksBack = count()
	local attrs2 = 0
	for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:GetAttributes() ~= 0 then attrs2 = attrs2 + 1 end end
	out.withAttributesBack = attrs2

	navmesh.Reset()
	local other = table.Copy(sig)
	other.bsp = (other.bsp or 0) + 1
	local n2, w2 = NP.LoadCache(other)
	out.refusedSig = n2 == nil and w2 or "LOADED"
	local text = file.Read(path, "DATA")
	file.Write(path, (string.gsub(text, "%d", "7", 1)))
	local n3, w3 = NP.LoadCache(sig)
	out.refusedEdit = n3 == nil and w3 or "LOADED"
end)

file.Delete(path)
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()
if not ok then error(tostring(err), 0) end
return out
