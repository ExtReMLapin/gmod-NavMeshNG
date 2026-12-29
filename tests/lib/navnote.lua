-- The seeds a plan started from and the ones the generator rejected, as flat lists of 4 numbers, for the measuring jobs (navmesh_coverage_causes_job.lua).
-- Not under lua/: CompileString(file.Read("tests/lib/navnote.lua", "MOD"), "tests/lib/navnote.lua")() (the worktree is mounted).
--   N.Watch(opt) -> diag {seeds, rejected}     before NP.PlanMesh, with its options: rejected = x, y, z, why
--                                              (why 1 = a lattice probe the body does not fit at, 2 = a spawn or ground node with no floor or no room, 3 = the same for a seed of the flood)
--   N.Seeds(diag, plan)                        after it: seeds = x, y, z, 1 when trusted (a spawn, a ground node) else 0
local N = {}

local function add(t, a, b, c, d)
	local k = #t

	t[k + 1], t[k + 2], t[k + 3], t[k + 4] = a, b, c, d
end

function N.Watch(opt)
	local diag = {seeds = {}, rejected = {}}

	opt.onReject = function(x, y, z, why) add(diag.rejected, x, y, z, why) end

	return diag
end

function N.Seeds(diag, plan)
	for _, sd in ipairs(plan.seeds) do
		if sd[5] then break end -- the extra seeds (the BSP floor, the ladder ends) come last and are not listed

		add(diag.seeds, sd[1], sd[2], sd[3], sd[4] and 1 or 0)
	end
end

return N
