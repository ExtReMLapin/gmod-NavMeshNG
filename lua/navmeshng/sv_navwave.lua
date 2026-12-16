-- The shockwave, server half (the client half is cl_navwave.lua, the model is sh_navwave.lua). When a generation has just put a mesh in memory, every admin gets the whole mesh and plays a
-- ring that spreads from their own feet over the areas, then fades. Nothing is synchronised between players; nothing stays on the screen.
--   * Who: an admin (IsAdmin, superadmins included), the host of a listen server, anyone in single-player (NW.IsRecipient). Not a player who joins later.
--   * What: the areas only (no links), on the viewer's wire format: a begin, the areas in chunks, an end, one batch every NavShow.INTERVAL seconds to each player (paced, like the viewer).
--   * When: the end of a generation that built or restored a mesh (sv_navprep.lua's finish calls NW.OnGenerated), unless navmeshng_navwave is 0. The debug command navmeshng_navwave_now plays it on the
--     live mesh at any time, with the switch at 0 too: the server console reaches every recipient, an admin in the game reaches himself.
-- The mesh is read ONCE per wave into a snapshot built over frames (a timer reads a few areas a step: measured, one frame for 32 589 areas took 83 to 105 ms) with NavShow.NewSnapshot / ReadArea; an
-- area is written with NavShow.WriteArea: nothing of the viewer is copied. Players who ask while the snapshot is being built join it.

NavMeshNG = NavMeshNG or {}

local NW = {}
NavMeshNG.NavWave = NW

if not NavMeshNG.NavShow then
	NavMeshNG.Include("navmeshng/sv_navshow.lua")
end

local NS = NavMeshNG.NavShow

NavMeshNG.AddCvar("navmeshng_navwave", "1", "1 = when a generation has built a navmesh, every admin sees a shockwave spread over it (the whole mesh is sent to them, areas only). 0 = nothing is sent. The command navmeshng_navwave_now plays it by hand")

util.AddNetworkString("navmeshng_navwave")

local sending = {} -- [timer name] = true from the start of the snapshot to the last batch of a player
local pending = nil -- the players waiting for the snapshot being built: {{ply, name}, ...}
local BUILD = "navmeshng_navwave_build"
local CHECK_EVERY = 64 -- areas read between two looks at the clock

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

function NW.IsBuilding()
	return pending ~= nil
end

-- stops everything in flight: the snapshot, the sends (the tests call it between two cases)
function NW.Cancel()
	timer.Remove(BUILD)
	pending = nil

	for name in pairs(sending) do timer.Remove(name) end

	sending = {}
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

local function blank(snap, i)
	snap.x0[i], snap.y0[i], snap.x1[i], snap.y1[i] = 0, 0, 0, 0
	snap.zNW[i], snap.zNE[i], snap.zSE[i], snap.zSW[i] = 0, 0, 0, 0
end

-- the snapshot, over frames: each step of the timer reads areas until its slice of time is spent (at least CHECK_EVERY of them); the last step hands it to every waiting player
local function startBuild()
	local live = navmesh.GetAllNavAreas()
	local snap = NS.NewSnapshot(#live)
	local i = 0

	NavMeshNG.SafeTimer(BUILD, 0, 0, function()
		local stop = SysTime() + NavMeshNG.SliceSeconds()
		local read = 0

		while i < snap.n do
			i = i + 1
			read = read + 1

			if IsValid(live[i]) then NS.ReadArea(snap, live[i], i) else blank(snap, i) end -- an area removed meanwhile is a point

			if read % CHECK_EVERY == 0 and SysTime() >= stop then break end
		end

		if i < snap.n then return end

		timer.Remove(BUILD)

		local waiting = pending
		pending = nil

		local plan, cut = NS.Plan(snap.n, 0)

		if cut then
			print("[navmeshng] navwave: the mesh has " .. snap.n .. " areas, only the first " .. NS.MAX_AREAS .. " are sent")
		end

		for _, w in ipairs(waiting) do
			if IsValid(w.ply) then sendTo(w.ply, snap, plan, cut) else sending[w.name] = nil end
		end
	end)
end

-- Plays the wave for these players. Returns true and how many are waiting for it, or false and the reason. The mesh is read once for all of them, over frames.
function NW.Start(targets)
	if navmesh.GetNavAreaCount() == 0 then return false, "the mesh has no area" end

	local n = 0
	local fresh = pending == nil

	if fresh then pending = {} end

	for _, ply in ipairs(targets) do
		if IsValid(ply) then
			local name = timerName(ply)
			pending[#pending + 1] = {ply = ply, name = name}
			sending[name] = true
			n = n + 1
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
end), nil, "play the shockwave now on the live navmesh: every admin when run from the server console, the host of a listen server for themself; an admin in the game only when navmeshng_navboot_server_only is 0")
