-- NAVDUMP (navmesh research, question 6c): serialise the loaded navmesh into a Lua table / JSON string and rebuild it at run time with
-- navmesh.CreateNavArea / SetCorner / ConnectTo / CreateNavLadder, so a generated mesh can be used WITHOUT a maps/<map>.nav file.
-- Concept only; no code from any clone. Server realm.
--
--   local D = include("...") or dofile-style via lua_exec_file:  NAVDUMP.Export() -> dump table;  NAVDUMP.Rebuild(dump) -> areas, ladders, seconds
--   As a lua_job (path = this file) with args.mode:
--     "fidelity"  (default) 1) computes `pairs` engine paths on the loaded mesh, 2) exports it, measures the JSON and compressed sizes and
--                 writes data/navmeshng_navmesh_research/<map>_navdump.json(.lzma.txt), 3) navmesh.Reset(), 4) rebuilds from the DECODED JSON,
--                 5) compares the structure (corners, links per side, attributes, ladders) and recomputes the same paths.
--                 It needs NavMeshNG (a non-thinking soldier computes the paths). DESTROYS the loaded mesh of this map (map_load restores it).
--     "export"    only writes the dump file.
--     "rebuild"   navmesh.Reset() then rebuilds from data/navmeshng_navmesh_research/<args.file or map_navdump.json>.
-- Dump format v1: {v=1, map, bsp=<bsp size>, areas={{id, nwx,nwy,nwz, sex,sey,sez, nez, swz, attr, place, {out ids}, {spots}, blocked 0/1}...},
--   ladders={{tx,ty,tz, bx,by,bz, width, nx,ny,nz}...}}; spots = flat list x,y,z,flags.

NAVDUMP = NAVDUMP or {}
local D = NAVDUMP

local function r1(x)
	return math.Round(x, 1)
end

function D.Export()
	local out = {v = 1, map = game.GetMap(), bsp = file.Size("maps/" .. game.GetMap() .. ".bsp", "GAME"), areas = {}, ladders = {}}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)
		local conns = {}

		for _, b in ipairs(a:GetAdjacentAreas()) do
			conns[#conns + 1] = b:GetID()
		end

		local spots = {}

		for _, flag in ipairs({1, 2, 4, 8}) do
			for _, p in ipairs(a:GetHidingSpots(flag) or {}) do
				spots[#spots + 1] = r1(p.x)
				spots[#spots + 1] = r1(p.y)
				spots[#spots + 1] = r1(p.z)
				spots[#spots + 1] = flag
			end
		end

		out.areas[#out.areas + 1] = {a:GetID(), r1(nw.x), r1(nw.y), r1(nw.z), r1(se.x), r1(se.y), r1(se.z), r1(ne.z), r1(sw.z), a:GetAttributes(), a:GetPlace() or "", conns, spots, a:IsBlocked() and 1 or 0}
	end

	local seen = {}

	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, lad in ipairs(a:GetLadders()) do
			if not seen[lad:GetID()] then
				seen[lad:GetID()] = true
				local t, b, n = lad:GetTop(), lad:GetBottom(), lad:GetNormal()
				out.ladders[#out.ladders + 1] = {r1(t.x), r1(t.y), r1(t.z), r1(b.x), r1(b.y), r1(b.z), r1(lad:GetWidth()), r1(n.x), r1(n.y), r1(n.z)}
			end
		end
	end

	return out
end

-- Rebuilds every area of `dump` (the current mesh is NOT reset here). Returns {byId = {[old id] = area}, areas, ladders, links, seconds, failed}
function D.Rebuild(dump, yield)
	local t0 = SysTime()
	local byId = {}
	local failed = 0

	for i, r in ipairs(dump.areas) do
		local nw = Vector(r[2], r[3], r[4])
		local se = Vector(r[5], r[6], r[7])
		local a = navmesh.CreateNavArea(nw, se)

		if a then
			a:SetCorner(0, nw)
			a:SetCorner(2, se)
			a:SetCorner(1, Vector(r[5], r[3], r[8]))
			a:SetCorner(3, Vector(r[2], r[6], r[9]))

			if r[10] ~= 0 then
				a:SetAttributes(r[10])
			end

			if r[11] ~= "" then
				a:SetPlace(r[11])
			end

			local s = r[13]

			for k = 1, #s, 4 do
				a:AddHidingSpot(Vector(s[k], s[k + 1], s[k + 2]), s[k + 3])
			end

			if r[14] == 1 and not D.noBlocked then
				a:MarkAsBlocked()
			end

			byId[r[1]] = a
		else
			failed = failed + 1
		end

		if yield and i % 500 == 0 then yield() end
	end

	local links = 0

	for i, r in ipairs(dump.areas) do
		local a = byId[r[1]]

		if a then
			for _, id in ipairs(r[12]) do
				local b = byId[id]

				if b then
					a:ConnectTo(b)
					links = links + 1
				end
			end
		end

		if yield and i % 500 == 0 then yield() end
	end

	local ladders = 0

	for _, l in ipairs(dump.ladders) do
		local n = Vector(l[8], l[9], l[10])
		local lad = navmesh.CreateNavLadder(Vector(l[1], l[2], l[3]), Vector(l[4], l[5], l[6]), l[7], n, 0)

		if lad then
			ladders = ladders + 1
		end
	end

	return {byId = byId, areas = table.Count(byId), failed = failed, links = links, ladders = ladders, seconds = SysTime() - t0}
end

if not job then
	return D
end

-- ===================================================== job ===================================================================
local A = job.args or {}
local MODE = A.mode or "fidelity"
D.oldId = nil
D.noBlocked = A.no_blocked
local map = game.GetMap()
file.CreateDir("navmeshng_navmesh_research")
local fname = "navmeshng_navmesh_research/" .. (A.file or (map .. "_navdump.json"))

if MODE == "rebuild" then
	local dump = util.JSONToTable(file.Read(fname, "DATA"))
	navmesh.Reset()
	job:frames(2)
	local res = D.Rebuild(dump, function() job:yield() end)
	res.byId = nil
	return res
end

local out = {map = map}
local PAIRS = A.pairs or 200
local pairsList = {}
local bot

local function newBot(pos)
	if IsValid(bot) then bot:Remove() end
	bot = NavMeshNG.API.Spawn(pos, Angle(0, 0, 0), {brain = false})
	job:frames(3)
end

local function runPaths()
	local res = {}
	local path = Path("Follow")

	for i, pr in ipairs(pairsList) do
		bot:SetPos(pr[1] + Vector(0, 0, 2))
		bot:ClearLastKnownArea()
		job:frames(2)
		-- the path starts from the bot's LAST KNOWN area: wait until it is the one under the start point (else a stale area is used)
		local want = navmesh.GetNavArea(pr[1] + Vector(0, 0, 10), 60)
		job:wait(function() return bot:GetLastKnownArea() == want end, 1)
		res.stale = (res.stale or 0) + ((bot:GetLastKnownArea() == want) and 0 or 1)
		local ok = path:Compute(bot, pr[2]) and path:IsValid()
		res[i] = ok and math.Round(path:GetLength()) or false
		if ok and A.keep_segments then
			local ids = {}
			for _, sg in ipairs(path:GetAllSegments()) do
				ids[#ids + 1] = IsValid(sg.area) and (D.oldId and D.oldId[sg.area:GetID()] or sg.area:GetID()) or -1
				ids[#ids + 1] = sg.type
			end
			res.segs = res.segs or {}
			res.segs[i] = ids
		end
		job:progress(i, #pairsList, "paths")
	end

	return res
end

if MODE == "fidelity" then
	local areas = navmesh.GetAllNavAreas()
	math.randomseed(A.seed or 777)

	for i = 1, PAIRS do
		local a, b = areas[math.random(#areas)], areas[math.random(#areas)]
		pairsList[i] = {a:GetCenter(), b:GetCenter()}
	end

	newBot(pairsList[1][1])
	out.before = runPaths()
	out.stale_before = out.before.stale or 0

	if A.repeat_check then -- determinism check of the measure itself: the same paths twice on the same mesh
		local again = runPaths()
		local diff = 0

		for i = 1, #again do
			if again[i] ~= out.before[i] then diff = diff + 1 end
		end

		out.repeat_differences = diff
	end

	bot:Remove()
	job:frames(3)
end

local t0 = SysTime()
local dump = D.Export()
out.export_s = math.Round(SysTime() - t0, 3)
local json = util.TableToJSON(dump)
local packed = util.Compress(json)
out.areas = #dump.areas
out.ladders = #dump.ladders
out.json_bytes = #json
out.lzma_bytes = #packed
out.bsp_bytes = dump.bsp
out.nav_file_bytes = file.Size("maps/" .. map .. ".nav", "GAME")
file.Write(fname, json)
file.Write(fname .. ".lzma.dat", packed)
out.file = "data/" .. fname

if MODE == "export" then
	return out
end

-- fidelity: reset, rebuild from the decoded file, compare
local t1 = SysTime()
local decoded = util.JSONToTable(util.Decompress(file.Read(fname .. ".lzma.dat", "DATA")))
out.decode_s = math.Round(SysTime() - t1, 3)
navmesh.Reset()
job:frames(2)
out.after_reset_count = navmesh.GetNavAreaCount()
local res = D.Rebuild(decoded, nil) -- no yield: measures the raw rebuild time in one frame
out.rebuild_s = math.Round(res.seconds, 3)
D.oldId = {}
for id, a in pairs(res.byId) do D.oldId[a:GetID()] = id end
out.rebuilt_areas, out.rebuilt_links, out.rebuilt_ladders, out.rebuild_failed = res.areas, res.links, res.ladders, res.failed
out.is_loaded_after = navmesh.IsLoaded()

-- structure
local cornerErr, sideMismatch, attrMismatch = 0, 0, 0
local origSides = {}

for _, r in ipairs(dump.areas) do
	local a = res.byId[r[1]]

	if a then
		local nw, se = a:GetCorner(0), a:GetCorner(2)
		cornerErr = math.max(cornerErr, math.abs(nw.x - r[2]), math.abs(nw.y - r[3]), math.abs(nw.z - r[4]), math.abs(se.x - r[5]), math.abs(se.y - r[6]), math.abs(se.z - r[7]), math.abs(a:GetCorner(1).z - r[8]), math.abs(a:GetCorner(3).z - r[9]))

		if a:GetAttributes() ~= r[10] then
			attrMismatch = attrMismatch + 1
		end

		if a:GetAdjacentCount() ~= #r[12] then
			sideMismatch = sideMismatch + 1
		end
	end
end

out.max_corner_error = math.Round(cornerErr, 2)
out.areas_with_link_count_mismatch = sideMismatch
out.attr_mismatch = attrMismatch

-- direction check: each rebuilt link must sit on the side the geometry says
local wrongSide = 0

for _, a in ipairs(navmesh.GetAllNavAreas()) do
	for dir = 0, 3 do
		for _, b in ipairs(a:GetAdjacentAreasAtSide(dir)) do
			local expected = a:ComputeDirection(b:GetCenter())

			if expected ~= dir then
				wrongSide = wrongSide + 1
			end
		end
	end
end

out.links_on_unexpected_side = wrongSide

if MODE == "fidelity" then
	newBot(pairsList[1][1])
	out.after = runPaths()
	out.stale_after = out.after.stale or 0
	bot:Remove()
	local same, diff, lostOk, gainedOk, maxRel = 0, 0, 0, 0, 0

	for i = 1, #pairsList do
		local x, y = out.before[i], out.after[i]

		if x and y then
			if math.abs(x - y) <= 1 then
				same = same + 1
			else
				diff = diff + 1
				if A.keep_segments and #(out.examples or {}) < 6 then
					out.examples = out.examples or {}
					out.examples[#out.examples + 1] = {i = i, before = x, after = y, segs_before = table.concat(out.before.segs[i], ","), segs_after = table.concat(out.after.segs[i], ",")}
				end
				maxRel = math.max(maxRel, math.abs(x - y) / math.max(x, 1))
			end
		elseif x and not y then
			lostOk = lostOk + 1
		elseif y and not x then
			gainedOk = gainedOk + 1
		end
	end

	out.paths = {pairs = #pairsList, same_length = same, different_length = diff, failed_only_after = lostOk, failed_only_before = gainedOk, max_rel_diff = math.Round(maxRel, 3)}
	out.before, out.after = nil, nil
end

return out
