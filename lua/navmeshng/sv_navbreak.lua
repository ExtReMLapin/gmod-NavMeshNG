-- WHAT A PLAYER CAN BREAK (owner, 2026-12-30): boards over a passage, vent grates, a wall one breaks, a pane, a plank. The engine's generator knows none of them; ours took them for walls, and nothing followed
-- the day they broke. The rule is that of the doors: what can open is no wall. Here its state is followed, because a body cannot walk through it meanwhile:
--   * the generator goes through them (NG.WallFilters), their top is one more floor (NK.World), and what lies under them keeps its own: both layers are there from the start;
--   * the cells where the body would touch one, and those that only its top carries, make areas of their own (NK.Mark). A jump that would go through one is no link (NK.Through);
--   * while it stands, the areas in its place are closed: they are red (blocked: owner, 2026-12-30, as behind a locked door), no link goes in or out, and they have NAV_MESH_TRANSIENT (may be blocked: look before going in). Once it is gone, they open, and those on its top close.
-- Nothing is generated when it breaks. The game says when to look: its removal, damage, an input, a physgun, a gravity gun; no timer looks. After a map cleanup it stands again, and so do its links.
-- One that comes loose counts as gone, wherever it lies then: no floor on a thing that moves (owner, 2026-12-29).
-- IN MEMORY ONLY: a save, by anybody, sees the whole mesh (NK.Whole, called by NavWater.Whole). The cuts of the moving water lie over ours: they are lifted before ours change, and made again after.
-- A thing = {id = its MapCreationID, floor = is its top walked on, solids = {brush, ...}}; a brush = its planes {nx, ny, nz, d} turned out, and its box x0 .. z1. Their shape is kept from the first look on, so that a
-- mesh made while some are broken is the same.
--   NK.Things() -> {thing, ...} | nil          those of the map; nil: none, or navmeshng_navbreak 0
--   NK.Is(ent) -> bool                         no wall of the generator, because one can break it
--   NK.World(W, things) -> W                   the same world with their tops; W.plain = the floors without them
--   NK.Seeds(W, things, cell) -> seeds         the floors round them, for the generator
--   NK.Mark(G, W, things) -> n                 their cells get a kind of their own, which no pass merges with another
--   NK.Through(G, c, lc, x, y, z) -> bool      does the body that goes from cell c to cell lc by (x, y, z) pass in the place of one that neither end is in
--   NK.Touches(s, x, y, z0, z1, half)          pure: does a body meet the brush
--   NK.Solids(ent, brushes, pos, ang) -> solids    its shape, where it is or at another place
--   NK.Place(thing) -> inside, on              the areas in its place, and those that only its top carries: {[id] = area}
--   NK.Boxes(things) -> {{x0 .. z1}, ...}      the boxes of those one walks on, for the seeds
--   NK.Look()                                  puts the links in the state of the things
--   NK.Start() / Pause() / Listen(on) / Whole(fn, ...)    as for the damage zones
-- Test seams: NK.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navbreak", "1", "1 = what a player can break and the map holds in place (boards, vent grates, a wall, a pane, a plank) is no wall for the generator: its place and its top have their areas, no path goes through it while it stands, nor over it once it is gone. 0 = it is a wall, and nothing changes when it breaks")

local NK = NavMeshNG.NavBreak or {}
NavMeshNG.NavBreak = NK

local ID = "navmeshng_navbreak"
local TRANSIENT = NAV_MESH_TRANSIENT
local STEP, TALL, LOW, HALF = 18, 72, 36.5, 13 -- u: the body of the generator: what it steps over, its height, crouched, half its width
local HAIR = 0.5 -- u: a thin wall between two cells a body apart is met by one of them
local BUCKET = 64 -- u: how the brushes are found
local AROUND, FALL = 45, 200 -- u: how far round a thing, and under its middle, a floor is looked for
local floor, ceil, abs, max, min = math.floor, math.ceil, math.abs, math.max, math.min

function NK.New() return {cuts = {}, marks = {}, closed = {}, places = nil, listening = false} end

NK.S = NK.S or NK.New()
NK.State = {}

local State = NK.State

function NK.Wanted()
	return NavMeshNG.Cvar("navmeshng_navbreak") == 1 and NavMeshNG.Cvar("navmeshng_navgen_entities") ~= 0
end

function NK.Is(ent)
	return NK.Wanted() and NavMeshNG.Require("NavObstacle").Breaks(ent)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Their shape

local CLASSES = {"func_brush", "func_wall_toggle", "func_breakable", "func_breakable_surf", "prop_physics", "prop_physics_multiplayer", "prop_physics_override", "prop_dynamic", "prop_dynamic_override", "func_physbox", "func_physbox_multiplayer"}

NK.known = NK.known or {} -- [MapCreationID] = thing

function State.Brushes(models) return NavMeshNG.Require("NavBsp").MapBrushes({models = models}) or {} end

-- the box of the entity, turned with it, as one brush
local function boxOf(e, pos, ang)
	local lo, hi = e:OBBMins(), e:OBBMaxs()

	return NavMeshNG.Require("NavWalkway").Place({{{1, 0, 0, hi.x}, {-1, 0, 0, -lo.x}, {0, 1, 0, hi.y}, {0, -1, 0, -lo.y}, {0, 0, 1, hi.z}, {0, 0, -1, -lo.z}}}, pos, ang)
end

-- where it is, or at another place
local function solidsOf(e, brushes, pos, ang)
	pos, ang = pos or e:GetPos(), ang or e:GetAngles()
	local model = tonumber((string.match(e:GetModel() or "", "^%*(%d+)$")))
	local solids

	if model and brushes[model] then
		solids = NavMeshNG.Require("NavWalkway").Place(brushes[model], pos, ang)
	elseif not model and e:GetSolid() == SOLID_VPHYSICS and e:GetModelScale() == 1 then
		solids = NavMeshNG.Require("NavSolid").EntityBrushes(e)
	end

	return solids and #solids > 0 and solids or boxOf(e, pos, ang)
end

NK.Solids = solidsOf

function NK.Things()
	if not NK.Wanted() then return nil end

	local NO, fresh, models, list = NavMeshNG.Require("NavObstacle"), {}, {}, {}

	for _, class in ipairs(CLASSES) do
		for _, e in ipairs(ents.FindByClass(class)) do
			if not NK.known[e:MapCreationID()] and NO.Breaks(e) then
				fresh[#fresh + 1] = e
				local m = tonumber((string.match(e:GetModel() or "", "^%*(%d+)$")))
				if m then models[m] = true end
			end
		end
	end

	local brushes = next(models) and State.Brushes(models) or {}

	for _, e in ipairs(fresh) do
		local id = e:MapCreationID()
		NK.known[id] = {id = id, floor = NO.BreaksFloor(e), solids = solidsOf(e, brushes)}
	end

	for _, t in SortedPairs(NK.known) do list[#list + 1] = t end

	return #list > 0 and list or nil
end

function State.Things() return NK.Things() or {} end

function NK.Touches(s, x, y, z0, z1, half)
	if x + half <= s.x0 or x - half >= s.x1 or y + half <= s.y0 or y - half >= s.y1 or z1 <= s.z0 or z0 >= s.z1 then return false end

	local cz, hz = (z0 + z1) / 2, (z1 - z0) / 2

	for i = 1, #s do
		local p = s[i]
		if p[1] * x + p[2] * y + p[3] * cz - (abs(p[1]) + abs(p[2])) * half - abs(p[3]) * hz >= p[4] then return false end
	end

	return true
end

-- near(x, y) -> the brushes a body there may meet, {{brush, thing}, ...}, or nil
local function index(things)
	local at = {}

	for _, t in ipairs(things) do
		for _, s in ipairs(t.solids) do
			for ix = floor((s.x0 - HALF - 1) / BUCKET), floor((s.x1 + HALF + 1) / BUCKET) do
				for iy = floor((s.y0 - HALF - 1) / BUCKET), floor((s.y1 + HALF + 1) / BUCKET) do
					local k = ix * 65536 + iy
					at[k] = at[k] or {}
					table.insert(at[k], {s, t, {s}})
				end
			end
		end
	end

	return function(x, y) return at[floor(x / BUCKET) * 65536 + floor(y / BUCKET)] end
end

-- is the body of who stands there, crouched at least, in the thing itself: the slats of a grate, the boards of a shelf
local function within(t, x, y, z)
	for _, s in ipairs(t.solids) do
		if NK.Touches(s, x, y, z + STEP, z + LOW, HALF) then return true end
	end

	return false
end

-- the highest top one walks on that a line down meets
local function topOf(list, x, y, from, to)
	local Floor, best, of = NavMeshNG.Require("NavWalkway").Floor, nil, nil

	for i = 1, #list do
		local it = list[i]
		local s = it[1]

		if it[2].floor and s.z1 >= to and x >= s.x0 and x <= s.x1 and y >= s.y0 and y <= s.y1 then
			local z = Floor(it[3], x, y, from, to)
			if z and (not best or z > best) and not within(it[2], x, y, z) then best, of = z, it[2] end
		end
	end

	return best, of
end

function NK.World(W, things)
	local near = index(things)

	return setmetatable({
		plain = W.floor,
		floor = function(x, y, zHint)
			local z, list = W.floor(x, y, zHint), near(x, y)
			if not list then return z end

			local own = topOf(list, x, y, zHint + 20, zHint - 64)

			-- one more than a step up is not where this body goes: under it, its own floor
			return own and own <= zHint + STEP and (not z or own > z) and own or z
		end,
		below = function(x, y, zFrom)
			local z, ok = W.below(x, y, zFrom)
			local list = near(x, y)
			if not list or z == nil and ok == "solid" then return z, ok end

			local own = topOf(list, x, y, zFrom, zFrom - 16384)
			if own and (not z or own > z) then return own, true end

			return z, ok
		end
	}, {__index = W, __newindex = W})
end

function NK.Boxes(things)
	local boxes = {}

	for _, t in ipairs(things) do
		for _, s in ipairs(t.floor and t.solids or {}) do boxes[#boxes + 1] = {s.x0, s.y0, s.z0, s.x1, s.y1, s.z1} end
	end

	return boxes
end

-- Floor points round each thing, a cell apart, as seeds of the generator after all the others: what opens leads somewhere, a pipe or a ledge that no other seed falls on (d1_canals_03). Their floor is kept only when a
-- body gets there (seed[6], NG.Keep)
function NK.Seeds(W, things, cell)
	local seeds, seen = {}, {}

	for _, t in ipairs(things) do
		for _, s in ipairs(t.solids) do
			local from = (s.z0 + s.z1) / 2

			for ix = ceil((s.x0 - AROUND) / cell), floor((s.x1 + AROUND) / cell) do
				for iy = ceil((s.y0 - AROUND) / cell), floor((s.y1 + AROUND) / cell) do
					local key = ix .. " " .. iy .. " " .. floor(from / 32)

					if not seen[key] then
						seen[key] = true
						local z, ok = W.below(ix * cell, iy * cell, from)
						if z and ok == true and from - z <= FALL then seeds[#seeds + 1] = {ix * cell, iy * cell, z, false, true, true} end
					end
				end
			end
		end
	end

	return seeds
end

function NK.Mark(G, W, things)
	local near, NG, n = index(things), NavMeshNG.Require("NavGen"), 0
	G.breaks, G.noMerge = near, G.noMerge or {}

	for c = 1, G.count do
		local x, y = NG.CellXY(G, c)
		local list = near(x, y)

		if list then
			local z, kinds, seen = G.zv[c], {}, {}
			local z1 = z + (G.cr and G.cr[c] and LOW or TALL)

			for _, it in ipairs(list) do
				local key = "in" .. it[2].id

				if not seen[key] and NK.Touches(it[1], x, y, z + STEP, z1, HALF + HAIR) then
					seen[key] = true
					kinds[#kinds + 1] = key
				end
			end

			local top, of = topOf(list, x, y, z + 2, z - 2)

			if top then
				local under = W.plain(x, y, z - 3)
				if not under or z - under > STEP then kinds[#kinds + 1] = "on" .. of.id end
			end

			if #kinds > 0 then
				table.sort(kinds)
				n = n + 1
				G.hurt = G.hurt or {} -- with the damage zones: what no pass merges
				G.hurt[c], G.noMerge[c] = (G.hurt[c] and G.hurt[c] .. "+" or "") .. table.concat(kinds, "+"), true
			end
		end
	end

	return n
end

function NK.Through(G, c, lc, mx, my, mz)
	local near, NG = G.breaks, NavMeshNG.Require("NavGen")
	if not near then return false end

	local x0, y0 = NG.CellXY(G, c)
	local x1, y1 = NG.CellXY(G, lc)
	local z0, z1 = G.zv[c], G.zv[lc]
	local top = G.cr and (G.cr[c] or G.cr[lc]) and LOW or TALL

	local function meets(s, x, y, z) return NK.Touches(s, x, y, z + STEP, z + top, HALF) end

	local function leg(ax, ay, az, bx, by, bz)
		local n = max(1, ceil(max(abs(bx - ax), abs(by - ay), abs(bz - az)) / HALF))

		for k = 0, n do
			local x, y, z = ax + (bx - ax) * k / n, ay + (by - ay) * k / n, az + (bz - az) * k / n

			for _, it in ipairs(near(x, y) or {}) do
				local s = it[1]
				if meets(s, x, y, z) and not meets(s, x0, y0, z0) and not meets(s, x1, y1, z1) then return true end
			end
		end

		return false
	end

	return leg(x0, y0, z0, mx, my, mz) or leg(mx, my, mz, x1, y1, z1)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The links

function State.Busy() return NavMeshNG.NavWater.State.Busy() end

-- was this mesh cut along these things: ours is
function State.Ours() return NavMeshNG.NavPrep.MeshOrigin() == "generator" end

function State.Later(delay, fn) NavMeshNG.Fault.SafeTimer(ID .. "_later", delay, 1, fn) end -- one at a time: the last one asked

function State.Changed(areas)
	if NavMeshNG.NavShow then NavMeshNG.NavShow.Touch(areas) end
	NavMeshNG.EmitChanged(areas)
end

-- does it stand; is it still there for this tick only: a map cleanup has made the new one, or is about to
function State.Stands(t)
	local e = t.ent

	if not IsValid(e) or e:IsMarkedForDeletion() then -- the search goes through all the entities of the map: once
		e = ents.GetMapCreatedEntity(t.id)
		t.ent = e
	end

	if not IsValid(e) then return false end

	return NavMeshNG.Require("NavObstacle").Holds(e), e:IsMarkedForDeletion()
end

-- the floor under a point that is there without these things, as far down as one steps
function State.Floor(p)
	local _, line = NavMeshNG.Require("NavGen").WallFilters(NavMeshNG.Cvar("navmeshng_navgen_entities"))
	local t = util.TraceLine({start = p + Vector(0, 0, 2), endpos = p - Vector(0, 0, STEP + 2), mask = MASK_NPCSOLID, filter = line})

	return t.Hit and not t.StartSolid and t.HitPos.z or nil
end

-- the areas in the place of a thing, and those that only its top carries -> {[id] = area}, {[id] = area}
function NK.Place(t)
	local inside, on, seen = {}, {}, {}

	for _, s in ipairs(t.solids) do
		for _, a in ipairs(navmesh.FindInBox(Vector(s.x0 - HALF, s.y0 - HALF, s.z0 - TALL - 8), Vector(s.x1 + HALF, s.y1 + HALF, s.z1 + 8))) do
			local id, c = a:GetID(), a:GetCenter()
			local tall = a:HasAttributes(NAV_MESH_CROUCH) and LOW or TALL
			seen[id] = seen[id] or {}

			for k = 0, 4 do
				local p = k == 4 and c or LerpVector(0.5, a:GetCorner(k), c)
				if NK.Touches(s, p.x, p.y, p.z + STEP, p.z + tall, HALF + HAIR) then seen[id][k] = true end
			end

			if seen[id][4] or table.Count(seen[id]) >= 3 then inside[id] = a end

			if t.floor and not on[id] and topOf({{s, t, {s}}}, c.x, c.y, c.z + 10, c.z - 10) and not State.Floor(c) then on[id] = a end
		end
	end

	return inside, on
end

local function clear(m)
	if not IsValid(m.area) then return end

	local NB = NavMeshNG.NavBlocked
	if m.red then NB.Clear(m.area, ID) end
	if m.transient then NB.SetMarks(m.area, bit.band(m.area:GetAttributes(), bit.bnot(TRANSIENT))) end
end

local function open(areas)
	local S = NK.S

	for _, m in pairs(S.marks) do clear(m) end

	NavMeshNG.NavWater.Rejoin(S.cuts)
	S.cuts, S.marks = {}, {}

	for _, a in pairs(areas and S.closed or {}) do
		if IsValid(a) then
			areas[#areas + 1] = a
			table.Add(areas, a:GetAdjacentAreas())
			table.Add(areas, a:GetIncomingConnections()) -- those with no way back
		end
	end
end

local function close(closed, inside, areas)
	local S, NW = NK.S, NavMeshNG.NavWater
	S.closed = closed

	for id, a in pairs(closed) do
		local from = a:GetIncomingConnections()

		for _, b in ipairs(a:GetAdjacentAreas()) do
			if b:IsConnected(a) then from[#from + 1] = b end
			NW.Cut(a, b, S.cuts)
			if areas then areas[#areas + 1] = b end
		end

		for _, b in ipairs(from) do
			NW.Cut(b, a, S.cuts)
			if areas then areas[#areas + 1] = b end
		end

		local m = {area = a, inside = inside[id], red = NavMeshNG.NavBlocked.Redden(a, ID), transient = inside[id] and not a:HasAttributes(TRANSIENT)}
		if m.transient then NavMeshNG.NavBlocked.SetMarks(a, bit.bor(a:GetAttributes(), TRANSIENT)) end
		S.marks[id] = m

		if areas then areas[#areas + 1] = a end
	end
end

function NK.Look()
	if State.Busy() then return State.Later(1, NK.Look) end

	local S = NK.S
	if not S.places then return end

	local closed, inside, same, n, fell, going = {}, {}, true, 0, false, false

	for _, p in ipairs(S.places) do
		local stands, goes = State.Stands(p.thing)
		going = going or goes
		fell = fell or p.thing.floor and p.stands ~= nil and p.stands ~= stands
		p.stands = stands

		for id, a in pairs(stands and p.inside or p.on) do
			if IsValid(a) then
				if not closed[id] then n = n + 1 end
				closed[id], inside[id] = a, inside[id] or stands
				same = same and S.closed[id] ~= nil and (not stands or a:HasAttributes(TRANSIENT))
			end
		end
	end

	if going then State.Later(0.1, NK.Look) end

	-- a plank keeps the feet out of what is under it, also when it lies so low that no area closes
	local function hurt() if fell then NavMeshNG.NavHurt.Again() end end

	if same and n == table.Count(S.closed) then return hurt() end

	local NW, told = NavMeshNG.NavWater, {}
	NavMeshNG.NavBlocked.GiveBack()
	NW.Lift()
	open(told)
	close(closed, inside, told)
	NW.Pass()
	hurt()
	State.Changed(told)
end

function NK.Whole(fn, ...)
	local S = NK.S
	if next(S.closed) == nil then return fn(...) end

	local closed, inside = S.closed, {}
	for id, m in pairs(S.marks) do inside[id] = m.inside end

	NavMeshNG.NavBlocked.GiveBack()
	open()
	local r = {pcall(fn, ...)}
	local live = {}
	for id, a in pairs(closed) do if IsValid(a) then live[id] = a end end
	close(live, inside)

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

-- the hooks of the game that say something happened to one of them; which argument is the entity
local HOOKS = {EntityRemoved = 1, AcceptInput = 1, PostEntityTakeDamage = 1, OnPhysgunPickup = 2, GravGunOnPickedUp = 2, GravGunPunt = 2}

function NK.Listen(on)
	NK.S.listening = on

	for name, arg in pairs(HOOKS) do
		if on then
			hook.Add(name, ID, function(a, b)
				local e = arg == 1 and a or b
				local ids = NK.S.ids

				-- told before it is done: looked at in the next tick, once for all those of a tick. In that of a map cleanup they stand again
				if ids and e ~= nil and ids[e:MapCreationID()] then State.Later(0, NK.Look) end
			end)
		else
			hook.Remove(name, ID)
		end
	end
end

function NK.Pause()
	local S = NK.S

	if next(S.closed) ~= nil then
		NavMeshNG.NavBlocked.GiveBack()
		NavMeshNG.NavWater.Lift()
		open()
	end

	S.closed, S.places, S.ids = {}, nil, nil
end

function NK.Start()
	local had = next(NK.S.closed) ~= nil
	NK.Pause()
	timer.Remove(ID .. "_later")

	local things = State.Ours() and State.Things() or {}
	NK.Listen(#things > 0)

	if #things > 0 then
		NK.S.places, NK.S.ids = {}, {}

		for i, t in ipairs(things) do
			local inside, on = NK.Place(t)
			NK.S.places[i], NK.S.ids[t.id] = {thing = t, inside = inside, on = on}, true
		end

		NK.Look()
		NavMeshNG.NavHurt.Again() -- it may have looked before it could know of the planks
	end

	if had and next(NK.S.closed) == nil and not State.Busy() then NavMeshNG.NavWater.Pass() end -- its cuts went with ours
end

hook.Add("NavMeshNG_MeshReady", ID, function() NK.Start() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function()
	local had = NK.S.listening
	NK.Pause()
	if had then State.Later(1, function() NK.Again() end) end -- one that ends without a new mesh
end)

-- after a generation that was given up
function NK.Again()
	if State.Busy() then return State.Later(1, NK.Again) end
	if not NK.S.places then NK.Start() end
end

cvars.AddChangeCallback("navmeshng_navbreak", function() if NavMeshNG.ReadyInfo() then NK.Start() end end, ID)

return NK
