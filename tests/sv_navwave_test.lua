-- The server half of the shockwave (lua/navmeshng/sv_navwave.lua): who gets it, the paced send of the areas, the trigger at the end of a generation, the debug command. GLuaTest format, server realm.
-- The timers are not waited for: NavMeshNG.SafeTimer is replaced by a capture and the test runs each batch by hand; net.Send is replaced (NW.Transmit) so that no client is needed.
--   a. the switch and the net message exist, the switch is on by default
--   b. who is a recipient (an admin, the host of a listen server, anyone in single-player)
--   c. Recipients keeps only recipients among the humans
--   n. the path search (NW.NewGeodesic) along the links, o. the start area (NW.Nearest), p. the 9-bit length on the wire (NW.Quantize) and the search over frames
--   d. a send is paced and pinned bit by bit: a begin, the areas in chunks, an end, no links; one timer a player
--   m. the snapshot of the mesh is built over frames (never one long frame), l. a start during the build joins it
--   e. no area: nothing is sent, and it says so
--   f. the switch: 0 = a generation sends nothing; 1 = the wave starts once nothing works on the mesh any more (rooms...)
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
		IsListenServerHost = function() return false end,
		GetPos = function() return navmesh.GetAllNavAreas()[1]:GetCenter() end -- where the wave starts: the first area of the mesh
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
		local bytes, bits = net.BytesWritten()
		sent[#sent + 1] = {ply = ply, bytes = bytes, bits = bits}
		net.Abort()
	end

	return sent
end

local BUILD = "navmeshng_navwave_build"

-- the snapshot is built over frames by a timer: run its steps until it is done
local function build(timers)
	local b = timers[BUILD]
	expect(b).to.exist()
	local guard = 0

	while NW.IsBuilding() do
		b.fn()
		guard = guard + 1
		if guard > 100000 then error("the snapshot never finished") end
	end
end

-- the engine adds 3 bytes (24 bits) of its own to what net.BytesWritten reports (wiki: net.BytesWritten)
local ENGINE_BITS = 24

-- the size of a batch, in bits, from the wire format of the design (not from the code under test): 3-bit kind; begin = 32 + 32 + 1 bits; areas = 10-bit count then, per area, 8 coordinates of 18 bits and the 9-bit path length; end = the kind alone
local function expectedBits(b)
	local bits = 3

	if b.kind == NavMeshNG.NavShow.K_BEGIN then
		bits = bits + 32 + 32 + 1
	elseif b.kind == NavMeshNG.NavShow.K_AREAS then
		bits = bits + 10 + (8 * 18 + 9) * (b.to - b.from + 1)
	end

	return ENGINE_BITS + bits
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

		if NW and NW.Cancel then NW.Cancel() end -- nothing left in flight by an earlier case or run

		saved = {
			SafeTimer = NavMeshNG.SafeTimer, Transmit = NW and NW.Transmit, Recipients = NW and NW.Recipients, Start = NW and NW.Start, OnGenerated = NW and NW.OnGenerated,
			GetAllNavAreas = navmesh.GetAllNavAreas, GetNavAreaCount = navmesh.GetNavAreaCount, SliceSeconds = NavMeshNG.SliceSeconds, MAX_AREAS = NS.MAX_AREAS, switch = GetConVar("navmeshng_navwave") and GetConVar("navmeshng_navwave"):GetString(),
			Generate = NP and NP.Generate
		}
	end,
	afterEach = function()
		if NW and NW.Cancel then NW.Cancel() end

		NavMeshNG.SafeTimer = saved.SafeTimer
		navmesh.GetAllNavAreas = saved.GetAllNavAreas
		navmesh.GetNavAreaCount = saved.GetNavAreaCount
		NavMeshNG.SliceSeconds = saved.SliceSeconds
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
			name = "d. a send is paced and pinned bit by bit: a begin, the areas in chunks, an end, no links, every batch the size the wire format says, one timer a player",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				local ply = fakePlayer(11, true)
				local n = #navmesh.GetAllNavAreas()
				expect(n > 0).to.beTrue()

				local ok = NW.Start({ply})
				expect(ok).to.beTrue()
				expect(NW.Sending(ply)).to.beTrue() -- from the start of the snapshot to the last batch

				build(timers)

				local name = "navmeshng_navwave_send_11"
				expect(timers[name]).to.exist()
				expect(timers[name].delay).to.equal(NS.INTERVAL)

				local plan = NS.Plan(n, 0)
				expect(timers[name].reps).to.equal(#plan)

				runAll(timers, name)

				expect(#sent).to.equal(#plan)
				expect(NW.Sending(ply)).to.beFalse()

				-- every batch has the size of its kind: a wrong kind, a wrong bit width, an area twice or a links batch would not
				for k, b in ipairs(plan) do
					expect(b.kind ~= NS.K_LINKS).to.beTrue()
					expect(sent[k].bits).to.equal(expectedBits(b))
				end
			end
		},
		{
			name = "e. no area: nothing is sent and the reason is given, even with nobody to send to",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				navmesh.GetNavAreaCount = function() return 0 end

				local ok, why = NW.Start({fakePlayer(12, true)})
				expect(ok).to.beFalse()
				expect(why).to.equal("the mesh has no area")
				expect(next(timers)).to.beNil()
				expect(#sent).to.equal(0)

				ok, why = NW.Start({}) -- the console on an empty map with no admin online: the same line, not "sent to 0"
				expect(ok).to.beFalse()
				expect(why).to.equal("the mesh has no area")

				NW.Recipients = function() return {} end
				local done, text = NW.RunCommand(NULL)
				expect(done).to.beFalse()
				expect(text).to.equal("the mesh has no area")
			end
		},
		{
			name = "f. with the switch at 0 a generation sends nothing; at 1 it starts one send per recipient, once the rooms and the rest are done",
			func = function()
				local timers = captureTimers()
				captureSends()
				local admin = fakePlayer(13, true)
				NW.Recipients = function() return {admin} end

				GetConVar("navmeshng_navwave"):SetString("0")
				expect(NW.OnGenerated({})).to.equal(0)
				expect(NW.Sending(admin)).to.beFalse()

				GetConVar("navmeshng_navwave"):SetString("1")
				expect(NW.OnGenerated({})).to.equal(1)

				local working, was = true, NW.Working
				NW.Working = function() return working end
				timers.navmeshng_navwave_wait.fn()
				local early = NW.Sending(admin)
				working = false
				timers.navmeshng_navwave_wait.fn()
				NW.Working = was

				expect(early).to.beFalse()
				expect(NW.Sending(admin)).to.beTrue()
			end
		},
		{
			name = "g. a player who leaves during the send ends it, with no error; one who leaves during the snapshot is never sent to",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				local ply = fakePlayer(14, true)

				NW.Start({ply})
				build(timers)
				local name = "navmeshng_navwave_send_14"
				timers[name].fn() -- the begin
				ply.valid = false

				local ok, err = pcall(timers[name].fn)
				expect(ok).to.beTrue()
				expect(err).to.beNil()
				expect(NW.Sending(ply)).to.beFalse()

				-- he leaves while the snapshot is still being built
				timers = captureTimers()
				sent = captureSends()
				local gone = fakePlayer(19, true)
				NW.Start({gone})
				gone.valid = false
				build(timers)
				expect(timers["navmeshng_navwave_send_19"]).to.beNil()
				expect(#sent).to.equal(0)
				expect(NW.Sending(gone)).to.beFalse()
			end
		},
		{
			name = "h. a second send to the same player restarts the first: one begin, one full plan",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				local ply = fakePlayer(15, true)

				NW.Start({ply})
				build(timers)
				local name = "navmeshng_navwave_send_15"
				timers[name].fn() -- the first send had begun
				NW.Start({ply})
				build(timers)

				expect(timers[name].created).to.equal(2)

				sent = captureSends() -- count from the second send only
				runAll(timers, name)
				expect(#sent).to.equal(#NS.Plan(#navmesh.GetAllNavAreas(), 0))
			end
		},
		{
			name = "i. a mesh over the limit of the message is cut: the begin says so, and only the cut mesh is sent",
			func = function()
				local timers = captureTimers()
				local sent = captureSends()
				local n = #navmesh.GetAllNavAreas()
				expect(n > 10).to.beTrue()
				NS.MAX_AREAS = 10

				NW.Start({fakePlayer(16, true)})
				build(timers)
				runAll(timers, "navmeshng_navwave_send_16")

				expect(NW.lastBegin.cut).to.beTrue()
				expect(NW.lastBegin.areas).to.equal(10)
				expect(#sent).to.equal(3) -- a begin, one batch of 10 areas, an end
				expect(sent[2].bits).to.equal(ENGINE_BITS + 3 + 10 + (8 * 18 + 9) * 10)
			end
		},
		{
			name = "l. a start while the snapshot is being built joins it: both players are sent the same mesh",
			func = function()
				local timers = captureTimers()
				captureSends()
				local a, b = fakePlayer(20, true), fakePlayer(21, true)

				NW.Start({a})
				NW.Start({b})
				expect(NW.IsBuilding()).to.beTrue()
				build(timers)

				expect(timers["navmeshng_navwave_send_20"]).to.exist()
				expect(timers["navmeshng_navwave_send_21"]).to.exist()
				expect(NW.Sending(a)).to.beTrue()
				expect(NW.Sending(b)).to.beTrue()
			end
		},
		{
			name = "m. the snapshot is built over frames: one step of the timer does not read a whole big mesh",
			func = function()
				local timers = captureTimers()
				captureSends()
				local n = #navmesh.GetAllNavAreas()
				expect(n > 1000).to.beTrue()
				NavMeshNG.SliceSeconds = function() return 0 end -- a slice of no time: each step still reads a few areas, never all of them

				NW.Start({fakePlayer(22, true)})
				timers[BUILD].fn()

				expect(NW.IsBuilding()).to.beTrue()
				build(timers)
				expect(NW.IsBuilding()).to.beFalse()
				expect(timers["navmeshng_navwave_send_22"]).to.exist()
			end
		},
		{
			name = "n. the path search follows the links: a wall (no link) blocks it, a shortcut wins, MAX_RADIUS ends it, and it is resumable",
			func = function()
				-- 1 -- 2 -- 3 in a row, plus a direct link 1 -- 3, plus 4 next to 1 (50 u) with no link at all
				local S = {n = 4, cx = {0, 100, 100, 50}, cy = {0, 0, 100, 0}, cz = {0, 0, 0, 0}}
				local adj = {{2, 3}, {1, 3}, {2, 1}, {}}
				local g = NW.NewGeodesic(S, function(i) return adj[i] end, 1)

				expect(g:Step(1)).to.beFalse() -- resumable: one area settled
				local guard = 0

				while not g:Step(10) do
					guard = guard + 1
					if guard > 100 then error("the search never finished") end
				end

				expect(g.dist[1]).to.equal(0)
				expect(g.dist[2]).to.beBetween(99.9, 100.1)
				expect(g.dist[3]).to.beBetween(141, 142) -- the direct link, not 200 by the row
				expect(g.dist[4]).to.beNil() -- 50 u away as the crow flies, no path

				-- a chain whose third area lies at 10000 u: at MAX_RADIUS, no distance
				local far = {n = 3, cx = {0, 5000, 10000}, cy = {0, 0, 0}, cz = {0, 0, 0}}
				local chain = {{2}, {1, 3}, {2}}
				local g2 = NW.NewGeodesic(far, function(i) return chain[i] end, 1)

				while not g2:Step(10) do end

				expect(g2.dist[2]).to.beBetween(4999, 5001)
				expect(g2.dist[3]).to.beNil()

				-- no start area: nothing is reached
				local g3 = NW.NewGeodesic(far, function(i) return chain[i] end, nil)
				expect(g3:Step(10)).to.beTrue()
				expect(next(g3.dist)).to.beNil()
			end
		},
		{
			name = "o. the start area is the one that holds the player, not the one whose middle is nearest",
			func = function()
				local snap = {
					n = 2,
					x0 = {0, 1010}, x1 = {1000, 1030}, y0 = {0, 0}, y1 = {1000, 20},
					zNW = {0, 0}, zNE = {0, 0}, zSE = {0, 0}, zSW = {0, 0}
				}

				-- (950, 10): inside the big area 1, though the middle of the small area 2 (1020, 10) is nearer than the middle of 1 (500, 500)
				expect(NW.Nearest(snap, 950, 10, 0)).to.equal(1)
				expect(NW.Nearest(snap, 1025, 10, 0)).to.equal(2)
				expect(NW.Nearest({n = 0, x0 = {}, x1 = {}, y0 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}}, 0, 0, 0)).to.beNil()
			end
		},
		{
			name = "p. the wire carries each area's path length in 9 bits (511 = none), the start area is 0, and the search is spread over frames like the snapshot",
			func = function()
				expect(NW.Quantize(nil)).to.equal(511)
				expect(NW.Quantize(0)).to.equal(0)
				expect(NW.Quantize(19.9)).to.equal(0)
				expect(NW.Quantize(20)).to.equal(1)
				expect(NW.Quantize(5990)).to.equal(299)
				expect(NW.Quantize(9999)).to.equal(499) -- the last bucket before MAX_RADIUS, under the 511 of no path

				local timers = captureTimers()
				captureSends()
				local written = {}
				local realWrite = net.WriteUInt

				net.WriteUInt = function(v, bits)
					if bits == 9 then written[#written + 1] = v end

					return realWrite(v, bits)
				end

				local n = #navmesh.GetAllNavAreas()
				NavMeshNG.SliceSeconds = function() return 0 end

				local steps = 0
				NW.Start({fakePlayer(23, true)})
				local b = timers[BUILD]

				while NW.IsBuilding() do
					b.fn()
					steps = steps + 1
					if steps > 100000 then error("never finished") end
				end

				-- reading n areas takes at least n / 64 steps; the search is spread over frames too
				expect(steps > math.ceil(n / 64) + 10).to.beTrue()

				local ok, err = pcall(runAll, timers, "navmeshng_navwave_send_23")
				net.WriteUInt = realWrite
				expect(ok).to.beTrue()
				expect(err).to.beNil()

				expect(#written).to.equal(n) -- one length an area
				local lowest, some = 511, false

				for _, v in ipairs(written) do
					expect(v).to.beBetween(0, 511)
					if v < lowest then lowest = v end
					if v ~= 511 then some = true end
				end

				expect(lowest).to.equal(0) -- the area where the player stands
				expect(some).to.beTrue()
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
