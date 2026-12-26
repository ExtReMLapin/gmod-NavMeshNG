-- The navmesh viewer, client half (the server half is sv_navshow.lua; the choice of what to draw is sh_navshowsel.lua). No window, no text: with `sv_cheats 1` and `navmeshng_navshow 1` (or the box of the Q menu) the live
-- navmesh is drawn in the world around the player: an area is its outline (four lines at its real corner heights, a few units above the floor) in green and a faint fill, a link is a yellow line
-- from the border of an area toward the facing edge of its neighbour (a two-way link is one full line, a one-way link one part pointing the way; two areas that touch get a small tick on their
-- shared edge). The navmesh exists only on the server, so the areas arrive in the net message "navmeshng_navshow" (asked for when the switch goes on, paced by the server).
-- Only what is within navmeshng_navshow_radius of the player is drawn, at most navmeshng_navshow_max_draw areas (the nearest), the same distance up and down as sideways (one setting), so the frame
-- time stays flat on a big mesh; the selection is redone five times a second, not every frame. The draw hook exists only while the switch is on AND a mesh has arrived: nothing is hooked by default.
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

V.S = nil -- the areas: n, x0, y0, x1, y1, zNW, zNE, zSE, zSW, cx, cy, cz (flat arrays)
V.L = nil -- the links: n, i, j
V.info = nil -- the begin message: counts, and whether the mesh was cut
V.drawn = {areas = 0, links = 0, cut = false}

local sel = {codes = {}, n = 0, links = {}, nl = 0, at = -1, from = Vector(1e9, 1e9, 1e9)}
local hooked = false
V.sel = sel

local function resetData()
	V.S = {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}}
	V.L = {n = 0, i = {}, j = {}}
	V.info = nil
	sel.n, sel.nl, sel.at = 0, 0, -1
end

resetData()

-- MY view, the box of the Q menu (cl_navmenu.lua): a switch and settings of this client only, not saved for the switch. The server's switch works as before.
local mine = CreateClientConVar("navmeshng_view_mesh", "0", false, false, "1 = draw the live navmesh around you (super admins; the Q menu, Utilities, NavMeshNG)")
CreateClientConVar("navmeshng_view_radius", "2500", true, false, "my navmesh view: how far around me, in units", 500, 20000)
CreateClientConVar("navmeshng_view_max_draw", "1500", true, false, "my navmesh view: most areas drawn at once, the nearest first", 50, 20000)
CreateClientConVar("navmeshng_view_lift", "4", true, false, "my navmesh view: how many units above the floor the drawing floats", 0, 30)

-- the settings: read at each selection (five times a second), clamped. Mine while my box is ticked, else the server's (replicated convars)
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
local a, b = Vector(), Vector()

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
	setP(b, bx, by, bz)
end

-- The batch (navmeshng_navshow_fast 1): the thousands of render.DrawLine / DrawQuad calls of a frame (4 lines an area, a line a link, a quad a fill: 13 ms a frame for 1500 areas and 4500 links)
-- are written ONCE into a few IMeshes when the selection changes (five times a second at most, and not at all while the player stands still), then a frame is a handful of Draw calls. The look is
-- the same: the same lines and quads at the same heights and colours. Anything that goes wrong in the mesh code falls back to the immediate drawing for good (printed once).
local VC = CreateMaterial("navmeshng_navshow_vc", "UnlitGeneric", {["$basetexture"] = "color/white", ["$vertexcolor"] = 1, ["$vertexalpha"] = 1, ["$translucent"] = 1, ["$nocull"] = 1})
local MAXV = 24000 -- vertices of one IMesh (the engine's own limit is 32767)
local fills, lines = {type = MATERIAL_QUADS, per = 4, meshes = {}, used = 0}, {type = MATERIAL_LINES, per = 2, meshes = {}, used = 0}
local batchSig = nil
V.batch = {fills = fills, lines = lines}
V.fastFailed = false

-- An IMesh keeps the size of its FIRST build: mesh.Begin on it again with more vertices makes the engine fail to lock its buffer ("CVertexBuffer::Lock failed", an engine error that froze the
-- game). So every rebuild destroys the old meshes and creates new ones.
local function wFree(w)
	for k, m in pairs(w.meshes) do
		if m.IsValid and m:IsValid() then m:Destroy() end

		w.meshes[k] = nil
	end

	w.used = 0
end

local function wStart(w, total)
	wFree(w)
	w.total, w.i, w.left, w.open = total, 0, 0, false
end

local function wPrim(w)
	if w.left == 0 then
		if w.open then mesh.End() w.open = false end

		local k = math.min(w.total - w.i, math.floor(MAXV / w.per))
		w.used = w.used + 1
		local m = w.meshes[w.used]

		if not m then
			m = Mesh()
			w.meshes[w.used] = m
		end

		mesh.Begin(m, w.type, k)
		w.open = true
		w.left = k
	end

	w.left = w.left - 1
	w.i = w.i + 1
end

local function wEnd(w)
	if w.open then
		mesh.End()
		w.open = false
	end
end

local function vertex(v, c)
	mesh.Position(v)
	mesh.Color(c.r, c.g, c.b, c.a)
	mesh.AdvanceVertex()
end

local function destroyBatch()
	for _, w in ipairs({fills, lines}) do
		wFree(w)
		w.total = 0
	end

	batchSig = nil
end

V.DestroyBatch = destroyBatch

-- what the batch holds does not depend on the ORDER of the selection: two sums over the indices tell "the same set" (and the lift, which changes the look)
local function signature(cfg)
	local s1, s2 = 0, 0

	for k = 1, sel.n do
		local c = sel.codes[k]
		s1 = s1 + c
		s2 = (s2 + (c % 100003) * (c % 100003)) % 4294967296
	end

	for k = 1, sel.nl do
		local c = sel.links[k]
		s1 = s1 + c * 3
		s2 = (s2 + (c % 100003) * (c % 100003) * 7) % 4294967296
	end

	return s1 .. ":" .. s2 .. ":" .. sel.n .. ":" .. sel.nl .. ":" .. cfg.lift
end

local function rebuild(cfg)
	local S, L, lift = V.S, V.L, cfg.lift

	-- one mesh is open at a time: every fill first, then every line
	wStart(fills, sel.n)
	wStart(lines, sel.n * 4 + sel.nl)

	for k = 1, sel.n do
		corners(S, sel.codes[k], lift)
		wPrim(fills)
		vertex(p1, FILL) vertex(p2, FILL) vertex(p3, FILL) vertex(p4, FILL)
	end

	wEnd(fills)

	for k = 1, sel.n do
		corners(S, sel.codes[k], lift)
		wPrim(lines) vertex(p1, GREEN) vertex(p2, GREEN)
		wPrim(lines) vertex(p2, GREEN) vertex(p3, GREEN)
		wPrim(lines) vertex(p3, GREEN) vertex(p4, GREEN)
		wPrim(lines) vertex(p4, GREEN) vertex(p1, GREEN)
	end

	for k = 1, sel.nl do
		local idx = sel.links[k]
		linkEnds(S, L.i[idx], L.j[idx], lift)
		wPrim(lines) vertex(a, YELLOW) vertex(b, YELLOW)
	end

	wEnd(lines)
end

local function drawBatch(cfg)
	local sig = signature(cfg)

	if sig ~= batchSig then
		local ok, err = pcall(rebuild, cfg)

		if not ok then
			pcall(mesh.End)
			V.fastFailed = true
			print("[navmeshng] navshow batch failed, drawing line by line: " .. tostring(err))

			return false
		end

		batchSig = sig
	end

	render.SetMaterial(VC)

	for k = 1, fills.used do fills.meshes[k]:Draw() end

	for k = 1, lines.used do lines.meshes[k]:Draw() end

	return true
end

local function drawImmediate(cfg)
	local S, L, lift = V.S, V.L, cfg.lift

	render.SetColorMaterial()
	render.CullMode(MATERIAL_CULLMODE_NONE)

	for k = 1, sel.n do
		corners(S, sel.codes[k], lift)
		render.DrawQuad(p1, p2, p3, p4, FILL)
	end

	render.CullMode(MATERIAL_CULLMODE_CCW)

	for k = 1, sel.n do
		corners(S, sel.codes[k], lift)
		render.DrawLine(p1, p2, GREEN, false)
		render.DrawLine(p2, p3, GREEN, false)
		render.DrawLine(p3, p4, GREEN, false)
		render.DrawLine(p4, p1, GREEN, false)
	end

	for k = 1, sel.nl do
		local idx = sel.links[k]
		linkEnds(S, L.i[idx], L.j[idx], lift)
		render.DrawLine(a, b, YELLOW, false)
	end
end

function V.Select(eye, cfg)
	local res = Sel.Select(V.S, V.L, cfg, eye)

	sel.codes, sel.n = res.codes, res.n
	sel.links, sel.nl = res.links, res.nl
	V.drawn.cut = res.cut or res.linksCut
	V.drawn.areas = res.n
	V.drawn.links = res.nl
end

local function onDraw(_, skybox)
	if skybox then return end

	if not V.On() then
		-- the switch went off (the change callback below does not fire for the host of a listen server): let go of the mesh and of this hook
		resetData()
		V.RefreshHook()

		return
	end

	local ply = LocalPlayer()

	if not IsValid(ply) then return end

	local now = RealTime()
	local eye = ply:GetPos()
	local cfg = V.Cfg()

	-- the selection is redone five times a second, or at once when the player moved a lot
	if now - sel.at > 0.2 and (sel.at < 0 or eye:DistToSqr(sel.from) > 16 * 16 or now - sel.at > 0.5) then
		sel.at = now
		sel.from = eye
		V.Select(eye, cfg)
	end

	if cfg.fast and not V.fastFailed and drawBatch(cfg) then return end

	drawImmediate(cfg)
end

-- the hook exists only while the switch is on and a mesh has arrived
local function refreshHook()
	local want = V.On() and V.info ~= nil

	if want and not hooked then
		NavMeshNG.Fault.Hook("PostDrawTranslucentRenderables", HOOK, onDraw)
		hooked = true
		sel.at = -1
	elseif not want and hooked then
		hook.Remove("PostDrawTranslucentRenderables", HOOK)
		hooked = false
		destroyBatch()
	end
end

V.RefreshHook = refreshHook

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
	end

	refreshHook()
end)

-- the switch: replicated, so the client sees it change; on, it asks the server for the mesh; off, it lets go of the mesh and the hook
cvars.AddChangeCallback("navmeshng_navshow", function(_, _, new)
	if (tonumber(new) or 0) > 0 then
		ask()
	elseif not mine:GetBool() then
		resetData()
		refreshHook()
	end
end, "navmeshng_navshow")

cvars.AddChangeCallback("navmeshng_view_mesh", function(_, _, new)
	if (tonumber(new) or 0) > 0 then
		V.AskMine()
	elseif not V.On() then
		resetData()
		refreshHook()
	end
end, "navmeshng_view_mesh")

-- a player who joins with the switch already on
hook.Add("InitPostEntity", "navmeshng_navshow", function()
	timer.Simple(2, function()
		if V.On() then ask() end
	end)
end)
