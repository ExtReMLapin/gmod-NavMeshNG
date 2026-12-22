-- SEEDS FOR THE ENGINE GENERATOR (navmesh.BeginGeneration): a DEVELOPMENT TOOL like sv_navgen.lua, not loaded by the addon; used by
-- tools/gen_start.lua and the headless pipeline (tools/pipeline). (fg1) has the measurements.
-- The engine samples the walkable space by a flood from its seeds only (nav_generate.cpp SampleStep) and a step is refused when the floor beyond is more
-- than DeathDrop (200 u) below: a floor that no seed stands on and that no walk-or-drop reaches is never sampled. On gm_flatgrass every spawn stands on
-- a concrete platform 512 u above the grass field, so the field (99.6 % of the map) is missing from a regenerated mesh. A lattice of floor probes over
-- the world bounds (NG.GridSeeds, every `spacing` u, several floors per probe) seeds every such floor; it is an OPTION (mode "grid", "starts+grid",
-- "all"): it also seeds roofs, prop tops and the 3D skybox that the spawns cannot reach, which a map like gm_construct does not want.
--   NavMeshNG.EngineSeeds.Plan(W, spec)  -> seeds {{x, y, z}, ...}, stats {spawns, nodes, grid, probes, rejected, dropped, duplicates}   or nil, why
--        W is the world seam of sv_navgen.lua (NG.TraceWorld() in the game: floor, fits, below); spec = {mode, spawns = points, nodes = points,
--        bounds = {x0, y0, x1, y1, top}, spacing (400), maxFloors (4)}; modes: "starts", "ain", "both" (starts and ain), "grid", "starts+grid", "all".
--        Order: spawns, nodes, lattice (the engine floods from the first seed first).
--   NavMeshNG.EngineSeeds.WorldBounds(above) / GridPoints(spacing, maxFloors, keepSkybox) / SkyboxBox()   the lattice box of the loaded map, its seeds
--        (the 3D skybox left out) and the box of the 3D skybox (engine calls); spec.exclude = boxes whose lattice seeds are dropped
--   NavMeshNG.EngineSeeds.ShellBox(p, trace, void) -> box, sealed   NAVSKY1: the sealed room around a sky_camera at p, through the toy inside to the sky brush, never past the void (SkyboxBox() = ShellBox at the camera)
--   NavMeshNG.EngineSeeds.Apply(seeds, nav) -> count   nav.ClearWalkableSeeds() then nav.AddWalkableSeed(Vector, up) for each (nav defaults to navmesh)
NavMeshNG = NavMeshNG or {}

local ES = {}
NavMeshNG.EngineSeeds = ES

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

local VOID = 256 -- u of void on a line that end the room: more than the hollow of a toy wall, less than the void between the room and the real map (gm_construct_rainy: 1 000)

local function engineTrace(from, to)
	return util.TraceLine({start = from, endpos = to, mask = MASK_NPCSOLID_BRUSHONLY, filter = function(e) return e:IsWorld() end})
end

-- outside of the world: solid for the engine, and in no brush
local function engineVoid(q)
	return bit.band(util.PointContents(q), CONTENTS_SOLID) ~= 0 and not engineTrace(q, q + Vector(0, 0, 1)).StartSolid
end

-- how far from p along v the world ends: the start of the first VOID u of void
local function worldEnd(p, v, void)
	local start

	for d = 0, 32768, 32 do
		if not void(p + v * d) then
			start = nil
		elseif not start then
			start = d
		elseif d - start >= VOID then
			return start
		end
	end

	return math.huge
end

-- The box of the 3D skybox: the sealed room around the sky_camera at p, found by six lines from it, each one going THROUGH what is inside the room (the toy's walls, buildings,
-- displacement terrain) to the sky brush (texture TOOLS/TOOLSSKYBOX) that closes it. NAVSKY1: the first wall of a line is not the room: on gm_construct the first wall was 300 u
-- from the camera (a toy building) and the room is 30 000 u wide (x -15103..15615, y -15103..15103, z 10367..15231), the toy meshed 30 812 areas outside of that small box.
-- A line stops where the world ends (worldEnd): what it would meet after the void is the real map. Without a sky brush before that, the room is closed by a nodraw wall when it is the last one of the
-- line, and at the bottom by any last floor (d3_breen_01: a painted one) or the first nodraw one (gm_flatgrass: a slab under the toy's displacement ground). A nodraw wall in the way is a hidden
-- face of a toy building (gm_construct_rainy). Any other line keeps its first wall that is not a displacement, and the room is not sealed.
-- `trace(from, to)` is util.TraceLine's answer (Hit, HitPos, HitSky, HitTexture), `void(q)` true outside of the world; the engine's by default (the world alone: a fog plane is a brush entity).
-- Returns the box {x0, y0, z0, x1, y1, z1}, and `sealed` = all six lines ended on a wall that closes the room; nil when a line meets nothing.
function ES.ShellBox(p, trace, void)
	void = void or (trace and function() return false end or engineVoid)
	trace = trace or engineTrace

	local d = {}
	local sealed = true

	local function isSky(tr) return tr.HitSky or string.find(string.lower(tr.HitTexture or ""), "toolsskybox", 1, true) ~= nil end

	for i, v in ipairs({Vector(-1, 0, 0), Vector(0, -1, 0), Vector(0, 0, -1), Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1)}) do
		local from = p
		local stop = worldEnd(p, v, void)
		local near, last, shell

		for _ = 1, 64 do
			local tr = trace(from, p + v * 32768)

			if not tr.Hit or (tr.HitPos - p):Dot(v) > stop then break end

			local tex = tr.HitTexture or ""
			local nodraw = string.lower(tex) == "tools/toolsnodraw"

			last = (nodraw or i == 3) and tex ~= "**empty**" and tr.HitPos or nil

			if isSky(tr) or nodraw and i == 3 then
				shell = tr.HitPos

				break
			end

			if not near and tex ~= "**displacement**" then near = tr.HitPos end

			from = tr.HitPos + v * 2
		end

		-- a sky brush that a brush of the toy runs into has no face for a line that comes out of that brush (d2_coast_01): seen from the void behind it, it has one
		if not shell and stop < math.huge then
			local tr = trace(p + v * stop, p)

			if tr.Hit and isSky(tr) then shell = tr.HitPos end
		end

		shell = shell or last
		d[i] = shell or near

		if not d[i] then return nil end
		if not shell then sealed = false end
	end

	return {d[1].x - 1, d[2].y - 1, d[3].z - 64, d[4].x + 1, d[5].y + 1, d[6].z + 1}, sealed
end

-- The box of the 3D skybox of the loaded map (engine calls), and whether it is sealed by sky brushes; nil when the map has no sky_camera. Used as spec.exclude so neither the
-- lattice (here) nor the generator (NP.CollectSpec) seeds the miniature world.
function ES.SkyboxBox()
	local cam = ents.FindByClass("sky_camera")[1]

	if not IsValid(cam) then return nil end

	return ES.ShellBox(cam:GetPos())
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

function ES.Apply(seeds, nav)
	nav = nav or navmesh
	nav.ClearWalkableSeeds()

	local up = Vector(0, 0, 1)

	for i = 1, #seeds do
		local s = seeds[i]

		nav.AddWalkableSeed(Vector(s[1], s[2], s[3]), up)
	end

	return #seeds
end
