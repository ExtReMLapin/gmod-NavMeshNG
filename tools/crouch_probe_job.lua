-- NAVREVIEW1-c / NM-11 (CROUCH areas). Measured BEFORE any code: what the engine's CROUCH areas of the loaded mesh look like (head room over a grid of points of each area),
-- and how many of them the standing body (the generator's `fits`: hull 26 wide, from the step height 18 to 72) and a crouched body (18 to H, H = 36 / 45 / 55) fits in.
-- Server realm, gm_construct (or any map with CROUCH areas). args.build = true builds the Lua mesh in memory like the gate (seeds = the centres of the loaded mesh) and says which CROUCH
-- areas of the engine have no area of ours within 40 u (and the same with args.crouch = true when NG.Sample knows opt.crouch). The loaded mesh is put back at the end.
--   lua_job path=<worktree>\tools\navmesh\crouch_probe_job.lua timeout_s=600 clock=game
local A = job.args or {}
include("navmeshng/sv_jobutil.lua")
local NG = NavMeshNG.NavGen
if not NG then NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua") NG = NavMeshNG.NavGen end
local MASK, UP = MASK_NPCSOLID_BRUSHONLY, Vector(0, 0, 1)
local out = {}

local function hullFree(pos, h)
	local t = util.TraceHull({start = pos, endpos = pos, mins = Vector(-13, -13, 18), maxs = Vector(13, 13, h), mask = MASK})
	return not (t.StartSolid or t.Hit)
end

local function ceilingAt(pos)
	local tr = util.TraceLine({start = pos + UP * 1, endpos = pos + UP * 200, mask = MASK})
	return tr.Hit and (tr.HitPos.z - pos.z) or 200
end

local ok, err = pcall(function()
	local crouch = {}
	for _, a in ipairs(navmesh.GetAllNavAreas()) do
		if a:HasAttributes(NAV_MESH_CROUCH) then crouch[#crouch + 1] = a end
	end
	out.engine_total = navmesh.GetNavAreaCount()
	out.engine_crouch = #crouch
	out.areas = {}
	for _, a in ipairs(crouch) do
		local c, sx, sy = a:GetCenter(), a:GetSizeX(), a:GetSizeY()
		local row = {id = a:GetID(), size = {math.floor(sx), math.floor(sy)}, center = {math.floor(c.x), math.floor(c.y), math.floor(c.z)}, attrs = a:GetAttributes()}
		local ceilMin, ceilMax = 1e9, 0
		local n, f72, f55, f45, f36 = 0, 0, 0, 0, 0
		for i = 0, 4 do
			for j = 0, 4 do
				local x = a:GetCorner(0).x + (a:GetCorner(2).x - a:GetCorner(0).x) * (i + 0.5) / 5
				local y = a:GetCorner(0).y + (a:GetCorner(2).y - a:GetCorner(0).y) * (j + 0.5) / 5
				local p = Vector(x, y, 0)
				p.z = a:GetZ(p)
				local fl = util.TraceLine({start = p + UP * 20, endpos = p - UP * 40, mask = MASK})
				if fl.Hit and not fl.StartSolid then
					p.z = fl.HitPos.z
					n = n + 1
					local cl = ceilingAt(p)
					ceilMin, ceilMax = math.min(ceilMin, cl), math.max(ceilMax, cl)
					if hullFree(p, 72) then f72 = f72 + 1 end
					if hullFree(p, 55) then f55 = f55 + 1 end
					if hullFree(p, 45) then f45 = f45 + 1 end
					if hullFree(p, 36) then f36 = f36 + 1 end
				end
			end
		end
		row.points, row.ceil_min, row.ceil_max = n, ceilMin, ceilMax
		row.fit72, row.fit55, row.fit45, row.fit36 = f72, f55, f45, f36
		row.links_out, row.links_in = #a:GetAdjacentAreas(), #a:GetIncomingConnections()
		out.areas[#out.areas + 1] = row
		job:step()
	end

	if A.build then
		local seeds = {}
		local engine = {}
		for i, a in ipairs(navmesh.GetAllNavAreas()) do
			local c = a:GetCenter()
			seeds[i] = {c.x, c.y, c.z}
		end
		for _, a in ipairs(crouch) do engine[#engine + 1] = a:GetCenter() end
		local opt = {tick = function() job:step() end, crouch = A.crouch}
		local W = NG.TraceWorld({headroom = A.headroom}) -- NAV-CROUCHGATE: args.headroom (nil = NG.DEFAULTS.headroom)
		local G = NG.Sample(W, seeds, opt)
		out.cells = G.count
		-- columns of the cells: which engine CROUCH area centres have a cell within 40 u (on the floor of the area)
		local near = 0
		local lost = {}
		for k, c in ipairs(engine) do
			local best = 1e9
			for i = 1, G.count do
				local x, y = NG.CellXY(G, i)
				if math.abs(G.zv[i] - c.z) < 40 then
					local d = math.sqrt((x - c.x) ^ 2 + (y - c.y) ^ 2)
					if d < best then best = d end
				end
			end
			if best <= 40 then near = near + 1 else lost[#lost + 1] = {id = crouch[k]:GetID(), best = math.floor(best)} end
		end
		out.crouch_areas_with_cell_within_40u = near
		out.lost = lost
		out.cells_crouch = G.crouchCells
	end
end)
if not ok then out.error = tostring(err) end
return out
