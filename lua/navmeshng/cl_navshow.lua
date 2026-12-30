-- The navmesh viewer, client half (the server half is sv_navshow.lua; the choice of what to draw is sh_navshowsel.lua). No window, no text: with `sv_cheats 1` and `navmeshng_navshow 1` (or the box of the Q menu) the live
-- navmesh is drawn in the world around the player: an area is its outline (four lines at its real corner heights, a few units above the floor) in green and a faint fill, (other colours: Sel.MARKS), a ladder of the mesh is drawn in white with a line to each floor it leads to, the part of a ladder of the map no bot can use in grey, a link is a yellow line
-- from the border of an area toward the facing edge of its neighbour (two areas that touch get a small tick on their shared edge), a link one can take one way only is an ARROW. The navmesh exists only on the server, so the areas arrive in the net message "navmeshng_navshow" (asked for when the switch goes on, paced by the server).
-- The map is cut into blocks (sh_navshowsel.lua). A block is written once into the graphics card, a few of them a frame, and kept while it is near; a frame then only draws the blocks near the player, and they are
-- chosen again only when the player has moved: standing still costs nothing but the drawing. The draw hook exists only while the switch is on AND a mesh has arrived: nothing is hooked by default.
-- Three meshes can be here at once: the live one, and the two copies of the tool "Compare navmeshes" (cl_navcompare.lua), "before" and "after". Each has its own data and its own blocks (V.In); one is drawn (V.Compare).

NavMeshNG = NavMeshNG or {}

local V = {}
NavMeshNG.NavShowView = V

local Sel = NavMeshNG.NavShowSel
local HOOK = "navmeshng_navshow"
local K_CLEAR, K_BEGIN, K_AREAS, K_LINKS, K_END, K_LADDERS, K_CHANGE, K_LADDER = 0, 1, 2, 3, 4, 5, 6, 7

-- the fill of an area: its colour (sh_navshowsel.lua), faint
local fills = {}

local function fillOf(marks)
	local c = Sel.ColorOf(marks)
	fills[c] = fills[c] or Color(c.r, c.g, c.b, c == Sel.GREEN and 38 or 60)

	return fills[c]
end

local WHITE, GREY = Sel.WHITE, Sel.GREY -- the ladders, as the drawing of the rooms has them, and what no bot can use of them
local YELLOW = Color(255, 215, 60)
local LINK_LIFT = 0.5 -- the line of a link lies half a unit over the plane of the areas: clear of the faint fill, and not floating

local MOVED = 64 -- u: the blocks are chosen again when the player is this far from where they were
local ROWS = 500 -- areas and links put in their blocks at a time, until BUDGET is spent
local BUDGET = 0.002 -- s a frame: to put what arrives in its blocks, and as much to write the blocks, at least one
local AGAIN = 1 -- s: a block that still receives areas or links is not written again sooner

V.S = nil -- the areas: n, x0, y0, x1, y1, zNW, zNE, zSE, zSW, cx, cy, cz (flat arrays)
V.L = nil -- the links: Sel.NewLinks
V.D = nil -- the ladders: {foot, head, normal, width, joins = {{top, to, one, head}...}, quads, x0..z1 (its box), meshes}
V.U = nil -- the parts of the ladders of the map no bot can use, the same with unused = true and no join
V.info = nil -- the begin message: counts, and whether the mesh was cut
V.whole = false -- the end message has come
V.drawn = {areas = 0, links = 0, cut = false}

local hooked = false
local blocks, near, from, cfg, cfgAt = nil, nil, Vector(1e9, 1e9, 1e9), nil, -1
local nearLadders, laddersSeen = {}, 0
local heard = -1 -- when the last message came
local seen, seenAt = nil, -1 -- V.Seen

-- the meshes of a block, given back to the graphics card
local function free(b)
	for _, m in ipairs(b.meshes or {}) do
		if m:IsValid() then m:Destroy() end
	end

	b.meshes, b.rows = nil, nil
end

local function freeAll()
	for _, b in ipairs(blocks and blocks.list or {}) do free(b) end
	for _, l in ipairs(V.D or {}) do free(l) end
	for _, l in ipairs(V.U or {}) do free(l) end

	blocks, near, nearLadders, laddersSeen = nil, nil, {}, 0
end

local function resetData()
	freeAll()
	V.S = {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}, marks = {}}
	V.L = Sel.NewLinks()
	V.D, V.U = {}, {}
	V.info, V.whole = nil, false
end

resetData()

-- fn(...) with the data of that mesh ("live", "before", "after") in the place of the live one's
local slots, slot = {}, "live"
local FAR = Vector(1e9, 1e9, 1e9)

local function take(name)
	if name == slot then return end

	slots[slot] = {S = V.S, L = V.L, D = V.D, U = V.U, info = V.info, whole = V.whole, blocks = blocks, near = near, from = from, nearLadders = nearLadders, laddersSeen = laddersSeen, heard = heard, seen = seen, seenAt = seenAt}
	slot = name
	local k = slots[name]

	if k then
		V.S, V.L, V.D, V.U, V.info, V.whole = k.S, k.L, k.D, k.U, k.info, k.whole
		blocks, near, from, nearLadders, laddersSeen, heard, seen, seenAt = k.blocks, k.near, k.from, k.nearLadders, k.laddersSeen, k.heard, k.seen, k.seenAt
	else
		V.D, V.U = {}, {}
		blocks, near, from, nearLadders, laddersSeen, heard, seen, seenAt = nil, nil, FAR, {}, 0, -1, nil, -1
		resetData()
	end
end

function V.In(name, fn, ...)
	local was = slot
	take(name)
	local ok, a, b = pcall(fn, ...)
	take(was)

	if not ok then error(a, 0) end

	return a, b
end

-- MY view, the box of the Q menu (cl_navmenu.lua): a switch and settings of this client only, not saved for the switch. The server's switch works as before.
local mine = CreateClientConVar("navmeshng_view_mesh", "0", false, true, "1 = draw the live navmesh around you (super admins; the Q menu, Utilities, NavMeshNG)")
CreateClientConVar("navmeshng_view_radius", "2500", true, false, "my navmesh view: how far around me, in units", 500, 20000)
CreateClientConVar("navmeshng_view_max_draw", "1500", true, false, "my navmesh view: most areas drawn at once, the nearest first", 50, 20000)
CreateClientConVar("navmeshng_view_lift", "4", true, false, "my navmesh view: how many units above the floor the drawing floats", 0, 30)

-- the settings: read four times a second, clamped. Mine while my box is ticked, else the server's (replicated convars)
local function num(name, default)
	local c = GetConVar(name)

	return c and c:GetInt() or default
end

function V.Cfg()
	local from = (mine:GetBool() or V.compare) and "navmeshng_view_" or "navmeshng_navshow_"

	return {
		radius = math.Clamp(num(from .. "radius", 2500), 500, 20000),
		maxDraw = math.Clamp(num(from .. "max_draw", 1500), 50, 20000),
		lift = math.Clamp(num(from .. "lift", 4), 0, 30),
		fast = num("navmeshng_navshow_fast", 1) ~= 0
	}
end

function V.On()
	return mine:GetBool() or num("navmeshng_navshow", 0) > 0
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------
-- Drawing

local p1, p2, p3, p4 = Vector(), Vector(), Vector(), Vector()
local a, b2 = Vector(), Vector() -- the two ends of a link

local function setP(v, x, y, z)
	v.x, v.y, v.z = x, y, z
end

local function corners(S, i, lift)
	setP(p1, S.x0[i], S.y0[i], S.zNW[i] + lift)
	setP(p2, S.x1[i], S.y0[i], S.zNE[i] + lift)
	setP(p3, S.x1[i], S.y1[i], S.zSE[i] + lift)
	setP(p4, S.x0[i], S.y1[i], S.zSW[i] + lift)
end

local function linkEnds(S, L, k, lift)
	local ax, ay, az, bx, by, bz = (L.one[k] and Sel.Arrow or Sel.LinkEnds)(S, L.i[k], L.j[k], lift + LINK_LIFT)
	setP(a, ax, ay, az)
	setP(b2, bx, by, bz)
end

-- One mesh of the graphics card for each block and kind (navmeshng_navshow_fast 1), written once: thousands of render.DrawLine calls a frame become one Draw. The height of the drawing is in the matrix of the
-- frame, not in the meshes. Anything that goes wrong in the mesh code falls back to the immediate drawing for good (printed once).
local VC = CreateMaterial("navmeshng_navshow_vc", "UnlitGeneric", {["$basetexture"] = "color/white", ["$vertexcolor"] = 1, ["$vertexalpha"] = 1, ["$translucent"] = 1, ["$nocull"] = 1})
local MAXV = 24000 -- vertices of one IMesh (the engine's own limit is 32767)
V.fastFailed = false

local function vertex(v, c)
	mesh.Position(v)
	mesh.Color(c.r, c.g, c.b, c.a)
	mesh.AdvanceVertex()
end

-- `count` primitives of `per` vertices in as many meshes as it takes: put(k) writes number k. An IMesh keeps the size of its FIRST build (more vertices later make the engine fail to lock its buffer, which froze the
-- game): a block that changes gets new ones
local function writeMeshes(b, kind, per, count, put)
	local most = math.floor(MAXV / per)

	for first = 1, count, most do
		local last = math.min(first + most - 1, count)
		local m = Mesh()
		b.meshes[#b.meshes + 1] = m
		mesh.Begin(m, kind, last - first + 1)

		for k = first, last do put(k) end

		mesh.End()
	end
end

local function writeBlock(b)
	local S, L = V.S, V.L
	free(b)
	b.meshes, b.rows, b.writtenAt, b.stale = {}, #b.areas + #b.links, RealTime(), false

	writeMeshes(b, MATERIAL_QUADS, 4, #b.areas, function(k)
		local c = fillOf(S.marks[b.areas[k]])
		corners(S, b.areas[k], 0)
		vertex(p1, c) vertex(p2, c) vertex(p3, c) vertex(p4, c)
	end)

	b.fills = #b.meshes

	writeMeshes(b, MATERIAL_LINES, 2, #b.areas * 4, function(k)
		local side, i = k % 4, b.areas[math.ceil(k / 4)]
		if side == 1 then corners(S, i, 0) end
		vertex(side == 1 and p1 or side == 2 and p2 or side == 3 and p3 or p4, Sel.ColorOf(S.marks[i]))
		vertex(side == 1 and p2 or side == 2 and p3 or side == 3 and p4 or p1, Sel.ColorOf(S.marks[i]))
	end)

	local hatch = {}

	for _, i in ipairs(b.areas) do
		for _, h in ipairs(Sel.Hatch(S, i)) do hatch[#hatch + 1] = h end
	end

	writeMeshes(b, MATERIAL_LINES, 2, #hatch, function(k)
		local h = hatch[k]
		setP(a, h[1], h[2], h[3])
		setP(b2, h[4], h[5], h[6])
		vertex(a, h[7]) vertex(b2, h[7])
	end)

	local links, heads = {}, {}

	for _, l in ipairs(b.links) do
		if L.i[l] ~= L.j[l] then
			links[#links + 1] = l

			if L.one[l] then
				linkEnds(S, L, l, 0)
				table.Add(heads, Sel.ArrowHead(a, b2))
			end
		end
	end

	writeMeshes(b, MATERIAL_LINES, 2, #links, function(k)
		linkEnds(S, L, links[k], 0)
		vertex(a, YELLOW) vertex(b2, YELLOW)
	end)

	writeMeshes(b, MATERIAL_QUADS, 4, #heads, function(k)
		for _, p in ipairs(heads[k]) do vertex(p, YELLOW) end
	end)
end

-- a ladder is written like a block: its rails and rungs, then the lines to the floors it leads to
local function writeLadder(l)
	l.meshes = {}
	local c = l.unused and GREY or WHITE

	writeMeshes(l, MATERIAL_QUADS, 4, #l.quads, function(k)
		for _, p in ipairs(l.quads[k]) do vertex(p, c) end
	end)

	l.fills = #l.meshes

	writeMeshes(l, MATERIAL_LINES, 2, #l.joins, function(k)
		local j = l.joins[k]
		vertex(j.top and l.head or l.foot, WHITE) vertex(j.to, WHITE)
	end)

	for _, j in ipairs(l.joins) do
		writeMeshes(l, MATERIAL_QUADS, 4, #j.head, function(k)
			for _, p in ipairs(j.head[k]) do vertex(p, WHITE) end
		end)
	end
end

-- the near blocks that are not written yet, or that got more since, the nearest first
local function writeSome()
	local t0, now = SysTime(), RealTime()

	for _, l in ipairs(nearLadders) do
		if not l.meshes then
			writeLadder(l)

			if SysTime() - t0 > BUDGET then return end
		end
	end

	for k = 1, near.n do
		local b = near[k]

		if not b.rows or b.stale or b.rows ~= #b.areas + #b.links and now - b.writtenAt > AGAIN then
			writeBlock(b)

			if SysTime() - t0 > BUDGET then return end
		end
	end
end

-- is the whole block behind the camera? (the corner of its box that is furthest ahead)
local function behind(b, eye, f)
	return ((f.x > 0 and b.x1 or b.x0) - eye.x) * f.x + ((f.y > 0 and b.y1 or b.y0) - eye.y) * f.y + ((f.z > 0 and b.z1 or b.z0) - eye.z) * f.z < 0
end

local lifted = Matrix()

local function drawBlocks()
	writeSome()

	local eye, ahead = EyePos(), EyeVector()
	lifted:SetTranslation(Vector(0, 0, cfg.lift))
	render.SetMaterial(VC)
	cam.PushModelMatrix(lifted)

	-- every fill first, then every line
	for pass = 1, 2 do
		for k = 1, near.n do
			local b = near[k]

			if b.meshes and not behind(b, eye, ahead) then
				for q = pass == 1 and 1 or b.fills + 1, pass == 1 and b.fills or #b.meshes do b.meshes[q]:Draw() end
			end
		end

		for _, l in ipairs(nearLadders) do
			if l.meshes and not behind(l, eye, ahead) then
				for q = pass == 1 and 1 or l.fills + 1, pass == 1 and l.fills or #l.meshes do l.meshes[q]:Draw() end
			end
		end
	end

	cam.PopModelMatrix()
end

local function drawImmediate()
	local S, L, lift = V.S, V.L, cfg.lift

	render.SetColorMaterial()
	render.CullMode(MATERIAL_CULLMODE_NONE)

	for k = 1, near.n do
		for _, i in ipairs(near[k].areas) do
			corners(S, i, lift)
			render.DrawQuad(p1, p2, p3, p4, fillOf(S.marks[i]))
		end
	end

	local up = Vector(0, 0, lift)

	for _, l in ipairs(nearLadders) do
		for _, q in ipairs(l.quads) do render.DrawQuad(q[1] + up, q[2] + up, q[3] + up, q[4] + up, l.unused and GREY or WHITE) end

		for _, j in ipairs(l.joins) do
			render.DrawLine((j.top and l.head or l.foot) + up, j.to + up, WHITE, false)
			for _, q in ipairs(j.head) do render.DrawQuad(q[1] + up, q[2] + up, q[3] + up, q[4] + up, WHITE) end
		end
	end

	render.CullMode(MATERIAL_CULLMODE_CCW)

	for k = 1, near.n do
		for _, i in ipairs(near[k].areas) do
			local c = Sel.ColorOf(S.marks[i])
			corners(S, i, lift)
			render.DrawLine(p1, p2, c, false)
			render.DrawLine(p2, p3, c, false)
			render.DrawLine(p3, p4, c, false)
			render.DrawLine(p4, p1, c, false)

			for _, h in ipairs(Sel.Hatch(S, i)) do
				setP(a, h[1], h[2], h[3] + lift)
				setP(b2, h[4], h[5], h[6] + lift)
				render.DrawLine(a, b2, h[7], false)
			end
		end

		for _, l in ipairs(near[k].links) do
			if L.i[l] ~= L.j[l] then
				linkEnds(S, L, l, lift)
				render.DrawLine(a, b2, YELLOW, false)

				for _, q in ipairs(L.one[l] and Sel.ArrowHead(a, b2) or {}) do render.DrawQuad(q[1], q[2], q[3], q[4], YELLOW) end
			end
		end
	end
end

-- which blocks are drawn: chosen again only when the player has moved, a setting has changed or more of the mesh has arrived
local function choose(eye)
	local now = RealTime()
	if not cfg or now - cfgAt > 0.25 or now < cfgAt then cfg, cfgAt = V.Cfg(), now end

	local changed = near ~= nil and (near.radius ~= cfg.radius or near.maxDraw ~= cfg.maxDraw)

	local size = Sel.SizeFor(cfg.radius)

	if not blocks or blocks.size ~= size then
		freeAll()
		blocks = Sel.Blocks(size)
	end

	if blocks.nA < V.S.n or blocks.nL < V.L.n then
		local t0 = SysTime()

		while Sel.Grow(blocks, V.S, V.L, ROWS) do
			changed = true
			if SysTime() - t0 > BUDGET then break end
		end
	end

	if near and not changed and laddersSeen == #V.D + #V.U and eye:DistToSqr(from) <= MOVED * MOVED then return end

	near, from = Sel.Near(blocks, eye, cfg), Vector(eye.x, eye.y, eye.z)
	near.radius, near.maxDraw = cfg.radius, cfg.maxDraw
	V.drawn.areas, V.drawn.links, V.drawn.cut = near.areas, near.links, near.cut

	nearLadders, laddersSeen = {}, #V.D + #V.U

	for _, list in ipairs({V.D, V.U}) do
		for _, l in ipairs(list) do
			if Sel.Dist2(l, eye.x, eye.y, eye.z) <= cfg.radius * cfg.radius then nearLadders[#nearLadders + 1] = l elseif l.meshes then free(l) end
		end
	end

	-- the memory of what is far behind; one more block of distance, so that a step back and forth writes nothing again
	local far = (cfg.radius + size) ^ 2

	for _, b in ipairs(blocks.list) do
		if b.meshes and b.d2 > far then free(b) end
	end
end

local function drawOne()
	choose(LocalPlayer():GetPos())

	if cfg.fast and not V.fastFailed then
		local ok, err = pcall(drawBlocks)

		if ok then return end

		pcall(mesh.End)
		pcall(cam.PopModelMatrix)
		freeAll()
		V.fastFailed = true
		print("[navmeshng] navshow: the meshes failed, drawing line by line: " .. tostring(err))

		return
	end

	drawImmediate()
end

-- the copy that is not drawn is written too: the other button shows it at once
local function prepare()
	if not V.info or V.fastFailed or not cfg.fast then return end

	choose(LocalPlayer():GetPos())
	writeSome()
end

local function onDraw(_, skybox)
	if skybox then return end

	if not V.compare and not V.On() then
		-- the switch went off (the change callback below does not fire for the host of a listen server): let go of the mesh and of this hook
		V.LetGo()

		return
	end

	if not IsValid(LocalPlayer()) then return end

	V.In(V.compare or "live", drawOne)
	if V.compare then V.In(V.compare == "before" and "after" or "before", prepare) end
end

-- the hook exists only while the switch is on and a mesh has arrived
local function refreshHook()
	local want = V.compare ~= nil or V.On() and V.info ~= nil

	if want and not hooked then
		NavMeshNG.Fault.Hook("PostDrawTranslucentRenderables", HOOK, onDraw)
		hooked = true
	elseif not want and hooked then
		hook.Remove("PostDrawTranslucentRenderables", HOOK)
		hooked = false
		freeAll()
	end
end

V.RefreshHook = refreshHook

-- which of the two copies is drawn, in the place of the live mesh; nil: none, and the graphics card gets back what they took
function V.Compare(which)
	V.compare = which

	if not which then
		for _, name in ipairs({"before", "after"}) do V.In(name, freeAll) end
	end

	refreshHook()
end

function V.Forget(name)
	V.In(name, resetData)
end

-- What there is to explain in the mesh that is drawn, for the legend (cl_navmenu.lua): {marks = the marks of all its areas together, plain = an area has none, ladder, unused = a part of one no bot can use, link, one = a link one way only}, or nil when there is no
-- whole mesh. Looked at again once a second at most, while somebody asks: the mesh changes
function V.Seen()
	if not V.whole then seen = nil return nil end
	if seen and RealTime() - seenAt < 1 then return seen end

	local S, L = V.S, V.L
	seen, seenAt = {marks = 0, plain = false, ladder = #V.D > 0, unused = #V.U > 0, link = false, one = false}, RealTime()

	for i = 1, S.n do
		local m = S.marks[i]
		if m == 0 then seen.plain = true else seen.marks = bit.bor(seen.marks, m) end
	end

	for k = 1, L.n do
		if L.i[k] ~= L.j[k] then
			if L.one[k] then seen.one = true else seen.link = true end
			if seen.one and seen.link then break end
		end
	end

	return seen
end

-- Is the mesh still arriving? The server ignores a request during a send, so a drawing turned off and on again meanwhile keeps what it has and waits for the rest.
local function arriving()
	return V.info ~= nil and not V.whole and RealTime() - heard < 2
end

-- the drawing is off
function V.LetGo()
	if not arriving() then resetData() end

	refreshHook()
end

function V.Hooked()
	return hooked
end

local function readPoint()
	local x, y = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))

	return Vector(x, y, Sel.Unq(net.ReadInt(Sel.COORD_BITS)))
end

local function readLadder()
	local l = {foot = readPoint(), head = readPoint(), joins = {}}
	local nx = net.ReadInt(8) / 127
	l.normal = Vector(nx, net.ReadInt(8) / 127, 0):GetNormalized()
	l.width = net.ReadUInt(8)
	l.unused = net.ReadBool()

	for i = 1, net.ReadUInt(3) do
		local top = net.ReadBool()
		local one = net.ReadBool()
		local to = readPoint()
		l.joins[i] = {top = top, one = one, to = to, head = one and Sel.ArrowHead(top and l.head or l.foot, to) or {}}
	end

	l.quads = NavMeshNG.RoomMap.LadderQuads(l)
	local lo, hi = Vector(l.foot), Vector(l.foot)

	for _, p in ipairs({l.head, l.joins[1] and l.joins[1].to, l.joins[2] and l.joins[2].to}) do
		for _, k in ipairs({"x", "y", "z"}) do lo[k], hi[k] = math.min(lo[k], p[k]), math.max(hi[k], p[k]) end
	end

	l.x0, l.y0, l.z0, l.x1, l.y1, l.z1 = lo.x - 16, lo.y - 16, lo.z, hi.x + 16, hi.y + 16, hi.z

	return l
end

local function readMarks(S, n) S.marks[n] = net.ReadUInt(Sel.MARK_BITS) end

-- some areas are not what they were: where they are, their colour, their links
local function readChanges()
	for _ = 1, net.ReadUInt(6) do
		local i, list = net.ReadUInt(Sel.ID_BITS), {}
		Sel.ReadArea(V.S, i)
		readMarks(V.S, i)

		for q = 1, net.ReadUInt(10) do
			local j = net.ReadUInt(Sel.ID_BITS)
			list[q] = {j, net.ReadBool()}
		end

		Sel.SetLinks(V.L, i, list)
		local b = blocks and blocks.of[i]
		if b then b.stale = true end
	end
end

local function ask()
	net.Start("navmeshng_navshow")
	net.SendToServer()
end

function V.AskMine()
	if pcall(net.Start, "navmeshng_navshow_me") then net.SendToServer() end
end

-- the message under way, for the mesh whose data is in place (V.In)
local function receive()
	local kind = net.ReadUInt(3)
	heard = RealTime()

	if kind == K_CLEAR then
		-- another mesh is ready
		resetData()

		if mine:GetBool() then V.AskMine() elseif V.On() then ask() end
	elseif kind == K_BEGIN then
		resetData()
		V.info = {areas = net.ReadUInt(32), links = net.ReadUInt(32), cut = net.ReadBool()}

		if V.info.cut then
			print("[navmeshng] navshow: the mesh is cut at " .. V.info.areas .. " areas, the drawing is INCOMPLETE")
		end
	elseif kind == K_AREAS then
		local S = V.S

		for _ = 1, net.ReadUInt(10) do
			readMarks(S, Sel.ReadArea(S))
		end
	elseif kind == K_LADDERS then
		for _ = 1, net.ReadUInt(7) do
			local l = readLadder()
			local list = l.unused and V.U or V.D -- apart: a change names a nav ladder by its number
			list[#list + 1] = l
		end
	elseif kind == K_LINKS then
		local L = V.L

		for _ = 1, net.ReadUInt(11) do
			local i, j = net.ReadUInt(Sel.ID_BITS), net.ReadUInt(Sel.ID_BITS)
			Sel.AddLink(L, i, j, net.ReadBool())
		end
	elseif kind == K_CHANGE or kind == K_LADDER then
		if not V.whole then
			return refreshHook() -- the drawing was turned off
		elseif kind == K_CHANGE then
			readChanges()
		else
			local k = net.ReadUInt(16)
			if V.D[k] then free(V.D[k]) end

			V.D[k], laddersSeen = readLadder(), -1
		end
	elseif kind == K_END then
		V.whole = V.info ~= nil

		if slot ~= "live" then
			return
		elseif not V.On() then
			resetData()
		elseif not V.whole then
			-- the beginning was lost: once more, from the start
			resetData()
			if mine:GetBool() then V.AskMine() else ask() end
		end
	end

	if slot == "live" then refreshHook() end
end

V.Receive = receive

net.Receive("navmeshng_navshow", receive)

-- the switch: replicated, so the client sees it change; on, it asks the server for the mesh; off, it lets go of the mesh and the hook
cvars.AddChangeCallback("navmeshng_navshow", function(_, _, new)
	if (tonumber(new) or 0) > 0 then
		if arriving() then refreshHook() else ask() end
	elseif not mine:GetBool() then
		V.LetGo()
	end
end, "navmeshng_navshow")

cvars.AddChangeCallback("navmeshng_view_mesh", function(_, _, new)
	if (tonumber(new) or 0) > 0 then
		if arriving() then refreshHook() else V.AskMine() end
	elseif not V.On() then
		V.LetGo()
	end
end, "navmeshng_view_mesh")

-- a player who joins with the switch already on
hook.Add("InitPostEntity", "navmeshng_navshow", function()
	timer.Simple(2, function()
		if V.On() then ask() end
	end)
end)
