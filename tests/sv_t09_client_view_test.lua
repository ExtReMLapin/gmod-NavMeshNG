-- T09: what a PLAYER sees (the progress bar, the shockwave, the navmesh viewer), run without a game client. GLuaTest format, server realm.
-- The production files of the client are loaded for real, through the real autorun, in a sandbox that plays the client: only the files the server sent with AddCSLuaFile exist there, and the engine's
-- screen (draw, surface, render), clock, hooks and convars are recorders. The messages are the real ones: what the server's code writes with net.Write* is recorded with its type and its number of
-- bits, then read back by the client's own net.Receive functions; a read that does not match the write (type, bits, order, too many, too few) is an error.
-- What only a real client shows (pixels, frame time, what the engine does with a replicated convar) is in tests/jobs/t09_client_live_job.lua.

local undo = {}

local function later(fn) undo[#undo + 1] = fn end

local function replace(t, k, v)
	local old = t[k]
	later(function() t[k] = old end)
	t[k] = v
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The wire: the server's writes recorded, then read back by the client

local function record(fn)
	local msgs, cur = {}, nil

	local function op(kind, v, bits)
		cur.ops[#cur.ops + 1] = {kind = kind, v = v, bits = bits}
	end

	local real = {}

	for _, k in ipairs({"Start", "WriteUInt", "WriteInt", "WriteBool", "WriteString", "WriteData", "Send", "Broadcast"}) do real[k] = net[k] end

	net.Start = function(name) cur = {name = name, ops = {}} return true end
	net.WriteUInt = function(v, bits)
		if v ~= math.floor(v) or v < 0 or v >= 2 ^ bits then error("WriteUInt(" .. tostring(v) .. ", " .. bits .. ") does not fit") end

		op("UInt", v, bits)
	end
	net.WriteInt = function(v, bits)
		if v ~= math.floor(v) or v < -2 ^ (bits - 1) or v >= 2 ^ (bits - 1) then error("WriteInt(" .. tostring(v) .. ", " .. bits .. ") does not fit") end

		op("Int", v, bits)
	end
	net.WriteBool = function(v) op("Bool", v and true or false) end
	net.WriteString = function(v) op("String", v) end
	net.WriteData = function(v, n) if n > 0 then op("Data", string.sub(v, 1, n), n) end end -- no byte, nothing on the wire
	net.Send = function(to) cur.to = to msgs[#msgs + 1] = cur cur = nil end
	net.Broadcast = function() net.Send("all") end

	local ok, err = pcall(fn)

	for k, f in pairs(real) do net[k] = f end

	if not ok then error(err, 0) end

	return msgs
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The client

-- what the server sends: the real autorun with SERVER on, its includes and its AddCSLuaFile recorded (files.lua is the only file it runs)
local function sentFiles()
	local sent = {["autorun/navmeshng_init.lua"] = true}
	local env = {CLIENT = false, SERVER = true}

	env.AddCSLuaFile = function(path) if path then sent[path] = true end end
	env.include = function(path)
		if path == "navmeshng/files.lua" then
			local fn = CompileString(NavMeshNG.Read(path), path)
			setfenv(fn, env)
			fn()
			env.NavMeshNG.Include = function() end
			env.NavMeshNG.Require = function() end
		end
	end
	setmetatable(env, {__index = function(_, k) if k ~= "NavMeshNG" then return _G[k] end end})

	local fn = CompileString(NavMeshNG.Read("autorun/navmeshng_init.lua"), "autorun/navmeshng_init.lua")
	setfenv(fn, env)
	fn()

	return sent
end

-- opts.convars = {name = number}: convars of the server this client sees too (the host of a listen server shares them)
local function newClient(opts)
	opts = opts or {}
	local C = {now = 100, changed = {}, hooks = {}, receivers = {}, convars = {}, errors = {}, asked = {}, quads = {}, lines = 0, texts = {}, rects = {}, boxes = {}, missing = {}, timers = {}}
	local sent = sentFiles()
	local env = {CLIENT = true, SERVER = false}
	C.env, C.sent = env, sent

	setmetatable(env, {__index = function(_, k) if k ~= "NavMeshNG" then return _G[k] end end})

	local function convar(name, value)
		local c = {value = tostring(value)}

		function c:GetInt() return math.floor(tonumber(self.value) or 0) end
		function c:GetFloat() return tonumber(self.value) or 0 end
		function c:GetBool() return (tonumber(self.value) or 0) ~= 0 end
		function c:GetString() return self.value end
		C.convars[name] = c

		return c
	end

	for name, v in pairs(opts.convars or {}) do convar(name, v) end

	env.CreateClientConVar = function(name, default) return C.convars[name] or convar(name, default) end
	env.CreateConVar = env.CreateClientConVar
	env.GetConVar = function(name) return C.convars[name] end
	env.include = function(path)
		if not sent[path] then C.missing[#C.missing + 1] = path error("the server never sent " .. path) end

		local fn = CompileString(NavMeshNG.Read(path), path)
		setfenv(fn, env)

		return fn()
	end
	env.file = setmetatable({Exists = function(path, where) return where == "LUA" and sent[path] == true end}, {__index = file})
	env.hook = {
		Add = function(ev, id, fn) C.hooks[ev] = C.hooks[ev] or {} C.hooks[ev][id] = fn end,
		Remove = function(ev, id) if C.hooks[ev] then C.hooks[ev][id] = nil end end,
		Run = function() end,
		GetTable = function() return C.hooks end
	}
	env.cvars = {AddChangeCallback = function(name, fn) C.changed[name] = fn end, RemoveChangeCallback = function() end}
	env.timer = {Create = function(n, _, _, fn) C.timers[n] = fn end, Simple = function() end, Remove = function(n) C.timers[n] = nil end, Exists = function(n) return C.timers[n] ~= nil end}
	env.ErrorNoHalt = function(...) C.errors[#C.errors + 1] = table.concat({...}, "") end
	env.print = function() end
	env.RealTime = function() return C.now end
	env.ScrW = function() return 1280 end
	env.ScrH = function() return 720 end
	env.EyePos = function() return C.eye or Vector(-500, 50, 64) end
	env.EyeAngles = function() return C.angles or Angle(0, 0, 0) end
	env.LocalPlayer = function() return {IsValid = function() return true end, GetFOV = function() return 90 end, GetPos = function() return C.eye or Vector(-500, 50, 0) end,
		IsSuperAdmin = function() return opts.super == true end} end
	env.input = {LookupBinding = function() return "f1" end}
	env.GAMEMODE = {IsSandboxDerived = true}
	env.GetGlobalBool = function(_, default) return default end -- nothing received from the server yet
	env.CreateMaterial = function() return {} end

	-- the reader of the wire
	local reading

	local function take(kind, bits)
		reading.at = reading.at + 1
		local o = reading.ops[reading.at]

		if not o then error("the client reads past the end of the message") end
		if o.kind ~= kind or o.bits ~= bits then error("the client reads " .. kind .. " " .. tostring(bits) .. ", the server wrote " .. o.kind .. " " .. tostring(o.bits)) end

		return o.v
	end

	env.net = {
		Receive = function(name, fn) C.receivers[name] = fn end,
		ReadUInt = function(bits) return take("UInt", bits) end,
		ReadInt = function(bits) return take("Int", bits) end,
		ReadBool = function() return take("Bool") end,
		ReadString = function() return take("String") end,
		ReadData = function(n) return take("Data", n) end,
		Start = function(name) C.asked[#C.asked + 1] = name end,
		WriteBool = function() end,
		SendToServer = function() end
	}

	-- partial = true: a client that ignores a message may leave it unread
	function C.deliver(msgs, partial)
		for _, m in ipairs(msgs) do
			local fn = C.receivers[m.name]

			if not fn then error("the client has no receiver for " .. m.name) end

			reading = {ops = m.ops, at = 0}
			fn(#m.ops, nil)

			if not partial and reading.at ~= #m.ops then error("the client left " .. (#m.ops - reading.at) .. " values unread") end
		end
	end

	-- the screen
	local color

	env.surface = {
		CreateFont = function() end,
		SetFont = function() end,
		GetTextSize = function(text) return #text * 6, 13 end,
		SetDrawColor = function(r, g, b) if istable(r) then color = {r = r.r, g = r.g, b = r.b} else color = {r = r, g = g, b = b} end end,
		DrawRect = function(x, y, w, h) C.rects[#C.rects + 1] = {x = x, y = y, w = w, h = h, r = color.r, g = color.g, b = color.b} end
	}
	env.draw = {
		RoundedBox = function(_, x, y, w, h) C.boxes[#C.boxes + 1] = {x = x, y = y, w = w, h = h} end,
		SimpleText = function(text) C.texts[#C.texts + 1] = text end
	}
	env.render = {
		SetColorMaterial = function() end,
		SetMaterial = function() end,
		CullMode = function(mode) C.cull = mode end,
		DrawQuad = function(a, b, c, _, col) C.quads[#C.quads + 1] = {x = (a.x + b.x) / 2, y = (a.y + c.y) / 2, z = a.z, r = col.r, g = col.g, b = col.b, a = col.a} end,
		DrawLine = function() C.lines = C.lines + 1 end
	}
	env.MATERIAL_CULLMODE_CCW, env.MATERIAL_CULLMODE_NONE, env.MATERIAL_QUADS, env.MATERIAL_LINES = 0, 2, 7, 1

	-- one frame of an event
	function C.frame(ev, ...)
		C.quads, C.lines, C.texts, C.rects, C.boxes = {}, 0, {}, {}, {}

		local run = {}

		for id, fn in pairs(C.hooks[ev] or {}) do run[id] = fn end
		for _, fn in pairs(run) do fn(...) end
	end

	function C.count(ev) return table.Count(C.hooks[ev] or {}) end

	env.include("autorun/navmeshng_init.lua")

	return C
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The server side of a wave or of the viewer: a made-up mesh, a made-up admin, the timers run by hand

local function player1(x, y)
	return {IsValid = function() return true end, UserID = function() return 9001 end, IsAdmin = function() return true end, IsSuperAdmin = function() return true end,
		IsListenServerHost = function() return false end, GetPos = function() return Vector(x or 50, y or 50, 0) end}
end

-- areas = {{x, y, size, z, links = {numbers}}...}: x, y = the low corner
local function useMesh(areas)
	local list = {}

	for i, a in ipairs(areas) do
		local x, y, s, z = a[1], a[2], a[3], a[4] or 0
		local corners = {[0] = Vector(x, y, z), Vector(x + s, y, z), Vector(x + s, y + s, z), Vector(x, y + s, z)}
		local o = {}
		o.IsValid = function() return true end
		o.GetID = function() return 7000 + i end
		o.GetCorner = function(_, c) return corners[c] end
		o.GetAdjacentAreas = function()
			local out = {}

			for _, j in ipairs(a.links or {}) do out[#out + 1] = list[j] end

			return out
		end
		o.HasAttributes = function(_, f) return bit.band(a.flags or 0, f) ~= 0 end
		o.GetAttributes = function() return a.flags or 0 end
		o.IsBlocked = function() return a.blocked == true end
		o.GetLadders = function() return a.ladders or {} end
		o.IsConnected = function(_, other) return table.HasValue(o:GetAdjacentAreas(), other) end
		o.GetCenter = function() return Vector(x + s / 2, y + s / 2, z) end
		o.GetClosestPointOnArea = function(_, p) return Vector(math.Clamp(p.x, x, x + s), math.Clamp(p.y, y, y + s), z) end
		list[i] = o
	end

	replace(navmesh, "GetAllNavAreas", function() return list end)
	replace(navmesh, "GetNavAreaCount", function() return #list end)
	replace(NavMeshNG.NavShow, "MapLadders", function() return {} end) -- nor are the ladders of the map this map's (those another file made go away at the next frame only)
end

-- a row of n squares of 100 u along +x, linked both ways, then one square beside the first with no link (behind a wall)
local function row(n)
	local areas = {}

	for i = 1, n do areas[i] = {(i - 1) * 100, 0, 100, links = {i > 1 and i - 1 or nil}} end
	for i = 1, n - 1 do table.insert(areas[i].links, i + 1) end

	areas[n + 1] = {200, 150, 100, links = {}}

	return areas
end

local function sendWave(ply)
	local NW = NavMeshNG.NavWave

	return record(function()
		local timers = {}
		local real = NavMeshNG.SafeTimer
		NavMeshNG.SafeTimer = function(name, _, reps, fn) timers[name] = {reps = reps, fn = fn} end

		local ok, err = pcall(function()
			if not NW.Start({ply}) then error("the wave did not start") end

			local guard = 0

			while NW.IsBuilding() do
				timers["navmeshng_navwave_build"].fn()
				guard = guard + 1
				if guard > 100000 then error("the snapshot never ended") end
			end

			local t = timers["navmeshng_navwave_send_9001"]

			for _ = 1, t.reps do t.fn() end
		end)

		NavMeshNG.SafeTimer = real
		NW.Cancel()

		if not ok then error(err, 0) end
	end)
end

local WAVE = "PostDrawTranslucentRenderables"

local function bar(phase, pct, state, share)
	return record(function() NavMeshNG.NavPrep.NetSend({phase = phase, pct = pct, state = state, share = share}, {player1()}) end)
end

-- a client that has the live mesh; steps = only that many batches of the send, then done() gives the rest
local function liveView(areas, steps)
	if areas then useMesh(areas) end

	local NS, t = NavMeshNG.NavShow, nil
	NS.lastPlayer = player1()
	replace(NavMeshNG, "SafeTimer", function(name, _, reps, fn) if name:find("send", 1, true) then t = {reps = reps, fn = fn} end end)

	local function run(n) return record(function() for _ = 1, n do t.fn() end end) end

	local ok, why = NS.Send(NS.lastPlayer)
	if not ok then error(why) end

	local C = newClient({convars = {navmeshng_navshow = 1, navmeshng_navshow_radius = 2450, navmeshng_navshow_max_draw = 1500, navmeshng_navshow_lift = 4, navmeshng_navshow_fast = 0}})
	C.eye = Vector(50, 50, 0)
	C.deliver(run(steps or t.reps))

	return NS, C, nil, function() return run(t.reps - steps) end
end

-- the server looks at the whole mesh once: what it sends
local function look(NS)
	return record(function() for _ = 1, 5 do NS.Watch() end end)
end

-- the links the client draws
local function shown(V)
	local out = {}

	for k = 1, V.L.n do
		if V.L.i[k] ~= V.L.j[k] then out[#out + 1] = V.L.i[k] .. ">" .. V.L.j[k] .. (V.L.one[k] and " one" or "") end
	end

	table.sort(out)

	return table.concat(out, ", ")
end

local function ladderOf(l, low, high)
	local all = navmesh.GetAllNavAreas()
	l.GetID = function() return 3 end
	l.IsValid = function() return true end
	l.GetBottom = function() return Vector(150, 120, 0) end
	l.GetTop = function() return Vector(150, 120, 200) end
	l.GetNormal = function() return Vector(0, -1, 0) end
	l.GetWidth = function() return 32 end
	l.GetBottomArea = function() return all[low] end
	l.GetTopForwardArea = function() return all[high] end
	for _, f in ipairs({"GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}) do l[f] = function() return NULL end end
end

local function noErrors(C)
	expect(table.concat(C.errors, " | ")).to.equal("")
end

return ({
	groupName = "NavMeshNG client view: bar, shockwave, viewer (T09, client files in a sandbox)",
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		NavMeshNG.NavShow.holders = setmetatable({}, {__mode = "k"}) -- the made-up players of this file, else the next file counts them until the memory is collected

		undo = {}
	end,
	cases = {
		{
			name = "a. a client that has ONLY the files the server sent loads the addon: the bar, the viewer and the wave are there, no error, and no drawing or think hook before a message",
			func = function()
				local C = newClient()
				local N = C.env.NavMeshNG
				expect(table.concat(C.missing, ", ")).to.equal("")
				expect(N ~= NavMeshNG).to.beTrue() -- its own table, not the server's
				expect(N.NavProgressView).to.exist()
				expect(N.NavShowView).to.exist()
				expect(N.NavWaveView).to.exist()

				for _, path in ipairs(NavMeshNG.LISTS.client) do expect(C.sent[path]).to.beTrue() end

				for ev, list in pairs(C.hooks) do
					-- the two events of the Q menu register a panel: they draw and think nothing
					if ev ~= "InitPostEntity" and ev ~= "AddToolMenuCategories" and ev ~= "PopulateToolMenu" then expect(table.Count(list)).to.equal(0) end
				end

				-- every message a server file declares has its receiver on the client
				for _, name in ipairs({"navmeshng_navprep_progress", "navmeshng_navshow", "navmeshng_navwave", "navmeshng_zones_data"}) do expect(C.receivers[name]).to.exist() end

				noErrors(C)
			end
		},
		{
			name = "b. the bar: the first message puts it on the screen, at the top centre, with the title and a fill of the percent; it follows the next messages",
			func = function()
				local C = newClient()
				C.deliver(bar("sampling", 37, 0))
				expect(C.count("HUDPaint")).to.equal(1)
				C.frame("HUDPaint")
				expect(#C.boxes).to.equal(1)
				local b = C.boxes[1]
				expect(b.x + b.w / 2).to.equal(640) -- the middle of 1280
				expect(b.y).to.beBetween(0, 40)
				expect(#C.texts).to.equal(1)
				expect(C.texts[1]).to.equal("Navmesh: Sampling...  37 %")
				expect(#C.rects).to.equal(2)
				local back, fill = C.rects[1], C.rects[2]
				expect(fill.x).to.equal(back.x)
				expect(fill.w / back.w).to.beBetween(0.36, 0.38)
				expect(back.x >= b.x and back.x + back.w <= b.x + b.w).to.beTrue()

				C.deliver(bar("areas", 80, 0))
				C.frame("HUDPaint")
				expect(C.count("HUDPaint")).to.equal(1)
				expect(C.texts[1]).to.equal("Navmesh: Creating the areas...  80 %")
				expect(C.rects[2].w / C.rects[1].w).to.beBetween(0.79, 0.81)
				noErrors(C)
			end
		},
		{
			name = "b3. the second bar: thinner, under the first and inside the box, filled by the share of the step, with no text of its own; hidden when the step has no share and once the run is over",
			func = function()
				for _, super in ipairs({false, true}) do
					local C = newClient({super = super})
					C.deliver(bar("rectangles", 37, 0, 60))
					C.frame("HUDPaint")
					expect(#C.texts).to.equal(super and 2 or 1)
					expect(C.texts[1]).to.equal("Navmesh: Rectangles...  37 %")
					expect(#C.rects).to.equal(4)
					local b, back, under, fill = C.boxes[1], C.rects[1], C.rects[3], C.rects[4]
					expect(under.x).to.equal(back.x)
					expect(under.w).to.equal(back.w)
					expect(under.y >= back.y + back.h).to.beTrue()
					expect(under.y + under.h <= b.y + b.h).to.beTrue()
					expect(under.h < back.h).to.beTrue()
					expect(fill.x == under.x and fill.y == under.y and fill.h == under.h).to.beTrue()
					expect(fill.w / under.w).to.beBetween(0.59, 0.61)

					C.deliver(bar("links", 38, 0, 0)) -- the next step
					C.frame("HUDPaint")
					expect(#C.rects).to.equal(4)
					expect(C.rects[4].w).to.equal(0)

					C.deliver(bar("saving", 39, 0, NavMeshNG.NavProgress.NO_SHARE))
					C.frame("HUDPaint")
					expect(#C.rects).to.equal(2)

					for state = 1, 2 do
						C.deliver(bar("rooms", 100, state, 50))
						C.frame("HUDPaint")
						expect(#C.rects).to.equal(2)
					end

					noErrors(C)
				end
			end
		},
		{
			name = "b2. under the bar, a super admin reads where to turn the automatic generation off, inside the box, with their own key; another player does not, and it goes with the end of the run",
			func = function()
				local C = newClient({super = true})
				C.deliver(bar("sampling", 37, 0))
				C.frame("HUDPaint")
				expect(#C.texts).to.equal(2)
				expect(C.texts[2]).to.equal("Automatic generation can be turned off: F1 > Utilities > NavMeshNG")
				expect(C.boxes[1].w >= #C.texts[2] * 6 + 20).to.beTrue()
				expect(C.boxes[1].h > 46).to.beTrue()
				C.deliver(bar("hiding", 100, 1))
				C.frame("HUDPaint")
				expect(#C.texts).to.equal(1)
				noErrors(C)

				C = newClient()
				C.deliver(bar("sampling", 37, 0))
				C.frame("HUDPaint")
				expect(#C.texts).to.equal(1)
			end
		},
		{
			name = "c. the end of the bar: full and green for 3 s, then the hook is gone; a failure is red; a run that is still going never times out",
			func = function()
				local C = newClient()
				C.deliver(bar("areas", 99, 0))
				C.now = C.now + 600 -- ten minutes on the same percent
				C.frame("HUDPaint")
				expect(C.texts[1]).to.contain("99 %")

				C.deliver(bar("hiding", 100, 1))
				C.now = C.now + 2.9
				C.frame("HUDPaint")
				expect(C.texts[1]).to.equal("Navmesh: done")
				local fill = C.rects[2]
				expect(fill.w).to.equal(C.rects[1].w)
				expect(fill.g > fill.r and fill.g > fill.b).to.beTrue()
				C.now = C.now + 0.2
				C.frame("HUDPaint")
				expect(#C.boxes).to.equal(0)
				expect(C.count("HUDPaint")).to.equal(0)

				C.deliver(bar("sampling", 12, 2))
				C.frame("HUDPaint")
				expect(C.texts[1]).to.equal("Navmesh: failed")
				expect(C.rects[2].r > C.rects[2].g).to.beTrue()
				noErrors(C)
			end
		},
		{
			name = "d. a second run while the finished bar lingers (the fine grid refused, then the coarse one) takes the bar over: it does not vanish 3 s after the FIRST end",
			func = function()
				local C = newClient()
				C.deliver(bar("sampling", 5, 2))
				C.now = C.now + 1
				C.deliver(bar("sampling", 0, 0))
				C.now = C.now + 5
				C.frame("HUDPaint")
				expect(C.texts[1]).to.equal("Navmesh: Sampling...  0 %")
				expect(C.count("HUDPaint")).to.equal(1)
			end
		},
		{
			name = "e. navmeshng_navprep_progress 0 on the client: no hook, nothing drawn",
			func = function()
				local C = newClient()
				C.convars.navmeshng_navprep_progress.value = "0"
				C.deliver(bar("sampling", 37, 0))
				expect(C.count("HUDPaint")).to.equal(0)
			end
		},
		{
			name = "f. navmeshng_navprep_progress set to 0 WHILE the bar is shown hides it (its help text: 0 = hidden on this client)",
			func = function()
				local C = newClient()
				C.deliver(bar("sampling", 37, 0))
				C.convars.navmeshng_navprep_progress.value = "0"
				C.deliver(bar("sampling", 38, 0))
				C.frame("HUDPaint")
				expect(#C.boxes).to.equal(0)
				expect(#C.texts).to.equal(0)
				expect(C.count("HUDPaint")).to.equal(0)

				-- back to 1 during the run: the next message shows it again
				C.convars.navmeshng_navprep_progress.value = "1"
				C.deliver(bar("sampling", 39, 0))
				C.frame("HUDPaint")
				expect(C.texts[1]).to.equal("Navmesh: Sampling...  39 %")
			end
		},
		{
			name = "g. the wave from the server's areas to the client's screen: orange at the front, cyan behind, dark ahead, never an area with no path; the culling is given back; at the end nothing stays",
			func = function()
				useMesh(row(60))
				local msgs = sendWave(player1())
				local C = newClient()
				C.deliver(msgs)
				local V = C.env.NavMeshNG.NavWaveView
				expect(V.Active()).to.beTrue()
				expect(C.count(WAVE)).to.equal(1)
				C.frame(WAVE, false, false) -- the index is built, the clock starts
				C.now = C.now + 1 -- the front is 1500 u away
				C.frame(WAVE, false, true)
				expect(#C.quads).to.equal(0) -- not in the 3D skybox
				C.frame(WAVE, false, false)
				expect(#C.quads > 10).to.beTrue()
				expect(C.cull).to.equal(C.env.MATERIAL_CULLMODE_CCW)

				local front, trail = 0, 0

				for _, q in ipairs(C.quads) do
					local d = q.x - 50 -- the path from the first area: a straight row
					expect(d <= 1500 + 120 + 20).to.beTrue() -- the lead, and the 20 u of a bucket
					expect(q.y).to.equal(50) -- never the area behind the wall (its middle is at y 200)
					expect(q.z).to.equal(4) -- the lift

					if q.r == 255 then
						front = front + 1
						expect(d >= 1500 - 60 - 20).to.beTrue()
					else
						trail = trail + 1
						expect(q.b).to.equal(255)
					end
				end

				expect(front >= 1).to.beTrue()
				expect(trail > 5).to.beTrue()

				C.now = C.now + 10
				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(0)
				expect(V.Active()).to.beFalse()
				expect(C.count(WAVE)).to.equal(0)
				noErrors(C)
			end
		},
		{
			name = "h. only what is in view is drawn: with the back turned to the mesh, nothing",
			func = function()
				useMesh(row(60))
				local msgs = sendWave(player1())
				local C = newClient()
				C.angles = Angle(0, 180, 0)
				C.deliver(msgs)
				C.frame(WAVE, false, false)
				C.now = C.now + 1
				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(0)
				C.angles = Angle(0, 0, 0)
				C.frame(WAVE, false, false)
				expect(#C.quads > 10).to.beTrue()
			end
		},
		{
			name = "i. navmeshng_navwave_enable 0: the messages are ignored, no hook, nothing kept",
			func = function()
				useMesh(row(20))
				local msgs = sendWave(player1())
				local C = newClient()
				C.convars.navmeshng_navwave_enable.value = "0"
				C.deliver(msgs, true)
				expect(C.env.NavMeshNG.NavWaveView.Active()).to.beFalse()
				expect(C.count(WAVE)).to.equal(0)
				noErrors(C)
			end
		},
		{
			name = "j. a second mesh sent during a wave replaces the first one: the old areas are gone, one hook",
			func = function()
				local C = newClient()
				useMesh(row(60))
				C.deliver(sendWave(player1()))
				C.frame(WAVE, false, false)
				C.now = C.now + 0.5
				useMesh({{0, 0, 100, 50, links = {2}}, {100, 0, 100, 50, links = {1}}})
				C.deliver(sendWave(player1()))
				expect(C.count(WAVE)).to.equal(1)
				C.frame(WAVE, false, false)
				C.now = C.now + 0.1
				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(2)

				for _, q in ipairs(C.quads) do expect(q.z).to.equal(54) end

				noErrors(C)
			end
		},
		{
			name = "k. a dense mesh seen from above: exactly MAX_DRAWN areas are drawn, the newest ones (the front is there)",
			func = function()
				local side, areas = 80, {}

				for i = 0, side * side - 1 do
					local x, y = i % side, math.floor(i / side)
					local links = {}

					if x > 0 then links[#links + 1] = i end
					if x < side - 1 then links[#links + 1] = i + 2 end
					if y > 0 then links[#links + 1] = i + 1 - side end
					if y < side - 1 then links[#links + 1] = i + 1 + side end

					areas[i + 1] = {x * 25, y * 25, 25, links = links}
				end

				useMesh(areas)
				local msgs = sendWave(player1(5, 5))
				local C = newClient()
				C.eye, C.angles = Vector(1000, 1000, 6000), Angle(90, 0, 0)
				C.deliver(msgs)

				-- the index of a big mesh takes a few frames; the clock of the wave starts after it (the front is on the first area: one square or a few)
				local guard = 0

				repeat
					C.frame(WAVE, false, false)
					guard = guard + 1
				until #C.quads > 0 or guard > 1000

				C.now = C.now + 1
				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(C.env.NavMeshNG.NavWaveModel.MAX_DRAWN)

				local front = 0

				for _, q in ipairs(C.quads) do if q.r == 255 then front = front + 1 end end

				expect(front > 50).to.beTrue()
				noErrors(C)
			end
		},
		{
			name = "l. the viewer on the host of a listen server: the areas and the links that arrive are the server's mesh, and they are drawn",
			func = function()
				useMesh(row(30))
				local snap = NavMeshNG.NavShow.Snapshot()
				local msgs = record(function()
					local t
					local real = NavMeshNG.SafeTimer
					NavMeshNG.SafeTimer = function(_, _, reps, fn) t = {reps = reps, fn = fn} end
					local ok, why = NavMeshNG.NavShow.Send(player1())
					NavMeshNG.SafeTimer = real

					if not ok then error(why) end

					for _ = 1, t.reps do t.fn() end
				end)

				local C = newClient({convars = {navmeshng_navshow = 1, navmeshng_navshow_radius = 2450, navmeshng_navshow_max_draw = 1500, navmeshng_navshow_lift = 4, navmeshng_navshow_fast = 0}})
				C.eye = Vector(50, 50, 0)
				C.deliver(msgs)
				local V = C.env.NavMeshNG.NavShowView
				expect(V.S.n).to.equal(snap.n)
				expect(V.L.n).to.equal(snap.links.n)

				for i = 1, snap.n do
					expect(V.S.x0[i]).to.equal(snap.x0[i])
					expect(V.S.y1[i]).to.equal(snap.y1[i])
				end

				for k = 1, snap.links.n do
					expect(V.L.i[k]).to.equal(snap.links.i[k])
					expect(V.L.j[k]).to.equal(snap.links.j[k])
				end

				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(snap.n) -- the blocks within 2450 u reach the end of the row

				C.convars.navmeshng_navshow_radius.value = "900"
				C.now = C.now + 1
				C.frame(WAVE, false, false)
				local far = 0
				for _, q in ipairs(C.quads) do far = math.max(far, q.x) end
				expect(far >= 900 and far < 900 + 2 * 512).to.beTrue() -- and no further than the block at the edge of the distance
				C.convars.navmeshng_navshow.value = "0"
				C.frame(WAVE, false, false)
				expect(C.count(WAVE)).to.equal(0)
				noErrors(C)
			end
		},
		{
			name = "l1. the viewer: an area has the colour of what it is (crouched, stairs, blocked, over a deep drop), a ladder is drawn with a line to the floor at each of its ends (owner, 2026-12-29)",
			func = function()
				local ladder = {}
				local areas = {{0, 0, 100, 0, ladders = {ladder}}, {0, 150, 100, 200, ladders = {ladder}, flags = 1}, {200, 0, 100, 0, flags = 4096}, {400, 0, 100, 0, blocked = true, flags = 1}, {600, 0, 100, 0, flags = 32768}}
				useMesh(areas)
				local all = navmesh.GetAllNavAreas()
				ladder.GetID = function() return 3 end
				ladder.IsValid = function() return true end
				ladder.GetBottom = function() return Vector(50, 120, 0) end
				ladder.GetTop = function() return Vector(50, 120, 200) end
				ladder.GetNormal = function() return Vector(0, -1, 0) end
				ladder.GetWidth = function() return 32 end
				ladder.GetBottomArea = function() return all[1] end
				ladder.GetTopForwardArea = function() return all[2] end
				for _, f in ipairs({"GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}) do ladder[f] = function() return NULL end end

				local msgs = record(function()
					local t
					local real = NavMeshNG.SafeTimer
					NavMeshNG.SafeTimer = function(_, _, reps, fn) t = {reps = reps, fn = fn} end
					local ok, why = NavMeshNG.NavShow.Send(player1())
					NavMeshNG.SafeTimer = real

					if not ok then error(why) end

					for _ = 1, t.reps do t.fn() end
				end)

				local convars = {navmeshng_navshow = 1, navmeshng_navshow_radius = 2450, navmeshng_navshow_max_draw = 1500, navmeshng_navshow_lift = 4, navmeshng_navshow_fast = 0}
				local C = newClient({convars = convars})
				C.eye = Vector(50, 50, 0)
				C.deliver(msgs)
				local V = C.env.NavMeshNG.NavShowView
				local BIT = NavMeshNG.NavShowSel.BIT
				expect(V.S.marks[1]).to.equal(0)
				expect(V.S.marks[2]).to.equal(BIT.crouch)
				expect(V.S.marks[3]).to.equal(BIT.stairs)
				expect(V.S.marks[4]).to.equal(BIT.blocked + BIT.crouch) -- both are told, the colour is that of the first
				expect(V.S.marks[5]).to.equal(BIT.cliff)
				expect(#V.D).to.equal(1) -- once, though two areas name it
				expect(V.D[1].foot).to.equal(Vector(50, 120, 0))
				expect(V.D[1].head).to.equal(Vector(50, 120, 200))
				expect(#V.D[1].joins).to.equal(2)
				expect(V.D[1].joins[1].to).to.equal(Vector(50, 68, 0)) -- 32 u inside the area
				expect(V.D[1].joins[2].to).to.equal(Vector(50, 182, 200))

				C.frame(WAVE, false, false)
				local colours = {}
				for i = 1, 5 do colours[C.quads[i].r .. " " .. C.quads[i].g .. " " .. C.quads[i].b] = true end
				expect(table.Count(colours)).to.equal(5)
				expect(#C.quads > 5 + 10).to.beTrue() -- the rails and the rungs
				-- 100 u of floor: 8 slanted lines where one crouches (two areas), 6 treads on the stairs, a second frame beside a drop
				expect(C.lines).to.equal(5 * 4 + 2 + 8 * 2 + 6 + 4)

				-- too far: not drawn
				C.convars.navmeshng_navshow_radius.value = "500"
				C.eye = Vector(5000, 50, 0)
				C.now = C.now + 1
				C.frame(WAVE, false, false)
				expect(C.lines).to.equal(0)
				noErrors(C)
			end
		},
		{
			name = "l1b. the legend of the Q menu: a row for each thing that IS on this map, with the drawing the map has, and only when the mesh is there and finished (owner, 2026-12-29)",
			func = function()
				local C = newClient({super = true})
				local env, item, tall = C.env, nil, 0
				local M, V, Sel = env.NavMeshNG.Menu, env.NavMeshNG.NavShowView, env.NavMeshNG.NavShowSel
				local state = "ours"
				env.NavMeshNG.NavPanel.Status = function() return state, 5 end
				env.vgui = {Create = function() return {SetTall = function(_, h) tall = h end, GetTall = function() return tall end} end}
				env.surface.DrawLine = function() C.lines = C.lines + 1 end
				M.Legend({AddItem = function(_, p) item = p end})

				local function look()
					C.now, C.texts, C.lines = C.now + 2, {}, 0
					item:Think()
					item:Paint(300, tall)

					return table.concat(C.texts, ", ")
				end

				-- no drawing: a line that says what to do, no colour
				expect(look()).to.equal("Draw the navmesh to see its colours here.")
				expect(tall < 40).to.beTrue()

				-- two marks, a two-way link
				V.info, V.whole = {}, true
				V.S.n, V.S.marks = 3, {0, Sel.BIT.avoid + Sel.BIT.nojump, Sel.BIT.avoid}
				Sel.AddLink(V.L, 1, 2, false)
				expect(look()).to.equal("a floor like any other, avoid: danger, or water that moves, a link between two areas, no jump")
				expect(C.lines > 4).to.beTrue()
				local small = tall

				-- the generation runs: no legend
				state = "busy"
				expect(look()).to.equal("The colours come when the generation is finished.")
				state = "ours"

				-- everything there is
				V.S.marks[1] = 2 ^ #Sel.MARKS - 1
				Sel.AddLink(V.L, 2, 3, true)
				V.D[1] = {}
				V.S.n, V.S.marks[4] = 4, 0
				look()
				expect(#C.texts).to.equal(#Sel.MARKS + 4)
				for _, m in ipairs(Sel.MARKS) do expect(table.HasValue(C.texts, m.text)).to.beTrue() end
				for _, text in ipairs(C.texts) do expect(#text <= 40).to.beTrue() end
				expect(tall > small and tall < 500).to.beTrue()

				-- still arriving
				V.whole = false
				expect(look()).to.equal("Draw the navmesh to see its colours here.")
				noErrors(C)
			end
		},
		{
			name = "l1c. the part of a ladder no bot can use is drawn too, in grey, under the white one it goes on from (owner, 2026-12-29), and the legend says so only when the map has some",
			func = function()
				local NS, ladder = NavMeshNG.NavShow, {}
				local whole = {foot = Vector(150, 120, -300), head = Vector(150, 120, 200), normal = Vector(0, -1, 0), width = 32, entity = true, x0 = 150, y0 = 102, x1 = 150, y1 = 102}
				local alone = {foot = Vector(400, 120, 0), head = Vector(400, 120, 160), normal = Vector(0, -1, 0), width = 32, entity = true, x0 = 400, y0 = 102, x1 = 400, y1 = 102}

				local function view(map)
					useMesh({{100, 0, 100, 0, ladders = {ladder}}, {100, 150, 100, 200, ladders = {ladder}}})
					ladderOf(ladder, 1, 2)
					replace(NS, "MapLadders", function() return map end)
					NS.holders = setmetatable({}, {__mode = "k"}) -- nobody holds the mesh of the view before
					local _, C = liveView()
					local env, item = C.env, nil
					local V, white, grey = env.NavMeshNG.NavShowView, {n = 0, low = 1e9}, {n = 0, low = 1e9, high = -1e9}
					C.frame(WAVE, false, false)

					for i = 3, #C.quads do -- after the two areas
						local q = C.quads[i]
						local t = q.r > 200 and white or grey
						expect(q.r == q.g and q.g == q.b).to.beTrue()
						t.n, t.low, t.high = t.n + 1, math.min(t.low, q.z), math.max(t.high or q.z, q.z)
					end

					env.NavMeshNG.NavPanel.Status = function() return "ours", 2 end
					env.vgui = {Create = function() return {SetTall = function() end} end}
					env.surface.DrawLine = function() end
					env.NavMeshNG.Menu.Legend({AddItem = function(_, p) item = p end})
					C.texts = {}
					item:Think()
					item:Paint(300, 200)
					noErrors(C)

					return V, white, grey, table.HasValue(C.texts, "part of a ladder no bot can use"), C, NS
				end

				local V, white, grey, said = view({})
				expect(#V.D).to.equal(1)
				local n, lines = white.n, 2 * 4 + 2
				expect(n > 10).to.beTrue()
				expect(grey.n).to.equal(0)
				expect(said).to.beFalse()

				local C
				V, white, grey, said, C, NS = view({whole, alone})
				expect(#V.D).to.equal(1) -- the numbers of the nav ladders are those of the server
				expect(#V.U).to.equal(2)
				expect(white.n).to.equal(n)
				expect(white.low >= 0).to.beTrue()
				expect(grey.n > 10).to.beTrue()
				expect(grey.low < -290 and grey.high > 100).to.beTrue()
				expect(C.lines).to.equal(lines) -- it leads to no floor
				expect(said).to.beTrue()

				-- a change of the nav ladder finds it
				navmesh.GetAllNavAreas()[2].GetLadders = function() return {} end
				C.deliver(look(NS))
				expect(#V.D).to.equal(1)
				expect(V.D[1].joins[2].one).to.beTrue()
				expect(#V.U).to.equal(2)
				noErrors(C)

				-- written once into the graphics card: the same two colours
				local greys, whites = 0, 0
				C.env.Mesh = function() return {IsValid = function() return true end, Destroy = function() end, Draw = function() end} end
				C.env.mesh = {Begin = function() end, End = function() end, Position = function() end, AdvanceVertex = function() end,
					Color = function(r, g, b) if r == g and g == b then if r > 200 then whites = whites + 1 else greys = greys + 1 end end end}
				C.env.cam = {PushModelMatrix = function() end, PopModelMatrix = function() end}
				C.env.EyeVector = function() return Vector(1, 0, 0) end
				C.convars.navmeshng_navshow_fast.value = "1"
				C.now = C.now + 1
				for _ = 1, 20 do C.frame(WAVE, false, false) end
				expect(V.fastFailed).to.beFalse()
				expect(greys).to.equal(grey.n * 4)
				expect(whites >= white.n * 4).to.beTrue() -- and the lines to its floors

				-- the drawing goes off: it goes too
				V.LetGo()
				expect(#V.U).to.equal(0)
			end
		},
		{
			name = "l2. the viewer, a player who stands still: each block is written once, then a frame only draws; walking writes the new blocks only; another height of the drawing writes none again",
			func = function()
				useMesh(row(60))
				local msgs = record(function()
					local t
					local real = NavMeshNG.SafeTimer
					NavMeshNG.SafeTimer = function(_, _, reps, fn) t = {reps = reps, fn = fn} end
					local ok, why = NavMeshNG.NavShow.Send(player1())
					NavMeshNG.SafeTimer = real

					if not ok then error(why) end

					for _ = 1, t.reps do t.fn() end
				end)

				local C = newClient({convars = {navmeshng_navshow = 1, navmeshng_navshow_radius = 1000, navmeshng_navshow_max_draw = 1500, navmeshng_navshow_lift = 4, navmeshng_navshow_fast = 1}})
				local built, drawn, open, lift = 0, 0, false, 0
				C.env.Mesh = function() return {IsValid = function() return true end, Destroy = function() end, Draw = function() drawn = drawn + 1 end} end
				C.env.mesh = {Begin = function() expect(open).to.beFalse() open = true built = built + 1 end, End = function() open = false end, Position = function() end, Color = function() end, AdvanceVertex = function() end}
				C.env.cam = {PushModelMatrix = function(m) lift = m:GetTranslation().z end, PopModelMatrix = function() end}
				C.env.EyeVector = function() return Vector(1, 0, 0) end
				C.eye = Vector(50, 50, 0)
				C.deliver(msgs)

				local function frames(n)
					built = 0

					for _ = 1, n do
						C.now = C.now + 0.1
						drawn = 0
						C.frame(WAVE, false, false)
					end

					return built
				end

				local V = C.env.NavMeshNG.NavShowView
				local first = frames(30)
				expect(first > 0 and drawn > 0).to.beTrue()
				expect(V.fastFailed).to.beFalse()
				expect(lift).to.equal(4)
				local real, chosen = C.env.NavMeshNG.NavShowSel.Near, 0
				C.env.NavMeshNG.NavShowSel.Near = function(...) chosen = chosen + 1 return real(...) end
				expect(frames(50)).to.equal(0)
				expect(chosen).to.equal(0)
				expect(drawn > 0).to.beTrue()

				C.convars.navmeshng_navshow_lift.value = "20"
				expect(frames(10)).to.equal(0)
				expect(lift).to.equal(20)

				C.eye = Vector(1100, 50, 0)
				local walked = frames(20)
				expect(walked > 0 and walked < first).to.beTrue()
				expect(chosen).to.equal(1)
				noErrors(C)
			end
		},
		{
			name = "l1d. BUG: a ladder that ends high over the floor, only gone down: rungs where the ladder is, and an arrow from its end to the floor, also after a change",
			func = function()
				local NS, ladder = NavMeshNG.NavShow, {}
				useMesh({{100, 0, 100, 0}, {100, 150, 100, 200, ladders = {ladder}}})
				ladderOf(ladder, 1, 2)
				replace(NS, "MapLadders", function() return {{foot = Vector(150, 120, 80), head = Vector(150, 120, 200), normal = Vector(0, -1, 0), width = 32, entity = true, x0 = 150, y0 = 102, x1 = 150, y1 = 102}} end)
				NS.holders = setmetatable({}, {__mode = "k"})
				local _, C = liveView()
				local V = C.env.NavMeshNG.NavShowView
				expect(#V.D).to.equal(1)
				expect(#V.U).to.equal(0)
				expect(V.D[1].foot).to.equal(Vector(150, 120, 80))
				expect(V.D[1].joins[1].one).to.beTrue()
				expect(#V.D[1].joins[1].head > 0).to.beTrue()
				for _, q in ipairs(V.D[1].quads) do for _, p in ipairs(q) do expect(p.z >= 79).to.beTrue() end end

				navmesh.GetAllNavAreas()[2].GetLadders = function() return {} end
				C.deliver(look(NS))
				expect(V.D[1].joins[2].one).to.beTrue()
				expect(V.D[1].foot).to.equal(Vector(150, 120, 80))
				noErrors(C)
			end
		},
		{
			name = "l5. a link one can take one way only is an arrow, and so is the floor a ladder leads to but does not start from (owner, 2026-12-29)",
			func = function()
				local _, C = liveView({{0, 0, 100, links = {2}}, {100, 0, 100, links = {1, 3}}, {200, 0, 100, links = {}}})
				local V = C.env.NavMeshNG.NavShowView
				expect(V.L.n).to.equal(3)
				expect(V.L.one[1]).to.beFalse()
				expect(V.L.one[2]).to.beFalse()
				expect(V.L.one[3]).to.beTrue()
				C.frame(WAVE, false, false)
				expect(#C.quads).to.equal(3 + 2) -- the head of the arrow: two crossed shapes
				expect(C.lines).to.equal(3 * 4 + 3)
				noErrors(C)
			end
		},
		{
			name = "l6. the mesh changes under the eyes of the player (a link cut, a mark, a height, a ladder no longer taken from the top): only what changed is sent, and drawn; nothing is asked again",
			func = function()
				local ladder = {}
				local areas = {{0, 0, 100, links = {2}}, {100, 0, 100, links = {1, 3}, ladders = {ladder}}, {200, 0, 100, links = {2}}, {100, 150, 100, 200, links = {}, ladders = {ladder}}}
				useMesh(areas)
				ladderOf(ladder, 2, 4)
				local NS, C = liveView()
				local V = C.env.NavMeshNG.NavShowView
				C.frame(WAVE, false, false)
				expect(#look(NS)).to.equal(0) -- nothing has changed: nothing is sent

				local all = navmesh.GetAllNavAreas()
				areas[1].links = {}
				areas[3].links = {2, 1}
				areas[3].blocked = true
				areas[4].ladders = {}
				local was = all[1].GetCorner
				all[1].GetCorner = function(_, c) return was(_, c) + Vector(0, 0, 10) end
				local msgs = look(NS)
				expect(#msgs > 0).to.beTrue()
				local values = 0
				for _, m in ipairs(msgs) do values = values + #m.ops end
				expect(values < 120).to.beTrue()
				C.deliver(msgs)

				expect(#C.asked).to.equal(0)
				expect(V.S.n).to.equal(4)
				expect(V.S.zNW[1]).to.equal(10)
				expect(V.S.marks[3]).to.equal(NavMeshNG.NavShowSel.BIT.blocked)
				expect(shown(V)).to.equal("2>1 one, 2>3, 3>1 one, 3>2")
				expect(#V.D).to.equal(1)
				expect(V.D[1].joins[1].one).to.beFalse()
				expect(V.D[1].joins[2].one).to.beTrue()
				C.now = C.now + 1
				C.frame(WAVE, false, false)
				expect(C.lines).to.equal(4 * 4 + 4 + 2)

				-- and back
				areas[1].links, areas[3].links, areas[3].blocked, areas[4].ladders = {2}, {2}, false, {ladder}
				C.deliver(look(NS))
				expect(shown(V)).to.equal("1>2, 2>1, 2>3, 3>2")
				expect(V.S.marks[3]).to.equal(0)
				expect(V.D[1].joins[2].one).to.beFalse()
				expect(#look(NS)).to.equal(0)
				noErrors(C)
			end
		},
		{
			name = "l7. a change while the mesh is still being sent arrives after its end",
			func = function()
				local areas = row(30)
				useMesh(areas)
				local NS, C, msgs, done = liveView(nil, 3)
				areas[1].links = {}
				expect(#look(NS)).to.equal(0) -- not in the middle
				C.deliver(done())
				C.deliver(look(NS))
				local V = C.env.NavMeshNG.NavShowView
				expect(V.whole).to.beTrue()
				expect((", " .. shown(V)):find(", 1>2", 1, true)).to.beNil()
				expect(shown(V)).to.contain("2>1 one")
				noErrors(C)
			end
		},
		{
			name = "l8. an area is gone: the whole mesh is sent again; a player whose drawing is off is not sent the changes",
			func = function()
				local areas = row(5)
				useMesh(areas)
				local NS, C = liveView()
				C.convars.navmeshng_navshow.value = "0"
				C.frame(WAVE, false, false)
				areas[1].links = {}
				C.deliver(look(NS), true) -- one that was on its way is ignored
				expect(#C.asked).to.equal(0)
				NS.lastPlayer.GetInfoNum = function(_, name) expect(name).to.equal("navmeshng_view_mesh") return 0 end
				NS.holders[NS.lastPlayer].since = CurTime() - 60
				areas[2].links = {}
				expect(#look(NS)).to.equal(0)
				expect(next(NS.holders)).to.beNil()

				NS, C = liveView()
				navmesh.GetAllNavAreas()[3].IsValid = function() return false end
				local msgs = look(NS)
				expect(#msgs).to.equal(1)
				expect(msgs[1].ops[1].v).to.equal(NS.K_CLEAR)
			end
		},
		{
			name = "l3. the drawing turned off and on again while the mesh still arrives: what was received is kept and the rest completes it; off once all is there lets go of it; a mesh whose beginning was lost is asked for again",
			func = function()
				useMesh(row(30))
				local msgs = record(function()
					local t
					local real = NavMeshNG.SafeTimer
					NavMeshNG.SafeTimer = function(_, _, reps, fn) t = {reps = reps, fn = fn} end
					local ok, why = NavMeshNG.NavShow.Send(player1())
					NavMeshNG.SafeTimer = real

					if not ok then error(why) end

					for _ = 1, t.reps do t.fn() end
				end)
				local first, rest = {msgs[1], msgs[2]}, {}
				for k = 3, #msgs do rest[#rest + 1] = msgs[k] end

				local convars = {navmeshng_navshow = 1, navmeshng_navshow_radius = 2450, navmeshng_navshow_max_draw = 1500, navmeshng_navshow_lift = 4, navmeshng_navshow_fast = 0}

				for _, by in ipairs({"navmeshng_navshow", "navmeshng_view_mesh"}) do
					local C = newClient({convars = convars})
					C.convars.navmeshng_navshow.value = "0"
					C.eye = Vector(50, 50, 0)

					local function turn(value)
						C.convars[by].value = value
						C.changed[by](by, "", value)
						C.now = C.now + 0.3
						C.frame(WAVE, false, false)
					end

					local V = C.env.NavMeshNG.NavShowView
					turn("1")
					expect(#C.asked).to.equal(1)
					C.deliver(first)
					turn("0")
					expect(C.count(WAVE)).to.equal(0)
					turn("1")
					expect(#C.asked).to.equal(1) -- the server would not answer: it is still sending
					C.deliver(rest)
					C.frame(WAVE, false, false)
					expect(V.S.n).to.equal(NavMeshNG.NavShow.Snapshot().n)
					expect(#C.quads > 0).to.beTrue()

					turn("0")
					expect(V.S.n).to.equal(0)
					turn("1")
					expect(#C.asked).to.equal(2)

					C.deliver(rest) -- no beginning
					expect(#C.asked).to.equal(3)
					C.deliver(msgs)
					C.frame(WAVE, false, false)
					expect(#C.quads > 0).to.beTrue()
					noErrors(C)
				end
			end
		},
		{
			name = "l4. the in/out map and the rooms: what the server sends in pieces arrives whole on the client, and \"none\" drops it",
			func = function()
				local ZS, RS = NavMeshNG.ZonesServer, NavMeshNG.RoomsServer
				replace(ZS, "CHUNK", 16)
				replace(RS, "CHUNK", 16)
				local zones = NavMeshNG.ZoneMap.Encode({boxes = {{layer = 0, x1 = 0, y1 = 0, x2 = 0, y2 = 0, state = 2, ceil = 3}}, sampleCount = 1, skipped = 0, cells = 1}, {bspSize = 1, nodeCount = 1, complete = true})
				local w = {n = 1, g = 16, x0 = 8, y0 = 8, m = 0, doors = {}, ladders = {}, panes = {}, f = {0}, c = {200}, ix = {0}, iy = {0}, fill = {false}, sky = {}}
				local map = NavMeshNG.RoomMap.Build(w, {count = 1, label = {1}, openings = {}, buildings = {{1}}, links = {}})
				local rooms = NavMeshNG.RoomMap.Encode(map, {bspSize = 1, rule = 1})
				local C = newClient({super = true, convars = {navmeshng_rooms_show = 1}})
				local N = C.env.NavMeshNG
				N.RoomsView.Sync()

				local msgs = record(function() ZS.Send(nil, zones) end)
				expect(#msgs > 1).to.beTrue()
				C.deliver(msgs)
				expect(#N.ZonesView.map.boxes).to.equal(1)
				C.deliver(record(function() ZS.Send(nil, nil) end))
				expect(N.ZonesView.map).to.beNil()

				msgs = record(function() RS.Send(player1(), rooms) end)
				expect(#msgs > 1).to.beTrue()
				C.deliver(msgs)
				expect(N.Rooms.Ready()).to.beTrue()
				expect(N.Rooms.Info().key).to.equal(map.key)
				C.deliver(record(function() RS.Send(player1(), nil) end))
				expect(N.Rooms.Ready()).to.beFalse()
				noErrors(C)
			end
		},
		{
			name = "n. a line of the panel of the tool \"Buildings and rooms\" clicked without the tool in the hands: drawn for 30 s, then let go; in the hands it stays, and 30 s more once it is put away",
			func = function()
				local LINGER = "navmeshng_rooms_linger"
				local C = newClient({super = true})
				local T, V = C.env.NavMeshNG.RoomTool, C.env.NavMeshNG.RoomsView
				local hands = false
				T.Selected = function() return hands end
				T.Select(1, 0, "buildings")
				expect(V.focus.building).to.equal(1)
				expect(V.Drawing()).to.beTrue()
				expect(C.timers[LINGER]).to.exist()
				T.Select(2, 0, "buildings") -- the last click counts
				expect(V.focus.building).to.equal(2)
				C.timers[LINGER]()
				expect(V.focus).to.beNil()
				expect(V.Drawing()).to.beFalse()
				expect(C.timers.navmeshng_rooms).to.beNil() -- the server is not asked any more
				expect(C.hooks.HUDPaint.navmeshng_rooms).to.beNil()
				-- the tool is taken while such a click is drawn: nothing ends it any more
				T.Select(1, 0, "buildings")
				hands = true
				T.Activate()
				expect(C.timers[LINGER]).to.beNil()
				T.Select(2, 0, "buildings")
				expect(C.timers[LINGER]).to.beNil()
				expect(V.Drawing()).to.beTrue()
				hands = false
				C.timers.navmeshng_roomtool()
				expect(V.focus).to.beNil()
				expect(V.Drawing()).to.beTrue()
				C.timers[LINGER]()
				expect(V.Drawing()).to.beFalse()
				noErrors(C)
			end
		},
		{
			name = "m. a player of a DEDICATED server: every convar the client files read exists on the client (a replicated convar that only the server creates does not reach a remote client)",
			func = function()
				local C = newClient()
				local missing = {}

				for _, path in ipairs(NavMeshNG.LISTS.client) do
					local text = NavMeshNG.Read(path)

					for _, pattern in ipairs({'num%("(navmeshng_[%w_]+)"', 'GetConVar%("(navmeshng_[%w_]+)"'}) do
						for name in text:gmatch(pattern) do
							if not C.convars[name] and not table.HasValue(missing, name) then missing[#missing + 1] = name end
						end
					end
				end

				table.sort(missing)
				expect(table.concat(missing, ", ")).to.equal("")
			end
		}
	}
})
