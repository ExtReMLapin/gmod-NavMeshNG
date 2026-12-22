-- PERSISTENCE, the .nav file (t05, 2026-12-22): what navmeshng_nav_restore and the install of a shipped mesh (NR.Parse, NR.Rebuild) give back, on REAL engine areas and ladders (tests/sv_navsave_test.lua
-- rebuilds on a made-up engine, which joins nothing by itself), and what the cleanup of the backups leaves of the memory of a save. GLuaTest format, server realm, one frame. The live mesh is not touched
-- (navmesh.Reset is held back, the areas are made high above the map and removed). The whole real map is in tests/jobs/t05_persistence_job.lua.

local NR
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function setCvar(name, value)
	local c = GetConVar(name)
	local was = c:GetString()
	undo[#undo + 1] = function() c:SetString(was) end
	c:SetString(tostring(value))
end

local function cleanUp()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- a place of its own for each case: an area the engine is asked to remove is still there until the end of the frame, and all the cases run in one frame
local column = 0

local function place()
	column = column + 1

	return Vector(-14000 + (column % 5) * 1400, -14000 + math.floor(column / 5) * 1400, 9000)
end

-- what the code under test makes in the engine is remembered (and removed at the end); navmesh.Reset is held back: the loaded map keeps its mesh
local made

local function watchEngine()
	made = {areas = {}, ladders = {}, resets = 0}
	local m = made
	local newArea, newLadder = navmesh.CreateNavArea, navmesh.CreateNavLadder

	undo[#undo + 1] = function()
		for _, l in ipairs(m.ladders) do if l:IsValid() then l:Remove() end end

		for _, a in ipairs(m.areas) do if a:IsValid() then a:Remove() end end
	end

	stub(navmesh, "Reset", function() m.resets = m.resets + 1 end)
	stub(navmesh, "CreateNavArea", function(...) local a = newArea(...) m.areas[#m.areas + 1] = a return a end)
	stub(navmesh, "CreateNavLadder", function(...) local l = newLadder(...) m.ladders[#m.ladders + 1] = l return l end)
	stub(NavMeshNG.Bridge, "Changed", function() end)
	stub(NavMeshNG.Require("NavBlocked"), "Ask", function() end)

	return m
end

local function idOf(a) return IsValid(a) and a:GetID() or 0 end

local function holds(list, lad)
	local n = 0

	for _, l in ipairs(list) do if l:GetID() == lad:GetID() then n = n + 1 end end

	return n
end


-- the bytes of a .nav, written from the engine's own CNavArea::Save / CNavLadder::Save (SDK nav_file.cpp) for the versions 10 to 16
local function u8(n) return string.char(n % 256) end
local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(n) return u16(n % 65536) .. u16(math.floor(n / 65536)) end

local function f32(x)
	if x == 0 then return "\0\0\0\0" end

	local m, e = math.frexp(math.abs(x))
	local man, E = math.floor((m * 2 - 1) * 8388608 + 0.5), e + 126

	return u16(man % 65536) .. u8(math.floor(man / 65536) % 128 + (E % 2) * 128) .. u8((x < 0 and 128 or 0) + math.floor(E / 2))
end

local function v3(t) return f32(t[1]) .. f32(t[2]) .. f32(t[3]) end

local function idList(list)
	local s = u32(#(list or {}))

	for _, id in ipairs(list or {}) do s = s .. u32(id) end

	return s
end

-- area: {id, attr, nw, se, neZ, swZ, links = {north, east, south, west}, spots, place, up = {ladder ids}, down = {ladder ids}}
local function navBytes(mesh, version)
	local s = {u32(0xFEEDFACE), u32(version), u32(0), u32(4242), version >= 14 and u8(1) or "", u16(#(mesh.places or {}))}

	for _, p in ipairs(mesh.places or {}) do s[#s + 1] = u16(#p + 1) .. p .. "\0" end

	s[#s + 1] = (version > 11 and u8(0) or "") .. u32(#mesh.areas)

	for _, a in ipairs(mesh.areas) do
		s[#s + 1] = u32(a.id) .. (version >= 13 and u32(a.attr or 0) or u16(a.attr or 0)) .. v3(a.nw) .. v3(a.se) .. f32(a.neZ) .. f32(a.swZ)

		for d = 1, 4 do s[#s + 1] = idList(a.links and a.links[d]) end

		s[#s + 1] = u8(#(a.spots or {}))

		for i, p in ipairs(a.spots or {}) do s[#s + 1] = u32(i) .. v3(p) .. u8(p[4]) end

		if version < 15 then s[#s + 1] = u8(1) .. u32(7) .. u32(8) .. u8(1) .. u32(9) .. u8(2) end -- one approach area

		s[#s + 1] = u32(1) .. u32(7) .. u8(0) .. u32(9) .. u8(1) .. u8(1) .. u32(3) .. u8(128) -- one encounter path with one spot
		s[#s + 1] = u16(a.place or 0) .. idList(a.up) .. idList(a.down) .. f32(1.5) .. f32(2.5)
		s[#s + 1] = version >= 11 and string.rep(f32(1), 4) or ""
		s[#s + 1] = version >= 16 and (u32(1) .. u32(11) .. u8(1) .. u32(0)) or ""
	end

	s[#s + 1] = u32(#(mesh.ladders or {}))

	for _, l in ipairs(mesh.ladders or {}) do
		s[#s + 1] = u32(l.id) .. f32(l.width) .. v3(l.top) .. v3(l.bottom) .. f32(l.top[3] - l.bottom[3]) .. u32(l.dir)

		for k = 1, 5 do s[#s + 1] = u32(l.slots[k]) end
	end

	return table.concat(s)
end

-- a wall that faces west (-x) with a ladder on it: the floor at its foot (1), the roof behind the wall (2), and three floors near its top that the file does NOT join to it: left (3), right (4),
-- behind the climber (5). `slots` = {top forward, left, right, behind, bottom}
local function ladderMesh(p, slots)
	local function area(id, x0, y0, x1, y1, z)
		return {id = id, attr = 0, nw = {p.x + x0, p.y + y0, p.z + z}, se = {p.x + x1, p.y + y1, p.z + z}, neZ = p.z + z, swZ = p.z + z, up = {}, down = {}}
	end

	local areas = {area(1, -100, -50, -5, 50, 0), area(2, 5, -50, 100, 50, 200), area(3, -60, 60, 60, 120, 200), area(4, -60, -120, 60, -60, 200), area(5, -140, -50, -60, 50, 200)}

	for k = 1, 4 do if slots[k] ~= 0 then areas[slots[k]].down = {77} end end

	if slots[5] ~= 0 then areas[slots[5]].up = {77} end

	return {areas = areas, ladders = {{id = 77, width = 24, top = {p.x, p.y, p.z + 200}, bottom = {p.x, p.y, p.z}, dir = 3, slots = slots}}}
end

local function rebuild(mesh)
	local parsed, why = NR.Parse(navBytes(mesh, 16))
	expect(why).to.beNil()
	local m = watchEngine()
	local res = NR.Rebuild(parsed, {keepBlocked = true})

	return m, res
end

-- the rebuilt ladder has exactly the areas of the file, in its slots and in the lists of the areas
local function sameLadder(m, slots)
	expect(#m.ladders).to.equal(1)
	local lad = m.ladders[1]
	local want = {}

	for k = 1, 5 do want[k] = slots[k] == 0 and 0 or m.areas[slots[k]]:GetID() end

	expect(idOf(lad:GetBottomArea())).to.equal(want[5])
	expect(idOf(lad:GetTopForwardArea())).to.equal(want[1])
	expect(idOf(lad:GetTopLeftArea())).to.equal(want[2])
	expect(idOf(lad:GetTopRightArea())).to.equal(want[3])
	expect(idOf(lad:GetTopBehindArea())).to.equal(want[4])

	for i, a in ipairs(m.areas) do
		local top = slots[1] == i or slots[2] == i or slots[3] == i or slots[4] == i
		expect(holds(a:GetLaddersAtSide(0), lad)).to.equal(slots[5] == i and 1 or 0) -- up
		expect(holds(a:GetLaddersAtSide(1), lad)).to.equal(top and 1 or 0) -- down
	end

	return lad
end

return ({
	groupName = "t05 persistence: a .nav read back and rebuilt on the engine, and the record of a save",
	beforeEach = function() NR = NavMeshNG.NavRead end,
	afterEach = cleanUp,
	cases = {
		{
			name = "restore: a ladder comes back joined to the areas the file says and to NO other (the engine joins a new ladder by itself to what is near its ends)",
			func = function()
				local slots = {2, 0, 0, 0, 1}
				local m, res = rebuild(ladderMesh(place(), slots))
				expect(res.areas).to.equal(5)
				expect(res.ladders).to.equal(1)
				local lad = sameLadder(m, slots)
				expect(lad:GetNormal()).to.equal(Vector(-1, 0, 0))
				expect(lad:GetWidth()).to.equal(24)
				expect(math.abs(lad:GetTop().z - lad:GetBottom().z - 200) < 1).to.beTrue()
			end
		},
		{
			name = "restore: the area of the 'forward' slot keeps that slot when it is beside the ladder or behind the climber (our generator puts every landing there: it is the slot every path search follows)",
			func = function()
				for _, landing in ipairs({3, 4, 5}) do
					local slots = {landing, 0, 0, 0, 1}
					local m = rebuild(ladderMesh(place(), slots))
					sameLadder(m, slots)
					cleanUp()
				end
			end
		},
		{
			name = "restore: a ladder with no area at its top in the file has none after the rebuild",
			func = function()
				local slots = {0, 0, 0, 0, 1}
				local m = rebuild(ladderMesh(place(), slots))
				sameLadder(m, slots)
			end
		},
		{
			name = "restore: the four slots of the top (forward, left, right, behind) each come back with their own area",
			func = function()
				local slots = {2, 3, 4, 5, 1}
				local m = rebuild(ladderMesh(place(), slots))
				sameLadder(m, slots)
			end
		},
		{
			name = "restore: a one-way link stays one-way (a drop, and two floors side by side), a two-way link stays two-way",
			func = function()
				local p = place()

				local function area(id, x, z, links)
					return {id = id, nw = {p.x + x, p.y, p.z + z}, se = {p.x + x + 50, p.y + 50, p.z + z}, neZ = p.z + z, swZ = p.z + z, links = links}
				end

				-- 1 -> 2 a drop; 2 -> 3 the same height, one way; 3 <-> 4
				local m, res = rebuild({areas = {area(1, 0, 100, {{}, {2}}), area(2, 50, 0, {{}, {3}}), area(3, 100, 0, {{}, {4}}), area(4, 150, 0, {{}, {}, {}, {3}})}})
				expect(res.links).to.equal(4)
				expect(res.unlinked).to.equal(0)

				for i, a in ipairs(m.areas) do
					for j, b in ipairs(m.areas) do
						if i ~= j then expect(a:IsConnected(b)).to.equal(i == 1 and j == 2 or i == 2 and j == 3 or i == 3 and j == 4 or i == 4 and j == 3) end
					end
				end
			end
		},
		{
			name = "restore: every attribute bit, the place names, the four corners and the hiding spots with their flags come back on the engine's areas",
			func = function()
				local p = place()
				local areas, places = {}, {"Kitchen", "Roof"}

				for k = 0, 15 do
					local x = p.x + k * 60
					areas[k + 1] = {id = 100 + k, attr = 2 ^ k, nw = {x, p.y, p.z + 0.25}, se = {x + 50, p.y + 50, p.z + 3.5}, neZ = p.z + 1.125, swZ = p.z + 2.75, place = k % 3, spots = k == 0 and {{x + 10, p.y + 10, p.z, 1}, {x + 20, p.y + 10, p.z, 2}, {x + 30, p.y + 10, p.z, 4}, {x + 40, p.y + 10, p.z, 8}, {x + 10, p.y + 40, p.z, 5}} or nil}
				end

				areas[17] = {id = 200, attr = 1 + 4 + 8 + 128 + 4096 + 32768, nw = {p.x, p.y + 100, p.z}, se = {p.x + 50, p.y + 150, p.z}, neZ = p.z, swZ = p.z}
				local m, res = rebuild({areas = areas, places = places})
				expect(res.areas).to.equal(17)
				expect(res.spots).to.equal(5)

				for i, a in ipairs(m.areas) do
					local want = areas[i]
					expect(a:GetAttributes()).to.equal(want.attr)
					expect(a:GetPlace() or "").to.equal(want.place and places[want.place] or "")
					expect(a:GetCorner(0).z).to.equal(want.nw[3])
					expect(a:GetCorner(1).z).to.equal(want.neZ)
					expect(a:GetCorner(2).z).to.equal(want.se[3])
					expect(a:GetCorner(3).z).to.equal(want.swZ)
				end

				-- a spot with two flags is found under each
				for flag, n in pairs({[1] = 2, [2] = 1, [4] = 2, [8] = 1}) do expect(#m.areas[1]:GetHidingSpots(flag)).to.equal(n) end
			end
		},
		{
			name = "the counts of a save: a hiding spot with two flags (in cover and a sniper's) is one spot, a ladder two areas share is one ladder",
			func = function()
				local p = place()
				local mesh = ladderMesh(p, {2, 0, 0, 0, 1})
				mesh.areas[1].spots = {{p.x - 50, p.y, p.z, 5}, {p.x - 40, p.y, p.z, 1}}
				local m = rebuild(mesh)
				stub(navmesh, "GetAllNavAreas", function() return m.areas end)
				local c = NavMeshNG.NavSave.RealWorld().counts()
				expect(c.ladders).to.equal(1)
				expect(c.spots).to.equal(2)
			end
		},
		{
			name = "reader: the versions 10 to 16 (what each one adds or drops) give the same areas and ladder, the ladder of the 'down' list of an area too",
			func = function()
				local p = Vector(0, 0, 0)
				local mesh = ladderMesh(p, {2, 0, 0, 0, 1})
				mesh.places = {"Hall"}
				mesh.areas[1].place, mesh.areas[1].attr, mesh.areas[1].links = 1, 4097, {{3}, {}, {4}, {5}}

				for version = 10, 16 do
					local got, why = NR.Parse(navBytes(mesh, version))
					expect(why).to.beNil()
					expect(got.version).to.equal(version)
					expect(#got.areas).to.equal(5)
					expect(got.places[got.areas[1].place]).to.equal("Hall")
					expect(got.areas[1].attr).to.equal(4097)
					expect(table.concat(got.areas[1].out, " ")).to.equal("3 4 5")
					expect(got.areas[1].ladders[1]).to.equal(77) -- up
					expect(got.areas[2].ladders[1]).to.equal(77) -- down
					expect(#got.areas[3].ladders).to.equal(0)
					expect(table.concat(got.ladders[1].slots, " ")).to.equal("2 0 0 0 1")
					expect(got.ladders[1].dir).to.equal(3)
				end
			end
		},
		{
			name = "navmeshng_nav_cleanup keeps the record of the save that made the .nav in use, else the next map start finds the mesh 'foreign' and builds it again (a map that had no .nav: the record has no backup file beside it)",
			func = function()
				local NS, now = NavMeshNG.NavSnap, os.time()
				local nav, dir = navBytes({areas = {}}, 16), NavMeshNG.NavSave.BACKUP_DIR
				local json = util.TableToJSON({format = 1, kind = "created", map = "t05_unit", stamp = "20260101-000000", saved = {sha256 = util.SHA256(nav), areas = 9}, mapHash = "aa"})
				local disk = {[dir .. "/t05_unit_20260101-000000.json"] = json}

				local function verdict()
					local W = {read = function(path) return disk[path] end, unjson = util.JSONToTable, find = function() local l = {} for path in pairs(disk) do l[#l + 1] = string.match(path, "[^/]+$") end return l end}
					local saved, maps = NS.SavedHashes("t05_unit", W)

					return NS.Judge({map = "t05_unit", nav = nav, saved = saved, savedMaps = maps, mapHash = "aa"}).verdict
				end

				expect(verdict()).to.equal("ours_saved")
				local files = {}

				for path, s in pairs(disk) do files[#files + 1] = {path = path, time = now - 40 * 86400, size = #s} end

				for _, f in ipairs(NavMeshNG.NavMem.CleanupPlan(files, now, {days = 30, keepBackups = 3}).delete) do disk[f.path] = nil end

				expect(verdict()).to.equal("ours_saved")
			end
		}
	}
})
