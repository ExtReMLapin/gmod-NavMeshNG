-- The shockwave, server half (the client half is cl_navwave.lua, the model is sh_navwave.lua). When a generation has just put a mesh in memory, every admin gets the whole mesh and plays a wave
-- that spreads from their own feet along the links of the mesh (it does not cross walls): an orange front, a cyan trail behind it, then everything fades. Nothing is synchronised between players.
--   * Who: an admin (IsAdmin, superadmins included), the host of a listen server, anyone in single-player (NW.IsRecipient). Not a player who joins later.
--   * What: the areas on the viewer's wire format (no links), each followed by 9 bits: the length of the path from the player's area to this one, in buckets of BUCKET units (511 = no path).
--     A begin, the areas in chunks, an end, one batch every NavShow.INTERVAL seconds to each player (paced, like the viewer).
--   * When: a generation built or restored a mesh (sv_navprep.lua's finish calls NW.OnGenerated) AND all that is computed from it is done (NW.Working: the save, the in/out map, the rooms...), unless
--     navmeshng_navwave is 0: the game is smooth again when the wave plays (owner, 2026-12-27). The debug command navmeshng_navwave_now plays it on the
--     live mesh at any time, with the switch at 0 too: the server console reaches every recipient, an admin in the game reaches himself.
-- The mesh is read ONCE per wave into a snapshot built over frames (a timer reads a few areas a step: measured, one frame for 32 589 areas took 83 to 105 ms) with NavShow.NewSnapshot / ReadArea; an
-- area is written with NavShow.WriteArea: nothing of the viewer is copied. Then, still over frames, one path search a player (NW.NewGeodesic: Dial's algorithm, by buckets, along the links).
-- Players who ask while this goes on join it.

NavMeshNG = NavMeshNG or {}

local NW = {}
NavMeshNG.NavWave = NW

if not NavMeshNG.NavShow then
	NavMeshNG.Include("navmeshng/sv_navshow.lua")
end

local NS = NavMeshNG.NavShow

NavMeshNG.AddCvar("navmeshng_navwave", "1", "1 = when a generation has built a navmesh and all that comes after it is done (save, in/out map, rooms), every admin sees a shockwave spread over it (the whole mesh is sent to them, areas only). 0 = nothing is sent. The command navmeshng_navwave_now plays it by hand")

util.AddNetworkString("navmeshng_navwave")

local sending = {} -- [timer name] = true from the start of the snapshot to the last batch of a player
local share = {} -- [timer name] = how much of the mesh the player was sent, 0 to 1
local pending = nil -- the players waiting for the snapshot being built: {{ply, name}, ...}
local BUILD = "navmeshng_navwave_build"
local WAIT = "navmeshng_navwave_wait"
local CHECK_EVERY = 64 -- areas read (or popped by the path search) between two looks at the clock
local NO_PATH = 511 -- the 9-bit value of an area with no path from the player

NW.lastBegin = nil -- {areas, cut} of the last begin written (the tests read it)

local function timerName(ply)
	return "navmeshng_navwave_send_" .. ply:UserID()
end

-- the one place that sends a finished message (a test replaces it to count the batches)
function NW.Transmit(ply)
	net.Send(ply)
end

function NW.IsRecipient(ply, singlePlayer)
	if singlePlayer then return true end

	return (ply.IsAdmin ~= nil and ply:IsAdmin() == true) or (ply.IsListenServerHost ~= nil and ply:IsListenServerHost() == true)
end

function NW.Recipients()
	local list = {}
	local single = game.SinglePlayer()

	for _, p in ipairs(player.GetHumans()) do
		if NW.IsRecipient(p, single) then list[#list + 1] = p end
	end

	return list
end

function NW.Sending(ply)
	return sending[timerName(ply)] == true
end

-- how much of the mesh the players of the wave have, 0 to 1 (the slowest one); nil: nothing is on its way nor about to be
function NW.SendPct()
	local least = (pending or timer.Exists(WAIT)) and 0 or nil

	for name in pairs(sending) do least = math.min(least or 1, share[name] or 0) end

	return least
end

function NW.IsBuilding()
	return pending ~= nil
end

-- stops everything in flight: the snapshot, the sends (the tests call it between two cases)
function NW.Cancel()
	timer.Remove(WAIT)
	timer.Remove(BUILD)
	pending = nil

	for name in pairs(sending) do timer.Remove(name) end

	sending, share = {}, {}
end

local function sendTo(ply, snap, plan, cut, dist)
	local name = timerName(ply)

	timer.Remove(name) -- a new send restarts the old one
	sending[name] = true

	local step = 0
	local steps = #plan

	local delay, reps, due = NS.Pace(ply, steps)

	NavMeshNG.SafeTimer(name, delay, reps, function()
		if not IsValid(ply) then
			timer.Remove(name)
			sending[name] = nil

			return
		end

		if not due() then return end

		step = step + 1
		share[name] = step / steps
		local b = plan[step]

		net.Start("navmeshng_navwave")
		net.WriteUInt(b.kind, 3)

		if b.kind == NS.K_BEGIN then
			local areas = math.min(snap.n, NS.MAX_AREAS)
			NW.lastBegin = {areas = areas, cut = cut}
			net.WriteUInt(areas, 32)
			net.WriteUInt(0, 32) -- the links: none, the wave draws areas only
			net.WriteBool(cut)
		elseif b.kind == NS.K_AREAS then
			net.WriteUInt(b.to - b.from + 1, 10)

			for i = b.from, b.to do
					NS.WriteArea(snap, i)
					net.WriteUInt(NW.Quantize(dist[i]), 9)
				end
		end

		NW.Transmit(ply)

		if step >= steps then
			sending[name] = nil
			timer.Remove(name)
		end
	end)
end

-- the distance of the wire: whole buckets, NO_PATH when there is none
function NW.Quantize(d)
	if not d then return NO_PATH end

	return math.min(NO_PATH - 1, math.floor(d / NavMeshNG.NavWaveModel.BUCKET))
end

-- the area of the snapshot that holds the point (or the nearest to it): the distance to its box on x and y, and to the height of its middle
function NW.Nearest(snap, x, y, z)
	local best, bestD = nil, math.huge

	for i = 1, snap.n do
		local ax, bx, ay, by = snap.x0[i], snap.x1[i], snap.y0[i], snap.y1[i]
		local dx = math.max(math.min(ax, bx) - x, 0, x - math.max(ax, bx))
		local dy = math.max(math.min(ay, by) - y, 0, y - math.max(ay, by))
		local dz = z - (snap.zNW[i] + snap.zNE[i] + snap.zSE[i] + snap.zSW[i]) * 0.25
		local d = dx * dx + dy * dy + dz * dz

		if d < bestD then best, bestD = i, d end
	end

	return best
end

-- The length of the path along the links, from the area `src` to each area, up to MAX_RADIUS: Dial's algorithm (Dijkstra with buckets of BUCKET units, so no heap), resumable.
--   S = {n, cx, cy, cz}   nbrs(i) -> the numbers of the areas one can walk to from i (or nil)   job:Step(count) -> true once done (`count` areas settled at most)   job.dist[i] = the length, nil when none
local Geodesic = {}
Geodesic.__index = Geodesic

function NW.NewGeodesic(S, nbrs, src)
	local g = setmetatable({S = S, nbrs = nbrs, dist = {}, settled = {}, buckets = {}, cur = 0, pos = 1}, Geodesic)

	if src then
		g.dist[src] = 0
		g.buckets[0] = {src}
	end

	return g
end

function Geodesic:Step(count)
	local M = NavMeshNG.NavWaveModel
	local S, dist, settled, buckets = self.S, self.dist, self.settled, self.buckets
	local last = math.ceil(M.MAX_RADIUS / M.BUCKET) - 1

	while self.cur <= last do
		local list = buckets[self.cur]

		if not list then
			self.cur = self.cur + 1
			self.pos = 1
		else
			while self.pos <= #list do
				if count <= 0 then return false end

				local i = list[self.pos]
				self.pos = self.pos + 1
				count = count - 1

				if not settled[i] then
					settled[i] = true
					local di = dist[i]

					for _, j in ipairs(self.nbrs(i) or {}) do
						if not settled[j] then
							local dx, dy, dz = S.cx[j] - S.cx[i], S.cy[j] - S.cy[i], S.cz[j] - S.cz[i]
							local nd = di + math.sqrt(dx * dx + dy * dy + dz * dz)

							if nd < M.MAX_RADIUS and (dist[j] == nil or nd < dist[j]) then
								dist[j] = nd
								local b = math.floor(nd / M.BUCKET)
								local l = buckets[b]

								if not l then l = {} buckets[b] = l end

								l[#l + 1] = j
							end
						end
					end
				end
			end

			buckets[self.cur] = nil -- done with: not kept
			self.cur = self.cur + 1
			self.pos = 1
		end
	end

	return true
end

local function blank(snap, i)
	snap.x0[i], snap.y0[i], snap.x1[i], snap.y1[i] = 0, 0, 0, 0
	snap.zNW[i], snap.zNE[i], snap.zSE[i], snap.zSW[i] = 0, 0, 0, 0
end

-- The work, over frames, by one timer: first the snapshot (each step reads areas until its slice of time is spent, at least CHECK_EVERY of them), then, for each waiting player in turn, the
-- path search from his area; a player is sent to as soon as his search is done.
local function startBuild()
	local live = navmesh.GetAllNavAreas()
	local snap = NS.NewSnapshot(#live)
	snap.cx, snap.cy, snap.cz = {}, {}, {}
	local idOf = {}
	local i = 0
	local plan, cut, job

	local function nbrs(k)
		local a = live[k]

		if not IsValid(a) then return nil end

		local out = {}

		for _, other in ipairs(a:GetAdjacentAreas()) do
			local j = idOf[other:GetID()]

			if j then out[#out + 1] = j end
		end

		return out
	end

	NavMeshNG.SafeTimer(BUILD, 0, 0, function()
		local stop = SysTime() + NavMeshNG.SliceSeconds()

		if i < snap.n then
			local read = 0

			while i < snap.n do
				i = i + 1
				read = read + 1

				if IsValid(live[i]) then
					NS.ReadArea(snap, live[i], i)
					idOf[live[i]:GetID()] = i
				else
					blank(snap, i) -- an area removed meanwhile is a point
				end

				snap.cx[i], snap.cy[i], snap.cz[i] = (snap.x0[i] + snap.x1[i]) * 0.5, (snap.y0[i] + snap.y1[i]) * 0.5, (snap.zNW[i] + snap.zNE[i] + snap.zSE[i] + snap.zSW[i]) * 0.25

				if read % CHECK_EVERY == 0 and SysTime() >= stop then break end
			end

			if i < snap.n then return end

			plan, cut = NS.Plan(snap.n, 0)

			if cut then
				print("[navmeshng] navwave: the mesh has " .. snap.n .. " areas, only the first " .. NS.MAX_AREAS .. " are sent")
			end

			return
		end

		repeat
			local w = pending[1]

			if not w then break end

			if not IsValid(w.ply) then
				sending[w.name] = nil
				table.remove(pending, 1)
				job = nil -- the paths of the one who left are not those of the next
			else
				if not job then
					local p = w.ply:GetPos()
					job = NW.NewGeodesic(snap, nbrs, NW.Nearest(snap, p.x, p.y, p.z))
				end

				if job:Step(CHECK_EVERY) then
					table.remove(pending, 1)
					sendTo(w.ply, snap, plan, cut, job.dist)
					job = nil
				end
			end
		until SysTime() >= stop

		if #pending == 0 then
			timer.Remove(BUILD)
			pending = nil
		end
	end)
end

-- Plays the wave for these players. Returns true and how many joined the queue (a player who is in it already counts for 0), or false and the reason. The mesh is read once for all of them, over frames.
function NW.Start(targets)
	if navmesh.GetNavAreaCount() == 0 then return false, "the mesh has no area" end

	local n = 0
	local fresh = pending == nil
	local queued = {}

	if fresh then pending = {} end

	for _, w in ipairs(pending) do queued[w.name] = true end

	for _, ply in ipairs(targets) do
		if IsValid(ply) then
			local name = timerName(ply)

			if not queued[name] then
				queued[name] = true
				pending[#pending + 1] = {ply = ply, name = name}
				sending[name], share[name] = true, nil
				n = n + 1
			end
		end
	end

	if fresh then
		if n == 0 then
			pending = nil -- nobody to send to: nothing is read
		else
			startBuild()
		end
	end

	return true, n
end

-- Is there still work on the fresh mesh? A new part that is computed after a generation (sv_navparts.lua) is added here.
function NW.Working()
	local hiding, blocked = NavMeshNG.Require("NavHiding"), NavMeshNG.Require("NavBlocked")

	return NavMeshNG.NavPrep ~= nil and NavMeshNG.NavPrep.Busy()
		or NavMeshNG.NavBoot ~= nil and NavMeshNG.NavBoot.Working() -- the save
		or NavMeshNG.ReadyInfo() == nil
		or NavMeshNG.ZonesServer ~= nil and NavMeshNG.ZonesServer.Busy()
		or NavMeshNG.RoomsServer ~= nil and NavMeshNG.RoomsServer.Busy()
		or hiding ~= nil and hiding.Busy()
		or blocked ~= nil and blocked.Busy()
		or false
end

-- the end of a generation (sv_navprep.lua): the wave is played once nothing works any more -> 1 when it will come, 0 with the switch at 0
function NW.OnGenerated(_)
	if GetConVar("navmeshng_navwave"):GetInt() <= 0 then return 0 end

	NavMeshNG.SafeTimer(WAIT, 0.25, 0, function()
		if NW.Working() then return end

		timer.Remove(WAIT)
		NW.Start(NW.Recipients())
	end)

	return 1
end

-- another generation starts: its own end plays the wave
hook.Add("NavMeshNG_GenerationStarted", "navmeshng_navwave", function() timer.Remove(WAIT) end)

-- the debug command: true and a line, or false and the reason
function NW.RunCommand(ply)
	local from = IsValid(ply)

	if from and not NW.IsRecipient(ply, game.SinglePlayer()) then
		return false, "navmeshng_navwave_now: admins only"
	end

	local targets = from and {ply} or NW.Recipients()
	local ok, n = NW.Start(targets)

	if not ok then return false, n end

	return true, string.format("shockwave sent to %d player(s)", isnumber(n) and n or #targets)
end

concommand.Add("navmeshng_navwave_now", NavMeshNG.Fault.Entry("navwave command", function(ply)
	local _, text = NW.RunCommand(ply)

	if IsValid(ply) then
		ply:PrintMessage(HUD_PRINTCONSOLE, text .. "\n")
	else
		print("[navmeshng] " .. text)
	end
end), nil, "play the shockwave now on the live navmesh: every admin when run from the server console, the host of a listen server for themself; an admin in the game only when navmeshng_navboot_server_only is 0")
