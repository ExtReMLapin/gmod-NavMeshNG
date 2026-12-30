-- What CONTRACT.md says of the path search of the game, with the code of the page itself (its examples are read from it and run). It takes a few ticks: the game finds the area a NextBot stands on after its birth.
-- A dedicated server, any map with an info_player_start:
--   lua_job tests/jobs/contract_job.lua
-- Answers one line for each promise, and raises when one is broken: the game has changed, or the page is wrong.

local out, bad = {}, 0
local undo, areas = {}, {}

local function check(what, got, want)
	local ok = got == want
	if not ok then bad = bad + 1 end
	out[#out + 1] = (ok and "ok     " or "BROKEN ") .. what .. ": " .. tostring(got) .. (ok and "" or ", not " .. tostring(want))
end

local function corner(ix, iy, up) return ents.FindByClass("info_player_start")[1]:GetPos() + Vector(ix * 100, iy * 100, 1500 + (up or 0)) end

local function area(name, ix, iy, up)
	local p = corner(ix, iy, up)
	local a = navmesh.CreateNavArea(p, p + Vector(100, 100, 0))
	areas[name], undo[#undo + 1] = a, function() a:Remove() end

	return a
end

local function both(a, b) a:ConnectTo(b) b:ConnectTo(a) end

-- the examples of the page
local page = file.Read("CONTRACT.md", "MOD") or error("no CONTRACT.md: mount the folder of the addon")

local function example(word, before, after)
	for code in string.gmatch(page, "```lua\n(.-)```") do
		if string.find(code, word, 1, true) then return CompileString(before .. code .. after, "CONTRACT.md " .. word) end
	end

	error("no example with " .. word)
end

local costly = example("path:Compute(bot, goal, function", "local path, bot, goal = ... ", " return found")
local WaysFrom = example("local function WaysFrom", "", " return WaysFrom")()

local WhatBlocks = example("local function WhatBlocks", "", " return WhatBlocks")()

local ENT = {Base = "base_nextbot", Type = "nextbot"}
function ENT:Initialize() self:SetModel("models/humans/group01/male_01.mdl") self.loco:SetGravity(0) end
function ENT:RunBehaviour() while true do coroutine.yield() end end
scripted_ents.Register(ENT, "navmeshng_test_contract")

local plate = ents.Create("prop_physics")
plate:SetModel("models/hunter/plates/plate16x16.mdl")
plate:SetPos(corner(1.5, 1) - Vector(0, 0, 2))
plate:Spawn()
plate:GetPhysicsObject():EnableMotion(false)
job:frames(2)

-- what Compute answers, whether it leaves a path, and by which areas: "true, valid: A B C"
local function way(from, to, mine)
	local b = ents.Create("navmeshng_test_contract")
	b:SetPos(from:GetCenter() + Vector(0, 0, 2))
	b:Spawn()
	job:sleep(0.4)

	local path, names, found = Path("Follow"), {}
	if mine then found = mine(path, b, to:GetCenter()) else found = path:Compute(b, to:GetCenter()) end

	for _, s in ipairs(path:GetAllSegments() or {}) do
		for name, a in pairs(areas) do
			if a == s.area and names[#names] ~= name then names[#names + 1] = name end
		end
	end

	local text = tostring(found == true) .. (path:IsValid() and ", valid: " or ", none: ") .. table.concat(names, " ")
	b:Remove()

	return text
end

local function ways(a)
	local names = {}

	for _, w in ipairs(WaysFrom(a)) do
		for name, x in pairs(areas) do
			if x == w.to then names[#names + 1] = name .. (w.ladder and " by a ladder" or "") end
		end
	end

	table.sort(names)

	return table.concat(names, ", ")
end

local ok, err = pcall(function()
	local A, B, C = area("A", 0, 0), area("B", 1, 0), area("C", 2, 0)
	both(A, B)
	both(B, C)
	check("an open way", way(A, C), "true, valid: A B C")

	B:MarkAsBlocked()
	check("the only way is blocked: no way, and a straight line to the goal", way(A, C), "false, valid: A C")
	check("a goal in a blocked area: up to the area before", way(A, B), "true, valid: A")
	local asked = {}

	way(A, C, function(path, b, goal)
		return path:Compute(b, goal, function(to, from)
			asked[to:GetID()] = true

			return IsValid(from) and from:GetCostSoFar() + 1 or 0
		end)
	end)

	check("the cost function is asked about the first area", asked[A:GetID()], true)
	check("and not about the blocked one", asked[B:GetID()], nil)
	check("WaysFrom leaves the blocked area out", ways(A), "")

	-- the bot is on it when it closes
	do
		local b = ents.Create("navmeshng_test_contract")
		B:MarkAsUnblocked()
		b:SetPos(B:GetCenter() + Vector(0, 0, 2))
		b:Spawn()
		job:sleep(0.4)
		check("the bot stands on it", b:GetLastKnownArea() == B, true)
		B:MarkAsBlocked()
		job:sleep(0.4)
		check("from inside a blocked area: no way, not even out", Path("Follow"):Compute(b, C:GetCenter()) == true, false)
		b:Remove()
	end

	local D, E, F = area("D", 0, 1), area("E", 1, 1), area("F", 2, 1)
	both(A, D)
	both(D, E)
	both(E, F)
	both(F, C)
	check("another way round it", way(A, C), "true, valid: A D E F C")

	B:MarkAsUnblocked()
	B:SetAttributes(NAV_MESH_AVOID)
	check("'avoid' without a cost function: ignored", way(A, C), "true, valid: A B C")
	check("'avoid' with the example of the page: round it", way(A, C, costly), "true, valid: A D E F C")
	B:SetAttributes(0)
	B:MarkAsDamaging(1e7)
	check("a floor that hurts, without a cost function: ignored", way(A, C), "true, valid: A B C")
	check("a floor that hurts, with the example: round it", way(A, C, costly), "true, valid: A D E F C")
	B:MarkAsDamaging(-1)

	A:Disconnect(B)
	C:Disconnect(B)
	check("links out, none in: no path goes in", way(A, B), "false, valid: A B")
	check("a bot inside gets out", way(B, C), "true, valid: B C")

	local NL = NavMeshNG.Require("NavLadder")
	local H = area("H", 1, 1, 300)
	local foot = E:GetCenter() - Vector(0, 40, 0)
	local lad = NL.Create(foot + Vector(0, 0, 300), foot, 32, Vector(0, 1, 0))
	undo[#undo + 1] = function() if lad:IsValid() then lad:Remove() end end
	NL.Join(lad, E, H)
	check("a ladder without a cost function: not taken", string.sub(way(E, H), 1, 5), "false")
	check("a ladder with the example: taken", way(E, H, costly), "true, valid: E H")
	check("WaysFrom takes it up", ways(E), "D, F, H by a ladder")
	check("and down", ways(H), "E by a ladder")
	E:Disconnect(lad)
	check("one only goes down: not from its foot", ways(E), "D, F")
	check("but from its top", ways(H), "E by a ladder")
	E:ConnectTo(lad)
	for _, a in ipairs({E, H}) do lad:Disconnect(a) end -- as sv_navladderoff.lua does
	check("one that is off leads nowhere", ways(E) .. " / " .. ways(H), "D, F / ")
	check("nor in a path", string.sub(way(E, H, costly), 1, 5), "false")
end)

for i = #undo, 1, -1 do undo[i]() end
plate:Remove()

-- on a map that has some: what closes its areas is found nearly always
local seen, found = {}, 0

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	if a:IsBlocked() and (a:HasAttributes(NAV_MESH_TRANSIENT) or a:HasAttributes(NAV_MESH_BLOCKED_LUA) or a:HasAttributes(NAV_MESH_BLOCKED_PROPDOOR)) then
		local ent, what = WhatBlocks(a)
		local line = (a:HasAttributes(NAV_MESH_TRANSIENT) and "transient" or "other") .. ": " .. tostring(what) .. " " .. (ent and ent:GetClass() or "")
		seen[line], found = (seen[line] or 0) + 1, found + 1
	end
end

for line, n in SortedPairs(seen) do out[#out + 1] = "  " .. n .. " areas " .. line end
out[#out + 1] = bad .. " broken"
if not ok then error(tostring(err) .. "\n" .. table.concat(out, "\n"), 0) end
if bad > 0 then error(table.concat(out, "\n"), 0) end

return table.concat(out, "\n")
