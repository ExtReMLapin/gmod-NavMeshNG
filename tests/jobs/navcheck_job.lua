-- NV-13 / E11 (SOTA audit 2, K14): the check of the navmesh at load, on the real mesh of the map that is loaded. Run with gmod-mcp lua_job (realm server, timeout 300 s), on any map with
-- a navmesh (gm_construct and gm_fugu_lawson measured 2026-11-26).
--   1. the stock mesh is NOT reported (under 15 % wrong), and the whole check takes well under a second;
--   2. a mesh "built for another version of the map" IS reported: the same areas probed 300 u higher (what a mesh of another map version looks like: its floors are not where the
--      areas say) are over 15 % wrong, the report is one line in the console that names the counts and the convar;
--   3. navmeshng_nav_check 1: the check runs by itself (a timer, sliced) and leaves its result; at 0 it does not start;
--   4. the console command navmeshng_nav_check_now answers with the verdict line, fine mesh or not, then the runtime repair line and the sliver line (NM-18, NM-19) when they have something to say.
-- Errors on the first failed check; the probe seam, the print seam and the convar given back, also on a failure.

-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua")

local function check(cond, msg)
	if not cond then
		error("FAIL: " .. msg, 0)
	end
end

local NC = NavMeshNG.NavCheck
local out = {}
local cvars = NavMeshNG.JobUtil.Cvars()
local realProbe, realPrint = NC.State.Probe, NC.State.Print

local ok, err = pcall(function()
	cvars.Set("navmeshng_nav_check", "0")
	NC.Reset()

	-- 1. the stock mesh
	local t0 = SysTime()
	local res = NC.Run()
	local ms = (SysTime() - t0) * 1000
	out.stock = {res.areas, res.wrong, math.Round(res.percent, 2), res.corrupt, math.Round(ms, 1), res.reasons}
	check(res.areas == navmesh.GetNavAreaCount(), "1: the check saw " .. res.areas .. " areas of " .. navmesh.GetNavAreaCount())
	check(not res.corrupt, "1: the stock mesh of " .. game.GetMap() .. " is reported corrupt (" .. res.wrong .. " of " .. res.areas .. ")")
	check(res.percent < 10, "1: " .. res.percent .. " % of the stock mesh is wrong (the line is at 15 %, a stock mesh is expected far under it)")
	check(ms < 800, "1: the check took " .. ms .. " ms")

	-- 2. the same areas, probed 300 u higher
	NC.State.Probe = function(area)
		return realProbe(area, 300)
	end
	local printed = {}
	NC.State.Print = function(line)
		printed[#printed + 1] = line
	end
	local shifted = NC.Run()
	local line = NC.Report(shifted)
	out.shifted = {shifted.areas, shifted.wrong, math.Round(shifted.percent, 1), shifted.corrupt, line}
	check(shifted.corrupt, "2: the shifted mesh is not reported (" .. shifted.wrong .. " of " .. shifted.areas .. " wrong)")
	check(shifted.percent > 15, "2: only " .. shifted.percent .. " % of the shifted mesh is wrong")
	check(#printed == 1 and printed[1] == line, "2: the report printed " .. #printed .. " lines")
	check(string.find(line, tostring(shifted.wrong), 1, true) and string.find(line, "navmeshng_nav_check", 1, true), "2: the line does not name the count and the convar: " .. line)
	NC.State.Probe, NC.State.Print = realProbe, realPrint

	-- 3. the convar starts it by itself, sliced
	NC.Reset()
	check(NC.Start() == false and not timer.Exists("NavMeshNG navcheck"), "3: with the convar at 0 the check started")
	cvars.Set("navmeshng_nav_check", "1") -- switching it on starts the check at once (change callback)
	check(timer.Exists("NavMeshNG navcheck"), "3: with the convar at 1 no timer")
	job:wait(function() return NC.Result() ~= nil end, 20)
	check(NC.Result() ~= nil, "3: the sliced check left no result in 20 s")
	check(NC.Result().areas == res.areas and NC.Result().wrong == res.wrong, "3: the sliced check found " .. NC.Result().wrong .. " wrong, the direct one " .. res.wrong)
	check(not timer.Exists("NavMeshNG navcheck"), "3: the timer is still there")
	cvars.Set("navmeshng_nav_check", "0")

	-- 4. the console command
	local said = {}
	NC.State.Print = function(l) said[#said + 1] = l end
	RunConsoleCommand("navmeshng_nav_check_now")
	job:frames(3)
	NC.State.Print = realPrint
	out.command = said[1]
	-- the verdict line first, then (NM-18, NM-19) the line of the runtime repair and the line of the sliver pass when they have something to say: exactly those, no other line
	-- (the Print seam only sees the command's own lines, no other addon's; the job counted one line only before NM-18 / NM-19 existed)
	local wanted = 1 + ((NavMeshNG.NavRepair and NavMeshNG.NavRepair.Line()) and 1 or 0) + ((NavMeshNG.NavSliver and NavMeshNG.NavSliver.Line()) and 1 or 0)
	out.commandLines = #said
	check(#said == wanted and string.find(said[1], "navmeshng_nav_check", 1, true), "4: the command printed " .. #said .. " lines, expected " .. wanted .. " (the verdict, the repair line, the sliver line)")
	check(NavMeshNG.NavRepair == nil or not NavMeshNG.NavRepair.Line() or said[2] == NavMeshNG.NavRepair.Line(), "4: the second line is not the repair line")
end)

NC.State.Probe, NC.State.Print = realProbe, realPrint
cvars.Restore()
NC.Reset()

if not ok then
	error(tostring(err) .. "\n" .. util.TableToJSON(out), 0)
end

return out
