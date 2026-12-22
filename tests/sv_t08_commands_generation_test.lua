-- The commands while a generation runs, and after one. A REAL job is started (NP.Start: its coroutine is first resumed by the next Think) and stopped with NP.Cancel in the same frame, so nothing is
-- built and the mesh of the map is not touched. The undo commands are tested on made-up areas: a mesh made after navmesh.Reset (a restore) has its ids from 1 again, so a record of links by area id is about another mesh.
-- The same thing on a real map: tests/jobs/t08_commands_undo_job.lua. GLuaTest format, server realm, one frame.

local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn

	return was
end

-- the value of a convar for the case, through the addon's own change callback (core.lua, store): the archived convar of the server is not touched
local function cache(name, value)
	for _, c in ipairs(cvars.GetConVarCallbacks(name) or {}) do
		if c[2] == "navmeshng_cache" then return c[1](name, "", value) end
	end

	error("no cache callback on " .. name)
end

local function cvar(values)
	for name, v in pairs(values) do
		undo[#undo + 1] = function() cache(name, GetConVar(name):GetString()) end
		cache(name, tostring(v))
	end
end

local function restore()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- the engine's CNavArea as a table (every getter the pass reads, the calls it makes checked)
local function fakeArea(id, x0, y0, x1, y1, z)
	local a = {id = id, to = {}, connects = {}, disconnects = {}}

	function a.IsValid() return true end
	function a.GetID(self) assert(self == a, "GetID is a method call") return id end
	function a.GetCorner(self, i)
		assert(i >= 0 and i <= 3, "corner 0..3")

		if i == 0 then return Vector(x0, y0, z) end
		if i == 1 then return Vector(x1, y0, z) end
		if i == 2 then return Vector(x1, y1, z) end

		return Vector(x0, y1, z)
	end
	function a.GetCenter() return Vector((x0 + x1) / 2, (y0 + y1) / 2, z) end
	function a.GetZ() return z end
	function a.GetAttributes() return 0 end
	function a.IsBlocked() return false end
	function a.IsUnderwater() return false end
	function a.GetAdjacentAreas(self)
		local list = {}

		for _, b in ipairs(self.mesh) do
			if self.to[b:GetID()] then list[#list + 1] = b end
		end

		return list
	end
	function a.GetAdjacentAreasAtSide() return {} end -- these areas do not know the sides of their links
	function a.ConnectTo(self, other)
		assert(self == a and type(other) == "table" and other.GetID, "ConnectTo wants an area")
		self.to[other:GetID()] = true
		self.connects[#self.connects + 1] = other:GetID()
	end
	function a.Disconnect(self, other)
		assert(self == a and type(other) == "table" and other.GetID, "Disconnect wants an area")
		self.to[other:GetID()] = nil
		self.disconnects[#self.disconnects + 1] = other:GetID()
	end

	return a
end

local function mesh(specs)
	local list, byId = {}, {}

	for i, s in ipairs(specs) do
		list[i] = fakeArea(s[1], s[2], s[3], s[4], s[5], s[6] or 0)
		byId[s[1]] = list[i]
	end

	for i, s in ipairs(specs) do
		list[i].mesh = list

		for _, id in ipairs(s.links or {}) do list[i].to[id] = true end
	end

	return list, byId
end


local NP, NSV, NM, NC, NR, NSL
local writes

local function start(onDone)
	local ok, why = NP.Start({cell = 26, spec = {seeds = {}}}, onDone)
	expect(tostring(why)).to.equal("nil")
	expect(ok).to.beTrue()
	expect(NP.Busy()).to.beTrue()
end

return ({
	groupName = "NavMeshNG commands during and after a generation (server)",
	beforeEach = function()
		undo, writes = {}, {}
		NP, NSV, NM, NC, NR, NSL = NavMeshNG.NavPrep, NavMeshNG.NavSave, NavMeshNG.NavMem, NavMeshNG.NavCheck, NavMeshNG.NavRepair, NavMeshNG.NavSliver
		NavMeshNG.Require("NavLint")
		stub(NavMeshNG, "Host", nil)
		stub(NP, "lastFail", NP.lastFail)
		stub(navmesh, "Save", function() writes[#writes + 1] = "navmesh.Save" end)
		stub(file, "Write", function(path) writes[#writes + 1] = path end)
		stub(file, "Delete", function(path) writes[#writes + 1] = "delete " .. path end)

		for _, M in ipairs({NR, NSL}) do
			for key, fn in pairs(M.State) do stub(M.State, key, fn) end
		end

		cvar({navmeshng_navboot_server_only = 1, navmeshng_navrepair = 1, navmeshng_navrepair_stairgap = 0, navmeshng_navsliver = 1, navmeshng_navsteep = 1, navmeshng_nav_save_allowed = 1})
	end,
	afterEach = function()
		if NP.Busy() then NP.Cancel() end

		NR.Reset()
		NSL.Reset()
		restore()
	end,
	cases = {
		{
			name = "a second generation is refused while one runs, by the command and by NP.Start; the first keeps its job and its end is called once",
			func = function()
				local ends = {}
				start(function(_, why) ends[#ends + 1] = tostring(why) end)
				local job = NP.CurrentJob()
				expect(NP.RunCommand(NULL, {"generate", "replace"})).to.equal("busy")
				expect(NP.RunCommand(NULL, {"generate"})).to.equal("busy")
				local ok, why = NP.Start({cell = 26})
				expect(ok).to.beFalse()
				expect(isstring(why)).to.beTrue()
				expect(NP.CurrentJob()).to.equal(job)
				expect(#ends).to.equal(0)
				expect(NP.Cancel()).to.beTrue()
				expect(table.concat(ends, ",")).to.equal("cancelled")
				expect(NP.Busy()).to.beFalse()
				expect(NP.Cancel()).to.beFalse()
			end
		},
		{
			name = "save and restore with confirm are refused while a generation runs: nothing is written, copied or deleted",
			func = function()
				start()
				stub(navmesh, "GetNavAreaCount", function() return 12 end) -- a map with a mesh: the refusal is not the one of an empty mesh
				concommand.Run(NULL, "navmeshng_nav_save", {"confirm"}, "confirm")
				local plan, why = NSV.Plan(NSV.RealWorld(), {areas = 5, counts = {links = 0, spots = 0, ladders = 0}, restore = {name = "x"}})
				expect(plan).to.beNil()
				expect(why).to.contain("being generated")
				expect(table.concat(writes, ", ")).to.equal("")
			end
		},
		{
			name = "the repair and the sliver pass refuse to start while a generation runs, by command and by themselves; the status command and the check only read",
			func = function()
				NR.State.Source = function() return "engine" end -- else the repair is refused for another reason first
				start()
				expect(NR.Run({}).skipped).to.equal("a generation runs")
				expect(NSL.Run({}).skipped).to.equal("a generation runs")
				expect((NR.Start())).to.beFalse()
				expect((NSL.Start())).to.beFalse()

				for _, name in ipairs({"navmeshng_navrepair_now", "navmeshng_navsliver_now", "navmeshng_nav_check_now", "navmeshng_nav_backups"}) do concommand.Run(NULL, name, {}, "") end

				expect(NP.RunCommand(NULL, {})).to.equal("reported")
				expect(NP.Busy()).to.beTrue()
				expect(table.concat(writes, ", ")).to.equal("")
			end
		},
		{
			name = "a job whose phase is past the point of no return is not cancelled, one before it is",
			func = function()
				start()
				NP.CurrentJob().phase = "areas"
				expect((NP.Cancel())).to.beFalse()
				NP.CurrentJob().phase = "hiding"
				expect((NP.Cancel())).to.beFalse()
				NP.CurrentJob().phase = "links"
				expect((NP.Cancel())).to.beTrue()
			end
		},
		{
			name = "BUG: after navmeshng_nav_restore, navmeshng_navrepair_undo does not cut the links of the NEW mesh that carry the ids of links repaired on the old one; the check no longer reports the old repair",
			func = function()
				NR.State.Source = function() return "engine" end
				NR.State.Busy = function() return false end
				NR.State.Walk = function() return function() return nil end end
				NR.State.Cut = function() return false end
				local old = mesh({{1, 0, 0, 100, 100, 0, links = {3}}, {2, 100, 0, 200, 100, 0, links = {3}}, {3, 0, 100, 200, 200, 0, links = {1, 2}}})
				NR.State.Areas = function() return old end
				NR.State.Count = function() return #old end
				expect(NR.Run({}).added).to.equal(2) -- 1 <-> 2

				-- the restore (NavRead.Rebuild: navmesh.Reset, then the listeners are told): other areas, the same ids, linked
				local new, byId = mesh({{1, 5000, 0, 5100, 100, 64, links = {2}}, {2, 5100, 0, 5200, 100, 64, links = {1}}})
				NR.State.Areas = function() return new end
				NR.State.Count = function() return #new end
				NavMeshNG.Bridge.Changed("navread rebuild")

				NR.Undo()
				expect(byId[1].to[2]).to.beTrue()
				expect(byId[2].to[1]).to.beTrue()
			end
		},
		{
			name = "BUG: after navmeshng_nav_restore, navmeshng_navsliver_undo does not link areas of the NEW mesh that carry the ids of links cut on the old one",
			func = function()
				NSL.State.Source = function() return "engine" end
				NSL.State.Busy = function() return false end
				NSL.State.Repairing = function() return false end
				local yes = function() return true end
				NSL.State.World = function() return {fits = yes, sweep = yes, stand = function() return false end, floorZ = function() return 192 end} end
				local old = mesh({{1, 0, 0, 100, 100, 192, links = {2}}, {2, 110, 0, 123, 180, 224, links = {1}}})
				NSL.State.Areas = function() return old end
				expect(NSL.Run({}).removed).to.equal(1) -- 1 -> 2, the climb onto a rail

				-- the restore: 1 and 2 are now two floors with a wall between them
				local new, byId = mesh({{1, 5000, 0, 5100, 100, 0, links = {}}, {2, 9000, 0, 9100, 100, 512, links = {}}})
				NSL.State.Areas = function() return new end
				NavMeshNG.Bridge.Changed("navread rebuild")

				NSL.Undo()
				expect(byId[1].to[2]).to.beNil()
			end
		},
		{
			name = "a generation that raises an error ends its job: the next one can start, the hooks are gone",
			func = function()
				local why
				NP.Start({cell = 26, spec = {seeds = {}}}, function(_, w) why = w end)
				NP.finishJob(nil, "error: made up")
				expect(why).to.equal("error: made up")
				expect(NP.Busy()).to.beFalse()
				expect((hook.GetTable().Think or {})["navmeshng_navprep_run"]).to.beNil()
				expect((hook.GetTable().PlayerFullLoad or {})["navmeshng_navprep_late"]).to.beNil()
				start()
			end
		}
	}
})
