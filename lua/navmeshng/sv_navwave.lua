-- The shockwave, server half (the client half is cl_navwave.lua, the model is sh_navwave.lua). When a generation has just put a mesh in memory, every admin gets the whole mesh and plays a
-- ring that spreads from their own feet over the areas, then fades. Nothing is synchronised between players; nothing stays on the screen.
--   * Who: an admin (IsAdmin, superadmins included), the host of a listen server, anyone in single-player (NW.IsRecipient). Not a player who joins later.
--   * What: the areas only (no links), on the viewer's wire format: a begin, the areas in chunks, an end, one batch every NavShow.INTERVAL seconds to each player (paced, like the viewer).
--   * When: the end of a generation that built or restored a mesh (sv_navprep.lua's finish calls NW.OnGenerated), unless navmeshng_navwave is 0. The debug command navmeshng_navwave_now plays it on the
--     live mesh at any time, with the switch at 0 too: the server console reaches every recipient, an admin in the game reaches himself.
-- It reads the mesh through NavShow.Snapshot(true) (no links) and writes an area with NavShow.WriteArea: nothing of the viewer is copied.

NavMeshNG = NavMeshNG or {}

local NW = {}
NavMeshNG.NavWave = NW

if not NavMeshNG.NavShow then
	NavMeshNG.Include("navmeshng/sv_navshow.lua")
end

local NS = NavMeshNG.NavShow

NavMeshNG.AddCvar("navmeshng_navwave", "1", "1 = when a generation has built a navmesh, every admin sees a shockwave spread over it (the whole mesh is sent to them, areas only). 0 = nothing is sent. The command navmeshng_navwave_now plays it by hand")

util.AddNetworkString("navmeshng_navwave")

local sending = {} -- [timer name] = true while a send runs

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

local function sendTo(ply, snap, plan, cut)
	local name = timerName(ply)

	timer.Remove(name) -- a new send restarts the old one
	sending[name] = true

	local step = 0
	local steps = #plan

	NavMeshNG.SafeTimer(name, NS.INTERVAL, steps, function()
		if not IsValid(ply) then
			timer.Remove(name)
			sending[name] = nil

			return
		end

		step = step + 1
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

			for i = b.from, b.to do NS.WriteArea(snap, i) end
		end

		NW.Transmit(ply)

		if step >= steps then sending[name] = nil end
	end)
end

-- Plays the wave for these players. Returns true and how many sends started, or false and the reason. One snapshot is shared by every player.
function NW.Start(targets)
	if #targets == 0 then return true, 0 end

	if #navmesh.GetAllNavAreas() == 0 then return false, "the mesh has no area" end

	local snap = NS.Snapshot(true)
	local plan, cut = NS.Plan(snap.n, 0)

	if cut then
		print("[navmeshng] navwave: the mesh has " .. snap.n .. " areas, only the first " .. NS.MAX_AREAS .. " are sent")
	end

	local n = 0

	for _, ply in ipairs(targets) do
		if IsValid(ply) then
			sendTo(ply, snap, plan, cut)
			n = n + 1
		end
	end

	return true, n
end

-- the end of a generation (sv_navprep.lua): how many sends started; 0 with the switch at 0
function NW.OnGenerated(_)
	if GetConVar("navmeshng_navwave"):GetInt() <= 0 then return 0 end

	local ok, n = NW.Start(NW.Recipients())

	return ok and n or 0
end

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
end), nil, "play the shockwave now on the live navmesh, for every admin (server console) or for yourself (an admin in the game)")
