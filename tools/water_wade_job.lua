-- water_wade_job.lua (NAVWATER1 measure, NAVWADE1 proof): what a soldier does that is thrown INTO deep water, on the mesh the product command makes with navmeshng_navgen_water 0 and 1.
-- Points (args.points = {{name, deep = {x,y,z}, shore = {x,y,z} (optional)}...}; default: the lake of gm_construct, tests/jobs/water_job.lua: the shore (-512.5, 1562.5, -149), a point 201 u under the
-- surface (-562.5, 2325, -361), 760 u from the shore). Meshes (args.meshes = {{water = 0|1, depth = 64}...}; default: the rule off, then on at depth 64). Per mesh and point:
--   * `nearest`: how far the nearest nav area is from the soldier on the lake bed
--   * `moveTo` (Nav.MoveTo itself is NOT changed by the fix: a path needs a start area): NavMeshNG.Nav.MoveTo from the deep point to the shore (the job water_job.lua case 3): result, reason, seconds, water level, health (a soldier with no brain)
--   * `wade`: a soldier WITH a brain dropped at the deep point (navmeshng_wade_straight 1, the default): does the wade_out reaction (soldier/sv_wade.lua) bring his head out of the water, in how many
--     game seconds, his health then
--   * `control`: the same with navmeshng_wade_straight 0 (the old behaviour: the red side of the proof on a mesh with no lake bed)
-- Per row: `safe` / `dry` of the fix and `controlSafe` / `controlDry` (see judge: head out and health 70 or more at the end of 40 game seconds; dry = waist out too). Generates the mesh itself (NP.Start replace) and puts the engine's back at the end.
-- Run on a FRESH map:
--   lua_job {path = "<worktree>\\tools\\navmesh\\water_wade_job.lua", clock = "game", timeout_s = 1500, args = {...}}
-- Research read: lua/navmeshng/soldier/sv_wade.lua, sv_nav.lua DEEP_WATER (read only) 2.3.

include("navmeshng/sv_jobutil.lua")

local A = job.args or {}
local JU = NavMeshNG.JobUtil
local NP = NavMeshNG.NavPrep
local cv = GetConVar("navmeshng_navgen_water")
local cvDepth = GetConVar("navmeshng_navgen_water_depth")
local cvStraight = GetConVar("navmeshng_wade_straight")
local old, oldDepth, oldStraight = cv:GetString(), cvDepth:GetString(), cvStraight:GetString()
local out = {map = game.GetMap(), rows = {}}
local spawned = {}

local function vec(t)
	return Vector(t[1], t[2], t[3])
end

local points = A.points or {{name = "construct lake", deep = {-562.5, 2325, -361}, shore = {-512.5, 1562.5, -149}}}
local meshes = A.meshes or {{water = 0}, {water = 1, depth = 64}}

local function generate(m)
	cv:SetString(tostring(m.water))
	cvDepth:SetString(tostring(m.depth or 64))

	local done, res, why = false
	local started, sWhy = NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, replace = true, say = function() end}, function(r, w) res, why, done = r, w, true end)

	assert(started, tostring(sWhy))
	job:wait(function() return done end, 900)
	assert(res, "no mesh: " .. tostring(why))
	job:frames(3)

	return res.areas
end

local function wade(deep, straight)
	cvStraight:SetString(straight and "1" or "0")

	local bot = NavMeshNG.API.Spawn(deep + Vector(0, 0, 10), Angle(0, 0, 0), {})
	spawned[#spawned + 1] = bot

	local under = JU.WaitGameUntil(job, function() return not IsValid(bot) or bot:WaterLevel() >= 3 end, 4)
	local t0 = CurTime()
	local came = JU.WaitGameUntil(job, function() return not IsValid(bot) or bot:WaterLevel() < 2 end, 40)
	local died = not IsValid(bot) or not bot:Alive()
	local r = {wentUnder = under and true or false, cameOut = came and not died and true or false, died = died, seconds = CurTime() - t0, health = IsValid(bot) and bot:Health() or 0, water = IsValid(bot) and bot:WaterLevel() or -1}

	if not IsValid(bot) then
		return r
	end

	bot:Remove()
	job:frames(3)

	return r
end

-- safe: alive, head out of the water (level under 3: he wades the plateau at the waist) and health 70 or more; dry: his waist is out of the water too (level under 2)
local function judge(w, dry)
	return (not w.died and w.health >= 70 and w.water >= 0 and w.water < (dry and 2 or 3)) and true or false
end

local function trial(m, p)
	local deep = vec(p.deep)
	local first = NavMeshNG.Wade.Shores({GetPos = function() return deep + Vector(0, 0, 5) end})[1]
	local shore = p.shore and vec(p.shore) or first and first.pos -- no shore given: the first shore point of the soldier's own search
	local r = {point = p.name, water = m.water, depth = m.depth}
	local near = navmesh.GetNearestNavArea(deep, false, 10000, false, true)

	r.nearest = near and string.format("%.0f u", near:GetClosestPointOnArea(deep):Distance(deep)) or "none"
	cvStraight:SetString("1")

	-- 1. the CONTROL first (navmeshng_wade_straight 0: the old behaviour), then the fix: no state of an earlier soldier (the unreachable-place memory) is in the control's way
	r.control = wade(deep, false)
	r.wade = wade(deep, true)
	cvStraight:SetString("1")

	-- 2. MoveTo to the shore, brain off
	if not shore then
		r.moveTo = {"no shore found"}
		r.safe, r.dry = judge(r.wade), judge(r.wade, true)
	r.controlSafe, r.controlDry = judge(r.control), judge(r.control, true)

		return r
	end

	local bot = NavMeshNG.API.Spawn(deep + Vector(0, 0, 10), Angle(0, 0, 0), {brain = false})
	spawned[#spawned + 1] = bot
	JU.WaitGameUntil(job, function() return bot:WaterLevel() >= 3 end, 4)

	local result, reason
	local t0 = CurTime()

	NavMeshNG.API.Do(bot, function(self) result, reason = NavMeshNG.Nav.MoveTo(self, shore, {speed = 200, tolerance = 48, maxTime = 30}) end)
	JU.WaitGameUntil(job, function() return result ~= nil end, 33)
	r.moveTo = {tostring(result), tostring(reason), CurTime() - t0, bot:WaterLevel(), bot:Health()}
	bot:Remove()
	job:frames(3)

	r.safe, r.dry = judge(r.wade), judge(r.wade, true)
	r.controlSafe, r.controlDry = judge(r.control), judge(r.control, true)

	return r
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.Host(true):SetPos(Vector(800, -1500, 1140))

	for _, m in ipairs(meshes) do
		local areas = generate(m)

		for _, p in ipairs(points) do
			local r = trial(m, p)
			r.areas = areas
			out.rows[#out.rows + 1] = r
		end
	end
end)

cv:SetString(old)
cvDepth:SetString(oldDepth)
cvStraight:SetString(oldStraight)

for _, e in ipairs(spawned) do if IsValid(e) then e:Remove() end end

NavMeshNG.JobUtil.HostRelease()

if not ok then out.error = tostring(err) end

pcall(NavMeshNG.JobUtil.RestoreMesh)

return out
