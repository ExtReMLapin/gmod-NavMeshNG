-- NM-18 RUNTIME REPAIR OF A LOADED ENGINE MESH (agent fmeshfix, 2026-11-27). The owner's gm_lakeview ships its OWN mesh (maps/gm_lakeview.nav, 2 174 areas, made by the map's author): the lint
-- of NM-16 (NavMeshNG.NavLint) found in it 30 pairs of areas that TOUCH, are at a walkable height difference, have no wall, pane or locked door between them and are NOT linked in either
-- direction (the owner's pair: areas 3365 (-320 338 72) and 3245 (-320 363 72), 10 x 25 u each, same level, gap 0); gm_funkis has 19 such pairs, gm_construct 1. Soldiers can neither plan
-- through them nor use them. NM-16 fixed OUR generator; the maps' own meshes were left as they are. This file links those pairs IN MEMORY, when the map has loaded:
--   - the pairs are the lint's: footprints that touch within 2 u, a height change a soldier walks (within 18 u both ways, down to 30 u one way), no link in a walkable direction, and the
--     body (the generator's hull, 26 x 26 x 18..72) walks across the shared edge at the connection height (NM-16's NG.TouchLinks test): NavLint.Lint with opt.walk, `why == nil`;
--   - STRICT: when in doubt it does not link (the mapper may have cut it on purpose). Every pair it leaves is counted under its reason: wall (the world), entity (a pane of glass, a
--     breakable, a locked door, a func_wall: the soldier's obstacle kinds, glass included), nofloor (no solid floor within 48 u of the area under the seam: the mesh floats there), oneway (a step pair with one way linked already: a mapper's choice), avoid
--     (NAV_MESH_AVOID), blocked (the engine's blocked or underwater areas), isolated (two areas that have no link with anything), and the ORPHANS (an area with no link at all that nothing can be joined to) are listed and marked unusable for goals;
--   - a flat or step pair is linked both ways, a drop above 18 u one way (down);
--   - IN MEMORY ONLY: CNavArea:ConnectTo. navmesh.Save is never called, nothing is written to maps/. Every link is recorded so that navmeshng_navrepair_undo takes it back (CNavArea:Disconnect);
--   - once per mesh: the mark is the hash of the mesh AFTER the repair (a second look at the same mesh does nothing; a mesh given back by navmesh.Reset + Load is the first state again,
--     so it may be repaired again); never on a mesh our generator made or a backup rebuilt (NavPrep.MeshSource ~= "engine": fmesh linked those already), never while a generation runs;
--   - time-sliced like the other mesh passes: a timer that exists only while it runs, the budget navmeshng_navprep_ms_per_frame, every loop yields.
-- Convar navmeshng_navrepair (1 = on, a bug fix; 0 = never). Console: navmeshng_navrepair_now (superadmin or console: runs it now, once per mesh), navmeshng_navrepair_undo (takes the links back).
-- Research read: NM-16 (the lint, the generator's touch-link rule, the numbers of the three maps), sv_navpatch.lua (N-4: the addon already patches the loaded mesh
-- in memory only: ConnectTo, jump edges, Clear), sv_navobstacle.lua (GLASS-1: what is an obstacle; the fpane refusal of areas inside a thin breakable wall).
--
--   NR.Orphan(id) -> bool                                an area with no link at all that the repair could not join (sv_navbad.lua marks it)
--   NR.Enabled() -> bool                                 NR.Plan(areas, opt) -> {links, pairs, unlinked, refused = {reason = n}}   (pure) opt.walk, opt.yield
--   NR.Read(list, opt) -> areas, index                   the CNavAreas as lint areas (+ blocked / water)        NR.Hash(areas, yield) -> string      (pure) the mesh's mark
--   NR.Run(opt) -> res                                   the whole repair now (opt.yield: a job's job:step)     NR.Start() -> bool, why     the sliced run (a timer while it runs)
--   NR.Tick() / NR.Running() / NR.Reset()                NR.Undo() -> n                                         NR.Links() -> list {from, to, ...}   NR.Added() -> n   NR.Result() -> res
--   NR.Line() -> string | nil                            "N links added by the repair" (navmeshng_nav_check_now, the Navigation window)                   NR.Summary(res) -> string
-- Test seams: NR.State.Areas() -> list, .Source() -> "engine" | ..., .Busy() -> bool, .Walk() -> walk function, .Budget() -> seconds, .Connect(from, to), .Disconnect(from, to), .Print(line), .Cut(idFrom, idTo) -> bool (a link the sliver pass cut: navmeshng_navrepair_keep_cuts).

NavMeshNG = NavMeshNG or {}

NavMeshNG.AddCvar("navmeshng_navrepair", "1", "NM-18: 1 = when the map has loaded, the areas of the map's OWN navmesh that touch, are at a walkable height, have no wall, pane or locked door between them and are not linked get a link (in memory only, nothing is saved; strict: when in doubt no link; time-sliced by navmeshng_navprep_ms_per_frame). 0 = never. navmeshng_navrepair_undo takes the links back")

local NR = {}
NavMeshNG.NavRepair = NR

NR.STEP = 18 -- u: a soldier steps up this much
NR.FLAT = 2 -- u: a height change this small is a flat edge
NavMeshNG.AddCvar("navmeshng_navrepair_keep_cuts", "1", "NM-19 (fperf3, a bug fix): 1 = the runtime repair of the map's navmesh does not link again a pair of areas that the sliver pass (navmeshng_navsliver, navmeshng_navsteep) cut on purpose: both look at the same touching pairs, and a repair run after the pass (navmeshng_navrepair_now, a second look) gave 3 pairs = 6 links back on rp_downtown_v4c_v2. 0 = the old behaviour (they are linked again)")

NR.DELAY = 8 -- s after InitPostEntity (the check of sv_navcheck.lua starts at 5 s)
NR.HALF = 13 -- the body's half width
NR.FLOOR_UP, NR.FLOOR_DOWN = 20, 64 -- u: the floor under a point inside an area is looked for from this far above to this far under its height (as sv_navcheck.lua's probe)
NR.FAR = 48 -- u: the floor must be within this of the area's height (the check of sv_navcheck.lua calls an area "far" from the floor beyond it: the mesh lies there)
NR.AVOID = 128 -- NAV_MESH_AVOID
NR.REASONS = {"wall", "entity", "nofloor", "oneway", "avoid", "blocked", "isolated", "sliver"}
NR.State = {}

local HOOK = "NavMeshNG navrepair"
local links, count = {}, 0 -- the links this repair added: {from = area id, to = area id, class, dz, width, x, y, z}
local done -- {pre, post, res}: the mark of the repaired mesh
local bridges = {} -- fstairs1620: [area id] = {from, to} the bridge areas this repair made (a stair flight the engine linked one way only)
local bridged = {} -- ["idFrom:idTo"] = true: the pairs that have one
local result
local run -- {co, sliceEnd}
local orphans = {} -- [area id] = true: the areas with no link at all that the repair could not join to anything
local orphansSig -- fnavred: the area count of the mesh they were found on (a generated mesh that replaces it numbers its areas again: the ids are about another place)

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- pure

function NR.Enabled()
	return (NavMeshNG.Cvar("navmeshng_navrepair") or 0) > 0 and NavMeshNG.Require("NavLint") ~= nil -- NAVSPLIT1: the lint is in the addon navmeshng (nav/)
end

local function noop() end

-- the mark of a mesh: the number of areas, a sum over the areas (id and rounded footprint) and a sum over the links (the pair of indices: commutative, so the order links were
-- added in does not matter). Two reads of the same mesh give the same string; one link more changes it.
function NR.Hash(areas, yield)
	yield = yield or noop
	local M = 2147483629
	local geo, lnk = 0, 0

	for i = 1, #areas do
		if i % 64 == 0 then yield() end

		local A = areas[i]

		geo = (geo + (A.id or 0) * 7 + math.floor(A.x0 or 0) * 3 + math.floor(A.y0 or 0) * 5 + math.floor(A.x1 or 0) * 11 + math.floor(A.y1 or 0) * 13) % M

		for j in pairs(A.to or {}) do
			lnk = (lnk + (i * 73856093 + j * 19349663) % 16777259) % M
		end
	end

	return #areas .. ":" .. geo .. ":" .. lnk
end

-- the degree of an area: the links it has to and from the others
local function degrees(areas)
	local deg = {}

	for i = 1, #areas do deg[i] = deg[i] or 0 end

	for i = 1, #areas do
		for j in pairs(areas[i].to) do
			deg[i] = deg[i] + 1
			deg[j] = (deg[j] or 0) + 1
		end
	end

	return deg
end

-- Why a pair the lint found is NOT linked (strict), or nil to link it. u: an entry of NL.Lint's `unlinked` (class, missAB, missBA, why), A and B the lint areas, step: 18.
local function refusal(u, A, B, deg)
	if u.why ~= nil then
		-- the walk said wall / entity:<class> / nofloor
		if string.sub(u.why, 1, 7) == "entity:" then return "entity" end

		return u.why
	end

	-- a STEP pair (a height change over 2 u) with one way linked already: whoever made the mesh linked one way and not the other (on purpose, or he forgot: nobody can tell). A FLAT pair
	-- (within 2 u) with one way linked is a forgotten link: nobody cuts one way across a flat edge (gm_construct's only pair, areas 1321 / 2025)
	if math.abs(u.dz) <= NR.STEP and math.abs(u.dz) > NR.FLAT and (u.missAB ~= u.missBA) then return "oneway" end

	if bit.band(A.attr or 0, NR.AVOID) ~= 0 or bit.band(B.attr or 0, NR.AVOID) ~= 0 then return "avoid" end

	if A.blocked or B.blocked or A.water or B.water then return "blocked" end

	-- two areas that have no link with anything: a pair on an island nobody can reach. (ONE lonely area beside a connected one is the orphan case: it gets its link, e.g. area 4040 of the owner's gm_lakeview)
	if (deg[u.a] or 0) == 0 and (deg[u.b] or 0) == 0 then return "isolated" end

	return nil
end

-- The repair of a list of lint areas: {links = {{a, b, ida, idb, class, dz, width, x, y, z}} (a -> b, in the order of the pairs then a -> b before b -> a), pairs (the pairs that get at
-- least one link), unlinked (the lint's unlinked pairs), refused = {reason = n, ...}}. opt.walk(ax, ay, az, bx, by, bz) -> nil | reason (the body's sweep), opt.yield().
function NR.Plan(areas, opt)
	opt = opt or {}
	local NL = NavMeshNG.Require("NavLint")
	local lint = NL.Lint(areas, {walk = opt.walk, yield = opt.yield, step = NR.STEP, size = false})
	local deg = degrees(areas)
	local plan = {links = {}, pairs = 0, unlinked = #lint.unlinked, refused = {}, byClass = {}}
	-- NM-19 (fperf3): a link the sliver pass cut on purpose is not linked again (navmeshng_navrepair_keep_cuts); opt.cut(idFrom, idTo) -> bool is the seam
	local cut = (NavMeshNG.Cvar("navmeshng_navrepair_keep_cuts") or 0) ~= 0 and (opt.cut or NR.State.Cut) or nil

	-- the order is that of the lint's pairs (bucket order of the mesh): sort by the two indices so that the same mesh always gives the same list
	local list = lint.unlinked

	table.sort(list, function(p, q)
		if p.a ~= q.a then return p.a < q.a end

		return p.b < q.b
	end)

	for k = 1, #list do
		if opt.yield and k % 64 == 0 then opt.yield() end

		local u = list[k]
		local A, B = areas[u.a], areas[u.b]
		local why = refusal(u, A, B, deg)

		if why then
			plan.refused[why] = (plan.refused[why] or 0) + 1
		else
			local made = 0

			local function add(a, b, ida, idb)
				if cut and cut(ida, idb) then return end

				made = made + 1
				plan.links[#plan.links + 1] = {a = a, b = b, ida = ida, idb = idb, class = u.class, dz = u.dz, width = u.width, x = u.x, y = u.y, z = u.z}
			end

			if u.missAB then add(u.a, u.b, u.ida, u.idb) end
			if u.missBA then add(u.b, u.a, u.idb, u.ida) end

			if made > 0 then
				plan.pairs = plan.pairs + 1
				plan.byClass[u.class] = (plan.byClass[u.class] or 0) + 1
			else
				plan.refused.sliver = (plan.refused.sliver or 0) + 1 -- every link of the pair was cut by the sliver pass
			end
		end
	end

	-- ORPHANS: an area that has no link at all and that no planned link reaches: nothing can ever path to it (a stray area on a staircase: gm_lakeview 4040). Reported, and marked
	-- unusable for goals (the soldier's set of bad areas) when the repair is applied.
	plan.orphans = {}

	local reached = {}

	for _, l in ipairs(plan.links) do reached[l.a], reached[l.b] = true, true end

	for i = 1, #areas do
		if (deg[i] or 0) == 0 and not reached[i] then plan.orphans[#plan.orphans + 1] = i end
	end

	return plan
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- the engine

NR.State.Areas = function()
	return navmesh.GetAllNavAreas()
end

NR.State.Source = function()
	local NP = NavMeshNG.NavPrep

	-- who MADE the mesh, not where it was read from: a mesh of ours loaded again (no boot flow) is read by the engine and is still ours
	return NP and NP.MeshOrigin and (NP.MeshOrigin()) or "engine"
end

NR.State.Busy = function()
	local NP, NBT = NavMeshNG.NavPrep, NavMeshNG.NavBoot

	return NP and NP.Busy and NP.Busy() or NBT and NBT.Working() or false -- the boot flow is about to replace, save or reload the mesh
end

-- NM-19 (fperf3): the links the sliver pass took away (sv_navsliver.lua), by area id
NR.State.Cut = function(idFrom, idTo)
	local NSL = NavMeshNG.NavSliver

	return NSL ~= nil and NSL.WasCut ~= nil and NSL.WasCut(idFrom, idTo)
end

-- the number of areas now (a call of navmesh.GetAllNavAreas builds a table of every area: 15 ms on 7 400 areas, too much for a check made twice during the run)
NR.State.Count = function()
	return navmesh.GetNavAreaCount()
end

-- roomkey1 (B9): the orphans below are about ONE mesh: its identity (the bridge's Key), not its size. `Count` above stays the guard of a running pass (an area made or removed under it)
NR.State.Key = function()
	return NavMeshNG.Bridge.Key()
end

NR.State.Budget = function()
	return NavMeshNG.SliceSeconds()
end

NR.State.Connect = function(from, to)
	from:ConnectTo(to)
end

NR.State.Disconnect = function(from, to)
	from:Disconnect(to)
end

-- fstairs1620: the bridge areas of the stair links (lua/navmeshng/sv_navgaplinks.lua): made and removed in memory
NR.State.CreateArea = function(spec, attr)
	return NavMeshNG.NavGapLinks.State.CreateArea(spec, attr)
end

NR.State.RemoveArea = function(area)
	NavMeshNG.NavGapLinks.State.RemoveArea(area)
end

NR.State.Print = function(line)
	print(line)
end

-- The body's walk a -> b, as the generator's own sweep (NG.TraceWorld: one hull trace between the two points, one body wide, 18 u over the floor to 72), with the entities the soldier
-- cannot pass (the obstacle kinds: a locked door, a named or non-glass breakable, a func_wall, a PANE of glass too; a prop the map fixed in place), and the floor looked at under each end. A drop: across at the high
-- floor, then straight down (the straight line would clip the ledge). Returns nil (the body walks), "wall", "entity:<class>" or "nofloor".
NR.State.Walk = function()
	local out = {}
	local from, to = Vector(0, 0, 0), Vector(0, 0, 0)

	local function filter(ent)
		if ent:IsWorld() then return true end

		return NavMeshNG.Bridge.ObstacleKind(ent) ~= nil or NavMeshNG.Bridge.PropFixed(ent)
	end

	local hull = {start = from, endpos = to, mask = MASK_NPCSOLID, filter = filter, output = out, mins = Vector(-NR.HALF, -NR.HALF, NR.STEP), maxs = Vector(NR.HALF, NR.HALF, 72)}
	local line = {start = from, endpos = to, mask = MASK_NPCSOLID_BRUSHONLY, output = out}

	local function sweep(ax, ay, az, bx, by, bz)
		from:SetUnpacked(ax, ay, az + 1)
		to:SetUnpacked(bx, by, bz + 1)
		util.TraceHull(hull)

		if not (out.StartSolid or out.Hit) then return nil end

		local ent = out.Entity

		if IsValid(ent) and not ent:IsWorld() then return "entity:" .. ent:GetClass() end

		return "wall"
	end

	-- is there a floor under (x, y), within NR.FAR of the height z the area says? (an area that floats higher over anything solid is a lie of the mesh: nobody walks there)
	local function floorOk(x, y, z)
		from:SetUnpacked(x, y, z + NR.FLOOR_UP)
		to:SetUnpacked(x, y, z - NR.FLOOR_DOWN)
		util.TraceLine(line)

		return not out.StartSolid and out.Hit and math.abs(out.HitPos.z - z) <= NR.FAR
	end

	return function(ax, ay, az, bx, by, bz)
		if not (floorOk(ax, ay, az) and floorOk(bx, by, bz)) then return "nofloor" end

		if math.abs(bz - az) <= NR.STEP then return sweep(ax, ay, az, bx, by, bz) end

		return sweep(ax, ay, az, bx, by, az) or sweep(bx, by, az, bx, by, bz)
	end
end

-- The CNavAreas as lint areas, in the list's order: {id, x0, y0, x1, y1, zNW, zNE, zSE, zSW, attr, to, blocked, water}. opt.yield every 32 areas.
function NR.Read(list, opt)
	local yield = opt and opt.yield or noop
	local areas, index = {}, {}

	for i = 1, #list do
		if i % 32 == 0 then yield() end

		local a = list[i]
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)

		areas[i] = {id = a:GetID(), x0 = nw.x, y0 = nw.y, x1 = se.x, y1 = se.y, zNW = nw.z, zNE = ne.z, zSE = se.z, zSW = sw.z, attr = a:GetAttributes(), to = {},
			blocked = a.IsBlocked and a:IsBlocked() or false, water = a.IsUnderwater and a:IsUnderwater() or false}
		index[areas[i].id] = i
	end

	for i = 1, #list do
		if i % 32 == 0 then yield() end

		for _, b in ipairs(list[i]:GetAdjacentAreas()) do
			local j = index[b:GetID()]

			if j then areas[i].to[j] = true end
		end
	end

	return areas, index
end

local function skip(why)
	local res = {skipped = why, added = 0, refused = {}}

	return res
end

local function gates()
	if not NR.Enabled() then return "off" end

	if NR.State.Source() ~= "engine" then return "not the engine's mesh" end

	if NR.State.Busy() then return "a generation runs" end

	return nil
end

-- the repair, in one go (the yield of opt.yield is called wherever a loop could be long; a sliced run passes its own)
local function execute(opt)
	local yield = opt.yield or noop
	local why = gates()

	if why then return skip(why) end

	local t0 = SysTime()
	local list = NR.State.Areas()
	local count0 = NR.State.Count()

	if #list < 2 then return skip("no mesh") end

	local areas, index = NR.Read(list, {yield = yield})
	-- a link of the record that the mesh no longer has (navmesh.Reset + Load gave the first state back, or something else took it away) is not "added by the repair" any more
	if #links > 0 then
		local kept = {}

		for _, l in ipairs(links) do
			local i, j = index[l.from], index[l.to]

			if i and j and areas[i].to[j] then kept[#kept + 1] = l end
		end

		links, count = kept, #kept
	end

	-- fstairs1620: a bridge area the mesh no longer has is not a bridge any more (the first state came back)
	for id, b in pairs(bridges) do
		if not index[id] then
			bridges[id] = nil
			bridged[b.from .. ":" .. b.to] = nil
		end
	end

	local pre = NR.Hash(areas, yield)

	if done and pre == done.post then
		local res = skip("already repaired")
		res.pairs, res.added = done.res.pairs, done.res.added

		return res
	end

	-- a mesh that is the first state again (navmesh.Reset + Load): the earlier repair is gone with it
	if done and pre == done.pre then done, result = nil, nil end

	local walk = NR.State.Walk()
	local plan = NR.Plan(areas, {walk = walk, yield = yield})
	local lintLinks = #plan.links -- NM-19: before the stair gap links join the list

	-- fstairs1620 (lua/navmeshng/sv_navgaplinks.lua): the upward links of a stair flight the engine linked down only (its areas are 25 u apart, not touching: the lint above does not see them)
	plan.stairs, plan.stairsRefused = 0, {}

	local NG = NavMeshNG.NavGapLinks

	if NG and NG.Enabled() then
		local planned = {}

		for _, l in ipairs(plan.links) do planned[l.a .. ":" .. l.b] = true end

		local sp = NG.Plan(areas, {walk = walk, planned = planned, yield = yield, skip = function(idFrom, idTo) return bridged[idFrom .. ":" .. idTo] == true end})

		for _, l in ipairs(sp.links) do plan.links[#plan.links + 1] = l end

		plan.stairs, plan.stairsRefused = #sp.links, sp.refused
		plan.byClass.stairs = #sp.links > 0 and #sp.links or nil
	end

	-- the world changed while the plan was made (a generation began, the mesh was replaced): nothing is touched
	local why2 = gates()

	if why2 then return skip(why2) end

	if NR.State.Count() ~= count0 then return skip("the mesh changed") end

	local added = 0

	for k = 1, #plan.links do
		if k % 64 == 0 then
			yield()

			local why3 = gates()

			if why3 or NR.State.Count() ~= count0 then
				-- a generation began: the areas are gone, the links made so far went with them
				links, count = {}, 0

				return skip(why3 or "the mesh changed")
			end
		end

		local l = plan.links[k]
		local from, to = list[l.a], list[l.b]

		if IsValid(from) and IsValid(to) and l.bridge then
			-- fstairs1620: a climb over the step is an engine CLIMB_UP segment that a soldier does not make on a stair: the gap gets a strip of its own at the height of each edge
			local attr = bit.bor(bit.band(areas[l.a].attr or 0, NavMeshNG.NavGapLinks.STAIRS), bit.band(areas[l.b].attr or 0, NavMeshNG.NavGapLinks.STAIRS))
			local br = NR.State.CreateArea(l.bridge, attr)

			if br then
				local bid = br:GetID()
				count0 = count0 + 1 -- the mesh has one area more now: not a change made by someone else

				for _, pair in ipairs({{from, br, l.ida, bid}, {br, to, bid, l.idb}, {to, br, l.idb, bid}, {br, from, bid, l.ida}}) do
					NR.State.Connect(pair[1], pair[2])
					links[#links + 1] = {from = pair[3], to = pair[4], class = l.class, dz = l.dz, width = l.width, x = l.x, y = l.y, z = l.z}
					added = added + 1
				end

				bridges[bid] = {from = l.ida, to = l.idb}
				bridged[l.ida .. ":" .. l.idb] = true
				areas[l.a].to[l.b] = nil
			end
		elseif IsValid(from) and IsValid(to) then
			NR.State.Connect(from, to)
			links[#links + 1] = {from = l.ida, to = l.idb, class = l.class, dz = l.dz, width = l.width, x = l.x, y = l.y, z = l.z}
			areas[l.a].to[l.b] = true
			added = added + 1
		end
	end

	count = count + added

	orphans, orphansSig = {}, NR.State.Key()

	for _, i in ipairs(plan.orphans) do
		orphans[areas[i].id] = true
		NavMeshNG.Bridge.MarkBad(areas[i].id, "orphan")
	end

	-- the soldiers' memory of unreachable places (soldier/sv_placememory.lua) was written on the mesh as it was: a place behind a pair that is linked now is reachable
	if added > 0 then NavMeshNG.Bridge.ForgetPlaces() end

	-- NM-19 (fperf3): the run's OWN plan (the links it planned, a stair gap bridge counted as its four links; the pairs of the lint; `added` also holds the links of an earlier run that the mesh still has). A plan made earlier by a caller may be older than the world: the walk of a
	-- soldier breaks a pane or opens a door, a pair the lint held back (entity in the way) is free when the run starts and adds links the early plan never had.
	local planned = 0

	for _, l in ipairs(plan.links) do planned = planned + (l.bridge and 4 or 1) end -- a bridge (stair gap) is four links

	local res = {planned = planned, plannedLint = lintLinks, plannedPairs = plan.pairs, stairs = plan.stairs, stairsRefused = plan.stairsRefused, orphans = #plan.orphans, added = count, pairs = plan.pairs, unlinked = plan.unlinked, refused = plan.refused, byClass = plan.byClass, areas = #areas, seconds = SysTime() - t0, pre = pre}

	-- fstairs1620: a mesh with bridge areas is another mesh (more areas): the mark is taken from a new read of it, so that a second look finds the repair done
	if next(bridges) ~= nil then
		local after = NR.Read(NR.State.Areas(), {yield = yield})

		res.post = NR.Hash(after, yield)
	else
		res.post = NR.Hash(areas, yield)
	end

	done = {pre = pre, post = res.post, res = res}
	result = res

	if added > 0 then NavMeshNG.Bridge.Journal("nav_repair", {links = added, pairs = plan.pairs, areas = #areas}) end

	return res
end

function NR.Run(opt)
	if run then return skip("already running") end

	return execute(opt or {})
end

-- is this area one of the orphans the repair found (no link at all, nothing to join it to)? sv_navbad.lua asks while it builds its set
function NR.Orphan(id)
	return orphans[id] == true and (orphansSig == nil or orphansSig == NR.State.Key())
end

function NR.Links()
	return links
end

function NR.Added()
	return count
end

function NR.Result()
	return result
end

function NR.Running()
	return run ~= nil
end

-- one line for navmeshng_nav_check_now and the Navigation window; nil before the repair ran
function NR.Line()
	if not result and count == 0 then return nil end

	return string.format("[NavMeshNG] navmesh repair (navmeshng_navrepair): %d links added by the repair (in memory only; navmeshng_navrepair_undo takes them back)", count)
end

function NR.Summary(res)
	if res.skipped then
		return "[NavMeshNG] navmesh repair (navmeshng_navrepair): nothing done (" .. res.skipped .. ")" .. (count > 0 and (": " .. count .. " links added by the repair earlier") or "")
	end

	local parts = {}

	for _, k in ipairs(NR.REASONS) do
		if (res.refused[k] or 0) > 0 then parts[#parts + 1] = res.refused[k] .. " " .. k end
	end

	local extra = (res.stairs or 0) > 0 and (", " .. res.stairs .. " stair links up (navmeshng_navrepair_stairgap)") or ""

	return string.format("[NavMeshNG] navmesh repair (navmeshng_navrepair): %d of %d touching pairs that soldiers could not use got %d links added by the repair%s (%.2f s)", res.pairs,
		res.unlinked, res.added, (#parts > 0 and ("; left alone: " .. table.concat(parts, ", ")) or "") .. extra, res.seconds or 0)
end

-- Takes every link this repair added back. Returns how many.
function NR.Undo()
	local n = 0
	local byId = {}

	for _, a in ipairs(NR.State.Areas()) do
		byId[a:GetID()] = a
	end

	for _, l in ipairs(links) do
		local from, to = byId[l.from], byId[l.to]

		if from and to and IsValid(from) and IsValid(to) then
			NR.State.Disconnect(from, to)
			n = n + 1
		end
	end

	-- fstairs1620: the bridge areas go with their links
	for id in pairs(bridges) do
		if byId[id] then NR.State.RemoveArea(byId[id]) end
	end

	bridges, bridged = {}, {}
	links, count, done, result, orphans, orphansSig = {}, 0, nil, nil, {}, nil
	if n > 0 then NavMeshNG.Bridge.ForgetPlaces() end

	return n
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- sliced

local function finish(res)
	NavMeshNG.StopTick(HOOK)
	run = nil

	if res and not res.skipped and ((res.unlinked or 0) > 0 or (res.stairs or 0) > 0) then NR.State.Print(NR.Summary(res)) end
end

function NR.Tick()
	if not run then
		NavMeshNG.StopTick(HOOK)

		return
	end

	-- a generation that begins stops the run: the mesh is going to be replaced
	if NR.State.Busy() and coroutine.status(run.co) ~= "dead" then
		finish(nil)

		return
	end

	local mine = run
	local t0 = SysTime()
	run.sliceEnd = t0 + NR.State.Budget()

	local ok, res = coroutine.resume(run.co)
	local ms = (SysTime() - t0) * 1000

	if run ~= mine then return end -- the mesh was renewed inside the slice: the run is over

	run.ticks, run.ms = run.ticks + 1, run.ms + ms
	if ms > run.maxMs then run.maxMs = ms end

	if not ok then
		ErrorNoHalt("[NavMeshNG] navmesh repair: " .. tostring(res) .. "\n")
		finish(nil)

		return
	end

	if coroutine.status(run.co) == "dead" then
		if type(res) == "table" then res.ticks, res.tickMs, res.maxTickMs = run.ticks, run.ms, run.maxMs end

		finish(res)
	end
end

function NR.Start()
	if run then return false, "already running" end

	local why = gates()

	if why then return false, why end

	run = {ticks = 0, ms = 0, maxMs = 0}

	local function slice()
		if run and run.sliceEnd and SysTime() >= run.sliceEnd then coroutine.yield() end
	end

	run.co = coroutine.create(function() return execute({yield = slice}) end)
	NavMeshNG.EveryTick(HOOK, NR.Tick)

	return true
end

-- the delayed start is dropped when the state was reset in between (a test, a new map's InitPostEntity)
local epoch = 0

function NR.Reset()
	if run then NavMeshNG.StopTick(HOOK) end

	epoch = epoch + 1
	run, links, count, done, result, orphans = nil, {}, 0, nil, nil, {}
	bridges, bridged = {}, {}
end

-- the mesh was replaced (a restore, a generation): the links and the bridges recorded are about areas that are gone, and their ids name other areas now. The start planned after the map load stays planned.
NavMeshNG.Bridge.OnChanged("navrepair", function()
	if run then finish(nil) end

	links, count, done, result, bridges, bridged = {}, 0, nil, nil, {}, {}
end)

NavMeshNG.MapReady.Add("NavMeshNG navrepair", function()
	NR.Reset()

	local mine = epoch

	timer.Simple(NR.DELAY, function()
		if mine == epoch and NR.Enabled() then NR.Start() end
	end)
end)

concommand.Add("navmeshng_navrepair_now", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	local res = NR.Run({})
	NR.State.Print(NR.Summary(res))
end, nil, "NM-18: links the touching areas of the map's own navmesh that soldiers cannot use now (in memory only; once per mesh; superadmin or console)")

concommand.Add("navmeshng_navrepair_undo", function(ply)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end

	NR.State.Print("[NavMeshNG] navmesh repair: " .. NR.Undo() .. " links taken back")
end, nil, "NM-18: takes back the links the navmesh repair added (superadmin or console)")
