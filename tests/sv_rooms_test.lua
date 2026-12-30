-- THE ROOMS OF THE SERVER (lua/navmeshng/sv_rooms.lua), GLuaTest, server realm. The scan, the finder, the files, the messages and the ticks are made up.
--   NavMeshNG.RoomsServer (S): .Start({force, sync}) / .Drop() / .Busy()   .RULE   seams .Scan .Find .Shoot .MapSize .Read .Write .Forget .Send .Progress
--   hooks NavMeshNG_RoomsStarted({map}), RoomsFinished(ok, why), RoomsReady({map, key, rooms, openings, buildings, source}), RoomsDropped(), OpeningChanged(opening)
--   NavMeshNG.Rooms.Rebuild(done) -> bool   .Progress() -> 0..1 | nil   seams of the changed openings: S.Later, S.Panes, ents.GetMapCreatedEntity
--   S.Damaged() -> bool   S.missing, S.quiet (the clock is CurTime), S.SETTLE

if not NavMeshNG.RoomMap then NavMeshNG.Include("navmeshng/sh_roommap.lua") end
if not NavMeshNG.RoomsServer then NavMeshNG.Include("navmeshng/sv_rooms.lua") end

local S, R = NavMeshNG.RoomsServer, NavMeshNG.Rooms
local ID = "navmeshng_test_rooms"
local HOOKS = {"RoomsStarted", "RoomsFinished", "RoomsReady", "RoomsDropped", "OpeningChanged"}
local realPanes = S.Panes
local undo, seen, files, sent, bars, scans, ticks, zones, errors, world, found, later, alive, panes, low, shots, clear, now, surfaces
local automatic = true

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

-- a window between the two rooms, its pane is the entity 77
local function window(o)
	world.panes[1] = {60, 0, 0, 68, 64, 100, kind = o and o.solid and "solid" or "breakable", id = 77}
	local rec = {x0 = 64, y0 = 0, x1 = 64, y1 = 32, z = 0, width = 32, bottom = 10, top = 90, sill1 = 10, sill2 = 10, kind = "window", walk = false, see = true, r1 = 1, r2 = 2}

	for k, v in pairs(o or {}) do rec[k] = v end

	found.openings = {rec}
end

local function entity(id, class)
	local e = {broken = false, keys = {}}

	function e:MapCreationID() return id end
	function e:GetClass() return class or "func_breakable" end
	function e:GetInternalVariable(name)
		if name == "m_bIsBroken" then return e.broken end
		if name == "m_Material" and class ~= "func_door" then return e.material or 0 end
	end
	function e:IsSolid() return not e.broken end
	function e:Health() return 1 end
	function e:SetKeyValue(k, v) e.keys[#e.keys + 1] = k .. " " .. v end

	return e
end

local function event(name, ...)
	local list = hook.GetTable()[name]
	local fn = list and list[name == "AcceptInput" and "navmeshng_broken" or "navmeshng_rooms"] -- a pane that breaks tells all who listen (sv_live.lua)

	if fn then return fn(...) end
end

local function remove(id)
	local e = alive[id]
	alive[id] = nil
	event("EntityRemoved", e)
end

local function nextTick()
	local list = later
	later = {}

	for _, fn in ipairs(list) do fn() end

	return #list
end

local function state(o)
	return tostring(o.glass) .. (o.shoot and " shoot" or "") .. (o.walk and " walk" or "") .. " " .. tostring(o.entity)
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

		stub(S, "following", nil)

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
		later, alive, panes, low, shots, clear, now, surfaces = {}, {[77] = entity(77)}, {}, {}, {}, true, 100, {}
		stub(S, "Shoot", function(o)
			shots[#shots + 1] = o

			return clear
		end)
		stub(S, "Later", function(fn) later[#later + 1] = fn end)
		stub(S, "Panes", function(_, body) return body and low or panes end)
		stub(S, "missing", {})
		stub(S, "walls", {})
		stub(S, "cleanup", -1)
		stub(S, "quiet", 0)
		stub(_G, "CurTime", function() return now end)
		stub(ents, "FindByClass", function(class) return class == "func_breakable_surf" and surfaces or {} end)
		stub(S, "closing", nil)
		stub(ents, "GetMapCreatedEntity", function(id) return alive[id] end)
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
		automatic = true
		stub(NavMeshNG.NavBoot, "Release", function() return automatic end) -- a test server has it off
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
			name = "a map with more cells than the scan can hold: the rooms found are used, and the console says that some are missing",
			func = function()
				local lines, scan = {}, S.Scan
				stub(_G, "MsgN", function(...) lines[#lines + 1] = table.concat({...}) end)
				S.Start({sync = true})
				expect(#lines).to.equal(0)
				S.Drop()
				stub(S, "Scan", function(...) return scan(...), {full = true} end)
				S.Start({sync = true, force = true})
				expect(R.Ready()).to.beTrue()
				expect(#lines).to.equal(1)
				expect(string.find(lines[1], "too large", 1, true) ~= nil).to.beTrue()
			end
		},
		{
			name = "the garbage of a computation is collected as it goes: a step when the memory has grown by 15 %, none otherwise; the frame is handed back at every call",
			func = function()
				local memory, steps, rests, over = 100, 0, 0, false

				stub(_G, "collectgarbage", function(what)
					if what == "count" then return memory end
					if what == "step" then steps = steps + 1 end

					return over
				end)

				local rest = S.Tidy(function() rests = rests + 1 end)
				local function call(n) for _ = 1, n do rest() end end
				call(640)
				expect(steps).to.equal(0)
				memory = 120
				call(640)
				expect(steps).to.equal(10)
				over = true -- the collector ends its cycle: what is left now is the new measure
				call(640)
				expect(steps).to.equal(11)
				expect(rests).to.equal(1920)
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
			name = "'Generate automatically' off: a mesh the engine loaded computes no rooms, also after a cleanup, those of the file are read; a mesh made by hand, or the tool of an admin, computes them",
			func = function()
				automatic = false
				NavMeshNG.EmitReady("loaded", false, 2)
				NavMeshNG.EmitReady("loaded", false, 2) -- twice: the one under way starts again
				tick(3)
				expect(names()).to.equal("")
				expect(R.Ready() or S.Busy()).to.beFalse()
				NavMeshNG.EmitReady("generated", true, 2)
				tick(3)
				expect(scans).to.equal(1)
				S.Drop()
				seen = {}
				NavMeshNG.EmitReady("loaded", true, 2)
				tick(3)
				expect(names()).to.equal("RoomsReady")
				expect(scans).to.equal(1)

				S.Drop()
				files, seen = {}, {}
				stub(NavMeshNG, "MeshBusy", function() return true end)
				S.Wanted()
				expect(S.Busy()).to.beFalse()
				NavMeshNG.MeshBusy = function() return false end
				S.Wanted()
				S.Wanted() -- the second click does not start it again
				tick(3)
				expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
				S.Wanted()
				expect(S.Busy()).to.beFalse()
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
			name = "the mesh is replaced, or the map cleaned up, in the middle of the computation: it starts again, 3 s later after a cleanup, and a forced one stays forced",
			func = function()
				local clean = hook.GetTable().PostCleanupMap.navmeshng_rooms
				clean()
				expect(S.Busy()).to.beFalse() -- nothing to start again
				now = now + 4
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

					if event == clean then
						now = now + 2.9
						tick(5)
						expect(scans).to.equal(before) -- some entities of the map are not in place yet
						expect(S.Busy()).to.beTrue()
						now = now + 0.2
					end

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
			name = "the side of the ladders: a ladder of the rooms is matched with the nav ladder on the same line and heights, and told to who draws the rooms, after the file; one with no nav ladder is left out",
			func = function()
				local function nav(foot, head, normal)
					return {GetBottom = function() return foot end, GetTop = function() return head end, GetNormal = function() return normal end, GetWidth = function() return 32 end}
				end

				local far, below = nav(Vector(300, 0, 0), Vector(300, 0, 200), Vector(1, 0, 0)), nav(Vector(40, 32, -500), Vector(40, 32, -300), Vector(1, 0, 0))
				local mine = nav(Vector(82, 32, 0), Vector(82, 32, 200), Vector(-1, 0, 0))
				stub(S, "NavLadders", function() return {far, below, mine} end)
				local told = {}
				stub(S, "SendLadders", function(ply, list) told[#told + 1] = {to = ply, list = list, after = #sent} end)
				local super = player("super")
				S.Start({sync = true})
				want(super, true)
				expect(#told).to.equal(0) -- no ladder on this level
				local ladder = {x0 = 64, y0 = 32, x1 = 64, y1 = 32, z = 0, width = 32, bottom = 0, top = 200, sill1 = 0, sill2 = 0, kind = "ladder", walk = true, see = true, r1 = 1, r2 = 2}
				local alone = table.Copy(ladder)
				alone.x0, alone.x1 = 900, 900
				found.openings = {ladder, alone}
				S.Start({sync = true, force = true})
				expect(#told).to.equal(1)
				expect(told[1].to).to.equal(super)
				expect(told[1].after).to.equal(#sent)
				expect(#told[1].list).to.equal(1)
				local l = told[1].list[1]
				expect(R.Opening(l.id).a.x).to.equal(64)
				expect(l.foot).to.equal(Vector(82, 32, 0))
				expect(l.head).to.equal(Vector(82, 32, 200))
				expect(l.normal).to.equal(Vector(-1, 0, 0))
				expect(l.width).to.equal(32)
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
			end
		},
		{
			name = "a pane breaks: one tick later the opening has no glass, the bullet line is asked again, a body goes through, the rooms no longer only see each other; the hook says it once",
			func = function()
				window()
				S.Start({sync = true})
				local o = R.Opening(1)
				expect(state(o)).to.equal("breakable shoot 77")
				expect(#R.Room(1).sees).to.equal(1)
				seen, shots = {}, {}
				alive[78] = entity(78)
				remove(77)
				remove(78) -- no entity of an opening
				expect(state(o)).to.equal("breakable shoot 77")
				expect(#seen).to.equal(0)
				expect(nextTick()).to.equal(1)
				expect(names()).to.equal("OpeningChanged")
				expect(seen[1].a).to.equal(o)
				expect(state(o)).to.equal("nil shoot walk 77")
				expect(#R.Room(1).sees + #R.Room(2).sees).to.equal(0)
				expect(#shots).to.equal(1)
				local s = shots[1]
				expect(table.concat({s.x0, s.y0, s.x1, s.y1, s.bottom, s.top}, " ")).to.equal("64 0 64 32 10 90")
				nextTick()
				expect(#seen).to.equal(1)
			end
		},
		{
			name = "a body does not go through a hole that is too high on one side, too narrow, too low, or that still stops a bullet; a door stays a way when it is gone",
			func = function()
				local function after(o)
					window(o)
					alive[77] = entity(77)
					S.Start({sync = true, force = true})
					remove(77)
					nextTick()

					return state(R.Opening(1))
				end

				expect(after({sill1 = 18, sill2 = 18})).to.equal("nil shoot walk 77")
				expect(after({sill2 = 19})).to.equal("nil shoot 77")
				expect(after({sill1 = 19})).to.equal("nil shoot 77")
				expect(after({width = 31})).to.equal("nil shoot 77")
				expect(after({top = 81})).to.equal("nil shoot 77")
				clear = false
				expect(after({})).to.equal("solid 77") -- something else is in the way
				clear = true
				world.panes, world.doors = {}, {{id = 77}}
				found.openings = {{x0 = 64, y0 = 0, x1 = 64, y1 = 20, z = 0, width = 20, bottom = 0, top = 60, sill1 = 0, sill2 = 0, kind = "door", door = 1, walk = true, see = true, r1 = 1, r2 = 2}}
				alive[77] = entity(77, "func_door")
				S.Start({sync = true, force = true})
				seen = {}
				remove(77)
				nextTick()
				expect(names()).to.equal("OpeningChanged")
				expect(state(R.Opening(1))).to.equal("nil shoot walk 77")
			end
		},
		{
			name = "a map cleanup puts the records back, with the hook for each; the cleanup itself, a shutdown and the rooms being dropped are no breakage",
			func = function()
				window()
				S.Start({sync = true})
				local o = R.Opening(1)

				local function cleanup()
					event("PreCleanupMap")
					if alive[77] then remove(77) end
					alive[77] = entity(77)
					event("PostCleanupMap")
				end

				seen = {}
				cleanup()
				nextTick()
				expect(#seen).to.equal(0)
				remove(77)
				nextTick()
				expect(state(o)).to.equal("nil shoot walk 77")
				seen = {}
				cleanup()
				expect(names()).to.equal("OpeningChanged")
				expect(seen[1].a).to.equal(o)
				expect(state(o)).to.equal("breakable shoot 77")
				expect(#R.Room(1).sees).to.equal(1)
				nextTick()
				expect(#seen).to.equal(1)
				-- a break and a cleanup in the same tick
				remove(77)
				alive[77] = entity(77)
				event("PostCleanupMap")
				nextTick()
				expect(#seen).to.equal(1)
				-- the pane is there again, and breaks again
				remove(77)
				nextTick()
				expect(#seen).to.equal(2)
				-- a cleanup that leaves it out (a filter): still broken
				event("PostCleanupMap")
				expect(#seen).to.equal(2)
				expect(state(o)).to.equal("nil shoot walk 77")
				alive[77] = entity(77)
				event("PostCleanupMap")
				remove(77)
				seen = {}
				S.Drop()
				nextTick()
				expect(names()).to.equal("RoomsDropped")
				alive[77] = entity(77)
				S.Start({sync = true})
				seen = {}
				event("ShutDown")
				remove(77)
				expect(nextTick()).to.equal(0)
				expect(#seen).to.equal(0)
			end
		},
		{
			name = "rooms read from the file while the pane is already gone: the opening is changed one tick after RoomsReady",
			func = function()
				window()
				S.Start({sync = true})
				S.Drop()
				alive[77] = nil
				seen = {}
				S.Start({sync = true})
				expect(names()).to.equal("RoomsReady")
				nextTick()
				expect(names()).to.equal("RoomsReady OpeningChanged")
				expect(state(R.Opening(1))).to.equal("nil shoot walk 77")
			end
		},
		{
			name = "a second pane behind the first: still glass, held by the other pane; it opens when that one breaks; a cleanup gives the first back",
			func = function()
				window()
				S.Start({sync = true})
				local o = R.Opening(1)
				alive[78] = entity(78)
				panes = {{id = 78, kind = "breakable"}}
				seen = {}
				remove(77)
				nextTick()
				expect(names()).to.equal("OpeningChanged")
				expect(state(o)).to.equal("breakable shoot 78")
				panes = {}
				remove(78)
				nextTick()
				expect(#seen).to.equal(2)
				expect(state(o)).to.equal("nil shoot walk 78")
				alive[77], alive[78] = entity(77), entity(78)
				event("PostCleanupMap")
				expect(#seen).to.equal(3)
				expect(state(o)).to.equal("breakable shoot 77")
			end
		},
		{
			name = "a pane that the middle misses still stands where a body would go: no way through, the opening is held by that pane, and opens when it breaks too",
			func = function()
				window()
				S.Start({sync = true})
				local o = R.Opening(1)
				alive[78] = entity(78)
				low = {{id = 78, kind = "breakable"}}
				seen = {}
				remove(77)
				nextTick()
				expect(names()).to.equal("OpeningChanged")
				expect(state(o)).to.equal("breakable shoot 78")
				expect(#R.Room(1).sees).to.equal(1)
				low = {}
				remove(78)
				nextTick()
				expect(#seen).to.equal(2)
				expect(state(o)).to.equal("nil shoot walk 78")
				alive[77], alive[78] = entity(77), entity(78)
				event("PostCleanupMap")
				expect(state(o)).to.equal("breakable shoot 77")
				-- a hole no body goes through anyway: the bullet and the eyes go through, the pane below does not count
				window({sill2 = 40})
				S.Start({sync = true, force = true})
				o = R.Opening(1)
				low = {{id = 78, kind = "breakable"}}
				remove(77)
				nextTick()
				expect(state(o)).to.equal("nil shoot 77")
			end
		},
		{
			name = "the panes that stand: those by the middle of the opening, or those where a body would go, from the bottom of the opening to 72 u over it",
			func = function()
				local boxes = {}
				local mine, wood, gone, surf = entity(5), entity(6), entity(7), entity(8, "func_breakable_surf")
				wood.material, gone.broken = 1, true
				stub(ents, "FindInBox", function(lo, hi)
					boxes[#boxes + 1] = {lo, hi}

					return {mine, wood, gone, surf, entity(-1), entity(9, "func_door")}
				end)
				local o = {center = Vector(100, 200, 90), bottom = 10, top = 170}
				local list = realPanes(o)
				expect(#list).to.equal(2)
				expect(list[1].id .. " " .. list[2].id).to.equal("5 8")
				expect(#realPanes(o, true)).to.equal(2)
				local lo, hi = boxes[1][1], boxes[1][2]
				expect(lo.z == 90 and hi.z == 90 and lo.x == 84 and hi.y == 216).to.beTrue()
				lo, hi = boxes[2][1], boxes[2][2]
				expect(lo.x == 84 and lo.y == 184 and hi.x == 116 and hi.y == 216).to.beTrue()
				-- not the sheet that only touches the bottom from below, nor the one that starts over his head
				expect(lo.z > 10 and lo.z < 14 and hi.z > 78 and hi.z < 82).to.beTrue()
			end
		},
		{
			name = "rooms computed while a pane or a door of the map is gone are used but not written; the cleanup that gives it back computes them again, 3 s later",
			func = function()
				window()
				local clean = hook.GetTable().PostCleanupMap.navmeshng_rooms
				local all = world.panes

				for _, what in ipairs({"pane", "door", "surface"}) do
					files, seen, later = {}, {}, {}
					S.Drop()

					if what == "surface" then
						surfaces = {entity(77, "func_breakable_surf")}
						surfaces[1].broken = true
					else
						alive[77] = entity(77, what == "door" and "func_door" or nil)
						remove(77)
					end

					expect(S.Damaged()).to.beTrue()
					world.panes = {} -- the scan does not see it
					S.Start({sync = true})
					expect(state(R.Opening(1))).to.equal("nil shoot nil")
					expect(table.Count(files)).to.equal(0)
					-- a cleanup that leaves it out changes nothing
					clean()
					now = now + 4
					tick(5)
					expect(S.Busy()).to.beFalse()
					surfaces, alive[77], world.panes = {}, entity(77), all
					seen = {}
					local before = scans
					clean()
					expect(S.Damaged()).to.beFalse()
					expect(S.Busy()).to.beTrue()
					tick(5)
					expect(scans).to.equal(before)
					now = now + 4
					tick(5)
					expect(scans).to.equal(before + 1)
					expect(names()).to.equal("RoomsStarted RoomsFinished RoomsReady")
					expect(table.Count(files)).to.equal(1)
					expect(state(R.Opening(1))).to.equal("breakable shoot 77")
					clean() -- a clean result: no more computation
					expect(S.Busy()).to.beFalse()
					now = now + 4
				end
			end
		},
		{
			name = "what the map removes itself as it starts or right after a cleanup, a crate, a pane a player built: the rooms are written as usual; a pane that breaks after the scan has read it too",
			func = function()
				window()

				local function written(change)
					S.Drop()
					files, S.missing = {}, {}
					change()
					S.Start({sync = true})

					return table.Count(files) == 1
				end

				expect(written(function()
					now = 1
					remove(77)
				end)).to.beTrue()
				alive[77] = entity(77)
				expect(written(function()
					now = 200
					event("PostCleanupMap")
					now = 201
					remove(77)
				end)).to.beTrue()
				now = 300
				expect(written(function()
					local crate = entity(80)
					crate.material = 1
					event("EntityRemoved", crate)
					event("EntityRemoved", entity(-1))
					event("EntityRemoved", entity(81, "prop_physics"))
				end)).to.beTrue()
				alive[77] = entity(77)
				stub(S, "Find", function()
					remove(77)

					return found
				end)
				expect(written(function() end)).to.beTrue()
				-- the scan has its first word when it has read the entities: what went until then is missed
				alive[77] = entity(77)
				stub(S, "Find", function() return found end)
				stub(S, "Scan", function(_, progress)
					remove(77)
					progress(1, 2)

					return world
				end)
				expect(written(function() end)).to.beFalse()
			end
		},
		{
			name = "what the map makes and takes back inside a cleanup is not counted (d1_canals_05: a door kept by a point_template, gone before the cleanup ends): the next rooms are written",
			func = function()
				event("PreCleanupMap")
				remove(77)
				event("PostCleanupMap")
				expect(S.Damaged()).to.beFalse()
				now = now + 4
				S.Start({sync = true})
				expect(table.Count(files)).to.equal(1)
				alive[77] = entity(77)
				remove(77) -- and later it counts as before
				expect(S.Damaged()).to.beTrue()
			end
		},
		{
			name = "a wall of the map (a func_brush, a fixed prop) removed while one plays counts too: the rooms are used, not written; what was no wall at the start of the map, or goes with it, does not",
			func = function()
				-- once it goes the engine says of it that it is not solid: who asks then has no answer
				local brush, crate, late = entity(90, "func_brush"), entity(91, "prop_physics"), entity(92, "prop_dynamic")
				alive[90], alive[91], alive[92] = brush, crate, late
				brush.fixed = true
				stub(NavMeshNG.RoomScan, "Solid", function(e) return e.fixed == true end)
				stub(ents, "GetAll", function() return {brush, crate, entity(-1, "func_brush")} end)
				S.NoteWalls()
				expect(table.concat(table.GetKeys(S.walls), " ")).to.equal("90")

				local function gone(id)
					alive[id].fixed = false
					remove(id)
				end

				gone(91)
				gone(92)
				expect(S.Damaged()).to.beFalse()
				gone(90)
				expect(S.Damaged()).to.beTrue()
				S.Start({sync = true})
				expect(R.Ready()).to.beTrue()
				expect(table.Count(files)).to.equal(0)
				-- the cleanup gives it back
				alive[90] = entity(90, "func_brush")
				event("PostCleanupMap")
				expect(S.Damaged()).to.beFalse()
				now = now + 4
				tick(5)
				expect(table.Count(files)).to.equal(1)
				-- the map takes it away itself, right after a cleanup or as it starts
				event("PostCleanupMap")
				now = now + 1
				remove(90)
				expect(S.Damaged()).to.beFalse()
				S.quiet, now = 0, 2
				alive[90] = entity(90, "func_brush")
				remove(90)
				expect(S.Damaged()).to.beFalse()
				expect(NavMeshNG.MapReady.Ids["NavMeshNG rooms"]).to.beTrue() -- noted once the map is in place
			end
		},
		{
			name = "a func_breakable_surf stays as an entity once broken: its OnBreak output tells, asked for once, and again on the new one after a cleanup",
			func = function()
				window()
				local surf = entity(77, "func_breakable_surf")
				alive[77] = surf
				S.Start({sync = true})
				local o = R.Opening(1)
				expect(table.concat(surf.keys, ", ")).to.equal("OnBreak !self,navmeshng_broken,,0,-1")
				S.Start({sync = true, force = true})
				o = R.Opening(1)
				expect(#surf.keys).to.equal(1)
				seen = {}
				event("AcceptInput", surf, "Shatter")
				expect(#later).to.equal(0)
				surf.broken = true
				expect(event("AcceptInput", surf, "navmeshng_broken")).to.beTrue()
				nextTick()
				expect(names()).to.equal("OpeningChanged")
				expect(state(o)).to.equal("nil shoot walk 77")
				surf = entity(77, "func_breakable_surf")
				alive[77] = surf
				event("PostCleanupMap")
				expect(state(o)).to.equal("breakable shoot 77")
				expect(#surf.keys).to.equal(1)
				-- no such pane in the level: the inputs of the map are not listened to
				alive[77] = entity(77)
				S.Start({sync = true, force = true})
				expect(NavMeshNG.Live.hears.navmeshng_rooms).to.beNil()
			end
		},
		{
			name = "the bar: the scan has most of it, then the finder says how far it is, then the building of the rooms; never back",
			func = function()
				stub(S, "Scan", function(_, progress)
					for i = 0, 10 do progress(i / 10, 1) end

					return world
				end)

				stub(S, "Find", function(_, _, progress)
					progress(1, 2)
					progress(2, 2)

					return found
				end)

				S.Start({sync = true})
				expect(bars[1].done).to.equal(0)
				expect(#bars > 14).to.beTrue()
				for i = 2, #bars do expect(bars[i].done / bars[i].total >= bars[i - 1].done / bars[i - 1].total).to.beTrue() end
				local scanned, half = bars[12].done / bars[12].total, bars[13].done / bars[13].total
				expect(scanned).to.beBetween(0.9, 0.97)
				expect(half > scanned and half < 1).to.beTrue()
			end
		},
		{
			name = "Rebuild computes again and calls back once, at the end; Progress goes from 0 to 1 meanwhile and is nil otherwise",
			func = function()
				local calls = {}
				S.Start({sync = true})
				expect(R.Progress()).to.beNil()
				stub(NavMeshNG, "SliceSeconds", function() return -1 end)
				zones = true
				expect(R.Rebuild(function(ok, why) calls[#calls + 1] = {ok, why, R.Ready(), R.Progress()} end)).to.beTrue()
				expect(R.Progress()).to.equal(0)
				zones = false
				local last = 0

				for _ = 1, 200 do
					tick()
					local p = R.Progress()

					if not p then break end

					expect(p >= last and p <= 1).to.beTrue()
					last = p
				end

				expect(last > 0.4).to.beTrue()
				expect(R.Progress()).to.beNil()
				expect(scans).to.equal(2)
				expect(#calls).to.equal(1)
				expect(calls[1][1]).to.beTrue()
				expect(calls[1][2]).to.beNil()
				expect(calls[1][3]).to.beTrue()
				expect(calls[1][4]).to.beNil()
				expect(R.Rebuild()).to.beTrue() -- nobody to call back
				tick(200)
				expect(scans).to.equal(3)
				expect(#calls).to.equal(1)
			end
		},
		{
			name = "Rebuild that fails, that a generation stops or that another one replaces calls back once with false; a map cleanup or a new mesh starts it again and the callback waits for the end",
			func = function()
				local calls = {}
				local function note(name) return function(ok, why) calls[#calls + 1] = name .. " " .. tostring(ok) .. " " .. tostring(why) end end
				stub(NavMeshNG, "SliceSeconds", function() return -1 end)
				R.Rebuild(note("a"))
				NavMeshNG.EmitStarted({map = game.GetMap()}) -- before its first tick
				expect(table.concat(calls, ", ")).to.equal("a false cancelled")
				R.Rebuild(note("b"))
				tick()
				R.Rebuild(note("c"))
				expect(calls[2]).to.equal("b false cancelled")
				tick()
				hook.GetTable().PostCleanupMap.navmeshng_rooms()
				now = now + 4
				tick()
				NavMeshNG.EmitReady("generated", true, 2)
				expect(#calls).to.equal(2)
				tick(200)
				expect(#calls).to.equal(3)
				expect(calls[3]).to.equal("c true nil")
				stub(S, "Find", function() error("broken", 0) end)
				R.Rebuild(note("d"))
				tick(200)
				expect(calls[4]).to.equal("d false broken")
				expect(#calls).to.equal(4)
			end
		},
		{
			name = "a callback that raises, or that asks for the rooms again, breaks nothing",
			func = function()
				local calls, reported = 0, 0
				stub(NavMeshNG, "ReportHookError", function() reported = reported + 1 end)
				R.Rebuild(function() error("mine") end)
				tick(200)
				expect(reported).to.equal(1)
				expect(S.Busy()).to.beFalse()
				R.Rebuild(function()
					calls = calls + 1
					R.Rebuild(function() calls = calls + 1 end)
				end)
				tick(200)
				expect(calls).to.equal(2)
				expect(S.Busy()).to.beFalse()
				expect(table.Count(ticks)).to.equal(0)
			end
		},
		{
			name = "a listener of RoomsFinished that starts the rooms again while another Rebuild replaces them: each callback is called once",
			func = function()
				local calls = {}
				local function note(name) return function(ok) calls[#calls + 1] = name .. " " .. tostring(ok) end end
				stub(NavMeshNG, "SliceSeconds", function() return -1 end)
				R.Rebuild(note("a"))
				tick()
				hook.Add("NavMeshNG_RoomsFinished", ID .. "_again", function(ok) if not ok then R.Rebuild(note("b")) end end)
				local ok, err = pcall(function()
					R.Rebuild(note("c"))
					table.sort(calls)
					expect(table.concat(calls, ", ")).to.equal("a false, b false")
				end)
				hook.Remove("NavMeshNG_RoomsFinished", ID .. "_again")

				if not ok then error(err, 0) end

				tick(200)
				expect(calls[3]).to.equal("c true")
				expect(#calls).to.equal(3)
				expect(S.Busy()).to.beFalse()
			end
		},
		{
			name = "Rebuild refuses as the command does: no mesh, a generation under way, navmeshng_rooms 0; false and no call back",
			func = function()
				local calls = 0
				local function done() calls = calls + 1 end
				local function undoOne()
					undo[#undo]()
					undo[#undo] = nil
				end

				stub(S, "Areas", function() return 0 end)
				expect(R.Rebuild(done)).to.beFalse()
				undoOne()
				stub(NavMeshNG.NavPrep, "Busy", function() return true end)
				expect(R.Rebuild(done)).to.beFalse()
				undoOne()
				local cv = NavMeshNG.Cvar
				stub(NavMeshNG, "Cvar", function(name) if name == "navmeshng_rooms" then return 0 end return cv(name) end)
				expect(R.Rebuild(done)).to.beFalse()
				undoOne()
				tick(3)
				expect(calls).to.equal(0)
				expect(scans).to.equal(0)
				expect(S.Busy()).to.beFalse()
				expect(R.Rebuild(done)).to.beTrue()
			end
		},
	}
})
