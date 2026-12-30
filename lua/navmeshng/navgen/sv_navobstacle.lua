-- NAVOBSTACLE (2026-12-22): what a map puts in the way of a body besides its own walls: the brush entities nobody walks through and the props fixed in place. The generator's traces (NG.TraceWorld,
-- navmeshng_navgen_entities), the repair and the sliver pass ask through the bridge (B.ObstacleKind, B.PropFixed). It decides with the soldier addon there too: the mesh is saved and cached, it must not
-- depend on who is installed. Taken from his sv_navobstacle.lua and sv_navprops.lua (GLASS-1, FPROPS): the rule alone, not his path costs nor his pass over the links of a loaded mesh.
--
--   NO.KindOf(ent) -> "glass" | "breakable" | "fixed" | nil
--        glass      a pane a shot breaks (navmeshng_navgen_entities 1 lets a body through)      breakable  any other func_breakable: a named window, wood, unbreakable glass
--        fixed      a func_wall, func_brush, mirror, monitor...: a brush that stays where it is
--        nil        no wall: a door, locked or not (a lock is a state: a key, a button or the scenario opens it; the way behind it is in the mesh, and what to do there is the NPC's affair; owner, 2026-12-29), a mover, a player, a prop (below)
--   NO.IsFixed(ent) -> bool   a solid prop that THE MAP made and nobody moves: a prop_dynamic no door or lift carries, a prop_physics or func_physbox the mapper froze, an ammo crate, a thumper, a headcrab canister that is
--        there from the start. Never one that a player or a script spawned or froze: a mesh is saved, it would keep the hole of a contraption that is gone.
--   No button is a wall (measured 2026-12-30): on gm_chinatown3 the 257 of them stop no way across an area, a body meets them 8 u at most before its place at the wall; the one as large as a door goes away when pressed.
--   NO.IsFloor(ent) -> bool   such a prop that is walked on too (owner, 2026-12-29: a boat): a prop_dynamic with no name (the map cannot move it nor take it away) that does not break, or that is a plank. Not a frozen physics prop: a physgun
--        lets it go, and its area would hang in the air.
--   A physics prop the mapper did not freeze is one of them too when it is wedged: thin, breakable, a wall on both sides, on all four when it lies over a shaft (isWedged; gm_born, zs_backrooms).
--   NO.Holds(ent) / Breaks(ent) / BreaksFloor(ent)   what a player can break, or an output of the map takes away (NO.Fired): no wall and more than one floor, with its state followed (sv_navbreak.lua); the rules above are for navmeshng_navbreak 0, and for the rooms
--   NO.DOORS, NO.BRUSH_DOORS                the classes of the doors, for all who ask for them
--   NO.DoorPlaces(ent) -> shutPos, shutAng, openPos, openAng | nil     where a door is when shut and when open, wherever it is now; from its parent when it has one, as the game keeps them. nil: no door, or not known
--   NO.IsAt(ent, pos, ang) -> bool          is it there, to a unit or two
-- An entity that is not solid now (a func_brush switched off, a broken pane) never gets here: no trace meets it.

local NO = {}
NavMeshNG.NavObstacle = NO

local BRUSH = {func_wall = true, func_wall_toggle = true, func_brush = true, func_reflective_glass = true, func_monitor = true, func_lod = true, func_conveyor = true}
local BREAKABLE = {func_breakable = true, func_breakable_surf = true}
-- the lists: the inputs that take one away; a class that knows only some of them has its own
local TOGGLED = {func_brush = true, func_wall_toggle = true, func_lod = {"kill"}, "disable", "toggle", "kill"}
local DYNAMIC = {prop_dynamic = true, prop_dynamic_override = true, "break", "disablecollision", "kill"}
-- the spawn flag "motion disabled" of each: the mapper froze it
local PHYSICS = {prop_physics = 8, prop_physics_multiplayer = 8, prop_physics_override = 8, func_physbox = 32768, func_physbox_multiplayer = 32768, "break", "enablemotion", "kill"}
-- what stands on the ground for good: true, or the spawn flag it needs. The canister: "already landed"; one that falls later would leave its hole in the saved mesh before it is there
local STANDS = {item_ammo_crate = true, prop_thumper = true, env_headcrabcanister = 4096}
-- the collision groups a walking body goes through or pushes away
local PASSABLE = {[COLLISION_GROUP_DEBRIS] = true, [COLLISION_GROUP_DEBRIS_TRIGGER] = true, [COLLISION_GROUP_INTERACTIVE_DEBRIS] = true, [COLLISION_GROUP_PASSABLE_DOOR] = true, [COLLISION_GROUP_PUSHAWAY] = true,
	[COLLISION_GROUP_WEAPON] = true, [COLLISION_GROUP_DISSOLVING] = true, [COLLISION_GROUP_WORLD] = true}
local GLASS, HARD_GLASS = 0, 7 -- m_Material of a func_breakable (7 = unbreakable glass)

-- the doors made of brushes, in the order in which they are looked for (momentary_door is func_movelinear under another name), and all of them, as a list and by name. The rooms know three of them only (sv_roomscan.lua)
NO.BRUSH_DOORS = {"func_door_rotating", "func_door", "func_movelinear", "momentary_door"}
NO.DOORS = {"func_door_rotating", "func_door", "func_movelinear", "momentary_door", "prop_door_rotating"}
for _, class in ipairs(NO.DOORS) do NO.DOORS[class] = true end

local SLIDES = {func_door = true, func_movelinear = true, momentary_door = true}
local STARTS_OPEN = 1 -- spawn flag of the old doors

-- "Starts open" (measured): the game swaps the two angles of a func_door_rotating; a func_door keeps its two places and just stands at the second (d2_coast_10, d2_prison_07)
function NO.DoorPlaces(ent)
	local class = ent:GetClass()
	if not NO.DOORS[class] then return nil end

	local pos, ang = ent:GetLocalPos(), ent:GetLocalAngles()

	if SLIDES[class] then
		local shut, open = ent:GetInternalVariable("m_vecPosition1"), ent:GetInternalVariable("m_vecPosition2")
		if not isvector(shut) or not isvector(open) then return nil end

		return shut, ang, open, ang
	end

	local keys = class == "prop_door_rotating" and {"m_angRotationClosed", "m_angRotationOpenForward"} or ent:HasSpawnFlags(STARTS_OPEN) and {"m_vecAngle2", "m_vecAngle1"} or {"m_vecAngle1", "m_vecAngle2"}
	local shut, open = ent:GetInternalVariable(keys[1]), ent:GetInternalVariable(keys[2])
	if not shut then return nil end

	open = open or ang

	-- saved as angles, read as a vector or an angle
	return pos, Angle(shut[1], shut[2], shut[3]), pos, Angle(open[1], open[2], open[3])
end

function NO.IsAt(ent, pos, ang)
	local a = ent:GetAngles()

	return ent:GetPos():DistToSqr(pos) < 4 and math.max(math.abs(math.AngleDifference(a.p, ang.p)), math.abs(math.AngleDifference(a.y, ang.y)), math.abs(math.AngleDifference(a.r, ang.r))) < 2
end

local function breaks(ent, class)
	return (class == "func_breakable_surf" or ent:GetInternalVariable("m_Material") == GLASS) and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 and ent:GetName() == ""
end

function NO.KindOf(ent)
	if not IsValid(ent) then return nil end

	local class = ent:GetClass()

	local kind = BRUSH[class] and "fixed" or BREAKABLE[class] and (breaks(ent, class) and "glass" or "breakable") or nil
	local parent = kind and ent:GetParent()

	if not IsValid(parent) then return kind end

	-- a brush or a pane that another entity carries is what that one is: the leaf of a door (gm_funkis), the cage of a lift (gm_lakeview: it leaves with the lift, it is no wall); in a frame that stays
	-- where it is (a fixed prop, a func_brush) it is itself
	local carrier = NO.KindOf(parent) or NO.IsFixed(parent) and "fixed" or nil

	return carrier == "fixed" and kind or carrier
end

function NO.IsFixed(ent)
	if not IsValid(ent) then return false end

	local class = ent:GetClass()

	if not (DYNAMIC[class] or PHYSICS[class] or STANDS[class]) then return false end
	if not ent:CreatedByMap() or ent:GetSolid() == SOLID_NONE or PASSABLE[ent:GetCollisionGroup()] or IsValid(ent:GetParent()) then return false end
	if DYNAMIC[class] or STANDS[class] == true then return true end
	if STANDS[class] then return ent:HasSpawnFlags(STANDS[class]) end

	local phys = ent:GetPhysicsObject()

	return ent:HasSpawnFlags(PHYSICS[class]) and IsValid(phys) and not phys:IsMotionEnabled()
end

-- does the map itself (its brushes and static props) stop this line
function NO.Wall(from, to)
	return util.TraceLine({start = from, endpos = to, mask = MASK_PLAYERSOLID, filter = function() return false end}).Hit
end

local WEDGE, PLATE, FREE = 6, 24, 16 -- u: a wall this near its edge holds it; narrower or lower than this it shuts nothing; one that leans against a wall has less than this behind it

-- a grate or a board that the mapper did not freeze but set in its hole: thin, a wall at both its sides (gm_born: vent001), and at all four when it lies over a shaft
-- (zs_backrooms). Nobody goes through it before it breaks
local function isWedged(ent, class)
	if not PHYSICS[class] or not ent:CreatedByMap() or ent:GetSolid() == SOLID_NONE or PASSABLE[ent:GetCollisionGroup()] or IsValid(ent:GetParent()) then return false end
	if ent:Health() <= 0 or ent:GetInternalVariable("m_takedamage") == 0 then return false end

	local lo, hi = ent:OBBMins(), ent:OBBMaxs()
	local size = hi - lo
	local axes = {{size.x, ent:GetForward()}, {size.y, ent:GetRight()}, {size.z, ent:GetUp()}}
	table.sort(axes, function(a, b) return a[1] < b[1] end)

	local thin, up = axes[1], math.abs(axes[1][2].z)
	local lies = up > 0.95

	if axes[2][1] < PLATE or thin[1] * 3 > axes[2][1] or up > 0.3 and not lies then return false end

	local mid = ent:LocalToWorld((lo + hi) / 2)

	-- the walls on both sides of its middle along an axis, that far past its edge: both, none, or one
	local function walls(axis, past)
		local to = axis[2] * (axis[1] / 2 + past)

		return NO.Wall(mid, mid + to), NO.Wall(mid, mid - to)
	end

	local function held(axis)
		local a, b = walls(axis, WEDGE)

		return a and b
	end

	local front, back = walls(thin, FREE)

	if front or back then return false end
	if lies then return held(axes[2]) and held(axes[3]) end

	return held(math.abs(axes[2][2].z) < math.abs(axes[3][2].z) and axes[2] or axes[3])
end

-- does it still stand, solid (where: NO.IsAt)
function NO.Holds(ent)
	if not IsValid(ent) or not ent:IsSolid() or ent:IsMarkedForDeletion() then return false end -- in the tick in which it breaks it is still there

	local class = ent:GetClass()

	if class == "func_breakable_surf" and ent:GetInternalVariable("m_bIsBroken") == true then return false end

	return (BREAKABLE[class] or TOGGLED[class]) and NO.KindOf(ent) ~= nil or NO.IsFixed(ent) or isWedged(ent, class)
end

local fired -- of the loaded map, read once
local none = function() return {} end

-- what the outputs of the map do to the things of this name: {[input] = true}
function NO.Fired(name)
	fired = fired or NavMeshNG.Require("NavBsp").MapFired() or none

	return fired(name)
end

-- does the map itself take it away: a wall that a monster or a blast goes through is often one nobody else can break
local function isTaken(ent, class)
	local name = ent:GetName()
	if name == "" then return false end

	local inputs = NO.Fired(name)

	local list = TOGGLED[class] and TOGGLED or DYNAMIC[class] and DYNAMIC or PHYSICS

	for _, input in ipairs(istable(list[class]) and list[class] or list) do
		if inputs[input] then return true end
	end

	return false
end

local TOUCH, PRESSURE = 2, 4 -- spawn flags of a func_breakable: it breaks under the feet

-- one of the map that a player can break, or the map alone when it has a name (sv_navbreak.lua). With navmeshng_navgen_entities 1 a pane that breaks is no obstacle at all
function NO.Breaks(ent)
	if not IsValid(ent) then return false end

	local class = ent:GetClass()

	if not (BREAKABLE[class] or TOGGLED[class] or DYNAMIC[class] or PHYSICS[class]) then return false end
	if not NO.Holds(ent) or not ent:CreatedByMap() then return false end

	if BREAKABLE[class] and ent:GetName() ~= "" and ent:GetInternalVariable("m_takedamage") == 0 then return ent:GetInternalVariable("m_Material") ~= HARD_GLASS end

	return not TOGGLED[class] and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 or isTaken(ent, class)
end

-- is the top of such a thing walked on
function NO.BreaksFloor(ent)
	local class = ent:GetClass()

	if BREAKABLE[class] then return class ~= "func_breakable_surf" and not ent:HasSpawnFlags(TOUCH) and not ent:HasSpawnFlags(PRESSURE) end

	if TOGGLED[class] then return #(ent:GetBrushSurfaces() or {}) > 0 end -- one nobody sees keeps somebody out, it carries nobody

	return not (DYNAMIC[class] and ent:GetName() ~= "")
end

local STEP, WAY, FLAT = 18, 64, 0.7 -- u: no higher than a step, at least this long; how much its top looks up

-- a plank that lies: one that is broken leaves an area over nothing, as folding stairs do, but before that it is the only way (gm_chinatown3)
local function isPlank(ent)
	local size = ent:OBBMaxs() - ent:OBBMins()

	return size.z <= STEP and math.max(size.x, size.y) >= WAY and ent:GetUp().z >= FLAT
end

function NO.IsFloor(ent)
	if not (NO.IsFixed(ent) and DYNAMIC[ent:GetClass()] == true and ent:GetName() == "") then return false end

	return not (ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0) or isPlank(ent)
end

return NO
