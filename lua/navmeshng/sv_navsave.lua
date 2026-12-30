-- Writing the navigation mesh in memory to garrysmod/maps/<map>.nav, with a backup first (NAVSAVE-1; owner's decision of 2026-11-26: "navmesh.Save() is the
-- first navmesh job", the rule stays: never without a backup, never by itself).
--
--   navmeshng_nav_save              prints what it WOULD do (map, areas, links, the file that exists and its size, the name of the backup); writes nothing
--   navmeshng_nav_save confirm      does it: 1. when maps/<map>.nav already exists (in the game folder or shipped by an addon / .gma) its bytes are copied to
--                              data/navmeshng_navbackup/<map>_<YYYYMMDD-HHMMSS>.nav.dat with a manifest (.json: map, date, size, SHA256, origin), the copy is read back
--                              and compared (size and SHA256) BEFORE anything is written, and nothing is written if that fails; 2. navmesh.Save(); 3. the file is
--                              read back and parsed (NR.Parse: the whole file, to its last byte) and its area count must be the one in memory
--   navmeshng_nav_backups           lists the backups
--   navmeshng_nav_restore <name>    shows, then with `confirm` does: the backup is PARSED and rebuilt as the mesh in memory (navmesh.Reset + CreateNavArea...), then
--                              navmesh.Save() (the file it replaces is itself backed up first). The result walks the same but is NOT byte for byte the original
--                              (visibility data and a few other fields cannot be set from Lua); the byte-exact way is tools/restore_nav.py.
-- Allowed: a superadmin, the host of a listen server, the server console. `navmeshng_nav_save_allowed 0` switches the writing commands off (a server that never
-- wants it). Nothing here runs by itself: no hook, no timer.
--
-- The engine loads maps/<map>.nav from the game folder BEFORE an addon's copy and loads it at the next load of the map: the mesh in memory is not replaced by
-- the save. What Save/Load keeps and loses:
--
--   NS.Plan(W) -> plan | nil, reason          the facts of the world and the checks (pure over the world seam W)
--   NS.Preview(plan) -> lines
--   NS.Run(W, plan, ctx) -> result | nil, reason, info     the write, in this order: backup, verify the backup, manifest, Save, read back
--   NS.PlanRestore(W, name) -> plan | nil, reason
--   NS.List(W) -> {entries}                    newest first
--   NS.NoteParts(W, sha, parts) -> n           the versions of the ladders... in the records of the saves of these bytes
--   NS.Command(ply, kind, args, W) -> lines    "save" | "backups" | "restore" (tests pass a made-up world)

NavMeshNG = NavMeshNG or {}

local NS = {}
NavMeshNG.NavSave = NS

NS.BACKUP_DIR = "navmeshng_navbackup"

NavMeshNG.AddCvar("navmeshng_nav_save_allowed", "1", "1: the console commands navmeshng_nav_save / navmeshng_nav_restore may write maps/<map>.nav (never without `confirm`, never without a backup of an existing file); 0: they refuse (a server that must never have its map files written)")

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Names

local function clean(s)
	return (string.gsub(tostring(s), "[^%w_%-]", "_"))
end

function NS.NavPath(map)
	return "maps/" .. map .. ".nav"
end

function NS.Stamp(t)
	return os.date("%Y%m%d-%H%M%S", t)
end

-- the base name shared by the backup file and the manifest: <map>_<stamp>
function NS.BaseName(map, stamp)
	return clean(map) .. "_" .. stamp
end

function NS.BackupFile(base)
	return NS.BACKUP_DIR .. "/" .. base .. ".nav.dat"
end

function NS.ManifestFile(base)
	return NS.BACKUP_DIR .. "/" .. base .. ".json"
end

-- a name typed by the player: with or without the extension
function NS.BaseOf(name)
	name = tostring(name or "")
	name = string.gsub(name, "^.*[/\\]", "")
	name = string.gsub(name, "%.nav%.dat$", "")
	name = string.gsub(name, "%.json$", "")

	return name
end

function NS.Allowed(ply)
	if not IsValid(ply) then
		return true -- the server console
	end

	return (ply.IsSuperAdmin and ply:IsSuperAdmin()) or (ply.IsListenServerHost and ply:IsListenServerHost()) or false
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The world seam: everything that touches the engine, so the tests can run the whole sequence on a made-up one and look at the ORDER of the calls.

function NS.RealWorld()
	local W = {}

	function W.map() return game.GetMap() end
	function W.now() return os.time() end
	function W.areaCount() return navmesh.GetNavAreaCount() end
	function W.isLoaded() return (NavMeshNG.Detour and NavMeshNG.Detour.Original or navmesh).IsLoaded() end -- "loaded from the map's file"

	function W.busy()
		-- FNAVHIDE: also while the hiding spots are being computed (the file would hold half of them)
		-- the ENGINE's generation (the detour also answers true for our boot flow, which saves while it works)
		local engine = NavMeshNG.Detour and NavMeshNG.Detour.Original.IsGenerating or navmesh.IsGenerating

		return (engine and engine()) or (NavMeshNG.NavPrep and NavMeshNG.NavPrep.Busy and NavMeshNG.NavPrep.Busy()) or (NavMeshNG.Require("NavHiding") and NavMeshNG.NavHiding.Busy()) or false
	end

	function W.counts()
		local c = {links = 0, spots = 0, ladders = 0}
		local seen = {}

		for _, a in ipairs(navmesh.GetAllNavAreas()) do
			c.links = c.links + a:GetAdjacentCount() -- not #a:GetAdjacentAreas(): see NG.CountLinks
			c.spots = c.spots + #(a:GetHidingSpots(15) or {}) -- the four flags in one mask: a spot with two of them is one spot

			for _, l in ipairs(a:GetLadders() or {}) do
				if not seen[l:GetID()] then
					seen[l:GetID()] = true
					c.ladders = c.ladders + 1
				end
			end
		end

		return c
	end

	function W.exists(path, id) return file.Exists(path, id) end
	function W.size(path, id) return file.Size(path, id) end
	function W.read(path, id) return file.Read(path, id) end
	function W.mkdir(dir) file.CreateDir(dir) end
	function W.write(path, data) file.Write(path, data) end
	function W.find(pattern) return (file.Find(pattern, "DATA")) end
	function W.sha256(s) return util.SHA256(s) end
	function W.mapHash() return NavMeshNG.NavSnap and (NavMeshNG.NavSnap.MapHash({map = game.GetMap()})) or nil end -- the identity of the map (kept for the session)
	function W.meshOrigin() if NavMeshNG.NavPrep then return NavMeshNG.NavPrep.MeshOrigin() end end -- who made the mesh in memory, the version of our generator
	function W.meshParts() if NavMeshNG.NavPrep then return NavMeshNG.NavPrep.MeshParts() end end -- the versions of its ladders...
	function W.json(t) return util.TableToJSON(t, true) end
	function W.unjson(s) return util.JSONToTable(s) end
	function W.save() navmesh.Save() end
	function W.parse(data) return NavMeshNG.NavRead.Parse(data) end
	function W.rebuild(mesh) return NavMeshNG.NavRead.Rebuild(mesh) end
	function W.hiding(reason) local HD = NavMeshNG.Require("NavHiding") if HD then HD.Schedule(reason) end end

	return W
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The plan: what exists, what would happen.

-- "MOD" is the game folder alone (navmesh.Save() writes there), "thirdparty" the .gma files, "BSP" what is packed in the map, "GAME" all of it, the addons that are folders too
local ORIGINS = {{"game folder", "MOD"}, {"addon", "thirdparty"}, {"map", "BSP"}, {"addon", "GAME"}}

local function origin(W, path)
	-- the order of the engine. "GAME" alone gives the one packed in the map before the one of a .gma, the engine loads the other (zs_backrooms: 5 122 areas in the map, 3 786 in the addon that corrects them)
	for _, from in ipairs(ORIGINS) do
		if W.exists(path, from[2]) then return from[1], from[2] end
	end

	return nil
end

-- the bytes of the .nav the engine loaded for this map, its own or an addon's; nil: there is none. (Is it ours? only a file of the game folder can be: NavSnap.Verify)
function NS.LoadedNav(W)
	W = W or NS.RealWorld()
	local path = NS.NavPath(W.map())
	local _, id = origin(W, path)

	return id and W.read(path, id) or nil
end

-- the file that is there and the names of the copy made of it
local function target(W, map)
	local path = NS.NavPath(map)
	local from, pathId = origin(W, path)
	local stamp = NS.Stamp(W.now())
	local base = NS.BaseName(map, stamp)

	-- two writes in the same second must not share a name
	local n = 1

	while W.exists(NS.BackupFile(base), "DATA") or W.exists(NS.ManifestFile(base), "DATA") do
		n = n + 1
		base = NS.BaseName(map, stamp) .. "-" .. n
	end

	return {map = map, path = path, exists = from ~= nil, origin = from, pathId = pathId, stamp = stamp, base = base, backup = from and NS.BackupFile(base) or nil, manifest = NS.ManifestFile(base)}
end

function NS.Plan(W, opt)
	opt = opt or {}
	local map = W.map()

	if not map or map == "" then
		return nil, "no map is loaded"
	end

	local areas = opt.areas or W.areaCount()

	-- guard (a): nothing to write
	if not areas or areas <= 0 then
		return nil, "there are no walking areas in memory: nothing to write (a .nav with no area would erase the map's navigation)"
	end

	if W.busy() then
		return nil, "a navigation mesh is being generated right now: wait for it to end"
	end

	local plan = target(W, map)
	local c = opt.counts or W.counts()
	plan.areas, plan.links, plan.spots, plan.ladders = areas, c.links, c.spots, c.ladders
	plan.size = plan.exists and W.size(plan.path, plan.pathId) or nil
	plan.isLoaded = W.isLoaded()
	plan.restore = opt.restore

	return plan
end

local function kb(n)
	return string.format("%d bytes", n)
end

function NS.Preview(plan, confirmCmd)
	local lines = {}
	local verb = plan.restore and "restore" or "save"

	lines[#lines + 1] = "Navigation " .. verb .. " for " .. plan.map .. ": this is what would happen (nothing was written)."

	if plan.restore then
		lines[#lines + 1] = "- the mesh in memory is REPLACED by the " .. plan.restore.counts.areas .. " areas, " .. plan.restore.counts.links .. " links, " .. plan.restore.counts.ladders .. " ladders and " .. plan.restore.counts.spots .. " hiding spots of the backup " .. plan.restore.name .. " (made " .. tostring(plan.restore.manifest.date) .. ")"
		lines[#lines + 1] = "- it is rebuilt area by area, so it walks the same but is NOT byte for byte the original (it cannot carry: " .. (NavMeshNG.NavRead and NavMeshNG.NavRead.LOST or "visibility data") .. "). Byte for byte: python tools/restore_nav.py"
	else
		lines[#lines + 1] = "- in memory: " .. plan.areas .. " walking areas, " .. plan.links .. " links, " .. plan.ladders .. " ladders, " .. plan.spots .. " hiding spots" .. (plan.isLoaded and " (loaded from the map's file)" or " (not loaded from a file: built by the addon, the engine or a patch)")
	end

	if plan.exists then
		lines[#lines + 1] = "- the file " .. plan.path .. " EXISTS (" .. plan.origin .. ", " .. kb(plan.size or 0) .. ") and would be REPLACED"
		lines[#lines + 1] = "- first, a backup: data/" .. plan.backup .. " + data/" .. plan.manifest .. " (SHA256 recorded, the copy read back and compared before anything is written)"
	else
		lines[#lines + 1] = "- the file " .. plan.path .. " does not exist: it would be CREATED (nothing to back up; to undo, delete that file: navmeshng_nav_restore cannot, python tools/restore_nav.py can)"
	end

	lines[#lines + 1] = "- afterwards the file is read back and its area count must match. The engine loads it at the NEXT load of the map (the mesh in memory is not replaced now)."
	lines[#lines + 1] = "- to do it: " .. (confirmCmd or "navmeshng_nav_save confirm")

	return lines
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The write.

local function manifestOf(plan, ctx, sha, size)
	local m = {
		format = 1,
		kind = plan.exists and "replaced" or "created",
		map = plan.map,
		date = os.date("%Y-%m-%d %H:%M:%S", ctx.now),
		stamp = plan.stamp,
		name = plan.base,
		by = ctx.by or "console",
		memory = {areas = plan.areas, links = plan.links, ladders = plan.ladders, spots = plan.spots}
	}

	if plan.exists then
		m.origin = plan.origin
		m.size = size
		m.sha256 = sha
		m.backup = plan.backup
	end

	if plan.restore then
		m.restoredFrom = plan.restore.name
	end

	return m
end

local function fail(reason, info)
	return nil, reason, info or {}
end

-- FNAVHIDE: a backup that holds no hiding spot at all is a mesh of OUR generator (the engine puts spots in its own): once it is rebuilt and written, the spots are computed for the
-- mesh in memory (sliced, navmeshng_navgen_hiding_spots; the file keeps what it was: run navmeshng_nav_save again to write them). A plain save, or a backup that has spots, does nothing.
function NS.AfterRestore(W, plan)
	if plan.restore and (plan.restore.counts.spots or 0) == 0 and W.hiding then
		W.hiding("restore")
	end
end

-- 1. the copy of the file that is there, verified, 2. the manifest that describes it. Returns {plan, sha, size, manifest} or nil, reason.
local function keepOriginal(W, plan, ctx)
	local sha, size

	W.mkdir(NS.BACKUP_DIR)

	-- 1. the backup of an existing file, verified before anything else
	if plan.exists then
		local original = W.read(plan.path, plan.pathId)

		if not original or #original == 0 then
			return nil, "the existing " .. plan.path .. " could not be read, so it cannot be backed up: nothing was written"
		end

		size, sha = #original, W.sha256(original)
		W.write(plan.backup, original)
		local copy = W.read(plan.backup, "DATA")

		if not copy or #copy ~= size or W.sha256(copy) ~= sha then
			return nil, "the backup copy does not match the original (" .. tostring(copy and #copy) .. " bytes read back, " .. size .. " expected): nothing was written to maps/"
		end
	end

	-- 2. the manifest, also before the write: a save that cannot be described is not done
	W.write(plan.manifest, W.json(manifestOf(plan, ctx, sha, size)))
	local back = W.read(plan.manifest, "DATA")
	local decoded = back and W.unjson(back)

	if not decoded or decoded.map ~= plan.map then
		return nil, "the manifest could not be written (" .. plan.manifest .. "): nothing was written to maps/"
	end

	return {plan = plan, sha = sha, size = size}
end

-- the copy alone, before a caller writes maps/<map>.nav on its way to the final save (NG.FitGrid); the answer goes to NS.Run as ctx.kept. Returns kept or nil, reason.
function NS.KeepOriginal(W, ctx)
	ctx = ctx or {}
	ctx.now = ctx.now or W.now()

	return keepOriginal(W, target(W, W.map()), ctx)
end

-- ctx: {by = who typed it, kept = the answer of NS.KeepOriginal: the file that was there is copied already, what is there now is not the original}. Returns {plan, manifest, saved = {size, sha256, areas, ladders}, backedUp} or nil, reason, info.
function NS.Run(W, plan, ctx)
	ctx = ctx or {}
	ctx.now = ctx.now or W.now()
	local kept, reason = ctx.kept, nil

	if kept and kept.plan.map == plan.map then
		for _, k in ipairs({"exists", "origin", "pathId", "stamp", "base", "backup", "manifest"}) do plan[k] = kept.plan[k] end
	else
		kept, reason = keepOriginal(W, plan, ctx)

		if not kept then return fail(reason) end
	end

	local manifest = manifestOf(plan, ctx, kept.sha, kept.size)

	-- 3. restore only: the backup becomes the mesh in memory; an incomplete rebuild stops here (the file is untouched)
	if plan.restore then
		local res = W.rebuild(plan.restore.mesh)

		if not res or (res.failed or 0) > 0 or res.areas ~= plan.restore.counts.areas then
			return fail("the backup could not be rebuilt completely (" .. tostring(res and res.areas) .. " of " .. plan.restore.counts.areas .. " areas): NOT saved. The mesh in memory is now incomplete: reload the map (map_load) to get the engine's back", {backedUp = plan.exists})
		end

		plan.areas = res.areas
		plan.unlinked = res.unlinked or 0
		-- NAVGUI-1: the mesh in memory is now the backup's, rebuilt: not the engine's (the window's orange banner)
		if NavMeshNG.NavPrep and NavMeshNG.NavPrep.MarkReplaced then NavMeshNG.NavPrep.MarkReplaced("restore", res.areas) end

		-- a restored backup is not a mesh of ours for the next starts (manifest.source below)
		NavMeshNG.Emit("NavMeshNG_MeshRestored", {map = plan.map, areas = res.areas})
		NavMeshNG.EmitReady("restored", false, res.areas)
	end

	-- who made it, asked while the file it was loaded from is still there: only a mesh of our generator is ours at the next starts (NavSnap.SavedHashes)
	if W.meshOrigin then manifest.source, manifest.gen = W.meshOrigin() end
	if W.meshParts then manifest.parts = W.meshParts() end

	-- 4. the write
	local ok, err = pcall(W.save)

	if not ok then
		return fail("navmesh.Save() raised an error: " .. tostring(err) .. "." .. (plan.exists and (" Your original is backed up as " .. plan.backup .. ".") or ""), {backedUp = plan.exists})
	end

	-- 5. read back: the file must exist, parse to its last byte and hold the same number of areas
	local data = W.read(plan.path, "MOD")

	if not data or #data == 0 then
		return fail("after navmesh.Save() the file " .. plan.path .. " is not in the game folder (the engine wrote nothing)." .. (plan.exists and (" Your original is backed up as " .. plan.backup .. ".") or ""), {backedUp = plan.exists})
	end

	local mesh, why = W.parse(data)

	if not mesh then
		return fail("the written file " .. plan.path .. " cannot be read back: " .. tostring(why) .. "." .. (plan.exists and (" Restore the original: navmeshng_nav_restore " .. plan.base .. " confirm, or python tools/restore_nav.py " .. plan.base .. ".") or " Delete it."), {backedUp = plan.exists, wrote = true})
	end

	if #mesh.areas ~= plan.areas then
		return fail("the written file holds " .. #mesh.areas .. " areas but " .. plan.areas .. " were in memory." .. (plan.exists and (" Restore the original: navmeshng_nav_restore " .. plan.base .. " confirm, or python tools/restore_nav.py " .. plan.base .. ".") or " Delete it."), {backedUp = plan.exists, wrote = true})
	end

	manifest.mapHash = W.mapHash and W.mapHash() or nil -- the map this mesh is for: the boot check does not trust it once the map is updated
	manifest.saved = {size = #data, sha256 = W.sha256(data), areas = #mesh.areas, ladders = #mesh.ladders}
	W.write(plan.manifest, W.json(manifest))
	NS.AfterRestore(W, plan)

	return {plan = plan, manifest = manifest, saved = manifest.saved, backedUp = plan.exists}
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The list and the restore.

function NS.List(W)
	local entries = {}

	for _, f in ipairs(W.find(NS.BACKUP_DIR .. "/*.json") or {}) do
		local raw = W.read(NS.BACKUP_DIR .. "/" .. f, "DATA")
		local m = raw and W.unjson(raw)

		if m and m.map then
			entries[#entries + 1] = {name = NS.BaseOf(f), manifest = m}
		end
	end

	table.sort(entries, function(a, b)
		return tostring(a.manifest.stamp) > tostring(b.manifest.stamp)
	end)

	return entries
end

-- the record of a save: did our generator make that mesh (the first release noted no source)
function NS.MadeByUs(m)
	return m.source == "generator" or m.source == nil and m.by == "navboot" and not m.restoredFrom
end

-- the versions of parts (sv_navparts.lua) written into the records of the saves of these bytes, when our generator made them: what was looked at and needed no change is not looked at again. Returns the records written
function NS.NoteParts(W, sha, parts)
	local n = 0

	for _, e in ipairs(NS.List(W)) do
		local m = e.manifest

		if istable(m.saved) and m.saved.sha256 == sha and NS.MadeByUs(m) then
			m.parts = table.Merge(istable(m.parts) and m.parts or {}, parts)
			W.write(NS.ManifestFile(e.name), W.json(m))
			n = n + 1
		end
	end

	return n
end

function NS.BackupsReport(entries)
	if #entries == 0 then
		return {"No navigation backup in data/" .. NS.BACKUP_DIR .. "."}
	end

	local lines = {"Navigation backups (data/" .. NS.BACKUP_DIR .. "), newest first:"}

	for _, e in ipairs(entries) do
		local m = e.manifest

		if m.kind == "created" then
			lines[#lines + 1] = string.format("- %s: %s, created the file (no original to keep)", e.name, tostring(m.date))
		else
			lines[#lines + 1] = string.format("- %s: %s, %s, %s bytes, sha256 %s..., origin %s", e.name, tostring(m.date), m.map, tostring(m.size), string.sub(tostring(m.sha256), 1, 12), tostring(m.origin))
		end
	end

	lines[#lines + 1] = "To put one back: navmeshng_nav_restore <name> (rebuilds the mesh, not byte for byte) or python tools/restore_nav.py <name> (byte for byte)."

	return lines
end

function NS.PlanRestore(W, name)
	local base = NS.BaseOf(name)

	if base == "" then
		return nil, "usage: navmeshng_nav_restore <name> [confirm] (the names: navmeshng_nav_backups)"
	end

	local entry

	for _, e in ipairs(NS.List(W)) do
		if e.name == base then
			entry = e
		end
	end

	if not entry then
		return nil, "no backup named " .. base .. " (the names: navmeshng_nav_backups)"
	end

	local m = entry.manifest

	if m.kind == "created" then
		return nil, "that save CREATED " .. NS.NavPath(m.map) .. ": there is no original to put back. To undo it, delete garrysmod/maps/" .. m.map .. ".nav (Lua cannot delete there: python tools/restore_nav.py " .. base .. " does)"
	end

	if m.map ~= W.map() then
		return nil, "that backup is for the map " .. tostring(m.map) .. " and the loaded map is " .. tostring(W.map()) .. ": load that map first (the restore rebuilds the mesh in memory)"
	end

	local data = m.backup and W.read(m.backup, "DATA")

	if not data then
		return nil, "the backup file data/" .. tostring(m.backup) .. " is missing"
	end

	if #data ~= m.size or W.sha256(data) ~= m.sha256 then
		return nil, "the backup file data/" .. m.backup .. " does not match its manifest (size or SHA256): it was changed or damaged, nothing was done"
	end

	local mesh, why = W.parse(data)

	if not mesh then
		return nil, "the backup cannot be read as a navigation mesh: " .. tostring(why)
	end

	local counts = NavMeshNG.NavRead.Counts(mesh)

	local plan, reason = NS.Plan(W, {areas = counts.areas, counts = {links = counts.links, spots = counts.spots, ladders = counts.ladders}, restore = {name = base, manifest = m, mesh = mesh, counts = counts}})

	if not plan then
		return nil, reason
	end

	return plan
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The commands.

local function sayTo(ply, text)
	print("[NavMeshNG] " .. text)

	if IsValid(ply) then
		NavMeshNG.Chat.Print(ply, text, "[NavMeshNG] ")
	end
end

local function confirmed(args)
	for _, a in ipairs(args or {}) do
		if string.lower(tostring(a)) == "confirm" then
			return true
		end
	end

	return false
end

-- Returns the lines it printed (the tests read them).
function NS.Command(ply, kind, args, W)
	local lines = {}

	local function say(text)
		lines[#lines + 1] = text
		sayTo(ply, text)
	end

	if not NS.Allowed(ply) then
		say("not allowed: navmeshng_nav_" .. kind .. " is for a superadmin, the listen server host or the server console")

		return lines
	end

	W = W or NS.RealWorld()

	if kind == "backups" then
		for _, l in ipairs(NS.BackupsReport(NS.List(W))) do
			say(l)
		end

		return lines
	end

	if NavMeshNG.Cvar("navmeshng_nav_save_allowed") ~= 1 then
		say("refused: navmeshng_nav_save_allowed is 0 on this server (set it to 1 to allow writing maps/<map>.nav)")

		return lines
	end

	local plan, reason
	local cmdText

	if kind == "restore" then
		local name

		for _, a in ipairs(args or {}) do
			if string.lower(tostring(a)) ~= "confirm" and not name then
				name = a
			end
		end

		plan, reason = NS.PlanRestore(W, name)
		cmdText = "navmeshng_nav_restore " .. tostring(name) .. " confirm"
	else
		plan, reason = NS.Plan(W)
		cmdText = "navmeshng_nav_save confirm"
	end

	if not plan then
		say("refused: " .. tostring(reason))

		return lines
	end

	if not confirmed(args) then
		for _, l in ipairs(NS.Preview(plan, cmdText)) do
			say(l)
		end

		return lines
	end

	local ok, res, why, info = pcall(NS.Run, W, plan, {by = IsValid(ply) and ply:Nick() or "console"})

	if not ok then
		say("failed with a Lua error: " .. tostring(res) .. (plan.exists and (". The original is backed up as " .. plan.backup) or ""))

		return lines
	end

	if not res then
		say("NOT done: " .. tostring(why))

		return lines
	end

	NS.last = res
	-- NAVGUI-1: the file and the mesh in memory are now the same: nothing left to write, and the engine will load this mesh at the next map load
	if NavMeshNG.NavPrep and NavMeshNG.NavPrep.ClearReplaced then NavMeshNG.NavPrep.ClearReplaced() end
	say(string.format("saved %d walking areas to garrysmod/%s (%d bytes, read back: %d areas).", res.saved.areas, plan.path, res.saved.size, res.saved.areas))

	if res.backedUp then
		say("the file it replaced is backed up as data/" .. plan.backup .. " (manifest data/" .. plan.manifest .. "). To put it back: navmeshng_nav_restore " .. plan.base .. " confirm, or python tools/restore_nav.py " .. plan.base)
	else
		say("no file existed, so there is nothing to back up. To undo: delete garrysmod/maps/" .. plan.map .. ".nav (record: data/" .. plan.manifest .. ")")
	end

	if (plan.unlinked or 0) > 0 then
		say(plan.unlinked .. " links of the backup could not be re-created (the engine refused them), so the file has that many fewer links than the backup.")
	end

	say("the engine will load this file the next time the map loads (the mesh in memory is not replaced now).")

	return lines
end

concommand.Add("navmeshng_nav_save", function(ply, _, args)
	NS.Command(ply, "save", args)
end)

concommand.Add("navmeshng_nav_backups", function(ply, _, args)
	NS.Command(ply, "backups", args)
end)

concommand.Add("navmeshng_nav_restore", function(ply, _, args)
	NS.Command(ply, "restore", args)
end)
