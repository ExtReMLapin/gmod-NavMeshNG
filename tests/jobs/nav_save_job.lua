-- NAVSAVE-1 on the real engine (lua/navmeshng/sv_navsave.lua, sv_navread.lua), run with gmod-mcp lua_job, realm server. Two modes, chosen by the map:
--
-- A) THE MAP HAS A .nav (gm_construct, the battery's map; the owner's file): NOTHING IS WRITTEN. Checks, read-only: `navmeshng_nav_save` with no `confirm` prints the file's real size
--    and creates no backup and no file; `navmeshng_nav_save_allowed 0` and a player who is not superadmin are refused; the reader parses the engine's own 7 MB file to its last byte
--    and agrees with the mesh the engine loaded from it (area count, every corner, links, attributes, ladders); the file is REBUILT in memory from that parse (the restore's
--    rebuild, no write) and 40 engine paths on the rebuilt mesh are as long as on the original; the engine's mesh is put back at the end (navmesh.Load, blocked marks
--    re-applied). The SHA256 of the map's .nav is the same at the start and at the end (the job says it).
-- B) THE MAP HAS NO .nav (an HL2 campaign map with a node graph; use one NO OTHER JOB USES, d2_coast_03, because maps/<map>.nav lands in the game folder that every client of the
--    machine shares): the real write. 1. the .ain fallback mesh gets decorations (hiding spots, an attribute, a place, 2 blocked marks, a one-way link); 2. no `confirm`: nothing
--    written; 3. `confirm`: the file is created, no backup (nothing to back up), a manifest of kind created, the file is read back, Reset + Load give the same areas, links,
--    spots, attributes, ladders (the blocked marks are lost: said), and 40 paths are the same; 4. the mesh is changed and saved again over the EXISTING file: the backup is
--    byte for byte the first file (the SHA256 of the manifest is its SHA256), the file changed; 5. navmeshng_nav_restore of that backup: the current file backed up again, the mesh
--    rebuilt from the parse, saved; the saved file is compared area by area with the first one, and the job says whether it is identical byte for byte. LEAVES maps/<map>.nav and the
--    files of data/navmeshng_navbackup: the CALLER copies the .nav to <work>\navmesh-research\generated\, then deletes it from garrysmod/maps and the data files (Lua cannot delete in maps/).
--    It refuses to run on gm_construct and gm_flatgrass whatever happens, and checks both owner files' SHA256 at the start and at the end.
-- Errors on the first failed check; 0 Lua errors required (ErrorNoHalt wrapped).

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

local function check(cond, msg)
	if not cond then
		error("FAIL: " .. msg, 0)
	end
end

local NS, NR, JU = NavMeshNG.NavSave, NavMeshNG.NavRead, NavMeshNG.JobUtil
check(NS and NR, "NavMeshNG.NavSave / NavMeshNG.NavRead are not loaded")

if not JU then
	include("navmeshng/sv_jobutil.lua")
	JU = NavMeshNG.JobUtil
end

local map = game.GetMap()
local path = "maps/" .. map .. ".nav"
local out = {map = map}
local actionErrors = 0
include("navmeshng/sv_jobutil.lua")
local errWatch

errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

local cv = JU.Cvars()
local OWNER = {"maps/gm_construct.nav", "maps/gm_flatgrass.nav"}
local ownerShaStart = {}

for _, f in ipairs(OWNER) do
	local d = file.Read(f, "MOD")
	ownerShaStart[f] = d and util.SHA256(d) or "none"
end

out.ownerStart = ownerShaStart

local function joined(lines)
	return table.concat(lines, "\n")
end

local function backupFiles()
	local list = file.Find(NS.BACKUP_DIR .. "/*", "DATA")
	table.sort(list)

	return list
end

local function links()
	local n = 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		n = n + #a:GetAdjacentAreas()
	end

	return n
end

local function liveCounts()
	local c = {areas = navmesh.GetNavAreaCount(), links = links(), spots = 0, ladders = 0, attr = {}, blocked = 0}
	local seen = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, f in ipairs({1, 2, 4, 8}) do
			c.spots = c.spots + #(a:GetHidingSpots(f) or {})
		end

		for _, l in ipairs(a:GetLadders() or {}) do
			if not seen[l:GetID()] then
				seen[l:GetID()] = true
				c.ladders = c.ladders + 1
			end
		end

		-- the engine clears the STAIRS bit (4096) when it loads a file: left out of the comparison
		local at = bit.band(a:GetAttributes(), bit.bnot(4096))

		if at ~= 0 then
			c.attr[at] = (c.attr[at] or 0) + 1
		end

		if a:IsBlocked() then
			c.blocked = c.blocked + 1
		end
	end

	return c
end

-- 40 fixed pairs of area centres and the length of the engine path of a brainless soldier between them (as the job)
local pairsList

local function pickPairs()
	local areas = navmesh.GetAllNavAreas()
	local seed = 12345
	pairsList = {}

	local function rnd(n)
		seed = (seed * 1103515245 + 12345) % 2147483648

		return seed % n + 1
	end

	for _ = 1, 40 do
		local a, b = areas[rnd(#areas)], areas[rnd(#areas)]

		if a ~= b then
			pairsList[#pairsList + 1] = {a:GetCenter() + Vector(0, 0, 4), b:GetCenter()}
		end
	end
end

local function lengths()
	local bot = NavMeshNG.API.Spawn(pairsList[1][1], Angle(0, 0, 0), {brain = false})
	local res = {}

	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1])
		job:frames(3)
		bot.loco:ClearStuck()
		local pth = Path("Follow")
		pth:SetMinLookAheadDistance(300)
		pth:SetGoalTolerance(20)
		local ok = pth:Compute(bot, pr[2])
		res[i] = ok and math.Round(pth:GetLength()) or -1
	end

	bot:Remove()

	return res
end

local function compareLengths(a, b)
	local same = 0

	for i = 1, #a do
		if a[i] == b[i] or (a[i] > 0 and b[i] > 0 and math.abs(a[i] - b[i]) <= math.max(2, a[i] * 0.01)) then
			same = same + 1
		end
	end

	return same, #a
end

-- two parsed meshes, area by area in file order (a Lua-built mesh has sequential ids): how many areas differ in corners, attributes, links, spots, place
local function structuralDiff(pa, pb)
	local diff = {areas = #pa.areas == #pb.areas and 0 or math.abs(#pa.areas - #pb.areas), corners = 0, attr = 0, links = 0, spots = 0, place = 0, ladders = math.abs(#pa.ladders - #pb.ladders)}

	for i = 1, math.min(#pa.areas, #pb.areas) do
		local a, b = pa.areas[i], pb.areas[i]

		for k = 1, 3 do
			if math.abs(a.nw[k] - b.nw[k]) > 1e-3 or math.abs(a.se[k] - b.se[k]) > 1e-3 then
				diff.corners = diff.corners + 1

				break
			end
		end

		if math.abs(a.neZ - b.neZ) > 1e-3 or math.abs(a.swZ - b.swZ) > 1e-3 then
			diff.corners = diff.corners + 1
		end

		if bit.band(a.attr, bit.bnot(4096)) ~= bit.band(b.attr, bit.bnot(4096)) then
			diff.attr = diff.attr + 1
		end

		if #a.out ~= #b.out then
			diff.links = diff.links + 1
		end

		if #a.spots ~= #b.spots then
			diff.spots = diff.spots + 1
		end

		if (pa.places[a.place] or "") ~= (pb.places[b.place] or "") then
			diff.place = diff.place + 1
		end
	end

	return diff
end

local function noDiff(d)
	return d.areas == 0 and d.corners == 0 and d.attr == 0 and d.links == 0 and d.spots == 0 and d.place == 0 and d.ladders == 0
end

local console = nil -- the server console: a nil player
local meshTouched = false

local ok, err = pcall(function()
	check(map ~= "gm_construct" or file.Exists(path, "MOD"), "gm_construct without its .nav?")
	local hasNav = file.Exists(path, "GAME")

	-- ------------------------------------------------------------------------------------------------------------------------------ A) the map has a .nav: read only
	if hasNav then
		out.mode = "A (read only)"
		local original = file.Read(path, "MOD")
		check(original and #original > 0, "cannot read " .. path .. " through MOD (is the .nav an addon's? the dry run reads the game folder)")
		local sha0 = util.SHA256(original)
		out.navSha, out.navSize = sha0, #original
		local before = backupFiles()

		-- 1. no confirm: prints, writes nothing
		local lines = NS.Command(console, "save", {})
		local text = joined(lines)
		check(text:find(map, 1, true), "the preview does not name the map: " .. text)
		check(text:find("EXISTS (game folder, " .. #original .. " bytes)", 1, true), "the preview does not give the real size " .. #original .. ": " .. text)
		check(text:find("navmeshng_navbackup/" .. map .. "_", 1, true), "the preview does not name the backup")
		check(text:find("navmeshng_nav_save confirm", 1, true), "the preview does not say how to confirm")
		check(#backupFiles() == #before, "the preview created a file in data/navmeshng_navbackup")
		local again = file.Read(path, "MOD")
		check(again == original, "the preview changed the .nav")

		-- 2. refusals
		cv.Set("navmeshng_nav_save_allowed", "0")
		text = joined(NS.Command(console, "save", {"confirm"}))
		check(text:find("navmeshng_nav_save_allowed is 0", 1, true), "allowed 0 did not refuse: " .. text)
		cv.Restore()
		local fake = {IsValid = function() return true end, IsSuperAdmin = function() return false end, IsListenServerHost = function() return false end, ChatPrint = function() end, Nick = function() return "x" end}
		text = joined(NS.Command(fake, "save", {"confirm"}))
		check(text:find("not allowed", 1, true), "a player was not refused: " .. text)
		check(file.Read(path, "MOD") == original and #backupFiles() == #before, "a refusal changed something")

		-- the live mesh of a map loaded a while ago is NOT the file's: 11 s after InitPostEntity the passes of sv_navsliver.lua (perches, steep slopes: 70 links cut) and sv_navrepair.lua (1 link
		-- added) edit it IN MEMORY (11446 links in the file, 11377 live: "35 areas whose link count differs" in the battery, reproduced alone 20 s after a map load; green when the job ran
		-- within 10 s of the load, or after a runner's RestoreMesh). This job compares the file with what the ENGINE loaded from it: it loads the engine's mesh first.
		local loadedOk, loadedErr = JU.RestoreMesh()
		check(loadedOk, "navmesh.Load before the comparison: " .. tostring(loadedErr))
		job:frames(3)

		-- 3. the reader against the engine's own mesh
		local t0 = SysTime()
		local mesh, why = NR.Parse(original)
		out.parseSeconds = math.Round(SysTime() - t0, 2)
		check(mesh, "the engine's own file does not parse: " .. tostring(why))
		-- BLOCKED-1: the engine's blocked marks must be on the live mesh (a client whose mesh was restored by a raw Load lost them), the rebuilt one is compared with it below
		JU.EnsureMarks(job)
		local live = liveCounts()
		local c = NR.Counts(mesh)
		out.file = c
		out.live = {areas = live.areas, links = live.links, ladders = live.ladders, spots = live.spots}
		check(c.areas == live.areas, "areas: file " .. c.areas .. ", engine " .. live.areas)
		check(c.ladders == live.ladders, "ladders: file " .. c.ladders .. ", engine " .. live.ladders)
		local badCorner, badLink, badAttr = 0, 0, 0

		for _, r in ipairs(mesh.areas) do
			local a = navmesh.GetNavAreaByID(r.id)

			if not a then
				badCorner = badCorner + 1
			else
				local nw, se = a:GetCorner(0), a:GetCorner(2)

				if math.abs(nw.x - r.nw[1]) > 0.01 or math.abs(nw.y - r.nw[2]) > 0.01 or math.abs(nw.z - r.nw[3]) > 0.01 or math.abs(se.x - r.se[1]) > 0.01 or math.abs(se.y - r.se[2]) > 0.01 or math.abs(se.z - r.se[3]) > 0.01 or math.abs(a:GetCorner(1).z - r.neZ) > 0.01 or math.abs(a:GetCorner(3).z - r.swZ) > 0.01 then
					badCorner = badCorner + 1
				end

				if #a:GetAdjacentAreas() ~= #r.out then
					badLink = badLink + 1
				end

				if bit.band(a:GetAttributes(), bit.bnot(4096)) ~= bit.band(r.attr, bit.bnot(4096)) then
					badAttr = badAttr + 1
				end
			end
		end

		out.badCorner, out.badLink, out.badAttr = badCorner, badLink, badAttr
		check(badCorner == 0, badCorner .. " areas whose corners differ between the file and the engine's mesh")
		check(badLink == 0, badLink .. " areas whose link count differs")
		check(badAttr == 0, badAttr .. " areas whose attributes differ")

		-- 4. the rebuild (the restore's, without the write): same walking
		pickPairs()
		local blocked = {}

		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			if a:IsBlocked() then
				blocked[#blocked + 1] = a:GetID()
			end
		end

		local lenBefore = lengths()
		meshTouched = true
		local rb = NR.Rebuild(mesh)
		job:frames(5)
		out.rebuild = rb
		check(rb.failed == 0 and rb.areas == c.areas, "rebuild made " .. rb.areas .. " of " .. c.areas .. " areas (" .. rb.failed .. " failed)")
		local rebuilt = liveCounts()
		out.rebuilt = {areas = rebuilt.areas, links = rebuilt.links, ladders = rebuilt.ladders, spots = rebuilt.spots}
		check(rebuilt.areas == live.areas, "rebuilt areas " .. rebuilt.areas)
		check(live.blocked > 0 and rebuilt.blocked == live.blocked, "blocked marks: " .. rebuilt.blocked .. " on the rebuilt mesh, " .. live.blocked .. " on the engine's (NR.Rebuild asks the engine for them: BLOCKED-1)")
		check(rb.links == rebuilt.links and rb.links + rb.unlinked == c.links, "rebuilt links " .. rebuilt.links .. " (counted " .. rb.links .. ", unlinked " .. rb.unlinked .. ") against " .. c.links)
		check(rb.unlinked <= 5, rb.unlinked .. " links could not be re-created (2 corner-touching ones are known on gm_construct)")
		check(rebuilt.ladders == live.ladders, "rebuilt ladders " .. rebuilt.ladders)
		local lenAfter = lengths()
		local same, total = compareLengths(lenBefore, lenAfter)
		out.paths = {same = same, total = total}
		check(same >= total - 1, "only " .. same .. " of " .. total .. " paths are as long on the rebuilt mesh")

		-- 5. the engine's mesh back, blocked marks re-applied
		local okLoad, loadErr, areasBack = JU.RestoreMesh()
		check(okLoad, "navmesh.Load: " .. tostring(loadErr))
		check(areasBack == c.areas, "the mesh is back with " .. areasBack .. " areas")

		for _, id in ipairs(blocked) do
			local a = navmesh.GetNavAreaByID(id)

			-- (RestoreMesh already applied them; FIX-4: a mark made here would add the attribute bit 65536 the engine's own marks do not carry, so only a missing one is made and the bit is taken off)
			if a and not a:IsBlocked() then
				a:MarkAsBlocked()
				a:RemoveAttributes(65536)
			end
		end

		check(file.Read(path, "MOD") == original, "the .nav changed during the job")
		out.navShaEnd = util.SHA256(file.Read(path, "MOD"))
		check(#backupFiles() == #before, "a file appeared in data/navmeshng_navbackup")

		return
	end

	-- ------------------------------------------------------------------------------------------------------------------------------ B) no .nav: the real write
	out.mode = "B (writes maps/" .. map .. ".nav)"
	check(map ~= "gm_construct" and map ~= "gm_flatgrass", "refusing to write on the owner's maps")
	check(not file.Exists(path, "MOD"), "maps/" .. map .. ".nav already exists in the game folder: this mode needs a map with none")
	check(file.Exists("maps/graphs/" .. map .. ".ain", "GAME"), "this map has no node graph")
	local before = backupFiles()
	check(#before == 0, "data/navmeshng_navbackup is not empty: a job that left files? " .. table.concat(before, ","))
	local NF = NavMeshNG.NavFallback

	for _, e in ipairs(ents.GetAll()) do
		if e:IsNPC() then
			e:Remove()
		end
	end

	job:wait(function() return NF.HasMesh() end, 30)

	if not NF.HasMesh() then
		NF.Ensure({nocache = true})
	end

	job:frames(5)
	check(navmesh.GetNavAreaCount() > 100, "the fallback mesh is missing: " .. navmesh.GetNavAreaCount())

	-- 1. decorations that Save must carry (the engine mesh of a real map has them; the fallback has none)
	local areas = navmesh.GetAllNavAreas()
	local decorated = {}

	for i = 1, 6 do
		local a = areas[i * 40]
		decorated[#decorated + 1] = a:GetID()
		a:AddHidingSpot(a:GetCenter() + Vector(2, 2, 0), i % 2 == 0 and 1 or 4)
	end

	areas[10]:SetAttributes(bit.bor(NAV_MESH_CROUCH, NAV_MESH_AVOID))
	areas[12]:SetAttributes(NAV_MESH_DONT_HIDE)
	areas[13]:SetPlace("nsave_test")
	areas[20]:MarkAsBlocked()
	areas[21]:MarkAsBlocked()
	local live1 = liveCounts()
	out.live1 = {areas = live1.areas, links = live1.links, spots = live1.spots, ladders = live1.ladders, blocked = live1.blocked}
	check(live1.spots == 6 and live1.blocked == 2, "the decorations did not take")
	pickPairs()
	local len1 = lengths()

	-- 2. no confirm: nothing written
	local text = joined(NS.Command(console, "save", {}))
	check(text:find("would be CREATED", 1, true), "the preview of a new file: " .. text)
	check(not file.Exists(path, "MOD"), "the preview wrote the file")
	check(#backupFiles() == 0, "the preview wrote a file in data/navmeshng_navbackup")

	-- 3. confirm: created
	text = joined(NS.Command(console, "save", {"confirm"}))
	job:frames(3)
	out.say1 = text
	check(text:find("saved " .. live1.areas .. " walking areas", 1, true), "the save did not report its areas: " .. text)
	check(file.Exists(path, "MOD"), "the file is not in the game folder")
	local bytes1 = file.Read(path, "MOD")
	local sha1 = util.SHA256(bytes1)
	out.file1 = {size = #bytes1, sha256 = sha1}
	local files1 = backupFiles()
	check(#files1 == 1 and files1[1]:match("%.json$"), "after a first save only a manifest is expected, got " .. table.concat(files1, ","))
	local m1 = util.JSONToTable(file.Read(NS.BACKUP_DIR .. "/" .. files1[1], "DATA"))
	check(m1.kind == "created" and m1.map == map and m1.saved.size == #bytes1 and m1.saved.sha256 == sha1 and m1.saved.areas == live1.areas, "the manifest of the first save: " .. util.TableToJSON(m1))
	local parsed1 = NR.Parse(bytes1)
	check(parsed1 and #parsed1.areas == live1.areas, "the file does not parse to the areas in memory")

	-- Reset + Load: what comes back from the file
	navmesh.Reset()
	job:frames(3)
	check(navmesh.GetNavAreaCount() == 0, "Reset left areas")
	navmesh.Load()
	job:frames(5)
	local after1 = liveCounts()
	out.after1 = {areas = after1.areas, links = after1.links, spots = after1.spots, ladders = after1.ladders, blocked = after1.blocked, isLoaded = navmesh.IsLoaded()}
	check(after1.areas == live1.areas and after1.links == live1.links and after1.ladders == live1.ladders, "Load: areas/links/ladders " .. util.TableToJSON(out.after1))
	check(after1.spots == live1.spots, "hiding spots " .. after1.spots .. " against " .. live1.spots)
	check(after1.blocked == 0, "the blocked marks were expected to be lost at Load (documented): " .. after1.blocked)
	check(navmesh.IsLoaded(), "IsLoaded is false after Load")
	check(table.Count(after1.attr) == table.Count(live1.attr), "attributes after Load: " .. util.TableToJSON(after1.attr))
	local lenA = lengths()
	local same, total = compareLengths(len1, lenA)
	out.paths1 = {same = same, total = total}
	check(same >= total - 1, "paths after Save/Load: " .. same .. " of " .. total)

	-- 4. an existing file: the mesh changes, then it is saved over the first one
	local fresh = navmesh.GetAllNavAreas()

	for i = 1, 25 do
		fresh[i * 7]:Remove()
	end

	job:frames(3)
	fresh = navmesh.GetAllNavAreas()
	fresh[5]:AddHidingSpot(fresh[5]:GetCenter(), 1)
	local live2 = liveCounts()
	check(live2.areas == live1.areas - 25, "removal: " .. live2.areas)
	text = joined(NS.Command(console, "save", {}))
	check(text:find("EXISTS (game folder, " .. #bytes1 .. " bytes)", 1, true) and text:find("first, a backup", 1, true), "the preview of an existing file: " .. text)
	check(file.Read(path, "MOD") == bytes1, "the preview changed the file")
	text = joined(NS.Command(console, "save", {"confirm"}))
	job:frames(3)
	out.say2 = text
	check(text:find("backed up as", 1, true), "the second save did not report a backup: " .. text)
	local bytes2 = file.Read(path, "MOD")
	check(bytes2 ~= bytes1, "the second save did not change the file")
	local files2 = backupFiles()
	local backupName, manifest2

	for _, f in ipairs(files2) do
		if f:match("%.nav%.dat$") then
			backupName = f
		end
	end

	check(backupName, "no backup file after the second save: " .. table.concat(files2, ","))
	local backupBytes = file.Read(NS.BACKUP_DIR .. "/" .. backupName, "DATA")
	check(backupBytes == bytes1, "the backup is not byte for byte the first file (" .. tostring(backupBytes and #backupBytes) .. " against " .. #bytes1 .. ")")
	manifest2 = util.JSONToTable(file.Read(NS.BACKUP_DIR .. "/" .. backupName:gsub("%.nav%.dat$", ".json"), "DATA"))
	check(manifest2.kind == "replaced" and manifest2.origin == "game folder" and manifest2.sha256 == sha1 and manifest2.size == #bytes1 and manifest2.saved.areas == live2.areas, "the manifest of the second save: " .. util.TableToJSON(manifest2))
	out.backupName = backupName

	-- 5. restore the first state
	local base = NS.BaseOf(backupName)
	text = joined(NS.Command(console, "restore", {base}))
	check(text:find("REPLACED by the " .. live1.areas .. " areas", 1, true), "the restore preview: " .. text)
	check(file.Read(path, "MOD") == bytes2, "the restore preview changed the file")
	text = joined(NS.Command(console, "restore", {base, "confirm"}))
	job:frames(3)
	out.say3 = text
	check(text:find("saved " .. live1.areas .. " walking areas", 1, true), "the restore did not report: " .. text)
	local bytes3 = file.Read(path, "MOD")
	local sha3 = util.SHA256(bytes3)
	out.file3 = {size = #bytes3, sha256 = sha3, identicalToFirst = bytes3 == bytes1}
	local parsed3 = NR.Parse(bytes3)
	check(parsed3, "the restored file does not parse")
	local d = structuralDiff(parsed1, parsed3)
	out.restoreDiff = d
	check(noDiff(d), "the restored file differs from the first one: " .. util.TableToJSON(d))
	local files3 = backupFiles()
	check(#files3 == 5, "after three saves: 1 manifest + (backup + manifest) x 2 = 5 files, got " .. #files3 .. ": " .. table.concat(files3, ","))

	-- the restored file loads, and walks as the first one did
	navmesh.Reset()
	job:frames(3)
	navmesh.Load()
	job:frames(5)
	local after3 = liveCounts()
	check(after3.areas == live1.areas and after3.links == live1.links and after3.spots == live1.spots and after3.ladders == live1.ladders, "the restored file loads to " .. util.TableToJSON({after3.areas, after3.links, after3.spots, after3.ladders}))
	local lenR = lengths()
	same, total = compareLengths(len1, lenR)
	out.paths3 = {same = same, total = total}
	check(same >= total - 1, "paths after the restore: " .. same .. " of " .. total)
	out.leftover = {"garrysmod/" .. path, "garrysmod/data/" .. NS.BACKUP_DIR .. "/*"}
	out.note = "maps/" .. map .. ".nav and data/" .. NS.BACKUP_DIR .. " are left on purpose: archive them, then delete them"
end)

if errWatch then errWatch.Stop() end
cv.Restore()

-- mode A rebuilt the live mesh: the engine's own comes back even when a check failed
if meshTouched and not out.navShaEnd then
	JU.RestoreMesh()
end
-- the owner's files: the same bytes as at the start, whatever happened
out.ownerEnd = {}

for _, f in ipairs(OWNER) do
	local d = file.Read(f, "MOD")
	out.ownerEnd[f] = d and util.SHA256(d) or "none"
end

out.actionErrors = actionErrors

if not ok then
	out.error = tostring(err)
	error("FAIL: " .. tostring(err) .. " | " .. util.TableToJSON(out), 0)
end

for _, f in ipairs(OWNER) do
	check(out.ownerEnd[f] == ownerShaStart[f], "THE OWNER'S FILE " .. f .. " CHANGED")
end

check(actionErrors == 0, actionErrors .. " Lua errors during the job")

return out
