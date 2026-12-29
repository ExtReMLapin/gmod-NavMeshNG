-- GEN START (navmesh research): sets the generation convars given in args.cvars (name -> value; every one of the list below that is NOT
-- given is put back to its default, so variants do not leak into each other), then starts a full generation with navmesh.BeginGeneration()
-- (the Lua API; the same as the console nav_generate). Needs sv_cheats 1 for the console route; the Lua route works without (see 04).
-- The engine saves garrysmod/maps/<map>.nav when done and reloads the map by itself (Host_Changelevel): this job only starts it.
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\gen_start.lua args={cvars={nav_quicksave=2}}
local DEFAULTS = {
	nav_area_max_size = "50", nav_coplanar_slope_limit = "0.99", nav_coplanar_slope_limit_displacement = "0.7", nav_displacement_test = "10000",
	nav_generate_fencetops = "1", nav_generate_fixup_jump_areas = "1", nav_generate_incremental_range = "2000",
	nav_generate_incremental_tolerance = "0", nav_max_view_distance = "6000", nav_quicksave = "1", nav_slope_limit = "0.7",
	nav_slope_tolerance = "0.1", nav_solid_props = "0"
}
local A = (job and job.args) or {}
local set = {}

for name, def in pairs(DEFAULTS) do
	local v = A.cvars and A.cvars[name] ~= nil and tostring(A.cvars[name]) or def
	RunConsoleCommand(name, v)
	set[name] = v
end

job:frames(3)
local read = {}

for name in pairs(DEFAULTS) do
	read[name] = GetConVar(name):GetString()
end

-- Extra walkable seeds (the engine seeds only from the FIRST info_player_start): args.seeds = "starts" (every info_player_start,
-- info_player_deathmatch/combine/rebel, info_landmark... below), "ain" (every ground node of maps/graphs/<map>.ain, read with
-- NavMeshNG.NavFallback.ParseAin), "both". Each seed: the floor under the point (trace down 256 u), with its normal.
local seeds = 0

local function addSeed(pos)
	local tr = util.TraceLine({start = pos + Vector(0, 0, 16), endpos = pos - Vector(0, 0, 256), mask = MASK_NPCSOLID_BRUSHONLY})

	if tr.Hit and not tr.StartSolid and tr.HitNormal.z > 0.7 then
		navmesh.AddWalkableSeed(tr.HitPos, tr.HitNormal)
		seeds = seeds + 1
	end
end

if A.seeds then
	navmesh.ClearWalkableSeeds()
end

if A.seeds == "starts" or A.seeds == "both" then
	for _, class in ipairs({"info_player_start", "info_player_deathmatch", "info_player_combine", "info_player_rebel", "info_player_terrorist", "info_player_counterterrorist", "info_player_teamspawn", "info_landmark"}) do
		for _, e in ipairs(ents.FindByClass(class)) do
			addSeed(e:GetPos())
		end
	end
end

if (A.seeds == "ain" or A.seeds == "both") and NavMeshNG and NavMeshNG.NavFallback then
	local f = file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")

	if f then
		local graph = NavMeshNG.NavFallback.ParseAin(f)
		f:Close()

		for _, n in ipairs(graph and graph.nodes or {}) do
			if n.type == 2 then
				addSeed(n.pos)
			end
		end
	end
end

-- fg1: args.grid = N adds a LATTICE of floor seeds every N u over the world bounds, after the seeds above (several
-- floors per probe, args.maxFloors, 4). It is what makes the engine sample a floor that no spawn reaches by walking or dropping (gm_flatgrass: every
-- spawn is on a platform 512 u above the field: 52 areas without it). OFF by default: it also seeds roofs, prop tops and the 3D skybox.
-- Without args.seeds the engine still appends its own default seed (the first info_player_start) when the generation starts.
-- args.extra = {{x, y, z}, ...}: more points, each snapped to the floor under it like a spawn.
local grid

if A.grid and A.grid > 0 then
	if not (NavMeshNG and NavMeshNG.EngineSeeds and NavMeshNG.NavGen) then
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_engineseeds.lua")
	end

	RunString(file.Read("tools/engineseeds_dev.lua", "MOD"), "tools/engineseeds_dev.lua") -- GridPoints

	local pts, st = NavMeshNG.EngineSeeds.GridPoints(A.grid, A.maxFloors)

	if not pts then error("gen_start grid: " .. tostring(st)) end

	for _, p in ipairs(pts) do
		navmesh.AddWalkableSeed(Vector(p[1], p[2], p[3]), Vector(0, 0, 1))
	end

	seeds = seeds + #pts
	grid = {spacing = A.grid, seeds = #pts, probes = st.probes, rejected = st.rejected}
end

for _, p in ipairs(A.extra or {}) do
	addSeed(Vector(p[1], p[2], p[3]))
end

local before = navmesh.GetNavAreaCount()
navmesh.BeginGeneration()
job:frames(2)
return {seeds = seeds, grid = grid, started = navmesh.IsGenerating(), areas_before = before, cvars = read, map = game.GetMap(), sv_cheats = GetConVar("sv_cheats"):GetInt()}
