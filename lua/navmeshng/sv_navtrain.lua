-- THE WAY OF THE TRAINS THAT KILL (owner, 2026-12-30: rp_industrial17_v1, a train that passes now and then; the trains of Half-Life 2). A train may be anywhere on its way at any time, and nobody follows where it is: the
-- generator cuts its way out of the mesh, as wide as the train, and the areas of it carry NAV_MESH_AVOID all the time. One goes over it when there is no other way. They are a zone of sv_navhurt.lua that nothing turns off;
-- they do not answer true to IsDamaging() (most of the time nothing hurts there) and no link is cut.
-- Rails are not looked for: most of them are there for the look. The map says where the train goes: its chain of path_track.
-- A LIFT, A GARAGE DOOR, A SLOW TRAM are made with the same entity. A train that kills is one that takes the life of a player when it touches them, by its own damage or by a trigger_hurt it carries, that goes at
-- NT.FAST or more, and whose way is mostly level and not a few steps long (NT.Kills; 219 of them on 97 maps read).
--   NT.Kills(train) -> bool               pure
--   NT.Way(train) -> brushes              pure: the room it takes on its way, for NavHurt
--   NT.Read(ent, tracks) -> train         {key, speed, dmg, hurt, passable, fixed, ways = {{{pos, speed, teleport}, ...}, ...}, boxes = {{mins, maxs}, ...}}
--   NT.Zones() -> {zone, ...}             for NavHurt.State.Zones; read once for a map
-- Test seams: NT.State.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navtrain", "1", "1 = the way of a train that kills has areas of its own, marked 'avoid' all the time, whether the train is there or not. 0 = the rails are a floor like any other")

local NT = NavMeshNG.NavTrain or {}
NavMeshNG.NavTrain = NT

NT.FAST = 150 -- u/s: a player runs at 200 to 400, and steps out of the way of a tram of 75. The lifts and trams of 97 maps go at 10 to 120, the trains at 200 to 1000
NT.LONG = 500 -- u
NT.DAMAGE = 100 -- the health of a player
NT.S = NT.S or {} -- zones: those of the map, once read
NT.State = {}

local PASSABLE, FIXED, PUT = 8, 16, 16 -- spawn flags: a train one goes through; that never turns; a path_track the train is put at without going there
local THIN, WIDE = 32, 128 -- u: no train is that thin; the width of those of Half-Life 2
local PIECE = 512 -- u: the way is given in pieces, their boxes are looked through
local max, min, huge = math.max, math.min, math.huge

function NT.Kills(t)
	if (t.passable or t.dmg < NT.DAMAGE) and t.hurt < NavMeshNG.NavHurt.DEADLY then return false end

	local speed, level, climb = t.speed, 0, 0

	for _, way in ipairs(t.ways) do
		for i, p in ipairs(way) do
			speed = max(speed, p.speed)

			if way[i + 1] and not way[i + 1].teleport then
				local d = way[i + 1].pos - p.pos
				level, climb = level + d:Length2D(), climb + math.abs(d.z)
			end
		end
	end

	return speed >= NT.FAST and level >= NT.LONG and climb <= level / 2
end

-- the box of the train seen along the direction d: from..to along it, lo..hi to its left, and its heights
local function seen(t, d)
	local along, left = {huge, -huge}, {huge, -huge}
	local low, high = huge, -huge
	local x, y = d.x, d.y

	-- it turns with its way: its own x is the direction
	if not t.fixed then x, y = 1, 0 end

	for _, b in ipairs(t.boxes) do
		low, high = min(low, b[1].z), max(high, b[2].z)

		for i = 0, 3 do
			local cx, cy = b[1 + i % 2].x, b[1 + math.floor(i / 2)].y
			local a, l = cx * x + cy * y, cy * x - cx * y
			along[1], along[2], left[1], left[2] = min(along[1], a), max(along[2], a), min(left[1], l), max(left[2], l)
		end
	end

	-- a thin line that stands for a train (d2_coast_08)
	if left[2] - left[1] < THIN then
		local middle = (left[1] + left[2]) / 2
		left[1], left[2], high = middle - WIDE / 2, middle + WIDE / 2, max(high, low + WIDE)
	end

	return along[1], along[2], left[1], left[2], low, high
end

function NT.Way(t)
	local solids = {}

	for _, way in ipairs(t.ways) do
		for i = 1, #way - 1 do
			local a, b = way[i], way[i + 1]
			local d = Vector(b.pos.x - a.pos.x, b.pos.y - a.pos.y, 0)
			local long = d:Length()

			if not b.teleport and long > 1 then
				d:Normalize()
				local back, front, lo, hi, low, high = seen(t, d)
				-- half of the train sticks out where its way begins and ends
				local from = (i == 1 or a.teleport) and min(back, 0) or 0
				local to = long + ((i == #way - 1 or way[i + 2].teleport) and max(front, 0) or 0)
				local n = math.ceil((to - from) / PIECE)

				for k = 0, n - 1 do
					local s0, s1 = from + (to - from) * k / n, from + (to - from) * (k + 1) / n
					local h0, h1 = a.pos.z + (b.pos.z - a.pos.z) * math.Clamp(s0 / long, 0, 1), a.pos.z + (b.pos.z - a.pos.z) * math.Clamp(s1 / long, 0, 1)
					local z0, z1 = min(h0, h1) + low, max(h0, h1) + high
					local at = a.pos.x * d.x + a.pos.y * d.y
					local side = a.pos.y * d.x - a.pos.x * d.y
					local s = {{d.x, d.y, 0, at + s1}, {-d.x, -d.y, 0, -at - s0}, {-d.y, d.x, 0, side + hi}, {d.y, -d.x, 0, -side - lo}, {0, 0, 1, z1}, {0, 0, -1, -z0}, x0 = huge, y0 = huge, z0 = z0, x1 = -huge, y1 = -huge, z1 = z1}

					for c = 0, 3 do
						local u, v = c % 2 == 0 and s0 or s1, c < 2 and lo or hi
						local x, y = a.pos.x + d.x * u - d.y * v, a.pos.y + d.y * u + d.x * v
						s.x0, s.y0, s.x1, s.y1 = min(s.x0, x), min(s.y0, y), max(s.x1, x), max(s.y1, y)
					end

					solids[#solids + 1] = s
				end
			end
		end
	end

	return solids
end

-- its path_tracks from the one it begins at: the main way, then each branch
local function waysOf(first, height, tracks)
	local named, done, ways, todo = {}, {}, {}, {{nil, first}}

	for _, e in ipairs(tracks) do
		local name = string.lower(e:GetName())
		if name ~= "" and not named[name] then named[name] = e end
	end

	local function point(e) return {pos = e:GetPos() + Vector(0, 0, height), speed = tonumber((e:GetInternalVariable("m_flSpeed"))) or 0, teleport = e:HasSpawnFlags(PUT)} end

	while #todo > 0 do
		local job = table.remove(todo)
		local way, e = {job[1]}, named[string.lower(job[2] or "")]

		while e do
			way[#way + 1] = point(e)
			if done[e] then break end -- round a loop: up to where it began
			done[e] = true

			local keys = e:GetKeyValues()
			if (keys.altpath or "") ~= "" then todo[#todo + 1] = {point(e), keys.altpath} end
			e = named[string.lower(keys.target or "")]
		end

		if #way > 1 then ways[#ways + 1] = way end
	end

	return ways
end

function NT.Read(ent, tracks)
	local function number(e, key) return tonumber((e:GetInternalVariable(key))) or 0 end

	local fixed = ent:HasSpawnFlags(FIXED)
	local t = {key = "train " .. ent:EntIndex(), speed = number(ent, "m_maxSpeed"), dmg = number(ent, "m_flBlockDamage"), hurt = 0, passable = ent:HasSpawnFlags(PASSABLE), fixed = fixed, boxes = {{ent:OBBMins(), ent:OBBMaxs()}}}

	-- the zones it carries, whatever holds them
	local function look(e, deep)
		for _, c in ipairs(deep < 8 and e:GetChildren() or {}) do
			if c:GetClass() == "trigger_hurt" then
				t.hurt = max(t.hurt, number(c, "m_flDamage"))
				local at = ent:WorldToLocal(c:GetPos())
				t.boxes[#t.boxes + 1] = {at + c:OBBMins(), at + c:OBBMaxs()}
			end

			look(c, deep + 1)
		end
	end

	look(ent, 0)
	t.ways = waysOf(ent:GetKeyValues().target, number(ent, "m_height"), tracks)

	return t
end

function NT.State.Trains()
	local list, tracks = {}, ents.FindByClass("path_track")

	for _, class in ipairs({"func_tracktrain", "func_tanktrain"}) do
		for _, e in ipairs(ents.FindByClass(class)) do
			if e:CreatedByMap() then list[#list + 1] = NT.Read(e, tracks) end
		end
	end

	return list
end

function NT.Zones()
	if NavMeshNG.Cvar("navmeshng_navtrain") ~= 1 then return {} end

	if not NT.S.zones then
		NT.S.zones = {}

		for _, t in ipairs(NT.State.Trains()) do
			if NT.Kills(t) then
				local z = {key = t.key, on = true, always = true, deadly = false, solids = NT.Way(t)}
				for _, s in ipairs(z.solids) do s.group = "train" end
				NT.S.zones[#NT.S.zones + 1] = z
			end
		end
	end

	return NT.S.zones
end

cvars.AddChangeCallback("navmeshng_navtrain", function() if NavMeshNG.ReadyInfo() then NavMeshNG.NavHurt.Start() end end, "navmeshng_navtrain")

return NT
