-- THE ROOMS OF THE SERVER (lua/navmeshng/sv_rooms.lua), GLuaTest, server realm. The scan, the finder, the files, the messages and the ticks are made up.
--   NavMeshNG.RoomsServer (S): .Start({force, sync}) / .Drop() / .Busy()   .RULE   seams .Scan .Find .Shoot .MapSize .Read .Write .Forget .Send .Progress
--   hooks NavMeshNG_RoomsStarted({map}), RoomsFinished(ok, why), RoomsReady({map, key, rooms, openings, buildings, source}), RoomsDropped()

if not NavMeshNG.RoomMap then NavMeshNG.Include("navmeshng/sh_roommap.lua") end
if not NavMeshNG.RoomsServer then NavMeshNG.Include("navmeshng/sv_rooms.lua") end

local S, R = NavMeshNG.RoomsServer, NavMeshNG.Rooms
local ID = "navmeshng_test_rooms"
local HOOKS = {"RoomsStarted", "RoomsFinished", "RoomsReady", "RoomsDropped"}
local undo, seen, files, sent, bars, scans, ticks, zones, errors, world, found

local function stub(tbl, key, value)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = value
end

-- two rooms of 4 x 4 cells with a passage between them; rooms = 0: a level with no roof
local function level(rooms)
	local w = {n = 0, g = 16, x0 = 8, y0 = 8, m = 0, doors = {}, ladders = {}, panes = {}}
	local f = {count = rooms, label = {}, openings = {}, buildings = {}, links = {}}

	for _, k in ipairs({"f", "c", "ix", "iy", "sky", "fill", "disp", "void", "a", "b", "axis", "walk", "see", "door"}) do w[k] = {} end

	for r = 1, rooms do
		f.buildings[1] = f.buildings[1] or {}
		f.buildings[1][r] = r

		for ix = 0, 3 do
			for iy = 0, 3 do
				local n = w.n + 1
				w.n, w.ix[n], w.iy[n], w.f[n], w.c[n], w.fill[n], f.label[n] = n, (r - 1) * 4 + ix, iy, 0, 128, false, r
			end
		end
	end

	if rooms > 1 then f.openings[1] = {x0 = 64, y0 = 16, x1 = 64, y1 = 48, z = 0, width = 32, bottom = 0, top = 108, sill1 = 0, sill2 = 0, kind = "passage", walk = true, see = true, r1 = 1, r2 = 2} end

	return w, f
end

local function names()
	local t = {}

	for _, e in ipairs(seen) do t[#t + 1] = e.name end

	return table.concat(t, " ")
end

local function tick(n)
	for _ = 1, n or 1 do
		for _, fn in pairs(table.Copy(ticks)) do fn() end
	end
end

local function player(role)
	return {role = role, IsValid = function(p) return not p.gone end, IsSuperAdmin = function(p) return p.role == "super" end, IsAdmin = function(p) return p.role ~= "guest" end,
		IsListenServerHost = function() return false end, ChatPrint = function() end, PrintMessage = function() end, Nick = function() return role end}
end

local function want(ply, on)
	local read = net.ReadBool
	net.ReadBool = function() return on end
	local ok, err = pcall(net.Receivers["navmeshng_rooms_want"], 1, ply)
	net.ReadBool = read

	if not ok then error(err, 0) end
end

return ({
	groupName = "NavRooms: the server makes the rooms, keeps them and tells the others (server)",
	beforeEach = function()
		undo, seen, files, sent, bars, scans, ticks, zones, errors = {}, {}, {}, {}, {}, 0, {}, false, {}
		world, found = level(2)

		for _, k in ipairs({"map", "index", "info"}) do stub(R, k, nil) end

		S.Drop() -- a computation of the server itself

		stub(S, "bytes", nil)
		stub(S, "watchers", {})
		stub(S, "Scan", function(yield, progress)
			scans = scans + 1
			progress(1, 2)
			yield()

			return world
		end)
		stub(S, "Find", function() return found end)
		stub(S, "Shoot", function() return true end)
		stub(S, "MapSize", function() return 1000 end)
		stub(S, "Areas", function() return 5 end)
		stub(S, "Read", function(path) return files[path] end)
		stub(S, "Write", function(path, bytes) files[path] = bytes return true end)
		stub(S, "Forget", function(path) files[path] = nil end)
		stub(S, "Send", function(ply, bytes) sent[#sent + 1] = {to = ply, bytes = bytes} end)
		stub(S, "Progress", function(_, done, total, finished, ok) bars[#bars + 1] = {done = done, total = total, finished = finished, ok = ok} end)
		stub(NavMeshNG, "EveryTick", function(id, fn) ticks[id] = fn end)
		stub(NavMeshNG, "StopTick", function(id) ticks[id] = nil end)
		stub(NavMeshNG.ZonesServer, "Start", function() end)
		stub(NavMeshNG.ZonesServer, "Busy", function() return zones end)
		stub(_G, "ErrorNoHalt", function(...) errors[#errors + 1] = table.concat({...}) end)

		for _, name in ipairs(HOOKS) do hook.Add("NavMeshNG_" .. name, ID, function(a, b) seen[#seen + 1] = {name = name, a = a, b = b} end) end
	end,
	afterEach = function()
		for _, name in ipairs(HOOKS) do hook.Remove("NavMeshNG_" .. name, ID) end

		S.Drop()

		for i = #undo, 1, -1 do undo[i]() end
	end,
	cases = {
		{
			name = "the first time: computed with the hooks, written, the answers are there; nobody watches, so nothing is sent",
			func = function()
				expect(R.Ready()).to.beFalse()
				S.Start({sync = true})
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				expect(seen[1].a.map).to.equal(game.GetMap())
				expect(seen[2].a).to.beTrue()
				local info = seen[3].a
				expect(info.source .. " " .. info.rooms .. " " .. info.openings .. " " .. info.buildings .. " " .. info.map).to.equal("computed 2 1 1 " .. game.GetMap())
				expect(info.key).to.equal(R.Info().key)
				expect(R.Ready()).to.beTrue()
				expect(R.At(Vector(10, 10, 0))).to.equal(1)
				expect(R.At(Vector(70, 10, 30))).to.equal(2)
				expect(R.Opening(1).shoot).to.beTrue()
				expect(table.Count(files)).to.equal(1)
				expect(string.find(next(files), "^navmeshng_rooms/[a-z0-9_%-]+%.dat$")).to.exist()
				expect(#sent).to.equal(0)
				expect(bars[1].done < bars[1].total).to.beTrue()
				expect(bars[#bars].finished).to.beTrue()
				expect(bars[#bars].ok).to.beTrue()
				expect(S.Busy()).to.beFalse()
			end
		},
		{
			name = "the next time: read from the file, not computed, the same key; force computes again",
			func = function()
				S.Start({sync = true})
				local key = R.Info().key
				S.Drop()
				seen = {}
				S.Start({sync = true})
				expect(names()).to.equal("RoomsReady")
				expect(seen[1].a.source).to.equal("loaded")
				expect(seen[1].a.key).to.equal(key)
				expect(scans).to.equal(1)
				expect(R.At(Vector(70, 10, 30))).to.equal(2)
				seen = {}
				S.Start({sync = true, force = true})
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				expect(R.Info().key).to.equal(key)
				expect(scans).to.equal(2)
			end
		},
		{
			name = "a map file of another size, rules of another version, a damaged file: computed again",
			func = function()
				S.Start({sync = true})
				local path, good = next(files)

				local function again(change)
					S.Drop()
					files[path] = good
					local before, count = scans, #undo
					change()
					S.Start({sync = true})

					for i = #undo, count + 1, -1 do
						undo[i]()
						undo[i] = nil
					end

					return scans - before
				end

				expect(again(function() end)).to.equal(0)
				expect(again(function() stub(S, "MapSize", function() return 1001 end) end)).to.equal(1)
				expect(again(function() stub(S, "RULE", S.RULE + 1) end)).to.equal(1)
				expect(again(function() files[path] = string.sub(good, 1, -9) end)).to.equal(1)
				expect(again(function() files[path] = "" end)).to.equal(1)
				expect(#errors).to.equal(0)
			end
		},
		{
			name = "a mesh ready starts it, once; a generated mesh computes even when the file fits; another mesh event while the rooms are there or on their way changes nothing",
			func = function()
				NavMeshNG.EmitReady("loaded", true, 2)
				expect(S.Busy()).to.beTrue()
				NavMeshNG.EmitReady("restored", true, 2)
				tick(3)
				expect(S.Busy()).to.beFalse()
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				NavMeshNG.EmitReady("restored", true, 2)
				tick(3)
				expect(#seen).to.equal(3)
				seen = {}
				NavMeshNG.EmitStarted({map = game.GetMap()})
				expect(names()).to.equal("RoomsDropped")
				expect(R.Ready()).to.beFalse()
				expect(R.At(Vector(10, 10, 0))).to.equal(0)
				seen = {}
				NavMeshNG.EmitReady("generated", true, 2)
				tick(3)
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				expect(scans).to.equal(2)
				NavMeshNG.EmitStarted({map = game.GetMap()})
				seen = {}
				NavMeshNG.EmitReady("cache", true, 2)
				tick(3)
				expect(names()).to.equal("RoomsReady")
				expect(scans).to.equal(2)
			end
		},
		{
			name = "it waits for the in/out map, and hands back the tick when its time is over",
			func = function()
				local steps = 0
				stub(NavMeshNG, "SliceSeconds", function() return -1 end) -- every yield is one too many
				stub(S, "Find", function(_, yield)
					for _ = 1, 5 do
						steps = steps + 1
						yield()
					end

					return found
				end)
				zones = true
				S.Start()
				tick(4)
				expect(scans).to.equal(0)
				expect(#seen).to.equal(0)
				expect(S.Busy()).to.beTrue()
				zones = false
				tick()
				expect(scans).to.equal(1)
				expect(steps).to.equal(0)
				tick(3)
				expect(steps > 0 and steps < 5).to.beTrue()
				tick(200)
				expect(steps).to.equal(5)
				expect(S.Busy()).to.beFalse()
				expect(table.Count(ticks)).to.equal(0)
				expect(R.Ready()).to.beTrue()
			end
		},
		{
			name = "a generation in the middle of the computation: stopped, RoomsFinished(false); RoomsDropped only when rooms were there; the file of the old mesh is not left behind",
			func = function()
				stub(NavMeshNG, "SliceSeconds", function() return -1 end)
				S.Start()
				tick()
				NavMeshNG.EmitStarted({map = game.GetMap()})
				expect(names()).to.equal("RoomsStarted RoomsFinished")
				expect(seen[2].a).to.beFalse()
				expect(seen[2].b).to.equal("cancelled")
				expect(S.Busy()).to.beFalse()
				expect(table.Count(ticks)).to.equal(0)
				expect(bars[#bars].finished).to.beTrue()
				expect(bars[#bars].ok).to.beFalse()
				S.Start({sync = true})
				S.Start({force = true})
				tick()
				expect(table.Count(files)).to.equal(0) -- the new computation is not over: a map change now computes again
				expect(R.Ready()).to.beTrue() -- the old rooms answer until the new ones are there
				seen = {}
				NavMeshNG.EmitStarted({map = game.GetMap()})
				expect(names()).to.equal("RoomsFinished RoomsDropped")
				expect(R.Ready()).to.beFalse()
			end
		},
		{
			name = "an error in the scan, the finder or the records: RoomsFinished(false, why), said once, nothing half made; the in/out map is untouched and the next try works",
			func = function()
				local index = NavMeshNG.Zones.index

				for _, part in ipairs({"Scan", "Find", "Shoot"}) do
					for _, sync in ipairs({true, false}) do
						local count = #undo
						seen, errors = {}, {}
						stub(S, part, function() error("boom in " .. part) end)
						S.Start({sync = sync})
						tick(3)
						expect(names()).to.equal("RoomsStarted RoomsFinished")
						expect(seen[2].a).to.beFalse()
						expect(string.find(seen[2].b, "boom in " .. part, 1, true)).to.exist()
						expect(#errors).to.equal(1)
						expect(S.Busy()).to.beFalse()
						expect(R.Ready()).to.beFalse()
						expect(table.Count(files)).to.equal(0)
						expect(bars[#bars].ok).to.beFalse()

						for i = #undo, count + 1, -1 do
							undo[i]()
							undo[i] = nil
						end
					end
				end

				stub(S, "Scan", function() return nil end)
				seen = {}
				S.Start({sync = true})
				expect(seen[2].a).to.beFalse()
				expect(type(seen[2].b)).to.equal("string")
				undo[#undo]()
				undo[#undo] = nil
				S.Start({sync = true})
				expect(R.Ready()).to.beTrue()
				expect(NavMeshNG.Zones.index).to.equal(index)
			end
		},
		{
			name = "a level with no roof: ready with zero rooms, the finder is not asked, and the file is read the next time",
			func = function()
				world, found = level(0)
				stub(S, "Find", function() error("nothing to find") end)
				S.Start({sync = true})
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				expect(seen[3].a.rooms).to.equal(0)
				expect(R.Ready()).to.beTrue()
				expect(R.At(Vector(0, 0, 0))).to.equal(0)
				expect(table.concat({R.Count()}, " ")).to.equal("0 0 0")
				S.Drop()
				S.Start({sync = true})
				expect(R.Info().source).to.equal("loaded")
				expect(#errors).to.equal(0)
			end
		},
		{
			name = "the mesh is replaced, or the map cleaned up, in the middle of the computation: it starts again, and a forced one stays forced",
			func = function()
				local clean = hook.GetTable().PostCleanupMap.navmeshng_rooms
				clean()
				expect(S.Busy()).to.beFalse() -- nothing to start again
				S.Start({sync = true})
				local path, old = next(files)

				for _, event in ipairs({function() NavMeshNG.EmitReady("loaded", true, 2) end, clean}) do
					local count = #undo
					stub(NavMeshNG, "SliceSeconds", function() return -1 end)
					S.Start({force = true})
					tick()
					seen = {}
					files[path] = old -- must not be read
					local before = scans
					event()
					expect(names()).to.equal("RoomsFinished")
					expect(seen[1].a).to.beFalse()
					expect(S.Busy()).to.beTrue()
					tick(200)
					expect(names()).to.equal("RoomsFinished RoomsStarted RoomsFinished RoomsReady")
					expect(scans).to.equal(before + 1)
					expect(R.Info().source).to.equal("computed")

					for i = #undo, count + 1, -1 do
						undo[i]()
						undo[i] = nil
					end
				end
			end
		},
		{
			name = "no mesh in memory, or a generation under way: a rebuild makes nothing and the file stays",
			func = function()
				S.Start({sync = true})
				local path, good = next(files)
				seen = {}
				stub(S, "Areas", function() return 0 end)
				expect(S.Start({sync = true, force = true})).to.beFalse()
				expect(files[path]).to.equal(good)
				expect(#seen).to.equal(0)
				expect(R.Info().rooms).to.equal(2)
				stub(S, "Areas", function() return 5 end)
				stub(NavMeshNG.NavPrep, "Busy", function() return true end)
				concommand.GetTable()["navmeshng_rooms_rebuild"](player("super"), "navmeshng_rooms_rebuild", {}, "")
				expect(S.Busy()).to.beFalse()
				expect(files[path]).to.equal(good)
			end
		},
		{
			name = "navmeshng_rooms 0: a mesh ready makes nothing",
			func = function()
				local cv = NavMeshNG.Cvar
				stub(NavMeshNG, "Cvar", function(name) if name == "navmeshng_rooms" then return 0 end return cv(name) end)
				NavMeshNG.EmitReady("generated", true, 2)
				tick(3)
				expect(S.Start({sync = true})).to.beFalse()
				expect(#seen).to.equal(0)
				expect(scans).to.equal(0)
			end
		},
		{
			name = "the rooms go to a super admin who asks and to nobody else, again when they change, no more once he stops or is no super admin any more",
			func = function()
				local super, admin, guest = player("super"), player("admin"), player("guest")

				for _, ply in ipairs({super, admin, guest}) do want(ply, true) end

				expect(#sent).to.equal(1)
				expect(sent[1].to).to.equal(super)
				expect(sent[1].bytes).to.beNil() -- there are none yet: he is told
				S.Start({sync = true})
				expect(#sent).to.equal(2)
				expect(sent[2].to).to.equal(super)
				expect(sent[2].bytes).to.equal(files[next(files)])
				S.Drop()
				expect(#sent).to.equal(3)
				expect(sent[3].bytes).to.beNil()
				want(super, false)
				S.Start({sync = true})
				expect(#sent).to.equal(3)
				super = player("super")
				want(super, true)
				expect(#sent).to.equal(4)
				expect(sent[4].bytes ~= nil).to.beTrue()
				super.role = "admin"
				S.Drop()
				S.Start({sync = true})
				expect(#sent).to.equal(4)
				super.role = "super"
				super.gone = true
				S.Drop()
				expect(#sent).to.equal(4)
			end
		},
		{
			name = "asking many times in a second sends the rooms once; the last word on or off counts",
			func = function()
				S.Start({sync = true})
				local super = player("super")

				for _ = 1, 20 do want(super, true) end

				expect(#sent).to.equal(1)
				want(super, false)
				want(super, true)
				S.Drop()
				expect(#sent).to.equal(2)
			end
		},
		{
			name = "the message: the real Send cuts the file into pieces that give the same file back",
			func = function()
				local send = undo -- the stub of Send is the last but some: take the real one back from the list
				S.Start({sync = true})
				local bytes = files[next(files)]
				local real

				for i = #send, 1, -1 do
					local was = S.Send
					send[i]()

					if S.Send ~= was then
						real = S.Send

						break
					end
				end

				expect(real ~= nil).to.beTrue()
				local got, now = {}, nil
				stub(net, "Start", function(name) now = {name = name, ints = {}} end)
				stub(net, "WriteUInt", function(v) now.ints[#now.ints + 1] = v end)
				stub(net, "WriteData", function(data, n) now.data = string.sub(data, 1, n) end)
				stub(net, "Send", function(to) now.to = to got[#got + 1] = now end)
				stub(S, "CHUNK", 40)
				real("him", bytes)
				real("him", nil)
				local text = ""

				for i = 1, #got - 1 do
					expect(got[i].name .. " " .. got[i].to).to.equal("navmeshng_rooms_data him")
					expect(got[i].ints[1] .. " " .. got[i].ints[2] .. " " .. got[i].ints[3]).to.equal((i - 1) .. " " .. (#got - 1) .. " " .. #got[i].data)
					text = text .. got[i].data
				end

				expect(util.Decompress(text)).to.equal(bytes)
				expect(got[#got].ints[2]).to.equal(0)
			end
		},
		{
			name = "the command computes again for a super admin and the console, for nobody else; the button of the panel works for a remote super admin with the server-only rule on",
			func = function()
				local NB = NavMeshNG.NavBoot
				local asked = {}
				local who
				stub(S, "Start", function(opts) asked[#asked + 1] = who .. (opts.force and " force" or "") end)
				local run = concommand.GetTable()["navmeshng_rooms_rebuild"]

				for _, only in ipairs({true, false}) do
					stub(NB, "ServerOnly", function() return only end)

					for _, role in ipairs({"guest", "admin", "super"}) do
						who = role
						run(player(role), "navmeshng_rooms_rebuild", {}, "")
					end
				end

				who = "console"
				run(NULL, "navmeshng_rooms_rebuild", {}, "")
				expect(table.concat(asked, ", ")).to.equal("super force, super force, console force")
				expect(NavMeshNG.Commands.BY_NAME["navmeshng_rooms_rebuild"]).to.exist()
			end
		},
	}
})
