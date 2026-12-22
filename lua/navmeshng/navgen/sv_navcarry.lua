-- CARRY THE LOADED MESH'S HUMAN DATA OVER TO OUR MESH (agent fmatrix, 2026-11-27 places, NM-4 mapper marks, NM-5 ladders).
-- `navmeshng_nav_prepare generate replace` empties the loaded mesh (NG.ToNavMesh: navmesh.Reset) and builds ours from the floor: what a person or the engine put on the old areas that
-- the floor does not show is lost. Three things can be put back from Lua, because they are tied to a PLACE, not to the shape of an area:
--   * the place names (SetPlace: "Bridge", "Hall"... the names the CS bots and nav_edit show; the engine's Place directory keeps the names)
--   * the mapper's marks (nav_mark: AVOID, DONT_HIDE, WALK, RUN, STOP, PRECISE, NO_JUMP, STAND, TRANSIENT, NO_HOSTAGES: NavMeshNG.NavParity.MAPPER_BITS). The generator's own bits (CROUCH,
--     JUMP, STAIRS, CLIFF, OBSTACLE_TOP) describe the shape of the OLD area and are not carried: our generator computes its own (navmeshng_navgen_attributes)
--   * the nav ladders (CNavLadder: its top, bottom, width and wall normal), re-made and joined to our nearest areas; a ladder our own pass already made (sv_navladder.lua,
--     or the soldier's ladder pass when ours is off) is not made twice
-- A new area takes the place and the marks of the old area under its centre (inside its XY rectangle, height within NC.Z_TOL). Behind navmeshng_navgen_carry (default 1: it only acts when
-- OUR mesh replaces a loaded one, so an engine mesh is never touched, and it gives back data the replacement destroyed).
--   NC.Take(areas) -> snap                    the old mesh, plain numbers, BEFORE navmesh.Reset (only areas with a place or a mark, and the ladders)
--   NC.Match(snap, x, y, z) -> rec | nil      pure: the old record under a point
--   NC.GiveAreas(snap, areas) -> {places, marks}       SetPlace / AddAttributes on the new areas
--   NC.GiveLadders(snap, opt) -> {made, skipped}    the ladders, after the areas exist and after the ladder pass (opt.have: the ladders it made; nil: read from the mesh, a walk over every area)
--   NC.Index(snap)                            pure: builds the bucket grid of the records (NC.Match does it when needed)

NavMeshNG = NavMeshNG or {}

local NC = {}
NavMeshNG.NavCarry = NC

NavMeshNG.AddCvar("navmeshng_navgen_carry", "1", "NAV-PARITY NM-3/4/5: 1 = when OUR generator replaces a loaded mesh (navmeshng_nav_prepare generate replace, the Navigation window), the place names, the mapper's marks (avoid, don't hide, walk, run, stop...) and the nav ladders of the old mesh are put back on our areas at the same spots; 0 = they are lost (our mesh has none)")

NC.CELL = 256 -- side of a bucket of the record grid
NC.Z_TOL = 40 -- a new area's centre must be within this height of the old area's floor
NC.LADDER_SAME = 48 -- a ladder whose top and bottom are both this near an existing one is the same ladder

local MAPPER = 4 + 8 + 16 + 32 + 64 + 128 + 256 + 512 + 1024 + 2048 -- NavMeshNG.NavParity.MAPPER_BITS (copied: this file may load first)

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

function NC.Take(areas)
	local snap = {areas = {}, ladders = {}}
	local seen = {}

	for _, a in ipairs(areas) do
		local place = a:GetPlace() or ""
		local marks = bit.band(a:GetAttributes() or 0, MAPPER)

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
					topAt = IsValid(top) and top:GetCenter() or nil, bottomAt = IsValid(bottom) and bottom:GetCenter() or nil}
			end
		end
	end

	return snap
end

function NC.GiveAreas(snap, areas)
	local r = {places = 0, marks = 0}

	if #snap.areas == 0 then return r end

	for _, a in ipairs(areas) do
		if IsValid(a) then
			local c = a:GetCenter()
			local rec = NC.Match(snap, c.x, c.y, c.z)

			if rec then
				if rec.place ~= "" then
					a:SetPlace(rec.place)
					r.places = r.places + 1
				end

				if rec.marks ~= 0 then
					a:AddAttributes(rec.marks)
					r.marks = r.marks + 1
				end
			end
		end
	end

	return r
end

-- the ladders that exist now
local function existing()
	local list, seen = {}, {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, l in ipairs(a:GetLadders() or {}) do
			if not seen[l:GetID()] then
				seen[l:GetID()] = true
				list[#list + 1] = {top = l:GetTop(), bottom = l:GetBottom(), normal = l:GetNormal()}
			end
		end
	end

	return list
end

local function plain(l)
	return {x = l.top.x, y = l.top.y, nx = l.normal.x, ny = l.normal.y, bottom = {l.bottom.x, l.bottom.y, l.bottom.z}, top = {l.top.x, l.top.y, l.top.z}}
end

-- pure: is ladder `l` already among `have`: both ends near, or (with the normals) the same wall over the same heights: the engine and our pass do not end a ladder at the same height
function NC.SameLadder(l, have)
	for _, h in ipairs(have) do
		if h.top:Distance(l.top) <= NC.LADDER_SAME and h.bottom:Distance(l.bottom) <= NC.LADDER_SAME then return true end
		if l.normal and h.normal and NavMeshNG.Require("NavLadder").Same(plain(l), plain(h)) then return true end
	end

	return false
end

local function nearest(pos)
	return pos and navmesh.GetNearestNavArea(pos, false, 200, false, false) or nil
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
			local lad = NavMeshNG.Require("NavLadder").Create(l.top, l.bottom, l.width, l.normal)

			if lad then
				r.made = r.made + 1
				have[#have + 1] = {top = l.top, bottom = l.bottom, normal = l.normal}
				local top = nearest(l.topAt or (l.top - l.normal * 24))
				local bottom = nearest(l.bottomAt or (l.bottom + l.normal * 24))

				if IsValid(top) then
					lad:SetTopForwardArea(top)
					lad:ConnectTo(top)
					top:ConnectTo(lad)
				end

				if IsValid(bottom) then
					lad:SetBottomArea(bottom)
					lad:ConnectTo(bottom)
					bottom:ConnectTo(lad)
				end

				if not (IsValid(top) and IsValid(bottom)) then r.unjoined = r.unjoined + 1 end
			end
		end

		if yield then yield() end
	end

	return r
end

return NC
