-- SAVE FROM LUA (2026-11-25). Question of the owner: areas that OUR Lua code creates in memory (navmesh.CreateNavArea, as the
-- .ain fallback of NavMeshNG.NavFallback does for the maps that have no navmesh), can they be written to disk, at the place the engine reads
-- (garrysmod/maps/<map>.nav), with navmesh.Save(), and does the engine read that file back into the same mesh?
--
-- Run with gmod-mcp lua_job (realm server, async) on a map WITHOUT a navmesh (an HL2 map: d1_trainstation_02), on an instance of the private
-- desktop. SAFETY: it refuses to run when maps/<map>.nav already exists (navmesh.Save() would replace it: back it up first, see
--). The file it writes is in garrysmod/maps: the CALLER copies it to <work>\navmesh-research\generated\
-- DELETES it afterwards (the owner's own game would load it otherwise). Returns the measurements.

local out = {map = game.GetMap()}
local path = "maps/" .. out.map .. ".nav"

if file.Exists(path, "GAME") then
	error("refused: " .. path .. " already exists (navmesh.Save() would replace it)", 0)
end

local NF = NavMeshNG.NavFallback
job:wait(function() return NF.HasMesh() end, 25)

if not NF.HasMesh() then
	local built, why = NF.Ensure({nocache = true})
	out.ensure = tostring(built) .. " " .. tostring(why)
end

job:frames(5)
out.areasBuilt = navmesh.GetNavAreaCount()
assert(out.areasBuilt > 0, "no area to save: the map has no node graph either")

local function links()
	local n = 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		n = n + #a:GetAdjacentAreas()
	end

	return n
end

out.linksBuilt = links()
out.isLoadedBefore = navmesh.IsLoaded()

-- 30 fixed pairs of area centres; the path lengths of a brainless soldier between them, before and after
local areas = navmesh.GetAllNavAreas()
local pairsList, seed = {}, 12345

local function rnd(n)
	seed = (seed * 1103515245 + 12345) % 2147483648

	return seed % n + 1
end

for i = 1, 40 do
	local a, b = areas[rnd(#areas)], areas[rnd(#areas)]

	if a ~= b then
		pairsList[#pairsList + 1] = {a:GetCenter(), b:GetCenter()}
	end
end

local p = player.GetAll()[1]
local savedPos = p and p:GetPos()

local function lengths()
	local bot = NavMeshNG.API.Spawn(pairsList[1][1], Angle(0, 0, 0), {brain = false})
	local res = {}

	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1])
		job:frames(3)
		bot.loco:ClearStuck()
		local path = Path("Follow")
		path:SetMinLookAheadDistance(300)
		path:SetGoalTolerance(20)
		local ok = path:Compute(bot, pr[2])
		res[i] = ok and math.Round(path:GetLength()) or -1
	end

	bot:Remove()

	return res
end

out.lengthsBefore = lengths()

-- the write
local t0 = SysTime()
local ok, err = pcall(navmesh.Save)
out.saveOk, out.saveError, out.saveSeconds = ok, err and tostring(err) or nil, math.Round(SysTime() - t0, 3)
job:frames(5)
out.fileExists = file.Exists(path, "GAME")
out.fileSize = file.Size(path, "GAME")

-- the read back: empty the mesh in memory, then ask the engine to load the file
navmesh.Reset()
job:frames(5)
out.areasAfterReset = navmesh.GetNavAreaCount()
local t1 = SysTime()
local lok, lerr = pcall(navmesh.Load)
out.loadOk, out.loadError, out.loadSeconds = lok, lerr and tostring(lerr) or nil, math.Round(SysTime() - t1, 3)
job:frames(10)
out.areasAfterLoad = navmesh.GetNavAreaCount()
out.linksAfterLoad = links()
out.isLoadedAfter = navmesh.IsLoaded()
out.lengthsAfter = lengths()

local same, diff, lost = 0, 0, 0

for i = 1, #pairsList do
	local a, b = out.lengthsBefore[i], out.lengthsAfter[i]

	if a == b or (a > 0 and b > 0 and math.abs(a - b) <= math.max(2, a * 0.01)) then
		same = same + 1
	elseif a > 0 and b <= 0 then
		lost = lost + 1
	else
		diff = diff + 1
	end
end

out.pathsSame, out.pathsDifferent, out.pathsLost, out.pairs = same, diff, lost, #pairsList
out.lengthsBefore, out.lengthsAfter = nil, nil

if p then
	p:SetPos(savedPos)
end

return out
