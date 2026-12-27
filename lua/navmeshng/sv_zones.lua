-- THE IN/OUT MAP, SERVER (navmeshng_zones): made from the areas of the navmesh when a mesh is ready (our own hook NavMeshNG_MeshReady), kept in data/navmeshng_zones/<map>.dat,
-- sent to the clients. The same mesh again (same fingerprint of its areas, same map file) is read, not computed. Ported from GryMod (sv_zonemap.lua).
-- One point per 128 x 128 cell an area covers or reaches into (a cell no area reaches is not in the map: nothing is copied to it); 5 rays up a point: indoor when at least 3 hit a ceiling that is not the sky brush, however wide or high the place
-- (GryMod also asked for walls close around and a ceiling at 512 u at most, which left the big halls outside).
--
--   hooks   NavMeshNG_ZonesStarted({map, areas})   NavMeshNG_ZonesFinished(ok, why)   NavMeshNG_ZonesReady({map, boxes, source = "computed" | "loaded"})
--   NavMeshNG.ZonesServer.Start({force, sync}) / Drop() / Busy()     NavMeshNG.Zones.IsIndoor / Lookup (sh_zonemap.lua)
-- S.RULE, the version of the zones in sv_navparts.lua, goes up when the rule of a point changes: the files made with another one are computed again.
-- Test seams: S.Areas, S.Trace, S.Read, S.Write, S.Send, S.Progress.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_zones", "1", "1 = when a navmesh is ready, the addon makes the in/out map of the level from its areas (which places are indoors, for other addons: NavMeshNG.Zones) and keeps it in data/navmeshng_zones. 0 = no in/out map")

local S = NavMeshNG.ZonesServer or {}
NavMeshNG.ZonesServer = S

S.DIR = "navmeshng_zones"
S.MAX_POINTS = 250000
S.RULE = NavMeshNG.NavParts.LIST.zones.version
S.CHUNK = 30000 -- bytes of a data message: a net message stays under 64 KB

local ID = "navmeshng_zones"
local CELL = 128
local UP_START, UP_LENGTH, MIN_CEILINGS = 72, 32768, 3
local UP_DX = {0, 48, -48, 0, 0}
local UP_DY = {0, 0, 0, 48, -48}

util.AddNetworkString("navmeshng_zones_data")
util.AddNetworkString("navmeshng_zones_want")

S.Trace = S.Trace or util.TraceLine
S.Areas = function() return navmesh.GetAllNavAreas() end
S.Read = function(path) return file.Read(path, "DATA") end

S.Write = function(path, bytes)
	file.CreateDir(S.DIR)
	file.Write(path, bytes)

	return file.Size(path, "DATA") == #bytes
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- One point

local from, to = Vector(0, 0, 0), Vector(0, 0, 0)
local ray = {start = from, endpos = to, mask = MASK_SOLID_BRUSHONLY}

-- -> indoor, ceiling class (0 = open sky), height of the ceiling over z. Indoor = under a ceiling that is not the sky brush, at any height.
function S.SampleNode(x, y, z)
	local ceiling, misses = nil, 0

	for i = 1, 5 do
		from:SetUnpacked(x + UP_DX[i], y + UP_DY[i], z + UP_START)
		to:SetUnpacked(x + UP_DX[i], y + UP_DY[i], z + UP_LENGTH)
		local tr = S.Trace(ray)
		local hz = tr.HitPos and tr.HitPos.z

		if tr.HitSky or not tr.Hit or not hz then
			misses = misses + 1

			if misses > 5 - MIN_CEILINGS then return false, 0 end
		elseif not ceiling or hz > ceiling then
			ceiling = hz
		end
	end

	return true, NavMeshNG.ZoneMap.CeilIndex(ceiling - z), ceiling - z
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The points of the areas and the identity of the mesh

local probe = Vector(0, 0, 0)

-- one point per cell whose centre is inside an area, at its height there; an area with no cell centre gives its own centre; one point per (layer, cell)
function S.Points(areas, yield)
	local points, seen = {}, {}

	local function add(x, y, z)
		local key = NavMeshNG.ZoneMap.Layer(z) .. ":" .. NavMeshNG.ZoneMap.CellOf(x) .. ":" .. NavMeshNG.ZoneMap.CellOf(y)

		if not seen[key] and #points < S.MAX_POINTS then
			seen[key] = true
			points[#points + 1] = {x = x, y = y, z = z}
		end
	end

	-- first the points at the centre of a cell (of a small area: its own centre)
	for _, area in ipairs(areas) do
		if yield then yield() end
		if not IsValid(area) then continue end -- removed between two frames (repair, slivers)

		local nw, se, mid = area:GetCorner(0), area:GetCorner(2), area:GetCenter()
		local x1, x2 = math.ceil((math.min(nw.x, se.x) - CELL / 2) / CELL), math.floor((math.max(nw.x, se.x) - CELL / 2) / CELL)
		local y1, y2 = math.ceil((math.min(nw.y, se.y) - CELL / 2) / CELL), math.floor((math.max(nw.y, se.y) - CELL / 2) / CELL)

		if x1 > x2 or y1 > y2 then
			add(mid.x, mid.y, mid.z)
		else
			for cx = x1, x2 do
				for cy = y1, y2 do
					probe:SetUnpacked(cx * CELL + CELL / 2, cy * CELL + CELL / 2, 0)
					add(probe.x, probe.y, area:GetZ(probe))
				end
			end
		end
	end

	-- then every cell an area only reaches into and that has no point yet: without one it takes the value of a neighbour, maybe on the other side of a wall
	for _, area in ipairs(areas) do
		if yield then yield() end
		if not IsValid(area) then continue end -- removed between two frames (repair, slivers)

		local nw, se = area:GetCorner(0), area:GetCorner(2)
		local minX, maxX, minY, maxY = math.min(nw.x, se.x), math.max(nw.x, se.x), math.min(nw.y, se.y), math.max(nw.y, se.y)

		for cx = math.floor(minX / CELL), math.floor((maxX - 1) / CELL) do
			for cy = math.floor(minY / CELL), math.floor((maxY - 1) / CELL) do
				-- the point of the area nearest to the centre of the cell, one unit inside its edge
				probe:SetUnpacked(math.Clamp(cx * CELL + CELL / 2, minX + 1, math.max(minX + 1, maxX - 1)), math.Clamp(cy * CELL + CELL / 2, minY + 1, math.max(minY + 1, maxY - 1)), 0)
				add(probe.x, probe.y, area:GetZ(probe))
			end
		end
	end

	return points
end

-- The air above the floors, so that a jump or a short flight reads its answer in the boxes like the floor does (no ray when asking). Each point fills the
-- layers over it, up to its ceiling (AIR_IN at most; AIR_OUT in the open), and stops at the next floor. points[i] = {x, y, z, indoor, ceil, up}
local AIR_IN, AIR_OUT = 512, 128

function S.Air(points, yield)
	local ZM = NavMeshNG.ZoneMap
	local floors, order = {}, {}

	local function key(layer, p) return layer .. ":" .. ZM.CellOf(p.x) .. ":" .. ZM.CellOf(p.y) end

	for i, p in ipairs(points) do
		floors[key(ZM.Layer(p.z), p)] = true
		order[i] = p
	end

	-- the lowest first: a layer between two floors takes the answer of the one under it
	table.sort(order, function(a, b) return a.z < b.z end)

	local air, taken = {}, {}

	for _, p in ipairs(order) do
		if yield then yield() end

		local top = p.indoor and math.min((p.up or 0) - 1, AIR_IN) or AIR_OUT

		for layer = ZM.Layer(p.z) + 1, ZM.Layer(p.z + top) do
			local k = key(layer, p)

			if floors[k] then break end

			if not taken[k] then
				taken[k] = true
				air[#air + 1] = {x = p.x, y = p.y, z = layer * ZM.LAYER_H, indoor = p.indoor, ceil = p.ceil}
			end
		end
	end

	return air
end

-- a number for the mesh: the sum over the areas of their corners, so the order of the areas does not count
function S.Fingerprint(areas, yield)
	local sum = 0

	for _, area in ipairs(areas) do
		if yield then yield() end
		if not IsValid(area) then continue end -- removed between two frames (repair, slivers)

		local nw, se = area:GetCorner(0), area:GetCorner(2)
		local h = math.floor(nw.x) * 73856093 + math.floor(nw.y) * 19349663 + math.floor(nw.z) * 83492791 + math.floor(se.x) * 15485863 + math.floor(se.y) * 32452843 + math.floor(se.z) * 49979687
		sum = (sum + h) % 4294967296
	end

	return sum
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The clients

-- the file in pieces; nil bytes = "there is no map any more"
function S.Send(target, bytes)
	local count = bytes and math.ceil(#bytes / S.CHUNK) or 0

	for i = 1, math.max(1, count) do
		local piece = bytes and string.sub(bytes, (i - 1) * S.CHUNK + 1, i * S.CHUNK) or ""
		net.Start("navmeshng_zones_data")
		net.WriteUInt(i - 1, 16)
		net.WriteUInt(count, 16)
		net.WriteUInt(#piece, 16)
		net.WriteData(piece, #piece)

		if target then net.Send(target) else net.Broadcast() end
	end
end

local asked = setmetatable({}, {__mode = "k"})

net.Receive("navmeshng_zones_want", function(_, ply)
	if not IsValid(ply) or (asked[ply] or 0) > CurTime() then return end

	asked[ply] = CurTime() + 1

	if S.bytes then S.Send(ply, S.bytes) end
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The job

local job

-- the bar at the top of the screen, the generator's
function S.Progress(j, done, total, finished)
	local NP = NavMeshNG.NavPrep

	if not (NP and NP.SendProgress) or NavMeshNG.NavAfter and NavMeshNG.NavAfter.Progress("zones", done, total) then return end

	if not j.bar then
		j.bar = {progress = NavMeshNG.NavProgress.New({zones = 1}), sendAt = 0, everyone = NavMeshNG.NavBoot ~= nil and NavMeshNG.NavBoot.ProgressForAll()}
	end

	if finished then
		j.bar.progress:Finish(true)
		NP.SendProgress(j.bar, true)
	else
		j.bar.progress:Update("zones", done, total, SysTime())
		NP.SendProgress(j.bar)
	end
end

local function publish(bytes, map, source)
	NavMeshNG.Zones.index = NavMeshNG.ZoneMap.Index(map)
	S.bytes = bytes
	S.info = {map = game.GetMap(), boxes = #map.boxes, source = source}
	S.Send(nil, bytes)
	NavMeshNG.Emit("NavMeshNG_ZonesReady", S.info)
end

local function work(j, yield)
	local Z = NavMeshNG.ZoneMap
	local areas = S.Areas()

	if #areas == 0 then return end

	local fingerprint = (S.Fingerprint(areas, yield) + S.RULE) % 4294967296
	local bsp = file.Size("maps/" .. game.GetMap() .. ".bsp", "GAME") or 0
	local path = S.DIR .. "/" .. string.gsub(string.lower(game.GetMap()), "[^a-z0-9_%-]", "_") .. ".dat"
	local bytes = not j.force and S.Read(path)

	if bytes then
		local map, header = Z.Decode(bytes)

		if map and header.nodeCount == fingerprint and header.bspSize == bsp then
			publish(bytes, map, "loaded")

			return
		end
	end

	j.started = true
	NavMeshNG.Emit("NavMeshNG_ZonesStarted", {map = game.GetMap(), areas = #areas})
	local points = S.Points(areas, yield)

	for i, p in ipairs(points) do
		p.indoor, p.ceil, p.up = S.SampleNode(p.x, p.y, p.z)
		S.Progress(j, i, #points)
		yield()
	end

	for _, p in ipairs(S.Air(points, yield)) do points[#points + 1] = p end

	local map = Z.Build(points)
	bytes = assert(Z.Encode(map, {bspSize = bsp, nodeCount = fingerprint, complete = #points < S.MAX_POINTS, overBudget = #points >= S.MAX_POINTS}))

	if not S.Write(path, bytes) then MsgN("[NavMeshNG] zones: data/" .. path .. " could not be written") end

	S.Progress(j, 1, 1, true)
	j.started = false
	NavMeshNG.Emit("NavMeshNG_ZonesFinished", true)
	publish(bytes, map, "computed")
end

local function stop()
	if not job then return end

	local j = job
	job = nil
	NavMeshNG.StopTick(ID)

	if j.started then NavMeshNG.Emit("NavMeshNG_ZonesFinished", false, "cancelled") end
end

function S.Busy()
	return job ~= nil
end

-- the mesh is being renewed or is gone
function S.Drop()
	stop()

	if not S.bytes and not NavMeshNG.Zones.index then return end

	NavMeshNG.Zones.index, S.bytes, S.info = nil, nil, nil
	S.Send(nil, nil)
end

-- opts.force: computed even when the file fits; opts.sync: all at once (tests)
function S.Start(opts)
	opts = opts or {}
	stop()

	if NavMeshNG.Cvar("navmeshng_zones") == 0 then return false end

	local j = {force = opts.force}

	if opts.sync then
		work(j, function() end)

		return true
	end

	local sliceEnd = 0
	j.co = coroutine.create(function() work(j, function() if SysTime() > sliceEnd then coroutine.yield() end end) end)
	job = j

	NavMeshNG.EveryTick(ID, function()
		sliceEnd = SysTime() + NavMeshNG.SliceSeconds()
		local ok, err = coroutine.resume(j.co)

		if job ~= j then return end

		if not ok then
			ErrorNoHalt("[NavMeshNG] zones: " .. tostring(err) .. "\n")
			stop()
		elseif coroutine.status(j.co) == "dead" then
			job = nil
			NavMeshNG.StopTick(ID)
		end
	end)

	return true
end

hook.Add("NavMeshNG_MeshReady", ID, function() S.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function() S.Drop() end)
NavMeshNG.Bridge.OnChanged("zones", function() S.Drop() end)

concommand.Add("navmeshng_zones_rebuild", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	S.Start({force = true})
end, nil, "Makes the in/out map of the level again (superadmin or console)")
