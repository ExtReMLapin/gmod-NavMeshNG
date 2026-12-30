-- The convars of the addon: the list, each one at 0, at its default and at values nobody planned (empty, a word, negative, huge, a fraction, nan). A convar is read through NavMeshNG.Cvar, which gives
-- the TEXT when it is not a number: every reader has to stand that. The values of a case go through the addon's own change callback: no archived convar of the server is changed. The generator runs over a
-- made-up room; NP.Generate runs over the real world with no seed, so it ends before the mesh of the map is touched. GLuaTest format, server realm, one frame.

local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn

	return was
end

-- the value of a convar for the case, through the addon's own change callback (core.lua, store): the archived convar of the server is not touched
local function cache(name, value)
	for _, c in ipairs(cvars.GetConVarCallbacks(name) or {}) do
		if c[2] == "navmeshng_cache" then return c[1](name, "", value) end
	end

	error("no cache callback on " .. name)
end

local function cvar(values)
	for name, v in pairs(values) do
		undo[#undo + 1] = function() cache(name, GetConVar(name):GetString()) end
		cache(name, tostring(v))
	end
end

local function restore()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

local NP, NB, NM, NR, NSL, NC, HD
local ODD = {"0", "", "abc", "-1", "999999999", "0.5", "2", "nan", "1e400"}

-- two rooms joined by a door a little wider than the body: narrow edges, so that the pruning rules have something to judge
local function rooms()
	local W = {}

	local function inside(x, y, m)
		local left = x - m >= 0 and x + m <= 200 and y - m >= 0 and y + m <= 200
		local right = x - m >= 240 and x + m <= 440 and y - m >= 0 and y + m <= 200
		local door = x - m >= 0 and x + m <= 440 and y - m >= 80 and y + m <= 120

		return left or right or door
	end

	function W.floor(x, y, z) return inside(x, y, 0) and z >= -64 and z <= 20 and 0 or nil end
	function W.below(x, y, z) if inside(x, y, 0) and z >= 0 then return 0, true end return nil, "none" end
	function W.fits(x, y, z) return inside(x, y, 13) and z == 0 end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end

	return W
end

local function plan(cell)
	return NP.PlanMesh(rooms(), {spawns = {{100, 100, 0}}}, NP.PlanOptions({cell = cell or 26}, {links = false}))
end

-- each value of ODD for each name: fn(name, value) -> nothing, or what is wrong. All the failures are said at once.
local function sweep(names, fn)
	local bad = {}

	for _, name in ipairs(names) do
		for _, v in ipairs(ODD) do
			cvar({[name] = v})
			local ok, what = pcall(fn, name, v)
			restore()
			stub(NavMeshNG, "Host", nil)

			if what ~= nil or not ok then bad[#bad + 1] = name .. " '" .. v .. "': " .. tostring(what) end
		end
	end

	expect(table.concat(bad, "\n")).to.equal("")
end

local function allNames()
	local list = {}

	for _, c in ipairs(NavMeshNG.CONVARS) do list[#list + 1] = c[1] end

	return list
end

return ({
	groupName = "NavMeshNG convars: the list, 0, the default, odd values (server)",
	beforeEach = function()
		undo = {}
		NP, NB, NM, NR, NSL, NC = NavMeshNG.NavPrep, NavMeshNG.NavBoot, NavMeshNG.NavMem, NavMeshNG.NavRepair, NavMeshNG.NavSliver, NavMeshNG.NavCheck
		HD = NavMeshNG.Require("NavHiding")
		NavMeshNG.Require("NavLint")
		stub(NavMeshNG, "Host", nil)
	end,
	afterEach = restore,
	cases = {
		{
			name = "65 convars (the README's count), each navmeshng_, with a help text, and the engine's default is the one of the list; only the viewer's are not saved, and its switch is a cheat",
			func = function()
				expect(#NavMeshNG.CONVARS).to.equal(65)

				for _, c in ipairs(NavMeshNG.CONVARS) do
					local name, cv = c[1], GetConVar(c[1])
					expect(name .. (string.sub(name, 1, 10) == "navmeshng_" and "" or " prefix")).to.equal(name)
					expect(cv).to.exist()
					expect(name .. " " .. cv:GetDefault()).to.equal(name .. " " .. c[2])
					expect(#(c[3] or "") > 10).to.beTrue()
					local viewer = string.sub(name, 1, 17) == "navmeshng_navshow"
					-- the flags asked for: a server in benchmark mode saves no convar and takes FCVAR_ARCHIVE away from the live one
					local flags = NavMeshNG.CvarFlagsOf[name]
					expect(name .. tostring(bit.band(flags, FCVAR_ARCHIVE) ~= 0)).to.equal(name .. tostring(not viewer))
					expect(name .. tostring(bit.band(flags, FCVAR_REPLICATED) ~= 0)).to.equal(name .. tostring(viewer))
					expect(cv:IsFlagSet(FCVAR_USERINFO)).to.beFalse()
				end

				expect(GetConVar("navmeshng_navshow"):IsFlagSet(FCVAR_CHEAT)).to.beTrue()
			end
		},
		{
			name = "the cache follows the convar at each change: a number is a number, the text of a convar whose default is a text stays a text (convars of the test, not saved)",
			func = function()
				local name = "navmeshng_t08_probe"
				NavMeshNG.AddCvar(name, "7", "a convar of the test t08, not saved", 0)
				undo[#undo + 1] = function() NavMeshNG.ForgetCvar(name) end
				local cv = GetConVar(name)

				for _, case in ipairs({{"7", 7}, {"0", 0}, {"-3.5", -3.5}, {"1e3", 1000}, {"7", 7}}) do
					cv:SetString(case[1])
					expect(NavMeshNG.Cvar(name)).to.equal(case[2])
				end

				local word = "navmeshng_t08_word"
				NavMeshNG.AddCvar(word, "best", "a convar of the test t08, not saved", 0)
				undo[#undo + 1] = function() NavMeshNG.ForgetCvar(word) end

				for _, v in ipairs({"greedy", "", "best"}) do
					GetConVar(word):SetString(v)
					expect(NavMeshNG.Cvar(word)).to.equal(v)
				end

				NavMeshNG.ForgetCvar(word)

				NavMeshNG.ForgetCvar(name)
				expect(NavMeshNG.Cvar(name)).to.beNil()
				expect(#NavMeshNG.CONVARS).to.equal(65)
			end
		},
		{
			name = "the switches: at 0 each thing is off, at its default it is on",
			func = function()
				local readers = {
					navmeshng_navboot = NB.Release, navmeshng_navboot_server_only = NB.ServerOnly, navmeshng_navboot_progress = NB.ProgressForAll, navmeshng_nav_check = NC.Enabled, navmeshng_navrepair = NR.Enabled,
					navmeshng_navrepair_stairgap = NavMeshNG.NavGapLinks.Enabled, navmeshng_navgen_hiding_spots = HD.Wanted, navmeshng_navgen_ladders = NavMeshNG.Require("NavLadder").Wanted, navmeshng_navgen_walkways = NavMeshNG.Require("NavWalkway").Wanted,
					navmeshng_nav_cache_generate = function() return (NP.CacheAllowed({generate = true, replace = true, seed = "spawns"}, {})) end
				}

				for name, fn in pairs(readers) do
					for _, on in ipairs({true, false}) do
						-- the bar for everyone also wants the release flow or the server-only rule: on here, whatever the server's own settings
						local values = {navmeshng_navboot = "1"}
						values[name] = on and "1" or "0"
						cvar(values)
						expect(name .. " " .. tostring(fn())).to.equal(name .. " " .. tostring(on))
						restore()
						stub(NavMeshNG, "Host", nil)
					end
				end

				-- two switches of one pass: it is off only when both are
				for _, c in ipairs({{"0", "0", false}, {"1", "0", true}, {"0", "1", true}}) do
					cvar({navmeshng_navsliver = c[1], navmeshng_navsteep = c[2]})
					expect(NSL.Enabled()).to.equal(c[3])
				end
			end
		},
		{
			name = "every option of the generator that changes the mesh changes the signature of the cache, so a mesh made with other options is never read back; and it reaches the plan",
			func = function()
				local sig = NP.CacheSig({map = "t08", bsp = 1, cell = 13})
				local options = {
					navmeshng_navgen_edge_reach = "edgeReach", navmeshng_navgen_nudge = "nudge", navmeshng_navgen_step_sweep = "stepSweep", navmeshng_navgen_crouch = "crouch", navmeshng_navgen_water = "water",
					navmeshng_navgen_borders = "borders", navmeshng_navgen_edge_rows = "edgeRows", navmeshng_navgen_merge = "mergeFlat", navmeshng_navgen_touch_links = "touchLinks", navmeshng_navgen_shift_hold = "shiftHold", navmeshng_navgen_relink = "relink",
					navmeshng_navgen_stair_exempt = "stairExempt", navmeshng_navgen_ledge_walk = "ledge", navmeshng_navgen_drop_slivers = "dropSlivers", navmeshng_navgen_prune_local = "pruneHops",
					navmeshng_navgen_entities = false, navmeshng_navgen_bsp_seeds = false, navmeshng_navgen_stairs_flights = false, navmeshng_navgen_ladders = false, navmeshng_navgen_walkways = false, navmeshng_navgen_attributes = false,
					navmeshng_navgen_headroom = false, navmeshng_navgen_water_depth = false, navmeshng_navgen_skybox = false, navmeshng_fallback_generate_links = false, navmeshng_navgen_provider = false
				}

				for name, field in pairs(options) do
					local before = field and NP.PlanOptions({})[field]
					cvar({[name] = "0"})
					expect(name .. " " .. tostring((NP.SigEqual(sig, NP.CacheSig({map = "t08", bsp = 1, cell = 13}))))).to.equal(name .. " false")

					if field then expect(name .. " " .. tostring(NP.PlanOptions({})[field] ~= before)).to.equal(name .. " true") end

					restore()
					stub(NavMeshNG, "Host", nil)
				end

				expect((NP.SigEqual(sig, NP.CacheSig({map = "t08", bsp = 1, cell = 26})))).to.beFalse()
				expect((NP.SigEqual(sig, NP.CacheSig({map = "t08", bsp = 1, cell = 13})))).to.beTrue()
			end
		},
		{
			name = "BUG: any value of any convar: the questions asked at each frame and at each start raise no error, and the frame budget stays between 1 and 100 ms",
			func = function()
				sweep(allNames(), function()
					local s = NavMeshNG.SliceSeconds()

					if not (s >= 0.001 and s <= 0.1) then return "budget " .. tostring(s) end

					NB.Release() NB.ServerOnly() NB.ProgressForAll() NC.Enabled() NR.Enabled() NSL.Enabled() HD.Wanted() NavMeshNG.NavGapLinks.Enabled()
					local sig = NP.CacheSig({map = "t08", bsp = 1, cell = 26})

					if not NP.SigEqual(sig, NP.CacheSig({map = "t08", bsp = 1, cell = 26})) then return "the signature is not equal to itself" end
				end)
			end
		},
		{
			name = "any value of any convar of the generator: the plan of two rooms and a door still has areas on both sides",
			func = function()
				local names = {}

				for _, name in ipairs(allNames()) do
					if string.StartWith(name, "navmeshng_navgen_") or string.StartWith(name, "navmeshng_navprep_") then names[#names + 1] = name end
				end

				expect(#names > 20).to.beTrue()

				sweep(names, function()
					local p, why = plan()

					if not p then return "no plan: " .. tostring(why) end

					local left, right = false, false

					for i = 1, p.G.count do
						local x = NavMeshNG.NavGen.CellXY(p.G, i)

						if x < 200 then left = true elseif x > 240 then right = true end
					end

					if not (left and right) then return "a room is missing" end
				end)
			end
		},
		{
			name = "BUG: any value of the convars the real traces read (entities, water depth, headroom, ladders, skybox): a generation starts and ends with a reason, never with a Lua error",
			func = function()
				sweep({"navmeshng_navgen_entities", "navmeshng_navgen_water_depth", "navmeshng_navgen_headroom", "navmeshng_navgen_ladders", "navmeshng_navgen_walkways", "navmeshng_navgen_skybox", "navmeshng_navgen_bsp_seeds", "navmeshng_navgen_provider"}, function()
					stub(NP, "PlanMesh", function(W)
						local p = NP.SpawnPoints()[1] or {0, 0, 0}
						W.floor(p[1], p[2], p[3])
						W.fits(p[1], p[2], p[3])

						return nil, "stopped by the test"
					end)
					local r, why = NP.Generate({cell = 26, replace = true})

					if r ~= nil or why ~= "stopped by the test" then return tostring(why) end
				end)
			end
		},
		{
			name = "BUG: navmeshng_fallback_generate_cell at 0, negative, empty or a word: a refusal of that grid ends with the 26 u one, and the end of the map-start flow is announced once (else the repair, the check and the sliver pass wait for ever)",
			func = function()
				local W = NB.RealWorld()
				W.stairs = function(done) done(true) end -- not here: the marks of a whole real mesh take more than one slice on a loaded machine

				sweep({"navmeshng_fallback_generate_cell"}, function(_, v)
					local cells, ended = {}, 0
					stub(NavMeshNG, "SliceSeconds", function() return 10 end) -- the marks are put back in one step, also when the memory is collected meanwhile (33 to 36 ms, for a slice of 30)
					stub(NavMeshNG, "SafeTimer", function(_, _, _, fn) fn() end)
					stub(NP, "Start", function(o, done)
						cells[#cells + 1] = o.cell
						done(nil, "refused by the test")

						return true
					end)
					W.generate(function() ended = ended + 1 end, false)

					for _, c in ipairs(cells) do
						if not (isnumber(c) and c > 0) then return "a grid of " .. tostring(c) .. " u was asked for" end -- -1 is a grid of 1 u: 23 million cells on gm_flatgrass
					end

					if ended ~= 1 then return "the end was announced " .. ended .. " times" end

					if cells[#cells] ~= 26 and not ((tonumber(v) or 0) > 26) then return "the last grid asked for is " .. tostring(cells[#cells]) end
				end)
			end
		},
		{
			name = "the frame budget: 0 and negative give 1 ms, a huge one 100 ms; the idle value counts only with nobody connected",
			func = function()
				expect(NavMeshNG.FrameBudgetMs("0", "0", 1)).to.equal(1)
				expect(NavMeshNG.FrameBudgetMs("-50", "0", 0)).to.equal(1)
				expect(NavMeshNG.FrameBudgetMs("5000", "0", 1)).to.equal(100)
				expect(NavMeshNG.FrameBudgetMs("8", "30", 0)).to.equal(30)
				expect(NavMeshNG.FrameBudgetMs("8", "30", 1)).to.equal(8)
				expect(NavMeshNG.FrameBudgetMs("", "", 0)).to.equal(8)
			end
		}
	}
})
