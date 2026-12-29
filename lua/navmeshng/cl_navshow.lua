-- The navmesh viewer, client half (the server half is sv_navshow.lua; the choice of what to draw is sh_navshowsel.lua). No window, no text: with `sv_cheats 1` and `navmeshng_navshow 1` (or the box of the Q menu) the live
-- navmesh is drawn in the world around the player: an area is its outline (four lines at its real corner heights, a few units above the floor) in green and a faint fill, a link is a yellow line
-- from the border of an area toward the facing edge of its neighbour (a two-way link is one full line, a one-way link one part pointing the way; two areas that touch get a small tick on their
-- shared edge). The navmesh exists only on the server, so the areas arrive in the net message "navmeshng_navshow" (asked for when the switch goes on, paced by the server).
-- The map is cut into blocks (sh_navshowsel.lua). A block is written once into the graphics card, a few of them a frame, and kept while it is near; a frame then only draws the blocks near the player, and they are
-- chosen again only when the player has moved: standing still costs nothing but the drawing. The draw hook exists only while the switch is on AND a mesh has arrived: nothing is hooked by default.
-- Ported from the 3D view of the old comparison window (one mesh: no before / after, no delta, no legend).

NavMeshNG = NavMeshNG or {}

local V = {}
NavMeshNG.NavShowView = V

local Sel = NavMeshNG.NavShowSel
local HOOK = "navmeshng_navshow"
local K_CLEAR, K_BEGIN, K_AREAS, K_LINKS, K_END = 0, 1, 2, 3, 4

local GREEN = Color(60, 230, 90)
local FILL = Color(60, 230, 90, 38)
local YELLOW = Color(255, 215, 60)
local LINK_LIFT = 0.5 -- the line of a link lies half a unit over the plane of the areas: clear of the faint fill, and not floating

local MOVED = 64 -- u: the blocks are chosen again when the player is this far from where they were
local ROWS = 500 -- areas and links put in their blocks at a time, until BUDGET is spent
local BUDGET = 0.002 -- s a frame: to put what arrives in its blocks, and as much to write the blocks, at least one
local AGAIN = 1 -- s: a block that still receives areas or links is not written again sooner

V.S = nil -- the areas: n, x0, y0, x1, y1, zNW, zNE, zSE, zSW, cx, cy, cz (flat arrays)
V.L = nil -- the links: n, i, j
V.info = nil -- the begin message: counts, and whether the mesh was cut
V.whole = false -- the end message has come
V.drawn = {areas = 0, links = 0, cut = false}

local hooked = false
local blocks, near, from, cfg, cfgAt = nil, nil, Vector(1e9, 1e9, 1e9), nil, -1

-- the meshes of a block, given back to the graphics card
local function free(b)
	for _, m in ipairs(b.meshes or {}) do
		if m:IsValid() then m:Destroy() end
	end

	b.meshes, b.rows = nil, nil
end

local function freeAll()
	for _, b in ipairs(blocks and blocks.list or {}) do free(b) end

	blocks, near = nil, nil
end

local function resetData()
	freeAll()
	V.S = {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}}
	V.L = {n = 0, i = {}, j = {}}
	V.info, V.whole = nil, false
end

resetData()

-- MY view, the box of the Q menu (cl_navmenu.lua): a switch and settings of this client only, not saved for the switch. The server's switch works as before.
local mine = CreateClientConVar("navmeshng_view_mesh", "0", false, false, "1 = draw the live navmesh around you (super admins; the Q menu, Utilities, NavMeshNG)")
CreateClientConVar("navmeshng_view_radius", "2500", true, false, "my navmesh view: how far around me, in units", 500, 20000)
CreateClientConVar("navmeshng_view_max_draw", "1500", true, false, "my navmesh view: most areas drawn at once, the nearest first", 50, 20000)
CreateClientConVar("navmeshng_view_lift", "4", true, false, "my navmesh view: how many units above the floor the drawing floats", 0, 30)

-- the settings: read four times a second, clamped. Mine while my box is ticked, else the server's (replicated convars)
local function num(name, default)
	local c = GetConVar(name)

	return c and c:GetInt() or default
end

function V.Cfg()
	local from = mine:GetBool() and "navmeshng_view_" or "navmeshng_navshow_"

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

local function linkEnds(S, i, j, lift)
	local ax, ay, az, bx, by, bz = Sel.LinkEnds(S, i, j, lift + LINK_LIFT)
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
	b.meshes, b.rows, b.writtenAt = {}, #b.areas + #b.links, RealTime()

	writeMeshes(b, MATERIAL_QUADS, 4, #b.areas, function(k)
		corners(S, b.areas[k], 0)
		vertex(p1, FILL) vertex(p2, FILL) vertex(p3, FILL) vertex(p4, FILL)
	end)

	b.fills = #b.meshes

	writeMeshes(b, MATERIAL_LINES, 2, #b.areas * 4, function(k)
		local side = k % 4
		if side == 1 then corners(S, b.areas[(k + 3) / 4], 0) end
		vertex(side == 1 and p1 or side == 2 and p2 or side == 3 and p3 or p4, GREEN)
		vertex(side == 1 and p2 or side == 2 and p3 or side == 3 and p4 or p1, GREEN)
	end)

	writeMeshes(b, MATERIAL_LINES, 2, #b.links, function(k)
		local l = b.links[k]
		linkEnds(S, L.i[l], L.j[l], 0)
		vertex(a, YELLOW) vertex(b2, YELLOW)
	end)
end

-- the near blocks that are not written yet, or that got more since, the nearest first
local function writeSome()
	local t0, now = SysTime(), RealTime()

	for k = 1, near.n do
		local b = near[k]

		if not b.rows or b.rows ~= #b.areas + #b.links and now - b.writtenAt > AGAIN then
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
			render.DrawQuad(p1, p2, p3, p4, FILL)
		end
	end

	render.CullMode(MATERIAL_CULLMODE_CCW)

	for k = 1, near.n do
		for _, i in ipairs(near[k].areas) do
			corners(S, i, lift)
			render.DrawLine(p1, p2, GREEN, false)
			render.DrawLine(p2, p3, GREEN, false)
			render.DrawLine(p3, p4, GREEN, false)
			render.DrawLine(p4, p1, GREEN, false)
		end

		for _, l in ipairs(near[k].links) do
			linkEnds(S, L.i[l], L.j[l], lift)
			render.DrawLine(a, b2, YELLOW, false)
		end
	end
end

-- which blocks are drawn: chosen again only when the player has moved, a setting has changed or more of the mesh has arrived
local function choose(eye)
	local now = RealTime()
	local changed = false

	if not cfg or now - cfgAt > 0.25 or now < cfgAt then
		local new = V.Cfg()
		changed = not cfg or new.radius ~= cfg.radius or new.maxDraw ~= cfg.maxDraw
		cfg, cfgAt = new, now
	end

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

	if near and not changed and eye:DistToSqr(from) <= MOVED * MOVED then return end

	near, from = Sel.Near(blocks, eye, cfg), Vector(eye.x, eye.y, eye.z)
	V.drawn.areas, V.drawn.links, V.drawn.cut = near.areas, near.links, near.cut

	-- the memory of what is far behind; one more block of distance, so that a step back and forth writes nothing again
	local far = (cfg.radius + size) ^ 2

	for _, b in ipairs(blocks.list) do
		if b.meshes and b.d2 > far then free(b) end
	end
end

local function onDraw(_, skybox)
	if skybox then return end

	if not V.On() then
		-- the switch went off (the change callback below does not fire for the host of a listen server): let go of the mesh and of this hook
		V.LetGo()

		return
	end

	local ply = LocalPlayer()

	if not IsValid(ply) then return end

	choose(ply:GetPos())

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

-- the hook exists only while the switch is on and a mesh has arrived
local function refreshHook()
	local want = V.On() and V.info ~= nil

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

-- Is the mesh still arriving? The server ignores a request during a send, so a drawing turned off and on again meanwhile keeps what it has and waits for the rest.
local heard = -1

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

local function ask()
	net.Start("navmeshng_navshow")
	net.SendToServer()
end

function V.AskMine()
	if pcall(net.Start, "navmeshng_navshow_me") then net.SendToServer() end
end

net.Receive("navmeshng_navshow", function()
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
			local n = S.n + 1
			local x0, y0, x1, y1 = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			local zNW, zNE, zSE, zSW = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			S.n = n
			S.x0[n], S.y0[n], S.x1[n], S.y1[n] = x0, y0, x1, y1
			S.zNW[n], S.zNE[n], S.zSE[n], S.zSW[n] = zNW, zNE, zSE, zSW
			S.cx[n], S.cy[n], S.cz[n] = (x0 + x1) * 0.5, (y0 + y1) * 0.5, (zNW + zNE + zSE + zSW) * 0.25
		end
	elseif kind == K_LINKS then
		local L = V.L

		for _ = 1, net.ReadUInt(11) do
			local n = L.n + 1
			L.n = n
			L.i[n], L.j[n] = net.ReadUInt(Sel.ID_BITS), net.ReadUInt(Sel.ID_BITS)
		end
	elseif kind == K_END then
		V.whole = V.info ~= nil

		if not V.On() then
			resetData()
		elseif not V.whole then
			-- the beginning was lost: once more, from the start
			resetData()
			if mine:GetBool() then V.AskMine() else ask() end
		end
	end

	refreshHook()
end)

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
