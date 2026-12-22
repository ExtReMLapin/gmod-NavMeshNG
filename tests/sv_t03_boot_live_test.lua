-- THE SAVED FILE AGAINST THE MESH IN MEMORY, ON A REAL MAP (T03, 2026-12-22). GLuaTest format, server realm, reads only (nothing is written).
-- The writer checks the AREA COUNT of the file it wrote. This compares everything the file must hold, area by area, by the engine's own ids: corners, links, attributes, hiding spots, ladders and their ends, places.
-- Run it on a map whose boot flow is over: after the first load it says that the save lost nothing, after the second that the engine's load lost nothing.
-- It runs on the maps named t03_boot* only (a copy of a map with no .nav of its own, on a server with navmeshng_navboot 1) and is skipped on the others: their .nav is not the work of this boot flow.
-- The whole story (load, wait, this file, load again, this file again): tests/jobs/boot_flow_job.lua.

local NB, NS, NR
local MAP = game.GetMap()
local PATH = "maps/" .. MAP .. ".nav"
local OURS = string.sub(MAP, 1, 8) == "t03_boot"
local NAV_BLOCKER = 65536 -- the run-time mark of a blocked area (navmesh, MarkAsBlocked)
local mesh, live

local function r2(v) return math.Round(v, 2) end
local function key(x, y, z) return r2(x) .. " " .. r2(y) .. " " .. r2(z) end

local function sorted(t)
	table.sort(t)

	return table.concat(t, ",")
end

-- one line per thing, "<what> of <id>" = text: the same shape for the file and for the memory
local function fromFile()
	local out = {corners = {}, links = {}, attributes = {}, spots = {}, places = {}, ladders = {}, ["ladders of the areas"] = {}}

	for _, a in ipairs(mesh.areas) do
		local spots = {}

		for _, s in ipairs(a.spots) do
			for _, f in ipairs({1, 2, 4, 8}) do
				if bit.band(s[4], f) ~= 0 then spots[#spots + 1] = f .. "@" .. key(s[1], s[2], s[3]) end
			end
		end

		out.corners[a.id] = key(a.nw[1], a.nw[2], a.nw[3]) .. "/" .. key(a.se[1], a.se[2], a.se[3]) .. "/" .. r2(a.neZ) .. "/" .. r2(a.swZ)
		out.links[a.id] = sorted(table.Copy(a.out))
		out.attributes[a.id] = tostring(bit.band(a.attr, bit.bnot(NAV_BLOCKER)))
		out.spots[a.id] = sorted(spots)
		out.places[a.id] = mesh.places[a.place] or ""
		out["ladders of the areas"][a.id] = sorted(table.Copy(a.ladders))
	end

	for _, l in ipairs(mesh.ladders) do
		out.ladders[l.id] = key(unpack(l.top)) .. "/" .. key(unpack(l.bottom)) .. "/" .. r2(l.width) .. "/" .. table.concat(l.slots, ",")
	end

	return out
end

local function idOf(a) return IsValid(a) and a:GetID() or 0 end

local function fromMemory()
	local out = {corners = {}, links = {}, attributes = {}, spots = {}, places = {}, ladders = {}, ["ladders of the areas"] = {}}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local id = a:GetID()
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
		local spots, links, ladders = {}, {}, {}

		for _, f in ipairs({1, 2, 4, 8}) do
			for _, p in ipairs(a:GetHidingSpots(f) or {}) do spots[#spots + 1] = f .. "@" .. key(p.x, p.y, p.z) end
		end

		for _, b in ipairs(a:GetAdjacentAreas()) do links[#links + 1] = b:GetID() end

		for _, l in ipairs(a:GetLadders()) do
			ladders[#ladders + 1] = l:GetID()
			local t, b = l:GetTop(), l:GetBottom()
			out.ladders[l:GetID()] = key(t.x, t.y, t.z) .. "/" .. key(b.x, b.y, b.z) .. "/" .. r2(l:GetWidth()) .. "/"
				.. table.concat({idOf(l:GetTopForwardArea()), idOf(l:GetTopLeftArea()), idOf(l:GetTopRightArea()), idOf(l:GetTopBehindArea()), idOf(l:GetBottomArea())}, ",")
		end

		out.corners[id] = key(nw.x, nw.y, nw.z) .. "/" .. key(se.x, se.y, se.z) .. "/" .. r2(ne.z) .. "/" .. r2(sw.z)
		out.links[id] = sorted(links)
		out.attributes[id] = tostring(bit.band(a:GetAttributes(), bit.bnot(NAV_BLOCKER)))
		out.spots[id] = sorted(spots)
		out.places[id] = a:GetPlace() or ""
		out["ladders of the areas"][id] = sorted(ladders)
	end

	return out
end

local function same(what)
	local bad, first = 0, nil

	for id, text in pairs(live.memory[what]) do
		if live.file[what][id] ~= text then
			bad = bad + 1
			first = first or (what .. " of " .. id .. ": memory [" .. text .. "], file [" .. tostring(live.file[what][id]) .. "]")
		end
	end

	for id in pairs(live.file[what]) do
		if live.memory[what][id] == nil then bad = bad + 1 first = first or (what .. " of " .. id .. ": in the file only") end
	end

	if bad > 0 then error(bad .. " differences, the first: " .. first, 0) end
end

local function count(t, empty)
	local n = 0

	for _, v in pairs(t) do if v ~= empty then n = n + 1 end end

	return n
end

return ({
	groupName = "The saved mesh of the boot flow against the mesh in memory (T03, server, maps t03_boot* only)",
	beforeAll = function()
		if not OURS then return end

		NB, NS, NR = NavMeshNG.NavBoot, NavMeshNG.NavSnap, NavMeshNG.NavRead
		local why
		mesh, why = NR.Parse(file.Read(PATH, "MOD") or "")

		if not mesh then error(PATH .. ": " .. tostring(why)) end

		live = {file = fromFile(), memory = fromMemory()}
	end,
	cases = {
		{
			name = "the boot flow is over, the file of maps/ is ours for this version of the map: the next start will keep it",
			when = OURS,
			func = function()
				expect(NB.Working()).to.beFalse()
				expect(NB.ranFor).to.equal(MAP)
				local v = NS.Verify()
				expect(v.verdict).to.equal("ours_saved")
				expect(v.action).to.equal("keep")
			end
		},
		{
			name = "the file is a whole mesh and not the two-area file of the lookup grid; it has links, hiding spots and attributes",
			when = OURS,
			func = function()
				expect(#mesh.areas > 100).to.beTrue()
				expect(#mesh.areas).to.equal(navmesh.GetNavAreaCount())
				expect(count(live.file.links, "") > #mesh.areas / 2).to.beTrue()
				expect(count(live.file.spots, "") > 10).to.beTrue()
				expect(count(live.file.attributes, "0") > 10).to.beTrue()
			end
		},
		{name = "same corners", when = OURS, func = function() same("corners") end},
		{name = "same links", when = OURS, func = function() same("links") end},
		{name = "same attributes (but the run-time mark of a blocked area)", when = OURS, func = function() same("attributes") end},
		{name = "same hiding spots, with their flags", when = OURS, func = function() same("spots") end},
		{name = "same place names", when = OURS, func = function() same("places") end},
		{name = "same ladders: line, width, the area at each end, the lists of the areas", when = OURS, func = function() same("ladders") same("ladders of the areas") end},
		{
			name = "the nav ladders are those the map has now: each one the generator finds is there, and no other",
			when = OURS,
			func = function()
				local NL, NG = NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavGen")
				local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities"), headroom = NavMeshNG.NavPrep.Headroom()})
				local _, found = NL.Find(W)

				if #mesh.ladders ~= found.usable then
					local l = mesh.ladders[1]
					error("the map has " .. found.usable .. " usable ladders, the mesh " .. #mesh.ladders .. (l and (", the first at " .. key(unpack(l.bottom))) or ""), 0)
				end
			end
		},
		{
			name = "every nav ladder has a length: from its foot to its top",
			when = OURS,
			func = function()
				for _, l in ipairs(mesh.ladders) do
					if l.top[3] - l.bottom[3] < 18 then error("ladder " .. l.id .. " at " .. key(unpack(l.top)) .. " is " .. r2(l.top[3] - l.bottom[3]) .. " u high", 0) end
				end
			end
		},
		{
			name = "the floor of the mesh is the floor of the map: the centre of every large area is on something solid",
			when = OURS,
			func = function()
				local bad, first = 0, nil

				for _, a in ipairs(navmesh.GetAllNavAreas()) do
					if a:GetSizeX() >= 52 and a:GetSizeY() >= 52 then
						local c = a:GetCenter()
						local up, down = util.TraceLine({start = c + Vector(0, 0, 40), endpos = c + Vector(0, 0, 4), mask = MASK_PLAYERSOLID_BRUSHONLY}), util.TraceLine({start = c + Vector(0, 0, 40), endpos = c - Vector(0, 0, 40), mask = MASK_PLAYERSOLID_BRUSHONLY})

						if up.StartSolid or not down.Hit then bad = bad + 1 first = first or tostring(c) end
					end
				end

				if bad > 0 then error(bad .. " areas are in the air or inside the ground, the first at " .. first, 0) end
			end
		},
	}
})
