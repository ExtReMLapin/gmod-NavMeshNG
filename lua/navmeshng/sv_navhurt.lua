-- THE DAMAGE ZONES (owner, 2026-12-29: a toxic pool and an electric cable, d1_canals_05). The engine's generator knows nothing of trigger_hurt: the floor of a toxic pool is a floor like any other.
--   * the generator cuts the mesh along the edge of every zone (NG.MarkHurt), on or off: a danger of 18 u in a hall has its small areas, and the hall is not marked for it;
--   * while a zone is on, the areas in it carry NAV_MESH_AVOID; a path can still go through, when there is no other way.
-- Looked at when a mesh is ready, after a map cleanup, and once a second (the map turns zones off, kills them, moves them). IN MEMORY ONLY: a save, by anybody, sees none of our marks (NH.Whole).
-- A zone that heals, that no player and no NPC can feel, or that a filter keeps for somebody, is left alone.
--   NH.Solids() -> brushes | nil        the zones for the generator; nil: none, or navmeshng_navhurt 0. A brush = its planes {nx, ny, nz, d} (turned out) and its box x0 .. z1
--   NH.Touches(brush, x, y, z)          pure: does a body that stands there touch it
--   NH.Pass() -> n                      puts the marks in the state of the zones; n = areas in one that is on
--   NH.Whole(fn, ...) -> fn's answer    runs fn with none of our marks, nor those and the cuts of the moving water
--   NH.Watch() / Start() / Pause()      the look of every second; from the beginning; until the next mesh
-- Test seams: NH.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navhurt", "1", "1 = the areas inside a damage zone of the map (trigger_hurt: toxic water, a live cable) are cut out of the areas around by the generator, and marked 'avoid' while the zone is on. 0 = a damage zone is a floor like any other, as for the engine")

local NH = NavMeshNG.NavHurt or {}
NavMeshNG.NavHurt = NH

local ID = "navmeshng_navhurt"
local AVOID = NAV_MESH_AVOID
local HALF, TALL = 17, 72 -- the body of a player, and 1 u: a trigger is felt that much before it is touched (measured on d1_canals_05, 225 places: with the 13 u of the mesh, 11 of the 54 that hurt were missed)
local PLAYERS, NPCS, ALL = 1, 2, 64 -- spawnflags: who feels it
NH.SMALL = 40 -- u: an area this narrow is marked when its middle is in the zone; a larger one when most of it is

function NH.New() return {marks = {}, hit = {}, key = nil} end

NH.S = NH.S or NH.New()
NH.State = {}

local State = NH.State

local function wanted() return NavMeshNG.Cvar("navmeshng_navhurt") == 1 end

function State.Busy() return NavMeshNG.NavWater.State.Busy() end

function State.Changed(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

function State.Triggers() return ents.FindByClass("trigger_hurt") end
function State.Brushes(models) return NavMeshNG.Require("NavBsp").MapBrushes({models = models}) end

local function dangerous(e)
	return IsValid(e) and (tonumber((e:GetInternalVariable("m_flDamage"))) or 0) > 0 and (e:GetInternalVariable("m_iFilterName") or "") == ""
		and (e:HasSpawnFlags(PLAYERS) or e:HasSpawnFlags(NPCS) or e:HasSpawnFlags(ALL))
end

-- the zones of the map now: {key, on, solids}; key changes when it moves (8 u, 30 degrees: a cable swings all the time)
function State.Zones()
	local S, list, models = NH.S, {}, {}

	for _, e in ipairs(State.Triggers()) do
		if dangerous(e) then
			local model = tonumber((string.match(e:GetModel() or "", "^%*(%d+)$")))
			local pos, ang = e:GetPos(), e:GetAngles()
			list[#list + 1] = {ent = e, model = model, pos = pos, ang = ang, on = e:GetInternalVariable("m_bDisabled") ~= true,
				key = string.format("%d %d %d %d %s", e:EntIndex(), math.Round(pos.x / 8), math.Round(pos.y / 8), math.Round(pos.z / 8), string.format("%d %d %d", math.Round(ang.p / 30), math.Round(ang.y / 30), math.Round(ang.r / 30)))}
			if model and not (S.brushes and S.brushes[model]) then models[model] = true end
		end
	end

	if next(models) then
		S.brushes = S.brushes or {}
		local read = State.Brushes(models) or {}
		for m in pairs(models) do S.brushes[m] = read[m] or {} end -- none: its box, and the file is not read again
	end

	local was = S.placed or {}
	S.placed = {}

	for _, z in ipairs(list) do
		local solids = was[z.key]

		if not solids then
			local brushes = z.model and S.brushes[z.model] or {}

			if #brushes > 0 then
				solids = NavMeshNG.Require("NavWalkway").Place(brushes, z.pos, z.ang)
			else
				local lo, hi = z.ent:WorldSpaceAABB()
				solids = {{x0 = lo.x, y0 = lo.y, z0 = lo.z, x1 = hi.x, y1 = hi.y, z1 = hi.z}}
			end

		end

		S.placed[z.key], z.solids = solids, solids
	end

	return list
end

function NH.Touches(s, x, y, z)
	if x + HALF <= s.x0 or x - HALF >= s.x1 or y + HALF <= s.y0 or y - HALF >= s.y1 or z + TALL <= s.z0 or z >= s.z1 then return false end

	local abs, cz = math.abs, z + TALL / 2

	for i = 1, #s do
		local p = s[i]
		if p[1] * x + p[2] * y + p[3] * cz - (abs(p[1]) + abs(p[2])) * HALF - abs(p[3]) * TALL / 2 >= p[4] then return false end
	end

	return true
end

function NH.Solids()
	if not wanted() then return nil end

	local all = {}

	for _, z in ipairs(State.Zones()) do table.Add(all, z.solids) end

	return #all > 0 and all or nil
end

local REACH, LOW = Vector(HALF, HALF, 0), Vector(0, 0, TALL)

-- the areas of a zone: most of the area in it (its middle and four points on the way to its corners), or the middle of a small one
local function areasOf(zone)
	local count, areas = {}, {}

	for _, s in ipairs(zone.solids) do
		local seen = {}

		for _, a in ipairs(navmesh.FindInBox(Vector(s.x0, s.y0, s.z0) - REACH - LOW, Vector(s.x1, s.y1, s.z1) + REACH)) do
			local id = a:GetID()

			if not seen[id] then
				seen[id], areas[id], count[id] = true, a, count[id] or {}
				local centre = a:GetCenter()

				for k = 0, 4 do
					local p = k == 4 and centre or LerpVector(0.3, a:GetCorner(k), centre)
					if not count[id][k] and NH.Touches(s, p.x, p.y, p.z) then count[id][k] = true end
				end
			end
		end
	end

	local hit = {}

	for id, a in pairs(areas) do
		if table.Count(count[id]) >= 3 or count[id][4] and math.min(a:GetSizeX(), a:GetSizeY()) <= NH.SMALL then hit[id] = a end
	end

	return hit
end

-- an area by its number and its place: after another mesh the number is another area's
local function same(m)
	return IsValid(m.area) and m.area:GetID() == m.id and m.area:GetCenter():DistToSqr(m.at) < 1
end

local function clear(m)
	if same(m) then NavMeshNG.NavBlocked.SetMarks(m.area, bit.band(m.area:GetAttributes(), bit.bnot(AVOID))) end
end

local function set(m)
	if same(m) then NavMeshNG.NavBlocked.SetMarks(m.area, bit.bor(m.area:GetAttributes(), AVOID)) end
end

function NH.Pass()
	NavMeshNG.NavBlocked.GiveBack()
	local S = NH.S
	local want, n, hit, told = {}, 0, {}, {}

	for _, z in ipairs(State.Zones()) do
		if z.on then
			hit[z.key] = S.hit[z.key] or areasOf(z)

			for id, a in pairs(hit[z.key]) do
				if IsValid(a) and not want[id] then want[id], n = a, n + 1 end
			end
		end
	end

	S.hit = hit

	for id, m in pairs(S.marks) do
		if not want[id] then
			clear(m)
			S.marks[id] = nil
			if IsValid(m.area) then told[#told + 1] = m.area end
		end
	end

	for id, a in pairs(want) do
		if not S.marks[id] and not a:HasAttributes(AVOID) then
			S.marks[id] = {id = id, area = a, at = a:GetCenter()}
			set(S.marks[id])
			told[#told + 1] = a
		end
	end

	if #told > 0 then State.Changed(told) end

	return n
end

function NH.Whole(fn, ...)
	NavMeshNG.NavBlocked.GiveBack()

	if next(NH.S.marks) == nil then return NavMeshNG.NavWater.Whole(fn, ...) end

	for _, m in pairs(NH.S.marks) do clear(m) end

	local r = {pcall(NavMeshNG.NavWater.Whole, fn, ...)}

	for _, m in pairs(NH.S.marks) do set(m) end

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

function NH.Watch()
	if State.Busy() then return end

	local key = {}

	for i, z in ipairs(State.Zones()) do key[i] = z.key .. tostring(z.on) end

	key = table.concat(key, " | ")

	if key ~= NH.S.key then
		NH.S.key = key
		NH.Pass()
	end
end

function NH.Pause()
	NavMeshNG.NavBlocked.GiveBack()

	for _, m in pairs(NH.S.marks) do clear(m) end

	NH.S.marks, NH.S.hit, NH.S.placed, NH.S.key = {}, {}, {}, nil
end

function NH.Start()
	NH.Pause()
	timer.Remove(ID)

	if not wanted() or #State.Zones() == 0 then return end

	NH.Watch()
	NavMeshNG.Fault.SafeTimer(ID, 1, 0, NH.Watch)
end

hook.Add("NavMeshNG_MeshReady", ID, function() NH.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function() NH.Pause() end)
hook.Add("PostCleanupMap", ID, function() NH.Start() end)

cvars.AddChangeCallback("navmeshng_navhurt", function() if NavMeshNG.ReadyInfo() then NH.Start() end end, ID)

return NH
