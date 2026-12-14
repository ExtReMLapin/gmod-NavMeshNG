-- NAVREVIEW1-e (2026-12-13): do the links of the LIVE generated mesh hold when a real soldier walks them? Unlike linkwalk_job.lua (which builds its own mesh), this one reads the mesh that
-- `navmeshng_nav_prepare generate replace` left in memory (gm_lakeview), so it judges exactly what the owner sees. Nothing is written to maps/. Server realm, clock "game".
--   args.phase = "measure": counts only (no soldier): links, one-way / two-way, the height change of each class (the engine's own ComputeAdjacentConnectionHeightChange at the portal),
--                strongly connected parts (what the one-way drops cost: areas a soldier can enter but never leave upward), the two-way "suspects" (|height change| > args.suspect, 54).
--   args.phase = "walk" (default): walks args.nSus suspect two-way links UP (low to high) and DOWN, args.nDrop one-way drops (height change <= -40), args.nGap one-way same-level links.
--                A link counts only when the engine path from the start to the goal USES it (two consecutive segments in A then B); else it is "not_used".
--   args.under = false (default): underwater areas are left out of the walk sample (a NextBot swims, the question is the dry map); counted anyway in "measure".
-- Start and goal are the centres of A and B (args.portal: 16 u inside each, at the portal; stacked areas then put the goal under the start). args.raw: the engine's own follower, no soldier code.
local A = job.args or {}
local UP = Vector(0, 0, 1)
local phase = A.phase or "walk"
local SUSPECT = A.suspect or 54
local out = {map = game.GetMap(), phase = phase}

local all = navmesh.GetAllNavAreas()
local byid, adjSet, outList = {}, {}, {}
for i, a in ipairs(all) do
	byid[a:GetID()] = a
	if i % 500 == 0 then job:step() end
end
for i, a in ipairs(all) do
	local set, list = {}, {}
	for _, b in ipairs(a:GetAdjacentAreas()) do
		set[b:GetID()] = true
		list[#list + 1] = b:GetID()
	end
	adjSet[a:GetID()], outList[a:GetID()] = set, list
	if i % 500 == 0 then job:step() end
end
out.areas = #all

-- IsUnderwater() of a Lua-made area is never set: ask the world (water at 10 u over the centre)
local wet = {}
local function isWet(area)
	local id = area:GetID()
	local w = wet[id]
	if w == nil then
		w = bit.band(util.PointContents(area:GetCenter() + Vector(0, 0, 10)), bit.bor(CONTENTS_WATER, CONTENTS_SLIME)) ~= 0
		wet[id] = w
	end
	return w
end

local function bucket(h)
	h = math.abs(h)
	if h <= 18 then return "00-18" elseif h <= 36 then return "18-36" elseif h <= 54 then return "36-54" elseif h <= 65 then return "54-65"
	elseif h <= 100 then return "65-100" elseif h <= 200 then return "100-200" end
	return "200+"
end

-- tarjan, iterative: strongly connected parts of the directed link graph
local function scc()
	local index, low, onstack, comp = {}, {}, {}, {}
	local stack, sp, counter, ncomp = {}, 0, 0, 0
	local sizes = {}
	local steps = 0
	for _, root in ipairs(all) do
		local r = root:GetID()
		if index[r] == nil then
			local work = {{r, 1}}
			index[r], low[r] = counter, counter
			counter = counter + 1
			sp = sp + 1
			stack[sp] = r
			onstack[r] = true
			while #work > 0 do
				local fr = work[#work]
				local v, i = fr[1], fr[2]
				local list = outList[v]
				if i <= #list then
					fr[2] = i + 1
					local w = list[i]
					if index[w] == nil then
						index[w], low[w] = counter, counter
						counter = counter + 1
						sp = sp + 1
						stack[sp] = w
						onstack[w] = true
						work[#work + 1] = {w, 1}
					elseif onstack[w] then
						if index[w] < low[v] then low[v] = index[w] end
					end
				else
					if low[v] == index[v] then
						ncomp = ncomp + 1
						local n = 0
						while true do
							local w = stack[sp]
							sp = sp - 1
							onstack[w] = false
							comp[w] = ncomp
							n = n + 1
							if w == v then break end
						end
						sizes[ncomp] = n
					end
					work[#work] = nil
					local parent = work[#work]
					if parent then
						local p = parent[1]
						if low[v] < low[p] then low[p] = low[v] end
					end
				end
				steps = steps + 1
				if steps % 4000 == 0 then job:step() end
			end
		end
	end
	return comp, sizes, ncomp
end

-- two-way components only (what a soldier can do without any one-way link)
local function twoWayComps()
	local comp, n = {}, 0
	local sizes = {}
	for _, a in ipairs(all) do
		local s = a:GetID()
		if comp[s] == nil then
			n = n + 1
			local q, qi, cnt = {s}, 1, 0
			comp[s] = n
			while qi <= #q do
				local v = q[qi]
				qi = qi + 1
				cnt = cnt + 1
				for _, w in ipairs(outList[v]) do
					if comp[w] == nil and adjSet[w][v] then
						comp[w] = n
						q[#q + 1] = w
					end
				end
			end
			sizes[n] = cnt
			job:step()
		end
	end
	return comp, sizes, n
end

-- the links
local sus, drops, gaps, hist2, hist1 = {}, {}, {}, {}, {}
local twoN, oneN = 0, 0
for i, a in ipairs(all) do
	local ia = a:GetID()
	for _, ib in ipairs(outList[ia]) do
		local b = byid[ib]
		local h = a:ComputeAdjacentConnectionHeightChange(b)
		if adjSet[ib][ia] then
			if ia < ib then
				twoN = twoN + 1
				local k = bucket(h)
				hist2[k] = (hist2[k] or 0) + 1
				if math.abs(h) > SUSPECT then
					local lo, hi = a, b
					if h < 0 then lo, hi = b, a end
					sus[#sus + 1] = {lo = lo:GetID(), hi = hi:GetID(), rise = math.abs(h), uw = isWet(lo) or isWet(hi)}
				end
			end
		else
			oneN = oneN + 1
			local k = bucket(h)
			hist1[k] = (hist1[k] or 0) + 1
			if h <= -40 then
				drops[#drops + 1] = {a = ia, b = ib, h = h, uw = isWet(a) or isWet(b)}
			elseif math.abs(h) <= 18 then
				gaps[#gaps + 1] = {a = ia, b = ib, h = h, uw = isWet(a) or isWet(b)}
			end
		end
	end
	if i % 300 == 0 then job:step() end
end
out.twoWayLinks, out.oneWayLinks, out.hist2, out.hist1 = twoN, oneN, hist2, hist1
out.suspects, out.suspectsDry = #sus, 0
for _, s in ipairs(sus) do if not s.uw then out.suspectsDry = out.suspectsDry + 1 end end
out.drops, out.dropsDry, out.gaps, out.gapsDry = #drops, 0, #gaps, 0
for _, d in ipairs(drops) do if not d.uw then out.dropsDry = out.dropsDry + 1 end end
for _, d in ipairs(gaps) do if not d.uw then out.gapsDry = out.gapsDry + 1 end end

if phase == "measure" then
	local comp, sizes, n = scc()
	local big, bigSize = 0, 0
	for c, s in ipairs(sizes) do if s > bigSize then big, bigSize = c, s end end
	out.scc = {parts = n, biggest = bigSize, outside = #all - bigSize}
	local c2, s2, n2 = twoWayComps()
	local big2 = 0
	for _, s in ipairs(s2) do if s > big2 then big2 = s end end
	out.twoWayParts = {parts = n2, biggest = big2}
	-- areas outside the biggest strongly connected part: can enter it? leave it? (sink = no way back up; source = no way in)
	local sink, source, other = 0, 0, 0
	local hasOut, hasIn = {}, {}
	for _, a in ipairs(all) do
		local v = a:GetID()
		for _, w in ipairs(outList[v]) do
			if comp[w] ~= comp[v] then hasOut[comp[v]] = true hasIn[comp[w]] = true end
		end
	end
	local compIn, compOut = {}, {}
	for c = 1, n do
		if c ~= big then
			local o, i = hasOut[c], hasIn[c]
			if o and not i then source = source + sizes[c] elseif i and not o then sink = sink + sizes[c] else other = other + sizes[c] end
		end
	end
	out.scc.sourceAreas, out.scc.sinkAreas, out.scc.otherAreas = source, sink, other
	-- sink / source parts by their size
	local dist = {}
	for c = 1, n do
		if c ~= big then
			local k = sizes[c] == 1 and "1" or (sizes[c] <= 5 and "2-5" or (sizes[c] <= 50 and "6-50" or "51+"))
			dist[k] = (dist[k] or 0) + 1
		end
	end
	out.scc.partsBySize = dist
	-- the drops that leave the biggest part for ever (the drop's target is outside the biggest part, or its source is)
	local into, from = 0, 0
	for _, d in ipairs(drops) do
		if comp[d.a] == big and comp[d.b] ~= big then into = into + 1 end
		if comp[d.a] ~= big and comp[d.b] == big then from = from + 1 end
	end
	out.scc.dropsLeavingBiggest, out.scc.dropsEnteringBiggest = into, from
	-- the owner's two roof spots
	out.spots = {}
	for _, p in ipairs({Vector(363, -2716, -534), Vector(575, 217, 538)}) do
		local a = navmesh.GetNearestNavArea(p, false, 400, false, false)
		if a then
			local id = a:GetID()
			out.spots[#out.spots + 1] = {area = id, sccSize = sizes[comp[id]], inBiggest = comp[id] == big, incoming = #a:GetIncomingConnections(), out = #outList[id]}
		end
	end
	return out
end

-- walk phase
include("navmeshng/sv_jobutil.lua")
local p = player.GetAll()[1]
local savedPos = p and p:GetPos()
local cvars = NavMeshNG.JobUtil.Cvars()
math.randomseed(A.seed or 4242)
local function shuffle(t)
	for i = #t, 2, -1 do local j = math.random(i) t[i], t[j] = t[j], t[i] end
	return t
end

local function inside(area, toward)
	-- 16 u inside `area` from the point of it nearest to `toward`, at the height of its surface there
	local near = area:GetClosestPointOnArea(toward)
	local c = area:GetCenter()
	local d = Vector(c.x - near.x, c.y - near.y, 0)
	if d:LengthSqr() > 1 then d:Normalize() d = d * math.min(16, c:Distance2D(near)) else d = Vector(0, 0, 0) end
	local pt = near + d
	pt.z = area:GetZ(pt) or near.z
	return pt
end

local function tryWalk(a, b, tag)
	local A1, B1 = byid[a], byid[b]
	if not (IsValid(A1) and IsValid(B1)) then return nil end
	local start, goal = A1:GetCenter(), B1:GetCenter()
	if A.portal then start, goal = inside(A1, B1:GetCenter()), inside(B1, A1:GetCenter()) end -- args.portal: 16 u inside each area at the portal (stacked areas put the goal under the start: use with care)
	local rec = {tag = tag, a = a, b = b, dz = math.Round(goal.z - start.z), from = string.format("%d,%d,%d", start.x, start.y, start.z)}
	local bot = NavMeshNG.API.Spawn(start + UP * 2, Angle(0, 0, 0), {brain = false})
	if not IsValid(bot) then rec.result = "spawn_failed" return rec end
	job:frames(5)
	local path = Path("Follow")
	path:SetGoalTolerance(20)
	path:Compute(bot, goal)
	local segs = path:IsValid() and path:GetAllSegments() or {}
	local used = false
	for k = 2, #segs do
		if segs[k - 1].area == A1 and segs[k].area == B1 then used = true rec.segType = segs[k].type end
	end
	if not used then
		rec.result = path:IsValid() and "not_used" or "no_path"
		bot:Remove()
		return rec
	end
	if A.raw then
		-- the engine's own follower, no soldier code: Path:Update every frame (it walks, and falls where the path says DROP_DOWN); it never jumps
		bot.NavMeshNGWalkPath = path -- the soldier's edge guard (soldier/sv_edge.lua) lets a step off a ledge pass only when the walked path has a DROP segment there: give it ours
		local t0, best = CurTime(), 1e9
		local pos
		local hp0, minZ = bot:Health(), 1e9
		while CurTime() - t0 < 12 do
			if not IsValid(bot) then break end
			path:Update(bot)
			job:frames(1)
			if not IsValid(bot) then break end
			pos = bot:GetPos()
			if pos.z < minZ then minZ = pos.z end
			if pos:Distance2D(goal) < 40 and math.abs(pos.z - goal.z) < 24 then break end
		end
		if not IsValid(bot) then
			rec.arrived, rec.result = false, "died"
			job:frames(3)
			return rec
		end
		pos = bot:GetPos()
		rec.hpLost = hp0 - bot:Health()
		rec.minZ = math.Round(minZ)
		rec.arrived = pos:Distance2D(goal) < 48 and math.abs(pos.z - goal.z) < 24
		rec.result = rec.arrived and "ok" or "timeout"
		rec.zOff = math.Round(pos.z - goal.z)
		rec.d2 = math.Round(pos:Distance2D(goal))
		rec.at = string.format("%d,%d,%d", pos.x, pos.y, pos.z)
		if IsValid(bot) then bot:Remove() end
		job:frames(3)
		return rec
	end
	local result, why, done = nil, nil, false
	NavMeshNG.API.Do(bot, function(bb)
		result, why = NavMeshNG.Nav.MoveTo(bb, goal, {kind = "run", speed = 220, tolerance = 24, maxTime = 12})
		done = true
	end)
	local t0 = CurTime()
	while not done and CurTime() - t0 < 15 do job:sleep(0.25) end
	local pos = IsValid(bot) and bot:GetPos() or Vector()
	rec.arrived = result == "ok" and math.abs(pos.z - goal.z) < 24 and pos:Distance2D(goal) < 48
	rec.result = tostring(result)
	rec.why = why and tostring(why) or nil
	rec.zOff = math.Round(pos.z - goal.z)
	rec.d2 = math.Round(pos:Distance2D(goal))
	rec.at = string.format("%d,%d,%d", pos.x, pos.y, pos.z)
	if IsValid(bot) then bot:Remove() end
	job:frames(3)
	return rec
end

local function pick(list, n, wantDry)
	local t = {}
	for _, x in ipairs(list) do if wantDry == nil or x.uw == not wantDry then t[#t + 1] = x end end
	shuffle(t)
	local r = {}
	for i = 1, math.min(n, #t) do r[i] = t[i] end
	return r
end

local dry = not A.under
out.walks = {}
local summary = {}
out.summary = summary
local function count(tag, rec)
	local s = summary[tag] or {tried = 0, ok = 0, fail = 0, not_used = 0, no_path = 0}
	summary[tag] = s
	if rec.result == "not_used" then s.not_used = s.not_used + 1
	elseif rec.result == "no_path" or rec.result == "spawn_failed" then s.no_path = s.no_path + 1
	else
		s.tried = s.tried + 1
		if rec.arrived then s.ok = s.ok + 1 else s.fail = s.fail + 1 end
	end
	out.walks[#out.walks + 1] = rec
end

local ok, err = pcall(function()
	for name, value in pairs(A.cvars or {}) do cvars.Set(name, value) end
	if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
	if p then p:SetPos(Vector(800, -1500, 1140)) end
	job:frames(3)
	local n = 0
	local total = (A.nSus or 30) * 2 + (A.nDrop or 20) + (A.nGap or 10)
	for _, s in ipairs(pick(sus, A.nSus or 30, dry)) do
		for _, dir in ipairs({"up", "down"}) do
			local r = dir == "up" and tryWalk(s.lo, s.hi, "sus_up") or tryWalk(s.hi, s.lo, "sus_down")
			if r then r.rise = math.Round(s.rise) count(dir == "up" and "sus_up" or "sus_down", r) end
			n = n + 1
			job:progress(n, total, "sus")
		end
	end
	for _, d in ipairs(pick(drops, A.nDrop or 20, dry)) do
		local r = tryWalk(d.a, d.b, "drop")
		if r then r.h = math.Round(d.h) count("drop", r) end
		n = n + 1
		job:progress(n, total, "drop")
	end
	for _, d in ipairs(pick(gaps, A.nGap or 10, dry)) do
		local r = tryWalk(d.a, d.b, "gap")
		if r then count("gap", r) end
		n = n + 1
		job:progress(n, total, "gap")
	end
end)

if cvars then cvars.Restore() end
if p and savedPos then p:SetPos(savedPos) end
if NavMeshNG.API.Clear then NavMeshNG.API.Clear() end
if not ok then out.error = tostring(err) end
file.CreateDir("navmeshng_navmesh_research")
file.Write("navmeshng_navmesh_research/" .. game.GetMap() .. "_linkwalk_live.json", util.TableToJSON(out, true))
return out
