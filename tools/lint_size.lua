-- The sizes of the areas of a mesh (NavMeshNG.NavLint's shape), for the measuring jobs (tools/farm_job.lua, tests/lib/navlint.lua).
-- CompileString(file.Read("tools/lint_size.lua", "MOD"), "tools/lint_size.lua")() -> function(areas) (the worktree is mounted)
local U2_PER_M2 = 1 / (0.0254 * 0.0254) -- 1550 u^2 in a square metre (1 u = 1 inch)

return function(areas)
	local tiny_side = NavMeshNG.NavLint.TINY
	local floor, max = math.floor, math.max
	local n = #areas
	local sizes, surface, tiny = {}, 0, 0

	for i = 1, n do
		local A = areas[i]
		local sx, sy = A.x1 - A.x0, A.y1 - A.y0
		local s = sx * sy

		sizes[i] = s
		surface = surface + s

		if sx <= tiny_side or sy <= tiny_side then tiny = tiny + 1 end
	end

	table.sort(sizes)

	local m2 = surface / U2_PER_M2

	return {areas = n, surface = surface, m2 = m2, per1000m2 = m2 > 0 and n / (m2 / 1000) or 0, median = sizes[floor((n + 1) / 2)] or 0, min = sizes[1] or 0,
		max = sizes[n] or 0, p10 = sizes[max(1, floor(n * 0.1))] or 0, p90 = sizes[max(1, floor(n * 0.9))] or 0, tiny = tiny, tinyShare = n > 0 and tiny / n or 0}
end
