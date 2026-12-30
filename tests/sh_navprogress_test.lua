-- O3 (the owner: "a small progress bar at the top of the screen while our generator runs", the section on generating with our generator from the game): the pure model
-- lua/navmeshng/sh_navprogress.lua. The global percentage weighs the phases by their measured share of the time, never goes back, never passes 99 % before the end; the time left is
-- shown only once it is steady; the network message is bounded. GLuaTest format, server realm (the module is shared), pure.
--   NPG.New(weights) -> p; p:Update(phase, done, total, now); p:Pct(); p:Eta(now); p:Finish(ok, text); NPG.Encode(p, now) / NPG.Decode(t); NPG.PHASES; NPG.LABELS

local NPG

return ({
	groupName = "NavMeshNG generator progress (O3, shared, pure)",
	beforeEach = function()
		if not NavMeshNG.NavProgress then NavMeshNG.Include("navmeshng/sh_navprogress.lua") end
		NPG = NavMeshNG.NavProgress
	end,
	cases = {
		{
			name = "the phases, in order, with labels and weights that add up to 1",
			func = function()
				expect(NPG.PHASES[1]).to.equal("sampling")
				local sum = 0

				for _, ph in ipairs(NPG.PHASES) do
					expect(NPG.LABELS[ph]).to.exist()
					sum = sum + NPG.WEIGHTS[ph]
				end

				expect(math.abs(sum - 1) < 1e-6).to.beTrue()
			end
		},
		{
			name = "weighting: half of a phase that weighs 0.5 after nothing is 25 %; the next phase starts where the last one ended",
			func = function()
				local p = NPG.New({sampling = 0.5, rectangles = 0.5})
				p:Update("sampling", 50, 100, 1)
				expect(math.abs(p:Pct() - 0.25) < 1e-6).to.beTrue()
				p:Update("rectangles", 0, 10, 2)
				expect(math.abs(p:Pct() - 0.5) < 1e-6).to.beTrue()
				p:Update("rectangles", 5, 10, 3)
				expect(math.abs(p:Pct() - 0.75) < 1e-6).to.beTrue()
			end
		},
		{
			name = "monotone: a total that grows (the estimate of the cells was low), a phase that comes back, never move the bar back; 99 % at most before Finish",
			func = function()
				local p = NPG.New({sampling = 0.5, rectangles = 0.5})
				p:Update("sampling", 90, 100, 1)
				local a = p:Pct()
				p:Update("sampling", 95, 200, 2) -- the cells passed the estimate
				expect(p:Pct() >= a).to.beTrue()
				p:Update("rectangles", 10, 10, 3)
				expect(p:Pct() <= 0.99).to.beTrue()
				p:Update("sampling", 1, 100, 4) -- an earlier phase reported late
				expect(p:Pct() >= 0.99 - 1e-9).to.beTrue()
				p:Finish(true, "built")
				expect(p:Pct()).to.equal(1)
				expect(p.state).to.equal("done")
			end
		},
		{
			name = "time left: hidden at the start and while the rate jumps, shown once steady, about right",
			func = function()
				local p = NPG.New({sampling = 1})
				p:Update("sampling", 1, 100, 0.5)
				expect(p:Eta(0.5)).to.beNil()
				for t = 1, 10 do
					p:Update("sampling", t * 5, 100, t)
				end
				local eta = p:Eta(10)
				expect(eta).to.exist()
				expect(eta).to.beBetween(8, 12) -- 50 % in 10 s: about 10 s left
			end
		},
		{
			name = "the second bar: the share of the step under way, 0 to 100, back to 0 with the next step, never back inside one, not moved by a late word of an earlier step",
			func = function()
				local p = NPG.New({sampling = 0.5, rectangles = 0.4, links = 0.1})
				p:Update("sampling", 50, 100, 1)
				expect(NPG.Encode(p).share).to.equal(50)
				p:Update("sampling", 60, 200, 2) -- the total was guessed too low
				expect(NPG.Encode(p).share).to.equal(50)
				p:Update("sampling", 100, 100, 3)
				expect(NPG.Encode(p).share).to.equal(100)
				p:Update("rectangles", 0, 1, 4)
				expect(NPG.Encode(p).share).to.equal(0)
				expect(NPG.Encode(p).pct).to.equal(50)
				p:Update("rectangles", 1, 4, 5)
				p:Update("sampling", 9, 10, 6)
				expect(NPG.Encode(p).share).to.equal(25)
				expect(NPG.Encode(p).phase).to.equal("rectangles")
			end
		},
		{
			name = "the second bar: a step made of several passes gives each its part (from, to), the main bar goes with it",
			func = function()
				local p = NPG.New({sampling = 0.5, rectangles = 0.5})
				p:Update("sampling", 1, 2, 1, 0, 0.8)
				expect(NPG.Encode(p).share).to.equal(40)
				expect(NPG.Encode(p).pct).to.equal(20)
				p:Update("sampling", 0, 1, 2, 0.8, 1)
				expect(NPG.Encode(p).share).to.equal(80)
				p:Update("sampling", 1, 2, 3, 0.8, 1)
				expect(NPG.Encode(p).share).to.equal(90)
				expect(NPG.Encode(p).pct).to.equal(45)
			end
		},
		{
			name = "the second bar is hidden rather than wrong: a step whose total nobody knows, the end of the run, a bar of one step only (the main one says it already)",
			func = function()
				local p = NPG.New({areas = 0.5, saving = 0.25, zones = 0.25})
				p:Update("areas", 1, 2, 1)
				p:Update("saving", nil, nil, 2)
				expect(NPG.Encode(p).phase).to.equal("saving")
				expect(NPG.Encode(p).share).to.equal(NPG.NO_SHARE)
				expect(NPG.Decode(NPG.Encode(p)).share).to.beNil()
				p:Update("zones", nil, nil, 3)
				expect(NPG.Encode(p).share).to.equal(NPG.NO_SHARE)
				p:Update("zones", 1, 4, 4)
				p:Update("zones", nil, nil, 5) -- who looks from outside knows no number: what the step said stays
				expect(NPG.Decode(NPG.Encode(p)).share).to.equal(25)

				p:Finish(true)
				expect(NPG.Encode(p).share).to.equal(NPG.NO_SHARE)
				p.state = "failed"
				expect(NPG.Encode(p).share).to.equal(NPG.NO_SHARE)

				p = NPG.New({rooms = 1})
				p:Update("rooms", 1, 2, 1)
				expect(NPG.Encode(p).pct).to.equal(50)
				expect(NPG.Encode(p).share).to.equal(NPG.NO_SHARE)

				-- the wire: 7 bits, nothing trusted
				expect(NPG.NO_SHARE > 100 and NPG.NO_SHARE < 128).to.beTrue()
				expect(NPG.Decode({phase = "areas", pct = 1, state = 0, share = 0}).share).to.equal(0)
				expect(NPG.Decode({phase = "areas", pct = 1, state = 0, share = 100}).share).to.equal(100)
				for _, bad in ipairs({101, -1, "x"}) do expect(NPG.Decode({phase = "areas", pct = 1, state = 0, share = bad}).share).to.beNil() end
				expect(NPG.Decode({phase = "areas", pct = 1, state = 0}).share).to.beNil()
				expect(NPG.Decode({phase = "areas", pct = 100, state = 1, share = 50}).share).to.beNil()
			end
		},
		{
			name = "failure: Finish(false) keeps the percentage, says why, state failed",
			func = function()
				local p = NPG.New({sampling = 1})
				p:Update("sampling", 30, 100, 1)
				p:Finish(false, "the map needs about 1500000 cells")
				expect(p.state).to.equal("failed")
				expect(p:Pct() < 0.99).to.beTrue()
				expect(p.text).to.contain("1500000")
			end
		},
		{
			name = "the network message is only what the bar needs: the phase, the percent 0..100 as an integer, the state (no time left, no free text: the end line is a chat line)",
			func = function()
				local p = NPG.New({sampling = 1})
				p:Update("sampling", 30, 100, 1)
				local m = NPG.Encode(p, 1)
				expect(m.pct).to.equal(30)
				expect(m.state).to.equal(0)
				expect(m.phase).to.equal("sampling")
				expect(m.eta).to.equal(nil)
				expect(m.text).to.equal(nil)
				p:Finish(false, string.rep("x", 500))
				m = NPG.Encode(p, 2)
				expect(m.state).to.equal(2)
				expect(m.text).to.equal(nil)
				local back = NPG.Decode({pct = 250, eta = -5, state = 7, phase = "?", text = 3})
				expect(back.pct).to.equal(100)
				expect(back.state).to.equal(0)
				expect(back.phase).to.equal("")
				expect(back.eta).to.equal(nil)
				expect(back.text).to.equal(nil)
				expect(NPG.SEND_INTERVAL >= 0.25).to.beTrue() -- 4 a second at most
			end
		},
		{
			name = "the words are English only (owner, 2026-12-13): every label is plain ASCII, the title of the bar has no time left, there is no French table and no per-language note",
			func = function()
				for _, ph in ipairs(NPG.PHASES) do
					expect(string.find(NPG.LABELS[ph], "^[%w%s%.%-]+$")).to.exist()
				end

				expect(NPG.TEXT).to.equal(nil)
				expect(NPG.NOTES).to.equal(nil)
				expect(NPG.Note).to.equal(nil)
				expect(NPG.Lang).to.equal(nil)
				expect(NPG.LABELS_EN).to.equal(nil)
				expect(NPG.Title({phase = "sampling", pct = 12, state = 0})).to.equal("Navmesh: Sampling...  12 %")
				expect(NPG.Title({phase = "areas", pct = 100, state = 1})).to.equal("Navmesh: done")
				expect(NPG.Title({phase = "", pct = 0, state = 2})).to.equal("Navmesh: failed")
				expect(NPG.LABELS.dump).to.beNil() -- a phase nobody sends
			end
		},
		{
			name = "the tag beside the title: a mesh made again because the generator has a new version says so to every player (owner, 2026-12-29: 'why again, I did it already'), nothing in the other cases",
			func = function()
				local p = NPG.New({sampling = 1})
				expect(NPG.Encode(p).newVersion).to.beFalse()
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.beNil()

				p.newVersion = true
				p:Update("sampling", 30, 100, 1)
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.equal("New generator version")
				p:Finish(true)
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.equal("New generator version")
				p:Finish(false)
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.beNil() -- failed: the red title alone
				expect(NPG.Decode({phase = "sampling", pct = 1, state = 0, newVersion = 1}).newVersion).to.beFalse()

				-- with the versions (owner, 2026-12-29): from the one of the mesh to ours; none noted in the mesh (made before 2026-12-15): V?
				p = NPG.New({sampling = 1})
				p.newVersion, p.from, p.to = true, 20, 22
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.equal("New generator version: V20 -> V22")
				p.from = nil
				expect(NPG.Encode(p).from).to.equal(0)
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.equal("New generator version: V? -> V22")
				p.newVersion = false
				expect(NPG.Tag(NPG.Decode(NPG.Encode(p)))).to.beNil()
			end
		},
		{
			name = "the hint under the bar: where the automatic generation is turned off, with the player's own key; no key: the menu by its name; no spawn menu in this gamemode: the command",
			func = function()
				expect(NPG.Hint("q", true)).to.equal("Automatic generation can be turned off: Q > Utilities > NavMeshNG")
				expect(NPG.Hint("mouse4", true)).to.equal("Automatic generation can be turned off: MOUSE4 > Utilities > NavMeshNG")
				expect(NPG.Hint(nil, true)).to.equal("Automatic generation can be turned off: spawn menu > Utilities > NavMeshNG")
				expect(NPG.Hint("", true)).to.equal(NPG.Hint(nil, true))
				expect(NPG.Hint("q", false)).to.equal("Automatic generation can be turned off: navmeshng_set auto 0 in the console")
			end
		},
		{
			name = "the end line, every case, exact: saved, not saved (save off), not saved (the write failed), failed, cancelled; one short line each",
			func = function()
				expect(NPG.EndText({ok = true, areas = 39561, saved = "saved", map = "gm_construct"})).to.equal("The navmesh is ready (39561 areas) and applied now. It was saved to maps/gm_construct.nav.")
				expect(NPG.EndText({ok = true, areas = 5, saved = "off", map = "gm_construct"})).to.equal("The navmesh is ready (5 areas) and applied now. It was not saved.")
				expect(NPG.EndText({ok = true, areas = 5, saved = "failed", map = "gm_construct"})).to.equal("The navmesh is ready (5 areas) and applied now. Saving it to maps/gm_construct.nav failed, so it is not saved.")
				expect(NPG.EndText({ok = true, areas = 1, saved = "off"})).to.equal("The navmesh is ready (1 area) and applied now. It was not saved.")
				-- a bot that was there before the first mesh of the map may never look for one again
				expect(NPG.EndText({ok = true, areas = 5, saved = "off", bots = true})).to.equal("The navmesh is ready (5 areas) and applied now. It was not saved. NextBots that were here before it may not see it: spawn them again.")
				expect(#NPG.EndText({ok = true, areas = 123456789, saved = "failed", map = string.rep("m", 64), bots = true}) <= 240).to.beTrue()
				expect(NPG.EndText({ok = false, why = "x", bots = true})).to.equal("The navmesh could not be built: x.")
				expect(NPG.EndText({ok = false, why = "the map needs about 1500000 cells."})).to.equal("The navmesh could not be built: the map needs about 1500000 cells.")
				expect(NPG.EndText({ok = false, why = "error: boom"})).to.equal("The navmesh could not be built: error: boom.")
				expect(NPG.EndText({ok = false})).to.equal("The navmesh could not be built.")
				expect(NPG.EndText({ok = false, why = "cancelled"})).to.equal("The navmesh generation was cancelled.")
				expect(NPG.EndText({cancelled = true})).to.equal("The navmesh generation was cancelled.")

				-- a long reason is cut: the line stays under the chat limit (200 bytes of text), whatever happens
				local long = NPG.EndText({ok = false, why = string.rep("y", 600)})
				expect(#long <= 200).to.beTrue()
				expect(string.sub(long, 1, 33)).to.equal("The navmesh could not be built: y")
				expect(NPG.EndText({ok = true, areas = 123456789, saved = "saved", map = string.rep("m", 60)}) ~= nil).to.beTrue()
				expect(#NPG.EndText({ok = true, areas = 123456789, saved = "saved", map = string.rep("m", 60)}) <= 200).to.beTrue()
			end
		}
	}
})
