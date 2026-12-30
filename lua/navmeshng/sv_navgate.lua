-- THE DOORS NOBODY CAN OPEN BY HAND (owner, 2026-12-30): a garage door that a button alone opens, a hatch that is locked. The rule stays that what can open is no wall: the mesh goes through. But while such a door is shut
-- the floor in its place is red (blocked), as the game does it by itself for a locked prop_door_rotating and for no other door. A hatch is a door that lies: the floors above and below it stay as they are, the way from one
-- to the other is closed: a ladder that goes up through it leads nowhere (rp_downtown_v2), the links down its hole are cut. A flap that lies at the height of the belt is in the way of who walks: red. It opens, or
-- somebody unlocks it: all is a way again, in the same moment. A door that opens at use or at a touch, or that a trigger opens for whoever comes near, is never red.
-- Looked at when a mesh is ready, after a map cleanup, at each input one of them gets, when one is taken away, and while one moves or will shut by itself. IN MEMORY ONLY: a save, by anybody, sees no red of ours (GT.Whole).
--   GT.CanOpen(ent) -> bool            can who stands before it open it now
--   GT.Look()                          puts the areas and the ladders in the state of the doors
--   GT.Ladders() -> {ladder, ...}      those that a shut one closes, for NavLadderOff
--   GT.Start() / Pause() / Listen(on) / Whole(fn, ...)    as for what one can break
-- Test seams: GT.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navgate", "1", "1 = while a door that nobody can open by hand (locked, or opened by a button alone: a garage, a hatch) is shut, the floor in its place is red and a ladder under it leads nowhere; it opens or is unlocked, all is a way again. 0 = the mesh is open there whatever the door does")

local GT = NavMeshNG.NavGate or {}
NavMeshNG.NavGate = GT

local ID = "navmeshng_navgate"
local USE, TOUCH, STARTS_OPEN, STAYS = 256, 1024, 1, 32 -- spawn flags of a func_door: opens at use, at a touch; its two places are swapped; does not shut by itself
local HAND = {func_door = true, func_door_rotating = true}
local CLASSES = {"func_door", "func_door_rotating", "func_movelinear", "momentary_door"}
local CLIMBER, STEP, BODY = 8, 18, 13 -- u: half of the line of a ladder, as thick as an arm; where it begins over the floor; half a body

GT.S = GT.S or {} -- places = {{thing, inside = {[id] = area}, ladders = {...}, links = {{high, low}, ...}, closed}, ...}, ids = {[MapCreationID] = true}, red = {[id] = area}, cuts
GT.State = {}

local State = GT.State

function State.Busy() return NavMeshNG.NavWater.State.Busy() end
function State.Later(delay, fn) NavMeshNG.Fault.SafeTimer(ID .. "_later", delay, 1, fn) end -- one at a time: the last one asked

function State.Changed(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

local byTouch -- of the loaded map, read once

function State.ByTouch(name)
	byTouch = byTouch or NavMeshNG.Require("NavBsp").MapByTouch() or function() return true end -- a map that cannot be read: nothing is red

	return byTouch(name)
end

function GT.CanOpen(ent)
	if ent:GetInternalVariable("m_bLocked") == true then return false end
	if HAND[ent:GetClass()] and (ent:HasSpawnFlags(USE) or ent:HasSpawnFlags(TOUCH)) then return true end

	return State.ByTouch(ent:GetName())
end

-- where it is shut
local function shutAt(ent)
	local swapped = ent:HasSpawnFlags(STARTS_OPEN) and HAND[ent:GetClass()]

	if ent:GetClass() == "func_door_rotating" then
		local a = ent:GetInternalVariable(swapped and "m_vecAngle2" or "m_vecAngle1")

		return ent:GetPos(), a and Angle(a[1], a[2], a[3]) or ent:GetAngles()
	end

	local p = ent:GetInternalVariable(swapped and "m_vecPosition2" or "m_vecPosition1")

	return isvector(p) and p or ent:GetPos(), ent:GetAngles()
end

-- those of the map: {id, solids = their shape when shut}. One that another thing carries (the door of a lift) is not followed
function State.Gates()
	if NavMeshNG.Cvar("navmeshng_navgate") ~= 1 then return {} end

	local found, models, list = {}, {}, {}

	for _, class in ipairs(CLASSES) do
		for _, e in ipairs(ents.FindByClass(class)) do
			if e:CreatedByMap() and e:IsSolid() and not IsValid(e:GetParent()) then
				found[#found + 1] = e
				local m = tonumber((string.match(e:GetModel() or "", "^%*(%d+)$")))
				if m then models[m] = true end
			end
		end
	end

	local brushes = next(models) and NavMeshNG.NavBreak.State.Brushes(models) or {}

	for i, e in ipairs(found) do
		local pos, ang = shutAt(e)
		list[i] = {id = e:MapCreationID(), solids = NavMeshNG.NavBreak.Solids(e, brushes, pos, ang), pos = pos, ang = ang}
	end

	return list
end

local function entOf(t)
	if not IsValid(t.ent) or t.ent:IsMarkedForDeletion() then t.ent = ents.GetMapCreatedEntity(t.id) end

	return IsValid(t.ent) and not t.ent:IsMarkedForDeletion() and t.ent or nil
end

-- is it shut; is it to be looked at again soon: it moves, or it is open and shuts by itself
function State.Look(t)
	local e = entOf(t)
	if not e or not e:IsSolid() then return false, false end

	local pos, ang = e:GetPos(), e:GetAngles()
	local a = math.max(math.abs(math.AngleDifference(ang.p, t.ang.p)), math.abs(math.AngleDifference(ang.y, t.ang.y)), math.abs(math.AngleDifference(ang.r, t.ang.r)))
	local shut = pos:DistToSqr(t.pos) < 4 and a < 2
	local moves = t.lastPos ~= nil and (t.lastPos ~= pos or t.lastAng ~= ang)
	t.lastPos, t.lastAng = pos, ang

	return shut, moves or not shut and HAND[e:GetClass()] == true and not e:HasSpawnFlags(STAYS) and e:GetInternalVariable("m_flWait") ~= -1
end

function State.Free(t)
	local e = entOf(t)

	return not e or GT.CanOpen(e)
end

-- the nav ladders that go through its place
local function laddersOf(t)
	local NK, list, seen = NavMeshNG.NavBreak, {}, {}

	for _, s in ipairs(t.solids) do
		for _, a in ipairs(navmesh.FindInBox(Vector(s.x0 - 128, s.y0 - 128, s.z0 - 1024), Vector(s.x1 + 128, s.y1 + 128, s.z1 + 128))) do
			for _, lad in ipairs(a:GetLadders()) do
				local id = lad:GetID()
				local top, bottom = lad:GetTop(), lad:GetBottom()

				for z = seen[id] and math.huge or bottom.z + STEP, top.z + CLIMBER, 2 * CLIMBER do
					local p = LerpVector(math.Clamp((z - bottom.z) / math.max(top.z - bottom.z, 1), 0, 1), bottom, top)

					if NK.Touches(s, p.x, p.y, z, z + 2 * CLIMBER, CLIMBER) then
						seen[id], list[#list + 1] = true, lad
						break
					end
				end
			end
		end
	end

	return list
end

-- A hatch is a door that lies: one walks over it and under it, it is the way from one floor to the other that it closes (owner, 2026-12-30). The links that go up or down through its place, the high end first
local STEPS = 4 -- parts of the edge of a link that are looked at: the way is shut when all of them are

local function shutsLink(s, high, low, side)
	local a, b = high:GetCorner(0), high:GetCorner(2)
	local c, d = low:GetCorner(0), low:GetCorner(2)
	local alongX = side == 0 or side == 2
	local from, to = math.max(alongX and a.x or a.y, alongX and c.x or c.y), math.min(alongX and b.x or b.y, alongX and d.x or d.y)

	-- half a body outside the edge
	local across = ({[0] = a.y - BODY, b.x + BODY, b.y + BODY, a.x - BODY})[side]

	for i = 0, STEPS do
		local along = from + (to - from) * (i + 0.5) / (STEPS + 1)
		local x, y = alongX and along or across, alongX and across or along
		if not NavMeshNG.NavBreak.Touches(s, x, y, low:GetZ(Vector(x, y, 0)) + STEP, high:GetZ(Vector(x, y, 0)) + STEP, CLIMBER) then return false end
	end

	return true
end

local function linksOf(t)
	local list, seen = {}, {}

	for _, s in ipairs(t.solids) do
		local w = s.z1 - s.z0

		for _, a in ipairs(w < s.x1 - s.x0 and w < s.y1 - s.y0 and navmesh.FindInBox(Vector(s.x0 - 64, s.y0 - 64, s.z0 - 1024), Vector(s.x1 + 64, s.y1 + 64, s.z1 + 128)) or {}) do
			for side = 0, 3 do
				for _, b in ipairs(a:GetAdjacentAreasAtSide(side)) do
					local down = a:GetCenter().z > b:GetCenter().z
					local high, low = down and a or b, down and b or a
					local key = high:GetID() .. " " .. low:GetID()

					if not seen[key] and high:GetCenter().z > s.z0 - STEP and low:GetCenter().z < s.z0 - STEP and shutsLink(s, high, low, down and side or (side + 2) % 4) then
						seen[key], list[#list + 1] = true, {high, low}
					end
				end
			end
		end
	end

	return list
end

-- puts back the links that are cut, then cuts those of the hatches that are shut now (whole: none); the cuts of the water lie over ours
local function cut(whole, told)
	local S, NW = GT.S, NavMeshNG.NavWater
	local list = {}

	for _, p in ipairs(not whole and S.places or {}) do
		if p.closed then table.Add(list, p.links) end
	end

	if #list == 0 and #(S.cuts or {}) == 0 then return end

	local wet = next(NW.S.deep) ~= nil
	if wet then NW.Lift() end
	NW.Rejoin(S.cuts or {})
	S.cuts = {}

	for _, l in ipairs(list) do
		if IsValid(l[1]) and IsValid(l[2]) then
			NW.Cut(l[1], l[2], S.cuts)
			NW.Cut(l[2], l[1], S.cuts)
		end
	end

	if wet then NW.Pass() end
end

function GT.Ladders()
	local list, seen = {}, {}

	for _, p in ipairs(GT.S.places or {}) do
		for _, lad in ipairs(p.closed and p.ladders or {}) do
			if lad:IsValid() and not seen[lad:GetID()] then seen[lad:GetID()], list[#list + 1] = true, lad end
		end
	end

	return list
end

-- red = those that are to be red now; answers what changed
local function paint(red)
	local S, NB, told = GT.S, NavMeshNG.NavBlocked, {}
	local was = S.red or {}
	S.red = {}

	for id, a in pairs(was) do
		if red[id] and IsValid(a) then
			S.red[id] = a
		elseif IsValid(a) then
			NB.Clear(a, ID)
			told[#told + 1] = a
		end
	end

	for id, a in pairs(red) do
		if not S.red[id] and IsValid(a) and NB.Redden(a, ID) then S.red[id], told[#told + 1] = a, a end
	end

	return told
end

function GT.Look()
	if State.Busy() then return State.Later(1, GT.Look) end

	local S = GT.S
	if not S.places then return end

	local red, again, ladders, links = {}, CurTime() < (S.till or 0), false, {}

	for _, p in ipairs(S.places) do
		local shut, soon = State.Look(p.thing)
		local closed = shut and not State.Free(p.thing)
		again = again or soon
		ladders = ladders or #p.ladders > 0 and closed ~= (p.closed or false)
		if closed ~= (p.closed or false) then table.Add(links, p.links) end
		p.closed = closed

		if closed then
			for id, a in pairs(p.inside) do red[id] = a end
		end
	end

	NavMeshNG.NavBlocked.GiveBack()
	local told = paint(red)

	if #links > 0 then
		cut()
		for _, l in ipairs(links) do table.Add(told, l) end
	end

	if #told > 0 then State.Changed(told) end
	if ladders then NavMeshNG.NavLadderOff.Refresh() end
	if again then State.Later(0.2, GT.Look) end
end

function GT.Whole(fn, ...)
	local S = GT.S
	local red = S.red or {}
	if next(red) == nil and #(S.cuts or {}) == 0 then return fn(...) end

	paint({})
	cut(true)
	local r = {pcall(fn, ...)}
	paint(red)
	cut()

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

function GT.Listen(on)
	-- before the door has obeyed, or is gone (the remover of the tool gun): looked at in the next tick, once for all of this one
	local function told(ent)
		if not IsValid(ent) or not GT.S.ids or not GT.S.ids[ent:MapCreationID()] then return end

		GT.S.till = CurTime() + 1 -- it begins to move a little after
		State.Later(0, GT.Look)
	end

	for _, name in ipairs({"AcceptInput", "EntityRemoved"}) do
		if on then hook.Add(name, ID, told) else hook.Remove(name, ID) end
	end
end

function GT.Pause()
	paint({})
	cut(true)
	GT.S = {}
	timer.Remove(ID .. "_later")
end

function GT.Start()
	local had = #GT.Ladders() > 0
	GT.Pause()

	local gates = State.Gates()
	GT.Listen(#gates > 0)

	if #gates > 0 then
		GT.S = {places = {}, ids = {}}

		for i, t in ipairs(gates) do
			GT.S.places[i], GT.S.ids[t.id] = {thing = t, inside = NavMeshNG.NavBreak.Place(t), ladders = laddersOf(t), links = linksOf(t)}, true
		end

		GT.Look()
	elseif had then
		NavMeshNG.NavLadderOff.Refresh()
	end
end

hook.Add("NavMeshNG_MeshReady", ID, function() GT.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function()
	local had = GT.S.places ~= nil
	GT.Pause()
	if had then State.Later(1, function() GT.Again() end) end -- one that ends without a new mesh
end)
hook.Add("PostCleanupMap", ID, function() if GT.S.places then State.Later(0.1, GT.Look) end end)

function GT.Again()
	if State.Busy() then return State.Later(1, GT.Again) end
	if not GT.S.places then GT.Start() end
end

cvars.AddChangeCallback("navmeshng_navgate", function() if NavMeshNG.ReadyInfo() then GT.Start() end end, ID)

return GT
