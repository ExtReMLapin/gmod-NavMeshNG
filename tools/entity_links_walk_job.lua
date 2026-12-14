-- GLASS-1 part B: does the path cost of sv_navobstacle.lua (navmeshng_nav_entity_links) change the walks that matter? Run with gmod-mcp lua_job (realm server, timeout 1800) on a map that has links
-- through entities (gm_funkis: 16 glass links, gm_fugu_lawson: 14). args: {pairs = 600, walk = 8, seed = 4242, bash = false}.
--   1. NO.Scan() finds the blocked links (the soldier's own kinds: glass, breakable, locked, fixed).
--   2. `pairs` random pairs of areas (300 to 2500 u apart, not underwater, the same seed for every run): the engine path with the mode 0 cost; the pairs whose path crosses a blocked link
--      are the ones that matter. Counted per mode (0, 1, 2): how many of those pairs still cross a blocked link (a pane that may be broken counts: it stays, with its cost), and the
--      total length of the paths.
--   3. up to `walk` of those pairs are WALKED by a soldier that does not think (NavMeshNG.Nav.MoveTo, run, 220 u/s, tolerance 60, maxTime 35; opts.bash = args.bash), once per mode, and the
--      results are compared (ok / stuck / failed / timeout, seconds).
-- Returns the table of the docs. Removes its soldiers; the convars are given back.

local A = job.args or {}
local NO = NavMeshNG.NavObstacle
local out = {map = game.GetMap(), scan = nil, paths = {}, walks = {}}
local spawned = {}
local UP = Vector(0, 0, 2)
include("navmeshng/sv_jobutil.lua")
local cvars = NavMeshNG.JobUtil.Cvars()
include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0

local ok, err = pcall(function()
	errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
		actionErrors = actionErrors + 1
	end)
	NavMeshNG.API.Clear()
	player.GetAll()[1]:SetPos(Vector(800, -1500, 1140))
	NavMeshNG.JobUtil.EnsureMarks(job)
	cvars.Set("navmeshng_nav_entity_links", "0")
	local st = NO.Scan()
	out.scan = {links = st.links, blocked = st.blocked, glass = st.glass, breakable = st.breakable, locked = st.locked, fixed = st.fixed}

	local good = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if not a:IsBlocked() and not a:IsUnderwater() then
			good[#good + 1] = a
		end
	end

	local bot = NavMeshNG.API.Spawn(good[1]:GetCenter() + UP, Angle(0, 0, 0), {brain = false})
	spawned[#spawned + 1] = bot
	job:frames(3)
	local path = Path("Follow")

	-- how many blocked links does the path cross
	local function crossings()
		local n, prev = 0, nil

		for _, s in ipairs(path:GetAllSegments()) do
			if IsValid(s.area) then
				local id = s.area:GetID()

				if prev and prev ~= id and NO.Get(prev, id) then
					n = n + 1
				end

				prev = id
			end
		end

		return n
	end

	local function compute(a, c, mode)
		cvars.Set("navmeshng_nav_entity_links", tostring(mode))
		bot:SetPos(a:GetCenter() + UP)
		bot:ClearLastKnownArea()
		job:frames(2)
		job:wait(function() return IsValid(bot:GetLastKnownArea()) end, 1)

		if NavMeshNG.Nav.Compute(bot, path, c:GetCenter()) then
			return crossings(), path:GetLength()
		end

		return nil
	end

	math.randomseed(A.seed or 4242)
	local crossing = {}
	local stat = {pairs = 0, crossMode0 = 0, crossMode1 = 0, crossMode2 = 0, noPath1 = 0, noPath2 = 0, len0 = 0, len1 = 0, len2 = 0}

	for i = 1, A.pairs or 600 do
		local a, c = good[math.random(#good)], good[math.random(#good)]
		local d = a:GetCenter():Distance(c:GetCenter())

		if d >= 300 and d <= 2500 then
			stat.pairs = stat.pairs + 1
			local n0, l0 = compute(a, c, 0)

			if n0 and n0 > 0 then
				stat.crossMode0 = stat.crossMode0 + 1
				crossing[#crossing + 1] = {a, c}
				local n1, l1 = compute(a, c, 1)
				local n2, l2 = compute(a, c, 2)
				stat.len0 = stat.len0 + l0

				if n1 then
					stat.len1 = stat.len1 + l1

					if n1 > 0 then
						stat.crossMode1 = stat.crossMode1 + 1
					end
				else
					stat.noPath1 = stat.noPath1 + 1
				end

				if n2 then
					stat.len2 = stat.len2 + l2

					if n2 > 0 then
						stat.crossMode2 = stat.crossMode2 + 1
					end
				else
					stat.noPath2 = stat.noPath2 + 1
				end
			end
		end

		if i % 20 == 0 then
			job:step()
		end
	end

	out.paths = stat

	-- the walks
	for _, mode in ipairs({0, 1, 2}) do
		cvars.Set("navmeshng_nav_entity_links", tostring(mode))
		local w = {ok = 0, stuck = 0, failed = 0, timeout = 0, other = 0, seconds = 0}

		for k = 1, math.min(#crossing, A.walk or 8) do
			local a, c = crossing[k][1], crossing[k][2]
			local b = NavMeshNG.API.Spawn(a:GetCenter() + UP, Angle(0, 0, 0), {brain = false})
			spawned[#spawned + 1] = b
			job:frames(8)
			local res, why
			local t0 = job:elapsed()

			NavMeshNG.API.Do(b, function(s)
				res, why = NavMeshNG.Nav.MoveTo(s, c:GetCenter(), {kind = "run", speed = 220, tolerance = 60, maxTime = 35, bash = A.bash == true})
			end)
			job:wait(function() return res ~= nil end, 45)
			w[res or "other"] = (w[res or "other"] or 0) + 1
			w.seconds = w.seconds + (job:elapsed() - t0)
			b:Remove()
			job:frames(3)
		end

		w.seconds = math.Round(w.seconds, 1)
		out.walks[tostring(mode)] = w
	end

	out.actionErrors = actionErrors
end)

if errWatch then errWatch.Stop() end
cvars.Restore()

for _, e in ipairs(spawned) do
	if IsValid(e) then
		e:Remove()
	end
end

NavMeshNG.API.Clear()

if not ok then
	error(tostring(err) .. "\n" .. util.TableToJSON(out), 0)
end

return out
