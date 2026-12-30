-- THE WATER THAT MOVES (owner, 2026-12-29). The generator makes the mesh as if it were not there (NG.TraceWorld, W.deep), ladders whole. While it stands over an area (more than
-- navmeshng_navgen_water_depth u over the floor, or up to the ceiling), no bot may walk in and drown, and one it caught must get out:
--   * the links from a dry area into a deep one are cut, and so is the way down a ladder; those that lead out stay;
--   * inside, only the links that bring nearer to the way out stay (NW.Plan): whatever the path, it ends on dry ground;
--   * the deep areas get NAV_MESH_AVOID, for the bots that read it.
-- The areas in a damage zone that kills (NavHurt, S.deadly) are closed here in the same way, with those of the water: one plan, so that the way out of one is not the way into the other.
-- Not the engine's "blocked" mark: a path never leaves a blocked area well (d1_canals_03: 23 bots of 25 found no way out). Lua cannot move the water of the map itself, only these entities.
-- Looked at when a mesh is ready, after a map cleanup, and once a second from the input that moves the water (the game tells it) until it stands still. IN MEMORY ONLY: a save, by anybody, sees the whole mesh (NW.Whole; navmesh.Save goes through it, sv_navdetour.lua).
--   NW.Plan(list) -> {{i, j}, ...}     pure: the links to cut. list[i] = {deep, x, y, z, to = {j, ...}, up = {j, ...} (by a ladder)}
--   NW.Pass() -> n                     looks at the areas of the water, puts the mesh in its state; n = deep areas
--   NW.Lift()                          gives everything back
--   NW.Reach() -> {box, ...}           all the water can fill, from its lowest to its highest place; a box = {x0, y0, z0, x1, y1, z1} (as NH.Touches takes it); empty with navmeshng_navwater 0
--   NW.Whole(fn, ...) -> fn's answer   runs fn with the whole mesh, what one can break and the ladders that are off too (sv_navbreak.lua, sv_navladderoff.lua)
--   NW.Cut(a, b, list) / NW.Rejoin(list)    takes a link away and notes it; gives those of a list back
--   NW.Watch() / Start() / Pause()     the look of every second; from the beginning; until the next mesh
--   NW.Listen(on)                      the hooks that start it: they exist on a map that has such water only
-- Test seams: NW.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navwater", "1", "1 = water that moves (func_water_analog: a level that rises) is not in the generated navmesh, and while it covers an area no path leads into it, only out of it. 0 = it counts as the water of the map at the time of the generation, and nothing follows it")

local NW = NavMeshNG.NavWater or {}
NavMeshNG.NavWater = NW

local ID = "navmeshng_navwater"
local AVOID = NAV_MESH_AVOID
local CLASSES = {func_water_analog = true, func_water = true}

NW.LADDER = 100000 -- u: what a ladder costs as a way out: taken only where one cannot walk out (a nextbot does not climb by itself)
NW.S = NW.S or {cuts = {}, marks = {}, ladders = {}, deep = {}}
NW.State = {}

local State = NW.State

function State.Busy()
	local NP, NB = NavMeshNG.NavPrep, NavMeshNG.NavBoot

	return NP and NP.Busy() or NB and NB.Working() or false
end

function State.Areas() return navmesh.GetAllNavAreas() end

function State.Changed(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

-- the entities of water that moves
function NW.Entities()
	local list = {}

	for class in pairs(CLASSES) do table.Add(list, ents.FindByClass(class)) end

	return list
end

-- where each one is; key changes when it moves
function State.Waters()
	local list = {}

	for i, e in ipairs(NW.Entities()) do
		local lo, hi = e:WorldSpaceAABB()
		list[i] = {x0 = lo.x, y0 = lo.y, x1 = hi.x, y1 = hi.y, key = e:EntIndex() .. " " .. tostring(e:GetPos()) .. " " .. tostring(e:GetAngles())}
	end

	return list
end

function NW.Reach()
	local list = {}

	for i, e in ipairs(NavMeshNG.Cvar("navmeshng_navwater") == 1 and NW.Entities() or {}) do
		local lo, hi = e:WorldSpaceAABB()
		local z, down, rise = e:GetPos().z, 0, 0

		for _, name in ipairs({"m_vecPosition1", "m_vecPosition2"}) do -- the two ends of its travel
			local p = e:GetInternalVariable(name)
			if isvector(p) then down, rise = math.min(down, p.z - z), math.max(rise, p.z - z) end
		end

		list[i] = {x0 = lo.x, y0 = lo.y, z0 = lo.z + down, x1 = hi.x, y1 = hi.y, z1 = hi.z + rise}
	end

	return list
end

-- does some of it move without an input: a func_water is a door and may go back by itself, a carried one goes with what carries it
function State.Free()
	for _, e in ipairs(NW.Entities()) do
		if e:GetClass() == "func_water" or IsValid(e:GetParent()) then return true end
	end

	return false
end

local up = {mask = MASK_NPCSOLID_BRUSHONLY}

-- is most of the area under deep water: its centre and its corners
function State.Deep(area)
	local depth = math.Clamp(NavMeshNG.Cvar("navmeshng_navgen_water_depth"), 16, 200)
	local centre, n = area:GetCenter(), 0

	for k = 0, 4 do
		local p = k == 4 and centre or LerpVector(0.1, area:GetCorner(k), centre)
		-- under a low ceiling, the water that reaches it
		up.start, up.endpos = p + Vector(0, 0, 8), p + Vector(0, 0, depth)
		local t = util.TraceLine(up)

		if bit.band(util.PointContents(t.Hit and t.HitPos - Vector(0, 0, 2) or up.endpos), MASK_WATER) ~= 0 then n = n + 1 end
	end

	return n >= 3
end

function NW.Plan(list)
	local from, dist, queue, cut = {}, {}, {}, {}

	local function way(i, j, cost)
		from[j] = from[j] or {}
		table.insert(from[j], {i, cost})
	end

	for i, a in ipairs(list) do
		if a.deep then
			for _, j in ipairs(a.to) do
				local b = list[j]
				way(i, j, math.max(1, math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)))
			end

			for _, j in ipairs(a.up) do way(i, j, NW.LADDER) end
		else
			dist[i] = 0
			queue[#queue + 1] = i
		end
	end

	-- the length of the shortest way out of each deep area, from the dry ones backwards
	local at = 1

	while queue[at] do
		local j = queue[at]
		at = at + 1

		for _, w in ipairs(from[j] or {}) do
			local d = dist[j] + w[2]

			if d < (dist[w[1]] or math.huge) then
				dist[w[1]] = d
				queue[#queue + 1] = w[1]
			end
		end
	end

	for i, a in ipairs(list) do
		for _, j in ipairs(a.to) do
			if list[j].deep and (not a.deep or dist[i] and (dist[j] or math.huge) >= dist[i]) then cut[#cut + 1] = {i, j} end
		end
	end

	return cut
end

-- an area by its number, and by its place: after another mesh the number is another area's
local function note(a)
	local c = a:GetCenter()

	return {id = a:GetID(), x = c.x, y = c.y, z = c.z}
end

local function find(n)
	local a = navmesh.GetNavAreaByID(n.id)

	if not IsValid(a) then return nil end

	local c = a:GetCenter()

	return math.abs(c.x - n.x) + math.abs(c.y - n.y) + math.abs(c.z - n.z) < 1 and a or nil
end

-- gives back the links of such a list (NW.Cut)
function NW.Rejoin(cuts)
	for i = #cuts, 1, -1 do
		local a, b = find(cuts[i].from), find(cuts[i].to)

		if a and b and not a:IsConnected(b) then NavMeshNG.Require("NavGen").Reconnect(a, b, cuts[i].side) end
	end
end

function NW.Lift()
	local S = NW.S
	NavMeshNG.NavBlocked.GiveBack()

	NW.Rejoin(S.cuts)

	for _, l in ipairs(S.ladders) do
		local a = find(l.from)

		if a and l.ladder:IsValid() then a:ConnectTo(l.ladder) end
	end

	for _, m in ipairs(S.marks) do
		local a = find(m)
		if a then NavMeshNG.NavBlocked.SetMarks(a, bit.band(a:GetAttributes(), bit.bnot(AVOID))) end
	end

	S.cuts, S.ladders, S.marks, S.deep = {}, {}, {}, {}
end

-- takes the link from a to b away, and notes it in the list
function NW.Cut(a, b, cuts)
	for side = 0, 3 do
		for _, other in ipairs(a:GetAdjacentAreasAtSide(side)) do
			if other == b then cuts[#cuts + 1] = {from = note(a), to = note(b), side = side} end
		end
	end

	for _ = 1, 4 do -- the engine takes one side away at a time
		if a:IsConnected(b) then a:Disconnect(b) end
	end
end

local ENDS = {"GetBottomArea", "GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea"}

-- the ladders that an end does not hold, because one only goes down them, or up -> {[id of that end] = {{the area they are taken from, ladder}, ...}}; read once for a mesh
local function oneWay()
	local S = NW.S

	if not S.oneWay then
		S.oneWay = {}

		for _, a in ipairs(State.Areas()) do
			for _, l in ipairs(a:GetLadders()) do
				for _, get in ipairs(ENDS) do
					local e = l[get](l)

					if IsValid(e) and e ~= a and not table.HasValue(e:GetLadders(), l) then
						local id = e:GetID()
						S.oneWay[id] = S.oneWay[id] or {}
						table.insert(S.oneWay[id], {a, l})
					end
				end
			end
		end
	end

	return S.oneWay
end

-- the deep areas and the dry ones beside them as NW.Plan reads them; areas[i] = the engine's; ladders = {{dry area, ladder}, ...}: the ways down into the water
local function read(deep)
	local list, areas, index, ladders, taken = {}, {}, {}, {}, oneWay()

	local function node(a)
		local id = a:GetID()

		if not index[id] then
			local c = a:GetCenter()
			areas[#areas + 1] = a
			index[id] = #areas
			list[#areas] = {deep = deep[id] ~= nil, x = c.x, y = c.y, z = c.z, to = {}, up = {}}
		end

		return index[id]
	end

	for _, a in pairs(deep) do
		local i = node(a)
		local beside = a:GetIncomingConnections()

		for _, b in ipairs(a:GetAdjacentAreas()) do
			table.insert(list[i].to, node(b))
			if b:IsConnected(a) then beside[#beside + 1] = b end
		end

		local seen = {}

		for _, b in ipairs(beside) do
			local j = node(b)

			if not list[j].deep and not seen[j] then
				seen[j] = true
				table.insert(list[j].to, i)
			end
		end

		for _, l in ipairs(a:GetLadders()) do
			for _, get in ipairs(ENDS) do
				local e = l[get](l)

				if IsValid(e) and e ~= a then
					table.insert(list[i].up, node(e))
					if not deep[e:GetID()] then ladders[#ladders + 1] = {e, l} end
				end
			end
		end

		for _, w in ipairs(taken[a:GetID()] or {}) do
			if IsValid(w[1]) and w[2]:IsValid() and not deep[w[1]:GetID()] then ladders[#ladders + 1] = w end
		end
	end

	return list, areas, ladders
end

-- the areas the water can cover where it is now, on the map seen from above
local function near(waters)
	local S, key = NW.S, {}

	for i, w in ipairs(waters) do key[i] = string.format("%d %d %d %d", w.x0, w.y0, w.x1, w.y1) end

	key = table.concat(key, " ")

	if S.nearKey ~= key then
		S.near, S.nearKey = {}, key

		for _, a in ipairs(#waters > 0 and State.Areas() or {}) do
			local nw, se = a:GetCorner(0), a:GetCorner(2)

			for _, w in ipairs(waters) do
				if nw.x < w.x1 and se.x > w.x0 and nw.y < w.y1 and se.y > w.y0 then
					S.near[#S.near + 1] = a

					break
				end
			end
		end
	end

	return S.near
end

function NW.Pass()
	local deep, n, same = {}, 0, true

	local function close(a)
		local id = a:GetID()

		if not deep[id] then
			deep[id], n = a, n + 1
			same = same and NW.S.deep[id] ~= nil and a:HasAttributes(AVOID) -- the mark of a damage zone that went off was the area's only one
		end
	end

	for _, a in ipairs(near(NavMeshNG.Cvar("navmeshng_navwater") ~= 0 and State.Waters() or {})) do
		if IsValid(a) and State.Deep(a) then close(a) end
	end

	for _, a in pairs(NavMeshNG.NavHurt.S.deadly) do
		if IsValid(a) then close(a) end
	end

	if same and n == table.Count(NW.S.deep) then return n end

	local touched = {}

	-- both ends of what is cut, before and after: who draws the mesh is told
	local function touch()
		for _, c in ipairs(NW.S.cuts) do table.Add(touched, {find(c.from), find(c.to)}) end
		for _, l in ipairs(NW.S.ladders) do table.insert(touched, find(l.from)) end
		for _, a in pairs(NW.S.deep) do if IsValid(a) then table.insert(touched, a) end end
	end

	touch()
	NW.Lift()
	local list, areas, ladders = read(deep)

	for _, c in ipairs(NW.Plan(list)) do NW.Cut(areas[c[1]], areas[c[2]], NW.S.cuts) end

	for _, l in ipairs(ladders) do
		for _, has in ipairs(l[1]:GetLadders()) do
			if has == l[2] then
				l[1]:Disconnect(l[2])
				table.insert(NW.S.ladders, {from = note(l[1]), ladder = l[2]})

				break
			end
		end
	end

	for _, a in pairs(deep) do
		if not a:HasAttributes(AVOID) then
			NavMeshNG.NavBlocked.SetMarks(a, bit.bor(a:GetAttributes(), AVOID))
			table.insert(NW.S.marks, note(a))
		end
	end

	NW.S.deep = deep
	touch()
	State.Changed(touched)

	return n
end

function NW.Whole(fn, ...)
	local gates, breaks, ladders = NavMeshNG.NavGate.Whole, NavMeshNG.NavBreak.Whole, NavMeshNG.NavLadderOff.Whole

	if next(NW.S.deep) == nil then return gates(breaks, ladders, fn, ...) end

	NW.Lift()
	local r = {pcall(gates, breaks, ladders, fn, ...)}
	NW.Pass()

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

function NW.Watch()
	if State.Busy() then return end

	local S, key = NW.S, {}

	for i, w in ipairs(State.Waters()) do key[i] = w.key end

	key = table.concat(key, " | ")

	if key ~= S.key then
		S.key, S.moved = key, true
		NW.Pass()
	elseif S.moved then
		-- it has stopped. Looked at once more: in the frame of a map cleanup the engine still answers with the water of before
		S.moved = false
		NW.Pass()
	elseif not State.Free() then
		timer.Remove(ID)
	end
end

local function follow()
	NW.S.moved = true -- one look more than it takes to see the first unit of the way
	if not timer.Exists(ID) then NavMeshNG.Fault.SafeTimer(ID, 1, 0, NW.Watch) end
end

local function told(e)
	if CLASSES[e:GetClass()] then follow() end
end

function NW.Listen(on)
	NW.S.listening = on

	for _, name in ipairs({"AcceptInput", "EntityRemoved"}) do
		if on then hook.Add(name, ID, told) else hook.Remove(name, ID) end
	end
end

function NW.Pause()
	NW.Lift()
	NW.S.key, NW.S.nearKey, NW.S.oneWay = nil, nil, nil
end

function NW.Start()
	NW.Pause()
	timer.Remove(ID)
	NW.Listen(NavMeshNG.Cvar("navmeshng_navwater") ~= 0 and #State.Waters() > 0)

	if not NW.S.listening then
		if next(NavMeshNG.NavHurt.S.deadly) ~= nil then NW.Pass() end

		return
	end

	NW.Watch()
	follow()
end

hook.Add("NavMeshNG_MeshReady", ID, function() NW.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function()
	NW.Pause()
	if NW.S.listening then follow() end -- one that ends without a new mesh
end)
hook.Add("PostCleanupMap", ID, function() NW.Start() end)

-- one that a script makes
hook.Add("OnEntityCreated", ID, function(e)
	if CLASSES[e:GetClass()] and NavMeshNG.ReadyInfo() then NavMeshNG.Fault.SafeTimer(ID .. "_new", 0, 1, NW.Start) end
end)

cvars.AddChangeCallback("navmeshng_navwater", function() if NavMeshNG.ReadyInfo() then NW.Start() end end, ID)

return NW
