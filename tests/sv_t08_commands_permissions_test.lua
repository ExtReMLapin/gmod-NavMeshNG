-- Who can run what: every console command of the addon, as the server has it registered now (concommand.Run, with the server-only rule around it), for a guest, an admin, a superadmin, the host of
-- a listen server and the server console, with ordinary and hostile arguments. What is watched is the first function of each command that DOES something (a generation starts, a file is written or
-- deleted, links change, a message is sent): it is replaced by a counter, everything before it is the real code. The console is the control: it must reach every one of them.
-- GLuaTest format, server realm, one frame. No archived convar is changed (its cached value is set for the case, through the addon's own callback).

local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn

	return was
end

-- the value of a convar for the case, through the addon's own change callback (core.lua, store): the archived convar of the server is not touched
local function cache(name, value)
	for _, c in ipairs(cvars.GetConVarCallbacks(name) or {}) do
		if c[2] == "navmeshng_cache" then return c[1](name, "", value) end
	end

	error("no cache callback on " .. name)
end

local function cvar(values)
	for name, v in pairs(values) do
		undo[#undo + 1] = function() cache(name, GetConVar(name):GetString()) end
		cache(name, tostring(v))
	end
end

local function restore()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- a player as the commands see one: role = "guest" | "admin" | "super" | "host"
local function fakePlayer(role, id)
	local p = {role = role, told = 0, longest = 0}
	local function heard(_, a, b)
		local text = tostring(b or a)
		p.told = p.told + 1
		p.longest = math.max(p.longest, #text)
	end

	p.IsValid = function() return true end
	p.IsBot = function() return false end
	p.IsAdmin = function() return role == "admin" or role == "super" or role == "host" end
	p.IsSuperAdmin = function() return role == "super" or role == "host" end
	p.IsListenServerHost = function() return role == "host" end
	p.Nick = function() return role .. " %s%d" end
	p.UserID = function() return id or 987000 end
	p.GetPos = function() return Vector(0, 0, 0) end
	p.ChatPrint = function(_, text) heard(_, text) end
	p.PrintMessage = function(_, kind, text) heard(_, kind, text) end

	return p
end

local NB, NP, NSV, NM, NC, NR, NSL, NS, NW, F
local fired

-- the arguments that make each command do its work
local WORK = {
	navmeshng_nav_prepare = {"generate", "replace"}, navmeshng_nav_save = {"confirm"}, navmeshng_nav_backups = {}, navmeshng_nav_restore = {"t08_backup", "confirm"}, navmeshng_nav_cleanup = {"confirm"},
	navmeshng_nav_check_now = {}, navmeshng_navrepair_now = {}, navmeshng_navrepair_undo = {}, navmeshng_navsliver_now = {}, navmeshng_navsliver_undo = {}, navmeshng_navshow_refresh = {}, navmeshng_navwave_now = {}, navmeshng_set = {"auto", "1"}, navmeshng_generate_now = {}, navmeshng_zones_rebuild = {}, navmeshng_rooms_rebuild = {}
}

local HOSTILE = {
	{}, {""}, {"confirm"}, {"CONFIRM", "confirm", "confirm"}, {"generate", "replace", "save", "fresh"}, {"generate", "seed=../../cfg"}, {"../../../cfg/server", "confirm"}, {"..\\..\\cfg\\server.cfg", "confirm"},
	{"caches", "days", "-1", "confirm"}, {"days"}, {"days", "nan", "confirm"}, {"days", "inf"}, {"%s%n%d%5$s", "%"}, {"\0", "a\0b"}, {"[", "(", "%b", "confirm"}, {string.rep("A", 5000), "confirm"}, {string.rep("é", 700)}
}

local function trip(tbl, key, command, ...)
	local answer = {...}

	stub(tbl, key, function()
		fired[command] = (fired[command] or 0) + 1

		return unpack(answer)
	end)
end

local function run(ply, name, args)
	return concommand.Run(ply, name, args, table.concat(args, " "))
end

local function firedList()
	local list = {}

	for name in pairs(fired) do list[#list + 1] = name end

	table.sort(list)

	return table.concat(list, " ")
end

return ({
	groupName = "NavMeshNG commands: who can run what (server)",
	beforeEach = function()
		undo, fired = {}, {}
		NB, NP, NSV, NM, NC = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSave, NavMeshNG.NavMem, NavMeshNG.NavCheck
		NR, NSL, NS, NW, F = NavMeshNG.NavRepair, NavMeshNG.NavSliver, NavMeshNG.NavShow, NavMeshNG.NavWave, NavMeshNG.Fault
		stub(NavMeshNG, "Host", nil)

		local plan = {map = "t08", path = "maps/t08.nav", base = "t08_backup", manifest = "t08.json", areas = 1, links = 0, spots = 0, ladders = 0}
		trip(NP, "Start", "navmeshng_nav_prepare", true)
		stub(NSV, "Plan", function() return plan end)
		trip(NSV, "Run", "navmeshng_nav_save", nil, "stopped by the test")
		trip(NSV, "List", "navmeshng_nav_backups", {})
		trip(NSV, "PlanRestore", "navmeshng_nav_restore", nil, "stopped by the test")
		stub(NM, "ListOurFiles", function() return {{path = "navmeshng_navdiff/t08_old.json", time = 1, size = 1}} end)
		trip(file, "Delete", "navmeshng_nav_cleanup")
		trip(NC, "Run", "navmeshng_nav_check_now", {areas = 1, wrong = 0, percent = 0, corrupt = false})
		trip(NR, "Run", "navmeshng_navrepair_now", {skipped = "stopped by the test"})
		trip(NR, "Undo", "navmeshng_navrepair_undo", 0)
		trip(NSL, "Run", "navmeshng_navsliver_now", {skipped = "stopped by the test"})
		trip(NSL, "Undo", "navmeshng_navsliver_undo", 0)
		trip(NS, "OnSwitch", "navmeshng_navshow_refresh", 0)
		trip(NW, "Start", "navmeshng_navwave_now", true, 0)
		trip(NavMeshNG.NavPanel, "Set", "navmeshng_set", true)
		trip(NavMeshNG.NavPanel, "Generate", "navmeshng_generate_now", true)
		trip(NavMeshNG.ZonesServer, "Start", "navmeshng_zones_rebuild", true)
		trip(NavMeshNG.RoomsServer, "Start", "navmeshng_rooms_rebuild", true)

		-- the viewer's switch is read with GetConVar: a cheat convar, never archived
		local show = GetConVar("navmeshng_navshow")
		local was = show:GetString()
		undo[#undo + 1] = function() show:SetString(was) end
		show:SetString("1")
	end,
	afterEach = restore,
	cases = {
		{
			name = "every navmeshng_ command the server has is in the list of this test and goes through the server-only rule; each has its line in the list of commands",
			func = function()
				local seen = 0

				for name, fn in pairs((concommand.GetTable())) do
					if string.sub(name, 1, 10) == "navmeshng_" then
						seen = seen + 1
						expect(name .. (WORK[name] and "" or " is not tested here")).to.equal(name)
						expect(name .. (NB.IsWrapped(fn) and "" or " is not wrapped")).to.equal(name)
						expect(name .. (NavMeshNG.Commands.BY_NAME[name] and "" or " has no entry")).to.equal(name)
					end
				end

				expect(seen).to.equal(table.Count(WORK))
			end
		},
		{
			name = "control: the server console reaches the work of every command, with the server-only rule on and off",
			func = function()
				for _, rule in ipairs({1, 0}) do
					cvar({navmeshng_navboot_server_only = rule})
					fired = {}

					for name, args in pairs(WORK) do
						expect(run(NULL, name, args)).to.beTrue()
						expect(name .. " " .. (fired[name] or 0)).to.equal(name .. " 1")
					end
				end
			end
		},
		{
			name = "server_only 1: a guest, an admin and a superadmin start nothing (but the panel's commands, for the superadmin), whatever the arguments and the case of the name, and each refusal is told; the listen host starts everything",
			func = function()
				cvar({navmeshng_navboot_server_only = 1})
				-- the ONE exception (owner, 2026-12-24): the commands of the super admins' panel (sv_navview_test.lua, sv_rooms_test.lua, and since 2026-12-26 the settings and the generation: sv_navpanel_test.lua)
				local panel = table.GetKeys(NB.PANEL)
				table.sort(panel)
				expect(table.concat(panel, " ")).to.equal("navmeshng_generate_now navmeshng_rooms_rebuild navmeshng_set navmeshng_zones_rebuild")

				for _, role in ipairs({"guest", "admin", "super"}) do
					for name, work in pairs(WORK) do
						if role == "super" and NB.PANEL[name] then continue end

						local p = fakePlayer(role)
						run(p, name, work)
						run(p, string.upper(name), work)

						for _, args in ipairs(HOSTILE) do run(p, name, args) end

						expect(role .. ": " .. firedList()).to.equal(role .. ": ")
						expect(p.told >= #HOSTILE + 2).to.beTrue()
						expect(p.longest <= 255).to.beTrue()
					end
				end

				for name, work in pairs(WORK) do run(fakePlayer("host"), name, work) end

				expect(table.Count(fired)).to.equal(table.Count(WORK))
			end
		},
		{
			name = "server_only 0, the commands' own rule: a guest starts nothing, an admin only the viewer's refresh and his shockwave, a superadmin everything",
			func = function()
				cvar({navmeshng_navboot_server_only = 0})

				for name, work in pairs(WORK) do
					run(fakePlayer("guest"), name, work)

					for _, args in ipairs(HOSTILE) do run(fakePlayer("guest"), name, args) end
				end

				expect(firedList()).to.equal("")

				for name, work in pairs(WORK) do
					run(fakePlayer("admin"), name, work)

					for _, args in ipairs(HOSTILE) do run(fakePlayer("admin"), name, args) end
				end

				expect(firedList()).to.equal("navmeshng_navshow_refresh navmeshng_navwave_now")
				fired = {}

				for name, work in pairs(WORK) do run(fakePlayer("super"), name, work) end

				expect(table.Count(fired)).to.equal(table.Count(WORK))
			end
		},
		{
			name = "a REAL player entity that is not an admin (a bot) starts nothing, with the server-only rule on or off",
			when = game.MaxPlayers() > player.GetCount(),
			func = function()
				local bot = player.CreateNextBot("t08_guest")
				expect(IsValid(bot)).to.beTrue()
				undo[#undo + 1] = function() if IsValid(bot) then bot:Kick("t08") end end
				expect(bot:IsAdmin()).to.beFalse()

				for _, rule in ipairs({1, 0}) do
					cvar({navmeshng_navboot_server_only = rule})

					for name, work in pairs(WORK) do
						run(bot, name, work)

						for _, args in ipairs(HOSTILE) do run(bot, name, args) end
					end
				end

				expect(firedList()).to.equal("")
			end
		},
		{
			name = "hostile arguments from someone who IS allowed: no command raises an error, none is swallowed by the fault guard, no chat line passes the engine's 255 bytes",
			func = function()
				cvar({navmeshng_navboot_server_only = 0})
				local faults = F.total

				for name in pairs(WORK) do
					for i, args in ipairs(HOSTILE) do
						for _, ply in ipairs({NULL, fakePlayer("super")}) do
							local ok, err = pcall(run, ply, name, args)
							expect(name .. " #" .. i .. ": " .. (ok and "ok" or tostring(err))).to.equal(name .. " #" .. i .. ": ok")

							if ply ~= NULL then expect(ply.longest <= 255).to.beTrue() end
						end
					end
				end

				expect(F.total).to.equal(faults)
			end
		},
		{
			name = "an unknown word never starts a generation, and `confirm` is needed to write, restore or delete",
			func = function()
				for _, args in ipairs({{"generat"}, {"generate", "replace", "now"}, {"replace"}, {"save"}, {"generate", "seed="}, {"generate", "seed=../x"}, {"generate", "-1"}}) do run(NULL, "navmeshng_nav_prepare", args) end

				stub(NSV, "PlanRestore", function() return {map = "t08", path = "maps/t08.nav", base = "b", manifest = "m", areas = 1, links = 0, spots = 0, ladders = 0} end)

				for _, args in ipairs({{}, {"confim"}, {"yes"}, {"confirm "}, {"-confirm"}}) do
					run(NULL, "navmeshng_nav_save", args)
					run(NULL, "navmeshng_nav_cleanup", args)
					run(NULL, "navmeshng_nav_restore", {"b", args[1]})
				end

				expect(firedList()).to.equal("")
			end
		},
		{
			name = "BUG: navmeshng_navboot_server_only protects at any value but 0 (2, true, yes, on): a value that is not exactly 1 opens the commands to the superadmins of the game",
			func = function()
				for _, v in ipairs({"2", "true", "yes", "on"}) do
					cvar({navmeshng_navboot_server_only = v})
					fired = {}
					run(fakePlayer("super"), "navmeshng_nav_save", {"confirm"})
					expect(v .. ": " .. firedList()).to.equal(v .. ": ")
				end
			end
		}
	}
})
