-- T10 ROBUSTNESS SWEEP (2026-12-22): the mesh of a piece of the REAL map that is loaded (the 1600 u around its first spawn: a second of work, any map), as the product plans it, judged by the
-- engine alone (util.TraceLine / TraceHull on the world), as tests/jobs/t10_sweep_job.lua judges a whole map. Nothing is created: NP.PlanMesh is a plan. Over the 70 maps of the sweep at most
-- 1 % of the areas of a map had one of these faults; the limits here are 2 %. GLuaTest format, server realm.

local NG, NP, X -- X = tests/lib/navlint.lua
local RADIUS, STEP = 800, 18
local list, plan, origin, W

local function world(e) return e:IsWorld() end

local function zAt(a, x, y)
	local u, v = (x - a.x0) / (a.x1 - a.x0), (y - a.y0) / (a.y1 - a.y0)

	return (a.zNW * (1 - u) + a.zNE * u) * (1 - v) + (a.zSW * (1 - u) + a.zSE * u) * v
end

-- how many of the areas fn answers a text for, and the first text
local function count(fn)
	local n, first = 0, ""

	for _, a in ipairs(list) do
		local x, y = (a.x0 + a.x1) / 2, (a.y0 + a.y1) / 2
		local what = fn(a, Vector(x, y, zAt(a, x, y)))

		if what then
			n = n + 1
			if first == "" then first = string.format("%s: %.1f x %.1f at %.0f %.0f %.0f", what, a.x1 - a.x0, a.y1 - a.y0, x, y, zAt(a, x, y)) end
		end
	end

	return n, first
end

local function atMost(share, n, first)
	local most = math.floor(#list * share)
	expect(n <= most and "ok" or (n .. " of " .. #list .. ", " .. first)).to.equal("ok")
end

return {
	groupName = "T10 sweep: the mesh around the first spawn of the loaded map (server)",
	beforeAll = function()
		if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end

		NG, NP, X = NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep, CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()

		local spawn = NP.SpawnPoints()[1]
		if not spawn then return end

		origin = Vector(spawn[1], spawn[2], spawn[3])
		local real = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities"), headroom = NP.Headroom()})
		W = setmetatable({}, {__index = real})

		local function near(x, y) return math.abs(x - origin.x) < RADIUS and math.abs(y - origin.y) < RADIUS end

		function W.fits(x, y, z) return near(x, y) and real.fits(x, y, z) end
		function W.fitsLow(x, y, z) return near(x, y) and real.fitsLow(x, y, z) end

		local spec = {spawns = {spawn}, nodes = {}, doors = NP.DoorBoxes()}
		plan = NP.PlanMesh(W, spec, NP.PlanOptions({cell = 13}, {links = false}))
		list = plan and X.FromPlan(plan.G, plan.R, plan.L, plan.keep)
	end,
	cases = {
		{
			name = "there is a mesh, and the spawn stands on it",
			func = function()
				expect(list).to.exist()
				expect(#list).to.beGreaterThan(3)

				local tr = util.TraceLine({start = origin + Vector(0, 0, 8), endpos = origin - Vector(0, 0, 4000), mask = MASK_NPCSOLID_BRUSHONLY, filter = world})
				local under = count(function(a)
					local x, y = math.Clamp(origin.x, a.x0, a.x1), math.Clamp(origin.y, a.y0, a.y1)

					return math.abs(x - origin.x) <= 13 and math.abs(y - origin.y) <= 13 and math.abs(zAt(a, x, y) - tr.HitPos.z) <= STEP and "under" or nil
				end)

				expect(under).to.beGreaterThan(0)
			end
		},
		{
			name = "no area is thinner than half a cell, and none is outside the piece that was asked",
			func = function()
				atMost(0, count(function(a)
					if a.x1 - a.x0 < 6.4 or a.y1 - a.y0 < 6.4 then return "thin" end
					if math.max(origin.x - a.x0, a.x1 - origin.x, origin.y - a.y0, a.y1 - origin.y) > RADIUS + 13 then return "outside" end
				end))
			end
		},
		{
			name = "a body has a floor under its feet in the middle of the areas, less than a step from them",
			func = function()
				atMost(0.02, count(function(_, c)
					local tr = util.TraceHull({start = c + Vector(0, 0, STEP), endpos = c - Vector(0, 0, STEP), mins = Vector(-13, -13, 0), maxs = Vector(13, 13, 1), mask = MASK_NPCSOLID_BRUSHONLY, filter = world})

					return not tr.Hit and "no floor" or nil
				end))
			end
		},
		{
			name = "a crouched body has room in the middle of the areas",
			func = function()
				atMost(0.02, count(function(_, c)
					local down = util.TraceLine({start = c + Vector(0, 0, STEP), endpos = c - Vector(0, 0, STEP), mask = MASK_NPCSOLID_BRUSHONLY, filter = world})
					local p = Vector(c.x, c.y, math.max(c.z, down.Hit and not down.StartSolid and down.HitPos.z or c.z))
					local tr = util.TraceHull({start = p, endpos = p, mins = Vector(-12, -12, STEP), maxs = Vector(12, 12, 45), mask = MASK_NPCSOLID_BRUSHONLY, filter = world})

					return (tr.Hit or tr.StartSolid) and "no room" or nil
				end))
			end
		}
	}
}
