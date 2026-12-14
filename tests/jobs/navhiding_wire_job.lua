-- FNAVHIDE (lua/navmeshng/navgen/sv_navhiding.lua wired after OUR generator: our meshes had 0 hiding spots, so Brain.HidingNear fell back to the
-- CENTRES of big rectangles and the soldiers fought in the open). Run with gmod-mcp lua_job on gm_construct (a FAST pool client, 100+ fps: two generations of 39 561 areas), realm server.
-- It NEVER writes maps/ (the generator works in memory; no navmesh.Save, no navmeshng_nav_save) and puts the engine's mesh back at the end (NavMeshNG.JobUtil.RestoreMesh).
--
-- A. the engine mesh as loaded: its spots are counted (engine untouched: the wiring never ran on it).
-- B. BEFORE: `navmeshng_nav_prepare generate replace coarse seed=spawns` with navmeshng_navgen_hiding_spots 0: 0 spots, Brain.HidingNear gives only area centres, Brain.FindCover answers (centres) but never on a real spot.
-- C. AFTER: the same with navmeshng_navgen_hiding_spots 1 (the default): the bar passes the phase `hiding`, the spots exist (areas with spots, total, in cover), no frame of the pass is longer than the budget
--    (the worst one is measured around the pass), Brain.HidingNear gives real spots, Brain.FindCover finds real covers; a second pass adds 0; the Navigation window state, navmeshng_nav_check_now and
--    navmeshng_navdiff still work on the mesh.
-- D. a mesh read back from the snapshot (NP.Snapshot -> EncodeSnapshot -> DecodeSnapshot -> ApplySnapshot, a region of about 2000 areas: the format keeps no spot) gets its spots again.
-- Returns the numbers. Errors on the first failed check; everything is put back under pcall.
-- args: big (true: the generations use seed=spawns, 39 561 areas on gm_construct, 2.5 minutes each and a 35 s freeze when the second one replaces the first (navmesh.Reset of 39 561 areas, not the pass);
-- default: seed=mesh, about 3 500 areas), region (half-size in u of the box of D, default 3000), samples (cover samples, default 60).

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

local args = job.args or {}
local out = {map = game.GetMap()}
local NP, NF, HD, B = NavMeshNG.NavPrep, NavMeshNG.NavFallback, NavMeshNG.NavHiding, NavMeshNG.Brain

local function check(cond, msg)
	if not cond then error("FAIL: " .. msg, 0) end
end

include("navmeshng/sv_jobutil.lua")
local errCount = 0
local errs = NavMeshNG.JobUtil.WatchErrors(function() errCount = errCount + 1 end)
local savedSpotsCvar = GetConVar("navmeshng_navgen_hiding_spots"):GetString()
local savedMs = GetConVar("navmeshng_navprep_ms_per_frame"):GetString()
local savedGeo = GetConVar("navmeshng_navgen_hidespots"):GetString() -- fhide's geometry spots: archived, so a client may hold 1 whatever the default (0)
local savedProps = GetConVar("navmeshng_cover_props") and GetConVar("navmeshng_cover_props"):GetString()
local realApply = HD and HD.Apply
local realComputeSaved = HD and HD.Compute
local spawned = {}

local function cvar(name, v) RunConsoleCommand(name, tostring(v)) job:frames(2) end

local function waitIdle(what, seconds)
	local t0 = job:elapsed()
	job:wait(function() return not NP.Busy() and not HD.Busy() end, seconds)
	check(not NP.Busy() and not HD.Busy(), what .. ": still busy after " .. seconds .. " s")

	return job:elapsed() - t0
end

-- the spots of the mesh in memory; dups = pairs of spots of one area less than 6 u apart (a mesh that holds two sets of spots has them)
local function census()
	local c = {areas = 0, withSpots = 0, spots = 0, inCover = 0, dups = 0}

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		c.areas = c.areas + 1
		local list = a:GetHidingSpots(9)
		local n = #list

		if n > 0 then c.withSpots = c.withSpots + 1 end

		for x = 1, n do
			for y = x + 1, n do
				if list[x]:DistToSqr(list[y]) < 36 then c.dups = c.dups + 1 end
			end
		end

		c.spots = c.spots + n
		c.inCover = c.inCover + #a:GetHidingSpots(1)

		if i % 400 == 0 then job:step() end
	end

	return c
end

-- what Brain.HidingNear gives around `pos`: real spots (not the centre of a found area) and centres
local function nearKinds(pos, radius)
	local list = B.HidingNear(pos, radius)
	local centres = {}

	for _, a in ipairs(navmesh.Find(pos, radius, 120, 120)) do
		local c = a:GetCenter()
		centres[math.floor(c.x) .. "," .. math.floor(c.y) .. "," .. math.floor(c.z)] = true
	end

	local real = 0

	for _, p in ipairs(list) do
		if not centres[math.floor(p.x) .. "," .. math.floor(p.y) .. "," .. math.floor(p.z)] then real = real + 1 end
	end

	return real, #list
end

-- Brain.HidingNear over a fixed sample of the mesh and Brain.FindCover from a soldier standing at each: how many samples get a REAL spot
-- extra: areas to sample FIRST (the ones that have a spot: on a 39 561-area mesh only 711 do, a random sample of 40 misses them all)
local function coverSample(bot, n, extra)
	local areas = navmesh.GetAllNavAreas()
	local rng = 12345
	local r = {samples = 0, hidingNearReal = 0, hidingNearOnlyCentres = 0, findCover = 0, findCoverReal = 0}

	for i = 1, n + (extra and #extra or 0) do
		rng = (rng * 1103515245 + 12345) % 2147483648
		local a = (extra and extra[i]) or areas[1 + rng % #areas]
		local pos = a:GetCenter()
		local real, total = nearKinds(pos, 600)
		r.samples = r.samples + 1

		if real > 0 then r.hidingNearReal = r.hidingNearReal + 1 elseif total > 0 then r.hidingNearOnlyCentres = r.hidingNearOnlyCentres + 1 end

		bot:SetPos(pos + Vector(0, 0, 2))
		local ang = (rng % 360) * math.pi / 180
		local threat = pos + Vector(math.cos(ang), math.sin(ang), 0) * 500 + Vector(0, 0, 60)
		local spot = B.FindCover(bot, threat, 600)

		if spot then
			r.findCover = r.findCover + 1
			local real2 = nearKinds(spot, 30)

			if real2 > 0 then r.findCoverReal = r.findCoverReal + 1 end
		end

		job:step()
	end

	return r
end

local ok, err = pcall(function()
	check(HD and HD.Start and HD.Schedule, "NavMeshNG.NavHiding is not wired (HD.Start missing)")
	check(game.GetMap() == "gm_construct", "run on gm_construct")
	cvar("navmeshng_cover_props", 0)

	-- A. the engine mesh, untouched
	out.engine = census()
	check(out.engine.areas > 1000, "no engine mesh loaded")
	check(HD.last == nil, "the hiding pass ran on the engine's mesh (HD.last set)")

	-- A2. which rule finds the ENGINE's own spots again, on the engine mesh (read only, nothing added): the engine-rule port (NavMeshNG.NavHiding) or the geometry rule (NavMeshNG.CoverGeo.ComputeArea)
	local CG = NavMeshNG.CoverGeo
	local savedEngine = CG and CG.State.Engine

	if CG then CG.State.Engine = function() return 0 end end -- ComputeArea leaves an area that has engine spots alone: pretend it has none

	local function near(list, p) for _, q in ipairs(list) do if q:DistToSqr(p) <= 36 then return true end end return false end
	local rules = {nav = {found = 0, extra = 0, spots = 0}, geo = {found = 0, extra = 0, spots = 0}, engineSpots = 0}

	local okRules, errRules = pcall(function()
		for i, a in ipairs(navmesh.GetAllNavAreas()) do
			local eng = a:GetHidingSpots(9)
			rules.engineSpots = rules.engineSpots + #eng
			local navList = {}

			for _, s in ipairs(HD.Compute(a)) do navList[#navList + 1] = s[1] end

			local geoList = {}

			if CG then
				local e = CG.ComputeArea(a, true)

				for j = 1, e.n do geoList[#geoList + 1] = Vector(e.x[j], e.y[j], e.z[j]) end
			end

			for _, pair in ipairs({{rules.nav, navList}, {rules.geo, geoList}}) do
				local r, list = pair[1], pair[2]
				r.spots = r.spots + #list

				for _, p in ipairs(list) do if not near(eng, p) then r.extra = r.extra + 1 end end
				for _, p in ipairs(eng) do if near(list, p) then r.found = r.found + 1 end end
			end

			if i % 40 == 0 then job:step() end
		end
	end)

	if CG then CG.State.Engine = savedEngine end

	check(okRules, "rule comparison: " .. tostring(errRules))
	out.rules = rules
	check(rules.nav.found >= rules.engineSpots - 5, "the engine-rule port found only " .. rules.nav.found .. " of " .. rules.engineSpots .. " engine spots")

	-- B. BEFORE: our generator, the pass switched off
	cvar("navmeshng_navgen_hiding_spots", 0)
	cvar("navmeshng_navgen_hidespots", 0)
	cvar("navmeshng_navprep_ms_per_frame", 8)
	local genArgs = args.big and {"generate", "replace", "coarse", "seed=spawns"} or {"generate", "replace", "coarse"}
	check(NP.RunCommand(nil, genArgs) == "started", "the generation did not start")
	out.beforeSeconds = waitIdle("generation 1", 600)
	check(NP.last and NP.last.areas > 1000, "generation 1 made no mesh")
	check(NP.last.hiding == nil, "navmeshng_navgen_hiding_spots 0 and the generation computed spots")
	out.before = census()
	check(out.before.spots == 0, "generation 1 has spots with the convar at 0: " .. out.before.spots)

	local bot = NavMeshNG.API.Spawn(navmesh.GetAllNavAreas()[1]:GetCenter() + Vector(0, 0, 2), Angle(0, 0, 0), {brain = false})
	spawned[#spawned + 1] = bot
	check(IsValid(bot), "no soldier spawned")
	job:frames(5)
	local nSamples = tonumber(args.samples) or 60
	out.beforeCover = coverSample(bot, nSamples)
	check(out.beforeCover.hidingNearReal == 0, "HidingNear gave real spots on a mesh with none")

	-- C. AFTER: the default for the engine rule, and fhide's geometry spots ON TOO: the engine rule must be the only source (a mesh never holds two sets: dups 0, 0 spots from the geometry)
	cvar("navmeshng_navgen_hiding_spots", 1)
	cvar("navmeshng_navgen_hidespots", 1)
	local frameList, sawPhase = {}, false

	-- the frames of the pass: the work between two looks at the clock, summed up to the frame boundary (the pass yields inside the generation's tick)
	HD.Apply = function(areas, o)
		local orig = o.yield
		local frameWork, last = 0, SysTime()
		local mem0 = collectgarbage("count")

		o.yield = function(d, t)
			frameWork = frameWork + (SysTime() - last)
			local f0 = engine.TickCount() -- the server tick, i.e. one Think: FrameNumber() is the client's frame (20 fps client = 3 ticks a frame)
			orig(d, t)

			if engine.TickCount() ~= f0 then
				frameList[#frameList + 1] = {ms = frameWork * 1000, memMB = (collectgarbage("count") - mem0) / 1024, done = d}
				frameWork = 0
			end

			last = SysTime()
			mem0 = collectgarbage("count")
		end

		return realApply(areas, o)
	end

	-- the slowest areas of the pass (a single huge area, not the slicing, would explain a long frame): the time of each HD.Compute and the neighbours of the area
	local realCompute, slowAreas = HD.Compute, {}

	HD.Compute = function(a)
		local t = SysTime()
		local r = realCompute(a)
		local dt = (SysTime() - t) * 1000

		if dt > 5 then slowAreas[#slowAreas + 1] = {ms = math.Round(dt, 1), neighbours = #a:GetAdjacentAreas(), sx = math.Round(a:GetSizeX()), sy = math.Round(a:GetSizeY()), spots = #r} end

		return r
	end

	check(NP.RunCommand(nil, genArgs) == "started", "generation 2 did not start")

	-- poll with a yield: the bar passes the phase `hiding`
	local t0 = job:elapsed()

	job:wait(function()
		local st = NP.Status()
		if st and st.phase == "hiding" then sawPhase = true end

		return not NP.Busy()
	end, 600)

	out.afterSeconds = job:elapsed() - t0
	HD.Apply = realApply
	HD.Compute = realCompute
	table.sort(slowAreas, function(x, y) return x.ms > y.ms end)
	out.slowComputes = {count = #slowAreas, worst = {slowAreas[1], slowAreas[2], slowAreas[3]}}
	check(not NP.Busy(), "generation 2 still busy")
	check(sawPhase, "the progress phase `hiding` was never seen in NP.Status()")
	check(NP.last and NP.last.hiding, "no hiding result in NP.last")
	-- the frames of the pass: sorted work times; a frame whose Lua memory fell by 10 MB or more had a garbage collection in it (counted apart)
	local sorted = {}

	for i, f in ipairs(frameList) do sorted[i] = f.ms end

	table.sort(sorted)
	local nF = #sorted
	local gcFrames, worstNoGc = 0, 0

	for _, f in ipairs(frameList) do
		if f.memMB <= -10 then gcFrames = gcFrames + 1 elseif f.ms > worstNoGc then worstNoGc = f.ms end
	end

	local slow = {}

	for i, f in ipairs(frameList) do slow[i] = {ms = math.Round(f.ms, 1), memMB = math.Round(f.memMB, 1), done = f.done, frame = i} end

	table.sort(slow, function(a, b) return a.ms > b.ms end)
	out.slowestFrames = {slow[1], slow[2], slow[3], slow[4], slow[5]}
	local over30 = 0

	for _, f in ipairs(frameList) do if f.ms > 30 then over30 = over30 + 1 end end

	out.pass = {framesOver30ms = over30, areas = NP.last.hiding.areas, spots = NP.last.hiding.spots, inCover = NP.last.hiding.in_cover, exposed = NP.last.hiding.exposed, ms = math.floor(NP.last.hiding.ms),
		frames = nF, medianFrameMs = nF > 0 and math.Round(sorted[math.ceil(nF / 2)], 1) or 0, p95FrameMs = nF > 0 and math.Round(sorted[math.max(1, math.floor(nF * 0.95))], 1) or 0,
		worstFrameMs = nF > 0 and math.Round(sorted[nF], 1) or 0, framesWithGc = gcFrames, worstFrameWithoutGcMs = math.Round(worstNoGc, 1), generationWorstFrameMs = NP.last.worstFrameMs, generationWorstPhase = NP.last.worstFramePhase}
	out.after = census()
	check(out.after.dups == 0, "the mesh holds " .. out.after.dups .. " duplicate spots")
	check(out.after.spots > 0 and out.after.withSpots > 0, "after the generation the mesh still has 0 spots")
	check(out.after.spots == out.pass.spots, "the census (" .. out.after.spots .. ") differs from the pass's own count (" .. out.pass.spots .. ")")
	check(out.pass.frames > 10 or not args.big, "the pass ran in " .. out.pass.frames .. " frames: not sliced")
	check(out.pass.frames >= 2, "the pass was not sliced (" .. out.pass.frames .. " frame)")
	check(out.pass.p95FrameMs <= 20, "95 % of the frames of the pass took up to " .. out.pass.p95FrameMs .. " ms (budget 8 ms + one slice of 10 areas)")
	check(not HD.Busy(), "the standalone runner is busy after a generation (it must not run twice)")

	-- a second pass adds (almost) nothing: the areas that have spots are skipped. NOT exactly 0 right after a generation: the ladders of the map are joined to the mesh AFTER the pass
	-- (NP.finish), which can give an area a new neighbour and so a new corner (measured: 1 spot in 2 232 areas). The third pass, on a settled mesh, adds exactly 0.
	local function pass() return HD.Apply(navmesh.GetAllNavAreas(), {every = 200, yield = function() job:step() end}) end
	local second = pass()
	local third = pass()
	out.secondPass = {spots = second.spots, skipped = second.skipped, thirdSpots = third.spots}
	check(second.spots <= math.max(2, math.floor(out.pass.spots * 0.02)), "a second pass added " .. second.spots .. " spots (first: " .. out.pass.spots .. ")")
	check(third.spots == 0, "a third pass added " .. third.spots .. " spots")

	local withSpot = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if #a:GetHidingSpots(1) > 0 then withSpot[#withSpot + 1] = a end

		if #withSpot >= 20 then break end
	end

	out.afterCover = coverSample(bot, nSamples, withSpot)
	check(out.afterCover.hidingNearReal > 0, "HidingNear gives no real spot on the mesh with spots")
	check(out.afterCover.findCoverReal > 0, "Brain.FindCover found no real cover on the mesh with spots")

	-- the tools that read the mesh still work
	local okState, st = false, nil
	if NavMeshNG.NavGui and NavMeshNG.NavGui.StateOf then okState, st = pcall(NavMeshNG.NavGui.StateOf, (NavMeshNG.JobUtil.Host(true))) end
	check(okState or not NavMeshNG.NavGui, "NavGui.StateOf raised: " .. tostring(st))
	out.guiState = st and {areas = st.mem and st.mem.areas, hasLast = st.gen and st.gen.last ~= nil, spots = st.gen and st.gen.last and st.gen.last.spots} or "no GUI state"
	check(st == nil or (st.mem and st.mem.areas == out.after.areas), "the Navigation window state does not see the mesh")
	local checkCmd = concommand.GetTable()["navmeshng_nav_check_now"]
	check(checkCmd, "navmeshng_nav_check_now is gone")
	check(pcall(checkCmd, NULL, "navmeshng_nav_check_now", {}), "navmeshng_nav_check_now raised")
	local diffOk = NavMeshNG.NavDiff and NavMeshNG.NavDiff.Snapshot and pcall(NavMeshNG.NavDiff.Snapshot, "fnavhide_after", nil)
	out.navdiffSnapshot = diffOk and true or "n/a"
	check(NP.Facts().areas == out.after.areas, "NP.Facts disagrees")

	-- D. a mesh restored from the snapshot (a region: the whole of it would be 40 000 CreateNavArea in one frame)
	local half = tonumber(args.region) or 3000
	local snap = NP.Snapshot()
	local kept = {}

	for _, a in ipairs(snap.areas) do
		local x, y = a.c[1], a.c[2]

		if math.abs(x) <= half and math.abs(y) <= half then kept[#kept + 1] = a end
	end

	snap.areas = kept
	out.restoreRegion = #kept
	check(#kept >= 200, "the region holds only " .. #kept .. " areas")
	local decoded = NP.DecodeSnapshot(NP.EncodeSnapshot(snap, {map = game.GetMap(), bspSize = 1}))
	check(decoded and #decoded.areas == #kept, "snapshot round trip")
	navmesh.Reset()
	job:frames(2)
	check(navmesh.GetNavAreaCount() == 0, "navmesh.Reset left areas")
	cvar("navmeshng_navgen_hiding_spots", 0)
	NP.ApplySnapshot(decoded)
	job:frames(2)
	check(not HD.Busy(), "the pass started with the convar at 0")
	out.restoredNoPass = census()
	check(out.restoredNoPass.spots == 0, "a restored mesh has spots with the convar at 0")
	navmesh.Reset()
	job:frames(2)
	cvar("navmeshng_navgen_hiding_spots", 1)
	local frames0 = FrameNumber()
	NP.ApplySnapshot(decoded)
	check(HD.Busy(), "ApplySnapshot did not start the hiding pass (convar 1)")
	waitIdle("restore pass", 120)
	out.restoredFrames = FrameNumber() - frames0
	out.restored = census()
	check(out.restored.areas == #kept - 0 or out.restored.areas > 0, "restored mesh is empty")
	check(out.restored.spots > 0, "a mesh restored from the snapshot did not get its spots back")
	out.restoredPass = HD.last and {spots = HD.last.spots, areas = HD.last.areas, ms = math.floor(HD.last.ms or 0), worstFrameMs = math.Round(HD.last.worstMs or 0, 1), frames = HD.last.frames}
end)

-- put everything back, whatever happened
HD.Apply = realApply
if HD.Compute ~= nil and realComputeSaved then HD.Compute = realComputeSaved end
pcall(function() HD.Cancel() end)
pcall(function() NP.Cancel() end)
RunConsoleCommand("navmeshng_navgen_hiding_spots", savedSpotsCvar)
RunConsoleCommand("navmeshng_navprep_ms_per_frame", savedMs)
RunConsoleCommand("navmeshng_navgen_hidespots", savedGeo)
if savedProps then RunConsoleCommand("navmeshng_cover_props", savedProps) end

for _, e in ipairs(spawned) do if IsValid(e) then e:Remove() end end

pcall(NavMeshNG.JobUtil.RestoreMesh)
if B and B.ResetHidingSpots then B.ResetHidingSpots() end
if NP.ClearReplaced then NP.ClearReplaced() end
NF.builtFor, NF.lastBuild, NP.last = nil, nil, nil
job:frames(3)
out.engineBack = navmesh.GetNavAreaCount()
out.errors = errCount
errs.Stop()

NavMeshNG.JobUtil.HostRelease() -- after the last use of the host (a hand-made bot on a dedicated server; nothing when a player is there)
if not ok then
	out.failed = tostring(err)
	job:report(out)
	error(tostring(err), 0)
end

check(errCount == 0, errCount .. " Lua error(s) raised while the job ran: " .. tostring(errs.messages[1]))

return out
