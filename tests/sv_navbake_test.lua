-- Issue 1: the narrow / steep pass belongs to the generated mesh, not to every load of it (server, GLuaTest). Nothing here cuts a link of the live mesh: the engine calls are stubbed.
--   NSL.BAKED_GEN              the first generator version whose meshes hold the pass
--   NSL.State.Baked()          the loaded mesh is one of those
--   NSL.Bake(yield)            the pass inside a generation (the generation itself does not stop it)
--   NSL.LoadPass()             the pass at map load: nothing on a baked mesh, but the "dearer" marks of the soldier addon when he is there (no link changes)
-- and two faults found with it: the repair pass took a mesh of ours for the engine's, and both passes raised when the mesh was renewed inside one of their slices.

local NSL, NR, NP
local saved

return ({
	groupName = "NavBake: the narrow pass is baked at generation, not redone at load (issue 1)",
	beforeAll = function()
		NSL, NR, NP = NavMeshNG.NavSliver, NavMeshNG.NavRepair, NavMeshNG.NavPrep
	end,
	beforeEach = function()
		saved = {areas = NSL.State.Areas, busy = NSL.State.Busy, baked = NSL.State.Baked, start = NSL.Start, soldier = NavMeshNG.Bridge.Soldier, origin = NP.MeshOrigin, source = NP.MeshSource,
			rareas = NR.State.Areas, rbusy = NR.State.Busy, rsource = NR.State.Source, tick = NavMeshNG.EveryTick, report = ErrorNoHalt}
	end,
	afterEach = function()
		NSL.State.Areas, NSL.State.Busy, NSL.State.Baked, NSL.Start, NavMeshNG.Bridge.Soldier, NP.MeshOrigin, NP.MeshSource = saved.areas, saved.busy, saved.baked, saved.start, saved.soldier, saved.origin, saved.source
		NR.State.Areas, NR.State.Busy, NR.State.Source, NavMeshNG.EveryTick, ErrorNoHalt = saved.rareas, saved.rbusy, saved.rsource, saved.tick, saved.report
		NSL.Reset()
	end,
	cases = {
		{
			name = "a mesh of our generator from BAKED_GEN on is baked; an older one, or the engine's, is not",
			func = function()
				NP.MeshOrigin = function() return "generator", NSL.BAKED_GEN end
				expect(NSL.State.Baked()).to.beTrue()
				NP.MeshOrigin = function() return "generator", NSL.BAKED_GEN - 1 end
				expect(NSL.State.Baked()).to.beFalse()
				NP.MeshOrigin = function() return "generator" end -- version not noted
				expect(NSL.State.Baked()).to.beFalse()
				NP.MeshOrigin = function() return "engine" end
				expect(NSL.State.Baked()).to.beFalse()
				expect(NP.GEN_VERSION >= NSL.BAKED_GEN).to.beTrue()
			end
		},
		{
			name = "at map load a baked mesh is left alone; with the soldier addon only its marks are computed; another mesh gets the whole pass",
			func = function()
				local asked = {}
				NSL.Start = function(opt) asked[#asked + 1] = opt or {} return true end
				NSL.State.Baked = function() return true end
				NavMeshNG.Bridge.Soldier = function() return false end
				local ok, why = NSL.LoadPass()
				expect(ok).to.beFalse()
				expect(why).to.equal("baked")
				expect(#asked).to.equal(0)
				NavMeshNG.Bridge.Soldier = function() return true end
				NSL.LoadPass()
				expect(#asked).to.equal(1)
				expect(asked[1].marksOnly).to.beTrue()
				NSL.State.Baked = function() return false end
				NSL.LoadPass()
				expect(asked[2].marksOnly).toNot.equal(true)
			end
		},
		{
			name = "Bake runs inside a generation, Run does not",
			func = function()
				NSL.State.Busy = function() return true end
				NSL.State.Areas = function() return {} end
				expect(NSL.Run({}).skipped).to.equal("a generation runs")
				expect(NSL.Bake().skipped).to.equal("no mesh")
			end
		},
		{
			name = "the repair pass asks who MADE the mesh: a mesh of ours is not the engine's, even with no boot flow",
			func = function()
				NP.MeshSource = function() return "engine" end
				NP.MeshOrigin = function() return "generator", NP.GEN_VERSION end
				expect(NR.State.Source()).to.equal("generator")
			end
		},
		{
			name = "a mesh renewed inside a slice of the repair or of the narrow pass ends the run without an error",
			func = function()
				-- the repair pass only runs on the engine's mesh: say so, the live one may be ours (put back by afterEach)
				NR.State.Source = function() return "engine" end

				for _, P in ipairs({NR, NSL}) do
					local tick, raised = nil, nil
					NavMeshNG.EveryTick = function(_, fn) tick = fn end
					P.State.Busy = function() return false end
					P.State.Areas = function() NavMeshNG.Bridge.Changed("test: renewed inside a slice") return {} end
					P.Reset()
					expect((P.Start())).to.beTrue()
					local ok, err = pcall(tick)
					if not ok then raised = err end
					expect(raised).to.equal(nil)
					expect(P.Running()).to.beFalse()
				end
			end
		},
	}
})
