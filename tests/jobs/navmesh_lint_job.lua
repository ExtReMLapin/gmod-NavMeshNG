-- NM-16 NAVMESH LINT (agent fmesh, 2026-11-27): how good is a navigation mesh? A MEASURING job (it asserts nothing about the numbers; it fails only on a Lua error).
-- NavMeshNG.NavLint (lua/navmeshng/navgen/sv_navlint.lua) on one mesh of this map: the size of the areas (count, areas per 1000 m^2, the share with a side <= 30 u), the areas whose footprint
-- overlaps another's at the same height, and every pair of TOUCHING areas a soldier can walk between (a step up to 18 u both ways, down to 30 u one way) that has no link in a
-- walkable direction, judged by the generator's own body sweep (NG.TraceWorld with navmeshng_navgen_entities: a wall, a locked door, a breakable explains it; a free sweep is a DEFECT).
-- Run on a fresh map load. lua_job path=<this file> args={...}. Nothing is written to maps/; the loaded mesh is never changed (plan mode builds our mesh as a PLAN only).
-- args: mode   "mesh" (default: the loaded mesh, the engine's .nav or one already generated) or "plan" (our generator run as NP.PlanMesh over the real world, with the options
--              the product reads from the convars, NP.PlanOptions; nothing is created)
--       seed   plan mode: "spawns" (default: NP.CollectSpec, as the automatic fallback) or "mesh" (the centres of the loaded areas, as `generate replace`)
--       cell   plan mode: 26 (default) or 13 (`generate replace` defaults to 13 and seed=mesh)
--       cvars  {name = value}: generator convars for the run, restored at the end; opts: a table merged into the plan options (a knob a fix adds)
--       tag    name of the output file; rects (default true: every area's footprint in the file, for tools/lint_report.py); maxList (2000 unlinked pairs listed)
-- Output: data/navmeshng_navlint/<map>_<tag>_<stamp>.json and the summary (size, byClass {pairs, unlinked, defect, explained, why}, overlaps, defects, explained, examples).

-- NAVSPLIT2: this job tests the generator, which is in the addon navmeshng (nav/): without it the job is skipped with the message of the missing addon, no Lua error
local navSkip = nil

if navSkip then return navSkip end

include("navmeshng/sv_jobutil.lua")

if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end

NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")

local args = job.args or {}
local NG, NP, U = NavMeshNG.NavGen, NavMeshNG.NavPrep, NavMeshNG.JobUtil
local X = CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()
local errors = 0
local watch = U.WatchErrors(function() errors = errors + 1 end)
local out = {map = game.GetMap(), stamp = os.date("%Y%m%d-%H%M%S"), args = args}
local saved = {}
local STEP = 18

local function setCvar(name, value)
	local c = GetConVar(name)

	if c then
		saved[name] = saved[name] or c:GetString()
		c:SetString(tostring(value))
	end
end

local function restoreCvars()
	for name, v in pairs(saved) do GetConVar(name):SetString(v) end
end

local function yield() job:step() end

-- the loaded mesh as lint areas
local function readMesh()
	local list = navmesh.GetAllNavAreas()
	local areas, index = {}, {}

	for i, a in ipairs(list) do
		local nw, ne, se, sw = a:GetCorner(0), a:GetCorner(1), a:GetCorner(2), a:GetCorner(3)

		areas[i] = {id = a:GetID(), x0 = nw.x, y0 = nw.y, x1 = se.x, y1 = se.y, zNW = nw.z, zNE = ne.z, zSE = se.z, zSW = sw.z, attr = a:GetAttributes(), to = {}}
		index[a:GetID()] = i

		if i % 200 == 0 then job:step() end
	end

	for i, a in ipairs(list) do
		for _, b in ipairs(a:GetAdjacentAreas()) do
			local j = index[b:GetID()]

			if j then areas[i].to[j] = true end
		end

		if i % 200 == 0 then job:step() end
	end

	return areas
end

-- the body's walk a -> b on the real world: the generator's own sweep (entities as navmeshng_navgen_entities) and, when it fails, the world alone (an entity is the reason)
local function makeWalk()
	local ent = NavMeshNG.Cvar("navmeshng_navgen_entities")
	local W = NG.TraceWorld({entities = ent})
	local Ww = NG.TraceWorld({})
	local probe = {mins = Vector(-13, -13, STEP), maxs = Vector(13, 13, 72), mask = MASK_NPCSOLID}

	local function sweep(Wx, ax, ay, az, bx, by, bz)
		if math.abs(bz - az) <= STEP then return Wx.sweep(ax, ay, az, bx, by, bz) end

		-- a drop: across at the high floor, then straight down (the straight line would clip the ledge)
		return Wx.sweep(ax, ay, az, bx, by, az) and Wx.sweep(bx, by, az, bx, by, bz)
	end

	return function(ax, ay, az, bx, by, bz)
		if sweep(W, ax, ay, az, bx, by, bz) then return nil end

		if sweep(Ww, ax, ay, az, bx, by, bz) then
			probe.start, probe.endpos = Vector(ax, ay, az + 1), Vector(bx, by, math.max(az, bz) + 1)
			local t = util.TraceHull(probe)

			return "entity:" .. ((IsValid(t.Entity) and t.Entity:GetClass()) or "?")
		end

		return "wall"
	end, W
end

local result
local ok, err = pcall(function()
	for name, v in pairs(args.cvars or {}) do setCvar(name, v) end

	local mode = args.mode or "mesh"
	local walk, W = makeWalk()
	local areas, whyGen
	local t0 = SysTime()
	local mem0 = collectgarbage("count")

	if mode == "plan" then
		local spec

		if args.seed == "mesh" then
			local seeds, surface = NP.MeshSeeds()
			spec = {seeds = seeds, surface = surface}
		else
			spec = NP.CollectSpec({})
		end

		local links = NavMeshNG.Cvar("navmeshng_fallback_generate_links") == 1
		local po = NP.PlanOptions({cell = tonumber(args.cell) or NP.COARSE_CELL, tick = function() job:step() end}, {links = links})

		for k, v in pairs(args.opts or {}) do po[k] = v end

		job:progress(0, 3, "plan of our generator (" .. tostring(po.cell) .. " u, seed " .. tostring(args.seed or "spawns") .. ")")
		local plan, why = NP.PlanMesh(W, spec, po)

		if not plan then error("the plan failed: " .. tostring(why), 0) end

		local rectOf
		areas, rectOf = X.FromPlan(plan.G, plan.R, plan.L, plan.keep)
		whyGen = function(a, b) return X.WhyUnlinked(plan.G, plan.R, plan.L, rectOf[a], rectOf[b]) end
		out.plan = plan.stats
		out.plan.seconds = SysTime() - t0
		out.plan.peakKB = collectgarbage("count") - mem0
		out.plan.merged = plan.stats.merged
		out.plan.touchLinks = plan.stats.touchLinks
	else
		areas = readMesh()
	end

	job:progress(1, 3, #areas .. " areas: touching pairs")
	local lint = X.Lint(areas, {walk = walk, whyGen = whyGen, yield = yield})
	job:progress(2, 3, "linted")

	local maxList = tonumber(args.maxList) or 2000
	local list = {}

	for k = 1, math.min(#lint.unlinked, maxList) do list[k] = lint.unlinked[k] end

	-- the gen reason of the defects, counted
	local gen = {}

	for _, u in ipairs(lint.unlinked) do
		if u.gen then
			local key = u.class .. "/" .. (u.why or "defect") .. "/" .. u.gen
			gen[key] = (gen[key] or 0) + 1
		end
	end

	out.mode, out.size, out.byClass, out.pairs, out.linked = mode, lint.size, lint.byClass, lint.pairs, lint.linked
	out.defects, out.explained, out.overlaps, out.genWhy = lint.defects, lint.explained, lint.overlaps, gen
	out.unlinked = list
	out.overlapList = {}

	for k = 1, math.min(#lint.overlapList, 500) do
		local o = lint.overlapList[k]
		out.overlapList[k] = {ida = areas[o.a].id, idb = areas[o.b].id, x = o.x, y = o.y, z = o.z, dz = o.dz, ox = o.ox, oy = o.oy}
	end

	if args.rects ~= false then
		local rects = {}

		for i, A in ipairs(areas) do
			rects[i] = {math.Round(A.x0, 1), math.Round(A.y0, 1), math.Round(A.x1, 1), math.Round(A.y1, 1), math.Round((A.zNW + A.zSE) / 2, 1), A.id}
			if i % 500 == 0 then job:step() end
		end

		out.rects = rects
	end

	out.seconds = SysTime() - t0
	file.CreateDir("navmeshng_navlint")
	local path = "navmeshng_navlint/" .. string.gsub(out.map, "[^%w_%-]", "_") .. "_" .. (args.tag or mode) .. "_" .. out.stamp .. ".json"
	file.Write(path, util.TableToJSON(out))
	out.file = "data/" .. path

	local ex = {}

	for _, u in ipairs(lint.unlinked) do
		if u.why == nil and #ex < 12 then
			ex[#ex + 1] = string.format("%s %d-%d at %.0f %.0f %.0f dz %.1f width %.1f gap %.1f %s", u.class, u.ida, u.idb, u.x, u.y, u.z, u.dz, u.width, u.gap, u.gen or "")
		end
	end

	result = {file = out.file, size = lint.size, byClass = lint.byClass, pairs = lint.pairs, linked = lint.linked, defects = lint.defects, explained = lint.explained,
		overlaps = lint.overlaps, genWhy = gen, examples = ex, plan = out.plan, seconds = out.seconds}
end)

restoreCvars()
watch.Stop()

if not ok then error(tostring(err), 0) end

result.errors = errors

return result
