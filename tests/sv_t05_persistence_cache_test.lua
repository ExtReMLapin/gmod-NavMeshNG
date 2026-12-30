-- PERSISTENCE, the cache (t05, 2026-12-22): data/navmeshng_nav/<map>_cache.json holds the corners, the links, the attributes and the climb links of a generated mesh. The ladders, the places and the hiding
-- spots are NOT in it: they must come back another way at each read. What the reading gives is compared on REAL engine areas (tests/sv_navcache_generate_test.lua compares the tables only).
-- GLuaTest format, server realm, one frame. The live mesh is not touched. The whole real map is in tests/jobs/t05_persistence_job.lua.

local NP, NL, NC
local MAP = "t05_unit_cache"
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

	return Vector(-7000 + (column % 5) * 1400, -14000 + math.floor(column / 5) * 1400, 9000)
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


local function area(p, x, z, attr, w)
	local a = navmesh.CreateNavArea(p + Vector(x, 0, z), p + Vector(x + (w or 50), 50, z))
	a:SetAttributes(attr or 0)

	return a
end

-- the mesh the code sees: `old` until it is emptied (navmesh.Reset), then what was made since
local function mesh(m, old)
	local base = #m.areas
	local first = m.resets

	stub(navmesh, "GetAllNavAreas", function()
		if m.resets == first then return old end

		local list = {}

		for i = base + 1, #m.areas do list[#list + 1] = m.areas[i] end

		return list
	end)
	stub(navmesh, "GetNavAreaCount", function() return #navmesh.GetAllNavAreas() end)
end

local function save(list, extra)
	stub(navmesh, "GetAllNavAreas", function() return list end)
	local sig = NP.CacheSig({map = MAP, bsp = 4242, cell = 13})
	undo[#undo + 1] = function() file.Delete(NP.CachePath(MAP)) end
	local path, n = NP.SaveCache(sig, extra)
	expect(path).to.equal(NP.CachePath(MAP))
	expect(n).to.equal(#list)

	local snap, why = NP.ReadCache(NP.CacheSig({map = MAP, bsp = 4242, cell = 13}))
	expect(why).to.beNil()

	return snap
end

-- the areas that were saved are still in the engine (they go at the end of the frame), a ladder would find them: the mesh of the file is laid down 300 u beside them
local function aside(snap)
	for _, a in ipairs(snap.areas) do for k = 2, 11, 3 do a.c[k] = a.c[k] + 300 end end

	return Vector(0, 300, 0)
end

local function ladderAt(p)
	return {kind = "brush", x = p.x + 55, y = p.y + 25, nx = -1, ny = 0, width = 24, sx = p.x + 37, sy = p.y + 25, bottom = {p.x + 37, p.y + 25, p.z}, top = {p.x + 75, p.y + 25, p.z + 200}}
end

local FOUND = {usable = 1, refused = 0, entities = 1, brushes = 0, why = {}}

return ({
	groupName = "t05 persistence: the mesh read back from the cache, on engine areas",
	beforeEach = function()
		NP, NL, NC = NavMeshNG.NavPrep, NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavCarry")
	end,
	afterEach = cleanUp,
	cases = {
		{
			name = "the areas come back with the same corners (to the engine's float), the same attributes (crouch, stairs, precise, no jump, cliff) and the same links, the one-way ones one-way",
			func = function()
				local m, p = watchEngine(), place()
				local attrs = {1, 4096, 4, 8, 32768, 1 + 4 + 8 + 4096 + 32768, 0}
				local old = {}

				for i, at in ipairs(attrs) do
					old[i] = area(p, i * 50, i * 7.3, at)

					for k = 0, 3 do old[i]:SetCorner(k, old[i]:GetCorner(k) + Vector(0, 0, k * 1.1)) end
				end

				for i = 1, #old - 1 do old[i]:ConnectTo(old[i + 1]) end

				old[3]:ConnectTo(old[2]) -- the only way back
				local snap = save(old)
				mesh(m, old)
				local r = NP.GenerateFromCache({replace = true, hiding = false, carry = false}, snap)
				local new = navmesh.GetAllNavAreas()
				expect(r.created).to.equal(#old)
				expect(r.links).to.equal(#old)

				for i, a in ipairs(new) do
					expect(a:GetID()).notTo.equal(old[i]:GetID())
					expect(a:GetAttributes()).to.equal(attrs[i])

					for k = 0, 3 do expect(a:GetCorner(k):Distance(old[i]:GetCorner(k))).to.equal(0) end

					for j, b in ipairs(new) do
						if i ~= j then expect(a:IsConnected(b)).to.equal(old[i]:IsConnected(old[j])) end
					end
				end
			end
		},
		{
			name = "the file keeps no ladder: a mesh read by `generate replace` gets the ladders of the map again, joined at both ends",
			func = function()
				local m, p = watchEngine(), place()
				local old = {area(p, 0, 0), area(p, 60, 200)}
				local snap = save(old)
				local by = aside(snap)
				stub(NL, "Find", function() return {ladderAt(p + by)}, FOUND end)
				mesh(m, old)
				local r = NP.GenerateFromCache({replace = true, hiding = false, carry = false}, snap)
				local new = navmesh.GetAllNavAreas()
				expect(r.ladders.made).to.equal(1)
				expect(#m.ladders).to.equal(1)
				expect(idOf(m.ladders[1]:GetBottomArea())).to.equal(new[1]:GetID())
				expect(idOf(m.ladders[1]:GetTopForwardArea())).to.equal(new[2]:GetID())
				expect(holds(new[1]:GetLaddersAtSide(0), m.ladders[1])).to.equal(1)
				expect(holds(new[2]:GetLaddersAtSide(1), m.ladders[1])).to.equal(1)
			end
		},
		{
			name = "the same for the cache of the map start (navmeshng_nav_cache: NP.LoadCache), and none with navmeshng_navgen_ladders 0",
			func = function()
				for _, on in ipairs({1, 0}) do
					local m, p = watchEngine(), place()
					setCvar("navmeshng_navgen_ladders", on)
					local snap = save({area(p, 0, 0), area(p, 60, 200)})
					local by = aside(snap)
					stub(NP, "ReadCache", function() return snap end)
					stub(NL, "Find", function() return {ladderAt(p + by)}, FOUND end)
					stub(NavMeshNG.Require("NavHiding"), "Schedule", function() end)
					local before = #m.areas
					stub(navmesh, "GetNavAreaCount", function() return #m.areas - before end)
					expect(NP.LoadCache(NP.CacheSig({map = MAP, bsp = 4242, cell = 13}))).to.equal(2)
					expect(#m.ladders).to.equal(on)

					if on == 1 then expect(idOf(m.ladders[1]:GetBottomArea())).to.equal(m.areas[before + 1]:GetID()) end

					cleanUp()
				end
			end
		},
		{
			name = "the place names, the mapper's marks and a hand-made ladder of the loaded mesh are carried onto a mesh read from the cache, as onto a built one",
			func = function()
				local m, p = watchEngine(), place()
				local snap = save({area(p, 0, 0), area(p, 60, 200)})
				local by = aside(snap)
				-- the loaded mesh, where the one of the file will be
				local q = p + by
				local lad = {GetID = function() return 1 end, GetTop = function() return q + Vector(55, 25, 200) end, GetBottom = function() return q + Vector(55, 25, 0) end, GetWidth = function() return 24 end,
					GetNormal = function() return Vector(-1, 0, 0) end, GetTopForwardArea = function() end, GetTopLeftArea = function() end, GetTopRightArea = function() end, GetTopBehindArea = function() end, GetBottomArea = function() end}
				local old = {}

				for i, o in ipairs({{0, 0, 128, ""}, {60, 200, 0, "Roof"}}) do
					local c = {[0] = q + Vector(o[1], 0, o[2]), q + Vector(o[1] + 50, 0, o[2]), q + Vector(o[1] + 50, 50, o[2]), q + Vector(o[1], 50, o[2])}
					old[i] = {GetPlace = function() return o[4] end, GetAttributes = function() return o[3] end, GetCorner = function(_, k) return c[k] end, GetLadders = function() return {lad} end}
				end

				stub(NL, "Find", function() return {}, {usable = 0, refused = 0, entities = 0, brushes = 0, why = {}} end) -- the map itself has none: only the loaded mesh knows it
				mesh(m, old)
				stub(NP, "MeshSource", function() return "engine" end)
				local r = NP.GenerateFromCache({replace = true, hiding = false}, snap)
				local new = navmesh.GetAllNavAreas()
				expect(#new).to.equal(2)
				expect(new[1]:GetAttributes()).to.equal(128)
				expect(new[2]:GetPlace()).to.equal("Roof")
				expect(r.carry.ladders.made).to.equal(1)
				expect(#m.ladders).to.equal(1)
				expect(holds(new[1]:GetLaddersAtSide(0), m.ladders[1])).to.equal(1)
				expect(holds(new[2]:GetLaddersAtSide(1), m.ladders[1])).to.equal(1)
			end
		},
		{
			name = "a mark that was carried is not baked in the cache: once the person takes it off the loaded mesh, the mesh read from the cache does not bring it back",
			func = function()
				local m, p = watchEngine(), place()
				-- the first generation: the loaded mesh has an AVOID mark, ours gets it, then the file is written (NP.Start writes it at the end of the run)
				local new = {area(p, 0, 0)}
				NC.GiveAreas(NC.Take({area(p, 0, 0, 128)}), new)
				expect(new[1]:GetAttributes()).to.equal(128)
				local snap = save(new)
				-- the next one, on the same map: no mark any more
				mesh(m, {area(p, 0, 0, 0)})
				NP.GenerateFromCache({replace = true, hiding = false}, snap)
				expect(#navmesh.GetAllNavAreas()).to.equal(1)
				expect(navmesh.GetAllNavAreas()[1]:GetAttributes()).to.equal(0)
			end
		},
		{
			name = "PRECISE and NO_JUMP: those the generator put stay in the cache, those carried from a mesh that is not ours do not; NP.Start hands them from the generation to the cache",
			func = function()
				watchEngine()
				local p = place()
				local new = {area(p, 0, 0, 8), area(p, 60, 0, 0)}
				local _, added = NC.GiveAreas(NC.Take({area(p, 0, 0, 4 + 8), area(p, 60, 0, 8 + 128)}), new)
				expect(new[1]:GetAttributes()).to.equal(4 + 8)
				expect(new[2]:GetAttributes()).to.equal(8 + 128)
				local snap = save(new, {carried = added})
				expect(snap.areas[1].attr).to.equal(8)
				expect(snap.areas[2].attr).to.equal(0)

				local fallback, given = NavMeshNG.Bridge.Fallback(), nil
				local was = {fallback.builtFor, fallback.lastBuild, NP.last}
				undo[#undo + 1] = function() fallback.builtFor, fallback.lastBuild, NP.last = was[1], was[2], was[3] end
				stub(NP, "SaveCache", function(_, extra) given = extra return "path", 1 end)
				stub(NavMeshNG.NavWave, "OnGenerated", function() end)
				expect(NP.Start({cell = 26, cacheWrite = true}, function() end)).to.beTrue()
				NP.finishJob({areas = 1, seconds = 0.5, cell = 26, ladders = {made = 0}, carriedMarks = added}, nil)
				expect(given.carried).to.equal(added)
			end
		},
		{
			name = "a map updated with a .bsp of the SAME size: the boot check says so (stale_map, the hash of the geometry), and the cache of the old map must not be what replaces the mesh",
			func = function()
				local NSn = NavMeshNG.NavSnap
				local hash = string.rep("a", 64)
				stub(NSn, "MapHash", function() return hash end)
				local old = NP.CacheSig({cell = 13})
				hash = string.rep("b", 64)
				local judged = NSn.Judge({map = "x", nav = "n", saved = {util.SHA256("n")}, savedMaps = {[util.SHA256("n")] = {string.rep("a", 64)}}, mapHash = hash})
				expect(judged.verdict).to.equal("stale_map")
				expect((NP.SigEqual(old, NP.CacheSig({cell = 13})))).to.beFalse()
			end
		},
		{
			name = "every navmeshng_nav* convar is in the signature of the cache, or is known here not to change what the file holds (a new option that is forgotten gives an old mesh)",
			func = function()
				local outside = {
					navmeshng_navgen_carry = "read again at each generation",					navmeshng_navgen_blocked_slice = "the blocked marks, not in the file", navmeshng_navgen_func_nav = "marks put back after each read", navmeshng_navgen_hiding_spots = "computed after each read",
					navmeshng_nav_cache = "is there a cache", navmeshng_nav_cache_generate = "is there a cache",
					navmeshng_nav_check = "a console line about a loaded mesh", navmeshng_navrepair = "loaded meshes of others only", navmeshng_navrepair_keep_cuts = "loaded meshes of others only", navmeshng_navrepair_stairgap = "loaded meshes of others only",
					navmeshng_nav_cleanup_days = "the old files", navmeshng_nav_keep_backups = "the old files", navmeshng_nav_save_allowed = "the command that saves",
					navmeshng_navprep_ms_per_frame = "how fast, not what", navmeshng_navprep_idle_ms_per_frame = "how fast, not what", navmeshng_navprep_keep_awake = "how fast, not what",
					navmeshng_navboot = "when a mesh is made", navmeshng_navboot_save = "is it written to maps/", navmeshng_navboot_progress = "who is told", navmeshng_navboot_server_only = "who may ask",
					navmeshng_navshow = "a drawing", navmeshng_navshow_radius = "a drawing", navmeshng_navshow_max_draw = "a drawing", navmeshng_navshow_lift = "a drawing", navmeshng_navshow_fast = "a drawing", navmeshng_navwave = "a drawing"
				}
				stub(NavMeshNG, "ReadyInfo", function() return nil end) -- the switches of what changes while one plays: the live mesh is left alone
				local base, seen, missing = NP.CacheSig({map = MAP, bsp = 1, cell = 13}), 0, {}

				for _, row in ipairs(NavMeshNG.CONVARS) do
					local name = row[1]

					if string.StartWith(name, "navmeshng_nav") and not outside[name] then
						seen = seen + 1
						local c = GetConVar(name)
						local was = c:GetString()
						c:SetString(name == "navmeshng_navgen_decomp" and (was == "greedy" and "best" or "greedy") or tonumber(was) == 0 and "1" or "0")
						local same = NP.SigEqual(base, NP.CacheSig({map = MAP, bsp = 1, cell = 13}))
						c:SetString(was)

						if same then missing[#missing + 1] = name end
					end
				end

				expect(table.concat(missing, " ")).to.equal("")
				expect(seen >= 30).to.beTrue()
			end
		}
	}
})
