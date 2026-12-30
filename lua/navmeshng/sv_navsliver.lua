-- NM-19 SLIVERS, PERCHES AND STEEP SLOPES OF A LOADED MESH (agent fmeshfix2, 2026-11-28; the owner's gm_lakeview black boxes of the night: soldiers "blocked in a doorway entrance" on
-- narrow areas, one that jumps onto a railing, one stuck in a shore slope). Three defects of the mesh a soldier has in memory, found with the soldier's own body (26 wide, 18 to 72 u),
-- fixed IN MEMORY ONLY (CNavArea:Disconnect, nothing is written to maps/), every change recorded so that navmeshng_navsliver_undo takes it back.
-- (the "sliver" column: min side < 26), sv_navbad.lua (nohull), sv_navclear.lua (the narrow LINK, priced not cut), sv_navrepair.lua (the pass pattern), soldier/sv_pathjumps.lua (gsol_path_drop_max).
--
-- WHAT THE MEASURE SAID (gm_lakeview, 13 726 areas, tests/jobs/mesh_slivers_job.lua writes the table): 8 120 areas have a side under 26 u and 10 006 under 32, but they are strips of
-- OPEN floor (the generator cuts on a grid; a 13 u strip has a wide floor on the other side of its long edge): the body fits on all but a few hundred of them. A narrow area is a SLIVER
-- (this file) only when the body fits at none, or at almost none, of nine places of its footprint. The owner's four named areas (5843, 6329, 7155, 6273) are NOT slivers by this measure
-- (a soldier walks across each of them), so nothing here changes them: the job says so and walks a soldier across each.
--
-- (1) SLIVER (navmeshng_navsliver, a bug fix, default 1). Narrow (a side under 32 u, the hull of the brief) AND the 24 u body (26 with 1 u of give, the world and the fixed props counted: windows
--     with bars, a machine) fits at 0 to 2 of the nine places (the centre, the corners, the edge middles, each pulled in by half the body). An area marked CROUCH is asked with the crouched body:
--       isolate  the body fits NOWHERE and a sweep of the body along the long axis is blocked, and the area's neighbours still join each other by another way of at most 6 links, in the direction of the
--                links and past no area cut off before (an area that is the only bridge between two parts of the mesh is never cut): every link to it is taken away (an area nothing reaches is not walked to);
--       precise  the others (a tight place, or a bridge): the area is marked "sliver" in sv_navbad.lua's set: the path cost of entering it is multiplied by 8 (gsol_nav_bad_areas 1), a goal
--                inside it still has a path. The generator's own rule (NG.Keep) only drops small CONNECTED GROUPS (under 16 cells), never a sliver beside a big floor; merging two areas is not
--                done at run time (an engine area is a fixed rectangle: a merge renumbers the links that sv_navbad, sv_navclear, sv_navobstacle and sv_navrepair hold by id).
-- (2) PERCH (same convar). A link that climbs MORE than a step (18 u) onto an area narrower than the body is a jump onto a ledge, a railing, a thin tread: nobody plans a walk there. The
--     climbing link is taken away (the way back down stays), unless both areas belong to a staircase flight (sv_navstairs.lua: a riser of 6 to 30 u between two treads), or the ledge is the sill of a window (a hole in a wall: one goes through). The owner's railing:
--     zone 8547, 13 u wide on the top of a metal rail, linked up from the floor 32 u lower.
-- (3) STEEP (navmeshng_navsteep, default 1). A link that climbs or drops more than a step over a run shorter than its height (steeper than 45 degrees) where the body, set down inside either
--     area or half way between them, starts inside the world: the link is taken away BOTH ways. The owner's shore of gm_lakeview (-870 -575 -30): a displacement slope. Drops the path
--     planner refuses (gsol_path_drop_max, soldier/sv_pathjumps.lua) are its affair, this is the mesh's: the same threshold is read from there, not copied.
--
--   NSL.Narrow(w, l) -> bool                        NSL.JudgeArea(f) -> "isolate" | "precise" | nil      f = {w, l, fit (places of nine the body fits), along (sweep passes)}   (pure)
--   NSL.JudgePerch(f) -> "perch" | nil              f = {rise, w, l (the high area), stair (both areas of one flight)}                                                      (pure)
--   NSL.JudgeSteep(f) -> "steep" | nil              f = {dz, gap, solid (the body starts in the world at one of the three places)}                                         (pure)
--   NSL.Points(A, half) -> {{x, y}, ...}            NSL.WayRound(out, skip, hops, into, gone) -> bool   (pure) every way through `skip` exists without it
--   NSL.PlanMesh(areas, yield [, {all = true, walks = NSL.Walks(adj, made)}]) -> plan   the plan of a mesh read by NavRepair.Read on the live world (nothing touched; all: the convars are not asked)
--   NSL.Plan(areas, opt) -> plan                    (pure over opt.world) {isolate = {i}, precise = {i}, perch = {{a, b}}, steep = {{a, b}}, stats = {...}}   opt.world = {fits, sweep, stand, floorZ, hole}, opt.stairEdge(a, b), opt.yield
--   NSL.Run(opt) -> res     NSL.Start() -> bool, why     NSL.Undo() -> n     NSL.Marked(id) -> bool     NSL.Links() -> list     NSL.Count() -> n     NSL.Result() -> res     NSL.Line() -> string | nil
--   NSL.Summary(res) -> string     NSL.Reset()
-- Test seams: NSL.State.Areas() -> list, .Busy() -> bool, .World() -> {fits, sweep, stand}, .Budget() -> seconds, .Connect(a, b, side), .Disconnect(a, b), .Sides(a, b) -> list, .Print(line), .Repairing() -> bool.

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navsliver", "1", "NM-19: areas of the navmesh a body does not fit in are cut off or made dearer, and a link that climbs onto a railing-wide ledge is removed. Part of the generation for our meshes (regenerate after a change), in memory at each load for the others. 0 = off")
NavMeshNG.AddCvar("navmeshng_navsteep", "1", "NM-19: a link over a slope steeper than 45 degrees where the body starts inside the world is removed. Part of the generation for our meshes (regenerate after a change), in memory at each load for the others. 0 = off")

local NSL = {}
NavMeshNG.NavSliver = NSL

NSL.BODY = 26 -- u: the soldier's width (a perch is narrower than this)
NSL.HULL = 32 -- u: a side under this makes an area narrow (the hull of the brief)
NSL.HALF = 12 -- u: the half width of the hull tried (the 26 u body with 1 u of give)
NSL.LOW = 36.5 -- u: the top of the crouched body, for the areas marked CROUCH (NG.CROUCH_HEIGHT of the generator that makes them)
NSL.STEP = 18 -- u: a soldier steps up this much
NSL.RIDGE = 2 -- places of three along a perch that have void on both long sides
NSL.FEW = 2 -- places of nine: a narrow area the body fits at no more than this many is a sliver
NSL.LINTEL, NSL.JAMB = 104, 32 -- u: a narrow area with something this near over it, and a wall this near its two ends, is the sill of a window
NSL.HOPS = 6 -- the way round that lets an isolated area go
NSL.SIDE = 14 -- u: the perch test looks for floor this far outside the long edges
NSL.INTO = 12 -- u: the steep test stands the body this far inside each area
NSL.DELAY = 11 -- s after InitPostEntity (the repair of sv_navrepair.lua starts at 8 s)
NSL.BAKED_GEN = 16 -- issue 1: the meshes of this generator version on hold the pass already (NSL.Bake): a load does not run it again
NSL.State = {}
-- fnavred (2026-12-04): the marks are keyed by area id, and a generated mesh that replaces the loaded one numbers its areas again (navgen_gate_job: 15 ids of the map's own slivers
-- fell on the generated mesh's areas, one of them a 1248 u corridor priced 8 times, and a walk of 24 s took 33 s by a detour). A mark is only about the mesh it was made on: the
-- area count then (the same signature as sv_navbad.lua); the map's own mesh loaded again gets its marks back.
NSL.State.MeshSig = function() return NavMeshNG.Bridge.Key() end -- roomkey1 (B9): the identity of the mesh (map, areas, fingerprint of the ids and corners): the map's own mesh loaded again is the same key and gets its marks back, another mesh of the same size does not

local HOOK = "NavMeshNG navsliver"
local TICKS_WAIT = 20 -- tries of two seconds for the repair to end
local abs, min, max, floor, sqrt = math.abs, math.min, math.max, math.floor, math.sqrt
local noop = function() end

local marksSig -- the identity (the bridge's Key) of the mesh the marks are about
local links, marks, count = {}, {}, 0 -- links: {from, to, kind, sides} taken away; marks: [id] = true (precise)
local done, result
local sliced = NavMeshNG.SlicedJob(HOOK, "navmesh slivers", NSL.State, function(res)
	if res and not res.skipped and (res.removed or 0) + (res.precise or 0) > 0 then NSL.State.Print(NSL.Summary(res)) end
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Pure

function NSL.Narrow(w, l)
	return min(w, l) < NSL.HULL
end

-- f = {w, l, fit, along}: fit = the places of nine the body fits at (nil = not measured), along = a sweep of the body along the long axis passes (nil = not measured)
function NSL.JudgeArea(f)
	if not NSL.Narrow(f.w, f.l) then return nil end

	if f.fit == nil or f.fit > NSL.FEW then return nil end

	if f.fit == 0 and f.along == false then return "isolate" end

	return "precise"
end

-- f = {rise (the climb of the link, u), w, l (the area it climbs onto), stair (the two areas are treads of one flight), ridge (of three places along the area, how many have no floor within a
-- step on BOTH long sides: a rail, a wall top, the edge of a step; nil = not measured, it counts as 0)}
function NSL.JudgePerch(f)
	if f.stair then return nil end

	if f.rise > NSL.STEP and min(f.w, f.l) < NSL.BODY and (f.ridge or 0) >= NSL.RIDGE then return "perch" end

	return nil
end

-- f = {dz (signed, u), gap (the horizontal run between the two footprints, u), solid (the body set down inside EACH of the two areas starts in the world: the ground is too steep to stand on at
-- either end; one end alone is a normal slope or a tread against a riser)}
function NSL.JudgeSteep(f)
	local h = abs(f.dz)

	if h <= NSL.STEP then return nil end

	if h <= max(f.gap, 1) then return nil end -- not steeper than 45 degrees

	if f.solid then return "steep" end

	return nil
end

-- the nine places of an area's footprint the body is tried at, the centre first (the places of sv_navbad.lua, with this file's half width)
function NSL.Points(A, half)
	local ix, iy = min(half, (A.x1 - A.x0) / 2), min(half, (A.y1 - A.y0) / 2)
	local xs = {A.x0 + ix, (A.x0 + A.x1) / 2, A.x1 - ix}
	local ys = {A.y0 + iy, (A.y0 + A.y1) / 2, A.y1 - iy}
	local list = {{xs[2], ys[2]}}

	for i = 1, 3 do
		for j = 1, 3 do
			if not (i == 2 and j == 2) then list[#list + 1] = {xs[i], ys[j]} end
		end
	end

	return list
end

-- Can `skip` go? out[i] / into[i] = arrays of the indices i links to / that link to i (into: out when every link is both ways), gone = {[i] = true} the areas cut off already. True when each area
-- that enters `skip` still reaches each area it leaves for, in at most `hops` links: then no area of the mesh loses a way to another.
local function reaches(out, from, skip, hops, gone)
	local want, left = {}, 0

	for _, q in ipairs(out[skip] or {}) do
		if q ~= from and not gone[q] then
			want[q] = true
			left = left + 1
		end
	end

	if left == 0 then return true end

	local seen = {[skip] = true, [from] = true}
	local frontier = {from}

	for _ = 1, hops do
		local nextFrontier = {}

		for _, v in ipairs(frontier) do
			for _, w in ipairs(out[v] or {}) do
				if not seen[w] and not gone[w] then
					seen[w] = true
					nextFrontier[#nextFrontier + 1] = w

					if want[w] then
						want[w] = nil
						left = left - 1

						if left == 0 then return true end
					end
				end
			end
		end

		frontier = nextFrontier

		if #frontier == 0 then break end
	end

	return false
end

function NSL.WayRound(out, skip, hops, into, gone)
	gone = gone or {}

	for _, p in ipairs((into or out)[skip] or {}) do
		if not gone[p] and not reaches(out, p, skip, hops, gone) then return false end
	end

	return true
end

local function zAt(A, x, y)
	return NavMeshNG.Require("NavLint").ZAt(A, x, y)
end

-- the closest points of two footprints: {xa, ya}, {xb, yb}, and the horizontal run between them
local function closest(A, B)
	local function axis(a0, a1, b0, b1)
		local lo, hi = max(a0, b0), min(a1, b1)

		if lo <= hi then
			local m = (lo + hi) / 2

			return m, m
		end

		if a1 < b0 then return a1, b0 end

		return a0, b1
	end

	local xa, xb = axis(A.x0, A.x1, B.x0, B.x1)
	local ya, yb = axis(A.y0, A.y1, B.y0, B.y1)

	return xa, ya, xb, yb, sqrt((xa - xb) ^ 2 + (ya - yb) ^ 2)
end

-- a point `into` u inside the area from the seam point (px, py), toward its middle
local function inward(A, px, py, into)
	local cx, cy = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2
	local dx, dy = cx - px, cy - py
	local d = sqrt(dx * dx + dy * dy)

	if d < 1 then return px, py end

	local t = min(into, d) / d

	return px + dx * t, py + dy * t
end

local function crouched(A)
	return bit.band(A.attr or 0, NAV_MESH_CROUCH) ~= 0
end

-- The plan for a list of lint areas (NavMeshNG.NavLint's shape). opt.world = {fits(x, y, z, half, low) -> bool, sweep(ax, ay, az, bx, by, bz, half, low) -> bool, stand(x, y, z, low) -> bool (the body starts in the
-- world), floorZ(x, y, z) -> z | nil}, low = the crouched body (NSL.LOW),
-- opt.stairEdge(a, b) -> bool, opt.sliver / opt.perch / opt.steep = false to leave one rule out, opt.yield().
function NSL.Plan(areas, opt)
	opt = opt or {}

	NavMeshNG.Require("NavLint")

	local W = opt.world
	local yield = opt.yield or noop
	local n = #areas
	local st = {areas = n, under26 = 0, under32 = 0, openStrips = 0, tight = 0, isolate = 0, precise = 0, bridge = 0, perch = 0, steep = 0, steepCandidates = 0, links = 0}
	local plan = {isolate = {}, precise = {}, perch = {}, steep = {}, stats = st}
	local out, into, gone = {}, {}, {} -- the links from and to each area; the areas cut off

	for i = 1, n do out[i], into[i] = {}, {} end

	for i = 1, n do
		if i % 128 == 0 then yield() end

		for j in pairs(areas[i].to) do
			st.links = st.links + 1
			out[i][#out[i] + 1] = j
			into[j][#into[j] + 1] = i
		end
	end

	local holes = {}

	-- the sill of a window: as narrow as a railing, with a floor lower down on both sides too, but one goes through (gm_blighthouse_pr)
	local function hole(j)
		if holes[j] == nil then
			local B = areas[j]
			holes[j] = W ~= nil and W.hole ~= nil and min(B.x1 - B.x0, B.y1 - B.y0) < NSL.BODY and W.hole(B)
		end

		return holes[j]
	end

	-- the strip under a window, where the body stands at the very edge only
	local function underHole(i)
		for _, j in ipairs(out[i]) do
			local d = areas[j]
			if zAt(d, (d.x0 + d.x1) / 2, (d.y0 + d.y1) / 2) - zAt(areas[i], (areas[i].x0 + areas[i].x1) / 2, (areas[i].y0 + areas[i].y1) / 2) > NSL.STEP and hole(j) then return true end
		end

		return false
	end

	-- (1) slivers
	for i = 1, n do
		if i % 64 == 0 then yield() end

		local A = areas[i]
		local w, l = A.x1 - A.x0, A.y1 - A.y0
		local mn = min(w, l)

		if mn < NSL.BODY then st.under26 = st.under26 + 1 end

		if mn < NSL.HULL then
			st.under32 = st.under32 + 1

			if opt.sliver ~= false and W and #out[i] + #into[i] > 0 then
				local fit, low = 0, crouched(A)

				for _, p in ipairs(NSL.Points(A, NSL.HALF)) do
					if W.fits(p[1], p[2], zAt(A, p[1], p[2]), NSL.HALF, low) then
						fit = fit + 1

						if fit > NSL.FEW then break end
					end
				end

				if fit > NSL.FEW then
					st.openStrips = st.openStrips + 1
				else
					st.tight = st.tight + 1

					local along
					local ax0, ax1, ay0, ay1

					if w >= l then
						local h = min(NSL.HALF, w / 2)
						ax0, ax1, ay0, ay1 = A.x0 + h, A.x1 - h, (A.y0 + A.y1) / 2, (A.y0 + A.y1) / 2
					else
						local h = min(NSL.HALF, l / 2)
						ax0, ax1, ay0, ay1 = (A.x0 + A.x1) / 2, (A.x0 + A.x1) / 2, A.y0 + h, A.y1 - h
					end

					along = W.sweep(ax0, ay0, zAt(A, ax0, ay0), ax1, ay1, zAt(A, ax1, ay1), NSL.HALF, low)

					local verdict = NSL.JudgeArea({w = w, l = l, fit = fit, along = along})

					if verdict == "isolate" and (underHole(i) or not NSL.WayRound(out, i, NSL.HOPS, into, gone)) then
						verdict = "precise"
						st.bridge = st.bridge + 1
					end

					if verdict == "isolate" then
						plan.isolate[#plan.isolate + 1] = i
						gone[i] = true
						st.isolate = st.isolate + 1
					elseif verdict == "precise" then
						plan.precise[#plan.precise + 1] = i
						st.precise = st.precise + 1
					end
				end
			end
		end
	end

	-- (2) perches and (3) steep slopes: the links
	local ridgeOf = {} -- [area index] = places of three with void on both long sides
	local seenSteep = {}

	local function ridge(j)
		local r = ridgeOf[j]

		if r == nil then
			r = 0

			if W and W.floorZ then
				local B = areas[j]
				local w, l = B.x1 - B.x0, B.y1 - B.y0
				local alongX = w >= l -- the long side runs along x: the sides are at y0 and y1

				for _, t in ipairs({0.25, 0.5, 0.75}) do
					local cx, cy = B.x0 + (B.x1 - B.x0) * t, B.y0 + (B.y1 - B.y0) * t
					local z = zAt(B, cx, cy)
					local ax, ay, bx, by

					if alongX then
						ax, ay, bx, by = cx, B.y0 - NSL.SIDE, cx, B.y1 + NSL.SIDE
					else
						ax, ay, bx, by = B.x0 - NSL.SIDE, cy, B.x1 + NSL.SIDE, cy
					end

					local fa, fb = W.floorZ(ax, ay, z), W.floorZ(bx, by, z)

					if (fa == nil or fa < z - NSL.STEP) and (fb == nil or fb < z - NSL.STEP) then r = r + 1 end
				end
			end

			ridgeOf[j] = r
		end

		return r
	end

	for i = 1, n do
		if i % 64 == 0 then yield() end

		local A = areas[i]

		for j in pairs(A.to) do
			local B = areas[j]

			if not gone[i] and not gone[j] then
				local xa, ya, xb, yb, run_ = closest(A, B)
				local za, zb = zAt(A, xa, ya), zAt(B, xb, yb)
				local dz = zb - za
				local stair = opt.stairEdge and opt.stairEdge(i, j) or false
				local perch = false

				if opt.perch ~= false and dz > NSL.STEP and min(B.x1 - B.x0, B.y1 - B.y0) < NSL.BODY and not stair then
					perch = NSL.JudgePerch({rise = dz, w = B.x1 - B.x0, l = B.y1 - B.y0, stair = stair, ridge = ridge(j)}) == "perch" and not hole(j)

					if perch then
						plan.perch[#plan.perch + 1] = {i, j}
						st.perch = st.perch + 1
					end
				end

				-- the pair once (whichever way it is linked, a perch's way down included: a second look after the cuts must find nothing); a staircase's own riser is never a slope
				local key = min(i, j) * 4194304 + max(i, j)

				if not stair and opt.steep ~= false and W and abs(dz) > NSL.STEP and abs(dz) > max(run_, 1) and not seenSteep[key] then
					seenSteep[key] = true
					st.steepCandidates = st.steepCandidates + 1

					local pax, pay = inward(A, xa, ya, NSL.INTO)
					local pbx, pby = inward(B, xb, yb, NSL.INTO)
					local solid = W.stand(pax, pay, zAt(A, pax, pay), crouched(A)) and W.stand(pbx, pby, zAt(B, pbx, pby), crouched(B))

					if NSL.JudgeSteep({dz = dz, gap = run_, solid = solid}) == "steep" then
						plan.steep[#plan.steep + 1] = {i, j}
						st.steep = st.steep + 1
					end
				end
			end
		end
	end

	return plan
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The engine

NSL.State.Areas = function()
	return navmesh.GetAllNavAreas()
end

-- is the mesh in memory one the pass was already part of?
NSL.State.Baked = function()
	local NP = NavMeshNG.NavPrep

	if not (NP and NP.MeshOrigin) then return false end

	local source, gen = NP.MeshOrigin()

	return source == "generator" and (gen or 0) >= NSL.BAKED_GEN
end

NSL.State.Busy = function()
	local NP, NBT = NavMeshNG.NavPrep, NavMeshNG.NavBoot

	return NP and NP.Busy and NP.Busy() or NBT and NBT.Working() or false -- the boot flow is about to replace, save or reload the mesh
end

NSL.State.Repairing = function()
	local NR = NavMeshNG.NavRepair

	return NR ~= nil and NR.Running ~= nil and NR.Running() or false
end

NSL.State.Budget = function()
	return NavMeshNG.SliceSeconds()
end

NSL.State.Connect = function(a, b, side)
	NavMeshNG.Require("NavGen").Reconnect(a, b, side)
end

-- the sides of a the link to b is on (a pair can be linked by more than one)
NSL.State.Sides = function(a, b)
	local list = {}

	for d = 0, 3 do
		for _, o in ipairs(a:GetAdjacentAreasAtSide(d)) do
			if o == b then list[#list + 1] = d end
		end
	end

	return list
end

NSL.State.Disconnect = function(a, b)
	a:Disconnect(b)
end

NSL.State.Print = function(line)
	print(line)
end

-- the body's three questions to the world: it stops at the world and at the entities the mesh treats as obstacles (a pane, a fixed prop: window bars, a machine), as navmeshng_navgen_entities
-- says for the generation (1: not at a pane; 0: at no prop): the pass must not take away what the generation just made
NSL.State.World = function()
	local out = {}
	local from, to = Vector(0, 0, 0), Vector(0, 0, 0)
	local Bridge = NavMeshNG.Bridge
	local mode = NavMeshNG.Cvar("navmeshng_navgen_entities")

	local function filter(ent)
		if ent:IsWorld() then return true end
		if NavMeshNG.NavBreak.Is(ent) then return false end

		local kind = Bridge.ObstacleKind(ent)

		if kind then return kind ~= "glass" or mode ~= 1 end

		return mode ~= 0 and Bridge.PropFixed(ent)
	end

	local mins, maxs = Vector(0, 0, NSL.STEP), Vector(0, 0, 72)
	local tr = {start = from, endpos = to, mask = MASK_NPCSOLID, filter = filter, output = out, mins = mins, maxs = maxs}

	local function hull(ax, ay, az, bx, by, bz, half, low)
		from:SetUnpacked(ax, ay, az + 1)
		to:SetUnpacked(bx, by, bz + 1)
		mins:SetUnpacked(-half, -half, NSL.STEP)
		maxs:SetUnpacked(half, half, low and NSL.LOW or 72)
		util.TraceHull(tr)

		return not (out.StartSolid or out.Hit)
	end

	local floorTrace = {mask = MASK_SOLID_BRUSHONLY, output = {}}

	return {
		-- the height of the floor under (x, y), looked for from 8 u over z down to 200 u under it; nil = nothing there (a void)
		floorZ = function(x, y, z)
			floorTrace.start = Vector(x, y, z + 8)
			floorTrace.endpos = Vector(x, y, z - 200)
			util.TraceLine(floorTrace)

			local r = floorTrace.output

			return r.Hit and not r.StartSolid and r.HitPos.z or nil
		end,
		-- is the area in a hole of a wall: something over it, and a wall close to its two ends
		hole = function(A)
			local x, y = (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2
			local z = zAt(A, x, y) + NSL.STEP
			mins:SetUnpacked(0, 0, 0)
			maxs:SetUnpacked(0, 0, 0)
			from:SetUnpacked(x, y, z)

			local function wall(dx, dy, dz)
				to:SetUnpacked(x + dx, y + dy, z + dz)
				util.TraceHull(tr)

				return out.Hit
			end

			if not wall(0, 0, NSL.LINTEL) then return false end

			local rx, ry = (A.x1 - A.x0) / 2 + NSL.JAMB, (A.y1 - A.y0) / 2 + NSL.JAMB

			return wall(rx, 0, 0) and wall(-rx, 0, 0) or wall(0, ry, 0) and wall(0, -ry, 0)
		end,
		fits = function(x, y, z, half, low) return hull(x, y, z, x, y, z, half, low) end,
		sweep = hull,
		-- standing: from 2 u over the floor (the feet) to the head; started inside the world = the point is in a slope or a wall
		stand = function(x, y, z, low)
			from:SetUnpacked(x, y, z)
			to:SetUnpacked(x, y, z)
			mins:SetUnpacked(-NSL.HALF, -NSL.HALF, 2)
			maxs:SetUnpacked(NSL.HALF, NSL.HALF, low and NSL.LOW or 72)
			util.TraceHull(tr)

			return out.StartSolid == true
		end
	}
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The run

function NSL.Enabled()
	return ((NavMeshNG.Cvar("navmeshng_navsliver") or 0) ~= 0 or (NavMeshNG.Cvar("navmeshng_navsteep") or 0) ~= 0) and NavMeshNG.Require("NavLint") ~= nil -- NAVSPLIT1: the lint and the stair reader are in the addon navmeshng (nav/)
end

local function skip(why)
	return {skipped = why, isolate = 0, precise = 0, perch = 0, steep = 0, removed = 0}
end

local function gates(baking)
	if not NSL.Enabled() then return "off" end

	if baking then return nil end -- the generation itself asks (NSL.Bake)

	if NSL.State.Busy() then return "a generation runs" end

	if NSL.State.Repairing() then return "the repair runs" end

	return nil
end

local function stairEdges(areas, yield)
	local ok, flights = pcall(NavMeshNG.Require("NavStairs").Detect, areas, {yield = yield})

	if not ok then return function() return false end end

	local member = {}

	for f = 1, #flights do
		for _, idx in ipairs(flights[f].areas) do member[idx] = f end
	end

	return function(a, b)
		return member[a] ~= nil and member[a] == member[b]
	end
end

-- The plan of a mesh read by NavRepair.Read, with the live world, the flights of sv_navstairs.lua and the two convars (tools, the job tests/jobs/mesh_slivers_job.lua: nothing is touched)
function NSL.PlanMesh(areas, yield, opt)
	opt = opt or {}

	local flight, walks = stairEdges(areas, yield), opt.walks
	local stairEdge = walks and function(a, b) return flight(a, b) or walks(areas[a].id, areas[b].id) end or flight

	local on = (NavMeshNG.Cvar("navmeshng_navsliver") or 0) ~= 0
	local steep = (NavMeshNG.Cvar("navmeshng_navsteep") or 0) ~= 0

	return NSL.Plan(areas, {world = NSL.State.World(), stairEdge = stairEdge, sliver = opt.all or on, perch = opt.all or on, steep = opt.all or steep, yield = yield})
end

local function execute(opt)
	local yield = opt.yield or noop
	local why = gates(opt.baking)

	if why then return skip(why) end

	local t0 = SysTime()
	local list = NSL.State.Areas() -- the engine builds the table of every area in ONE call (about 40 ms for 13 700 areas): the one frame of the run that cannot be sliced
	local listMs = (SysTime() - t0) * 1000

	if #list < 2 then return skip("no mesh") end

	local NR = NavMeshNG.NavRepair
	local areas = NR.Read(list, {yield = yield})
	local pre = NR.Hash(areas, yield)

	if done and pre == done.post then
		local res = skip("already done")
		res.removed = done.res.removed

		return res
	end

	if done and pre == done.pre then done, result = nil, nil end

	local plan = NSL.PlanMesh(areas, yield, {walks = opt.walks})
	local why2 = gates(opt.baking)

	if why2 then return skip(why2) end

	local function cut(a, b, kind)
		if opt.marksOnly then return end -- a baked mesh: its links are as saved

		local from, to = list[a], list[b]

		if IsValid(from) and IsValid(to) and areas[a].to[b] then
			local sides = NSL.State.Sides(from, to)

			for _ = 1, max(1, #sides) do NSL.State.Disconnect(from, to) end -- the engine takes one side away at a time

			areas[a].to[b] = nil
			links[#links + 1] = {from = areas[a].id, to = areas[b].id, kind = kind, sides = sides}
			count = count + 1
		end
	end

	if marksSig ~= NSL.State.MeshSig() then marks = {} end -- those of another mesh: its ids name other areas here

	for k, i in ipairs(plan.isolate) do
		if k % 32 == 0 then yield() end

		for j in pairs(areas[i].to) do cut(i, j, "sliver") end

		for j = 1, #areas do
			if areas[j].to[i] then cut(j, i, "sliver") end
		end

		marks[areas[i].id] = true
	end

	for _, i in ipairs(plan.precise) do marks[areas[i].id] = true end

	marksSig = NSL.State.MeshSig()

	for _, p in ipairs(plan.perch) do cut(p[1], p[2], "perch") end

	for _, p in ipairs(plan.steep) do
		cut(p[1], p[2], "steep")
		cut(p[2], p[1], "steep")
	end

	for id in pairs(marks) do NavMeshNG.Bridge.MarkBad(id, "sliver") end

	if count > 0 then NavMeshNG.Bridge.ForgetPlaces() end

	local st = plan.stats
	local res = {isolate = st.isolate, precise = st.precise, perch = st.perch, steep = st.steep, removed = count, stats = st, seconds = SysTime() - t0, listMs = listMs, pre = pre, areas = #areas}

	res.post = NR.Hash(areas, yield)
	done = {pre = pre, post = res.post, res = res}
	result = res

	if count > 0 then NavMeshNG.Bridge.Journal("nav_sliver", {removed = count, isolate = st.isolate, precise = st.precise, perch = st.perch, steep = st.steep}) end

	return res
end

function NSL.Run(opt)
	if sliced.run then return skip("already running") end

	return execute(opt or {})
end

-- (from id, to id) -> did the flood walk between the two areas both ways? adj = L.adj of the generator's links, made[rect] = the engine's area
function NSL.Walks(adj, made)
	local rectOf = {}

	for r, a in pairs(made) do rectOf[a:GetID()] = r end

	return function(from, to)
		local a, b = rectOf[from], rectOf[to]

		return a ~= nil and b ~= nil and adj[a][b] == true and adj[b][a] == true
	end
end

-- issue 1: the pass as the last step of a generation: its cuts are in the mesh that is counted, cached and saved
-- `walks` (NSL.Walks, optional): the links the generator's body walked are no perch and no slope: the planes of two long areas can stand 20 u apart over a step of 15 (gm_lakeview: ledges cut off)
function NSL.Bake(yield, walks)
	sliced.Stop()

	local res = execute({yield = yield, baking = true, walks = walks})
	res.baked = true

	if not res.skipped and res.removed + res.precise > 0 then NSL.State.Print(NSL.Summary(res)) end

	return res
end

function NSL.Marked(id)
	return marks[id] == true and (marksSig == nil or marksSig == NSL.State.MeshSig())
end

function NSL.Links()
	return links
end

-- NM-19 (fperf3): was the link from area id `from` to area id `to` taken away by this pass? (sv_navrepair.lua asks: its lint sees a touching pair with no link and a free body sweep, which is
-- also what a cut leaves, and it gave the cuts back when it ran after the pass: 3 pairs = 6 links on rp_downtown_v4c_v2.) The set is rebuilt when the list of cuts is another table or longer.
local cutSet, cutFor, cutN = {}, nil, 0

function NSL.WasCut(from, to)
	if #links == 0 then return false end

	if cutFor ~= links or cutN ~= #links then
		cutSet, cutFor, cutN = {}, links, #links

		for _, l in ipairs(links) do cutSet[l.from .. ">" .. l.to] = true end
	end

	return cutSet[from .. ">" .. to] == true
end

function NSL.Count()
	return count
end

function NSL.Result()
	return result
end

function NSL.Running()
	return sliced.run ~= nil
end

function NSL.Line()
	if not result and count == 0 then return nil end

	local r = result or {}

	return string.format("[NavMeshNG] navmesh slivers (navmeshng_navsliver, navmeshng_navsteep): %d links removed (%d areas cut off, %d perches, %d steep), %d areas dearer (in memory only; navmeshng_navsliver_undo takes them back)",
		count, r.isolate or 0, r.perch or 0, r.steep or 0, r.precise or 0)
end

function NSL.Summary(res)
	if res.skipped then
		return "[NavMeshNG] navmesh slivers: nothing done (" .. res.skipped .. ")" .. (count > 0 and (": " .. count .. " links removed earlier") or "")
	end

	return string.format("[NavMeshNG] navmesh slivers: %d areas cut off, %d made dearer, %d climbs onto a ledge and %d steep links removed (%d links in all, %.2f s; %s)",
		res.isolate, res.precise, res.perch, res.steep, res.removed, res.seconds or 0, res.baked and "part of the generated mesh" or "in memory only")
end

-- Gives every removed link back. Returns how many.
function NSL.Undo()
	local n = 0
	local byId = {}

	for _, a in ipairs(NSL.State.Areas()) do byId[a:GetID()] = a end

	for _, l in ipairs(links) do
		local from, to = byId[l.from], byId[l.to]

		if from and to and IsValid(from) and IsValid(to) then
			for k = 1, max(1, #l.sides) do NSL.State.Connect(from, to, l.sides[k]) end

			n = n + 1
		end
	end

	for id in pairs(marks) do NavMeshNG.Bridge.UnmarkBad(id, "sliver") end

	links, marks, count, done, result, marksSig = {}, {}, 0, nil, nil, nil

	return n
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- sliced

NSL.Tick = sliced.Tick

function NSL.Start(opt)
	local marksOnly = opt and opt.marksOnly

	return sliced.Start(gates, function(yield) return execute({yield = yield, marksOnly = marksOnly}) end, NSL.Tick)
end

-- the pass at map load. A baked mesh is left as saved; only the "dearer" marks, which no .nav holds, are computed again, for the soldier addon that reads them
function NSL.LoadPass()
	if not NSL.State.Baked() then return NSL.Start() end

	if NavMeshNG.Bridge.Soldier() then return NSL.Start({marksOnly = true}) end

	return false, "baked"
end

local epoch = 0

function NSL.Reset()
	sliced.Stop()

	epoch = epoch + 1
	links, marks, count, done, result, marksSig = {}, {}, 0, nil, nil, nil
end

-- the mesh was replaced (a restore, a generation): the cuts recorded are about areas that are gone, and their ids name other areas now. The marks know their mesh (marksSig): the same one loaded again
-- has them back. The start planned after the map load stays planned.
NavMeshNG.Bridge.OnChanged("navsliver", function()
	if sliced.run then sliced.Finish(nil) end

	links, count, done, result = {}, 0, nil, nil
end)

NavMeshNG.MapReady.Add("NavMeshNG navsliver", function()
	NSL.Reset()

	local mine = epoch
	local tries = 0

	local function attempt()
		if mine ~= epoch or not NSL.Enabled() then return end

		local ok, why = NSL.LoadPass()

		-- the repair of sv_navrepair.lua (or a generation) is still at work: look again in two seconds
		if not ok and (why == "the repair runs" or why == "a generation runs") and tries < TICKS_WAIT then
			tries = tries + 1
			timer.Simple(2, attempt)
		end
	end

	timer.Simple(NSL.DELAY, attempt)
end)

concommand.Add("navmeshng_navsliver_now", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	NSL.State.Print(NSL.Summary(NSL.Run({})))
end, nil, "NM-19: cuts off the slivers, the ledges and the steep links of the navmesh now (in memory only; once per mesh; superadmin or console)")

concommand.Add("navmeshng_navsliver_undo", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	NSL.State.Print("[NavMeshNG] navmesh slivers: " .. NSL.Undo() .. " links given back")
end, nil, "NM-19: gives back the links the sliver pass removed (superadmin or console)")
