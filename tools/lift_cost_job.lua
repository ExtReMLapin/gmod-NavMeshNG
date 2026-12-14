-- lift_cost_job.lua (NAVSPEED1, MEASURE ONLY: the generator's output is NOT changed; the real NG.LiftCorners runs and its result is what the mesh gets).
-- The "areas" phase (NG.ToNavMesh) is 33 to 45 % of the traces of a product generation: NG.LiftCorners alone reads the floor at ~170 points
-- area (every half cell along the four edges, every two cells inside). Question: how much of that is needed? For every area the job records the floor heights the real call read,
-- and from the SAME numbers (no extra trace) works out what the lift would have been with fewer points:
--   all        the real call (the reference)
--   edges      the edge points only (no interior point)
--   edges13    the edge points at 13 u instead of 6.5 u (every second one, the ends kept), no interior
--   edges26    the edge points at 26 u (every fourth one, the ends kept), no interior
--   interior   the interior points only
-- and reports, for each variant: the trace count it would need, the number of areas where its lift differs from the real one by more than 0.05 u and by more than 1 u (the
-- limit `lift` is 2 u: a difference under 1 u moves a corner by less than the plane tolerance), the largest difference. Also how many areas were lifted at all (worst > lift).
-- Run it on a freshly loaded map: it builds the mesh like the product path (NP.Generate replace, areas phase included) and gives the shipped mesh back.
-- Research read: 3.9 (ng6 LIFT); sv_navgen.lua NG.LiftCorners
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
local cvars = NavMeshNG.JobUtil.Cvars()
local D = NG.DEFAULTS
local origLift = NG.LiftCorners
local VAR = {"edges", "edges13", "edges26", "interior"}
local acc = {areas = 0, lifted = 0, pointsAll = 0}

for _, v in ipairs(VAR) do acc[v] = {points = 0, diff005 = 0, diff1 = 0, maxDiff = 0} end

NG.LiftCorners = function(W, x0, y0, x1, y1, zNW, zNE, zSE, zSW, opt)
	local lift = opt and opt.lift

	if lift == nil then lift = D.lift end

	local rec, n = {}, 0
	local proxy = setmetatable({floor = function(x, y, z)
		local f = W.floor(x, y, z)
		n = n + 1
		rec[n] = f or false

		return f
	end}, {__index = W})

	local r1, r2, r3, r4, sink = origLift(proxy, x0, y0, x1, y1, zNW, zNE, zSE, zSW, opt)

	if lift > 0 then
		-- replay the loop's conditions to give every recorded floor its (i, j)
		local step = (opt and opt.step) or D.step
		local half = ((opt and opt.cell) or D.cell) / 2
		local sx, sy = x1 - x0, y1 - y0
		local nx, ny = math.max(1, math.ceil(sx / half)), math.max(1, math.ceil(sy / half))
		local k = 0
		local worst = {all = 0, edges = 0, edges13 = 0, edges26 = 0, interior = 0}
		local pts = {edges = 0, edges13 = 0, edges26 = 0, interior = 0}

		for i = 0, nx do
			for j = 0, ny do
				local edge = i == 0 or j == 0 or i == nx or j == ny

				if edge or (i % 4 == 0 and j % 4 == 0) then
					k = k + 1
					local f = rec[k]
					local x, y = x0 + sx * i / nx, y0 + sy * j / ny

					if x < x0 + 0.5 then x = x0 + 0.5 elseif x > x1 - 0.5 then x = x1 - 0.5 end
					if y < y0 + 0.5 then y = y0 + 0.5 elseif y > y1 - 0.5 then y = y1 - 0.5 end

					local d
					if f then
						local z = NG.SurfaceZ(x0, y0, x1, y1, zNW, zNE, zSE, zSW, x, y)
						d = f - z
					end

					local ok = d and d > 0 and d <= step
					local function take(name)
						pts[name] = pts[name] + 1

						if ok and d > worst[name] then worst[name] = d end
					end

					if ok and d > worst.all then worst.all = d end

					if edge then
						take("edges")

						-- every second / fourth point along the side that holds this edge point (the ends are always kept)
						local along = (i == 0 or i == nx) and j or i
						local len = (i == 0 or i == nx) and ny or nx

						if along % 2 == 0 or along == len then take("edges13") end
						if along % 4 == 0 or along == len then take("edges26") end
					else
						take("interior")
					end
				end
			end
		end

		acc.areas = acc.areas + 1
		acc.pointsAll = acc.pointsAll + n

		if worst.all > lift then acc.lifted = acc.lifted + 1 end

		local real = worst.all > lift and (worst.all - lift) or 0

		for _, v in ipairs(VAR) do
			local a = acc[v]
			a.points = a.points + pts[v]
			local mine = worst[v] > lift and (worst[v] - lift) or 0
			local diff = math.abs(mine - real)

			if diff > 0.05 then a.diff005 = a.diff005 + 1 end
			if diff > 1 then a.diff1 = a.diff1 + 1 end
			if diff > a.maxDiff then a.maxDiff = diff end
		end
	end

	return r1, r2, r3, r4, sink
end

local out = {map = game.GetMap()}

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)

	for name, value in pairs({navmeshng_navgen_attributes = "1", navmeshng_navgen_hiding_spots = "1", navmeshng_navgen_carry = "1", navmeshng_navgen_decomp = "best", navmeshng_navgen_stairs_flights = "1", navmeshng_navgen_keep_grid = "1"}) do
		cvars.Set(name, value)
	end

	job:frames(2)
	local sliceEnd = 0
	local opts = {replace = true, cell = 13, cap = 0, updateBlocked = true, say = function() end, tick = function() if SysTime() > sliceEnd then coroutine.yield() end end}
	local co = coroutine.create(function() return NP.Generate(opts) end)
	local t0 = SysTime()

	repeat
		sliceEnd = SysTime() + 0.1
		local okc, r = coroutine.resume(co)
		assert(okc, tostring(r))
		if coroutine.status(co) ~= "dead" then job:yield() end
	until coroutine.status(co) == "dead"

	out.seconds = math.Round(SysTime() - t0, 1)
end)

NG.LiftCorners = origLift
cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()
out.areas, out.lifted, out.floorTracesPerArea = acc.areas, acc.lifted, acc.areas > 0 and math.Round(acc.pointsAll / acc.areas, 1) or 0
out.liftedPct = acc.areas > 0 and math.Round(acc.lifted * 100 / acc.areas, 1) or 0
out.variants = {}

for _, v in ipairs(VAR) do
	local a = acc[v]
	out.variants[v] = {pointsPerArea = acc.areas > 0 and math.Round(a.points / acc.areas, 1) or 0, tracesSavedPct = acc.pointsAll > 0 and math.Round((acc.pointsAll - a.points) * 100 / acc.pointsAll, 1) or 0,
		areasLiftDiffersOver005u = a.diff005, areasLiftDiffersOver1u = a.diff1, maxDiff = math.Round(a.maxDiff, 2)}
end

if not ok then out.error = tostring(err) end

return out
