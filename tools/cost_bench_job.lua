-- COST BENCH (wv6, 2026-11-26; SOTA audit rows E2 / E3 / C13): what does Lua code cost INSIDE the engine's A*? ( left it "UNMEASURED":
-- "maybe 1000 to 5000 expansions per path, about 1 us each; benchmark before trusting".) Read-only, server realm, any map with a navmesh.
--
-- For `pairs` random start/goal pairs (fixed seed) of nav areas, a non-thinking soldier (NavMeshNG.API.Spawn {brain = false}) is put at the start and
-- `Path("Follow"):Compute(bot, goal, cost)` is timed (SysTime around the call) with each cost function below, `rounds` times, the minimum of the rounds kept (the
-- machine is shared). The cost function is called once per area the A* expands (the "calls" column).
--   engine      no cost function: the engine's own C++ cost (the floor of the measure)
--   lua_min     function(area, from, ladder, elev, length): the smallest Lua cost (length + from:GetCostSoFar())
--   lua_attr    + from:GetAttributes() / area:GetAttributes() per call (an engine call each)
--   lua_attr_c  + the attributes read once per area id into a table (GetID call + table lookup per call)
--   lua_clr     + one lookup in a clearance table keyed from * 16777216 + to (what NG.MakeCostFunc does: two GetID calls, a multiply, a table read)
--   soldier     the soldier's own cost (NavMeshNG.Nav.Compute = pathCost of soldier/sv_nav.lua), with every convar of the batch as set by args.cvars
-- and then the price of annotating the LINKS of the loaded mesh with a free width (NavMeshNG.NavClear, when the addon has it): every link, time and traces.
-- Run: lua_job path=<worktree>\tools\navmesh\cost_bench_job.lua args={pairs=120, rounds=3, cvars={navmeshng_nav_attributes=1}} timeout_s=900
-- Returns microseconds per call and milliseconds per path; the numbers go

local A = job.args or {}
local PAIRS = A.pairs or 120
local ROUNDS = A.rounds or 3
local SEED = A.seed or 20261126

include("navmeshng/sv_jobutil.lua")
local cvars = NavMeshNG.JobUtil.Cvars()
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local out = {pairs = PAIRS, rounds = ROUNDS, variants = {}}
local bot

local function cleanup()
	if IsValid(bot) then bot:Remove() end
	if p and savedPos then p:SetPos(savedPos) end
	cvars.Restore()
end

local ok, err = pcall(function()
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)

	for name, value in pairs(A.cvars or {}) do
		cvars.Set(name, tostring(value))
	end

	local areas = navmesh.GetAllNavAreas()
	assert(#areas > 50, "no navmesh")
	out.areas = #areas
	math.randomseed(SEED)
	local pairsList = {}

	while #pairsList < PAIRS do
		local a, b = areas[math.random(#areas)], areas[math.random(#areas)]
		local d = a:GetCenter():Distance(b:GetCenter())

		if a ~= b and d > 600 and d < 4000 and not a:IsUnderwater() and not b:IsUnderwater() then
			pairsList[#pairsList + 1] = {a:GetCenter(), b:GetCenter()}
		end
	end

	bot = NavMeshNG.API.Spawn(pairsList[1][1], Angle(0, 0, 0), {brain = false})
	job:frames(5)
	local loco = bot.loco
	local calls = 0
	local attrTable = {}
	local clr = {}

	for _, a in ipairs(areas) do
		local id = a:GetID()
		attrTable[id] = a:GetAttributes()
		-- a fake table with an entry for about every third link: the cost of the lookup does not depend on what is in it
		for _, n in ipairs(a:GetAdjacentAreas()) do
			if (id + n:GetID()) % 3 == 0 then clr[id * 16777216 + n:GetID()] = 40 end
		end
	end

	local function lua_min(area, from, ladder, elev, length)
		calls = calls + 1
		if not IsValid(from) then return 0 end
		return (length > 0 and length or from:GetCenter():Distance(area:GetCenter())) + from:GetCostSoFar()
	end

	local sink = 0

	local function lua_attr(area, from, ladder, elev, length)
		calls = calls + 1
		if not IsValid(from) then return 0 end
		sink = sink + area:GetAttributes()
		return (length > 0 and length or from:GetCenter():Distance(area:GetCenter())) + from:GetCostSoFar()
	end

	local function lua_attr_c(area, from, ladder, elev, length)
		calls = calls + 1
		if not IsValid(from) then return 0 end
		sink = sink + (attrTable[area:GetID()] or 0)
		return (length > 0 and length or from:GetCenter():Distance(area:GetCenter())) + from:GetCostSoFar()
	end

	local function lua_clr(area, from, ladder, elev, length)
		calls = calls + 1
		if not IsValid(from) then return 0 end
		local c = clr[from:GetID() * 16777216 + area:GetID()]
		local len = length > 0 and length or from:GetCenter():Distance(area:GetCenter())
		return (c and c < 26 and len * 10 or len) + from:GetCostSoFar()
	end

	local variants = {
		{"engine", nil},
		{"lua_min", lua_min},
		{"lua_attr", lua_attr},
		{"lua_attr_c", lua_attr_c},
		{"lua_clr", lua_clr}
	}

	local path = Path("Follow")
	local UP = Vector(0, 0, 1)
	local names = {}

	for _, v in ipairs(variants) do names[#names + 1] = v[1] end

	names[#names + 1] = "soldier"
	local fns = {}

	for _, v in ipairs(variants) do fns[v[1]] = v[2] end

	local acc = {}

	for _, n in ipairs(names) do acc[n] = {total = 0, calls = 0, found = 0} end

	-- the clearance table is warm before the timing (the timer of the addon would have done it): the cost of the lookup is what is measured, not the first measuring
	if NavMeshNG.NavClear and (NavMeshNG.Cvar("navmeshng_nav_link_clearance") or 0) > 0 then
		NavMeshNG.NavClear.AnnotateAll(60000)
	end

	-- one pair at a time (the soldier is put there and the engine told), every variant `rounds` times on it, the best round of each kept: the variants see the same machine load
	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1] + UP * 4)
		bot:ClearLastKnownArea()
		job:wait(function() return bot:GetLastKnownArea() ~= nil end, 1)

		for _, name in ipairs(names) do
			local fn = fns[name]
			local best, bestCalls, found = math.huge, 0, false

			for _ = 1, ROUNDS do
				path:Invalidate()
				calls = 0
				local t0 = SysTime()
				local okc

				if name == "soldier" then
					okc = NavMeshNG.Nav.Compute(bot, path, pr[2])
				elseif fn then
					okc = path:Compute(bot, pr[2], fn)
				else
					okc = path:Compute(bot, pr[2])
				end

				local dt = SysTime() - t0

				if dt < best then best, bestCalls, found = dt, calls, okc and true or false end
			end

			local a = acc[name]
			a.total, a.calls, a.found = a.total + best, a.calls + bestCalls, a.found + (found and 1 or 0)
		end

		if i % 10 == 0 then job:progress(i, #pairsList, "pairs") end
	end

	for _, name in ipairs(names) do
		local a = acc[name]
		out.variants[name] = {ms_per_path = a.total / PAIRS * 1000, calls_per_path = a.calls / PAIRS, us_per_call = a.calls > 0 and a.total / a.calls * 1e6 or nil, found = a.found}
	end

	-- the soldier's own cost does not count its calls (they are in the engine's loop): the A* expands what the Lua variants saw
	out.variants.soldier.calls_per_path = out.variants.lua_min.calls_per_path
	out.variants.soldier.us_per_call = out.variants.soldier.ms_per_path * 1000 / out.variants.lua_min.calls_per_path
	out.sink = sink

	if NavMeshNG.NavClear and NavMeshNG.NavClear.AnnotateAll then
		NavMeshNG.NavClear.Reset()
		local t0 = SysTime()
		local stats = NavMeshNG.NavClear.AnnotateAll(A.annotate_budget_ms or 5000)
		out.annotate = {seconds = SysTime() - t0, stats = stats}
	end
end)

cleanup()

if not ok then error(err, 0) end

return out
