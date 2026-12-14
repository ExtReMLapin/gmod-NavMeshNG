-- NM-13 (agent fnav3, 2026-12-05): the engine's "blocked" marks of a mesh made in Lua above 10 000 areas, found by a SLICED Lua hull test (lua/navmeshng/navgen/sv_navblocked.lua) instead of the
-- console command nav_update_blocked (one frame of 6.6 s on 39 561 areas). Research read: (UpdateBlocked: the hull is MIN(size / 2 - 5, 16) wide, ignores doors
-- and breakables). GLuaTest format, server realm, one frame: the world is behind the seams
-- NB.State.Test / NB.State.Mark / NB.State.Clock, so the slicing, the marks and the stops are tested on fake areas; that the test agrees with the engine on real meshes and its frame times are
-- measured by tests/jobs/navblocked_job.lua.

local NB
local saved = {}
local real = {}

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[name] = saved[name] or c:GetString()
	c:SetString(value)
end

local function fakeArea(id, o)
	o = o or {}
	local a = {marked = false, attrs = o.attrs or 0, removed = nil}

	function a:GetID() return id end
	function a:IsValid() return o.invalid ~= true end
	function a:GetSizeX() return o.sx or 25 end
	function a:GetSizeY() return o.sy or 25 end
	function a:IsBlocked() return o.blocked == true end
	function a:GetAttributes() return self.attrs end
	function a:MarkAsBlocked()
		self.marked = true
		self.attrs = bit.bor(self.attrs, 65536)
	end
	function a:RemoveAttributes(bits)
		self.removed = bits
		self.attrs = bit.band(self.attrs, bit.bnot(bits))
	end

	return a
end

return ({
	groupName = "NavMeshNG sliced blocked marks (server)",
	beforeAll = function()
		NB = NavMeshNG.NavBlocked
		real.Test, real.Mark, real.Clock, real.Count = NB and NB.State.Test, NB and NB.State.Mark, NB and NB.State.Clock, NB and NB.State.Count
	end,
	beforeEach = function()
		setConvar("navmeshng_navprep_idle_ms_per_frame", "0") -- NAVSPEED3: no idle budget (a test server has no human): the cases are about the 8 ms of navmeshng_navprep_ms_per_frame
	end,
	afterEach = function()
		if NB then
			NB.Cancel()
			NB.State.Test, NB.State.Mark, NB.State.Clock, NB.State.Count = real.Test, real.Mark, real.Clock, real.Count
		end

		for name, v in pairs(saved) do
			GetConVar(name):SetString(v)
		end

		saved = {}
	end,
	cases = {
		{
			name = "NM-13 the module and its convar exist, navmeshng_navgen_blocked_slice defaults to 1 (a defect: the marks were lost above 10 000 areas)",
			func = function()
				expect(NB).to.exist()
				expect(GetConVar("navmeshng_navgen_blocked_slice")).to.exist()
				expect(GetConVar("navmeshng_navgen_blocked_slice"):GetDefault()).to.equal("1")
			end
		},
		{
			name = "NM-13 Hull: half width MIN(size / 2 - 5, 16) as the engine's UpdateBlocked (25 u -> 7.5, 15 u -> 2.5, 100 u -> 16), never below 0.5",
			func = function()
				local x, y = NB.Hull(fakeArea(1, {sx = 25, sy = 15}))
				expect(x).to.equal(7.5)
				expect(y).to.equal(2.5)
				x, y = NB.Hull(fakeArea(1, {sx = 100, sy = 40}))
				expect(x).to.equal(16)
				expect(y).to.equal(15)
				x, y = NB.Hull(fakeArea(1, {sx = 6, sy = 0}))
				expect(x).to.equal(0.5)
				expect(y).to.equal(0.5)
			end
		},
		{
			name = "NM-13 Start: nothing at 0; the run tests every area, marks only the blocked ones (the NAV_BLOCKER bit the engine's own marks never carry is taken off again), skips an area already blocked, and ends with the counts",
			func = function()
				local areas = {}

				for i = 1, 10 do areas[i] = fakeArea(i, {blocked = i == 9, attrs = i == 8 and 65536 or 0}) end

				local blocked = {[2] = true, [5] = true, [8] = true, [9] = true}
				local tested = {}
				local clock = 0

				NB.State.Test = function(a)
					expect(type(a.GetID)).to.equal("function")
					tested[#tested + 1] = a:GetID()

					return blocked[a:GetID()] == true
				end
				NB.State.Clock = function() clock = clock + 0.0005 return clock end
				NB.State.Count = function() return 10 end

				setConvar("navmeshng_navgen_blocked_slice", "0")
				expect((NB.Start(areas, {}, function() end))).to.beFalse()
				expect(#tested).to.equal(0)

				setConvar("navmeshng_navgen_blocked_slice", "1")
				setConvar("navmeshng_navprep_ms_per_frame", "1") -- 1 ms a frame, 0.5 ms a clock reading: two areas a frame
				local result
				expect((NB.Start(areas, {every = 1}, function(res) result = res end))).to.beTrue()
				expect(NB.Busy()).to.beTrue()
				expect((NB.Start(areas, {}, function() end))).to.beFalse() -- one run at a time
				expect(#tested).to.equal(0) -- nothing before the first frame

				local frames = 0

				while NB.Busy() and frames < 100 do
					NB.Step()
					frames = frames + 1
				end

				expect(NB.Busy()).to.beFalse()
				expect(frames > 1).to.beTrue() -- sliced over several frames
				expect(result).to.exist()
				expect(result.tested).to.equal(9) -- the area already blocked is not tested
				expect(result.marked).to.equal(3)
				expect(result.skipped).to.equal(1)
				expect(areas[2].marked).to.beTrue()
				expect(areas[5].marked).to.beTrue()
				expect(areas[3].marked).to.beFalse()
				expect(areas[2].removed).to.equal(65536) -- the engine's own mark has no NAV_BLOCKER bit
				expect(areas[8].marked).to.beTrue()
				expect(areas[8].removed).to.beNil() -- the area had the bit before: it stays
				expect(areas[9].marked).to.beFalse()
			end
		},
		{
			name = "NM-13 Step: a frame never works past the budget (navmeshng_navprep_ms_per_frame) and the work resumes where it stopped",
			func = function()
				local areas = {}

				for i = 1, 40 do areas[i] = fakeArea(i) end

				local clock = 0
				local perFrame, counted = {}, 0

				NB.State.Test = function() counted = counted + 1 clock = clock + 0.001 return false end -- each test costs 1 ms
				NB.State.Clock = function() return clock end
				NB.State.Count = function() return 40 end
				setConvar("navmeshng_navprep_ms_per_frame", "4")

				local result
				NB.Start(areas, {every = 1}, function(res) result = res end)

				local frames = 0

				while NB.Busy() and frames < 100 do
					local before = counted
					NB.Step()
					perFrame[#perFrame + 1] = counted - before
					clock = clock + 0.02 -- the rest of the frame
					frames = frames + 1
				end

				expect(result.tested).to.equal(40)

				for _, n in ipairs(perFrame) do
					expect(n <= 5).to.beTrue() -- 4 ms budget, 1 ms a test: at most 4 plus the one that crosses the line
				end

				expect(frames >= 8).to.beTrue()
			end
		},
		{
			name = "NM-13 a mesh replaced under the run (fewer areas than at the start) stops it with a reason and touches nothing more",
			func = function()
				local areas = {}

				for i = 1, 6 do areas[i] = fakeArea(i) end

				local count = 6
				local clock = 0
				local calls = 0

				NB.State.Test = function() calls = calls + 1 clock = clock + 0.01 return true end
				NB.State.Clock = function() return clock end
				NB.State.Count = function() return count end
				setConvar("navmeshng_navprep_ms_per_frame", "10")

				local result, why
				NB.Start(areas, {every = 1}, function(res, reason) result, why = res, reason end)
				NB.Step()
				local before = calls
				count = 2
				NB.Step()
				expect(result).to.beNil()
				expect(why).to.exist()
				expect(calls).to.equal(before)
				expect(NB.Busy()).to.beFalse()
			end
		},
		{
			name = "NM-13 Mark: an area given a mark by hand keeps working; an invalid area is skipped without an error",
			func = function()
				local a = fakeArea(1)
				NB.Mark(a)
				expect(a.marked).to.beTrue()
				expect(a.removed).to.equal(65536)
				expect(NB.State.Test(fakeArea(2, {invalid = true}))).to.beFalse()
			end
		}
	}
})
