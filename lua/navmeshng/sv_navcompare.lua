-- THE TOOL "Compare navmeshes", SERVER HALF (owner, 2026-12-30: some people correct the navmesh of a map by hand; he wants to look at theirs, then at ours, without ours taking the place). Only for the drawing:
--   1. the mesh of the map is copied into flat arrays (NavShow.Snapshot);
--   2. ours is made for real, in memory: its ladders, its stairs and the areas it takes out are made on the areas of the engine, so a plan alone would show another mesh. NP.Start {trial = true}: nothing is computed from
--      it and nothing is written; the bots use it meanwhile;
--   3. it is copied too, once the doors, the water... have put their marks on it;
--   4. the engine loads the mesh of the map again, from its file.
-- The two copies go to the super admins who hold the tool (cl_navcompare.lua); the clicks only change which one is drawn there.
--   CM.Press(ply) -> text            the reload button: asks once more, starts, or says why it is of no use
--   CM.Trouble() -> text | nil       why there is nothing to compare
--   CM.Drop()                        the copies are of a mesh that is gone
--   CM.MeshReady(info)               another mesh is there
--   CM.World                         what it asks of the game (tests)
--   CM.before, CM.after              the copies   CM.working   between the start and the return of the mesh of the map

NavMeshNG = NavMeshNG or {}

local CM = NavMeshNG.NavCompare or {}
NavMeshNG.NavCompare = CM

CM.CONFIRM = 6 -- s: the second press counts
CM.QUIET = 2 -- s after the end of the generation: the marks of the moment are there
CM.MANY = 10000 -- areas: the engine freezes while it loads so many again (issue 7201; gm_lakeview, 11 835 areas: 1.7 s)

local ID = "navmeshng_navcompare"

util.AddNetworkString(ID) -- one of the two copies, the messages of the viewer after a bit that says which
util.AddNetworkString(ID .. "_state")
util.AddNetworkString(ID .. "_ask")
util.AddNetworkString(ID .. "_click")

local viewers = setmetatable({}, {__mode = "k"}) -- [player] = {on = the tool is in the hands, sent = {[which] = copy}}
local sending = {}

local W = {}
CM.World = W

function W.areas() return navmesh.GetNavAreaCount() end
function W.origin() return (NavMeshNG.NavPrep.MeshOrigin()) end
function W.file() return NavMeshNG.NavSave.LoadedNav() ~= nil end
function W.busy() return NavMeshNG.MeshBusy() or NavMeshNG.Require("NavBlocked").Busy() end
function W.now() return CurTime() end
function W.snapshot() return NavMeshNG.NavShow.Snapshot() end
function W.after(delay, fn) NavMeshNG.SafeTimer(ID .. "_wait", delay, 1, fn) end

-- is the mesh in memory the one made for the trial
function W.trial()
	local ready = NavMeshNG.ReadyInfo()

	return ready ~= nil and ready.trial == true
end

-- where the mesh of the map comes from, for the title: the file the engine takes, in its order (NavSave.LoadedNav). F = {exists(path, where), addons, folders, games}
function CM.From(F, map)
	local nav, bsp = "maps/" .. map .. ".nav", "maps/" .. map .. ".bsp"

	local function addonOf(path)
		for _, a in ipairs(F.addons) do
			if a.mounted and F.exists(path, a.title) then return "the addon \"" .. a.title .. "\" (Workshop " .. a.wsid .. ")" end
		end
	end

	if F.exists(nav, "MOD") then return "from the file garrysmod/" .. nav end

	local addon = addonOf(nav)

	if addon then return "from " .. addon end

	if F.exists(nav, "BSP") then
		addon = addonOf(bsp)

		return "packed in the map " .. map .. ".bsp" .. (addon and ", of " .. addon or "")
	end

	for _, folder in ipairs(F.folders) do
		if F.exists("addons/" .. folder .. "/" .. nav, "MOD") then return "from the addon folder addons/" .. folder end
	end

	for _, g in ipairs(F.games) do
		if g.mounted and F.exists(nav, g.folder) then return "from the game " .. g.title end
	end

	return "no file: it was made while the map runs"
end

function W.source()
	local _, folders = file.Find("addons/*", "MOD")

	return CM.From({exists = file.Exists, addons = engine.GetAddons(), folders = folders or {}, games = engine.GetGames()}, game.GetMap())
end

function W.generate(ply, done)
	local NP = NavMeshNG.NavPrep

	NP.StartFineThenCoarse(NP.FallbackCell(), function(cell)
		return {cell = cell, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true, trial = true, to = ply}
	end, done)
end

function W.load()
	local D = NavMeshNG.Detour
	D.Original.Load()
	D.Loaded()
end

-- the state to one player, or to all who hold the tool, and the copies they have not got yet
function W.tell(ply, text)
	if not ply then
		for p, v in pairs(viewers) do if IsValid(p) and v.on then W.tell(p, text) end end

		return
	end

	net.Start(ID .. "_state")
	net.WriteBool(CM.working == true)
	net.WriteString(CM.source or "")
	net.WriteString(text or "")
	net.WriteUInt(NavMeshNG.NavPrep.GEN_VERSION, 16)
	net.WriteFloat(CM.Asking(ply))

	for _, which in ipairs({"before", "after"}) do
		local s = CM[which]
		net.WriteBool(s ~= nil)

		if s then
			net.WriteUInt(s.n, 32)
			net.WriteUInt(s.links.n, 32)
			net.WriteUInt(#s.ladders, 16)
		end
	end

	net.Send(ply)

	local v = viewers[ply]

	for _, which in ipairs(v and v.on and {"before", "after"} or {}) do
		local s = CM[which]

		if s and v.sent[which] ~= s then
			v.sent[which] = s

			NavMeshNG.NavShow.Stream(ply, ID .. "_" .. which .. ply:UserID(), s, sending, function()
				net.Start(ID)
				net.WriteBool(which == "after")
			end)
		end
	end
end

-- a copy without the areas of the engine, which go away
local function copy()
	local s = CM.World.snapshot()
	s.live, s.nav, s.index, s.known, s.out = nil, nil, nil, nil, nil

	return s
end

function CM.Trouble()
	local w = CM.World

	if w.busy() then return "A generation is running: wait for its end." end
	if w.areas() == 0 then return "There is no navmesh to compare with on this map." end

	local origin = w.origin()

	if origin == "generator" then
		return "The navmesh in use is already made by NavMeshNG. To see another one: untick \"Generate automatically on new maps\", remove garrysmod/maps/" .. game.GetMap() .. ".nav if there is one, and load the map again."
	end

	if origin ~= "engine" or not w.file() then return "The navmesh in use has no file: it could not be loaded again after the comparison." end
end

local function stop(text)
	CM.working = nil
	CM.World.tell(nil, text)
end

-- ours is there: its copy as soon as nothing works on it any more, then the mesh of the map comes back
local function finish()
	local w = CM.World

	-- somebody made or loaded another mesh meanwhile: it is theirs
	if not w.trial() then
		CM.before = nil

		return stop("Another navmesh was made meanwhile: the comparison is given up.")
	end

	if w.busy() then return w.after(0.25, finish) end

	CM.after = copy()
	w.load()
	stop("Both are ready. Left click: BEFORE. Right click: AFTER.")
end

function CM.Start(ply)
	local w = CM.World
	CM.working, CM.asked, CM.askedBy = true, nil, nil
	CM.before, CM.after, CM.source = copy(), nil, w.source()
	local n = CM.before.n
	w.tell(nil, "Making our navmesh. The one of the map comes back at the end.")

	w.generate(ply, function(res, why)
		if res then return w.after(CM.QUIET, finish) end
		if w.areas() ~= n then w.load() end

		stop("No comparison: " .. tostring(why) .. ".")
	end)
end

-- the seconds left to press once more, 0: nothing is asked of that player
function CM.Asking(ply)
	if not CM.asked or CM.askedBy ~= ply then return 0 end

	return math.max(0, CM.CONFIRM - (CM.World.now() - CM.asked))
end

function CM.Press(ply)
	local w = CM.World

	if CM.working then return "Already on it: our navmesh is being made." end
	if CM.after then return "Nothing to do: both are ready. Left click: BEFORE. Right click: AFTER." end

	local trouble = CM.Trouble()

	if trouble then return trouble end

	if CM.Asking(ply) > 0 then
		CM.Start(ply)

		return
	end

	CM.asked, CM.askedBy = w.now(), ply

	return "Our navmesh will be made. Bots use it until it is done, then the one of the map comes back." .. (w.areas() > CM.MANY and " This one is large: the game may freeze for a while at the end." or "")
end

function CM.Drop()
	CM.before, CM.after, CM.source, CM.asked = nil, nil, nil, nil
end

function CM.MeshReady(info)
	if CM.working or info and info.trial or not (CM.before or CM.after) then return end

	CM.Drop()
	CM.World.tell(nil)
end

hook.Add("NavMeshNG_MeshReady", ID, function(info) CM.MeshReady(info) end)

-- the tool is taken in the hands, or put away
net.Receive(ID .. "_ask", NavMeshNG.Fault.Entry("compare request", function(_, ply)
	if not IsValid(ply) or not ply:IsSuperAdmin() then return end

	local v = viewers[ply] or {sent = {}}
	viewers[ply], v.on = v, net.ReadBool()

	if not v.on then return end

	local trouble

	if not CM.after and not CM.working then
		trouble = CM.Trouble()

		-- the mesh as it is now: a repair, a door
		if trouble then
			CM.Drop()
		elseif not CM.before or CurTime() - (CM.copiedAt or 0) > 5 then
			CM.before, CM.source, CM.copiedAt = copy(), CM.World.source(), CurTime()
		end
	end

	CM.World.tell(ply, trouble)
end))

-- a button of the tool (lua/weapons/gmod_tool/stools/navmeshng_compare.lua): 0 left, 1 right, 2 reload
function CM.Click(ply, button)
	if button == 2 then
		local text = CM.Press(ply)
		if text then CM.World.tell(ply, text) end

		return
	end

	net.Start(ID .. "_click")
	net.WriteBool(button == 1)
	net.Send(ply)
end

return CM
