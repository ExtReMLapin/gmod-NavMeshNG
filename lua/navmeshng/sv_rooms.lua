-- THE ROOMS, SERVER (navmeshng_rooms): when a mesh is ready, the rooms, the openings and the buildings of the level are read from data/navmeshng_rooms/<map>.dat, or computed in the background
-- after the in/out map (sv_zones.lua) and written there. The mesh can be used meanwhile. The file is made again when the map file has another size, when S.RULE is another one, after a new
-- generation, or by the command navmeshng_rooms_rebuild. Unlike the in/out map it does not follow the areas of the mesh: a small repair does not start a computation.
--   scan (sv_roomscan.lua) -> find (sv_roomfind.lua) -> records, file, NavMeshNG.Rooms.At / Room / Opening / Building (sh_roommap.lua, which describes the records)
--
--   hooks   NavMeshNG_RoomsStarted({map})   NavMeshNG_RoomsFinished(ok, why)   NavMeshNG_RoomsReady({map, key, rooms, openings, buildings, source = "computed" | "loaded"})
--           NavMeshNG_RoomsDropped()        the rooms there were are worth nothing any more (a new generation)
--           NavMeshNG_OpeningChanged(opening)   its pane or its door has gone during the game, or a map cleanup has given it back: the record is already changed
--   NavMeshNG.Rooms.Rebuild(done) -> started   .Progress() -> 0..1 | nil     for other addons (API.md)
--   NavMeshNG.RoomsServer.Start({force, sync, done}) / Drop() / Busy()
-- S.RULE, the version of the rooms in sv_navparts.lua, goes up when a rule of the scan, of the finder or of the records changes: the files made with another one are computed again.
-- The clients get nothing, but a super admin who draws the rooms (cl_rooms.lua) gets the file, and again each time it changes.
-- Rooms computed while a pane or a door of the map is gone are used but not written, and computed again after the map cleanup that gives it back.
-- Test seams: S.Scan, S.Find, S.Shoot, S.MapSize, S.Areas, S.Read, S.Write, S.Forget, S.Send, S.SendLadders, S.NavLadders, S.Progress, S.Later, S.Panes.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_rooms", "1", "1 = when a navmesh is ready, the addon works out the rooms, the openings and the buildings of the level (for other addons: NavMeshNG.Rooms) and keeps them in data/navmeshng_rooms: up to a minute or two in the background on the largest maps, once per map. 0 = no rooms")

local S = NavMeshNG.RoomsServer or {}
NavMeshNG.RoomsServer = S

S.DIR = "navmeshng_rooms"
S.RULE = NavMeshNG.NavParts.LIST.rooms.version
S.CHUNK = 30000 -- bytes of a data message: a net message stays under 64 KB
S.SETTLE = 3 -- seconds after a map cleanup before the level is read: until then some of its entities are not in place
S.watchers = S.watchers or {} -- [player] = true while he draws the rooms

local ID = "navmeshng_rooms"
local max = math.max
local LADDER_NEAR = 64 -- a nav ladder this near the line of a ladder is that ladder

util.AddNetworkString("navmeshng_rooms_data")
util.AddNetworkString("navmeshng_rooms_want")
util.AddNetworkString("navmeshng_rooms_ladders")

S.Scan = function(yield, progress) return NavMeshNG.RoomScan.Run(yield, progress) end
S.Find = function(world, yield) return NavMeshNG.RoomFind.Detect(world, yield) end
S.Shoot = function(o) return NavMeshNG.RoomScan.Shoot(o.x0, o.y0, o.x1, o.y1, o.bottom, o.top) end
S.MapSize = function() return file.Size("maps/" .. game.GetMap() .. ".bsp", "GAME") or 0 end
S.Read = function(path) return file.Read(path, "DATA") end
S.Forget = function(path) file.Delete(path, "DATA") end
S.Areas = function() return navmesh.GetNavAreaCount() end

S.Write = function(path, bytes)
	file.CreateDir(S.DIR)
	file.Write(path, bytes)

	return file.Size(path, "DATA") == #bytes
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The super admins who draw the rooms

-- the finder leaves much garbage, and the collector of the game waits until the memory has doubled (rp_nycity: 1.8 GB for 0.8 in use). A step of it now and then as the work goes: 1.1 GB
function S.Tidy(yield)
	local calls, mark = 0, collectgarbage("count")

	return function()
		calls = calls + 1

		if calls % 64 == 0 and collectgarbage("count") > mark * 1.15 and collectgarbage("step", 2000) then mark = collectgarbage("count") end

		yield()
	end
end

-- the file, packed and in pieces; nil bytes = "there are no rooms"
function S.Send(ply, bytes)
	local data = bytes and util.Compress(bytes)
	local count = data and math.ceil(#data / S.CHUNK) or 0

	for i = 1, math.max(1, count) do
		local piece = data and string.sub(data, (i - 1) * S.CHUNK + 1, i * S.CHUNK) or ""
		net.Start("navmeshng_rooms_data")
		net.WriteUInt(i - 1, 16)
		net.WriteUInt(count, 16)
		net.WriteUInt(#piece, 16)
		net.WriteData(piece, #piece)
		net.Send(ply)
	end
end

S.NavLadders = function()
	local seen, out = {}, {}

	for _, area in ipairs(navmesh.GetAllNavAreas()) do
		for _, l in ipairs(area:GetLadders()) do
			if not seen[l:GetID()] then seen[l:GetID()], out[#out + 1] = true, l end
		end
	end

	return out
end

-- The rooms know the line the climber follows, not the side the ladder is on: the nav ladder of the mesh knows it. Only the drawing needs it, so it is not in the file.
-- -> {{id (of the opening), foot, head, normal (to the climber), width}, ...}, without the ladders the mesh has not
function S.LadderSides()
	local map, out, nav = NavMeshNG.Rooms.map, {}, nil

	for _, o in ipairs(map and map.openings or {}) do
		if o.kind == "ladder" then
			nav = nav or S.NavLadders()
			local best, bestD = nil, LADDER_NEAR

			for _, l in ipairs(nav) do
				local foot, head = l:GetBottom(), l:GetTop()
				local d = max(foot:Distance2D(o.a), head:Distance2D(o.b))

				if d <= bestD and foot.z < o.top and head.z > o.bottom then best, bestD = l, d end
			end

			if best then out[#out + 1] = {id = o.id, foot = best:GetBottom(), head = best:GetTop(), normal = best:GetNormal(), width = best:GetWidth()} end
		end
	end

	return out
end

function S.SendLadders(ply, list)
	local count = math.min(#list, 1000)
	net.Start("navmeshng_rooms_ladders")
	net.WriteUInt(count, 16)

	for i = 1, count do
		local l = list[i]
		net.WriteUInt(l.id, 16)
		net.WriteVector(l.foot)
		net.WriteVector(l.head)
		net.WriteNormal(l.normal)
		net.WriteUInt(math.Clamp(math.Round(l.width), 1, 255), 8)
	end

	net.Send(ply)
end

-- the file, then the side of its ladders
local function give(ply, sides)
	S.Send(ply, S.bytes)

	if sides[1] then S.SendLadders(ply, sides) end
end

local function tell()
	local sides

	for ply in pairs(S.watchers) do
		if IsValid(ply) and ply:IsSuperAdmin() then
			sides = sides or S.bytes and S.LadderSides() or {}
			give(ply, sides)
		else
			S.watchers[ply] = nil
		end
	end
end

local answered = setmetatable({}, {__mode = "k"}) -- when each of them was last answered: once a second at most (the client asks again until it has an answer)

net.Receive("navmeshng_rooms_want", function(_, ply)
	local on = net.ReadBool()

	if not IsValid(ply) or not ply:IsSuperAdmin() then return end

	S.watchers[ply] = on or nil

	if not on or (answered[ply] or 0) > CurTime() then return end

	answered[ply] = CurTime() + 1
	give(ply, S.bytes and S.LadderSides() or {})
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The panes and the doors that go during the game. No polling: the engine says which entity goes, and the openings it held are looked at one tick later. A map cleanup removes and makes every entity
-- again within one tick, so its entities are all there when they are looked at.
-- A func_breakable_surf stays as an entity once it is broken: an output is added to those that hold an opening, so that they tell (the input goes to the entity itself and does nothing there).

local BROKEN = "navmeshng_broken"
local GLASS, HARD_GLASS = 0, 7 -- m_Material of a func_breakable
local SILL, WIDE = 18, 32 -- what a player steps over, and his width
S.following = nil -- {map, holds = {[entity] = {opening, ...}}, pending = {[id of an opening] = true}, was = {[id] = the fields before the change}, damaged}
local told = setmetatable({}, {__mode = "k"}) -- the surfaces that have the output

S.Later = function(fn) timer.Simple(0, fn) end

local function surface(e)
	return e ~= nil and e:GetClass() == "func_breakable_surf"
end

-- e is a pane of glass of the map
local function glass(e)
	if e:MapCreationID() < 0 then return false end
	if surface(e) then return true end

	local material = e:GetClass() == "func_breakable" and e:GetInternalVariable("m_Material")

	return material == GLASS or material == HARD_GLASS
end

-- the panes that still stand in the middle of an opening, or (body) where a player who goes through the middle would be, {id, kind}
S.Panes = function(o, body)
	local out, reach = {}, Vector(1, 1, 0) * NavMeshNG.RoomMap.PANE
	local lo, hi = o.center - reach, o.center + reach

	if body then lo.z, hi.z = o.bottom + 1, o.bottom + NavMeshNG.RoomMap.MAN - 1 end

	for _, e in ipairs(ents.FindInBox(lo, hi)) do
		if glass(e) and e:IsSolid() then
			local breaks = surface(e) or e:GetInternalVariable("m_Material") == GLASS and e:Health() > 0 and e:GetInternalVariable("m_takedamage") ~= 0
			out[#out + 1] = {id = e:MapCreationID(), kind = breaks and "breakable" or "solid"}
		end
	end

	return out
end

local function stands(id)
	local e = NavMeshNG.Rooms.Entity({entity = id})

	return e ~= nil and not (surface(e) and e:GetInternalVariable("m_bIsBroken") == true)
end

-- the opening o depends on its entity
local function hold(o)
	local list = S.following.holds[o.entity] or {}
	S.following.holds[o.entity] = list

	if not table.HasValue(list, o) then list[#list + 1] = o end

	local e = NavMeshNG.Rooms.Entity(o)

	if not surface(e) then return end

	if not told[e] then
		told[e] = true
		e:SetKeyValue("OnBreak", "!self," .. BROKEN .. ",,0,-1")
	end

	hook.Add("AcceptInput", ID, function(ent, input)
		if input ~= BROKEN then return end

		S.Gone(ent)

		return true
	end)
end

local function set(o, glass, shoot, walk, entity)
	o.glass, o.shoot, o.walk, o.entity = glass, shoot, walk, entity

	for _, id in ipairs(o.rooms) do
		local room = S.following.map.rooms[id]

		if room then room.sees = NavMeshNG.RoomMap.Sees(S.following.map, room) end
	end
end

-- the entity of the opening is gone
local function open(o)
	local pane = S.Panes(o)[1] -- another one may stand behind it
	local shoot = S.Shoot({x0 = o.a.x, y0 = o.a.y, x1 = o.b.x, y1 = o.b.y, bottom = o.bottom, top = o.top}) == true
	local walk = o.walk or shoot and max(o.sills[1], o.sills[2]) <= SILL and o.top - o.bottom >= NavMeshNG.RoomMap.MAN and o.width >= WIDE

	-- or under it, or over it: a bullet goes through the middle, a body does not
	if walk and not o.walk and not pane then pane = S.Panes(o, true)[1] end

	if pane then
		set(o, pane.kind, shoot, o.walk, pane.id)
		hold(o)

		return
	end

	set(o, o.see and not walk and not shoot and "solid" or nil, shoot, walk, o.entity)
end

-- the openings to look at: those whose entity went, and those already changed (their entity may be there again)
local function look()
	local f = S.following

	if not f then return end

	local ids, fresh = {}, false

	for id in pairs(f.pending) do ids[#ids + 1] = id end

	for id in pairs(f.was) do
		if not f.pending[id] then ids[#ids + 1] = id end
	end

	table.sort(ids)

	for _, id in ipairs(ids) do
		local o, was = f.map.openings[id], f.was[id]
		local pending, changed = f.pending[id], false
		f.pending[id] = nil

		if was and stands(was.entity) then
			f.was[id] = nil
			set(o, was.glass, was.shoot, was.walk, was.entity)
			hold(o)
			changed = true
		elseif pending and not stands(o.entity) then
			f.was[id] = was or {glass = o.glass, shoot = o.shoot, walk = o.walk, entity = o.entity}

			-- the list of what stops a bullet is read again: it was made before
			if not fresh and NavMeshNG.RoomScan then NavMeshNG.RoomScan.shotBlocks = nil end

			fresh = true
			open(o)
			changed = true
		end

		if changed then NavMeshNG.Emit("NavMeshNG_OpeningChanged", o) end

		if S.following ~= f then return end -- a listener has dropped the rooms
	end
end

local function later()
	if S.following.waiting then return end

	S.following.waiting = true

	S.Later(function()
		if not S.following then return end

		S.following.waiting = false
		look()
	end)
end

-- an entity went, or a surface broke
function S.Gone(ent)
	local list = S.following and not S.closing and S.following.holds[ent:MapCreationID()]

	if not list then return end

	for _, o in ipairs(list) do S.following.pending[o.id] = true end

	later()
end

-- the rooms in force are these ones (nil = none); damaged = computed while a pane or a door was gone
local function follow(map, damaged)
	S.following = map and {map = map, damaged = damaged, holds = {}, pending = {}, was = {}}
	hook.Remove("AcceptInput", ID)

	if not map then return end

	for _, o in ipairs(map.openings) do
		if o.entity then
			hold(o)

			if not stands(o.entity) then
				S.following.pending[o.id] = true
				later()
			end
		end
	end
end

-- The panes and the doors of the map that are gone, whether an opening knows them or not: a computation that starts now does not see them. What the map removes itself as it starts, or right after a
-- cleanup, is not counted: it is never there.
S.missing = S.missing or {} -- [MapCreationID] = true
S.quiet = S.quiet or 0 -- CurTime from which the entities of the last cleanup are in place

local DOOR = {func_door = true, func_door_rotating = true, prop_door_rotating = true}

function S.Damaged()
	if next(S.missing) then return true end

	for _, e in ipairs(ents.FindByClass("func_breakable_surf")) do
		if e:MapCreationID() >= 0 and e:GetInternalVariable("m_bIsBroken") == true then return true end
	end

	return false
end

hook.Add("EntityRemoved", ID, function(ent)
	S.Gone(ent)

	if CurTime() >= max(S.quiet, S.SETTLE) and ent:MapCreationID() >= 0 and (DOOR[ent:GetClass()] or glass(ent)) then S.missing[ent:MapCreationID()] = true end
end)

hook.Add("ShutDown", ID, function() S.closing = true end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The job

local job

-- what is done of it, 0 to 1, and the bar
local function show(j, done, total, finished, ok)
	j.at = math.Clamp(done / total, j.at or 0, 1) -- the scan guesses its total: it never goes back
	S.Progress(j, done, total, finished, ok)
end

-- the bar at the top of the screen, the generator's
function S.Progress(j, done, total, finished, ok)
	local NP = NavMeshNG.NavPrep

	if not (NP and NP.SendProgress) or ok ~= false and NavMeshNG.NavAfter and NavMeshNG.NavAfter.Progress("rooms", done, total) then return end

	if not j.bar then
		j.bar = {progress = NavMeshNG.NavProgress.New({rooms = 1}), sendAt = 0, everyone = NavMeshNG.NavBoot ~= nil and NavMeshNG.NavBoot.ProgressForAll()}
	end

	if finished then
		j.bar.progress:Finish(ok)
		NP.SendProgress(j.bar, true)
	else
		j.bar.progress:Update("rooms", done, total, SysTime())
		NP.SendProgress(j.bar)
	end
end

local function pathOf(level)
	return S.DIR .. "/" .. string.gsub(string.lower(level), "[^a-z0-9_%-]", "_") .. ".dat"
end

-- the mesh or its ladders were made again: the file goes at once, a map change before the rooms are computed does not read the old ones
NavMeshNG.NavParts.OnRenewed("rooms", function() S.Forget(pathOf(game.GetMap())) end)

local function work(j, yield)
	local RM = NavMeshNG.RoomMap
	local level, size = game.GetMap(), S.MapSize() % 4294967296
	local path = pathOf(level)

	local function publish(map, bytes, source, damaged)
		NavMeshNG.Rooms.Set(map, source, level)
		S.bytes = bytes
		j.made = true
		follow(map, damaged)
		tell()

		if j.started then
			j.started = false
			NavMeshNG.Emit("NavMeshNG_RoomsFinished", true)
		end

		-- a listener of the hook above may have dropped them
		if S.bytes == bytes then NavMeshNG.Emit("NavMeshNG_RoomsReady", NavMeshNG.Rooms.Info()) end
	end

	if j.force then
		S.Forget(path) -- a map change before the end computes again, it does not read the rooms of the mesh before
	else
		local bytes = S.Read(path)

		if bytes then
			local map, header = RM.Decode(bytes, yield)

			if map and header.bspSize == size and header.rule == S.RULE then
				publish(map, bytes, "loaded")

				return
			end
		end
	end

	j.started = true
	NavMeshNG.Emit("NavMeshNG_RoomsStarted", {map = level})
	show(j, 0, 100)

	-- nearly all of the time goes to the rays of the scan
	local damaged, begun = S.Damaged(), false
	yield = S.Tidy(yield)
	local world, info = S.Scan(yield, function(done, total)
		-- by its first word it has read the entities: what breaks later is in the result and changes as usual
		if not begun then damaged, begun = damaged or S.Damaged(), true end

		show(j, total > 0 and 85 * done / total or 0, 100)
	end)

	if not world then error("the scan gave nothing", 0) end

	if info and info.full then MsgN("[NavMeshNG] rooms: this map is too large to be read whole, a part of it has no rooms") end

	local found = {count = 0, label = {}, openings = {}, buildings = {}, links = {}}

	if world.n > 0 then found = S.Find(world, yield) end

	show(j, 95, 100)
	local map = RM.Build(world, found, {shoot = S.Shoot, yield = yield})
	world, found = nil, nil
	local bytes, why = RM.Encode(map, {bspSize = size, rule = S.RULE}, yield)

	if not bytes then error(why, 0) end

	if damaged then
		MsgN("[NavMeshNG] rooms: a pane or a door of the map is gone, the rooms are not written; they are computed again after a map cleanup")
	elseif not S.Write(path, bytes) then
		MsgN("[NavMeshNG] rooms: data/" .. path .. " could not be written")
	end

	show(j, 100, 100, true, true)
	publish(map, bytes, "computed", damaged)
end

-- the callback of Rebuild, once
local function finish(j, ok, why)
	local done = j.done

	if not done then return end

	j.done = nil
	local good, err = pcall(done, ok, why)

	if not good then NavMeshNG.ReportHookError("[NavMeshNG] rooms: the callback of Rebuild failed: " .. tostring(err) .. "\n") end
end

-- the end of a job that did not reach its own: cancelled, or an error. The caller calls finish()
local function giveUp(j, why)
	if job == j then
		job = nil
		NavMeshNG.StopTick(ID)
	end

	if not j.started then return end

	j.started = false
	S.Progress(j, 0, 100, true, false)
	NavMeshNG.Emit("NavMeshNG_RoomsFinished", false, why)
end

local function failed(j, err, trace)
	ErrorNoHalt("[NavMeshNG] rooms: " .. tostring(trace or err) .. "\n")
	giveUp(j, tostring(err))
	finish(j, false, tostring(err))
end

function S.Busy()
	return job ~= nil
end

-- stops the job under way, and the one a listener of RoomsFinished may start at that moment -> who is still to be told (tell them last: a callback may start another job)
local function cancel()
	local stopped = {}

	for _ = 1, 2 do
		if job then
			stopped[#stopped + 1] = job
			giveUp(job, "cancelled")
		end
	end

	return stopped
end

-- a job stopped by a listener of its own RoomsReady had made its rooms
local function finishAll(stopped)
	for _, j in ipairs(stopped) do finish(j, j.made == true, not j.made and "cancelled" or nil) end
end

-- the mesh is being renewed: the rooms go, a computation stops
function S.Drop()
	local stopped = cancel()
	follow(nil)

	if NavMeshNG.Rooms.Ready() then
		NavMeshNG.Rooms.Set(nil)
		S.bytes = nil
		tell()
		NavMeshNG.Emit("NavMeshNG_RoomsDropped")
	end

	finishAll(stopped)
end

local function start(opts)
	-- without a mesh there is nothing to find, and "no room" would be written in place of the good file
	if NavMeshNG.Cvar("navmeshng_rooms") == 0 or S.Areas() == 0 then return false end

	local j = {force = opts.force, done = opts.done}

	if opts.sync then
		local trace
		local ok, err = xpcall(work, function(e)
			trace = debug.traceback(tostring(e), 2)

			return e
		end, j, function() end)

		if ok then finish(j, true) else failed(j, err, trace) end

		return ok
	end

	local sliceEnd = 0
	j.co = coroutine.create(function() work(j, function() if SysTime() > sliceEnd then coroutine.yield() end end) end)
	job = j

	NavMeshNG.EveryTick(ID, function()
		if CurTime() < S.quiet or NavMeshNG.ZonesServer and NavMeshNG.ZonesServer.Busy() then return end

		sliceEnd = SysTime() + NavMeshNG.SliceSeconds()
		local ok, err = coroutine.resume(j.co)

		if job ~= j then return end

		if not ok then
			failed(j, err, debug.traceback(j.co, tostring(err)))
		elseif coroutine.status(j.co) == "dead" then
			job = nil
			NavMeshNG.StopTick(ID)
			finish(j, true)
		end
	end)

	return true
end

-- opts.force: computed even when the file fits (the rooms that are there answer until the new ones are made); opts.sync: all at once, without waiting for the in/out map (tests);
-- opts.done(ok, why): called once at the end, when it starts
function S.Start(opts)
	local stopped = cancel()
	local started = start(opts or {})
	finishAll(stopped)

	return started
end

-- the job under way starts again; who waits for its end waits for the new one
local function again(force)
	local done = job.done
	job.done = nil

	if not S.Start({force = force, done = done}) then finish({done = done}, false, "cancelled") end
end

hook.Add("NavMeshNG_MeshReady", ID, function(info)
	local fresh = info and info.source == "generated"

	-- a computation under way holds areas of the mesh before: it starts again. Rooms that are there stay with a backup restored or a repair: the walls did not move
	if job then
		again(fresh or job.force)

		return
	elseif not fresh and NavMeshNG.Rooms.Ready() then
		return
	end

	S.Start({force = fresh})
end)

-- the cleanup makes the entities of the map again: the changed openings go back, and a scan would go through the walls of those it knew
hook.Add("PostCleanupMap", ID, function()
	S.quiet = CurTime() + S.SETTLE

	for id in pairs(S.missing) do
		if stands(id) then S.missing[id] = nil end
	end

	if S.following then
		for _, o in ipairs(S.following.map.openings) do
			if o.entity then hold(o) end
		end

		look()
	end

	if job then
		again(job.force)
	elseif S.following and S.following.damaged and not S.Damaged() then
		S.Start({force = true})
	end
end)

hook.Add("NavMeshNG_GenerationStarted", ID, function() S.Drop() end)

-- Rebuild(done) -> started, why not: computes the rooms again. done(ok, why) is called once at the end when it has started
function NavMeshNG.Rooms.Rebuild(done)
	local NP = NavMeshNG.NavPrep

	if NavMeshNG.Cvar("navmeshng_rooms") == 0 then return false, "navmeshng_rooms is 0" end
	if S.Areas() == 0 or NP and NP.Busy() then return false, "no finished navmesh yet" end

	return S.Start({force = true, done = done}) == true
end

-- how much of the computation is done, 0 to 1; nil when there is none (reading the file is none)
function NavMeshNG.Rooms.Progress()
	return job and (job.force or job.started) and (job.at or 0) or nil
end

concommand.Add("navmeshng_rooms_rebuild", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	local _, why = NavMeshNG.Rooms.Rebuild()

	if not why then return end

	local text = "[NavMeshNG] rooms: " .. why .. ", nothing was made"

	if IsValid(ply) then ply:ChatPrint(text) else MsgN(text) end
end, nil, "Works out the rooms, the openings and the buildings of the level again (superadmin or console)")

if NavMeshNG.Commands then
	NavMeshNG.Commands.Add({name = "navmeshng_rooms_rebuild", group = "navigation", exec = "server", danger = "none", title = "Make the rooms again",
		desc = "Works out again the rooms, the openings and the buildings of the level, writes data/navmeshng_rooms and sends them to the super admins who draw them.",
		sees = "A bar at the top of the screen, for a minute at most; the drawings (navmeshng_rooms_show 1) then show the new rooms."})
end
