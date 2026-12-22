-- The two passes that follow a generation, asked about the obstacles of a REAL map (area OBSTACLES of the test pass of 2026-12-22), gmod-mcp lua_job, realm server. Nothing is saved: the mesh is built
-- in memory. What tests/jobs/navobstacle_job.lua does not look at:
--   repair   the runtime repair (sv_navrepair.lua) runs on a mesh of OURS at the next start of the map (NP.MeshSource answers "engine" once the .nav is saved): every link it adds is swept here by a
--            body, across the seam it joined, with what the map really holds there; `through` = the links it gave back through a solid entity of the map (bug: its walk asks B.ObstacleKind, not B.PropFixed)
--   sliver   (args.entities = 1: panes are no walls) the areas the sliver pass cuts that lie in a pane of glass: the generation went through it, the pass (which always counts panes) takes them away
-- args: {cell = 13 | 26, entities = 2 | 1, list = n (12)}

local opt = job.args or {}
local NP, B, NR, NSL = NavMeshNG.NavPrep, NavMeshNG.Bridge, NavMeshNG.NavRepair, NavMeshNG.NavSliver
local MAX = opt.list or 12
local out = {map = game.GetMap(), cell = opt.cell or 13, entities = opt.entities or 2}
local step = function() job:step() end

NSL.Reset()
NR.Reset()

-- as a server owner sets it (the sliver pass has no option for it); given back at the end
local cvar = GetConVar("navmeshng_navgen_entities")
local wasMode = cvar:GetString()
cvar:SetString(tostring(out.entities))

local res, why, ended
local ok, busy = NP.Start({replace = true, cell = out.cell, entities = out.entities, cacheRead = false, cacheWrite = false}, function(r, w) res, why, ended = r, w, true end)

if ok then job:wait(function() return ended end, 1500) end

if not res then
	cvar:SetString(wasMode)

	return {error = why or busy or "no answer"}
end

out.areas, out.seconds = res.areas, math.Round(res.seconds, 1)

-- a solid entity of the map that stops a body, judged here (not by the rule): no door that opens, nothing that moves, nothing carried
local DOOR = {func_door = true, func_door_rotating = true, prop_door_rotating = true}

local function solid(e)
	if e:IsWorld() then return true end
	if e:IsPlayer() or e:IsNPC() or DOOR[e:GetClass()] or IsValid(e:GetParent()) or not e:CreatedByMap() then return false end

	local phys = e:GetPhysicsObject()

	return not (string.StartWith(e:GetClass(), "prop_physics") and IsValid(phys) and phys:IsMotionEnabled())
end

local tr = {}
local hull = {mask = MASK_NPCSOLID, output = tr, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, 72), filter = solid}

-- the body from inside a to inside b through the point p of their seam
local function blocker(a, b, p)
	local from, to = a:GetCenter() - p, b:GetCenter() - p
	from.z, to.z = 0, 0

	if from:Length() > 20 then from = from:GetNormalized() * 20 end
	if to:Length() > 20 then to = to:GetNormalized() * 20 end

	from, to = p + from, p + to
	from.z, to.z = a:GetZ(from) + 1, b:GetZ(to) + 1
	hull.start, hull.endpos = from, to
	util.TraceHull(hull)

	if not (tr.Hit or tr.StartSolid) then return nil end

	return IsValid(tr.Entity) and tr.Entity or "world"
end

local function str(v) return string.format("%d %d %d", v.x, v.y, v.z) end

-- 1. the sliver pass, first as in the generation's own frames
local wasS, wasR = NSL.State.Source, NR.State.Source
NSL.State.Source, NR.State.Source = function() return "generator" end, function() return "engine" end

local good, err = pcall(function()
	local ns = NSL.Run({yield = step})
	out.sliver = {removed = ns.removed, isolate = ns.isolate, skipped = ns.skipped, inPane = 0, list = {}}

	local seen = {}

	for _, l in ipairs(NSL.Links()) do
		if l.kind == "sliver" then seen[l.from], seen[l.to] = (seen[l.from] or 0) + 1, (seen[l.to] or 0) + 1 end
	end

	for id in pairs(seen) do
		local a = navmesh.GetNavAreaByID(id)

		if a and #a:GetAdjacentAreas() == 0 then
			hull.start = a:GetCenter() + Vector(0, 0, 1)
			hull.endpos = hull.start
			util.TraceHull(hull)

			local e = tr.Entity

			if IsValid(e) and B.ObstacleKind(e) == "glass" then
				out.sliver.inPane = out.sliver.inPane + 1

				if #out.sliver.list < MAX then out.sliver.list[#out.sliver.list + 1] = e:GetClass() .. " #" .. e:MapCreationID() .. " at " .. str(a:GetCenter()) end
			end
		end
	end

	-- 2. the repair, as at the next start of the map
	local nr = NR.Run({yield = step})
	out.repair = {added = nr.added, skipped = nr.skipped, refused = nr.refused, world = 0, through = 0, by = {}, list = {}}

	for _, l in ipairs(NR.Links()) do
		local a, b = navmesh.GetNavAreaByID(l.from), navmesh.GetNavAreaByID(l.to)
		local e = a and b and blocker(a, b, Vector(l.x, l.y, l.z))

		if e == "world" then
			out.repair.world = out.repair.world + 1
		elseif e then
			out.repair.through = out.repair.through + 1
			out.repair.by[e:GetClass()] = (out.repair.by[e:GetClass()] or 0) + 1

			if #out.repair.list < MAX then out.repair.list[#out.repair.list + 1] = string.format("%s #%d %s: %s -> %s", e:GetClass(), e:MapCreationID(), e:GetModel() or "", str(a:GetCenter()), str(b:GetCenter())) end
		end
	end
end)

NSL.State.Source, NR.State.Source = wasS, wasR
cvar:SetString(wasMode)

if not good then out.error = tostring(err) end

return out
