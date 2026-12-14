-- NV-13 / E11 (SOTA audit 2, K14): the check of the navmesh at map load (lua/navmeshng/sv_navcheck.lua). GLuaTest format, server realm, one frame. The world is behind the seam
-- NC.State.Probe(area) -> {buried, outside, off}, so the rules are tested on fake areas; the real meshes are checked by tests/jobs/navcheck_job.lua.
-- Research read: s.1 (Navmesh Optimizer navmeshIsCorrupted: more than 15 % of the areas outside the world), research-online.md findings 6 and 13.

local NC
local saved = {}
local real = {}

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[name] = saved[name] or c:GetString()
	c:SetString(value)
end

local function fake(id)
	local a = {}
	function a:GetID() return id end
	function a:IsValid() return true end

	return a
end

local function meshOf(n)
	local list = {}

	for i = 1, n do
		list[i] = fake(i)
	end

	return list
end

return ({
	groupName = "NavMeshNG navmesh check at load (server)",
	beforeAll = function()
		NC = NavMeshNG.NavCheck
		real.Probe, real.Areas = NC.State.Probe, NC.State.Areas
	end,
	beforeEach = function()
		-- 2026-11-27 (owner decision): the group 3 features are ON by default now; this file was written with them off: its setup says so (restored by afterEach)
		setConvar("navmeshng_nav_check", "0")
		NC.Reset()
	end,
	afterEach = function()
		NC.Reset()
		NC.State.Probe, NC.State.Areas = real.Probe, real.Areas

		for name, v in pairs(saved) do
			GetConVar(name):SetString(v)
		end

		saved = {}
	end,
	cases = {
		{
			name = "E11: the module and its convar exist, ON by default (1; owner decision 2026-11-27, was 0), off when set to 0",
			func = function()
				expect(NC).to.beA("table")
				expect(GetConVar("navmeshng_nav_check"):GetDefault()).to.equal("1")
				setConvar("navmeshng_nav_check", "0")
				expect(NC.Enabled()).to.beFalse()
				setConvar("navmeshng_nav_check", "1")
				expect(NC.Enabled()).to.beTrue()
			end
		},
		{
			name = "E11 Wrong: an area outside the world, buried, or farther than 48 u from the floor under its centre is wrong; a well placed one, or one a few units off, is not",
			func = function()
				expect(NC.Wrong({buried = false, outside = false, off = 0})).to.beNil()
				expect(NC.Wrong({buried = false, outside = false, off = 20})).to.beNil()
				expect(NC.Wrong({buried = false, outside = false, off = 48})).to.beNil()
				expect(NC.Wrong({buried = false, outside = false, off = 49})).to.equal("far")
				expect(NC.Wrong({buried = false, outside = false, off = nil})).to.equal("far") -- no floor at all under it
				expect(NC.Wrong({buried = true, outside = false, off = 0})).to.equal("buried")
				expect(NC.Wrong({buried = false, outside = true, off = 0})).to.equal("outside")
				expect(NC.Wrong({buried = true, outside = true, off = 99})).to.equal("outside") -- the first reason is kept
			end
		},
		{
			name = "E11 Verdict: corrupt above 15 % of the areas, not at exactly 15 %, and never for a mesh of fewer than 20 areas",
			func = function()
				local v = NC.Verdict(200, 31)
				expect(v.corrupt).to.beTrue()
				expect(v.percent).to.aboutEqual(15.5, 0.01)
				expect(NC.Verdict(200, 30).corrupt).to.beFalse()
				expect(NC.Verdict(200, 0).corrupt).to.beFalse()
				expect(NC.Verdict(10, 9).corrupt).to.beFalse()
				expect(NC.Verdict(0, 0).percent).to.equal(0)
			end
		},
		{
			name = "E11 Line: one line that names the counts, the percent, the convar and the likely cause; nothing for a mesh that is fine",
			func = function()
				local line = NC.Line({areas = 400, wrong = 100, percent = 25, corrupt = true, reasons = {far = 60, buried = 40}})
				expect(type(line)).to.equal("string")
				expect(string.find(line, "100", 1, true)).to.exist()
				expect(string.find(line, "400", 1, true)).to.exist()
				expect(string.find(line, "25", 1, true)).to.exist()
				expect(string.find(line, "navmeshng_nav_check", 1, true)).to.exist()
				expect(string.find(line, "\n", 1, true)).to.beNil()
				expect(NC.Line({areas = 400, wrong = 5, percent = 1.25, corrupt = false, reasons = {}})).to.beNil()
			end
		},
		{
			name = "E11 Run: counts the wrong areas of a fake mesh through the probe, with the reason of each, and finds 20 of 100 corrupt",
			func = function()
				NC.State.Areas = function() return meshOf(100) end
				NC.State.Probe = function(area)
					assert(area.GetID, "the probe is given an area")
					local id = area:GetID()

					return {buried = id <= 5, outside = id > 5 and id <= 10, off = id > 10 and id <= 20 and 200 or 0}
				end
				local res = NC.Run()
				expect(res.areas).to.equal(100)
				expect(res.wrong).to.equal(20)
				expect(res.reasons.buried).to.equal(5)
				expect(res.reasons.outside).to.equal(5)
				expect(res.reasons.far).to.equal(10)
				expect(res.corrupt).to.beTrue()
				expect(NC.Result()).to.equal(res)
			end
		},
		{
			name = "E11 Run: 10 of 100 wrong is not corrupt, and Report prints nothing",
			func = function()
				NC.State.Areas = function() return meshOf(100) end
				NC.State.Probe = function(area) return {buried = area:GetID() <= 10, outside = false, off = 0} end
				local res = NC.Run()
				expect(res.wrong).to.equal(10)
				expect(res.corrupt).to.beFalse()
				expect(NC.Report(res)).to.beNil()
			end
		},
		{
			name = "E11 Report: a corrupt mesh is reported with ONE console line (returned, and printed)",
			func = function()
				NC.State.Areas = function() return meshOf(100) end
				NC.State.Probe = function(area) return {buried = false, outside = area:GetID() <= 40, off = 0} end
				local printed = {}
				local realMsg = NC.State.Print
				NC.State.Print = function(line) printed[#printed + 1] = line end
				local res = NC.Run()
				local line = NC.Report(res)
				NC.State.Print = realMsg
				expect(type(line)).to.equal("string")
				expect(#printed).to.equal(1)
				expect(printed[1]).to.equal(line)
				expect(string.find(line, "40", 1, true)).to.exist()
			end
		},
		{
			name = "E11 Start: with the convar at 0 nothing runs; with it at 1 the check is sliced in a timer; a second Start does nothing while it runs",
			func = function()
				NC.State.Areas = function() return meshOf(10) end
				NC.State.Probe = function() return {buried = false, outside = false, off = 0} end
				expect(NC.Start()).to.beFalse()
				expect(timer.Exists("NavMeshNG navcheck")).to.beFalse()
				setConvar("navmeshng_nav_check", "1") -- switching it on starts the check at once (change callback)
				expect(timer.Exists("NavMeshNG navcheck")).to.beTrue()
				expect(NC.Start()).to.beFalse() -- already running
				NC.Reset()
				expect(NC.Start()).to.beTrue()
				expect(timer.Exists("NavMeshNG navcheck")).to.beTrue()
				NC.Reset()
				expect(timer.Exists("NavMeshNG navcheck")).to.beFalse()
			end
		}
	}
})
