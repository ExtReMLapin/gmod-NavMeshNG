-- What one can break, on the real maps (sv_navbreak.lua). A dedicated server, on one of the maps below:
--   lua_job tests/jobs/navbreak_job.lua {gen = true}      gen: makes the mesh first
-- Says how many things and areas, then for each place: the way from one side to the other while the thing stands, once it is broken, after a map cleanup.

local args = job.args or {}
local out = {}
local function say(...) out[#out + 1] = string.format(...) end
local NK, NP = NavMeshNG.NavBreak, NavMeshNG.NavPrep

-- from, to: floor points on each side; at: where the things to break are (a box round it)
local PLACES = {
	d1_canals_05 = {{"the two planks over the toxic pool", at = Vector(4243, 2777, -474), r = 12, on = true}},
	d1_canals_03 = {{"the three boards", at = Vector(-70, 2476, -768), r = 34, from = Vector(-20, 2474, -832), to = Vector(-140, 2474, -832)},
		{"the grate and the pipe", at = Vector(-1536, 702, -820), r = 8, from = Vector(-1536, 660, -840), to = Vector(-1538, 743, -860)}},
	d1_canals_01 = {{"the grate of the duct", at = Vector(448, -4960, 531), r = 8, from = Vector(400, -4960, 511), to = Vector(490, -4960, 511)}},
	gm_lakeview = {{"the wall one breaks", at = Vector(-980, -212, 90), r = 8, from = Vector(-980, -170, 31), to = Vector(-980, -255, 31)}},
	gm_chinatown3 = {{"the window and its shutter", at = Vector(-1632, 1965, 224), r = 20, from = Vector(-1625, 1940, 192), to = Vector(-1625, 2010, 192)}}
}

job:sleep(2)

if args.gen then
	local done, res = false, nil
	NP.Start({cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), replace = true, updateBlocked = true}, function(r) done, res = true, r end)
	while not done do job:frames(1) end
	say("made: %d areas, %d links in %.1f s", res and res.areas or 0, res and res.links or 0, res and res.seconds or 0)
	job:sleep(3)
end

local function links()
	local set, n = {}, 0

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, b in ipairs(a:GetAdjacentAreas()) do set[a:GetID() .. ">" .. b:GetID()], n = true, n + 1 end
	end

	return set, n
end

local function differ(a, b)
	local gone, new = 0, 0
	for k in pairs(a) do if not b[k] then gone = gone + 1 end end
	for k in pairs(b) do if not a[k] then new = new + 1 end end

	return gone, new
end

local function at(p) return navmesh.GetNearestNavArea(p, false, 60, false, false) end
local function name(a) return IsValid(a) and string.format("#%d %s %dx%d%s%s", a:GetID(), tostring(a:GetCenter()), a:GetSizeX(), a:GetSizeY(), a:HasAttributes(NAV_MESH_CROUCH) and " crouch" or "", a:IsBlocked() and " RED" or "") or "none" end

-- the number of areas crossed from a to b within 600 u of them, or nil
local function way(a, b)
	if not IsValid(a) or not IsValid(b) then return nil end

	local seen, todo, k = {[a:GetID()] = 0}, {a}, 1

	while todo[k] do
		local x = todo[k]
		k = k + 1
		if x == b then return seen[x:GetID()] end

		for _, y in ipairs(x:GetAdjacentAreas()) do
			if not seen[y:GetID()] and not y:IsBlocked() and y:GetCenter():Distance(a:GetCenter()) < 600 then
				seen[y:GetID()] = seen[x:GetID()] + 1
				todo[#todo + 1] = y
			end
		end
	end
end

local t0 = SysTime()
NK.known = {}
local things = NK.Things() or {}
say("%d things, read in %.1f ms", #things, (SysTime() - t0) * 1000)
t0 = SysTime()
NK.Start()
say("start %.1f ms", (SysTime() - t0) * 1000)
t0 = SysTime()
NK.Look()
say("a look %.2f ms", (SysTime() - t0) * 1000)

local inside, on, floors = {}, {}, 0
for _, p in ipairs(NK.S.places or {}) do
	if p.thing.floor then floors = floors + 1 end
	for id in pairs(p.inside) do inside[id] = true end
	for id in pairs(p.on) do on[id] = true end
end

local red = 0
for id in pairs(NK.S.closed) do if navmesh.GetNavAreaByID(id):IsBlocked() then red = red + 1 end end
local whole, n = links()
say("%d with a top, areas in their place %d, on their top %d, closed now %d (red %d), links %d", floors, table.Count(inside), table.Count(on), table.Count(NK.S.closed), red, n)

for _, p in ipairs(PLACES[game.GetMap()] or {}) do
	local list = {}

	for _, e in ipairs(ents.FindInBox(p.at - Vector(p.r, p.r, p.r), p.at + Vector(p.r, p.r, p.r))) do
		if NK.S.ids and NK.S.ids[e:MapCreationID()] then list[#list + 1] = e:MapCreationID() end
	end

	say("%s: %d things", p[1], #list)

	local a, b = p.from and at(p.from), p.to and at(p.to)

	local function state(when)
		if p.from then
			say("   %s: way %s, back %s", when, tostring((way(a, b))), tostring((way(b, a))))
		end

		for _, r in ipairs(NK.S.places) do
			for _, id in ipairs(list) do
				if r.thing.id == id then
					for _, n in pairs(r.on) do local x = NavMeshNG.Live.Find(n) say("   %s: top %s, links %d", when, name(x), #x:GetAdjacentAreas() + #x:GetIncomingConnections()) end
				end
			end
		end
	end

	if p.from then say("   from %s to %s", name(a), name(b)) end
	state("standing")

	for _, id in ipairs(list) do
		local e, d = ents.GetMapCreatedEntity(id), DamageInfo()
		d:SetDamage(500) d:SetDamageType(DMG_CLUB) d:SetAttacker(game.GetWorld()) d:SetInflictor(game.GetWorld()) d:SetDamagePosition(e:GetPos())
		e:TakeDamageInfo(d)
	end

	job:sleep(1)
	for _, id in ipairs(list) do say("   %d still there: %s", id, tostring(IsValid(ents.GetMapCreatedEntity(id)))) end
	state("broken")
	local gone, new = differ(whole, (links()))
	say("   links gone %d, new %d", gone, new)

	if p.from and not way(a, b) then
		-- where it stops
		for _, r in ipairs(NK.S.places) do
			if table.HasValue(list, r.thing.id) then for _, n in pairs(r.inside) do local x = NavMeshNG.Live.Find(n) say("   in: %s links %d", name(x), #x:GetAdjacentAreas()) end end
		end
	end
end

game.CleanUpMap()
job:sleep(2)
local gone, new = differ(whole, (links()))
say("after a map cleanup: links gone %d, new %d", gone, new)
red = 0
for id in pairs(NK.S.closed) do if navmesh.GetNavAreaByID(id):IsBlocked() then red = red + 1 end end
say("closed %d (red %d)", table.Count(NK.S.closed), red)

return table.concat(out, "\n")
