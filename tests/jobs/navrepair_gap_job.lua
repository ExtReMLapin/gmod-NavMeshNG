-- NM-18 (agent fmeshfix, 2026-11-27): where do two ways of counting "touching areas at a step height with no link" differ? The lead's scan on gm_lakeview: AABBs within 3 u, centre heights 4..24 u
-- apart, linked in neither direction: 159 pairs. The lint of NM-16 (the repair's own reader): footprints within 2 u with an edge of 1 u or more, the height change AT THE SEAM within a step: 30 pairs.
-- This MEASURING job takes the lead's list and says, for each pair, WHY the lint does not count it (or what it says about it): `gap` (2 to 3 u apart), `corner` (the footprints meet in a corner:
-- no shared edge), `seam` (the height at the middle of the shared edge differs more than 18 u / the centres differ because an area is sloped), `lint:<reason>` (a pair the lint counts and the repair
-- refused or linked), `linked` (linked after all: the repair did it). Writes data/navmeshng_navrepair/gap_<map>_<stamp>.json. args: lo (4), hi (24), gap (3), repaired (false: measure the engine's mesh as
-- the .nav holds it; true: after the runtime repair).
-- NAVSPLIT2: this job tests the navmesh tools of the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil
if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

local args = job.args or {}
local U, NR, NL = NavMeshNG.JobUtil, NavMeshNG.NavRepair, NavMeshNG.NavLint
local watch, errors = nil, 0
watch = U.WatchErrors(function() errors = errors + 1 end)
local lo, hi, GAP = tonumber(args.lo) or 4, tonumber(args.hi) or 24, tonumber(args.gap) or 3
local out = {map = game.GetMap(), args = args, cats = {}, examples = {}}

local function yield() job:step() end

local ok, err = pcall(function()
	job:wait(function() return not NR.Running() end, 60)
	NR.Reset()
	U.RestoreMesh()
	job:frames(5)

	local list = navmesh.GetAllNavAreas()
	local areas = NR.Read(list, {yield = yield})

	if args.repaired then NR.Run({yield = yield}) areas = NR.Read(navmesh.GetAllNavAreas(), {yield = yield}) end

	local plan = NR.Plan(areas, {walk = NR.State.Walk(), yield = yield})
	local lintFull = NL.Lint(areas, {walk = NR.State.Walk(), yield = yield})
	local byPair = {}

	for _, u in ipairs(lintFull.unlinked) do byPair[u.a * 1048576 + u.b] = u end

	local P = NL.Pairs(areas, {})
	local isPair = {}

	for _, p in ipairs(P) do isPair[p.a * 1048576 + p.b] = p end

	local refusedBy = {}
	local planned = {}

	for _, l in ipairs(plan.links) do planned[math.min(l.a, l.b) * 1048576 + math.max(l.a, l.b)] = true end

	local n = #areas
	local total = 0

	local function cat(name, ex)
		out.cats[name] = (out.cats[name] or 0) + 1

		if ex and (out.examples[name] == nil or #out.examples[name] < 6) then
			out.examples[name] = out.examples[name] or {}
			table.insert(out.examples[name], ex)
		end
	end

	for i = 1, n do
		if i % 40 == 0 then job:step() end

		local A = areas[i]

		for j = i + 1, n do
			local B = areas[j]
			local ox = math.min(A.x1, B.x1) - math.max(A.x0, B.x0)
			local oy = math.min(A.y1, B.y1) - math.max(A.y0, B.y0)
			-- AABBs within GAP u: overlapping or apart by at most GAP on each axis
			if ox >= -GAP and oy >= -GAP then
				local cza = NL.ZAt(A, (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2)
				local czb = NL.ZAt(B, (B.x0 + B.x1) / 2, (B.y0 + B.y1) / 2)
				local dz = math.abs(czb - cza)

				if dz >= lo and dz <= hi and not (A.to[j] or B.to[i]) then
					total = total + 1
					local ex = string.format("%d(%d,%d,%d) <-> %d(%d,%d,%d) dz %.0f ox %.1f oy %.1f", A.id, (A.x0 + A.x1) / 2, (A.y0 + A.y1) / 2, cza, B.id, (B.x0 + B.x1) / 2, (B.y0 + B.y1) / 2, czb, dz, ox, oy)
					local key = i * 1048576 + j

					if ox > 2 and oy > 2 then
						cat("overlap", ex) -- the footprints overlap: a floor over a floor, not a neighbour
					elseif not isPair[key] then
						if ox < 1 and oy < 1 or (ox <= 2 and oy < 1) or (oy <= 2 and ox < 1) then cat("corner", ex)
						elseif math.max(-ox, -oy) > 2 then cat("gap", ex)
						else cat("seam", ex) end
					else
						local u = byPair[key]

						if u then
							local reason = u.why or (planned[key] and "repaired" or "refused")
							cat("lint:" .. reason, ex .. " class " .. u.class .. " seam dz " .. string.format("%.1f", u.dz))
						else
							cat("lint:linked-or-oneway", ex)
						end
					end
				end
			end
		end
	end

	out.total = total
	out.areas = n
end)

pcall(U.RestoreMesh)
NR.Reset()
watch.Stop()
file.CreateDir("navmeshng_navrepair")
file.Write("navmeshng_navrepair/gap_" .. out.map .. "_" .. os.date("%Y%m%d-%H%M%S") .. ".json", util.TableToJSON(out))

if not ok then error(tostring(err), 0) end

out.errors = errors

return out
