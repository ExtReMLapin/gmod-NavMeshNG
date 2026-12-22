-- T09: the addon from its .gma ALONE, on a dedicated server with no lua_mount (as a Workshop subscriber runs it). lua_job, server realm, one phase a call; a map load between them.
--   {phase = "mount", gma = "data/t09_client/navmeshng.gma"}   the .gma built by t09_client_gma.py, copied under garrysmod/. Then load a small map of your own that has no .nav (a copy t09_*.bsp).
--   {phase = "boot"}     the addon loaded by itself from the .gma; the real boot flow makes the mesh and saves maps/<map>.nav. Then load the same map again.
--   {phase = "again"}    the engine loaded that file and the addon calls it its own
-- navmeshng_navboot is not changed (it is 0 on the test servers): the flow is given a world that answers 1.

local job = job
local a = job.args or {}

if a.phase == "mount" then
	if NavMeshNG then return {ok = false, why = "the addon is loaded already: this server must have no lua_mount and no copy of it"} end

	local ok, files = game.MountGMA(a.gma)

	return {ok = ok and file.Exists("autorun/navmeshng_init.lua", "LUA"), files = ok and #files or 0}
end

if not NavMeshNG or not NavMeshNG.NavBoot then return {ok = false, why = "the addon did not load from the .gma"} end

if not game.GetMap():find("^t09_") then return {ok = false, why = "only on a map of your own (t09_*): the boot flow writes maps/<map>.nav"} end

local where, bad = {}, {}

for _, kind in ipairs({"core", "shared", "client", "server"}) do
	for _, e in ipairs(NavMeshNG.LISTS[kind]) do
		local path = NavMeshNG.FILES[e] and ("navmeshng/navgen/" .. NavMeshNG.FILES[e]) or e
		local w = NavMeshNG.exists(path) or "nowhere"
		where[w] = (where[w] or 0) + 1
	end
end

for name in pairs(NavMeshNG.FILES) do if NavMeshNG.Require(name) == nil then bad[#bad + 1] = name end end

local NB, NS = NavMeshNG.NavBoot, NavMeshNG.NavSnap
local before = NS.Verify()

if a.phase == "again" then
	return {ok = before.action == "keep" and navmesh.GetNavAreaCount() > 0, verdict = before.verdict, reason = before.reason, areas = navmesh.GetNavAreaCount(), files = where, modulesLost = bad}
end

local W = NB.RealWorld()
local cvar, announced = W.cvar, nil
W.cvar = function(name) if name == "navmeshng_navboot" then return 1 end return cvar(name) end
local announce = W.announce
W.announce = function(info) announced = info announce(info) end
NB.ranFor = nil
local plan = NB.Run(W)

while NB.Working() do job:sleep(0.5) end

return {ok = announced ~= nil and announced.ok == true and announced.saved == "saved" and #bad == 0, verdict = before.verdict, act = plan.act, announced = announced, areas = navmesh.GetNavAreaCount(),
	nav = file.Size("maps/" .. game.GetMap() .. ".nav", "MOD"), files = where, modulesLost = bad}
