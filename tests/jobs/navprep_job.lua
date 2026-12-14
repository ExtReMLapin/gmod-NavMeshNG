-- Map preparation on a REAL map with no navmesh (N-2, N-3; lua/navmeshng/sv_navprep.lua), run with gmod-mcp lua_job on d1_trainstation_02 (any HL2 campaign map
-- with a node graph and no .nav works), realm server. 1) the report says what the map has (the node-graph mesh the addon built); 2) `navmeshng_nav_prepare` is refused
-- to a player who is not superadmin; 3) `navmeshng_nav_prepare generate save` on an emptied map builds a mesh with the generator IN MEMORY over several frames (the
-- runner is busy meanwhile and reports progress), writes data/navmeshng_nav/<map>.json and NEVER maps/<map>.nav; 4) the file decodes to the same areas and links;
-- 5) N-3: the generator with the node graph IGNORED (a map with neither .nav nor .ain) makes a mesh a soldier walks 20 m or more across; 6) a cap too small refuses the
-- map with a reason and builds nothing. The map's own fallback mesh is rebuilt at the end. Errors on the first failed check.

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

local function check(cond, msg)
	if not cond then
		error("FAIL: " .. msg, 0)
	end
end

local NF, NP = NavMeshNG.NavFallback, NavMeshNG.NavPrep
local out = {map = game.GetMap()}
local spawned = {}
local savePath = NP.SavePath(game.GetMap())
local oldPath = savePath:gsub("%.json$", "_old.json")
local cmd = concommand.GetTable()["navmeshng_nav_prepare"]
local origOpen = file.Open
local sliceTop = NP.SLICE
local savedGen = GetConVar("navmeshng_fallback_generate"):GetString() -- archived: put back whatever happens

local function cleanup()
	for _, e in ipairs(spawned) do
		if IsValid(e) then
			e:Remove()
		end
	end

	file.Delete(savePath)
	file.Delete(oldPath)
end

local function emptyMesh()
	navmesh.Reset()
	NF.builtFor = nil
	NF.lastBuild = nil
	NP.last = nil
	job:frames(2)
	check(navmesh.GetNavAreaCount() == 0, "navmesh.Reset left areas")
end

local function waitIdle(seconds)
	local t0 = job:elapsed()
	job:wait(function() return not NP.Busy() end, seconds)
	check(not NP.Busy(), "the generation did not end in " .. seconds .. " s")

	return job:elapsed() - t0
end

local ok, err = pcall(function()
	check(not file.Exists("maps/" .. game.GetMap() .. ".nav", "GAME"), "this map has a .nav: run the job on an HL2 campaign map (d1_trainstation_02)")
	check(cmd ~= nil, "the navmeshng_nav_prepare command is not registered")
	check(file.Exists("maps/graphs/" .. game.GetMap() .. ".ain", "GAME"), "this map has no node graph")

	for _, e in ipairs(ents.GetAll()) do
		if e:IsNPC() then
			e:Remove()
		end
	end

	-- 1. the report of the map as it is: the addon's fallback mesh from the node graph
	job:wait(function() return NF.HasMesh() or CurTime() > 8 end, 12)

	if not NF.HasMesh() then
		NF.Ensure()
	end

	local facts = NP.Facts()
	out.facts = facts
	check(facts.hasNavFile == false, "hasNavFile")
	check(facts.hasAin == true, "hasAin")
	check(facts.areas >= 100, "areas " .. tostring(facts.areas))
	check(facts.builtBy == "node graph", "builtBy " .. tostring(facts.builtBy))
	check(facts.pieces and facts.pieces.areas == facts.areas and facts.pieces.pieces >= 1 and facts.pieces.fraction > 0 and facts.pieces.fraction <= 1, "pieces")
	local text = table.concat(NP.Report(facts), "\n")
	check(text:find("built in memory", 1, true) and text:find(tostring(facts.areas), 1, true), "report: " .. text)

	-- 2. a player who is not superadmin is refused: nothing starts on an empty map
	emptyMesh()

	local fake = {IsValid = function() return true end, IsSuperAdmin = function() return false end, ChatPrint = function() error("a refused player was answered") end}
	cmd(fake, "navmeshng_nav_prepare", {"generate"})
	check(not NP.Busy(), "a player who is not superadmin started a generation")
	check(navmesh.GetNavAreaCount() == 0, "areas appeared")

	-- an unknown word starts nothing either
	cmd(NULL, "navmeshng_nav_prepare", {"generate", "wipe"})
	check(not NP.Busy(), "an unknown argument started a generation")

	-- 3. `generate save` from the console: in memory, over several frames, saved to data/navmeshng_nav, never to maps/
	file.Delete(savePath)
	local realSlice = NP.SLICE
	NP.SLICE = 0.0003 -- this map is small: a tiny slice makes the sampling share its frames visibly
	cmd(NULL, "navmeshng_nav_prepare", {"generate", "save"})
	check(NP.Busy(), "the command did not start the generation")
	local frames0 = FrameNumber()
	local st = NP.Status()
	check(st and st.phase, "no status while running")
	local took = waitIdle(120)
	NP.SLICE = realSlice
	out.generateFrames, out.generateSeconds = FrameNumber() - frames0, took
	check(out.generateFrames > 10, "the generation ran in " .. out.generateFrames .. " frames: not spread over frames")
	check(NP.last and NP.last.areas >= 100, "no result: " .. tostring(NP.last and NP.last.areas))
	check(navmesh.GetNavAreaCount() == NP.last.areas, "areas in memory " .. navmesh.GetNavAreaCount() .. " vs result " .. NP.last.areas)
	out.generated = {areas = NP.last.areas, cells = NP.last.cells, rects = NP.last.rects, kept = NP.last.kept, failed = NP.last.failed, seconds = math.Round(NP.last.seconds, 2), seeds = NP.last.seeds}
	check(NP.last.failed == 0, NP.last.failed .. " areas the engine refused")
	check(NF.builtFor == game.GetMap() and NF.lastBuild.source == "generator", "the fallback's state was not updated")
	check(NP.Facts().builtBy == "own mesh generator", "facts after the build: " .. tostring(NP.Facts().builtBy))
	check(not file.Exists("maps/" .. game.GetMap() .. ".nav", "GAME"), "a .nav file appeared in maps/")

	-- 4. the file holds the same areas and links
	check(file.Exists(savePath, "DATA"), "no file " .. savePath)
	local snap = NP.DecodeSnapshot(util.JSONToTable(file.Read(savePath, "DATA")))
	check(#snap.areas == navmesh.GetNavAreaCount(), "saved " .. #snap.areas .. " areas, " .. navmesh.GetNavAreaCount() .. " in memory")
	local links, memLinks = 0, 0

	for _, a in ipairs(snap.areas) do
		links = links + #a.to
	end

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		memLinks = memLinks + #a:GetAdjacentAreas()
	end

	check(links == memLinks, "saved " .. links .. " links, " .. memLinks .. " in memory")
	out.saved = {areas = #snap.areas, links = links, bytes = file.Size(savePath, "DATA")}

	-- connectivity of the generated mesh, as the report gives it
	local facts2 = NP.Facts()
	out.pieces = facts2.pieces

	-- 5. N-3: the node graph IGNORED (a map with neither): a soldier walks 20 m or more across a mesh the generator made from the spawns and the lattice alone
	emptyMesh()
	local done, reason
	NP.Start({noAin = true, cell = NP.COARSE_CELL, cap = 400000}, function(res, why) done, reason = res, why end)
	waitIdle(180)
	check(done, "no mesh without the node graph: " .. tostring(reason))
	out.noAin = {areas = done.areas, cells = done.cells, seconds = math.Round(done.seconds, 2), seeds = done.seeds}
	check(done.areas >= 50, "only " .. done.areas .. " areas without the node graph")

	-- the biggest piece of the mesh, then the area farthest from a start in it
	local sizes = NF.PieceSizes()
	local bestSize, startArea = 0, nil

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if sizes[a:GetID()] > bestSize then
			bestSize, startArea = sizes[a:GetID()], a
		end
	end

	local seen, queue, far, farD = {[startArea:GetID()] = true}, {startArea}, startArea, 0

	for _, a in ipairs(queue) do
		for _, n in ipairs(a:GetAdjacentAreas()) do
			if not seen[n:GetID()] then
				seen[n:GetID()] = true
				queue[#queue + 1] = n
			end
		end
	end

	-- the ends of the walk stand on a real floor: on d1_trainstation_02 the farthest area of the piece (523, 26 x 377 u at -26 -1228) lies on a SKY-textured surface 4 u
	-- below its centre, and the spawn check refuses a place whose floor is the sky ("over a place with no floor": the red "no soldier" of ng6; resol1). Such areas are
	-- counted (out.span.skyAreas: the generator puts areas on sky brushes, a matter for the generator) and not used as an end.
	local floorTrace = {mask = MASK_NPCSOLID_BRUSHONLY}
	local skyAreas = 0

	local function realFloor(a)
		local c = a:GetCenter()
		floorTrace.start, floorTrace.endpos = c + Vector(0, 0, 8), c - Vector(0, 0, 64)
		local tr = util.TraceLine(floorTrace)

		return tr.Hit and not tr.HitSky
	end

	local ends = {}

	for _, a in ipairs(queue) do
		if realFloor(a) then
			ends[#ends + 1] = a
		else
			skyAreas = skyAreas + 1
		end
	end

	for _, a in ipairs(ends) do
		local d = a:GetCenter():Distance2D(startArea:GetCenter())

		if d > farD then
			far, farD = a, d
		end
	end

	-- farthest from the farthest: the longest straight line across the piece
	local a0 = far
	farD = 0

	for _, a in ipairs(ends) do
		local d = a:GetCenter():Distance2D(a0:GetCenter())

		if d > farD then
			far, farD = a, d
		end
	end

	out.span = {pieceAreas = #queue, span = math.floor(farD), skyAreas = skyAreas}
	check(farD >= 1050, "the biggest piece spans only " .. farD .. " u")

	local startPos = a0:GetCenter() + Vector(0, 0, 4)
	local goal = far:GetCenter()
	local bot = NavMeshNG.API.Spawn(startPos, Angle(0, 0, 0), {brain = false})
	spawned[#spawned + 1] = bot
	check(IsValid(bot), "no soldier")
	local result, why

	NavMeshNG.API.Do(bot, function(self)
		result, why = NavMeshNG.Nav.MoveTo(self, goal, {speed = 250, tolerance = 48, maxTime = 90})
	end)

	job:wait(function() return result ~= nil end, 95)
	out.walk = {result, why, math.floor(startPos:Distance2D(goal)), IsValid(bot) and math.floor(bot:GetPos():Distance2D(goal))}
	check(result == "ok", "walk of " .. math.floor(startPos:Distance2D(goal)) .. " u over the generated mesh: " .. tostring(result) .. " " .. tostring(why))
	bot:Remove()
	job:frames(3)

	-- 6. a cap too small: refused with a reason, nothing built
	emptyMesh()
	local capRes, capWhy = "unset", "unset"
	NP.Start({noAin = true, cap = 300}, function(res, w) capRes, capWhy = res, w end)
	waitIdle(60)
	check(capRes == nil and tostring(capWhy):find("too big", 1, true), "cap: " .. tostring(capRes) .. " " .. tostring(capWhy))
	check(navmesh.GetNavAreaCount() == 0, "a refused map left areas")
	out.cap = capWhy

	-- 7. N-3 end to end through the seam: navmeshng_fallback_generate 1 and a map that answers "no node graph" (file.Open refuses the .ain): NF.Ensure starts the
	-- generation by itself, a soldier spawned meanwhile gets no "cannot walk" warning, and the mesh is there when it ends
	file.Delete("navmeshng_navfallback/" .. game.GetMap() .. ".json") -- a map with neither has no cache of the node-graph plan either (the final Ensure makes it again)
	emptyMesh()
	local realOpen = file.Open
	local A = NavMeshNG.API
	local savedWarned = A.NavWarned
	A.NavWarned = nil
	NP.attempted = nil

	file.Open = function(path, mode, where)
		if tostring(path):find("%.ain$") then return nil end

		return realOpen(path, mode, where)
	end

	GetConVar("navmeshng_fallback_generate"):SetString("1")
	local built, whyNot = NF.Ensure({nocache = true})
	local busy = NP.Busy()
	local warned = A.CheckNavmesh()
	file.Open = realOpen
	check(built == false and tostring(whyNot):find("no node graph", 1, true), "Ensure: " .. tostring(built) .. " " .. tostring(whyNot))
	check(busy, "Ensure did not start the generation")
	check(warned == false and A.NavWarned == nil, "the soldier's warning was given while the mesh is being made")
	waitIdle(120)
	A.NavWarned = savedWarned
	check(NF.HasMesh() and NF.builtFor == game.GetMap() and NF.lastBuild.source == "generator", "no mesh after the background generation")
	check(NF.Ensure({nocache = true}) == true, "Ensure after the build")
	out.seam = {areas = navmesh.GetNavAreaCount()}
end)

-- the map's own mesh back
file.Open = origOpen
NP.SLICE = sliceTop
GetConVar("navmeshng_fallback_generate"):SetString(savedGen)
cleanup()
navmesh.Reset()
NF.builtFor = nil
NF.lastBuild = nil
NF.Ensure()
job:frames(2)
out.restored = navmesh.GetNavAreaCount()

if not ok then
	error(err, 0)
end

return out
