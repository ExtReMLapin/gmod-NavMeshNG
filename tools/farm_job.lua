-- NAVFARM1: the game side of the overnight farm (tools/farm.py).
-- ONE job on ONE map of a farm server (a dedicated server in benchmark mode, the map loaded under its own file name, one bot in, started by the farm script with lua_job
-- clock = "game", async). It does, in the server realm, in frames (job:step / job:yield, no permanent hook):
--   1. puts the RELEASE options in place (the product defaults, read back; a stale ARCHIVED value found at start is reported as `stale` and set back at the end);
--   2. runs `navmeshng_nav_prepare generate replace` (NP.RunCommand: the product's own path: 13 u grid, seeds = spawns + ground nodes + lattice + the BSP floor), waits for the end with a
--      time limit (args.max_seconds, REAL seconds: SysTime) and a Lua memory cap (args.mem_cap_mb), polling every frame;
--   3. cheap quality checks that need no soldier: isolated areas, weak pieces and the share of the biggest, the share of the areas reachable from the spawns, the mesh lint
--      (NavMeshNG.NavLint: touching-but-unlinked pairs judged by a body sweep, tiny areas, overlaps); args.lint = false skips the lint (the longest of the checks);
--   4. saves the mesh as a real `.nav` with the existing writer (NavMeshNG.NavSave.Plan / Run: backup of a file that exists, navmesh.Save(), read back and parsed) into the server's
--      maps/<this map's unique file name>.nav, never over an existing file, and reads its size and sha256 (owner's change of direction, 2026-12-13: the shipped output is a .nav, not a snapshot);
--   5. the hash of the LOADED map (NavMeshNG.NavSnap.MapHash, same bytes as the real map's file) and one manifest entry through NavMeshNG.NavSnap.WriteManifestEntry(label, navpath, opt) ->
--      entry, path | nil, why (lua/navmeshng/sv_navsnap.lua, NAVSNAP1). The entry is written to a file of its OWN (data/navmeshng_navshipped/<this map's file name>.txt, from an empty base: the
--      servers share data/, so the shared manifest.txt is never touched) which the farm deletes with the map's other files. Only when NavMeshNG.NavSnap is absent (a test without the
--      game's addon) a STUB entry (map, areas, sha256, bytes, GEN_VERSION; result.manifest_entry.stub = true) lets the pipeline run.
-- PROGRESS (NAVFARM2): the job tells the farm script where it is with job:progress(pct, 100, "<stage>|<sub-phase>|<cells>|<areas>") (read by lua_job_status while the job runs, drives the
-- console's bar of this worker): stage = generate / checks / lint / save / manifest, sub-phase = the generator's own phase (sampling, rectangles, links, jumps, keep, areas...), pct = the
-- generator's own percentage, cells = cells sampled so far, areas = areas of the mesh in memory (from the "areas" phase on).
-- Returns ONE table (never errors for a map-level problem: ok = false, stage, error): the farm records it in its ledger. The only file written under maps/ is the new unique <name>.nav.
-- args: label (the map's name in the ledger), options {convar = value} (default: each RELEASE convar's own default), max_seconds (900), mem_cap_mb (3500), lint (true),
--       lint_max_seconds (240), stub_manifest (true), min_spawn_dist (120).
-- Research read: step 5 (generate with the RELEASE options, quality checks that need no soldier), risk 14, 16.

local A = (job and job.args) or {}
local out = {map = game.GetMap(), label = A.label or game.GetMap(), ok = false, stage = "start"}
local NP = NavMeshNG and NavMeshNG.NavPrep
local NL = (NavMeshNG and NavMeshNG.Require and NavMeshNG.Require("NavLint")) or (NavMeshNG and NavMeshNG.NavLint)

if not NP then
	out.error = "NavMeshNG.NavPrep is missing: the merged mount (tools/merged_mount.py) is not the Lua path of this server"

	return out
end

out.code_source = (debug.getinfo(NP.Generate, "S") or {}).short_src
out.gen_version = NP.GEN_VERSION

-- the console's progress: never an error, never more than one message per change (job:progress exists under lua_job only)
local lastProg = ""

local function progress(pct, stage, sub, cells, areas)
	if not (job and job.progress) then return end

	local msg = string.format("%s|%s|%d|%d", stage or "", sub or "", cells or 0, areas or 0)

	if msg == lastProg then return end

	lastProg = msg
	pcall(job.progress, job, math.max(0, math.min(100, pct or 0)), 100, msg)
end

local t00 = SysTime()
local MAX_S = tonumber(A.max_seconds) or 900
local MEM_MB = tonumber(A.mem_cap_mb) or 3500
local saved = {}

-- 1. the RELEASE options -------------------------------------------------------------------------------------------------------------------------------
local RELEASE = {"navmeshng_navgen_decomp", "navmeshng_navgen_hiding_spots", "navmeshng_navgen_water", "navmeshng_navgen_skybox", "navmeshng_navgen_crouch", "navmeshng_navgen_headroom"}
out.options = {}
out.stale = {}
out.cvar_missing = {}

local function same(a, b)
	local na, nb = tonumber(a), tonumber(b)

	if na and nb then return math.abs(na - nb) < 1e-9 end

	return tostring(a) == tostring(b)
end

local function setOption(name, want)
	local cv = GetConVar(name)

	if not cv then
		out.cvar_missing[#out.cvar_missing + 1] = name

		return
	end

	local before = cv:GetString()

	if want == nil then want = cv:GetDefault() end

	if not same(before, want) then
		saved[name] = before
		out.stale[#out.stale + 1] = {name = name, was = before, now = tostring(want)}
		cv:SetString(tostring(want))
	end

	out.options[name] = cv:GetString()
end

local function restoreOptions()
	for name, v in pairs(saved) do
		local cv = GetConVar(name)

		if cv then cv:SetString(v) end
	end
end

for _, name in ipairs(RELEASE) do setOption(name, (A.options or {})[name]) end

-- the boot check regenerates a map at load: the farm does the generating itself. A GUARDED call: the convar belongs to another agent's work and may not exist yet (saved and given back)
do
	local nb = GetConVar("navmeshng_navboot")

	if nb then
		out.navboot_was = nb:GetString()

		if out.navboot_was ~= "0" then
			saved["navmeshng_navboot"] = out.navboot_was
			nb:SetString("0")
		end

		out.navboot = nb:GetString()
	else
		out.navboot = "missing"
	end
end

for name, want in pairs(A.options or {}) do
	if out.options[name] == nil then setOption(name, want) end
end

-- the rest of the job is protected: a Lua error ends the map as a failure with its text, the options are given back either way
local function body()
	-- 2. generate -------------------------------------------------------------------------------------------------------------------------------------
	out.stage = "generate"

	-- the boot check of the addon (navmeshng_navboot, another agent's convar) may have started a generation of its own when this map loaded: the farm sets that convar to 0 right after the
	-- load, but a run already going must end first (cancelled when its phase allows it), or two generations would meet
	if NP.Busy() then
		out.boot_busy = true
		local until_ = SysTime() + 60

		while NP.Busy() and SysTime() < until_ do
			local st0 = NP.Status()

			if st0 and NP.PhaseCancelable(st0.phase) then NP.Cancel() end

			job:yield()
		end

		if NP.Busy() then
			out.error = "a generation was already running and did not end in 60 s"

			return
		end
	end

	out.areas_before = navmesh.GetNavAreaCount()
	NP.last = nil
	NP.lastFail = nil
	local mem0 = collectgarbage("count")
	local peak = mem0
	local started = NP.RunCommand(nil, {"generate", "replace", "fresh"})

	if started ~= "started" then
		out.error = "navmeshng_nav_prepare did not start: " .. tostring(started)

		return
	end

	local t0 = SysTime()
	local gameT0 = job:game_elapsed()
	local phase

	while NP.Busy() do
		job:yield()
		local now = SysTime()
		local mem = collectgarbage("count")

		if mem > peak then peak = mem end

		local st = NP.Status()

		if st then
			phase = st.phase
			out.last_phase, out.last_pct = st.phase, st.pct
			progress(st.pct, "generate", st.phase, st.cells, (st.phase == "areas" or st.phase == "hiding") and navmesh.GetNavAreaCount() or 0)
		end

		if now - t0 > MAX_S then
			out.error = string.format("time limit: %d s (args.max_seconds), phase %s %s %%", MAX_S, tostring(phase), tostring(out.last_pct))
			out.timeout = true

			if NP.PhaseCancelable(phase) then NP.Cancel() end

			return
		end

		if mem / 1024 > MEM_MB then
			out.error = string.format("memory cap: Lua holds %d MB (args.mem_cap_mb %d), phase %s", math.floor(mem / 1024), MEM_MB, tostring(phase))
			out.mem_cap = true

			if NP.PhaseCancelable(phase) then NP.Cancel() end

			return
		end
	end

	out.gen_seconds = SysTime() - t0
	out.gen_game_seconds = job:game_elapsed() - gameT0
	out.lua_mb_peak = math.floor(peak / 1024)
	out.lua_mb_start = math.floor(mem0 / 1024)
	local res = NP.last

	if NP.lastFail then
		out.error = "generation failed: " .. tostring(NP.lastFail.why)

		return
	end

	if not res then
		out.error = "the generation ended with no result and no reason"

		return
	end

	out.gen = {areas = res.areas, links = res.links, cells = res.cells, cell = res.cell, seconds = res.seconds, crouch = res.crouch, stairs = res.stairs,
		worst_frame_ms = res.worstFrameMs, worst_frame_phase = res.worstFramePhase, kept = res.kept, rects = res.rects}
	collectgarbage()
	out.lua_mb_after = math.floor(collectgarbage("count") / 1024)

	-- 3. quality checks -------------------------------------------------------------------------------------------------------------------------------
	out.stage = "checks"
	progress(100, "checks", "", 0, out.gen and out.gen.areas or 0)
	local list = navmesh.GetAllNavAreas()
	local n = #list
	out.areas = n

	if n == 0 then
		out.error = "no area after the generation"

		return
	end

	local index, out_adj, has_in = {}, {}, {}

	for i = 1, n do
		index[list[i]:GetID()] = i

		if i % 400 == 0 then job:step() end
	end

	local parent = {}

	for i = 1, n do parent[i] = i end

	local function find(x)
		while parent[x] ~= x do
			parent[x] = parent[parent[x]]
			x = parent[x]
		end

		return x
	end

	local links, no_out = 0, 0

	for i = 1, n do
		local adj = list[i]:GetAdjacentAreas()
		local o = {}

		for _, b in ipairs(adj) do
			local j = index[b:GetID()]

			if j then
				o[#o + 1] = j
				has_in[j] = true
				local ri, rj = find(i), find(j)

				if ri ~= rj then parent[ri] = rj end
			end
		end

		out_adj[i] = o
		links = links + #o

		if #o == 0 then no_out = no_out + 1 end

		if i % 200 == 0 then job:step() end
	end

	local isolated = 0
	local size = {}

	for i = 1, n do
		if #out_adj[i] == 0 and not has_in[i] then isolated = isolated + 1 end

		local r = find(i)
		size[r] = (size[r] or 0) + 1
	end

	local biggest, pieces, bigRoot = 0, 0, nil

	for r, s in pairs(size) do
		pieces = pieces + 1

		if s > biggest then biggest, bigRoot = s, r end
	end

	out.links = links
	out.isolated = isolated
	out.no_exit = no_out
	out.pieces = pieces
	out.biggest_share = biggest / n

	-- the share reachable from the spawns (directed: the links a soldier walks), breadth first from the area under / nearest to each spawn
	local spawns = NP.SpawnPoints()
	out.spawns = #spawns
	local seen, queue, qh, starts = {}, {}, 1, 0
	local spawnInMain = false

	for _, sp in ipairs(spawns) do
		local pos = Vector(sp[1], sp[2], sp[3])
		-- a spawn may float far above its floor (Hell's Prison: 150 to 176 u): the player drops onto the first solid floor below, so the walk starts from the area THERE; the
		-- area nearest in height (a ledge, a wall top) can be a tiny piece of its own and made the first farm run report 0 % reach on a good mesh (owner, 2026-12-13)
		local tr = util.TraceLine({start = pos + Vector(0, 0, 8), endpos = pos - Vector(0, 0, 4000), mask = MASK_SOLID_BRUSHONLY})
		local a

		if tr.Hit and not tr.StartSolid then
			a = navmesh.GetNavArea(tr.HitPos + Vector(0, 0, 8), 40) or navmesh.GetNearestNavArea(tr.HitPos + Vector(0, 0, 8), false, 120, false, true)
		end

		a = a or navmesh.GetNavArea(pos, tonumber(A.min_spawn_dist) or 120) or navmesh.GetNearestNavArea(pos, false, 400, false, true)
		local i = a and index[a:GetID()]

		if i then
			starts = starts + 1

			if find(i) == bigRoot then spawnInMain = true end

			if not seen[i] then
				seen[i] = true
				queue[#queue + 1] = i
			end
		end

		job:step()
	end

	local reached = 0

	while qh <= #queue do
		local i = queue[qh]
		qh = qh + 1
		reached = reached + 1

		for _, j in ipairs(out_adj[i]) do
			if not seen[j] then
				seen[j] = true
				queue[#queue + 1] = j
			end
		end

		if qh % 400 == 0 then job:step() end
	end

	out.spawns_with_area = starts
	out.reach_share = (starts > 0) and (reached / n) or nil
	out.reached = reached
	out.spawn_in_main = spawnInMain -- a spawn stands on the biggest weakly connected piece (false = the mesh's main part is not where the players start)

	-- the lint (touching but unlinked pairs, tiny areas, overlaps): the same reader as tests/jobs/navmesh_lint_job.lua, the body sweep of the generator for "is it a wall"
	if A.lint ~= false and NL then
		out.stage = "lint"
		progress(100, "lint", "", 0, out.areas or 0)
		local t1 = SysTime()
		local areas = {}

		for i, a in ipairs(list) do
			if not IsValid(a) then break end

			local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
			local to = {}

			for _, j in ipairs(out_adj[i]) do to[j] = true end

			areas[i] = {id = a:GetID(), x0 = nw.x, y0 = nw.y, x1 = se.x, y1 = se.y, zNW = nw.z, zNE = ne.z, zSE = se.z, zSW = sw.z, attr = a:GetAttributes(), to = to}

			if i % 300 == 0 then job:step() end
		end

		local NG = NavMeshNG.Require("NavGen") or NavMeshNG.NavGen
		local lint
		local limit = tonumber(A.lint_max_seconds) or 240
		local walk

		if NG and NG.TraceWorld then
			local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities")})
			local STEP = 18

			walk = function(ax, ay, az, bx, by, bz)
				if SysTime() - t1 > limit then return "lint_time" end

				local clear
				if math.abs(bz - az) <= STEP then clear = W.sweep(ax, ay, az, bx, by, bz)
				else clear = W.sweep(ax, ay, az, bx, by, az) and W.sweep(bx, by, az, bx, by, bz) end

				if clear then return nil end

				return "wall"
			end
		end

		local ok, res2 = pcall(NL.Lint, areas, {walk = walk, yield = function() job:step() end})

		if ok then
			lint = res2

			-- the sizes are not in the shipped lint: nil when the mount has no tools/
			local src = file.Read("tools/lint_size.lua", "MOD")
			local size = src and CompileString(src, "tools/lint_size.lua")()(areas) or {}

			out.lint = {areas = #areas, pairs = lint.pairs, linked = lint.linked, defects = lint.defects, explained = lint.explained, overlaps = lint.overlaps,
				tiny_share = size.tinyShare, per1000m2 = size.per1000m2, m2 = size.m2, seconds = SysTime() - t1,
				timed_out = (SysTime() - t1) > limit}
		else
			out.lint = {error = tostring(res2)}
		end
	end

	-- 4. the .nav, written by the existing writer (NavMeshNG.NavSave: plan, backup of a file that exists, navmesh.Save(), read back and parsed) into maps/<this map's file name>.nav of the SERVER
	-- folder; the farm's file names are unique (farm<worker>_<id>), so no file of the owner's is ever the target, and a plan that finds a file already there is REFUSED (never replace).
	out.stage = "save"
	progress(100, "save", "", 0, out.areas or 0)
	local NS = NavMeshNG.NavSave

	if not (NS and NS.RealWorld and NS.Plan and NS.Run) then
		out.error = "NavMeshNG.NavSave is missing: the .nav cannot be written"

		return
	end

	local W = NS.RealWorld()
	local waitUntil = SysTime() + 120

	while W.busy() and SysTime() < waitUntil do job:yield() end -- the hiding-spot pass of the generation may still run: the file would hold half of the spots

	local plan, why = NS.Plan(W)

	if not plan then
		out.error = "nav save plan refused: " .. tostring(why)

		return
	end

	if plan.exists then
		out.error = "refusing to save: " .. plan.path .. " already exists (" .. tostring(plan.origin) .. "); the farm's map names are unique, nothing is replaced"

		return
	end

	local t2 = SysTime()
	local res, why2 = NS.Run(W, plan, {by = "farm"})

	if not res then
		out.error = "nav save failed: " .. tostring(why2)

		return
	end

	out.nav = {path = plan.path, bytes = res.saved.size, sha256 = res.saved.sha256, areas = res.saved.areas, ladders = res.saved.ladders, seconds = SysTime() - t2,
		manifest_file = plan.manifest, backup_manifest_base = plan.base}

	-- 5. the hash of the map and the manifest entry. `label` (the real map's name) is the name written in the entry; the hash is the one of the map LOADED (maps/<this file name>.bsp, the same
	-- bytes as the real map's file, read by NavMeshNG.NavSnap.MapHash in 1 MB chunks spread over frames). The entry goes to a file of its own (an empty base), never to the shared manifest.txt.
	out.stage = "manifest"
	progress(100, "manifest", "", 0, out.areas or 0)
	local NN = NavMeshNG.NavSnap

	if NN and NN.WriteManifestEntry and NN.MapHash then
		local t3 = SysTime()
		local hash, hwhy = NN.MapHash({map = game.GetMap(), fresh = true, yield = function() job:yield() end})

		out.map_hash = hash
		out.map_hash_seconds = SysTime() - t3

		if not hash then
			out.manifest_entry = {ok = false, error = "the map's hash could not be computed: " .. tostring(hwhy)}
		else
			local mfile = "navmeshng_navshipped/" .. game.GetMap() .. ".txt"
			local ok, entry, why3 = pcall(NN.WriteManifestEntry, out.label, plan.path, {hash = hash, base = "return {}\n", out = mfile, gen = NP.GEN_VERSION})

			if not ok then
				out.manifest_entry = {ok = false, error = tostring(entry)}
			elseif entry then
				out.manifest_entry = {ok = true, stub = false, entry = entry, file = why3}
			else
				out.manifest_entry = {ok = false, error = tostring(why3)}
			end
		end
	elseif A.stub_manifest ~= false then
		out.manifest_entry = {ok = true, stub = true, entry = {map = out.label, areas = res.saved.areas, sha256 = res.saved.sha256, bytes = res.saved.size, gen_version = NP.GEN_VERSION}}
	else
		out.manifest_entry = {ok = false, error = "NavMeshNG.NavSnap is absent and the stub is off"}
	end

	out.ok = true
	out.stage = "done"
end

local ok, err = pcall(body)

if not ok then
	out.ok = false
	out.error = "lua error: " .. tostring(err)
end

restoreOptions()
out.seconds = SysTime() - t00
out.lua_mb_end = math.floor(collectgarbage("count") / 1024)

return out
