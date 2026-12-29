-- NAVSEP1 (2026-12-13): the base of the nav addon that it used to borrow from the soldier addon, now its own (lua/navmeshng/): the list of commands (sh_commands.lua), the fault guard, the chat
-- splitting, the pacing of the big net messages, the convar registry and its mirror for the soldier. GLuaTest format, server realm, one frame. (The settings channel and its checks, menu.lua and
-- sv_menu.lua, are on the branch navmeshng-ui: the main branch has no UI; this file was sv_navmeshngmenu_test.lua.)
-- Research read: (NAVSPLIT1 analysis)

local C
local made = {}

local function admin(isAdmin)
	return {IsValid = function() return true end, IsSuperAdmin = function() return isAdmin end, IsListenServerHost = function() return false end, Nick = function() return "tester" end}
end

local function restore()
	for i = #made, 1, -1 do made[i]() end

	made = {}
end

return ({
	groupName = "NavMeshNG base: commands list, fault guard, chat, pacing (NAVSEP1, server)",
	beforeAll = function()
		C = NavMeshNG.Commands
	end,
	afterEach = function()
		restore()
	end,
	cases = {
		{
			name = "the list of commands: every console command a nav file registers has its entry (title, description, what you see); there is no entry for a window that does not exist on this branch",
			func = function()
				local files = {}

				if not NavMeshNG.LISTS then NavMeshNG.Include("navmeshng/files.lua") end

				for _, kind in ipairs({"core", "shared", "client", "server"}) do
					for _, entry in ipairs(NavMeshNG.LISTS[kind] or {}) do
						if entry:find("%.lua$") then files[#files + 1] = entry end
					end
				end

				for _, f in pairs(NavMeshNG.FILES) do files[#files + 1] = "navmeshng/navgen/" .. f end

				files[#files + 1] = "navmeshng/navgen/sv_navgen_attrs.lua"
				files[#files + 1] = "navmeshng/navgen/sv_navgen_quality.lua"

				local found, missing = 0, {}

				for _, path in ipairs(files) do
					local text = NavMeshNG.Read(path) or ""

					for name in text:gmatch("concommand%.Add%(%s*\"(navmeshng_[%w_]+)\"") do
						found = found + 1

						if not C.BY_NAME[name] then missing[#missing + 1] = name .. " (" .. path .. ")" end
					end
				end

				expect(found >= 10).to.beTrue()
				expect(table.concat(missing, ", ")).to.equal("")

				for _, e in ipairs(C.LIST) do
					expect(isstring(e.title) and #e.title > 0).to.beTrue()
					expect(isstring(e.desc) and #e.desc > 10).to.beTrue()
					expect(isstring(e.sees) and #e.sees > 0).to.beTrue()
				end

				expect(C.BY_NAME.navmeshng_navgui).to.beNil() -- the Navigation window is on the branch navmeshng-ui
				expect(C.BY_NAME.navmeshng).to.beNil()
			end
		},
		{
			name = "the fault guard: a failing function is reported once, the caller goes on; Entry and Hook never throw; a timer that fails 10 times in a row is paused",
			func = function()
				local F = NavMeshNG.Fault
				local told = {}
				local realNoHalt = ErrorNoHalt
				ErrorNoHalt = function(...) told[#told + 1] = table.concat({...}, "") end
				made[#made + 1] = function() ErrorNoHalt = realNoHalt F.Reset() end
				F.Reset()

				local function bad() error("boom") end
				local ok = F.Call("test where", bad)
				expect(ok).to.beFalse()
				expect(#told).to.equal(1)
				expect(told[1]).to.contain("[NavMeshNG] test where")
				F.Call("test where", bad)
				expect(#told).to.equal(1) -- the same error is not told again at the second time

				local guarded = F.Entry("test entry", function() error("again") end)
				expect(pcall(guarded)).to.beTrue()

				local now = 0
				local realNow = F.Now
				F.Now = function() return now end
				made[#made + 1] = function() F.Now = realNow timer.Remove("navmeshng_test_timer") end
				local fn = F.SafeTimer("navmeshng_test_timer", 3600, 1, function() error("tick") end)

				for _ = 1, F.TIMER_BAN_AFTER do pcall(fn) end

				expect(F.timers.navmeshng_test_timer.bans).to.equal(1)
			end
		},
		{
			name = "the chat splitting: no piece is longer than 200 bytes, the pieces make the text again, a multi-byte letter is never cut",
			func = function()
				local text = string.rep("é mot ", 120)
				local pieces = NavMeshNG.Chat.Split(text)
				expect(#pieces > 1).to.beTrue()

				for _, p in ipairs(pieces) do
					expect(#p <= NavMeshNG.Chat.MAX).to.beTrue()
					expect(utf8.len(p)).to.exist()
				end

				expect(string.Trim((table.concat(pieces, " "):gsub("%s+", " ")))).to.equal(string.Trim((text:gsub("%s+", " "))))
			end
		},
		{
			name = "a file in pieces: PieceReader gives back the bytes once all are there; no piece = there is none; one lost or out of order gives nothing",
			func = function()
				local read = NavMeshNG.PieceReader()
				expect((read(0, 3, "ab"))).to.beFalse()
				expect((read(1, 3, "cd"))).to.beFalse()
				local done, bytes = read(2, 3, "e")
				expect(done).to.beTrue()
				expect(bytes).to.equal("abcde")

				expect((read(1, 2, "x"))).to.beFalse() -- no beginning
				expect((read(0, 3, "ab"))).to.beFalse()
				expect((read(2, 3, "e"))).to.beFalse() -- the middle one lost
				expect((read(1, 3, "cd"))).to.beFalse() -- and nothing of it is kept

				done, bytes = read(0, 0, "")
				expect(done).to.beTrue()
				expect(bytes).to.beNil()
			end
		},
		{
			name = "AddCvar mirrors to the soldier addon when it is there (NavMeshNG.Cvar reads it, NavMeshNG.ADOPTED names it) without putting it in the soldier's own registry; ForgetCvar takes it out of both",
			func = function()
				local name = "navmeshng_navsep_probe"
				made[#made + 1] = function() GetConVar(name):SetString("7") NavMeshNG.ForgetCvar(name) end
				NavMeshNG.AddCvar(name, "7", "NAVSEP1 test: a setting made for this case")
				GetConVar(name):SetString("7")
				expect(NavMeshNG.Cvar(name)).to.equal(7)

				if NavMeshNG and NavMeshNG.ADOPTED then
					expect(NavMeshNG.ADOPTED[name]).to.exist()
					expect(NavMeshNG.Cvar(name)).to.equal(7)

					for _, d in ipairs(NavMeshNG.CONVARS) do expect(d[1] ~= name).to.beTrue() end
				end

				GetConVar(name):SetString("9")
				expect(NavMeshNG.Cvar(name)).to.equal(9)
				expect(NavMeshNG.Cvar(name)).to.equal(9)
			end
		}
	}
})
