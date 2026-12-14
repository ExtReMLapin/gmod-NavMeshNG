-- GLASS-1 part B (3): does OUR generator (lua/navmeshng/navgen/sv_navgen.lua) see the entities? Run with gmod-mcp lua_job (realm server, timeout 900) on a map with entity links (gm_funkis).
--   step 1 (cheap): every link the stock mesh has through an entity (the pass of sv_navobstacle.lua) is swept with the generator's own sweep (NG.TraceWorld().sweep: the same hull, the
--           mask MASK_NPCSOLID_BRUSHONLY; with args.entities = 1 or 2 the option `opt.entities` of NG.TraceWorld: the entity-aware mask, 1 = what no soldier crosses, 2 = glass too) at the
--           middle of the gate. Counted: how many the generator calls blocked ("sees") and how many free ("misses": a link it would make).
--   step 2 is tools/navgen_build_job.lua with args {replace = true, entities = 0 | 1 | 2}: the generator builds a whole mesh in memory, then tools/entity_links_job.lua counts
--   the links through entities of THE BUILT mesh (a map_load gives the stock one back).
--   args: {entities = false | 1 | 2, all = false}.

local A = job.args or {}
local NO = NavMeshNG.NavObstacle
local realFilter, realKind = NO.State.Filter, NO.State.Kind
local NG = NavMeshNG.NavGen

if not NG then
	NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
	NG = NavMeshNG.NavGen
end

local out = {map = game.GetMap(), entities = A.entities}

local function box(area)
	local c0, c2 = area:GetCorner(0), area:GetCorner(2)

	return {x0 = math.min(c0.x, c2.x), y0 = math.min(c0.y, c2.y), x1 = math.max(c0.x, c2.x), y1 = math.max(c0.y, c2.y)}
end

-- the generator's sweep at the middle of the gate of a link
local function genSweeps(W, a, b)
	local axis, fixed, lo, hi = NavMeshNG.NavClear.Edge(box(a), box(b))

	if not axis then
		return nil
	end

	local A_, B_ = box(a), box(b)
	local mid = (lo + hi) / 2
	local forward, x0, y0, x1, y1

	if axis == "y" then
		forward = (B_.x0 + B_.x1) >= (A_.x0 + A_.x1) and 1 or -1
		x0, y0, x1, y1 = fixed - 20 * forward, mid, fixed + 20 * forward, mid
	else
		forward = (B_.y0 + B_.y1) >= (A_.y0 + A_.y1) and 1 or -1
		x0, y0, x1, y1 = mid, fixed - 20 * forward, mid, fixed + 20 * forward
	end

	local za = a:GetZ(Vector(x0, y0, 0))
	local zb = b:GetZ(Vector(x1, y1, 0))

	if math.abs(za - zb) > 60 then
		return nil
	end

	return W.sweep(x0, y0, za, x1, y1, zb)
end

local function count(tag)
	local st = NO.Scan()
	local kinds = {}

	for k, v in pairs(st) do
		if k ~= "areas" and k ~= "links" and k ~= "blocked" then
			kinds[k] = v
		end
	end

	local res = {links = st.links, blocked = st.blocked, glass = st.glass, breakable = st.breakable, locked = st.locked, fixed = st.fixed, kinds = kinds}
	out[tag] = res

	return res
end

-- args.all = true: the pass sees every func_* and prop_door* entity and names doors and door leaves too (the same overrides as entity_links_job.lua), so the doors are counted
if A.all then
	NO.State.Filter = function(ent)
		if ent:IsWorld() then
			return true
		end

		local class = ent:GetClass()

		return class:sub(1, 5) == "func_" or class == "prop_door_rotating"
	end

	NO.State.Kind = function(ent)
		local class = ent:GetClass()

		if class == "func_breakable" or class == "func_breakable_surf" then
			return NavMeshNG.DoorBash.MayForce(ent) and "glass" or "breakable_other"
		end

		if class == "prop_door_rotating" then
			return "door_prop"
		end

		if class == "func_door" or class == "func_door_rotating" then
			return ent:GetInternalVariable("m_bLocked") == true and "door_func_locked" or "door_func"
		end

		if class == "func_wall" or class == "func_brush" or class == "func_wall_toggle" then
			local parent = ent:GetParent()

			if IsValid(parent) and (parent:GetClass() == "func_door" or parent:GetClass() == "func_door_rotating" or parent:GetClass() == "prop_door_rotating") then
				return "door_leaf"
			end

			return "fixed"
		end

		return nil
	end
end

-- step 1
count("stock")
local W = NG.TraceWorld({entities = A.entities})
local sees, misses, none = 0, 0, 0
local byKind = {}
local n = 0

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	for _, b in ipairs(a:GetAdjacentAreas()) do
		local l = NO.Get(a:GetID(), b:GetID())

		if l and a:GetID() < b:GetID() then
			local free = genSweeps(W, a, b)
			local k = byKind[l.kind] or {sees = 0, misses = 0, none = 0}
			byKind[l.kind] = k

			if free == nil then
				none = none + 1
				k.none = k.none + 1
			elseif free then
				misses = misses + 1
				k.misses = k.misses + 1
			else
				sees = sees + 1
				k.sees = k.sees + 1
			end
		end
	end

	n = n + 1

	if n % 100 == 0 then
		job:step()
	end
end

out.sweep = {linksChecked = sees + misses + none, generatorSees = sees, generatorMisses = misses, noGate = none, byKind = byKind}

NO.State.Filter, NO.State.Kind = realFilter, realKind

return out
