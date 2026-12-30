-- NM-18 (agent fmeshfix, 2026-11-27): the STAIRCASE reader (lua/navmeshng/navgen/sv_navstairs.lua, NavMeshNG.NavStairs): finds the flights of a mesh and says what is wrong with each. Pure: made-up areas in
-- the lint's shape (NavMeshNG.NavLint). The owner: "I want the stairs not to be broken". The walks on real meshes are in tests/jobs/navstairs_job.lua.

local NS, X -- X = tests/lib/navlint.lua

-- a flat tread: id, footprint, height, links to (indices), attribute
local function T(id, x0, y0, x1, y1, z, to, attr)
	return {id = id, x0 = x0, y0 = y0, x1 = x1, y1 = y1, zNW = z, zNE = z, zSE = z, zSW = z, to = to or {}, attr = attr or 0}
end

-- a flight of n treads, 25 u deep (along y), 100 u wide, each `riser` higher than the one before, every neighbour linked both ways
local function flight(n, riser, firstId)
	local a = {}

	for i = 1, n do
		local to = {}

		if i > 1 then to[i - 1] = true end
		if i < n then to[i + 1] = true end

		a[i] = T((firstId or 100) + i, 0, (i - 1) * 25, 100, i * 25, (i - 1) * riser, to)
	end

	return a
end

-- the floor at the foot of a flight and the landing at its top, 100 u deep each: a tread is between two others
local function ends(a, riser)
	local n = #a
	a[n + 1] = T(90, 0, -100, 100, 0, -riser, {[1] = true})
	a[n + 2] = T(91, 0, n * 25, 100, n * 25 + 100, n * riser, {[n] = true})

	return a
end

-- the world these areas are the exact floor of
local function floorOf(areas)
	return function(x, y, zHint)
		local best

		for _, A in ipairs(areas) do
			if x >= A.x0 and x <= A.x1 and y >= A.y0 and y <= A.y1 then
				local z = NavMeshNG.NavLint.ZAt(A, x, y)
				if z <= zHint + 20 and z >= zHint - 64 then best = math.max(best or z, z) end
			end
		end

		return best
	end
end

local function picked(areas, floor)
	local got = NS.StairIndices(areas, floor or floorOf(areas))
	table.sort(got)

	return table.concat(got, " ")
end

local free = function() return nil end

return ({
	groupName = "NavMeshNG staircase reader NM-18 (server, pure)",
	beforeAll = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navlint.lua")
		NavMeshNG.Include("navmeshng/navgen/sv_navstairs.lua")
		NS = NavMeshNG.NavStairs
		X = CompileString(file.Read("tests/lib/navlint.lua", "MOD"), "tests/lib/navlint.lua")()
	end,
	cases = {
		{
			-- NAVREVIEW1-c (2026-12-13): measured on gm_construct, attributes ON: the generator marked 4 areas STAIRS (the engine 19) and NONE of the 8 real flights (24 areas): our generator cuts a
			-- staircase into one flat tread per step, and its own rule (a rise of more than a step INSIDE one area) never fires. The reader finds the flights; this picks the ones that are stairs.
			name = "NAVREVIEW1-c StairIndices: the treads of a staircase (risers 7 u) are picked, a hillside of 3 u steps is not, a tiny climb is not",
			func = function()
				local stairs = flight(5, 7)
				local hill = flight(6, 3, 200)
				local low = flight(3, 5, 300) -- rise 10 u: no more than a step
				local all = {}

				for s, set in ipairs({ends(stairs, 7), ends(hill, 3), low}) do
					local base = #all

					for _, a in ipairs(set) do
						local to = {}

						a.x0, a.x1 = a.x0 + (s - 1) * 300, a.x1 + (s - 1) * 300 -- three places side by side

						for k in pairs(a.to) do to[k + base] = true end

						a.to = to
						all[#all + 1] = a
					end
				end

				expect(picked(all)).to.equal("1 2 3 4 5")
			end
		},
		{
			-- the owner's screenshot, gm_construct, 2026-12-13: a 10-area "flight" with risers of 6 to 9 u was a SAND DUNE (a displacement): the generator cuts any slope into flat areas, so flat
			-- treads with a small riser prove nothing. The real floor between two linked treads must have a riser (a jump of 3 u or more between two samples 2 u apart): a staircase has one, a dune does not.
			name = "NAVREVIEW1-c StairIndices with the real floor: steps in the world keep the flight, a smooth slope under the same flat treads drops it",
			func = function()
				local function build()
					local all = ends(flight(5, 7), 7) -- treads 25 u deep along y, 100 wide, each 7 u higher: a flight for the reader
					return all
				end

				local areas = build()
				local stepsFloor = function(x, y) return math.floor(y / 25) * 7 end -- a real staircase: a riser every 25 u
				local duneFloor = function(x, y) return y * 7 / 25 end -- the same height gain, a smooth slope (0.28 per u: 0.56 u per 2 u sample)

				expect(#NS.StairIndices(areas, stepsFloor)).to.equal(5)
				expect(#NS.StairIndices(areas, duneFloor)).to.equal(0)
				expect(#NS.StairIndices(areas, function() return nil end)).to.equal(0) -- no floor read: nothing proved
			end
		},
		{
			name = "BUG: StairIndices with the real floor: a smooth slope with a rim between its flat areas is no staircase, the steps must make half of the climb",
			func = function()
				local areas = ends(flight(5, 10), 10)
				-- 10 u of climb each 25 u, `rim` of them at once
				local function count(rim) return #NS.StairIndices(areas, function(_, y) return math.floor(y / 25) * rim + y * (10 - rim) / 25 end) end

				expect(count(3)).to.equal(0)
				expect(count(6)).to.equal(5)
				-- a sleeper of 8 u across the slope: up and down again
				expect(#NS.StairIndices(areas, function(_, y) return y * 10 / 25 + (y % 25 < 8 and 8 or 0) end)).to.equal(0)
			end
		},
		{
			name = "StairIndices: a flat area is a step when one goes up from it and down from it within the depth of a step; not a room with a flight at each end, the floor at the foot, the corner between two flights nor the landing at the top (gm_k9, gm_late, d1_trainstation_03, 2026-12-29)",
			func = function()
				local up = T(2, 0, 0, 40, 40, 0, {[1] = true, [3] = true}, 4096) -- one area over five steps
				up.zSE, up.zSW = 32, 32
				local on = T(4, 40, 40, 80, 60, 40, {[3] = true, [5] = true}, 4096)
				on.zNE, on.zSE = 80, 80
				local areas = {T(1, 0, -300, 100, 0, 0, {[2] = true}), up, T(3, 0, 40, 40, 60, 40, {[2] = true, [4] = true}), on, T(5, 80, 40, 100, 60, 80, {[4] = true})}
				-- the five steps under the first area, and those under the last, 8 u each
				local flat = floorOf({areas[1], areas[3], areas[5]})
				local function steps(x, y, z)
					if x >= 0 and x <= 40 and y >= 0 and y < 40 then return 8 * (math.floor(y / 8) + 1) end
					if x >= 40 and x < 80 and y >= 40 and y <= 60 then return on.zNW + 8 * math.floor((x - 40) / 8) end

					return flat(x, y, z)
				end
				local function picked()
					local got = NS.StairIndices(areas, steps)
					table.sort(got)

					return table.concat(got, " ")
				end

				expect(picked()).to.equal("2 4") -- the corner is a step over the first flight, level with the start of the second
				on.zNW, on.zSW = 48, 48 -- a step under it: it is itself a step of one staircase
				expect(picked()).to.equal("2 3 4")
				areas[3].x0 = -300 -- a room with a flight at each end (d1_trainstation_05)
				expect(picked()).to.equal("2 4")
			end
		},
		{
			name = "StairIndices: a floor the mesh lays a little aslant (8 u over 193: gm_chinatown3, owner, 2026-12-29) is a flat one, no step; the steep area next to it is; so is a tread that leans, between two others",
			func = function()
				local floor = T(1, 0, -193, 104, 0, 196, {[2] = true})
				floor.zSE, floor.zSW = 188, 188
				local down = T(2, 0, 0, 93, 91, 176, {[1] = true, [3] = true}, 4096)
				down.zSE, down.zSW = 120, 120
				local areas = {floor, down, T(3, 0, 91, 93, 200, 112, {[2] = true})}
				local flat = floorOf({floor, areas[3]})
				expect(picked(areas, function(x, y, z) if y >= 0 and y < 91 then return x <= 93 and 176 - 8 * math.floor(y / 13) or nil end return flat(x, y, z) end)).to.equal("2")

				-- one corner 6 u up, at the foot of a flight (ep2_outland_10, 2445 -1008 -127)
				floor.zNW, floor.zNE, floor.zSE, floor.zSW = 176, 176, 176, 182
				areas = {floor, T(2, 0, 0, 40, 30, 190, {[1] = true, [3] = true}, 4096), T(3, 0, 30, 40, 60, 200, {[2] = true, [4] = true}), T(4, 0, 60, 40, 90, 210, {[3] = true, [5] = true}), T(5, 0, 90, 40, 200, 220, {[4] = true})}
				expect(picked(areas)).to.equal("2 3 4")

				areas = ends(flight(3, 10), 10)
				areas[2].zSE, areas[2].zSW = 13, 13 -- 3 u over a tread of 25: the next one is 7 u higher
				expect(picked(areas)).to.equal("1 2 3")
			end
		},
		{
			name = "NAVREVIEW1-c StairIndices: no areas, no index",
			func = function()
				expect(#NS.StairIndices({}, free)).to.equal(0)
			end
		},
		{
			-- gm_construct, 2026-12-30: 14 of the 19 stair areas of the engine's mesh had no mark in ours. Steps of 16 u, 32 u deep; an area lies aslant over one or two of them, so no border is a riser and no area climbs more than 20 u
			name = "BUG: StairIndices: areas that lie aslant over one or two steps of 16 u are stairs (gm_construct: 14 of 19 had no mark), read on the real floor past their borders; not the floor at the foot nor the landing, not a lone curb, not a ledge too high for a step",
			func = function()
				local function lay(cuts, floor)
					local areas = {}

					for i = 2, #cuts do
						local a = T(i, 0, cuts[i - 1], 199, cuts[i], 0)
						a.zNW, a.zSW = floor(0, cuts[i - 1] + 1), floor(0, cuts[i] - 1)
						a.zNE, a.zSE = a.zNW, a.zSW
						areas[i - 1] = a
					end

					return areas
				end

				local cuts = {-300, 0, 52, 91, 143, 182, 208, 500}
				local function stairs(_, y) return 16 * math.Clamp(math.floor((y + 6) / 32) + 1, 0, 7) end
				expect(picked(lay(cuts, stairs), stairs)).to.equal("2 3 4 5") -- the last step is at 186: 182 to 208 is the landing

				local function curb(_, y) return y >= 60 and 16 or 0 end
				expect(picked(lay(cuts, curb), curb)).to.equal("")

				local function ledges(_, y) return 24 * math.Clamp(math.floor((y + 6) / 32) + 1, 0, 7) end
				expect(picked(lay(cuts, ledges), ledges)).to.equal("")
			end
		},
		{
			name = "BUG: StairIndices: the floor of a tunnel with a gutter 11 u deep and a kerb 8 u wide beside it is no stair (rp_downtown_re, 100 1888): what goes up and comes down again at once is no step; a step 16 u deep before a drop is one",
			func = function()
				local wide = 8
				local function tunnel(_, y)
					if y >= 49 and y < 83 then return -531 end
					return y >= 99 and y < 99 + wide and -512 or -520
				end

				local area = T(1, -643, 52, 409, 124, -520)
				area.zNE, area.zSE = -526, -516
				expect(picked({area}, tunnel)).to.equal("")
				wide = 16
				expect(picked({area}, tunnel)).to.equal("1")
			end
		},
		{
			name = "NM-18 stairs: five treads that climb 7 u each are ONE flight, bottom first, with its rise, its steps and its riser",
			func = function()
				local fl = NS.Detect(flight(5, 7), {})

				expect(#fl).to.equal(1)
				expect(#fl[1].areas).to.equal(5)
				expect(fl[1].bottom).to.equal(1)
				expect(fl[1].top).to.equal(5)
				expect(fl[1].areas[1]).to.equal(1)
				expect(fl[1].areas[5]).to.equal(5)
				expect(fl[1].rise).to.equal(28)
				expect(fl[1].steps).to.equal(4)
				expect(fl[1].maxRiser).to.equal(7)
				expect(fl[1].minRiser).to.equal(7)
				expect(fl[1].steep).to.equal(0)
				expect(fl[1].bz).to.equal(0)
				expect(fl[1].tz).to.equal(28)
				expect(fl[1].ty).to.equal(112.5)
			end
		},
		{
			name = "NM-18 stairs: a flat floor, two areas, a climb under 12 u and a long ramp of wide areas are not flights",
			func = function()
				expect(#NS.Detect(flight(5, 0), {})).to.equal(0)
				expect(#NS.Detect(flight(2, 10), {})).to.equal(0)
				expect(#NS.Detect(flight(2, 15), {})).to.equal(0) -- two treads that climb 15 u are one step, not a staircase
				expect(#NS.Detect(flight(3, 3), {})).to.equal(0)

				-- wide areas (200 u deep) over a 10 u riser: a terrace, not a stair
				local wide = {T(1, 0, 0, 100, 200, 0, {[2] = true}), T(2, 0, 200, 100, 400, 10, {[1] = true, [3] = true}), T(3, 0, 400, 100, 600, 20, {[2] = true})}
				expect(#NS.Detect(wide, {})).to.equal(0)
			end
		},
		{
			name = "NM-18 stairs: the STAIRS attribute makes a flight of wide treads one; two flights far apart are two",
			func = function()
				local wide = {T(1, 0, 0, 100, 200, 0, {[2] = true}, 4096), T(2, 0, 200, 100, 400, 8, {[1] = true, [3] = true}, 4096), T(3, 0, 400, 100, 600, 16, {[2] = true}, 4096)}
				local fl = NS.Detect(wide, {})

				expect(#fl).to.equal(1)
				expect(fl[1].attr).to.equal(3)

				local a = flight(4, 8, 100)

				for _, t in ipairs(flight(4, 8, 200)) do
					t.x0, t.x1 = t.x0 + 1000, t.x1 + 1000
					t.to = {}
					a[#a + 1] = t
				end

				for i = 5, 8 do
					if i > 5 then a[i].to[i - 1] = true end
					if i < 8 then a[i].to[i + 1] = true end
				end

				expect(#NS.Detect(a, {})).to.equal(2)
			end
		},
		{
			name = "NM-18 stairs: a complete flight has no touching tread left unlinked, no overlap, a walk up and a walk down over its own links",
			func = function()
				local fl = X.Analyse(flight(5, 7), {walk = free})

				expect(#fl).to.equal(1)
				expect(#fl[1].unlinked).to.equal(0)
				expect(fl[1].overlaps).to.equal(0)
				expect(fl[1].cut).to.equal(0)
				expect(fl[1].walkUp).to.beTrue()
				expect(fl[1].walkDown).to.beTrue()
				expect(fl[1].gap).to.equal(7)
			end
		},
		{
			name = "NM-18 stairs: a missing link between two treads is an unlinked pair that the body walks across (a defect), and the flight cannot be walked either way",
			func = function()
				local a = flight(5, 7)
				a[3].to[4], a[4].to[3] = nil, nil

				local fl = X.Analyse(a, {walk = free})

				expect(#fl[1].unlinked).to.equal(1)
				expect(fl[1].unlinked[1].ida).to.equal(103)
				expect(fl[1].unlinked[1].idb).to.equal(104)
				expect(fl[1].unlinked[1].defect).to.beTrue()
				expect(fl[1].walkUp).to.beFalse()
				expect(fl[1].walkDown).to.beFalse()
			end
		},
		{
			name = "NM-18 stairs: an unlinked pair of treads WITH a way round inside the flight (a cut that is harmless) is told apart from one that breaks the flight",
			func = function()
				-- a side tread beside treads 3 and 4 that links to both: 3 > side > 4 is a way round of two links
				local a = flight(5, 7)

				for _, t in ipairs(a) do t.x1 = 30 end -- narrow treads: the side tread beside them is 30 u deep across the seam too

				a[3].to[4], a[4].to[3] = nil, nil
				a[#a + 1] = T(300, 30, 50, 60, 100, 20, {[3] = true, [4] = true})
				a[3].to[6], a[4].to[6] = true, true

				local fl = X.Analyse(a, {walk = free})

				expect(#fl[1].unlinked).to.beGreaterThan(0)

				local cut
				for _, u in ipairs(fl[1].unlinked) do
					if u.ida == 103 and u.idb == 104 then cut = u end
				end

				expect(cut).toNot.beNil()
				expect(cut.way).to.beTrue()

				-- the same missing link with no way round
				local b = flight(5, 7)
				b[3].to[4], b[4].to[3] = nil, nil

				local fb = X.Analyse(b, {walk = free})
				expect(fb[1].unlinked[1].way).to.beFalse()
			end
		},
		{
			name = "NM-18 stairs: a wall between two treads explains the missing link (not a defect); a stall rule of the generator is counted as cut",
			func = function()
				local a = flight(5, 7)
				a[3].to[4], a[4].to[3] = nil, nil

				local wall = X.Analyse(a, {walk = function() return "wall" end})
				expect(wall[1].unlinked[1].defect).to.beFalse()
				expect(wall[1].unlinked[1].why).to.equal("wall")

				local cut = X.Analyse(a, {walk = free, whyGen = function() return "cut:riser" end})
				expect(cut[1].cut).to.equal(1)
			end
		},
		{
			name = "NM-18 stairs: a riser over the soldier's step is a fact of the map: counted steep, the gap is reported, up is not walkable and down is",
			func = function()
				local a = flight(4, 7)
				a[3].zNW, a[3].zNE, a[3].zSE, a[3].zSW = 28, 28, 28, 28
				a[4].zNW, a[4].zNE, a[4].zSE, a[4].zSW = 35, 35, 35, 35

				local fl = X.Analyse(a, {walk = free})

				expect(#fl).to.equal(1)
				expect(fl[1].steep).to.equal(1)
				expect(fl[1].gap).to.equal(21)
				expect(fl[1].walkUp).to.beFalse()
				expect(fl[1].walkDown).to.beTrue()
			end
		},
		{
			name = "NM-18 stairs: a tread that overlaps another at the same floor is counted on the flight",
			func = function()
				local a = flight(5, 7)
				a[#a + 1] = T(900, 10, 30, 90, 70, 9, {})

				local fl = X.Analyse(a, {walk = free})

				expect(fl[1].overlaps).to.beGreaterThan(0)
			end
		},
		{
			name = "NM-18 stairs: the same mesh gives the same flights in the same order (determinism)",
			func = function()
				local function mk()
					local a = flight(4, 8, 100)

					for _, t in ipairs(flight(4, 8, 200)) do
						t.x0, t.x1 = t.x0 + 1000, t.x1 + 1000
						t.to = {}
						a[#a + 1] = t
					end

					return a
				end

				local f1, f2 = NS.Detect(mk(), {}), NS.Detect(mk(), {})

				expect(#f1).to.equal(#f2)

				for i = 1, #f1 do
					expect(f1[i].bottom).to.equal(f2[i].bottom)
					expect(f1[i].top).to.equal(f2[i].top)
				end
			end
		}
	}
})
