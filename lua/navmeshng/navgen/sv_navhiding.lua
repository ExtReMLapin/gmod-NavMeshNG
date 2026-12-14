-- HIDING SPOTS FOR A MESH THAT WAS NOT MADE BY THE ENGINE (agent fofficial, 2026-11-27).
--
-- The engine puts "hiding spots" (invisible crosses at the corners of walkable areas, the cover that `CNavArea:GetHidingSpots` returns and `Brain.HidingNear` reads)
-- ONLY while it generates or analyses a mesh (`nav_generate`, `nav_analyze`: the state FIND_HIDING_SPOTS). An area made by `navmesh.CreateNavArea`, which is all our generator
-- does (`NG.ToNavMesh`), is born with none. The rule is plain geometry and a few traces, so it is written here again in Lua, from the SDK's `CNavArea::ComputeHidingSpots`
-- (nav_area.cpp:3731) and `IsHidingSpotInCover` (nav_area.cpp:3636): a measured run on gm_construct (engine file and fresh generation) and rp_downtown_v4c_v2 found back
-- 496 of 496, 267 of 267 and 1169 of 1169 engine spots, same areas, same positions.
--
-- The rule: for each of the four sides of an area, take the extent covered by neighbours that link back (a one-way link is a "jump down" and counts as a wall; a jump area
-- is ignored); a corner whose two sides both leave at least 20 u of free edge is "a corner with walls on both sides"; the spot sits 12.5 u in from that corner. It is
-- IN_COVER (1) when 8 or more of 16 rays of 100 u (from 35.5 u up, rising 35.5 u) hit the world, or when a ceiling is within 20 u; else EXPOSED (8). Areas with the attributes
-- JUMP (2) or DONT_HIDE (512) get none. No sniper kinds (the engine's analysis adds them; nothing reads them yet except the soldier's dominance code).
--
--   HD.Compute(area) -> {{pos, flags}, ...}      the spots the engine rule gives for one area (no write)
--   HD.Apply(areas, opts) -> {areas, spots, in_cover, exposed, skipped}
--        opts.yield: function(done, total) called every opts.every (default 50) areas (a job's job:step; the frame budget of a generation)
--        opts.skip_if_present: an area that already has a spot of kind 1 or 8 is left alone (default true: never double the engine's spots on a mesh it analysed)
--        opts.blocks: NavMeshNG.NavBlocks table of the same areas (NAVSOTA1): the strips between two block-mates are not read (same spots)
--
-- CNavArea has AddHidingSpot but no way to remove or clear a spot, so Apply twice doubles them: the skip rule above is what makes a second call harmless.
--
-- FNAVHIDE (2026-11-27): it is wired, behind `navmeshng_navgen_hiding_spots` (default 1: a demonstrated gap, our generator made 0 spots). The 5 s of work of a 39 561-area mesh are spread over
-- frames (the budget `navmeshng_navprep_ms_per_frame`):
--   HD.Wanted() -> bool                          the convar
--   HD.Start(areas, opts, onDone) -> true | false, why   the sliced run: a Think hook that exists only while it runs (opts.clock, opts.every, opts.reason, opts.to: tests and the command)
--   HD.Step()                                    one frame of it (the hook; tests call it by hand)       HD.Busy() / HD.Status() / HD.Cancel()
--   HD.Schedule(reason, opts) -> true | false, why   start it over the mesh in memory (every path that lays down a mesh that is not the engine's calls this; inside the
--                                                generation job NP.Generate runs HD.Apply itself in the same coroutine and the same progress bar, phase "hiding")
--   HD.Summary(result, total) -> one line (<= 200 bytes, a chat line)
-- The engine mesh is never touched: an area that has a spot is skipped, and only the paths that build OUR mesh call it.

NavMeshNG = NavMeshNG or {}

local HD = {}
NavMeshNG.NavHiding = HD

local MASK = MASK_NPCSOLID_BRUSHONLY
local UP = Vector(0, 0, 35.5)
local STEP = math.pi / 8

HD.IN_COVER = 1
HD.EXPOSED = 8
HD.CORNER_SIZE = 20 -- a side must leave this much free edge at the corner
HD.INSET = 12.5
HD.COLLISION = 30 -- two spots of one area are at least this far apart
HD.EVERY = 10 -- areas between two looks at the clock of a sliced run (about 1.3 ms of work on our meshes)

NavMeshNG.AddCvar("navmeshng_navgen_hiding_spots", "1", "FNAVHIDE: 1 = after the addon's own navmesh generator builds a mesh (navmeshng_nav_prepare generate, the automatic fallback), reads one back from data/navmeshng_nav, or builds one from the node graph, the hiding spots (the corners the soldiers take cover at, Brain.HidingNear) are computed for it with the engine's own rule, spread over frames (5 s of work for 39 561 areas); the engine's own meshes are never touched (an area that has a spot is skipped). Without it a generated mesh has NO spot and the soldiers fight in the open. 0 = no spot on our meshes")

function HD.InCover(spot)
	local from = spot + UP
	local tr = util.TraceLine({start = from, endpos = from + Vector(0, 0, 20), mask = MASK})

	if tr.Fraction ~= 1 then return true end

	local n = 0

	for k = 0, 15 do
		local ang = k * STEP
		local t = util.TraceLine({start = from, endpos = from + Vector(100 * math.cos(ang), 100 * math.sin(ang), 35.5), mask = MASK})

		if t.Fraction ~= 1 then n = n + 1 end
	end

	return n >= 8
end

local function place(a, corner)
	local mx, my = 1, 1

	if corner == 1 then mx = -1
	elseif corner == 3 then my = -1
	elseif corner == 2 then mx, my = -1, -1 end

	local cp = a:GetCorner(corner)
	local off = HD.INSET
	local tries = {Vector(off * mx, off * my, 0), Vector(off * mx, a:GetSizeY() * 0.5 * my, 0), Vector(a:GetSizeX() * 0.5 * mx, off * my, 0), Vector(a:GetSizeX() * 0.5 * mx, a:GetSizeY() * 0.5 * my, 0), Vector(mx, my, 0)}

	for _, d in ipairs(tries) do
		local p = cp + d

		if a:IsOverlapping(p) then return p end
	end

	return cp
end

function HD.Compute(a)
	if a:HasAttributes(2) or a:HasAttributes(512) then return {} end

	local nw, se = a:GetCorner(0), a:GetCorner(2)
	local cc = {[0] = 0, 0, 0, 0} -- NW NE SE SW
	local size = HD.CORNER_SIZE

	for d = 0, 3 do -- north east south west
		local lo, hi = 999999.9, -999999.9
		local horiz = d == 0 or d == 2

		for _, o in ipairs(a:GetAdjacentAreasAtSide(d)) do
			if o:IsConnected(a) and not o:HasAttributes(2) then
				local onw, ose = o:GetCorner(0), o:GetCorner(2)

				if horiz then
					if onw.x < lo then lo = onw.x end
					if ose.x > hi then hi = ose.x end
				else
					if onw.y < lo then lo = onw.y end
					if ose.y > hi then hi = ose.y end
				end
			end
		end

		if d == 0 then
			if lo - nw.x >= size then cc[0] = cc[0] + 1 end
			if se.x - hi >= size then cc[1] = cc[1] + 1 end
		elseif d == 2 then
			if lo - nw.x >= size then cc[3] = cc[3] + 1 end
			if se.x - hi >= size then cc[2] = cc[2] + 1 end
		elseif d == 1 then
			if lo - nw.y >= size then cc[1] = cc[1] + 1 end
			if se.y - hi >= size then cc[2] = cc[2] + 1 end
		else
			if lo - nw.y >= size then cc[0] = cc[0] + 1 end
			if se.y - hi >= size then cc[3] = cc[3] + 1 end
		end
	end

	local spots = {}

	for corner = 0, 3 do
		if cc[corner] == 2 then
			local pos = place(a, corner)
			local clash = false

			if corner ~= 0 then -- as the engine: its `!c ||` never checks the first corner
				for _, s in ipairs(spots) do
					if (s[1] - pos):Length() < HD.COLLISION then clash = true end
				end
			end

			if not clash then
				spots[#spots + 1] = {pos, HD.InCover(pos) and HD.IN_COVER or HD.EXPOSED}
			end
		end
	end

	return spots
end

function HD.Apply(areas, opts)
	opts = opts or {}
	local skipPresent = opts.skip_if_present ~= false
	local every = opts.every or 50
	local r = {areas = 0, spots = 0, in_cover = 0, exposed = 0, skipped = 0, scanned = 0, blockSkipped = 0}
	-- NAVSOTA1 (R4): opts.blocks = the table of NavMeshNG.NavBlocks built over THESE areas. A strip with block-mates on two opposite sides has a neighbour that meets its whole side on
	-- each: no corner has two sides with 20 u of free edge, so the rule below gives it no spot. It is skipped without the four engine reads of HD.Compute (same spots, tested)
	local blockSkip = opts.blocks and opts.blocks.skipId

	for i, a in ipairs(areas) do
		if blockSkip and blockSkip[a:GetID()] then
			r.blockSkipped = r.blockSkipped + 1
		elseif skipPresent and #a:GetHidingSpots(9) > 0 then
			r.skipped = r.skipped + 1
		else
			local list = HD.Compute(a)

			if #list > 0 then r.areas = r.areas + 1 end

			for _, s in ipairs(list) do
				a:AddHidingSpot(s[1], s[2])
				r.spots = r.spots + 1

				if s[2] == HD.IN_COVER then r.in_cover = r.in_cover + 1 else r.exposed = r.exposed + 1 end
			end
		end

		if opts.yield and i % every == 0 then opts.yield(i, #areas) end
	end

	r.scanned = #areas

	return r
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- FNAVHIDE: the sliced run. A coroutine resumed by a Think hook that exists only while it runs (no permanent Think), as the generator's own (NP.Start).

-- the soldiers' list of spots per area (Brain.HidingNear) is by area id and never expires: dropped whenever the mesh or its spots change
function HD.MeshChanged()
	NavMeshNG.Bridge.ResetHidingSpots() -- the soldier's lists of spots per area and its cover cache (fhide), read through the same spots
	if NavMeshNG.NavData and NavMeshNG.NavData.MeshChanged then NavMeshNG.NavData.MeshChanged() end -- NM-17: the analysis was about the mesh and its spots as they were
end

function HD.Wanted()
	return NavMeshNG.Cvar("navmeshng_navgen_hiding_spots") == 1
end

local running -- {co, areas, count, clock, sliceEnd, frames, worstMs, t0, onDone, reason, progress, sendAt, to}

function HD.Busy()
	return running ~= nil
end

function HD.Status()
	if not running then return nil end

	return {reason = running.reason, done = running.done, total = #running.areas, frames = running.frames, pct = math.floor(running.progress:Pct() * 100)}
end

-- one line for the chat / console: the numbers of a result (HD.Apply's table plus ms, worstMs, frames when the run measured them); total = the areas of the mesh
function HD.Summary(r, total)
	total = total or r.scanned or 0
	local secs = (r.ms or 0) / 1000

	if (r.spots or 0) == 0 then
		return string.format("hiding spots: none added (%d of the %d areas already had some, the others have no corner that fits the rule).", r.skipped or 0, total)
	end

	return string.format("hiding spots: %d in %d of %d areas (%d in cover, %d exposed), computed in %.1f s%s.", r.spots, r.areas or 0, total, r.in_cover or 0, r.exposed or 0, secs,
		r.worstMs and string.format(", longest frame %d ms", math.floor(r.worstMs + 0.5)) or "")
end

local function finish(res, why)
	local job = running
	running = nil
	hook.Remove("Think", "navmeshng_navhiding_run")

	if not job then return end

	if res then
		res.ms = (job.clock() - job.t0) * 1000
		res.worstMs, res.frames = job.worstMs, job.frames
	end

	job.progress:Finish(res ~= nil, res and HD.Summary(res, #job.areas) or tostring(why))
	local NP = NavMeshNG.NavPrep

	if NP and NP.SendProgress then pcall(NP.SendProgress, job, true) end

	HD.MeshChanged()
	HD.last = res
	HD.lastFail = (not res) and tostring(why) or nil

	if job.onDone then job.onDone(res, why) end
end

-- areas: the list to look at (navmesh.GetAllNavAreas()). opts: clock (a function giving seconds, tests), every, reason, to (the player who asked: the bar goes to him). onDone(result, why).
function HD.Start(areas, opts, onDone)
	if running then
		return false, "a hiding-spot run is already under way"
	end

	opts = opts or {}
	local NPG = NavMeshNG.NavProgress
	local clock = opts.clock or SysTime
	local every = opts.every or HD.EVERY
	local job = {areas = areas, count = navmesh.GetNavAreaCount(), clock = clock, frames = 0, worstMs = 0, done = 0, onDone = onDone, reason = opts.reason or "?", sendAt = 0, to = opts.to, sliceEnd = 0}
	job.progress = NPG.New({hiding = 1})
	job.t0 = clock()

	job.co = coroutine.create(function()
		-- NAVSOTA1 (R4): the sidecar table of blocks (opts.blocks of HD.Apply) is on the branch navmeshng-ui; no table here
		return HD.Apply(areas, {every = every, yield = function(done, total)
			job.done = done
			local now = clock()
			job.progress:Update("hiding", done, total, now)

			if now >= job.sendAt then
				local NP = NavMeshNG.NavPrep

				if NP and NP.SendProgress then pcall(NP.SendProgress, job) end
			end

			if now >= job.sliceEnd then coroutine.yield() end
		end})
	end)

	running = job
	NavMeshNG.Fault.Hook("Think", "navmeshng_navhiding_run", HD.Step)

	return true
end

function HD.Step()
	local job = running

	if not job then return end

	local t0 = job.clock()
	job.sliceEnd = t0 + NavMeshNG.SliceSeconds()

	-- fewer areas than at the start: a generation or a restore replaced the mesh under the run, the areas in hand are gone (using them would raise). More: areas were ADDED
	-- (by an edit of the live mesh): the ones in hand are still there, the new ones get no spot
	local count = navmesh.GetNavAreaCount()

	if count < job.count then
		return finish(nil, "the mesh changed while the hiding spots were computed")
	end

	job.count = count

	local ok, res = coroutine.resume(job.co)
	job.frames = job.frames + 1
	local ms = (job.clock() - t0) * 1000

	if ms > job.worstMs then job.worstMs = ms end

	if not ok then
		finish(nil, "error: " .. tostring(res))
	elseif coroutine.status(job.co) == "dead" then
		finish(res)
	end
end

function HD.Cancel()
	if running then finish(nil, "cancelled") end
end

-- roomkey1 (B9): a mesh renewed under a run (the size may be the same: a restore) leaves the run with areas that are gone; the run ends (every renewal point calls NavMeshNG.Bridge.Changed)
NavMeshNG.Bridge.OnChanged("navhiding", function(reason)
	if running then finish(nil, "the mesh was renewed while the hiding spots were computed (" .. tostring(reason) .. ")") end

	HD.MeshChanged() -- the soldiers' list of spots per area id, the cover cache and the navdata analysis are about the old areas
end)

-- The default end of a run nobody waits for (a mesh read back at map load...): the console line.
local function report(res, why)
	if res then
		print("[NavMeshNG] " .. HD.Summary(res))
	elseif why ~= "cancelled" then
		print("[NavMeshNG] hiding spots not computed: " .. tostring(why))
	end
end

-- Starts the run over the mesh in memory. reason: who asks ("snapshot", "node graph", "restore"). Returns true, or false and why (off, no area, busy).
function HD.Schedule(reason, opts)
	if not HD.Wanted() then
		return false, "navmeshng_navgen_hiding_spots is 0"
	end

	if running then
		return false, "a hiding-spot run is already under way"
	end

	local NP = NavMeshNG.NavPrep

	if NP and NP.Busy and NP.Busy() then
		return false, "a generation is running: it does its own hiding-spot pass at its end"
	end

	if navmesh.GetNavAreaCount() == 0 then
		return false, "no walking area"
	end

	opts = table.Copy(opts or {})
	opts.reason = reason

	return HD.Start(navmesh.GetAllNavAreas(), opts, opts.onDone or report)
end
