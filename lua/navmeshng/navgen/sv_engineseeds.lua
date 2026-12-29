-- THE ROOM OF THE 3D SKYBOX, which a generation leaves out (NP.SkyboxFor). The seeds planner for the engine's own generator, a development tool, is tools/engineseeds_dev.lua.
--   NavMeshNG.EngineSeeds.ShellBox(p, trace, void) -> box, sealed   NAVSKY1: the sealed room around a sky_camera at p, through the toy inside to the sky brush, never past the void
--   NavMeshNG.EngineSeeds.SkyboxBox() -> box, sealed               ShellBox at the sky_camera of the loaded map
NavMeshNG = NavMeshNG or {}

local ES = {}
NavMeshNG.EngineSeeds = ES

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

-- The box of the 3D skybox of the loaded map (engine calls), and whether it is sealed by sky brushes; nil when the map has no sky_camera. Used as spec.exclude so that
-- nothing seeds the miniature world.
function ES.SkyboxBox()
	local cam = ents.FindByClass("sky_camera")[1]

	if not IsValid(cam) then return nil end

	return ES.ShellBox(cam:GetPos())
end
