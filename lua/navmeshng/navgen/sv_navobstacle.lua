-- NAVOBSTACLE (2026-12-22): what a map puts in the way of a body besides its own walls: the brush entities nobody walks through and the props fixed in place. The generator's traces (NG.TraceWorld,
-- navmeshng_navgen_entities), the repair and the sliver pass ask through the bridge (B.ObstacleKind, B.PropFixed). It decides with the soldier addon there too: the mesh is saved and cached, it must not
-- depend on who is installed. Taken from his sv_navobstacle.lua and sv_navprops.lua (GLASS-1, FPROPS): the rule alone, not his path costs nor his pass over the links of a loaded mesh.
--
--   NO.KindOf(ent) -> "glass" | "breakable" | "locked" | "fixed" | nil
--        glass      a pane a shot breaks (navmeshng_navgen_entities 1 lets a body through)      breakable  any other func_breakable: a named window, wood, unbreakable glass
--        locked     a locked func_door / func_door_rotating                                     fixed      a func_wall, func_brush, mirror, monitor...: a brush that stays where it is
--        nil        no wall: a door that opens (a prop_door_rotating always does, its lock is a matter of the game: who owns the house), a mover, a player, a prop (below)
--   NO.IsFixed(ent) -> bool   a solid prop that THE MAP made and nobody moves: a prop_dynamic no door or lift carries, a prop_physics or func_physbox the mapper froze. Never one that a player or a script spawned
--        or froze: a mesh is saved, it would keep the hole of a contraption that is gone.
--   NO.IsFloor(ent) -> bool   such a prop that is walked on too (owner, 2026-12-29: a boat): a prop_dynamic with no name (the map cannot move it nor take it away) that does not break, or that is a plank. Not a frozen physics prop: a physgun
--        lets it go, and its area would hang in the air.
-- An entity that is not solid now (a func_brush switched off, a broken pane) never gets here: no trace meets it.

local NO = {}
NavMeshNG.NavObstacle = NO

local BRUSH = {func_wall = true, func_wall_toggle = true, func_brush = true, func_reflective_glass = true, func_monitor = true, func_lod = true, func_conveyor = true}
local BREAKABLE = {func_breakable = true, func_breakable_surf = true}
local DOOR = {func_door = true, func_door_rotating = true}
local DYNAMIC = {prop_dynamic = true, prop_dynamic_override = true}
-- the spawn flag "motion disabled" of each: the mapper froze it
local PHYSICS = {prop_physics = 8, prop_physics_multiplayer = 8, prop_physics_override = 8, func_physbox = 32768, func_physbox_multiplayer = 32768}
-- the collision groups a walking body goes through or pushes away
local PASSABLE = {[COLLISION_GROUP_DEBRIS] = true, [COLLISION_GROUP_DEBRIS_TRIGGER] = true, [COLLISION_GROUP_INTERACTIVE_DEBRIS] = true, [COLLISION_GROUP_PASSABLE_DOOR] = true, [COLLISION_GROUP_PUSHAWAY] = true,
	[COLLISION_GROUP_WEAPON] = true, [COLLISION_GROUP_DISSOLVING] = true, [COLLISION_GROUP_WORLD] = true}
local GLASS = 0 -- m_Material of a func_breakable (7 = unbreakable glass)

local function breaks(ent, class)
	return (class == "func_breakable_surf" or ent:GetInternalVariable("m_Material") == GLASS) and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 and ent:GetName() == ""
end

function NO.KindOf(ent)
	if not IsValid(ent) then return nil end

	local class = ent:GetClass()

	if DOOR[class] then return ent:GetInternalVariable("m_bLocked") == true and "locked" or nil end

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

	if not (DYNAMIC[class] or PHYSICS[class]) then return false end
	if not ent:CreatedByMap() or ent:GetSolid() == SOLID_NONE or PASSABLE[ent:GetCollisionGroup()] or IsValid(ent:GetParent()) then return false end
	if DYNAMIC[class] then return true end

	local phys = ent:GetPhysicsObject()

	return ent:HasSpawnFlags(PHYSICS[class]) and IsValid(phys) and not phys:IsMotionEnabled()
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
