-- What follows a generation (lua/navmeshng/sv_navafter.lua): the save, the in/out map, the rooms and the send to the players keep the ONE bar of the generation until nothing works any more.
-- The owner, 2026-12-27: "he has no feedback, he thinks it is over and it is not". GLuaTest format, server realm; the work and the messages are made up.

local NA, NP, NPG
local real, sent, work

local function job(weights)
	local p = NPG.New(weights)
	p:Update("areas", 1, 1, 1)

	return {progress = p, sendAt = 0, everyone = true}
end

return ({
	groupName = "NavMeshNG what follows a generation (one bar)",
	beforeEach = function()
		NA, NP, NPG = NavMeshNG.NavAfter, NavMeshNG.NavPrep, NavMeshNG.NavProgress
		if not NA then return end

		sent, work = {}, {}
		real = {Step = NA.Step, SendProgress = NP.SendProgress}
		NA.Step = function() return work[1], work[2] end
		NP.SendProgress = function(j) sent[#sent + 1] = NPG.Encode(j.progress) return true end
	end,
	afterEach = function()
		if not real then return end

		NA.Stop()
		NA.Step, NP.SendProgress = real.Step, real.SendProgress
		real = nil
	end,
	cases = {
		{
			name = "the bar goes on through the save, the in/out map, the rooms and the send, never back, and is done only after the last one",
			func = function()
				expect(NA).to.exist()
				local last = 0
				NA.Begin(job())
				expect(timer.Exists(NA.TIMER)).to.beTrue()

				for _, phase in ipairs({"saving", "zones", "rooms", "sending"}) do
					work = {phase, 0.5}
					NA.Tick()
					local m = sent[#sent]
					expect(m.phase).to.equal(phase)
					expect(m.state).to.equal(0)
					expect(m.pct >= last).to.beTrue()
					expect(m.pct < 100).to.beTrue()
					last = m.pct
				end

				work = {}
				NA.Tick()
				expect(sent[#sent].state).to.equal(1)
				expect(sent[#sent].pct).to.equal(100)
				expect(NA.Job()).to.beNil()
				expect(timer.Exists(NA.TIMER)).to.beFalse()
			end
		},
		{
			name = "the in/out map and the rooms feed that bar while it is there, and make their own when they are computed alone",
			func = function()
				expect(NA).to.exist()
				expect(NA.Progress("zones", 1, 2)).to.beFalse()

				NA.Begin(job())
				local z, r = {}, {}
				NavMeshNG.ZonesServer.Progress(z, 1, 2)
				NavMeshNG.ZonesServer.Progress(z, 1, 1, true)
				NavMeshNG.RoomsServer.Progress(r, 1, 2)
				NavMeshNG.RoomsServer.Progress(r, 100, 100, true, true)
				expect(z.bar).to.beNil()
				expect(r.bar).to.beNil()
				expect(#sent).to.equal(4)

				for _, m in ipairs(sent) do expect(m.state).to.equal(0) end

				NA.Stop()
				NavMeshNG.ZonesServer.Progress(z, 1, 1, true)
				expect(z.bar).to.exist()
				expect(sent[#sent].state).to.equal(1)

				-- a failure has its own line, with the bar of the generation up too
				NA.Begin(job())
				local n = #sent
				NavMeshNG.RoomsServer.Progress(r, 0, 100, true, false)
				expect(r.bar).to.exist()
				expect(#sent).to.equal(n + 1)
				expect(sent[#sent].state ~= 1).to.beTrue()
			end
		},
		{
			name = "the second bar: what the pass said stays while the look from outside knows no number; the save has none; the send has its own",
			func = function()
				expect(NA).to.exist()
				local function share() return NPG.Decode(sent[#sent]).share end

				NA.Begin(job())
				work = {"saving"}
				NA.Tick()
				expect(sent[#sent].phase).to.equal("saving")
				expect(share()).to.beNil()

				work = {"zones"}
				NA.Tick()
				expect(share()).to.beNil()
				NavMeshNG.ZonesServer.Progress({}, 1, 4)
				expect(share()).to.equal(25)
				NA.Tick()
				expect(share()).to.equal(25)

				work = {"rooms"}
				NA.Tick()
				NavMeshNG.RoomsServer.Progress({}, 60, 100)
				NA.Tick()
				expect(share()).to.equal(60)

				work = {"sending", 0.5}
				NA.Tick()
				expect(share()).to.equal(50)
				work = {}
				NA.Tick()
				expect(share()).to.beNil()
			end
		},
		{
			name = "another generation takes the bar over",
			func = function()
				expect(NA).to.exist()
				NA.Begin(job())
				hook.GetTable().NavMeshNG_GenerationStarted.navmeshng_navafter()
				expect(NA.Job()).to.beNil()
				expect(timer.Exists(NA.TIMER)).to.beFalse()
				expect(#sent).to.equal(0) -- no "done" for a run that goes on
			end
		},
		{
			name = "the steps in their order: the save, the in/out map, the rooms, the send of the wave, then nothing",
			func = function()
				expect(NA).to.exist()
				local NW, NB, ZS, RS = NavMeshNG.NavWave, NavMeshNG.NavBoot, NavMeshNG.ZonesServer, NavMeshNG.RoomsServer
				local keep = {NB.Working, ZS.Busy, RS.Busy, NW.SendPct, NavMeshNG.ReadyInfo, NP.Busy}
				local b, z, r, w, rest = true, true, true, 0.25, true
				NB.Working, ZS.Busy, RS.Busy = function() return b end, function() return z end, function() return r end
				NW.SendPct, NavMeshNG.ReadyInfo, NP.Busy = function() return w end, function() return {} end, function() return rest end

				local ok, err = pcall(function()
					local step = real.Step
					NA.Step = step -- NW.Working asks it
					expect((step())).to.equal("saving") b = false
					expect((step())).to.equal("zones") z = false
					expect((step())).to.equal("rooms") r = false
					expect((step())).to.equal("saving") -- the cover points, the blocked marks
					expect(NW.Working()).to.beTrue()
					rest = false
					expect(NW.Working()).to.beFalse()
					local phase, done = step()
					expect(phase).to.equal("sending")
					expect(done).to.equal(0.25)
					w = nil
					expect((step())).to.beNil()
				end)

				NB.Working, ZS.Busy, RS.Busy, NW.SendPct, NavMeshNG.ReadyInfo, NP.Busy = unpack(keep, 1, 6)
				assert(ok, err)
			end
		},
		{
			name = "the host of the game gets the mesh faster, never in a burst when a slow frame runs many ticks at once; a player of the network stays paced",
			func = function()
				local NS = NavMeshNG.NavShow
				expect(NS.Pace).to.exist()
				local now = 5
				local delay, reps, due = NS.Pace({IsListenServerHost = function() return true end}, 12, function() return now end)
				expect(delay).to.equal(0)
				expect(reps).to.equal(0) -- until the last batch: a tick may send nothing
				expect(due()).to.beTrue()
				expect(due()).to.beFalse() -- the same moment
				now = 5.5
				expect(due()).to.beTrue()

				for _, ply in ipairs({{}, {IsListenServerHost = function() return false end}}) do
					delay, reps, due = NS.Pace(ply, 12)
					expect(delay).to.equal(NS.INTERVAL)
					expect(reps).to.equal(12)
					expect(due() and due()).to.beTrue()
				end
			end
		},
		{
			name = "the removal of the old mesh has its own words on the bar and cannot be stopped half way",
			func = function()
				expect(NPG.LABELS.clearing).to.exist()
				expect(NP.PhaseCancelable("clearing")).to.beFalse()
				expect(NP.PhaseCancelable("edges")).to.beTrue()
			end
		}
	}
})
