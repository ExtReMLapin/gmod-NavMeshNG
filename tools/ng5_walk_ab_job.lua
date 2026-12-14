-- NG5 WALK A/B (items 1, 2, 3): builds the Lua mesh of gm_construct IN MEMORY with the generator options args.gen (the shipped mesh gives the seeds and is put back at the end), then walks
-- real soldiers (NavMeshNG.Nav.MoveTo, like navgen_gate_job.lua / walk_job.lua) over a list of start/goal pairs, each pair args.runs times (6), and counts per pair: ok, stalls (2 s with less
-- than 16 u of progress), timeouts and the positions of the stalls. Run ONE variant per client and compare the results of two clients (the pool): the machine load moves the stalls too.
--   args = {name = "lip", gen = {lipVar = 8, merge = false, jumps = false, drops = false}, runs = 6, pairs = {"w1", "w17", "ramp"} or explicit {{sx, sy, sz, gx, gy, gz, yaw}, ...}, only = "ramp"}
-- Pair names: "w<N>" = walk N of the 30 of (seed 4242, the pairs walk_job.lua draws on the SHIPPED mesh), "ramp" = from the foot of the ramp 465 to the plateau 450 across the lip at -3458,-1020.
-- CAUTION: "w<N>" depends on the ORDER of navmesh.GetAllNavAreas(), which changes after the job puts the shipped mesh back: run map_load before each job (a second job on the same map load draws
-- other pairs: measured, walks of 9 s instead of 21 s that never touch the lip), or pass the coordinates (every result lists them as `pair`).
-- Result: totals per pair and overall, and data/navmeshng_navmesh_research/gm_construct_ng5ab_<name>.json.
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local RUNS = A.runs or 6
local GEN = A.gen or {}
local UP = Vector(0, 0, 1)
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()

include("navmeshng/sv_jobutil.lua")
local errWatch
local actionErrors = 0
errWatch = NavMeshNG.JobUtil.WatchErrors(function(msg)
	actionErrors = actionErrors + 1
end)

local out = {name = A.name or "run", gen = GEN, pairs = {}}

local ok, err = pcall(function()
	assert(A.anyMap or game.GetMap() == "gm_construct", "needs gm_construct (args.anyMap = true: the pairs w<N> of another map, drawn the same way on its shipped mesh)")
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)
	-- BLOCKED-1: the pairs are drawn from the areas that are not blocked: the engine's marks must be there (a raw Reset + Load loses them), else the pairs are other ones
	NavMeshNG.JobUtil.EnsureMarks(job)

	-- 1. the pairs, drawn on the shipped mesh exactly like walk_job.lua / bisect_walk_job.lua (seed 4242, main component, 300..2500 u apart)
	local wanted = A.pairs or {"w1", "w17", "ramp"}
	local pool = {}
	do
		local main = {}
		local spawn = ents.FindByClass("info_player_start")[1]
		local seed0 = navmesh.GetNearestNavArea(IsValid(spawn) and spawn:GetPos() or Vector(0, 0, 0), false, 2000, false, false)
		local seen, queue, head = {[seed0:GetID()] = true}, {seed0}, 1
		while head <= #queue do
			local a = queue[head]
			head = head + 1
			if not a:IsUnderwater() and not a:IsBlocked() then main[#main + 1] = a end
			for _, b in ipairs(a:GetAdjacentAreas()) do
				if not seen[b:GetID()] and b:IsConnected(a) then
					seen[b:GetID()] = true
					queue[#queue + 1] = b
				end
			end
		end
		math.randomseed(4242)
		for w = 1, 30 do
			local sa, ga, sp, gp
			for _ = 1, 200 do
				sa, ga = main[math.random(#main)], main[math.random(#main)]
				sp, gp = sa:GetCenter(), ga:GetCenter()
				local d = sp:Distance(gp)
				if d > 300 and d < 2500 then break end
			end
			pool["w" .. w] = {sp.x, sp.y, sp.z, gp.x, gp.y, gp.z, math.random(0, 359)}
		end
		pool.ramp = {-3256, -945, 134, -2890, -1470, 240, 0}
	end

	-- 2. the mesh
	local seeds = {}
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		local c = a:GetCenter()
		seeds[i] = {c.x, c.y, c.z}
	end
	local tick = function() job:step() end
	local opt = {tick = tick, decomp = GEN.decomp} -- ng6: gen.decomp, gen.lift, gen.riserMax (all three "greedy", 0, 0 = the generator before ng6)
	local W = NG.TraceWorld({entities = GEN.entities}) -- O3 E14: gen.entities = 1 (doors that open are not walls), 2 (and glass is)
	local G = NG.Sample(W, seeds, opt)
	local R = NG.Rectangles(G, opt)
	if GEN.merge then R = NG.Merge(G, R, {planeTol = GEN.mergeTol, planeTolAbove = GEN.mergeTol}) end
	job:step()
	local L = NG.Links(G, R, {lipVar = GEN.lipVar, minPortal = GEN.minPortal, riserMax = GEN.riserMax})
	if GEN.drops then NG.DropLinks(W, G, R, L, {}) end
	if GEN.jumps then out.jumpLinks = NG.JumpLinks(W, G, R, L, {}) end
	local keep = NG.Keep(G, R, L, {seeds = seeds})
	local _, stats = NG.ToNavMesh(G, R, L, {replace = true, keep = keep, world = W, lift = GEN.lift, attributes = GEN.attributes}) -- O3 E8: gen.attributes = true
	out.attr = stats.attr
	out.areas, out.failed, out.rects = navmesh.GetNavAreaCount(), stats.failed, R.count
	G, R, L, W = nil, nil, nil, nil
	collectgarbage()
	job:frames(5)

	-- 3. the walks
	local T = {ok = 0, timeout = 0, nopath = 0, walks = 0, stalls = 0, walksWithStall = 0}
	for _, name in ipairs(wanted) do
		local pr = type(name) == "table" and name or pool[name]
		local rec = {name = type(name) == "table" and "custom" or name, runs = {}}
		local P = {ok = 0, timeout = 0, nopath = 0, stalls = 0, walksWithStall = 0}
		out.pairs[#out.pairs + 1] = rec
		rec.totals = P
		local sa = navmesh.GetNearestNavArea(Vector(pr[1], pr[2], pr[3]), false, 300, false, false)
		local ga = navmesh.GetNearestNavArea(Vector(pr[4], pr[5], pr[6]), false, 300, false, false)
		rec.pair = {math.Round(pr[1]), math.Round(pr[2]), math.Round(pr[3]), math.Round(pr[4]), math.Round(pr[5]), math.Round(pr[6]), pr[7]} -- the pair as drawn on the shipped mesh: pass it back as args.pairs to repeat it
		for run = 1, RUNS do
			local r = {run = run}
			rec.runs[run] = r
			T.walks = T.walks + 1
			if not (sa and ga) then
				r.result = "nopath"
				P.nopath, T.nopath = P.nopath + 1, T.nopath + 1
			else
				local sp, gp = sa:GetCenter(), ga:GetCenter()
				local bot = NavMeshNG.API.Spawn(sp + UP * 2, Angle(0, pr[7] or 0, 0), {brain = false})
				job:frames(10)
				local result, done = nil, false
				NavMeshNG.API.Do(bot, function(b)
					result = NavMeshNG.Nav.MoveTo(b, gp, {kind = "run", speed = 220, tolerance = 60, maxTime = 35})
					done = true
				end)
				local t0, samples, lastStallT = CurTime(), {}, -10
				local nStalls = 0
				while not done and CurTime() - t0 < 40 do
					job:sleep(0.25)
					if not IsValid(bot) then break end
					local now = CurTime()
					samples[#samples + 1] = {now, bot:GetPos()}
					for k = #samples - 1, 1, -1 do
						if now - samples[k][1] >= 2 then
							if samples[k][2]:Distance(bot:GetPos()) < 16 and now - lastStallT > 3 then
								lastStallT = now
								nStalls = nStalls + 1
								r.stalls = r.stalls or {}
								r.stalls[#r.stalls + 1] = string.format("%d,%d,%d", bot:GetPos().x, bot:GetPos().y, bot:GetPos().z)
							end
							break
						end
					end
				end
				r.result, r.seconds, r.nStalls = result or "none", math.Round(CurTime() - t0, 1), nStalls
				if r.result == "ok" then P.ok, T.ok = P.ok + 1, T.ok + 1 else P.timeout, T.timeout = P.timeout + 1, T.timeout + 1 end
				P.stalls, T.stalls = P.stalls + nStalls, T.stalls + nStalls
				if nStalls > 0 then P.walksWithStall, T.walksWithStall = P.walksWithStall + 1, T.walksWithStall + 1 end
				if IsValid(bot) then bot:Remove() end
				job:frames(3)
			end
			job:progress(T.walks, #wanted * RUNS, string.format("%s ok %d stalls %d", rec.name, T.ok, T.stalls))
		end
	end
	out.totals = T
end)

if errWatch then errWatch.Stop() end
if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
pcall(NavMeshNG.JobUtil.RestoreMesh) -- BLOCKED-1: the engine's blocked marks come back with the mesh
out.areasRestored, out.actionErrors = navmesh.GetNavAreaCount(), actionErrors
file.CreateDir("navmeshng_navmesh_research")
file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_ng5ab_" .. out.name .. ".json", util.TableToJSON(out, true))
if not ok then error(tostring(err), 0) end
return out
