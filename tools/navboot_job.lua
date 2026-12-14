-- NAVRELEASE1: the REAL boot flow on a server, end to end (lua_job, clock "game", about 60 s on gm_construct): boot -> verdict -> generation with nobody online -> progress messages -> end message -> check after.
-- Run on a freshly loaded map of a dedicated server in benchmark mode that mounts this worktree: lua_job {path = this file, clock = "game", timeout_s = 600, args = {save = false}}.
-- It forces navmeshng_navboot 1 (a test server may have it at 0) and navmeshng_navboot_save 0 (the real maps/ folder is never written: the reference gm_construct.nav and
-- gm_flatgrass.nav are hashed before and after and must be the same), turns the mesh cache off for the run (a real generation, not a read), counts the progress messages and the recipients at the
-- seam NP.NetSend (two fake players: a superadmin and a plain player; bots are not humans), and restores every convar it changed. The mesh in memory is the generated one afterwards: load the map again.
-- Measured numbers go back as the job result: the verdict line, the seconds, the frame budget in force, the number of progress messages and the end message.

local NB, NP, NS, NPG = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavProgress
local args = job.args or {}
local out = {steps = {}}

local function step(msg) out.steps[#out.steps + 1] = msg job:progress(#out.steps, 12, msg) end

local REF = {gm_construct = "e839c5ef26dfaaa852d8c23b7b434515f975021aa36be9f7371bda70f08f76b8", gm_flatgrass = "545d8873b5444b5cba378a063274b4e1089653ccb3f5bb4eb672e91aea8166a4"}
local function refHashes()
	local h = {}

	for map in pairs(REF) do
		local d = file.Read("maps/" .. map .. ".nav", "MOD")
		h[map] = d and util.SHA256(d) or false
	end

	return h
end

local before = refHashes()
local cvars, saved = {navmeshng_navboot = "1", navmeshng_navboot_save = args.save and "1" or "0", navmeshng_navboot_progress = "1", navmeshng_nav_cache_generate = "0"}, {}

for n, v in pairs(cvars) do
	saved[n] = GetConVar(n):GetString()
	GetConVar(n):SetString(v)
end

local function restore()
	for n, v in pairs(saved) do GetConVar(n):SetString(v) end
end

local sent, notes, recipients = {}, {}, {}
local realSend, realHumans, realChat = NP.NetSend, NP.Humans, NP.ChatSend
local function fake(super) local p = {} function p:IsValid() return true end function p:IsSuperAdmin() return super end function p:IsListenServerHost() return false end function p:IsBot() return false end return p end
local admin, plain = fake(true), fake(false)
NP.Humans = function() return {admin, plain} end

NP.NetSend = function(m, targets)
	sent[#sent + 1] = {phase = m.phase, pct = m.pct, state = m.state, n = #targets, t = job:game_elapsed(), r = SysTime()}
end

NP.ChatSend = function(targets, text) notes[#notes + 1] = {n = #targets, text = text} end -- the chat line(s) of the run: one call per line, to the two fake players

local ok, err = pcall(function()
	out.mapBefore = {map = game.GetMap(), areas = navmesh.GetNavAreaCount()}
	out.release, out.serverOnly = NB.Release(), NB.ServerOnly()
	step("the rules forced: release " .. tostring(out.release) .. ", cache generate " .. tostring(NavMeshNG.Cvar("navmeshng_nav_cache_generate")))

	-- the check alone, before the flow: what the engine loaded is the engine's own file
	local v = NS.Verify()
	out.verifyBefore = {verdict = v.verdict, action = v.action, reason = v.reason}
	step("verify before: " .. v.verdict)

	NB.ranFor = nil
	NB.finished = nil
	local lines = {}
	local realMsgN = MsgN
	local t0 = SysTime()
	local g0 = job:game_elapsed()
	local plan = NB.Run()
	out.plan = {act = plan.act, why = plan.why, save = plan.save}
	step("plan: " .. tostring(plan.act))

	-- the budget in force while it runs (nobody is online: 30 ms)
	out.sliceMs = NavMeshNG.SliceSeconds() * 1000
	out.busyAfterStart = NP.Busy()
	out.humansReal = #player.GetHumans()
	local deadline = job:game_elapsed() + 500

	-- wait for the generator to end and for the flow's end message (a note is sent after the save step or at once when saving is off)
	while (NP.Busy() or #notes == 0) and job:game_elapsed() < deadline do job:yield() end

	out.gameSeconds = job:game_elapsed() - g0
	out.realSeconds = SysTime() - t0
	out.notes = notes -- the chat: EXACTLY one entry (text, recipients)
	out.chatLines = #notes -- the console lines of the run (ONE at the start, ONE at the end) are read from the server console afterwards: console_read with regex NavMeshNG (a job cannot see the lines printed from a hook)
	step("done after " .. string.format("%.1f", out.gameSeconds) .. " s of game time")

	-- the progress messages: how many, to how many, the last one, the phases seen, and the rate
	-- the rate limit counts REAL seconds (SysTime): the server runs faster than real time in benchmark mode, so game seconds would show more
	local phases, perSecond = {}, {}

	for _, m in ipairs(sent) do
		phases[m.phase] = (phases[m.phase] or 0) + 1
		local s = math.floor(m.r)
		perSecond[s] = (perSecond[s] or 0) + 1
	end

	local maxPerSecond = 0
	for _, n in pairs(perSecond) do maxPerSecond = math.max(maxPerSecond, n) end

	out.progress = {messages = #sent, firstState = sent[1] and sent[1].state, lastState = sent[#sent] and sent[#sent].state, lastPct = sent[#sent] and sent[#sent].pct, recipientsEach = sent[1] and sent[1].n, phases = phases, maxPerRealSecond = maxPerSecond}
	local allTwo = true
	for _, m in ipairs(sent) do if m.n ~= 2 then allTwo = false end end
	out.progress.everyMessageToBoth = allTwo
	out.after = {areas = navmesh.GetNavAreaCount(), last = NP.last and {areas = NP.last.areas, seconds = NP.last.seconds, cell = NP.last.cell, fromCache = NP.last.fromCache}}
	local v2 = NS.Verify()
	out.verifyAfter = {verdict = v2.verdict, action = v2.action}
	out.saveFlag = plan.save
	out.state = NB.last and {map = NB.last.map, verdict = NB.last.verdict, act = NB.last.plan.act}
end)

NP.NetSend, NP.Humans, NP.ChatSend = realSend, realHumans, realChat
restore()
local after = refHashes()

for map, sha in pairs(REF) do
	out["ref_" .. map] = {sameAsBefore = before[map] == after[map], isOwners = after[map] == sha or after[map] == false}
end

if not ok then out.error = tostring(err) end

return out
