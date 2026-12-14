-- trace_census_job.lua (NAVSPEED1, MEASURE ONLY: no generator output and no default changes). How many of the engine traces of ONE real generation are NECESSARY?
-- It runs the product path of `navmeshng_nav_prepare generate replace` (as speed_profile_job.lua) with a counting layer on every function of the world seam (NG.TraceWorld),
-- and gives the mesh back at the end. For each kind (floor line, body `fits`, `sweep`, below, clear, headroom, deep, crouch variants) and each phase of the pipeline:
--   calls       the number of traces
--   outcome     what came back (floor: none / steep / found; fits and sweep: free / blocked; clear: free / hit)
--   distinct    how many different arguments (rounded to 0.25 u; the world is static so the same arguments give the same answer: a repeat is a trace a cache would save)
--   repeatSame  repeats of an argument first seen in the SAME phase; repeatEarlier: first seen in an EARLIER phase (the sampler, then the area builder re-asking)
-- A repeat key is the rounding of x, y, z to 0.25 u, so a repeat counted here may differ by less than 0.25 u (the floor lines of the flood and the lift are on cell centres and half cells: the
-- same doubles). The number is an UPPER bound of an exact cache, and the job says how many of the repeats are exact for the floor kind (`exactRepeats`, args.exact = true: a string key, slow).
-- Memory: one hash entry per distinct trace (lakeview 9 M traces: about 0.6 GB): run it on gm_lakeview, not on gm_construct, unless args.kinds restricts it.
-- args: kinds = {"floor", "fits"} (default all), exact = false.
-- Research read:; tools/coarse_fine_bench_job.lua (what a coarse grid can infer).
-- Run: lua_job path=<worktree>\tools\navmesh\trace_census_job.lua clock="game" timeout_s=1200 async=true  (a freshly loaded map)
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG, NP = NavMeshNG.NavGen, NavMeshNG.NavPrep
local cvars = NavMeshNG.JobUtil.Cvars()
local floor = math.floor
local out = {map = game.GetMap()}
local origTW = NG.TraceWorld
local phaseNames = {"sampling", "rectangles", "links", "jumps", "keep", "edges", "areas", "hiding"}
local phaseIx = {}

for i, n in ipairs(phaseNames) do phaseIx[n] = i end

local curPhase = 1
local wanted = {}

for _, k in ipairs(A.kinds or {"floor", "below", "fits", "fitsLow", "sweep", "sweepLow", "clear", "headroom", "deep"}) do wanted[k] = true end

-- per kind: calls[phase], outcome[phase][name], seen = {key -> phase first seen}, repeatSame[phase], repeatEarlier[phase]
local C = {}

local function q(v)
	local r = floor(v * 4 + 0.5) + 65536

	if r < 0 then r = 0 elseif r > 131071 then r = 131071 end

	return r
end

local function key3(x, y, z) return (q(x) * 131072 + q(y)) * 131072 + q(z) end

NG.TraceWorld = function(o)
	local W = origTW(o)

	for kind, f in pairs({floor = W.floor, below = W.below, fits = W.fits, fitsLow = W.fitsLow, sweep = W.sweep, sweepLow = W.sweepLow, clear = W.clear, headroom = W.headroom, deep = W.deep}) do
		if wanted[kind] then
			local c = {calls = {}, outcome = {}, seen = {}, repSame = {}, repEarlier = {}, exactSeen = {}, exactRep = 0}
			C[kind] = c
			local seen = c.seen

			local function note(p, k, name)
				c.calls[p] = (c.calls[p] or 0) + 1
				local oc = c.outcome[p]

				if not oc then oc = {} c.outcome[p] = oc end

				oc[name] = (oc[name] or 0) + 1
				local was = seen[k]

				if was == nil then
					seen[k] = p
				elseif was == p then
					c.repSame[p] = (c.repSame[p] or 0) + 1
				else
					c.repEarlier[p] = (c.repEarlier[p] or 0) + 1
				end
			end

			if kind == "floor" or kind == "below" then
				W[kind] = function(x, y, z)
					local r1, r2 = f(x, y, z)
					local k = key3(x, y, z)

					if A.exact then
						local ek = string.format("%.9g,%.9g,%.9g", x, y, z)

						if c.exactSeen[ek] then c.exactRep = c.exactRep + 1 else c.exactSeen[ek] = true end
					end

					if kind == "below" then
						-- the cliff test of sv_navgen_attrs.lua cliffAt: W.below(ox, oy, z + 12) and z - below >= NG.CLIFF_DROP (300), or nothing below at all
						local cliff = (r1 == nil and r2 == "none") or (r1 ~= nil and (z - 12) - r1 >= NG.CLIFF_DROP)
						note(curPhase, k, r1 == nil and (r2 == "none" and "none(cliff)" or "solid") or (cliff and "found(cliff)" or "found"))
					else
						note(curPhase, k, r1 == nil and "none" or "found")
					end

					return r1, r2
				end
			elseif kind == "fits" or kind == "fitsLow" or kind == "deep" then
				W[kind] = function(x, y, z)
					local r = f(x, y, z)
					note(curPhase, key3(x, y, z), r and "free" or "blocked")

					return r
				end
			elseif kind == "headroom" then
				W[kind] = function(x, y, z, up)
					local r = f(x, y, z, up)
					note(curPhase, q(x) .. "," .. q(y) .. "," .. q(z) .. "," .. q(up), "n")

					return r
				end
			else
				-- sweeps and lines: six numbers, a string key (about a million calls at most)
				W[kind] = function(ax, ay, az, bx, by, bz)
					local r = f(ax, ay, az, bx, by, bz)
					note(curPhase, q(ax) .. "," .. q(ay) .. "," .. q(az) .. "," .. q(bx) .. "," .. q(by) .. "," .. q(bz), r and "free" or "blocked")

					return r
				end
			end
		end
	end

	return W
end

local ok, err = pcall(function()
	NavMeshNG.JobUtil.EnsureMarks(job)

	for name, value in pairs({navmeshng_navgen_attributes = "1", navmeshng_navgen_hiding_spots = "1", navmeshng_navgen_carry = "1", navmeshng_navgen_decomp = "best", navmeshng_navgen_stairs_flights = "1", navmeshng_navgen_keep_grid = "1"}) do
		cvars.Set(name, value)
	end

	job:frames(2)
	collectgarbage("collect")
	local t0 = SysTime()
	local sliceEnd = 0

	local opts = {replace = true, cell = 13, cap = 0, updateBlocked = true, say = function() end, tick = function(done, total, phase)
		curPhase = phaseIx[phase] or curPhase

		if SysTime() > sliceEnd then coroutine.yield() end
	end}

	local co = coroutine.create(function() return NP.Generate(opts) end)
	local res

	repeat
		sliceEnd = SysTime() + 0.1
		local okc, r = coroutine.resume(co)
		assert(okc, tostring(r))
		res = r

		if coroutine.status(co) ~= "dead" then job:yield() end
	until coroutine.status(co) == "dead"

	out.seconds = math.Round(SysTime() - t0, 1)
	out.areas = res and res.areas
end)

NG.TraceWorld = origTW
cvars.Restore()
pcall(NavMeshNG.JobUtil.RestoreMesh)
out.areasRestored = navmesh.GetNavAreaCount()
out.kinds = {}

for kind, c in pairs(C) do
	local tot, rs, re = 0, 0, 0
	local rows = {}

	for p = 1, #phaseNames do
		if c.calls[p] then
			tot, rs, re = tot + c.calls[p], rs + (c.repSame[p] or 0), re + (c.repEarlier[p] or 0)
			local oc = {}

			for n, v in pairs(c.outcome[p]) do oc[#oc + 1] = n .. "=" .. v end

			table.sort(oc)
			rows[#rows + 1] = string.format("%s: %d calls, repeat same %d, repeat earlier %d; %s", phaseNames[p], c.calls[p], c.repSame[p] or 0, c.repEarlier[p] or 0, table.concat(oc, " "))
		end
	end

	out.kinds[kind] = {calls = tot, repeatSame = rs, repeatEarlier = re, repeatPct = tot > 0 and math.Round((rs + re) * 100 / tot, 1) or 0, exactRepeats = A.exact and c.exactRep or nil, byPhase = rows}
end

if not ok then out.error = tostring(err) end

return out
