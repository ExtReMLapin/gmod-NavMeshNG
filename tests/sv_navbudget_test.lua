-- NAVSPEED3: the work budget of one frame while the mesh is built. With NO human player on the server (a dedicated server alone, a server
-- with only bots) nobody feels a long frame, so the budget is the larger navmeshng_navprep_idle_ms_per_frame (30 ms by default: measured 7 to 15 % faster on a real-time server);
-- with a human it is navmeshng_navprep_ms_per_frame (8 ms). 0 turns the idle budget off. GLuaTest format, server realm, pure (the function takes the number of humans), one frame.
--   NavMeshNG.FrameBudgetMs(base, idle, humans) -> ms       pure: the budget of one frame, clamped to 1..100
--   NavMeshNG.SliceSeconds()                    -> seconds  reads the two convars and player.GetHumans() (bots are not humans)
-- Research read: (rank 2).

local saved = {}

local function set(name, value)
	if saved[name] == nil then saved[name] = GetConVar(name):GetString() end

	GetConVar(name):SetString(tostring(value))
end

return ({
	groupName = "NAVSPEED3 adaptive frame budget (server, pure)",
	afterEach = function()
		for name, v in pairs(saved) do GetConVar(name):SetString(v) end

		saved = {}
	end,
	cases = {
		{
			name = "FrameBudgetMs: no human gives the idle budget, a human gives the base, idle 0 is off, a base above the idle is kept, everything is clamped to 1..100",
			func = function()
				local f = NavMeshNG.FrameBudgetMs

				expect(f(8, 30, 0)).to.equal(30)
				expect(f(8, 30, 1)).to.equal(8)
				expect(f(8, 30, 12)).to.equal(8)
				expect(f(8, 0, 0)).to.equal(8) -- idle 0: off
				expect(f(8, -5, 0)).to.equal(8) -- a nonsense idle value: off
				expect(f(50, 30, 0)).to.equal(50) -- the owner asked for more than the idle budget: never less than he asked
				expect(f(8, 500, 0)).to.equal(100) -- clamped
				expect(f(0, 0, 3)).to.equal(1) -- clamped
				expect(f(nil, nil, 0)).to.equal(8) -- no convar: the old default
				expect(f(8, nil, 0)).to.equal(8)
				expect(f(8, 30, nil)).to.equal(30) -- an unknown count of humans is none
			end
		},
		{
			name = "the convar navmeshng_navprep_idle_ms_per_frame exists, is 30 by default, and is in the addon's own registry",
			func = function()
				local row

				for _, d in ipairs(NavMeshNG.CONVARS) do
					if d[1] == "navmeshng_navprep_idle_ms_per_frame" then row = d end
				end

				expect(row).to.exist()
				expect(tostring(row[2])).to.equal("30")
				expect(GetConVar("navmeshng_navprep_idle_ms_per_frame")).to.exist()
				expect(tonumber(row[2])).to.equal(30)
			end
		},
		{
			name = "SliceSeconds on this server (no human connected): idle budget when it is set, base budget when it is 0; bots do not count",
			func = function()
				local humans = 0

				for _, p in ipairs(player.GetAll()) do
					if not p:IsBot() then humans = humans + 1 end
				end

				if humans > 0 then return end -- a human on the test server: the rule is the pure one above

				set("navmeshng_navprep_ms_per_frame", 8)
				set("navmeshng_navprep_idle_ms_per_frame", 30)
				expect(NavMeshNG.SliceSeconds()).to.equal(0.030)
				set("navmeshng_navprep_idle_ms_per_frame", 0)
				expect(NavMeshNG.SliceSeconds()).to.equal(0.008)
				set("navmeshng_navprep_ms_per_frame", 12)
				expect(NavMeshNG.SliceSeconds()).to.equal(0.012)
			end
		},
		{
			name = "no permanent Think hook: reading the budget creates no hook",
			func = function()
				local before = table.Count(hook.GetTable().Think or {})
				NavMeshNG.SliceSeconds()
				expect(table.Count(hook.GetTable().Think or {})).to.equal(before)
			end
		},
	}
})
