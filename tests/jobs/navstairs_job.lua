-- NM-18 STAIRCASE VERIFICATION (agent fmeshfix, 2026-11-27; the owner: "I want the stairs not to be broken"). On the loaded map, on the ENGINE's mesh and on OUR generated mesh:
--   1. FIND every staircase (NavMeshNG.NavStairs.Detect: a group of 3 areas or more that touch, climb 12 u or more, with step edges: the lint's `stairs` class, the STAIRS attribute, or risers of 6 to 30 u
--      between treads at most 40 u deep);
--   2. CHECK each: touching treads left unlinked (the lint with the repair's body walk: a free sweep is a defect, "nofloor" = an area that floats over nothing), treads that overlap another, a walk up and
--      a walk down over the flight's own links that a soldier takes (a link that climbs over 18 u is not one), and a PATH by the soldier's own function (NavMeshNG.Nav.Compute: its path cost, the blocked-links
--      memory, the jump limits) from the bottom to the top and back;
--   3. WALK it: a soldier (NavMeshNG.Nav.MoveTo) from the bottom area to the top area and back, arriving within path length / 220 x 1.5 + 3 s (no stall). A flight that fails a check is a finding.
-- A riser over the soldier's step (18 u) is a fact of the map: counted `steep` with its height, not a failure.
-- args: mode "engine" (default: the map's own mesh, before and after the runtime repair) | "generated" (our generator, the product's NM-16 settings, `generate replace`) | "both"
--       maxWalk (12): flights walked each way (every flight that failed a check first, then evenly spread ones); walkAll (false); tag; flightsMax (3000 listed)
-- Output: data/navmeshng_navstairs/<map>_<mode>_<tag>_<stamp>.json (every flight with its checks) and the per-mesh table. The engine's mesh is put back at the end; nothing is written to maps/.
-- The job asserts nothing about the numbers (it measures); it fails only on a Lua error or when an engine mesh cannot be restored.

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

if navmesh.GetNavAreaCount() == 0 then
	return {skipped = true, why = "the map has no navigation mesh"}
end

include("navmeshng/sv_jobutil.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navstairs.lua")

local args = job.args or {}
local U, NR, NL, NP = NavMeshNG.JobUtil, NavMeshNG.NavRepair, NavMeshNG.NavLint, NavMeshNG.NavPrep
local X = CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()
local cvars = U.Cvars()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local MAP = game.GetMap()
local out = {map = MAP, stamp = os.date("%Y%m%d-%H%M%S"), args = args, meshes = {}}
local NEW = {navmeshng_navgen_decomp = "best", navmeshng_navgen_edge_rows = 1, navmeshng_navgen_merge = 1, navmeshng_navgen_touch_links = 1, navmeshng_navgen_relink = 1, navmeshng_navgen_shift_hold = 1,
	navmeshng_navgen_prune_local = 2}
local RUN_SPEED = 220

local function yield() job:step() end

local function areaOf(id) return navmesh.GetNavAreaByID(id) end

local probe, ppath

-- the soldier's own path (NavMeshNG.Nav.Compute) between two points: ok, length
local function soldierPath(from, to)
	probe:SetPos(from + Vector(0, 0, 4))
	probe.loco:ClearStuck()
	job:frames(2) -- the engine updates a NextBot's last known nav area a frame after it moved: a path asked in the same frame starts from the old one

	local good = NavMeshNG.Nav.Compute(probe, ppath, to)

	good = good and ppath:GetEnd():Distance(to) <= 124 -- as NavMeshNG.Nav.MoveTo: the walk tolerance (24) + 100 u off the area

	return good and true or false, good and ppath:GetLength() or nil
end

-- a real walk: spawn at `from`, MoveTo `to`; the result, the seconds, the distance left
local function walk(from, to, bound)
	local bot = NavMeshNG.API.Spawn(from + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(8)

	local res, why, done

	NavMeshNG.API.Do(bot, function(bt)
		res, why = NavMeshNG.Nav.MoveTo(bt, to, {kind = "run", speed = RUN_SPEED, tolerance = 24, maxTime = math.ceil(bound) + 2})
		done = true
	end)

	local t0 = CurTime()

	while not done and CurTime() - t0 < bound + 8 do job:sleep(0.2) end

	local secs = CurTime() - t0
	local left = IsValid(bot) and bot:GetPos():Distance(to) or -1

	if IsValid(bot) then bot:Remove() end

	job:frames(2)

	return tostring(res), why and tostring(why) or nil, math.Round(secs, 1), math.Round(left)
end

-- STAIR-LIKE AREAS: steps INSIDE one area (the area is one plane over a few risers). Floor height sampled every 6 u along the long axis (line traces, the world only): 3 risers or more of 4 to 20 u
-- all in one direction. Counted: how many carry the STAIRS attribute, how many have no link at all (an orphan: nothing can path to it) and the ones whose ends are not linked both ways.
local function innerStairs(areas)
	local res = {areas = 0, flagged = 0, orphans = {}, oneWay = 0, list = {}}
	local out_ = {}
	local tr = {mask = MASK_NPCSOLID_BRUSHONLY, output = out_, start = Vector(0, 0, 0), endpos = Vector(0, 0, 0)}
	local inn = {}

	for i = 1, #areas do
		for j in pairs(areas[i].to) do inn[j] = (inn[j] or 0) + 1 end
	end

	for i, A in ipairs(areas) do
		if i % 40 == 0 then job:step() end

		local sx, sy = A.x1 - A.x0, A.y1 - A.y0
		local alongX = sx >= sy

		if math.max(sx, sy) >= 25 then
			local zs, n = {}, 0
			local len = alongX and sx or sy
			local zm = NL.ZAt(A, (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2)
			local cx, cy = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2
			local good = true

			for d = 3, len - 3, 6 do
				local x, y = alongX and A.x0 + d or cx, alongX and cy or A.y0 + d

				tr.start:SetUnpacked(x, y, zm + 40)
				tr.endpos:SetUnpacked(x, y, zm - 60)
				util.TraceLine(tr)

				if out_.StartSolid or not out_.Hit then good = false break end

				n = n + 1
				zs[n] = out_.HitPos.z
			end

			if good and n >= 4 then
				local risers, dir, mixed = 0, 0, false

				for k = 2, n do
					local d = zs[k] - zs[k - 1]

					if math.abs(d) >= 4 and math.abs(d) <= 20 then
						local sg = d > 0 and 1 or -1

						if dir ~= 0 and sg ~= dir then mixed = true end

						dir = sg
						risers = risers + 1
					end
				end

				if risers >= 3 and not mixed then
					local deg = 0

					for _ in pairs(A.to) do deg = deg + 1 end

					res.areas = res.areas + 1

					if bit.band(A.attr or 0, 4096) ~= 0 then res.flagged = res.flagged + 1 end

					local orphan = deg == 0 and (inn[i] or 0) == 0

					if orphan then res.orphans[#res.orphans + 1] = {A.id, math.Round(cx), math.Round(cy), math.Round(zm)} end
					if deg == 0 or (inn[i] or 0) == 0 then res.oneWay = res.oneWay + 1 end

					res.list[#res.list + 1] = {A.id, math.Round(cx), math.Round(cy), math.Round(zm), risers, math.Round(zs[n] - zs[1], 1), deg, inn[i] or 0, bit.band(A.attr or 0, 4096) ~= 0}
				end
			end
		end
	end

	return res
end

-- every area with no link at all, and how far the nearest other area is
local function orphanAreas(areas)
	local inn, list = {}, {}

	for i = 1, #areas do
		for j in pairs(areas[i].to) do inn[j] = true end
	end

	for i, A in ipairs(areas) do
		local deg = 0

		for _ in pairs(A.to) do deg = deg + 1 end

		if deg == 0 and not inn[i] then
			local best = math.huge
			local cx, cy = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2

			for j, B in ipairs(areas) do
				if j ~= i then
					local dx = math.max(B.x0 - cx, 0, cx - B.x1)
					local dy = math.max(B.y0 - cy, 0, cy - B.y1)

					best = math.min(best, math.sqrt(dx * dx + dy * dy))
				end
			end

			list[#list + 1] = {A.id, math.Round(cx), math.Round(cy), math.Round(NL.ZAt(A, cx, cy)), math.Round(best)}
		end

		if i % 40 == 0 then job:step() end
	end

	return list
end

-- measure the mesh in memory: the flights and their checks. label: "engine", "engine+repair", "generated"
local function measure(label)
	local list = navmesh.GetAllNavAreas()
	local areas = NR.Read(list, {yield = yield})
	local flights, lint = X.Analyse(areas, {walk = NR.State.Walk(), yield = yield})
	local centers = {}

	for i, x in ipairs(list) do centers[i] = x:GetCenter() end

	local M = {inner = innerStairs(areas), orphans = orphanAreas(areas), label = label, areas = #areas, flights = #flights, lintDefects = lint.defects, lintUnlinked = #lint.unlinked, overlaps = lint.overlaps, list = {}}

	for _, f in ipairs(flights) do
		local rec = {id = f.id, bottom = areas[f.bottom].id, top = areas[f.top].id, n = #f.areas, rise = math.Round(f.rise, 1), steps = f.steps, maxRiser = math.Round(f.maxRiser, 1),
			minRiser = math.Round(f.minRiser, 1), steep = f.steep, gap = math.Round(f.gap, 1), attr = f.attr, bx = math.Round(f.bx), by = math.Round(f.by), bz = math.Round(f.bz),
			tx = math.Round(f.tx), ty = math.Round(f.ty), tz = math.Round(f.tz), overlaps = f.overlaps, cut = f.cut, ownUp = f.walkUp, ownDown = f.walkDown, unlinked = {}, fail = {}}

		for _, u in ipairs(f.unlinked) do
			rec.unlinked[#rec.unlinked + 1] = {u.ida, u.idb, u.why or "defect", math.Round(u.dz, 1), math.Round(u.x), math.Round(u.y), math.Round(u.z), u.way}
		end

		-- touching treads left unlinked: a defect (the body walks across) or a floating tread; harmless when the flight has a way round of 3 links or less (a cut of the generator's stall rules)
		local defects, harmless = 0, 0

		for _, u in ipairs(f.unlinked) do
			if u.why == nil or u.why == "nofloor" then
				if u.way then harmless = harmless + 1 else defects = defects + 1 end
			end
		end

		rec.harmless = harmless

		if defects > 0 then rec.fail[#rec.fail + 1] = "unlinked treads with no way round: " .. defects end
		if f.overlaps > 0 then rec.fail[#rec.fail + 1] = "overlapping treads: " .. f.overlaps end
		if f.cut > 0 then rec.fail[#rec.fail + 1] = "links cut by a stall rule: " .. f.cut end
		if not f.walkUp then rec.fail[#rec.fail + 1] = "no walkable way up over its own links" end
		if not f.walkDown then rec.fail[#rec.fail + 1] = "no walkable way down over its own links" end

		-- the soldier's own path, both ways
		local pb, pt = centers[f.bottom], centers[f.top]
		local okUp, lenUp = soldierPath(pb, pt)
		local okDown, lenDown = soldierPath(pt, pb)

		rec.pathUp, rec.pathDown, rec.lenUp, rec.lenDown = okUp, okDown, lenUp and math.Round(lenUp), lenDown and math.Round(lenDown)

		-- a flight in deep water: the soldiers do not enter it (navmeshng_water, the path cost refuses deep water as a destination): a fact of the soldier, not of the mesh
		local function wet(a) return a:IsUnderwater() or (NavMeshNG.NavVis and NavMeshNG.NavVis.Underwater and NavMeshNG.NavVis.Underwater(a)) or false end -- an area made in Lua is never marked underwater by the engine

		rec.water = wet(list[f.bottom]) or wet(list[f.top])

		if rec.water then
			rec.note = "underwater: the soldiers' path refuses to enter deep water (navmeshng_water)"
		else
			if not okUp then rec.fail[#rec.fail + 1] = "the soldier has no path up" end
			if not okDown then rec.fail[#rec.fail + 1] = "the soldier has no path down" end
		end

		M.list[#M.list + 1] = rec
		M.list[#M.list].a, M.list[#M.list].b = f.bottom, f.top
		job:step()
	end

	return M, centers
end

local function summarise(M)
	local t = {innerAreas = M.inner.areas, innerFlagged = M.inner.flagged, innerOrphans = #M.inner.orphans, innerOneWay = M.inner.oneWay, orphans = #M.orphans, label = M.label, areas = M.areas, flights = #M.list, pathBoth = 0, ownBoth = 0, failed = 0, steep = 0, walked = 0, walkedBoth = 0, walkFail = 0, unlinkedFlights = 0, overlapFlights = 0, cutFlights = 0}

	for _, r in ipairs(M.list) do
		if r.pathUp and r.pathDown then t.pathBoth = t.pathBoth + 1 end
		if r.ownUp and r.ownDown then t.ownBoth = t.ownBoth + 1 end
		if #r.fail > 0 then t.failed = t.failed + 1 end
		if r.steep > 0 then t.steep = t.steep + 1 end
		if r.walkUp then t.walked = t.walked + 1 end
		if r.water then t.water = (t.water or 0) + 1 end
		if r.walkUp and r.walkUp.result == "ok" and r.walkDown and r.walkDown.result == "ok" then t.walkedBoth = t.walkedBoth + 1 end
		if r.walkUp and (r.walkUp.result ~= "ok" or r.walkDown.result ~= "ok") then t.walkFail = t.walkFail + 1 end

		for _, f in ipairs(r.fail) do
			if f:sub(1, 8) == "unlinked" then t.unlinkedFlights = t.unlinkedFlights + 1 break end
		end

		if (r.harmless or 0) > 0 then t.harmlessFlights = (t.harmlessFlights or 0) + 1 end
		if r.overlaps > 0 then t.overlapFlights = t.overlapFlights + 1 end
		if r.cut > 0 then t.cutFlights = t.cutFlights + 1 end
	end

	return t
end

-- walk the flights: every failed one first, then evenly spread ones up to maxWalk (all with walkAll)
local function walkFlights(M, centers)
	local order = {}

	for i, r in ipairs(M.list) do
		if #r.fail > 0 and not r.water then order[#order + 1] = i end
	end

	local failedN = #order
	local want = args.walkAll and #M.list or (tonumber(args.maxWalk) or 12)
	local rest = {}

	for i, r in ipairs(M.list) do
		if #r.fail == 0 and not r.water then rest[#rest + 1] = i end
	end

	local room = math.max(0, want - failedN)

	for k = 1, math.min(room, #rest) do
		order[#order + 1] = rest[math.floor((k - 0.5) * #rest / math.min(room, #rest)) + 1]
	end

	for k, i in ipairs(order) do
		if k > want and not args.walkAll then break end

		local r = M.list[i]
		local pb, pt = centers[r.a], centers[r.b]
		local lenUp = r.lenUp or pb:Distance(pt) * 1.5
		local lenDown = r.lenDown or lenUp
		local boundUp, boundDown = lenUp / RUN_SPEED * 1.5 + 3, lenDown / RUN_SPEED * 1.5 + 3
		local res, why, secs, left = walk(pb, pt, boundUp)

		r.walkUp = {result = res, why = why, seconds = secs, bound = math.Round(boundUp, 1), left = left}

		if res ~= "ok" or secs > boundUp then r.fail[#r.fail + 1] = string.format("walk up: %s (%s) %.1f s of %.1f, %d u left", res, tostring(why), secs, boundUp, left) end

		res, why, secs, left = walk(pt, pb, boundDown)
		r.walkDown = {result = res, why = why, seconds = secs, bound = math.Round(boundDown, 1), left = left}

		if res ~= "ok" or secs > boundDown then r.fail[#r.fail + 1] = string.format("walk down: %s (%s) %.1f s of %.1f, %d u left", res, tostring(why), secs, boundDown, left) end

	end
end

local function build()
	for name, v in pairs(NEW) do cvars.Set(name, v) end

	if NP.Replaced and NP.Replaced() then
		U.RestoreMesh()
		NP.ClearReplaced()
		job:frames(5)
	end

	local status = NP.RunCommand(nil, {"generate", "replace"})

	if status ~= "started" then error("the generation did not start: " .. tostring(status), 0) end

	job:wait(function() return not NP.Busy() end, 900)

	if not NP.last or not NP.Replaced() then error("the generation failed: " .. tostring(NP.lastFail and NP.lastFail.why), 0) end

	job:frames(5)

	return {areas = NP.last.areas, seconds = NP.last.seconds}
end

local function doMesh(label)
	local M, centers = measure(label)

	walkFlights(M, centers)
	M.summary = summarise(M)
	out.meshes[#out.meshes + 1] = M

	return M
end

local ok, err = pcall(function()
	local mode = args.mode or "engine"

	-- the passes the map starts by itself (the repair 8 s in, the rooms build) read the areas of the mesh: replacing the mesh under them raises "NULL CNavArea" errors that are not this job's
	job:wait(function() return CurTime() > 45 and not NR.Running() end, 120)
	NR.Reset()
	U.RestoreMesh()
	job:frames(5)

	-- the probe soldier: on the first area (largest first) where the spawn is accepted (fnav3: a function, the probe is spawned again after a generation: the soldier did not survive the
	-- 80 s of a `generate replace` on gm_lakeview ("Tried to use a NULL entity" at the first path check))
	local function spawnProbe()
		local alist = navmesh.GetAllNavAreas()

		table.sort(alist, function(x, y) return x:GetSizeX() * x:GetSizeY() > y:GetSizeX() * y:GetSizeY() end)

		for k = 1, math.min(#alist, 60) do
			probe = NavMeshNG.API.Spawn(alist[k]:GetCenter() + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})

			if IsValid(probe) then break end
		end

		if not IsValid(probe) then error("no soldier could be spawned for the path checks", 0) end

		job:frames(5)
	end

	spawnProbe()
	ppath = Path("Follow")

	if mode == "engine" or mode == "both" then
		cvars.Set("navmeshng_navrepair", "1")

		-- the engine's mesh as the .nav holds it (no repair), then after the runtime repair (what the game has at map load)
		local M0 = measure("engine")

		M0.summary = summarise(M0)
		out.meshes[#out.meshes + 1] = M0

		local res = NR.Run({yield = yield})

		out.repair = {added = res.added, pairs = res.pairs, refused = res.refused}
		doMesh("engine+repair")
		U.RestoreMesh()
		NR.Reset()
		job:frames(5)
	end

	if mode == "generated" or mode == "both" then
		out.build = build()
		if IsValid(probe) then probe:Remove() end
		spawnProbe()
		doMesh("generated")
		U.RestoreMesh()
		NP.ClearReplaced()
		job:frames(5)
	end
end)

pcall(U.RestoreMesh)
NR.Reset()

if IsValid(probe) then probe:Remove() end

cvars.Restore()
watch.Stop()
file.CreateDir("navmeshng_navstairs")

-- the file keeps every flight; the result only the tables and the failed flights (the first 40 of each mesh)
out.errors = errors
out.error = not ok and tostring(err) or nil
file.Write("navmeshng_navstairs/" .. string.gsub(MAP, "[^%w_%-]", "_") .. "_" .. (args.mode or "engine") .. "_" .. (args.tag or "run") .. "_" .. out.stamp .. ".json", util.TableToJSON(out))

if not ok then error(tostring(err), 0) end

local result = {map = MAP, errors = errors, repair = out.repair, build = out.build, tables = {}, failed = {}}

for _, M in ipairs(out.meshes) do
	result.tables[#result.tables + 1] = M.summary
	result[M.label .. " orphans"] = M.orphans
	result[M.label .. " innerOrphans"] = M.inner.orphans
	result.failed[M.label] = {}

	for _, r in ipairs(M.list) do
		if #r.fail > 0 and #result.failed[M.label] < 40 then
			result.failed[M.label][#result.failed[M.label] + 1] = string.format("%d ids %d>%d (%d,%d,%d)>(%d,%d,%d) rise %s riser %s: %s", r.id, r.bottom, r.top, r.bx, r.by, r.bz, r.tx, r.ty, r.tz, r.rise, r.maxRiser,
				table.concat(r.fail, "; "))
		end
	end
end

return result
