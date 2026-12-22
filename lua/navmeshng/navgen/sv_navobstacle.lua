-- NAVOBSTACLE (2026-12-22): what a map puts in the way of a body besides its own walls: the brush entities nobody walks through and the props fixed in place. The generator's traces (NG.TraceWorld,
-- navmeshng_navgen_entities), the repair and the sliver pass ask through the bridge (B.ObstacleKind, B.PropFixed), which gives the soldier addon's own rule when he is there. Taken from his
-- sv_navobstacle.lua and sv_navprops.lua (GLASS-1, FPROPS): the rule alone, not his path costs nor his pass over the links of a loaded mesh.
--
--   NO.KindOf(ent) -> "glass" | "breakable" | "locked" | "fixed" | nil
--        glass      a pane a shot breaks (navmeshng_navgen_entities 1 lets a body through)      breakable  any other func_breakable: a named window, wood, unbreakable glass
--        locked     a locked func_door / func_door_rotating                                     fixed      a func_wall / func_wall_toggle / func_brush that nothing carries
--        nil        no wall: a door that opens (a prop_door_rotating always does, its lock is a matter of the game: who owns the house), a mover, a player, a prop (below)
--   NO.IsFixed(ent) -> bool   a solid prop that THE MAP made and nobody moves: a prop_dynamic no door or lift carries, a prop_physics the mapper froze. Never one that a player or a script spawned
--        or froze: a mesh is saved, it would keep the hole of a contraption that is gone.
-- An entity that is not solid now (a func_brush switched off, a broken pane) never gets here: no trace meets it.

local NO = {}
NavMeshNG.NavObstacle = NO

local BRUSH = {func_wall = true, func_wall_toggle = true, func_brush = true}
local BREAKABLE = {func_breakable = true, func_breakable_surf = true}
local DOOR = {func_door = true, func_door_rotating = true}
local DYNAMIC = {prop_dynamic = true, prop_dynamic_override = true}
local PHYSICS = {prop_physics = true, prop_physics_multiplayer = true, prop_physics_override = true}
local PASSABLE = {[COLLISION_GROUP_DEBRIS] = true, [COLLISION_GROUP_DEBRIS_TRIGGER] = true, [COLLISION_GROUP_INTERACTIVE_DEBRIS] = true, [COLLISION_GROUP_PASSABLE_DOOR] = true, [COLLISION_GROUP_PUSHAWAY] = true}
local GLASS = 0 -- m_Material of a func_breakable (7 = unbreakable glass)
local MOTION_DISABLED = 8 -- the spawn flag of a prop_physics the mapper froze

local function breaks(ent, class)
	return (class == "func_breakable_surf" or ent:GetInternalVariable("m_Material") == GLASS) and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 and ent:GetName() == ""
end

function NO.KindOf(ent)
	if not IsValid(ent) then return nil end

	local class = ent:GetClass()

	if BREAKABLE[class] then return breaks(ent, class) and "glass" or "breakable" end
	if DOOR[class] then return ent:GetInternalVariable("m_bLocked") == true and "locked" or nil end
	if not BRUSH[class] then return nil end

	-- a brush that another entity carries is what that one is: the leaf of a door (gm_funkis), the cage of a lift (gm_lakeview: it leaves with the lift, it is no wall)
	local parent = ent:GetParent()

	if IsValid(parent) then return NO.KindOf(parent) end

	return "fixed"
end

function NO.IsFixed(ent)
	if not IsValid(ent) then return false end

	local class = ent:GetClass()

	if not (DYNAMIC[class] or PHYSICS[class]) then return false end
	if not ent:CreatedByMap() or ent:GetSolid() == SOLID_NONE or PASSABLE[ent:GetCollisionGroup()] or IsValid(ent:GetParent()) then return false end
	if DYNAMIC[class] then return true end

	local phys = ent:GetPhysicsObject()

	return ent:HasSpawnFlags(MOTION_DISABLED) and IsValid(phys) and not phys:IsMotionEnabled()
end

return NO
