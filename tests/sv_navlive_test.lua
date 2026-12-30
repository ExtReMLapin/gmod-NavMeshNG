-- WHAT CHANGES WHILE ONE PLAYS (lua/navmeshng/live/sv_live.lua; owner, 2026-12-30): how the files of that folder hear of the game, written once.
local ID = "navmeshng_test_live"

local function hooked(name) return (hook.GetTable()[name] or {})[ID] end

local function clean()
	for _, name in ipairs({"AcceptInput", "EntityRemoved", "GravGunPunt", "NavMeshNG_MeshReady", "NavMeshNG_GenerationStarted", "PostCleanupMap", "OnEntityCreated"}) do hook.Remove(name, ID) end
end

return {
	groupName = "NavMeshNG: what changes while one plays",
	afterEach = clean,
	cases = {
		{
			name = "who listens hears an input AND a removal, and what else it asks for, with the entity whatever its place; it stops hearing all of them at once",
			func = function()
				local L, heard = NavMeshNG.Live, {}
				L.Listen(ID, true, function(e) heard[#heard + 1] = e end, {GravGunPunt = 2})
				hooked("AcceptInput")("door", "Open")
				hooked("EntityRemoved")("plank", false)
				hooked("GravGunPunt")("player", "crate")
				expect(table.concat(heard, " ")).to.equal("door plank crate")

				L.Listen(ID, false, nil, {GravGunPunt = 2})
				for _, name in ipairs({"AcceptInput", "EntityRemoved", "GravGunPunt"}) do expect(hooked(name)).to.beNil() end

				L.Listen(ID, true, function() end)
				expect(hooked("GravGunPunt")).to.beNil() -- what one asks for is not for the next one
			end
		},
		{
			name = "a map cleanup is a start for every file, a moment later, when the things of the map are there again; not while the mesh is being made: its end says so itself; the hook of the entities is there for who asks only",
			func = function()
				local L, log, timers, ready = NavMeshNG.Live, {}, {}, {}
				local function say(s) return function() log[#log + 1] = s end end
				local was, info = NavMeshNG.Fault.SafeTimer, NavMeshNG.ReadyInfo
				NavMeshNG.Fault.SafeTimer = function(_, delay, times, fn) timers[#timers + 1] = {delay, times, fn} end
				NavMeshNG.ReadyInfo = function() return ready end

				local ok, err = pcall(function()
					L.Follow(ID, {start = say("start"), started = say("started")})
					hooked("NavMeshNG_MeshReady")()
					hooked("NavMeshNG_GenerationStarted")()
					hooked("PostCleanupMap")()
					expect(table.concat(log, " ")).to.equal("start started")
					expect(#timers).to.equal(1)
					expect(timers[1][1]).to.equal(0.1)
					expect(timers[1][2]).to.equal(1)
					timers[1][3]()
					expect(table.concat(log, " ")).to.equal("start started start")
					ready = nil
					timers[1][3]()
					expect(#log).to.equal(3)
					expect(hooked("OnEntityCreated")).to.beNil()
				end)

				NavMeshNG.Fault.SafeTimer, NavMeshNG.ReadyInfo = was, info
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "what a file held closed before a map cleanup, or before its switch is turned, is told after its new start: a way may have opened; it held nothing, nobody is told",
			func = function()
				local L, log, look, held = NavMeshNG.Live, {}, nil, {"a", "b"}
				local was, info = NavMeshNG.Fault.SafeTimer, NavMeshNG.ReadyInfo
				NavMeshNG.Fault.SafeTimer = function(_, _, _, fn) look = fn end
				NavMeshNG.ReadyInfo = function() return {} end

				local ok, err = pcall(function()
					L.Follow(ID, {
						held = function() return held end,
						start = function() held = {} log[#log + 1] = "start" end,
						started = function() end,
						state = {Changed = function(areas) log[#log + 1] = table.concat(areas, " ") end}
					})
					hooked("PostCleanupMap")()
					look()
					expect(table.concat(log, ", ")).to.equal("start, a b")
					look()
					expect(table.concat(log, ", ")).to.equal("start, a b, start")
				end)

				NavMeshNG.Fault.SafeTimer, NavMeshNG.ReadyInfo = was, info
				expect(ok and "" or tostring(err)).to.equal("")
			end
		},
		{
			name = "an area is known by its number AND its place: after another mesh the number is another area's",
			func = function()
				local L = NavMeshNG.Live
				local a = navmesh.CreateNavArea(Vector(-14000, -14000, 9900), Vector(-13900, -13900, 9900))
				local n = L.Note(a)
				local first = L.Find(n)
				for i, p in ipairs({Vector(-14000, -13800, 9900), Vector(-13900, -13800, 9900), Vector(-13900, -13700, 9900), Vector(-14000, -13700, 9900)}) do a:SetCorner(i - 1, p) end
				local second = L.Find(n)
				a:Remove()
				expect(first == a).to.beTrue()
				expect(second).to.beNil()
			end
		},
		{
			name = "what is taken off for a save comes back, also when the save raises an error, and its answers go through, nil too",
			func = function()
				local L, off = NavMeshNG.Live, 0
				local function take() off = off + 1 end
				local function put() off = off - 1 end
				local n = select("#", L.Aside(take, put, function(a, b) expect(off).to.equal(1) return a, nil, b, nil end, 1, 2))
				expect(off).to.equal(0)
				expect(n).to.equal(4)
				local ok, err = pcall(L.Aside, take, put, function() error("full disk", 0) end)
				expect(ok).to.beFalse()
				expect(err).to.equal("full disk")
				expect(off).to.equal(0)
			end
		},
	}
}
