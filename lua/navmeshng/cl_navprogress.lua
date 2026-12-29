-- The progress bar, one of the two client files (the other is the navmesh viewer, cl_navshow.lua, off by default). Zero menu, not even in the Q menu (owner, 2026-12-13); the menu, the window and the before/after comparison are on the branch navmeshng-ui
-- The progress bar of a generation (O3): a small box at the TOP CENTRE of the screen with the title, the phase and the percent ("Navmesh: Sampling...  12 %") and a bar; green full for 3 s
-- at the end (red when it failed). Under it a thinner bar with no text: how far the step under way is (owner, 2026-12-30), not there when the server does not know. Beside the title, an orange tag when the mesh is made again for a new version of the generator (NPG.Tag). Under the bar, for a super admin, where the automatic generation is turned off (V.Hint; owner, 2026-12-26). No other text on the screen: the result is ONE chat line written by the server (sv_navprep.lua NP.ChatSend, sh_navprogress.lua NPG.EndText).
-- Fed by the server's net message navmeshng_navprep_progress (a phase, a percent, the share of the step, a state; 4 a second at most, only when one of them changed), to every player of a boot generation and to a player who joins
-- during the run. The HUDPaint hook exists only while a bar is to be shown (no permanent hook). navmeshng_navprep_progress 0 hides it. The model is sh_navprogress.lua.

NavMeshNG = NavMeshNG or {}

local V = {}
NavMeshNG.NavProgressView = V

V.HOOK = "navmeshng_navprogress"
V.LINGER = 3 -- seconds the finished bar stays

local show = CreateClientConVar("navmeshng_navprep_progress", "1", true, false, "O3: 1 = a small bar at the top of the screen shows the progress of the addon's navmesh generator; 0 = hidden on this client")

local hooked = false
V.state = nil -- the last message (NPG.Decode) and when it came: {phase, pct, share, state, at}

local GREEN, RED, BAR = Color(90, 200, 110), Color(230, 70, 60), Color(80, 160, 230)
local STEP = Color(150, 200, 240)
local HINT = Color(200, 200, 200)
local TAG, TAG_TEXT = Color(240, 165, 50), Color(25, 20, 10)

local NOT_A_MESH = {zones = true, rooms = true} -- the bars of the passes that are not the generation

-- the line under the bar, nil: none. Only for who can change the setting, while it is on
function V.Hint(s, ply)
	if s.state ~= 0 or NOT_A_MESH[s.phase] or not (IsValid(ply) and ply:IsSuperAdmin()) or not NavMeshNG.NavPanel.Get("auto") then return nil end

	return NavMeshNG.NavProgress.Hint(input.LookupBinding("+menu"), GAMEMODE and GAMEMODE.IsSandboxDerived)
end

local function paint()
	local s = V.state

	if not s then return end

	-- over, or hidden by the player during the run (set back to 1, the next message shows it again)
	if not show:GetBool() or s.state ~= 0 and RealTime() - s.at > V.LINGER then
		V.state = nil
		hook.Remove("HUDPaint", V.HOOK)
		hooked = false

		return
	end

	local NPG = NavMeshNG.NavProgress
	local hint = V.Hint(s, LocalPlayer())
	local w, h = 360, 46

	if hint then
		surface.SetFont("DermaDefault")
		w, h = math.max(w, surface.GetTextSize(hint) + 20), 64
	end

	local title, tag = NPG.Title(s), NPG.Tag(s)
	local tagW = 0

	if tag then
		surface.SetFont("DermaDefaultBold")
		tagW = surface.GetTextSize(tag) + 14
		w = math.max(w, 420, surface.GetTextSize(title) + tagW + 30) -- 420: room for the longest phase, the box keeps its width
	end

	local x, y = math.floor((ScrW() - w) / 2), 12
	draw.RoundedBox(4, x, y, w, h, Color(0, 0, 0, 200))

	draw.SimpleText(title, "DermaDefaultBold", x + 10, y + 6, s.state == 2 and RED or color_white)

	if tag then
		draw.RoundedBox(8, x + w - 10 - tagW, y + 4, tagW, 17, TAG)
		draw.SimpleText(tag, "DermaDefaultBold", x + w - 10 - tagW / 2, y + 12, TAG_TEXT, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	end

	local bx, by, bw, bh = x + 10, y + 24, w - 20, 10
	surface.SetDrawColor(40, 40, 40, 230)
	surface.DrawRect(bx, by, bw, bh)
	surface.SetDrawColor(s.state == 1 and GREEN or s.state == 2 and RED or BAR)
	surface.DrawRect(bx, by, math.floor(bw * s.pct / 100), bh)

	if s.share then
		surface.SetDrawColor(40, 40, 40, 230)
		surface.DrawRect(bx, by + bh + 3, bw, 4)
		surface.SetDrawColor(STEP)
		surface.DrawRect(bx, by + bh + 3, math.floor(bw * s.share / 100), 4)
	end

	if hint then draw.SimpleText(hint, "DermaDefault", x + 10, y + 44, HINT) end
end

-- a message: {phase, pct, share, state} (decoded); the hook comes with the first one, goes 3 s after the end
function V.Receive(m)
	m.at = RealTime()
	V.state = m

	if show:GetBool() and not hooked then
		NavMeshNG.Fault.Hook("HUDPaint", V.HOOK, paint)
		hooked = true
	end
end

-- something is being computed (the mesh, the in/out map, the rooms, the send) -> the state of the bar, or nil
function V.Running()
	return V.state and V.state.state == 0 and V.state or nil
end

function V.Hooked()
	return hooked
end

net.Receive("navmeshng_navprep_progress", function()
	local NPG = NavMeshNG.NavProgress

	if not NPG then return end

	local raw = {phase = net.ReadString(), pct = net.ReadUInt(7), share = net.ReadUInt(7), state = net.ReadUInt(2), newVersion = net.ReadBool()}

	if raw.newVersion then raw.from, raw.to = net.ReadUInt(16), net.ReadUInt(16) end

	V.Receive(NPG.Decode(raw))
end)
