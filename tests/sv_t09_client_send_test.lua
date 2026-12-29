-- T09: what the server sends to the players, in the cases a real server meets: a player who joins during a run, a setting changed during a run, a player who leaves while the wave is prepared, the
-- chat line on a map with a long name. GLuaTest format, server realm. The players are made up; the production functions are the real ones, only the last step (net.Send, ChatPrint) is recorded.

local undo = {}

local function later(fn) undo[#undo + 1] = fn end

local function replace(t, k, v)
	local old = t[k]
	later(function() t[k] = old end)
	t[k] = v
end

local function setCvar(name, v)
	local cv = GetConVar(name)
	local old = cv:GetString()
	later(function() cv:SetString(old) end)
	cv:SetString(tostring(v))
end

local function fakePlayer(id, o)
	o = o or {}
	local p = {valid = true, said = {}}
	p.IsValid = function(self) return self.valid end
	p.UserID = function() return id end
	p.EntIndex = function() return id end
	p.IsBot = function() return false end
	p.IsPlayer = function() return true end
	p.IsAdmin = function() return o.admin == true end
	p.IsSuperAdmin = function() return o.admin == true end
	p.IsListenServerHost = function() return false end
	p.GetPos = function() return o.pos or Vector() end
	p.ChatPrint = function(self, text) self.said[#self.said + 1] = text end

	return p
end

-- the hooks of THIS addon on an event the engine really fires
local function fire(event, ...)
	for id, fn in pairs(hook.GetTable()[event] or {}) do
		if isstring(id) and id:lower():find("navmeshng", 1, true) then fn(...) end
	end
end

return ({
	groupName = "NavMeshNG what the server sends to the players (T09, server)",
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "a. a player who joins during a boot generation gets the bar at once: the events GMod really fires for a join are enough (GMod has no PlayerFullLoad event and nothing in the addon runs it: he waits for the next percent)",
			func = function()
				local NP = NavMeshNG.NavPrep
				expect(NP.Busy()).to.beFalse()
				local sent = {}
				local here = {fakePlayer(500)} -- a player who is there from the start: he has had the message of this percent
				replace(NP, "Humans", function() return here end)
				replace(NP, "NetSend", function(m, targets) for _, p in ipairs(targets) do sent[#sent + 1] = {p = p, m = m} end end)
				replace(NP, "Generate", function(opts) while true do opts.tick(1, 10, "sampling") coroutine.yield() end end)
				later(function() NP.Cancel() end)
				expect(NP.Start({everyone = true, newVersion = true, fromGen = 9}, function() end)).to.beTrue()

				expect(#sent).to.equal(1)
				expect(sent[1].m.newVersion).to.beTrue() -- why it runs (the tag of the bar), for those who are there and for those who join
				sent = {}

				local ply = fakePlayer(501)
				here = {here[1], ply}
				fire("PlayerInitialSpawn", ply, false)
				fire("PlayerSpawn", ply, false)
				fire("SetupMove", ply, {}, {IsForced = function() return false end})
				-- the ticks of the run that follow, still on the same percent: no message to anybody
				local job = NP.CurrentJob()
				job.sendAt = 0
				NP.SendProgress(job)
				expect(#sent).to.equal(1)
				expect(sent[1].p).to.equal(ply)
				expect(sent[1].m.state).to.equal(0)
				expect(sent[1].m.newVersion).to.beTrue()
				expect(sent[1].m.from).to.equal(9)
				expect(sent[1].m.to).to.equal(NP.GEN_VERSION)
			end
		},
		{
			name = "b. a player who was shown the running bar is always told its end, also when navmeshng_navboot_progress goes to 0 in the middle (else the bar stays on his screen until he leaves)",
			func = function()
				local NP = NavMeshNG.NavPrep
				local plain, last = fakePlayer(502), nil
				setCvar("navmeshng_navboot_server_only", 1)
				setCvar("navmeshng_navboot_progress", 1)
				replace(NP, "Humans", function() return {plain} end)
				replace(NP, "NetSend", function(m, targets) if table.HasValue(targets, plain) then last = m end end)

				local job = {progress = NavMeshNG.NavProgress.New(), sendAt = 0}
				job.progress:Update("sampling", 50, 100, 1)
				expect(NP.SendProgress(job, true)).to.beTrue()
				expect(last.state).to.equal(0)

				setCvar("navmeshng_navboot_progress", 0)
				job.progress:Finish(true, "")
				NP.SendProgress(job, true)
				expect(last.state).to.equal(1)
			end
		},
		{
			name = "c. the wave: when a player leaves while his paths are searched, the next player gets the paths from HIS own place, not from the place of the one who left",
			func = function()
				local NW = NavMeshNG.NavWave
				NW.Cancel()
				later(function() NW.Cancel() end)

				-- 400 squares of 100 u in a row, linked both ways: more than one step of the search
				local n, list = 400, {}

				for i = 1, n do
					local x = (i - 1) * 100
					local c = {[0] = Vector(x, 0, 0), Vector(x + 100, 0, 0), Vector(x + 100, 100, 0), Vector(x, 100, 0)}
					list[i] = {IsValid = function() return true end, GetID = function() return i end, GetCorner = function(_, k) return c[k] end, GetAdjacentAreas = function() return {list[i - 1] or list[i + 1], list[i + 1]} end}
				end

				replace(navmesh, "GetAllNavAreas", function() return list end)
				replace(navmesh, "GetNavAreaCount", function() return n end)
				replace(NavMeshNG, "SliceSeconds", function() return 0 end) -- one step of 64 areas a frame
				local timers = {}
				replace(NavMeshNG, "SafeTimer", function(name, _, reps, fn) timers[name] = {reps = reps, fn = fn} end)

				local first, second = fakePlayer(601, {pos = Vector(50, 50, 0)}), fakePlayer(602, {pos = Vector(n * 100 - 50, 50, 0)})
				expect(NW.Start({first, second})).to.beTrue()
				local build = timers.navmeshng_navwave_build.fn

				-- the mesh is read (64 areas a frame), then the first step of the search of the first player
				for _ = 1, math.ceil(n / 64) + 1 do build() end

				expect(NW.IsBuilding()).to.beTrue()
				expect(NW.Sending(first)).to.beTrue()
				first.valid = false

				local guard = 0

				while NW.IsBuilding() do
					build()
					guard = guard + 1
					if guard > 10000 then error("never finished") end
				end

				expect(timers.navmeshng_navwave_send_601).to.beNil()
				local t = timers.navmeshng_navwave_send_602
				expect(t).to.exist()

				local lengths = {}
				local realWrite = net.WriteUInt
				replace(NW, "Transmit", function() net.Abort() end)
				replace(net, "WriteUInt", function(v, bits) if bits == 9 then lengths[#lengths + 1] = v end return realWrite(v, bits) end)

				for _ = 1, t.reps do t.fn() end

				expect(#lengths).to.equal(n)
				expect(lengths[n]).to.equal(0) -- where the second player stands
				expect(lengths[1]).to.equal(511) -- 39 900 u away: no path within reach
			end
		},
		{
			name = "d. the chat line says the REAL file: a map name of more than 32 letters is not cut",
			func = function()
				local map = "rp_a_long_workshop_map_name_for_winter_v12b" -- 43
				local text = NavMeshNG.NavProgress.EndText({ok = true, areas = 12, saved = "saved", map = map})
				expect(text).to.contain("maps/" .. map .. ".nav")
				text = NavMeshNG.NavProgress.EndText({ok = true, areas = 12, saved = "failed", map = map})
				expect(text).to.contain("maps/" .. map .. ".nav")
			end
		},
		{
			name = "e. the chat line of a failure whose reason is long and holds accents is whole characters (a half letter shows as a box)",
			func = function()
				local text = NavMeshNG.NavProgress.EndText({ok = false, why = "x" .. string.rep("é", 200)})
				expect(isnumber(utf8.len(text))).to.beTrue() -- false, not nil, for a broken text
			end
		},
		{
			name = "f. the end line reaches the player as ONE chat message with the addon's prefix, under the engine's 255 bytes, for the longest line there is",
			func = function()
				local NPG, NP = NavMeshNG.NavProgress, NavMeshNG.NavPrep
				local p, gone = fakePlayer(503), fakePlayer(504)
				gone.valid = false

				for _, info in ipairs({
					{ok = true, areas = 262143, saved = "failed", map = string.rep("m", 64)},
					{ok = true, areas = 262143, saved = "saved", map = string.rep("m", 64)},
					{ok = false, why = string.rep("w ", 300)},
					{cancelled = true}
				}) do
					p.said = {}
					NP.ChatSend({gone, p}, NPG.EndText(info))
					expect(#p.said).to.equal(1)
					expect(p.said[1]:sub(1, 12)).to.equal("[NavMeshNG] ")
					expect(#p.said[1] < 255).to.beTrue()
				end

				expect(#gone.said).to.equal(0)
			end
		}
	}
})
