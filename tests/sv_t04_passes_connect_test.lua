-- T04 (2026-12-22): THE SLIVER PASS NEVER CUTS THE MESH IN TWO. sv_navsliver.lua promises "an area that is the only bridge between two parts of the mesh is never cut" and checks each sliver alone, on
-- the links as they were, in both directions at once. These cases look at the mesh AFTER all the cuts of one plan. GLuaTest format, server realm, pure: NSL.Plan over made-up areas and a made-up world.

local NSL

local function A(id, x0, y0, x1, y1, to)
	return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = 0, zNE = 0, zSE = 0, zSW = 0, to = to or {}, attr = 0}
end

local function L(...)
	local t = {}

	for _, j in ipairs({...}) do t[j] = true end

	return t
end

-- the body fits everywhere but in the band x 100 to 125
local WORLD = {
	fits = function(x) return x < 100 or x > 125 end,
	sweep = function(ax) return ax < 100 or ax > 125 end,
	stand = function() return false end,
	floorZ = function(_, _, z) return z end
}

-- plan.isolate applied: does area i reach area j along the directed links?
local function reaches(areas, plan, i, j)
	local gone, seen, stack = {}, {[i] = true}, {i}

	for _, k in ipairs(plan.isolate) do gone[k] = true end

	while #stack > 0 do
		local k = table.remove(stack)

		if k == j then return true end

		for n in pairs(areas[k].to) do
			if not gone[n] and not seen[n] then seen[n] = true stack[#stack + 1] = n end
		end
	end

	return false
end

-- 1 | 3 | 2 and 1 | 4 | 2: two rooms, two slivers between them
local function rooms(to1, to2, to3, to4)
	return {A(1, 0, 0, 100, 200, to1), A(2, 125, 0, 225, 200, to2), A(3, 100, 0, 125, 40, to3), A(4, 100, 100, 125, 140, to4)}
end

return ({
	groupName = "NavMeshNG navmesh slivers: the mesh stays in one piece (T04, server, pure)",
	beforeAll = function()
		NavMeshNG.Require("NavLint")
		NSL = NavMeshNG.NavSliver
	end,
	cases = {
		{
			name = "one sliver between two rooms is kept, with or without a dead end beside it; one with an open way round is cut",
			func = function()
				local areas = rooms(L(3), L(3), L(1, 2), L())
				local plan = NSL.Plan(areas, {world = WORLD})
				expect(#plan.isolate).to.equal(0)
				expect(plan.stats.bridge).to.equal(1)

				areas = rooms(L(3, 2), L(3, 1), L(1, 2), L())
				plan = NSL.Plan(areas, {world = WORLD})
				expect(#plan.isolate).to.equal(1)
				expect(plan.isolate[1]).to.equal(3)
				expect(reaches(areas, plan, 1, 2) and reaches(areas, plan, 2, 1)).to.beTrue()
			end
		},
		{
			name = "two slivers side by side are each other's way round: one may go, not both, else the two rooms are cut apart",
			func = function()
				local areas = rooms(L(3, 4), L(3, 4), L(1, 2), L(1, 2))
				local plan = NSL.Plan(areas, {world = WORLD})
				expect(reaches(areas, plan, 1, 2)).to.beTrue()
				expect(reaches(areas, plan, 2, 1)).to.beTrue()
			end
		},
		{
			name = "a sliver that is the only way BACK (the other way round is a drop, one way) is kept",
			func = function()
				local areas = rooms(L(3, 2), L(3), L(1, 2), L())
				local plan = NSL.Plan(areas, {world = WORLD})
				expect(reaches(areas, plan, 1, 2)).to.beTrue()
				expect(reaches(areas, plan, 2, 1)).to.beTrue()
			end
		},
		{
			name = "stair gap: an upper area that hangs over the low floor (the ledge starts further in) gets no way up: the ground at each end must be the area's own height, not the floor 40 u under it",
			func = function()
				local NG = NavMeshNG.NavGapLinks
				local low, high = A(1, 0, 0, 100, 100), A(2, 125, 0, 225, 100, L(1))
				high.zNW, high.zNE, high.zSE, high.zSW = 40, 40, 40, 40
				-- the ledge's edge is at x 140, 15 u inside the upper area: along the whole gap the floor is the low one, and the body meets nothing
				local plan = NG.Plan({low, high}, {walk = function() end, ground = function(x) return x < 140 and 0 or 40 end})
				expect(#plan.links).to.equal(0)

				-- the same gap with two 20 u steps in it is a flight
				plan = NG.Plan({low, high}, {walk = function() end, ground = function(x) return x < 106 and 0 or x < 122 and 20 or 40 end})
				expect(#plan.links).to.equal(1)
			end
		}
	}
})
