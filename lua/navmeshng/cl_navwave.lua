-- The shockwave, client half (the server half is sv_navwave.lua, the model is sh_navwave.lua). When a generation has just built a navmesh, the server sends the areas to the admins, each with the
-- length of the path to it from where the player stood; once they have all arrived, a halo spreads along the links: an orange front whose outline trembles (doubled red / cyan) that fades in ahead of
-- itself, and a cyan trail that fades out behind it over a long way. Then everything is dropped.
-- Nothing is synchronised with the other players. Only the areas IN VIEW are drawn (a cone test on the middle of each, with the size of the area as margin), the newest first, at most MAX_DRAWN, with
-- render.DrawLine / DrawQuad: no IMesh, no shader. The draw hook exists only from the end of a send to the end of the wave. navmeshng_navwave_enable 0 ignores the messages.
-- Wire format: the viewer's, with no links, and 9 bits of path length per area.

NavMeshNG = NavMeshNG or {}

local V = {}
NavMeshNG.NavWaveView = V

local M = NavMeshNG.NavWaveModel
local Sel = NavMeshNG.NavShowSel
local HOOK = "navmeshng_navwave"
local K_BEGIN, K_AREAS, K_END = 1, 2, 4

local speed = CreateClientConVar("navmeshng_navwave_speed", "1500", true, false, "how fast the front of the shockwave spreads, in units a second (200 to 6000); read when a wave starts")
local enable = CreateClientConVar("navmeshng_navwave_enable", "1", true, false, "1 = play the shockwave over a freshly generated navmesh when the server sends it (admins only); 0 = ignore it on this client")

local S = nil -- the areas that arrived: n, x0, y0, x1, y1, zNW, zNE, zSE, zSW, cx, cy, cz, rad (half the diagonal), dist (flat arrays; dist[i] is nil when there is no path)
local idx = nil -- the index of the path lengths (sh_navwave.lua), built over frames
local t0 = nil -- RealTime() when the wave began
local hooked = false

local FILL, LINE = Color(255, 255, 255, 0), Color(255, 255, 255, 0)
local vi, vr, vg, vb, va, vf, vgl = {}, {}, {}, {}, {}, {}, {} -- the areas kept for this frame (in view and lit): number, colour, front or trail
local RED, CYAN = Color(255, 40, 80, 0), Color(0, 230, 255, 0) -- the doubled outline of the front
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

local function corners(i, up, dx, dy)
	dy = dy or 0
	setP(p1, S.x0[i] + dx, S.y0[i] + dy, S.zNW[i] + up)
	setP(p2, S.x1[i] + dx, S.y0[i] + dy, S.zNE[i] + up)
	setP(p3, S.x1[i] + dx, S.y1[i] + dy, S.zSE[i] + up)
	setP(p4, S.x0[i] + dx, S.y1[i] + dy, S.zSW[i] + up)
end

local function outline(color)
	render.DrawLine(p1, p2, color, false)
	render.DrawLine(p2, p3, color, false)
	render.DrawLine(p3, p4, color, false)
	render.DrawLine(p4, p1, color, false)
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

	if M.Finished(elapsed, idx.reach) then
		free()

		return
	end

	local front = M.Front(elapsed)
	local from, to = M.Range(idx, front)

	if from > to then return end

	-- the view: the cone around the eye that holds the screen (its diagonal), as a cosine; an area is kept when its middle, moved back by its size, is inside the cone
	local ply = LocalPlayer()
	local eye, fwd = EyePos(), EyeAngles():Forward()
	local aspect = ScrW() / ScrH()
	local tanH = math.tan(math.rad(IsValid(ply) and ply:GetFOV() or 90) * 0.5) * aspect / (4 / 3)
	local half = math.min(math.atan(math.sqrt(tanH * tanH + (tanH / aspect) ^ 2)), 1.5)
	local cosH, invSinH = math.cos(half), 1 / math.sin(half)
	local ex, ey, ez, fx, fy, fz = eye.x, eye.y, eye.z, fwd.x, fwd.y, fwd.z
	local order, dist, cx, cy, cz, rad = idx.order, idx.dist, S.cx, S.cy, S.cz, S.rad
	local n = 0

	-- the newest first: when there are too many in view, it is the oldest that are left out
	for k = to, from, -1 do
		local i = order[k]
		local r = rad[i]
		local vx, vy, vz = cx[i] - ex + fx * r * invSinH, cy[i] - ey + fy * r * invSinH, cz[i] - ez + fz * r * invSinH
		local dot = vx * fx + vy * fy + vz * fz

		if dot > 0 and dot * dot >= (vx * vx + vy * vy + vz * vz) * cosH * cosH then
			local rr, gg, bb, a, isFront, gl = M.Look(dist[k], front)

			if a >= 4 then
				n = n + 1
				vi[n], vr[n], vg[n], vb[n], va[n], vf[n], vgl[n] = i, rr, gg, bb, a, isFront, gl

				if n >= M.MAX_DRAWN then break end
			end
		end
	end

	if n == 0 then return end

	local up = lift()
	local tick = math.floor(elapsed * 14)

	render.SetColorMaterial()

	-- the fills first (no culling), then the outlines
	render.CullMode(MATERIAL_CULLMODE_NONE)

	for k = 1, n do
		corners(vi[k], up, 0)
		FILL.r, FILL.g, FILL.b, FILL.a = vr[k], vg[k], vb[k], math.floor(va[k] * (vf[k] and 0.4 or 0.07))
		render.DrawQuad(p1, p2, p3, p4, FILL)
	end

	render.CullMode(MATERIAL_CULLMODE_CCW)

	for k = 1, n do
		local i, a = vi[k], va[k]
		corners(i, up, 0)
		LINE.r, LINE.g, LINE.b, LINE.a = vr[k], vg[k], vb[k], a
		outline(LINE)

		local gl = vgl[k]

		if gl > 0.05 then
			-- the glitch: the outline doubled, red and cyan, split and trembling, in bursts
			local split, jx, jy = M.Glitch(i, tick, gl)
			local ga = math.floor(a * 0.9)
			RED.a, CYAN.a = ga, ga
			corners(i, up, -split + jx, jy)
			outline(RED)
			corners(i, up, split + jx, jy)
			outline(CYAN)
		end
	end
end

-- the last batch has arrived: the wave starts now, from the area the server found for the player
local function start()
	if S.n == 0 then
		free()

		return
	end

	M.SPEED = math.Clamp(speed:GetFloat(), 200, 6000) -- the model's speed is this client's own (nothing is shared with the server)
	idx = M.NewIndex(S)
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

		S = {n = 0, x0 = {}, y0 = {}, x1 = {}, y1 = {}, zNW = {}, zNE = {}, zSE = {}, zSW = {}, cx = {}, cy = {}, cz = {}, rad = {}, dist = {}}

		if cut then
			print("[navmeshng] navwave: the mesh is cut, the wave shows what arrived")
		end
	elseif kind == K_AREAS then
		if not S then return end -- no begin (or the effect is off here): ignored

		for _ = 1, net.ReadUInt(10) do
			local n = S.n + 1
			local x0, y0, x1, y1 = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			local zNW, zNE, zSE, zSW = Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS)), Sel.Unq(net.ReadInt(Sel.COORD_BITS))
			local q = net.ReadUInt(9) -- the path length from the player, in buckets; 511 = no path
			S.n = n

			if q < 511 then S.dist[n] = q * M.BUCKET end

			S.x0[n], S.y0[n], S.x1[n], S.y1[n] = x0, y0, x1, y1
			S.zNW[n], S.zNE[n], S.zSE[n], S.zSW[n] = zNW, zNE, zSE, zSW
			S.cx[n], S.cy[n], S.cz[n] = (x0 + x1) * 0.5, (y0 + y1) * 0.5, (zNW + zNE + zSE + zSW) * 0.25
			S.rad[n] = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2) * 0.5
		end
	elseif kind == K_END then
		if not S then return end

		start()
	end
end)
