-- O3 (the owner, 2026-11-26: "a small progress bar at the top of the screen while our generator runs, with the phase, a global percentage and the time left"): the pure model
-- shared by the server (lua/navmeshng/sv_navprep.lua feeds it from the generator's phases and sends it at most NPG.SEND_INTERVAL apart) and the client (lua/navmeshng/cl_navprogress.lua
-- draws it). Tests: tests/sh_navprogress_test.lua.
--   NPG.New(weights) -> p     weights {phase = share of the time}: only the phases listed count, normalised to 1
--   p:Update(phase, done, total, now)   p:Pct() (0..1, never back, at most 0.99 before Finish)   p:Eta(now) (seconds, nil while unsteady)   p:Finish(ok, text)
--   NPG.Encode(p) -> {phase, pct (0..100), state (0 running, 1 done, 2 failed), newVersion, from, to}   NPG.Decode(t) -> the same, clamped   NPG.Title(s) the line of the bar   NPG.Tag(s) the coloured tag beside it, or nil   NPG.EndText(info) the ONE chat line of the end

NavMeshNG = NavMeshNG or {}

local NPG = {}
NavMeshNG.NavProgress = NPG

NPG.PHASES = {"sampling", "rectangles", "links", "jumps", "keep", "edges", "clearing", "areas", "hiding", "saving", "zones", "rooms", "sending", "dump"}
NPG.LABELS = {
	sampling = "Sampling...", rectangles = "Rectangles...", links = "Links...", jumps = "Jump links...", keep = "Sorting the pieces...", edges = "Checking the edges...", clearing = "Removing the old mesh...", areas = "Creating the areas...",
	hiding = "Cover points...", -- FNAVHIDE: the corners soldiers take cover at, computed for OUR mesh at the end of a generation (navgen/sv_navhiding.lua)
	saving = "Saving...", -- from here on: what follows the mesh, on the same bar (sv_navafter.lua)
	zones = "Indoor and outdoor...", -- the in/out map (sv_zones.lua); a bar of its own when it is computed alone
	rooms = "Rooms...", -- the rooms and the openings (sv_rooms.lua); the same
	sending = "Sending to the players...", -- the mesh, for the shockwave (sv_navwave.lua)
	dump = "Writing the mesh..." -- the mesh dump of the branch navmeshng-ui; never sent on main
}
-- the share of the time of each phase, MEASURED on gm_construct: the sampling is most of it
-- (gm_construct, world seeds, 26 u, 1.47 M cells, 39 561 areas: sampling 39.4 s, rectangles 2.6, links 4.5, keep 0.2, areas 66 s: the lift traces of the big areas;
-- FNAVHIDE: hiding 5 s = 4 %, taken from the areas)
NPG.WEIGHTS = {sampling = 0.34, rectangles = 0.03, links = 0.04, jumps = 0.02, keep = 0.01, edges = 0.01, clearing = 0.03, areas = 0.43, hiding = 0.04, saving = 0.005, zones = 0.015, rooms = 0.02, sending = 0.01, dump = 0} -- dump is not part of a generation: it has its own bar (NPG.New({dump = 1}), navmeshng_navnote done), so its share of a generation is 0
NPG.SEND_INTERVAL = 0.25 -- 4 messages a second at most
NPG.MAX_BEFORE_END = 0.99
NPG.ETA_STEADY = 1.3 -- the last three estimates of the time left within this ratio: shown

-- The words of the bar (English only: owner, 2026-12-13). The bar shows a title, the phase and the percent, nothing else.
local TITLE, DUMP_TITLE, DUMP_DONE = "Navmesh", "Mesh notes", "Mesh written"

-- the line of the bar for a decoded message (NPG.Decode): "Navmesh: Sampling...  12 %"
function NPG.Title(s)
	if s.state == 1 then
		return (s.phase == "dump" and DUMP_DONE or (TITLE .. ": done"))
	elseif s.state == 2 then
		return TITLE .. ": failed"
	end

	return (s.phase == "dump" and DUMP_TITLE or TITLE) .. ": " .. (NPG.LABELS[s.phase] or "...") .. "  " .. s.pct .. " %"
end

-- why a mesh that was there is made again, in a coloured tag beside the title, for every player (owner, 2026-12-29): p.newVersion, our mesh was made by a version of the generator that is not kept any more;
-- p.from, p.to: that version (0: the mesh notes none, "V?") and ours
function NPG.Tag(s)
	if not s.newVersion or s.state == 2 then return nil end

	local from, to = s.from or 0, s.to or 0

	return "New generator version" .. (to > 0 and ": " .. "V" .. (from > 0 and from or "?") .. " -> V" .. to or "")
end

-- the line under the bar, for who may change it (owner, 2026-12-26). key: what the player bound to the spawn menu ("q", nil: nothing); menu: this gamemode has a spawn menu
function NPG.Hint(key, menu)
	local head = "Automatic generation can be turned off: "

	if not menu then return head .. "navmeshng_set auto 0 in the console" end

	return head .. (key and key ~= "" and string.upper(key) or "spawn menu") .. " > Utilities > NavMeshNG"
end

-- THE END LINE (owner, 2026-12-13: no chat at the start nor during a run, exactly ONE line to the players at the end, in plain English, short). Pure.
--   info = {ok = true, areas = n, saved = "saved" | "off" | "failed", map = "gm_construct"}   the mesh is applied now (saved: written to maps/<map>.nav)
--          {ok = false, why = "..."}                                                          it could not be built
--          {cancelled = true} or {ok = false, why = "cancelled"}                              the run was stopped
NPG.END_MAX = 200 -- bytes: the chat limit is 255 with the prefix (NavMeshNG.Chat.MAX)

function NPG.EndText(info)
	if info.cancelled or (not info.ok and info.why == "cancelled") then return "The navmesh generation was cancelled." end

	if not info.ok then
		local why = string.gsub(string.gsub(tostring(info.why or ""), "%s+", " "), "[%s%.]+$", "")

		if why == "" then return "The navmesh could not be built." end

		return "The navmesh could not be built: " .. NavMeshNG.Chat.Split(why, 120)[1] .. "." -- cut between two letters, never inside one
	end

	local n = info.areas or 0
	local head = "The navmesh is ready (" .. n .. (n == 1 and " area" or " areas") .. ") and applied now. "
	local path = "maps/" .. string.sub(tostring(info.map or "<map>"), 1, 64) .. ".nav"

	if info.saved == "saved" then return head .. "It was saved to " .. path .. "." end

	if info.saved == "failed" then return head .. "Saving it to " .. path .. " failed, so it is not saved." end

	return head .. "It was not saved."
end

local P = {}
P.__index = P

function NPG.New(weights)
	weights = weights or NPG.WEIGHTS
	local order, w, sum = {}, {}, 0

	for _, ph in ipairs(NPG.PHASES) do
		if weights[ph] and weights[ph] > 0 then
			order[#order + 1] = ph
			sum = sum + weights[ph]
		end
	end

	local before, acc = {}, 0

	for i, ph in ipairs(order) do
		w[ph] = weights[ph] / sum
		before[ph] = acc
		acc = acc + w[ph]
	end

	return setmetatable({order = order, w = w, before = before, pct = 0, phase = order[1], state = "running", text = "", etas = {}}, P)
end

function P:Update(phase, done, total, now)
	if self.state ~= "running" or not self.w[phase] then return self.pct end

	self.start = self.start or now
	local frac = (total and total > 0) and math.Clamp((done or 0) / total, 0, 1) or 0
	local raw = self.before[phase] + self.w[phase] * frac

	if raw > NPG.MAX_BEFORE_END then raw = NPG.MAX_BEFORE_END end

	if raw > self.pct then self.pct = raw end

	if self.before[phase] >= self.before[self.phase] then self.phase = phase end

	-- an estimate of the time left at each update, from the mean rate since the start
	if now and self.pct > 0 and now > self.start then
		local e = (now - self.start) * (1 - self.pct) / self.pct
		local etas = self.etas
		etas[#etas + 1] = e

		if #etas > 3 then table.remove(etas, 1) end
	end

	return self.pct
end

function P:Pct()
	return self.pct
end

-- the time left (s), nil while the estimate is not steady: at least 2 s of work, 5 %, and the last three estimates within NPG.ETA_STEADY of each other
function P:Eta(now)
	if self.state ~= "running" or not self.start or not now or now - self.start < 2 or self.pct < 0.05 or #self.etas < 3 then return nil end

	local lo, hi = math.huge, 0

	for _, e in ipairs(self.etas) do
		if e < lo then lo = e end
		if e > hi then hi = e end
	end

	if lo <= 0 or hi / lo > NPG.ETA_STEADY then return nil end

	return math.floor(self.etas[#self.etas] + 0.5)
end

function P:Finish(ok, text)
	self.state = ok and "done" or "failed"
	self.text = tostring(text or "")

	if ok then self.pct = 1 end
end

local STATE = {running = 0, done = 1, failed = 2}

-- the network message: what the bar needs and nothing else (a phase, a percent, a state, why); the end line is a chat line written by the server
function NPG.Encode(p)
	return {phase = p.phase or "", pct = math.floor(p.pct * 100), state = STATE[p.state] or 0, newVersion = p.newVersion == true, from = p.from or 0, to = p.to or 0}
end

function NPG.Decode(t)
	local pct = math.Clamp(math.floor(tonumber(t.pct) or 0), 0, 100)
	local state = tonumber(t.state)

	return {phase = NPG.LABELS[t.phase] and t.phase or "", pct = pct, state = (state == 1 or state == 2) and state or 0, newVersion = t.newVersion == true, from = tonumber(t.from) or 0, to = tonumber(t.to) or 0}
end

return NPG
