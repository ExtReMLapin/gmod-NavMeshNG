-- STAIRS PROBE (navmesh research): a non-thinking soldier walks a short way, `tries` times, with NavMeshNG.Nav.MoveTo, and its collision bounds and
-- loco settings are reported. Used for walk 4 of the gm_construct walk test (stuck at the foot of the 16 u stairs at x=-1300, y=-725).
-- args: {from={x,y,z}, to={x,y,z}, tries=3, fix_bounds=false (SetCollisionBounds with mins.z 0), step=nil (loco step height)}. Read-only for the map; removes its soldier.
local A = job.args
local from, to = Vector(A.from[1], A.from[2], A.from[3]), Vector(A.to[1], A.to[2], A.to[3])
local out = {runs = {}}
local p = player.GetAll()[1]
local saved = p:GetPos()
p:SetPos(Vector(800, -1500, 1140))

for t = 1, A.tries or 3 do
	local bot = NavMeshNG.API.Spawn(from, Angle(0, A.yaw or 270, 0), {brain = false})
	job:frames(10)
	if A.fix_bounds then -- experiment: put the hull bottom at the feet (the model gives mins.z = -8.05)
		bot:SetCollisionBounds(Vector(-13, -13, 0), Vector(13, 13, 72))
		job:frames(2)
	end
	if A.step then bot.loco:SetStepHeight(A.step) end
	local mn, mx = bot:GetCollisionBounds()
	out.bounds = {mn, mx}
	out.loco = {step = bot.loco:GetStepHeight(), jump = bot.loco:GetMaxJumpHeight()}
	local done, res, why = false
	NavMeshNG.API.Do(bot, function(b)
		res, why = NavMeshNG.Nav.MoveTo(b, to, {kind = "run", speed = 220, tolerance = 40, maxTime = 20})
		done = true
	end)
	local t0 = CurTime()
	local trail = {}

	while not done and CurTime() - t0 < 25 do
		job:sleep(0.5)
		if IsValid(bot) then
			local q = bot:GetPos()
			trail[#trail + 1] = math.Round(q.x) .. " " .. math.Round(q.y) .. " " .. math.Round(q.z)
		end
	end

	out.runs[t] = {result = res, reason = why, seconds = math.Round(CurTime() - t0, 1), trail = table.concat(trail, " | ")}
	if IsValid(bot) then bot:Remove() end
	job:frames(5)
end

p:SetPos(saved)
return out
