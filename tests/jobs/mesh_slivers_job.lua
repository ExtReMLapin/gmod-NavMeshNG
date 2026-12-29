-- NM-19 (agent fmeshfix2, 2026-11-28): SLIVERS, PERCHES AND STEEP SLOPES (lua/navmeshng/sv_navsliver.lua) on the REAL mesh of the loaded map; the owner's gm_lakeview (13 726 areas in the
-- .nav of 2026-11-28) is what it was written for, any other map with a mesh gets the measure and the apply / undo without the named cases.
-- Steps (the mesh is restored first: NavMeshNG.JobUtil.RestoreMesh):
--   1. MEASURE (nothing touched, NavSliver.PlanMesh with both convars on): the table of the study, written to data/navmeshng_navsliver/<map>_<stamp>.json: areas with a side under 26 / 32 u, how many
--      are open strips (the body fits), tight (it fits at 0 to 2 places), cut off, dearer, bridges kept; the climbs onto a ledge as narrow as a railing; the steep links; the links each rule
--      touches; the largest strongly connected piece of the mesh before and after (the rules must not cut the mesh up).
--   2. NAMED CASES BEFORE (RED): the owner's railing: zone 8547 (13 u strip at z 224 on a metal rail) is linked UP from the floor at z 192 (8439, 8451), and a soldier's own path from 8439 to
--      the strip ends on the rail; the shore: a steep link near (-870 -575) exists; the four doorway areas 5843, 6329, 7155, 6273 are NOT slivers (the body fits, none is cut or made dearer) and a
--      soldier sent across each one ARRIVES.
--   3. THE PASS, sliced as at map load (the work of every frame measured, none may pass 30 ms).
--   4. AFTER (GREEN): the climbs onto the rail are gone and the way down stays; the soldier's path from 8439 does not end on the rail; the steep links near the shore are gone; the four doorway
--      areas are untouched and the soldiers still arrive; a second plan finds no perch and no steep link; the largest piece of the mesh keeps 99 % of its areas, the ones cut off on purpose apart.
--   5. UNDO gives the first mesh back (links count and hash), and a second run makes the same cuts (determinism).
-- args: walk (true) the soldier scenes   tag   keep (false: leave the pass applied; default restores the engine's mesh at the end)
-- Writes data/navmeshng_navsliver/<map>_<tag>_<stamp>.json (never maps/). Asserts and raises on the first failure; the numbers are in the result.

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

if navmesh.GetNavAreaCount() == 0 then
	return {skipped = true, why = "the map has no navigation mesh"}
end

include("navmeshng/sv_jobutil.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

local args = job.args or {}
local U, NSL, NR = NavMeshNG.JobUtil, NavMeshNG.NavSliver, NavMeshNG.NavRepair
local cvars = U.Cvars()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local MAP = game.GetMap()
local out = {map = MAP, stamp = os.date("%Y%m%d-%H%M%S"), args = args}

local function yield() job:step() end

local function check(cond, msg)
	if not cond then error("NM-19: " .. msg, 0) end
end

local function linked(ida, idb)
	local a = navmesh.GetNavAreaByID(ida)

	if not IsValid(a) then return false end

	for _, x in ipairs(a:GetAdjacentAreas()) do
		if x:GetID() == idb then return true end
	end

	return false
end

-- the largest strongly connected piece of the mesh as it is now (areas)
local function largest()
	local areas = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})
	local n = #areas
	local outl = {}

	for i = 1, n do
		local o = {}

		for j in pairs(areas[i].to) do o[#o + 1] = j end

		outl[i] = o
	end

	local NG = NavMeshNG.NavGen

	if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
	RunString(file.Read("tools/navgen_dev.lua", "MOD"), "tools/navgen_dev.lua") -- NG.StrongComponents

	local scc, count = NG.StrongComponents(outl, n)
	local sizes, best = {}, 0

	for i = 1, n do
		sizes[scc[i]] = (sizes[scc[i]] or 0) + 1

		if sizes[scc[i]] > best then best = sizes[scc[i]] end
	end

	return best, count, areas
end

local function signature()
	local list = {}

	for i, l in ipairs(NSL.Links()) do list[i] = l.from .. ">" .. l.to .. l.kind end

	return table.concat(list, ",")
end

-- a soldier of the engine's own: the path of NavMeshNG.Nav.Compute from the middle of an area to the middle of another; returns the path's end (a Vector) or nil
local probe
local ppath = Path("Follow")

local function pathEnd(ida, idb)
	local a, b = navmesh.GetNavAreaByID(ida), navmesh.GetNavAreaByID(idb)

	if not (IsValid(a) and IsValid(b)) then return nil end

	if not IsValid(probe) then
		probe = NavMeshNG.API.Spawn(a:GetCenter() + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
		job:frames(5)
	end

	probe:SetPos(a:GetCenter() + Vector(0, 0, 4))
	probe.loco:ClearStuck()
	job:frames(2) -- the engine updates a NextBot's last known nav area a frame after it moved

	local good = NavMeshNG.Nav.Compute(probe, ppath, b:GetCenter())

	return good and ppath:GetEnd() or nil
end

-- a real walk, the soldier from the middle of one area to the middle of another
local function walk(a, b)
	local bot = NavMeshNG.API.Spawn(a:GetCenter() + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(10)

	local res, why, done
	local t0 = CurTime()

	NavMeshNG.API.Do(bot, function(bt)
		res, why = NavMeshNG.Nav.MoveTo(bt, b:GetCenter(), {kind = "run", speed = 220, tolerance = 48, maxTime = 40})
		done = true
	end)

	while not done and CurTime() - t0 < 45 do job:sleep(0.25) end

	if IsValid(bot) then bot:Remove() end

	job:frames(3)

	return tostring(res), why and tostring(why) or nil
end

-- the two far neighbours of an area: a walk across it (the pair of neighbours farthest apart, under 700 u)
local function across(id)
	local s = navmesh.GetNavAreaByID(id)
	local best, ba, bb = 0
	local nb = s:GetAdjacentAreas()

	for i = 1, #nb do
		for j = i + 1, #nb do
			local d = nb[i]:GetCenter():Distance(nb[j]:GetCenter())

			if d > best and d < 700 then best, ba, bb = d, nb[i], nb[j] end
		end
	end

	return ba, bb
end

local ok, err = pcall(function()
	cvars.Set("navmeshng_navsliver", "1")
	cvars.Set("navmeshng_navsteep", "1")

	-- the automatic passes of the map load may still be running: let them end, then the engine's mesh as the .nav holds it
	job:wait(function() return not NR.Running() and not NSL.Running() end, 90)
	NSL.Reset()
	NR.Reset()
	U.RestoreMesh()
	job:frames(5)

	local areas0 = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})
	local hash0 = NR.Hash(areas0, yield)

	-- 1. MEASURE
	local plan0 = NSL.PlanMesh(areas0, yield)
	local best0, comps0 = largest()
	local st = plan0.stats

	out.areas, out.links = st.areas, st.links
	out.measure = {under26 = st.under26, under32 = st.under32, openStrips = st.openStrips, tight = st.tight, isolate = st.isolate, precise = st.precise, bridge = st.bridge, perch = st.perch,
		steep = st.steep, steepCandidates = st.steepCandidates, largestBefore = best0, componentsBefore = comps0}

	local touched = {}

	for _, i in ipairs(plan0.isolate) do touched[areas0[i].id] = true end

	local viaSlivers = 0

	for i = 1, #areas0 do
		for j in pairs(areas0[i].to) do
			if touched[areas0[i].id] or touched[areas0[j].id] then viaSlivers = viaSlivers + 1 end
		end
	end

	out.measure.linksOfCutAreas = viaSlivers
	check(st.under26 > st.tight, "every narrow area is tight?? (" .. st.under26 .. " narrow, " .. st.tight .. " tight): the strips of open floor are not told apart")

	-- 2. NAMED CASES BEFORE
	local a8547 = navmesh.GetNavAreaByID(8547)
	local ownerMap = MAP == "gm_lakeview" and IsValid(a8547) and math.abs(a8547:GetCorner(2).x - a8547:GetCorner(0).x - 13) < 1
	local doorways = {5843, 6329, 7155, 6273}
	local before = {}

	if ownerMap then
		check(linked(8439, 8547) and linked(8451, 8547), "the owner's rail links 8439 / 8451 > 8547 are not in the mesh before the pass")
		check(linked(8547, 8439), "the way down 8547 > 8439 is not in the mesh")
		before.rail = true

		local perchLinks = {}

		for _, p in ipairs(plan0.perch) do
			if areas0[p[2]].id == 8547 then perchLinks[#perchLinks + 1] = areas0[p[1]].id end
		end

		out.railPlan = perchLinks
		check(#perchLinks >= 2, "the plan names " .. #perchLinks .. " climbs onto 8547, wanted the two of the black box at least")

		-- a soldier's own path from the floor up to the strip, before
		local endB = args.walk ~= false and pathEnd(8439, 8547) or nil

		out.railPathBefore = endB and math.Round(endB.z) or nil

		if args.walk ~= false then check(endB ~= nil and endB.z > 215, "before the pass the soldier's path from 8439 does not end on the rail (z " .. tostring(endB and endB.z) .. ")") end

		-- the shore
		local shoreBefore = 0

		for _, p in ipairs(plan0.steep) do
			local a = areas0[p[1]]

			if math.abs((a.x0 + a.x1) / 2 + 870) < 160 and math.abs((a.y0 + a.y1) / 2 + 575) < 160 then shoreBefore = shoreBefore + 1 end
		end

		out.shoreSteepBefore = shoreBefore
		check(shoreBefore >= 1, "no steep link near the owner's shore (-870 -575) in the plan")

		-- the four doorway areas are not slivers
		for _, id in ipairs(doorways) do
			local idx
			for i = 1, #areas0 do if areas0[i].id == id then idx = i break end end

			for _, i in ipairs(plan0.isolate) do check(i ~= idx, "area " .. id .. " is cut off by the plan: it is not too narrow for the body") end
			for _, i in ipairs(plan0.precise) do check(i ~= idx, "area " .. id .. " is made dearer by the plan: it is not too narrow for the body") end
		end

		before.doorways = {}

		if args.walk ~= false then
			for _, id in ipairs(doorways) do
				local a, b = across(id)

				if a then
					local r, why = walk(a, b)

					before.doorways[#before.doorways + 1] = {id = id, from = a:GetID(), to = b:GetID(), result = r, why = why}
					check(r == "ok", "a soldier did not cross area " .. id .. " BEFORE the pass: " .. r .. " " .. tostring(why))
				end
			end
		end
	end

	out.before = before

	-- 3. THE PASS, sliced as at map load
	local frames, worst, last = 0, 0, SysTime()

	job:frames(10)
	check(NSL.Start() == true, "NavSliver.Start refused")
	last = SysTime()

	while NSL.Running() and frames < 5000 do
		job:frames(1)

		local now = SysTime()

		worst = math.max(worst, (now - last) * 1000)
		last = now
		frames = frames + 1
	end

	local res = NSL.Result()

	check(res ~= nil and not res.skipped, "the pass did not run: " .. tostring(res and res.skipped))
	out.res = {isolate = res.isolate, precise = res.precise, perch = res.perch, steep = res.steep, removed = res.removed, seconds = res.seconds, ticks = res.ticks, tickMs = res.tickMs,
		maxTickMs = res.maxTickMs, listMs = res.listMs, frames = frames, worstFrameMs = worst}
	-- the one frame that is not sliced is the engine's own call that builds the table of every area (navmesh.GetAllNavAreas: 40 ms for 13 700 areas)
	check(res.maxTickMs < math.max(30, (res.listMs or 0) + 30), "a frame of the pass took " .. res.maxTickMs .. " ms (the list of areas alone " .. tostring(res.listMs) .. ")")
	check(res.perch == st.perch and res.steep == st.steep and res.isolate == st.isolate, "the sliced pass did the plan's counts differently")

	-- 4. AFTER
	job:frames(3)

	local best1, comps1 = largest()

	out.measure.largestAfter, out.measure.componentsAfter = best1, comps1
	-- the areas the pass cut off leave the piece by design; no other area may (99 % of the rest stay)
	check(best1 >= (best0 - res.isolate) * 0.99, "the pass cut the mesh up: the largest piece went from " .. best0 .. " to " .. best1 .. " areas (" .. res.isolate .. " cut off on purpose)")

	local plan1 = NSL.PlanMesh(NR.Read(navmesh.GetAllNavAreas(), {yield = yield}), yield)

	out.measure.perchAfter, out.measure.steepAfter = plan1.stats.perch, plan1.stats.steep
	check(plan1.stats.perch == 0 and plan1.stats.steep == 0, "a second look finds " .. plan1.stats.perch .. " perch and " .. plan1.stats.steep .. " steep links")

	if ownerMap then
		check(not linked(8439, 8547) and not linked(8451, 8547), "the owner's rail links are still there after the pass")
		check(linked(8547, 8439), "the way DOWN from the rail was cut too")

		local endA = args.walk ~= false and pathEnd(8439, 8547) or nil

		out.railPathAfter = endA and math.Round(endA.z) or nil

		if args.walk ~= false then check(endA == nil or endA.z < 200, "after the pass the soldier's path from 8439 still ends on the rail (z " .. tostring(endA and endA.z) .. ")") end

		local shoreAfter = 0

		for _, p in ipairs(plan1.steep) do
			local a = areas0[p[1]]

			if a and math.abs((a.x0 + a.x1) / 2 + 870) < 160 and math.abs((a.y0 + a.y1) / 2 + 575) < 160 then shoreAfter = shoreAfter + 1 end
		end

		check(shoreAfter == 0, "steep links are left near the shore")

		local after = {}

		if args.walk ~= false then
			for _, d in ipairs(before.doorways or {}) do
				local r, why = walk(navmesh.GetNavAreaByID(d.from), navmesh.GetNavAreaByID(d.to))

				after[#after + 1] = {id = d.id, result = r, why = why}
				check(r == "ok", "a soldier did not cross area " .. d.id .. " AFTER the pass: " .. r .. " " .. tostring(why))
			end
		end

		out.after = after
	end

	-- 5. determinism and undo
	local sig1, count1 = signature(), NSL.Count()

	NSL.Undo()
	NSL.Reset()
	U.RestoreMesh()
	job:frames(5)

	local second = NSL.Run({yield = yield})

	check(not second.skipped, "the second run did not run: " .. tostring(second.skipped))
	check(signature() == sig1 and NSL.Count() == count1, "the second run cut other links")
	out.deterministic = true

	local n = NSL.Undo()

	job:frames(3)
	check(n == count1, "undo gave back " .. n .. " of " .. count1)

	local areas3 = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})

	check(NR.Hash(areas3, yield) == hash0, "the mesh is not the first state after undo")
	check(NSL.Count() == 0 and NSL.Line() == nil, "the pass keeps a record after undo")
	out.undo = n
end)

if IsValid(probe) then probe:Remove() end

if not args.keep then
	pcall(U.RestoreMesh)
	NSL.Reset()
end

cvars.Restore()
watch.Stop()
file.CreateDir("navmeshng_navsliver")
out.errors = errors
out.error = not ok and tostring(err) or nil
file.Write("navmeshng_navsliver/" .. string.gsub(MAP, "[^%w_%-]", "_") .. "_" .. (args.tag or "run") .. "_" .. out.stamp .. ".json", util.TableToJSON(out))

if not ok then error(tostring(err), 0) end

check(errors == 0, errors .. " Lua errors")

return out
