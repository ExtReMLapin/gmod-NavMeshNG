-- THE TOP OF THE Q MENU PANEL, SERVER HALF (owner, 2026-12-26; the rows and the words: sh_navpanel.lua). Two commands, for the super admins of the game (NB.PANEL) and the server console:
--   navmeshng_set <auto|fast|save|progress|zones|rooms|wave> <0|1>     one setting; it counts from the next map on (fast: from the next generation on). auto 0 also stops the generation of the map's start while the old mesh is still there
--   navmeshng_generate_now [stop]                                 a fresh mesh for this map, saved and announced as at the map's start (NB.Rebuild); stop: gives it up while the old mesh is still there
-- A stop by either holds until the next map: no other addon starts a generation (NP.GivenUp), only a person does, with navmeshng_generate_now or navmeshng_nav_prepare generate.
-- PN.Publish() tells the clients the settings and the state of the mesh, at each event that changes them: no timer.

local PN = NavMeshNG.NavPanel
local ID = "navmeshng_navpanel"

function PN.State()
	local NB, NP = NavMeshNG.NavBoot, NavMeshNG.NavPrep

	if NB.Working() or NP.CurrentJob() then return "busy", 0 end

	local areas = navmesh.GetNavAreaCount()

	if areas == 0 then return "none", 0 end

	local ready = NavMeshNG.ReadyInfo()

	if not (ready and ready.ours) then return "other", areas end

	local source, gen = NP.MeshOrigin()

	return source == "generator" and (gen or 0) < NP.GEN_VERSION and "old" or "ours", areas
end

function PN.Publish()
	for _, s in ipairs(PN.SETTINGS) do SetGlobalBool(PN.GLOBAL .. s.key, GetConVar(s.convar):GetInt() ~= 0) end

	local code, areas = PN.State()
	SetGlobalString(PN.STATE, code)
	SetGlobalInt(PN.AREAS, areas)
end

function PN.Set(key, on)
	local s = PN.BY_KEY[key]

	if not s then return false, "no such setting" end

	GetConVar(s.convar):SetString(on and "1" or "0")

	local NB = NavMeshNG.NavBoot

	if key == "auto" and not on and NB.Working() and not NB.byHand then NavMeshNG.NavPrep.Cancel(true) end

	PN.Publish()

	return true
end

function PN.Generate(stop)
	if stop then return NavMeshNG.NavPrep.Cancel(true) end

	NavMeshNG.NavPrep.Allow()

	return NavMeshNG.NavBoot.Rebuild()
end

-- a refusal goes to the chat, the rest to the console of who asked
local function reply(ply, text, refused)
	text = "[NavMeshNG] " .. text

	if not IsValid(ply) then
		MsgN(text)
	elseif refused then
		NavMeshNG.Chat.Print(ply, text)
	else
		ply:PrintMessage(HUD_PRINTCONSOLE, text .. "\n")
	end
end

concommand.Add("navmeshng_set", function(ply, _, args)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	local key, value = args[1], args[2]

	if not PN.BY_KEY[key or ""] or value ~= "0" and value ~= "1" then
		local keys = {}

		for _, s in ipairs(PN.SETTINGS) do keys[#keys + 1] = s.key .. " (" .. (GetConVar(s.convar):GetInt() ~= 0 and 1 or 0) .. ")" end

		return reply(ply, "navmeshng_set <setting> <0|1>, the settings: " .. table.concat(keys, ", "))
	end

	PN.Set(key, value == "1")
	reply(ply, key .. " is " .. value)
end, nil, "Changes a setting of the panel: navmeshng_set <auto|fast|save|progress|zones|rooms|wave> <0|1> (superadmin or console)")

concommand.Add("navmeshng_generate_now", function(ply, _, args)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	local stop = args[1] == "stop"
	local ok, why = PN.Generate(stop)

	if ok then reply(ply, stop and "stopped" or "the generation starts") else reply(ply, tostring(why), true) end
end, nil, "Generates the navmesh of this map now and saves it; navmeshng_generate_now stop gives up a generation (superadmin or console)")

for _, name in ipairs({"NavMeshNG_GenerationStarted", "NavMeshNG_GenerationFinished", "NavMeshNG_MeshReady"}) do
	hook.Add(name, ID, function() PN.Publish() end)
end

-- the convars are followed from the map's start only: CreateConVar calls a callback too, while the files still load
NavMeshNG.MapReady.Add("NavMeshNG navpanel", function()
	for _, s in ipairs(PN.SETTINGS) do
		cvars.AddChangeCallback(s.convar, function() PN.Publish() end, ID)
	end

	PN.Publish()
end)
