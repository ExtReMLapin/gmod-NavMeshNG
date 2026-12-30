-- The navmesh viewer, server half (the client half is cl_navshow.lua). One switch, no window: `sv_cheats 1` then `navmeshng_navshow 1` draws the LIVE navmesh (the one the engine uses now, ours
-- or the map's) in the world around the player: the outline and a faint fill of each area, a line for each link. 0 = nothing, and nothing runs (no hook on the client, no timer here). A super admin can also tick the view in the Q menu, for themself only, without either command.
--   * The navmesh exists only on the server, so a client that has the switch on asks for it (net message "navmeshng_navshow"); the server reads the live mesh into flat arrays (Snapshot), cuts
--     it into batches (Plan) and sends one batch every 0.1 s to that player (paced: a big mesh never floods the reliable channel).
--   * Who may ask: sv_cheats on, an admin, or a single-player game (Allowed). The switch is a CHEAT convar, replicated: on a dedicated server it is set from the server console.
--   * The drawing settings are replicated convars the client reads as it draws: navmeshng_navshow_radius (ONE distance for the three axes: a cube then a sphere), _max_draw, _lift, _fast.
--   * When another mesh is ready (NavMeshNG_MeshReady), those who were sent the old one are told (K_CLEAR) and their client asks again.
--   * The ladders of the map (NS.MapLadders) are sent whole: the nav ladders, then the parts no bot can use (NS.Unused), which the client draws in grey. They are read with the mesh, not watched.
--   * While somebody has the mesh, NS.Watch looks at it again, a few areas every 0.1 s, and sends what is no longer as it was sent: a link cut or given back, a mark, a corner, a ladder, whoever changed it (the
--     water that moves, a locked door, a repair, another addon). Who knows what it changed says so (NS.Touch) and it goes at once.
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

local max, min = math.max, math.min

NS.K_CLEAR, NS.K_BEGIN, NS.K_AREAS, NS.K_LINKS, NS.K_END, NS.K_LADDERS, NS.K_CHANGE, NS.K_LADDER = 0, 1, 2, 3, 4, 5, 6, 7
NS.AREAS_PER_MSG = 300 -- 300 areas of 8 coordinates of 18 bits: about 5.4 KB a message
NS.LINKS_PER_MSG = 700 -- 700 links of two 18-bit numbers: about 3.2 KB a message
NS.LADDERS_PER_MSG = 100 -- 100 ladders of about 250 bits: about 3 KB a message
NS.CHANGES_PER_MSG = 60 -- 60 areas with their links: about 2.5 KB a message
NS.LOOK_SECONDS = 0.001 -- of each tenth of a second, to look for what changed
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

local CORNERS = {"x0", "y0", "x1", "y1", "zNW", "zNE", "zSE", "zSW"}
local ENDS = {"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}

-- a nav ladder and the floors it leads to: joins = {{top, to = a point in the area, one = it leads there and nobody starts from there}, ...}
function NS.ReadLadder(l)
	local r = {foot = l:GetBottom(), head = l:GetTop(), normal = l:GetNormal(), width = l:GetWidth(), joins = {}}

	for i, get in ipairs(ENDS) do
		local a = l[get](l)

		if IsValid(a) then
			local p = a:GetClosestPointOnArea(i == 1 and r.foot or r.head)
			local way = a:GetCenter() - p
			local far = way:Length()
			local one = true

			for _, has in ipairs(a:GetLadders()) do one = one and has:GetID() ~= l:GetID() end

			r.joins[#r.joins + 1] = {top = i > 1, to = far > NS.JOIN and p + way * (NS.JOIN / far) or a:GetCenter(), one = one}
		end
	end

	return r
end

-- The ladders the map has, as one sees them, whatever a bot can use of them: {foot, head, normal, width (as NS.ReadLadder), x0, y0, x1, y1 = where the climber's line is, or the brush, entity = a func_useableladder}
-- (1 to 8 ms; 45 ms on d1_canals_11, whose static props are compressed)
function NS.MapLadders()
	local NL = NavMeshNG.Require("NavLadder")
	local out, found = {}, ents.FindByClass("func_useableladder")
	local props = found[1] and NL.Props() or {}

	for _, e in ipairs(found) do
		local c = not NL.IsFake(e) and NL.FromEntity(e, props)

		if c then
			local s = c.face or c
			out[#out + 1] = {foot = Vector(s.bx, s.by, c.z0), head = Vector(s.x, s.y, c.z1), normal = Vector(s.nx, s.ny, 0), width = c.width, entity = true,
				x0 = min(c.sx, c.fx), y0 = min(c.sy, c.fy), x1 = max(c.sx, c.fx), y1 = max(c.sy, c.fy)}
		end
	end

	for _, b in ipairs(NL.MergeBoxes(NavMeshNG.Require("NavBsp").MapLadders() or {})) do
		local side, z = nil, (b[3] + b[6]) / 2

		-- drawn on the side that has room for a climber
		for _, c in ipairs(NL.FromBox(b)) do
			local free = not util.TraceLine({start = Vector(c.x + c.nx, c.y + c.ny, z), endpos = Vector(c.sx, c.sy, z), mask = MASK_SOLID_BRUSHONLY}).Hit
			if not side or free and not side.free then side, c.free = c, free end
		end

		out[#out + 1] = {foot = Vector(side.x, side.y, b[3]), head = Vector(side.x, side.y, b[6]), normal = Vector(side.nx, side.ny, 0), width = side.width, x0 = b[1], y0 = b[2], x1 = b[4], y1 = b[5]}
	end

	return out
end

-- the point of a ladder at this height
local function at(l, z)
	return l.foot + (l.head - l.foot) * math.Clamp((z - l.foot.z) / max(l.head.z - l.foot.z, 1), 0, 1)
end

-- the middle of the heights two ladders share, or nil
local function shared(a, b)
	local low, high = max(a.foot.z, b.foot.z), min(a.head.z, b.head.z)

	return high > low and (low + high) / 2 or nil
end

-- is a climber of the ladder l on the ladder m of the map
local function climbs(l, m)
	local z = shared(l, m)

	if not z then return false end

	local NL = NavMeshNG.Require("NavLadder")
	local p = at(l, z) + l.normal * NL.STAND
	local dx, dy = max(m.x0 - p.x, p.x - m.x1, 0), max(m.y0 - p.y, p.y - m.y1, 0)

	return dx * dx + dy * dy < NL.LINE * NL.LINE
end

-- Pure: the parts of the ladders of the map that no nav ladder (as NS.ReadLadder) covers, so no bot uses them: over water, over a drop, or the whole of a ladder that leads to no floor (owner, 2026-12-29: a ladder cut in its
-- middle looks like a bug). As ladders with no join, unused = true, on the line of the nav ladder they go on from. An end that goes on less than NL.STOREY past its nav ladder leads to the same floor: it is not told
function NS.Unused(map, ladders)
	local NL = NavMeshNG.Require("NavLadder")
	local out = {}

	for k, m in ipairs(map) do
		local used, nav = {}, nil

		for _, l in ipairs(ladders) do
			if climbs(l, m) then used[#used + 1], nav = l, nav or l end
		end

		-- a brush in the place of an entity is the same ladder (the entities come first)
		for i = 1, m.entity and 0 or k - 1 do
			if map[i].entity and climbs(map[i], m) then used[#used + 1] = map[i] end
		end

		table.sort(used, function(a, b) return a.foot.z < b.foot.z end)

		local least = used[1] and NL.STOREY or NL.MIN_RISE
		local from = nav or m
		local shift = nav and at(nav, shared(nav, m)) - at(m, shared(nav, m)) or Vector(0, 0, 0)
		local z = m.foot.z

		local function rest(to)
			if to - z >= least then out[#out + 1] = {foot = at(m, z) + shift, head = at(m, to) + shift, normal = from.normal, width = from.width, joins = {}, unused = true} end
		end

		for _, l in ipairs(used) do
			rest(l.foot.z)
			z = max(z, l.head.z)
		end

		rest(m.head.z)
	end

	return out
end

-- Pure: the nav ladder l (as NS.ReadLadder), drawn from where the ladder of the map begins. A nav ladder always goes down to the floor it leads to; when the ladder of the map ends over that floor, the rest is a fall, and rungs on
-- a bare wall look like a way up (owner, 2026-12-30). The client draws the line, or the arrow, from there to the floor
function NS.Clip(map, l)
	local low

	for _, m in ipairs(map) do
		if climbs(l, m) then low = min(low or m.foot.z, m.foot.z) end
	end

	if low and low > l.foot.z then l.foot = at(l, low) end

	return l
end

local function has(list, v)
	for _, x in ipairs(list) do if x == v then return true end end

	return false
end

-- the areas one can go to from area i of the snapshot, as numbers
local function linksOf(snap, i)
	local out = {}

	for _, b in ipairs(snap.live[i]:GetAdjacentAreas()) do out[#out + 1] = snap.index[b:GetID()] end

	return out
end

-- the links as flat arrays; one[k]: nobody comes back by it
local function flatten(snap)
	local L, k = {n = 0, i = {}, j = {}, one = {}}, 0

	for i = 1, snap.n do
		for _, j in ipairs(snap.out[i]) do
			k = k + 1
			L.i[k], L.j[k], L.one[k] = i, j, not has(snap.out[j], i)
		end
	end

	L.n = k

	return L
end

-- + live[i] = the area, index[its ID] = i, out[i] = the numbers of the areas it leads to, nav[k] = the ladder of ladders[k], known[its ID] = k, map = the ladders of the map, unused = what else they have (NS.Unused)
function NS.Snapshot()
	local live = navmesh.GetAllNavAreas()
	local n = #live
	local snap = NS.NewSnapshot(n)
	local index = {}
	snap.marks, snap.ladders, snap.live, snap.index, snap.out, snap.nav, snap.known = {}, {}, live, index, {}, {}, {}

	for i = 1, n do
		local a = live[i]
		index[a:GetID()] = i
		NS.ReadArea(snap, a, i)
		snap.marks[i] = Sel.MarksOf(a)

		for _, l in ipairs(a:GetLadders()) do
			if not snap.known[l:GetID()] then
				local k = #snap.nav + 1
				snap.known[l:GetID()], snap.nav[k], snap.ladders[k] = k, l, NS.ReadLadder(l)
			end
		end
	end

	for i = 1, n do snap.out[i] = linksOf(snap, i) end

	snap.links = flatten(snap)
	snap.map = NS.MapLadders()
	snap.unused = NS.Unused(snap.map, snap.ladders)
	for _, l in ipairs(snap.ladders) do NS.Clip(snap.map, l) end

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
	net.WriteBool(l.unused == true)
	net.WriteUInt(#l.joins, 3)

	for _, j in ipairs(l.joins) do
		net.WriteBool(j.top)
		net.WriteBool(j.one)
		writePoint(j.to)
	end
end

NS.WriteArea = writeArea -- shared with the shockwave (sv_navwave.lua): one area, the same bits

-- a snapshot to one player, by the timer `name` (NS.Paced); start() begins each message
function NS.Stream(ply, name, snap, sending, start)
	local ladders = table.Add(table.Add({}, snap.ladders), snap.unused) -- a nav ladder that changes meanwhile is sent again after the end
	local plan, cut = NS.Plan(snap.n, snap.links.n, #ladders)

	if cut then
		print("[navmeshng] navshow: the mesh has " .. snap.n .. " areas, only the first " .. NS.MAX_AREAS .. " are sent")
	end

	NS.Paced(ply, name, #plan, sending, function(step)
		local b = plan[step]
		start()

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
				net.WriteUInt(snap.marks[i], Sel.MARK_BITS)
			end
		elseif b.kind == NS.K_LADDERS then
			net.WriteUInt(b.kind, 3)
			net.WriteUInt(b.to - b.from + 1, 7)

			for i = b.from, b.to do writeLadder(ladders[i]) end
		elseif b.kind == NS.K_LINKS then
			net.WriteUInt(b.kind, 3)
			-- links to an area past the cut are written as a link to itself: harmless, and the count stays what the plan says
			net.WriteUInt(b.to - b.from + 1, 11)

			for k = b.from, b.to do
				local i, j = snap.links.i[k], snap.links.j[k]

				if i > NS.MAX_AREAS or j > NS.MAX_AREAS then j = i end

				net.WriteUInt(math.min(i, NS.MAX_AREAS), Sel.ID_BITS)
				net.WriteUInt(math.min(j, NS.MAX_AREAS), Sel.ID_BITS)
				net.WriteBool(snap.links.one[k])
			end
		else
			net.WriteUInt(b.kind, 3)
		end

		net.Send(ply)
	end)
end

-- Sends the live mesh to one player, one batch every NS.INTERVAL seconds. Returns true when a send started, false and a reason otherwise.
function NS.Send(ply)
	if not IsValid(ply) then return false, "no player" end

	if not allowed(ply) then return false, "sv_cheats is off and the player is not an admin" end

	local name = timerName(ply)

	timer.Remove(name) -- a new request restarts the send (the mesh may have changed)
	sending[name] = nil

	-- one snapshot for all who draw it: kept up to date by NS.Watch
	NS.holders[ply] = nil
	if next(NS.holders) == nil then NS.mesh = nil end

	local snap = NS.mesh or NS.Snapshot()
	NS.mesh = snap
	snap.links = flatten(snap)
	NS.StartWatch()

	NS.holders[ply] = {list = {}, set = {}, since = CurTime()} -- what changed since and is still to be sent to them

	NS.Stream(ply, name, snap, sending, function() net.Start("navmeshng_navshow") end)

	return true
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------
-- What changes in the mesh that was sent

-- to everybody who has the mesh: area number i (-k: ladder number k) is no longer as it was sent
local function queue(i)
	for _, q in pairs(NS.holders) do
		if not q.set[i] then q.set[i], q.list[#q.list + 1] = true, i end
	end
end

local function sameList(p, q)
	if #p ~= #q then return false end

	for k = 1, #p do if p[k] ~= q[k] then return false end end

	return true
end

local function lookAtLadder(k)
	local snap = NS.mesh
	local was, now = snap.ladders[k], NS.Clip(snap.map, NS.ReadLadder(snap.nav[k]))
	local same = was ~= nil and was.foot == now.foot and was.head == now.head and #was.joins == #now.joins

	for i, j in ipairs(same and now.joins or {}) do same = same and was.joins[i].to == j.to and was.joins[i].one == j.one end

	if not same then
		snap.ladders[k] = now
		queue(-k)
	end
end

local now = NS.NewSnapshot(1)

-- area number i as it is now against what was sent; false: it is gone
local function lookAt(i)
	local snap = NS.mesh
	local a = snap.live[i]

	if not a:IsValid() then return false end

	NS.ReadArea(now, a, 1)
	local marks, same = Sel.MarksOf(a), true

	for _, key in ipairs(CORNERS) do
		if snap[key][i] ~= now[key][1] then snap[key][i], same = now[key][1], false end
	end

	if snap.marks[i] ~= marks then snap.marks[i], same = marks, false end

	local was, out = snap.out[i], linksOf(snap, i)

	if not sameList(was, out) then
		snap.out[i], same = out, false

		-- the links that come from the other side are one-way now, or no longer
		for _, list in ipairs({was, out}) do
			for _, j in ipairs(list) do
				if has(was, j) ~= has(out, j) and has(snap.out[j], i) then queue(j) end
			end
		end
	end

	if not same then queue(i) end

	for _, l in ipairs(a:GetLadders()) do
		if not snap.known[l:GetID()] then
			local k = #snap.nav + 1
			snap.known[l:GetID()], snap.nav[k] = k, l
			lookAtLadder(k)
		end
	end

	return true
end

-- every ladder; false: one is gone
local function lookAtLadders()
	for k, l in ipairs(NS.mesh.nav) do
		if not l:IsValid() then return false end

		lookAtLadder(k)
	end

	return true
end

-- a batch of what changed for one player
local function sendChanges(ply, q)
	local snap, areas, ladders = NS.mesh, {}, {}

	while q.list[1] and #areas < NS.CHANGES_PER_MSG and #ladders < 10 do
		local i = table.remove(q.list)
		q.set[i] = nil
		if i < 0 then ladders[#ladders + 1] = -i elseif i <= NS.MAX_AREAS then areas[#areas + 1] = i end
	end

	if areas[1] then
		net.Start("navmeshng_navshow")
		net.WriteUInt(NS.K_CHANGE, 3)
		net.WriteUInt(#areas, 6)

		for _, i in ipairs(areas) do
			net.WriteUInt(i, Sel.ID_BITS)
			writeArea(snap, i)
			net.WriteUInt(snap.marks[i], Sel.MARK_BITS)
			local n = math.min(#snap.out[i], 1023)
			net.WriteUInt(n, 10)

			for k = 1, n do
				local j = snap.out[i][k]
				net.WriteUInt(j > NS.MAX_AREAS and i or j, Sel.ID_BITS)
				net.WriteBool(not has(snap.out[j], i))
			end
		end

		net.Send(ply)
	end

	for _, k in ipairs(ladders) do
		net.Start("navmeshng_navshow")
		net.WriteUInt(NS.K_LADDER, 3)
		net.WriteUInt(k, 16)
		writeLadder(snap.ladders[k])
		net.Send(ply)
	end
end

local WATCH = "navmeshng_navshow_watch"
local cursor = 0

-- these areas may have changed: looked at now, with the ladders
function NS.Touch(areas)
	if not NS.mesh or next(NS.holders) == nil then return end

	for _, a in ipairs(areas) do
		local i = a:IsValid() and NS.mesh.index[a:GetID()]
		if i then lookAt(i) end
	end

	lookAtLadders()
end

-- does this player still draw it: by the switch of the server, or by their own box (cl_navshow.lua; the engine tells the server a little later than the request)
local function draws(ply, q)
	return switchOn() or CurTime() - q.since < 5 or not ply.GetInfoNum or ply:GetInfoNum("navmeshng_view_mesh", 0) > 0
end

function NS.Watch()
	for ply, q in pairs(NS.holders) do
		if not IsValid(ply) or not draws(ply, q) then NS.holders[ply] = nil end
	end

	if next(NS.holders) == nil then
		timer.Remove(WATCH)
		NS.mesh = nil

		return
	end

	if not NS.mesh or NavMeshNG.MeshBusy() then return end -- the mesh to come says so itself (NavMeshNG_MeshReady)

	local snap, till, n = NS.mesh, SysTime() + NS.LOOK_SECONDS, 0

	while n < snap.n do
		if cursor >= snap.n then
			cursor = 0
			if navmesh.GetNavAreaCount() ~= snap.n or not lookAtLadders() then return NS.MeshChanged() end
		end

		cursor, n = cursor + 1, n + 1

		if not lookAt(cursor) then return NS.MeshChanged() end
		if n % 16 == 0 and SysTime() > till then break end
	end

	for ply, q in pairs(NS.holders) do
		if q.list[1] and not sending[timerName(ply)] then sendChanges(ply, q) end
	end
end

function NS.StartWatch()
	cursor = 0
	NavMeshNG.SafeTimer(WATCH, 0.1, 0, NS.Watch)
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
	NS.mesh = nil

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

local function mayAskOwn(ply)
	return ply:IsSuperAdmin() or ply:IsListenServerHost()
end

net.Receive("navmeshng_navshow_me", NavMeshNG.Fault.Entry("navshow own request", function(_, ply)
	if not IsValid(ply) or not mayAskOwn(ply) then return end
	if not NS.Sending(ply) then NS.Send(ply) end
	if NS.holders[ply] then NS.holders[ply].asked = CurTime() end
end))

-- does he draw it by his own box (the engine tells the server a little later than the request); anybody can tick it, it counts for those who may ask
local function drawsOwn(ply, q)
	if not mayAskOwn(ply) then return false end

	return q.asked ~= nil and CurTime() - q.asked < 5 or ply.GetInfoNum ~= nil and ply:GetInfoNum("navmeshng_view_mesh", 0) > 0
end

-- The switch going on: the server sends by itself to every human it may send to (the client's own change callback does not fire for the host of a listen server, where the convar is one object).
-- Returns how many sends started. 0 (off) sends nothing and stops the sends in progress, but those a super admin asked for himself.
function NS.OnSwitch(value)
	if (tonumber(value) or 0) <= 0 then
		local own = {}

		for ply, q in pairs(NS.holders) do
			if IsValid(ply) and drawsOwn(ply, q) then own[timerName(ply)] = true end
		end

		for name in pairs(sending) do
			if not own[name] then
				timer.Remove(name)
				sending[name] = nil
			end
		end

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

	NS.mesh = nil -- read again

	NS.OnSwitch(1)
end

concommand.Add("navmeshng_navshow_refresh", NavMeshNG.Fault.Entry("navshow refresh", function(ply) refresh(ply) end), nil, "send the live navmesh again to every player who has navmeshng_navshow on")
