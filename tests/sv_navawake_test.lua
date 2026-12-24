-- The work spread over frames. It must not depend on Think hooks (hook.Call stops at the first hook of any addon that returns a value), and a dedicated server with
-- no player hibernates: while the addon works, sv_hibernate_think is 1, then it goes back to 0. The convar is faked: a value set is read back at the next tick only,
-- as RunConsoleCommand does it. GLuaTest format, server realm, one frame.

local A, world, was

local function fake(opt)
	world = {hib = opt.hib or 0, dedicated = opt.dedicated ~= false, tick = 1, sets = {}, pending = nil}

	return {
		dedicated = function() return world.dedicated end,
		get = function() return world.hib end,
		set = function(v) world.sets[#world.sets + 1] = v end,
		tick = function() return world.tick end,
		later = function(_, fn) world.pending = fn end,
		cancel = function() world.pending = nil end
	}
end

-- an Awake of its own world with nothing held; the real one is put back by restore()
local function awake(opt)
	A = NavMeshNG.Awake
	was = was or {World = A.World, holds = A.holds, changed = A.changed, restoredAt = A.restoredAt}
	A.World, A.holds, A.changed, A.restoredAt = fake(opt or {}), {}, false, nil

	return A
end

local function setKeepAwake(v)
	for _, c in ipairs(cvars.GetConVarCallbacks("navmeshng_navprep_keep_awake") or {}) do
		if c[2] == "navmeshng_cache" then return c[1]("navmeshng_navprep_keep_awake", "", tostring(v)) end
	end

	error("no cache callback on navmeshng_navprep_keep_awake")
end

local function restore()
	if was then
		for k, v in pairs(was) do A[k] = v end

		A.changed, A.restoredAt, was = was.changed, was.restoredAt, nil
	end

	if GetConVar("navmeshng_navprep_keep_awake") then setKeepAwake(GetConVar("navmeshng_navprep_keep_awake"):GetString()) end
end

local function sets() return table.concat(world.sets, " ") end

return {
	groupName = "NavMeshNG awake",
	afterEach = restore,
	cases = {
		{
			name = "an empty dedicated server is kept awake while something holds it, and put back to sleep after",
			func = function()
				awake()
				A.Hold("job")
				expect(sets()).to.equal("1")
				A.Release("job")
				expect(sets()).to.equal("1") -- not at once: the next job may start in the same tick
				world.pending()
				expect(sets()).to.equal("1 0")
			end
		},
		{
			name = "nothing is changed on a listen server, when the admin set sv_hibernate_think 1, or with navmeshng_navprep_keep_awake 0",
			func = function()
				for _, opt in ipairs({{dedicated = false}, {hib = 1}, {off = true}}) do
					awake(opt)

					if opt.off then setKeepAwake(0) end

					A.Hold("job")
					A.Release("job")

					if world.pending then world.pending() end

					A.Restore()
					expect(sets()).to.equal("")
				end
			end
		},
		{
			name = "the server sleeps again only when the last holder is gone, and a hold during the delay keeps it awake",
			func = function()
				awake()
				A.Hold("a")
				A.Hold("b")
				A.Release("a")
				expect(world.pending).to.equal(nil)
				A.Release("never held")
				expect(world.pending).to.equal(nil)
				A.Release("b")
				expect(world.pending).to.exist()
				world.hib = 1
				A.Hold("c")
				expect(world.pending).to.equal(nil)
				expect(sets()).to.equal("1")
			end
		},
		{
			name = "a hold in the tick of the restore does not take the value not yet applied for the admin's",
			func = function()
				awake()
				A.Hold("a")
				A.Release("a")
				world.hib = 1 -- our 1, applied
				world.pending() -- the 0 is queued: still read as 1 in this tick
				A.Hold("b")
				expect(sets()).to.equal("1 0 1")
			end
		},
		{
			name = "a map change in the middle of a job puts the value back at once",
			func = function()
				awake()
				A.Hold("a")
				local onShutDown = hook.GetTable().ShutDown.navmeshng_awake
				expect(onShutDown).to.exist()
				onShutDown()
				expect(sets()).to.equal("1 0")
			end
		},
		{
			name = "a per-frame job runs on a timer, not on a Think hook, and holds the server until it stops",
			func = function()
				awake()
				NavMeshNG.EveryTick("navmeshng_test_job", function() end)
				expect(timer.Exists("navmeshng_test_job")).to.beTrue()
				expect((hook.GetTable().Think or {}).navmeshng_test_job).to.equal(nil)
				expect(sets()).to.equal("1")
				NavMeshNG.StopTick("navmeshng_test_job")
				expect(timer.Exists("navmeshng_test_job")).to.beFalse()
				expect(world.pending).to.exist()
			end
		},
		{
			name = "a generation holds the server and runs on a timer; its end lets go",
			func = function()
				awake()
				local NP = NavMeshNG.NavPrep
				expect(NP.Busy()).to.beFalse()
				-- the mesh is announced ready at the end, which starts the in/out map: a job of its own, with its own hold, not the one looked at here
				local zonesStart = NavMeshNG.ZonesServer.Start
				NavMeshNG.ZonesServer.Start = function() end
				local roomsStart = NavMeshNG.RoomsServer.Start
				NavMeshNG.RoomsServer.Start = function() end
				expect(NP.Start({cell = 26, spec = {seeds = {}}})).to.beTrue()
				local timed, hooked, set = timer.Exists("navmeshng_navprep_run"), (hook.GetTable().Think or {}).navmeshng_navprep_run, sets()
				NP.Cancel()
				NavMeshNG.ZonesServer.Start = zonesStart
				NavMeshNG.RoomsServer.Start = roomsStart
				expect(timed).to.beTrue()
				expect(hooked).to.equal(nil)
				expect(set).to.equal("1")
				expect(timer.Exists("navmeshng_navprep_run")).to.beFalse()
				expect(world.pending).to.exist()
			end
		},
		{
			name = "after a map change the last map's 1 is still read at the map's start: the boot check asks again when it runs",
			func = function()
				awake({hib = 1})
				local NB = NavMeshNG.NavBoot
				local run, runs = NB.Run, 0
				NB.Run = function() runs = runs + 1 end
				local fn = NB.Schedule()
				world.hib = 0 -- the restore of the last map is applied now
				pcall(fn)
				NB.Run = run
				expect(runs).to.equal(1)
				expect(sets()).to.equal("1")
			end
		},
		{
			name = "no file of the addon does its work from a Think or Tick hook",
			func = function()
				local found = {}

				for _, dir in ipairs({"navmeshng/", "navmeshng/navgen/"}) do
					local files = dir == "navmeshng/" and {} or table.GetKeys(NavMeshNG.FILES)

					if dir == "navmeshng/" then
						for _, list in pairs(NavMeshNG.LISTS) do
							for _, f in ipairs(list) do
								if string.EndsWith(f, ".lua") then files[#files + 1] = string.sub(f, #dir + 1) end
							end
						end
					else
						for i, name in ipairs(files) do files[i] = NavMeshNG.FILES[name] end
					end

					for _, f in ipairs(files) do
						local src = NavMeshNG.Read(dir .. f)
						expect(src).to.exist()

						for _, pattern in ipairs({'Hook%("Think"', 'Hook%("Tick"', 'hook%.Add%("Think"', 'hook%.Add%("Tick"'}) do
							if string.find(src, pattern) then found[#found + 1] = f end
						end
					end
				end

				expect(table.concat(found, " ")).to.equal("")
			end
		}
	}
}
