-- FNAVHIDE (owner, 2026-11-27: the next map has no engine navmesh, OUR generator builds it, and fofficial proved it makes 0 hiding spots).
-- The module NavMeshNG.NavHiding (lua/navmeshng/navgen/sv_navhiding.lua, the Lua port of the engine's CNavArea::ComputeHidingSpots) must run after EVERY mesh of ours: the generator
-- (NP.Generate / NP.Start, navmeshng_nav_prepare generate [replace], the automatic fallback), a mesh read back from data/navmeshng_nav (NP.ApplySnapshot: the JSON keeps no spots), the
-- node-graph fallback (NF.Ensure) and navmeshng_nav_restore of a backup with no spot. Behind navmeshng_navgen_hiding_spots (default 1), time-sliced (a Think hook that lives only while
-- it runs, the budget of navmeshng_navprep_ms_per_frame), with its own phase in the progress bar. GLuaTest format, server realm, one frame, MADE-UP areas (a fake area is a table
-- with the methods the module calls); the real geometry (the spots a real mesh gets, Brain.HidingNear) is in tests/jobs/navhiding_wire_job.lua.

local HD, NP, NF, NS, NPG

local savedCvars = {}
local savedFns = {}

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function stub(tbl, key, fn)
	savedFns[#savedFns + 1] = {tbl, key, tbl[key]}
	tbl[key] = fn
end

-- a flat room [0, size]^2 at height 0, walled all round: the generator's world seam (as tests/sv_navprep_test.lua)
local function room(size)
	local W = {}

	local function inside(x, y, margin)
		return x - margin >= 0 and x + margin <= size and y - margin >= 0 and y + margin <= size
	end

	function W.floor(x, y, zHint)
		if inside(x, y, 0) and zHint >= -64 and zHint <= 20 then return 0 end

		return nil
	end

	function W.below(x, y, zFrom)
		if inside(x, y, 0) and zFrom >= 0 then return 0, true end

		return nil, "none"
	end

	function W.fits(x, y, z) return inside(x, y, 13) and z == 0 end
	function W.sweep(ax, ay, az, bx, by, bz) return W.fits(ax, ay, az) and W.fits(bx, by, bz) end

	return W
end

-- a fake nav area: the spots it holds, checked arguments (a stub must verify what it is given)
local function fakeArea(id)
	local a = {id = id, spots = {}}

	function a:GetID() return self.id end
	function a:GetCenter() return Vector(self.id * 100, 0, 0) end
	function a:GetAdjacentAreas() return {} end
	function a:GetAdjacentCount() return 0 end
	-- what NavCarry.Take reads on a replaced mesh (fmatrix): a real area always answers these, a made-up one did not (setup only, no assertion changed, 2026-11-27)
	function a:GetPlace() return "" end
	function a:GetAttributes() return 0 end
	function a:GetLadders() return {} end
	-- what NavProps.MarkInside reads when the pass of the obstacles starts inside a case (a fresh map: no pass ran before): the 4 corners of a made-up square (setup only, no assertion changed, 2026-12-06)
	function a:GetCorner(i) return self:GetCenter() + ({Vector(-10, -10, 0), Vector(10, -10, 0), Vector(10, 10, 0), Vector(-10, 10, 0)})[(i % 4) + 1] end

	function a:GetHidingSpots(mask)
		assert(isnumber(mask), "GetHidingSpots takes a bit mask")
		local list = {}

		for _, s in ipairs(self.spots) do
			if bit.band(s[2], mask) ~= 0 then list[#list + 1] = s[1] end
		end

		return list
	end

	function a:AddHidingSpot(pos, flags)
		assert(isvector(pos), "AddHidingSpot takes a vector")
		assert(isnumber(flags), "AddHidingSpot takes the kind")
		self.spots[#self.spots + 1] = {pos, flags}
	end

	return a
end

local function fakeAreas(n)
	local list = {}

	for i = 1, n do list[i] = fakeArea(i) end

	return list
end

-- the engine's rule is replaced by a fixed answer: one spot in cover per area (the test is the wiring, the rule has its own proof)
local function stubCompute()
	local calls = 0

	stub(HD, "Compute", function(a)
		assert(istable(a) and a.id, "Compute takes an area")
		calls = calls + 1

		return {{Vector(a.id, 0, 0), 1}}
	end)

	return function() return calls end
end

-- a clock that moves 1 ms every time it is read
local function fakeClock()
	local t = 1000

	return function()
		t = t + 0.001

		return t
	end
end

local function drain(limit)
	local frames = 0

	while HD.Busy() and frames < (limit or 300) do
		HD.Step()
		frames = frames + 1
	end

	return frames
end

return ({
	groupName = "NavMeshNG hiding spots wired after OUR mesh (FNAVHIDE, server)",
	beforeEach = function()
		HD = NavMeshNG.NavHiding
		setCvar("navmeshng_navprep_idle_ms_per_frame", "0") -- NAVSPEED3: no idle budget (a test server has no human): the cases are about the 8 ms of navmeshng_navprep_ms_per_frame
		NP = NavMeshNG.NavPrep
		NF = NavMeshNG.NavFallback
		NS = NavMeshNG.NavSave
		NPG = NavMeshNG.NavProgress
	end,
	afterEach = function()
		if HD and HD.Cancel then HD.Cancel() end

		for i = #savedFns, 1, -1 do
			local s = savedFns[i]
			s[1][s[2]] = s[3]
		end

		savedFns = {}

		for name, value in pairs(savedCvars) do
			GetConVar(name):SetString(value)
		end

		savedCvars = {}
	end,
	cases = {
		{
			name = "the module is loaded by the addon, the convar navmeshng_navgen_hiding_spots exists and is on by default (a demonstrated gap: our generator makes 0 spots)",
			func = function()
				expect(HD).to.exist()
				expect(HD.Compute).to.exist()
				expect(HD.Apply).to.exist()
				expect(HD.Start).to.exist()
				expect(HD.Schedule).to.exist()
				local cv = GetConVar("navmeshng_navgen_hiding_spots")
				expect(cv).to.exist()
				expect(cv:GetDefault()).to.equal("1")
			end
		},
		{
			name = "Start: the work is spread over frames by a timer that exists only while it runs; every frame stays inside the budget; the end reports the spots",
			func = function()
				local compute = stubCompute()
				setCvar("navmeshng_navprep_ms_per_frame", 8)
				local areas = fakeAreas(60)
				local done
				expect(HD.Busy()).to.beFalse()
				expect(HD.Start(areas, {clock = fakeClock(), every = 1}, function(r) done = r end)).to.beTrue()
				expect(HD.Busy()).to.beTrue()
				expect(timer.Exists("navmeshng_navhiding_run")).to.beTrue()
				expect(compute()).to.equal(0) -- nothing is done in the caller's frame
				local frames, worst, last = 0, 0, 0

				while HD.Busy() and frames < 100 do
					HD.Step()
					frames = frames + 1
					worst = math.max(worst, compute() - last)
					last = compute()
				end

				expect(frames).to.beGreaterThan(3) -- spread over frames, not one
				expect(worst <= 9).to.beTrue() -- 8 ms of a clock that moves 1 ms a read: about 8 areas a frame
				expect(compute()).to.equal(60)
				expect(HD.Busy()).to.beFalse()
				expect(timer.Exists("navmeshng_navhiding_run")).to.beFalse()
				expect(done.areas).to.equal(60)
				expect(done.spots).to.equal(60)
				expect(done.frames).to.equal(frames)
				expect(#areas[7].spots).to.equal(1)
			end
		},
		{
			name = "Start: an area that already has spots is skipped (an engine mesh is untouched) and a second run adds 0",
			func = function()
				stubCompute()
				local areas = fakeAreas(30)
				areas[3]:AddHidingSpot(Vector(1, 1, 1), 8)
				local first, second
				HD.Start(areas, {clock = fakeClock(), every = 5}, function(r) first = r end)
				drain()
				expect(first.skipped).to.equal(1)
				expect(first.spots).to.equal(29)
				expect(#areas[3].spots).to.equal(1) -- the engine's own spot, not doubled
				HD.Start(areas, {clock = fakeClock(), every = 5}, function(r) second = r end)
				drain()
				expect(second.spots).to.equal(0)
				expect(second.skipped).to.equal(30)
			end
		},
		{
			name = "no spot in a danger: neither in a damage zone, on or off, nor on a floor that the moving water reaches at its highest; beside, above and below them the spots stay",
			func = function()
				local NH, NW = NavMeshNG.NavHurt, NavMeshNG.NavWater
				local at = {
					zoneOn = Vector(50, 50, 0), besideIt = Vector(150, 50, 0), zoneOff = Vector(1050, 50, 0),
					flooded = Vector(2050, 50, 0), wetNow = Vector(2050, 50, -180), over = Vector(2050, 50, 60), under = Vector(2050, 50, -400), besideWater = Vector(2150, 50, 0),
				}

				local function box(x0, z0, x1, z1) return {{x0 = x0, y0 = 0, z0 = z0, x1 = x1, y1 = 100, z1 = z1}} end
				stub(NH.State, "Zones", function() return {{on = true, solids = box(0, -10, 100, 40)}, {on = false, solids = box(1000, -10, 1100, 40)}} end)

				-- low now (its top at -100), it rises by 150
				stub(NW, "Entities", function()
					return {{
						WorldSpaceAABB = function() return Vector(2000, 0, -200), Vector(2100, 100, -100) end,
						GetPos = function() return Vector(2050, 50, -150) end,
						GetInternalVariable = function(_, name) return ({m_vecPosition1 = Vector(2050, 50, -150), m_vecPosition2 = Vector(2050, 50, 0)})[name] end,
					}}
				end)

				stub(HD, "Compute", function(a) return {{at[a.id], 1}} end)

				local function kept()
					local list, left = {}, {}
					for name in pairs(at) do list[#list + 1] = fakeArea(name) end
					local r = HD.Apply(list)
					for _, a in ipairs(list) do if #a.spots > 0 then left[#left + 1] = a.id end end
					table.sort(left)
					expect(r.spots).to.equal(#left)
					expect(r.areas).to.equal(#left)

					return table.concat(left, " ")
				end

				setCvar("navmeshng_navhurt", 1)
				setCvar("navmeshng_navwater", 1)
				expect(kept()).to.equal("besideIt besideWater over under")
				setCvar("navmeshng_navhurt", 0) -- the switch of each: a floor like any other
				expect(kept()).to.equal("besideIt besideWater over under zoneOff zoneOn")
				setCvar("navmeshng_navwater", 0)
				expect(kept()).to.equal("besideIt besideWater flooded over under wetNow zoneOff zoneOn")
			end
		},
		{
			name = "Start: refused while one runs; Cancel stops it and removes the timer; a mesh that changed under the run stops it with a reason, no Lua error",
			func = function()
				stubCompute()
				local areas = fakeAreas(40)
				expect(HD.Start(areas, {clock = fakeClock(), every = 1}, nil)).to.beTrue()
				local again, why = HD.Start(fakeAreas(3), {clock = fakeClock()}, nil)
				expect(again).to.beFalse()
				expect(why).to.contain("already")
				HD.Cancel()
				expect(HD.Busy()).to.beFalse()
				expect(timer.Exists("navmeshng_navhiding_run")).to.beFalse()
				-- the area count changed (a generation replaced the mesh): the list in hand is stale
				local result
				stub(navmesh, "GetNavAreaCount", function() return 40 end)
				HD.Start(areas, {clock = fakeClock(), every = 1}, function(r, why2) result = {r, why2} end)
				HD.Step()
				stub(navmesh, "GetNavAreaCount", function() return 47 end)
				HD.Step()
				expect(HD.Busy()).to.beTrue() -- areas were ADDED (an edit of the live mesh): the ones in hand are still there
				stub(navmesh, "GetNavAreaCount", function() return 7 end)
				HD.Step()
				expect(HD.Busy()).to.beFalse()
				expect(result[1]).to.beNil()
				expect(result[2]).to.contain("changed")
			end
		},
		{
			name = "Schedule: nothing with the convar at 0, nothing on an empty mesh; with areas it starts the sliced run once (not while one runs)",
			func = function()
				stubCompute()
				local list = fakeAreas(12)
				stub(navmesh, "GetAllNavAreas", function() return list end)
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				setCvar("navmeshng_navgen_hiding_spots", 0)
				local ok, why = HD.Schedule("test")
				expect(ok).to.beFalse()
				expect(why).to.contain("navmeshng_navgen_hiding_spots")
				expect(HD.Busy()).to.beFalse()
				setCvar("navmeshng_navgen_hiding_spots", 1)
				stub(navmesh, "GetNavAreaCount", function() return 0 end)
				ok, why = HD.Schedule("test")
				expect(ok).to.beFalse()
				expect(why).to.contain("no walking area")
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				ok = HD.Schedule("test", {clock = fakeClock()})
				expect(ok).to.beTrue()
				expect(HD.Busy()).to.beTrue()
				expect(HD.Schedule("test")).to.beFalse()
			end
		},
		{
			name = "Generate: the spots are computed ONCE, after NG.ToNavMesh, over the areas it made, sliced through the progress callback with the phase `hiding`",
			func = function()
				setCvar("navmeshng_navgen_hiding_spots", 1) -- the test is about the pass being ON: do not depend on the value a server archived
				local order = {}
				local compute = stubCompute()
				if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
				local NG = NavMeshNG.NavGen
				local list = fakeAreas(35)
				stub(NG, "ToNavMesh", function() order[#order + 1] = "areas" return list, {created = 35, failed = 0} end)
				stub(navmesh, "GetAllNavAreas", function() return list end)
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				local realApply = HD.Apply
				local applies = 0

				stub(HD, "Apply", function(areas, opts)
					applies = applies + 1
					order[#order + 1] = "hiding"
					expect(areas).to.equal(list)
					expect(isfunction(opts.yield)).to.beTrue() -- the slicing hook

					return realApply(areas, opts)
				end)

				local phases = {}
				local res = NP.Generate({replace = true, world = room(520), spec = {spawns = {{260, 260, 0}}}, cell = 26, links = false, attributes = false,
					tick = function(_, _, phase) phases[phase] = (phases[phase] or 0) + 1 end})
				expect(res).to.exist()
				expect(applies).to.equal(1)
				expect(order[#order - 1]).to.equal("areas")
				expect(order[#order]).to.equal("hiding")
				expect(compute()).to.equal(35)
				expect(phases.hiding).to.beGreaterThan(1) -- a callback every few areas: the coroutine of NP.Start can hand the frame back there
				expect(res.hiding.spots).to.equal(35)
				expect(res.hiding.areas).to.equal(35)
			end
		},
		{
			name = "Generate: no spot pass with navmeshng_navgen_hiding_spots 0, with opts.hiding = false, or when the generation made no area",
			func = function()
				stubCompute()
				if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
				local NG = NavMeshNG.NavGen
				local list = fakeAreas(5)
				local applies = 0
				stub(NG, "ToNavMesh", function() return list, {created = 5, failed = 0} end)
				stub(navmesh, "GetAllNavAreas", function() return list end)
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				stub(HD, "Apply", function() applies = applies + 1 return {areas = 0, spots = 0, in_cover = 0, exposed = 0, skipped = 0} end)
				local function opts() return {replace = true, world = room(520), spec = {spawns = {{260, 260, 0}}}, cell = 26, links = false, attributes = false} end
				setCvar("navmeshng_navgen_hiding_spots", 0)
				expect(NP.Generate(opts())).to.exist()
				expect(applies).to.equal(0)
				setCvar("navmeshng_navgen_hiding_spots", 1)
				local o2 = opts()
				o2.hiding = false
				expect(NP.Generate(o2)).to.exist()
				expect(applies).to.equal(0)
				stub(navmesh, "GetNavAreaCount", function() return 0 end)
				stub(navmesh, "GetAllNavAreas", function() return {} end)
				expect(NP.Generate(opts())).to.exist()
				expect(applies).to.equal(0)
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				stub(navmesh, "GetAllNavAreas", function() return list end)
				expect(NP.Generate(opts())).to.exist()
				expect(applies).to.equal(1) -- and with the default it runs
			end
		},
		{
			name = "the progress bar has the phase `hiding` (label \"Cover points...\"), after the areas, the shares still add up to 1",
			func = function()
				local found = false

				for _, ph in ipairs(NPG.PHASES) do
					if ph == "hiding" then found = true end
				end

				expect(found).to.beTrue()
				expect(NPG.LABELS.hiding).to.equal("Cover points...")
				local sum = 0

				for _, ph in ipairs(NPG.PHASES) do sum = sum + NPG.WEIGHTS[ph] end

				expect(math.abs(sum - 1) < 1e-6).to.beTrue()
				expect(NPG.WEIGHTS.hiding > 0).to.beTrue()
				local p = NPG.New(NPG.WEIGHTS)
				p:Update("areas", 1, 1, 1)
				local atAreas = p:Pct()
				p:Update("hiding", 1, 2, 2)
				expect(p:Pct() > atAreas).to.beTrue()
				expect(p:Pct() < 0.99).to.beTrue() -- the bar is not full before the end of the pass
				expect(NPG.Decode({phase = "hiding", pct = 50, eta = -1, state = 0, text = ""}).phase).to.equal("hiding")
			end
		},
		{
			name = "NP.Start: the job's bar counts the hiding pass with navmeshng_navgen_hiding_spots 1 and not with 0; the phase can no longer be cancelled (the mesh is already replaced)",
			func = function()
				local savedFail = NP.lastFail
				stubCompute()
				HD.Start(fakeAreas(30), {clock = fakeClock(), every = 1}, nil)
				expect(HD.Busy()).to.beTrue()
				setCvar("navmeshng_navgen_hiding_spots", 1)
				expect(NP.Start({}, nil)).to.beTrue()
				expect(HD.Busy()).to.beFalse() -- a new generation stops a pass over the mesh it is about to replace
				expect(NP.CurrentJob().progress.w.hiding).to.exist()
				expect(NP.Cancel()).to.beTrue()
				setCvar("navmeshng_navgen_hiding_spots", 0)
				expect(NP.Start({}, nil)).to.beTrue()
				expect(NP.CurrentJob().progress.w.hiding).to.beNil()
				expect(NP.Cancel()).to.beTrue()
				NP.lastFail = savedFail -- a cancel is recorded for the Navigation window: put it back
				expect(NP.PhaseCancelable("hiding")).to.beFalse()
				expect(NP.PhaseCancelable("areas")).to.beFalse()
				expect(NP.PhaseCancelable("links")).to.beTrue()
			end
		},
		{
			name = "a mesh read back from data/navmeshng_nav (NP.ApplySnapshot: the JSON keeps no spots) is given its spots again; the format of the snapshot is unchanged",
			func = function()
				local reasons = {}
				stub(HD, "Schedule", function(why) reasons[#reasons + 1] = why return true end)
				stub(_G, "RunConsoleCommand", function() end)
				expect(NP.ApplySnapshot({areas = {}})).to.exist()
				expect(#reasons).to.equal(1)
				expect(reasons[1]).to.equal("snapshot")
				local e = NP.EncodeSnapshot({areas = {{id = 1, c = {0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0}, to = {}, attr = 0}}}, {map = "gm_x", bspSize = 1})
				expect(e.spots).to.beNil() -- nothing about spots is written: recomputed after the restore
			end
		},
		{
			name = "the node-graph fallback (NF.Ensure) gives the mesh it built its spots too",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local reasons = {}
				stub(HD, "Schedule", function(why) reasons[#reasons + 1] = why return true end)
				stub(NF, "HasMesh", function() return false end)
				local realExists = file.Exists
				stub(file, "Exists", function(path, where)
					if tostring(path):find("%.nav$") then return false end

					return realExists(path, where)
				end)
				stub(file, "Open", function() return {Close = function() end} end)
				stub(NF, "ParseAin", function() return {nodes = {}} end)
				stub(NF, "PlanTiles", function() return {tiles = {}, edges = {}} end)
				stub(NF, "Build", function() return 7 end)
				setCvar("navmeshng_ladders", 0)
				setCvar("navmeshng_navfallback", 1)
				stub(_G, "print", function() end)
				local savedNF = {NF.builtFor, NF.lastBuild}
				local built = NF.Ensure({nocache = true})
				NF.builtFor, NF.lastBuild = savedNF[1], savedNF[2]
				expect(built).to.beTrue()
				expect(#reasons).to.equal(1)
				expect(reasons[1]).to.equal("node graph")
			end
		},
		{
			name = "navmeshng_nav_restore: a backup with no hiding spot (a mesh of ours) is given spots after the write; one that has spots, and a plain save, are left alone",
			func = function()
				expect(NS.AfterRestore).to.exist()
				local seen = {}
				local W = {hiding = function(why) seen[#seen + 1] = why end}
				NS.AfterRestore(W, {restore = {counts = {areas = 1, links = 0, ladders = 0, spots = 0}}})
				expect(#seen).to.equal(1)
				expect(seen[1]).to.equal("restore")
				NS.AfterRestore(W, {restore = {counts = {areas = 1, links = 0, ladders = 0, spots = 5}}})
				expect(#seen).to.equal(1)
				NS.AfterRestore(W, {}) -- a plain save of the mesh in memory
				expect(#seen).to.equal(1)
				NS.AfterRestore({}, {restore = {counts = {spots = 0}}}) -- a world with no hiding seam (the tests' made-up one): nothing, no error
			end
		},
		{
			name = "navmeshng_nav_save and the Navigation window: a save is refused while the spots are being computed (the file would hold half of them)",
			func = function()
				stubCompute()
				local W = NS.RealWorld()
				expect(W.busy()).to.beFalse()
				HD.Start(fakeAreas(30), {clock = fakeClock(), every = 1}, nil)
				expect(W.busy()).to.beTrue()
				HD.Cancel()
				expect(W.busy()).to.beFalse()
			end
		},
		{
			name = "Brain.HidingNear keeps a list per area id for ever: the end of the pass (and a new mesh) drops it, or the soldiers would never see the spots (they would still get the area centres)",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local B = NavMeshNG.Brain
				expect(B.ResetHidingSpots).to.exist()
				stubCompute()
				local a = fakeArea(77)
				stub(navmesh, "Find", function(pos, radius) assert(isvector(pos) and isnumber(radius)) return {a} end)
				B.ResetHidingSpots()
				local before = B.HidingNear(Vector(0, 0, 0), 300)
				expect(#before).to.equal(1)
				expect(before[1]).to.equal(a:GetCenter()) -- no spot: the centre of the area
				HD.Start({a}, {clock = fakeClock(), every = 1}, nil)
				drain()
				local after = B.HidingNear(Vector(0, 0, 0), 300)
				expect(#after).to.equal(1)
				expect(after[1]).to.equal(Vector(77, 0, 0)) -- the spot the pass added, not the stale centre
				B.ResetHidingSpots()
			end
		},
		{
			name = "fhide's geometry spots (navmeshng_navgen_hidespots) never join the engine-rule ones on a mesh: the engine rule is the source (default 0 for the geometry), with both at 1 only the engine rule runs; with the engine rule at 0 the geometry spots are added as before",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				expect(GetConVar("navmeshng_navgen_hidespots"):GetDefault()).to.equal("0")
				if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
				local NG = NavMeshNG.NavGen
				stubCompute()
				local list = fakeAreas(4)
				local got = {}
				stub(NG, "ToNavMesh", function(_, _, _, o) got[#got + 1] = o.hideSpots return list, {created = 4, failed = 0} end)
				stub(NG, "TraceWorld", function() return room(520) end) -- no opts.world: the product path
				stub(navmesh, "GetAllNavAreas", function() return list end)
				stub(navmesh, "GetNavAreaCount", function() return #list end)
				local function opts() return {replace = true, spec = {spawns = {{260, 260, 0}}}, provider = "trace", cell = 26, links = false, attributes = false} end
				setCvar("navmeshng_navgen_hidespots", 1)
				setCvar("navmeshng_navgen_hiding_spots", 1)
				expect(NP.Generate(opts())).to.exist()
				expect(got[1]).to.beFalse() -- both on: the engine rule alone
				setCvar("navmeshng_navgen_hiding_spots", 0)
				expect(NP.Generate(opts())).to.exist()
				expect(got[2]).to.beTrue() -- the engine rule off: the geometry spots, as before
				setCvar("navmeshng_navgen_hidespots", 0)
				expect(NP.Generate(opts())).to.exist()
				expect(got[3]).to.beFalse()
			end
		},
		{
			name = "a mesh that holds both kinds has no duplicate: the geometry's AddToArea leaves an area that has the engine rule's spots alone, and a second engine-rule pass adds 0",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				local CG = NavMeshNG.CoverGeo
				expect(CG).to.exist()
				local a = fakeArea(5)
				a:AddHidingSpot(Vector(1, 1, 0), 1)
				a:AddHidingSpot(Vector(40, 40, 0), 8)
				a:AddHidingSpot(Vector(80, 80, 0), 1)
				expect(CG.AddToArea(a)).to.equal(0)
				expect(#a.spots).to.equal(3)
				stubCompute()
				local r = HD.Apply({a}, {})
				expect(r.spots).to.equal(0)
				expect(r.skipped).to.equal(1)
				expect(#a.spots).to.equal(3)
			end
		},
		{
			name = "the end of the pass drops the geometry's per-area cache too (it decided \"left to the engine\" before the spots existed)",
			skip = true, -- needs a module of the soldier addon (a standalone port of the test is open)
			func = function()
				stubCompute()
				local resets = 0
				stub(NavMeshNG.CoverGeo, "Reset", function() resets = resets + 1 end)
				HD.Start(fakeAreas(3), {clock = fakeClock(), every = 1}, nil)
				drain()
				expect(resets).to.beGreaterThan(0)
			end
		},
		{
			name = "the message of the end is one short line (a chat line holds 200 bytes) with the numbers",
			func = function()
				local line = HD.Summary({areas = 548, spots = 954, in_cover = 608, exposed = 346, skipped = 0, ms = 470, worstMs = 9, frames = 60}, 1024)
				expect(#line <= 200).to.beTrue()
				expect(line).to.contain("954")
				expect(line).to.contain("548")
				expect(line).to.contain("1024")
				local empty = HD.Summary({areas = 0, spots = 0, in_cover = 0, exposed = 0, skipped = 40, ms = 3, worstMs = 1, frames = 1}, 40)
				expect(#empty <= 200).to.beTrue()
				expect(empty).to.contain("already")
			end
		}
	}
})
