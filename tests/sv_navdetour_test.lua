-- THE DETOURS of the navmesh library (server, GLuaTest, navmeshng_detour): what other addons and gamemodes call reaches our generator. The engine's functions are stubbed
-- (D.Original): nothing is generated, loaded or reset.

local D, NP, NB
local ORIG, saved

local function calls(name)
	local n = {count = 0, args = nil}
	D.Original[name] = function(...) n.count = n.count + 1 n.args = {...} return n.ret end

	return n
end

local function setCvar(value)
	-- the addon reads the switch through NavMeshNG.Cvar, which holds its value in a cache
	NavMeshNG.Cvar = function(name) if name == "navmeshng_detour" then return value end return saved.cvar(name) end
end

return ({
	groupName = "NavDetour: the navmesh library leads to our generator (server)",
	beforeAll = function()
		D, NP, NB = NavMeshNG.Detour, NavMeshNG.NavPrep, NavMeshNG.NavBoot
	end,
	beforeEach = function()
		ORIG = table.Copy(D.Original)
		saved = {cvar = NavMeshNG.Cvar, busy = NP.Busy, working = NB.Working, rebuild = NB.Rebuild, put = NB.PutStairs, seeds = D.seeds}
		NB.PutStairs = function() return 0 end -- nothing is loaded here: the marks of maps/<map>.nav are not for the mesh in memory
		D.seeds = {}
	end,
	afterEach = function()
		for k, v in pairs(ORIG) do D.Original[k] = v end

		NavMeshNG.Cvar, NP.Busy, NB.Working, NB.Rebuild, NB.PutStairs, D.seeds = saved.cvar, saved.busy, saved.working, saved.rebuild, saved.put, saved.seeds
		hook.Remove("NavMeshNG_MeshReady", "navmeshng_test_detour")
	end,
	cases = {
		{
			name = "the library's functions are the detours, and the switch ships on",
			func = function()
				for _, name in ipairs({"BeginGeneration", "IsGenerating", "AddWalkableSeed", "ClearWalkableSeeds", "Load", "Reset", "IsLoaded"}) do
					expect(navmesh[name]).to.equal(D[name])
					expect(isfunction(ORIG[name])).to.beTrue()
					expect(ORIG[name]).toNot.equal(D[name])
				end

				expect(GetConVar("navmeshng_detour"):GetDefault()).to.equal("1")
			end
		},
		{
			name = "IsUnderwater asks the world when it is called: true on an area made in Lua over the bottom of a lake (the engine knows it only once the .nav has been read again), false on dry ground; it follows water that rises and goes down; the engine's answer with the switch off",
			func = function()
				local made, ground = {}, nil
				local realHeight, realContents = navmesh.GetGroundHeight, util.PointContents
				local spawn = ents.FindByClass("info_player_start")[1]:GetPos()

				-- a floor of the map, under water or not
				local function floor(wet)
					for x = -4000, 4000, 250 do
						for y = -4000, 4000, 250 do
							local t = util.TraceLine({start = Vector(x, y, spawn.z + 60), endpos = Vector(x, y, spawn.z - 600), mask = MASK_SOLID_BRUSHONLY})
							local h = t.Hit and not t.StartSolid and realHeight(t.HitPos)
							if h and (bit.band(realContents(Vector(x, y, h + 1)), MASK_WATER) ~= 0) == wet then return Vector(x, y, h) end
						end
					end
				end

				local function area(p)
					local a = navmesh.CreateNavArea(p - Vector(20, 20, 0), p + Vector(20, 20, 0))
					made[#made + 1] = a

					return a
				end

				local ok, err = pcall(function()
					setCvar(1)
					local lake, dry = area(floor(true)), area(floor(false))
					expect(ORIG.IsUnderwater(lake)).to.beFalse() -- the bug
					expect(lake:IsUnderwater()).to.beTrue()
					expect(dry:IsUnderwater()).to.beFalse()

					-- the water comes over the dry one, up to 3 u over its floor, and goes; the floor is 2 u under the area, and the engine looks 1 u over the floor
					ground = dry:GetCenter().z - 2
					local level = ground + 3
					navmesh.GetGroundHeight = function() return ground end
					util.PointContents = function(p) return p.z == ground + 1 and p.z <= level and CONTENTS_WATER or 0 end
					expect(dry:IsUnderwater()).to.beTrue()
					level = ground
					expect(dry:IsUnderwater()).to.beFalse()
					navmesh.GetGroundHeight = function() return nil end -- no floor under it: as the engine
					expect(dry:IsUnderwater()).to.beFalse()

					navmesh.GetGroundHeight, util.PointContents = realHeight, realContents
					setCvar(0)
					expect(lake:IsUnderwater()).to.beFalse()
				end)

				navmesh.GetGroundHeight, util.PointContents = realHeight, realContents
				for _, a in ipairs(made) do a:Remove() end
				if not ok then error(err, 0) end
			end
		},
		{
			name = "BeginGeneration starts our generation; with the switch off the engine's",
			func = function()
				local engine = calls("BeginGeneration")
				local ours = 0
				NB.Rebuild = function() ours = ours + 1 return true end
				setCvar(1)
				navmesh.BeginGeneration()
				expect(ours).to.equal(1)
				expect(engine.count).to.equal(0)
				setCvar(0)
				navmesh.BeginGeneration()
				expect(ours).to.equal(1)
				expect(engine.count).to.equal(1)
			end
		},
		{
			name = "IsGenerating: ours running, or the engine's (someone may hold the original)",
			func = function()
				local engine = calls("IsGenerating")
				engine.ret = false
				NP.Busy, NB.Working = function() return false end, function() return false end
				setCvar(1)
				expect(navmesh.IsGenerating()).to.beFalse()
				NP.Busy = function() return true end
				expect(navmesh.IsGenerating()).to.beTrue()
				setCvar(0)
				expect(navmesh.IsGenerating()).to.beFalse()
				setCvar(1)
				NP.Busy = function() return false end
				NB.Working = function() return true end
				expect(navmesh.IsGenerating()).to.beTrue()
				NB.Working = function() return false end
				engine.ret = true
				expect(navmesh.IsGenerating()).to.beTrue()
			end
		},
		{
			name = "walkable seeds are kept for our generator and still given to the engine",
			func = function()
				local add, clear = calls("AddWalkableSeed"), calls("ClearWalkableSeeds")
				navmesh.AddWalkableSeed(Vector(1, 2, 3), Vector(0, 0, 1))
				expect(add.count).to.equal(1)
				expect(#D.seeds).to.equal(1)
				local spec = NP.CollectSpec({noAin = true, bspSeeds = false})
				local found = false

				for _, p in ipairs(spec.spawns) do
					if p[1] == 1 and p[2] == 2 and p[3] == 3 then found = true end
				end

				expect(found).to.beTrue()
				local ok, why = NP.CacheAllowed({generate = true, replace = true, seed = "spawns"}, {})
				expect(ok).to.beFalse()
				expect(why).to.contain("seed")
				navmesh.ClearWalkableSeeds()
				expect(clear.count).to.equal(1)
				expect(#D.seeds).to.equal(0)
			end
		},
		{
			name = "Load: the engine's, then MeshReady; not during our own work",
			func = function()
				local engine = calls("Load")
				local got
				hook.Add("NavMeshNG_MeshReady", "navmeshng_test_detour", function(i) got = i end)
				NP.Busy, NB.Working = function() return false end, function() return false end
				setCvar(1)
				navmesh.Load()
				expect(engine.count).to.equal(1)
				expect(got.source).to.equal("loaded")
				got = nil
				NP.Busy = function() return true end
				navmesh.Load()
				expect(engine.count).to.equal(2)
				expect(got).to.equal(nil)
			end
		},
		{
			name = "Load: the marks of the file are back on the areas (the engine takes some off) before MeshReady; not during our own work, nor with the switch off",
			func = function()
				local log = {}
				D.Original.Load = function() log[#log + 1] = "load" end
				NB.PutStairs = function(data, areas)
					log[#log + 1] = "marks"
					expect(data).to.equal(file.Read("maps/" .. game.GetMap() .. ".nav", "MOD"))
					expect(#areas).to.equal(navmesh.GetNavAreaCount())
				end
				hook.Add("NavMeshNG_MeshReady", "navmeshng_test_detour", function() log[#log + 1] = "ready" end)
				NP.Busy, NB.Working = function() return false end, function() return false end
				setCvar(1)
				navmesh.Load()
				expect(table.concat(log, " ")).to.equal("load marks ready")
				log = {}
				NP.Busy = function() return true end
				navmesh.Load()
				NP.Busy = function() return false end
				setCvar(0)
				navmesh.Load()
				expect(table.concat(log, " ")).to.equal("load load")
			end
		},
		{
			name = "Reset: the engine's, then nothing is ready any more; IsLoaded follows what is ready",
			func = function()
				local engine, loaded = calls("Reset"), calls("IsLoaded")
				loaded.ret = false
				NP.Busy, NB.Working = function() return false end, function() return false end
				setCvar(1)
				NavMeshNG.EmitReady("generated", true, 5)
				expect(navmesh.IsLoaded()).to.beTrue()
				navmesh.Reset()
				expect(engine.count).to.equal(1)
				expect(NavMeshNG.ReadyInfo()).to.equal(nil)
				expect(navmesh.IsLoaded()).to.beFalse()
			end
		},
		{
			name = "BUG: Reset, then the areas of another addon: that mesh is not ours, though the file of maps/ is; navmesh.Load brings the file back, and with it who made it; so does the map's start with the boot flow off",
			func = function()
				calls("Reset") calls("Load")
				local real = {verify = NavMeshNG.NavSnap.Verify, count = navmesh.GetNavAreaCount, last = NB.last, ran = NB.ranFor, emit = NavMeshNG.EmitReady, replaced = NP.Replaced()}
				NP.Busy, NB.Working = function() return false end, function() return false end
				NavMeshNG.NavSnap.Verify = function() return {ours = true, gen = 7, parts = {}} end
				navmesh.GetNavAreaCount = function() return 5 end
				NavMeshNG.EmitReady = function() end
				setCvar(1)

				local ok, err = pcall(function()
					NB.last = {map = game.GetMap(), ours = true, gen = 7}
					navmesh.Reset()
					expect((NP.MeshOrigin())).to.equal("engine")
					expect(NP.MeshParts()).to.beNil()
					navmesh.Load()
					expect((NP.MeshOrigin())).to.equal("generator")

					navmesh.Reset() -- before the engine has read its file
					NB.Run({map = function() return game.GetMap() end, cvar = function() return 0 end, liveAreas = function() return 5 end})
					expect((NP.MeshOrigin())).to.equal("generator")
				end)

				NavMeshNG.NavSnap.Verify, navmesh.GetNavAreaCount, NB.last, NB.ranFor, NavMeshNG.EmitReady = real.verify, real.count, real.last, real.ran, real.emit
				if real.replaced then NP.MarkReplaced(real.replaced.source, real.replaced.areas) end
				if not ok then error(err, 0) end
			end
		},
		{
			name = "Rebuild: a fresh generation (no cache), saved as the boot flow does; refused while busy",
			func = function()
				local log = {}
				local W = {
					map = function() return "fakemap_rebuild" end,
					busy = function() return false end,
					cvar = function() return 1 end,
					generate = function(done, save, fresh) log[#log + 1] = "generate " .. tostring(save) .. " " .. tostring(fresh) done({areas = 3}) end,
					save = function() log[#log + 1] = "save" return true, {} end,
					announce = function(i) log[#log + 1] = "announce " .. tostring(i.saved) end,
					after = function(_, fn) fn() end,
				}
				expect((NB.Rebuild(W))).to.beTrue()
				expect(table.concat(log, " / ")).to.equal("generate true true / save / announce saved")
				W.busy = function() return true end
				expect((NB.Rebuild(W))).to.beFalse()
			end
		},
	}
})
