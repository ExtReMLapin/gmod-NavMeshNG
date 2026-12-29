-- CARRY THE LOADED MESH'S HUMAN DATA OVER TO OUR MESH (agent fmatrix, 2026-11-27 places, NM-4 mapper marks, NM-5 ladders).
-- `navmeshng_nav_prepare generate replace` empties the loaded mesh (NG.ToNavMesh: navmesh.Reset) and builds ours from the floor: what a person or the engine put on the old areas that
-- the floor does not show is lost. Three things can be put back from Lua, because they are tied to a PLACE, not to the shape of an area:
--   * the place names (SetPlace: "Bridge", "Hall"... the names the CS bots and nav_edit show; the engine's Place directory keeps the names)
--   * the mapper's marks (nav_mark: AVOID, DONT_HIDE, WALK, RUN, STOP, STAND, TRANSIENT, NO_HOSTAGES: NC.MAPPER; PRECISE and NO_JUMP, NC.SHARED, only from a mesh that is not ours). The generator's own bits (CROUCH,
--     JUMP, STAIRS, CLIFF, OBSTACLE_TOP) describe the shape of the OLD area and are not carried: our generator computes its own (navmeshng_navgen_attributes)
--   * the nav ladders (CNavLadder: its top, bottom, width and wall normal), re-made and joined to our nearest areas; a ladder our own pass already made (sv_navladder.lua,
--     or the soldier's ladder pass when ours is off) is not made twice
-- A new area takes the place and the marks of the old area under its centre (inside its XY rectangle, height within NC.Z_TOL). Behind navmeshng_navgen_carry (default 1: it only acts when
-- OUR mesh replaces a loaded one, so an engine mesh is never touched, and it gives back data the replacement destroyed).
--   NC.Take(areas, ours) -> snap              the old mesh (ours: our generator made it), plain numbers, BEFORE navmesh.Reset (only areas with a place or a mark, and the ladders)
--   NC.OnOurGrid(areas) -> true | false        the mesh is one of our generator by its corners, whatever the records say
--   NC.Match(snap, x, y, z) -> rec | nil      pure: the old record under a point
--   NC.GiveAreas(snap, areas) -> {places, marks}, added       SetPlace / AddAttributes on the new areas; added = {[area id] = the NC.SHARED marks it did not have} (NP.SaveCache leaves them out)
--   NC.GiveLadders(snap, opt) -> {made, skipped, unjoined (made, with no area at one end)}    the ladders, after the areas exist and after the ladder pass (opt.have: the ladders it made; nil: read from the mesh, a walk over every area)
--   NC.Index(snap)                            pure: builds the bucket grid of the records (NC.Match does it when needed)

NavMeshNG = NavMeshNG or {}

local NC = {}
NavMeshNG.NavCarry = NC

NavMeshNG.AddCvar("navmeshng_navgen_carry", "1", "NAV-PARITY NM-3/4/5: 1 = when OUR generator replaces a loaded mesh (navmeshng_nav_prepare generate replace, the Navigation window), the place names, the mapper's marks (avoid, don't hide, walk, run, stop...) and the nav ladders of the old mesh are put back on our areas at the same spots; 0 = they are lost (our mesh has none)")

NC.CELL = 256 -- side of a bucket of the record grid
NC.Z_TOL = 40 -- a new area's centre must be within this height of the old area's floor
NC.LADDER_SAME = 48 -- a ladder whose top and bottom are both this near an existing one is the same ladder

NC.MAPPER = 16 + 32 + 64 + 128 + 256 + 512 + 1024 + 2048
NC.SHARED = 4 + 8 -- PRECISE and NO_JUMP: a mapper sets them, the generator too (NG.ATTR), and nothing tells his from its own on a mesh it made

local function key(cx, cy)
	return cx * 65536 + cy
end

function NC.Index(snap)
	local grid = {}

	for i, r in ipairs(snap.areas) do
		for cx = math.floor(r.x0 / NC.CELL), math.floor(r.x1 / NC.CELL) do
			for cy = math.floor(r.y0 / NC.CELL), math.floor(r.y1 / NC.CELL) do
				local k = key(cx, cy)
				grid[k] = grid[k] or {}
				grid[k][#grid[k] + 1] = i
			end
		end
	end

	snap.grid = grid

	return grid
end

function NC.Match(snap, x, y, z)
	local grid = snap.grid or NC.Index(snap)
	local list = grid[key(math.floor(x / NC.CELL), math.floor(y / NC.CELL))]

	if not list then return nil end

	local best, bestDz

	for _, i in ipairs(list) do
		local r = snap.areas[i]

		if x >= r.x0 and x <= r.x1 and y >= r.y0 and y <= r.y1 and z >= r.zlo - NC.Z_TOL and z <= r.zhi + NC.Z_TOL then
			local dz = math.abs(z - (r.zlo + r.zhi) * 0.5)

			if not bestDz or dz < bestDz then best, bestDz = r, dz end
		end
	end

	return best
end

-- the point of an old area nearest to an end of a ladder: its centre can be a room away
local function endAt(a, p)
	if not IsValid(a) then return nil end

	local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)

	return Vector(math.Clamp(p.x, nw.x, se.x), math.Clamp(p.y, nw.y, se.y), math.Clamp(p.z, math.min(nw.z, ne.z, se.z, sw.z), math.max(nw.z, ne.z, se.z, sw.z)))
end

-- did our generator make this mesh, although no record says so (a .nav copied from another server, or shipped in an addon)? The corners tell: 70 to 90 % of ours are on whole or half cells (8 meshes measured),
-- 9 % at most of those of the engine, on multiples of 25 (20 meshes). At most 1000 areas are looked at
function NC.OnOurGrid(areas)
	local half = NavMeshNG.NavPrep.FINE_CELL / 2 -- the coarse cell is twice the fine one: its halves are among these
	local on, all = 0, 0

	for i = 1, #areas, math.max(1, math.ceil(#areas / 1000)) do
		for k = 0, 2, 2 do
			local x, y = areas[i]:GetCorner(k):Unpack()
			if math.abs(x / half - math.Round(x / half)) < 0.005 then on = on + 1 end
			if math.abs(y / half - math.Round(y / half)) < 0.005 then on = on + 1 end
			all = all + 2
		end
	end

	return on > all / 2
end

function NC.Take(areas, ours)
	local mask = ours and NC.MAPPER or NC.MAPPER + NC.SHARED
	local snap = {areas = {}, ladders = {}}
	local seen = {}

	for _, a in ipairs(areas) do
		local place = a:GetPlace() or ""
		local marks = bit.band(a:GetAttributes() or 0, mask)

		if place ~= "" or marks ~= 0 then
			local nw, se = a:GetCorner(0), a:GetCorner(2)
			local ne, sw = a:GetCorner(1), a:GetCorner(3)
			snap.areas[#snap.areas + 1] = {x0 = nw.x, y0 = nw.y, x1 = se.x, y1 = se.y, zlo = math.min(nw.z, ne.z, se.z, sw.z), zhi = math.max(nw.z, ne.z, se.z, sw.z), place = place, marks = marks}
		end

		for _, l in ipairs(a:GetLadders() or {}) do
			local id = l:GetID()

			if not seen[id] then
				seen[id] = true
				local top, bottom = l:GetTopForwardArea() or l:GetTopLeftArea() or l:GetTopRightArea() or l:GetTopBehindArea(), l:GetBottomArea()
				snap.ladders[#snap.ladders + 1] = {top = l:GetTop(), bottom = l:GetBottom(), width = l:GetWidth(), normal = l:GetNormal(),
					topAt = endAt(top, l:GetTop()), bottomAt = endAt(bottom, l:GetBottom())}
			end
		end
	end

	return snap
end

function NC.GiveAreas(snap, areas)
	local r, added = {places = 0, marks = 0}, {}

	if #snap.areas == 0 then return r, added end

	for _, a in ipairs(areas) do
		if IsValid(a) then
			local c = a:GetCenter()
			local rec = NC.Match(snap, c.x, c.y, c.z)

			if rec then
				if rec.place ~= "" then
					a:SetPlace(rec.place)
					r.places = r.places + 1
				end

				local shared = bit.band(rec.marks, NC.SHARED)

				if shared ~= 0 then
					shared = bit.band(shared, bit.bnot(a:GetAttributes()))
					if shared ~= 0 then added[a:GetID()] = shared end
				end

				if rec.marks ~= 0 then
					a:AddAttributes(rec.marks)
					r.marks = r.marks + 1
				end
			end
		end
	end

	return r, added
end

-- the ladders that exist now
local function existing()
	local list = {}

	for i, l in ipairs(NavMeshNG.Require("NavLadder").Placed()) do
		list[i] = {top = l:GetTop(), bottom = l:GetBottom(), normal = l:GetNormal(), width = l:GetWidth()}
	end

	return list
end

local function plain(l)
	return {x = l.top.x, y = l.top.y, width = l.width, nx = l.normal.x, ny = l.normal.y, bottom = {l.bottom.x, l.bottom.y, l.bottom.z}, top = {l.top.x, l.top.y, l.top.z}}
end

-- pure: is ladder `l` already among `have`: both ends near, or (with the normals) the same wall over the same heights: the engine and our pass do not end a ladder at the same height
function NC.SameLadder(l, have)
	for _, h in ipairs(have) do
		if h.top:Distance(l.top) <= NC.LADDER_SAME and h.bottom:Distance(l.bottom) <= NC.LADDER_SAME then return true end
		if l.normal and h.normal and NavMeshNG.Require("NavLadder").Same(plain(l), plain(h)) then return true end
	end

	return false
end

-- our area at an end: where the old one was, else beside the ladder
local function areaAt(old, beside)
	local NL = NavMeshNG.Require("NavLadder")

	return old and NL.AreaAt(old:Unpack()) or NL.AreaAt(beside:Unpack())
end

function NC.GiveLadders(snap, opt)
	local r = {made = 0, skipped = 0, unjoined = 0}

	if #snap.ladders == 0 then return r end

	local have = opt and opt.have or existing()
	local yield = opt and opt.yield

	for _, l in ipairs(snap.ladders) do
		if NC.SameLadder(l, have) then
			r.skipped = r.skipped + 1
		else
			local over = l.top - l.normal * 24
			local top, bottom = areaAt(l.topAt, over), areaAt(l.bottomAt, l.bottom + l.normal * 24)

			if top == bottom then top = nil end -- one floor at both ends: that is no way up

			-- one that no area holds would stay in the engine, and in the file, for ever
			local lad = (top or bottom) and NavMeshNG.Require("NavLadder").Create(l.top, l.bottom, l.width, l.normal)

			if lad then
				r.made = r.made + 1
				have[#have + 1] = {top = l.top, bottom = l.bottom, normal = l.normal, width = l.width}
				NavMeshNG.Require("NavLadder").Join(lad, bottom, top)

				if top then NavMeshNG.Bridge.LadderLanding(lad:GetID(), top:GetClosestPointOnArea(over)) end
				if not (top and bottom) then r.unjoined = r.unjoined + 1 end
			end
		end

		if yield then yield() end
	end

	return r
end

return NC
