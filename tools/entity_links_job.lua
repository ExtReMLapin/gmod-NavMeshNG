-- GLASS-1 part B, the MEASURE: which links of the navmesh of the loaded map cross an entity, and what entity. Run with gmod-mcp lua_job (realm server, timeout 900) on a map that has a
-- .nav: gm_funkis, gm_construct, gm_fugu_lawson, gm_lakeview, d1_trainstation_02 (its mesh is built from the node graph when the map has none). args: {examples = 5, open_test = true,
-- max_doors = 40, sleep = 2.5}. It is an OBSERVATION, not a test: it checks nothing and returns the table of the docs.
--   For every pair of linked areas (GetAdjacentAreas, once per pair) with a gate (the overlap of their edges): a 26 x 26 hull, 18..72 over the floor, is swept across the gate at three
--   places (sv_navobstacle.lua NO.State.Probe, MASK_NPCSOLID, here with a filter that sees every func_* and prop_door* entity). The link is blocked by an entity when no place is free and
--   one hit an entity; the entity is classed:
--     glass            a func_breakable / func_breakable_surf of material glass, no name, alive, that takes damage (the soldier shoots it: sv_doorbash.lua)
--     breakable_other  every other func_breakable* (a named window, wood, metal, unbreakable glass, "only on trigger")
--     door_prop        a prop_door_rotating (the soldier opens it by OpenAwayFrom, or shoots the lock)
--     door_func_locked a func_door / func_door_rotating with m_bLocked
--     door_func        a func_door / func_door_rotating that is not locked: the soldier sends the Open input; the OPEN TEST says whether that is enough (it fires Open on each
--                      such door and sweeps its links again 2.5 s later, then Close)
--     door_leaf        a func_brush parented to a door (the leaf of a door whose own entity is not solid: gm_funkis door_terrace01): it is the door
--     fixed            a func_wall / func_brush / func_wall_toggle with no door as parent
--     other            another func_* that is solid (a mover, a button, a physbox)
--   world: no place is free and none hit an entity: the world blocks it (NavClear's matter, counted only).
-- Returns per map: areas, links, swept, free, world, by kind, the examples (area ids, position, class, name, targetname, spawnflags, locked, state), the open test, and the two known
-- funkis cases (the pane at -624 -1140, the door at -100 -1028) when the map is gm_funkis. The pass of sv_navobstacle.lua (NO.Scan, the soldier's own kinds) is run too, to compare.

local NO = NavMeshNG.NavObstacle
local args = job.args or {}
local out = {map = game.GetMap()}
local EXAMPLES = args.examples or 5

local OTHER_SOLID = {func_movelinear = true, func_tracktrain = true, func_rotating = true, func_button = true, func_physbox = true, func_rot_button = true, func_conveyor = true, func_lod = false}

local realFilter, realKind = NO.State.Filter, NO.State.Kind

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
			-- the leaf of a door (the door itself is NOT SOLID, its glass is this brush parented to it: gm_funkis door_terrace01)
			return parent:GetInternalVariable("m_bLocked") == true and "door_leaf_locked" or "door_leaf"
		end

		return "fixed"
	end

	if ent:GetSolid() ~= SOLID_NONE and ent:GetCollisionGroup() ~= COLLISION_GROUP_DEBRIS then
		return "other"
	end

	return nil
end

local function describe(ent, a, b)
	local p = ent:GetPos()

	return {
		class = ent:GetClass(),
		name = ent:GetName(),
		index = ent:EntIndex(),
		model = ent:GetModel(),
		pos = string.format("%d %d %d", p.x, p.y, p.z),
		areas = {a:GetID(), b:GetID()},
		sf = ent:GetSpawnFlags(),
		locked = ent:GetInternalVariable("m_bLocked"),
		state = ent:GetInternalVariable("m_toggle_state") or ent:GetInternalVariable("m_eDoorState"),
		material = ent:GetInternalVariable("m_Material"),
		health = ent:Health()
	}
end

local ok, err = pcall(function()
	NavMeshNG.API.Clear()

	local areas = navmesh.GetAllNavAreas()
	out.areas = #areas
	local by, examples, doors = {}, {}, {}
	local links, swept, free, world = 0, 0, 0, 0
	local seen = {}
	local blocked = {}

	for i, a in ipairs(areas) do
		local ia = a:GetID()

		for _, b in ipairs(a:GetAdjacentAreas()) do
			local ib = b:GetID()
			local key = math.min(ia, ib) * 16777216 + math.max(ia, ib)

			if not seen[key] then
				seen[key] = true
				links = links + 1
				local samples = NO.State.Probe(a, b)

				if samples then
					swept = swept + 1
					local verdict = NO.Judge(samples)

					if verdict then
						-- the leaf of a door is counted as the door (its parent), the open test fires Open at that
						if verdict.kind == "door_leaf" or verdict.kind == "door_leaf_locked" then
							verdict.ent = verdict.ent:GetParent()
						end

						by[verdict.kind] = (by[verdict.kind] or 0) + 1
						examples[verdict.kind] = examples[verdict.kind] or {}

						if #examples[verdict.kind] < EXAMPLES then
							examples[verdict.kind][#examples[verdict.kind] + 1] = describe(verdict.ent, a, b)
						end

						blocked[#blocked + 1] = {a = a, b = b, kind = verdict.kind, ent = verdict.ent}

						if verdict.kind:sub(1, 5) == "door_" and verdict.kind ~= "door_prop" then
							doors[verdict.ent] = (doors[verdict.ent] or 0) + 1
						end
					else
						local isFree = false

						for _, s in ipairs(samples) do
							if s.what == "free" then
								isFree = true
							end
						end

						if isFree then free = free + 1 else world = world + 1 end
					end
				end
			end
		end

		if i % 40 == 0 then
			job:step()
			job:progress(i, #areas, "links")
		end
	end

	out.links, out.swept, out.free, out.world, out.byKind = links, swept, free, world, by
	out.examples = examples
	out.blockedTotal = #blocked

	-- the entities that block a link, once each
	local ents_ = {}

	for _, l in ipairs(blocked) do
		local d = ents_[l.ent]

		if not d then
			d = {kind = l.kind, n = 0, desc = describe(l.ent, l.a, l.b)}
			ents_[l.ent] = d
		end

		d.n = d.n + 1
	end

	local distinct = {}

	for _, d in pairs(ents_) do
		distinct[d.kind] = (distinct[d.kind] or 0) + 1
	end

	out.distinctEntities = distinct

	-- the two known cases of funkis
	if game.GetMap() == "gm_funkis" then
		local cases = {}

		for _, l in pairs(blocked) do
			local p = l.ent:GetPos()

			if p:Distance(Vector(-624, -1140, 72)) < 200 or p:Distance(Vector(-100, -1028, 76)) < 150 then
				cases[#cases + 1] = {kind = l.kind, class = l.ent:GetClass(), name = l.ent:GetName(), pos = string.format("%d %d %d", p.x, p.y, p.z), areas = {l.a:GetID(), l.b:GetID()}}
			end
		end

		out.funkisCases = cases
	end

	-- the OPEN TEST: fire Open at each func_door* that blocks a link and sweep its links again
	if args.open_test ~= false then
		local test = {tried = 0, opened = 0, locked = 0, list = {}}
		local n = 0

		for door, count in pairs(doors) do
			n = n + 1

			if n > (args.max_doors or 40) then
				break
			end

			if IsValid(door) then
				local entry = {name = door:GetName(), class = door:GetClass(), pos = tostring(door:GetPos()), links = count, locked = door:GetInternalVariable("m_bLocked") == true, sf = door:GetSpawnFlags()}

				if entry.locked then
					test.locked = test.locked + 1
				else
					test.tried = test.tried + 1
					local before = door:GetInternalVariable("m_toggle_state")
					door:Fire("Open", "", 0)
					job:sleep(args.sleep or 2.5)
					entry.state = {before, door:GetInternalVariable("m_toggle_state")}
					-- are its links crossable now?
					local freed = 0

					for _, l in ipairs(blocked) do
						if l.ent == door then
							local again = NO.Judge(NO.State.Probe(l.a, l.b) or {})

							if not again then
								freed = freed + 1
							end
						end
					end

					entry.freed = freed
					entry.opens = freed > 0

					if entry.opens then
						test.opened = test.opened + 1
					end

					door:Fire("Close", "", 0)
				end

				test.list[#test.list + 1] = entry
			end
		end

		out.openTest = test
	end

	-- the soldier's own pass on the same mesh (the kinds the path cost uses)
	NO.State.Filter, NO.State.Kind = realFilter, realKind
	NO.Reset()
	local t0 = SysTime()
	local st = NO.Scan()
	out.pass = {links = st.links, blocked = st.blocked, glass = st.glass, breakable = st.breakable, locked = st.locked, fixed = st.fixed, ms = math.Round((SysTime() - t0) * 1000)}
end)

NO.State.Filter, NO.State.Kind = realFilter, realKind

if not ok then
	error(tostring(err) .. "\n" .. util.TableToJSON(out), 0)
end

return out
