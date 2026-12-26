-- THE MOVING PIECES ONE WALKS ON (2026-12-25): folding stairs, a drawbridge, a hatch. A door that opens is neither wall nor floor for the generator, and so is what it carries: the folding stairs of
-- gm_lakeview had no area, and a path went 4 582 u round to come 320 u away. The owner's rule: the mesh always has this floor, whatever the position of the piece, and nobody here says whether it can be
-- walked NOW: the addon that sends somebody there looks (or marks the area with CNavArea:MarkAsBlocked, which the engine's paths avoid).
-- Nothing is moved: the shape of the piece is read in the map file (its brushes) and set down in the two positions of its door by calculation. A position counts when a body crosses the void on it from one
-- floor to another; there the generator's world seam W has one more floor, and the areas and the links come out like those of any floor.
-- A gap narrower than a body between the piece and the floor (14 u at the foot of those stairs) stops nobody: the floor goes on over it (NW.LIP on each side).
-- Not here: lifts and trains (the way is not there, it carries you), a locked door (it stays the wall it is).
--   NW.Find(W, opt) -> list, stats     the pieces that are a way: {name, class, solids}; stats = {pieces (that move and are large enough), ways, why (the map file could not be read)}; opt.yield
--   NW.Shapes(opt) -> list, stats      every moving piece in both positions, a way or not: for who has the mesh to tell them apart (sv_roomscan.lua)
--   NW.World(W, list) -> W             the same world with the floor of these pieces
--   NW.Poses(ent) -> {{pos, ang}, {pos, ang}}, or {}          the two positions of a door that opens
--   NW.Place(brushes, pos, ang) -> solids                     brushes = {{{nx, ny, nz, d}...}...} (NavBsp.ModelBrushes) set down in the world
--   NW.Floor(solids, x, y, top, bottom) -> z | nil            what a line down finds first, when it is a floor
--   NW.Crosses(solids, W) -> bool                             is it a way?
--   NW.Wanted()                                               the switch navmeshng_navgen_walkways
-- Test seams: NW.State.Pieces() -> {{name, class, poses, parts = {{model, pos, ang}}}}, NW.State.Brushes(models, opt) -> {[model] = brushes} | nil, why

NavMeshNG = NavMeshNG or {}

local NW = {}
NavMeshNG.NavWalkway = NW

NavMeshNG.AddCvar("navmeshng_navgen_walkways", "1", "1 (default) = the moving pieces one can walk on (folding stairs, a drawbridge, a hatch) get their floor in the mesh, in the position where they are a way, wherever they are during the generation; whether they can be walked at a given moment is for the addon that uses the mesh to ask. 0 = they have no area")

NW.CELL = 13 -- u: the grid of the generator
NW.STEP = 18
NW.SLOPE = 0.7 -- nav_slope_limit
NW.WIDE = 26 -- u: the body
NW.LIP = 12.9 -- u: just under a cell: a gap wider than twice this is a gap
NW.State = {}

local abs, max, min, floor, huge = math.abs, math.max, math.min, math.floor, math.huge
local SLIDES = {func_door = true, func_movelinear = true}
local CARRIED = {func_brush = true, func_wall = true, func_door = true, func_door_rotating = true, func_movelinear = true}

function NW.Wanted()
	return NavMeshNG.Cvar("navmeshng_navgen_walkways") == 1
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Pure

function NW.Poses(ent)
	local class = ent:GetClass()

	if ent:GetInternalVariable("m_bLocked") == true then return {} end

	if class == "func_door_rotating" then
		local a, b = ent:GetInternalVariable("m_vecAngle1"), ent:GetInternalVariable("m_vecAngle2")

		if not (a and b) then return {} end

		-- saved as angles, read as a vector
		return {{pos = ent:GetPos(), ang = Angle(a[1], a[2], a[3])}, {pos = ent:GetPos(), ang = Angle(b[1], b[2], b[3])}}
	end

	if not SLIDES[class] then return {} end

	local a, b = ent:GetInternalVariable("m_vecPosition1"), ent:GetInternalVariable("m_vecPosition2")

	if not (a and b) or abs(a.z - b.z) > NW.STEP then return {} end

	local ang = ent.GetAngles and ent:GetAngles() or Angle(0, 0, 0)

	return {{pos = a, ang = ang}, {pos = b, ang = ang}}
end

-- the box of a brush around its model's origin, from its axial planes (the compiler gives them to every brush)
local function localBox(brush)
	local b = {-huge, -huge, -huge, huge, huge, huge}

	for _, p in ipairs(brush) do
		for axis = 1, 3 do
			if p[axis] > 0.999 then b[axis + 3] = min(b[axis + 3], p[4]) elseif p[axis] < -0.999 then b[axis] = max(b[axis], -p[4]) end
		end
	end

	return b
end

function NW.Place(brushes, pos, ang)
	local solids = {}

	for _, brush in ipairs(brushes) do
		local s = {x0 = huge, y0 = huge, z0 = huge, x1 = -huge, y1 = -huge, z1 = -huge}

		for i, p in ipairs(brush) do
			local n = Vector(p[1], p[2], p[3])
			n:Rotate(ang)
			s[i] = {n.x, n.y, n.z, p[4] + n:Dot(pos)}
		end

		local b = localBox(brush)

		for i = 0, 7 do
			local c = LocalToWorld(Vector(b[i % 2 * 3 + 1], b[floor(i / 2) % 2 * 3 + 2], b[floor(i / 4) * 3 + 3]), Angle(0, 0, 0), pos, ang)
			s.x0, s.y0, s.z0 = min(s.x0, c.x), min(s.y0, c.y), min(s.z0, c.z)
			s.x1, s.y1, s.z1 = max(s.x1, c.x), max(s.y1, c.y), max(s.z1, c.z)
		end

		solids[#solids + 1] = s
	end

	return solids
end

function NW.Floor(solids, x, y, top, bottom)
	local best, slope

	for _, s in ipairs(solids) do
		if x >= s.x0 and x <= s.x1 and y >= s.y0 and y <= s.y1 and s.z0 <= top and s.z1 >= bottom then
			local hi, lo, nz, out = huge, -huge, 0, false

			for i = 1, #s do
				local p = s[i]
				local rest = p[4] - p[1] * x - p[2] * y

				if p[3] > 1e-4 then
					if rest / p[3] < hi then hi, nz = rest / p[3], p[3] end
				elseif p[3] < -1e-4 then
					lo = max(lo, rest / p[3])
				elseif rest < -0.01 then
					out = true
					break
				end
			end

			if not out and hi > lo then
				if hi > top and lo < top then return nil end -- the line starts inside
				if hi <= top and hi >= bottom and (not best or hi > best) then best, slope = hi, nz end
			end
		end
	end

	return best and slope >= NW.SLOPE and best or nil
end

local SIDE = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}

-- the world's floor or the piece's, the higher one
local function either(W, solids, x, y, zHint)
	local z, own = W.floor(x, y, zHint), NW.Floor(solids, x, y, zHint + 20, zHint - 64)

	return own and (not z or own > z) and own or z, own
end

-- the floor over a gap at (x, y): the piece on one side, a floor on the other, a step apart at most
local function lip(W, solids, x, y, zHint)
	for d = 1, 3, 2 do
		local dx, dy = SIDE[d][1] * NW.LIP, SIDE[d][2] * NW.LIP
		local a, own = either(W, solids, x + dx, y + dy, zHint)
		local b, own2 = either(W, solids, x - dx, y - dy, zHint)

		if a and b and (own == a or own2 == b) and abs(a - b) <= NW.STEP and abs(a - zHint) <= NW.STEP and abs(b - zHint) <= NW.STEP then return (a + b) / 2 end
	end
end

-- The cells of the grid where the piece is a floor over a void, joined by steps. A group of them is a way when it is as wide as a body and one leaves it for another floor on two opposite sides, or at two
-- places that do not touch each other (round a corner).
function NW.Crosses(solids, W)
	local x0, y0, z0, x1, y1, z1 = huge, huge, huge, -huge, -huge, -huge

	for _, s in ipairs(solids) do
		x0, y0, z0 = min(x0, s.x0), min(y0, s.y0), min(z0, s.z0)
		x1, y1, z1 = max(x1, s.x1), max(y1, s.y1), max(z1, s.z1)
	end

	if x1 - x0 < NW.WIDE or y1 - y0 < NW.WIDE then return false end

	local C, STEP = NW.CELL, NW.STEP
	local hang, low, cells = {}, {}, {}

	local function key(ix, iy) return ix * 65536 + iy end

	for ix = floor(x0 / C), floor(x1 / C) + 1 do
		for iy = floor(y0 / C), floor(y1 / C) + 1 do
			local x, y = ix * C, iy * C
			local z = NW.Floor(solids, x, y, z1 + 1, z0 - 1)

			if z and W.fits(x, y, z) then
				local under = W.floor(x, y, z)

				if under and z - under <= STEP then
					low[key(ix, iy)] = z
				else
					hang[key(ix, iy)] = z
					cells[#cells + 1] = {ix, iy, z}
				end
			end
		end
	end

	local seen = {}

	for _, first in ipairs(cells) do
		if not seen[key(first[1], first[2])] then
			local todo, group, exits, sides, wide = {first}, {}, {}, {}, false
			seen[key(first[1], first[2])] = true

			while #todo > 0 do
				local c = table.remove(todo)
				group[#group + 1] = c

				for d, s in ipairs(SIDE) do
					local ix, iy = c[1] + s[1], c[2] + s[2]
					local k = key(ix, iy)
					local z = hang[k]

					if z and abs(z - c[3]) <= STEP then
						if not seen[k] then
							seen[k] = true
							todo[#todo + 1] = {ix, iy, z}
						end
					elseif not z then
						z = low[k] or W.floor(ix * C, iy * C, c[3])

						if not z or abs(z - c[3]) > STEP then
							ix, iy = ix + s[1], iy + s[2]
							z = lip(W, solids, (ix - s[1]) * C, (iy - s[2]) * C, c[3]) and W.floor(ix * C, iy * C, c[3])
						end

						if z and abs(z - c[3]) <= STEP and W.fits(ix * C, iy * C, z) then
							exits[#exits + 1] = {ix, iy}
							sides[d] = true
						end
					end
				end

				local a, b, e = hang[key(c[1] + 1, c[2])], hang[key(c[1], c[2] + 1)], hang[key(c[1] + 1, c[2] + 1)]
				wide = wide or (a and b and e and abs(a - c[3]) <= STEP and abs(b - c[3]) <= STEP and abs(e - c[3]) <= STEP * 2) or false
			end

			if wide and (sides[1] and sides[2] or sides[3] and sides[4]) then return true end

			if wide and #exits > 1 then
				-- the exits that touch the first one, and those that touch them; one that stays apart is another end
				local left, reached = {}, {exits[1]}

				for i = 2, #exits do left[i - 1] = exits[i] end

				while #reached > 0 do
					local r = table.remove(reached)

					for i = #left, 1, -1 do
						if abs(left[i][1] - r[1]) <= 1 and abs(left[i][2] - r[2]) <= 1 then reached[#reached + 1] = table.remove(left, i) end
					end
				end

				if #left > 0 then return true end
			end
		end
	end

	return false
end

function NW.World(W, list)
	if #list == 0 then return W end

	local boxes = {}

	for i, way in ipairs(list) do
		local b = {huge, huge, -huge, -huge}

		for _, s in ipairs(way.solids) do b[1], b[2], b[3], b[4] = min(b[1], s.x0), min(b[2], s.y0), max(b[3], s.x1), max(b[4], s.y1) end

		boxes[i] = b
	end

	return setmetatable({
		floor = function(x, y, zHint)
			for i, b in ipairs(boxes) do
				if x >= b[1] - NW.LIP and x <= b[3] + NW.LIP and y >= b[2] - NW.LIP and y <= b[4] + NW.LIP then
					local solids = list[i].solids
					local z, own = either(W, solids, x, y, zHint)

					if own == z and own or z and zHint - z <= NW.STEP then return z end

					z = lip(W, solids, x, y, zHint) or z
					if z then return z end
				end
			end

			return W.floor(x, y, zHint)
		end
	}, {__index = W, __newindex = W})
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The map

local function modelOf(ent)
	local model = ent:GetModel() or ""

	return string.sub(model, 1, 1) == "*" and tonumber(string.sub(model, 2)) or nil
end

NW.State.Pieces = function()
	local list = {}

	for _, class in ipairs({"func_door_rotating", "func_door", "func_movelinear"}) do
		for _, ent in ipairs(ents.FindByClass(class)) do
			local poses = ent:CreatedByMap() and not IsValid(ent:GetParent()) and NW.Poses(ent) or {}

			if #poses > 0 then
				local parts, todo = {}, {ent}

				while #todo > 0 do
					local e = table.remove(todo)
					local model = modelOf(e)

					if model and CARRIED[e:GetClass()] and e:IsSolid() then
						local pos, ang = WorldToLocal(e:GetPos(), e:GetAngles(), ent:GetPos(), ent:GetAngles())
						local lo, hi = e:GetModelBounds()
						parts[#parts + 1] = {model = model, pos = pos, ang = ang, mins = lo, maxs = hi}
					end

					for _, child in ipairs(e:GetChildren()) do todo[#todo + 1] = child end
				end

				list[#list + 1] = {name = ent:GetName(), class = class, poses = poses, parts = parts}
			end
		end
	end

	return list
end

NW.State.Brushes = function(models, opt)
	return NavMeshNG.Require("NavBsp").MapBrushes({models = models, yield = opt and opt.yield})
end

-- can this position hold a body? A door on its hinges is too thin: the map file is not read for it
local function large(piece, pose)
	local x0, y0, x1, y1 = huge, huge, -huge, -huge

	for _, part in ipairs(piece.parts) do
		if not part.mins then return true end

		for i = 0, 7 do
			local c = Vector(i % 2 == 0 and part.mins.x or part.maxs.x, floor(i / 2) % 2 == 0 and part.mins.y or part.maxs.y, i < 4 and part.mins.z or part.maxs.z)
			c = LocalToWorld(LocalToWorld(c, Angle(0, 0, 0), part.pos, part.ang), Angle(0, 0, 0), pose.pos, pose.ang)
			x0, y0, x1, y1 = min(x0, c.x), min(y0, c.y), max(x1, c.x), max(y1, c.y)
		end
	end

	return x1 - x0 >= NW.WIDE and y1 - y0 >= NW.WIDE
end

-- every piece in every position that can hold a body, a way or not
function NW.Shapes(opt)
	local stats, todo, models = {pieces = 0, ways = 0}, {}, {}

	for _, piece in ipairs(NW.State.Pieces()) do
		local poses = {}

		for _, pose in ipairs(piece.poses) do
			if large(piece, pose) then poses[#poses + 1] = pose end
		end

		if #poses > 0 then
			todo[#todo + 1] = {piece = piece, poses = poses}
			for _, part in ipairs(piece.parts) do models[part.model] = true end
		end
	end

	stats.pieces = #todo

	if #todo == 0 then return {}, stats end

	local brushes, why = NW.State.Brushes(models, opt)

	if not brushes then
		stats.why = why

		return {}, stats
	end

	local list = {}

	for _, t in ipairs(todo) do
		for _, pose in ipairs(t.poses) do
			local solids = {}

			for _, part in ipairs(t.piece.parts) do
				local pos, ang = LocalToWorld(part.pos, part.ang, pose.pos, pose.ang)
				table.Add(solids, NW.Place(brushes[part.model] or {}, pos, ang))
			end

			if #solids > 0 then list[#list + 1] = {name = t.piece.name, class = t.piece.class, solids = solids} end
			if opt and opt.yield then opt.yield() end
		end
	end

	return list, stats
end

function NW.Find(W, opt)
	local shapes, stats = NW.Shapes(opt)
	local list = {}

	for _, way in ipairs(shapes) do
		if NW.Crosses(way.solids, W) then list[#list + 1] = way end
		if opt and opt.yield then opt.yield() end
	end

	stats.ways = #list

	return list, stats
end

return NW
