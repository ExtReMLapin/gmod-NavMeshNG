-- NAVSCAN1 measure (2026-12-13): the Lua path cost of the soldiers on a mesh built in Lua.
-- Run on a FRESHLY GENERATED mesh (`navmeshng_nav_prepare generate replace`, no save, no restart), server realm, any map:
--   lua_job path=<worktree>\tools\navmesh\navscan_cost_job.lua clock=game timeout_s=900 args={pairs=40, rounds=3}
-- For `pairs` random start/goal pairs (fixed seed) that the engine can route, times Path:Compute with
--   engine      no cost function (the engine's own cost: the floor)
--   lua_valid   the smallest Lua cost WITH `IsValid(from)` (what the soldier's cost did before NAVSCAN1)
--   lua_nil     the same with `if not from` (the engine gives nil at the start of a search, measured)
--   soldier     NavMeshNG.Nav.Compute (the soldier's own cost), with the convars of args.cvars set; args.soldier_off = {cvar=value} gives a second row `soldier_off` with those convars changed
-- and, once per variant, how many calls of IsValid(area) / GetAdjacentAreas the soldier's cost makes (a counting wrapper around the metatable methods).
-- The best of `rounds` is kept for each pair. Result: ms per path, calls per path, and the number of pairs whose `soldier` path equals the `soldier_off` one
-- (same segment count, same positions to 0.01 u, same length).

local A = job.args or {}
local PAIRS = A.pairs or 40
local ROUNDS = A.rounds or 3
local SEED = A.seed or 20261213

include("navmeshng/sv_jobutil.lua")
local cvars = NavMeshNG.JobUtil.Cvars()
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local out = {pairs = PAIRS, rounds = ROUNDS, areas = navmesh.GetNavAreaCount()}
local bot

local function cleanup()
	if IsValid(bot) then bot:Remove() end
	if p and savedPos then p:SetPos(savedPos) end
	cvars.Restore()
end

local function signature(path)
	local segs = path:GetAllSegments()
	local parts = {#segs, string.format("%.2f", path:GetLength())}

	for i = 1, #segs do
		local s = segs[i]
		parts[#parts + 1] = string.format("%d:%.2f,%.2f,%.2f", s.type, s.pos.x, s.pos.y, s.pos.z)
	end

	return table.concat(parts, "|")
end

local ok, err = pcall(function()
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)

	for name, value in pairs(A.cvars or {}) do cvars.Set(name, tostring(value)) end

	-- a mesh generated in Lua leaves a few NULL entries in the engine's list (40 of 33 709 measured): they are skipped (each IsValid here is outside the timed code)
	local areas = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:IsValid() then areas[#areas + 1] = a end end

	out.null_entries = navmesh.GetNavAreaCount() - #areas
	assert(#areas > 50, "no navmesh")
	math.randomseed(SEED)
	local pairsList = {}
	local tries = 0

	bot = NavMeshNG.API.Spawn(areas[1]:GetCenter() + Vector(0, 0, 4), Angle(0, 0, 0), {brain = false})
	job:frames(5)
	local path = Path("Follow")
	local UP = Vector(0, 0, 1)

	-- pairs the engine can route (an unreachable goal makes the search visit the whole mesh: it would be the only thing measured)
	while #pairsList < PAIRS and tries < PAIRS * 40 do
		tries = tries + 1
		local a, b = areas[math.random(#areas)], areas[math.random(#areas)]
		local d = a:GetCenter():Distance(b:GetCenter())

		if a ~= b and d > 600 and d < 4000 and not a:IsUnderwater() and not b:IsUnderwater() then
			bot:SetPos(a:GetCenter() + UP * 4)
			bot:ClearLastKnownArea()
			job:wait(function() return bot:GetLastKnownArea() ~= nil end, 1)
			path:Invalidate()

			if path:Compute(bot, b:GetCenter()) and path:GetLength() < 8000 then
				pairsList[#pairsList + 1] = {a:GetCenter(), b:GetCenter()}
			end

			if tries % 10 == 0 then job:progress(#pairsList, PAIRS, "pairs found") end
		end
	end

	out.pairs_found = #pairsList
	local calls, sink = 0, 0

	local function lua_valid(area, from, ladder, elev, length)
		calls = calls + 1
		if not IsValid(from) then return 0 end
		return (length > 0 and length or from:GetCenter():Distance(area:GetCenter())) + from:GetCostSoFar()
	end

	local function lua_nil(area, from, ladder, elev, length)
		calls = calls + 1
		if not from then return 0 end
		return (length > 0 and length or from:GetCenter():Distance(area:GetCenter())) + from:GetCostSoFar()
	end

	local variants = {{"engine"}, {"lua_valid", lua_valid}, {"lua_nil", lua_nil}, {"soldier"}}
	local offCvars = A.soldier_off

	if offCvars then variants[#variants + 1] = {"soldier_off"} end

	local acc, sigs = {}, {}

	for _, v in ipairs(variants) do acc[v[1]] = {total = 0, calls = 0, found = 0} sigs[v[1]] = {} end

	local saved = {}

	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1] + UP * 4)
		bot:ClearLastKnownArea()
		job:wait(function() return bot:GetLastKnownArea() ~= nil end, 1)

		-- the soldier's cost measures the free width of a link the first time it sees it, a few links a search (NavClear.lazy budget): a cold pair gives a different path on each of its first
		-- searches. Warm the pair with the soldier's own search until two in a row give the same path, so that the variants are compared on the same costs.
		bot.NavMeshNGRefusedLinks = nil
		local prevSig

		for _ = 1, 12 do
			path:Invalidate()
			local okw = NavMeshNG.Nav.Compute(bot, path, pr[2])
			local sw = okw and signature(path) or "none"

			if sw == prevSig then break end

			prevSig = sw
		end

		for _, v in ipairs(variants) do
			local name, fn = v[1], v[2]
			local best, bestCalls, found, sig = math.huge, 0, false, nil

			if name == "soldier_off" then
				for k, val in pairs(offCvars) do saved[k] = NavMeshNG.Cvar(k) cvars.Set(k, tostring(val)) end
			end

			for _ = 1, ROUNDS do
				bot.NavMeshNGRefusedLinks = nil -- the soldier's memory of the links it refused lately (PathJumps) would carry one variant's plan into the next
				path:Invalidate()
				calls = 0
				local t0 = SysTime()
				local okc

				if name == "soldier" or name == "soldier_off" then
					okc = NavMeshNG.Nav.Compute(bot, path, pr[2])
				elseif fn then
					okc = path:Compute(bot, pr[2], fn)
				else
					okc = path:Compute(bot, pr[2])
				end

				local dt = SysTime() - t0

				if dt < best then best, bestCalls, found = dt, calls, okc and true or false end

				sig = okc and signature(path) or "none"
			end

			if name == "soldier_off" then
				for k, val in pairs(saved) do cvars.Set(k, tostring(val)) end
			end

			local a = acc[name]
			a.total, a.calls, a.found = a.total + best, a.calls + bestCalls, a.found + (found and 1 or 0)
			sigs[name][i] = sig
		end

		if i % 10 == 0 then job:progress(i, #pairsList, "pairs timed") end
	end

	out.variants = {}

	for _, v in ipairs(variants) do
		local a = acc[v[1]]
		out.variants[v[1]] = {ms_per_path = a.total / #pairsList * 1000, found = a.found}
	end

	local lv = acc.lua_valid
	out.calls_per_path = lv.calls / #pairsList -- the A* expands what the Lua variants saw
	out.soldier_us_per_call = acc.soldier.total / lv.calls * 1e6

	if offCvars then
		local same = 0
		out.differ = {}

		for i = 1, #pairsList do
			if sigs.soldier[i] == sigs.soldier_off[i] then
				same = same + 1
			else
				local a, b = sigs.soldier[i], sigs.soldier_off[i]
				out.differ[#out.differ + 1] = {pair = i, head_on = string.sub(a, 1, 40), head_off = string.sub(b, 1, 40), len_on = #a, len_off = #b}
			end
		end

		out.paths_identical = same
	end

	out.sink = sink
end)

cleanup()

if not ok then error(err, 0) end

return out
