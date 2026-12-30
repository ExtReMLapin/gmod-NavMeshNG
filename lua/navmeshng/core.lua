-- NavMeshNG core (NAVSEP1, 2026-12-13, owner: "everything must really be separate, entirely"): the small shared base of the navmesh addon (navmeshng, folder nav/ of the repository).
-- It needs NOTHING of the soldier addon. What the soldier addon used to give the nav files is here, small and its own:
--   NavMeshNG.Cvar(name)                     the cached value of a convar of this addon (a number when it reads as one), the same contract as the soldier addon's settings, which it does not use
--   NavMeshNG.AddCvar(name, default, help, flags)   registers one (server: CreateConVar, archived and announced by default; client: the default, and CreateConVar for a replicated one), in NavMeshNG.CONVARS = {{name, default, help}, ...}
--   NavMeshNG.Fault                          Report / Call / Entry / Hook / Step / SafeTimer: an error in a hook or a repeating timer is reported ONCE per distinct message and never reaches the engine
--   NavMeshNG.SafeTimer(name, delay, repetitions, fn)    timer.Create that survives an error in fn (the engine would remove a repeating timer whose function throws)
--   NavMeshNG.Chat.Split / Print / Console   chat and console lines cut under the engine's 255-byte limit
--   NavMeshNG.MapReady.Add(id, fn)           the map-start work, with a timer fallback when another addon's InitPostEntity hook stops the chain
--   NavMeshNG.Include(path) / Read / exists / Require(name)   loading of the files of this addon (the Lua path, or a folder mounted with lua_mount that carries lua/)
-- NavMeshNG.Bridge bridge.lua: the ONE place that talks to the soldier addon, when there is one
-- The paced net messages (netpaced.lua) and the list of the files (files.lua) are the other files of this folder. The only menu is the panel of cl_navmenu.lua.
-- The names of the convars (navmeshng_navgen_*, navmeshng_navprep_*...), of the net messages and of the commands did NOT change: the owner's saved settings and binds keep working.
-- Research read: (NAVSPLIT1 analysis)

NavMeshNG = NavMeshNG or {}

local G = NavMeshNG

G.PREFIX = "[NavMeshNG] "
G.DEV_ROOT = "lua/" -- a folder mounted with lua_mount (a worktree of the repository) carries nav/ inside it, which the engine does not put on the Lua path

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Loading

function G.exists(path)
	if file.Exists(G.DEV_ROOT .. path, "MOD") then return "mount" end
	if file.Exists(path, "LUA") then return "lua" end

	return nil
end

-- the text of a file of this addon, nil when it is not there
function G.Read(path)
	local where = G.exists(path)

	if where == "mount" then return file.Read(G.DEV_ROOT .. path, "MOD") end
	if where == "lua" then return file.Read(path, "LUA") end

	return nil
end

-- include() of a file of this addon; false when it is not there. The mounted worktree wins over an installed copy, as lua_mount does.
function G.Include(path)
	local where = G.exists(path)

	if where == "mount" then
		local code = file.Read(G.DEV_ROOT .. path, "MOD")
		local fn = CompileString(code, "lua/" .. path, true)

		if isstring(fn) then error(fn, 2) end

		setfenv(fn, getfenv(1)) -- the same environment as this file (a test loads the addon in a sandbox)
		fn()

		return true
	end

	if where == "lua" then
		include(path)

		return true
	end

	return false
end

-- the helpers of navmeshng/navgen that load on first use: NavMeshNG.FILES[name] = the file (files.lua)
function G.Require(name)
	local t = NavMeshNG and NavMeshNG[name]

	if t ~= nil then return t end

	local fileName = G.FILES and G.FILES[name]

	if fileName and G.Include("navmeshng/navgen/" .. fileName) and NavMeshNG and NavMeshNG[name] ~= nil then return NavMeshNG[name] end

	return nil
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Convars: the registry and the cache

G.CONVARS = G.CONVARS or {}
G.CvarFlagsOf = G.CvarFlagsOf or {}

local cache = {}
local index = {}

for i, c in ipairs(G.CONVARS) do index[c[1]] = i end

-- a setting whose default is a number is always a number: a text (empty, a word) reads as its default, so no reader has to stand a text
local function store(name, value)
	local row = G.CONVARS[index[name]]
	cache[name] = tonumber(value) or row and tonumber(row[2]) or value
end

function G.Cvar(name)
	return cache[name]
end

-- the flags of a convar: saved between sessions (FCVAR_ARCHIVE) and announced at each change (FCVAR_NOTIFY) unless `flags` says otherwise
function G.CvarFlags(flags)
	if flags == nil then return bit.bor(FCVAR_ARCHIVE, FCVAR_NOTIFY) end

	return flags
end

-- Takes a convar out of the registry, the flags table and the cache (a test that registers one of its own calls this when it is done)
function G.ForgetCvar(name)
	local i = index[name]

	if i then
		table.remove(G.CONVARS, i)
		index = {}

		for k, c in ipairs(G.CONVARS) do index[c[1]] = k end
	end

	G.CvarFlagsOf[name] = nil
	cache[name] = nil

	if SERVER then cvars.RemoveChangeCallback(name, "navmeshng_cache") end

	hook.Run("NavMeshNG_CvarForgotten", name) -- the soldier addon, when it is there, lets go of its copy
end

function G.AddCvar(name, default, help, flags)
	if cache[name] ~= nil then return end

	local row = {name, default, help}

	if index[name] then
		G.CONVARS[index[name]] = row
	else
		G.CONVARS[#G.CONVARS + 1] = row
		index[name] = #G.CONVARS
	end

	G.CvarFlagsOf[name] = G.CvarFlags(flags)

	if SERVER then
		local cv = CreateConVar(name, default, G.CvarFlags(flags), help)
		store(name, cv:GetString())
		cvars.AddChangeCallback(name, function(n, _, new) store(n, new) end, "navmeshng_cache")
	else
		-- a replicated convar must exist on the client too, or a remote player has none to read (the server's value comes to it; the host of a listen server gets the server's own object)
		if bit.band(G.CvarFlagsOf[name], FCVAR_REPLICATED) ~= 0 then CreateConVar(name, default, flags, help) end

		store(name, default)
	end

	-- the soldier addon, when it is there, lists the same convar in its own registry (its presets, its black box and its tests read it by name): it listens to this hook
	hook.Run("NavMeshNG_CvarAdded", name, default, help, flags)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- NAVSPEED3: the work budget of one frame while the mesh is built (generation, blocked marks, hiding spots, repair, slivers, analysis)
-- With NO human player a long frame is felt by nobody, so the budget is the larger navmeshng_navprep_idle_ms_per_frame (30 by default; measured 7 to 15 % faster on a real-time server,
-- 6.1); with a human it is navmeshng_navprep_ms_per_frame (8). An idle value of 0 turns the rule off; a base above the idle value is kept (never less than asked).
-- Pure: FrameBudgetMs takes the number of humans. No hook, nothing runs by itself: the callers read it once per frame.

function G.FrameBudgetMs(base, idle, humans)
	base = tonumber(base) or 8
	idle = tonumber(idle) or 0

	if idle > 0 and (tonumber(humans) or 0) == 0 and idle > base then
		base = idle
	end

	return math.Clamp(base, 1, 100)
end

-- the seconds of work one frame may take now (the convars are read when the frame starts, so a player who joins in the middle of a run brings the budget back to the base at the next frame)
function G.SliceSeconds()
	local humans = 0

	for _, p in ipairs(player.GetHumans()) do
		if IsValid(p) then humans = humans + 1 end
	end

	return G.FrameBudgetMs(G.Cvar("navmeshng_navprep_ms_per_frame"), G.Cvar("navmeshng_navprep_idle_ms_per_frame"), humans) / 1000
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Faults: what to do when Lua code of this addon raises an error where nobody catches it

local F = G.Fault or {}
G.Fault = F

F.seen = F.seen or {}
F.distinct = F.distinct or 0
F.total = F.total or 0
F.MAX_DISTINCT = 200 -- the table of reported messages is emptied when it grows past this (a message with a changing number in it)

function F.Reset()
	F.seen, F.distinct, F.total = {}, 0, 0
end

local function isPowerOfTen(n)
	while n >= 10 and n % 10 == 0 do n = n / 10 end

	return n == 1
end

-- the error is logged through ErrorNoHalt the first time (then at the 10th, 100th, 1000th repeat); n = how many times so far
function F.Report(where, err, trace)
	err = tostring(err)
	local key = tostring(where) .. "|" .. err
	local n = (F.seen[key] or 0) + 1

	if F.distinct >= F.MAX_DISTINCT and not F.seen[key] then F.seen, F.distinct = {}, 0 end

	if not F.seen[key] then F.distinct = F.distinct + 1 end

	F.seen[key] = n
	F.total = F.total + 1

	if n == 1 then
		ErrorNoHalt(G.PREFIX .. tostring(where) .. ": " .. tostring(trace or err) .. "\n")
	elseif n >= 10 and isPowerOfTen(n) then
		ErrorNoHalt(G.PREFIX .. tostring(where) .. ": the same error again, " .. n .. " times so far\n")
	end

	return n
end

local function withTrace(err)
	return {message = tostring(err), trace = debug.traceback(tostring(err), 2)}
end

F.Trace = withTrace

local function callDone(where, ok, ...)
	if ok then return true, ... end

	local e = ...
	F.Report(where, e.message, e.trace)

	return false
end

-- fn(...) under xpcall with a traceback; a failure is reported, the caller goes on
function F.Call(where, fn, ...)
	return callDone(where, xpcall(fn, withTrace, ...))
end

F.TIMER_BAN_AFTER = 10 -- consecutive errors of one timer before its function is paused
F.TIMER_BAN_SECONDS = 30
F.timers = F.timers or {} -- by timer name: {errors = consecutive errors, total = all errors, bans = pauses, pausedUntil = time}
F.Now = F.Now or CurTime -- the clock of the pause (a test replaces it)

local function guard(name, fn)
	local state = {errors = 0, total = 0, bans = 0, pausedUntil = -math.huge}
	F.timers[name] = state

	return function(...)
		if state.pausedUntil > -math.huge then
			if F.Now() < state.pausedUntil then return end

			state.pausedUntil = -math.huge -- the pause is over: one try (an error now pauses again at once, see below)
		end

		local ok, res = xpcall(fn, withTrace, ...)

		if ok then
			state.errors = 0

			return res
		end

		state.errors, state.total = state.errors + 1, state.total + 1
		F.Report("timer " .. name, res.message, res.trace)

		if state.errors >= F.TIMER_BAN_AFTER then
			state.bans = state.bans + 1
			state.pausedUntil = F.Now() + F.TIMER_BAN_SECONDS
			state.errors = F.TIMER_BAN_AFTER - 1
			F.Report("timer " .. name .. " paused", name .. " failed " .. F.TIMER_BAN_AFTER .. " times in a row: its function is paused for " .. F.TIMER_BAN_SECONDS .. " s, the timer stays")
		end
	end
end

function F.SafeTimer(name, delay, repetitions, fn)
	local guarded = guard(name, fn)
	timer.Create(name, delay, repetitions, guarded) -- safetimer:ok the guard itself

	return guarded
end

G.SafeTimer = F.SafeTimer

local function entryDone(name, ok, ...)
	if ok then return ... end

	local e = ...
	F.Report(name, e.message, e.trace)
end

-- an engine callback or a hook of this addon: an error is reported once per distinct message and never reaches the engine
function F.Entry(name, fn)
	return function(...)
		return entryDone(name, xpcall(fn, withTrace, ...))
	end
end

-- hook.Add(event, id, Entry(...)): hook.Call has no pcall, so a handler that throws would skip every handler after it of the same event
function F.Hook(event, id, fn)
	local guarded = F.Entry("hook " .. tostring(event) .. " " .. tostring(id), fn)
	hook.Add(event, id, guarded) -- entryguard:ok the guard itself

	return guarded
end

-- one stage of a long reaction: an error in one stage is reported and the next stages still run
function F.Step(name, fn, ...)
	return entryDone(name, xpcall(fn, withTrace, ...))
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Chat and console lines that can never exceed the engine's limit: "DLL_MessageEnd: Refusing to send user message TextMsg of 256 bytes" (a text longer than 255 bytes is dropped whole).
--   NavMeshNG.Chat.Split(text, max) -> pieces    pure; the pieces joined with a space are the text (a newline starts a new piece)
--   NavMeshNG.Chat.Print(ply, text, prefix)      one ChatPrint per piece, the prefix on each (the budget counts it)
--   NavMeshNG.Chat.Console(ply, text, prefix)    one PrintMessage(HUD_PRINTCONSOLE) per piece, with its newline

local C = G.Chat or {}
G.Chat = C

C.MAX = 200 -- bytes of text in a piece (the limit is 255 for the whole message: the prefix and the newline come on top)

local function continuation(b)
	return b ~= nil and b >= 0x80 and b < 0xC0
end

function C.Split(text, max)
	max = math.max(8, max or C.MAX)
	local out = {}

	for line in string.gmatch(tostring(text or "") .. "\n", "(.-)\n") do
		local pos, n = 1, #line

		while pos <= n do
			if n - pos + 1 <= max then
				out[#out + 1] = line:sub(pos)

				break
			end

			local cut = pos + max - 1 -- the last byte the piece may hold

			-- never between the bytes of one character: the next byte must not be a continuation byte
			while cut > pos and continuation(line:byte(cut + 1)) do cut = cut - 1 end

			local sp

			for i = cut + 1, math.max(pos + 1, cut - 60), -1 do
				if line:byte(i) == 32 then sp = i break end
			end

			if sp then
				local piece = line:sub(pos, sp - 1)

				if #piece > 0 then out[#out + 1] = piece end

				pos = sp + 1
			else
				out[#out + 1] = line:sub(pos, cut)
				pos = cut + 1
			end
		end
	end

	return out
end

local function budget(prefix)
	return math.min(C.MAX, 240 - #(prefix or ""))
end

function C.Print(ply, text, prefix)
	if not IsValid(ply) then return end

	for _, piece in ipairs(C.Split(text, budget(prefix))) do
		ply:ChatPrint((prefix or "") .. piece)
	end
end

function C.Console(ply, text, prefix)
	if not IsValid(ply) then return end

	for _, piece in ipairs(C.Split(text, budget(prefix))) do
		ply:PrintMessage(HUD_PRINTCONSOLE, (prefix or "") .. piece .. "\n")
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- A file sent in net messages (the in/out map, the rooms): each is its number from 0, how many there are, its length and its bytes
--   NavMeshNG.SendPieces(name, bytes, size, ply)   size bytes a message at most; nil bytes = "there is none" (a count of 0); nil ply = everyone
--   NavMeshNG.ReceivePieces(name, fn)              client: fn(index, count, data) at each message
--   NavMeshNG.PieceReader() -> read(index, count, data) -> false while some are missing (or one was lost), else true and the bytes (nil: there is none)

function G.SendPieces(name, bytes, size, ply)
	local count = bytes and math.ceil(#bytes / size) or 0

	for i = 1, math.max(1, count) do
		local piece = bytes and string.sub(bytes, (i - 1) * size + 1, i * size) or ""
		net.Start(name)
		net.WriteUInt(i - 1, 16)
		net.WriteUInt(count, 16)
		net.WriteUInt(#piece, 16)
		net.WriteData(piece, #piece)

		if ply then net.Send(ply) else net.Broadcast() end
	end
end

function G.ReceivePieces(name, fn)
	net.Receive(name, function()
		local index, count, length = net.ReadUInt(16), net.ReadUInt(16), net.ReadUInt(16)

		fn(index, count, length > 0 and net.ReadData(length) or "")
	end)
end

function G.PieceReader()
	local pieces, expected

	return function(index, count, data)
		if count == 0 then
			pieces = nil

			return true
		end

		if index == 0 then
			pieces, expected = {data}, count
		elseif pieces and expected == count and index == #pieces then
			pieces[#pieces + 1] = data
		else
			pieces = nil
		end

		if not pieces or #pieces < expected then return false end

		local bytes = table.concat(pieces)
		pieces = nil

		return true, bytes
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The map-start work. The engine runs the hooks of InitPostEntity like hook.Call: in the table's order, and a hook that RETURNS a value ends the run, so the work of this addon must not
-- depend on the other addons' hooks (seen: the navmesh repair 8 s after the load never started by itself).
--   NavMeshNG.MapReady.Add(id, fn)   the hook (a function that answers NOTHING), and a fallback: GRACE s after the file was loaded, fn runs when the hook did not. Once only.

if SERVER then
	local MR = G.MapReady or {}
	G.MapReady = MR

	MR.GRACE = 1 -- s after the load: later than InitPostEntity, early enough for the 3 s to 11 s timers that follow it
	MR.WINDOW = 10 -- s: a file loaded when the map is older than this was reloaded in a running game (the hook only, nothing starts by itself there)
	MR.Fallbacks = MR.Fallbacks or 0
	MR.Ids = MR.Ids or {} -- [id] = true, what went through Add

	local warned = false

	function MR.Add(id, fn)
		MR.Ids[id] = true

		local fired = false
		local engineHook

		local function run(viaFallback)
			if fired then return end

			fired = true

			-- idle_job: it can never run again, so it leaves the table (only our own hook: an id added again by a file loaded twice has a newer one)
			if engineHook and hook.GetTable().InitPostEntity and hook.GetTable().InitPostEntity[id] == engineHook then
				hook.Remove("InitPostEntity", id)
			end

			if viaFallback then
				MR.Fallbacks = MR.Fallbacks + 1

				if not warned then
					warned = true
					MsgN(G.PREFIX .. "InitPostEntity was stopped by another addon's hook (one that answers a value): the map-start work of the addon ran from a timer instead")
				end
			end

			fn()
		end

		-- no `return`: a value answered here would stop the hooks after ours
		engineHook = F.Hook("InitPostEntity", id, function()
			run(false)
		end)

		if CurTime() < MR.WINDOW then
			timer.Simple(MR.GRACE, function()
				run(true)
			end)
		end
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The hooks other addons (and this one) plug into, server side:
--   NavMeshNG_GenerationStarted(info)        {map, cell, replace}
--   NavMeshNG_GenerationFinished(res, why)   res = the generator's result, or nil and why
--   NavMeshNG_MeshRestored(info)             {map, areas}: a backup was rebuilt in memory
--   NavMeshNG_MeshReady(info)                {map, areas, source = "loaded" | "generated" | "cache" | "restored", ours}: the areas are there to be read
--                                            ("loaded": the repair and narrow-area passes may still change links some seconds later, OnMeshLoaded)
--                                            trial = true: made only to be drawn beside the one of the map (sv_navcompare.lua), which comes back in a moment: nothing is computed from it
--   NavMeshNG_AreasChanged(areas)            a list of CNavArea: their links or their marks changed while the map runs (something broke, a door, a hatch or a ladder, water that moves, a danger switched on or off)
--   NavMeshNG.ReadyInfo()                    the info of the last MeshReady, nil while the mesh is being renewed: for who subscribes late
--   NavMeshNG.MeshBusy() -> bool             is the mesh being made: a generation runs, or the boot flow is about to replace, save or reload it. MeshReady comes after it when there is a mesh
--   NavMeshNG.OnMeshLoaded(id, delay, fn)    the passes of a mesh read from a file (sv_navcheck.lua, then sv_navrepair.lua, then sv_navsliver.lua): fn runs `delay` s after its MeshReady, whatever brought it (the start of
--                                            the map, navmesh.Load, a generation that failed or was stopped). A mesh made here or restored gets none, and any new MeshReady drops the start that is planned. id = the timer

if SERVER then
	local ready

	G.ReportHookError = G.ReportHookError or ErrorNoHaltWithStack

	-- a listener that raises must not stop the work that announces
	function G.Emit(name, ...)
		local ok, err = pcall(hook.Run, name, ...)

		if not ok then G.ReportHookError("[NavMeshNG] a " .. name .. " hook failed: " .. tostring(err) .. "\n") end
	end

	function G.EmitStarted(info)
		ready = nil
		G.Emit("NavMeshNG_GenerationStarted", info)
	end

	function G.EmitReady(source, ours, areas, trial)
		ready = {map = game.GetMap(), areas = areas or navmesh.GetNavAreaCount(), source = source, ours = ours and true or false, trial = trial or nil}
		G.Emit("NavMeshNG_MeshReady", ready)
	end

	-- areas: a list, the same area may be in it several times
	function G.EmitChanged(areas)
		local list, had = {}, {}

		for _, a in ipairs(areas) do
			local id = a:IsValid() and a:GetID()
			if id and not had[id] then had[id], list[#list + 1] = true, a end
		end

		if list[1] then G.Emit("NavMeshNG_AreasChanged", list) end
	end

	-- the mesh is being renewed or was dropped
	function G.ForgetReady()
		ready = nil
	end

	function G.ReadyInfo()
		return ready
	end

	function G.MeshBusy()
		local NP, NB = G.NavPrep, G.NavBoot

		return NP and NP.Busy() or NB and NB.Working() or false
	end

	local FROM_FILE = {loaded = true, cache = true}

	function G.OnMeshLoaded(id, delay, fn)
		hook.Add("NavMeshNG_MeshReady", id, function(info)
			timer.Remove(id)

			if info and FROM_FILE[info.source] then G.SafeTimer(id, delay, 1, fn) end
		end)
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The work spread over frames, and the server that has to stay awake for it
--   NavMeshNG.EveryTick(id, fn) / StopTick(id)   fn at every tick, from a timer: hook.Call stops at the first Think hook of ANY addon that returns a value
--   NavMeshNG.SlicedJob(hook, what, state, onEnd)  one job at a time run over frames by such a timer (the navmesh repair, the sliver pass)
--   NavMeshNG.Awake.Hold(id) / Release(id)       a dedicated server with no player hibernates (sv_hibernate_think 0, the engine's default): one Think after the map's
--                                                start, then no Think and no timer. While something holds it the convar is 1; only a 0 is changed, and it is put back.

if SERVER then
	local A = G.Awake or {}
	G.Awake = A
	A.holds = A.holds or {}
	A.RELEASE = 1 -- s: the next job may start just after the last one ended

	A.World = A.World or {
		dedicated = game.IsDedicated,
		get = function() return GetConVar("sv_hibernate_think"):GetInt() end,
		set = function(v) RunConsoleCommand("sv_hibernate_think", tostring(v)) end,
		tick = engine.TickCount,
		later = function(delay, fn) F.SafeTimer("navmeshng_awake_release", delay, 1, fn) end,
		cancel = function() timer.Remove("navmeshng_awake_release") end
	}

	function A.Restore()
		if not A.changed then return end

		A.changed = false
		A.restoredAt = A.World.tick()
		A.World.set(0)
	end

	function A.Hold(id)
		local W = A.World
		A.holds[id] = true
		W.cancel()

		if A.changed or not W.dedicated() or G.Cvar("navmeshng_navprep_keep_awake") == 0 then return end
		if W.get() ~= 0 and W.tick() ~= A.restoredAt then return end -- the admin's own 1 (a value we set is read back at the next tick only)

		A.changed = true
		W.set(1)
	end

	function A.Release(id)
		if not A.holds[id] then return end

		A.holds[id] = nil

		if next(A.holds) == nil and A.changed then A.World.later(A.RELEASE, A.Restore) end
	end

	-- a map change in the middle of a job: the convar lives in the engine, not in this Lua state
	F.Hook("ShutDown", "navmeshng_awake", A.Restore)

	function G.EveryTick(id, fn)
		A.Hold(id)
		F.SafeTimer(id, 0, 0, fn)
	end

	function G.StopTick(id)
		timer.Remove(id)
		A.Release(id)
	end

	-- one job run over frames, a slice of state.Budget() seconds each, given up when state.Busy() (the navmesh repair, the sliver pass). what = its name in an error,
	-- onEnd(res) = told when it ends (nil: given up). sliced.run = the run in course {co, sliceEnd, ticks, ms, maxMs}, nil: none
	function G.SlicedJob(hook, what, state, onEnd)
		local sliced = {}

		-- the run is dropped, nobody is told
		function sliced.Stop()
			if sliced.run then G.StopTick(hook) end

			sliced.run = nil
		end

		function sliced.Finish(res)
			G.StopTick(hook)
			sliced.run = nil
			onEnd(res)
		end

		function sliced.Tick()
			local run = sliced.run

			if not run then
				G.StopTick(hook)

				return
			end

			-- a generation that begins stops the run: the mesh is going to be replaced
			if state.Busy() and coroutine.status(run.co) ~= "dead" then
				sliced.Finish(nil)

				return
			end

			local t0 = SysTime()
			run.sliceEnd = t0 + state.Budget()

			local ok, res = coroutine.resume(run.co)
			local ms = (SysTime() - t0) * 1000

			if sliced.run ~= run then return end -- the mesh was renewed inside the slice: the run is over

			run.ticks, run.ms = run.ticks + 1, run.ms + ms
			if ms > run.maxMs then run.maxMs = ms end

			if not ok then
				ErrorNoHalt("[NavMeshNG] " .. what .. ": " .. tostring(res) .. "\n")
				sliced.Finish(nil)

				return
			end

			if coroutine.status(run.co) == "dead" then
				if type(res) == "table" then res.ticks, res.tickMs, res.maxTickMs = run.ticks, run.ms, run.maxMs end

				sliced.Finish(res)
			end
		end

		-- runs work(yield) from the timer, which calls tick (sliced.Tick under the caller's name). Returns true | false, why
		function sliced.Start(gates, work, tick)
			if sliced.run then return false, "already running" end

			local why = gates()

			if why then return false, why end

			sliced.run = {ticks = 0, ms = 0, maxMs = 0}

			local function slice()
				local run = sliced.run

				if run and run.sliceEnd and SysTime() >= run.sliceEnd then coroutine.yield() end
			end

			sliced.run.co = coroutine.create(function() return work(slice) end)
			G.EveryTick(hook, tick)

			return true
		end

		return sliced
	end
end
