-- THE TOOL "Compare navmeshes", SERVER HALF (lua/navmeshng/sv_navcompare.lua; owner, 2026-12-30): the mesh of the map is copied for the drawing, ours is made in memory and copied too, then the mesh of the map is loaded
-- again from its file. The clicks only change what is drawn. GLuaTest format, server realm, one frame: the mesh, the generation and the time are made up (CM.World).

local CM
local undo, log, world, done, wait, clock, sent = {}, nil, nil, nil, nil, 0, nil

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function said() return table.concat(log, " ") end

local ply = {IsValid = function() return true end}

return {
	groupName = "NavMeshNG compare two navmeshes (server)",
	beforeEach = function()
		CM = NavMeshNG.NavCompare
		undo, log, done, wait, clock, sent = {}, {}, nil, nil, 100, {}
		world = {areas = 10, origin = "engine", file = true, busy = false, trial = true, mesh = "theirs"}

		stub(CM, "World", {
			areas = function() return world.areas end,
			origin = function() return world.origin end,
			file = function() return world.file end,
			source = function() return "an addon" end,
			busy = function() return world.busy end,
			trial = function() return world.trial end,
			now = function() return clock end,
			snapshot = function() log[#log + 1] = "copy:" .. world.mesh return {n = world.areas, links = {n = 4}, ladders = {}, unused = {}, live = {1}, nav = {1}, index = {}, known = {}, mesh = world.mesh} end,
			generate = function(_, fn) log[#log + 1] = "generate" done = fn return true end,
			load = function() log[#log + 1] = "load" world.mesh, world.areas, world.trial = "theirs", 10, false end,
			after = function(delay, fn) wait = {delay = delay, fn = fn} end,
			tell = function(p, text) sent[#sent + 1] = text or "state" end
		})

		for _, k in ipairs({"before", "after", "working", "asked", "askedBy", "source"}) do stub(CM, k, nil) end
	end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end
	end,
	cases = {
		{
			name = "where the mesh of the map comes from, in words: the file of the game folder, the addon by its name and number, the map itself, a folder of addons, another game, no file; in the order of the engine",
			func = function()
				local there = {}
				local F = {
					exists = function(path, where) return there[where .. ":" .. path] == true end,
					addons = {{title = "Off", wsid = "1", mounted = false}, {title = "Fixed mesh", wsid = "28", mounted = true}, {title = "The map", wsid = "30", mounted = true}},
					folders = {"my_addon"},
					games = {{title = "Counter-Strike", folder = "cstrike", mounted = true}}
				}

				local function from() return CM.From(F, "gm_x") end

				expect(from()).to.equal("no file: it was made while the map runs")
				there["cstrike:maps/gm_x.nav"] = true
				expect(from()).to.equal("from the game Counter-Strike")
				there["MOD:addons/my_addon/maps/gm_x.nav"] = true
				expect(from()).to.equal("from the addon folder addons/my_addon")
				there["BSP:maps/gm_x.nav"] = true
				expect(from()).to.equal("packed in the map gm_x.bsp")
				there["The map:maps/gm_x.bsp"] = true
				expect(from()).to.equal("packed in the map gm_x.bsp, of the addon \"The map\" (Workshop 30)")
				there["Off:maps/gm_x.nav"] = true
				expect(from()).to.contain("packed")
				there["Fixed mesh:maps/gm_x.nav"] = true
				expect(from()).to.equal("from the addon \"Fixed mesh\" (Workshop 28)")
				there["MOD:maps/gm_x.nav"] = true
				expect(from()).to.equal("from the file garrysmod/maps/gm_x.nav")
			end
		},
		{
			name = "the button asks once more before it starts, and forgets the question after a few seconds",
			func = function()
				CM.Press(ply)
				expect(CM.Asking(ply)).to.equal(CM.CONFIRM) -- the client shows it in large, with the time left
				expect(said()).to.equal("")
				clock = clock + CM.CONFIRM + 1
				expect(CM.Asking(ply)).to.equal(0)
				CM.Press(ply)
				expect(said()).to.equal("")
				CM.Press({}) -- somebody else: their own first press
				expect(said()).to.equal("")
				CM.Press(ply)
				expect(said()).to.equal("")
				clock = clock + 1
				CM.Press(ply)
				expect(CM.Asking(ply)).to.equal(0)
				expect(said()).to.equal("copy:theirs generate")
			end
		},
		{
			name = "the whole way: the mesh of the map is copied, ours is made and copied once it is quiet, the mesh of the map is loaded again; then there is nothing left to do",
			func = function()
				CM.Press(ply) CM.Press(ply)
				expect(CM.Press(ply)).to.contain("Already")
				world.mesh, world.areas = "ours", 7
				done({areas = 7})
				expect(said()).to.equal("copy:theirs generate")
				world.busy = true -- the blocked marks are still being put
				wait.fn()
				expect(said()).to.equal("copy:theirs generate")
				world.busy = false
				wait.fn()
				expect(said()).to.equal("copy:theirs generate copy:ours load")
				expect(CM.working).to.beNil()
				expect(CM.before.n).to.equal(10)
				expect(CM.after.n).to.equal(7)
				expect(CM.after.live == nil and CM.after.nav == nil).to.beTrue() -- the areas are gone
				expect(CM.Press(ply)).to.contain("Nothing to do")
				expect(said()).to.equal("copy:theirs generate copy:ours load")
			end
		},
		{
			name = "a generation that fails or is stopped: the mesh of the map is loaded again only when it was touched, and one can try again",
			func = function()
				CM.Press(ply) CM.Press(ply)
				done(nil, "cancelled")
				expect(said()).to.equal("copy:theirs generate")
				expect(CM.working).to.beNil()
				expect(CM.after).to.beNil()
				expect(sent[#sent]).to.contain("cancelled")

				CM.Press(ply) CM.Press(ply)
				world.areas = 3
				done(nil, "error")
				expect(said()).to.equal("copy:theirs generate copy:theirs generate load")
			end
		},
		{
			name = "another mesh is made or loaded meanwhile: it is left alone",
			func = function()
				CM.Press(ply) CM.Press(ply)
				done({areas = 7})
				world.trial = false
				wait.fn()
				expect(said()).to.equal("copy:theirs generate")
				expect(CM.working == nil and CM.after == nil and CM.before == nil).to.beTrue()
			end
		},
		{
			name = "no comparison without a mesh of somebody else that can be loaded again: none, ours, one with no file, a generation that runs",
			func = function()
				world.areas = 0
				expect(CM.Press(ply)).to.contain("no navmesh")
				world.areas, world.origin = 10, "generator"
				expect(CM.Press(ply)).to.contain("already made by NavMeshNG")
				world.origin, world.file = "engine", false
				expect(CM.Press(ply)).to.contain("no file")
				world.file, world.busy = true, true
				expect(CM.Press(ply)).to.contain("is running")
				expect(said()).to.equal("")
			end
		},
		{
			name = "a mesh that becomes ready by another way ends the comparison; ours for the trial, and the map's own that comes back, do not",
			func = function()
				CM.before, CM.after = {n = 1}, {n = 2}
				CM.working = true
				CM.MeshReady({source = "loaded"})
				expect(CM.before ~= nil and CM.after ~= nil).to.beTrue()
				CM.working = nil
				CM.MeshReady({source = "generated"})
				expect(CM.before == nil and CM.after == nil).to.beTrue()
			end
		},
		{
			name = "a mesh made for a trial is announced as one, plays no wave, keeps no bar for the rooms, and nothing is computed from it or thrown away on the disk",
			func = function()
				local NP, tick, info = NavMeshNG.NavPrep, nil, nil
				local did = {}
				stub(NavMeshNG, "EveryTick", function(_, fn) tick = fn end)
				stub(NavMeshNG, "Emit", function(name, a) if name == "NavMeshNG_MeshReady" then info = a end end)
				stub(NavMeshNG.NavAfter, "Begin", function() did[#did + 1] = "after" end)
				stub(NavMeshNG.NavWave, "OnGenerated", function() did[#did + 1] = "wave" end)
				stub(NP, "Generate", function() return {areas = 5, seconds = 1} end)
				stub(NP, "last", NP.last)
				local NF = NavMeshNG.Bridge.Fallback()
				stub(NF, "builtFor", NF.builtFor)
				stub(NF, "lastBuild", NF.lastBuild)
				NP.Start({cell = 13, replace = true, trial = true})
				tick()
				expect(table.concat(did, " ")).to.equal("")
				expect(info.trial).to.beTrue()
				NP.ClearReplaced()

				stub(NavMeshNG.NavParts, "Renewed", function() did[#did + 1] = "thrown away" end)
				stub(NavMeshNG.ZonesServer, "Start", function() did[#did + 1] = "zones" end)
				stub(NavMeshNG.RoomsServer, "Start", function() did[#did + 1] = "rooms" end)
				local ready = hook.GetTable().NavMeshNG_MeshReady

				for _, id in ipairs({"navmeshng_navparts", "navmeshng_zones", "navmeshng_rooms"}) do
					expect(ready[id]).to.exist()
					ready[id](info)
				end

				expect(table.concat(did, " ")).to.equal("")
			end
		}
	}
}
