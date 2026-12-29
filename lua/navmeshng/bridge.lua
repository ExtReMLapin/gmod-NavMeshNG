-- NavMeshNG.Bridge (NAVSEP1, 2026-12-13): the ONE file of the navmesh addon that talks to the soldier addon, when there is one.
--
-- The nav files never name a module of the soldier addon: they call NavMeshNG.Bridge.X. Without the soldier addon each function answers a harmless default (the mesh identity is the map and
-- the number of areas, the soldier's marks and caches are nobody's, the node-graph fallback is an empty table). The soldier addon announces itself by setting NavMeshNG.Host (a plain table, written by the soldier addon: the functions are listed just below), in whatever order the two addons load; this file only reads it, at the time of each call.
--
--   Host.Module(name) -> the soldier's module `name` (its Brain, Ladder, NavBad...) or nil      Host.Key() -> the identity of the mesh      Host.Changed(reason)
--   Host.Cvar(name) -> the value of a setting of the soldier addon the tools read (gsol_ladders)      Host.Journal(kind, data)
--   (the soldier calls B.RunListeners itself when it renews the mesh, through its own mesh-change listener, so there is no Host.OnChanged)
--
--   B.Soldier() -> bool                    the soldier addon announced itself
--   B.Key() -> string                      the identity of the mesh (map:areas:fingerprint with the soldier; map:areas without)
--   B.Changed(reason)                      "the mesh was renewed": the listeners of this addon run, and the soldier's caches are dropped (one call, one run of each listener)
--   B.OnChanged(name, fn)                  a reset of this addon's own cache; also run when the SOLDIER renews the mesh (a restore of the map's mesh)
--   B.Journal(kind, data)                  a line of the soldier's journal, when it records
--   B.ResetHidingSpots()                   the soldier's lists of spots per area (and its cover cache) are dropped
--   B.AddHidingSpots(area) -> n            the cover spots of the soldier's cover geometry for a new area
--   B.ForgetPlaces()                       the soldier's memory of places (a link was added or removed)
--   B.CanBuildLadders() -> bool            the soldier has a ladder pass and its setting asks for it (the end of a build tests this first)
--   B.BuildLadders() -> ok, n | nil        the ladder links of the loaded map, when the soldier's setting asks for them
--   B.LadderEnds() -> Ladder | nil         the soldier's ladder reader (FromEntity, FindLanding)
--   B.LadderLanding(id, pos)               tells the soldier where the feet land at the top of nav ladder `id` (his climb reads it; one he did not make has no entry)
--   B.ObstacleKind(ent) -> kind | nil      "locked", "breakable", "glass", "fixed" for a door, a pane, a func_wall...: this addon's own rule, with the soldier too (the mesh is saved: the same for both)
--   B.ObstacleStart() / ObstacleDone() / ObstacleCount()    the entity-link pass of the soldier (it prices the links on HIS paths: nothing in this addon asks for it)
--   B.PropFixed(ent) -> bool               a solid prop the map made and nobody moves: the same rule
--   B.PropFloor(ent) -> bool               such a prop that is walked on: a prop_dynamic nothing can move, take away or break, or a plank
--   B.MarkBad(id, why) / B.UnmarkBad(id, why) / B.ClassifyBad(area) -> "nohull" | ...    the soldier's set of bad areas
--   B.Fallback() -> table                  the node-graph mesh state (builtFor, lastBuild, PieceSizes(), NavUnreadable(), RetryRead()): the soldier's, or an empty one
--   B.SetJumpEdges(edges, n) -> bool       the climb links the soldier's follower jumps at
--   B.LightEnabled() -> bool               the soldier's switch for the stored light (on without a soldier)
--   B.GeometrySpotsWanted() / B.JumpEdgesWanted() -> bool   the soldier's switches for the hiding spots by geometry and the jump links (off without a soldier)
--   B.HasLightData() -> bool               the soldier's own light data (a mesh made by the engine)
--   B.SoldierCvar(name) -> value | nil
--   B.SoldierDirs() -> {{dir, kind}}       the data/ folders of the soldier addon that the cleanup command may list ("cache" | "file", like NM.OUR_DIRS): none without a soldier; Host.Dirs() when the host gives one
-- Research read: (NAVSPLIT1 analysis)

NavMeshNG = NavMeshNG or {}

local B = NavMeshNG.Bridge or {}
NavMeshNG.Bridge = B

local listeners, order = B.listeners or {}, B.order or {}
B.listeners, B.order = listeners, order

local function host()
	return NavMeshNG.Host
end

local function module(name)
	local h = host()

	return h and h.Module and h.Module(name) or nil
end

function B.Soldier()
	return host() ~= nil
end

function B.SoldierCvar(name)
	local h = host()

	return h and h.Cvar and h.Cvar(name) or nil
end

-- the data/ folders of the soldier addon that navmeshng_nav_cleanup may list: its node-graph caches and its journals. The host may name them (Host.Dirs); a host that does not gets the
-- soldier's own names (gsol_navfallback: the tiles planned from a map's .ain, gsol_traces: the journals). No soldier: none, this addon never names a folder that is not its own.
function B.SoldierDirs()
	local h = host()

	if not h then return {} end

	if h.Dirs then return h.Dirs() or {} end

	return {{dir = "gsol_navfallback", kind = "cache"}, {dir = "gsol_traces", kind = "file"}}
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The identity of the mesh

function B.Key()
	local h = host()

	if h and h.Key then return h.Key() end

	return game.GetMap() .. ":" .. navmesh.GetNavAreaCount()
end

-- the listeners of this addon, in the order they were registered; an error in one is reported once and the others run
function B.RunListeners(reason)
	for _, name in ipairs(order) do
		local fn = listeners[name]

		if fn then
			local ok, err = pcall(fn, reason)

			if not ok then NavMeshNG.Fault.Report("mesh change listener " .. name, err) end
		end
	end
end

function B.OnChanged(name, fn)
	if not table.HasValue(order, name) then order[#order + 1] = name end -- a name taken off (nil) keeps its place

	listeners[name] = fn
end

function B.Changed(reason)
	local h = host()

	if h and h.Changed then
		-- the soldier counts the new generation and runs ITS listeners, among them the one that calls B.RunListeners (the soldier's host file): every listener runs once
		return h.Changed(reason)
	end

	B.RunListeners(reason)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- Journal, caches and marks of the soldier

function B.Journal(kind, data)
	local h = host()

	if h and h.Journal then h.Journal(kind, data) end
end

function B.ResetHidingSpots()
	local brain = module("Brain")

	if brain and brain.ResetHidingSpots then brain.ResetHidingSpots() end

	local cover = module("CoverGeo")

	if cover and cover.Reset then cover.Reset() end -- its own per-area cache is read through the same spots
end

function B.AddHidingSpots(area)
	local cover = module("CoverGeo")

	return cover and cover.AddToArea and cover.AddToArea(area) or 0
end

function B.ForgetPlaces()
	local memory = module("PlaceMemory")

	if memory and memory.Reset then memory.Reset() end
end

-- the soldier has a ladder pass AND its setting asks for it (gsol_ladders 1). It runs at the end of a build only when this addon makes no ladder itself (navmeshng_navgen_ladders 0): both would make each ladder twice
function B.CanBuildLadders()
	local ladder = module("Ladder")

	return ladder ~= nil and ladder.BuildNavLadders ~= nil and B.SoldierCvar("gsol_ladders") == 1
end

-- NAVREVIEW1-b: false = the soldier's slice of milliseconds for the joins of the ladder ends (gsol_ladders_slice_ms, 0 = all in one call: the old behaviour, ladders
-- skipped above NP.LADDERS_MAX areas); the joins that do not fit in the call finish on the next frames
function B.LadderSliceMs()
	return B.SoldierCvar("gsol_ladders_slice_ms") or 0
end

function B.BuildLadders()
	if not B.CanBuildLadders() then return nil end

	local ms = B.LadderSliceMs()

	return pcall(module("Ladder").BuildNavLadders, ms > 0 and {sliceMs = ms} or nil)
end

function B.LadderEnds()
	local ladder = module("Ladder")

	if ladder and ladder.FromEntity and ladder.FindLanding then return ladder end

	return nil
end

-- somebody reads them
function B.WantsLandings()
	local ladder = module("Ladder")

	return ladder ~= nil and ladder.landing ~= nil
end

function B.LadderLanding(id, pos)
	local ladder = module("Ladder")

	if ladder and ladder.landing then ladder.landing[id] = pos end
end

-- the walls of the mesh: this addon's own rule (navgen/sv_navobstacle.lua), whoever is there
function B.ObstacleKind(ent)
	return NavMeshNG.Require("NavObstacle").KindOf(ent)
end

function B.ObstacleStart()
	local o = module("NavObstacle")

	if o and o.Start then o.Start() end
end

function B.ObstacleDone()
	local o = module("NavObstacle")

	return o ~= nil and o.Done ~= nil and o.Done() == true
end

function B.ObstacleCount()
	local o = module("NavObstacle")

	return o and o.Count and o.Count() or 0
end

function B.PropFixed(ent)
	return NavMeshNG.Require("NavObstacle").IsFixed(ent)
end

function B.PropFloor(ent)
	return NavMeshNG.Require("NavObstacle").IsFloor(ent)
end

function B.MarkBad(id, why)
	local b = module("NavBad")

	if b and b.Mark then b.Mark(id, why) end
end

function B.UnmarkBad(id, why)
	local b = module("NavBad")

	if b and b.Unmark then b.Unmark(id, why) end
end

function B.ClassifyBad(area)
	local b = module("NavBad")

	return b and b.Classify and b.Classify(area) or nil
end

-- the soldier's switch "use the stored light where the mesh has none" (its setting, on by default; no soldier: on)
function B.LightEnabled()
	local v = B.SoldierCvar("gsol_navdata_light")

	return v == nil or v == 1
end

-- the soldier's switches that shape what the generator adds for HIM (his settings; without a soldier: off)
function B.GeometrySpotsWanted()
	return B.SoldierCvar("gsol_navgen_hidespots") == 1
end

function B.JumpEdgesWanted()
	return B.SoldierCvar("gsol_navfallback_jumps") == 1
end

function B.HasLightData()
	local v = module("NavVis")

	return v ~= nil and v.HasLightData ~= nil and v.HasLightData() == true
end

function B.SetJumpEdges(edges, n)
	local f = module("NavFallback")

	if not f then return false end

	f.jumpEdge, f.jumpLinks = edges, n

	return true
end

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The node-graph fallback: the soldier's, or an empty one that answers what "nothing was built from a node graph" answers

local own = B.ownFallback or {}
B.ownFallback = own

-- the sizes of the pieces of the mesh (every area: the number of areas of its piece), a union-find over the links; a connection one way is a connection here
function own.PieceSizes()
	local parent = {}

	local function find(i)
		local root = i

		while parent[root] ~= root do root = parent[root] end

		while parent[i] ~= root do parent[i], i = root, parent[i] end

		return root
	end

	local areas = navmesh.GetAllNavAreas()

	for _, a in ipairs(areas) do parent[a:GetID()] = a:GetID() end

	for _, a in ipairs(areas) do
		for _, n in ipairs(a:GetAdjacentAreas()) do
			local ra, rn = find(a:GetID()), find(n:GetID())

			if ra ~= rn then parent[ra] = rn end
		end
	end

	local count, sizes = {}, {}

	for _, a in ipairs(areas) do
		local r = find(a:GetID())
		count[r] = (count[r] or 0) + 1
	end

	for _, a in ipairs(areas) do sizes[a:GetID()] = count[find(a:GetID())] end

	return sizes
end

function own.NavUnreadable() return false end

function own.RetryRead() return false, "needs the soldier addon" end

function B.Fallback()
	return module("NavFallback") or own
end
