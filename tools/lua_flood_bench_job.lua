-- lua_flood_bench_job.lua (NAVSPEED1, MEASURE ONLY). What does the LUA of the sampling flood cost when the engine costs nothing?
-- NG.Sample is run on a made-up world (a Lua function for floor / fits / sweep: a flat room with pillars and a wall, about `side` x `side` cells), so every microsecond is Lua:
-- the flood loop, the column hash, the cell arrays, the world-seam calls. With the JIT on and with the JIT off (`jit.off()` + `jit.flush()`), `rounds` times each, medians.
-- Result: microseconds per cell (the real world costs 2.5 traces per cell, 5 to 6 us each on the shared machine), so the share the Lua flood
-- can ever claim, and the gain a perfect Lua rewrite could give.
-- args: side (cells, default 1100: 1.2 M cells), rounds (3).
-- Run: lua_job path=<worktree>\tools\navmesh\lua_flood_bench_job.lua clock="game" timeout_s=600 async=true
local A = job.args or {}
if not NavMeshNG.NavGen then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") end
local NG = NavMeshNG.NavGen
local SIDE = A.side or 1100
local ROUNDS = A.rounds or 3
local CELL = 13
local lim = SIDE * CELL / 2
local calls = {floor = 0, fits = 0, sweep = 0}

-- a flat room, a pillar every 10 cells (one cell wide: a blocked probe at four places in 100), and a wall across the middle with a gap
local function blocked(x, y)
	local ix, iy = math.floor(x / CELL + 0.5), math.floor(y / CELL + 0.5)

	if ix % 10 == 0 and iy % 10 == 0 then return true end
	if ix == 3 and math.abs(iy) < SIDE / 2 - 20 then return true end

	return false
end

local W = {
	floor = function(x, y, zHint)
		calls.floor = calls.floor + 1

		if x < -lim or x > lim or y < -lim or y > lim then return nil end

		return 0
	end,
	fits = function(x, y, z)
		calls.fits = calls.fits + 1

		return not blocked(x, y)
	end,
	sweep = function(ax, ay, az, bx, by, bz)
		calls.sweep = calls.sweep + 1

		return not blocked(bx, by)
	end
}

local seeds = {{26, 26, 0}}

local function run()
	collectgarbage("collect")
	calls.floor, calls.fits, calls.sweep = 0, 0, 0
	local t0 = SysTime()
	local G = NG.Sample(W, seeds, {cell = CELL})
	local dt = SysTime() - t0

	return dt, G and G.count or 0
end

local on, off = {}, {}
local cells

run() -- warm-up (compiles the loops)

for r = 1, ROUNDS do
	local dt, n = run()
	cells = n
	on[#on + 1] = dt * 1e6 / math.max(n, 1)
	job:step()
	jit.off()
	jit.flush()
	local dt2, n2 = run()
	off[#off + 1] = dt2 * 1e6 / math.max(n2, 1)
	jit.on()
	jit.flush()
	run() -- recompile
	job:step()
end

table.sort(on)
table.sort(off)

return {cells = cells, calls = {floor = calls.floor, fits = calls.fits, sweep = calls.sweep}, tracesPerCell = (calls.floor + calls.fits + calls.sweep) / math.max(cells, 1),
	us_per_cell_jit_on = math.Round(on[math.ceil(#on / 2)], 3), us_per_cell_jit_off = math.Round(off[math.ceil(#off / 2)], 3), rounds = ROUNDS, side = SIDE}
