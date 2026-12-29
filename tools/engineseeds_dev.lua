-- SEEDS FOR THE ENGINE GENERATOR (navmesh.BeginGeneration): a development tool, not shipped; used by tools/gen_start.lua and the headless pipeline (tools/pipeline). (fg1) has the measurements.
-- The engine samples the walkable space by a flood from its seeds only (nav_generate.cpp SampleStep) and a step is refused when the floor beyond is more
-- than DeathDrop (200 u) below: a floor that no seed stands on and that no walk-or-drop reaches is never sampled. On gm_flatgrass every spawn stands on
-- a concrete platform 512 u above the grass field, so the field (99.6 % of the map) is missing from a regenerated mesh. A lattice of floor probes over
-- the world bounds (NG.GridSeeds, every `spacing` u, several floors per probe) seeds every such floor; it is an OPTION (mode "grid", "starts+grid",
-- "all"): it also seeds roofs, prop tops and the 3D skybox that the spawns cannot reach, which a map like gm_construct does not want.
-- It adds to NavMeshNG.EngineSeeds (sv_engineseeds.lua, loaded before). Load it with:
--   RunString(file.Read("tools/engineseeds_dev.lua", "MOD"), "tools/engineseeds_dev.lua")
--   NavMeshNG.EngineSeeds.Plan(W, spec)  -> seeds {{x, y, z}, ...}, stats {spawns, nodes, grid, probes, rejected, dropped, duplicates}   or nil, why
--        W is the world seam of sv_navgen.lua (NG.TraceWorld() in the game: floor, fits, below); spec = {mode, spawns = points, nodes = points,
--        bounds = {x0, y0, x1, y1, top}, spacing (400), maxFloors (4)}; modes: "starts", "ain", "both" (starts and ain), "grid", "starts+grid", "all".
--        Order: spawns, nodes, lattice (the engine floods from the first seed first).
--   NavMeshNG.EngineSeeds.WorldBounds(above) / GridPoints(spacing, maxFloors, keepSkybox)   the lattice box of the loaded map, its seeds (the 3D skybox
--        left out: engine calls); spec.exclude = boxes whose lattice seeds are dropped
local ES = NavMeshNG.EngineSeeds

local MODES = {
	starts = {spawns = true},
	ain = {nodes = true},
	both = {spawns = true, nodes = true},
	grid = {grid = true},
	["starts+grid"] = {spawns = true, grid = true},
	all = {spawns = true, nodes = true, grid = true}
}

ES.MODES = MODES

function ES.Plan(W, spec)
	local NG = NavMeshNG.NavGen
	local m = MODES[spec.mode or "starts"]

	if not m then
		return nil, "unknown seed mode: " .. tostring(spec.mode)
	end

	local spacing = spec.spacing or 400

	if m.grid then
		if not spec.bounds then
			return nil, "grid seeds need bounds"
		end

		if spacing < 50 then
			return nil, "grid spacing must be at least 50"
		end
	end

	local seeds, st = NG.BuildSeeds(W, {
		spawns = m.spawns and (spec.spawns or {}) or nil,
		nodes = m.nodes and (spec.nodes or {}) or nil,
		bounds = m.grid and spec.bounds or nil,
		spacing = spacing,
		maxFloors = spec.maxFloors
	})

	-- spec.exclude = {{x0, y0, z0, x1, y1, z1}, ...}: a LATTICE seed inside one is dropped (the 3D skybox, ES.SkyboxBox); a spawn or a node (seed[4] = true,
	-- trusted by NG.BuildSeeds) is always kept
	st.excluded = 0

	if spec.exclude and #spec.exclude > 0 then
		local kept = {}

		for i = 1, #seeds do
			local s = seeds[i]
			local out = false

			if not s[4] then
				for j = 1, #spec.exclude do
					local b = spec.exclude[j]

					if s[1] >= b[1] and s[1] <= b[4] and s[2] >= b[2] and s[2] <= b[5] and s[3] >= b[3] and s[3] <= b[6] then
						out = true
						break
					end
				end
			end

			if out then
				st.excluded = st.excluded + 1
			else
				kept[#kept + 1] = s
			end
		end

		seeds = kept
		st.grid = st.grid - st.excluded
	end

	return seeds, st
end

-- The world bounds of the loaded map as a lattice box (engine call). The probes start `above` u over the top of the world brushes (default 64): a floor
-- that IS the top of the world (gm_flatgrass: the platform top at z = -12288 = m_WorldMaxs.z) is then met from above, not from inside the slab.
-- The world's m_WorldMins / m_WorldMaxs (the brushes) come first: on gm_flatgrass GetModelBounds() is +-15873 with a top at z = 15937, and a probe line
-- (16384 u long) from there never reaches the floor at -12288 (measured: 0 seeds); m_WorldMaxs.z is -12288 there.
function ES.WorldBounds(above)
	local w = game.GetWorld()
	local mn, mx = w:GetInternalVariable("m_WorldMins"), w:GetInternalVariable("m_WorldMaxs")

	if not (isvector(mn) and isvector(mx)) or mx.x <= mn.x then
		mn, mx = w:GetModelBounds()
	end

	return {x0 = mn.x, y0 = mn.y, x1 = mx.x, y1 = mx.y, top = mx.z + (above or 64)}
end

-- The lattice seeds of the loaded map (engine calls): {{x, y, z}, ...}, stats. Needs sv_navgen.lua (NG.TraceWorld, NG.BuildSeeds).
-- The 3D skybox is left out unless keepSkybox is true.
function ES.GridPoints(spacing, maxFloors, keepSkybox)
	local sky = not keepSkybox and ES.SkyboxBox() or nil

	return ES.Plan(NavMeshNG.NavGen.TraceWorld({}), {mode = "grid", bounds = ES.WorldBounds(), spacing = spacing, maxFloors = maxFloors, exclude = sky and {sky} or nil})
end
