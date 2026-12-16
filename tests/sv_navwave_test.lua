-- The server half of the shockwave (lua/navmeshng/sv_navwave.lua): who gets it, the paced send of the areas, the trigger at the end of a generation, the debug command. GLuaTest format, server realm.
-- The timers are not waited for: NavMeshNG.SafeTimer is replaced by a capture and the test runs each batch by hand; net.Send is replaced (NW.Transmit) so that no client is needed.
--   a. the switch and the net message exist, the switch is on by default
--   b. who is a recipient (an admin, the host of a listen server, anyone in single-player)
--   c. Recipients keeps only recipients among the humans
--   d. a send is paced: a begin, the areas in chunks, an end, no links; one timer a player
--   e. no area: nothing is sent, and it says so
--   f. the switch: 0 = a generation sends nothing
--   g. a player who leaves ends his send without an error
--   h. a second send to the same player restarts the first
--   i. a mesh over the message's limit is cut and says so
--   j. the command: console = every recipient, an admin = himself, anyone else refused; it works with the switch at 0
--   k. the end of a generation calls the shockwave once; a failed one does not; a throw inside it does not break the generation

local NW, NS, NP
local saved

local function fakePlayer(id, admin)
	return {
		valid = true,
		IsValid = function(self) return self.valid end,
		UserID = function() return id end,
		IsAdmin = function() return admin == true end,
		IsListenServerHost = function() return false end
	}
end

-- captures the timers instead of creating them; returns the table of what was asked
local function captureTimers()
	local timers = {}

	NavMeshNG.SafeTimer = function(name, delay, reps, fn)
		timers[name] = {delay = delay, reps = reps, fn = fn, created = (timers[name] and timers[name].created or 0) + 1}
	end

	return timers
end

-- replaces the one place that sends: counts the batches, keeps their size, drops the message
local function captureSends()
	local sent = {}

	NW.Transmit = function(ply)
		sent[#sent + 1] = {ply = ply, bytes = net.BytesWritten()}
		net.Abort()
	end

	return sent
end

local function runAll(timers, name)
	local t = timers[name]

	for _ = 1, t.reps do t.fn() end
end

return ({
	groupName = "NavMeshNG navwave (server)",
	beforeEach = function()
		if not NavMeshNG.NavShow then NavMeshNG.Include("navmeshng/sv_navshow.lua") end
		if not NavMeshNG.NavWave then NavMeshNG.Include("navmeshng/sv_navwave.lua") end

		NW, NS, NP = NavMeshNG.NavWave, NavMeshNG.NavShow, NavMeshNG.NavPrep

		saved = {
			SafeTimer = NavMeshNG.SafeTimer, Transmit = NW and NW.Transmit, Recipients = NW and NW.Recipients, Start = NW and NW.Start, OnGenerated = NW and NW.OnGenerated,
			GetAllNavAreas = navmesh.GetAllNavAreas, MAX_AREAS = NS.MAX_AREAS, switch = GetConVar("navmeshng_navwave") and GetConVar("navmeshng_navwave"):GetString(),
			Generate = NP and NP.Generate
		}
	end,
	afterEach = function()
		NavMeshNG.SafeTimer = saved.SafeTimer
		navmesh.GetAllNavAreas = saved.GetAllNavAreas
		NS.MAX_AREAS = saved.MAX_AREAS

		if NW then
			NW.Transmit, NW.Recipients, NW.Start, NW.OnGenerated = saved.Transmit, saved.Recipients, saved.Start, saved.OnGenerated
		end

		if NP then NP.Generate = saved.Generate end

		if saved.switch then GetConVar("navmeshng_navwave"):SetString(saved.switch) end
	end,
	cases = {
		{
			name = "a. the switch is a convar on by default, and the net message exists",
			func = function()
				expect(NW).to.exist()
				local cv = GetConVar("navmeshng_navwave")
				expect(cv).to.exist()
				expect(cv:GetString()).to.equal("1")
				expect(util.NetworkStringToID("navmeshng_navwave") > 0).to.beTrue()
			end
		},
		{
			name = "b. IsRecipient: an admin, the host of a listen server, anyone in single-player; nobody else",
			func = function()
				local admin = fakePlayer(1, true)
				local user = fakePlayer(2, false)
				local host = fakePlayer(3, false)
				host.IsListenServerHost = function() return true end

				expect(NW.IsRecipient(admin, false)).to.beTrue()
				expect(NW.IsRecipient(host, false)).to.beTrue()
				expect(NW.IsRecipient(user, false)).to.beFalse()
				expect(NW.IsRecipient(user, true)).to.beTrue()
			end
		},
		{
			name = "c. Recipients keeps only the recipients among the humans",
			func = function()
				local admin, user = fakePlayer(1, true), fakePlayer(2, false)
				local real = player.GetHumans
				player.GetHumans = function() return {admin, user} end
				local list = NW.Recipients()
				player.GetHumans = real

				expect(#list).to.equal(game.SinglePlayer() and 2 or 1)
				expect(list[1]).to.equal(admin)
			end
		},
		{
			name = "d. a send is paced: a begin, the areas in chunks, an end, no links, one timer a player",
			func = function()
				local timers, sent = captureTimers(), nil
				sent = captureSends()
				local ply = fakePlayer(11, true)
				local n = #navmesh.GetAllNavAreas()
				expect(n > 0).to.beTrue()

				local ok = NW.Start({ply})
				expect(ok).to.beTrue()

				local name = "navmeshng_navwave_send_11"
				expect(timers[name]).to.exist()
				expect(timers[name].delay).to.equal(NS.INTERVAL)

				local plan = NS.Plan(n, 0)
				expect(timers[name].reps).to.equal(#plan)
				expect(NW.Sending(ply)).to.beTrue()

				runAll(timers, name)

				expect(#sent).to.equal(#plan)
				expect(NW.Sending(ply)).to.beFalse()

				for _, b in ipairs(plan) do expect(b.kind ~= NS.K_LINKS).to.beTrue() end
				for _, s in ipairs(sent) do expect(s.bytes < 65000).to.beTrue() end
			end
		},
		{
			name = "e. no area: nothing is sent, and the reason is given",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				navmesh.GetAllNavAreas = function() return {} end

				local ok, why = NW.Start({fakePlayer(12, true)})
				expect(ok).to.beFalse()
				expect(why).to.equal("the mesh has no area")
				expect(next(timers)).to.beNil()
				expect(#sent).to.equal(0)

				NW.Recipients = function() return {fakePlayer(12, true)} end
				local done, text = NW.RunCommand(NULL)
				expect(done).to.beFalse()
				expect(text).to.equal("the mesh has no area")
			end
		},
		{
			name = "f. with the switch at 0 a generation sends nothing; at 1 it starts one send per recipient",
			func = function()
				captureTimers()
				captureSends()
				local admin = fakePlayer(13, true)
				NW.Recipients = function() return {admin} end

				GetConVar("navmeshng_navwave"):SetString("0")
				expect(NW.OnGenerated({})).to.equal(0)
				expect(NW.Sending(admin)).to.beFalse()

				GetConVar("navmeshng_navwave"):SetString("1")
				expect(NW.OnGenerated({})).to.equal(1)
				expect(NW.Sending(admin)).to.beTrue()
			end
		},
		{
			name = "g. a player who leaves during the send ends it, with no error",
			func = function()
				local timers = captureTimers()
				captureSends()
				local ply = fakePlayer(14, true)

				NW.Start({ply})
				local name = "navmeshng_navwave_send_14"
				timers[name].fn() -- the begin
				ply.valid = false

				local ok, err = pcall(timers[name].fn)
				expect(ok).to.beTrue()
				expect(err).to.beNil()
				expect(NW.Sending(ply)).to.beFalse()
			end
		},
		{
			name = "h. a second send to the same player restarts the first: one begin, one full plan",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				local ply = fakePlayer(15, true)

				NW.Start({ply})
				timers["navmeshng_navwave_send_15"].fn() -- the first send had begun
				NW.Start({ply})

				local name = "navmeshng_navwave_send_15"
				expect(timers[name].created).to.equal(2)

				sent = captureSends() -- count from the second send only
				runAll(timers, name)
				expect(#sent).to.equal(#NS.Plan(#navmesh.GetAllNavAreas(), 0))
			end
		},
		{
			name = "i. a mesh over the limit of the message is cut, and the begin says so",
			func = function()
				local timers = captureTimers()
				captureSends()
				local n = #navmesh.GetAllNavAreas()
				expect(n > 10).to.beTrue()
				NS.MAX_AREAS = 10

				NW.Start({fakePlayer(16, true)})
				runAll(timers, "navmeshng_navwave_send_16")

				expect(NW.lastBegin.cut).to.beTrue()
				expect(NW.lastBegin.areas).to.equal(10)
			end
		},
		{
			name = "j. the command: the console reaches every recipient, an admin reaches himself, anyone else is refused; it works with the switch at 0",
			func = function()
				local admin, user = fakePlayer(17, true), fakePlayer(18, false)
				local asked
				NW.Start = function(targets) asked = targets return true end
				NW.Recipients = function() return {admin, user} end

				GetConVar("navmeshng_navwave"):SetString("0")

				local ok = NW.RunCommand(NULL)
				expect(ok).to.beTrue()
				expect(#asked).to.equal(2)

				asked = nil
				ok = NW.RunCommand(admin)
				expect(ok).to.beTrue()
				expect(#asked).to.equal(1)
				expect(asked[1]).to.equal(admin)

				asked = nil
				local refused, text = NW.RunCommand(user)
				expect(refused).to.beFalse()
				expect(isstring(text) and #text > 0).to.beTrue()
				expect(asked).to.beNil()
			end
		},
		{
			name = "k. the end of a generation calls the shockwave once with the result; a failed one never does; a throw inside it does not break the generation",
			func = function()
				expect(NP).to.exist()
				local calls, given = 0, nil
				NW.OnGenerated = function(res) calls = calls + 1 given = res end
				NP.Generate = function() error("the generator must not run in this test") end

				local result
				local started = NP.Start({cell = 26}, function(res) result = res end)
				expect(started).to.beTrue()

				local res = {areas = 3, seconds = 0.5, fromCache = true}
				NP.finishJob(res, nil)
				expect(calls).to.equal(1)
				expect(given).to.equal(res)
				expect(result).to.equal(res)

				calls, result = 0, nil
				expect(NP.Start({cell = 26}, function(r) result = r end)).to.beTrue()
				NP.finishJob(nil, "boom")
				expect(calls).to.equal(0)

				NW.OnGenerated = function() error("the shockwave broke") end
				local after
				expect(NP.Start({cell = 26}, function(r) after = r end)).to.beTrue()
				local res2 = {areas = 1, seconds = 0.1}
				NP.finishJob(res2, nil)
				expect(after).to.equal(res2)
			end
		}
	}
})
