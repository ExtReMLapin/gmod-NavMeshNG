-- O3 / E7: does the soldier FOLLOW the jump, drop and climb links of the generator's mesh? Builds the Lua mesh IN MEMORY
-- (seeds = the centres of the shipped mesh, NG.DropLinks + NG.JumpLinks on), then for up to args.max links of each kind ("climb" = a one-way link up more than a step, "gap" = a
-- jump across at the same level, "drop" = a fall of 40 to 200 u) whose engine path from the first area to the second USES the link (two consecutive segments in these areas),
-- spawns a NON-thinking soldier 20 u inside the first area, walks it there with NavMeshNG.Nav.MoveTo (run, tolerance 40, 12 s) and counts: ok (arrived, its feet within 24 u of the
-- second area's height), stuck/timeout, and the segment type the engine gave the crossing (0 ON_GROUND, 1 DROP_DOWN, 2 CLIMB_UP, 3 JUMP_OVER_GAP). The shipped mesh comes back at
-- the end (NavMeshNG.JobUtil.RestoreMesh). args = {max = 12, kinds = {"climb", "gap", "drop"}, cvars = {...}, decomp}. Result: per kind {tried, ok, fail, types}, the list, and
-- data/navmeshng_navmesh_research/<map>_linkwalk_<name>.json.
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
local NG = NavMeshNG.NavGen
local MAX = A.max or 12
local KINDS = A.kinds or {"climb", "gap", "drop"}
local UP = Vector(0, 0, 1)
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local cvars = NavMeshNG.JobUtil.Cvars()
include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0
errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

local out = {name = A.name or "run", map = game.GetMap(), kinds = {}, list = {}}
local NF = NavMeshNG.NavFallback
local savedJump, savedJumpN = NF.jumpEdge, NF.jumpLinks

local ok, err = pcall(function()
	for name, value in pairs(A.cvars or {}) do cvars.Set(name, value) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)
	NavMeshNG.JobUtil.EnsureMarks(job)

	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
	local opt = {tick = function() job:step() end, decomp = A.decomp}
	local W = NG.TraceWorld({})
	local G = NG.Sample(W, seeds, opt)
	local R = NG.Rectangles(G, opt)
	local L = NG.Links(G, R, {})
	out.drops = NG.DropLinks(W, G, R, L, {})
	out.jumps = NG.JumpLinks(W, G, R, L, {})
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	-- args.register = true: the jump links go to NF.jumpEdge (the soldier jumps at their take-off: NF.JumpAhead), as NP.Generate does with navmeshng_fallback_generate_links 1
	local areas, bst = NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W, jumpEdges = A.register})
	out.jumpEdges = bst.jumpEdges
	job:frames(5)

	-- the candidate links, by kind
	local cands = {climb = {}, gap = {}, drop = {}}
	local function z(a) return areas[a] and areas[a]:GetCenter().z end
	for _, T in ipairs({{L.jump, "jump"}, {L.drop, "drop"}}) do
		for a, row in pairs(T[1] or {}) do
			for b in pairs(row) do
				if areas[a] and areas[b] and IsValid(areas[a]) and IsValid(areas[b]) then
					local dz = z(b) - z(a)
					local kind = T[2] == "drop" and "drop" or (dz > NG.DEFAULTS.step and "climb" or "gap")
					cands[kind][#cands[kind] + 1] = {a, b, dz}
				end
			end
		end
	end
	math.randomseed(A.seed or 4242)

	for _, kind in ipairs(KINDS) do
		local list = cands[kind]
		local K = {available = #list, tried = 0, ok = 0, fail = 0, types = {}}
		out.kinds[kind] = K
		-- shuffle, then try until MAX links whose engine path uses the link
		for i = #list, 2, -1 do local j = math.random(i) list[i], list[j] = list[j], list[i] end
		for _, c in ipairs(list) do
			if K.tried >= MAX then break end
			local A1, B1 = areas[c[1]], areas[c[2]]
			local start = A1:GetCenter()
			local bot = NavMeshNG.API.Spawn(start + UP * 2, Angle(0, 0, 0), {brain = false})
			job:frames(5)
			local path = Path("Follow")
			path:SetGoalTolerance(20)
			path:Compute(bot, B1:GetCenter())
			local segs = path:IsValid() and path:GetAllSegments() or {}
			local typ
			for k = 2, #segs do
				if segs[k - 1].area == A1 and segs[k].area == B1 then typ = segs[k].type end
			end
			if typ == nil then
				bot:Remove()
			else
				K.tried = K.tried + 1
				K.types[tostring(typ)] = (K.types[tostring(typ)] or 0) + 1
				local result, done = nil, false
				local goal = B1:GetCenter()
				NavMeshNG.API.Do(bot, function(b)
					result = NavMeshNG.Nav.MoveTo(b, goal, {kind = "run", speed = 220, tolerance = 40, maxTime = 12})
					done = true
				end)
				local t0 = CurTime()
				while not done and CurTime() - t0 < 15 do job:sleep(0.25) end
				local pos = IsValid(bot) and bot:GetPos() or Vector()
				local arrived = result == "ok" and math.abs(pos.z - goal.z) < 24
				if arrived then K.ok = K.ok + 1 else K.fail = K.fail + 1 end
				out.list[#out.list + 1] = {kind = kind, type = typ, dz = math.Round(c[3]), result = tostring(result), arrived = arrived,
					from = string.format("%d,%d,%d", start.x, start.y, start.z), to = string.format("%d,%d,%d", goal.x, goal.y, goal.z),
					at = string.format("%d,%d,%d", pos.x, pos.y, pos.z), jumps = IsValid(bot) and bot.NavMeshNGJumpLinks or nil}
				if IsValid(bot) then bot:Remove() end
				job:frames(3)
			end
			job:progress(K.tried, MAX, kind .. " ok " .. K.ok)
		end
	end
end)

if errWatch then errWatch.Stop() end
NF.jumpEdge, NF.jumpLinks = savedJump, savedJumpN -- the ids of the generated areas mean other areas once the shipped mesh is back
if cvars then cvars.Restore() end
if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.actionErrors = actionErrors
file.CreateDir("navmeshng_navmesh_research")
file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_linkwalk_" .. out.name .. ".json", util.TableToJSON(out, true))
if not ok then error(tostring(err), 0) end
return out
