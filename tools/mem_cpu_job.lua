-- MEM-1 item 4: the CPU per tick of the navmesh structures that live while soldiers play (sv_navclear: the clearance of the links in the path cost; sv_navattrs and
-- sv_navflags: the attributes, CLIFF, func_nav_* in the path cost and the moves; sv_rooms: the room model of the search), at 40 soldiers. gm_construct, realm server.
--   lua_job path=<worktree>\tools\navmesh\mem_cpu_job.lua timeout_s=600 args={n = 40, seconds = 15, reps = 2}
-- Interleaved variants (off = every one of those convars at 0, on = all on), NavMeshNG.Bench.Run (sv_bench.lua) for the soldiers' own time, and a clock around each function of
-- those modules that the soldiers call (calls, ms per second of game time). Every convar is put back.
include("navmeshng/sv_bench.lua")
local A = (job and job.args) or {}
local n, seconds, reps = A.n or 40, A.seconds or 15, A.reps or 2
local CVARS = {navmeshng_nav_link_clearance = 1, navmeshng_nav_attributes = 1, navmeshng_nav_cliff = 1, navmeshng_nav_func_cost = 1, navmeshng_nav_stairs = 1, navmeshng_nav_speed_flags = 1, navmeshng_rooms = 1, navmeshng_search_two_pass = 1}
local saved = {}
for c in pairs(CVARS) do saved[c] = GetConVar(c):GetString() end
local function set(on)
	for c, v in pairs(CVARS) do RunConsoleCommand(c, on and tostring(v) or "0") end
end

local FUNCS = {{"NavClear", "Cost"}, {"NavClear", "Prepare"}, {"NavAttrs", "AreaMul"}, {"NavAttrs", "Prepare"}, {"NavFlags", "AreaMul"}, {"NavFlags", "Prepare"},
	{"NavFlags", "Step"}, {"NavFlags", "Apply"}, {"Rooms", "Of"}, {"Rooms", "Ensure"}}
local clock, originals = {}, {}
local function wrapAll()
	for _, f in ipairs(FUNCS) do
		local t = NavMeshNG[f[1]]
		local orig = t and t[f[2]]
		if orig then
			local k = f[1] .. "." .. f[2]
			clock[k] = clock[k] or {s = 0, calls = 0}
			local c = clock[k]
			originals[#originals + 1] = {t, f[2], orig}
			t[f[2]] = function(...)
				local t0 = SysTime()
				local a, b, d = orig(...)
				c.s, c.calls = c.s + SysTime() - t0, c.calls + 1
				return a, b, d
			end
		end
	end
end
local function unwrapAll()
	for _, o in ipairs(originals) do o[1][o[2]] = o[3] end
	originals = {}
end

local ply = player.GetAll()[1]
local god = ply:HasGodMode()
ply:GodEnable()
local rows = {}
for r = 1, reps do
	for _, on in ipairs(r % 2 == 1 and {false, true} or {true, false}) do
		set(on)
		job:frames(5)
		clock = {}
		wrapAll()
		local t0 = SysTime()
		NavMeshNG.Bench.Run(n, true, seconds)
		job:wait(function() return NavMeshNG.Bench.Done end, seconds + 40)
		unwrapAll()
		local res = NavMeshNG.Bench.Result
		local fn = {}
		for k, c in pairs(clock) do fn[k] = {calls = c.calls, msPerSecond = math.Round(c.s * 1000 / res.seconds, 3)} end
		rows[#rows + 1] = {on = on, rep = r, msPerSecond = math.Round(res.msPerSecond, 2), parts = res.parts, funcs = fn, ticks = res.ticks, seconds = math.Round(res.seconds, 1)}
		if NavMeshNG.NavClear then NavMeshNG.NavClear.Reset() end
		job:sleep(1)
	end
end
for c, v in pairs(saved) do RunConsoleCommand(c, v) end
if not god then ply:GodDisable() end
local mean = {on = 0, off = 0}
for _, r in ipairs(rows) do mean[r.on and "on" or "off"] = mean[r.on and "on" or "off"] + r.msPerSecond / reps end
return {map = game.GetMap(), n = n, rows = rows, meanMsPerSecond = mean, tickInterval = engine.TickInterval()}
