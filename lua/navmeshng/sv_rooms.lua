-- THE ROOMS, SERVER (navmeshng_rooms): when a mesh is ready, the rooms, the openings and the buildings of the level are read from data/navmeshng_rooms/<map>.dat, or computed in the background
-- after the in/out map (sv_zones.lua) and written there. The mesh can be used meanwhile. The file is made again when the map file has another size, when S.RULE is another one, after a new
-- generation, or by the command navmeshng_rooms_rebuild. Unlike the in/out map it does not follow the areas of the mesh: a small repair does not start a computation.
--   scan (sv_roomscan.lua) -> find (sv_roomfind.lua) -> records, file, NavMeshNG.Rooms.At / Room / Opening / Building (sh_roommap.lua, which describes the records)
--
--   hooks   NavMeshNG_RoomsStarted({map})   NavMeshNG_RoomsFinished(ok, why)   NavMeshNG_RoomsReady({map, key, rooms, openings, buildings, source = "computed" | "loaded"})
--           NavMeshNG_RoomsDropped()        the rooms there were are worth nothing any more (a new generation)
--   NavMeshNG.RoomsServer.Start({force, sync}) / Drop() / Busy()
-- S.RULE goes up when a rule of the scan, of the finder or of the records changes: the files made with another one are computed again.
-- The clients get nothing, but a super admin who draws the rooms (cl_rooms.lua) gets the file, and again each time it changes.
-- Test seams: S.Scan, S.Find, S.Shoot, S.MapSize, S.Areas, S.Read, S.Write, S.Forget, S.Send, S.Progress.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_rooms", "1", "1 = when a navmesh is ready, the addon works out the rooms, the openings and the buildings of the level (for other addons: NavMeshNG.Rooms) and keeps them in data/navmeshng_rooms: up to a minute or two in the background on the largest maps, once per map. 0 = no rooms")

local S = NavMeshNG.RoomsServer or {}
NavMeshNG.RoomsServer = S

S.DIR = "navmeshng_rooms"
S.RULE = 2
S.CHUNK = 30000 -- bytes of a data message: a net message stays under 64 KB
S.watchers = S.watchers or {} -- [player] = true while he draws the rooms

local ID = "navmeshng_rooms"

util.AddNetworkString("navmeshng_rooms_data")
util.AddNetworkString("navmeshng_rooms_want")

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

local function tell()
	for ply in pairs(S.watchers) do
		if IsValid(ply) and ply:IsSuperAdmin() then S.Send(ply, S.bytes) else S.watchers[ply] = nil end
	end
end

local answered = setmetatable({}, {__mode = "k"}) -- when each of them was last answered: once a second at most (the client asks again until it has an answer)

net.Receive("navmeshng_rooms_want", function(_, ply)
	local on = net.ReadBool()

	if not IsValid(ply) or not ply:IsSuperAdmin() then return end

	S.watchers[ply] = on or nil

	if not on or (answered[ply] or 0) > CurTime() then return end

	answered[ply] = CurTime() + 1
	S.Send(ply, S.bytes)
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The job

local job

-- the bar at the top of the screen, the generator's
function S.Progress(j, done, total, finished, ok)
	local NP = NavMeshNG.NavPrep

	if not (NP and NP.SendProgress) then return end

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

local function work(j, yield)
	local RM = NavMeshNG.RoomMap
	local level, size = game.GetMap(), S.MapSize() % 4294967296
	local path = S.DIR .. "/" .. string.gsub(string.lower(level), "[^a-z0-9_%-]", "_") .. ".dat"

	local function publish(map, bytes, source)
		NavMeshNG.Rooms.Set(map, source, level)
		S.bytes = bytes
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
	S.Progress(j, 0, 100)

	-- nearly all of the time goes to the rays of the scan
	local world = S.Scan(yield, function(done, total) S.Progress(j, total > 0 and 85 * done / total or 0, 100) end)

	if not world then error("the scan gave nothing", 0) end

	local found = {count = 0, label = {}, openings = {}, buildings = {}, links = {}}

	if world.n > 0 then found = S.Find(world, yield) end

	S.Progress(j, 95, 100)
	local map = RM.Build(world, found, {shoot = S.Shoot, yield = yield})
	world, found = nil, nil
	local bytes, why = RM.Encode(map, {bspSize = size, rule = S.RULE}, yield)

	if not bytes then error(why, 0) end

	if not S.Write(path, bytes) then MsgN("[NavMeshNG] rooms: data/" .. path .. " could not be written") end

	S.Progress(j, 100, 100, true, true)
	publish(map, bytes, "computed")
end

-- the end of a job that did not reach its own: cancelled, or an error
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
end

function S.Busy()
	return job ~= nil
end

-- the mesh is being renewed: the rooms go, a computation stops
function S.Drop()
	if job then giveUp(job, "cancelled") end

	if not NavMeshNG.Rooms.Ready() then return end

	NavMeshNG.Rooms.Set(nil)
	S.bytes = nil
	tell()
	NavMeshNG.Emit("NavMeshNG_RoomsDropped")
end

-- opts.force: computed even when the file fits (the rooms that are there answer until the new ones are made); opts.sync: all at once, without waiting for the in/out map (tests)
function S.Start(opts)
	opts = opts or {}

	if job then giveUp(job, "cancelled") end

	-- without a mesh there is nothing to find, and "no room" would be written in place of the good file
	if NavMeshNG.Cvar("navmeshng_rooms") == 0 or S.Areas() == 0 then return false end

	local j = {force = opts.force}

	if opts.sync then
		local trace
		local ok, err = xpcall(work, function(e)
			trace = debug.traceback(tostring(e), 2)

			return e
		end, j, function() end)

		if not ok then failed(j, err, trace) end

		return ok
	end

	local sliceEnd = 0
	j.co = coroutine.create(function() work(j, function() if SysTime() > sliceEnd then coroutine.yield() end end) end)
	job = j

	NavMeshNG.EveryTick(ID, function()
		if NavMeshNG.ZonesServer and NavMeshNG.ZonesServer.Busy() then return end

		sliceEnd = SysTime() + NavMeshNG.SliceSeconds()
		local ok, err = coroutine.resume(j.co)

		if job ~= j then return end

		if not ok then
			failed(j, err, debug.traceback(j.co, tostring(err)))
		elseif coroutine.status(j.co) == "dead" then
			job = nil
			NavMeshNG.StopTick(ID)
		end
	end)

	return true
end

hook.Add("NavMeshNG_MeshReady", ID, function(info)
	local fresh = info and info.source == "generated"

	-- a computation under way holds areas of the mesh before: it starts again. Rooms that are there stay with a backup restored or a repair: the walls did not move
	if job then
		fresh = fresh or job.force
	elseif not fresh and NavMeshNG.Rooms.Ready() then
		return
	end

	S.Start({force = fresh})
end)

-- the cleanup makes the entities of the map again: the scan would go through the walls of those it knew
hook.Add("PostCleanupMap", ID, function()
	if job then S.Start({force = job.force}) end
end)

hook.Add("NavMeshNG_GenerationStarted", ID, function() S.Drop() end)

concommand.Add("navmeshng_rooms_rebuild", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	local NP = NavMeshNG.NavPrep

	if S.Areas() == 0 or NP and NP.Busy() then
		local text = "[NavMeshNG] rooms: no finished navmesh yet, nothing was made"

		if IsValid(ply) then ply:ChatPrint(text) else MsgN(text) end

		return
	end

	S.Start({force = true})
end, nil, "Works out the rooms, the openings and the buildings of the level again (superadmin or console)")

if NavMeshNG.Commands then
	NavMeshNG.Commands.Add({name = "navmeshng_rooms_rebuild", group = "navigation", exec = "server", danger = "none", title = "Make the rooms again",
		desc = "Works out again the rooms, the openings and the buildings of the level, writes data/navmeshng_rooms and sends them to the super admins who draw them.",
		sees = "A bar at the top of the screen, for a minute at most; the drawings (navmeshng_rooms_show 1) then show the new rooms."})
end
