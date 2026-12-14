-- GLASS-1: the two places of gm_funkis that stopped every tour for 2 x 15 s ( O2), walked by a soldier. Run with gmod-mcp lua_job on
-- gm_funkis (realm server, timeout 300). An observation that returns what happened; with args.check = true it errors when a walk does not end "ok".
--   door  door_terrace01 (func_door_rotating *249 at -100 -1028 76): the door entity is NOT SOLID, its glass is a func_brush parented to it, so the line the soldier traces at the door met
--         the brush, N.CanOpen(brush) was false, nobody sent the Open input and the soldier walked into the leaf: from area 472 (the terrace) to area 4419 (inside) through area 13788, the threshold the leaf cuts.
--   glass the glass wall (func_breakable at -624 -1140 72, unnamed, material glass, 15 hp): from area 1503 (inside) to area 2347 (outside) through areas 11642 / 11598. The soldier is stuck against it, waits the
--         patience, shoots it, the pane breaks, he is through.
-- args: {check = false, patience = 1.5, door = true, glass = true, maxTime = 40, shots = {door = "name", glass = "name"}}.

local args = job.args or {}
local out = {map = game.GetMap()}
local spawned = {}
local cvPatience = GetConVar("navmeshng_door_bash_after")
local oldPatience = cvPatience:GetString()
local oldContact, oldReload = GetConVar("navmeshng_grenade_contact"):GetString(), GetConVar("navmeshng_grenade_reload"):GetString()
include("navmeshng/sv_jobutil.lua")
local errWatch
local taskErrors = {}

local function area(id)
	local a = navmesh.GetNavAreaByID(id)

	assert(IsValid(a), "no nav area " .. id)

	return a
end

local function walk(fromId, toId, label)
	local a, b = area(fromId), area(toId)
	local bot = NavMeshNG.API.Spawn(a:GetCenter() + Vector(0, 0, 2), Angle(0, 0, 0), {brain = false})
	spawned[#spawned + 1] = bot
	job:frames(10)
	local goal = b:GetCenter()
	local result, reason
	local t0 = job:elapsed()
	local clip = bot.Clip

	NavMeshNG.API.Do(bot, function(self)
		result, reason = NavMeshNG.Nav.MoveTo(self, goal, {speed = 200, tolerance = 40, maxTime = args.maxTime or 40, bash = true})
	end)

	job:wait(function() return result ~= nil end, (args.maxTime or 40) + 10)
	local r = {label = label, result = result, reason = reason, seconds = math.Round(job:elapsed() - t0, 1), from = tostring(a:GetCenter()), to = tostring(goal), end_ = tostring(bot:GetPos()), flat = math.Round(bot:GetPos():Distance2D(goal)), rounds = clip - (bot.Clip or clip), bashed = bot.NavMeshNGBashed and bot.NavMeshNGBashed.method}
	out[label] = r

	return r
end

local ok, err = pcall(function()
	NavMeshNG.API.Clear()
	errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
		taskErrors[#taskErrors + 1] = tostring(msg)
	end)
	GetConVar("navmeshng_grenade_contact"):SetString("0")
	GetConVar("navmeshng_grenade_reload"):SetString("0")
	cvPatience:SetString(tostring(args.patience or 1.5))

	if args.door ~= false then
		local door
		for _, e in ipairs(ents.FindByName("door_terrace01")) do
			door = e
		end
		out.doorState0 = door and door:GetInternalVariable("m_toggle_state")
		local r = walk(472, 4419, "door")
		out.doorState1 = door and door:GetInternalVariable("m_toggle_state")

		if args.check then
			assert(r.result == "ok", "door: " .. tostring(r.result) .. " " .. tostring(r.reason))
		end
	end

	if args.glass ~= false then
		local r = walk(1503, 2347, "glass")
		local pane
		for _, e in ipairs(ents.FindInSphere(Vector(-624, -1140, 72), 20)) do
			if e:GetClass() == "func_breakable" then
				pane = e
			end
		end
		out.paneBroken = not IsValid(pane) or pane:Health() <= 0

		if args.check then
			assert(r.result == "ok" and out.paneBroken, "glass: " .. tostring(r.result) .. " " .. tostring(r.reason) .. " broken " .. tostring(out.paneBroken))
		end
	end

	out.taskErrors = #taskErrors
end)

if errWatch then errWatch.Stop() end
cvPatience:SetString(oldPatience)
GetConVar("navmeshng_grenade_contact"):SetString(oldContact)
GetConVar("navmeshng_grenade_reload"):SetString(oldReload)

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
