-- THE DETOURS of the navmesh library (server, navmeshng_detour): a gamemode or an addon that calls the engine's functions reaches our generator.
--   BeginGeneration   our generation, saved as the boot flow does (NavMeshNG.NavBoot.Rebuild)
--   IsGenerating      ours is running, or the engine's (someone who loaded before this addon may hold the original)
--   AddWalkableSeed, ClearWalkableSeeds   kept as seeds of our generator (Lua cannot read the engine's list), and still given to the engine
--   Load, Reset       the engine's, then the hooks and caches are told the mesh is another one (not during our own work, which calls them); after Load the marks the engine took off are put back (NB.PutStairs)
--   Save              the engine's, on the whole mesh: the links the moving water cuts are given back meanwhile (sv_navwater.lua), and the marks of the damage zones are off (sv_navhurt.lua)
--   IsLoaded          also true once a mesh is ready (the engine only looks at the load of the map)
--   CNavArea:IsUnderwater   asks the world when it is called. The engine works it out once, when it reads a .nav: false on every area made in Lua, and never right again once water moves (d1_canals_03: 126 areas under water,
--                     0 said on a new mesh, 87 on one that was read before the water rose). Its own rule: 1 u over the floor under the centre; the same answer on the 18 376 areas of four maps
-- navmesh.GetPlayerSpawnName needs no detour (the generator reads it). The console command nav_generate is the engine's: Lua cannot take it.
--   D.Original[name]  the engine's functions

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_detour", "1", "1 = navmesh.BeginGeneration, IsGenerating, IsLoaded, Load, Reset and the walkable seeds lead to this addon (a gamemode or an addon that asks the engine for a navmesh gets ours), and CNavArea:IsUnderwater looks at the water as it is now. 0 = the engine's functions, untouched")

local D = NavMeshNG.Detour or {}
NavMeshNG.Detour = D
D.seeds = D.seeds or {}

local NAMES = {"BeginGeneration", "IsGenerating", "AddWalkableSeed", "ClearWalkableSeeds", "Load", "Reset", "IsLoaded", "Save"}

D.Original = D.Original or {} -- kept over a reload of this file: never a detour of a detour

for _, name in ipairs(NAMES) do
	D.Original[name] = D.Original[name] or navmesh[name]
end

local function on()
	return NavMeshNG.Cvar("navmeshng_detour") ~= 0
end

-- our own generation, boot flow or install is at work: it loads and resets the engine's mesh itself
local working = NavMeshNG.MeshBusy

-- the mesh in memory was loaded or dropped by someone else
local function renewed(reason)
	local NP, NB = NavMeshNG.NavPrep, NavMeshNG.NavBoot

	if NP and NP.ClearReplaced then NP.ClearReplaced() end

	NavMeshNG.Bridge.Fallback().builtFor = nil

	-- after a load the file says who made it (NP.MeshOrigin). After a reset the areas to come are another addon's, whatever the file holds
	if NB then NB.last = reason == "reset" and {map = game.GetMap()} or nil end

	NavMeshNG.ForgetReady()
	NavMeshNG.Bridge.Changed(reason)
end

function D.BeginGeneration()
	if not on() or not NavMeshNG.NavBoot then return D.Original.BeginGeneration() end

	local ok, why = NavMeshNG.NavBoot.Rebuild()

	if not ok then MsgN("[NavMeshNG] navmesh.BeginGeneration: " .. tostring(why)) end
end

function D.IsGenerating()
	if on() and working() then return true end

	return D.Original.IsGenerating()
end

function D.AddWalkableSeed(pos, dir)
	if isvector(pos) then D.seeds[#D.seeds + 1] = Vector(pos.x, pos.y, pos.z) end

	return D.Original.AddWalkableSeed(pos, dir)
end

function D.ClearWalkableSeeds()
	D.seeds = {}

	return D.Original.ClearWalkableSeeds()
end

-- the engine has just read the .nav of the map
function D.Loaded()
	renewed("load")

	if navmesh.GetNavAreaCount() == 0 then return end

	NavMeshNG.NavBoot.PutStairs(NavMeshNG.NavSave.LoadedNav(), navmesh.GetAllNavAreas())
	NavMeshNG.EmitReady("loaded", NavMeshNG.NavPrep.MeshOrigin() == "generator")
end

function D.Load(...)
	local result = D.Original.Load(...)

	if on() and not working() then D.Loaded() end

	return result
end

function D.Reset(...)
	local result = D.Original.Reset(...)

	if on() and not working() then renewed("reset") end

	return result
end

function D.Save()
	return NavMeshNG.NavHurt.Whole(D.Original.Save)
end

function D.IsLoaded()
	return D.Original.IsLoaded() or (on() and NavMeshNG.ReadyInfo() ~= nil) or false
end

local AREA = FindMetaTable("CNavArea")
D.Original.IsUnderwater = D.Original.IsUnderwater or AREA.IsUnderwater

function D.IsUnderwater(area)
	if not on() then return D.Original.IsUnderwater(area) end

	local p = area:GetCenter()
	local z = navmesh.GetGroundHeight(p)
	if not z then return false end

	p.z = z + 1

	return bit.band(util.PointContents(p), MASK_WATER) ~= 0
end

AREA.IsUnderwater = D.IsUnderwater

for _, name in ipairs(NAMES) do
	navmesh[name] = D[name]
end
