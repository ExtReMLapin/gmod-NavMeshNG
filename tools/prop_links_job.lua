-- FPROPS, the MEASURE (agent fprops, 2026-11-28): which solid props the navmesh of the loaded map runs through, and what that costs. Run with gmod-mcp lua_job (realm server, timeout 300)
-- on a map with a mesh (gm_lakeview: the owner's thumper at (-1025, 20, 36), the cars at (-1638, -479, 28), the rail at (23, -22, 192)). An OBSERVATION: it checks nothing.
-- args: {focus = {{x, y, z, r}, ...}, examples = 12, sweep = true}
--   props    every prop_dynamic* / prop_physics* / func_physbox of the map: how many, by class, how many are FIXED (NavMeshNG.NavProps.IsFixed), solid, with a collision group that blocks a walker,
--            on the mesh (an area within its radius), with an area a body does not fit in (the hull at the centre starts inside it); the first `examples` of the fixed ones (model, place, size).
--   links    the pass of sv_navobstacle.lua run with navmeshng_nav_prop_links 1 (NO.Scan): links blocked by a prop, areas marked inside a prop; and with the props off, the same pass (control).
--   focus    for each point {x, y, z, r}: every entity within r (class, model, solid, collision group, fixed?, name), the nav areas within r with their links, and a ring of 12 hull sweeps
--            (26 x 26, 18 to 72 u over the floor, MASK_NPCSOLID) of 70 u from the point: what stops each (the world with its texture, an entity with class and model).
local NP, NO = NavMeshNG.NavProps, NavMeshNG.NavObstacle
local args = job.args or {}
local out = {map = game.GetMap()}
local EXAMPLES = args.examples or 12
local focus = args.focus or {{-1025, 20, 36, 160}, {-1638, -479, 28, 200}, {23, -22, 192, 200}}

local classes = {"prop_dynamic", "prop_dynamic_override", "prop_physics", "prop_physics_multiplayer", "prop_physics_override", "func_physbox", "prop_detail", "prop_static"}
local PASSABLE = {[1] = true, [2] = true, [3] = true, [15] = true, [17] = true}

local function pos(v)
	return string.format("%d %d %d", v.x, v.y, v.z)
end

local function describe(e)
	local phys = e:GetPhysicsObject()
	local mins, maxs = e:OBBMins(), e:OBBMaxs()

	return {
		class = e:GetClass(), model = e:GetModel(), idx = e:EntIndex(), name = e:GetName(), pos = pos(e:GetPos()), size = pos(maxs - mins), solid = e:GetSolid(), group = e:GetCollisionGroup(),
		move = e:GetMoveType(), parent = IsValid(e:GetParent()) and e:GetParent():GetClass() or nil, motion = IsValid(phys) and phys:IsMotionEnabled() or nil, health = e:Health(),
		fixed = NP.IsFixed(e), sf = e:GetSpawnFlags()
	}
end

local saved = {GetConVar("navmeshng_nav_prop_links"):GetString(), GetConVar("navmeshng_nav_entity_links"):GetString()}

local function run()
	NavMeshNG.API.Clear()

	-- 1. the props
	local by, fixedList, all = {}, {}, {}

	for _, class in ipairs(classes) do
		for _, e in ipairs(ents.FindByClass(class)) do
			all[#all + 1] = e
		end
	end

	local st = {total = #all, fixed = 0, solid = 0, blocksWalker = 0, nonFixedPhysics = 0, parented = 0, onMesh = 0, insideAreas = 0, byClass = by}

	for i, e in ipairs(all) do
		local class = e:GetClass()
		by[class] = (by[class] or 0) + 1

		if e:GetSolid() ~= SOLID_NONE then
			st.solid = st.solid + 1

			if not PASSABLE[e:GetCollisionGroup()] then
				st.blocksWalker = st.blocksWalker + 1
			end
		end

		if IsValid(e:GetParent()) then
			st.parented = st.parented + 1
		end

		if NP.IsFixed(e) then
			st.fixed = st.fixed + 1
			local near = navmesh.Find(e:WorldSpaceCenter(), e:OBBMins():Distance(e:OBBMaxs()) / 2 + 40, 300, 300)

			if #near > 0 then
				st.onMesh = st.onMesh + 1
			end

			local inside = 0

			for _, a in ipairs(near) do
				if NP.State.Fits(a:GetCenter(), e) then
					inside = inside + 1
				end
			end

			if inside > 0 then
				st.insideAreas = st.insideAreas + inside
			end

			if #fixedList < EXAMPLES and inside > 0 then
				local d = describe(e)
				d.areasInside = inside
				fixedList[#fixedList + 1] = d
			end
		elseif (class:sub(1, 12) == "prop_physics") and e:GetSolid() ~= SOLID_NONE then
			st.nonFixedPhysics = st.nonFixedPhysics + 1
		end

		if i % 25 == 0 then
			job:step()
		end
	end

	out.props = st
	out.examplesOnMesh = fixedList

	-- 2. the links: the pass with the props off (control) and on
	GetConVar("navmeshng_nav_entity_links"):SetString("1")
	GetConVar("navmeshng_nav_prop_links"):SetString("0")
	NO.Reset()
	job:yield()
	local ctl = NO.Scan()
	out.control = {areas = ctl.areas, links = ctl.links, blocked = ctl.blocked, inside = ctl.inside or 0, glass = ctl.glass, breakable = ctl.breakable, locked = ctl.locked, fixed = ctl.fixed}
	job:yield()
	GetConVar("navmeshng_nav_prop_links"):SetString("1")
	NO.Reset()
	local t0 = SysTime()
	local s = NO.Scan()
	out.withProps = {areas = s.areas, links = s.links, blocked = s.blocked, prop = s.prop or 0, insideAreas = s.inside or 0, scanMs = math.floor((SysTime() - t0) * 1000)}
	out.propLinkExamples = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, b in ipairs(a:GetAdjacentAreas()) do
			local l = NO.Get(a:GetID(), b:GetID())

			if l and l.kind == "prop" and #out.propLinkExamples < EXAMPLES and a:GetID() < b:GetID() then
				out.propLinkExamples[#out.propLinkExamples + 1] = {a = a:GetID(), b = b:GetID(), prop = pos(l.ent:GetPos()), model = l.ent:GetModel()}
			end
		end
	end

	-- 3. the focus points
	local ring = {}
	local hullOut = {}
	local hull = {mask = MASK_NPCSOLID, output = hullOut, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72)}
	out.focus = {}

	for _, f in ipairs(focus) do
		local c = Vector(f[1], f[2], f[3])
		local r = f[4] or 150
		local item = {at = pos(c), ents = {}, areas = {}, ring = {}}

		for _, e in ipairs(ents.FindInSphere(c, r)) do
			local cl = e:GetClass()

			if cl ~= "navmeshng_soldier" and not e:IsPlayer() and cl ~= "viewmodel" and cl:sub(1, 8) ~= "predicted" and cl ~= "env_sprite" and cl ~= "light" then
				local d = describe(e)
				d.dist = math.floor(e:GetPos():Distance(c))
				item.ents[#item.ents + 1] = d
			end
		end

		table.sort(item.ents, function(a, b) return a.dist < b.dist end)

		while #item.ents > 25 do
			table.remove(item.ents)
		end

		for _, a in ipairs(navmesh.Find(c, r, 120, 120)) do
			local links = {}

			for _, b in ipairs(a:GetAdjacentAreas()) do
				local l = NO.Get(a:GetID(), b:GetID())
				links[#links + 1] = b:GetID() .. (l and (":" .. l.kind) or "")
			end

			local ar = NO.GetArea(a:GetID())
			item.areas[#item.areas + 1] = {id = a:GetID(), c = pos(a:GetCenter()), size = pos(a:GetCorner(2) - a:GetCorner(0)), inside = ar and ar.kind or nil, links = links}
		end

		-- the ring: 12 sweeps of 70 u from the point, 2 u over the floor of the nearest area (the spot where the soldier stood)
		for k = 0, 11 do
			local d = Angle(0, k * 30, 0):Forward()
			hull.start, hull.endpos = c + Vector(0, 0, 2), c + d * 70 + Vector(0, 0, 2)
			util.TraceHull(hull)
			local e = hullOut.Entity
			item.ring[#item.ring + 1] = {k * 30, hullOut.StartSolid and "start-solid" or hullOut.Hit and ((IsValid(e) and not e:IsWorld()) and (e:GetClass() .. " " .. tostring(e:GetModel())) or ("world " .. tostring(hullOut.HitTexture))) or "free", math.floor(hullOut.Fraction * 70)}
		end

		out.focus[#out.focus + 1] = item
		job:step()
	end
end

local ok, err = pcall(run)
GetConVar("navmeshng_nav_prop_links"):SetString(saved[1])
GetConVar("navmeshng_nav_entity_links"):SetString(saved[2])

if not ok then
	out.error = tostring(err)
end

return out
