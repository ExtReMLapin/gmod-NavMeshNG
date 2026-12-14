-- LIP PROBE (ng5 item 1): what the Lua mesh looks like around the top of the ramp 465 -> 454 -> 450 on gm_construct (-3458,-1020), where real soldiers stall one walk in three
-- (stall (b)). Builds the mesh in memory (the usual gate options), then prints, for a window of cells around args.at = {x, y, z} (default -3458,-1020,240)
-- args.span cells each way, the floor height of every cell relative to args.at.z and the id of its rectangle, then the rectangles that touch the window with their bounds, plane and links with
-- the portal of each link (world interval). It also prints the "lip" test of NG.PortalLip when the generator has it. Nothing is changed in the game; the shipped mesh is NOT replaced.
local A = job.args or {}
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local at = A.at or {-3458, -1020, 240}
local span = A.span or 14

local seeds = {}
for i, a in ipairs(navmesh.GetAllNavAreas()) do
	local c = a:GetCenter()
	seeds[i] = {c.x, c.y, c.z}
end
local opt = {tick = function() job:step() end}
local W = NG.TraceWorld({})
local G = NG.Sample(W, seeds, opt)
local R = NG.Rectangles(G, opt)
job:step()
local L = NG.Links(G, R, A.links or {})
local cell = G.cell
local cx, cy = math.floor(at[1] / cell + 0.5), math.floor(at[2] / cell + 0.5)
local lines, near = {}, {}

-- rows are y from high to low, columns x from low to high; each cell prints "id:dz" of the highest cell of the column within 60 u of at.z
for iy = cy + span, cy - span, -1 do
	local row = {}
	for ix = cx - span, cx + span do
		local c = G.col[NG.Key(ix, iy)]
		local best
		while c do
			if math.abs(G.zv[c] - at[3]) < 80 and (not best or math.abs(G.zv[c] - at[3]) < math.abs(G.zv[best] - at[3])) then best = c end
			c = G.nxt[c]
		end
		if best then
			local r = R.id[best]
			near[r] = true
			row[#row + 1] = string.format("%4d:%+d", r or -1, math.floor(G.zv[best] - at[3] + 0.5))
		else
			row[#row + 1] = "   ##  "
		end
	end
	lines[#lines + 1] = string.format("y=%5d %s", iy * cell, table.concat(row, " "))
end

local rects = {}
for r in pairs(near) do
	local x0, y0, x1, y1 = NG.Bounds(G, R, L, r)
	local item = {id = r, bounds = {x0, y0, x1, y1}, cells = {R.x0[r], R.y0[r], R.x1[r], R.y1[r]}, z = math.Round(R.z[r], 1), g = {R.gx[r], R.gy[r]}, links = {}}
	for b in pairs(L.adj[r]) do
		local pw = NG.PortalWidth(G, R, L, r, b)
		item.links[#item.links + 1] = string.format("%d (portal %.1f, clear %s, axis %s, lo %s hi %s)", b, pw == math.huge and -1 or pw, tostring(L.clear[r][b]), tostring(L.axis[r][b]), tostring(L.lo[r][b]), tostring(L.hi[r][b]))
	end
	table.sort(item.links)
	rects[#rects + 1] = item
end
table.sort(rects, function(a, b) return a.id < b.id end)

return {at = at, header = "x from " .. (cx - span) * cell .. " step " .. cell, grid = lines, rects = rects}
