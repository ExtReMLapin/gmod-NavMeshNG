-- THE MOVING WATER on its real map (lua_job, server, d1_canals_03: the only map of 97 looked at that has one, underground_water_mhroom01). Generates the mesh, raises the water, and checks: no path from dry ground
-- to dry ground goes through a deep area; from every deep area a path leads out when one existed; a save sees the whole mesh; the water lowered, or a map cleanup, gives every link back.
-- args: pairs (40), seed (7)

local args = job.args or {}
local NW, NP = NavMeshNG.NavWater, NavMeshNG.NavPrep
local out = {}

local function check(ok, what) out[#out + 1] = (ok and "ok   " or "FAIL ") .. what end

local function print_(...) out[#out + 1] = "     " .. string.format(...) end

local function water() return NW.Entities()[1] end

if not IsValid(water()) then return "no moving water on this map" end

if navmesh.GetNavAreaCount() == 0 or args.generate then
	local done = false
	NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function() done = true end)

	while not done do job:frames(1) end
end

job:sleep(8) -- the passes over a new mesh

local function links()
	local t, marks = {}, 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for side = 0, 3 do
			for _, b in ipairs(a:GetAdjacentAreasAtSide(side)) do t[a:GetID() .. ">" .. b:GetID() .. "@" .. side] = true end
		end

		for _, l in ipairs(a:GetLadders()) do t[a:GetID() .. ">ladder" .. l:GetID()] = true end

		if a:HasAttributes(NAV_MESH_AVOID) then marks = marks + 1 end
	end

	return t, marks
end

local function differ(p, q)
	local gone, new = 0, 0

	for k in pairs(p) do if not q[k] then gone = gone + 1 end end
	for k in pairs(q) do if not p[k] then new = new + 1 end end

	return gone, new
end

-- the areas one can walk to from `from` (up = by ladders too)
local function reach(from, up)
	local seen, queue, i = {[from:GetID()] = from}, {from}, 1

	while queue[i] do
		local list = queue[i]:GetAdjacentAreas()

		if up then
			for _, l in ipairs(queue[i]:GetLadders()) do
				for _, get in ipairs({"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}) do
					local e = l[get](l)
					if IsValid(e) then list[#list + 1] = e end
				end
			end
		end

		for _, b in ipairs(list) do
			if not seen[b:GetID()] then
				seen[b:GetID()] = b
				queue[#queue + 1] = b
			end
		end

		i = i + 1
	end

	return seen
end

local function dry(a) return NW.S.deep[a:GetID()] == nil end

local function move(input)
	water():Fire(input)
	local last, still = nil, 0

	while still < 3 do
		job:sleep(1)
		local z = water():GetPos().z
		still = z == last and still + 1 or 0
		last = z
	end

	job:sleep(2)

	return last
end

local before, avoid = links()
print_("%d areas, water at %.0f, %d deep now, %d AVOID", navmesh.GetNavAreaCount(), water():GetPos().z, table.Count(NW.S.deep), avoid)
local whole0 = NW.Whole(links)

local z = move("Open")
local deep = table.Count(NW.S.deep)
print_("raised to %.0f: %d deep areas, %d links and %d ladders cut", z, deep, #NW.S.cuts, #NW.S.ladders)
check(deep > 0, "areas are under water")
local during, marks = links()
check(marks == table.Count(NW.S.deep), "AVOID on them and on nothing else: " .. marks)
local t = SysTime()
local whole = NW.Whole(links)
print_("whole mesh seen and put back in %.1f ms (the reading of all the links included)", (SysTime() - t) * 1000)
local gone, new = differ(whole0, whole)
check(gone == 0 and new == 0, "a save sees the whole mesh: " .. gone .. " links missing, " .. new .. " too many")
gone, new = differ(during, (links()))
check(gone == 0 and new == 0, "and the cuts are the same after it: " .. gone .. " / " .. new)

local entering = 0

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	if dry(a) then
		for _, b in ipairs(a:GetAdjacentAreas()) do if not dry(b) then entering = entering + 1 end end
	end
end

check(entering == 0, "links from dry to deep left: " .. entering)

-- the ways out of the deep areas: on foot, by a ladder only, none (the level has a closed pit)
local flooded = table.Copy(NW.S.deep)

local function exits()
	local r = {0, 0, 0}

	for _, a in pairs(flooded) do
		local kind = 3

		for id in pairs(reach(a, true)) do if not flooded[id] then kind = 2 end end
		for id in pairs(reach(a)) do if not flooded[id] then kind = 1 end end

		r[kind] = r[kind] + 1
	end

	return table.concat(r, " / ")
end

local cutExits, wholeExits = exits(), NW.Whole(exits)
check(cutExits == wholeExits, "deep areas that lead out on foot / by a ladder only / not at all: " .. cutExits .. ", on the whole mesh " .. wholeExits)

-- real paths of the engine between dry areas
local E = {Base = "base_nextbot", Type = "nextbot"}
function E:Initialize() self:SetModel("models/kleiner.mdl") end
function E:RunBehaviour()
	while true do
		if self.goal then
			local p = Path("Follow")
			p:SetGoalTolerance(20)
			p:Compute(self, self.goal)
			self.found = {}

			for _, s in ipairs(p:IsValid() and p:GetAllSegments() or {}) do self.found[#self.found + 1] = s.area end

			self.goal = nil
		end

		coroutine.yield()
	end
end
scripted_ents.Register(E, "navmeshng_navwater_bot")

local function path(a, b)
	local bot = ents.Create("navmeshng_navwater_bot")
	bot:SetPos(a:GetCenter() + Vector(0, 0, 4))
	bot.goal = b:GetCenter()
	bot:Spawn()

	for _ = 1, 60 do
		job:frames(1)
		if bot.found then break end
	end

	local f = bot.found or {}
	bot:Remove()

	return f
end

local all, wet, close = navmesh.GetAllNavAreas(), {}, {}

for _, a in pairs(flooded) do wet[#wet + 1] = a end

table.sort(wet, function(p, q) return p:GetID() < q:GetID() end)

-- the dry areas a few steps from the water
local seen, queue, i = {}, {}, 1

for _, a in ipairs(wet) do
	seen[a:GetID()] = 0
	queue[#queue + 1] = a
end

while queue[i] do
	local a = queue[i]
	local n = seen[a:GetID()]
	local beside = a:GetIncomingConnections()
	table.Add(beside, a:GetAdjacentAreas())
	i = i + 1

	for _, b in ipairs(n < 6 and beside or {}) do
		if not seen[b:GetID()] then
			seen[b:GetID()] = n + 1
			queue[#queue + 1] = b
			if dry(b) and b:GetSizeX() > 30 and b:GetSizeY() > 30 then close[#close + 1] = b end
		end
	end
end

local pairs_ = args.pairs or 40

-- on the whole mesh, ways between dry areas that go through the water
NW.Lift()
math.randomseed(args.seed or 7)
local through = {}

for _ = 1, 3000 do
	if #through >= pairs_ then break end

	local a, b = close[math.random(#close)], close[math.random(#close)]
	local f, into = path(a, b), false

	for _, s in ipairs(f) do into = into or flooded[s:GetID()] ~= nil end

	if into and f[#f] == b then through[#through + 1] = {a, b} end
end

-- the same ways asked each time: those, then out of each deep area
local function ways()
	math.randomseed(args.seed or 7)
	local crossed, arrived, left = 0, 0, 0

	for _, w in ipairs(through) do
		local a, b = w[1], w[2]
		local f = path(a, b)
		local into = false

		for _, s in ipairs(f) do into = into or flooded[s:GetID()] ~= nil end

		if into then crossed = crossed + 1 end
		if f[#f] == b then arrived = arrived + 1 end
	end

	for _, a in ipairs(wet) do
		local got = false

		for _ = 1, 4 do
			local f = path(a, close[math.random(#close)])
			got = got or #f > 0 and not flooded[f[#f]:GetID()]
		end

		if got then left = left + 1 end
	end

	return crossed, arrived, left
end

local crossed0, arrived0, left0 = ways()
NW.Pass()
local crossed, arrived, left = ways()
check(#through > 0, "ways between dry areas that go through the water on the whole mesh: " .. #through)
check(crossed == 0, string.format("%d paths between dry areas: %d go through the water (%d on the whole mesh), %d arrive (%d)", #through, crossed, crossed0, arrived, arrived0))
check(left >= left0, string.format("bots caught in the water that find a path to dry ground: %d of %d (%d on the whole mesh)", left, #wet, left0))

move("Close")
gone, new = differ(before, (links()))
check(gone == 0 and new == 0, "the water lowered, every link is back: " .. gone .. " missing, " .. new .. " too many")
check(select(2, links()) == avoid, "and no AVOID is left")

move("Open")
check(table.Count(NW.S.deep) > 0, "raised again")
game.CleanUpMap()
job:sleep(3)
gone, new = differ(before, (links()))
check(gone == 0 and new == 0, "map cleanup, the water is back at its place: " .. gone .. " missing, " .. new .. " too many")
job:sleep(2)
check(not timer.Exists("navmeshng_navwater"), "it stands still: no timer looks at it")
water():Fire("Open")
job:frames(5)
check(timer.Exists("navmeshng_navwater"), "an input moves it: it is followed")
move("Close")
job:sleep(3)
check(not timer.Exists("navmeshng_navwater"), "and left alone when it is back")
gone, new = differ(before, (links()))
check(gone == 0 and new == 0, "with every link: " .. gone .. " missing, " .. new .. " too many")

return table.concat(out, "\n")
