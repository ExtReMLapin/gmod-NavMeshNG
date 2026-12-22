-- MEM-1 the MEMORY and the DISK of the navmesh tools (owner, 2026-11-26: "is there something to do about the memory of the navmesh?"). Measures, the real limit and
-- the choices: (tools/mem_bench_job.lua made them). Plain words: "Lua memory" = the memory the game's scripts can use.
--
-- THE REAL LIMIT (measured): the Lua of Garry's Mod x64 is LuaJIT 2.1 built with GC64 (64-bit pointers: no 1 or 2 GB ceiling of its own; a realm took
-- 3 GB and gave it back with no error). What limits a build is the MACHINE: free RAM and commit, shared by every game client (1.6 GB each). So the generator ESTIMATES
-- its peak before it builds (cells x bytes per cell, measured) and refuses above the memory cap (NM.CapMB) with a message that says what to do, instead of filling the machine.
--
--   NM.EstimateCells(spec) -> cells        spec = {surface = u2, cell} (seeded by a mesh: the cells of its surface) or {lattice = n, spacing, trusted = k, cell} (world
--                                          seeds: every lattice floor stands for spacing^2 of floor; gm_flatgrass 5 929 lattice seeds -> 5.6 M cells, sampled 5.59 M)
--   NM.SeedSpec(seeds, spacing, cell) -> spec   the lattice / trusted counts of NG.BuildSeeds' seeds (a trusted seed has seed[4] = true)
--   NM.EstimateMB(cells) -> MB             the PEAK Lua memory of a build of that many cells (NM.PEAK_BYTES per cell)
--   NM.CapMB() -> 10240 on x64, 1500 otherwise       NM.CellCap(capMB) -> the most cells that fit
--   NM.Check(cells, capMB) -> true | false, message      NM.Advice(cells, mb, capMB) -> the message (what to do)
--   (the memory of the model of ROOMS, R.RoomsEstimateMB / gsol_rooms_mem_mb, is the soldier's, not the generator's)
-- THE DISK: what our tools write in data/ (backups of .nav files 7 MB each, navdiff snapshots, navdumps, benches, caches; with the soldier addon also its journals and node-graph caches) only grows. navmeshng_nav_cleanup lists
-- (and with `confirm` deletes) OUR files older than navmeshng_nav_cleanup_days, keeping the navmeshng_nav_keep_backups newest backups of each map, and the record (.json) of its newest save, whatever their age; the caches
-- (navmeshng_nav, and the soldier's node-graph tiles: they make the next load of a map fast) only with the word `caches`. It never touches garrysmod/maps or anything outside our folders.
--   NM.OUR_DIRS / NM.Dirs()                  {dir, kind}: "backup" | "file" | "cache" (Dirs adds the soldier addon's folders, from the bridge)
--   NM.CleanupPlan(files, now, opt) -> {delete = {files}, keep = {files}, bytes}      (pure) files = {{path, time, size}}, opt = {days, keepBackups, caches}
--   NM.ListOurFiles() -> {{path, time, size}}  NM.Cleanup(ply, args) -> lines (the command)

NavMeshNG = NavMeshNG or {}

-- The memory cap is NOT a setting (owner, 2026-12-13): it follows the game. A 64-bit game (jit.arch "x64") may use up to 10 GB of Lua memory, a 32-bit one 1.5 GB (its address space is the limit).
NavMeshNG.AddCvar("navmeshng_nav_cleanup_days", "30", "MEM-1: navmeshng_nav_cleanup deletes our navmesh files in data/ (backups, snapshots, dumps, journals, benches) older than this many days")
NavMeshNG.AddCvar("navmeshng_nav_keep_backups", "3", "MEM-1: navmeshng_nav_cleanup always keeps this many newest backups of the .nav file of each map, whatever their age")

local NM = {}
NavMeshNG.NavMem = NM

-- Measured (tools/mem_bench_job.lua, after the MEM-1 reductions): bytes of Lua memory per sampled cell at the PEAK of a whole build (cells, rectangles,
-- links; the arrays grow by doubling, the garbage of the old arrays waits for the collector) and once built (steady).
-- gm_boreas (4 651 754 cells, many small rectangles, 651 138 links), fboreas 2026-12-04, THREE runs on the same client: the peak was 967.0, 967.1 and 967.2 MB = 218.0 B a cell each
-- time (spread 0.02 %), the steady 732.7 MB = 165.2 B. The peak of that map is in the LINKS phase, which does not depend on when the collector ends a cycle: the absolute peak was
-- 1 041.3 / 1 041.1 / 1 041.5 MB. (The first run read 893 MB above its start because the start was read 74 MB too high, garbage not yet collected: the figures above are above the
-- settled start.) 260 counts +19 % over that, the estimate of the surface (4 593 065 cells) is 1 139 MB for 967 real: gm_boreas builds under the default cap of 1500 MB.
-- gm_construct (590 441 cells): the peak is in the cells phase, where the collector's timing counts: 189 to 244 B at the peak for the same 110-114 B steady (see BATTERY-5 below);
-- gm_flatgrass 163 / 92 (one run ). An earlier version of this header said, from a calculation scaled from gm_construct's spread (no run), that 260 did NOT cover
-- gm_boreas (339-415 B): the three real runs refuted it. tests/sv_navmem_test.lua pins the worst reading of each map under PEAK_BYTES and STEADY_BYTES; navmem_job turns red when
-- a cell gets heavier.
-- BATTERY-5 (fbehred 2026-12-04): the PEAK is the heap as the collector leaves it, garbage included, so it is not one number: 8 runs of navmem_job on gm_construct (590 441 cells) gave 213 to 220
-- B, then 189-194 and 243.6 once the heap had been shaped by earlier builds, and 238.0 / 238.1 twice (the collector finished a cycle late: 10 to 30 MB more at the same moment of the
-- build; the steady figure never moved, 113-114). 220 was in the middle of those readings: the figure counted is now 260 (a refusal that is 18 % early costs a coarser grid, a build
-- that outgrows the estimate costs the player's memory).
-- fsigflake (2026-12-06): the peak above the START heap also follows the size of that start heap, because the collector (gcpause 200) lets the build's garbage pile up to about the heap
-- it started from: gm_construct 193 B at a 37 MB start, 293 B at 98 MB, 395 B at 158 MB, 533 B at 238 MB (the same build under gcpause 110: 138 to 160 B whatever the start). 260 is the
-- figure of a small start heap; the estimate does not add the start heap (owner decision ). navmem_job measures under gcpause 110 for that reason.
NM.PEAK_BYTES = 260
NM.STEADY_BYTES = 170 -- gm_boreas holds 165.2 B a cell once built (it was 160: below that reading), gm_construct 114
NM.MB = 1048576

function NM.EstimateCells(spec)
	local cell = spec.cell or 13

	if spec.surface then
		return math.floor(spec.surface / (cell * cell) + 0.5)
	end

	local spacing = spec.spacing or 400

	return math.floor((spec.lattice or 0) * spacing * spacing / (cell * cell) + (spec.trusted or 0) * 64 + 0.5)
end

function NM.SeedSpec(seeds, spacing, cell)
	local lattice, trusted = 0, 0

	for _, s in ipairs(seeds) do
		if s[4] then trusted = trusted + 1 elseif not s[5] then lattice = lattice + 1 end -- NM-15: an extra seed (s[5], the BSP floor) stands for no lattice floor of its own
	end

	return {lattice = lattice, trusted = trusted, spacing = spacing or 400, cell = cell or 13}
end

function NM.EstimateMB(cells)
	return cells * NM.PEAK_BYTES / NM.MB
end

NM.CAP_MB_X64 = 10240
NM.CAP_MB_X86 = 1500

function NM.CapMBFor(arch)
	if arch == "x64" then return NM.CAP_MB_X64 end

	return NM.CAP_MB_X86
end

function NM.CapMB()
	return NM.CapMBFor(jit and jit.arch)
end

function NM.CellCap(capMB)
	return math.max(1, math.floor((capMB or NM.CapMB()) * NM.MB / NM.PEAK_BYTES))
end

function NM.Advice(cells, mb, capMB)
	return string.format("the navmesh generator would need about %d MB of Lua memory at its peak (estimate: %d cells), more than the memory cap of %d MB (10 GB on a 64-bit game, 1.5 GB on a 32-bit one). What to do: "
		.. "a coarser grid (cell 26 instead of 13: a quarter of the memory; navmeshng_fallback_generate_cell 26), a smaller region (args.bounds of the build job), "
		.. "or the engine's own generator with lattice seeds on a dedicated server (python tools/navgen_batch.py <map> --grid 1000); "
		.. "or run the 64-bit game, which allows 10 GB", math.ceil(mb), cells, capMB)
end

function NM.Check(cells, capMB)
	capMB = capMB or NM.CapMB()
	local mb = NM.EstimateMB(cells)

	if mb > capMB then
		return false, NM.Advice(cells, mb, capMB)
	end

	return true
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The disk

NM.OUR_DIRS = {
	{dir = "navmeshng_navbackup", kind = "backup"}, -- sv_navsave.lua: the .nav files replaced by navmeshng_nav_save (7 MB for gm_construct) and their manifests
	{dir = "navmeshng_navdiff", kind = "file"}, -- the snapshots of the 3D comparison (the branch navmeshng-ui): the folder is still cleaned
	{dir = "navmeshng_navmesh_research", kind = "file"}, -- tools: navdumps, analyser and job results
	{dir = "navmeshng_membench", kind = "file"}, -- tools/mem_bench_job.lua
	{dir = "navmeshng_nav", kind = "cache"} -- sv_navprep.lua: `navmeshng_nav_prepare generate save`
}

-- NGFIX N1: OUR_DIRS plus the folders of the soldier addon (its node-graph caches, its journals), which only the bridge names (none without a soldier)
function NM.Dirs()
	local all = {}

	for _, d in ipairs(NM.OUR_DIRS) do all[#all + 1] = d end

	for _, d in ipairs(NavMeshNG.Bridge.SoldierDirs()) do all[#all + 1] = d end

	return all
end

local function dirOf(path)
	if type(path) ~= "string" or string.find(path, "..", 1, true) or string.find(path, "\\", 1, true) or string.sub(path, 1, 1) == "/" then
		return nil
	end

	for _, d in ipairs(NM.Dirs()) do
		if string.sub(path, 1, #d.dir + 1) == d.dir .. "/" then
			return d
		end
	end

	return nil
end

-- the map and the stamp of a backup file name: <map>_<YYYYMMDD-HHMMSS>.nav.dat | .json
local function backupKey(path)
	local name = string.match(path, "([^/]+)$") or path
	local base = string.match(name, "^(.+_%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)%.nav%.dat$") or string.match(name, "^(.+_%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)%.json$")

	if not base then
		return nil
	end

	return string.match(base, "^(.+)_%d+%-%d+$"), base
end

function NM.CleanupPlan(files, now, opt)
	opt = opt or {}
	local days = opt.days or 30
	local keepN = opt.keepBackups or 3
	local limit = now - days * 86400
	local plan = {delete = {}, keep = {}, bytes = 0}

	-- the newest keepN backups of each map are kept (by the stamp in the name; the manifest goes with its .nav.dat)
	-- and the newest record (.json) of each map that ends with a saved mesh (f.saved ~= false): it says that the .nav in use is ours, without it the next map start would build the mesh again
	local byMap, protected, newest = {}, {}, {}

	for _, f in ipairs(files) do
		local d = dirOf(f.path)

		if d and d.kind == "backup" then
			local map, base = backupKey(f.path)

			if map and f.saved ~= false and base > (newest[map] or "") then newest[map] = base end

			if map and string.sub(f.path, -8) == ".nav.dat" then
				byMap[map] = byMap[map] or {}
				table.insert(byMap[map], base)
			end
		end
	end

	for _, list in pairs(byMap) do
		table.sort(list, function(a, b) return a > b end)

		for i = 1, math.min(keepN, #list) do
			protected[list[i]] = true
		end
	end

	for _, f in ipairs(files) do
		local d = dirOf(f.path)
		local del = false

		if d and (f.time or now) < limit then
			if d.kind == "backup" then
				local map, base = backupKey(f.path)
				del = base ~= nil and not protected[base] and not (newest[map] == base and string.sub(f.path, -5) == ".json")
			elseif d.kind == "cache" then
				del = opt.caches == true
			else
				del = true
			end
		end

		if del then
			plan.delete[#plan.delete + 1] = f
			plan.bytes = plan.bytes + (f.size or 0)
		else
			plan.keep[#plan.keep + 1] = f
		end
	end

	return plan
end

local function listDir(dir, out, depth)
	local files, dirs = file.Find(dir .. "/*", "DATA")

	for _, name in ipairs(files or {}) do
		local p = dir .. "/" .. name
		out[#out + 1] = {path = p, time = file.Time(p, "DATA") or 0, size = file.Size(p, "DATA") or 0}
	end

	if depth > 0 then
		for _, sub in ipairs(dirs or {}) do
			listDir(dir .. "/" .. sub, out, depth - 1)
		end
	end
end

function NM.ListOurFiles()
	local out = {}

	for _, d in ipairs(NM.Dirs()) do
		listDir(d.dir, out, 2)
	end

	-- a save or a restore that failed leaves a record with no saved mesh
	for _, f in ipairs(out) do
		local d = dirOf(f.path)
		local _, base = backupKey(f.path)

		if base and d and d.kind == "backup" then
			local m = util.JSONToTable(file.Read(d.dir .. "/" .. base .. ".json", "DATA") or "")
			f.saved = istable(m) and istable(m.saved) and isstring(m.saved.sha256)
		end
	end

	return out
end

local function allowed(ply)
	if not IsValid(ply) then
		return true
	end

	return ply:IsSuperAdmin() or (ply.IsListenServerHost and ply:IsListenServerHost()) or false
end

-- navmeshng_nav_cleanup [confirm] [caches] [days N]
function NM.Cleanup(ply, args)
	local lines = {}
	local function say(s)
		lines[#lines + 1] = s
		if IsValid(ply) then NavMeshNG.Chat.Console(ply, s, "[NavMeshNG] ") else print("[NavMeshNG] " .. s) end
	end

	if not allowed(ply) then
		say("refused: superadmins, the listen host or the server console only")

		return lines
	end

	local opt = {days = NavMeshNG.Cvar("navmeshng_nav_cleanup_days") or 30, keepBackups = NavMeshNG.Cvar("navmeshng_nav_keep_backups") or 3}
	local confirm = false

	for i, a in ipairs(args or {}) do
		a = string.lower(tostring(a))

		if a == "confirm" then confirm = true
		elseif a == "caches" then opt.caches = true
		elseif a == "days" and tonumber(args[i + 1]) then opt.days = tonumber(args[i + 1]) end
	end

	if not (opt.days >= 0) then
		say("refused: the age in days must be 0 or more (" .. tostring(opt.days) .. " asked). Nothing was deleted.")

		return lines
	end

	local files = NM.ListOurFiles()
	local byDir = {}

	for _, f in ipairs(files) do
		local d = dirOf(f.path)
		local k = d and d.dir or "?"
		byDir[k] = byDir[k] or {n = 0, bytes = 0}
		byDir[k].n, byDir[k].bytes = byDir[k].n + 1, byDir[k].bytes + (f.size or 0)
	end

	for _, d in ipairs(NM.Dirs()) do
		local s = byDir[d.dir]

		if s then
			say(string.format("data/%s: %d files, %.1f MB", d.dir, s.n, s.bytes / NM.MB))
		end
	end

	local plan = NM.CleanupPlan(files, os.time(), opt)

	for _, f in ipairs(plan.delete) do
		say((confirm and "deleted " or "would delete ") .. "data/" .. f.path .. string.format(" (%.1f MB, %d days old)", (f.size or 0) / NM.MB, math.floor((os.time() - (f.time or 0)) / 86400)))

		if confirm then
			file.Delete(f.path)
		end
	end

	say(string.format("%s %d files, %.1f MB (older than %d days; the %d newest backups of each map kept%s). Nothing in garrysmod/maps is ever touched.",
		confirm and "deleted" or "would delete", #plan.delete, plan.bytes / NM.MB, opt.days, opt.keepBackups, opt.caches and "" or "; caches kept: add `caches` to include them"))

	if not confirm and #plan.delete > 0 then
		say("to do it: navmeshng_nav_cleanup confirm" .. (opt.caches and " caches" or "") .. " days " .. opt.days)
	end

	return lines
end

concommand.Add("navmeshng_nav_cleanup", function(ply, _, args)
	NM.Cleanup(ply, args)
end)
