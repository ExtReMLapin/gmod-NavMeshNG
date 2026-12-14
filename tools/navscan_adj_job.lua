-- NAVSCAN1 measure (2026-12-13): the kept neighbours of NavMeshNG.Nav.Adjacent against the engine's GetAdjacentAreas on a mesh built in Lua.
--   lua_job path=<worktree>\tools\navmesh\navscan_adj_job.lua clock=game timeout_s=600
-- Run on a FRESHLY GENERATED mesh (`navmeshng_nav_prepare generate replace`). For three start areas (5 %, 50 %, 95 % of the engine's list) it floods 800 areas (the travel reach of
-- sv_travel.lua) and runs Reinforce.NavReach with a limit of 4000 (the reach checks of sv_fallback.lua / sv_reinforce.lua) three ways: the engine's list (navmeshng_nav_adj_cache 0), the kept
-- list cold (the first flood fills it), the kept list warm (the second). It asserts that the three floods see the SAME areas in the SAME order. Also: GetAdjacentCount against the length of
-- every area's list (the check the kept list uses), the time to keep the neighbours of EVERY area (the most a flood can ever fill) and the memory that takes.
local cvars
include("navmeshng/sv_jobutil.lua")
cvars = NavMeshNG.JobUtil.Cvars()
local out = {}

local function flood(adjacent, area, limit)
	local order = {area:GetID()}
	local seen, queue, head = {[area:GetID()] = true}, {area}, 1

	while queue[head] and head <= limit do
		for _, n in ipairs(adjacent(queue[head])) do
			local nid = n:GetID()

			if not seen[nid] then
				seen[nid] = true
				queue[#queue + 1] = n
				order[#order + 1] = nid
			end
		end

		head = head + 1
	end

	return order
end

local ok, err = pcall(function()
	local all = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do if a:IsValid() then all[#all + 1] = a end end

	out.areas = #all

	-- 1. the count check the kept list relies on
	local bad = 0

	for _, a in ipairs(all) do
		if #a:GetAdjacentAreas() ~= a:GetAdjacentCount() then bad = bad + 1 end
	end

	out.count_mismatch = bad
	assert(bad == 0, bad .. " areas: GetAdjacentCount differs from the length of GetAdjacentAreas")
	job:yield()

	-- 2. floods
	out.floods = {}

	for _, k in ipairs({0.05, 0.5, 0.95}) do
		local a = all[math.floor(#all * k)]
		local row = {}

		cvars.Set("navmeshng_nav_adj_cache", "0")
		local t0 = SysTime()
		local base = flood(NavMeshNG.Nav.Adjacent, a, 800)
		row.reach800_engine_ms = (SysTime() - t0) * 1000
		t0 = SysTime()
		local baseReach = NavMeshNG.Reinforce.NavReach(a, all[math.floor(#all * 0.3)], NavMeshNG.Nav.Adjacent, 4000)
		row.navreach4000_engine_ms = (SysTime() - t0) * 1000

		cvars.Set("navmeshng_nav_adj_cache", "1")
		NavMeshNG.Nav.AdjacentFlush()
		t0 = SysTime()
		local cold = flood(NavMeshNG.Nav.Adjacent, a, 800)
		row.reach800_cold_ms = (SysTime() - t0) * 1000
		t0 = SysTime()
		local warm = flood(NavMeshNG.Nav.Adjacent, a, 800)
		row.reach800_warm_ms = (SysTime() - t0) * 1000
		NavMeshNG.Nav.AdjacentFlush()
		t0 = SysTime()
		local r1 = NavMeshNG.Reinforce.NavReach(a, all[math.floor(#all * 0.3)], NavMeshNG.Nav.Adjacent, 4000)
		row.navreach4000_cold_ms = (SysTime() - t0) * 1000
		t0 = SysTime()
		local r2 = NavMeshNG.Reinforce.NavReach(a, all[math.floor(#all * 0.3)], NavMeshNG.Nav.Adjacent, 4000)
		row.navreach4000_warm_ms = (SysTime() - t0) * 1000

		row.same_order = (table.concat(base, ",") == table.concat(cold, ",")) and (table.concat(base, ",") == table.concat(warm, ","))
		row.same_reach = (baseReach == r1) and (r1 == r2)
		out.floods[tostring(k)] = row
		assert(row.same_order, "the floods differ at " .. k)
		assert(row.same_reach, "NavReach differs at " .. k)
		job:yield()
	end

	-- 3. the whole mesh kept: time (ms) and memory (KB of the Lua heap before / after, a collectgarbage between)
	NavMeshNG.Nav.AdjacentFlush()
	collectgarbage()
	collectgarbage()
	local m0 = collectgarbage("count")
	local spent, held, t0 = 0, 0, SysTime()

	for i, a in ipairs(all) do
		held = held + #NavMeshNG.Nav.Adjacent(a)

		if i % 500 == 0 then
			spent = spent + (SysTime() - t0)
			job:yield()
			t0 = SysTime()
		end
	end

	out.keep_all_ms = (spent + SysTime() - t0) * 1000
	collectgarbage()
	out.keep_all_kb = collectgarbage("count") - m0
	out.keep_all_links = held
	NavMeshNG.Nav.AdjacentFlush()
end)

cvars.Restore()

if not ok then error(err, 0) end

return out
