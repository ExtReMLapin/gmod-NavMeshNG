-- THE DAMAGE ZONES (owner, 2026-12-29: a toxic pool and an electric cable, d1_canals_05). The engine's generator knows nothing of trigger_hurt: the floor of a toxic pool is a floor like any other.
--   * the generator cuts the mesh along the edge of every zone (NG.MarkHurt), on or off: a danger of 18 u in a hall has its small areas, and the hall is not marked for it;
--   * while a zone is on, the areas in it carry NAV_MESH_AVOID; a path can still go through, when there is no other way;
--   * they also answer true to CNavArea:IsDamaging() (MarkAsDamaging: it hurts nobody, it says so), which a bot can read apart from AVOID: an area under moving water has AVOID only;
--   * into those of a zone that KILLS (NH.DEADLY) no path leads while it is on, the ways out stay: the links are cut as for the moving water, and by it (NavWater.Pass).
-- Looked at when a mesh is ready, after a map cleanup, and at the tick after a zone is made, gets an input (on, off) or is removed: the game says so, no timer looks (owner, 2026-12-30). Its place is the one
-- it has at that moment: a cable that swings is not followed. IN MEMORY ONLY: a save, by anybody, sees none of it (NH.Whole).
-- A zone that heals, that no player and no NPC can feel, that a filter keeps for somebody, or that a train, a door or a lift carries (it is somewhere else a moment later), is left alone.
--   NH.Solids() -> brushes | nil        the zones for the generator; nil: none, or navmeshng_navhurt 0. A brush = its planes {nx, ny, nz, d} (turned out), its box x0 .. z1, and the group of its zone:
--                                       zones of one group are on and off together, and kill or do not; an area is never in two groups by halves
--   NH.Touches(brush, x, y, z, more)    pure: does a body that stands there, or up to `more` u beside, touch it
--   NH.Pass(list) -> n                  puts the marks in the state of the zones; n = areas in one that is on. list = the zones as NH.Watch takes them (z.live); none: as they are now
--   NH.Whole(fn, ...) -> fn's answer    runs fn with none of our marks, nor those and the cuts of the moving water
--   NH.Watch() / Start() / Pause()      one look; from the beginning; until the next mesh
--   NH.Again()                          one look, the areas of each zone found again: a floor has changed
--   NH.Listen(on)                       the hooks that call it: they exist on a map that has a zone only
-- Test seams: NH.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navhurt", "1", "1 = the areas inside a damage zone of the map (trigger_hurt: toxic water, a live cable) are cut out of the areas around by the generator, and marked 'avoid' while the zone is on; no path leads into one that kills at once. 0 = a damage zone is a floor like any other, as for the engine")

local NH = NavMeshNG.NavHurt or {}
NavMeshNG.NavHurt = NH

local ID = "navmeshng_navhurt"
local AVOID = NAV_MESH_AVOID
local HALF, TALL = 17, 72 -- the body of a player, and 1 u: a trigger is felt that much before it is touched (measured on d1_canals_05, 225 places: with the 13 u of the mesh, 11 of the 54 that hurt were missed)
local PLAYERS, NPCS, ALL = 1, 2, 64 -- spawnflags: who feels it
local EDGE = 6.5 -- u: half a cell of the generator. Every cell that holds a point where the body is hurt was cut with the zone (NG.MarkHurt), so the areas along the edge are felt from that far
local OFF, LIFT = 10, 24 -- u: an area is flat, the ground is a little over or under it (planeTol 5, more at the corners); and on a slope the body stands higher than the ground under its middle
NH.DEADLY = 200 -- damage a second: a zone gives half of it at the first touch and again every half second (measured), so this kills a player of 100 health at once. In 97 maps no zone that a player or an NPC feels has between 50 and 200
NH.HOLD = 2 -- s: a zone that goes off counts as on this much longer: a fence that goes off when it hurts and on again a second later (d1_town_01) would blink
NH.SMALL = 40 -- u: an area this narrow is marked when its middle is in the zone; a larger one when most of it is

-- what goes from one place to another with the zone it carries. Not a physics object: a cable hangs about where it is
local CARRIERS = {func_tracktrain = true, func_tanktrain = true, func_train = true, func_trackchange = true, func_trackautochange = true, func_plat = true, func_platrot = true, func_door = true, func_door_rotating = true, func_movelinear = true, func_water_analog = true}

function NH.New() return {marks = {}, damaging = {}, hit = {}, deadly = {}, till = {}, placed = {}} end

NH.S = NH.S or NH.New()
NH.State = {}

local State = NH.State

local function wanted() return NavMeshNG.Cvar("navmeshng_navhurt") == 1 end

function State.Busy() return NavMeshNG.NavWater.State.Busy() end

function State.Now() return CurTime() end
function State.Later(delay, fn) NavMeshNG.Fault.SafeTimer(ID .. "_later", delay, 1, fn) end -- one at a time: the last one asked

function State.Changed(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

function State.Triggers() return ents.FindByClass("trigger_hurt") end
function State.Brushes(models) return NavMeshNG.Require("NavBsp").MapBrushes({models = models}) end

local function carried(e)
	local p = e:GetParent()

	while IsValid(p) do
		if CARRIERS[p:GetClass()] then return true end
		p = p:GetParent()
	end

	return false
end

-- the ground under a point of an area, as the generator takes it: under the middle of the body; its own height when there is none
local function carries(e) return e:IsWorld() or string.sub(e:GetModel() or "", 1, 1) == "*" or NavMeshNG.NavBreak.Is(e) end -- the map, its brushes, and a plank one can break
local ground = {mask = MASK_PLAYERSOLID, filter = carries}
local plank = {mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 1), mask = MASK_PLAYERSOLID, filter = function(e) return NavMeshNG.NavBreak.Is(e) end}
local body = {mins = Vector(-16, -16, 0), maxs = Vector(16, 16, 36), mask = MASK_PLAYERSOLID, filter = carries}

function State.Floor(p)
	ground.start, ground.endpos = p + Vector(0, 0, OFF), p - Vector(0, 0, OFF)
	local t = util.TraceLine(ground)
	local z = t.Hit and not t.StartSolid and t.HitPos.z or nil

	-- over the slit between two planks: they hold the body all the same
	if NavMeshNG.NavBreak.S.listening then
		plank.start, plank.endpos = ground.start, ground.endpos
		local b = util.TraceHull(plank)
		if b.Hit and not b.StartSolid and b.HitPos.z > (z or -math.huge) then z = b.HitPos.z end
	end

	return z or p.z
end

-- the height at which the body stands over that ground
function State.Body(p, low)
	body.start, body.endpos = Vector(p.x, p.y, low + LIFT), Vector(p.x, p.y, low)
	local t = util.TraceHull(body)

	return t.Hit and not t.StartSolid and t.HitPos.z or low
end

local function dangerous(e)
	return IsValid(e) and not carried(e) and (tonumber((e:GetInternalVariable("m_flDamage"))) or 0) > 0 and (e:GetInternalVariable("m_iFilterName") or "") == ""
		and (e:HasSpawnFlags(PLAYERS) or e:HasSpawnFlags(NPCS) or e:HasSpawnFlags(ALL))
end

-- a second; one that grows at each touch (m_damageModel 1) is taken as it starts
local function damage(e)
	return tonumber((e:GetInternalVariable(e:GetInternalVariable("m_damageModel") == 1 and "m_flOriginalDamage" or "m_flDamage"))) or 0
end

-- the map can only turn on and off a zone that has a name; a carried one goes by itself, and one that is off without a name is no part of those that are on
local function groupOf(e, on, deadly)
	local name = e:GetName()

	return (deadly and "kills " or "") .. (name ~= "" and name or (IsValid(e:GetParent()) or not on) and "#" .. e:EntIndex() or "")
end

-- the zones of the map now: {key, on, deadly, solids}; solids is the same table as long as the zone is in the same place
function State.Zones()
	local S, list, models = NH.S, {}, {}

	for _, e in ipairs(State.Triggers()) do
		if dangerous(e) then
			local model = tonumber((string.match(e:GetModel() or "", "^%*(%d+)$")))
			local pos, ang = e:GetPos(), e:GetAngles()
			local on, deadly = e:GetInternalVariable("m_bDisabled") ~= true, damage(e) >= NH.DEADLY
			list[#list + 1] = {ent = e, model = model, pos = pos, ang = ang, on = on, deadly = deadly, group = groupOf(e, on, deadly), key = e:EntIndex()}
			if model and not (S.brushes and S.brushes[model]) then models[model] = true end
		end
	end

	if next(models) then
		S.brushes = S.brushes or {}
		local read = State.Brushes(models) or {}
		for m in pairs(models) do S.brushes[m] = read[m] or {} end -- none: its box, and the file is not read again
	end

	local was = S.placed
	S.placed = {}

	for _, z in ipairs(list) do
		local old = was[z.key]
		local solids = old and old.model == z.model and old.pos == z.pos and old.ang == z.ang and old.solids

		if not solids then
			local brushes = z.model and S.brushes[z.model] or {}

			if #brushes > 0 then
				solids = NavMeshNG.Require("NavWalkway").Place(brushes, z.pos, z.ang)
			else
				local lo, hi = z.ent:WorldSpaceAABB()
				solids = {{x0 = lo.x, y0 = lo.y, z0 = lo.z, x1 = hi.x, y1 = hi.y, z1 = hi.z}}
			end
		end

		for _, s in ipairs(solids) do s.group = z.group end

		S.placed[z.key], z.solids = {model = z.model, pos = z.pos, ang = z.ang, solids = solids}, solids
	end

	return table.Add(list, NavMeshNG.NavTrain.Zones())
end

function NH.Touches(s, x, y, z, more)
	local half = HALF + (more or 0)

	if x + half <= s.x0 or x - half >= s.x1 or y + half <= s.y0 or y - half >= s.y1 or z + TALL <= s.z0 or z >= s.z1 then return false end

	local abs, cz = math.abs, z + TALL / 2

	for i = 1, #s do
		local p = s[i]
		if p[1] * x + p[2] * y + p[3] * cz - (abs(p[1]) + abs(p[2])) * half - abs(p[3]) * TALL / 2 >= p[4] then return false end
	end

	return true
end

function NH.Solids()
	if not wanted() then return nil end

	local all = {}

	for _, z in ipairs(State.Zones()) do table.Add(all, z.solids) end

	return #all > 0 and all or nil
end

local REACH, LOW = Vector(HALF + EDGE, HALF + EDGE, OFF), Vector(0, 0, TALL)

-- is the body hurt at this point of an area; the ground is asked only when the height decides, and once (floors, at the place `at`)
local function felt(s, p, floors, at)
	local here = NH.Touches(s, p.x, p.y, p.z, EDGE)

	if NH.Touches(s, p.x, p.y, p.z - OFF, EDGE) == here and NH.Touches(s, p.x, p.y, p.z + OFF + LIFT, EDGE) == here then return here end

	local low = floors[at] or State.Floor(p)
	floors[at] = low

	return NH.Touches(s, p.x, p.y, low, EDGE) or NH.Touches(s, p.x, p.y, low + LIFT, EDGE) and NH.Touches(s, p.x, p.y, State.Body(p, low), EDGE)
end

-- the areas a zone reaches -> {[id] = {area, [k] = true, ...}}: which of their points are in it, four on the way to the corners (0 to 3) and the middle (4)
local function areasOf(zone)
	local hit, floors = {}, {}

	for _, s in ipairs(zone.solids) do
		local seen = {}

		for _, a in ipairs(navmesh.FindInBox(Vector(s.x0, s.y0, s.z0) - REACH - LOW, Vector(s.x1, s.y1, s.z1) + REACH)) do
			local id = a:GetID()

			if not seen[id] then
				seen[id] = true
				local h, centre = hit[id] or {area = a}, a:GetCenter()

				for k = 4, 0, -1 do
					if table.Count(h) >= 4 then break end -- the area and 3 points: enough (within)
					if not h[k] and felt(s, k == 4 and centre or LerpVector(0.3, a:GetCorner(k), centre), floors, id * 5 + k) then h[k], hit[id] = true, h end
				end
			end
		end
	end

	return hit
end

-- the areas in these zones together: most of the area (3 points of the 5), or the middle of a small one -> {[id] = area}, how many
local function within(hits)
	local points, areas, n = {}, {}, 0

	for _, hit in ipairs(hits) do
		for id, h in pairs(hit) do
			if IsValid(h.area) then
				local p = points[id] or {}
				points[id] = p
				for k, v in pairs(h) do p[k] = v end
			end
		end
	end

	for id, p in pairs(points) do
		local a = p.area
		if table.Count(p) >= 4 or p[4] and math.min(a:GetSizeX(), a:GetSizeY()) <= NH.SMALL then areas[id], n = a, n + 1 end
	end

	return areas, n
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

-- the engine keeps the tick at which the mark ends, in 32 bits: 1e7 s (four months) fits in it and nothing has to renew it, 1e9 does not. To end it, -1: with 0 it still answers true in the same tick
local function damaging(m, on)
	if same(m) then m.area:MarkAsDamaging(on and 1e7 or -1) end
end

function NH.Pass(list)
	NavMeshNG.NavBlocked.GiveBack()
	local S = NH.S
	local hit, told, all, kill, hurts = {}, {}, {}, {}, {}

	for _, z in ipairs(list or State.Zones()) do
		if list and z.live or not list and z.on then
			local old = S.hit[z.key]
			local areas = old and old.solids == z.solids and old.areas or areasOf(z)
			hit[z.key] = {solids = z.solids, areas = areas}
			all[#all + 1] = areas
			if z.deadly then kill[#kill + 1] = areas end
			if not z.always then hurts[#hurts + 1] = areas end -- the way of a train: nothing hurts there most of the time
		end
	end

	S.hit = hit
	local want, n = within(all)
	local deadly, killing = within(kill)
	local same = killing == table.Count(S.deadly)

	for id in pairs(deadly) do same = same and S.deadly[id] ~= nil end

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

	local hurting = within(hurts)

	for id, m in pairs(S.damaging) do
		if not hurting[id] then
			damaging(m, false)
			S.damaging[id] = nil
		end
	end

	for id, a in pairs(hurting) do
		if not S.damaging[id] and not a:IsDamaging() then -- marked by another addon: its own affair
			S.damaging[id] = {id = id, area = a, at = a:GetCenter()}
			damaging(S.damaging[id], true)
		end
	end

	if #told > 0 then State.Changed(told) end

	S.deadly = deadly
	if not same then NavMeshNG.NavWater.Pass() end

	return n
end

local function unmarked(fn, ...)
	for _, m in pairs(NH.S.marks) do clear(m) end

	local r = {pcall(fn, ...)}

	for _, m in pairs(NH.S.marks) do set(m) end

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

-- ours are back before the water looks again: it leaves an area that has AVOID alone
function NH.Whole(fn, ...)
	NavMeshNG.NavBlocked.GiveBack()

	return NavMeshNG.NavWater.Whole(unmarked, fn, ...)
end

function NH.Watch()
	if State.Busy() then return State.Later(1, NH.Watch) end

	local S, list, now, wait, till = NH.S, State.Zones(), State.Now(), math.huge, {}

	for _, z in ipairs(list) do
		local t = z.on and math.huge or S.till[z.key] -- until when it counts as on; nil: it was off already
		if not z.on and t == math.huge then t = now + NH.HOLD end

		z.live = t ~= nil and t > now
		if z.live then till[z.key] = t end
		if z.live and not z.on then wait = math.min(wait, t - now) end
	end

	S.till = till
	NH.Pass(list)

	if wait < math.huge then State.Later(wait, NH.Watch) end
end

-- the floors have changed (something broke, sv_navbreak.lua): the areas of each zone are found again
function NH.Again()
	if not NH.S.listening then return end

	NH.S.hit = {}
	NH.Watch()
end

local function isZone(e) return e:GetClass() == "trigger_hurt" end

-- an input is told before it is obeyed, and a removal before it is done: looked at after, once for all those of a tick
local function soon(e)
	if isZone(e) then State.Later(0, NH.Watch) end
end

function NH.Listen(on)
	NH.S.listening = on

	for _, name in ipairs({"AcceptInput", "EntityRemoved"}) do
		if on then hook.Add(name, ID, soon) else hook.Remove(name, ID) end
	end
end

function NH.Pause()
	NavMeshNG.NavBlocked.GiveBack()
	local lifted = false

	for _, m in pairs(NH.S.marks) do clear(m) end
	for _, m in pairs(NH.S.damaging) do damaging(m, false) end

	if next(NH.S.deadly) ~= nil then
		NH.S.deadly = {}
		NavMeshNG.NavWater.Lift()
		lifted = true
	end

	NH.S.marks, NH.S.damaging, NH.S.hit, NH.S.placed, NH.S.till = {}, {}, {}, {}, {}

	return lifted
end

function NH.Start()
	local lifted = NH.Pause()
	timer.Remove(ID .. "_later")
	NH.Listen(wanted() and #State.Zones() > 0)

	if NH.S.listening then NH.Watch() end
	if lifted and next(NH.S.deadly) == nil and not State.Busy() then NavMeshNG.NavWater.Pass() end -- the cuts of the moving water went with ours
end

hook.Add("NavMeshNG_MeshReady", ID, function() NH.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function()
	NH.Pause()
	if NH.S.listening then State.Later(1, NH.Watch) end -- one that ends without a new mesh
end)
hook.Add("PostCleanupMap", ID, function() NH.Start() end)

-- one made later, also on a map that had none
hook.Add("OnEntityCreated", ID, function(e)
	if isZone(e) and NavMeshNG.ReadyInfo() then
		State.Later(0, function() if NH.S.listening then NH.Watch() else NH.Start() end end)
	end
end)

cvars.AddChangeCallback("navmeshng_navhurt", function() if NavMeshNG.ReadyInfo() then NH.Start() end end, ID)

return NH
