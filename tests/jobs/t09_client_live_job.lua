-- T09: what a REAL client shows. lua_job, CLIENT realm of a game connected to a server that runs the addon (dedicated or listen). It watches for args.seconds (20 by default) and returns:
--   bar      each different line of the bar, in order; barFrames = frames it was hooked; barLeft = the hook is still there at the end
--   chat     the chat lines of the addon
--   wave     {areas, seconds, frames, ms = mean cost of a frame, worst}; waveLeft
--   viewer   {on, hooked, areas, links, drawn}
--   convars  the convars of the viewer this client can see (a replicated convar that only the server creates is missing on a remote client)
--   remote   true when the client is not the host
-- Start it with async = true, then make the server do something: navmeshng_nav_prepare generate, navmeshng_navwave_now, navmeshng_navshow 1.

local job = job
local a = job.args or {}
local N = NavMeshNG

if not N or not N.NavProgressView then return {ok = false, why = "the client files of the addon did not load"} end

local out = {bar = {}, barFrames = 0, chat = {}, convars = {}, remote = not LocalPlayer():IsListenServerHost()}
local WAVE = "PostDrawTranslucentRenderables"
local cost, frames, worst, began, ended, wrapped = 0, 0, 0, nil, nil, nil

hook.Add("ChatText", "navmeshng_t09", function(_, _, text) if text:find("NavMeshNG", 1, true) then out.chat[#out.chat + 1] = text end end)

for _, name in ipairs({"navmeshng_navshow", "navmeshng_navshow_radius", "navmeshng_navshow_max_draw", "navmeshng_navshow_lift", "navmeshng_navshow_fast"}) do
	local c = GetConVar(name)
	out.convars[name] = c and c:GetString() or "missing"
end

local stop = RealTime() + (a.seconds or 20)

while RealTime() < stop do
	local s = N.NavProgressView.state

	if N.NavProgressView.Hooked() then out.barFrames = out.barFrames + 1 end

	if s then
		local line = N.NavProgress.Title(s)

		if out.bar[#out.bar] ~= line then out.bar[#out.bar + 1] = line end
	end

	local h = (hook.GetTable()[WAVE] or {}).navmeshng_navwave

	if h and h ~= wrapped then
		-- the draw of the wave, timed
		wrapped = function(...)
			local t = SysTime()
			h(...)
			local ms = (SysTime() - t) * 1000
			cost, frames, worst = cost + ms, frames + 1, math.max(worst, ms)
		end
		hook.Add(WAVE, "navmeshng_navwave", wrapped)
		wrapped = hook.GetTable()[WAVE].navmeshng_navwave -- what the table holds (the job tool may wrap a hook)
		began = began or RealTime()
	elseif not h and began and not ended then
		ended = RealTime()
	end

	job:frames(1)
end

hook.Remove("ChatText", "navmeshng_t09")
local V = N.NavShowView
out.ok = true
out.barLeft = N.NavProgressView.Hooked()
out.wave = began and {seconds = (ended or RealTime()) - began, frames = frames, ms = frames > 0 and cost / frames or 0, worst = worst} or nil
out.waveLeft = N.NavWaveView.Active()
out.viewer = {on = V.On(), hooked = V.Hooked(), areas = V.S.n, links = V.L.n, drawn = V.drawn.areas}

return out
