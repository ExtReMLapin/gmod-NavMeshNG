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
			name = "what is a wall for the red marks: a door never is, a sliding gate (func_movelinear: d1_canals_11, ep1_c17_01) neither, nor what is fixed to one (gm_late: the window of a door made its floor red for ever); a window in a wall is, and a train that stands there (d1_trainstation_06)",
			func = function()
				local function ent(class, parent)
					local e = {IsValid = function() return true end}
					for _, f in ipairs({"IsWorld", "IsPlayer", "IsNPC", "IsNextBot"}) do e[f] = function() return false end end
					e.GetClass = function() return class end
					e.GetParent = function() return parent or NULL end
					e.IsSolid, e.IsMarkedForDeletion, e.CreatedByMap = function() return true end, function() return false end, function() return false end

					return e
				end

				for _, door in ipairs({"prop_door_rotating", "func_door", "func_door_rotating", "func_movelinear", "momentary_door"}) do
					expect(NB.IsWall(ent(door))).to.beFalse()
					expect(NB.IsWall(ent("func_reflective_glass", ent(door)))).to.beFalse()
					expect(NB.IsWall(ent("func_brush", ent("func_brush", ent(door))))).to.beFalse()
				end

				expect(NB.IsWall(ent("func_reflective_glass"))).to.beTrue()
				expect(NB.IsWall(ent("func_brush", ent("func_brush")))).to.beTrue()
				expect(NB.IsWall(ent("func_tracktrain"))).to.beTrue()
				expect(NB.IsWall(game.GetWorld())).to.beTrue()
			end
		},
		{
			name = "BUG: the floor of an air duct 40 u high is no wall: its ceiling touched the test, so the floor under a grate that is broken stayed red for seconds (gm_born, 3438 5252 -168); a ceiling lower than a crouched body is one",
			func = function()
				local was, ceiling = util.TraceHull, nil
				util.TraceHull = function(t) t.output.StartSolid = t.start.z + t.maxs.z >= ceiling end

				local duct = {IsValid = function() return true end, GetSizeX = function() return 26 end, GetSizeY = function() return 13 end, GetCenter = function() return Vector(3438.5, 5252, -167.97) end}
				local got = {}

				for i, z in ipairs({-128, -131, -133}) do
					ceiling = z
					got[i] = NB.State.Test(duct)
				end

				util.TraceHull = was
				expect(got[1]).to.beFalse()
				expect(got[2]).to.beFalse()
				expect(got[3]).to.beTrue()
			end
		},
		{
			name = "the marks of a new mesh are found by our own test, whatever its size; the engine's command, which takes the window of a door for a wall, only when that test is off; a run over the mesh before is stopped",
			func = function()
				local asked, started, stopped = {}, {}, 0
				local command, schedule, after, cancel, count = RunConsoleCommand, NB.Schedule, NB.AfterMesh, NB.Cancel, navmesh.GetNavAreaCount
				local ok, err = pcall(function()
					RunConsoleCommand = function(c) asked[#asked + 1] = c end
					NB.Schedule = function(why) if not NB.Wanted() then return false end started[#started + 1] = why return true end
					NB.AfterMesh = function() end
					NB.Cancel = function() stopped = stopped + 1 end

					for _, n in ipairs({50, 20000}) do
						navmesh.GetNavAreaCount = function() return n end
						local stats = {}
						NavMeshNG.Require("NavGen").MarkBlocked(stats)
						expect(stats.blockedSliced).to.beTrue()
						expect(stats.blockedSkipped).to.beFalse()
						NB.Ask("restore")
					end

					expect(table.concat(started, " ")).to.equal("generate restore generate restore")
					expect(stopped).to.equal(4)
					expect(#asked).to.equal(0)

					setConvar("navmeshng_navgen_blocked_slice", "0")
					local stats = {}
					NavMeshNG.Require("NavGen").MarkBlocked(stats)
					expect(#asked).to.equal(0) -- too big for one frame
					expect(stats.blockedSkipped).to.beTrue()
					navmesh.GetNavAreaCount = function() return 50 end
					NavMeshNG.Require("NavGen").MarkBlocked(stats)
					expect(table.concat(asked, " ")).to.equal("nav_update_blocked")
				end)
				RunConsoleCommand, NB.Schedule, NB.AfterMesh, NB.Cancel, navmesh.GetNavAreaCount = command, schedule, after, cancel, count
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "after a new mesh the locked prop_door_rotating get the red of the game back (it marks when the lock turns, not when a mesh comes); the others are left alone",
			func = function()
				local log = {}

				local function door(name, locked, valid)
					return {IsValid = function() return valid ~= false end, GetInternalVariable = function(_, k) return k == "m_bLocked" and locked end, Fire = function(_, input) log[#log + 1] = name .. " " .. input end}
				end

				local was, timerWas = NB.State.Doors, NavMeshNG.SafeTimer
				local ok, err = pcall(function()
					NB.State.Doors = function(class) return class ~= "prop_door_rotating" and {} or {door("a", true), door("b", false), door("c", true, false), door("d", true)} end
					expect(NB.LockedDoors()).to.equal(2)
					expect(table.concat(log, ", ")).to.equal("a Lock, d Lock")

					-- with the func_nav_* marks off too
					setConvar("navmeshng_navgen_func_nav", "0")
					log = {}
					NavMeshNG.SafeTimer = function(_, _, _, fn) fn() end
					NB.AfterMesh("generate")
					expect(table.concat(log, ", ")).to.equal("a Lock, d Lock")
				end)
				NB.State.Doors, NavMeshNG.SafeTimer = was, timerWas
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "a mesh read by the game when the map loads: the red the window of a door left is taken off, any other stays (a wall, a locked door, an addon), and the locked doors get theirs; not for a mesh we made, nor with the convar at 0",
			func = function()
				local function area(id, blocked, attrs) local a = fakeArea(id, {blocked = blocked, attrs = attrs}) a.MarkAsUnblocked = function(s) s.freed = true end return a end

				local areas = {area(1, true), area(2, true), area(3, true, 268435456), area(4, true, 65536), area(5, false)}
				local fired = 0
				local function ent(class, children)
					return {IsValid = function() return true end, GetClass = function() return class end, GetChildren = function() return children or {} end, GetInternalVariable = function() return true end,
						WorldSpaceAABB = function() return Vector(0, 0, 0), Vector(10, 10, 10) end, Fire = function() fired = fired + 1 end}
				end

				local looked = 0
				local wasDoors, wasAreas, timerWas = NB.State.Doors, NB.State.AreasIn, NavMeshNG.SafeTimer
				local wait
				local ok, err = pcall(function()
					NavMeshNG.SafeTimer = function(_, delay, _, fn) wait = delay fn() end
					NB.State.Doors = function(class) return class == "prop_door_rotating" and {ent(class, {ent("func_brush", {ent("func_reflective_glass")})}), ent(class)} or {} end
					NB.State.AreasIn = function() looked = looked + 1 return areas end
					NB.State.Test = function(a) return a:GetID() == 2 end

					for _, source in ipairs({"generated", "cache", "restored"}) do hook.GetTable().NavMeshNG_MeshReady.navmeshng_navblocked({source = source}) end
					setConvar("navmeshng_navgen_blocked_slice", "0")
					hook.GetTable().NavMeshNG_MeshReady.navmeshng_navblocked({source = "loaded"})
					expect(looked + fired).to.equal(0)

					setConvar("navmeshng_navgen_blocked_slice", "1")
					hook.GetTable().NavMeshNG_MeshReady.navmeshng_navblocked({source = "loaded"})
					expect(wait).to.equal(2) -- the game marks 1.02 s after a cleanup
					expect(looked).to.equal(2) -- the brush and the glass it carries; a door with nothing on it asks for nothing
					expect(fired).to.equal(2)
					hook.GetTable().PostCleanupMap.navmeshng_navblocked() -- the doors are made again, and the marks with them
					expect(looked).to.equal(4)
					expect(fired).to.equal(4)
					local freed = {}
					for _, a in ipairs(areas) do freed[#freed + 1] = tostring(a.freed == true) end
					expect(table.concat(freed, " ")).to.equal("true false false false false")
				end)
				NB.State.Doors, NB.State.AreasIn, NavMeshNG.SafeTimer = wasDoors, wasAreas, timerWas
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "BUG: a sliding gate (func_movelinear) in a mesh the game read: the game takes the gate itself for a wall, not only what it carries; the red it left under both is taken off, what is in a wall stays",
			func = function()
				local function area(id) local a = fakeArea(id, {blocked = true}) a.MarkAsUnblocked = function(s) s.freed = true end return a end
				local under, beside, wall = area(1), area(2), area(3)
				local function ent(class, x, children)
					return {IsValid = function() return true end, GetClass = function() return class end, GetChildren = function() return children or {} end, WorldSpaceAABB = function() return Vector(x, 0, 0), Vector(x + 10, 10, 10) end}
				end
				local wasDoors, wasAreas = NB.State.Doors, NB.State.AreasIn
				local ok, err = pcall(function()
					NB.State.Doors = function(class) return class == "func_movelinear" and {ent(class, 0, {ent("func_brush", 1000)})} or {} end
					NB.State.AreasIn = function(lo) return lo.x < 500 and {under, wall} or {beside} end
					NB.State.Test = function(a) return a == wall end
					NB.Loaded()
					expect(under.freed).to.beTrue()
					expect(beside.freed).to.beTrue()
					expect(wall.freed).to.beNil()
				end)
				NB.State.Doors, NB.State.AreasIn = wasDoors, wasAreas
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "BUG: a locked door that opens shows green seconds later (gm_funkis, the padlock): the areas the game marks at a door are told the moment after, in one list; nothing changed: nothing told; an entity that is no such door is not looked at",
			func = function()
				local wasAreas, wasSoon, wasTell = NB.State.AreasIn, NB.State.Soon, NB.State.Changed
				local red, looked, later, told, lock = {}, 0, {}, {}, false
				local a, b = fakeArea(1), fakeArea(2)
				for i, area in ipairs({a, b}) do function area:IsBlocked() return red[i] == true end end
				red[1] = true
				local function door(class) return {IsValid = function() return true end, GetClass = function() return class end, WorldSpaceAABB = function() return Vector(), Vector(4, 48, 108) end, GetInternalVariable = function(_, n) return n == "m_bLocked" and lock end} end
				local locked, other = door("prop_door_rotating"), door("func_door")
				local input, gone = hook.GetTable().AcceptInput.navmeshng_navblocked_doors, hook.GetTable().EntityRemoved.navmeshng_navblocked_doors
				local function run() local f = later later = {} for _, fn in ipairs(f) do fn() end end

				local ok, err = pcall(function()
					NB.State.AreasIn = function() looked = looked + 1 return {a, b} end
					NB.State.Soon = function(fn) later[#later + 1] = fn end
					NB.State.Changed = function(areas) told[#told + 1] = areas end

					expect(input(other, "Unlock")).to.equal(nil)
					expect(looked).to.equal(0)
					input(locked, "Unlock")
					input(locked, "Open") -- the same moment: one look
					red[1] = false
					expect(#told).to.equal(0)
					run()
					expect(#told).to.equal(1)
					expect(#told[1]).to.equal(1)
					expect(told[1][1]).to.equal(a)
					input(locked, "Close")
					run()
					expect(#told).to.equal(1)
					gone(locked)
					run()
					expect(#told).to.equal(1)
					-- a locked door that is destroyed: the game has freed its floor before it says that the door goes
					lock = true
					red[2] = true
					gone(locked)
					run()
					expect(#told).to.equal(2)
					expect(#told[2]).to.equal(1)
					expect(told[2][1]).to.equal(a)
				end)
				NB.State.AreasIn, NB.State.Soon, NB.State.Changed = wasAreas, wasSoon, wasTell
				expect(ok and "" or tostring(err)).to.equal("")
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
