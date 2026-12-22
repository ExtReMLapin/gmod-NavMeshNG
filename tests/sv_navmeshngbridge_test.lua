-- NGFIX N1 (2026-12-15): lua/navmeshng/bridge.lua is the ONE file that talks to the soldier addon, through NavMeshNG.Host. The automatic rename of the split (GSOL -> NavMeshNG, gsol_ -> navmeshng_)
-- also renamed the names that belong to the SOLDIER: the bridge asked the host for `navmeshng_ladders`... and a host answers nothing to a name it does not own, so the soldier's ladder, light and
-- hiding-spot switches were silently off. This file pins the names the bridge asks the host (the soldier's real names, read in D:\dev\grysoldiers: gsol_* and GSOL.<Module>), the answers without a host,
-- and the shape of the convar hooks the soldier adopts this addon's settings through. GLuaTest format, server realm.
-- Research read: (NAVSPLIT1 analysis)

-- the soldier's settings the bridge reads: bridge function -> the name of the setting in the soldier addon (grep GSOL.AddCvar / sh_config.lua there)
local CVARS = {
	ladders = "gsol_ladders",
	ladders_slice_ms = "gsol_ladders_slice_ms",
	navdata_light = "gsol_navdata_light",
	navgen_hidespots = "gsol_navgen_hidespots",
	navfallback_jumps = "gsol_navfallback_jumps"
}

-- the modules of the soldier the bridge asks for (GSOL.<Name> = ... in the soldier addon; all eight exist there). Not NavProps: what a wall of the mesh is, this addon decides alone (sv_navobstacle_test.lua)
local MODULES = {"Brain", "Ladder", "CoverGeo", "PlaceMemory", "NavObstacle", "NavBad", "NavVis", "NavFallback"}

local saved

local function save()
	saved = {host = NavMeshNG.Host}
end

local function restore()
	if saved then NavMeshNG.Host = saved.host end

	saved = nil
end

-- a host that records every name it is asked; it answers 1 to a setting of the soldier (the pinned list) and nil to any other name, as the real host does
local function fakeHost()
	local h = {cvars = {}, modules = {}}
	local known = {}

	for _, name in pairs(CVARS) do known[name] = true end

	function h.Cvar(name)
		h.cvars[#h.cvars + 1] = name

		if known[name] then return name == CVARS.ladders_slice_ms and 250 or 1 end

		return nil
	end

	function h.Module(name)
		h.modules[#h.modules + 1] = name

		local m = {}

		function m.ResetHidingSpots() end

		function m.Reset() end

		function m.AddToArea() return 3 end

		function m.BuildNavLadders() return true, 2 end

		function m.FromEntity() end

		function m.FindLanding() end

		function m.KindOf() return "locked" end

		function m.Start() end

		function m.Done() return true end

		function m.Count() return 4 end

		function m.IsFixed() return true end

		function m.Mark() end

		function m.Unmark() end

		function m.Classify() return "nohull" end

		function m.HasLightData() return true end

		return m
	end

	function h.Key() return "fake:key" end

	function h.Changed() end

	function h.Journal() end

	return h
end

-- calls every function of the bridge that reads a soldier setting or a soldier module
local function callAll(B)
	B.Soldier()
	B.CanBuildLadders()
	B.LadderSliceMs()
	B.BuildLadders()
	B.LadderEnds()
	B.LightEnabled()
	B.GeometrySpotsWanted()
	B.JumpEdgesWanted()
	B.ResetHidingSpots()
	B.AddHidingSpots({})
	B.ForgetPlaces()
	B.ObstacleKind({})
	B.ObstacleStart()
	B.ObstacleDone()
	B.ObstacleCount()
	B.PropFixed({})
	B.MarkBad(1, "x")
	B.UnmarkBad(1, "x")
	B.ClassifyBad({})
	B.HasLightData()
	B.SetJumpEdges({}, 0)
	B.Fallback()
end

local function set(list)
	local s = {}

	for _, v in ipairs(list) do s[v] = true end

	return s
end

return ({
	groupName = "NavMeshNG bridge: the soldier's names, the defaults without a host, the convar hooks (NGFIX N1, server)",
	beforeEach = function()
		save()
	end,
	afterEach = function()
		restore()
	end,
	cases = {
		{
			name = "the settings the bridge asks the host for are the soldier's real names (gsol_*), none starts with navmeshng_",
			func = function()
				local host = fakeHost()
				NavMeshNG.Host = host
				callAll(NavMeshNG.Bridge)

				local asked = set(host.cvars)
				local missing, wrong = {}, {}

				for _, name in pairs(CVARS) do
					if not asked[name] then missing[#missing + 1] = name end
				end

				for name in pairs(asked) do
					if name:find("^navmeshng_") then wrong[#wrong + 1] = name end
				end

				table.sort(missing)
				table.sort(wrong)
				expect("navmeshng_ names asked of the host: " .. table.concat(wrong, ", ")).to.equal("navmeshng_ names asked of the host: ")
				expect("soldier settings never asked: " .. table.concat(missing, ", ")).to.equal("soldier settings never asked: ")

				local unknown = {}

				for name in pairs(asked) do
					if not set({CVARS.ladders, CVARS.ladders_slice_ms, CVARS.navdata_light, CVARS.navgen_hidespots, CVARS.navfallback_jumps})[name] then unknown[#unknown + 1] = name end
				end

				table.sort(unknown)
				expect("names asked that are not pinned: " .. table.concat(unknown, ", ")).to.equal("names asked that are not pinned: ")
			end
		},
		{
			name = "a host that owns the soldier's settings switches the bridge on: ladders, slice, light, geometry spots, jump links",
			func = function()
				NavMeshNG.Host = fakeHost()

				local B = NavMeshNG.Bridge

				expect(B.CanBuildLadders()).to.beTrue()
				expect(B.LadderSliceMs()).to.equal(250)
				expect(B.LightEnabled()).to.beTrue()
				expect(B.GeometrySpotsWanted()).to.beTrue()
				expect(B.JumpEdgesWanted()).to.beTrue()

				local ok, n = B.BuildLadders()

				expect(ok).to.beTrue()
				expect(n).to.equal(true) -- pcall(BuildNavLadders) answers ok, then the first value of the stub
			end
		},
		{
			name = "the modules the bridge asks the host for are the eight of the soldier (Brain, Ladder, CoverGeo, PlaceMemory, NavObstacle, NavBad, NavVis, NavFallback)",
			func = function()
				local host = fakeHost()
				NavMeshNG.Host = host
				callAll(NavMeshNG.Bridge)

				local asked, pinned = set(host.modules), set(MODULES)
				local missing, extra = {}, {}

				for _, name in ipairs(MODULES) do
					if not asked[name] then missing[#missing + 1] = name end
				end

				for name in pairs(asked) do
					if not pinned[name] then extra[#extra + 1] = name end
				end

				table.sort(extra)
				expect("modules never asked: " .. table.concat(missing, ", ")).to.equal("modules never asked: ")
				expect("modules asked that are not pinned: " .. table.concat(extra, ", ")).to.equal("modules asked that are not pinned: ")
			end
		},
		{
			name = "no host at all: every function answers its harmless default",
			func = function()
				NavMeshNG.Host = nil

				local B = NavMeshNG.Bridge

				expect(B.Soldier()).to.beFalse()
				expect(B.SoldierCvar("gsol_ladders")).to.equal(nil)
				expect(B.Key()).to.equal(game.GetMap() .. ":" .. navmesh.GetNavAreaCount())
				expect(B.CanBuildLadders()).to.beFalse()
				expect(B.LadderSliceMs()).to.equal(0)
				expect(B.BuildLadders()).to.equal(nil)
				expect(B.LadderEnds()).to.equal(nil)
				expect(B.ObstacleKind({})).to.equal(nil)
				expect(B.ObstacleDone()).to.beFalse()
				expect(B.ObstacleCount()).to.equal(0)
				expect(B.PropFixed({})).to.beFalse()
				expect(B.ClassifyBad({})).to.equal(nil)
				expect(B.LightEnabled()).to.beTrue()
				expect(B.GeometrySpotsWanted()).to.beFalse()
				expect(B.JumpEdgesWanted()).to.beFalse()
				expect(B.HasLightData()).to.beFalse()
				expect(B.SetJumpEdges({}, 0)).to.beFalse()
				expect(B.AddHidingSpots({})).to.equal(0)
				expect(B.Fallback().NavUnreadable()).to.beFalse()

				local ok = B.Fallback().RetryRead()

				expect(ok).to.beFalse()

				-- the calls that do something on the soldier's side do nothing, and do not fail
				B.ResetHidingSpots()
				B.ForgetPlaces()
				B.ObstacleStart()
				B.MarkBad(1, "x")
				B.UnmarkBad(1, "x")
				B.Journal("kind", {})
			end
		},
		{
			name = "the data folders of the soldier addon (caches, journals): none without a host, the host's own list when it gives one, else the soldier's real names (gsol_*)",
			func = function()
				local B = NavMeshNG.Bridge

				NavMeshNG.Host = nil
				expect(#B.SoldierDirs()).to.equal(0)

				NavMeshNG.Host = fakeHost()

				local byDir = {}

				for _, d in ipairs(B.SoldierDirs()) do byDir[d.dir] = d.kind end

				expect(byDir.gsol_navfallback).to.equal("cache")
				expect(byDir.gsol_traces).to.equal("file")

				for dir in pairs(byDir) do expect(dir:find("^navmeshng_")).to.equal(nil) end

				NavMeshNG.Host.Dirs = function() return {{dir = "gsol_mine", kind = "cache"}} end

				local own = B.SoldierDirs()

				expect(#own).to.equal(1)
				expect(own[1].dir).to.equal("gsol_mine")
			end
		},
		{
			name = "the convar hooks the soldier adopts this addon's settings through: NavMeshNG_CvarAdded(name, default, help, flags), NavMeshNG_CvarForgotten(name), NavMeshNG.CONVARS, NavMeshNG.CvarFlagsOf",
			func = function()
				local name = "navmeshng_ngfix_hook_probe"
				local added, forgotten = {}, {}

				hook.Add("NavMeshNG_CvarAdded", "ngfix_probe", function(...) added[#added + 1] = {n = select("#", ...), ...} end)
				hook.Add("NavMeshNG_CvarForgotten", "ngfix_probe", function(...) forgotten[#forgotten + 1] = {n = select("#", ...), ...} end)

				local ok, err = pcall(function()
					NavMeshNG.AddCvar(name, "7", "a probe", FCVAR_NONE)

					expect(#added).to.equal(1)
					expect(added[1].n).to.equal(4)
					expect(added[1][1]).to.equal(name)
					expect(added[1][2]).to.equal("7")
					expect(added[1][3]).to.equal("a probe")
					expect(added[1][4]).to.equal(FCVAR_NONE)

					local row
					for _, c in ipairs(NavMeshNG.CONVARS) do
						if c[1] == name then row = c end
					end

					expect(row ~= nil).to.beTrue()
					expect(row[2]).to.equal("7")
					expect(row[3]).to.equal("a probe")
					expect(NavMeshNG.CvarFlagsOf[name]).to.equal(FCVAR_NONE)
					expect(NavMeshNG.Cvar(name)).to.equal(7)

					NavMeshNG.ForgetCvar(name)

					expect(#forgotten).to.equal(1)
					expect(forgotten[1].n).to.equal(1)
					expect(forgotten[1][1]).to.equal(name)
					expect(NavMeshNG.CvarFlagsOf[name]).to.equal(nil)
					expect(NavMeshNG.Cvar(name)).to.equal(nil)
				end)

				hook.Remove("NavMeshNG_CvarAdded", "ngfix_probe")
				hook.Remove("NavMeshNG_CvarForgotten", "ngfix_probe")
				NavMeshNG.ForgetCvar(name)

				if not ok then error(err, 0) end
			end
		}
	}
})
