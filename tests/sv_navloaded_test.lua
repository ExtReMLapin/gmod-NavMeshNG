-- A MESH THAT WAS LOADED, NOT MADE (server, GLuaTest): when it gets its passes, the file it was read from, "is the mesh being made?", and a stop before the generation has begun.
-- The engine, the timers and the generator are made up: nothing is generated, loaded or written, no pass runs over the live mesh.
--   NavMeshNG.OnMeshLoaded(id, delay, fn)   NavMeshNG.MeshBusy()   NavSave.LoadedNav(W) -> bytes | nil

local NB, NP, NSV, NR, NSL, NC
local CHECK, REPAIR, SLIVER = "NavMeshNG navcheck start", "NavMeshNG navrepair start", "NavMeshNG navsliver start"
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

-- the starts that are armed, instead of timers: armed[name] = {delay, fn}, one a name as in the game; fire(name) runs one
local function timers()
	local armed = {}
	stub(NavMeshNG, "SafeTimer", function(name, delay, _, fn) armed[name] = {delay = delay, fn = fn} end)
	local remove = timer.Remove
	stub(timer, "Remove", function(name) armed[name] = nil remove(name) end)

	return armed, function(name)
		local t = armed[name]
		armed[name] = nil
		t.fn()
	end
end

local function quiet(cvars)
	local real = NavMeshNG.Cvar
	stub(NavMeshNG, "Cvar", function(name) if cvars[name] ~= nil then return cvars[name] end return real(name) end)
end

-- the map's start with a mesh to be made again, held while the marks of the old one are read. read() ends the reading; log = what was started and told
local function reading()
	local log, held = {}, nil
	stub(NP, "givenUp", nil)
	stub(NP, "Start", function(_, done) log[#log + 1] = "start" done(nil, "cancelled") return true end)
	stub(NavMeshNG, "EmitReady", function(source) log[#log + 1] = "ready " .. source end)
	NB.ranFor = nil

	local W = NB.RealWorld()
	W.map = function() return "fake_navloaded" end
	W.cvar = function() return 1 end
	W.busy = function() return false end
	W.liveAreas = function() return 5 end
	W.say = function() end
	W.verify = function() return {verdict = "foreign", action = "regenerate", reason = "test"} end
	W.announce = function(info) log[#log + 1] = info.ok and "ok" or info.why end
	W.stairs = function(done) held = done end
	NB.Run(W)
	expect(NB.Working()).to.beTrue()

	return log, function() held(true) end
end

local function run(line)
	local args = string.Explode(" ", line)
	local name = table.remove(args, 1)
	concommand.Run(NULL, name, args, table.concat(args, " "))
end

return {
	groupName = "a loaded mesh: its passes, its file, a stop before the start (server)",
	beforeEach = function()
		NB, NP, NSV, NR, NSL, NC = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSave, NavMeshNG.NavRepair, NavMeshNG.NavSliver, NavMeshNG.NavCheck
		local ranFor, last, auto = NB.ranFor, NB.last, GetConVar("navmeshng_navboot"):GetString()
		undo = {function()
			NB.ranFor, NB.last = ranFor, last
			GetConVar("navmeshng_navboot"):SetString(auto)
		end}
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}

		for _, name in ipairs({CHECK, REPAIR, SLIVER}) do timer.Remove(name) end

		hook.Remove("NavMeshNG_MeshReady", "navmeshng_test_loaded")
		NavMeshNG.NavPanel.Publish()
	end,
	cases = {
		{
			name = "a mesh read from a file gets the check, the repair, then the narrow places, each time one is ready (navmesh.Load, a generation that failed or was stopped); one that was made or restored gets none, and those planned for the mesh before it are dropped",
			func = function()
				local armed = timers()

				local function planned()
					return (armed[CHECK] and armed[CHECK].delay or "-") .. " " .. (armed[REPAIR] and armed[REPAIR].delay or "-") .. " " .. (armed[SLIVER] and armed[SLIVER].delay or "-")
				end

				local all = NC.DELAY .. " " .. NR.DELAY .. " " .. NSL.DELAY
				expect(NC.DELAY < NR.DELAY and NR.DELAY < NSL.DELAY).to.beTrue()

				for _, c in ipairs({{"loaded", all}, {"generated", "- - -"}, {"cache", all}, {"restored", "- - -"}, {"loaded", all}}) do
					NavMeshNG.EmitReady(c[1], c[1] ~= "loaded", 5)
					expect(c[1] .. " " .. planned()).to.equal(c[1] .. " " .. c[2])
				end

				armed[CHECK], armed[REPAIR], armed[SLIVER] = nil, nil, nil
				NB.ranFor = nil
				NB.Run({map = function() return "fake_navloaded" end, cvar = function() return 1 end, busy = function() return false end, liveAreas = function() return 5 end, say = function() end, announce = function() end,
					verify = function() return {verdict = "foreign", action = "regenerate", reason = "test"} end, generate = function(done) done(nil, "too big") end})
				expect(planned()).to.equal(all)
			end
		},
		{
			name = "the narrow places wait for the repair, 2 s at a time, not for ever; a mesh that comes meanwhile starts them from the beginning",
			func = function()
				local armed, fire = timers()
				local asked, why = 0, "the repair runs"
				stub(NSL, "LoadPass", function() asked = asked + 1 return why == nil, why end)
				NavMeshNG.EmitReady("loaded", false, 5)
				fire(SLIVER)
				expect(armed[SLIVER].delay).to.equal(2)

				NavMeshNG.EmitReady("loaded", false, 5)
				expect(armed[SLIVER].delay).to.equal(NSL.DELAY)
				asked = 0
				while armed[SLIVER] and asked < 100 do fire(SLIVER) end
				expect(asked).to.equal(21)

				asked, why = 0, "baked" -- a mesh of ours: nothing to wait for
				NavMeshNG.EmitReady("loaded", true, 5)
				fire(SLIVER)
				expect(asked).to.equal(1)
				expect(armed[SLIVER]).to.beNil()
			end
		},
		{
			name = "the same mesh ready again (a generation given up) is not checked twice; another one is, and the check of the areas that are gone ends",
			func = function()
				local armed, fire = timers()
				local list = {}
				for i = 1, 5 do list[i] = {IsValid = function() return true end} end
				quiet({navmeshng_nav_check = 1})
				stub(NC.State, "Areas", function() return list end)
				stub(NC.State, "Probe", function() return {off = 0} end)
				stub(navmesh, "GetNavAreaCount", function() return 5 end)
				stub(NP, "Busy", function() return false end)
				NC.Reset()
				undo[#undo + 1] = NC.Reset

				NavMeshNG.EmitReady("loaded", false, 5)
				fire(CHECK)
				expect(armed["NavMeshNG navcheck"]).to.exist()
				fire("NavMeshNG navcheck")
				expect(NC.Result().areas).to.equal(5)
				NavMeshNG.EmitReady("loaded", false, 5)
				fire(CHECK)
				expect(armed["NavMeshNG navcheck"]).to.beNil()

				NavMeshNG.Bridge.RunListeners("test")
				expect(NC.Result()).to.beNil()
				NavMeshNG.EmitReady("loaded", false, 5)
				fire(CHECK)
				expect(armed["NavMeshNG navcheck"]).to.exist()
				NavMeshNG.Bridge.RunListeners("test")
				expect(armed["NavMeshNG navcheck"]).to.beNil()
			end
		},
		{
			name = "BUG: \"stop\" and the box \"auto\" while the marks of the old mesh are read, before the generation has begun: it never starts, no other addon starts one, the end is told once and the mesh that is there is ready",
			func = function()
				for _, line in ipairs({"navmeshng_generate_now stop", "navmeshng_set auto 0"}) do
					local log, read = reading()
					run(line)
					read()
					expect(line .. ": " .. table.concat(log, ", ")).to.equal(line .. ": cancelled, ready loaded")
					expect(NB.Working()).to.beFalse()
					expect(isstring(NP.GivenUp())).to.beTrue()
					expect((NP.Cancel(true))).to.beFalse()
				end

				-- not stopped: it starts. A person who changes their mind before the end of the reading gets it too
				local log, read = reading()
				read()
				expect(table.concat(log, ", ")).to.equal("start, cancelled, ready loaded")
				NP.givenUp = nil
				log, read = reading()
				run("navmeshng_generate_now stop")
				run("navmeshng_generate_now")
				read()
				expect(table.concat(log, ", ")).to.equal("start, cancelled, ready loaded")
			end
		},
		{
			name = "BUG: navmeshng_nav_prepare generate, typed while the map's start reads the marks of the old mesh (or waits to save the new one), is told to wait: else its generation takes the place of that one, which is announced as failed",
			func = function()
				local log, read = reading()
				stub(NP, "Facts", function() return {map = "x", hasNavFile = true, navState = "ok", hasAin = false, areas = 5} end)
				stub(NP, "AreaCount", function() return 5 end)
				stub(NP, "Busy", function() return false end)
				expect(NP.RunCommand(nil, {"generate", "replace"})).to.equal("busy")
				read()
				expect(table.concat(log, ", ")).to.equal("start, cancelled, ready loaded")
				expect(NP.RunCommand(nil, {"generate", "replace"})).to.equal("started")
			end
		},
		{
			name = "a generation by hand with the automatic one off (navmeshng_navboot 0) writes no two-area file on its way: a server stopped then would keep it for ever; with it on, the original is copied first",
			func = function()
				local fits, kept = nil, 0
				stub(NP, "StartFineThenCoarse", function(cell, opts) fits = opts(cell).fitGrid end)
				stub(NB, "KeepOriginal", function() kept = kept + 1 return true end)

				for _, c in ipairs({{0, false, 0}, {1, true, 1}}) do
					quiet({navmeshng_navboot = c[1]})
					NB.RealWorld().generate(function() end, true, true)
					expect((fits and fits()) == true).to.equal(c[2])
					expect(kept).to.equal(c[3])
				end

				NB.RealWorld().generate(function() end, false, true)
				expect(fits).to.beNil()
			end
		},
		{
			name = "the file the engine loaded: the one of the game folder, else the one of an addon (a .gma); the marks are put back from it at the map's start and at navmesh.Load",
			func = function()
				local disk = {MOD = "game folder", GAME = "game folder"}
				local W = {map = function() return "x" end, exists = function(p, id) return p == "maps/x.nav" and disk[id] ~= nil end, read = function(_, id) return disk[id] end}
				expect(NSV.LoadedNav(W)).to.equal("game folder")
				disk = {GAME = "addon"}
				expect(NSV.LoadedNav(W)).to.equal("addon")
				-- BUG (zs_backrooms): the map has one packed in it, an addon brings a better one, which the engine loads; "GAME" gives that of the map
				disk = {thirdparty = "addon", BSP = "map", GAME = "map"}
				expect(NSV.LoadedNav(W)).to.equal("addon")
				disk = {BSP = "map", GAME = "map"}
				expect(NSV.LoadedNav(W)).to.equal("map")
				disk = {}
				expect(NSV.LoadedNav(W)).to.beNil()

				local put, tick = {}, nil
				stub(NSV, "LoadedNav", function() return "addon" end)
				stub(NB, "PutStairs", function(data) put[#put + 1] = tostring(data) return 0 end)
				stub(NavMeshNG, "SafeTimer", function(name, _, _, fn) if name == "navmeshng_navboot_stairs" then tick = fn end end)
				NB.RealWorld().stairs()
				tick()
				quiet({navmeshng_detour = 1})
				stub(NavMeshNG.Detour.Original, "Load", function() end)
				stub(navmesh, "GetNavAreaCount", function() return 5 end)
				navmesh.Load()
				expect(table.concat(put, ", ")).to.equal("addon, addon")
			end
		},
		{
			name = "\"is the mesh being made?\" has one answer, a generation or the boot flow at work, for all who ask: the passes, the live marks, the detours, the drawing, the rooms",
			func = function()
				local busy, working
				stub(NP, "Busy", function() return busy end)
				stub(NB, "Working", function() return working end)
				stub(NavMeshNG.Detour.Original, "IsGenerating", function() return false end)
				stub(NavMeshNG.RoomsServer, "Areas", function() return 5 end)
				stub(NavMeshNG.RoomsServer, "Start", function() return true end)
				stub(NC.State, "Areas", function() return {} end)
				stub(navmesh, "GetNavAreaCount", function() return 5 end)
				stub(NavMeshNG, "SafeTimer", function() end)
				quiet({navmeshng_nav_check = 1, navmeshng_rooms = 1, navmeshng_detour = 1})
				undo[#undo + 1] = NC.Reset

				for _, c in ipairs({{false, false}, {true, false}, {false, true}, {true, true}}) do
					busy, working = c[1], c[2]
					NC.Reset()
					local want = busy or working
					local got = {NavMeshNG.MeshBusy(), NR.State.Busy(), NSL.State.Busy(), NavMeshNG.Live.State("x").Busy(), navmesh.IsGenerating(), not NC.Start(), not NavMeshNG.Rooms.Rebuild()}
					for i = 1, 7 do expect(i .. " " .. tostring(got[i])).to.equal(i .. " " .. tostring(want)) end
				end
			end
		},
	}
}
