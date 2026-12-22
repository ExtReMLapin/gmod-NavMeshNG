-- The entities the generator treats as walls on a REAL map (NAVOBSTACLE, 2026-12-22; lua/navmeshng/navgen/sv_navobstacle.lua), gmod-mcp lua_job, realm server. The mesh is built twice IN MEMORY
-- (nothing is saved, no cache read or written): "before" = the generator sees no entity (the bridge answers nothing, as it did alone), "after" = the rule. For each mesh, as generated: the links whose gate a body cannot
-- cross because of a solid entity (classed here from the entity alone, not by the rule), the pieces of the mesh, the areas that stand on an entity; after the sliver pass (sv_navsliver.lua, which follows a generation): the pieces, the doors nobody locked with both sides joined; then what
-- the second mesh lost and gained. Args: {cell = 13 | 26, variants = {"before", "after"}, list = n (examples kept, 12)}.

local opt = job.args or {}
local NP, B = NavMeshNG.NavPrep, NavMeshNG.Bridge
local MAX = opt.list or 12
local out = {map = game.GetMap(), builds = {}}
local PASSABLE = {[1] = true, [2] = true, [3] = true, [15] = true, [17] = true}
local DOOR = {func_door = true, func_door_rotating = true, prop_door_rotating = true}
local HALF, REACH = 13, 20

-- what a solid entity is, or nil when it is no wall (it opens, it moves, a player pushes it)
local function kindOf(e)
	local class = e:GetClass()
	local parent = e:GetParent()

	if DOOR[class] then return class ~= "prop_door_rotating" and e:GetInternalVariable("m_bLocked") == true and "locked " .. class or nil end
	if IsValid(parent) then return DOOR[parent:GetClass()] and kindOf(parent) or nil end
	if string.sub(e:GetModel() or "", 1, 1) == "*" then return class end

	if string.StartWith(class, "prop_") and e:CreatedByMap() and not PASSABLE[e:GetCollisionGroup()] then
		local phys = e:GetPhysicsObject()

		if string.StartWith(class, "prop_dynamic") or (string.StartWith(class, "prop_physics") and IsValid(phys) and not phys:IsMotionEnabled()) then return class end
	end
end

local res = {}
local hull = {mask = MASK_NPCSOLID, output = res, mins = Vector(-HALF, -HALF, 18), maxs = Vector(HALF, HALF, 72), filter = function(e) return e:IsWorld() or kindOf(e) ~= nil end}

local function blocker(a, b, ax, ay, bx, by)
	local za, zb = a:GetZ(Vector(ax, ay, 0)), b:GetZ(Vector(bx, by, 0))

	if math.abs(za - zb) > 60 then return nil end

	hull.start, hull.endpos = Vector(ax, ay, za + 1), Vector(bx, by, zb + 1)
	util.TraceHull(hull)

	if not (res.Hit or res.StartSolid) then return "free" end

	-- an area for a crouched body
	if a:HasAttributes(NAV_MESH_CROUCH) or b:HasAttributes(NAV_MESH_CROUCH) then
		local e = res.Entity
		hull.maxs = Vector(HALF, HALF, 45)
		util.TraceHull(hull)
		hull.maxs = Vector(HALF, HALF, 72)

		if not (res.Hit or res.StartSolid) then return "free" end

		return IsValid(e) and e or "world"
	end

	return IsValid(res.Entity) and res.Entity or "world"
end

-- the entity that closes the link a -> b: sweeps across the shared edge, 6 u apart, none free and one stopped by an entity
local function crossed(a, b)
	local a0, a2, b0, b2 = a:GetCorner(0), a:GetCorner(2), b:GetCorner(0), b:GetCorner(2)
	local x0, x1, y0, y1 = math.max(a0.x, b0.x), math.min(a2.x, b2.x), math.max(a0.y, b0.y), math.min(a2.y, b2.y)
	local alongX = x1 - x0 > y1 - y0
	local lo, hi = alongX and x0 or y0, alongX and x1 or y1

	if hi - lo < 1 then return nil end

	local at = alongX and (y0 + y1) / 2 or (x0 + x1) / 2
	-- from REACH u inside a to REACH u inside b, never beyond the middle of a narrow area (what is behind it is not the link's affair)
	local ca, cb = alongX and a:GetCenter().y or a:GetCenter().x, alongX and b:GetCenter().y or b:GetCenter().x
	local from, to = at + math.Clamp(ca - at, -REACH, REACH), at + math.Clamp(cb - at, -REACH, REACH)
	lo, hi = lo + HALF, hi - HALF

	if hi < lo then lo, hi = (lo + hi) / 2, (lo + hi) / 2 end

	local first

	-- a door may be anywhere along the edge
	for t = lo, hi, 6 do
		local hit

		if alongX then hit = blocker(a, b, t, from, t, to) else hit = blocker(a, b, from, t, to, t) end

		if hit == "free" then return nil end
		if hit and (not first or first == "world") then first = hit end
	end

	return first
end

local function count(t, k) t[k] = (t[k] or 0) + 1 end
local function str(v) return string.format("%d %d %d", v.x, v.y, v.z) end

local function nearest(p, flat, up)
	local best, bestD

	for _, a in ipairs(navmesh.FindInBox(p - Vector(flat, flat, up), p + Vector(flat, flat, up))) do
		local c = a:GetClosestPointOnArea(p)
		local d = c:DistToSqr(p)

		if c:Distance2D(p) <= flat and math.abs(c.z - p.z) <= up and (not bestD or d < bestD) then best, bestD = a, d end
	end

	return best
end

local closed = {} -- the links an entity closes: not a way through a door

local function joined(a, b, hops)
	local seen, front = {[a:GetID()] = true}, {a}

	for _ = 1, hops do
		local nxt = {}

		for _, x in ipairs(front) do
			for _, n in ipairs(x:GetAdjacentAreas()) do
				if not closed[x:GetID() .. " " .. n:GetID()] then
					if n == b then return true end
					if not seen[n:GetID()] then seen[n:GetID()] = true nxt[#nxt + 1] = n end
				end
			end
		end

		front = nxt
	end

	return a == b
end

-- each door that opens: the floor on both sides, 40 u from its middle, joined within 8 links no entity closes
local function doors(r)
	r.doors = {}

	for _, e in ipairs(ents.GetAll()) do
		if DOOR[e:GetClass()] and not kindOf(e) then
			local mn, mx = e:WorldSpaceAABB()
			local c = (mn + mx) / 2
			local side = mx.x - mn.x < mx.y - mn.y and Vector(40, 0, 0) or Vector(0, 40, 0)
			local foot = Vector(c.x, c.y, mn.z)
			local a, b = nearest(foot + side, 30, 40), nearest(foot - side, 30, 40)
			r.doors[e:MapCreationID()] = {ent = e:GetClass(), at = str(foot), state = not (a and b) and "a side has no area" or joined(a, b, 8) and "joined" or "CUT"}
		end
	end
end

local line = {mask = MASK_NPCSOLID, filter = function(e) return e:IsWorld() or e:GetSolid() ~= SOLID_NONE and not DOOR[e:GetClass()] end}

local function standsOn(a)
	local c = a:GetCenter()
	line.start, line.endpos = c + Vector(0, 0, 20), c - Vector(0, 0, 30)
	local tr = util.TraceLine(line)

	return tr.Hit and IsValid(tr.Entity) and tr.Entity or nil
end

local function build(name)
	local kind, fixed = B.ObstacleKind, B.PropFixed

	if name == "before" then
		B.ObstacleKind = function() end
		B.PropFixed = function() return false end
	end

	local res2, why, ended
	local ok, busy = NP.Start({replace = true, cell = opt.cell, cacheRead = false, cacheWrite = false}, function(r, w) res2, why, ended = r, w, true end)

	if ok then job:wait(function() return ended end, 900) end

	local function restore() B.ObstacleKind, B.PropFixed = kind, fixed end

	if not res2 then restore() end
	if not res2 then return {error = why or busy or "no answer"} end

	local r = {cell = res2.cell, areas = res2.areas, seconds = math.Round(res2.seconds, 1), links = 0, crossed = 0, crossedWorld = 0, by = {}, examples = {}, on = {}, onList = {}, bigPieces = {}}
	local sizes = NavMeshNG.Bridge.ownFallback.PieceSizes()
	local pieces, floor = {}, 0
	r.points = {}
	closed = {}

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local size = sizes[a:GetID()]
		local surface = a:GetSizeX() * a:GetSizeY()
		pieces[size] = (pieces[size] or 0) + 1
		floor = floor + surface
		r.points[i] = {a:GetCenter(), size, surface}

		for _, b in ipairs(a:GetAdjacentAreas()) do
			r.links = r.links + 1
			local e = crossed(a, b)

			if e == "world" then
				r.crossedWorld = r.crossedWorld + 1 -- for comparison: what the same test says of the map's own walls
			elseif e then
				r.crossed = r.crossed + 1
				closed[a:GetID() .. " " .. b:GetID()] = true
				count(r.by, kindOf(e))

				if #r.examples < MAX then r.examples[#r.examples + 1] = kindOf(e) .. " #" .. e:MapCreationID() .. ": " .. str(a:GetCenter()) .. " -> " .. str(b:GetCenter()) end
			end
		end

		local e = standsOn(a)

		if e then
			count(r.on, e:GetClass())

			if #r.onList < MAX * 2 then r.onList[#r.onList + 1] = string.format("%s #%d %s, %d x %d u at %s, piece of %d", e:GetClass(), e:MapCreationID(), e:GetModel() or "", a:GetSizeX(), a:GetSizeY(), str(a:GetCenter()), size) end
		end

		if i % 50 == 0 then job:step() end
	end

	r.floor = math.Round(floor)
	r.pieces = 0
	local list = {}

	for size, n in pairs(pieces) do
		r.pieces = r.pieces + n / size
		list[#list + 1] = {size, n / size}
	end

	table.sort(list, function(x, y) return x[1] > y[1] end)

	for i = 1, math.min(#list, 6) do r.bigPieces[i] = list[i][1] .. " areas x " .. list[i][2] end

	-- the pass that follows a generation at the map's start (sv_navsliver.lua) asks the same rule: what it cuts, and the pieces left
	NavMeshNG.NavSliver.Reset()
	local ns = NavMeshNG.NavSliver.Run({yield = function() job:step() end})
	restore()
	r.sliver = {removed = ns.removed, isolate = ns.isolate, perch = ns.perch, steep = ns.steep, skipped = ns.skipped}
	sizes = NavMeshNG.Bridge.ownFallback.PieceSizes()
	r.main, r.sliver.pieces = 0, 0

	for _, size in pairs(sizes) do r.main, r.sliver.pieces = math.max(r.main, size), r.sliver.pieces + 1 / size end

	r.sliver.pieces, r.sliver.main = math.Round(r.sliver.pieces), r.main

	for i, a in ipairs(navmesh.GetAllNavAreas()) do r.points[i][2] = sizes[a:GetID()] end

	doors(r)
	r.doorStates = {}

	for _, d in pairs(r.doors) do count(r.doorStates, d.state) end

	return r
end

-- the entity a standing body at p meets, or nil
local function inside(p)
	hull.start, hull.endpos = p + Vector(0, 0, 1), p + Vector(0, 0, 1)
	util.TraceHull(hull)

	return (res.Hit or res.StartSolid) and IsValid(res.Entity) and res.Entity or nil
end

-- their runs of the map's start would fall in the middle of this
NavMeshNG.NavSliver.Reset()
NavMeshNG.NavRepair.Reset()

local last

for _, name in ipairs(opt.variants or {"before", "after"}) do
	local r = build(name)
	out.builds[name] = r

	if r.error then break end

	-- against the mesh before: its areas in memory are gone, its points are not
	if last then
		local d = {lost = 0, lostFloor = 0, lostBy = {}, cutOff = 0, cutFloor = 0, cutList = {}, doorsCut = {}, doorsJoined = 0, lostList = {}}
		local sizes = NavMeshNG.Bridge.ownFallback.PieceSizes()

		for i, p in ipairs(last.points) do
			local a = nearest(p[1], 30, 30)

			if not a then
				d.lost, d.lostFloor = d.lost + 1, d.lostFloor + math.Round(p[3])
				local e = inside(p[1])
				count(d.lostBy, e and kindOf(e) or "nothing there")

				if not e and #d.lostList < MAX then d.lostList[#d.lostList + 1] = str(p[1]) .. " (piece of " .. p[2] .. ")" end
			elseif p[2] == last.main and sizes[a:GetID()] ~= r.main then
				d.cutOff, d.cutFloor = d.cutOff + 1, d.cutFloor + math.Round(p[3])

				if #d.cutList < MAX then d.cutList[#d.cutList + 1] = str(p[1]) .. " now in a piece of " .. sizes[a:GetID()] end
			end

			if i % 100 == 0 then job:step() end
		end

		for id, door in pairs(last.doors) do
			local now = r.doors[id]

			if door.state == "joined" and now and now.state ~= "joined" then d.doorsCut[#d.doorsCut + 1] = door.ent .. " at " .. door.at .. ": " .. now.state end
			if door.state ~= "joined" and now and now.state == "joined" then d.doorsJoined = d.doorsJoined + 1 end
		end

		r.against = d
	end

	last = r
end

for _, r in pairs(out.builds) do r.points, r.doors = nil, nil end

return out
