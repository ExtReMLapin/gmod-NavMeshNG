-- The shockwave, client half (the server half is sv_navwave.lua, the model is sh_navwave.lua). When a generation has just built a navmesh, the server sends the areas to the admins; once they have all
-- arrived, a ring spreads from the player's feet over them: the front near white, then cyan, then a tail that fades to deep blue and transparent, gone past MAX_RADIUS. Then everything is dropped.
-- Nothing is synchronised with the other players. Only the band of the ring is drawn (at most MAX_BAND areas, nearest the front), with render.DrawLine / DrawQuad: no IMesh, no shader.
-- The draw hook exists only from the end of a send to the end of the wave. navmeshng_navwave_enable 0 ignores the messages. Wire format: the viewer's, with no links (sv_navwave.lua).

NavMeshNG = NavMeshNG or {}

local V = {}
NavMeshNG.NavWaveView = V

local M = NavMeshNG.NavWaveModel
local Sel = NavMeshNG.NavShowSel
local HOOK = "navmeshng_navwave"
local K_BEGIN, K_AREAS, K_END = 1, 2, 4

local enable = CreateClientConVar("navmeshng_navwave_enable", "1", true, false, "1 = play the shockwave over a freshly generated navmesh when the server sends it (admins only); 0 = ignore it on this client")

local S = nil -- the areas that arrived: n, x0, y0, x1, y1, zNW, zNE, zSE, zSW, cx, cy, cz (flat arrays)
local idx = nil -- the distance index (sh_navwave.lua), built over frames
local t0 = nil -- RealTime() when the wave began
local hooked = false

local FILL, LINE = Color(255, 255, 255, 0), Color(255, 255, 255, 0)
local p1, p2, p3, p4 = Vector(), Vector(), Vector(), Vector()

local function setP(v, x, y, z)
	v.x, v.y, v.z = x, y, z
end

-- everything let go: nothing stays after a wave
local function free()
	if hooked then
		hook.Remove("PostDrawTranslucentRenderables", HOOK)
		hooked = false
	end

	S, idx, t0 = nil, nil, nil
end

function V.Active()
	return S ~= nil or hooked
end

local function lift()
	local c = GetConVar("navmeshng_navshow_lift")

	return math.Clamp(c and c:GetInt() or 4, 0, 30)
end

local function onDraw(_, skybox)
	if skybox or not idx then return end

	-- the index is built a few milliseconds a frame: a big mesh never costs one long frame
	if not idx.done then
		local limit = SysTime() + 0.004

		repeat
			if idx:Step(500) then break end
		until SysTime() > limit

		if not idx.done then return end

		t0 = RealTime()
	end

	local elapsed = RealTime() - t0

	if M.Finished(elapsed) then
		free()

		return
	end

	local front = M.Front(elapsed)
	local from, to = M.Range(idx, front)

	if from > to then return end

	local up = lift()
	local order, dist = idx.order, idx.dist

	render.SetColorMaterial()

	-- the fills first (no culling), then the outlines
	render.CullMode(MATERIAL_CULLMODE_NONE)

	for k = from, to do
		local r, g, b, a = M.Style(dist[k], front)

		if a >= 4 then
			local i = order[k]
			setP(p1, S.x0[i], S.y0[i], S.zNW[i] + up)
			setP(p2, S.x1[i], S.y0[i], S.zNE[i] + up)
			setP(p3, S.x1[i], S.y1[i], S.zSE[i] + up)
			setP(p4, S.x0[i], S.y1[i], S.zSW[i] + up)
			FILL.r, FILL.g, FILL.b, FILL.a = r, g, b, math.floor(a * 0.4)
			render.DrawQuad(p1, p2, p3, p4, FILL)
		end
	end

	render.CullMode(MATERIAL_CULLMODE_CCW)

	for k = from, to do
		local r, g, b, a = M.Style(dist[k], front)

		if a >= 4 then
			local i = order[k]
			setP(p1, S.x0[i], S.y0[i], S.zNW[i] + up)
			setP(p2, S.x1[i], S.y0[i], S.zNE[i] + up)
			setP(p3, S.x1[i], S.y1[i], S.zSE[i] + up)
			setP(p4, S.x0[i], S.y1[i], S.zSW[i] + up)
			LINE.r, LINE.g, LINE.b, LINE.a = r, g, b, a
			render.DrawLine(p1, p2, LINE, false)
			render.DrawLine(p2, p3, LINE, false)
			render.DrawLine(p3, p4, LINE, false)
			render.DrawLine(p4, p1, LINE, false)
		end
	end
end

-- the last batch has arrived: the wave starts from where the player stands now
local function start()
	local ply = LocalPlayer()

	if not IsValid(ply) or S.n == 0 then
		free()

		return
	end

	local o = ply:GetPos()
	idx = M.NewIndex(S, o.x, o.y, o.z)
	hooked = true
	NavMeshNG.Fault.Hook("PostDrawTranslucentRenderables", HOOK, onDraw)
end

net.Receive("navmeshng_navwave", function()
	local kind = net.ReadUInt(3)

	if kind == K_BEGIN then
		free() -- a new send restarts a wave that is running
		net.ReadUInt(32) -- the number of areas
		net.ReadUInt(32) -- the number of links: always 0
		local cut = net.ReadBool()

		if not enable:GetBool() then return end

		S = {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}}

		if cut then
			print("[navmeshng] navwave: the mesh is cut, the wave shows what arrived")
		end
	elseif kind == K_AREAS then
		if not S then return end -- no begin (or the effect is off here): ignored

		for _ = 1, net.ReadUInt(10) do
			local n = S.n + 1
			local x0, y0, x1, y1 = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			local zNW, zNE, zSE, zSW = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			S.n = n
			S.x0[n], S.y0[n], S.x1[n], S.y1[n] = x0, y0, x1, y1
			S.zNW[n], S.zNE[n], S.zSE[n], S.zSW[n] = zNW, zNE, zSE, zSW
			S.cx[n], S.cy[n], S.cz[n] = (x0 + x1) * 0.5, (y0 + y1) * 0.5, (zNW + zNE + zSE + zSW) * 0.25
		end
	elseif kind == K_END then
		if not S then return end

		start()
	end
end)
