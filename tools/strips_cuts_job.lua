-- strips_cuts_job.lua (NAVSOTA1 R5 probe, MEASURE ONLY): WHAT cuts the strips? Needs the plan kept by strips_plan_job.lua in STRIPS_PLAN / STRIPS_W (same Lua state: run that job first).
-- For every kept area whose short side is 2 cells or less (a "strip": 13 u or 26 u wide), every cell just outside its four sides is classified, and a count is kept for its LONG sides and for its ENDS:
--   open_cover   a floor cell of ANOTHER area, same floor (within 5 u), linked by the flood, and the strip's plane would hold it: nothing physical stops the strip there; the cover order did
--   open_plane   the same, but the strip's plane is more than 5 u off that cell's floor: the plane drifts away from the floor (a slope, a bump)
--   cap          an end of an area that is already 96 cells long: the size cap
--   curb         a floor cell 5 to 18 u higher or lower (a step too big for the plane tolerance, still walkable)
--   ledge        the column has cells, none within 18 u: another floor, or a drop
--   dropped      the cell belongs to an area that NG.Keep or the sliver pass dropped
--   unlinked_free   same floor, touching, no accepted move, and the body sweep between the two cells is free (the flood did not link them: ledge-walk rules, nudge)
--   blk_<what>   same floor, no accepted move, the sweep is blocked by <what>
--   void_<what>  no floor cell there; the generator's own floor line and body hull say why: nofloor (no floor within 64 u under: a hole or an edge), steep (floor steeper than 0.7), brush
--                (a world brush), static_prop (hit texture **studio**: the model of a static prop), displacement (**displacement**), func_ent (a func_* the generator treats as a wall), door,
--                solidstart (the hull starts inside something unidentified), unreached (the hull is free and a floor exists: the flood did not come, e.g. a floor of another layer)
-- <what> in blk_ and void_ is the same list. Besides, `ignored_prop` counts the void/blocked probes where an UNFILTERED hull also meets a movable prop (prop_physics, prop_ragdoll,
-- prop_dynamic...) that the generator ignores (its filter keeps only the world and the obstacle kinds of the soldier): it shows how many cuts a prop could have been blamed for and was not.
-- Writes data/navmeshng_strips/<map>_cuts.json {summary, strips = [{r, w, h, z, L = {class = n}, E = {class = n}}]} and returns the summary.
-- args: short (2), max (limit of strips, 0 = all), tag, entities (the navmeshng_navgen_entities value of the plan; default the convar).
-- Run: lua_job {path = "<worktree>\\tools\\navmesh\\strips_cuts_job.lua", clock = "game", timeout_s = 900}
-- Research read: R5

local A = job.args or {}
local plan, W0 = STRIPS_PLAN, STRIPS_W

if not plan then return {error = "no STRIPS_PLAN: run strips_plan_job.lua first"} end

local NG = NavMeshNG.NavGen
local G, R, keep = plan.G, plan.R, plan.keep
local cell = G.cell
local STEP, TOL, CAP = 18, 5, 96
local SHORT = A.short or 2
local entMode = A.entities

if entMode == nil then entMode = NavMeshNG.Cvar("navmeshng_navgen_entities") end
local half = 13
local mins, maxs = Vector(-half, -half, STEP), Vector(half, half, 72)
local from, to = Vector(0, 0, 0), Vector(0, 0, 0)
local out = {}

-- the generator's own filter (NG.TraceWorld with entities = entMode)
local function genFilter(ent)
	if ent:IsWorld() then return true end

	local kind = NavMeshNG.Bridge.ObstacleKind(ent)

	if kind == "glass" then return entMode == 2 end

	return kind ~= nil
end

local genMask = entMode and entMode ~= 0 and MASK_NPCSOLID or MASK_NPCSOLID_BRUSHONLY
local genFlt = entMode and entMode ~= 0 and genFilter or nil
local lineT = {start = from, endpos = to, mask = genMask, filter = genFlt, output = out}
local hullT = {start = from, endpos = to, mask = genMask, filter = genFlt, output = out, mins = mins, maxs = maxs}
local anyT = {start = from, endpos = to, mask = MASK_NPCSOLID, output = out, mins = mins, maxs = maxs}

local function classOfEntity(ent, tr)
	if not IsValid(ent) or ent:IsWorld() then
		local tex = tr.HitTexture or ""

		if tex == "**studio**" then return "static_prop" end
		if tex == "**displacement**" then return "displacement" end
		if tex == "" and (tr.StartSolid or tr.AllSolid) then return "solidstart" end

		return "brush"
	end

	local c = ent:GetClass()

	if c:find("door") then return "door" end
	if c:sub(1, 5) == "func_" then return "func_ent" end
	if c:find("prop_") then return "phys_prop" end

	return "func_ent"
end

local movableProp = {prop_physics = true, prop_physics_multiplayer = true, prop_dynamic = true, prop_ragdoll = true, prop_physics_override = true, prop_dynamic_override = true}
local propSeen = 0
local staticSeen, staticBrushOnly = 0, 0
local brushT = {start = from, endpos = to, mask = MASK_NPCSOLID_BRUSHONLY, output = out, mins = mins, maxs = maxs}

-- an unfiltered hull at the same place: does a movable prop sit in it?
local function noteProps(ax, ay, az, bx, by, bz)
	from:SetUnpacked(ax, ay, az)
	to:SetUnpacked(bx, by, bz)
	anyT.start, anyT.endpos = from, to
	local tr = util.TraceHull(anyT)

	if (tr.StartSolid or tr.Hit) and IsValid(tr.Entity) and not tr.Entity:IsWorld() and movableProp[tr.Entity:GetClass()] then
		propSeen = propSeen + 1

		return true
	end

	return false
end

local function neighbor(nx, ny, z)
	local c = G.col[NG.Key(nx, ny)]
	local best, bd

	while c do
		local d = math.abs(G.zv[c] - z)

		if d <= STEP and (not bd or d < bd) then best, bd = c, d end

		c = G.nxt[c]
	end

	return best, G.col[NG.Key(nx, ny)] ~= nil
end

-- a void position (no cell): why. (x, y) the world centre of the empty cell, z the edge cell's floor.
local function whyVoid(x, y, z)
	from:SetUnpacked(x, y, z + 20)
	to:SetUnpacked(x, y, z - 64)
	lineT.start, lineT.endpos = from, to
	local tr = util.TraceLine(lineT)
	local fz

	if tr.StartSolid then
		-- inside something at the floor level: let the hull say what
	elseif not tr.Hit then
		return "void_nofloor"
	elseif tr.HitNormal.z < 0.7 then
		return "void_steep"
	else
		fz = tr.HitPos.z
	end

	local zz = fz or z
	from:SetUnpacked(x, y, zz)
	to:SetUnpacked(x, y, zz)
	hullT.start, hullT.endpos = from, to
	local h = util.TraceHull(hullT)

	if h.StartSolid or h.Hit then
		noteProps(x, y, zz, x, y, zz)
		local cls = classOfEntity(h.Entity, h)

		if cls == "static_prop" then
			-- is that static prop also hit by the world-only mask (MASK_NPCSOLID_BRUSHONLY)?
			staticSeen = staticSeen + 1
			from:SetUnpacked(x, y, zz)
			to:SetUnpacked(x, y, zz)
			brushT.start, brushT.endpos = from, to
			local b = util.TraceHull(brushT)

			if b.StartSolid or b.Hit then staticBrushOnly = staticBrushOnly + 1 end
		end

		return "void_" .. cls
	end

	return fz and "void_unreached" or "void_solidstart"
end

-- two touching same-floor cells with no accepted move: the sweep between them
local function whyUnlinked(ax, ay, az, bx, by, bz)
	from:SetUnpacked(ax, ay, az + 1)
	to:SetUnpacked(bx, by, bz + 1)
	hullT.start, hullT.endpos = from, to
	local h = util.TraceHull(hullT)

	if h.StartSolid or h.Hit then
		noteProps(ax, ay, az + 1, bx, by, bz + 1)

		return "blk_" .. classOfEntity(h.Entity, h)
	end

	return "unlinked_free"
end

local function planeZ(r, nx, ny)
	return R.zf[r] + R.gx[r] * (nx - R.x0[r]) + R.gy[r] * (ny - R.y0[r])
end

local DX, DY, BIT = {1, -1, 0, 0}, {0, 0, 1, -1}, {1, 2, 4, 8}
local total, totalL, totalE = {}, {}, {}
local strips = {}
local nStrips, probes = 0, 0
local band = A.max or 0

for r = 1, R.count do
	local w, h = R.x1[r] - R.x0[r] + 1, R.y1[r] - R.y0[r] + 1

	if keep[r] and math.min(w, h) <= SHORT then
		nStrips = nStrips + 1

		if band > 0 and nStrips > band then break end

		local long = math.max(w, h)
		local rec = {r = r, w = w, h = h, z = R.z[r], L = {}, E = {}}
		local alongX = w > h
		local capped = long >= CAP

		for d = 1, 4 do
			local dx, dy = DX[d], DY[d]
			local isLong = (w ~= h) and ((alongX and dy ~= 0) or (not alongX and dx ~= 0))
			local tab = isLong and rec.L or rec.E
			local tot2 = isLong and totalL or totalE
			local ex0, ex1, ey0, ey1

			if dx == 1 then ex0, ex1, ey0, ey1 = R.x1[r], R.x1[r], R.y0[r], R.y1[r]
			elseif dx == -1 then ex0, ex1, ey0, ey1 = R.x0[r], R.x0[r], R.y0[r], R.y1[r]
			elseif dy == 1 then ex0, ex1, ey0, ey1 = R.x0[r], R.x1[r], R.y1[r], R.y1[r]
			else ex0, ex1, ey0, ey1 = R.x0[r], R.x1[r], R.y0[r], R.y0[r] end

			for ex = ex0, ex1 do
				for ey = ey0, ey1 do
					local e = G.col[NG.Key(ex, ey)]

					while e and R.id[e] ~= r do e = G.nxt[e] end

					if e then
						probes = probes + 1
						local nx, ny, ez = ex + dx, ey + dy, G.zv[e]
						local nb, columnHas = neighbor(nx, ny, ez)
						local cls

						if nb then
							local nr = R.id[nb]
							local dz = math.abs(G.zv[nb] - ez)

							if nr == r then
								cls = nil
							elseif nr and not keep[nr] then
								cls = "dropped"
							elseif dz > TOL then
								cls = "curb"
							elseif bit.band(G.dirs[e], BIT[d]) == 0 then
								cls = whyUnlinked(ex * cell, ey * cell, ez, nx * cell, ny * cell, G.zv[nb])
							elseif capped and not isLong then
								cls = "cap"
							elseif math.abs(planeZ(r, nx, ny) - G.zv[nb]) > TOL then
								cls = "open_plane"
							else
								cls = "open_cover"
							end
						elseif columnHas then
							cls = "ledge"
						else
							cls = whyVoid(nx * cell, ny * cell, ez)
						end

						if cls then
							tab[cls] = (tab[cls] or 0) + 1
							tot2[cls] = (tot2[cls] or 0) + 1
							total[cls] = (total[cls] or 0) + 1
						end
					end
				end
			end
		end

		strips[#strips + 1] = rec

		if nStrips % 150 == 0 then job:step() end
	end
end

local summary = {map = game.GetMap(), strips = #strips, probes = probes, entities = entMode, all = total, long_sides = totalL, ends = totalE, ignored_prop = propSeen, void_static_hull_probes = staticSeen, of_them_blocked_by_world_only_mask = staticBrushOnly}
file.CreateDir("navmeshng_strips")
local name = string.format("navmeshng_strips/%s_cuts%s.json", game.GetMap(), A.tag and ("_" .. A.tag) or "")
file.Write(name, util.TableToJSON({summary = summary, strips = strips}))
summary.file = name

return summary
