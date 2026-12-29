-- THE TOP OF THE Q MENU PANEL, SERVER (sv_navpanel.lua, sh_navpanel.lua): the settings, the state of the mesh, generate now. GLuaTest format, server realm. Nothing is generated and the live mesh is only counted:
-- the starts of a generation and its cancel are replaced, the convars are put back.

local PN, NB, NP
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function cmd(line)
	local args = string.Explode(" ", line)
	local name = table.remove(args, 1)
	concommand.Run(NULL, name, args, table.concat(args, " "))
end

-- a generation of the map's start (or, with byHand, of the button) that does not end by itself. Returns the function that ends it.
local function running(byHand, areas)
	local finish
	local W = {map = function() return "fake_navpanel" end, cvar = function() return 1 end, busy = function() return false end, say = function() end, liveAreas = function() return areas or 0 end,
		verify = function() return {verdict = "none", action = "regenerate", reason = "test"} end, announce = function() end,
		generate = function(done) finish = done end}
	NB.ranFor = nil

	if byHand then NB.Rebuild(W) else NB.Run(W) end

	return function() finish(nil, "cancelled") end
end

-- a real job of the generator, on no seed: started by the map's start and never resumed (all is done in one frame), so nothing is built. The starts that follow are only counted: the function
-- returned gives their number. `again` is what another addon does when it hears that the generation has ended (NavMeshNG_GenerationFinished).
local function realJob(again)
	local starts, start = 0, NP.Start
	stub(NP, "attempted", nil)
	stub(NP, "lastFail", NP.lastFail)
	stub(NP, "givenUp", nil)
	stub(NP, "StartFineThenCoarse", function(_, _, done) starts = starts + 1 done(nil, "made up") return true end)
	hook.Add("NavMeshNG_GenerationFinished", "navmeshng_test_panel", function() again() end)
	undo[#undo + 1] = function()
		hook.Remove("NavMeshNG_GenerationFinished", "navmeshng_test_panel")

		if NP.Busy() then NP.Cancel() end
	end

	NB.ranFor = nil
	NB.Run({map = function() return "fake_navpanel" end, cvar = function() return 1 end, busy = function() return false end, say = function() end, liveAreas = function() return navmesh.GetNavAreaCount() end,
		verify = function() return {verdict = "none", action = "regenerate", reason = "test"} end, announce = function() end,
		generate = function(done) start({cell = 26, spec = {seeds = {}}}, done) end})
	expect(NP.Busy()).to.beTrue()

	return function() return starts end
end

return {
	groupName = "NavMeshNG panel: settings, status, generate now (server)",
	beforeEach = function()
		PN, NB, NP = NavMeshNG.NavPanel, NavMeshNG.NavBoot, NavMeshNG.NavPrep
		local ranFor, last, values = NB.ranFor, NB.last, {}

		for _, s in ipairs(PN.SETTINGS) do values[s.convar] = GetConVar(s.convar):GetString() end

		undo = {function()
			NB.ranFor, NB.last = ranFor, last

			for name, v in pairs(values) do GetConVar(name):SetString(v) end
		end}
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		PN.Publish()
	end,
	cases = {
		{
			name = "each setting is a convar of the addon, 1 by default, with a label; navmeshng_set changes it and the clients are told, also when the convar is changed directly",
			func = function()
				expect(PN.SETTINGS[1].key).to.equal("auto") -- the first of the panel (owner)

				for _, s in ipairs(PN.SETTINGS) do
					local cv = GetConVar(s.convar)
					expect(cv:GetDefault()).to.equal("1")
					expect(#s.label > 10).to.beTrue()

					for _, v in ipairs({0, 1, 0}) do
						cmd("navmeshng_set " .. s.key .. " " .. v)
						expect(cv:GetInt()).to.equal(v)
						expect(PN.Get(s.key)).to.equal(v == 1)
					end
				end
			end
		},
		{
			name = "the box \"fast\" chooses who answers the generator: on = the map file, off = the engine's raycasts, from the next generation on",
			func = function()
				local NG, NS = NavMeshNG.Require("NavGen"), NavMeshNG.Require("NavSolid")
				local read = 0
				stub(NS, "Map", function() read = read + 1 return nil, NS.NO_FILTER end) -- the map is not read here: only whether it is asked for
				expect(PN.BY_KEY.fast).to.exist()

				cmd("navmeshng_set fast 0")
				expect(NG.World({}).provider).to.equal("trace")
				expect(read).to.equal(0)
				cmd("navmeshng_set fast 1")
				NG.World({})
				expect(read).to.equal(1)
			end
		},
		{
			name = "navmeshng_set with anything else changes nothing",
			func = function()
				cmd("navmeshng_set auto 1")
				local set = 0
				stub(PN, "Set", function() set = set + 1 end)

				for _, line in ipairs({"navmeshng_set", "navmeshng_set auto", "navmeshng_set auto 2", "navmeshng_set auto off", "navmeshng_set sv_cheats 1", "navmeshng_set navmeshng_navboot 0"}) do cmd(line) end

				expect(set).to.equal(0)
				expect(PN.Get("auto")).to.beTrue()
			end
		},
		{
			name = "auto 0 stops the generation of the map's start; not one that a super admin asked for, and another setting stops nothing",
			func = function()
				local cancelled = 0
				stub(NP, "Cancel", function() cancelled = cancelled + 1 return true end)

				local finish = running(false)
				expect(NB.Working()).to.beTrue()
				cmd("navmeshng_set rooms 0")
				expect(cancelled).to.equal(0)
				cmd("navmeshng_set auto 0")
				expect(cancelled).to.equal(1)
				finish()
				expect(NB.Working()).to.beFalse()

				finish = running(true)
				cmd("navmeshng_set auto 0")
				expect(cancelled).to.equal(1)
				finish()
				cmd("navmeshng_set auto 0")
				expect(cancelled).to.equal(1)
			end
		},
		{
			name = "generate now starts the generation of NB.Rebuild, stop gives it up; a refusal says why",
			func = function()
				local calls = {}
				stub(NB, "Rebuild", function() calls[#calls + 1] = "rebuild" return true end)
				stub(NP, "Cancel", function() calls[#calls + 1] = "cancel" return false, "too late" end)
				cmd("navmeshng_generate_now")
				cmd("navmeshng_generate_now stop")
				expect(table.concat(calls, " ")).to.equal("rebuild cancel")
				local ok, why = PN.Generate(true)
				expect(ok).to.beFalse()
				expect(why).to.equal("too late")
			end
		},
		{
			name = "BUG: a generation that a super admin stops is not started again by another addon (NP.StartFallback, navmesh.BeginGeneration), not even in the frame of the stop; generate now starts one, and the others may again",
			func = function()
				local function others()
					NP.StartFallback()
					navmesh.BeginGeneration()
				end

				local starts = realJob(others)
				cmd("navmeshng_generate_now stop")
				expect(NP.Busy()).to.beFalse()
				expect(starts()).to.equal(0)
				others()
				expect(starts()).to.equal(0)
				expect(NB.Working()).to.beFalse()

				cmd("navmeshng_generate_now")
				expect(starts()).to.equal(1)
				NP.StartFallback()
				expect(starts()).to.equal(2)
			end
		},
		{
			name = "BUG: the box \"auto\" that stops the generation of the map's start holds too; navmeshng_nav_prepare generate, typed by a person, starts one and ends that",
			func = function()
				local typed = 0
				local starts = realJob(function() NP.StartFallback() end)
				cmd("navmeshng_set auto 0")
				expect(NP.Busy()).to.beFalse()
				NP.StartFallback()
				expect(starts()).to.equal(0)

				stub(NP, "Facts", function() return {map = "gm_x", hasNavFile = true, navState = "ok", hasAin = false, areas = 50} end)
				stub(NP, "Start", function() typed = typed + 1 return true end)
				NP.RunCommand(nil, {}) -- the report asks for no mesh
				NP.StartFallback()
				expect(starts()).to.equal(0)
				NP.RunCommand(nil, {"generate", "replace"})
				expect(typed).to.equal(1)
				NP.StartFallback()
				expect(starts()).to.equal(1)
			end
		},
		{
			name = "only the stop of a person holds: not a stop that came too late, not one by a script",
			func = function()
				local starts = realJob(function() end)
				NP.CurrentJob().phase = "areas"
				cmd("navmeshng_generate_now stop")
				expect(NP.Busy()).to.beTrue()
				NP.CurrentJob().phase = "links"
				expect(NP.Cancel()).to.beTrue()
				NP.StartFallback()
				expect(starts()).to.equal(1)
			end
		},
		{
			name = "the state of the mesh: none, busy, ours, old, other; the clients are told at the end of a generation, also of one that failed on a map with no mesh",
			func = function()
				local count, ready, source, gen = 0, nil, "generator", NP.GEN_VERSION
				stub(navmesh, "GetNavAreaCount", function() return count end)
				stub(NavMeshNG, "ReadyInfo", function() return ready end)
				stub(NP, "MeshOrigin", function() return source, gen end)
				local function state() return table.concat({PN.State()}, " ") end

				expect(state()).to.equal("none 0")
				count = 7
				ready = {ours = false}
				expect(state()).to.equal("other 7")
				ready = {ours = true}
				expect(state()).to.equal("ours 7")
				gen = NP.GEN_VERSION - 1 -- still kept at the map's start, but "Generate now" would make a better one
				expect(state()).to.equal("old 7")
				gen = NP.GEN_OLDEST - 1
				expect(state()).to.equal("old 7")
				gen = nil
				expect(state()).to.equal("old 7")

				count = 0
				local finish = running(false)
				PN.Publish()
				expect((PN.Status())).to.equal("busy")
				finish()
				expect((PN.Status())).to.equal("none")
			end
		},
		{
			name = "a generation that is given up: the mesh that is still there is announced as what it is, ours or not",
			func = function()
				local origin, told = "generator", {}
				stub(NP, "MeshOrigin", function() return origin, NP.GEN_VERSION end)
				stub(NavMeshNG, "EmitReady", function(source, ours) told[#told + 1] = source .. " " .. tostring(ours) end)
				stub(navmesh, "GetNavAreaCount", function() return 5 end)
				local finish = running(true, 5)
				finish()
				origin = "engine"
				finish = running(true, 5)
				finish()
				expect(table.concat(told, ", ")).to.equal("loaded true, loaded false")
			end
		},
		{
			name = "the card: red without a mesh of ours, orange out of date, green up to date, blue at work, grey when nothing is known; its words",
			func = function()
				local function hue(code)
					local h = ColorToHSV(PN.Look(code, 3).color)

					return h < 15 and "red" or h < 45 and "orange" or h < 160 and h > 90 and "green" or h < 240 and h > 190 and "blue" or h
				end

				expect(hue("none")).to.equal("red")
				expect(hue("other")).to.equal("red")
				expect(hue("old")).to.equal("orange")
				expect(hue("ours")).to.equal("green")
				expect(hue("busy")).to.equal("blue")
				expect(PN.Look("none", 0).title).to.equal("No navmesh")
				expect(PN.Look("ours", 1390).title).to.equal("Up to date")
				expect(PN.Look("ours", 1390).text).to.contain("1,390 areas")
				expect(PN.Look("ours", 1).text).to.contain("1 area.")
				expect(PN.Look("old", 3).title).to.equal("Out of date")
				expect(PN.Look("old", 3).text).to.contain("older version of NavMeshNG")
				expect(PN.Look("old", 3).text).to.contain("Generate it again")
				expect(PN.Look("other", 3).text).to.contain("does not come from NavMeshNG")
				expect(PN.Look("busy", 0).title).to.contain("in progress")
				expect(PN.Look("", 0).title).to.contain("Waiting")
			end
		},
	}
}
