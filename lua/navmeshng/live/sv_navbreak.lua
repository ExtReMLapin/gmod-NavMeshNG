-- WHAT A PLAYER CAN BREAK (owner, 2026-12-30): boards over a passage, vent grates, a wall one breaks, a pane, a plank. The engine's generator knows none of them; ours took them for walls, and nothing followed
-- the day they broke. The rule is that of the doors: what can open is no wall. Here its state is followed, because a body cannot walk through it meanwhile:
--   * the generator goes through them (NG.WallFilters), their top is one more floor (NK.World), and what lies under them keeps its own: both layers are there from the start;
--   * the cells where the body would touch one, and those that only its top carries, make areas of their own (NK.Mark). A jump that would go through one is no link (NK.Through);
--   * while it stands, the areas in its place are closed: they are red (blocked: owner, 2026-12-30, as behind a locked door; the links stay, the engine's path search takes no red area), and they have NAV_MESH_TRANSIENT (may be blocked:
--     look before going in). Once it is gone, they open, and those on its top close: red, and no link goes in or out, since there is a hole.
-- Nothing is generated when it breaks. The game says when to look: its removal, damage, an input, a physgun, a gravity gun, and a pane that breaks (Live.TellBreak); no timer looks. After a map cleanup it stands again, and so do its links.
-- One that comes loose counts as gone, wherever it lies then: no floor on a thing that moves (owner, 2026-12-29).
-- IN MEMORY ONLY: a save, by anybody, sees the whole mesh (NK.Whole, called by NavWater.Whole). The cuts of the moving water lie over ours: they are lifted before ours change, and made again after.
-- A thing = {id = its MapCreationID, floor = is its top walked on, solids = {brush, ...}}; a brush = its planes {nx, ny, nz, d} turned out, and its box x0 .. z1. Their shape is kept from the first look on, so that a
-- mesh made while some are broken is the same.
--   NK.Things() -> {thing, ...} | nil          those of the map; nil: none, or navmeshng_navbreak 0
--   NK.Is(ent) -> bool                         no wall of the generator, because one can break it
--   NK.World(W, things) -> W                   the same world with their tops; W.plain = the floors without them
--   NK.Seeds(W, things, cell, yield) -> seeds         the floors round them, for the generator
--   NK.Mark(G, W, things, yield) -> n                 their cells get a kind of their own, which no pass merges with another
--   NK.Near(things) -> near(x, y)              the brushes a body there may meet: {{brush, thing}, ...} or nil
--   NK.InPlace(list, x, y, z, tall, name) -> {name .. id, ...}    those of the list that a body of this height meets when it stands there
--   NK.Through(G, c, lc, x, y, z) -> bool      does the body that goes from cell c to cell lc by (x, y, z) pass in the place of one that neither end is in
--   NK.Touches(s, x, y, z0, z1, half)          pure: does a body meet the brush
--   NK.Solids(ent, brushes, pos, ang) -> solids    its shape, where it is or at another place
--   NK.BoxOf(ent, pos, ang) -> {brush}         its box alone, turned with it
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
local Find = NavMeshNG.Live.Find

function NK.New() return {cuts = {}, marks = {}, closed = {}, places = nil, listening = false} end

NK.S = NK.S or NK.New()
NK.State = NavMeshNG.Live.State(ID)

local State = NK.State

function NK.Wanted()
	return NavMeshNG.Cvar("navmeshng_navbreak") == 1 and NavMeshNG.Cvar("navmeshng_navgen_entities") ~= 0
end

function NK.Is(ent)
	return NK.Wanted() and NavMeshNG.Require("NavObstacle").Breaks(ent)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Their shape

local CLASSES = {"func_brush", "func_wall_toggle", "func_lod", "func_breakable", "func_breakable_surf", "prop_physics", "prop_physics_multiplayer", "prop_physics_override", "prop_dynamic", "prop_dynamic_override", "func_physbox", "func_physbox_multiplayer"}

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

NK.Solids, NK.BoxOf = solidsOf, boxOf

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
		NK.known[id] = {id = id, floor = NO.BreaksFloor(e), solids = solidsOf(e, brushes), pos = e:GetPos(), ang = e:GetAngles()}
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
function NK.Seeds(W, things, cell, yield)
	local seeds, seen, n = {}, {}, 0

	for i, t in ipairs(things) do
		for _, s in ipairs(t.solids) do
			local from = (s.z0 + s.z1) / 2

			for ix = ceil((s.x0 - AROUND) / cell), floor((s.x1 + AROUND) / cell) do
				for iy = ceil((s.y0 - AROUND) / cell), floor((s.y1 + AROUND) / cell) do
					local key = ix .. " " .. iy .. " " .. floor(from / 32)

					if not seen[key] then
						seen[key], n = true, n + 1
						if yield and n % 64 == 0 then yield(i, #things) end
						local z, ok = W.below(ix * cell, iy * cell, from)
						if z and ok == true and from - z <= FALL then seeds[#seeds + 1] = {ix * cell, iy * cell, z, false, true, true} end
					end
				end
			end
		end
	end

	return seeds
end

NK.Near = index

function NK.InPlace(list, x, y, z, tall, name)
	local kinds, seen = {}, {}

	for _, it in ipairs(list) do
		local key = name .. it[2].id

		if not seen[key] and NK.Touches(it[1], x, y, z + STEP, z + tall, HALF + HAIR) then
			seen[key] = true
			kinds[#kinds + 1] = key
		end
	end

	return kinds
end

function NK.Mark(G, W, things, yield)
	local near, NG, n = index(things), NavMeshNG.Require("NavGen"), 0
	G.breaks, G.noMerge = near, G.noMerge or {}

	for c = 1, G.count do
		if yield and c % NG.YIELD_EVERY == 0 then yield(c, G.count) end
		local x, y = NG.CellXY(G, c)
		local list = near(x, y)

		if list then
			local z = G.zv[c]
			local kinds = NK.InPlace(list, x, y, z, G.cr and G.cr[c] and LOW or TALL, "in")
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

-- was this mesh cut along these things: ours is
function State.Ours() return NavMeshNG.NavPrep.MeshOrigin() == "generator" end

-- does it stand; is it still there for this tick only: a map cleanup has made the new one, or is about to
function State.Stands(t)
	local e = t.ent

	if not IsValid(e) or e:IsMarkedForDeletion() then -- the search goes through all the entities of the map: once
		e = ents.GetMapCreatedEntity(t.id)
		t.ent = e
	end

	if not IsValid(e) then return false end

	NavMeshNG.Live.TellBreak(e)

	local NO = NavMeshNG.Require("NavObstacle")

	-- frozen elsewhere, it is no longer in the way here
	return NO.Holds(e) and NO.IsAt(e, t.pos, t.ang), e:IsMarkedForDeletion()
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

local function open(areas)
	local S, NB = NK.S, NavMeshNG.NavBlocked

	for _, m in pairs(S.marks) do
		if m.red then NB.Drop(m.red, NB.NAV_BLOCKER, ID) end
		if m.transient then NB.Drop(m.transient, TRANSIENT, ID) end
	end

	NavMeshNG.NavWater.Rejoin(S.cuts)
	S.cuts, S.marks = {}, {}

	for _, n in pairs(areas and S.closed or {}) do
		local a = Find(n)

		if a then
			areas[#areas + 1] = a
			table.Add(areas, a:GetAdjacentAreas())
			table.Add(areas, a:GetIncomingConnections()) -- those with no way back
		end
	end
end

-- the areas in the place of what stands are red and keep their links, as behind a locked door: a bot that asks sees a closed way, not the end of the mesh. Those the top of a gone plank carried lead over a hole: their links go too
local function close(closed, inside, gone, areas)
	local S, NW, NB = NK.S, NavMeshNG.NavWater, NavMeshNG.NavBlocked
	S.closed = NavMeshNG.Live.Notes(closed)

	for id, a in pairs(closed) do
		if gone[id] then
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
		end

		S.marks[id] = {inside = inside[id], gone = gone[id], red = NB.Hold(a, NB.NAV_BLOCKER, ID), transient = inside[id] and NB.Hold(a, TRANSIENT, ID)}

		if areas then areas[#areas + 1] = a end
	end
end

function NK.Look()
	if State.Busy() then return State.Later(1, NK.Look) end

	local S = NK.S
	if not S.places then return end

	local closed, inside, gone, same, n, fell, going = {}, {}, {}, true, 0, false, false

	for _, p in ipairs(S.places) do
		local stands, goes = State.Stands(p.thing)
		going = going or goes
		fell = fell or p.thing.floor and p.stands ~= nil and p.stands ~= stands
		p.stands = stands

		for id, note in pairs(stands and p.inside or p.on) do
			local a = Find(note)

			if a then
				if not closed[id] then n = n + 1 end
				closed[id], inside[id], gone[id] = a, inside[id] or stands, gone[id] or not stands
				same = same and S.closed[id] ~= nil and (not stands or a:HasAttributes(TRANSIENT))
			end
		end
	end

	if going then State.Later(0.1, NK.Look) end

	-- a plank keeps the feet out of what is under it, also when it lies so low that no area closes
	local function hurt() if fell then NavMeshNG.NavHurt.Again() end end

	for id in pairs(closed) do same = same and S.marks[id] ~= nil and S.marks[id].gone == gone[id] end

	if same and n == table.Count(S.closed) then return hurt() end

	local NW, told = NavMeshNG.NavWater, {}
	NavMeshNG.NavBlocked.GiveBack()
	NW.Lift()
	open(told)
	close(closed, inside, gone, told)
	NW.Pass()
	hurt()
	State.Changed(told)
end

function NK.Whole(fn, ...)
	local S = NK.S
	if next(S.closed) == nil then return fn(...) end

	local closed, inside, gone = S.closed, {}, {}
	for id, m in pairs(S.marks) do inside[id], gone[id] = m.inside, m.gone end

	local function off()
		NavMeshNG.NavBlocked.GiveBack()
		open()
		S.closed = {}
	end

	local function on()
		local live = {}
		for id, n in pairs(closed) do live[id] = Find(n) end
		close(live, inside, gone)
	end

	return NavMeshNG.Live.Aside(off, on, fn, ...)
end

-- what else happens to one of them; which argument is the entity
local HOOKS = {PostEntityTakeDamage = 1, OnPhysgunPickup = 2, GravGunOnPickedUp = 2, GravGunPunt = 2}

function NK.Listen(on)
	NK.S.listening = on

	local function heard(e)
		-- told before it is done: looked at in the next tick, once for all those of a tick. In that of a map cleanup they stand again
		if NavMeshNG.Live.IsOne(NK.S.ids, e) then State.Later(0, NK.Look) end
	end

	NavMeshNG.Live.Listen(ID, on, heard, HOOKS)
	NavMeshNG.Live.Breaks(ID, on and heard or nil)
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
			NK.S.places[i], NK.S.ids[t.id] = {thing = t, inside = NavMeshNG.Live.Notes(inside), on = NavMeshNG.Live.Notes(on)}, true
		end

		NK.Look()
		NavMeshNG.NavHurt.Again() -- it may have looked before it could know of the planks
	end

	if had and next(NK.S.closed) == nil and not State.Busy() then NavMeshNG.NavWater.Pass() end -- its cuts went with ours
end

NavMeshNG.Live.Follow(ID, {
	start = function() NK.Start() end,
	started = function() NK.Pause() end,
	cvar = "navmeshng_navbreak",
	held = function() return NavMeshNG.Live.Found(NK.S.closed) end,
	state = State
})

return NK
