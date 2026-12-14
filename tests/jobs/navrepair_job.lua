-- NM-18 (agent fmeshfix, 2026-11-27): the RUNTIME REPAIR of the map's own navmesh (lua/navmeshng/sv_navrepair.lua) on the REAL mesh of the loaded map: gm_lakeview (2 174 areas, 30 touching pairs
-- nobody linked, among them the owner's 3365 / 3245), gm_funkis (19), gm_construct (1). Any other map with a navmesh is measured too (the asserts that need a known pair are skipped).
-- Steps, each on the engine's mesh as the .nav holds it (NavMeshNG.JobUtil.RestoreMesh first):
--   1. BEFORE: the lint of NM-16 (the repair's own body walk, panes and doors counted) reads the mesh: the defects = touching pairs a soldier can walk, no link. The owner's pair (lakeview) is unlinked.
--   2. The PLAN (pure, nothing touched) picks the links; a link whose two ends have NO route between them on the mesh as it is (breadth first over the links) is a scene: a soldier is sent from
--      one to the other (NavMeshNG.Nav.MoveTo): it must NOT arrive (red), then the repair runs SLICED (a Think hook, the budget of navmeshng_navprep_ms_per_frame: the work of every frame is
--      measured, none may pass 30 ms), then the same soldier walk must arrive (green).
--   3. AFTER: the lint again: what is left is what the repair refused, by reason; the owner's pair is linked both ways; every added link is judged by NavMeshNG.NavObstacle.Probe (the entity pass's
--      own sweeps, three places along the gate): none crosses a pane, a door, a breakable or a func_wall.
--   4. DETERMINISM: undo, the mesh given back (RestoreMesh), the repair again: the same links in the same order and the same mesh hash.
--   5. Undo: the mesh is the first state again (links count, hash).
-- args: walk (true) the soldier scenes   tag   maxScenes (1)   keep (false: leave the repair applied; default restores the engine's mesh at the end)
-- Writes data/navmeshng_navrepair/<map>_<tag>_<stamp>.json (never maps/). Asserts and raises on the first failure; the numbers are in the result.

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

if navmesh.GetNavAreaCount() == 0 then
	return {skipped = true, why = "the map has no navigation mesh"}
end

include("navmeshng/sv_jobutil.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

local args = job.args or {}
local U, NR, NL = NavMeshNG.JobUtil, NavMeshNG.NavRepair, NavMeshNG.NavLint
local cvars = U.Cvars()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local MAP = game.GetMap()
local out = {map = MAP, stamp = os.date("%Y%m%d-%H%M%S"), args = args}

local function yield() job:step() end

local function check(cond, msg)
	if not cond then error("NM-18: " .. msg, 0) end
end

-- the loaded mesh as lint areas, and the lint of it (the repair's own body walk)
local function lintNow()
	local areas, index = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})
	local lint = NL.Lint(areas, {walk = NR.State.Walk(), yield = yield})

	return areas, index, lint
end

local function linked(a, b)
	if not (IsValid(a) and IsValid(b)) then return false end

	for _, x in ipairs(a:GetAdjacentAreas()) do
		if x == b then return true end
	end

	return false
end

local function signature()
	local list = {}

	for i, l in ipairs(NR.Links()) do list[i] = l.from .. ">" .. l.to end

	return table.concat(list, ",")
end

local function walk(a, b)
	local bot = NavMeshNG.API.Spawn(a:GetCenter() + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(10)

	local res, why, done

	NavMeshNG.API.Do(bot, function(bt)
		res, why = NavMeshNG.Nav.MoveTo(bt, b:GetCenter(), {kind = "run", speed = 220, tolerance = 48, maxTime = 40})
		done = true
	end)

	local t0 = CurTime()

	while not done and CurTime() - t0 < 45 do job:sleep(0.25) end

	if IsValid(bot) then bot:Remove() end

	job:frames(3)

	return tostring(res), why and tostring(why) or nil, math.Round(CurTime() - t0, 1)
end

local ok, err = pcall(function()
	cvars.Set("navmeshng_navrepair", "1")

	-- the automatic repair of the map load may still be running: let it end, then the engine's mesh as the .nav holds it
	job:wait(function() return not NR.Running() end, 60)

	-- NM-19 (fperf3): the other passes that start by themselves after the map is ready change the mesh under a job that starts at once: the sliver pass (sv_navsliver.lua, 11 s) cut 14 links
	-- (3 pairs the lint calls defects) in the middle of this job on rp_downtown_v4c_v2, and "the sliced run added 105 links, the plan said 99" was that: the repair found the pairs the pass
	-- had cut. Wait for it (30 s of game time, as the Navigation window's own start), then give its cuts back so the engine's mesh is what the steps below read.
	local NSL = NavMeshNG.NavSliver
	local quiet = U.WaitGameUntil(job, function() return CurTime() >= 30 and not NR.Running() and not (NSL and NSL.Running()) end, 90)

	check(quiet, "the map-start passes (repair, sliver pass) did not end in 90 s")

	if NSL and NSL.Count() > 0 then out.sliverCutsGivenBack = NSL.Undo() end

	NR.Reset()
	U.RestoreMesh()
	job:frames(5)

	check(NavMeshNG.NavPrep.MeshSource() == "engine", "the mesh is not the engine's: " .. tostring(NavMeshNG.NavPrep.MeshSource()))

	-- 1. BEFORE
	local areas, index, before = lintNow()
	local hash0 = NR.Hash(areas, yield)

	out.areas, out.pairs, out.before = #areas, before.pairs, {unlinked = #before.unlinked, defects = before.defects, explained = before.explained}

	local owner3365, owner3245 = navmesh.GetNavAreaByID(3365), navmesh.GetNavAreaByID(3245)
	local ownerMap = MAP == "gm_lakeview" and IsValid(owner3365) and IsValid(owner3245)

	if ownerMap then
		check(not linked(owner3365, owner3245) and not linked(owner3245, owner3365), "the owner's pair 3365 / 3245 is linked already before the repair")
		out.ownerBefore = false
	end

	-- 2. the plan, and a scene: a link with NO route between its ends
	local plan = NR.Plan(areas, {walk = NR.State.Walk(), yield = yield})
	local scenes = {}
	-- a scene: a repaired link a > b and a goal Q the far end b walks to (150 to 900 u from a) that a SOLDIER's own path (NavMeshNG.Nav.Compute: its path cost, jump limits, blocked links) cannot
	-- reach from a before the repair
	local centers = {}
	local list0 = navmesh.GetAllNavAreas()

	for i, x in ipairs(list0) do centers[i] = x:GetCenter() end

	local probe = NavMeshNG.API.Spawn(centers[1] + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(5)

	local ppath = Path("Follow")
	local computes = 0
	local detour, bestRatio = nil, 0

	local function soldierReaches(ia, iq)
		computes = computes + 1
		probe:SetPos(centers[ia] + Vector(0, 0, 4))
		probe.loco:ClearStuck()
		job:frames(2) -- the engine updates a NextBot's last known nav area a frame after it moved: a path asked in the same frame starts from the old one

		local good = NavMeshNG.Nav.Compute(probe, ppath, centers[iq])

		good = good and ppath:GetEnd():Distance(centers[iq]) <= 148 -- as NavMeshNG.Nav.MoveTo: the walk tolerance (48) + 100 u off the area

		return good, good and ppath:GetLength() or nil
	end

	local function farGoals(l)
		local dist, q, h, picks = {[l.b] = 1}, {l.b}, 1, {}

		while h <= #q and #q < 400 do
			local x = q[h]
			h = h + 1

			local d = centers[x]:Distance(centers[l.a])

			if d >= 150 and d <= 900 then picks[#picks + 1] = {x, d} end

			for y in pairs(areas[x].to) do
				if not dist[y] then dist[y] = dist[x] + 1 q[#q + 1] = y end
			end
		end

		table.sort(picks, function(p1, p2) return p1[2] > p2[2] end)

		return picks
	end

	for _, l in ipairs(plan.links) do
		if #scenes >= 4 or computes >= 120 then break end

		for k, pk in ipairs(farGoals(l)) do
			if k > 3 then break end

			local reach, len = soldierReaches(l.a, pk[1])

			if not reach and soldierReaches(l.b, pk[1]) then
				scenes[#scenes + 1] = {a = l.a, b = pk[1], ida = l.ida, idb = areas[pk[1]].id, kind = "no path", link = l.ida .. ">" .. l.idb}

				break
			elseif reach and len > 1.5 * pk[2] and len / pk[2] > bestRatio then
				bestRatio = len / pk[2]
				detour = {a = l.a, b = pk[1], ida = l.ida, idb = areas[pk[1]].id, kind = string.format("detour x%.1f (%d u for %d u)", len / pk[2], len, pk[2]), link = l.ida .. ">" .. l.idb, len = len}
			end

			job:step()
		end
	end

	-- no link is the only way for a soldier: the repaired link that shortens a walk the most
	if #scenes == 0 and detour then scenes[1] = detour end

	out.sceneComputes = computes

	if IsValid(probe) then probe:Remove() end

	out.plan = {links = #plan.links, pairs = plan.pairs, refused = plan.refused, scenes = #scenes}

	local sceneBefore = {}

	if args.walk ~= false then
		-- a candidate is a scene only when the real walk FAILS before the repair (a path compute from the middle of an area may start inside a prop: the walk relocates the soldier)
		local kept = {}

		for _, l in ipairs(scenes) do
			if #kept >= (tonumber(args.maxScenes) or 1) then break end

			local a, b = navmesh.GetNavAreaByID(l.ida), navmesh.GetNavAreaByID(l.idb)
			local res, why, secs = walk(a, b)

			if res ~= "ok" or string.sub(l.kind, 1, 6) == "detour" then
				kept[#kept + 1] = l
				sceneBefore[#kept] = {kind = l.kind, link = l.link, from = l.ida, to = l.idb, result = res, why = why, seconds = secs}
			end
		end

		scenes = kept
	end

	out.sceneBefore = sceneBefore

	-- the repair, sliced as at map load; the frame time of the whole game is read too
	local frames, worst, last = 0, 0, SysTime()

	job:frames(30)

	local idle = 0
	local t = SysTime()

	for _ = 1, 30 do
		job:frames(1)
		local now = SysTime()

		idle = math.max(idle, (now - t) * 1000)
		t = now
	end

	-- NM-19 (fperf3): the plan above was made BEFORE the soldier walks of the scene (they open doors and break panes: a pair the lint held back for an entity in the way is free afterwards and
	-- the run adds its links). The run is judged against a plan made NOW, and against its own books (res.planned)
	local areasNow = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})
	local planNow = NR.Plan(areasNow, {walk = NR.State.Walk(), yield = yield})

	out.planNow = {links = #planNow.links, pairs = planNow.pairs, earlierLinks = #plan.links}

	check(NR.Start() == true, "NR.Start refused")
	last = SysTime()

	while NR.Running() and frames < 5000 do
		job:frames(1)

		local now = SysTime()

		worst = math.max(worst, (now - last) * 1000)
		last = now
		frames = frames + 1
	end

	local res = NR.Result()

	check(res ~= nil and not res.skipped, "the repair did not run: " .. tostring(res and res.skipped))
	out.res = {added = res.added, pairs = res.pairs, unlinked = res.unlinked, refused = res.refused, byClass = res.byClass, seconds = res.seconds, ticks = res.ticks, tickMs = res.tickMs,
		maxTickMs = res.maxTickMs, frames = frames, worstFrameMs = worst, idleFrameMs = idle}

	check(res.maxTickMs < 30, "a frame of the repair took " .. res.maxTickMs .. " ms")

	-- the two sets by id pair (from > to), for the message and the report
	local function keys(list, from, to)
		local set, n = {}, 0

		for _, l in ipairs(list) do set[l[from] .. ">" .. l[to]] = true n = n + 1 end

		return set
	end

	local ranSet, nowSet, earlySet = keys(NR.Links(), "from", "to"), keys(planNow.links, "ida", "idb"), keys(plan.links, "ida", "idb")

	local function minus(a, b)
		local list = {}

		for k in pairs(a) do if not b[k] then list[#list + 1] = k end end

		table.sort(list)

		return list
	end

	out.planDrift = {ranNotInPlanNow = minus(ranSet, nowSet), planNowNotRan = minus(nowSet, ranSet), ranNotInEarlyPlan = minus(ranSet, earlySet)}

	-- the sliver pass of sv_navsliver.lua (NM-19, 11 s after the map is ready) cuts links in memory: when it ran during this job, the pairs it cut are the ones the run finds and relinks
	local cutBySliver = {}

	for _, l in ipairs(NavMeshNG.NavSliver and NavMeshNG.NavSliver.Links() or {}) do cutBySliver[l.from .. ">" .. l.to] = l.kind end

	out.planDrift.sliverPassRan, out.planDrift.sliverCuts = NavMeshNG.NavSliver ~= nil and NavMeshNG.NavSliver.Count() or 0, 0

	for _, k in ipairs(out.planDrift.ranNotInEarlyPlan) do
		if cutBySliver[k] then out.planDrift.sliverCuts = out.planDrift.sliverCuts + 1 end
	end

	-- what stood in the way of the pairs the early plan did not have: the obstacle entities (panes, doors) within 120 u of the pair, with their state, so the report says WHY the world drifted
	out.planDrift.near = {}

	for _, l in ipairs(planNow.links) do
		if not earlySet[l.ida .. ">" .. l.idb] and #out.planDrift.near < 8 then
			local what = {}

			for _, e in ipairs(ents.FindInSphere(Vector(l.x, l.y, l.z), 120)) do
				local kind = NavMeshNG.NavObstacle.KindOf(e)

				if kind ~= nil or e:GetClass() == "func_breakable_surf" or e:GetClass() == "func_door_rotating" then
					what[#what + 1] = string.format("%s %s kind=%s health=%s solid=%s", e:GetClass(), e:GetName(), tostring(kind), tostring(e:Health()), tostring(e:GetSolid()))
				end
			end

			out.planDrift.near[#out.planDrift.near + 1] = {pair = l.ida .. ">" .. l.idb, class = l.class, ents = what}
		end
	end

	check(res.plannedLint == #planNow.links, "the run planned " .. tostring(res.plannedLint) .. " links, the plan made just before it " .. #planNow.links .. " " .. util.TableToJSON(out.planDrift))
	check(res.added == res.planned, "the sliced run added " .. res.added .. " links, it had planned " .. tostring(res.planned))

	-- 3. AFTER
	job:frames(3)
	local areas2, _, after = lintNow()
	local strict = (res.refused.oneway or 0) + (res.refused.avoid or 0) + (res.refused.blocked or 0) + (res.refused.isolated or 0) + (res.refused.sliver or 0)

	out.after = {unlinked = #after.unlinked, defects = after.defects, explained = after.explained}
	-- (the lint of "before" was read before the soldier walks: a pane they broke frees a pair that the lint had held back; the lint of just before the run is the one the run must match)
	out.defectsDrift = {before = before.defects, justBeforeRun = planNow.unlinked}
	local refusedAll = 0

	for _, n in pairs(res.refused) do refusedAll = refusedAll + n end

	-- every touching pair the lint found just before the run is planned or refused: the books of the run balance with the lint
	check(planNow.unlinked == res.pairs + refusedAll, "pairs of the lint just before the run " .. planNow.unlinked .. " <> repaired " .. res.pairs .. " + refused " .. refusedAll .. " " .. util.TableToJSON(out.planDrift))
	check(planNow.pairs == res.pairs, "pairs of the plan made just before the run " .. planNow.pairs .. " <> pairs the run repaired " .. res.pairs .. " " .. util.TableToJSON(out.planDrift))
	check(after.defects == strict, "defects after " .. after.defects .. " <> strict refusals " .. strict)
	check(NR.Hash(areas2, yield) ~= hash0 or res.added == 0, "the mesh hash did not change")

	if ownerMap then
		check(linked(owner3365, owner3245) and linked(owner3245, owner3365), "the owner's pair 3365 / 3245 is NOT linked after the repair")
		out.ownerAfter = true
	end

	-- every added link, judged by the entity pass's own sweeps
	local NO = NavMeshNG.NavObstacle
	local crossing = {}

	for i, l in ipairs(NR.Links()) do
		local a, b = navmesh.GetNavAreaByID(l.from), navmesh.GetNavAreaByID(l.to)
		local verdict = NO.Judge(NO.Probe(a, b))

		if verdict then crossing[#crossing + 1] = {from = l.from, to = l.to, kind = verdict.kind} end

		if i % 20 == 0 then job:step() end
	end

	out.crossing = crossing
	check(#crossing == 0, #crossing .. " repaired links cross a pane, a door or a breakable (first: " .. (crossing[1] and (crossing[1].from .. ">" .. crossing[1].to .. " " .. tostring(crossing[1].kind)) or "") .. ")")

	-- the scene after
	local sceneAfter = {}

	if args.walk ~= false then
		for i, l in ipairs(scenes) do
			local a, b = navmesh.GetNavAreaByID(l.ida), navmesh.GetNavAreaByID(l.idb)
			local r, why, secs = walk(a, b)

			sceneAfter[i] = {kind = l.kind, link = l.link, from = l.ida, to = l.idb, result = r, why = why, seconds = secs}
			check(r == "ok", "the soldier did not arrive from " .. l.ida .. " to " .. l.idb .. " AFTER the repair: " .. tostring(r) .. " " .. tostring(why))
		end
	end

	out.sceneAfter = sceneAfter

	-- 4. determinism: the same links from the same mesh
	local sig1, hash1 = signature(), res.post

	out.links = {}

	for i, l in ipairs(NR.Links()) do
		out.links[i] = {l.from, l.to, l.class, math.Round(l.dz, 1), math.Round(l.width, 1), math.Round(l.x), math.Round(l.y), math.Round(l.z)}
	end

	U.RestoreMesh()
	NR.Reset()
	job:frames(5)

	local second = NR.Run({yield = yield})

	check(not second.skipped, "the second repair did not run: " .. tostring(second.skipped))
	check(signature() == sig1, "the second repair made other links")
	check(second.post == hash1, "the second repair gave another mesh hash")
	out.deterministic = true

	-- 5. undo
	local n = NR.Undo()

	job:frames(3)
	check(n == res.added, "undo took back " .. n .. " of " .. res.added)

	local areas3 = NR.Read(navmesh.GetAllNavAreas(), {yield = yield})

	check(NR.Hash(areas3, yield) == hash0, "the mesh is not the first state after undo")
	check(NR.Added() == 0, "NR.Added is not 0 after undo")
	out.undo = n
end)

if not args.keep then
	pcall(U.RestoreMesh)
	NR.Reset()
end

cvars.Restore()
watch.Stop()
file.CreateDir("navmeshng_navrepair")
out.errors = errors
out.error = not ok and tostring(err) or nil
file.Write("navmeshng_navrepair/" .. string.gsub(MAP, "[^%w_%-]", "_") .. "_" .. (args.tag or "run") .. "_" .. out.stamp .. ".json", util.TableToJSON(out))

if not ok then error(tostring(err), 0) end

check(errors == 0, errors .. " Lua errors")

return out
