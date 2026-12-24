-- NavMeshNG: a navmesh generator and mesh tools for Garry's Mod. It loads itself, on its own.
--   * both realms: the base of the addon (navmeshng/core.lua: convars, fault guard, chat lines; navmeshng/bridge.lua: an optional link to another addon that sets NavMeshNG.Host);
--   * the server: sends the shared and client files to the players (AddCSLuaFile), loads the shared files, then the server files in the order of navmeshng/files.lua;
--   * the client: loads the shared files, then its own (files.lua: the progress bar, the viewer, the shockwave, the in/out map with its panel in the Q menu).

NavMeshNG = NavMeshNG or {}
NavMeshNG.Present = {name = "navmeshng", version = 3}

if SERVER then
	AddCSLuaFile()
	AddCSLuaFile("navmeshng/files.lua")
end

include("navmeshng/files.lua")

local L = NavMeshNG.LISTS

if SERVER then
	for _, kind in ipairs({"core", "shared", "client"}) do
		for _, path in ipairs(L[kind]) do
			AddCSLuaFile(path)
		end
	end
end

-- the base first: the other files read NavMeshNG.AddCvar, NavMeshNG.Fault... at load
for _, path in ipairs(L.core) do
	include(path)
end

for _, path in ipairs(L.shared) do
	NavMeshNG.Include(path)
end

if CLIENT then
	for _, path in ipairs(L.client) do
		NavMeshNG.Include(path)
	end

	return
end

for _, entry in ipairs(L.server) do
	if NavMeshNG.FILES[entry] then
		NavMeshNG.Require(entry)
	else
		NavMeshNG.Include(entry)
	end
end
