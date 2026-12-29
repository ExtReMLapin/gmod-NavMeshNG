-- The damage zones on the real map (sv_navhurt.lua): d1_canals_05, a toxic pool at 4224 3584 and a live cable at 5424 1002. A dedicated server, on that map:
--   lua_job tests/jobs/navhurt_job.lua {gen = true}      gen: makes the mesh first
-- Says, for each: the areas in it, the large ones it would have marked, what turns the marks on and off, and by where a NextBot's path goes.

local args = job.args or {}
local out = {}
local function say(...) out[#out + 1] = string.format(...) end
local NH, NP = NavMeshNG.NavHurt, NavMeshNG.NavPrep

job:sleep(2)

if args.gen then
	local done, res = false, nil
	NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function(r) done, res = true, r end)
	while not done do job:frames(1) end
	say("made: %d areas in %.1f s", res and res.areas or 0, res and res.seconds or 0)
	job:sleep(3)
end

local function marked()
	local n, floor = 0, 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:HasAttributes(NAV_MESH_AVOID) then n, floor = n + 1, floor + a:GetSizeX() * a:GetSizeY() end
	end

	return n, floor
end

local zones = NH.State.Zones()
local n, floor = marked()
say("%d zones, %d areas marked, %d u2", #zones, n, floor)

local t0 = SysTime()
NH.S.hit = {}
NH.Pass()
say("a whole pass %.2f ms", (SysTime() - t0) * 1000)
t0 = SysTime()
NH.Watch()
say("a look %.3f ms", (SysTime() - t0) * 1000)

-- how much of the marked floor is out of every zone, and of the floor beside it in one (points every 6 u)
local all = {}
for _, z in ipairs(zones) do if z.on then table.Add(all, z.solids) end end

local bad, points, over, lost, worst = 0, 0, 0, 0, {}

for k, a in ipairs(navmesh.GetAllNavAreas()) do
	local nw, se = a:GetCorner(0), a:GetCorner(2)
	local near = {}

	for _, s in ipairs(all) do
		if nw.x - 13 < s.x1 and se.x + 13 > s.x0 and nw.y - 13 < s.y1 and se.y + 13 > s.y0 then near[#near + 1] = s end
	end

	if #near > 0 then
		local yes, no = 0, 0

		for x = nw.x + 3, se.x, 6 do
			for y = nw.y + 3, se.y, 6 do
				local z, hurt = a:GetZ(Vector(x, y, 0)), false
				for _, s in ipairs(near) do hurt = hurt or NH.Touches(s, x, y, z) end
				if hurt then yes = yes + 1 else no = no + 1 end
			end
		end

		points = points + yes + no

		if a:HasAttributes(NAV_MESH_AVOID) then over = over + no else lost = lost + yes end

		if yes > 0 and no > 0 and math.min(yes, no) * 36 > 2000 then
			bad = bad + 1
			if #worst < 8 then worst[#worst + 1] = string.format("#%d %s %dx%d in %d%% avoid %s", a:GetID(), tostring(a:GetCenter()), a:GetSizeX(), a:GetSizeY(), 100 * yes / (yes + no), tostring(a:HasAttributes(NAV_MESH_AVOID))) end
		end
	end

	if k % 50 == 0 then job:frames(1) end
end

say("floor near the zones: %d u2; marked although out of them %.1f %%, in one and not marked %.1f %%; areas with more than 2 000 u2 on each side of an edge: %d", points * 36, 100 * over / points, 100 * lost / points, bad)
for _, w in ipairs(worst) do say("   %s", w) end

for name, p in pairs({pool = Vector(4224, 3580, -478), cable = Vector(5424, 1002, -470)}) do
	local a = navmesh.GetNearestNavArea(p, false, 200, false, false)
	if IsValid(a) then say("%s: area %d, %d x %d u, avoid %s", name, a:GetID(), a:GetSizeX(), a:GetSizeY(), tostring(a:HasAttributes(NAV_MESH_AVOID))) end
end

-- the map turns the cable off and on
local cable

for _, e in ipairs(ents.FindByClass("trigger_hurt")) do
	if e:WorldSpaceCenter():Distance(Vector(5424, 1002, -420)) < 40 then cable = e end
end

if IsValid(cable) then
	local before = marked()
	cable:Fire("Disable")
	job:sleep(2.5)
	local off = marked()
	cable:Fire("Enable")
	job:sleep(2.5)
	say("the cable off: %d marked instead of %d; on again: %d", off, before, (marked()))
end

game.CleanUpMap()
job:sleep(3)
say("after a map cleanup: %d marked", (marked()))

-- do the paths go round? Trips between two dry places whose shortest way crosses a zone
local ENT = {Base = "base_nextbot", Type = "nextbot"}
function ENT:Initialize() self:SetModel("models/kleiner.mdl") end
function ENT:RunBehaviour() while true do coroutine.yield() end end
scripted_ents.Register(ENT, "navhurt_bot")

local function cost(area, from, ladder, _, length)
	if not IsValid(from) then return 0 end

	local d = length > 0 and length or area:GetCenter():Distance(from:GetCenter())

	return from:GetCostSoFar() + d * (area:HasAttributes(NAV_MESH_AVOID) and 20 or 1)
end

local function through(p)
	for _, s in ipairs(p:GetAllSegments() or {}) do
		if s.area:HasAttributes(NAV_MESH_AVOID) then return true end
	end

	return false
end

local tried, plain, read, longer = 0, 0, 0, 0
local dry = {}

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	if not a:HasAttributes(NAV_MESH_AVOID) and math.min(a:GetSizeX(), a:GetSizeY()) > 50 then dry[#dry + 1] = a end
end

math.randomseed(1)
local bot = ents.Create("navhurt_bot")
bot:SetPos(dry[1]:GetCenter())
bot:Spawn()

for _ = 1, 3000 do
	if tried >= 60 then break end

	local a, b = dry[math.random(#dry)], dry[math.random(#dry)]

	if a ~= b and a:GetCenter():Distance(b:GetCenter()) < 2500 then
		bot:SetPos(a:GetCenter())
		job:frames(1)
		local p = Path("Follow")

		if p:Compute(bot, b:GetCenter()) and through(p) then
			local q = Path("Follow")

			if q:Compute(bot, b:GetCenter(), cost) then
				tried, plain = tried + 1, plain + 1
				if through(q) then read = read + 1 end
				longer = longer + q:GetLength() / math.max(1, p:GetLength())
			end
		end
	end
end

bot:Remove()
say("%d trips whose shortest way crosses a zone: the engine's own cost crosses it %d times, a cost that reads AVOID %d times, %.2f times as long", tried, plain, read, longer / math.max(tried, 1))

return table.concat(out, "\n")
