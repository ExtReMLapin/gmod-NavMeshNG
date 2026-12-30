-- THE HOOKS other addons (and this one) plug into (server). GLuaTest format. Made-up worlds only: the live mesh and maps/ are not touched.
--   NavMeshNG_GenerationStarted(info)        {map, cell, replace}
--   NavMeshNG_GenerationFinished(res, why)   res = the generator's result, or nil and why
--   NavMeshNG_MeshRestored(info)             {map, areas}: a backup was rebuilt in memory
--   NavMeshNG_MeshReady(info)                {map, areas, source = "loaded" | "generated" | "cache" | "restored", ours}
--   NavMeshNG_AreasChanged(areas)            {CNavArea...}: links or marks of these areas changed while the map runs
--   NavMeshNG.ReadyInfo()                    the info of the last MeshReady, nil while the mesh is being renewed (for who subscribes late)

local ID = "navmeshng_test_navhooks"
local NAMES = {"NavMeshNG_GenerationStarted", "NavMeshNG_GenerationFinished", "NavMeshNG_MeshRestored", "NavMeshNG_MeshReady", "NavMeshNG_AreasChanged"}
local seen, saved = {}, {}
local NB, NP

local function short(name) return (string.gsub(name, "^NavMeshNG_", "")) end

local function names()
	local t = {}

	for _, e in ipairs(seen) do t[#t + 1] = e.name end

	return table.concat(t, " ")
end

local function listen()
	for _, name in ipairs(NAMES) do
		hook.Add(name, ID, function(a, b) seen[#seen + 1] = {name = short(name), a = a, b = b} end)
	end
end

local function fakeWorld(o)
	local W = {log = {}}

	function W.map() return "fakemap_navhooks" end

	function W.cvar(name)
		if name == "navmeshng_navboot" then return o.off and 0 or 1 end

		return 1
	end

	function W.busy() return false end
	function W.liveAreas() return o.liveAreas or 0 end
	function W.verify() return o.verdict or {verdict = "none", action = "regenerate", reason = "no mesh"} end
	function W.say() end
	function W.generate(done) done(o.result, o.why) end
	function W.save() seen[#seen + 1] = {name = "save"} return true, {} end
	function W.announce() end
	function W.after(_, fn) fn() end

	return W
end

local function run(o)
	NB.ranFor = nil

	return NB.Run(fakeWorld(o))
end

return ({
	groupName = "NavHooks: generation, restore and mesh-ready hooks (server)",
	beforeAll = function()
		NB, NP = NavMeshNG.NavBoot, NavMeshNG.NavPrep
	end,
	beforeEach = function()
		seen = {}
		saved = {ranFor = NB.ranFor, last = NB.last, origin = NP.MeshOrigin, generate = NP.Generate, report = NavMeshNG.ReportHookError, tick = NavMeshNG.EveryTick}
		listen()
	end,
	afterEach = function()
		for _, name in ipairs(NAMES) do hook.Remove(name, ID) hook.Remove(name, ID .. "_bad") end

		NB.ranFor, NB.last, NP.MeshOrigin, NP.Generate, NavMeshNG.ReportHookError, NavMeshNG.EveryTick = saved.ranFor, saved.last, saved.origin, saved.generate, saved.report, saved.tick
	end,
	cases = {
		{
			name = "a listener that raises never stops the caller; the error is reported",
			func = function()
				local reported
				NavMeshNG.ReportHookError = function(text) reported = text end
				hook.Add("NavMeshNG_MeshReady", ID .. "_bad", function() error("boom of a listener") end)
				NavMeshNG.EmitReady("loaded", true, 3)
				expect(reported).to.contain("boom of a listener")
				expect(NavMeshNG.ReadyInfo().areas).to.equal(3)
			end
		},
		{
			name = "what changes in the mesh while the map runs, by the water and by the dangers, is told in one list, each area once, the areas that are gone left out; nothing changed: no hook",
			func = function()
				local function area(id, valid) return {id = id, IsValid = function() return valid ~= false end, GetID = function() return id end} end
				local a, b, gone = area(1), area(2), area(3, false)

				for _, module in ipairs({"NavWater", "NavHurt"}) do
					seen = {}
					NavMeshNG[module].State.Changed({a, b, a, gone})
					expect(names()).to.equal("AreasChanged")
					expect(#seen[1].a).to.equal(2)
					expect(seen[1].a[1]).to.equal(a)
					expect(seen[1].a[2]).to.equal(b)
				end

				seen = {}
				NavMeshNG.EmitChanged({})
				NavMeshNG.EmitChanged({gone})
				expect(#seen).to.equal(0)
			end
		},
		{
			name = "a mesh of ours kept at the map's start: MeshReady, loaded, ours",
			func = function()
				run({liveAreas = 12, verdict = {verdict = "ours_saved", action = "keep", reason = "ours", ours = true}})
				expect(names()).to.equal("MeshReady")
				local i = seen[1].a
				expect(i.source).to.equal("loaded")
				expect(i.ours).to.beTrue()
				expect(i.areas).to.equal(12)
				expect(i.map).to.equal(game.GetMap())
				expect(NavMeshNG.ReadyInfo()).to.equal(i)
			end
		},
		{
			name = "boot flow off: a loaded mesh is still announced, with who made it; no mesh, no hook",
			func = function()
				NP.MeshOrigin = function() return "engine" end
				run({off = true, liveAreas = 7})
				expect(names()).to.equal("MeshReady")
				expect(seen[1].a.ours).to.beFalse()
				seen = {}
				NP.MeshOrigin = function() return "generator" end
				run({off = true, liveAreas = 7})
				expect(seen[1].a.ours).to.beTrue()
				seen = {}
				run({off = true, liveAreas = 0})
				expect(names()).to.equal("")
			end
		},
		{
			name = "boot generation: MeshReady once, after the save",
			func = function()
				run({liveAreas = 5, result = {areas = 5, seconds = 1}})
				expect(names()).to.equal("save MeshReady")
				expect(seen[2].a.source).to.equal("generated")
				expect(seen[2].a.ours).to.beTrue()
			end
		},
		{
			name = "boot generation that fails over a loaded mesh: that mesh is announced, not as ours; over no mesh: nothing",
			func = function()
				run({liveAreas = 9, why = "too big"})
				expect(names()).to.equal("MeshReady")
				expect(seen[1].a.source).to.equal("loaded")
				expect(seen[1].a.ours).to.beFalse()
				seen = {}
				run({liveAreas = 0, why = "too big"})
				expect(names()).to.equal("")
			end
		},
		{
			name = "NP.Start that fails: Started, ReadyInfo cleared, Finished with the reason, then the mesh still there is announced",
			func = function()
				NavMeshNG.EmitReady("loaded", false, 1)
				seen = {}
				NP.MeshOrigin = function() return "engine" end
				local during, tick = "unset", nil
				NavMeshNG.EveryTick = function(_, fn) tick = fn end -- the job is run here, by hand: no timer, nothing left behind
				NP.Generate = function() during = NavMeshNG.ReadyInfo() return nil, "stub refused" end
				expect((NP.Start({cell = 13, replace = true}))).to.beTrue()
				expect(names()).to.equal("GenerationStarted")
				tick()
				expect(NP.Busy()).to.beFalse()
				expect(names()).to.equal("GenerationStarted GenerationFinished MeshReady")
				expect(during).to.equal(nil)
				expect(seen[1].a.cell).to.equal(13)
				expect(seen[1].a.replace).to.beTrue()
				expect(seen[1].a.map).to.equal(game.GetMap())
				expect(seen[2].a).to.equal(nil)
				expect(seen[2].b).to.equal("stub refused")
				expect(seen[3].a.source).to.equal("loaded")
				expect(seen[3].a.ours).to.beFalse()
			end
		},
		{
			name = "every end of a generation announces the mesh that is there, so what follows the mesh needs no watch of its own: stopped, an error in it, one that its end starts again on the coarse grid",
			func = function()
				local tick
				NavMeshNG.EveryTick = function(_, fn) tick = fn end

				NP.Start({cell = 13, replace = true})
				expect((NP.Cancel())).to.beTrue()
				expect(names()).to.equal("GenerationStarted GenerationFinished MeshReady")

				seen = {}
				NP.Generate = function() error("boom of the generator") end
				NP.Start({cell = 13, replace = true})
				tick()
				expect(names()).to.equal("GenerationStarted GenerationFinished MeshReady")

				seen = {}
				local again = false
				NP.Start({cell = 13, replace = true}, function() again = NP.Start({cell = 26, replace = true}) end)
				tick()
				expect(again).to.beTrue()
				expect(names()).to.equal("GenerationStarted GenerationFinished GenerationStarted") -- the second one has its own end
				tick()
				expect(names()).to.equal("GenerationStarted GenerationFinished GenerationStarted GenerationFinished MeshReady")
			end
		},
		{
			name = "a boot flow that saves and announces inside the end of the generation: the generator adds no second MeshReady",
			func = function()
				local tick, working = nil, true
				local realWorking = NB.Working
				NB.Working = function() return working end
				NavMeshNG.EveryTick = function(_, fn) tick = fn end
				NP.Generate = function() return nil, "stub refused" end
				NP.Start({cell = 13, replace = true}, function() working = false end) -- the announce of the run ends inside onDone
				tick()
				NB.Working = realWorking
				expect(names()).to.equal("GenerationStarted GenerationFinished")
			end
		},
		{
			name = "the fallback's cache read back: MeshReady, cache, ours",
			func = function()
				local NF = NavMeshNG.Bridge.Fallback()
				local real = {load = NP.LoadCache, attempted = NP.attempted, builtFor = NF.builtFor, lastBuild = NF.lastBuild, cvar = NavMeshNG.Cvar, start = NP.Start}
				-- NavMeshNG.Cvar holds its value in a cache: the switch is read through it; NP.Start is stubbed so that a miss never builds the live mesh
				NavMeshNG.Cvar = function(name) if name == "navmeshng_nav_cache" then return 1 end return real.cvar(name) end
				NP.Start = function() return false end
				NP.LoadCache = function() return 4 end
				NP.attempted = nil
				NP.StartFallback()
				NP.LoadCache, NP.attempted, NF.builtFor, NF.lastBuild, NavMeshNG.Cvar, NP.Start = real.load, real.attempted, real.builtFor, real.lastBuild, real.cvar, real.start
				expect(names()).to.equal("MeshReady")
				expect(seen[1].a.source).to.equal("cache")
				expect(seen[1].a.ours).to.beTrue()
				expect(seen[1].a.areas).to.equal(4)
			end
		},
	}
})
