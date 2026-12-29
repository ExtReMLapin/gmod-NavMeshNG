-- Map preparation: what the map has for walking, and a mesh made by the addon's own generator when it has none.
--
-- N-2 (research T3 "Prepare this map" command): `navmeshng_nav_prepare` (superadmin) reports in chat and console what the map has (a .nav file? out of date? a
--     node graph? how many areas? connected in how many pieces?). With the argument `generate` it builds a mesh IN MEMORY with the generator of
--     lua/navmeshng/navgen (progress printed while it runs, spread over frames) and reports; with `generate save` it also writes the areas to
--     data/navmeshng_nav/<map>.json. NOTHING is ever written to garrysmod/maps (no .nav): saving to the engine's file is a separate step for the owner
-- (navmesh.Save replaces maps/<map>.nav without asking). That separate step now exists: navmeshng_nav_save
--     (sv_navsave.lua, NAVSAVE-1: a typed command, a backup first, never by itself).
-- N-3 (the .ain node graph fallback itself is soldier/sv_navfallback.lua: NF.ParseAin, PlanTiles, Build, Ensure): a map with NEITHER a .nav nor an .ain
--     gets a coarse mesh from the same generator when navmeshng_fallback_generate is 1 (default 0): NF.Ensure starts it, in the background, over several frames.
--     The generator is only USED here (seeds without an engine mesh: NG.BuildSeeds, NG.Sample, NG.Rectangles, NG.Links, NG.Keep, NG.ToNavMesh).
--
--   NP.ParseNavHeader(reader) -> {version, subVersion, bspSize, analyzed} | nil, reason      the .nav file's header
--   NP.NavState(header, bspSize) -> "ok" | "out_of_date" | "unknown"
--   NP.PieceSummary(sizes) -> {areas, pieces, biggest, fraction}                              from NF.PieceSizes()
--   NP.Report(facts) -> lines                                                                the text of the command (a pure function)
--   NP.ParseArgs(args) -> {generate, save, fine, unknown}
--   NP.PlanMesh(W, spec, opt) -> plan | nil, reason       seeds, sampling, rectangles, links, keep: pure over the world seam W (tests use a made-up one)
--   NP.Generate(opts) -> result | nil, reason             plan + the areas in memory (navmesh.CreateNavArea), in the caller's frames (opts.tick)
--   NP.Start(opts, onDone) -> started, reason             the same, spread over frames by a timer that lives only while it runs
--   NP.Snapshot() / EncodeSnapshot / DecodeSnapshot / Save() / SavePath(map)    the areas as plain data, and data/navmeshng_nav/<map>.json

NavMeshNG = NavMeshNG or {}

local NP = {}
NavMeshNG.NavPrep = NP

NP.COARSE_CELL = 26 -- a cell the width of the body: a quarter of the cells of the fine grid (13), so a big map is affordable
NP.FINE_CELL = 13
NP.SAVE_DIR = "navmeshng_nav"
NP.LADDERS_MAX = 10000 -- O3: above this many areas the ladders are not joined to a built mesh at the end (one call: 7 s on 39 561 areas); NAVREVIEW1-b: only when gsol_ladders_slice_ms is 0, otherwise the joins run in slices
NP.PIECES_MAX = 20000 -- O3: above this many areas the report does not count the connected pieces (a walk over every link in one frame: 11 s on gm_boreas)
NP.SLICE = 0.008 -- seconds of work per frame while a generation runs (the default of navmeshng_navprep_ms_per_frame)

NavMeshNG.AddCvar("navmeshng_fallback_generate", "0", "1: on a map with neither a navmesh nor a node graph (.ain), build a coarse mesh in memory with the addon's generator (a few seconds to a minute, spread over frames; never written to maps/); 0: soldiers cannot walk there (N-3)")
NavMeshNG.AddCvar("navmeshng_fallback_generate_cell", "13", "Side in units of the grid of the mesh built on a map with none: 13 (the default since 2026-12-13: the most and the best areas; when the map is too big for it, the 26 u grid is used instead, once) or 26 (the body's width: a quarter of the memory and time)")
NavMeshNG.AddCvar("navmeshng_fallback_generate_cap", "0", "Most grid cells a mesh of the addon's generator may use; 0 (the default) = what the memory cap allows (10 GB on a 64-bit game, 1.5 GB on a 32-bit one; 220 bytes a cell at the peak: about 7 million cells for 1500 MB). The cells are estimated BEFORE the build: a bigger map is refused at once with the numbers instead of eating the memory")
NavMeshNG.AddCvar("navmeshng_navprep_ms_per_frame", "8", "O3: milliseconds of work per frame of a generation of the addon's navmesh generator (navmeshng_nav_prepare generate, navmeshng_fallback_generate): every phase (sampling, rectangles, links, areas) hands the frame back after this, so the game does not freeze (1 to 100; more = faster but jerkier)")
NavMeshNG.AddCvar("navmeshng_navprep_idle_ms_per_frame", "30", "NAVSPEED3: milliseconds of work per frame of a generation (and of the passes that follow it) while NO human player is connected (a dedicated server alone, a server with only bots): nobody feels a long frame there, and 30 ms instead of 8 made the same generation 7 to 15 % faster on a real-time server ( 6.1). With a human connected the 8 ms of navmeshng_navprep_ms_per_frame stay. The larger of the two numbers is used. 0 = off, always navmeshng_navprep_ms_per_frame (0 to 100; 0 turns it off)")
NavMeshNG.AddCvar("navmeshng_navprep_keep_awake", "1", "1 (default) = while the addon builds or works on the mesh, a dedicated server with no player is kept awake (sv_hibernate_think 1, put back to 0 after): a hibernating server runs no Lua at all, so the build would stop until somebody joins. 0 = never touch sv_hibernate_think")
NavMeshNG.AddCvar("navmeshng_nav_cache_generate", "1", "NAVSPEED4: 1 (default) = `navmeshng_nav_prepare generate replace` (and the Navigation window's Generate) reads the mesh it made earlier for this map from data/navmeshng_nav/<map>_cache.json instead of building it again when the file's signature fits (the same map file, generator version, grid, decomposition and every option that changes the areas): 6 s for 14 594 areas against 61 s (gm_lakeview; most of the 6 s is the engine taking the old areas away), the mesh is the same (corners, attributes, links), the hiding spots and the blocked marks are computed again as after a build; after a build the file is written (about 2.4 MB, in data/, never in maps/). Any other option, another map file or a new generator version builds it. Add the word `fresh` to build it once without the cache. 0 = never read and never written")
NavMeshNG.AddCvar("navmeshng_fallback_generate_links", "1", "O3 E7 / NAV-PARITY NM-8: 1 (the default since fmatrix, 2026-11-27: the engine's meshes have these links, ours had none; measured on rp_downtown, paths possible between 200 point pairs 96 -> 122 against 139 / 149 for the engine) = the mesh our generator builds (navmeshng_fallback_generate, navmeshng_nav_prepare generate) also gets one-way links: a climb onto a ledge up to 54 u, a jump across a gap up to 150 u, a fall of 40 to 200 u; 0 = walking links only")
NavMeshNG.AddCvar("navmeshng_navgen_attributes", "1", "O3 E8 (ON by default since 2026-12-13, owner: options are on unless there is a reason): 1 = the mesh our generator builds marks its areas STAIRS (steps, not a ramp), CLIFF (an edge over a drop of 300 u), NO_JUMP (a ceiling under 90 u) and PRECISE (a corridor the body barely fits), as the engine's generator does; they act on the soldier only with the soldier addon's nav_stairs, nav_cliff and nav_attributes settings. 0 = no attribute")
NavMeshNG.AddCvar("navmeshng_navgen_stairs_flights", "1", "NAVREVIEW1-c: 1 = with navmeshng_navgen_attributes, the treads of every staircase of the generated mesh (our generator cuts a flight into one flat area per step, so the per-area rule never marked one: gm_construct, 8 real flights, 0 marked) get STAIRS, found by the staircase reader (all risers of the flight 6 u or more, a climb of 12 u or more; a hillside of 2 to 5 u steps is not a staircase); 0 = only the per-area rule")

NavMeshNG.AddCvar("navmeshng_navgen_edge_reach", "1", "NM-15: 1 (default) = an area of the addon's navmesh generator whose side has no neighbour (a wall, a curb, a drop beside it) reaches out to the last place where the soldier's body was measured to fit, instead of stopping on the centre of its last grid cell (on the 26 u grid that left a band of 0 to 26 u along every wall without an area: half of the floor our mesh missed on rp_downtown); 0 = stop on the cell centres as before")
NavMeshNG.AddCvar("navmeshng_navgen_step_sweep", "1", "1 (default) = the addon's navmesh generator crosses a step (a riser up to the step height, 18 u) when a body kept level with the HIGHER tread passes, as a walking body does, and not only when the straight diagonal line does: on a flight of 16 u risers the diagonal hit the lip of the tread for some places of the grid, and the stairs were cut in pieces with no link (gm_melancholia); 0 = the diagonal only, as before")
NavMeshNG.AddCvar("navmeshng_navgen_crouch", "1", "NM-11 (NAVREVIEW1-c): 1 (default) = the addon's navmesh generator also makes areas where only a CROUCHED soldier fits (a ceiling between 43 and 72 u over the floor: a crawl under a stair, a duct, a low lintel) and marks them CROUCH, as the engine's own generator does (gm_construct: 13 such areas in the engine's mesh, none before). Without this the mesh is cut at every low passage. The soldier crosses them crouched (hull cut to 36 u, walk 90 u/s) while the soldier addon's nav_crouch_real setting is 1 (its default); with that convar at 0 the area is only a place to go round (cost x3). 0 = no area under a ceiling lower than 72 u, as before")
NavMeshNG.AddCvar("navmeshng_navgen_water", "1", "NAVWATER1: 1 = the generator makes no cell and no area where the floor lies under more than navmeshng_navgen_water_depth (64 u by default, the depth the soldier's path refuses, sv_nav.lua DEEP_WATER) of water: the lake bed is never sampled, so it costs no trace, no memory and no area. Measured on the fine grid (navmeshng_nav_prepare generate replace, 2026-12-13): gm_lakeview 14 589 -> 11 162 areas (-23 %), 1.66 M -> 0.85 M cells (-49 %), 57 s -> 36 s; with a depth of 48 u 7 254 areas (-50 %), 0.37 M cells (-78 %), 23 s (the big plateau of that lake is 63 u under the surface: the soldier wades it, so a depth of 64 keeps it); gm_construct 34 336 -> 33 418 areas (-2.7 %). The floor the soldier can walk is unchanged (engine floor covered 100 % of the engine areas that are not under deep water on gm_construct, 93.3 % both ways on gm_lakeview; areas reachable from the spawn 3 122 -> 2 204 on gm_construct = the lake bed only, 2 190 -> 2 190 on gm_lakeview; the gate and its 10 walks pass). ON by default since NAVWADE1 (2026-12-13): a soldier thrown INTO deep water has no area under him and the engine path has no start, so his wade-out reaction (soldier/sv_wade.lua) now walks straight to the nearest dry ground (the soldier addon's wade_straight setting at 1) until an area is near: gm_construct lake 760 u from the shore out in 4.1 to 4.6 s (4.2 to 4.5 s with the lake bed), gm_lakeview depth 64 and 48 out of the water in 5 to 12 s where the old path stayed waist-deep in the lake after 40 s. With that setting at 0 turn this off too. 0 = everything the body fits in is meshed, the lake bed too (as before)")
NavMeshNG.AddCvar("navmeshng_navgen_headroom", "2", "NAV-CROUCHGATE: 2 (default) = the addon's navmesh generator asks for this many u more FREE AIR over the body than the body's height (72 u standing, 37 u crouched) before it makes a cell: the body is proved at the cell centre on the floor, but the area made of the cell reaches half a cell further (up to 1.8 u higher on a ramp) and its surface floats up to 2 u over the floor, so a cell that had only a hand's breadth under a roof gave an area whose edge had no room for the body (gm_construct, the engine's low rooms at (-2938, -962) and (-1970, 6325): 3 links whose portal sweep hit the roof, 2 waypoints of the engine's paths inside the roof). Measured on gm_construct: 10 standing and 8 crouch cells of 590 725 are dropped (0.003 %), the 20 CROUCH areas and the 10 walks stay, the gate counts 3 links that hit the world instead of 6. 0 = the generator as before (the exact fit, nothing asked of the roof). Range 0 to 6; changes the mesh made by `navmeshng_nav_prepare generate`: a cached mesh of another value is made again")
NavMeshNG.AddCvar("navmeshng_navgen_water_depth", "64", "NAVWATER1: with navmeshng_navgen_water 1, the depth of water (u over the floor, 16 to 200) beyond which a cell is not made. 64 = the soldier's own rule (sv_nav.lua DEEP_WATER: he wades up to his waist and his path refuses deeper areas), so no walkable floor is lost. Less drops more: 48 halves gm_lakeview (a plateau 63 u under the surface goes), but a ford 50 to 63 u deep is then cut")
NavMeshNG.AddCvar("navmeshng_navgen_skybox", "1", "NAVSKY1: 1 (default) = the addon's navmesh generator leaves the 3D SKYBOX out: the toy miniature of the map that a map keeps in a sealed room far from the real one (a room around its sky_camera, closed by sky brushes, which nobody can walk to) gets no seed, no cell and no area. Measured on the fine grid with navmeshng_nav_prepare generate replace (2026-12-13): gm_construct 34 336 -> 3 524 areas (the 30 812 of the toy, 92 %), 5.89 M -> 0.60 M cells, 160 -> 15 s, every area of the engine's mesh still covered, areas reachable from the spawn unchanged, 10 of 10 walks; gm_flatgrass (26 u) 8 032 -> 388 areas and its fine grid, refused by the memory cap before, builds; gm_lakeview unchanged. The room is found by six lines from the sky_camera through the toy to its sky brushes; a room that is not sealed, or that holds a spawn or a ground node, is not used. 0 = the toy is meshed as before")
NavMeshNG.AddCvar("navmeshng_navgen_nudge", "1", "NM-15: 1 (default) = the addon's navmesh generator also tries a grid cell with the soldier's body moved a little to the side (6 or 11 u) when it does not fit at the cell's centre, so a door or an alley only a little wider than the body is not missed by the coarse 26 u grid (rp_downtown: most of the paths the engine's mesh has and ours lacked); 0 = the body is tested at the cell centres only")
NavMeshNG.AddCvar("navmeshng_navgen_entities", "2", "NM-15: what the addon's navmesh generator treats as a wall besides the map itself. 2 (default) = a door that opens (func_door, func_door_rotating when not locked; prop_door_rotating always, its lock is the game's affair) is NOT a wall, so the rooms behind closed doors are joined to the street as in the engine's own mesh; a locked func_door / func_door_rotating, a func_wall / func_brush, a breakable, a pane of glass and a prop the map itself fixed in place (a solid prop_dynamic, a prop_physics the mapper froze; never one a player or a script spawned) are walls. 1 = the same but a pane of glass a soldier may break is not a wall either. 0 = every brush entity is a wall, closed doors included (before NM-15: a closed door cut the mesh in two)")
NavMeshNG.AddCvar("navmeshng_navgen_provider", "1", "what tells the addon's navmesh generator where the walls and the floors are: 1 (default) = the map file, read once at the start of a generation (its brushes, terrain and static props), with an engine trace only where the file alone leaves a doubt: the same mesh, about two times sooner; 0 = engine traces only, as before. When the map file cannot be read the engine traces are used, and the console says why")
NavMeshNG.AddCvar("navmeshng_navgen_bsp_seeds", "1", "NM-15: 1 (default) = a generation of the addon's navmesh with seed=spawns also starts from the map's own floor: every face of the map's BSP file that looks up (and the outdoor terrain) gives a starting point every 128 u, so a floor that no spawn, ground node or probe of the lattice reached (a building's rooms, an upper storey) gets areas too; 0 = spawns, ground nodes and the lattice only")
NavMeshNG.AddCvar("navmeshng_navgen_decomp", "best", "NM-16: how the addon's navmesh generator cuts the walkable floor into areas. best (default) = from each corner it takes the biggest, squarest rectangle that fits in four directions (gm_construct, 26 u grid: 39 594 areas -> 25 806, areas with a side of 30 u or less 61 % -> 12 %, near the engine's own mesh); greedy = the rows-first cover used before NM-16 (long thin strips along ragged and diagonal edges); fat = rectangles grown from the middle of open floor (an option); largest = the biggest free rectangle of the whole floor first, then the next biggest, the thin leftovers joined by the merge passes (NAVSOTA1 R2; OFF by default because the generator gate is RED with it: on gm_construct 26 u, crouch rooms give 7 bad path points where the limit is 0, `best` has 2 there; measured on the 13 u product grid: 34 336 -> 20 881 areas, soldier path nodes expanded 61 -> 22 (median of 30 paths), areas with a side of 2 cells or less 19 % -> 16 %, but the cover alone takes 49 s instead of 10 s and grows the Lua memory by 800 MB instead of 269 MB; gm_lakeview: paths 50 % longer)")
NavMeshNG.AddCvar("navmeshng_navgen_borders", "1", "1 (default) = after the floor is cut into areas, the addon's navmesh generator cuts each area and its neighbours again and keeps the cut with the shorter borders and fewer areas: a bot that walks crosses fewer borders, and each border on its path costs CPU time at every tick (gm_lakeview: borders 75 % shorter, 12 000 -> 8 500 areas); 0 = the first cut stays")
NavMeshNG.AddCvar("navmeshng_navgen_edge_rows", "1", "NM-16: 1 (default) = in a mesh of the addon's navmesh generator, the row of floor along a wall that a door frame, a skirting board or a pipe broke into thin strips (the fine 13 u grid: a corridor came out as one area and a chain of 13 u strips along each wall) joins the big area beside it, frames included (a gap of at most one body wide, 60 % of the row present, a floor under the gaps); 0 = the strips stay as before")
NavMeshNG.AddCvar("navmeshng_navgen_merge", "1", "NM-16: 1 (default) = in a mesh of the addon's navmesh generator, two areas of FLAT floor side by side with the same width, the same height (2 u) and nothing between them (no wall, rail, step or door frame) become ONE area, as the engine's generator merges its own (a corridor is one long area instead of several pieces); stairs and ramps are never merged; 0 = no merge, as before")
NavMeshNG.AddCvar("navmeshng_navgen_touch_links", "1", "NM-16: 1 (default) = in a mesh of the addon's navmesh generator, two areas whose edges touch at a height a soldier walks (a step of up to 18 u, or down 30 u) and that have no link get one when the soldier's body passes between them (the owner's words: areas that are close but not linked); 0 = only the links of the sampling grid, as before")
NavMeshNG.AddCvar("navmeshng_navgen_prune_local", "2", "NM-16: the addon's navmesh generator removes a link between two areas whose shared edge is narrower than one grid cell, varies in height or ends against a riser (soldiers used to stall there) only when the two areas stay joined by a SHORT way round: at most this many links (2 = around one area, a corner beside the narrow edge). Before NM-16 any way round counted, even the whole staircase, and two areas that touch on a stair were left unlinked (0 = that old rule)")
NavMeshNG.AddCvar("navmeshng_navgen_stair_exempt", "1", "NM-18 follow-up: 1 (default since 2026-12-05, owner decision) = the addon's navmesh generator keeps a link between two treads of a staircase (both areas at most 40 u deep, floors 2 to 18 u apart) when its stall rules (narrow portal, riser beside the portal) would cut it because another way round exists: the flight keeps every step (STAIR-n; gm_lakeview: flights with an unlinked tread 12 -> 4 of 237). 0 = the rules cut as before (measured on gm_lakeview, NM-18)")
NavMeshNG.AddCvar("navmeshng_navgen_relink", "1", "NM-16: 1 (default) = the addon's navmesh generator puts back the links between two areas that it removed for a narrow shared edge when, once the areas reach out to the walls (navmeshng_navgen_edge_reach), the edge is 13 u wide or more; and it keeps a link three grid cells wide or more whose edge ends beside a riser (the riser rule of ng6 was measured on one-cell edges; on gm_lakeview it cut links up to 481 u wide); 0 = as before")
NavMeshNG.AddCvar("navmeshng_navgen_shift_hold", "1", "NM-16: 1 (default) = an area of the addon's navmesh generator that was moved a few units to follow the soldier's body through a narrow door (navmeshng_navgen_nudge) stops its moved side where the area beside it starts, so it never overlaps that area (two areas covering the same floor confuse the soldier's position); 0 = the whole area moves as before")
NavMeshNG.AddCvar("navmeshng_navgen_ledge_walk", "1", "fpinkstair (a defect fix, found on the Workshop map gm_pinkhouse): 1 (default) = when the addon's navmesh generator tests whether a soldier can walk between two touching areas a step apart (<= 18 u) and the straight line is refused because the body's back edge is still over the ledge it leaves (the landing of a stair above the first tread: the first floor of the Pink House was cut off, no link up or down), it also tries the way a walker takes: level to the edge then the drop (down), lift then level (up); a wall in the way still refuses it; 0 = the straight line only, as before")
NavMeshNG.AddCvar("navmeshng_navgen_drop_slivers", "1", "fsliverdoor (a defect fix, found on the Workshop map gm_floot_derws): 1 (default) = the addon's navmesh generator drops a narrow area (a side under 32 u) that the soldier's body fits at none of nine places of and that no sweep along it crosses (a row of floor between a wall and the big area beside it, next to a door frame): the sliver pass NM-19 used to cut its links and leave it, so a soldier standing there had no start area for his path. Never dropped when it is the only bridge between two parts of the mesh. 0 = as before")
NavMeshNG.AddCvar("navmeshng_navnote_keep", "1", "NAVNOTE: 1 = a generation keeps a small summary of itself for navmeshng_navnote (the seeds, the seeds it rejected, the rectangles NG.Keep dropped with their footprint; at most 200 000 numbers, none of the grid): it lets the note say WHY a spot has no zone. Invisible, the mesh is byte-identical; 0 = keeps nothing")
NP.DIAG_MAX = 200000 -- the hard cap on the numbers kept by navmeshng_navnote_keep

local ABORT = {} -- thrown by the progress callback when the cap is passed

-- NAVSPLIT1: the hiding-spot module and the generator are in the addon navmeshng (nav/): NavMeshNG.RequireNav answers the table, or nil and the message of the missing addon
local function loadHD()
	return NavMeshNG.Require("NavHiding")
end

local function loadNG()
	return NavMeshNG.Require("NavGen")
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The .nav file's header: magic, version, (version >= 10) sub version, (version >= 4) the size of the .bsp it was built for, (version >= 14) analyzed.
-- The engine itself warns "the navigation mesh was built using a different version of this map" when that size differs.

function NP.ParseNavHeader(f)
	local magic = f:ReadLong()

	if magic ~= bit.tobit(0xFEEDFACE) then
		return nil, "not a navigation mesh file"
	end

	local version = f:ReadLong()

	if not version or version < 1 or version > 100 then
		return nil, "not a navigation mesh file (version " .. tostring(version) .. ")"
	end

	local h = {version = version, subVersion = 0, analyzed = false}

	if version >= 10 then
		h.subVersion = f:ReadLong()
	end

	if version >= 4 then
		local size = f:ReadLong()
		h.bspSize = size and size < 0 and size + 4294967296 or size
	end

	if version >= 14 then
		h.analyzed = (f:ReadByte() or 0) ~= 0
	end

	return h
end

function NP.NavState(header, bspSize)
	if not header or not header.bspSize or not bspSize or bspSize <= 0 then
		return "unknown"
	end

	return header.bspSize == bspSize and "ok" or "out_of_date"
end

-- sizes: [area id] = the number of areas of the connected piece that area belongs to (NF.PieceSizes). A piece of n areas appears n times: 1/n each.
function NP.PieceSummary(sizes)
	local areas, pieces, biggest = 0, 0, 0

	for _, n in pairs(sizes) do
		areas = areas + 1
		pieces = pieces + 1 / n
		biggest = math.max(biggest, n)
	end

	return {areas = areas, pieces = math.floor(pieces + 0.5), biggest = biggest, fraction = areas > 0 and biggest / areas or 0}
end

-- facts: map, hasNavFile, navState, navLoaded, hasAin, areas, builtBy (a text: how the areas in memory were made, when the addon made them), pieces (a PieceSummary)
function NP.Report(facts)
	local lines = {"Navigation of " .. tostring(facts.map) .. ":"}

	if facts.hasNavFile then
		lines[#lines + 1] = "- navmesh file (maps/" .. tostring(facts.map) .. ".nav): yes" .. (facts.navLoaded == false and " (not loaded)" or "")

		if facts.navState == "out_of_date" then
			lines[#lines + 1] = "- WARNING: the navmesh is out of date: it was built for another version of the map file, so its areas may be where walls now are. Generate it again (nav_generate)."
		elseif facts.navState == "ok" then
			lines[#lines + 1] = "- the navmesh matches the map file"
		end
	else
		lines[#lines + 1] = "- this map has no navmesh file"
	end

	lines[#lines + 1] = facts.hasAin and "- node graph (.ain): yes" or "- this map has no node graph (.ain)"
	local areas = facts.areas or 0

	if areas > 0 then
		lines[#lines + 1] = "- walking areas in memory: " .. areas .. (facts.builtBy and (", built in memory by the addon (from its " .. facts.builtBy .. ", nothing written to disk)") or "")
	else
		lines[#lines + 1] = "- walking areas in memory: none, soldiers cannot walk"
	end

	if facts.pieces and facts.pieces.areas > 0 then
		lines[#lines + 1] = string.format("- connected in %d pieces, the biggest holds %d %% of the areas (a soldier cannot walk from one piece to another)", facts.pieces.pieces, math.floor(facts.pieces.fraction * 100 + 0.5))
	end

	if areas == 0 and not facts.hasNavFile then
		lines[#lines + 1] = "- to build a mesh now, in memory only: navmeshng_nav_prepare generate (add `save` to also write data/navmeshng_nav/" .. tostring(facts.map) .. ".json; `fine` for a finer grid)"
	end

	return lines
end

-- navmeshng_nav_prepare [generate [replace] [save] [fine | coarse] [fresh] [seed=mesh|engine|spawns]]   (NAVSPEED4: `fresh` = do not read the mesh cache, build it)
-- O3 (the owner, 2026-11-26: "no console command runs OUR generator in the game"): `replace` builds the mesh IN MEMORY in place of the loaded one (the fine 13 u grid unless
-- `coarse`; seeds: `seed=mesh` = the centres of the areas loaded now, like tools/navgen_build_job.lua, or `seed=spawns` (the default since 2026-12-13) = the spawns, the .ain ground nodes and a lattice (and, NM-15,
-- the up-facing faces of the map's BSP: navmeshng_navgen_bsp_seeds), what a
-- map with no mesh uses). Without `replace` a map that has areas is never touched.
NP.SEEDS = {mesh = "mesh", engine = "mesh", spawns = "spawns"}

function NP.ParseArgs(args)
	local a = {generate = false, save = false, fine = false, replace = false, coarse = false, fresh = false, seed = nil, unknown = {}}
	local list = {}

	for _, w in ipairs(args or {}) do
		w = string.lower(tostring(w))

		if w == "generate" then
			a.generate = true
		elseif w == "save" or w == "fine" or w == "replace" or w == "coarse" or w == "fresh" or w:sub(1, 5) == "seed=" then
			list[#list + 1] = w
		else
			a.unknown[#a.unknown + 1] = w
		end
	end

	for _, w in ipairs(list) do
		if not a.generate then
			a.unknown[#a.unknown + 1] = w -- `save`, `fine`, `replace`, `coarse` and `seed=` only mean something with `generate`
		elseif w:sub(1, 5) == "seed=" then
			local s = NP.SEEDS[w:sub(6)]

			if s then a.seed = s else a.unknown[#a.unknown + 1] = w end
		else
			a[w] = true
		end
	end

	-- the generator's quality was measured on the fine grid; the owner, 2026-12-13: "by default the generation is fine and from the spawns, so that it makes the most and the best
	-- areas possible": the fine grid is the default of every generation (`coarse` asks for the 26 u one) and a replacement starts from the spawns, the ground nodes, the lattice and
	-- the BSP floor (seed=mesh, the centres of the areas loaded now, stays one word away)
	if a.generate then a.fine = not a.coarse end

	if a.replace then a.seed = a.seed or "spawns" end

	return a
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The mesh. PlanMesh is pure over the world seam (W.floor, W.fits, W.sweep, W.below), so the tests run it on a made-up room.
-- spec = {spawns = points, nodes = points, bounds = {x0, y0, x1, y1, top}, spacing, maxFloors}; opt = {cell, cap, tick(head, count, phase)}.

function NP.PlanMesh(W, spec, opt)
	local NG, missing = loadNG()

	if not NG then return nil, missing end

	opt = opt or {}
	-- O3 (the owner's game, gm_construct: `generate` at 26 u failed after 35 s at 875 000 cells against a fixed cap of 400 000 then 1 000 000): a cap of 0 or less (the default of
	-- navmeshng_fallback_generate_cap) follows the memory cap of mem1 (NavMem.CapMB, 10 GB on a 64-bit game / 220 bytes a cell: 7.1 M cells for 1500 MB), and the estimate is checked BEFORE the flood
	local cap = tonumber(opt.cap) or 0
	if cap <= 0 then cap = NP.CellCapFromMemory(opt.memMB) end
	local tick = opt.tick
	local gopt = {cell = opt.cell or NP.COARSE_CELL, decomp = opt.decomp, rise = opt.rise, -- opt.rise: the stair move of a coarse grid (NG.Sample; 18 = as before O3)
		nudge = opt.nudge, stepSweep = opt.stepSweep, crouch = opt.crouch, water = opt.water, exclude = spec.exclude} -- NAVSKY1: spec.exclude = the room of the 3D skybox (NG.Sample refuses its cells and seeds; NG.BuildSeeds its lattice and floor seeds) -- NAVREVIEW1: opt.stepSweep (navmeshng_navgen_step_sweep, nil = on) the level sweep of a riser; NM-15: opt.nudge (navmeshng_navgen_nudge): a cell may hold the body off its centre across the move (NG.Sample, NG.NudgeShift)
	-- NAVNOTE: opt.keepDiag (navmeshng_navnote_keep) = the retained diagnostics: flat arrays filled on the side by the generator's phases, never read back by them
	local diag

	if opt.keepDiag then
		diag = {n = 0, max = tonumber(opt.diagMax) or NP.DIAG_MAX, truncated = false, seeds = {}, rejected = {}, droppedRects = {}, stats = {}}
		gopt.diag = diag
	end

	-- O3: spec.seeds = explicit seeds {x, y, z} (the centres of the areas loaded now: `navmeshng_nav_prepare generate replace`), spec.surface = the floor they stand for (u^2)
	local seeds, sst

	if spec.seeds then
		seeds, sst = spec.seeds, {mesh = #spec.seeds}
	else
		gopt.yield = tick and function(done, total) tick(done, total, "sampling") end -- O3: the lattice probes hand the frame back too
		seeds, sst = NG.BuildSeeds(W, spec, gopt)
		gopt.yield = nil
	end

	-- the two ends of every ladder of the map (sv_navladder.lua), as extra seeds: a roof or a shaft no other seed reaches gets its areas (seed[5]: not in the memory estimate)
	if spec.ladders and #spec.ladders > 0 then
		local all = {}

		for i = 1, #seeds do all[i] = seeds[i] end

		for _, l in ipairs(spec.ladders) do
			for _, p in ipairs({l.bottom, l.top}) do all[#all + 1] = {p[1], p[2], p[3], false, true, ladder = true} end
		end

		seeds = all
	end

	if #seeds == 0 then
		return nil, "no walkable seed: no spawn, no ground node and no floor under the lattice fits a soldier"
	end

	if diag then
		for i = 1, #seeds do
			local sd = seeds[i]

			if sd[5] then break end -- NM-15: the extra seeds (the BSP floor) come last and are not listed one by one (sst.floor counts them)
			if diag.n + 4 > diag.max then diag.truncated = true break end

			local t = diag.seeds
			local k = #t
			t[k + 1], t[k + 2], t[k + 3], t[k + 4] = sd[1], sd[2], sd[3], sd[4] and 1 or 0 -- the 4th number: 1 = a trusted seed (a spawn, a ground node)
			diag.n = diag.n + 4
		end

		diag.stats = {mode = spec.seeds and "mesh" or "spawns", spacing = (not spec.seeds) and (spec.spacing or 400) or nil, -- seed=mesh has no lattice: nil, never 0
			bounds = spec.bounds, cell = gopt.cell, cap = cap, minCells = 16, seedCount = #seeds,
			seedStats = sst, spawns = spec.spawns and #spec.spawns or 0, nodes = spec.nodes and #spec.nodes or 0}
	end

	-- MEM-1: the peak Lua memory is estimated from the seeds BEFORE the flood (every lattice floor stands for spacing^2 of floor) and the
	-- build is refused above the memory cap (NavMem.CapMB; opt.memMB in the tests); the flood also stops at the cell count that fits, in case the estimate was low
	local NM = NavMeshNG.NavMem
	local memMB = opt.memMB or (NM and NM.CapMB())

	if NM and memMB then
		local est = spec.surface and NM.EstimateCells({surface = spec.surface, cell = gopt.cell}) or NM.EstimateCells(NM.SeedSpec(seeds, spec.spacing, gopt.cell))
		local fine, why = NM.Check(est, memMB)

		if not fine then
			return nil, why
		end

		-- O3: the cell cap is checked on the estimate too, at once, with the numbers (no 35 s of flood for a refusal)
		if est > cap then
			return nil, string.format("the map needs about %d cells at %d u (estimate), more than the cap of %d cells (navmeshng_fallback_generate_cap; 0 = follow the memory cap, 10 GB on a 64-bit game). Nothing was built: try the coarse grid, or raise the cap if the machine has the memory", est, gopt.cell, cap)
		end

		gopt.cellCap = NM.CellCap(memMB)
	end

	local reached = 0
	local expected = NM and NM.EstimateCells(spec.surface and {surface = spec.surface, cell = gopt.cell} or NM.SeedSpec(seeds, spec.spacing, gopt.cell)) or 0

	-- O3: tick(done, total, phase): the sampling reports the cells so far against the estimate (the progress bar of the command), the later phases their own loops
	-- (NG.* opt.yield, every NG.YIELD_EVERY steps) so the coroutine of NP.Start hands the frame back inside every phase
	gopt.tick = function(head, count)
		reached = count

		if count > cap then
			error(ABORT, 0)
		end

		if tick then
			tick(count, math.max(expected, count), "sampling")
		end
	end

	local function phased(phase)
		return tick and function(done, total) tick(done, total, phase) end or nil
	end

	local ok, G, capWhy = pcall(NG.Sample, W, seeds, gopt)

	if not ok then
		if G == ABORT then
			return nil, string.format("the map is too big for this grid: the sampling passed the cap of %d cells (%d reached; the estimate was lower). Nothing was built: try the coarse grid, or raise navmeshng_fallback_generate_cap (0 = follow the memory cap) if the machine has the memory", cap, reached)
		end

		error(G, 0)
	end

	if G == nil then -- MEM-1: the memory cap stopped the flood (the estimate was low)
		return nil, NM.Advice(gopt.cellCap, NM.EstimateMB(gopt.cellCap), memMB) .. " (" .. tostring(capWhy) .. ")"
	end

	NG.DropSlabs(W, G, {seeds = seeds, boxes = spec.drawnSource, yield = tick and function() tick(G.count, G.count, "sampling") end})

	if G.sampleWorld then W = G.sampleWorld end -- NAVWATER1 / NAVSKY1: the passes after the flood (wall rows, edge reach, ledge walk, drops) see deep water and the 3D skybox as the flood did

	if G.count > cap then
		return nil, "the map is too big for the coarse mesh (" .. G.count .. " cells, the cap is " .. cap .. ")"
	end

	if G.count == 0 then
		return nil, "no walkable seed: every seed was rejected by the body test" .. ((G.seedsWater or 0) > 0 and (" or lies under deep water (" .. G.seedsWater .. " of them; navmeshng_navgen_water 0 keeps the lake bed)") or "")
	end

	gopt.tick = nil

	if tick then tick(0, 1, "rectangles") end
	gopt.yield = phased("rectangles")
	-- NAVSOTA1 R2: the largest-first cover keeps a door-frame cell (G.noMerge) in a rectangle of its own kind, so the cells are marked BEFORE the cover (the marks do not depend on it)
	local noMergeN

	if (gopt.decomp == "largest" or opt.borders) and (opt.edgeRows or opt.mergeFlat) then noMergeN = NG.MarkNoMerge(G, spec.doors, gopt) end

	local R = NG.Rectangles(G, gopt)
	local borders

	if opt.borders then R, borders = NG.ShortenBorders(G, R, gopt) end -- navmeshng_navgen_borders (sv_navgen_borders.lua)

	-- NM-16 (fmesh, sv_navgen_quality.lua): door-frame cells never merge; the wall rows a frame or a pipe broke into strips join the area beside them
	-- (navmeshng_navgen_edge_rows); flat neighbours of the same width become one area (navmeshng_navgen_merge)
	local quality

	if opt.edgeRows or opt.mergeFlat then
		quality = {noMerge = noMergeN or NG.MarkNoMerge(G, spec.doors, gopt), rectsBefore = R.count}

		if opt.edgeRows then
			if tick then tick(0, 1, "rectangles") end
			R, quality.rows, quality.holes = NG.EdgeRows(W, G, R, {yield = phased("rectangles")})
		end

		if opt.mergeFlat then
			R, quality.merged = NG.MergeFlat(G, R, {yield = phased("rectangles")})
		end

		quality.rectsAfter = R.count
	end

	local shifted = G.nudge and NG.NudgeShift(G, R) or nil
	if tick then tick(0, 1, "links") end
	gopt.yield = phased("links")
	gopt.pruneHops = (tonumber(opt.pruneHops) or 0) > 0 and tonumber(opt.pruneHops) or nil -- NM-16: the pruning passes cut a link only beside a short way round
	gopt.relink = opt.relink -- NM-16: the riser rule knows a stair step (NG.Links -> riserBeside)
	gopt.stairExempt = opt.stairExempt -- NM-18: the portal and riser rules keep a link between two treads of a staircase (NG.StairLink)
	local L = NG.Links(G, R, gopt)
	gopt.yield = nil

	-- O3 E7 (opt.links, navmeshng_fallback_generate_links): the one-way drop, climb and gap links (NG.DropLinks, NG.JumpLinks), made only on request
	local extra

	if opt.links then
		if tick then tick(0, 1, "jumps") end
		extra = {drops = NG.DropLinks(W, G, R, L, {yield = phased("jumps")}), jumps = NG.JumpLinks(W, G, R, L, {yield = phased("jumps")})}
	end

	-- what only a ladder reaches is kept (NG.Keep, NG.DropSlivers and NG.Connectivity read L.ladder)
	local ladders

	if spec.ladders and #spec.ladders > 0 then
		local _, ls = NG.LadderLinks(G, R, L, spec.ladders)
		ladders = ls
	end

	if tick then tick(0, 1, "keep") end
	local keep, dropped, rescued = NG.Keep(G, R, L, {seeds = seeds, yield = phased("keep")})
	local kept = 0

	for i = 1, R.count do
		if keep[i] then
			kept = kept + 1
		end
	end

	-- NM-15 (opt.edgeReach, navmeshng_navgen_edge_reach): the open sides of the kept areas reach out to the last place the body fits (NG.EdgeReach)
	local edges

	if opt.edgeReach then
		if tick then tick(0, 1, "edges") end
		edges = NG.EdgeReach(W, G, R, L, {keep = keep, yield = phased("edges")})
	end

	-- NM-16 (opt.touchLinks, navmeshng_navgen_touch_links): two kept areas whose final footprints touch, with a walkable height change and no link, get one when the body
	-- sweeps across the seam (NG.TouchLinks; the lint's own test). After NG.EdgeReach: the footprints are final.
	-- NM-16 (opt.shiftHold, navmeshng_navgen_shift_hold): a moved strip's side that runs into the area beside it stops at that area's edge (NG.ClampShifted)
	if opt.shiftHold and G.nudge then
		quality = quality or {}
		quality.clamped = NG.ClampShifted(G, R, L, keep)
	end

	-- NM-16 (opt.relink, navmeshng_navgen_relink): the links the portal rule cut on the bounds before NG.EdgeReach, put back when the final shared edge is 13 u or more (NG.Relink)
	if opt.relink then
		quality = quality or {}
		quality.relinked = NG.Relink(G, R, L, keep)
	end

	if opt.touchLinks then
		quality = quality or {}
		if tick then tick(0, 1, "edges") end
		quality.touchLinks = NG.TouchLinks(W, G, R, L, keep, {yield = phased("edges"), ledge = opt.ledge})
	end

	-- fsliverdoor (opt.dropSlivers, navmeshng_navgen_drop_slivers): a narrow area the body fits nowhere in, with a way round, goes (NG.DropSlivers); after the last pass that changes footprints and links
	if opt.dropSlivers then
		quality = quality or {}
		if tick then tick(0, 1, "edges") end
		local nd, dl = NG.DropSlivers(W, G, R, L, keep, {yield = phased("edges")})
		quality.slivers, quality.sliverList = nd, dl
		kept = kept - nd
	end

	-- NAVNOTE: the rectangles NG.Keep dropped, with their footprint, their cells and the size of the group they belonged to (a group is a connected set of rectangles by the walking links)
	if diag then
		NP.KeepDiag(NG, G, R, L, keep, diag)
		diag.seedsUsed, diag.seedsCovered, diag.seedsRejected = G.seedsUsed, G.seedsCovered, G.seedsRejected
	end

	return {G = G, R = R, L = L, keep = keep, seeds = seeds, W = W,
		stats = {cells = G.count, waterRefused = G.waterRefused, seedsWater = G.seedsWater, seedsHidden = G.seedsHidden, slabs = G.slabs.dropped, slabCells = G.slabs.cells, skyRefused = G.skyRefused, seedsSky = G.seedsSky, skyExcluded = sst and sst.excluded, skyBoxes = spec.exclude and #spec.exclude or 0, rects = R.count, kept = kept, dropped = dropped, rescued = rescued, seeds = sst, seedsUsed = G.seedsUsed, drops = extra and extra.drops, jumps = extra and extra.jumps, ladders = ladders, edges = edges, shifted = shifted, nudged = G.nudge and table.Count(G.ox) + table.Count(G.oy) or nil,
			quality = quality, borders = borders, merged = quality and quality.merged, edgeRows = quality and quality.rows, touchLinks = quality and quality.touchLinks},
		diag = diag, cap = cap}
end

-- NAVNOTE: appends to diag.droppedRects the footprint of every rectangle NG.Keep dropped: x0, y0, x1, y1 (world units), z, its cells, the cells of its group, the rectangles of its group.
function NP.KeepDiag(NG, G, R, L, keep, diag)
	local group, groupCells, groupRects = {}, {}, {}

	for r = 1, R.count do
		if not keep[r] and group[r] == nil then
			local queue, h, cells = {r}, 1, 0

			group[r] = r

			while h <= #queue do
				local a = queue[h]

				cells = cells + (R.x1[a] - R.x0[a] + 1) * (R.y1[a] - R.y0[a] + 1)

				for b in pairs(L.adj[a]) do
					if group[b] == nil then
						group[b] = r
						queue[#queue + 1] = b
					end
				end

				h = h + 1
			end

			groupCells[r], groupRects[r] = cells, #queue
		end
	end

	for r = 1, R.count do
		if not keep[r] then
			if diag.n + 8 > diag.max then diag.truncated = true break end

			local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
			local t = diag.droppedRects
			local k = #t
			local g = group[r]

			t[k + 1], t[k + 2], t[k + 3], t[k + 4], t[k + 5] = math.floor(x0 * 10 + 0.5) / 10, math.floor(y0 * 10 + 0.5) / 10, math.floor(x1 * 10 + 0.5) / 10, math.floor(y1 * 10 + 0.5) / 10, math.floor(R.z[r] * 10 + 0.5) / 10
			t[k + 6], t[k + 7], t[k + 8] = (R.x1[r] - R.x0[r] + 1) * (R.y1[r] - R.y0[r] + 1), groupCells[g] or 0, groupRects[g] or 1
			diag.n = diag.n + 8
		end
	end
end

-- O3: the cell cap that follows the memory cap of mem1 (NavMem.CapMB / NavMem.PEAK_BYTES), or 3 000 000 when the memory module is not there
function NP.CellCapFromMemory(memMB)
	local NM = NavMeshNG.NavMem

	if not NM then return 3000000 end

	return NM.CellCap(memMB or NM.CapMB())
end

-- O3: the seeds of `generate replace`: the centre of every area loaded now (as tools/navgen_build_job.lua), and the floor they cover (u^2, for the memory estimate)
function NP.MeshSeeds()
	local seeds, surface = {}, 0

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
		surface = surface + a:GetSizeX() * a:GetSizeY()
	end

	return seeds, surface
end

-- navmeshng_fallback_generate_cell; 0 or less is no grid (the sampling would never end): the fine one
function NP.FallbackCell()
	local side = NavMeshNG.Cvar("navmeshng_fallback_generate_cell")

	return side and side > 0 and side or NP.FINE_CELL
end

function NP.AreaCount()
	return navmesh.GetNavAreaCount()
end

-- NM-16: the boxes {x0, y0, z0, x1, y1, z1} of the doors of the map (func_door, func_door_rotating, prop_door_rotating): the generator never merges an area across a door frame
function NP.DoorBoxes()
	local boxes = {}

	for _, e in ipairs(ents.GetAll()) do
		local c = e:GetClass()

		if c == "func_door" or c == "func_door_rotating" or c == "prop_door_rotating" then
			local a, b = e:WorldSpaceAABB()
			boxes[#boxes + 1] = {a.x, a.y, a.z, b.x, b.y, b.z}
		end
	end

	return boxes
end

-- NAVSKY1: the boxes a generation leaves out: the room of the 3D skybox, unless a trusted point (a spawn, a ground node: {x, y, z}) lies inside it (a map that plays IN its sky room
-- keeps it). nil when there is no box; nil and the reason when the box is not used.
function NP.SkyboxBoxes(box, trusted)
	if not box then return nil, "no 3D skybox" end

	for i = 1, #(trusted or {}) do
		local p = trusted[i]

		if p[1] >= box[1] and p[1] <= box[4] and p[2] >= box[2] and p[2] <= box[5] and p[3] >= box[3] and p[3] <= box[6] then
			return nil, string.format("a spawn or a ground node lies inside the room of the 3D skybox (%d, %d, %d): it is not left out", p[1], p[2], p[3])
		end
	end

	return {box}
end

-- the player starts of the map: {{x, y, z}, ...}
function NP.SpawnPoints()
	local spawns = {}

	for _, e in ipairs(ents.GetAll()) do
		local c = e:GetClass()

		if c:sub(1, 12) == "info_player_" or c == "gmod_player_start" then
			local p = e:GetPos()
			spawns[#spawns + 1] = {p.x, p.y, p.z}
		end
	end

	-- what a gamemode or an addon asked the engine for (sv_navdetour.lua): its spawn class and its walkable seeds
	local class = navmesh.GetPlayerSpawnName and navmesh.GetPlayerSpawnName()

	if class and class ~= "" and class:sub(1, 12) ~= "info_player_" and class ~= "gmod_player_start" then
		for _, e in ipairs(ents.FindByClass(class)) do
			local p = e:GetPos()
			spawns[#spawns + 1] = {p.x, p.y, p.z}
		end
	end

	for _, p in ipairs(NavMeshNG.Detour and NavMeshNG.Detour.seeds or {}) do
		spawns[#spawns + 1] = {p.x, p.y, p.z}
	end

	return spawns
end

-- NAVSKY1 (navmeshng_navgen_skybox; opts.skybox overrides): the boxes of the 3D skybox for a generation of the loaded map (engine calls), or nil and why. Only a room sealed by sky brushes
-- is used (a box found otherwise is the first wall of a prop, not a room).
function NP.SkyboxFor(opts, trusted)
	local on = opts and opts.skybox

	if on == nil then on = NavMeshNG.Cvar("navmeshng_navgen_skybox") == 1 end

	if not on then return nil, "navmeshng_navgen_skybox is 0" end

	local ES = NavMeshNG.Require("EngineSeeds")

	if not ES then return nil, "the seeds module is missing" end

	local box, sealed = ES.SkyboxBox()

	if box and not sealed then return nil, "the room around the sky_camera is not sealed by sky brushes" end

	return NP.SkyboxBoxes(box, trusted)
end

-- The ground nodes of a node graph (maps/graphs/<map>.ain, read through a file handle): {{x, y, z}, ...}. A node is 61 bytes: x, y, z, the yaw, the offsets of the 10 hulls, the type (2 = ground), two shorts.
function NP.GroundNodes(f)
	local version, _, count = f:ReadLong(), f:ReadLong(), f:ReadLong()
	local nodes = {}

	if version ~= 37 or not count or count > 100000 then return nodes end

	for _ = 1, count do
		local x, y, z = f:ReadFloat(), f:ReadFloat(), f:ReadFloat()
		f:Skip(44)
		local kind = f:ReadByte()
		f:Skip(4)

		if not kind then break end -- the file is cut short

		if kind == 2 then nodes[#nodes + 1] = {x, y, z} end
	end

	return nodes
end

-- What the engine knows about the map, as the generator's spec (read once, in the caller's frame).
function NP.CollectSpec(opts)
	opts = opts or {}
	local spawns, nodes = NP.SpawnPoints(), {}

	local f = not opts.noAin and file.Open("maps/graphs/" .. game.GetMap() .. ".ain", "rb", "GAME")

	if f then
		nodes = NP.GroundNodes(f)
		f:Close()
	end

	local mn, mx = game.GetWorld():GetModelBounds()
	local spec = {spawns = spawns, nodes = nodes, bounds = {x0 = mn.x, y0 = mn.y, x1 = mx.x, y1 = mx.y, top = mx.z}, spacing = opts.spacing, doors = NP.DoorBoxes()}
	-- NAVSKY1: the room of the 3D skybox is left out (the lattice, the BSP floor, the flood); spec.skyboxWhy says why there is none
	-- A map is played where one spawns. Its ground nodes prove nothing: a graph made by a machine has some in the toy too (gm_fugu_lawson: 1 669); they are asked when there is no spawn
	spec.exclude, spec.skyboxWhy = NP.SkyboxFor(opts, #spawns > 0 and spawns or nodes)
	-- NM-15: the map's own floor faces as the last seeds (navmeshng_navgen_bsp_seeds; opts.bspSeeds overrides): read from maps/<map>.bsp in the generation's own slices
	local bsp = opts.bspSeeds

	if bsp == nil then bsp = NavMeshNG.Cvar("navmeshng_navgen_bsp_seeds") == 1 end

	if bsp then
		local NB = NavMeshNG.Require("NavBsp")

		spec.floorSource = NB and function(yield)
			local pts, st = NB.MapPoints({yield = yield and function() yield(0, 1) end})

			if not pts then return nil, {error = st} end

			return pts, st
		end

		spec.drawnSource = NB and function(yield) return NB.MapDrawnBoxes({yield = yield}) end -- what tells a real floor from a slab nobody sees (NG.DropSlabs)

		spec.propSource = NB and function(yield)
			local boxes, st = NB.MapPropBoxes({yield = yield and function() yield(0, 1) end})

			if not boxes then return nil, {error = st} end

			return NavMeshNG.Cvar("navmeshng_navgen_entities") ~= 0 and NB.AddFloorEntities(boxes) or boxes, st
		end
	end

	return spec
end

-- NM-16 (fmesh): the decomposition of the product path (navmeshng_navgen_decomp): "best" (NG.AnchoredRectangles), "greedy" (before NM-16), "fat" or "largest" (NAVSOTA1 R2, NG.LargestRectangles)
function NP.Decomp()
	local d = GetConVar("navmeshng_navgen_decomp")
	d = d and string.lower(d:GetString()) or "best"

	if d == "greedy" or d == "fat" or d == "best" or d == "largest" then return d end

	return "best"
end

-- NM-16 (fmesh): the options of NP.PlanMesh that the product path reads from the convars (opts.* overrides each), in one place so the lint job
-- (tests/jobs/navmesh_lint_job.lua, plan mode) builds exactly the plan NP.Generate builds. `extra` is merged in last.
function NP.PlanOptions(opts, extra)
	opts = opts or {}

	local function pick(name, cvar)
		local v = opts[name]

		if v == nil then v = NavMeshNG.Cvar(cvar) == 1 end

		return v
	end

	-- NM-15: the open sides reach the last body position (navmeshng_navgen_edge_reach), the BSP's floor faces seed what the others miss (navmeshng_navgen_bsp_seeds, in NP.CollectSpec)
	local po = {cell = opts.cell, cap = opts.cap, tick = opts.tick, decomp = opts.decomp or NP.Decomp(), rise = opts.rise,
		edgeReach = pick("edgeReach", "navmeshng_navgen_edge_reach"), nudge = pick("nudge", "navmeshng_navgen_nudge"), stepSweep = pick("stepSweep", "navmeshng_navgen_step_sweep"), crouch = pick("crouch", "navmeshng_navgen_crouch"), water = pick("water", "navmeshng_navgen_water"),
		-- NM-16 (fmesh): the wall rows, the flat merge, the links between touching areas
		borders = pick("borders", "navmeshng_navgen_borders"), edgeRows = pick("edgeRows", "navmeshng_navgen_edge_rows"), mergeFlat = pick("mergeFlat", "navmeshng_navgen_merge"), touchLinks = pick("touchLinks", "navmeshng_navgen_touch_links"),
		shiftHold = pick("shiftHold", "navmeshng_navgen_shift_hold"), relink = pick("relink", "navmeshng_navgen_relink"), stairExempt = pick("stairExempt", "navmeshng_navgen_stair_exempt"), ledge = pick("ledge", "navmeshng_navgen_ledge_walk"), dropSlivers = pick("dropSlivers", "navmeshng_navgen_drop_slivers"), pruneHops = opts.pruneHops or NavMeshNG.Cvar("navmeshng_navgen_prune_local")}

	for k, v in pairs(extra or {}) do po[k] = v end

	return po
end

-- NAVREVIEW1-c: writes STAIRS (4096) on the areas of every staircase of `list` (CNavAreas; any mesh): the flights the reader finds whose risers are all stair risers
-- (NS.StairIndices; `floor(x, y, zHint)` = the real floor, the generator's W.floor: a dune is not a staircase). Returns {flights = n, marked = areas that got the bit now}; an area that has it is left alone, so a second call marks nothing. navmeshng_navgen_stairs_flights 0 = nothing marked.
function NP.MarkStairFlights(list, yield, floor)
	local res = {flights = 0, marked = 0}

	if NavMeshNG.Cvar("navmeshng_navgen_stairs_flights") ~= 1 then return res end

	local NR, NS = NavMeshNG.Require("NavRepair"), NavMeshNG.Require("NavStairs")

	if not NR or not NS then return res end

	local areas = NR.Read(list, {yield = yield})
	local flights = NS.Detect(areas, {yield = yield})
	res.flights = #flights

	for _, i in ipairs(NS.StairIndices(flights, {areas = areas, floor = floor})) do
		local a = list[i]
		local at = a and a:GetAttributes() or 0

		if a and bit.band(at, 4096) == 0 then
			a:SetAttributes(bit.bor(at, 4096))
			res.marked = res.marked + 1
		end
	end

	return res
end

-- FNAVHIDE (navmeshng_navgen_hiding_spots): the engine's hiding-spot rule over the areas in memory, in the same frames and the same progress bar as the generation (phase "hiding"). Shared by
-- NP.Generate and NP.GenerateFromCache (NAVSPEED4). Fills r.hiding.
local function hidingPass(opts, r)
	if opts.hiding ~= false and navmesh.GetNavAreaCount() > 0 then
		local HD = loadHD()

		if HD.Wanted() then
			local list = navmesh.GetAllNavAreas()
			local h0 = SysTime()
			if opts.tick then opts.tick(0, math.max(#list, 1), "hiding") end
			r.hiding = HD.Apply(list, {every = HD.EVERY, yield = opts.tick and function(done, total) opts.tick(done, total, "hiding") end})
			r.hiding.ms = (SysTime() - h0) * 1000
		end

		HD.MeshChanged()
	end
end

-- what the generator's body traces see. NM-15: navmeshng_navgen_entities (opts.entities overrides): what they see besides the world (NG.TraceWorld opt.entities); NAV-CROUCHGATE: navmeshng_navgen_headroom
-- opts.provider: who answers, the map file or the engine (NG.World; nil = navmeshng_navgen_provider); `provider`: the caller's choice, "trace" for a few hundred questions (reading the map would cost more)
local function traceWorld(opts, provider)
	local entities = opts.entities
	if entities == nil then entities = NavMeshNG.Cvar("navmeshng_navgen_entities") end

	return loadNG().World({provider = provider or opts.provider, yield = opts.tick and function() opts.tick(0, 1, "sampling") end, entities = entities, waterDepth = math.Clamp(opts.waterDepth or NavMeshNG.Cvar("navmeshng_navgen_water_depth") or 64, 16, 200), headroom = NP.Headroom(opts.headroom)})
end

-- The nav ladders of the map (navmeshng_navgen_ladders, sv_navladder.lua) on the areas in memory, then those of the replaced mesh that are not among them (sv_navcarry.lua), in the frames of the
-- generation. `list` = NL.Find's answer. Fills r.ladders and r.carry.ladders.
local function ladderPass(r, list, found, yield)
	local NL = NavMeshNG.Require("NavLadder")
	local t0 = SysTime()
	local st = NL.Make(list, {yield = yield})
	local have = {}

	for i, l in ipairs(st.ladders) do have[i] = {top = l:GetTop(), bottom = l:GetBottom(), normal = l:GetNormal(), width = l:GetWidth()} end

	r.ladders = {found = found.usable + found.refused, entities = found.entities, brushes = found.brushes, refused = found.refused, why = found.why, made = st.made, unjoined = st.unjoined, oneWay = st.oneWay}

	if r.carrySnap then
		r.carry.ladders = NavMeshNG.Require("NavCarry").GiveLadders(r.carrySnap, {have = have, yield = yield})
		r.carrySnap = nil
	end

	r.ladders.ms = math.floor((SysTime() - t0) * 1000 + 0.5)
end

-- NAV-PARITY NM-3/4/5 (fmatrix, sv_navcarry.lua): what a person put on the loaded mesh (place names, nav_mark marks, ladders), read BEFORE it is emptied; nil when nothing is carried.
-- The ladders of a mesh our generator made are not a person's: they were found in the map by the version that made it, and are found again.
function NP.TakeCarry(opts)
	local NC = NavMeshNG.Require("NavCarry")

	if not (opts.replace and navmesh.GetNavAreaCount() > 0 and NC) then return nil end
	if not (opts.carry == nil and NavMeshNG.Cvar("navmeshng_navgen_carry") == 1 or opts.carry == true) then return nil end

	local ours = NP.MeshOrigin() == "generator"
	local snap = NC.Take(navmesh.GetAllNavAreas(), ours)

	if ours then snap.ladders = {} end

	return snap
end

-- Builds the mesh in memory. opts: cell, cap, tick(head, count, phase), replace (empty the loaded mesh first: the caller says so, never the default), world/spec
-- (tests), noAin, spacing. Returns {areas, created, failed, cells, rects, kept, seconds, ...} or nil and the reason.
function NP.Generate(opts)
	opts = opts or {}
	local NG, missing = loadNG()

	if not NG then return nil, missing end

	local t0 = SysTime()

	if navmesh.GetNavAreaCount() > 0 and not opts.replace then
		return nil, "the map already has " .. navmesh.GetNavAreaCount() .. " walking areas in memory"
	end

	local W = opts.world or traceWorld(opts)
	local provider = W.provider
	local before = navmesh.GetNavAreaCount()
	-- O3: the generator's options of the product path: E7 links (navmeshng_fallback_generate_links), E8 attributes (navmeshng_navgen_attributes), the decomposition (NG.DEFAULTS.decomp)
	local links = opts.links
	if links == nil then links = NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 end
	local attrs = opts.attributes
	if attrs == nil then attrs = NavMeshNG.Cvar("navmeshng_navgen_attributes") == 1 end
	local keepDiag = opts.keepDiag
	if keepDiag == nil then keepDiag = NavMeshNG.Cvar("navmeshng_navnote_keep") == 1 end
	local spec = opts.spec or NP.CollectSpec(opts)
	if spec.doors == nil and not opts.world then spec.doors = NP.DoorBoxes() end -- NM-16: seed=mesh gives its own spec
	if spec.exclude == nil and spec.skyboxWhy == nil and not opts.world then spec.exclude, spec.skyboxWhy = NP.SkyboxFor(opts, NP.SpawnPoints()) end -- NAVSKY1: seed=mesh gives its own spec: the centres of a loaded mesh that holds the toy are not seeds either
	local ladderStats

	if not opts.world and NavMeshNG.Require("NavLadder").Wanted() then
		spec.ladders, ladderStats = NavMeshNG.Require("NavLadder").Find(W, {yield = opts.tick and function() opts.tick(0, 1, "sampling") end})
	end

	local ways

	-- after the ladders: a hatch over a ladder is not the landing it leads to
	if not opts.world and NavMeshNG.Require("NavWalkway").Wanted() then
		local NW = NavMeshNG.Require("NavWalkway")
		local list
		list, ways = NW.Find(W, {yield = opts.tick and function() opts.tick(0, 1, "sampling") end})
		W = NW.World(W, list)
	end

	local plan, why = NP.PlanMesh(W, spec, NP.PlanOptions(opts, {links = links, keepDiag = keepDiag}))

	if not plan then
		return nil, why
	end

	if opts.tick then opts.tick(0, 1, opts.replace and "clearing" or "areas") end
	local carrySnap = NP.TakeCarry(opts) -- before NG.ToNavMesh empties it
	-- E7: the soldier jumps at the take-off of a climb or gap link (NF.JumpAhead), with gsol_navfallback_jumps as for the node-graph mesh
	-- COVER-G (sv_covergeo.lua): hideSpots = the hiding spots beside the walls, as the engine's analysis makes (not on the synthetic world of a test)
	-- FNAVHIDE: the engine-rule port (NavMeshNG.NavHiding, navmeshng_navgen_hiding_spots) is THE source of a generated mesh's spots, run below in the same job; when it is on the geometry spots
	-- are not added here (two sets of near-duplicate spots on one mesh)
	local hideSpots = NavMeshNG.Bridge.GeometrySpotsWanted() and not opts.world and not (opts.hiding ~= false and loadHD().Wanted())
	local made, stats = NG.ToNavMesh(plan.G, plan.R, plan.L, {replace = opts.replace, keep = plan.keep, world = W, attributes = attrs, updateBlocked = opts.updateBlocked, hideSpots = hideSpots,
		jumpEdges = links and NavMeshNG.Bridge.JumpEdgesWanted(), fitGrid = opts.fitGrid, clearing = opts.tick and function(done, total) opts.tick(done, total, "clearing") end, waitFrame = opts.tick and coroutine.running() ~= nil and function() coroutine.yield() end or nil, yield = opts.tick and function(done, total) opts.tick(done, total, "areas") end})
	-- roomkey1 (B9): what the soldiers cached by area id (hiding spots, cover) and what the addon measured about the areas that are gone: ONE call, the same as every other place that renews the mesh
	NavMeshNG.Bridge.Changed("generate")

	local r = plan.stats

	if carrySnap then
		r.carry, r.carriedMarks = NavMeshNG.Require("NavCarry").GiveAreas(carrySnap, navmesh.GetAllNavAreas())
		r.carrySnap = carrySnap -- the ladders are given back in ladderPass, after ours (no ladder made twice); in NP.finish when navmeshng_navgen_ladders is 0
	end

	r.created, r.failed, r.attr, r.hidespots = stats.created, stats.failed, stats.attr, stats.hidespots
	r.jumpList = stats.jumpList -- NAVSPEED4: the climb links by area id (NP.SaveCache keeps them)
	r.crouch = stats.crouch -- NM-11: the areas marked CROUCH (navmeshng_navgen_crouch)
	r.areasBefore = before
	r.walkways = ways
	r.provider = provider
	r.areas = navmesh.GetNavAreaCount()
	-- issue 1: the narrow and steep links are taken out HERE, before the mesh is counted, cached or saved, not again at each load (sv_navsliver.lua)
	if not opts.world and NavMeshNG.NavSliver then r.narrow = NavMeshNG.NavSliver.Bake(opts.tick and function() opts.tick(1, 1, "areas") end, NavMeshNG.NavSliver.Walks(plan.L.adj, made)) end

	r.links = NG.CountLinks(navmesh.GetAllNavAreas(), opts.tick and function() opts.tick(1, 1, "areas") end) -- O3: the count hands the frame back too

	if ladderStats then ladderPass(r, spec.ladders, ladderStats, opts.tick and function() opts.tick(1, 1, "areas") end) end

	-- NAVREVIEW1-c: the staircases (flat tread per step) get STAIRS, in the same frames (opts.tick yields when the budget is spent)
	if attrs and NavMeshNG.Cvar("navmeshng_navgen_stairs_flights") == 1 then
		r.stairs = NP.MarkStairFlights(navmesh.GetAllNavAreas(), opts.tick and function() opts.tick(1, 1, "areas") end, W.floor)
	end

	-- FNAVHIDE (navmeshng_navgen_hiding_spots): the areas CreateNavArea made have NO hiding spot (the engine puts them only while IT generates); the engine's rule is computed for them here,
	-- in the same frames and the same progress bar as the generation (phase "hiding": opts.tick yields when the budget is spent). An area that has a spot is skipped.
	hidingPass(opts, r)
	r.seconds = SysTime() - t0
	r.cell = plan.G.cell
	r.diag = plan.diag -- NAVNOTE: nil when navmeshng_navnote_keep is 0
	r.cap = plan.cap
	r.seedMode = (opts.spec and opts.spec.seeds) and "mesh" or "spawns"
	r.replaced = opts.replace and true or false
	-- NM-16: opts.keepPlan (the lint job, tests) keeps the plan and the areas made per rectangle (made[rect] = CNavArea) to say why two areas are unlinked
	if opts.keepPlan then r.plan, r.made = plan, made end

	return r
end

-- NAVSPEED4: the mesh of the cache in place of a generation (`navmeshng_nav_prepare generate replace` when the file's signature fits). The same steps as NP.Generate after the plan, with the areas
-- made from the file: the old mesh removed (NG.ClearMesh, the same way), the areas, their corners, their attributes (the STAIRS and CROUCH bits are in the file), the links, the climb links
-- of the soldier's follower, the blocked marks (NG.MarkBlocked), what a person put on the replaced mesh (NavCarry), the hiding spots (the same pass). snap = NP.ReadCache's answer.
function NP.GenerateFromCache(opts, snap)
	opts = opts or {}
	local NG, missing = loadNG()

	if not NG then return nil, missing end

	local t0 = SysTime()
	local before = navmesh.GetNavAreaCount()
	local tick = opts.tick
	local carrySnap = NP.TakeCarry(opts)

	if tick then tick(0, 1, "clearing") end

	local extent

	if opts.fitGrid then
		local add = NG.NewExtent()

		for _, a in ipairs(snap.areas) do
			add(a.c[1], a.c[2])
			add(a.c[7], a.c[8])
		end

		extent = add()
	end

	NG.ClearMesh({clearing = tick and function(done, total) tick(done, total, "clearing") end, waitFrame = tick and coroutine.running() ~= nil and function() coroutine.yield() end or nil, fitGrid = opts.fitGrid, extent = extent})
	NavMeshNG.Bridge.Changed("generate replace") -- roomkey1 (B9)

	local made, created, failed, n = {}, 0, 0, #snap.areas

	for i, a in ipairs(snap.areas) do
		if tick and i % 64 == 0 then tick(i, n, "areas") end

		local c = a.c
		local area = navmesh.CreateNavArea(Vector(c[1], c[2], c[3]), Vector(c[7], c[8], c[9]))

		if area then
			area:SetCorner(0, Vector(c[1], c[2], c[3]))
			area:SetCorner(1, Vector(c[4], c[5], c[6]))
			area:SetCorner(2, Vector(c[7], c[8], c[9]))
			area:SetCorner(3, Vector(c[10], c[11], c[12]))

			if (a.attr or 0) ~= 0 then area:SetAttributes(a.attr) end

			created = created + 1
			made[i] = area
		else
			failed = failed + 1
		end
	end

	NP.LinkSnapshot(snap, made, tick)

	local stats = {created = created, failed = failed}
	local links = opts.links

	if links == nil then links = NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 end

	-- the climb links of the soldier's follower (NG.ToNavMesh opt.jumpEdges)
	if links and NavMeshNG.Bridge.JumpEdgesWanted() then
		local E, ne = {}, 0

		for _, pair in ipairs(snap.jumps or {}) do
			local x, y = made[pair[1]], made[pair[2]]

			if x and y then
				local ix, iy = x:GetID(), y:GetID()
				E[ix] = E[ix] or {}
				E[ix][iy] = true
				ne = ne + 1
			end
		end

		if NavMeshNG.Bridge.SetJumpEdges(E, ne) then stats.jumpEdges, stats.jumpList = ne, E end
	end

	if opts.updateBlocked then NG.MarkBlocked(stats) end

	NavMeshNG.Bridge.Changed("generate")

	local r = {fromCache = true, cacheAt = snap.at, cacheNote = NP.CacheNote(snap), created = created, failed = failed, jumpList = stats.jumpList}

	if carrySnap then
		r.carry = NavMeshNG.Require("NavCarry").GiveAreas(carrySnap, navmesh.GetAllNavAreas())
		r.carrySnap = carrySnap
	end

	r.areasBefore = before
	r.areas = navmesh.GetNavAreaCount()
	r.links = NG.CountLinks(navmesh.GetAllNavAreas(), tick and function() tick(1, 1, "areas") end)

	-- the file keeps no ladder: they are read from the map again (a few traces each)
	if NavMeshNG.Require("NavLadder").Wanted() then
		local list, found = NavMeshNG.Require("NavLadder").Find(traceWorld(opts, "trace"), {yield = tick and function() tick(1, 1, "areas") end})
		ladderPass(r, list, found, tick and function() tick(1, 1, "areas") end)
	end

	hidingPass(opts, r)
	r.seconds = SysTime() - t0
	r.cell = opts.cell
	r.seedMode = "spawns"
	r.replaced = opts.replace and true or false

	return r
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Running it over frames: a coroutine resumed by a timer that exists only while the generation runs (NavMeshNG.EveryTick).

local running -- {co, since, cells, phase, onDone}

function NP.Busy()
	return running ~= nil
end

function NP.Status()
	if not running then return nil end

	local now = SysTime()

	return {seconds = now - running.since, cells = running.cells, phase = running.phase, pct = math.floor(running.progress:Pct() * 100), eta = running.progress:Eta(now), replace = running.replace and true or false}
end

-- NAVGUI-1: the small hooks the Navigation window needs, no logic of its own.
-- The running job (tests read and move its phase).
function NP.CurrentJob()
	return running
end

-- A generation may be stopped while the engine's mesh is still in place: every phase but "clearing" and "areas" (NG.ToNavMesh empties the loaded mesh first and then creates the areas) and
-- "hiding" (FNAVHIDE: after it, the mesh is already replaced).
function NP.PhaseCancelable(phase)
	return phase ~= "clearing" and phase ~= "areas" and phase ~= "hiding"
end

-- NAVGUI-1: NP.Cancel() -> true | false, reason. The coroutine is simply never resumed again: the engine's mesh was not touched yet (phases before "areas").
function NP.Cancel()
	if not running then
		return false, "no generation is running"
	end

	if not NP.PhaseCancelable(running.phase) then
		return false, "too late to cancel: the areas are being created (the engine's mesh is already replaced)"
	end

	NP.finishJob(nil, "cancelled")

	return true
end

-- NAVGUI-1: "the mesh in memory is NOT the engine's" (docs: the orange banner). Set when a generation replaced the loaded mesh or a backup was rebuilt over it; cleared when
-- the mesh is written to the .nav (the file and the memory are then the same). A new map load forgets it (the Lua state is new).
local replaced

function NP.MarkReplaced(source, areas)
	replaced = {source = source or "generator", areas = areas or navmesh.GetNavAreaCount(), at = os.time()}

	-- what was built or kept before is gone, also once this one is written (NP.ClearReplaced)
	if replaced.source ~= "generator" then
		local boot = NavMeshNG.NavBoot and NavMeshNG.NavBoot.last
		NavMeshNG.Bridge.Fallback().builtFor = nil

		if boot then boot.ours, boot.gen = nil, nil end
	end
end

function NP.ClearReplaced()
	replaced = nil
end

function NP.Replaced()
	return replaced
end

-- where the walking mesh in memory comes from: "engine" (the .nav the engine loaded), "generator" (ours, built now or loaded from the file the boot flow keeps), "restore" (a backup rebuilt), "fallback" (the node graph), "none"
function NP.MeshSource()
	if navmesh.GetNavAreaCount() == 0 then
		return "none"
	end

	if replaced then
		return replaced.source
	end

	local NF = NavMeshNG.Bridge.Fallback()

	if NF and NF.builtFor == game.GetMap() and NF.lastBuild then
		local src = NF.lastBuild.source

		return (src == "generator" or src == "generator cache") and "generator" or "fallback"
	end

	local boot = NavMeshNG.NavBoot and NavMeshNG.NavBoot.last

	if boot and boot.ours and boot.map == game.GetMap() then return "generator" end

	return "engine"
end

-- who made the mesh in memory -> "generator", the version of our generator (nil: not noted) | the other answers of NP.MeshSource. A shipped mesh is our generator's; with no boot flow (navmeshng_navboot 0) the records are read.
function NP.MeshOrigin()
	local source, made = NP.MeshSource(), NavMeshNG.NavBoot and NavMeshNG.NavBoot.last

	if made and made.map ~= game.GetMap() then made = nil end

	if source == "engine" and not made then
		made = NavMeshNG.NavSnap.Verify()

		if made.ours then source = "generator" end
	end

	if source == "shipped" then source = "generator" end
	if source ~= "generator" then return source end
	if NP.BuiltNow() then return source, NP.GEN_VERSION end

	return source, made and made.gen
end

-- the mesh in memory was generated since the map's start (not read from a file)
function NP.BuiltNow()
	return replaced and replaced.source == "generator" or NavMeshNG.Bridge.Fallback().builtFor == game.GetMap()
end

-- the versions of what was put on the mesh in memory after its areas (sv_navparts.lua): {ladders = n}, noted with each save; nil when our generator did not make it
function NP.MeshParts()
	if NP.MeshOrigin() ~= "generator" then return nil end
	if NP.BuiltNow() then return {ladders = NavMeshNG.Require("NavLadder").Wanted() and NavMeshNG.NavParts.LIST.ladders.version or nil} end

	local made = NavMeshNG.NavBoot and NavMeshNG.NavBoot.last

	if not made or made.map ~= game.GetMap() then made = NavMeshNG.NavSnap.Verify() end

	return table.Copy(made.parts or {})
end

-- O3: the progress bar of the clients (cl_navprogress.lua): the asker when he is a superadmin or the listen host, else every superadmin; at most every NPG.SEND_INTERVAL
-- (`force`: the start and the end). The message is NPG.Encode's table, bounded (a phase name, three small numbers, a text of 160 characters at most).
-- NAVRELEASE1: a job started by the boot flow (opts.everyone), or any job while the release rule is on (NavMeshNG.NavBoot.ProgressForAll: navmeshng_navboot_progress 1 and the release behaviour or
-- the server-only commands), goes to EVERY connected player, and a player who joins during the run gets the current state at once (PlayerInitialSpawn, a hook that exists only while such a job runs).
util.AddNetworkString("navmeshng_navprep_progress")

function NP.Humans()
	return player.GetHumans()
end

function NP.ProgressTargets(to, everyone)
	local list = {}

	for _, p in ipairs(NP.Humans()) do
		if everyone or ((p == to or to == nil) and (p:IsSuperAdmin() or p:IsListenServerHost())) then
			list[#list + 1] = p
		end
	end

	return list
end

-- the one place that writes the message (a test replaces it to count the messages and their recipients)
function NP.NetSend(m, targets)
	net.Start("navmeshng_navprep_progress")
	net.WriteString(m.phase)
	net.WriteUInt(m.pct, 7)
	net.WriteUInt(m.state, 2)
	net.WriteBool(m.newVersion)

	if m.newVersion then
		net.WriteUInt(m.from, 16)
		net.WriteUInt(m.to, 16)
	end

	net.Send(targets)
end

-- once a run is shown to everybody it stays so until its end: navmeshng_navboot_progress set to 0 in the middle would leave the bar on the screen of the players who are not told the end
function NP.EveryoneSees(job)
	if job.everyone then return true end

	local NB = NavMeshNG.NavBoot
	job.everyone = NB ~= nil and NB.ProgressForAll() or false

	return job.everyone
end

-- A message only when what the bar shows changed (the phase, the whole percent or the state): never the same twice in a row, so a run sends about one message per percent at the most (owner,
-- 2026-12-13: no spam), and 4 a second at most. `force` (the start and the end) skips the rate gate, not the check that something changed.
function NP.SendProgress(job, force)
	local now = SysTime()

	if not force and now < job.sendAt then return false end

	job.sendAt = now + NavMeshNG.NavProgress.SEND_INTERVAL
	local m = NavMeshNG.NavProgress.Encode(job.progress)
	local sig = m.phase .. "/" .. m.pct .. "/" .. m.state

	if sig == job.lastSig then return false end

	local everyone = NP.EveryoneSees(job)
	local targets = NP.ProgressTargets(IsValid(job.to) and job.to or nil, everyone)

	if #targets == 0 then return false end

	job.lastSig = sig
	NP.NetSend(m, targets)

	return true
end

-- THE END LINE: the one chat line of a run, to the same players as the bar (nothing is said in the chat at the start nor during the run). The one place that writes chat, a test replaces it.
function NP.ChatSend(targets, text)
	for _, p in ipairs(targets) do
		if IsValid(p) then NavMeshNG.Chat.Print(p, text, "[NavMeshNG] ") end
	end
end

-- a player who has just finished loading while a job runs for everyone: the current state, to him alone
function NP.RunningJob()
	return running
end

function NP.SendProgressTo(ply)
	local job = NP.RunningJob() or NavMeshNG.NavAfter and NavMeshNG.NavAfter.Job()

	if not job or not IsValid(ply) then return false end

	NP.NetSend(NavMeshNG.NavProgress.Encode(job.progress), {ply})

	return true
end

local function finish(res, why)
	local job = running
	running = nil
	NavMeshNG.StopTick("navmeshng_navprep_run")
	hook.Remove("PlayerInitialSpawn", "navmeshng_navprep_late")
	NP.lastFail = (not res) and {why = tostring(why), at = os.time(), cancelled = why == "cancelled"} or nil

	-- O3: the bar ends (green when built, red with the reason when not) and the clients remove it 3 s later
	if res then res.worstFrameMs, res.worstFramePhase = math.floor(job.worstMs + 0.5), job.worstPhase end
	if res and NavMeshNG.NavAfter then
		NavMeshNG.NavAfter.Begin(job) -- the save, the in/out map, the rooms: the bar goes on, "done" comes after them
	else
		job.progress:Finish(res ~= nil, res and string.format("%d areas in %.0f s", res.areas or 0, res.seconds or 0) or (why == "cancelled" and "cancelled" or tostring(why)))
		NP.SendProgress(job, true)
	end

	if res then
		local NF = NavMeshNG.Bridge.Fallback()
		NF.builtFor = game.GetMap()
		NF.lastBuild = {areas = res.areas, source = "generator", seconds = res.seconds}

		-- the ladders of the map are made already (ladderPass, navmeshng_navgen_ladders). With that switch at 0: the soldier's own pass, when he is there. O3: measured, this ONE call froze the game 7 s after a build of 39 561 areas
		-- (gm_construct, world seeds, 26 u: the join of a lone ladder end looks at every area); it runs only up to NP.LADDERS_MAX areas (the report says when it did not)
		if NavMeshNG.Require("NavLadder").Wanted() then
			NF.lastBuild.ladders = res.ladders and res.ladders.made or 0
		elseif NavMeshNG.Bridge.CanBuildLadders() then
			-- NAVREVIEW1-b: with the soldier's slice (gsol_ladders_slice_ms > 0, default) the joins run a little per frame, so the area cap is lifted; 0 = the cap as before
			if NavMeshNG.Bridge.LadderSliceMs() > 0 or (res.areas or 0) <= NP.LADDERS_MAX then
				local t0 = SysTime()
				local ok, n = NavMeshNG.Bridge.BuildLadders()
				NF.lastBuild.ladders = ok and n or 0
				res.laddersMs = math.floor((SysTime() - t0) * 1000 + 0.5)
			else
				res.laddersSkipped = true
			end
		end

		-- NAV-PARITY NM-5 (sv_navcarry.lua): the ladders of the mesh we replaced, re-made on ours (those BuildNavLadders already made are skipped)
		if res.carrySnap then
			local ok, lad = pcall(NavMeshNG.Require("NavCarry").GiveLadders, res.carrySnap)
			res.carry = res.carry or {}
			res.carry.ladders = ok and lad or {made = 0, error = tostring(lad)}
			res.carrySnap = nil
		end

		NP.last = res
		NP.last.finishedAt = os.time()
		if NP.OnGenerated then pcall(NP.OnGenerated, NP.last) end -- NAVNOTE: remembers on disk that a generation happened (a map reload forgets NP.last)

		-- the shockwave: every admin sees the fresh mesh (sv_navwave.lua; also for a mesh restored from the cache). It never breaks a generation.
		if NavMeshNG.NavWave then pcall(NavMeshNG.NavWave.OnGenerated, res) end

		-- NAVGUI-1: a generation in place of the loaded mesh: the mesh in memory is no longer the engine's
		if job.replace then NP.MarkReplaced("generator", res.areas) end
	end

	NavMeshNG.Emit("NavMeshNG_GenerationFinished", res, why)

	-- the boot flow announces its own mesh once it is saved (sv_navboot.lua), which may happen inside onDone: asked before
	local boot = NavMeshNG.NavBoot
	local booting = boot and boot.Working()

	if job.onDone then
		job.onDone(res, why)
	end

	if not booting and not running and navmesh.GetNavAreaCount() > 0 then
		NavMeshNG.EmitReady(res and (res.fromCache and "cache" or "generated") or "loaded", res ~= nil or NP.MeshOrigin() == "generator")
	end
end

NP.finishJob = finish

-- opts as NP.Generate, without `tick` (the runner's own). onDone(result, reason) runs in the frame it ends. Returns false and a reason when one is running.
function NP.Start(opts, onDone)
	if running then
		return false, "a generation is already running"
	end

	-- FNAVHIDE: a hiding-spot pass over the mesh that is about to be replaced is useless (and its areas are about to be gone)
	local NG, missing = loadNG()

	if not NG then return false, missing end

	local HDM = NavMeshNG.Require("NavHiding")

	if HDM then HDM.Cancel() end

	opts = table.Copy(opts or {})
	local job = {since = SysTime(), cells = 0, phase = "starting", onDone = onDone, sendAt = 0, worstMs = 0}
	local sliceEnd = 0
	local NPG = NavMeshNG.NavProgress
	-- O3: the progress model of the bar (sh_navprogress.lua); the jump-link phase counts only when the links are asked for
	local weights = table.Copy(NPG.WEIGHTS)
	local wantLinks = opts.links
	if wantLinks == nil then wantLinks = NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 end
	if not wantLinks then weights.jumps = nil end
	if not opts.replace then weights.clearing = nil end
	if NavMeshNG.Cvar("navmeshng_zones") == 0 then weights.zones = nil end
	if NavMeshNG.Cvar("navmeshng_rooms") == 0 then weights.rooms = nil end
	if NavMeshNG.Cvar("navmeshng_navwave") == 0 then weights.sending = nil end
	if opts.hiding == false or not loadHD().Wanted() then weights.hiding = nil end -- FNAVHIDE: the bar counts the hiding-spot pass only when it will run
	job.progress = NPG.New(weights)
	job.progress.newVersion = opts.newVersion == true -- the mesh is made again for a new version of the generator: the bar says so (NPG.Tag), with the version of that mesh and ours
	job.progress.from, job.progress.to = opts.fromGen, NP.GEN_VERSION
	job.to = opts.to -- the player who asked (nil: every superadmin)
	job.everyone = opts.everyone and true or false -- NAVRELEASE1: every connected player sees the bar
	job.replace = opts.replace and true or false
	NP.lastFail = nil
	NP.SendProgress(job, true)

	opts.tick = function(done, total, phase)
		local now = SysTime()

		if phase == "sampling" then job.cells = done or job.cells end

		job.phase = phase or job.phase
		job.progress:Update(phase, done, total, now)

		if now >= job.sendAt then
			NP.SendProgress(job)
		end

		-- O3: every phase hands the frame back once its budget is spent (navmeshng_navprep_ms_per_frame); before, only the sampling did and each later phase ran in ONE frame
		if now > sliceEnd then
			coroutine.yield()
		end
	end

	-- NAVSPEED4 (opts.cacheRead, set by `navmeshng_nav_prepare generate replace` through NP.CacheAllowed): the mesh of data/navmeshng_nav/<map>_cache.json when its signature fits, in place of the build;
	-- opts.cacheWrite: after a build the file is written for the next time. Both inside the run's own frames (the read is one frame of file and text work, then the areas are made in slices).
	if opts.cacheWrite then
		local inner = onDone

		job.onDone = function(res, why)
			if res and not res.fromCache then
				local ok, path, n = pcall(NP.SaveCache, NP.CacheSig({cell = res.cell}), {jumpEdges = res.jumpList, carried = res.carriedMarks})
				res.cacheSaved = ok and path and (path .. " (" .. tostring(n) .. " areas)") or nil
				res.cacheSaveError = (not ok and tostring(path)) or (ok and not path and tostring(n)) or nil
			end

			if inner then inner(res, why) end
		end
	end

	job.co = coroutine.create(function()
		NP.cacheMiss = nil

		if opts.cacheRead then
			local snap, why = NP.ReadCache(NP.CacheSig({cell = opts.cell, yield = function() opts.tick(0, 1, "sampling") end}))

			-- a cache made with no soldier (no climb links known) is not read by one that needs them
			if snap and NavMeshNG.Bridge.JumpEdgesWanted() and (opts.links == nil and NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 or opts.links) and not snap.jumpsKnown then
				snap, why = nil, "no climb links stored"
			end

			if snap then
				coroutine.yield() -- the file is read: the frame is spent

				return NP.GenerateFromCache(opts, snap)
			end

			NP.cacheMiss = why -- the command says why the file was not used
		end

		return NP.Generate(opts)
	end)

	running = job
	-- NAVRELEASE1: the hook of the player who joins during the run exists only while a job for everyone runs
	if NP.EveryoneSees(job) then
		NavMeshNG.Fault.Hook("PlayerInitialSpawn", "navmeshng_navprep_late", function(ply)
			NP.SendProgressTo(ply)
		end)
	end

	NavMeshNG.EmitStarted({map = game.GetMap(), cell = opts.cell, replace = job.replace})

	NavMeshNG.EveryTick("navmeshng_navprep_run", function()
		local t0 = SysTime()
		sliceEnd = t0 + NavMeshNG.SliceSeconds()
		local ok, res, why = coroutine.resume(job.co)
		-- O3: the longest piece of work done in one frame (the report of the command; the "worst frame" )
		local ms = (SysTime() - t0) * 1000
		if ms > job.worstMs then job.worstMs, job.worstPhase = ms, job.phase end

		if not ok then
			finish(nil, "error: " .. tostring(res))
		elseif coroutine.status(job.co) == "dead" then
			finish(res, why)
		end
	end)

	return true
end

-- the asked grid; refused (never when cancelled), the 26 u one once. opts(cell) -> the options of NP.Start, done(res, why). Returns what the first NP.Start answered
function NP.StartFineThenCoarse(cell, opts, done)
	local ok, why = NP.Start(opts(cell), function(res, reason)
		if not res and cell < NP.COARSE_CELL and reason ~= "cancelled" then
			MsgN("[NavMeshNG] The fine mesh (" .. cell .. " u) was refused: " .. tostring(reason) .. " Trying the " .. NP.COARSE_CELL .. " u grid.")
			NavMeshNG.SafeTimer("navmeshng_navprep_coarse_retry", 0, 1, function() NP.StartFineThenCoarse(NP.COARSE_CELL, opts, done) end)

			return
		end

		done(res, reason)
	end)

	if not ok then done(nil, why) end

	return ok, why
end

-- N-3: called by NF.Ensure on a map with neither a navmesh nor a node graph, when navmeshng_fallback_generate is 1. Once per map.
function NP.StartFallback()
	if running or NP.attempted == game.GetMap() then
		return false
	end

	NP.attempted = game.GetMap()
	local cell = NP.FallbackCell()

	-- O3 E6 (navmeshng_nav_cache): the mesh built at an earlier load of this map, read back instead of built again when its signature matches
	-- (the fine grid first; a map too big for it was built on the 26 u grid and cached under that one)
	if NavMeshNG.Cvar("navmeshng_nav_cache") == 1 then
		local t0 = SysTime()
		local n, why = NP.LoadCache(NP.CacheSig({cell = cell}))

		if not n and cell < NP.COARSE_CELL then
			n, why = NP.LoadCache(NP.CacheSig({cell = NP.COARSE_CELL}))
		end

		if n then
			local NF = NavMeshNG.Bridge.Fallback()
			NF.builtFor = game.GetMap()
			NF.lastBuild = {areas = n, source = "generator cache", seconds = SysTime() - t0}
			print(string.format("[NavMeshNG] This map has neither a navmesh nor a node graph: read %d walking areas of the addon's generator from data/%s in %.2f s (navmeshng_nav_cache).", n, NP.CachePath(game.GetMap()), SysTime() - t0))
			NavMeshNG.EmitReady("cache", true, n)

			return true
		end

		NP.cacheMiss = why
	end

	local function done(res, why)
		if res then
			print(string.format("[NavMeshNG] This map has neither a navmesh nor a node graph: built a mesh of %d walking areas in %.1f s (in memory, cell %d u).", res.areas, res.seconds, res.cell))

			if NavMeshNG.Cvar("navmeshng_nav_cache") == 1 then
				local path, err = NP.SaveCache(NP.CacheSig({cell = cell}))
				print(path and ("[NavMeshNG] saved for the next load: data/" .. path) or ("[NavMeshNG] not saved: " .. tostring(err)))
			end
		else
			print("[NavMeshNG] No mesh for this map: " .. tostring(why))
		end
	end

	return NP.StartFineThenCoarse(cell, function(c)
		cell = c

		return {cell = c, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap")}
	end, done)
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- Saving: the areas as plain numbers in data/navmeshng_nav/<map>.json. Never maps/.

function NP.SavePath(map)
	return NP.SAVE_DIR .. "/" .. string.gsub(tostring(map), "[^%w_%-]", "_") .. ".json"
end

-- MEASURED (navcache_job, gm_construct): util.JSONToTable gives back at most 15 000 items of an array (27 252 corners came back as 15 000): the cache keeps its number lists
-- as TEXT ("1,2.5,-3") and NP.CheckCache reads them back. FIX-2: NP.Save (format 2) does the same now (its format 1, the JSON arrays, was cut at 1 250 areas).
-- (moved up: the snapshot file's reader needs it too)
local function pack(list)
	local parts = {}

	for i = 1, #list do
		parts[i] = string.format("%.1f", (tonumber(list[i]) or 0) + 0.0)
	end

	return table.concat(parts, ",")
end

local function unpackList(s)
	local list, n = {}, 0

	for v in string.gmatch(s, "[^,]+") do
		n = n + 1
		list[n] = tonumber(v)
	end

	return list
end

-- areas: {id, c = 12 numbers (the 4 corners x, y, z), to = ids it leads to, side = the side of each link of `to` (0 to 3, NG.Reconnect; optional: files made before it was kept), attr = the attribute bits (O3, optional)}
-- NAVSPEED4: the cache keeps the engine's float32 exactly (nine significant digits), the snapshot file of NP.Save one decimal as before
local function packPrecise(list)
	local parts = {}

	for i = 1, #list do
		parts[i] = string.format("%.9g", tonumber(list[i]) or 0)
	end

	return table.concat(parts, ",")
end

function NP.EncodeSnapshot(snap, info)
	local ids, corners, links, sides, index, attrs = {}, {}, {}, {}, {}, {}
	local anyAttr, anySide = false, false

	for i, a in ipairs(snap.areas) do
		index[a.id] = i
		ids[i] = a.id
		attrs[i] = a.attr or 0
		anyAttr = anyAttr or (a.attr or 0) ~= 0

		for k = 1, 12 do
			corners[#corners + 1] = info and info.precise and a.c[k] or math.Round(a.c[k], 1)
		end
	end

	for i, a in ipairs(snap.areas) do
		for k, to in ipairs(a.to) do
			if index[to] then
				links[#links + 1] = i
				links[#links + 1] = index[to]
				sides[#sides + 1] = a.side and a.side[k] or -1
				anySide = anySide or sides[#sides] >= 0
			end
		end
	end

	return {format = 1, map = info and info.map, bspSize = info and info.bspSize, ids = ids, corners = corners, links = links, sides = anySide and sides or nil, attrs = anyAttr and attrs or nil}
end

-- FIX-2: the file of NP.Save, format 2: the encoded snapshot with its number lists written as text, one string each ("1,2.5,-3"), which util.JSONToTable gives back whole
-- (format 1 kept them as JSON arrays and came back cut at 15 000 items: a mesh of more than 1 250 areas lost its corners). NP.DecodeSnapshot reads both.
function NP.TextSnapshot(e)
	return {format = 2, map = e.map, bspSize = e.bspSize, ids = pack(e.ids), corners = pack(e.corners), links = pack(e.links), sides = pack(e.sides or {}), attrs = pack(e.attrs or {})}
end

function NP.DecodeSnapshot(t)
	local snap = {map = t.map, bspSize = t.bspSize, areas = {}}

	-- FIX-2: format 2 keeps each number list as one text (util.JSONToTable gives back at most 15 000 items of an array); format 1 (arrays) is still read
	if isstring(t.corners) then
		t = {map = t.map, bspSize = t.bspSize, ids = unpackList(t.ids), corners = unpackList(t.corners), links = unpackList(t.links), sides = unpackList(t.sides or ""), attrs = isstring(t.attrs) and #t.attrs > 0 and unpackList(t.attrs) or nil}
	end

	for i, id in ipairs(t.ids) do
		local c = {}

		for k = 1, 12 do
			c[k] = t.corners[(i - 1) * 12 + k]
		end

		snap.areas[i] = {id = id, c = c, to = {}, side = {}, attr = t.attrs and t.attrs[i] or 0}
	end

	for i = 1, #t.links, 2 do
		local a = snap.areas[t.links[i]]
		local side = t.sides and t.sides[(i + 1) / 2]
		a.to[#a.to + 1] = t.links[i + 1]
		a.side[#a.to] = side and side >= 0 and side or nil
	end

	return snap
end

function NP.Snapshot()
	local list = {}

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = {}

		for k = 0, 3 do
			local p = a:GetCorner(k)
			c[#c + 1], c[#c + 2], c[#c + 3] = p.x, p.y, p.z
		end

		local to, side = {}, {}

		for d = 0, 3 do
			for _, n in ipairs(a:GetAdjacentAreasAtSide(d)) do
				to[#to + 1], side[#side + 1] = n:GetID(), d
			end
		end

		list[i] = {id = a:GetID(), c = c, to = to, side = side, attr = a:GetAttributes()}
	end

	return {areas = list}
end

-- the links of a decoded snapshot (`to` = indexes) between the areas made from it (made[i] = CNavArea or nil), each on the side it had. tick: called every 256 areas
function NP.LinkSnapshot(snap, made, tick)
	local NG, box = loadNG(), {}

	for i, a in ipairs(snap.areas) do
		local c = a.c
		box[i] = {c[1], c[2], c[7], c[8], c[3], c[6], c[9], c[12]}
	end

	for i, a in ipairs(snap.areas) do
		if tick and i % 256 == 0 then tick(i, #snap.areas, "areas") end

		if made[i] then
			for k, j in ipairs(a.to) do
				if made[j] then NG.Reconnect(made[i], made[j], a.side and a.side[k], box[i], box[j]) end
			end
		end
	end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- O3 E6 (SOTA_GAP_AUDIT_2 E6: the json was written and never read back): navmeshng_nav_cache. The mesh our generator built for a map with neither a .nav nor an .ain is written
-- to data/navmeshng_nav/<map>_cache.json with a SIGNATURE (the format, the generator's version, the size of the .bsp and the hash of its geometry, the options that change the mesh) and a check sum of the
-- payload; at the next load of the map NP.StartFallback reads it back (one frame, no trace) instead of building it again (6 s to 100+ s). Any difference refuses the file
-- (it is then built and written again): another .bsp, another generator version, other options, a file cut short or edited. Never maps/.

NP.CACHE_FORMAT = 2 -- 2 (NAVSPEED4): the corners keep the engine's float (nine digits, not one decimal), the climb links and the time of the build are in the file
NP.GEN_VERSION = NavMeshNG.NavParts.LIST.mesh.version -- the versions and their history: sv_navparts.lua
-- The oldest version whose SAVED meshes are kept at map start: a mesh of ours of a lower version, or with none noted, is built again once (NavSnap.Judge, "ours_old").
NP.GEN_OLDEST = NavMeshNG.NavParts.LIST.mesh.oldest

NavMeshNG.AddCvar("navmeshng_nav_cache", "0", "O3 E6: 1 = the mesh the addon's generator builds for a map with neither a navmesh nor a node graph (navmeshng_fallback_generate) is kept in data/navmeshng_nav/<map>_cache.json with the map's signature and read back at the next load of the map instead of being built again (a few seconds to a minute saved); any change of the map file, the generator or its options builds it again. 0 = built at every load")

function NP.CachePath(map)
	return NP.SAVE_DIR .. "/" .. string.gsub(tostring(map), "[^%w_%-]", "_") .. "_cache.json"
end

-- the signature of a mesh our generator builds now on this map; opt = {cell, map, bsp (tests), yield (the hash of the map, read once a session)}
-- NAV-CROUCHGATE: the free air over the body the generator asks for (navmeshng_navgen_headroom, 0 to 6 u; `override` = a caller's value, tests and jobs)
function NP.Headroom(override)
	return math.Clamp(tonumber(override) or tonumber(NavMeshNG.Cvar("navmeshng_navgen_headroom")) or 2, 0, 6)
end

function NP.CacheSig(opt)
	opt = opt or {}
	local NG = loadNG()
	local map = opt.map or game.GetMap()

	return {
		format = NP.CACHE_FORMAT, gen = NP.GEN_VERSION, map = map,
		bsp = opt.bsp or file.Size("maps/" .. map .. ".bsp", "GAME"),
		hash = NavMeshNG.NavSnap and (NavMeshNG.NavSnap.MapHash({map = map, yield = opt.yield})) or nil, -- a map can be updated with no change of size; nil: it could not be read
		cell = tonumber(opt.cell) or NP.COARSE_CELL, decomp = opt.decomp or NP.Decomp(),
		-- NAVSPEED4: the options that change the mesh and had no letter in nm16 (a cache is read by `generate replace` now, so none may be missing): what the body traces see (entities), the BSP floor seeds,
		-- the open sides that reach the last body position, the nudge through narrow doors, the step sweep, the stair flights
		opts = opt.opts or ("e" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_entities")) .. "b" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_bsp_seeds")) .. "r" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_edge_reach")) .. "n" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_nudge"))
			.. "p" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_step_sweep")) .. "f" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_stairs_flights")) .. "l" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_ladders")) .. "y" .. tostring(NavMeshNG.Cvar("navmeshng_navgen_walkways")) .. "s" .. tostring(NavMeshNG.Cvar("navmeshng_navsliver")) .. tostring(NavMeshNG.Cvar("navmeshng_navsteep"))
			.. (NavMeshNG.Cvar("navmeshng_navgen_provider") == 0 and "t" or "")), -- "t": the engine's traces. The mesh is the same, but who asks for them wants them, not what the map file gave; the caches made before stay valid
		links = opt.links or (NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1 and 1 or 0),
		attributes = opt.attributes or (NavMeshNG.Cvar("navmeshng_navgen_attributes") == 1 and 1 or 0),
		-- NM-16: the wall rows, the flat merge and the touch links change the mesh: three digits 0 / 1
		nm16 = opt.nm16 or ((NavMeshNG.Cvar("navmeshng_navgen_edge_rows") == 1 and "1" or "0") .. (NavMeshNG.Cvar("navmeshng_navgen_merge") == 1 and "1" or "0") .. (NavMeshNG.Cvar("navmeshng_navgen_touch_links") == 1 and "1" or "0")
			.. (NavMeshNG.Cvar("navmeshng_navgen_shift_hold") == 1 and "1" or "0") .. (NavMeshNG.Cvar("navmeshng_navgen_relink") == 1 and "1" or "0") .. tostring(NavMeshNG.Cvar("navmeshng_navgen_prune_local") or 0) .. (NavMeshNG.Cvar("navmeshng_navgen_ledge_walk") == 1 and "1" or "0") .. (NavMeshNG.Cvar("navmeshng_navgen_drop_slivers") == 1 and "1" or "0") .. (NavMeshNG.Cvar("navmeshng_navgen_stair_exempt") == 1 and "s" or "") .. (NavMeshNG.Cvar("navmeshng_navgen_crouch") == 1 and "c" or "") .. (NP.Headroom() == 2 and "" or ("h" .. NP.Headroom())) .. (NavMeshNG.Cvar("navmeshng_navgen_water") == 1 and ("w" .. (NavMeshNG.Cvar("navmeshng_navgen_water_depth") == 64 and "" or tostring(NavMeshNG.Cvar("navmeshng_navgen_water_depth")))) or "") .. (NavMeshNG.Cvar("navmeshng_navgen_skybox") == 1 and "" or "k") .. (NavMeshNG.Cvar("navmeshng_navgen_borders") == 1 and "b" or "")) -- "k": NAVSKY1 the 3D skybox meshed (the rule off; GEN_VERSION 10); "w": NAVWATER1 deep water not sampled (GEN_VERSION 8); "s" only when on: a cache made before NM-18 stays valid; "c": NM-11 CROUCH areas (GEN_VERSION 7)
	}
end

function NP.SigEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return false end

	for _, k in ipairs({"format", "gen", "map", "bsp", "hash", "cell", "decomp", "links", "attributes", "nm16", "opts"}) do
		if a[k] ~= b[k] then return false, k end
	end

	return true
end

-- the check sum of the packed lists; a cache written before the sides of the links were kept has none, and the sum of the others
local function cacheSum(P)
	return util.CRC(P.ids .. "|" .. P.corners .. "|" .. P.links .. "|" .. P.attrs .. "|" .. P.jumps .. (P.sides and "|" .. P.sides or ""))
end

-- the file's table for a snapshot and a signature (pure but for util.CRC). extra = {jumps = {{i, j}, ...} (the climb links, by index in the snapshot; a table, even empty, says they are known),
-- at = the time the mesh was built}
function NP.EncodeCache(snap, sig, extra)
	extra = extra or {}
	local e = NP.EncodeSnapshot(snap, {map = sig.map, bspSize = sig.bsp, precise = true})
	local flat = {}

	for _, pair in ipairs(extra.jumps or {}) do
		flat[#flat + 1], flat[#flat + 2] = pair[1], pair[2]
	end

	local t = {sig = sig, at = extra.at or os.time(), jumpsKnown = extra.jumps ~= nil,
		packed = {ids = packPrecise(e.ids), corners = packPrecise(e.corners), links = packPrecise(e.links), attrs = packPrecise(e.attrs or {}), jumps = packPrecise(flat), sides = packPrecise(e.sides or {})}}
	t.sum = cacheSum(t.packed)

	return t
end

-- the snapshot of a cache table when it fits `sig`, else nil and why ("not a cache", "signature: <field>", "check sum", "empty")
function NP.CheckCache(t, sig)
	if type(t) ~= "table" or type(t.sig) ~= "table" or type(t.packed) ~= "table" then
		return nil, "not a cache"
	end

	local P = t.packed

	if not (isstring(P.ids) and isstring(P.corners) and isstring(P.links) and isstring(P.attrs) and isstring(P.jumps) and (P.sides == nil or isstring(P.sides))) then
		return nil, "not a cache"
	end

	local same0, field0 = NP.SigEqual(t.sig, sig)

	if not same0 then
		return nil, "signature: " .. tostring(field0)
	end

	if t.sum ~= cacheSum(P) then
		return nil, "check sum"
	end

	local at, jumpsKnown = tonumber(t.at), t.jumpsKnown == true
	local flat = unpackList(P.jumps)
	local jumps = {}

	for i = 1, #flat - 1, 2 do jumps[#jumps + 1] = {flat[i], flat[i + 1]} end

	t = {sig = t.sig, ids = unpackList(P.ids), corners = unpackList(P.corners), links = unpackList(P.links), sides = unpackList(P.sides or ""), attrs = unpackList(P.attrs)}

	if #t.attrs == 0 then t.attrs = nil end

	if #t.corners ~= #t.ids * 12 then
		return nil, "check sum"
	end

	if #t.ids == 0 then
		return nil, "empty"
	end

	local snap = NP.DecodeSnapshot(t)
	snap.jumps, snap.jumpsKnown, snap.at = jumps, jumpsKnown, at

	return snap
end

-- writes a snapshot as the map's cache file (data/navmeshng_nav/<map>_cache.json, never maps/); returns the path
function NP.WriteCache(snap, sig, extra)
	file.CreateDir(NP.SAVE_DIR)
	local path = NP.CachePath(sig.map)
	file.Write(path, util.TableToJSON(NP.EncodeCache(snap, sig, extra)))

	return path
end

-- the mesh in memory as the map's cache. extra.jumpEdges = the climb links by engine area id ({[idA] = {[idB] = true}}, NG.ToNavMesh stats.jumpList), kept by index so that a read mesh gets them back
function NP.SaveCache(sig, extra)
	local snap = NP.Snapshot()

	if #snap.areas == 0 then
		return nil, "no walking areas in memory"
	end

	extra = extra or {} -- carried: {[area id] = the PRECISE / NO_JUMP marks NavCarry added}
	local file_extra = {at = extra.at or os.time()}

	-- the blocked marks are computed again after a read (NG.MarkBlocked), as after a build: the bit that MarkAsBlocked sets (NavBlocked.NAV_BLOCKER) is not part of the mesh; nor are the marks
	-- of a mapper: each read carries those of the mesh it replaces (NavCarry)
	local keep = bit.bnot(65536 + NavMeshNG.Require("NavCarry").MAPPER)

	for _, a in ipairs(snap.areas) do
		a.attr = bit.band(a.attr or 0, keep, bit.bnot(extra.carried and extra.carried[a.id] or 0))
	end

	if extra.jumpEdges then
		local index = {}

		for i, a in ipairs(snap.areas) do index[a.id] = i end

		file_extra.jumps = {}

		for ia, row in pairs(extra.jumpEdges) do
			for ib in pairs(row) do
				if index[ia] and index[ib] then file_extra.jumps[#file_extra.jumps + 1] = {index[ia], index[ib]} end
			end
		end

		table.sort(file_extra.jumps, function(x, y) if x[1] ~= y[1] then return x[1] < y[1] end return x[2] < y[2] end)
	end

	return NP.WriteCache(snap, sig, file_extra), #snap.areas
end

-- NAVSPEED4: the snapshot of the map's cache file when its signature fits `sig`, else nil and why ("no cache file", "signature: <field>", "check sum", ...)
function NP.ReadCache(sig)
	local json = file.Read(NP.CachePath(sig.map), "DATA")

	if not json then
		return nil, "no cache file"
	end

	return NP.CheckCache(util.JSONToTable(json), sig)
end

-- the line the command says when the mesh was read from the cache
function NP.CacheNote(snap)
	return string.format("read from the cache, generated at %s: %d walking areas, no generation needed. `navmeshng_nav_prepare generate replace fresh` builds it again (data/%s).",
		os.date("%Y-%m-%d %H:%M", tonumber(snap and snap.at) or os.time()), #(snap and snap.areas or {}), NP.CachePath(game.GetMap()))
end

-- May `generate replace` read / write the cache? Only the product path (seeds from the spawns, the real world), once per command (`fresh` skips it), with navmeshng_nav_cache_generate 1.
-- `a` = NP.ParseArgs(...), opts = the options of NP.Start. Returns true, or false and the reason.
function NP.CacheAllowed(a, opts)
	opts = opts or {}

	if not a or not a.generate or not a.replace then return false, "not a replacement of the loaded mesh" end

	-- the signature of the cache does not hold the seeds a script added
	if NavMeshNG.Detour and #NavMeshNG.Detour.seeds > 0 then return false, "walkable seeds were added (navmesh.AddWalkableSeed)" end
	if NavMeshNG.Cvar("navmeshng_nav_cache_generate") ~= 1 then return false, "navmeshng_nav_cache_generate is 0" end
	if a.fresh then return false, "fresh" end
	if a.seed == "mesh" or opts.spec or opts.world or opts.seeds then return false, "the seeds are not the product's" end
	-- the geometry spots are made area by area while the areas are built (no hiding-spot pass): not in the cache
	if NavMeshNG.Bridge.GeometrySpotsWanted() and not loadHD().Wanted() then return false, "geometry hiding spots are made while the areas are built" end

	return true
end

-- lays a snapshot down as nav areas (the map has none: the caller checks), with its links and attributes; returns the number of areas
function NP.ApplySnapshot(snap, opts)
	local made = {}

	for i, a in ipairs(snap.areas) do
		local c = a.c
		local area = navmesh.CreateNavArea(Vector(c[1], c[2], c[3]), Vector(c[7], c[8], c[9]))

		if area then
			area:SetCorner(0, Vector(c[1], c[2], c[3]))
			area:SetCorner(1, Vector(c[4], c[5], c[6]))
			area:SetCorner(2, Vector(c[7], c[8], c[9]))
			area:SetCorner(3, Vector(c[10], c[11], c[12]))

			if (a.attr or 0) ~= 0 then area:SetAttributes(a.attr) end

			made[i] = area
		end
	end

	NP.LinkSnapshot(snap, made)

	local NBK = NavMeshNG.Require("NavBlocked")

	if NBK then NBK.Ask("snapshot") else RunConsoleCommand("nav_update_blocked") end -- NM-13: sliced above 10 000 areas

	-- FNAVHIDE: the snapshot (like the JSON on disk) keeps no hiding spot: they are computed again, over frames (navmeshng_navgen_hiding_spots)
	NavMeshNG.Bridge.Changed("snapshot") -- roomkey1: runs the hiding-spot reset (HD.MeshChanged) and the others
	local HDS = loadHD()

	if HDS and (not opts or opts.hiding ~= false) then HDS.Schedule("snapshot") end

	return navmesh.GetNavAreaCount()
end

-- reads data/navmeshng_nav/<map>_cache.json and lays it down when it fits `sig`; returns the number of areas, or nil and why
function NP.LoadCache(sig)
	if navmesh.GetNavAreaCount() > 0 then
		return nil, "the map has areas"
	end

	local snap, why = NP.ReadCache(sig)

	if not snap then
		return nil, why
	end

	local n = NP.ApplySnapshot(snap)
	local NL = NavMeshNG.Require("NavLadder")

	if NL.Wanted() then NL.Make((NL.Find(traceWorld({}, "trace")))) end -- the file keeps no ladder

	return n
end

-- Writes the areas in memory to data/navmeshng_nav/<map>.json; an earlier file of the map is kept as <map>_old.json. Returns the path and the number of areas.
function NP.Save()
	local path = NP.SavePath(game.GetMap())
	local snap = NP.Snapshot()

	if #snap.areas == 0 then
		return nil, "no walking areas in memory"
	end

	file.CreateDir(NP.SAVE_DIR)

	if file.Exists(path, "DATA") then
		local old = string.gsub(path, "%.json$", "_old.json")
		file.Delete(old)
		file.Write(old, file.Read(path, "DATA") or "")
	end

	file.Write(path, util.TableToJSON(NP.TextSnapshot(NP.EncodeSnapshot(snap, {map = game.GetMap(), bspSize = file.Size("maps/" .. game.GetMap() .. ".bsp", "GAME")}))))

	return path, #snap.areas
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The command.

function NP.Facts()
	local map = game.GetMap()
	local NF = NavMeshNG.Bridge.Fallback()
	local f = file.Open("maps/" .. map .. ".nav", "rb", "GAME")
	local header

	if f then
		header = NP.ParseNavHeader(f)
		f:Close()
	end

	local areas = navmesh.GetNavAreaCount()

	return {
		map = map,
		hasNavFile = file.Exists("maps/" .. map .. ".nav", "GAME"),
		navState = NP.NavState(header, file.Size("maps/" .. map .. ".bsp", "GAME")),
		navLoaded = (NavMeshNG.Detour and NavMeshNG.Detour.Original or navmesh).IsLoaded(),
		hasAin = file.Exists("maps/graphs/" .. map .. ".ain", "GAME"),
		areas = areas,
		builtBy = NF.builtFor == map and NF.lastBuild and (NF.lastBuild.source == "generator" and "own mesh generator" or "node graph") or nil,
		-- O3 (the lead: "a sweep of 69 k areas freezes the game 11 s"): the pieces are counted in the command's frame only up to NP.PIECES_MAX areas
		pieces = areas > 0 and areas <= NP.PIECES_MAX and NP.PieceSummary(NF.PieceSizes()) or nil
	}
end

-- The console of the server. Chat only for the refusal of a command (`chat`): the run itself says nothing in the chat until its one end line (NP.ChatSend).
local function say(ply, text, chat)
	print("[NavMeshNG] " .. text)

	if chat and IsValid(ply) then
		NavMeshNG.Chat.Print(ply, text, "[NavMeshNG] ")
	end
end

NP.USAGE = "Usage: navmeshng_nav_prepare [generate [replace] [save] [fine | coarse] [fresh] [seed=mesh|spawns]]  (replace: build OUR mesh in memory in place of the loaded one; fresh: build it even when data/navmeshng_nav holds the same mesh already)"

-- The body of the command (O3: testable; returns what it did: "denied", "unknown", "reported", "busy", "has_areas", "started", "failed"). ply nil = the server console.
function NP.RunCommand(ply, args)
	if IsValid(ply) and not ply:IsSuperAdmin() then
		say(ply, "navmeshng_nav_prepare is for a superadmin (or the server console)", true)

		return "denied"
	end

	local a = NP.ParseArgs(args)

	if #a.unknown > 0 then
		say(ply, "unknown argument: " .. table.concat(a.unknown, " ") .. ". " .. NP.USAGE, true)

		return "unknown"
	end

	for _, line in ipairs(NP.Report(NP.Facts())) do
		say(ply, line)
	end

	if not a.generate then
		return "reported"
	end

	if NP.Busy() then
		say(ply, "a generation is already running: wait for its end", true)

		return "busy"
	end

	local before = NP.AreaCount()

	if before > 0 and not a.replace then
		say(ply, "not generating: the map already has walking areas. To build OUR generator's mesh in their place (in memory only): navmeshng_nav_prepare generate replace", true)

		return "has_areas"
	end

	local opts = {cell = a.fine and NP.FINE_CELL or NP.COARSE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, say = function(s) say(ply, s) end, to = IsValid(ply) and ply or nil}

	if a.replace then
		opts.replace = true

		if a.seed == "mesh" and before > 0 then
			local seeds, surface = NP.MeshSeeds()
			opts.spec = {seeds = seeds, surface = surface}
		end

		-- NAVSPEED4: the cache of this map's mesh (data/navmeshng_nav/<map>_cache.json) is read when its signature fits, and written after a build; `fresh` skips it
		local useCache, whyNot = NP.CacheAllowed(a, opts)
		opts.cacheRead, opts.cacheWrite = useCache, useCache

		if not useCache and a.fresh then say(ply, "fresh: the mesh cache is not read; the mesh is built now (and the cache written again)") opts.cacheWrite = NavMeshNG.Cvar("navmeshng_nav_cache_generate") == 1 and a.seed ~= "mesh" end

		say(ply, "REPLACES the walking mesh IN MEMORY with the one of our generator (cell " .. opts.cell .. " u, seeds: " .. (opts.spec and (#opts.spec.seeds .. " centres of the areas loaded now") or ("spawns, ground nodes, lattice" .. (NavMeshNG.Cvar("navmeshng_navgen_bsp_seeds") == 1 and ", the map's floor faces" or ""))) ..
			"). NOTHING is written to maps/. Reload the map to get the engine's mesh back. The memory cap (" .. tostring(NavMeshNG.NavMem and NavMeshNG.NavMem.CapMB() or "?") .. " MB) applies.")
	end

	local ok, why = NP.Start(opts, function(res, reason)
		-- the one chat line of the end, to the players who saw the bar (a command never writes `maps/`: `save` writes data/navmeshng_nav)
		local NB = NavMeshNG.NavBoot
		local targets = NP.ProgressTargets(IsValid(ply) and ply or nil, NB ~= nil and NB.ProgressForAll() or false)
		local text = NavMeshNG.NavProgress.EndText(res and {ok = true, areas = res.areas, saved = "off", map = game.GetMap()} or {ok = false, why = reason})

		if #targets > 0 then NP.ChatSend(targets, text) end

		if not res then
			say(ply, "no mesh was built: " .. tostring(reason))

			return
		end

		if res.fromCache then
			say(ply, string.format("restored %d walking areas (before: %d) and %d links in memory in %.1f s (the longest frame of work: %d ms). Nothing was written to maps/.", res.areas, res.areasBefore or 0, res.links or 0, res.seconds, res.worstFrameMs or 0))
			say(ply, res.cacheNote)
		else
			say(ply, string.format("built %d walking areas (before: %d) and %d links in memory in %.1f s (%d cells of %d u, %d areas dropped as too small%s; the longest frame of work: %d ms). Nothing was written to maps/.",
				res.areas, res.areasBefore or 0, res.links or 0, res.seconds, res.cells, res.cell, (res.rects or 0) - (res.kept or 0), res.jumps and string.format(", %d jump and %d drop links", res.jumps, res.drops or 0) or "", res.worstFrameMs or 0))

			if opts.cacheRead and NP.cacheMiss and NP.cacheMiss ~= "no cache file" then say(ply, "the mesh cache was not used (" .. tostring(NP.cacheMiss) .. "): the mesh was built") end

			if res.cacheSaved then say(ply, "the mesh is kept for the next time: data/" .. res.cacheSaved .. " (navmeshng_nav_cache_generate; `fresh` skips it)") end
		end

		if res.carry then
			local l = res.carry.ladders or {}
			say(ply, string.format("carried over from the replaced mesh (navmeshng_navgen_carry): %d areas got a place name, %d a mapper's mark, %d ladders re-made (%d already there)", res.carry.places or 0, res.carry.marks or 0, l.made or 0, l.skipped or 0))
		end

		if res.ladders then
			local l = res.ladders
			say(ply, string.format("ladders of the map (navmeshng_navgen_ladders): %d found (%d entities, %d brushes), %d made and joined at both ends, %d with no usable end, %d with no area at an end", l.found, l.entities, l.brushes, l.made, l.refused, l.unjoined))
		end

		if res.hiding then
			say(ply, loadHD().Summary(res.hiding, res.areas))
		end

		if res.laddersSkipped then
			say(ply, "the ladders of the map were not joined to this mesh (more than " .. NP.LADDERS_MAX .. " areas and the soldier addon's ladders_slice_ms setting is 0: that step alone froze the game 7 s on 39 561 areas)")
		end

		if a.save then
			local path, n = NP.Save()
			say(ply, path and ("saved " .. n .. " areas to data/" .. path) or ("not saved: " .. tostring(n)))
		end
	end)

	if not ok then
		say(ply, tostring(why), true)

		return "failed"
	end

	return "started"
end

concommand.Add("navmeshng_nav_prepare", function(ply, _, args)
	NP.RunCommand(ply, args)
end)
