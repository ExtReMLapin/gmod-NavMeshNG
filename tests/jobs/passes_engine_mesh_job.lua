-- THE PASSES ON A MESH THE ENGINE MADE (T04, 2026-12-22): the repair (sv_navrepair.lua) then the slivers (sv_navsliver.lua) on the .nav of the loaded map, as at map load with navmeshng_navboot 0,
-- gmod-mcp lua_job, realm server. In memory only: the .nav is loaded again before each variant and at the end, nothing is written. Variants: "before" = the bridge knows no obstacle (this addon alone up
-- to 2dca878: no brush entity, no fixed prop), "after" = the rule of navgen/sv_navobstacle.lua. The two passes did not change otherwise.
-- For each: the links added and cut by kind, what the spawns reach along the DIRECTED links (areas, floor) on the raw mesh, after the repair, after the slivers. Then the areas the spawns lose
-- with the rule and not without it, and the entities in the areas newly cut off.
-- Also: the areas for a crouched body the slivers cut although it fits there (crouchCut), the links the repair added through a fixed prop (throughProp), the longest frame of the sliced run, and the
-- marks of navgen/sv_navblocked.lua against the engine's own nav_update_blocked (blocked).
-- Args: {variants = {"before", "after"}, list = n (examples kept, 40), mesh = "live" (the mesh in memory as it is, made by the generator: one variant, no reload, the slivers taken back at the end)}.

local opt = job.args or {}
local NR, NSL, B = NavMeshNG.NavRepair, NavMeshNG.NavSliver, NavMeshNG.Bridge
local MAX = opt.list or 40
local out = {map = game.GetMap(), builds = {}}
local ENDS = {"GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}
local function yield() job:step() end
local function str(v) return string.format("%d %d %d", v.x, v.y, v.z) end

local function pristine()
	if opt.mesh == "live" then
		NSL.Undo()
		NR.Reset()

		return
	end

	NR.Reset()
	NSL.Reset()
	navmesh.Reset()
	navmesh.Load()
	job:frames(3)
end

local function spawns()
	local list = {}

	for _, class in ipairs({"info_player_start", "info_player_deathmatch", "info_player_combine", "info_player_rebel", "info_player_terrorist", "info_player_counterterrorist", "gmod_player_start"}) do
		for _, e in ipairs(ents.FindByClass(class)) do
			local a = navmesh.GetNearestNavArea(e:GetPos(), false, 300, false, true)

			if IsValid(a) then list[#list + 1] = a end
		end
	end

	return list
end

-- [area id] = true along the directed links and the ladders, from the areas of list
local function flood(list)
	local seen, stack, n, floor = {}, {}, 0, 0

	local function add(a)
		if IsValid(a) and not seen[a:GetID()] then
			seen[a:GetID()] = true
			stack[#stack + 1] = a
			n = n + 1
			floor = floor + a:GetSizeX() * a:GetSizeY()
		end
	end

	for _, a in ipairs(list) do add(a) end

	while #stack > 0 do
		local a = table.remove(stack)

		for _, b in ipairs(a:GetAdjacentAreas()) do add(b) end

		for _, l in ipairs(a:GetLadders()) do
			add(l:GetBottomArea())

			for _, f in ipairs(ENDS) do add(l[f](l)) end
		end

		yield()
	end

	return seen, {areas = n, floor = math.Round(floor)}
end

local function links()
	local n = 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do n = n + #a:GetAdjacentAreas() yield() end

	return n
end

local function copyRow(l)
	local a, b = navmesh.GetNavAreaByID(l.from), navmesh.GetNavAreaByID(l.to)

	return {from = l.from, to = l.to, kind = l.kind or l.class, a = str(a:GetCenter()), b = str(b:GetCenter())}
end

local function run(name)
	local kind, fixed = B.ObstacleKind, B.PropFixed

	if name == "before" then
		B.ObstacleKind = function() end
		B.PropFixed = function() return false end
	end

	pristine()
	local sp = spawns()
	local r = {areas = navmesh.GetNavAreaCount(), links = links(), spawns = #sp}
	r.raw, r.reachRaw = flood(sp)
	local rep = NR.Run({yield = yield})
	r.repair = {added = rep.added, stairs = rep.stairs, refused = rep.refused, orphans = rep.orphans, skipped = rep.skipped}
	r.repaired, r.reachRepaired = flood(sp)
	r.added = {}

	r.full = table.Copy(NR.Links())

	for i, l in ipairs(NR.Links()) do r.added[i] = copyRow(l) end

	local s = NSL.Run({yield = yield})
	r.sliver = {removed = s.removed, isolate = s.isolate, precise = s.precise, perch = s.perch, steep = s.steep, skipped = s.skipped, bridge = s.stats and s.stats.bridge, tight = s.stats and s.stats.tight, seconds = s.seconds}
	r.after, r.reachAfter = flood(sp)
	r.cut = {}
	r.isolated = {}

	for i, l in ipairs(NSL.Links()) do
		r.cut[i] = copyRow(l)
	end

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if NSL.Marked(a:GetID()) and #a:GetAdjacentAreas() == 0 then r.isolated[a:GetID()] = true end
	end

	B.ObstacleKind, B.PropFixed = kind, fixed

	return r
end

for _, name in ipairs(opt.variants or {"before", "after"}) do out.builds[name] = run(name) end

-- the crouched body in the areas cut off, on the mesh of the last variant
do
	local W = NavMeshNG.Require("NavGen").TraceWorld({entities = 2})
	local last = out.builds[(opt.variants or {"before", "after"})[#(opt.variants or {"before", "after"})]]
	local c = {cut = 0, marked = 0, fits = 0, reachedBefore = 0, list = {}}

	for id in pairs(last.isolated) do
		local a = navmesh.GetNavAreaByID(id)
		local c0, c2 = a:GetCorner(0), a:GetCorner(2)
		local n = 0
		c.cut = c.cut + 1

		for _, p in ipairs(NSL.Points({x0 = c0.x, y0 = c0.y, x1 = c2.x, y1 = c2.y}, NSL.HALF)) do
			if W.fitsLow(p[1], p[2], a:GetZ(Vector(p[1], p[2], 0))) then n = n + 1 end
		end

		local crouch = a:HasAttributes(NAV_MESH_CROUCH)

		if crouch then c.marked = c.marked + 1 end

		if n > NSL.FEW then
			c.fits = c.fits + 1

			if last.repaired[id] then c.reachedBefore = c.reachedBefore + 1 end
			if #c.list < MAX then c.list[#c.list + 1] = string.format("#%d %s, %d x %d u, %d of 9%s", id, str(a:GetCenter()), a:GetSizeX(), a:GetSizeY(), n, crouch and ", NAV_MESH_CROUCH" or "") end
		end

		yield()
	end

	out.crouchCut = c
end

-- the sliced run, as at map load
pristine()
do
	local ok = NSL.Start()
	job:wait(function() return not NSL.Running() end, 300)
	local r = NSL.Result()
	out.sliced = {started = ok, removed = r and r.removed, ticks = r and r.ticks, longestMs = r and math.Round(r.maxTickMs or 0, 1), budgetMs = NavMeshNG.SliceSeconds() * 1000}
end

if opt.mesh == "live" then
	NSL.Undo()
	NSL.Reset()

	for _, r in pairs(out.builds) do r.raw, r.repaired, r.after, r.isolated, r.cut, r.full = nil, nil, nil, nil, nil, nil end

	return out
end

local before, after = out.builds.before, out.builds.after

-- the engine's marks and ours, each on the mesh of the .nav
do
	local NB = NavMeshNG.NavBlocked
	local sets = {}

	for _, who in ipairs({"engine", "ours"}) do
		pristine()

		if who == "engine" then
			RunConsoleCommand("nav_update_blocked")
			job:frames(5)
		else
			local ended
			NB.Cancel()
			NB.Start(navmesh.GetAllNavAreas(), {}, function() ended = true end)
			job:wait(function() return ended end, 120)
		end

		sets[who] = {}

		for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:IsBlocked() then sets[who][a:GetID()] = str(a:GetCenter()) end end
	end

	local b = {engine = table.Count(sets.engine), ours = table.Count(sets.ours), onlyEngine = {}, onlyOurs = {}}

	for id, at in pairs(sets.engine) do if not sets.ours[id] then table.insert(b.onlyEngine, "#" .. id .. " " .. at) end end
	for id, at in pairs(sets.ours) do if not sets.engine[id] then table.insert(b.onlyOurs, "#" .. id .. " " .. at) end end

	out.blocked = b
end

-- the entity a body in the area meets: the nine places of the pass, the entities of the rule only
local res = {}
local hull = {mask = MASK_NPCSOLID, output = res, mins = Vector(-12, -12, 18), maxs = Vector(12, 12, 72), filter = function(e) return not e:IsWorld() and (B.ObstacleKind(e) ~= nil or B.PropFixed(e)) end}

local function inside(a)
	local by, n = {}, 0
	local c0, c2 = a:GetCorner(0), a:GetCorner(2)

	for _, p in ipairs(NSL.Points({x0 = c0.x, y0 = c0.y, x1 = c2.x, y1 = c2.y}, NSL.HALF)) do
		hull.start = Vector(p[1], p[2], a:GetZ(Vector(p[1], p[2], 0)) + 1)
		hull.endpos = hull.start
		util.TraceHull(hull)

		if IsValid(res.Entity) then
			n = n + 1
			by[res.Entity:GetClass() .. "#" .. res.Entity:MapCreationID() .. " " .. (res.Entity:GetModel() or "") .. " at " .. str(res.Entity:GetPos())] = true
		end
	end

	return n, table.GetKeys(by)
end

if before and after then
	local d = {newIsolated = {}, newlyCut = 0, noLongerCut = 0, kinds = {}, lost = {}, lostFloor = 0, lostNotIsolated = 0, repairOnly = {}}
	local was, now = {}, {}

	for _, l in ipairs(before.cut) do was[l.from .. ">" .. l.to] = l.kind end

	for _, l in ipairs(after.cut) do
		now[l.from .. ">" .. l.to] = true

		if not was[l.from .. ">" .. l.to] then
			d.newlyCut = d.newlyCut + 1
			d.kinds[l.kind] = (d.kinds[l.kind] or 0) + 1

			if l.kind ~= "sliver" then d[l.kind] = d[l.kind] or {} table.insert(d[l.kind], l) end
		end
	end

	for k in pairs(was) do if not now[k] then d.noLongerCut = d.noLongerCut + 1 end end

	local ra, rb = {}, {}

	for _, l in ipairs(after.added) do ra[l.from .. ">" .. l.to] = true end

	for _, l in ipairs(before.added) do if not ra[l.from .. ">" .. l.to] then table.insert(d.repairOnly, l) end end

	pristine() -- the areas are the same, the links are the engine's

	-- the links the repair made with the rule that a fixed prop stands across (the body of the repair, the props only)
	d.throughProp = {}
	local wide = {mask = MASK_NPCSOLID, output = res, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72), filter = function(e) return not e:IsWorld() and B.PropFixed(e) end}

	for _, l in ipairs(after.full or {}) do
		local a, b = navmesh.GetNavAreaByID(l.from), navmesh.GetNavAreaByID(l.to)

		if IsValid(a) and IsValid(b) and l.x then
			local p = Vector(l.x, l.y, 0)
			local ca, cb = a:GetCenter(), b:GetCenter()
			local dir = Vector(cb.x - ca.x, cb.y - ca.y, 0)
			local x = math.abs(dir.x) / (a:GetSizeX() + b:GetSizeX()) > math.abs(dir.y) / (a:GetSizeY() + b:GetSizeY())
			dir = x and Vector(dir.x > 0 and 13 or -13, 0, 0) or Vector(0, dir.y > 0 and 13 or -13, 0)
			local pa, pb = p - dir, p + dir
			pa.z, pb.z = a:GetZ(pa) + 1, b:GetZ(pb) + 1
			wide.start, wide.endpos = pa, pb
			util.TraceHull(wide)

			if IsValid(res.Entity) then table.insert(d.throughProp, l.from .. ">" .. l.to .. " at " .. str(pa) .. ": " .. res.Entity:GetClass() .. "#" .. res.Entity:MapCreationID() .. " " .. res.Entity:GetModel()) end
		end
	end

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local id = a:GetID()
		yield()

		if after.isolated[id] and not before.isolated[id] then
			local n, by = inside(a)
			table.insert(d.newIsolated, {id = id, at = str(a:GetCenter()), w = math.Round(a:GetSizeX()), l = math.Round(a:GetSizeY()), n = n, by = by, reached = before.after[id] or false})
		end

		if before.after[id] and not after.after[id] then
			d.lostFloor = d.lostFloor + math.Round(a:GetSizeX() * a:GetSizeY())
			local iso = after.isolated[id] or false

			if not iso then d.lostNotIsolated = d.lostNotIsolated + 1 end

			table.insert(d.lost, {id = id, at = str(a:GetCenter()), w = math.Round(a:GetSizeX()), l = math.Round(a:GetSizeY()), isolated = iso})
		end
	end

	out.against = d
else
	pristine()
end

out.selfLost = {} -- what the sliver pass itself takes from the spawns, areas it did not isolate, for each variant

for name, r in pairs(out.builds) do
	local list = {}
	r.full = nil

	for id in pairs(r.repaired) do
		if not r.after[id] and not r.isolated[id] then
			local a = navmesh.GetNavAreaByID(id)
			list[#list + 1] = {id = id, at = str(a:GetCenter()), w = math.Round(a:GetSizeX()), l = math.Round(a:GetSizeY())}
		end
	end

	table.sort(list, function(x, y) return x.w * x.l > y.w * y.l end)
	out.selfLost[name] = {n = #list, list = {}}

	for i = 1, math.min(#list, MAX) do out.selfLost[name].list[i] = list[i] end

	if not opt.full then r.raw, r.repaired, r.after, r.isolated, r.cut = nil, nil, nil, nil, nil end
end

return out
