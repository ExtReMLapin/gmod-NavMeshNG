-- WAYPOINT CLEARANCE EXPERIMENT (navmesh research): how many "wall-flush waypoint" legs would a soldier-side fix remove?
-- For `pairs` random engine paths (non-thinking soldier, as analyse.lua), every ON_GROUND waypoint (not the first, not the last) is moved
-- away from nearby walls: 16 horizontal rays at 36 u up, length HALF + 4; the waypoint is pushed opposite to the hits until no ray hits
-- (at most PUSH_MAX u, in 2 u steps), and the move is kept only if the new point is still on the nav mesh within 18 u of height (on the
-- `from` or the `to` area of that leg). Then every leg is swept again with the soldier hull. Nothing is changed in the game.
-- Run: lua_job realm=server path=<worktree>\tools\navmesh\waypoint_clearance_job.lua args={pairs=200, seed=12345}
local A = job.args or {}
local HALF, STEP = 13, 18
local PUSH_MAX = A.push_max or 16
local MASK = MASK_NPCSOLID_BRUSHONLY
local UP = Vector(0, 0, 1)
local trH = {mask = MASK, mins = Vector(-HALF, -HALF, STEP), maxs = Vector(HALF, HALF, 72)}

local function legBad(a, b)
	trH.start, trH.endpos = a + UP, b + UP
	local tr = util.TraceHull(trH)
	return tr.StartSolid or tr.Hit
end

local function pushAway(p)
	local push = Vector(0, 0, 0)

	for k = 0, 15 do
		local ang = math.rad(k * 22.5)
		local dir = Vector(math.cos(ang), math.sin(ang), 0)
		local tr = util.TraceLine({start = p + UP * 36, endpos = p + UP * 36 + dir * (HALF + 4), mask = MASK})

		if tr.Hit and not tr.StartSolid then
			push = push - dir * ((1 - tr.Fraction) * (HALF + 4))
		end
	end

	if push:Length() < 0.5 then
		return p, 0
	end

	push:Normalize()
	local best = p

	for d = 2, PUSH_MAX, 2 do
		local q = p + push * d
		local area = navmesh.GetNavArea(q + UP * 20, 60)

		if not area or math.abs(area:GetZ(q) - p.z) > STEP then
			break
		end

		q.z = area:GetZ(q)
		best = q
		local clear = true

		for k = 0, 15 do
			local ang = math.rad(k * 22.5)
			local tr = util.TraceLine({start = q + UP * 36, endpos = q + UP * 36 + Vector(math.cos(ang), math.sin(ang), 0) * HALF, mask = MASK})

			if tr.Hit then
				clear = false
				break
			end
		end

		if clear then
			break
		end
	end

	return best, best:Distance(p)
end

-- pairs from the main strongly connected part, as analyse.lua does (simplified: the BFS component of the best-linked area)
local areas = navmesh.GetAllNavAreas()
local hub, hubDeg = nil, -1

for _, a in ipairs(areas) do
	if not a:IsUnderwater() and a:GetAdjacentCount() > hubDeg then
		hub, hubDeg = a, a:GetAdjacentCount()
	end
end

local list, seen, queue, head = {}, {[hub:GetID()] = true}, {hub}, 1

while head <= #queue do
	local a = queue[head]
	head = head + 1

	if not a:IsUnderwater() then list[#list + 1] = a end

	for _, b in ipairs(a:GetAdjacentAreas()) do
		if not seen[b:GetID()] and b:IsConnected(a) then
			seen[b:GetID()] = true
			queue[#queue + 1] = b
		end
	end
end

local bot = NavMeshNG.API.Spawn(list[1]:GetCenter(), Angle(0, 0, 0), {brain = false})
job:frames(3)
local path = Path("Follow")
math.randomseed(A.seed or 12345)
local out = {pairs = 0, computed = 0, legs = 0, bad_before = 0, bad_after = 0, paths_bad_before = 0, paths_bad_after = 0, moved = 0, mean_move = 0}
local moveSum = 0

for i = 1, A.pairs or 200 do
	local sa, ga = list[math.random(#list)], list[math.random(#list)]
	bot:SetPos(sa:GetCenter() + UP * 2)
	bot:ClearLastKnownArea()
	job:frames(2)
	job:wait(function() return bot:GetLastKnownArea() == sa end, 1)
	out.pairs = out.pairs + 1

	if path:Compute(bot, ga:GetCenter()) and path:IsValid() then
		out.computed = out.computed + 1
		local segs = path:GetAllSegments()
		local pts, types = {}, {}

		for k, s in ipairs(segs) do
			pts[k], types[k] = s.pos, s.type
		end

		local moved = {}

		for k = 2, #pts - 1 do
			if types[k] == 0 and (types[k - 1] == 0) then
				local q, d = pushAway(pts[k])
				moved[k] = q

				if d > 0 then
					out.moved = out.moved + 1
					moveSum = moveSum + d
				end
			end
		end

		local badB, badA = false, false

		for k = 2, #pts do
			if types[k] == 0 and types[k - 1] == 0 then
				out.legs = out.legs + 1

				if legBad(pts[k - 1], pts[k]) then
					out.bad_before = out.bad_before + 1
					badB = true
				end

				if legBad(moved[k - 1] or pts[k - 1], moved[k] or pts[k]) then
					out.bad_after = out.bad_after + 1
					badA = true
				end
			end
		end

		-- second method: SHIFT a bad leg sideways (both ends by the same amount, 2..26 u, either side) until its sweep is free and both
		-- shifted ends are still on the mesh within the step height: counts the legs such a follower fix could free
		for k = 2, #pts do
			if types[k] == 0 and types[k - 1] == 0 and legBad(pts[k - 1], pts[k]) then
				local d = pts[k] - pts[k - 1]
				d.z = 0
				local nrm = Vector(-d.y, d.x, 0):GetNormalized()
				local fixed = false

				for sft = 2, 26, 2 do
					for _, sg in ipairs({1, -1}) do
						local a2, b2 = pts[k - 1] + nrm * sft * sg, pts[k] + nrm * sft * sg
						local aa, ba = navmesh.GetNavArea(a2 + UP * 20, 60), navmesh.GetNavArea(b2 + UP * 20, 60)

						if aa and ba and math.abs(aa:GetZ(a2) - a2.z) <= STEP and math.abs(ba:GetZ(b2) - b2.z) <= STEP and not legBad(a2, b2) then
							fixed = sft
							break
						end
					end

					if fixed then break end
				end

				if fixed then
					out.shift_fixed = (out.shift_fixed or 0) + 1
					out.shift_sum = (out.shift_sum or 0) + fixed
				else
					out.shift_unfixed = (out.shift_unfixed or 0) + 1
				end
			end
		end

		if badB then out.paths_bad_before = out.paths_bad_before + 1 end
		if badA then out.paths_bad_after = out.paths_bad_after + 1 end
	end

	job:progress(i, A.pairs or 200, "paths")
end

bot:Remove()
out.mean_shift = (out.shift_fixed or 0) > 0 and math.Round(out.shift_sum / out.shift_fixed, 1) or 0
out.mean_move = out.moved > 0 and math.Round(moveSum / out.moved, 1) or 0
return out
