-- Tests of NAVRELEASE1 (lua/navmeshng/sv_navboot.lua): the boot flow of the public release (the check, the decision, the generation, the save, the end message), the progress for
-- everyone (lua/navmeshng/sv_navprep.lua), the texts (lua/navmeshng/sh_navprogress.lua), the end line in the chat and the server-only commands.
-- Owner, 2026-12-13: on the main branch there is no UI; the player sees the bar at the top of the screen and ONE chat line at the end of the run (in English), no spam: the counts of chat lines,
-- of console lines and of progress messages of a whole run are asserted below.
-- GLuaTest format, server realm. EVERYTHING here runs on a made-up world (a fake file system for the save, a fake generator, fake players, a fake clock): nothing is written to garrysmod/maps,
-- the live mesh is never touched. The two reference files (gm_construct.nav, gm_flatgrass.nav) are hashed before and after the whole group and must not change.
-- The real run on a server (boot -> verdict -> generation with nobody online -> progress messages -> end message): tools/navboot_job.lua.
-- Research read:, "The decision is this mesh ours", "Owner decision 2026-12-13 (later)", "Shipped .nav and manifest (measured)", "The build of a release".

local NB, NP, NS, NSV, NPG
local REF = {gm_construct = "e839c5ef26dfaaa852d8c23b7b434515f975021aa36be9f7371bda70f08f76b8", gm_flatgrass = "545d8873b5444b5cba378a063274b4e1089653ccb3f5bb4eb672e91aea8166a4"}
local refBefore = {}
local savedCvars = {}
local real = {}

local function setCvar(name, value)
	local cv = GetConVar(name)

	if savedCvars[name] == nil then savedCvars[name] = cv:GetString() end

	cv:SetString(tostring(value))
end

local function hashOfRef(map)
	local data = file.Read("maps/" .. map .. ".nav", "MOD")

	return data and util.SHA256(data) or nil
end

-- a fake world for NB.Run: everything it records goes to `log`
local function fakeWorld(o)
	o = o or {}
	local log, W = {}, {}
	W.log = log
	W.timers = {}

	function W.map() return o.map or "fakemap_navboot" end

	function W.cvar(name)
		if o.cvars and o.cvars[name] ~= nil then return o.cvars[name] end

		return ({navmeshng_navboot = 1, navmeshng_navboot_save = 1, navmeshng_navboot_progress = 1, navmeshng_navgen_shipped = 1})[name]
	end

	function W.busy() return o.busy or false end
	function W.liveAreas() return o.liveAreas or 0 end
	function W.modNav() if o.modNav ~= nil then return o.modNav end return true end -- a file maps/<map>.nav in the game folder itself (not an addon)

	function W.verify()
		log[#log + 1] = "verify"

		return o.verdict or {verdict = "none", action = "regenerate", reason = "the engine loaded no maps/fakemap_navboot.nav"}
	end

	function W.shipped() return o.shipped end
	function W.readState() return o.state or {} end
	function W.writeState(s) log[#log + 1] = "writeState" o.state = s end
	function W.say(line) log[#log + 1] = "say:" .. line end

	function W.install(shipped, cb)
		log[#log + 1] = "install"

		if o.installFails then return cb(false, "the shipped file did not parse") end

		cb(true)
	end

	function W.generate(done)
		log[#log + 1] = "generate"
		W.done = done

		if o.generateNow then done(o.generateResult, o.generateWhy) end
	end

	function W.save()
		log[#log + 1] = "save"

		if o.saveFails then return false, "the backup did not match" end

		return true, {saved = {areas = 5}}
	end

	function W.announce(info)
		log[#log + 1] = "announce:" .. (info.ok and info.saved or "error")
		W.info = info
	end

	function W.after(delay, fn)
		log[#log + 1] = "after:" .. delay
		W.timers[#W.timers + 1] = fn
	end

	return W
end

local function countLog(W, prefix)
	local n = 0

	for _, l in ipairs(W.log) do
		if string.sub(l, 1, #prefix) == prefix then n = n + 1 end
	end

	return n
end

local function fakePlayer(opts)
	opts = opts or {}
	local p = {}

	function p:IsValid() return true end
	function p:IsSuperAdmin() return opts.super or false end
	function p:IsAdmin() return opts.admin or opts.super or false end
	function p:IsListenServerHost() return opts.host or false end
	function p:IsBot() return false end
	function p:Nick() return opts.name or "fake" end
	function p:ChatPrint(t) p.said = (p.said or "") .. t end

	return p
end

return ({
	groupName = "NavBoot: the boot flow, the progress for everyone, the texts, the server-only commands (NAVRELEASE1, server)",
	beforeAll = function()
		NB, NP, NS, NSV, NPG = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavSave, NavMeshNG.NavProgress
		real.Humans, real.NetSend, real.RunningJob, real.ChatSend = NP.Humans, NP.NetSend, NP.RunningJob, NP.ChatSend

		for map in pairs(REF) do refBefore[map] = hashOfRef(map) end
	end,
	afterAll = function()
		for name, v in pairs(savedCvars) do GetConVar(name):SetString(v) end

		for map in pairs(REF) do
			expect(hashOfRef(map)).to.equal(refBefore[map]) -- the owner's two reference files are untouched

			if refBefore[map] then expect(refBefore[map]).to.equal(REF[map]) end
		end

		NB.ranFor = nil
		NP.NetSend, NP.Humans, NP.RunningJob, NP.ChatSend = real.NetSend, real.Humans, real.RunningJob, real.ChatSend
	end,
	cases = {
		{
			name = "the four convars exist, plain 0/1 switches, all ON by default (navboot 1, save 1, progress 1, server_only 1): no tri-state, no host flag, the same with or without the soldier addon",
			func = function()
				for _, name in ipairs({"navmeshng_navboot", "navmeshng_navboot_save", "navmeshng_navboot_progress", "navmeshng_navboot_server_only"}) do
					expect(GetConVar(name):GetDefault()).to.equal("1") -- the default, not the live value: a test server runs with navmeshng_navboot 0
					local d
					for _, row in ipairs(NavMeshNG.CONVARS) do if row[1] == name then d = row end end

					expect(d).to.exist()
					expect(d[2] == "1" or d[2] == 1).to.beTrue() -- a plain 0/1 switch, default 1
				end

				-- nothing of the soldier addon is read any more
				expect(NB.Resolve).to.equal(nil)
				expect(NB.HostManages).to.equal(nil)
			end
		},
		{
			name = "Release / ServerOnly / ProgressForAll read the convars alone (0 or 1); navmeshng_navboot 0 is the switch for test servers",
			func = function()
				setCvar("navmeshng_navboot", 1)
				setCvar("navmeshng_navboot_server_only", 0)
				setCvar("navmeshng_navboot_progress", 1)
				expect(NB.Release()).to.beTrue()
				expect(NB.ServerOnly()).to.beFalse()
				expect(NB.ProgressForAll()).to.beTrue()
				setCvar("navmeshng_navboot", 0)
				expect(NB.Release()).to.beFalse()
				expect(NB.ProgressForAll()).to.beFalse() -- neither the boot nor the server-only rule is on
				setCvar("navmeshng_navboot_server_only", 1)
				expect(NB.ServerOnly()).to.beTrue()
				expect(NB.ProgressForAll()).to.beTrue()
				setCvar("navmeshng_navboot_progress", 0)
				expect(NB.ProgressForAll()).to.beFalse()
			end
		},
		{
			name = "Plan, every branch: off, done, busy, keep (shipped and saved), none / foreign / stale_map generate, a vouched shipped mesh installs, installed before generates, navmeshng_navgen_shipped 0, save off",
			func = function()
				local base = {map = "m", enabled = true, action = "regenerate", verdict = "foreign", reason = "r", shippedOn = true, save = true, liveAreas = 100, modFile = true}
				local function plan(over)
					local inp = table.Copy(base)
					for k, v in pairs(over or {}) do inp[k] = v end

					return NB.Plan(inp)
				end

				local p = plan({enabled = false})
				expect(p.act).to.equal("off")
				expect(p.generate).toNot.equal(true)

				expect(plan({ranFor = "m"}).act).to.equal("done")
				expect(plan({ranFor = "other"}).act).toNot.equal("done")
				expect(plan({busy = true}).act).to.equal("busy")

				p = plan({action = "keep", verdict = "ours_shipped"})
				expect(p.act).to.equal("keep")
				expect(p.generate).toNot.equal(true)
				expect(p.install).toNot.equal(true)
				expect(plan({action = "keep", verdict = "ours_saved"}).act).to.equal("keep")

				for _, v in ipairs({"none", "foreign", "stale_map"}) do
					p = plan({verdict = v, liveAreas = v == "none" and 0 or 5})
					expect(p.act).to.equal("generate")
					expect(p.generate).to.beTrue()
					expect(p.save).to.beTrue()
					expect(p.install).toNot.equal(true)
				end

				-- a shipped mesh the manifest vouches for (the hash of the map and the SHA-256 of the file match) that the engine did not load: installed, not generated
				p = plan({shipped = {vouched = true, areas = 50}})
				expect(p.act).to.equal("install")
				expect(p.install).to.beTrue()
				expect(p.generate).toNot.equal(true)
				expect(p.fallback).to.equal("generate")
				expect(p.save).to.beTrue()

				-- not vouched (a stale map, a file that is not the manifest's): generate
				expect(plan({shipped = {vouched = false}}).act).to.equal("generate")
				-- installed on an earlier boot and still not loaded (another maps/<map>.nav comes first): generate, and say why
				p = plan({shipped = {vouched = true}, installedBefore = true})
				expect(p.act).to.equal("generate")
				expect(p.why).to.contain("earlier")
				-- navmeshng_navgen_shipped 0: nothing is trusted, the shipped mesh is not installed either
				expect(plan({shipped = {vouched = true}, shippedOn = false}).act).to.equal("generate")
				-- the save switch
				p = plan({save = false})
				expect(p.act).to.equal("generate")
				expect(p.save).to.beFalse()
				p = plan({save = false, shipped = {vouched = true}})
				expect(p.act).to.equal("install")
				expect(p.save).to.beFalse()
			end
		},
		{
			name = "Plan, the owner's rule: a mesh is replaced only when it is a file of garrysmod/maps that is not ours; a mesh an addon provides is kept (force 1: replaced in memory only)",
			func = function()
				local base = {map = "m", enabled = true, action = "regenerate", verdict = "foreign", reason = "r", shippedOn = true, save = true, liveAreas = 100, modFile = false}
				local function plan(over)
					local inp = table.Copy(base)
					for k, v in pairs(over or {}) do inp[k] = v end

					return NB.Plan(inp)
				end

				-- a mesh that exists, is not ours and does NOT come from garrysmod/maps (an addon, a .gma, an unknown place): kept, nothing generated, nothing installed, nothing saved
				for _, v in ipairs({"foreign", "stale_map"}) do
					local p = plan({verdict = v})
					expect(v .. ":" .. p.act).to.equal(v .. ":keep")
					expect(p.generate).toNot.equal(true)
					expect(p.install).toNot.equal(true)
					expect(p.save).toNot.equal(true)
					expect(p.line).to.contain("garrysmod/maps")
					expect(p.line).to.contain("navmeshng_navboot_force")
				end

				-- ... even when the addon ships a vouched mesh of its own (the engine has one: nothing to install)
				expect(plan({shipped = {vouched = true}}).act).to.equal("keep")

				-- the same mesh as a file of garrysmod/maps that is not ours: replaced, saved (the writer copies the old file first)
				for _, v in ipairs({"foreign", "stale_map"}) do
					local p = plan({verdict = v, modFile = true})
					expect(v .. ":" .. p.act).to.equal(v .. ":generate")
					expect(p.save).to.beTrue()
					expect(p.memoryOnly).toNot.equal(true)
				end

				-- no mesh at all: generated and saved, whatever modFile says
				local p = plan({verdict = "none", liveAreas = 0})
				expect(p.act).to.equal("generate")
				expect(p.save).to.beTrue()

				-- our own mesh: kept, with or without the file
				expect(plan({action = "keep", verdict = "ours_saved"}).act).to.equal("keep")
				expect(plan({action = "keep", verdict = "ours_shipped", modFile = true}).act).to.equal("keep")

				-- force 1 and a mesh that comes from an addon: a new mesh in memory only (saving it would be useless: the addon's file wins again at the next load)
				p = plan({force = true})
				expect(p.act).to.equal("generate")
				expect(p.generate).to.beTrue()
				expect(p.save).to.beFalse()
				expect(p.memoryOnly).to.beTrue()
				expect(p.line).to.contain("memory only")
				-- force 1 and a file of garrysmod/maps that is not ours: generated and saved (backup first)
				p = plan({force = true, modFile = true})
				expect(p.act).to.equal("generate")
				expect(p.save).to.beTrue()
				expect(p.memoryOnly).toNot.equal(true)
				-- force never replaces OUR mesh
				expect(plan({force = true, action = "keep", verdict = "ours_saved"}).act).to.equal("keep")
			end
		},
		{
			name = "Run: a foreign mesh that is not in garrysmod/maps is kept (one console line, no generation, no save); the same mesh as a maps file is rebuilt",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld({modNav = false, liveAreas = 80, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}})
				local plan = NB.Run(W)
				expect(plan.act).to.equal("keep")
				expect(countLog(W, "generate")).to.equal(0)
				expect(countLog(W, "install")).to.equal(0)
				expect(countLog(W, "save")).to.equal(0)
				expect(countLog(W, "say:")).to.equal(1)
				expect(W.log[#W.log]).to.contain("garrysmod/maps")

				NB.ranFor = nil
				local W2 = fakeWorld({modNav = true, liveAreas = 80, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}})
				expect(NB.Run(W2).act).to.equal("generate")
				expect(countLog(W2, "generate")).to.equal(1)
				NB.ranFor = nil
			end
		},
		{
			name = "Run: a mesh we trust (keep) prints one verdict line and does nothing else; disabled does not even run the check",
			func = function()
				local W = fakeWorld({verdict = {verdict = "ours_shipped", action = "keep", reason = "the loaded mesh is the one this addon ships"}})
				NB.ranFor = nil
				local plan = NB.Run(W)
				expect(plan.act).to.equal("keep")
				expect(countLog(W, "verify")).to.equal(1)
				expect(countLog(W, "say:")).to.equal(1)
				expect(W.log[2]).to.contain("ours_shipped")
				expect(W.log[2]).to.contain("shipped")
				expect(countLog(W, "generate")).to.equal(0)
				expect(countLog(W, "announce")).to.equal(0)
				expect(NB.ranFor).to.equal("fakemap_navboot") -- once per map

				-- a second run for the same map does nothing at all
				local W2 = fakeWorld()
				expect(NB.Run(W2).act).to.equal("done")
				expect(#W2.log).to.equal(0)

				NB.ranFor = nil
				local W3 = fakeWorld({cvars = {navmeshng_navboot = 0}})
				expect(NB.Run(W3).act).to.equal("off")
				expect(#W3.log).to.equal(0) -- no check, no line
				NB.ranFor = nil
			end
		},
		{
			name = "navmeshng_navboot 0 set AFTER the map started: the timer that was already armed runs the REAL world, re-reads the convar, and does nothing (no check, no line, the map's run is not used up)",
			func = function()
				NB.ranFor = nil
				NB.Schedule()
				expect(timer.Exists("navmeshng_navboot_start")).to.beTrue()
				setCvar("navmeshng_navboot", 0)
				local plan = NB.Run() -- what the timer's function calls
				expect(plan.act).to.equal("off")
				expect(NB.ranFor).to.equal(nil)
				timer.Remove("navmeshng_navboot_start")
			end
		},
		{
			name = "Run: a generation already running is never joined, and does not use up the map's one run",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld({busy = true})
				expect(NB.Run(W).act).to.equal("busy")
				expect(countLog(W, "generate")).to.equal(0)
				expect(NB.ranFor).to.equal(nil)
			end
		},
		{
			name = "Run: none -> ONE start line (verdict and plan), generation with the release options, then the save when idle, then the end message (saved); the order of the calls is verify, say, generate, (wait), save, announce",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld({generateNow = false})
				NB.Run(W)
				expect(W.log[1]).to.equal("verify")
				expect(W.log[2]).to.contain("none")
				expect(W.log[3]).to.equal("generate")
				expect(countLog(W, "announce")).to.equal(0) -- not before the end
				W.done({areas = 5, seconds = 1.5}) -- the generator ends
				expect(countLog(W, "save")).to.equal(1)
				expect(W.log[#W.log]).to.equal("announce:saved")
				expect(W.info.areas).to.equal(5)
				expect(W.info.seconds).to.equal(1.5)
				expect(W.info.map).to.equal("fakemap_navboot")
				-- ONE console line at the start (the verdict and the plan), none in the middle, the end line is the announce
				expect(countLog(W, "say:")).to.equal(1)
				expect(W.log[2]).to.contain("generate")
				local saveAt, announceAt
				for i, l in ipairs(W.log) do
					if l == "save" then saveAt = i end
					if l == "announce:saved" then announceAt = i end
				end
				expect(saveAt < announceAt).to.beTrue()
				NB.ranFor = nil
			end
		},
		{
			name = "Run: the save waits while a pass is still busy (hiding spots), tries again every second, and the end message follows the save",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld()
				local busy = 2
				W.busy = function()
					if not W.finished then return false end
					busy = busy - 1

					return busy >= 0
				end
				W.done = nil
				NB.Run(W)
				local done = W.done
				expect(done).to.exist()
				W.finished = true
				done({areas = 5, seconds = 1})
				expect(countLog(W, "save")).to.equal(0)
				expect(countLog(W, "after:")).to.equal(1)

				while #W.timers > 0 do
					local f = table.remove(W.timers, 1)
					f()
				end

				expect(countLog(W, "save")).to.equal(1)
				expect(W.log[#W.log]).to.equal("announce:saved")
				NB.ranFor = nil
			end
		},
		{
			name = "Run: navmeshng_navboot_save 0 generates and announces \"off\" (applied, nothing promised), never saves; a failed save announces \"failed\"; a failed generation announces the error with its reason",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld({cvars = {navmeshng_navboot = 1, navmeshng_navboot_save = 0}})
				NB.Run(W)
				W.done({areas = 5, seconds = 1})
				expect(countLog(W, "save")).to.equal(0)
				expect(W.log[#W.log]).to.equal("announce:off")

				NB.ranFor = nil
				local W2 = fakeWorld({saveFails = true})
				NB.Run(W2)
				W2.done({areas = 5, seconds = 1})
				expect(countLog(W2, "save")).to.equal(1)
				expect(W2.log[#W2.log]).to.equal("announce:failed")
				expect(W2.info.saveWhy).to.equal("the backup did not match")

				NB.ranFor = nil
				local W3 = fakeWorld()
				NB.Run(W3)
				W3.done(nil, "the map is too big")
				expect(countLog(W3, "save")).to.equal(0)
				expect(W3.log[#W3.log]).to.equal("announce:error")
				expect(W3.info.why).to.equal("the map is too big")
				NB.ranFor = nil
			end
		},
		{
			name = "Run: a shipped mesh the manifest vouches for is installed (no generation), saved, announced; when the install fails the generation runs instead; the state records what was installed",
			func = function()
				NB.ranFor = nil
				local shipped = {vouched = true, areas = 50, sha = "ab" .. string.rep("0", 62)}
				local W = fakeWorld({shipped = shipped, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}, liveAreas = 80})
				NB.Run(W)
				expect(countLog(W, "install")).to.equal(1)
				expect(countLog(W, "generate")).to.equal(0)
				expect(countLog(W, "writeState")).to.equal(1)
				expect(W.log[#W.log]).to.equal("announce:saved")
				expect(W.info.areas).to.equal(50) -- the manifest's count of the shipped mesh

				NB.ranFor = nil
				local W2 = fakeWorld({shipped = shipped, installFails = true, liveAreas = 80, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}})
				NB.Run(W2)
				expect(countLog(W2, "install")).to.equal(1)
				expect(countLog(W2, "generate")).to.equal(1)

				NB.ranFor = nil
				-- installed on an earlier boot and still foreign: generate, do not copy again
				local W3 = fakeWorld({shipped = shipped, state = {fakemap_navboot = {installed = shipped.sha}}, liveAreas = 80, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}})
				NB.Run(W3)
				expect(countLog(W3, "install")).to.equal(0)
				expect(countLog(W3, "generate")).to.equal(1)
				NB.ranFor = nil
			end
		},
		{
			name = "SaveMesh on a made-up file system: the backup of the file it replaces is made and verified BEFORE the write, the saved mesh is recorded so that a later check says ours_saved, no real map file is touched",
			func = function()
				local fs, log = {}, {}
				local nav = "FAKE-NAV-BYTES-" .. string.rep("x", 100)
				fs["maps/fakemap_navboot.nav"] = nav
				local W = {}
				function W.map() return "fakemap_navboot" end
				function W.now() return 1700000000 end
				function W.areaCount() return 5 end
				function W.isLoaded() return false end
				function W.busy() return false end
				function W.counts() return {links = 4, spots = 0, ladders = 0} end
				function W.exists(p, id) return fs[p] ~= nil end
				function W.size(p) return fs[p] and #fs[p] end
				function W.read(p) return fs[p] end
				function W.mkdir() end
				function W.write(p, d) log[#log + 1] = "write:" .. p fs[p] = d end
				function W.find(pattern)
					local out, dir = {}, string.match(pattern, "^(.*)/%*%.json$")

					for p in pairs(fs) do
						local name = string.match(p, "^" .. dir .. "/(.*%.json)$")
						if name then out[#out + 1] = name end
					end

					return out
				end
				function W.sha256(s) return util.SHA256(s) end
				function W.json(t) return util.TableToJSON(t) end
				function W.unjson(s) return util.JSONToTable(s) end
				function W.save() log[#log + 1] = "navmesh.Save" fs["maps/fakemap_navboot.nav"] = "NEW-MESH-BYTES" end
				function W.parse(d) if d == "NEW-MESH-BYTES" then return {areas = {1, 2, 3, 4, 5}, ladders = {}} end return nil, "no" end
				function W.rebuild() end
				function W.hiding() end

				local ok, res = NB.SaveMesh(W)
				expect(ok).to.beTrue()
				expect(res.backedUp).to.beTrue()

				-- the order: the backup file and the manifest first, the engine's save after
				local firstBackup, saveAt
				for i, l in ipairs(log) do
					if string.find(l, "navmeshng_navbackup/fakemap_navboot_.*%.nav%.dat") and not firstBackup then firstBackup = i end
					if l == "navmesh.Save" then saveAt = i end
				end
				expect(firstBackup).to.exist()
				expect(saveAt).to.exist()
				expect(firstBackup < saveAt).to.beTrue()

				-- the backup holds the ORIGINAL bytes
				local found
				for p, d in pairs(fs) do
					if string.find(p, "%.nav%.dat$") then found = d end
				end
				expect(found).to.equal(nav)

				-- the saved mesh is recorded (SHA-256 in the manifest) and the boot check says ours_saved for it
				local saved = NS.SavedHashes("fakemap_navboot", W)
				expect(#saved).to.equal(1)
				expect(saved[1]).to.equal(util.SHA256("NEW-MESH-BYTES"))

				local r = NS.Judge({map = "fakemap_navboot", nav = "NEW-MESH-BYTES", saved = saved})
				expect(r.verdict).to.equal("ours_saved")
				expect(r.action).to.equal("keep")

				-- a save that finds nothing to write (no area) is refused and nothing is touched
				W.areaCount = function() return 0 end
				local ok2, why = NB.SaveMesh(W)
				expect(ok2).to.beFalse()
				expect(isstring(why)).to.beTrue()
			end
		},
		{
			name = "NAVGMA1: navmeshng_navboot_force exists (a plain 0/1 switch, default 0) and is saved between sessions (the default flags of NavMeshNG.AddCvar); navmeshng_navgen_gma_scan too, default 1",
			func = function()
				local cv = GetConVar("navmeshng_navboot_force")
				expect(cv).to.exist()
				expect(cv:GetDefault()).to.equal("0")
				expect(NavMeshNG.CvarFlagsOf.navmeshng_navboot_force).to.equal(bit.bor(FCVAR_ARCHIVE, FCVAR_NOTIFY))
				expect(GetConVar("navmeshng_navgen_gma_scan"):GetDefault()).to.equal("1")
				expect(NavMeshNG.CvarFlagsOf.navmeshng_navgen_gma_scan).to.equal(bit.bor(FCVAR_ARCHIVE, FCVAR_NOTIFY))
			end
		},
		{
			name = "NAVGMA1 Plan, the whole matrix: force 0/1 x the map's addon ships a nav yes/no x our addon ships a nav yes/no, over the verdicts keep, none, foreign",
			func = function()
				local mapAddon = {title = "Lakeview", areas = 2174, ours = false}
				local ourHit = {title = "NavMeshNG", areas = 100, ours = true}
				local function plan(force, theirs, ours, verdict, over)
					local inp = {map = "m", enabled = true, force = force, shippedOn = true, save = true, liveAreas = verdict == "none" and 0 or 2174, modFile = true,
						action = verdict == "ours_shipped" and "keep" or "regenerate", verdict = verdict, reason = "the reason", gma = {mapAddon = theirs and mapAddon or nil, ourHit = ours and ourHit or nil, ours = ours}}

					for k, v in pairs(over or {}) do inp[k] = v end

					return NB.Plan(inp)
				end

				for _, verdict in ipairs({"ours_shipped", "foreign", "none"}) do
					for _, ours in ipairs({false, true}) do
						-- force 0, the map's addon ships a nav: nothing is done (keep), one sentence, no generation, no save, no install; when the live mesh is not empty
						local p = plan(false, true, ours, verdict)

						if verdict == "none" then
							expect(p.act).to.equal("generate") -- the engine has no mesh at all: nothing to keep
							expect(p.save).to.beTrue()
							expect(p.memoryOnly).toNot.equal(true)
						else
							expect(verdict .. ":" .. p.act).to.equal(verdict .. ":keep")
							expect(p.generate).toNot.equal(true)
							expect(p.install).toNot.equal(true)
							expect(p.line).to.equal("the map's addon Lakeview ships its own navmesh (2174 areas): kept, nothing to do; set navmeshng_navboot_force 1 to replace it in memory")
						end

						-- force 1, the map's addon ships a nav: generate, in memory only, never saved, whatever the verdict
						p = plan(true, true, ours, verdict)
						expect(verdict .. ":" .. p.act).to.equal(verdict .. ":generate")
						expect(p.generate).to.beTrue()
						expect(p.save).to.beFalse()
						expect(p.memoryOnly).to.beTrue()
						expect(p.install).toNot.equal(true)
						expect(p.line).to.contain("navmeshng_navboot_force is 1")
						expect(p.line).to.contain("memory only")

						-- the map ships NO nav: force changes nothing, the normal flow runs (saved as usual)
						local a, b = plan(true, false, ours, verdict), plan(false, false, ours, verdict)

						if not ours then
							expect(a.act).to.equal(b.act)
							expect(a.save).to.equal(b.save)
							expect(a.memoryOnly).toNot.equal(true)
							expect(a.line).to.beNil()
						end
					end
				end

				-- our own addon ships a nav, force 0, nobody else: the existing handling stays (a vouched shipped mesh is installed; saved)
				local p = plan(false, false, true, "foreign", {shipped = {vouched = true}})
				expect(p.act).to.equal("install")
				expect(p.save).to.beTrue()
				-- the map's addon and ours both ship: the map author's mesh is not overwritten
				expect(plan(false, true, true, "foreign", {shipped = {vouched = true}}).act).to.equal("keep")
				-- force with only OUR nav shipped: the shipped mesh is ignored too, in memory only
				p = plan(true, false, true, "foreign", {shipped = {vouched = true}})
				expect(p.act).to.equal("generate")
				expect(p.memoryOnly).to.beTrue()
				expect(p.line).to.contain("NavMeshNG")
				-- the map's addon title is missing: a plain word instead of a nil
				local q = NB.Plan({map = "m", enabled = true, force = false, liveAreas = 5, action = "regenerate", verdict = "foreign", gma = {mapAddon = {areas = 5}}})
				expect(q.line).to.contain("an addon ships its own navmesh")
				q = NB.Plan({map = "m", enabled = true, force = false, liveAreas = 5, action = "regenerate", verdict = "foreign", gma = {mapAddon = {title = "T"}}})
				expect(q.line).to.contain("the map's addon T ships its own navmesh: kept")
				-- off, done and busy still come first
				expect(plan(true, true, false, "foreign", {enabled = false}).act).to.equal("off")
				expect(plan(true, true, false, "foreign", {ranFor = "m"}).act).to.equal("done")
				expect(plan(true, true, false, "foreign", {busy = true}).act).to.equal("busy")
			end
		},
		{
			name = "NAVGMA1 Run, the map's addon ships a nav and force is 0: ONE console line (the sentence), nothing else: no generation, no save, no announce",
			func = function()
				NB.ranFor = nil
				local W = fakeWorld({liveAreas = 2174, verdict = {verdict = "foreign", action = "regenerate", reason = "the loaded mesh is not one of ours", gma = {verdict = "loaded_from_addon", mapAddon = {title = "Lakeview", areas = 2174}}}})
				local plan = NB.Run(W)
				expect(plan.act).to.equal("keep")
				expect(#W.log).to.equal(2)
				expect(W.log[1]).to.equal("verify")
				expect(W.log[2]).to.equal("say:navmesh check: the map's addon Lakeview ships its own navmesh (2174 areas): kept, nothing to do; set navmeshng_navboot_force 1 to replace it in memory")
				NB.ranFor = nil
			end
		},
		{
			name = "NAVGMA1 Run with navmeshng_navboot_force 1: the shipped nav is ignored, the mesh is generated and applied in memory, the save is NEVER called (the fake save raises), the end message says memory and the line says it is rebuilt at each map load",
			func = function()
				NB.ranFor = nil
				local saved = false
				local W = fakeWorld({liveAreas = 2174, generateNow = true, generateResult = {areas = 5, seconds = 1}, cvars = {navmeshng_navboot = 1, navmeshng_navboot_save = 1, navmeshng_navboot_progress = 1, navmeshng_navgen_shipped = 1, navmeshng_navboot_force = 1},
					verdict = {verdict = "foreign", action = "regenerate", reason = "r", gma = {verdict = "loaded_from_addon", mapAddon = {title = "Lakeview", areas = 2174}}}})
				W.save = function() saved = true error("the save must never be called under navmeshng_navboot_force") end
				local plan = NB.Run(W)
				expect(plan.act).to.equal("generate")
				expect(plan.memoryOnly).to.beTrue()
				expect(saved).to.beFalse()
				expect(countLog(W, "generate")).to.equal(1)
				expect(countLog(W, "install")).to.equal(0)
				expect(W.log[#W.log]).to.equal("announce:memory")
				local said = {}

				for _, l in ipairs(W.log) do if string.sub(l, 1, 4) == "say:" then said[#said + 1] = l end end

				expect(said[1]).to.contain("navmesh check: the map's addon Lakeview ships its own navmesh (2174 areas) and navmeshng_navboot_force is 1")
				expect(said[1]).to.contain("rebuilt at each map load")
				NB.ranFor = nil

				-- even a world that waits for the passes never reaches the save
				local W2 = fakeWorld({generateNow = true, generateResult = {areas = 5}, cvars = {navmeshng_navboot = 1, navmeshng_navboot_save = 1, navmeshng_navboot_progress = 1, navmeshng_navgen_shipped = 1, navmeshng_navboot_force = 1},
					verdict = {verdict = "ours_shipped", action = "keep", reason = "r", gma = {verdict = "loaded_from_folder", ourHit = {title = "NavMeshNG", areas = 5}}}})
				W2.save = function() error("never") end
				NB.Run(W2)
				expect(countLog(W2, "after:")).to.equal(0)
				expect(W2.log[#W2.log]).to.equal("announce:memory")
				NB.ranFor = nil

				-- force 1 and the map ships no nav: the normal flow, saved as usual
				local W3 = fakeWorld({generateNow = true, generateResult = {areas = 5}, cvars = {navmeshng_navboot = 1, navmeshng_navboot_save = 1, navmeshng_navboot_progress = 1, navmeshng_navgen_shipped = 1, navmeshng_navboot_force = 1}})
				NB.Run(W3)
				expect(countLog(W3, "save")).to.equal(1)
				expect(W3.log[#W3.log]).to.equal("announce:saved")
				NB.ranFor = nil
			end
		},
		{
			name = "NAVGMA1: the real writer refuses to save on a map where the force run applied the mesh in memory only; the end text is exact",
			func = function()
				NB.ranFor = nil
				NB.noSave = game.GetMap()
				local ok, why = NB.SaveMesh(NSV.RealWorld())
				NB.noSave = nil
				expect(ok).to.beFalse()
				expect(why).to.contain("navmeshng_navboot_force")
				expect(NPG.EndText({ok = true, areas = 5, saved = "memory", map = "gm_x"})).to.equal("The navmesh is ready (5 areas) and applied now. It is in memory only: the map ships its own navmesh, so it is rebuilt at each map load.")
			end
		},
		{
			name = "NAVGMA1 ShippedFromScan: the bytes of OUR addon's nav found inside its GMA are the shipped mesh when their SHA-256 is the manifest's and the map's hash is the stored one; a nav of another addon never is",
			func = function()
				local bytes = "navbytes"
				local sha = util.SHA256(bytes)
				local entry = {hash = "h1", areas = 3, sha256 = sha, gen = 12}
				local ok = NB.ShippedFromScan({ourHit = {bytes = bytes, sha256 = sha, title = "NavMeshNG"}}, entry, "h1")
				expect(ok.vouched).to.beTrue()
				expect(ok.bytes).to.equal(bytes)
				expect(ok.sha).to.equal(sha)
				expect(NB.ShippedFromScan({ourHit = {bytes = bytes, sha256 = sha}}, entry, "other").vouched).to.beFalse() -- the map was updated
				expect(NB.ShippedFromScan({ourHit = {bytes = bytes, sha256 = sha}}, {hash = "h1", sha256 = "zz"}, "h1").vouched).to.beFalse()
				expect(NB.ShippedFromScan({mapAddon = {sha256 = sha}}, entry, "h1")).to.beNil() -- only our own addon's bytes are installed
				expect(NB.ShippedFromScan({ourHit = {sha256 = sha}}, entry, "h1")).to.beNil() -- no bytes kept
				expect(NB.ShippedFromScan(nil, entry, "h1")).to.beNil()
			end
		},
		{
			name = "the owner's two reference .nav files hash as before (sha256 e839c5ef... and 545d8873...): the boot code never wrote them",
			func = function()
				for map, sha in pairs(REF) do
					local h = hashOfRef(map)

					if h then expect(h).to.equal(sha) end
				end
			end
		},
		{
			name = "progress for EVERYONE: a boot generation sends to every human (admin or not), another one only to the superadmins; the late joiner gets the current state; the rate is the progress interval",
			func = function()
				local admin, plain, host = fakePlayer({super = true}), fakePlayer(), fakePlayer({host = true})
				NP.Humans = function() return {admin, plain, host} end

				-- one player who asked, a generation of the console: the superadmins and the host
				local t = NP.ProgressTargets(nil, false)
				expect(#t).to.equal(2)
				expect(table.HasValue(t, plain)).to.beFalse()
				-- everyone
				t = NP.ProgressTargets(nil, true)
				expect(#t).to.equal(3)
				expect(table.HasValue(t, plain)).to.beTrue()
				-- the asker only, and everyone wins over the asker
				expect(#NP.ProgressTargets(admin, false)).to.equal(1)
				expect(#NP.ProgressTargets(admin, true)).to.equal(3)

				-- SendProgress: counts at the seam, at most one message per SEND_INTERVAL, forced at the start and the end
				local sent = {}
				NP.NetSend = function(m, targets) sent[#sent + 1] = {m = m, n = #targets} end
				local job = {progress = NPG.New(), sendAt = 0, everyone = true}
				job.progress:Update("sampling", 50, 100, 1)
				expect(NP.SendProgress(job, false)).to.beTrue()
				expect(NP.SendProgress(job, false)).to.beFalse() -- inside the interval
				expect(NP.SendProgress(job, true)).to.beFalse() -- forced, but nothing changed since the last message: never the same twice
				job.progress:Update("sampling", 60, 100, 2)
				expect(NP.SendProgress(job, true)).to.beTrue() -- forced (the end of a phase, the end of the run), and the percent changed
				expect(#sent).to.equal(2)
				expect(sent[1].n).to.equal(3)
				expect(sent[1].m.phase).to.equal("sampling")

				-- a job that is not for everyone reaches the two admins only
				sent = {}
				local job2 = {progress = NPG.New(), sendAt = 0}
				NP.SendProgress(job2, true)
				expect(sent[1].n).to.equal(2)

				-- a player who joins during the run gets the current state alone
				sent = {}
				NP.RunningJob = function() return job end
				expect(NP.SendProgressTo(plain)).to.beTrue()
				expect(#sent).to.equal(1)
				expect(sent[1].n).to.equal(1)
				NP.RunningJob = real.RunningJob

				-- with the release rule on, a console `navmeshng_nav_prepare generate` is shown to everyone too
				setCvar("navmeshng_navboot", 1)
				setCvar("navmeshng_navboot_progress", 1)
				sent = {}
				NP.SendProgress({progress = NPG.New(), sendAt = 0}, true)
				expect(sent[1].n).to.equal(3)
				setCvar("navmeshng_navboot_progress", 0)
				sent = {}
				NP.SendProgress({progress = NPG.New(), sendAt = 0}, true)
				expect(sent[1].n).to.equal(2)

				NP.NetSend, NP.Humans = real.NetSend, real.Humans
			end
		},
		{
			name = "Announce: ONE chat line to every human (navmeshng_navboot_progress 1), the same text on the console with the seconds, nothing in the chat with navmeshng_navboot_progress 0; the line is the English text of NPG.EndText",
			func = function()
				local plain, admin = fakePlayer(), fakePlayer({super = true})
				local sent, console = {}, {}
				NP.Humans = function() return {plain, admin} end
				NP.ChatSend = function(targets, text) sent[#sent + 1] = {n = #targets, text = text} end
				local realMsgN = MsgN
				MsgN = function(s) console[#console + 1] = tostring(s) end

				setCvar("navmeshng_navboot_progress", 1)
				local text = NB.Announce({ok = true, areas = 5, seconds = 12.34, saved = "saved", map = "gm_construct"})
				MsgN = realMsgN
				expect(#sent).to.equal(1)
				expect(sent[1].n).to.equal(2)
				expect(sent[1].text).to.equal(NPG.EndText({ok = true, areas = 5, saved = "saved", map = "gm_construct"}))
				expect(text).to.equal(sent[1].text)
				expect(sent[1].text).to.contain("run faster after the next map change")
				expect(#console).to.equal(1)
				expect(console[1]).to.contain(sent[1].text)
				expect(console[1]).to.contain("12.3 s")

				-- the reason a save failed goes to the console only
				console, sent = {}, {}
				MsgN = function(s) console[#console + 1] = tostring(s) end
				NB.Announce({ok = true, areas = 5, saved = "failed", saveWhy = "the backup did not match", map = "m"})
				MsgN = realMsgN
				expect(#sent).to.equal(1)
				expect(sent[1].text).toNot.contain("backup did not match")
				expect(#console).to.equal(1)
				expect(console[1]).to.contain("the backup did not match")

				-- no chat with the bar for admins only
				setCvar("navmeshng_navboot_progress", 0)
				sent = {}
				NB.Announce({ok = false, why = "x"})
				expect(#sent).to.equal(0) -- console only

				NP.ChatSend, NP.Humans = real.ChatSend, real.Humans
			end
		},
		{
			name = "THE CHAT OF A WHOLE RUN: zero lines at the start and during the run, exactly ONE at the end, for each way a run ends (saved, not saved, save failed, mesh installed, build failed); a run that keeps the mesh says nothing",
			func = function()
				local plain = fakePlayer()
				local lines, realSay = {}, nil
				NP.Humans = function() return {plain} end
				NP.ChatSend = function(targets, text) for _ in ipairs(targets) do lines[#lines + 1] = text end end
				local realMsgN = MsgN
				MsgN = function() end
				setCvar("navmeshng_navboot_progress", 1)

				local function chatOf(o, finish)
					NB.ranFor = nil
					lines = {}
					local W = fakeWorld(o)
					-- the real end message, the fake everything else
					W.announce = function(info) W.log[#W.log + 1] = "announce" NB.Announce(info) end
					NB.Run(W)
					if not o.shipped then expect(#lines).to.equal(0) end -- not one line at the start (a mesh that is installed ends inside Run)
					if finish then finish(W) end
					local n = #lines
					NB.ranFor = nil

					return n, lines[1]
				end

				local n, text = chatOf({}, function(W) expect(#lines).to.equal(0) W.done({areas = 7, seconds = 2}) end)
				expect(n).to.equal(1)
				expect(text).to.contain("(7 areas)")
				expect(text).to.contain("faster")

				n, text = chatOf({cvars = {navmeshng_navboot = 1, navmeshng_navboot_save = 0}}, function(W) W.done({areas = 7, seconds = 2}) end)
				expect(n).to.equal(1)
				expect(text).to.contain("It was not saved.")

				n, text = chatOf({saveFails = true}, function(W) W.done({areas = 7, seconds = 2}) end)
				expect(n).to.equal(1)
				expect(text).to.contain("failed")

				n, text = chatOf({}, function(W) W.done(nil, "the map is too big") end)
				expect(n).to.equal(1)
				expect(text).to.contain("could not be built: the map is too big")

				local shipped = {vouched = true, areas = 50, sha = "ab" .. string.rep("0", 62), entry = {areas = 50}}
				n, text = chatOf({shipped = shipped, verdict = {verdict = "foreign", action = "regenerate", reason = "not ours"}, liveAreas = 80})
				expect(n).to.equal(1)
				expect(text).to.contain("(50 areas)")

				-- a mesh we trust: nothing to say
				n = chatOf({verdict = {verdict = "ours_shipped", action = "keep", reason = "ours"}})
				expect(n).to.equal(0)

				-- the console lines of the REAL world are console lines: the world's say never reaches the chat
				local W = NB.RealWorld()
				lines = {}
				W.say("a line")
				expect(#lines).to.equal(0)

				MsgN = realMsgN
				NP.ChatSend, NP.Humans = real.ChatSend, real.Humans
			end
		},
		{
			name = "THE PROGRESS MESSAGES of a whole run are bounded: a message only when the phase, the percent or the state changed (at most about one per percent and per phase), 4 a second at most, never the same twice in a row",
			func = function()
				local sent = {}
				NP.Humans = function() return {fakePlayer()} end
				NP.NetSend = function(m, targets) sent[#sent + 1] = {phase = m.phase, pct = m.pct, state = m.state, eta = m.eta, text = m.text} end
				local job = {progress = NPG.New(), sendAt = 0, everyone = true}
				local now = 0

				-- the generator calls the tick thousands of times: 20 000 updates in all the phases, the rate gate OPEN each time (the clock is the test's, not the real one)
				for _, ph in ipairs({"sampling", "rectangles", "links", "keep", "areas", "hiding"}) do
					for i = 1, 3000 do
						now = now + 0.01
						job.progress:Update(ph, i, 3000, now)
						job.sendAt = 0
						NP.SendProgress(job, false)
					end
				end

				job.progress:Finish(true, "")
				NP.SendProgress(job, true)
				expect(#sent <= 101 + 6 + 2).to.beTrue() -- one per percent at the most, plus a phase that starts on the same percent, plus the start and the end
				expect(#sent > 20).to.beTrue()
				expect(sent[#sent].state).to.equal(1)
				expect(sent[#sent].pct).to.equal(100)

				for i = 2, #sent do
					local a, b = sent[i - 1], sent[i]
					expect(a.phase == b.phase and a.pct == b.pct and a.state == b.state).to.beFalse() -- never the same message twice
				end

				-- what the bar needs and nothing else: a phase, a percent, a state
				for _, m in ipairs(sent) do
					expect(m.eta).to.equal(nil)
					expect(m.text).to.equal(nil)
				end

				-- the rate gate: a burst of updates inside one interval sends one message
				sent = {}
				local job2 = {progress = NPG.New(), sendAt = 0, everyone = true}
				for i = 1, 200 do
					job2.progress:Update("sampling", i, 200, i)
					NP.SendProgress(job2, false)
				end
				expect(#sent <= 2).to.beTrue()
				expect(NPG.SEND_INTERVAL >= 0.25).to.beTrue()

				-- a player who joins during the run gets the current state once, even when it is the last one sent
				sent = {}
				NP.RunningJob = function() return job2 end
				expect(NP.SendProgressTo(fakePlayer())).to.beTrue()
				expect(#sent).to.equal(1)
				NP.RunningJob = real.RunningJob

				NP.NetSend, NP.Humans = real.NetSend, real.Humans
			end
		},
		{
			name = "Allowed: the console and rcon always, the host of a listen server, never a superadmin or an admin of the game when the server-only rule is on; rule off = the command's own gate decides",
			func = function()
				local super, admin, plain, host = fakePlayer({super = true}), fakePlayer({admin = true}), fakePlayer(), fakePlayer({host = true})

				expect((NB.Allowed(NULL, true))).to.beTrue() -- rcon and the server console arrive with no player
				expect((NB.Allowed(nil, true))).to.beTrue()
				expect((NB.Allowed(host, true))).to.beTrue()
				expect((NB.Allowed(super, true))).to.beFalse()
				expect((NB.Allowed(admin, true))).to.beFalse()
				expect((NB.Allowed(plain, true))).to.beFalse()

				for _, p in ipairs({super, admin, plain, host}) do
					expect((NB.Allowed(p, false))).to.beTrue()
				end
			end
		},
		{
			name = "Wrap: a command wrapped with the rule on refuses a player (even a superadmin), tells him, and runs for the console; with the rule off it runs for everybody; wrapping twice wraps once",
			func = function()
				local calls = {}
				concommand.Add("navmeshng_navboot_probe", function(ply, cmd, args) calls[#calls + 1] = {ply = ply, args = args} end)
				NB.Wrap("navmeshng_navboot_probe")
				NB.Wrap("navmeshng_navboot_probe")
				local fn = concommand.GetTable()["navmeshng_navboot_probe"]
				expect(isfunction(fn)).to.beTrue()

				local super, host = fakePlayer({super = true}), fakePlayer({host = true})

				setCvar("navmeshng_navboot_server_only", 1)
				fn(super, "navmeshng_navboot_probe", {"a"}, "a")
				expect(#calls).to.equal(0)
				expect(super.said or "").toNot.equal("")
				fn(NULL, "navmeshng_navboot_probe", {"b"}, "b")
				expect(#calls).to.equal(1)
				fn(host, "navmeshng_navboot_probe", {"c"}, "c")
				expect(#calls).to.equal(2)

				setCvar("navmeshng_navboot_server_only", 0)
				fn(super, "navmeshng_navboot_probe", {"d"}, "d")
				expect(#calls).to.equal(3)
				expect(calls[3].args[1]).to.equal("d")

				concommand.Remove("navmeshng_navboot_probe")
			end
		},
		{
			name = "every console command a nav file registers is in NB.COMMANDS and wrapped (the server-only rule reaches all of them); the window and the settings channel do not exist on this branch",
			func = function()
				local registered = {}
				local lists = NavMeshNG.LISTS

				local function scan(path)
					local text = file.Read(path, "LUA") or file.Read("lua/" .. path, "MOD") or ""

					for name in string.gmatch(text, 'concommand%.Add%("([%w_]+)"') do registered[name] = path end
				end

				for _, entry in ipairs(lists.server) do
					if NavMeshNG.FILES[entry] then scan("navmeshng/navgen/" .. NavMeshNG.FILES[entry]) else scan(entry) end
				end

				for _, entry in ipairs(lists.client) do scan(entry) end

				local listed = {}
				for _, n in ipairs(NB.COMMANDS) do listed[n] = true end

				local missing = {}
				for name, path in pairs(registered) do
					if not listed[name] and not string.find(path, "/cl_") then missing[#missing + 1] = name .. " (" .. path .. ")" end
				end

				table.sort(missing)
				expect(table.concat(missing, ", ")).to.equal("")

				NB.WrapAll()
				for _, n in ipairs(NB.COMMANDS) do
					local fn = concommand.GetTable()[string.lower(n)]

					if fn then expect(NB.IsWrapped(fn)).to.beTrue() end
				end

				-- there is no window and no settings channel on this branch: no client can reach a command through a net message
				expect(NavMeshNG.Menu).to.equal(nil)
				expect(NavMeshNG.NavGui).to.equal(nil)
			end
		},
		{
			name = "Schedule: the boot check is armed by one timer (no permanent hook), and the map's one run is not used up by arming it",
			func = function()
				NB.ranFor = nil
				NB.Schedule()
				expect(timer.Exists("navmeshng_navboot_start")).to.beTrue()
				timer.Remove("navmeshng_navboot_start")
				expect(NB.ranFor).to.equal(nil)
				expect(NB.DELAY >= 12).to.beTrue() -- after the repair (8 s) and the sliver pass (11 s) that start at the map's load
			end
		}
	}
})
