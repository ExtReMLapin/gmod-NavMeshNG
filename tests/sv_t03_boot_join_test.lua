-- A PLAYER WHO JOINS DURING THE BUILD (T03, 2026-12-22). GLuaTest format, server realm. sv_navboot_test.lua calls NP.SendProgressTo by hand; nothing checked that something calls it when a player really joins.
-- A real job is started (NP.Start) and cancelled before its first frame: the live mesh is not touched. The player is made up; the handlers are those this addon registered.

local NP
local real = {}

-- what the ENGINE (or the base gamemode's own C++ side) runs when a player joins. A handler on any other name is never called: Garry's Mod has no "PlayerFullLoad"
local JOIN_EVENTS = {"PlayerConnect", "PlayerAuthed", "PlayerInitialSpawn", "PlayerSpawn", "SetupMove", "StartCommand", "player_activate", "ClientSignOnStateChanged"}

local function joiner()
	local p = {}

	function p:IsValid() return true end
	function p:IsBot() return false end
	function p:IsSuperAdmin() return false end
	function p:IsAdmin() return false end
	function p:IsListenServerHost() return false end
	function p:UserID() return 9999 end
	function p:Nick() return "late" end

	return p
end

-- the handlers of this addon only (hook.Run would hand a made-up player to the gamemode and to the other addons)
local function join(p)
	local cmd = {IsForced = function() return false end}

	for _, event in ipairs(JOIN_EVENTS) do
		for _, fn in pairs(hook.GetTable()[event] or {}) do
			if isfunction(fn) and string.find(debug.getinfo(fn, "S").source, "navmeshng", 1, true) then fn(p, cmd, cmd) end
		end
	end
end

return ({
	groupName = "A player who joins during a build (T03, server)",
	beforeAll = function()
		NP = NavMeshNG.NavPrep
		real.NetSend, real.Humans = NP.NetSend, NP.Humans
	end,
	afterEach = function()
		if NP.Busy() then NP.Cancel() end

		NP.NetSend, NP.Humans = real.NetSend, real.Humans
		NP.lastFail = nil
	end,
	cases = {
		{
			name = "a player who joins during a build for everyone gets the state of the bar at once, through an event the game really runs",
			func = function()
				if NP.Busy() then error("a generation is running on this server: the test needs it idle") end

				local sent = {}
				NP.Humans = function() return {} end
				NP.NetSend = function(m, targets) for _, p in ipairs(targets) do sent[#sent + 1] = {to = p, m = m} end end
				expect((NP.Start({replace = true, everyone = true}, function() end))).to.beTrue()
				NP.CurrentJob().progress:Update("sampling", 50, 100, SysTime())

				local late = joiner()
				join(late)
				expect(#sent).to.equal(1)
				expect(sent[1].to).to.equal(late)
				expect(sent[1].m.phase).to.equal("sampling")
			end
		},
		{
			name = "no handler for the players who join stays once the build is over, and a player who joins then gets nothing",
			func = function()
				local sent = 0
				NP.Humans = function() return {} end
				NP.NetSend = function() sent = sent + 1 end
				expect((NP.Start({replace = true, everyone = true}, function() end))).to.beTrue()
				expect((NP.Cancel())).to.beTrue()
				join(joiner())
				expect(sent).to.equal(0)

				for event, list in pairs(hook.GetTable()) do
					if list.navmeshng_navprep_late then error("navmeshng_navprep_late is still on " .. event) end
				end
			end
		},
		{
			name = "a player who is there when the state changes gets it without any join event (the list of players is read at each message)",
			func = function()
				local sent, here = {}, {}
				NP.Humans = function() return here end
				NP.NetSend = function(_, targets) sent[#sent + 1] = #targets end
				expect((NP.Start({replace = true, everyone = true}, function() end))).to.beTrue()
				local job = NP.CurrentJob()
				expect(#sent).to.equal(0) -- an empty server: no message
				here = {joiner()}
				job.progress:Update("sampling", 10, 100, SysTime())
				expect(NP.SendProgress(job, true)).to.beTrue()
				here = {joiner(), joiner()}
				job.progress:Update("sampling", 90, 100, SysTime())
				expect(NP.SendProgress(job, true)).to.beTrue()
				expect(sent[1]).to.equal(1)
				expect(sent[2]).to.equal(2)
			end
		},
	}
})
