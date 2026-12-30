-- THE FLIGHTS: NG.MarkFlights(G) -> how many, back(). One area on each straight flight of high steps, over its whole width.
-- The cells of an area are within NG.DEFAULTS.planeTol of one plane. A flight of low steps is; one of steps of 16 u is not (8 u over and under the middle), and was cut every 2 or 3 treads (zs_backrooms,
-- -1762 2165 -191). So while the cover is made, the cells of such a flight are given the height of the slope that goes over it, and a kind of their own (G.flight): the passes see a ramp. back() gives them their own
-- heights again, for the links and the rest; NG.LiftCorners then lays the area on the edges of the steps, as the engine's own mesh does.
-- A flight: at least NG.FLIGHT_RISERS steps the same way along x or y, of about the same height (NG.FLIGHT_MIN at least), no deeper than a tread; every line of cells across it climbs alike. It goes from
-- the first tread to the last: the floor at its foot and the one at its top are areas of their own. One that a single plane has already (steps of 12 u, short treads) is left alone.

local NG = NavMeshNG.NavGen
local find = NG.Find
local band, abs, ceil, max, min = bit.band, math.abs, math.ceil, math.max, math.min

NG.FLIGHT_MIN = 10 -- u: one plane has the lower ones
NG.FLIGHT_RISERS = 4
NG.FLIGHT_TREAD = 40 -- u: NS.DEFAULTS.tread
NG.FLIGHT_CELLS = 1.5 -- cells in a tread, on average: with a rise at each cell it is a slope, which one plane has already
local ALIKE, LEVEL = 3, 2 -- u: between two risers; between two cells of one tread

local AXES = {{1, 0, 1, 2}, {0, 1, 4, 8}} -- forward, and the bits of the moves there and back

-- the runs of steps in a line of cells -> {{first, last, up, over}, ...}: its first and last tread, the slope per cell and its height at the first
local function runs(line, zv, deep, flat)
	local out, n = {}, #line
	local risers = {}

	local function done()
		if #risers >= NG.FLIGHT_RISERS then
			local a, b = risers[1] + 1, risers[#risers]

			-- the tread before a step of another height, at either end: a floor is deeper
			local function more(k, s)
				for i = 1, deep do
					local p, q = line[k + s * i], line[k + s * (i + 1)]
					if not q or abs(zv[p] - zv[line[k + s]]) > LEVEL then return k end
					if abs(zv[q] - zv[p]) > LEVEL then return k + s * i end
				end

				return k
			end

			b = more(b, 1)
			a = more(a, -1)
			local m, sk, sz, skk, skz, high = b - a + 1, 0, 0, 0, 0, 0

			for k = a, b do
				local z = zv[line[k]]
				sk, sz, skk, skz = sk + k, sz + z, skk + k * k, skz + k * z
				if k < b then high = max(high, abs(zv[line[k + 1]] - z)) end
			end

			local up = (m * skz - sk * sz) / (m * skk - sk * sk)
			local at = (sz - up * sk) / m + up * a
			local fits, off = true, 0

			if risers[#risers] - risers[1] < NG.FLIGHT_CELLS * (#risers - 1) then fits = false end

			for k = a, b do off = max(off, abs(zv[line[k]] - at - up * (k - a))) end
			fits = fits and off <= high / 2 + ALIKE

			if fits and off > flat then out[#out + 1] = {a, b, up, at, high} end
		end

		risers = {}
	end

	for k = 1, n - 1 do
		local d = zv[line[k + 1]] - zv[line[k]]

		if abs(d) > LEVEL then
			local last = risers[#risers]
			local was = last and zv[line[last + 1]] - zv[line[last]]

			if abs(d) < NG.FLIGHT_MIN then
				done()
			else
				if last and (d * was < 0 or abs(d - was) > ALIKE or k - last > deep) then done() end
				risers[#risers + 1] = k
			end
		elseif risers[1] and k - risers[#risers] >= deep then
			done()
		end
	end

	done()

	return out
end

function NG.MarkFlights(G, opt)
	local ix, iy, zv, dirs, cell = G.ix, G.iy, G.zv, G.dirs, G.cell
	local deep = ceil(NG.FLIGHT_TREAD / cell)
	local flat = opt and opt.planeTol or NG.DEFAULTS.planeTol
	local yield = opt and opt.yield
	local own, flight, n = {}, {}, 0

	for _, A in ipairs(AXES) do
		local dx, dy, there, home = A[1], A[2], A[3], A[4]

		local function to(c, ox, oy, go, back)
			if band(dirs[c], go) == 0 then return nil end
			local o = find(G, ix[c] + ox, iy[c] + oy, zv[c])

			return o and band(dirs[o], back) ~= 0 and o or nil
		end

		local list = {}

		for c = 1, G.count do
			if yield and c % 256 == 0 then yield(c, G.count) end

			-- a riser goes on from this cell and none comes to it from behind: the line begins at the start of its run of cells
			if not to(c, -dx, -dy, home, there) then
				local line, o = {}, c

				while o do
					line[#line + 1] = o
					o = to(o, dx, dy, there, home)
				end

				for _, r in ipairs(#line > NG.FLIGHT_RISERS and runs(line, zv, deep, flat) or {}) do
					local run = {up = r[3], over = r[4], high = r[5]}
					for k = r[1], r[2] do
						run[#run + 1] = line[k]
						run.taken = run.taken or flight[line[k]] ~= nil -- of a flight the other way
					end
					list[#list + 1] = run
				end
			end
		end

		-- the cell beside, on the left or the right of the climb (s = 1, -1)
		local function side(c, s)
			local go, back = dx * 4 + dy, dx * 8 + dy * 2
			if s < 0 then go, back = back, go end

			return to(c, dy * s, dx * s, go, back)
		end

		-- The runs side by side, tread against tread, are one flight; the longest gives the slope. One that begins or ends elsewhere (a post on a tread, a rail along a part of the flight) lies on the same slope.
		local of, place = {}, {} -- the run of a cell, and which one of its cells it is

		for _, run in ipairs(list) do
			for k, c in ipairs(run) do of[c], place[c] = run, k end
		end

		-- the run beside, and its place along this one: its cell k is beside the cell k + d; nil, true when its treads are not beside these (stairs that turn)
		local function beside(run, s)
			for k, c in ipairs(run) do
				local o = side(c, s)
				local next_ = o and of[o]

				if next_ then
					local d = k - place[o]

					for i = max(1, 1 + d), min(#run, #next_ + d) do
						local p, q = run[i], next_[i - d]
						if side(p, s) ~= q or abs(zv[p] - zv[q]) > LEVEL then return nil, true end
					end

					return next_, d
				end
			end
		end

		table.sort(list, function(p, q)
			if #p ~= #q then return #p > #q end

			return p[1] < q[1]
		end)

		for _, seed in ipairs(list) do
			local group = {{seed, 0}}
			local lone, straight = seed.taken, true
			seed.taken = true

			for _, e in ipairs(lone and {} or group) do
				for s = -1, 1, 2 do
					local run, d = beside(e[1], s)
					if d == true then straight = false end

					if run and not run.taken then
						local fits = true
						d = d + e[2]
						for k, c in ipairs(run) do fits = fits and abs(zv[c] - seed.over - seed.up * (k + d - 1)) <= seed.high / 2 + ALIKE end

						if fits then
							run.taken = true
							group[#group + 1] = {run, d}
						end
					end
				end
			end

			if #group > 1 and straight then
				n = n + 1

				for _, e in ipairs(group) do
					for k, c in ipairs(e[1]) do flight[c], own[c] = n, seed.over + seed.up * (k + e[2] - 1) end
				end
			end
		end
	end

	-- the slope takes the place of the steps only now: the lines along y read the real heights
	for c, z in pairs(own) do own[c], zv[c] = zv[c], z end

	G.flight = n > 0 and flight or nil

	return n, function()
		for c, z in pairs(own) do zv[c] = z end
	end
end
