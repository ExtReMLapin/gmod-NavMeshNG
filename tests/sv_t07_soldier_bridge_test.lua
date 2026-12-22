-- T07 (2026-12-22): this addon beside the REAL soldier addon (a merged mount of the two lua/ folders: python -I <soldier>/tools/ng_mount.py <soldier> <this folder> <out>). The bridge test
-- (sv_navmeshngbridge_test.lua) uses a made-up host; here every answer comes from the soldier's own modules and settings. GLuaTest format, server realm, one frame.

local real = GSOL ~= nil and GSOL.NavObstacle ~= nil and GSOL.Ladder ~= nil and NavMeshNG.Host ~= nil -- the real addon, not a stand-in: without it these cases are skipped
local undo = {}

local function stub(tbl, key, value)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = value
end

local function undoAll()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

local function needsSoldier(cases)
	for _, c in ipairs(cases) do
		if not real and not c.alone then c.skip = true end
	end

	return cases
end

return ({
	groupName = "NavMeshNG beside the real soldier addon: settings and bridge (T07, server)",
	afterEach = undoAll,
	cases = needsSoldier({
		{
			name = "every setting of this addon is adopted by the soldier: same value, same flags, and in no registry twice",
			func = function()
				expect(#NavMeshNG.CONVARS > 40).to.beTrue()

				local wrong = {}

				for _, c in ipairs(NavMeshNG.CONVARS) do
					local n = c[1]

					if GSOL.Cvar(n) ~= NavMeshNG.Cvar(n) or NavMeshNG.Cvar(n) == nil then wrong[#wrong + 1] = n .. " value" end
					if GSOL.CvarFlagsOf[n] ~= NavMeshNG.CvarFlagsOf[n] then wrong[#wrong + 1] = n .. " flags" end
					if not GSOL.ADOPTED[n] or GSOL.ADOPTED[n][2] ~= tostring(c[2]) then wrong[#wrong + 1] = n .. " default" end
					if string.StartWith(n, "gsol_") then wrong[#wrong + 1] = n .. " is the soldier's" end
				end

				for _, c in ipairs(GSOL.CONVARS) do
					if string.StartWith(c[1], "navmeshng_") then wrong[#wrong + 1] = c[1] .. " in the soldier's own list" end
				end

				expect(table.concat(wrong, ", ")).to.equal("")
			end
		},
		{
			name = "a change of navmeshng_navgen_ladders / navmeshng_navgen_entities is read by the two addons at once",
			func = function()
				for _, n in ipairs({"navmeshng_navgen_ladders", "navmeshng_navgen_entities"}) do
					local cv = GetConVar(n)
					local was = cv:GetString()
					undo[#undo + 1] = function() cv:SetString(was) end

					for _, v in ipairs({0, 1}) do
						cv:SetString(tostring(v))
						expect(NavMeshNG.Cvar(n)).to.equal(v)
						expect(GSOL.Cvar(n)).to.equal(v)
					end
				end
			end
		},
		{
			name = "NavMeshNG_CvarAdded / NavMeshNG_CvarForgotten reach the soldier: a new setting is his to read, follows its changes, and is gone when it is forgotten",
			func = function()
				local n = "navmeshng_t07_probe"
				undo[#undo + 1] = function() NavMeshNG.ForgetCvar(n) end
				NavMeshNG.AddCvar(n, "3", "a probe", FCVAR_NONE)
				expect(GSOL.Cvar(n)).to.equal(3)
				expect(GSOL.CvarFlagsOf[n]).to.equal(FCVAR_NONE)
				expect(GSOL.ADOPTED[n][3]).to.equal("a probe")
				GetConVar(n):SetString("8")
				expect(GSOL.Cvar(n)).to.equal(8)
				GetConVar(n):SetString("3")
				NavMeshNG.ForgetCvar(n)
				expect(GSOL.Cvar(n)).to.beNil()
				expect(GSOL.ADOPTED[n]).to.beNil()
			end
		},
		{
			name = "every soldier module the bridge asks for has the functions the bridge calls (a missing one is a silent no-op)",
			func = function()
				local wants = {
					Brain = {"ResetHidingSpots"}, CoverGeo = {"Reset", "AddToArea"}, PlaceMemory = {"Reset"}, Ladder = {"BuildNavLadders", "FromEntity", "FindLanding"},
					NavObstacle = {"Start", "Done", "Count"}, NavBad = {"Mark", "Unmark", "Classify"}, NavVis = {"HasLightData"},
					NavFallback = {"PieceSizes", "NavUnreadable", "RetryRead"}
				}
				local missing = {}

				for name, list in pairs(wants) do
					local m = NavMeshNG.Host.Module(name)

					for _, f in ipairs(list) do
						if not (m and isfunction(m[f])) then missing[#missing + 1] = name .. "." .. f end
					end
				end

				expect(table.concat(missing, ", ")).to.equal("")
				expect(istable(GSOL.Ladder.landing)).to.beTrue()
				expect(GSOL.Cvar("gsol_ladders")).to.exist()
				expect(GSOL.Cvar("gsol_ladders_slice_ms")).to.exist()
			end
		},
		{
			name = "one renewal of the mesh told through the bridge is one new generation of the soldier and one run of our listeners; one the soldier tells runs ours once too",
			func = function()
				local B, n, id = NavMeshNG.Bridge, 0, "t07_probe_" .. SysTime() -- a name of its own at each run: see the next case
				B.OnChanged(id, function() n = n + 1 end)
				undo[#undo + 1] = function() B.OnChanged(id, nil) end

				local gen = GSOL.Nav.Generation()
				B.Changed("t07")
				expect(n).to.equal(1)
				expect(GSOL.Nav.Generation()).to.equal(gen + 1)
				GSOL.Nav.Changed("t07 soldier")
				expect(n).to.equal(2)
			end
		},
		{
			name = "a listener taken off and put back (B.OnChanged with nil, then a function) runs once per renewal, not twice",
			alone = true,
			func = function()
				local B, n, id = NavMeshNG.Bridge, 0, "t07_twice_" .. SysTime()
				B.OnChanged(id, function() n = n + 1 end)
				B.OnChanged(id, nil)
				B.OnChanged(id, function() n = n + 1 end)
				undo[#undo + 1] = function() B.OnChanged(id, nil) end
				B.RunListeners("t07")
				expect(n).to.equal(1)
			end
		},
		{
			name = "the marks of the passes land in the soldier's set and only the pass's own reason takes them back",
			func = function()
				local B, id = NavMeshNG.Bridge, 16000001
				undo[#undo + 1] = function() GSOL.NavBad.Unmark(id) end
				B.MarkBad(id, "sliver")
				expect(GSOL.NavBad.IsBad(id)).to.equal("sliver")
				B.UnmarkBad(id, "orphan")
				expect(GSOL.NavBad.IsBad(id)).to.equal("sliver")
				B.UnmarkBad(id, "sliver")
				expect(GSOL.NavBad.IsBad(id)).to.beNil()
			end
		}
	})
})
