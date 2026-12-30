-- WHAT THIS ADDON COMPUTES AND KEEPS, AND WITH WHICH VERSION (owner, 2026-12-27). One entry per part: its own version, and the parts it is made from (needs). An update of a part makes that part again, and the
-- parts that depend on it; never the parts it is made from: new ladders do not generate a mesh. No data is converted: what is too old is computed again.
--
-- TO ADD SOMETHING THAT IS COMPUTED AND KEPT (a file in data/, a record): add it here, write its version beside the data, refuse the data when PT.Old says so, and give PT.OnRenewed what throws it away.
-- TO CHANGE HOW A PART IS COMPUTED: raise its version here. Nothing else.
--
--   version   goes up when the result of the part changes
--   oldest    the oldest version still kept (nothing said: the version itself, each change computes it again). For the mesh only, which costs minutes
--   needs     the parts it is made from: a tree or a Y, never a circle (PT.Check, tested)
--
--   PT.Old(name, version, list) -> bool        too old to be kept; nil (no version was noted) is older than all
--   PT.Dependents(name, list) -> {names}       what is made from it, near or far, each once and after what it is made from
--   PT.Check(list) -> true | false, why        no circle, no unknown name
--   PT.OnRenewed(name, fn)                     fn() throws away what is kept of the part; one per part
--   PT.Renewed(name)                           the part was made again: what depends on it is thrown away, in order
--
-- Where each version is noted: mesh and ladders in the record of the save (data/navmeshng_navbackup/*.json: gen, parts.ladders), zones and rooms in the head of their file. The in/out map has no OnRenewed: its file
-- holds a fingerprint of the areas it was made from, so another mesh is seen by itself.

NavMeshNG = NavMeshNG or {}

local PT = NavMeshNG.NavParts or {}
NavMeshNG.NavParts = PT

PT.LIST = {
	-- the areas, their links and marks. ng6 lift/riser = 2, O3 = 3, NM-16 edge rows / merge / touch links = 4, NAVREVIEW1-c stair flights marked = 5, step sweep = 6, CROUCH areas = 7, NAVWATER1 deep water not sampled = 8, NAVSOTA1 R2 largest-first cover = 9, NAVSKY1 the 3D skybox left out = 10, NAVWADE1 navmeshng_navgen_water ON by default = 11, NAV-CROUCHGATE headroom 2 = 12, the floor only a ladder reaches = 13, locked doors / brush entities / panes / fixed props are walls without the soldier addon too = 14, the .ain ground nodes are seeds without him too / the edge cases of the obstacle rule and the ladders of a map that were missed or badly placed / narrow doors, treads of 12 u, the side and the length of a link, edges of nudged cells, the toy room of a 3D skybox left out on more maps = 15, the narrow / steep pass baked into the mesh = 16, the floor of the moving pieces one walks on = 17, no seed on an invisible floor (the slab under the terrain) = 18, air ducts of 44 u and narrow low passages = 19, the seeds of the map file on its floors and no longer in the slabs over its ceilings = 20, the areas are cut again for shorter borders and the tops of the static props have a floor = 21, no seed from a ground node that falls to an invisible floor = 22, the tops of the fixed prop_dynamic are floors = 23, the floors that the ladders of version 3 reach = 24, air ducts of 40 u, a small thing raises no area, the floors that the ladders of version 4 reach = 25
	-- Every server that updates pays one generation per map for a new "oldest": raise it to the version only for a real fix of the areas (19: owner, 2026-12-28, the ducts and the invisible floor; 23: owner, 2026-12-29, the shorter borders, the tops of the props, the invisible floor under the terrain, the boats; 24: the ladders of the ducts; 25: the ducts of 40 u, the areas a small thing raised over the floor, more ladders; 26: every floor along a ladder, the sky under the map and the toy of its 3D skybox when a machine made the ground nodes; 27: the planks one can break, the floor beside stairs is no stairs; 28: the floors that the ladders of version 6 reach; 29: owner, 2026-12-29, no floor on a clip high over the ground nor on a large slab nobody sees, the end of a ladder on a thin wall, a floor laid a little aslant is no stairs; 30: the floors under water that moves, a locked door is no wall; 31: the damage zones cut out; 32: no way up through a terrain, no false "no jump"; 33: nothing under the back of a terrain, the tops of the round pipes; 34: no cliff behind a railing; 35: what one can break is no wall and has a floor, every place where a damage zone hurts, the catwalks made of brush entities, the invisible floors with NPC nodes at the first start, the terrains without a texture, the things that stand on the ground, no false stairs nor "no jump"; 36: what only the map takes away is no wall, the ducts of 39 u, no floor on an invisible brush the map may take away; 37: the way of the trains that kill cut out; 38: the sills of windows are linked, an area beside steps does not float, the tops of the trapdoors are areas of their own; 39: a door that is open during the generation keeps an area of its own, a func_lod the map takes away is no wall; 40: the areas that lie aslant over the treads of a flight are stairs, rocks and boxes are not, the floor under each door is an area of its own; 41: a kerb beside a gutter is no stair; 42: the floor in the place of a grate that is only wedged in its hole is an area of its own; 43: a straight flight of high steps is one area; no version between 27 and 43 was published).
	-- The floors that only a ladder reaches are found from the ladders: ladders that lead to a new floor need a new mesh too.
	mesh = {version = 43, oldest = 43, needs = {}},
	-- the nav ladders put on the finished mesh. 1 = never noted; 2 = the side and the place read on the model of the ladder, player clips seen as walls; 3 = the ladders that end under a ceiling or high over their landing, and those one only goes down; 4 = in a hole just wide enough, with a thing at the foot, under a roof a little higher, func_useableladder that begin too high; 6 = under a locked hatch, behind a low thing at the foot; 7 = no fake one, those the map has turned off, on a sliding door, at their full height behind an invisible brush, func_simpleladder; 8 = no way down from a fence across the void, nor one that begins over where it lands; 9 = a ladder brush that leans or is turned, read on its real faces
	ladders = {version = 9, needs = {"mesh"}},
	-- the in/out map
	zones = {version = 5, needs = {"mesh"}},
	-- rooms, openings, buildings. 6 = what is behind a locked door; 7 = no fake ladder between two floors, the things that stand on the ground; 8 = what nobody can break is a wall
	rooms = {version = 8, needs = {"mesh", "ladders"}},
}

PT.drops = PT.drops or {}

function PT.Old(name, version, list)
	local part = (list or PT.LIST)[name]

	return (tonumber(version) or 0) < (part.oldest or part.version)
end

function PT.Check(list)
	list = list or PT.LIST
	local state, trail = {}, {}

	local function visit(name)
		if state[name] == "done" then return true end

		trail[#trail + 1] = name

		if state[name] then return false, "a circle: " .. table.concat(trail, " > ") end
		if not list[name] then return false, "not in the list: " .. table.concat(trail, " > ") end

		state[name] = "open"

		for _, need in ipairs(list[name].needs) do
			local ok, why = visit(need)

			if not ok then return false, why end
		end

		state[name] = "done"
		trail[#trail] = nil

		return true
	end

	for _, name in ipairs(table.GetKeys(list)) do
		local ok, why = visit(name)

		if not ok then return false, why end
	end

	return true
end

function PT.Dependents(name, list)
	list = list or PT.LIST
	local seen, out = {}, {}

	-- is it made from the part, near or far; what it is made from goes in first
	local function visit(at)
		if seen[at] ~= nil then return seen[at] end

		seen[at] = false

		for _, need in ipairs(list[at].needs) do
			if visit(need) or need == name then seen[at] = true end
		end

		if seen[at] then out[#out + 1] = at end

		return seen[at]
	end

	local names = table.GetKeys(list)
	table.sort(names)

	for _, at in ipairs(names) do visit(at) end

	return out
end

function PT.OnRenewed(name, fn)
	PT.drops[name] = fn
end

function PT.Renewed(name)
	for _, at in ipairs(PT.Dependents(name)) do
		local ok, err = true, nil

		if PT.drops[at] then ok, err = pcall(PT.drops[at]) end
		if not ok then NavMeshNG.ReportHookError("[NavMeshNG] what was kept of " .. at .. " could not be thrown away: " .. tostring(err) .. "\n") end
	end
end

hook.Add("NavMeshNG_MeshReady", "navmeshng_navparts", function(info)
	if info and info.source == "generated" and not info.trial then PT.Renewed("mesh") end
end)

return PT
