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
local USE, TOUCH, STAYS = 256, 1024, 32 -- spawn flags of a func_door: opens at use, at a touch; does not shut by itself
local HAND = {func_door = true, func_door_rotating = true}
local CLIMBER, STEP, BODY = 8, 18, 13 -- u: half of the line of a ladder, as thick as an arm; where it begins over the floor; half a body

GT.S = GT.S or {} -- places = {{thing, inside, on = {[id] = note of an area}, through = {ladders, links = {{high, low}, ...}, falls}, closed}, ...}, ids = {[MapCreationID] = true}, red = {[id] = note}, cuts, made
GT.State = NavMeshNG.Live.State(ID)

local State = GT.State
local Note, Notes, Find = NavMeshNG.Live.Note, NavMeshNG.Live.Notes, NavMeshNG.Live.Find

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

-- is it a floor while it is shut: a trapdoor, a floor that slides away. A lift goes up and down with who stands on it: it is none
function GT.Carries(solids, from, to)
	if math.abs(from.z - to.z) > STEP then return false end

	for _, s in ipairs(solids) do
		local w = s.z1 - s.z0
		if w < math.min(s.x1 - s.x0, s.y1 - s.y0) and math.min(s.x1 - s.x0, s.y1 - s.y0) >= 2 * BODY then return true end
	end

	return false
end

-- the cells that only the top of a trapdoor carries, those over the gap round it too, are of a kind of their own: the floor beside it does not turn red with it. bare = the world without the moving pieces
function GT.Mark(G, bare, list, yield)
	local NG, n, wide = NavMeshNG.Require("NavGen"), 0, NavMeshNG.Require("NavWalkway").LIP
	G.noMerge = G.noMerge or {}

	for c = 1, G.count do
		if yield and c % NG.YIELD_EVERY == 0 then yield(c, G.count) end

		local x, y = NG.CellXY(G, c)
		local z = G.zv[c]

		for _, t in ipairs(list) do
			for _, s in ipairs(t.solids) do
				if x > s.x0 - wide and x < s.x1 + wide and y > s.y0 - wide and y < s.y1 + wide and math.abs(z - s.z1) <= STEP then
					local under = bare.floor(x, y, z)

					if not under or z - under > STEP then
						n, G.hurt = n + 1, G.hurt or {}
						G.hurt[c], G.noMerge[c] = (G.hurt[c] and G.hurt[c] .. "+" or "") .. "over" .. t.id, true
						break
					end
				end
			end
		end
	end

	return n
end

-- The cells where the body would touch a shut door are of a kind of their own too, each door its own: an area that it only crossed stayed green (ep2_outland_05, a gate over an area of 84 u). Returns how many
function GT.MarkPlaces(G, gates, yield)
	local NG, NK, n = NavMeshNG.Require("NavGen"), NavMeshNG.NavBreak, 0
	local near = NK.Near(gates)
	G.noMerge = G.noMerge or {}

	for c = 1, G.count do
		if yield and c % NG.YIELD_EVERY == 0 then yield(c, G.count) end

		local x, y = NG.CellXY(G, c)
		local list = near(x, y)
		local kinds = list and NK.InPlace(list, x, y, G.zv[c], G.cr and G.cr[c] and 36.5 or 72, "gate") or {}

		if #kinds > 0 then
			table.sort(kinds)
			n, G.hurt = n + 1, G.hurt or {}
			G.hurt[c], G.noMerge[c] = (G.hurt[c] and G.hurt[c] .. "+" or "") .. table.concat(kinds, "+"), true
		end
	end

	return n
end

-- those one walks on, for the generator
function GT.Floors()
	local list = {}
	for _, t in ipairs(State.Gates()) do if t.floor then list[#list + 1] = t end end

	return list
end

-- those of the map: {id, solids = their shape when shut}. One that another thing carries (the door of a lift) is not followed
function State.Gates()
	if NavMeshNG.Cvar("navmeshng_navgate") ~= 1 then return {} end

	local NO, found, models, list = NavMeshNG.Require("NavObstacle"), {}, {}, {}

	for _, class in ipairs(NO.BRUSH_DOORS) do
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
		local pos, ang, open = NO.DoorPlaces(e)
		pos, ang = pos or e:GetPos(), ang or e:GetAngles()
		local solids = NavMeshNG.NavBreak.Solids(e, brushes, pos, ang)
		list[i] = {id = e:MapCreationID(), solids = solids, pos = pos, ang = ang, floor = GT.Carries(solids, pos, open or pos)}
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
	local shut = NavMeshNG.Require("NavObstacle").IsAt(e, t.pos, t.ang)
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

-- does the straight way from one floor point to another go through it
local function crosses(s, p, q)
	local n = math.ceil(p:Distance(q) / CLIMBER)

	for k = 0, n do
		local c = LerpVector(k / n, p, q)
		if NavMeshNG.NavBreak.Touches(s, c.x, c.y, c.z + STEP - CLIMBER, c.z + STEP + CLIMBER, CLIMBER) then return true end
	end

	return false
end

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
		local z, under = high:GetZ(Vector(x, y, 0)), low:GetZ(Vector(x, y, 0))

		-- one falls straight down, or walks on to the middle of the low one: stairs that reach as high as its top (gm_homeofphobia)
		if not NavMeshNG.NavBreak.Touches(s, x, y, under + STEP, z + STEP, CLIMBER) and not (under >= z - STEP and crosses(s, Vector(x, y, z), low:GetCenter())) then return false end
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

-- The ways down that a trapdoor leaves when it opens: from each area beside its top to the one below, as far as the generator lets one fall. The mesh has none, because its top was a floor -> {{high, low, side}, ...}
local FALL = 200

local function waysOf(on)
	local list = {}

	for _, a in pairs(on) do
		local box = {a:GetCorner(0), a:GetCorner(2)}

		for side = 0, 3 do
			for _, b in ipairs(a:GetAdjacentAreasAtSide(side)) do
				if not on[b:GetID()] and math.abs(b:GetCenter().z - a:GetCenter().z) <= STEP * 2 then
					local c, d = b:GetCorner(0), b:GetCorner(2)
					local alongX = side == 0 or side == 2
					local mid = alongX and (math.max(box[1].x, c.x) + math.min(box[2].x, d.x)) / 2 or (math.max(box[1].y, c.y) + math.min(box[2].y, d.y)) / 2

					-- half a body past the edge
					local across = ({[0] = box[1].y + BODY, box[2].x - BODY, box[2].y - BODY, box[1].x + BODY})[side]
					local p = Vector(alongX and mid or across, alongX and across or mid, 0)
					local z = a:GetZ(p)
					local low

					for _, u in ipairs(navmesh.FindInBox(Vector(p.x - 1, p.y - 1, z - FALL), Vector(p.x + 1, p.y + 1, z - STEP))) do
						local h = u:GetZ(p)
						if h < z - STEP and h >= z - FALL and u:IsOverlapping(p, 0) and (not low or h > low:GetZ(p)) then low = u end
					end

					if low and State.Falls(p, z, low:GetZ(p)) then list[#list + 1] = {b, low, (side + 2) % 4} end
				end
			end
		end
	end

	return list
end

-- does nothing stand between the two floors but what opens
function State.Falls(p, high, low)
	local _, line = NavMeshNG.Require("NavGen").WallFilters(NavMeshNG.Cvar("navmeshng_navgen_entities"))

	return not util.TraceLine({start = Vector(p.x, p.y, high + 2), endpos = Vector(p.x, p.y, low + 2), mask = MASK_NPCSOLID, filter = line}).Hit
end

-- All that goes through the place of a hatch, by one rule (owner, 2026-12-30): nothing while it is shut and nobody can open it, all of it otherwise. -> {ladders, links (of the mesh), falls (that only its opening makes)}
local function throughOf(t, on)
	local links, falls = linksOf(t), waysOf(on)

	for _, list in ipairs({links, falls}) do
		for i, l in ipairs(list) do list[i] = {Note(l[1]), Note(l[2]), l[3]} end
	end

	return {ladders = laddersOf(t), links = links, falls = falls}
end

-- the links as they are without the cuts that lie over ours (NW.Whole)
local function bare(fn) return NavMeshNG.NavWater.Bare(NavMeshNG.NavBreak.Whole, fn) end

-- puts back the links that are cut, and takes ours away, then cuts those of the hatches that are shut now (whole: none)
local function cut(whole)
	local S, NW = GT.S, NavMeshNG.NavWater
	local list, ways = {}, {}

	for _, p in ipairs(not whole and S.places or {}) do
		table.Add(p.closed and list or ways, p.closed and p.through.links or p.through.falls)
	end

	if #list + #ways + #(S.cuts or {}) + #(S.made or {}) == 0 then return end

	bare(function()
		for _, l in ipairs(S.made or {}) do
			local a, b = Find(l[1]), Find(l[2])
			if a and b then a:Disconnect(b) end
		end

		NW.Rejoin(S.cuts or {})
		S.cuts, S.made = {}, {}

		for _, l in ipairs(list) do
			local a, b = Find(l[1]), Find(l[2])

			if a and b then
				NW.Cut(a, b, S.cuts)
				NW.Cut(b, a, S.cuts)
			end
		end

		for _, l in ipairs(ways) do
			local a, b = Find(l[1]), Find(l[2])

			if a and b and not a:IsConnected(b) then
				NavMeshNG.Require("NavGen").Reconnect(a, b, l[3])
				S.made[#S.made + 1] = l
			end
		end
	end)
end

function GT.Ladders()
	local list, seen = {}, {}

	for _, p in ipairs(GT.S.places or {}) do
		for _, lad in ipairs(p.closed and p.through.ladders or {}) do
			if lad:IsValid() and not seen[lad:GetID()] then seen[lad:GetID()], list[#list + 1] = true, lad end
		end
	end

	return list
end

-- those that have just closed or opened: the falls and the links here, the ladders with those the map turns off (sv_navladderoff.lua)
local function turn(list, told)
	local ladders, links = false, false

	for _, p in ipairs(list) do
		ladders = ladders or #p.through.ladders > 0

		for _, kind in ipairs({"links", "falls"}) do
			for _, l in ipairs(p.through[kind]) do
				links = true
				told[#told + 1] = Find(l[1])
				told[#told + 1] = Find(l[2])
			end
		end
	end

	if links then cut() end
	if #told > 0 then State.Changed(told) end
	if ladders then NavMeshNG.NavLadderOff.Refresh() end
end

-- red = notes of those that are to be red now; answers what changed
local function paint(red)
	local S, NB, told = GT.S, NavMeshNG.NavBlocked, {}
	local was = S.red or {}
	S.red = {}

	for id, n in pairs(was) do
		if red[id] and Find(n) then
			S.red[id] = n
		else
			NB.Drop(n, NB.NAV_BLOCKER, ID)
			told[#told + 1] = Find(n)
		end
	end

	for id, n in pairs(red) do
		local a = not S.red[id] and Find(n)
		S.red[id] = S.red[id] or a and NB.Hold(a, NB.NAV_BLOCKER, ID)
		if a and S.red[id] then told[#told + 1] = a end
	end

	return told
end

function GT.Look()
	if State.Busy() then return State.Later(1, GT.Look) end

	local S = GT.S
	if not S.places then return end

	local red, again, turned = {}, CurTime() < (S.till or 0), {}

	for _, p in ipairs(S.places) do
		local shut, soon = State.Look(p.thing)
		local closed = shut and not State.Free(p.thing)
		again = again or soon
		if closed ~= p.closed then turned[#turned + 1], p.closed = p, closed end

		-- its top, when it is not there
		if not shut then
			for id, n in pairs(p.on) do red[id] = n end
		end

		if closed then
			for id, n in pairs(p.inside) do red[id] = n end
		end
	end

	NavMeshNG.NavBlocked.GiveBack()
	turn(turned, paint(red))
	if again then State.Later(0.2, GT.Look) end
end

function GT.Whole(fn, ...)
	local S = GT.S
	local red = S.red or {}
	if next(red) == nil and #(S.cuts or {}) + #(S.made or {}) == 0 then return fn(...) end

	local function off()
		paint({})
		cut(true)
	end

	local function on()
		paint(red)
		cut()
	end

	return NavMeshNG.Live.Aside(off, on, fn, ...)
end

function GT.Listen(on)
	-- before the door has obeyed, or is gone (the remover of the tool gun): looked at in the next tick, once for all of this one
	local function told(ent)
		if not NavMeshNG.Live.IsOne(GT.S.ids, ent) then return end

		GT.S.till = CurTime() + 1 -- it begins to move a little after
		State.Later(0, GT.Look)
	end

	NavMeshNG.Live.Listen(ID, on, told)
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
		GT.S = {places = {}, ids = {}, till = CurTime() + 1} -- one that has just been told to open is still in its place

		bare(function()
			for i, t in ipairs(gates) do
				local inside, on = NavMeshNG.NavBreak.Place(t)
				GT.S.places[i], GT.S.ids[t.id] = {thing = t, inside = Notes(inside), on = Notes(on), through = throughOf(t, on)}, true
			end
		end)

		GT.Look()
	elseif had then
		NavMeshNG.NavLadderOff.Refresh()
	end
end

NavMeshNG.Live.Follow(ID, {
	start = function() GT.Start() end,
	started = function() GT.Pause() end,
	cvar = "navmeshng_navgate",
	state = State,
	held = function()
		local list = NavMeshNG.Live.Found(GT.S.red or {})

		for _, p in ipairs(GT.S.places or {}) do
			for _, l in ipairs(p.closed and p.through.links or {}) do table.Add(list, {Find(l[1]), Find(l[2])}) end
		end

		return list
	end
})

return GT
