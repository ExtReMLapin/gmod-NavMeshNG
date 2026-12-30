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
			name = "a map cleanup is a start, unless said otherwise or refused; the hook of the entities is there for who asks only",
			func = function()
				local L, log = NavMeshNG.Live, {}
				local function say(s) return function() log[#log + 1] = s end end
				L.Follow(ID, {start = say("start"), started = say("started")})
				hooked("NavMeshNG_MeshReady")()
				hooked("NavMeshNG_GenerationStarted")()
				hooked("PostCleanupMap")()
				expect(table.concat(log, " ")).to.equal("start started start")
				expect(hooked("OnEntityCreated")).to.beNil()

				clean()
				L.Follow(ID, {start = say("start"), started = say("started"), cleanup = say("cleanup")})
				hooked("PostCleanupMap")()
				expect(log[4]).to.equal("cleanup")

				clean()
				L.Follow(ID, {start = say("start"), started = say("started"), cleanup = false})
				expect(hooked("PostCleanupMap")).to.beNil()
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
		{
			name = "a generation that ends without a new mesh: it starts again once the generation is over, and only if there was something to follow",
			func = function()
				local L, busy, later, starts = NavMeshNG.Live, true, nil, 0
				local M = {S = {places = {}}, State = {Busy = function() return busy end, Later = function(_, fn) later = fn end}}
				function M.Pause() M.S = {} end
				function M.Start() starts = starts + 1 M.S = {places = {}} end
				local started = L.Resumes(M)
				started()
				later()
				expect(starts).to.equal(0)
				busy = false
				later()
				expect(starts).to.equal(1)
				later() -- a new mesh came meanwhile: it has started already
				expect(starts).to.equal(1)

				M.S, later = {}, nil
				started()
				expect(later).to.beNil()
			end
		},
	}
}
