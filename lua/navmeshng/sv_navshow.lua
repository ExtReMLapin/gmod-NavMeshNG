-- The navmesh viewer, server half (the client half is cl_navshow.lua). One switch, no window: `sv_cheats 1` then `navmeshng_navshow 1` draws the LIVE navmesh (the one the engine uses now, ours
-- or the map's) in the world around the player: the outline and a faint fill of each area, a line for each link. 0 = nothing, and nothing runs (no hook on the client, no timer here). A super admin can also tick the view in the Q menu, for themself only, without either command.
--   * The navmesh exists only on the server, so a client that has the switch on asks for it (net message "navmeshng_navshow"); the server reads the live mesh into flat arrays (Snapshot), cuts
--     it into batches (Plan) and sends one batch every 0.1 s to that player (paced: a big mesh never floods the reliable channel).
--   * Who may ask: sv_cheats on, an admin, or a single-player game (Allowed). The switch is a CHEAT convar, replicated: on a dedicated server it is set from the server console.
--   * The drawing settings are replicated convars the client reads as it draws: navmeshng_navshow_radius (ONE distance for the three axes: a cube then a sphere), _max_draw, _lift, _fast.
--   * When another mesh is ready (NavMeshNG_MeshReady), those who were sent the old one are told (K_CLEAR) and their client asks again.
--   * navmeshng_navshow_refresh (server console or an admin) sends the live mesh again to everyone who has the switch on: after a generation, a repair or a navmesh.Reset.
-- Ported from the 3D view of the old comparison window (one mesh now: no before / after, no delta, no legend, no menu).

NavMeshNG = NavMeshNG or {}

local NS = {}
NavMeshNG.NavShow = NS

local Sel = NavMeshNG.NavShowSel

if not Sel then
	NavMeshNG.Include("navmeshng/sh_navshowsel.lua")
	Sel = NavMeshNG.NavShowSel
end

NS.K_CLEAR, NS.K_BEGIN, NS.K_AREAS, NS.K_LINKS, NS.K_END, NS.K_LADDERS = 0, 1, 2, 3, 4, 5
NS.AREAS_PER_MSG = 300 -- 300 areas of 8 coordinates of 18 bits: about 5.4 KB a message
NS.LINKS_PER_MSG = 700 -- 700 links of two 18-bit numbers: about 3.2 KB a message
NS.LADDERS_PER_MSG = 100 -- 100 ladders of about 250 bits: about 3 KB a message
NS.JOIN = 32 -- u: the line from the end of a ladder goes this far into the area it leads to
NS.INTERVAL = 0.1 -- seconds between two batches to one player

NS.HOST_INTERVAL = 0.02 -- the host of the game has no network to spare (62 726 areas took 21 s with the other one)

-- the timer of a send of `steps` batches to this player: delay, repetitions (0: the sender removes it), due() = a batch may go now. For the host the time is the real one: a slow frame runs many ticks at once.
function NS.Pace(ply, steps, clock)
	if not (ply.IsListenServerHost and ply:IsListenServerHost()) then return NS.INTERVAL, steps, function() return true end end

	clock = clock or SysTime
	local last

	return 0, 0, function()
		local now = clock()

		if last and now - last < NS.HOST_INTERVAL then return false end

		last = now

		return true
	end
end

NS.MAX_AREAS = 2 ^ Sel.ID_BITS - 1 -- 262 143: the biggest area number of the message

-- the convars of the viewer are in sh_navshowsel.lua: they are replicated, so the client declares them too
util.AddNetworkString("navmeshng_navshow")

-- The live mesh in flat arrays: x0, y0 (the north-west corner), x1, y1 (the south-east corner), the four corner heights, and the links as pairs of area numbers (every connection an area
-- leaves by, so a two-way link is two rows). The number of an area is its place in navmesh.GetAllNavAreas().
-- An empty snapshot of n areas, and the reading of ONE area into it: Snapshot below does all of them in one frame; the shockwave (sv_navwave.lua) reads them a few at a time over frames.
function NS.NewSnapshot(n)
	return {n = n, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, links = {n = 0, i = {}, j = {}}}
end

function NS.ReadArea(snap, a, i)
	local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
	snap.x0[i], snap.y0[i], snap.x1[i], snap.y1[i] = nw.x, nw.y, se.x, se.y
	snap.zNW[i], snap.zNE[i], snap.zSE[i], snap.zSW[i] = nw.z, ne.z, se.z, sw.z
end

local ENDS = {"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}

-- a nav ladder and the floors it leads to: joins = {{top, to = a point in the area}, ...}
function NS.ReadLadder(l)
	local r = {foot = l:GetBottom(), head = l:GetTop(), normal = l:GetNormal(), width = l:GetWidth(), joins = {}}

	for i, get in ipairs(ENDS) do
		local a = l[get](l)

		if IsValid(a) then
			local p = a:GetClosestPointOnArea(i == 1 and r.foot or r.head)
			local way = a:GetCenter() - p
			local far = way:Length()
			r.joins[#r.joins + 1] = {top = i > 1, to = far > NS.JOIN and p + way * (NS.JOIN / far) or a:GetCenter()}
		end
	end

	return r
end

function NS.Snapshot()
	local live = navmesh.GetAllNavAreas()
	local n = #live
	local snap = NS.NewSnapshot(n)
	local index, seen = {}, {}
	snap.kind, snap.ladders = {}, {}

	for i = 1, n do
		local a = live[i]
		index[a:GetID()] = i
		NS.ReadArea(snap, a, i)
		snap.kind[i] = Sel.KindOf(a)

		for _, l in ipairs(a:GetLadders()) do
			if not seen[l:GetID()] then seen[l:GetID()], snap.ladders[#snap.ladders + 1] = true, NS.ReadLadder(l) end
		end
	end

	local L = snap.links
	local k = 0

	for i = 1, n do
		for _, b in ipairs(live[i]:GetAdjacentAreas()) do
			local j = index[b:GetID()]

			if j then
				k = k + 1
				L.i[k], L.j[k] = i, j
			end
		end
	end

	L.n = k

	return snap
end

-- The batches of a send, in order: {kind = K_BEGIN}, the areas in chunks {kind = K_AREAS, from, to}, the links in chunks, the ladders in chunks, {kind = K_END}. A mesh of more areas than the message can number is
-- cut at MAX_AREAS (second result true) and the links that point past the cut are left out by the sender.
function NS.Plan(nAreas, nLinks, nLadders)
	local cut = nAreas > NS.MAX_AREAS
	local areas = cut and NS.MAX_AREAS or nAreas
	local plan = {{kind = NS.K_BEGIN}}

	for from = 1, areas, NS.AREAS_PER_MSG do
		plan[#plan + 1] = {kind = NS.K_AREAS, from = from, to = math.min(from + NS.AREAS_PER_MSG - 1, areas)}
	end

	for from = 1, nLinks, NS.LINKS_PER_MSG do
		plan[#plan + 1] = {kind = NS.K_LINKS, from = from, to = math.min(from + NS.LINKS_PER_MSG - 1, nLinks)}
	end

	for from = 1, nLadders or 0, NS.LADDERS_PER_MSG do
		plan[#plan + 1] = {kind = NS.K_LADDERS, from = from, to = math.min(from + NS.LADDERS_PER_MSG - 1, nLadders)}
	end

	plan[#plan + 1] = {kind = NS.K_END}

	return plan, cut
end

-- Who may see it: sv_cheats on, an admin, or a single-player game. Pure (the three facts are arguments).
function NS.Allowed(ply, cheats, singlePlayer)
	if cheats or singlePlayer then return true end

	return ply ~= nil and ply.IsAdmin ~= nil and ply:IsAdmin() == true
end

local function allowed(ply)
	return NS.Allowed(ply, GetConVar("sv_cheats"):GetBool(), game.SinglePlayer())
end

local function switchOn()
	return GetConVar("navmeshng_navshow"):GetInt() > 0
end

local sending = {} -- [timer name] = true while a send runs
NS.holders = setmetatable({}, {__mode = "k"}) -- the players who were sent the mesh that is in memory

local function timerName(ply)
	return "navmeshng_navshow_send_" .. ply:UserID()
end

-- send(1), send(2) ... send(steps) to ply, paced (NS.Pace), by the timer `name`; sending[name] is true until the last one goes or the player leaves
function NS.Paced(ply, name, steps, sending, send)
	local step = 0
	local delay, reps, due = NS.Pace(ply, steps)
	sending[name] = true

	NavMeshNG.SafeTimer(name, delay, reps, function()
		if not IsValid(ply) then
			timer.Remove(name)
			sending[name] = nil

			return
		end

		if not due() then return end

		step = step + 1

		if step >= steps then
			sending[name] = nil
			timer.Remove(name)
		end

		send(step)
	end)
end

local function writeArea(snap, i)
	net.WriteInt(Sel.Q(snap.x0[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.y0[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.x1[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.y1[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.zNW[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.zNE[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.zSE[i]), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(snap.zSW[i]), Sel.COORD_BITS)
end

local function writePoint(v)
	net.WriteInt(Sel.Q(v.x), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(v.y), Sel.COORD_BITS)
	net.WriteInt(Sel.Q(v.z), Sel.COORD_BITS)
end

local function writeLadder(l)
	writePoint(l.foot)
	writePoint(l.head)
	net.WriteInt(math.Round(math.Clamp(l.normal.x, -1, 1) * 127), 8)
	net.WriteInt(math.Round(math.Clamp(l.normal.y, -1, 1) * 127), 8)
	net.WriteUInt(math.Clamp(math.Round(l.width), 1, 255), 8)
	net.WriteUInt(#l.joins, 3)

	for _, j in ipairs(l.joins) do
		net.WriteBool(j.top)
		writePoint(j.to)
	end
end

NS.WriteArea = writeArea -- shared with the shockwave (sv_navwave.lua): one area, the same bits

-- Sends the live mesh to one player, one batch every NS.INTERVAL seconds. Returns true when a send started, false and a reason otherwise.
function NS.Send(ply)
	if not IsValid(ply) then return false, "no player" end

	if not allowed(ply) then return false, "sv_cheats is off and the player is not an admin" end

	local name = timerName(ply)

	timer.Remove(name) -- a new request restarts the send (the mesh may have changed)
	sending[name] = nil

	local snap = NS.Snapshot()
	local plan, cut = NS.Plan(snap.n, snap.links.n, #snap.ladders)

	if cut then
		print("[navmeshng] navshow: the mesh has " .. snap.n .. " areas, only the first " .. NS.MAX_AREAS .. " are sent")
	end

	NS.holders[ply] = true

	NS.Paced(ply, name, #plan, sending, function(step)
		local b = plan[step]
		net.Start("navmeshng_navshow")

		if step == 1 then
			-- the client forgets the old mesh at the begin
			net.WriteUInt(b.kind, 3)
			net.WriteUInt(math.min(snap.n, NS.MAX_AREAS), 32)
			net.WriteUInt(snap.links.n, 32)
			net.WriteBool(cut)
		elseif b.kind == NS.K_AREAS then
			net.WriteUInt(b.kind, 3)
			net.WriteUInt(b.to - b.from + 1, 10)

			for i = b.from, b.to do
				writeArea(snap, i)
				net.WriteUInt(snap.kind[i], Sel.KIND_BITS)
			end
		elseif b.kind == NS.K_LADDERS then
			net.WriteUInt(b.kind, 3)
			net.WriteUInt(b.to - b.from + 1, 7)

			for i = b.from, b.to do writeLadder(snap.ladders[i]) end
		elseif b.kind == NS.K_LINKS then
			net.WriteUInt(b.kind, 3)
			-- links to an area past the cut are written as a link to itself: harmless, and the count stays what the plan says
			net.WriteUInt(b.to - b.from + 1, 11)

			for k = b.from, b.to do
				local i, j = snap.links.i[k], snap.links.j[k]

				if i > NS.MAX_AREAS or j > NS.MAX_AREAS then j = i end

				net.WriteUInt(math.min(i, NS.MAX_AREAS), Sel.ID_BITS)
				net.WriteUInt(math.min(j, NS.MAX_AREAS), Sel.ID_BITS)
			end
		else
			net.WriteUInt(b.kind, 3)
		end

		net.Send(ply)
	end)

	return true
end

-- Another mesh is in memory (a generation, a restore): who was sent the old one is told, once; its client asks again when it still draws. Returns how many were told.
function NS.MeshChanged()
	local n = 0

	for ply in pairs(NS.holders) do
		if IsValid(ply) then
			timer.Remove(timerName(ply))
			sending[timerName(ply)] = nil
			net.Start("navmeshng_navshow")
			net.WriteUInt(NS.K_CLEAR, 3)
			net.Send(ply)
			n = n + 1
		end
	end

	NS.holders = setmetatable({}, {__mode = "k"})

	return n
end

hook.Add("NavMeshNG_MeshReady", "navmeshng_navshow", function() NS.MeshChanged() end)

function NS.Sending(ply)
	return sending[timerName(ply)] == true
end

-- The client asks when its switch goes on, and when it joins with the switch already on. A request during a send to that player is ignored: he is getting the mesh, and each send reads all of it.
net.Receive("navmeshng_navshow", NavMeshNG.Fault.Entry("navshow request", function(_, ply)
	if not IsValid(ply) or not switchOn() or NS.Sending(ply) then return end

	NS.Send(ply)
end))

-- One super admin asks for the mesh for itself (the box of the Q menu, cl_navmenu.lua): it needs neither the server's switch nor sv_cheats.
util.AddNetworkString("navmeshng_navshow_me")

net.Receive("navmeshng_navshow_me", NavMeshNG.Fault.Entry("navshow own request", function(_, ply)
	if not IsValid(ply) or not (ply:IsSuperAdmin() or ply:IsListenServerHost()) or NS.Sending(ply) then return end

	NS.Send(ply)
end))

-- The switch going on: the server sends by itself to every human it may send to (the client's own change callback does not fire for the host of a listen server, where the convar is one object).
-- Returns how many sends started. 0 (off) sends nothing and stops the sends in progress.
function NS.OnSwitch(value)
	if (tonumber(value) or 0) <= 0 then
		for name in pairs(sending) do timer.Remove(name) end

		sending = {}

		return 0
	end

	local n = 0

	for _, p in ipairs(player.GetHumans()) do
		if NS.Send(p) then n = n + 1 end
	end

	return n
end

cvars.AddChangeCallback("navmeshng_navshow", NavMeshNG.Fault.Entry("navshow switch", function(_, _, new)
	timer.Simple(0, function() NS.OnSwitch(new) end) -- after the convar holds its new value
end), "navmeshng_navshow_send")

-- a refresh for everyone who has the switch on: after a generation, a repair, a navmesh.Reset
local function refresh(ply)
	if IsValid(ply) and not (ply:IsAdmin() or game.SinglePlayer()) then return end

	if not switchOn() then
		print("[navmeshng] navshow: the switch is off (navmeshng_navshow 1)")

		return
	end

	NS.OnSwitch(1)
end

concommand.Add("navmeshng_navshow_refresh", NavMeshNG.Fault.Entry("navshow refresh", function(ply) refresh(ply) end), nil, "send the live navmesh again to every player who has navmeshng_navshow on")
