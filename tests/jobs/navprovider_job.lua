-- The two providers of the generator's world (NG.World: "trace" = the engine's traces, "map" = the map file read once) judged against each other on the LOADED map, gmod-mcp lua_job, realm server.
-- It runs the product path (NavPrep.Generate) once per entry of args.runs, each time from an empty mesh, and compares every mesh with the first one, completely: the areas (four corners with their heights),
-- the links (from, to, side), the attributes, the place names, the blocked marks, the ladders (ends, width, areas they join) and the hiding spots. Nothing is saved in maps/; the mesh that was loaded is given back.
-- "trace" against "trace" is the noise floor: what differs there is no fault of a provider.
-- args:
--   runs      {"trace", "map"} by default; {"trace", "trace"} the noise floor, {"map", "trace"} the other order, {"map"} one alone; the first is the reference
--             "mirror" = the engine's traces with the error of the map's heights the other way round: where the map gives a floor 0.0001 u higher (single precision against double), 0.0001 u lower. What it changes
--             in the mesh is what an error of that size changes, whoever makes it: the map provider is not at fault when it does no worse
--   check     true: one generation on the engine's answers where both providers are asked EVERY question; the disagreements are counted by function and by what the engine met (brush, displacement, prop, entity, void)
--   selftest  true: no generation; the comparison is given altered copies of the loaded mesh and must see each change (a judge that sees nothing proves nothing)
--   list      differences listed with their coordinates (40), keep = examples per kind of disagreement (5), slice = seconds of work per frame (0.1), entities / headroom = as NP.Generate
-- The whole answer stays in the global NAVPROVIDER_JOB.

local A = job.args or {}
local NG, NP = NavMeshNG.Require("NavGen"), NavMeshNG.NavPrep
local LIST, KEEP, SLICE = A.list or 40, A.keep or 5, A.slice or 0.1
local out = {map = game.GetMap(), problems = {}}
NAVPROVIDER_JOB = out

local function problem(...) out.problems[#out.problems + 1] = string.format(...) end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The mesh as plain data, without the ids of the engine

local NEAR = 0.05 -- u: two corners closer than this are the same floor read by two roads (float32 against double)

local function vec(v) return string.format("%.2f %.2f %.2f", v.x, v.y, v.z) end

local function readMesh()
	local M = {areas = {}, ladders = {}, links = 0, spots = 0}
	local at, seen = {}, {}
	local list = navmesh.GetAllNavAreas()

	for i, a in ipairs(list) do
		local c = {}

		for k = 0, 3 do local p = a:GetCorner(k) c[k * 3 + 1], c[k * 3 + 2], c[k * 3 + 3] = p.x, p.y, p.z end

		local spots = {}

		for f = 0, 3 do for _, p in ipairs(a:GetHidingSpots(2 ^ f) or {}) do spots[#spots + 1] = {2 ^ f, p.x, p.y, p.z} end end

		M.spots = M.spots + #spots
		M.areas[i] = {c = c, attr = a:GetAttributes(), blocked = a:IsBlocked(), place = a:GetPlace() or "", spots = spots, to = {}}
		at[a:GetID()] = i
		if i % 200 == 0 then job:step() end
	end

	for i, a in ipairs(list) do
		for side = 0, 3 do
			for _, b in ipairs(a:GetAdjacentAreasAtSide(side)) do
				local to = M.areas[i].to
				to[#to + 1] = {at[b:GetID()], side}
				M.links = M.links + 1
			end
		end

		for _, l in ipairs(a:GetLadders() or {}) do
			if not seen[l:GetID()] then
				seen[l:GetID()] = true

				local function id(b) return IsValid(b) and at[b:GetID()] or 0 end

				M.ladders[#M.ladders + 1] = {text = string.format("top %s bottom %s width %.2f normal %s", vec(l:GetTop()), vec(l:GetBottom()), l:GetWidth(), vec(l:GetNormal())),
					ends = {id(l:GetBottomArea()), id(l:GetTopForwardArea()), id(l:GetTopLeftArea()), id(l:GetTopRightArea()), id(l:GetTopBehindArea())}}
			end
		end

		if i % 200 == 0 then job:step() end
	end

	return M
end

local function name(a)
	local c = a.c

	return string.format("(%.1f %.1f) (%.1f %.1f) z %.2f %.2f %.2f %.2f", c[1], c[2], c[7], c[8], c[3], c[6], c[9], c[12])
end

local function spotText(list)
	local t = {}
	for i, s in ipairs(list) do t[i] = string.format("%d: %.2f %.2f %.2f", s[1], s[2], s[3], s[4]) end
	return table.concat(t, ", ")
end

-- the same hiding spots, in any order
local function sameSpots(a, b)
	if #a ~= #b then return false end

	local used = {}

	for _, s in ipairs(a) do
		local found

		for j, t in ipairs(b) do
			if not used[j] and s[1] == t[1] and math.abs(s[2] - t[2]) <= NEAR and math.abs(s[3] - t[3]) <= NEAR and math.abs(s[4] - t[4]) <= NEAR then found = j break end
		end

		if not found then return false end
		used[found] = true
	end

	return true
end

-- P, Q = two meshes of readMesh, P the reference. Returns the counts of what differs and the first LIST differences in words.
local function compare(P, Q)
	local d = {areas = {#P.areas, #Q.areas}, links = {P.links, Q.links}, ladders = {#P.ladders, #Q.ladders}, spots = {P.spots, Q.spots}, exact = 0, near = 0, nearMax = 0, onlyFirst = 0, onlySecond = 0, moved = 0, shifted = 0,
		attributes = 0, blocked = 0, places = 0, spotAreas = 0, linksOnlyFirst = 0, linksOnlySecond = 0, linksOfLostAreas = 0, laddersOnlyFirst = 0, laddersOnlySecond = 0, list = {}}

	local function say(...) if #d.list < LIST then d.list[#d.list + 1] = string.format(...) end end

	-- the areas by the square of their north west corner; an area of P goes with the one of Q that has the same rectangle and the nearest heights
	local by, pair, back = {}, {}, {}

	local function flat(c) return string.format("%.2f %.2f %.2f %.2f", c[1], c[2], c[7], c[8]) end
	local function apart(c, e)
		local m = 0
		for k = 1, 12 do m = math.max(m, math.abs(c[k] - e[k])) end
		return m
	end

	for j, b in ipairs(Q.areas) do local k = flat(b.c) by[k] = by[k] or {} table.insert(by[k], j) end

	job:step()

	local late, lost = {}, {}

	for i, a in ipairs(P.areas) do
		local best, m

		for _, j in ipairs(by[flat(a.c)] or {}) do
			local x = apart(a.c, Q.areas[j].c)
			if not back[j] and (m == nil or x < m) then best, m = j, x end
		end

		if best and m <= NEAR then
			pair[i], back[best] = best, i
			if m == 0 then d.exact = d.exact + 1 else d.near, d.nearMax = d.near + 1, math.max(d.nearMax, m) end
		else
			late[#late + 1] = i
		end

		if i % 500 == 0 then job:step() end
	end

	for _, i in ipairs(late) do
		local a, best, m = P.areas[i], nil, nil

		for _, j in ipairs(by[flat(a.c)] or {}) do
			local x = apart(a.c, Q.areas[j].c)
			if not back[j] and x <= 64 and (m == nil or x < m) then best, m = j, x end
		end

		if best then
			d.moved = d.moved + 1
			pair[i], back[best] = best, i
			say("area %s has other heights: %s", name(a), name(Q.areas[best]))
		else
			lost[#lost + 1] = i
		end
	end

	-- the same area with an edge a little further (an edge is moved to where the body still fits: a hair of height there moves it)
	local cells = {}

	for j, b in ipairs(Q.areas) do
		if not back[j] then
			local k = math.floor(b.c[1] / 8) .. " " .. math.floor(b.c[2] / 8)
			cells[k] = cells[k] or {}
			table.insert(cells[k], j)
		end
	end

	for _, i in ipairs(lost) do
		local a, best, m = P.areas[i], nil, nil

		for u = -1, 1 do for v = -1, 1 do
			for _, j in ipairs(cells[math.floor(a.c[1] / 8) + u .. " " .. math.floor(a.c[2] / 8) + v] or {}) do
				local x = apart(a.c, Q.areas[j].c)
				if not back[j] and x <= 2 and (m == nil or x < m) then best, m = j, x end
			end
		end end

		if best then
			d.shifted = d.shifted + 1
			pair[i], back[best] = best, i
			say("area %s has its corners up to %.3f u away: %s", name(a), m, name(Q.areas[best]))
		else
			d.onlyFirst = d.onlyFirst + 1
			say("area only in the first: %s", name(a))
		end
	end

	for j, b in ipairs(Q.areas) do if not back[j] then d.onlySecond = d.onlySecond + 1 say("area only in the second: %s", name(b)) end end

	-- what the paired areas carry
	for i, a in ipairs(P.areas) do
		local b = pair[i] and Q.areas[pair[i]]

		if b then
			if a.attr ~= b.attr then d.attributes = d.attributes + 1 say("attributes %d, %d of %s", a.attr, b.attr, name(a)) end
			if a.blocked ~= b.blocked then d.blocked = d.blocked + 1 say("blocked %s, %s: %s", tostring(a.blocked), tostring(b.blocked), name(a)) end
			if a.place ~= b.place then d.places = d.places + 1 say("place %s, %s of %s", a.place, b.place, name(a)) end
			if not sameSpots(a.spots, b.spots) then d.spotAreas = d.spotAreas + 1 say("hiding spots [%s], [%s] of %s", spotText(a.spots), spotText(b.spots), name(a)) end
		end

		if i % 500 == 0 then job:step() end
	end

	-- the links of X that Y lacks; those that go from or to an area Y has not are the consequence of that area, counted apart
	local function lacking(X, Y, map, key, word)
		for i, a in ipairs(X.areas) do
			local p, have = map[i], {}

			if p then for _, t in ipairs(Y.areas[p].to) do have[t[1] * 4 + t[2]] = true end end

			for _, t in ipairs(a.to) do
				if not p or not map[t[1]] then d.linksOfLostAreas = d.linksOfLostAreas + 1
				elseif not have[map[t[1]] * 4 + t[2]] then
					d[key] = d[key] + 1
					say("link only in the %s, side %d: %s -> %s", word, t[2], name(a), name(X.areas[t[1]]))
				end
			end

			if i % 500 == 0 then job:step() end
		end
	end

	lacking(P, Q, pair, "linksOnlyFirst", "first")
	lacking(Q, P, back, "linksOnlySecond", "second")

	-- the ladders, with the areas they join as areas of Q
	local have = {}

	local function key(l, map)
		local e = {}
		for k, i in ipairs(l.ends) do e[k] = i == 0 and "none" or map and (map[i] or "lost") or i end
		return l.text .. " joins " .. table.concat(e, " ")
	end

	for _, l in ipairs(Q.ladders) do local k = key(l) have[k] = (have[k] or 0) + 1 end

	for _, l in ipairs(P.ladders) do
		local k = key(l, pair)
		if (have[k] or 0) > 0 then have[k] = have[k] - 1 else d.laddersOnlyFirst = d.laddersOnlyFirst + 1 say("ladder only in the first (areas numbered as in the second): %s", k) end
	end

	for k, n in pairs(have) do if n > 0 then d.laddersOnlySecond = d.laddersOnlySecond + n say("ladder only in the second: %s", k) end end

	d.differences = d.moved + d.shifted + d.onlyFirst + d.onlySecond + d.attributes + d.blocked + d.places + d.spotAreas + d.linksOnlyFirst + d.linksOnlySecond + d.laddersOnlyFirst + d.laddersOnlySecond
	d.same = d.differences == 0

	return d
end

-- The passes of the map's start (slivers, repair: some 11 s after the load) work on whatever mesh is there: they gave back to the first generation of gm_lakeview the 1 035 links it had taken out.
-- They know a generation started by NavPrep.Start, not this one: they are waited for. The props of the map come to rest meanwhile.
local function passes()
	local HD = NavMeshNG.Require("NavHiding")
	for _, n in ipairs({"NavSliver", "NavRepair"}) do local m = NavMeshNG[n] if m and m.Running and m.Running() then return true end end
	return HD and HD.Busy() or NP.Busy()
end

if CurTime() < 20 then job:sleep_game(20 - CurTime()) end
job:wait(function() return not passes() end, 300)

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The mesh that was loaded, given back at the end (whatever happens in between)

local before = readMesh()
local snap = navmesh.GetNavAreaCount() > 0 and NP.Snapshot() or nil

local function settle()
	-- the engine's command of the blocked marks runs in the next frame, the func_nav_* marks a second of game time after the mesh, the sliced marks of a big mesh when they are done
	job:frames(3)
	job:sleep_game(1.5)
	job:wait(function() return not (NavMeshNG.NavBlocked and NavMeshNG.NavBlocked.Busy()) end, 120)
	job:frames(2)
end

local function giveBack()
	navmesh.Reset()
	job:frames(2)

	if not snap then out.givenBack = navmesh.GetNavAreaCount() == 0 return end

	navmesh.Load()
	settle()

	local function lost(d) return d.moved + d.shifted + d.onlyFirst + d.onlySecond end
	local d = compare(before, readMesh())

	-- the mesh in memory was not the file (made by a command, restored): from its copy, which keeps all but the ladders and the spots
	if lost(d) > 0 then
		navmesh.Reset()
		job:frames(2)
		NP.ApplySnapshot(snap)
		settle()
		d = compare(before, readMesh())
	end

	-- the links the passes of the map's start had cut or added are again those of the file: a load of the map runs them again
	out.givenBack, out.givenBackLinks = lost(d) == 0, d.linksOnlyFirst + d.linksOnlySecond > 0 and {d.linksOnlyFirst, d.linksOnlySecond} or nil
	if not out.givenBack then problem("the loaded mesh was not given back: reload the map") end
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- The comparison judged: each change of a copy must be seen, as what it is, and nothing else

local function selftest()
	if #before.areas < 3 then problem("selftest: the loaded map has no mesh") return end

	local made = {}
	local changes = {
		{"none", function() end},
		{"near", function(M) M.areas[1].c[3] = M.areas[1].c[3] + 0.01 end},
		{"moved", function(M) M.areas[1].c[3] = M.areas[1].c[3] + 3 end},
		{"shifted", function(M) M.areas[1].c[1] = M.areas[1].c[1] + 0.2 end},
		{"onlyFirst", function(M) M.areas[1].c[1] = M.areas[1].c[1] - 13 end},
		{"onlySecond", function(M) local c = table.Copy(M.areas[1]) c.to = {} c.c[1] = c.c[1] - 13 table.insert(M.areas, c) end},
		{"attributes", function(M) M.areas[2].attr = M.areas[2].attr + 1 end},
		{"blocked", function(M) M.areas[2].blocked = not M.areas[2].blocked end},
		{"places", function(M) M.areas[2].place = "elsewhere" end},
		{"spotAreas", function(M) M.areas[2].spots = {{1, 0, 0, 0}} end},
		{"linksOnlyFirst", function(M) for _, a in ipairs(M.areas) do if #a.to > 0 then table.remove(a.to) return end end end},
		{"linksOnlySecond", function(M) for _, a in ipairs(M.areas) do if #a.to > 0 then local t = a.to[1] table.insert(a.to, {t[1], (t[2] + 1) % 4}) return end end end},
		{"laddersOnlySecond", function(M) M.ladders[#M.ladders + 1] = {text = "made up", ends = {1, 2, 0, 0, 0}} end},
	}

	for _, ch in ipairs(changes) do
		local M = table.Copy(before)
		ch[2](M)
		local d = compare(before, M)
		made[ch[1]] = d.differences

		if ch[1] == "none" or ch[1] == "near" then
			if not d.same or (ch[1] == "near" and d.near ~= 1) then problem("selftest: %s was called a difference", ch[1]) end
		elseif d[ch[1]] < 1 or d.same then problem("selftest: the change %s was not seen", ch[1]) end

		job:step()
	end

	out.selftest = made
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- What the engine meets where the providers disagree: the same body or line, traced with the generator's own masks

local D = NG.DEFAULTS
local HALF, STEP = D.body / 2, D.step

local function kindOf(t)
	if not (t.Hit or t.StartSolid) then return nil end
	if IsValid(t.Entity) and not t.Entity:IsWorld() then return "entity " .. t.Entity:GetClass() end
	if t.HitTexture == "**displacement**" then return "displacement" end
	if t.HitTexture == "**studio**" then return "prop" end
	return t.StartSolid and "brush or start in solid" or "brush"
end

local function questionOf(fn, room, grow, x, y, z, bx, by, bz)
	if fn == "floor" then return Vector(x, y, z + 20), Vector(x, y, z - 64) end
	if fn == "below" then return Vector(x, y, z), Vector(x, y, z - 16384) end
	if fn == "hidden" then return Vector(x, y, z + 2), Vector(x, y, z - 4) end
	if fn == "headroom" then return Vector(x, y, z), Vector(x, y, z + bx) end
	if fn == "clear" then return Vector(x, y, z), Vector(bx, by, bz) end
	if fn == "deep" then return Vector(x, y, z + NG.WATER_DEEP), Vector(x, y, z + NG.WATER_DEEP) end

	local g = grow or 0
	local top = (fn == "fits" or fn == "sweep") and 72 or NG.CROUCH_HEIGHT
	local still = fn == "fits" or fn == "fitsLow"
	if still then top = top + room end
	local from = Vector(x, y, z + (still and 0 or 1))

	return from, still and from or Vector(bx, by, bz + 1), Vector(-HALF - g, -HALF - g, STEP - g), Vector(HALF + g, HALF + g, top + g)
end

local function whatIsThere(fn, room, entities, ...)
	local x, y, z, bx, by, bz = ...

	local function look(grow)
		local from, to, mins, maxs = questionOf(fn, room, grow, x, y, z, bx, by, bz)
		local q = {start = from, endpos = to, mins = mins, maxs = maxs, mask = MASK_NPCSOLID_BRUSHONLY}
		local trace = mins and util.TraceHull or util.TraceLine
		local k = kindOf(trace(q))

		if k or entities == 0 then return k end

		q.mask = MASK_NPCSOLID
		q.filter = function(e) local o = not e:IsWorld() and NavMeshNG.Bridge.ObstacleKind(e) return o and (o ~= "glass" or entities == 2) or e:CreatedByMap() and NavMeshNG.Bridge.PropFixed(e) or false end

		return kindOf(trace(q))
	end

	local void = util.IsInWorld(Vector(x, y, z + 1)) and "" or ", out of the world"
	local k = look()

	if k then return k .. void end

	-- nothing: what is within half a unit says which rule of a touch is at stake
	k = look(0.5)

	return (k and "nothing, " .. k .. " within 0.5 u" or "nothing") .. void
end

local ASKED = {"floor", "below", "hidden", "fits", "fitsLow", "sweep", "sweepLow", "clear", "headroom", "deep"}

-- T = the engine's world, M = the map's: T answers, M is asked the same; what differs goes to K
local function checking(T, M, opt, K)
	local room, entities = opt.headroom or D.headroom or 0, opt.entities or 0

	for _, fn in ipairs(ASKED) do
		local f, g = T[fn], M[fn]
		local k = {calls = 0, wrong = 0, tiny = 0, tinyMax = 0, kinds = {}, examples = {}}
		K[fn] = k

		if f and g then
			T[fn] = function(...)
				local a, a2 = f(...)
				local b, b2 = g(...)
				k.calls = k.calls + 1

				if a == b and a2 == b2 then return a, a2 end

				if type(a) == "number" and type(b) == "number" and a2 == b2 and math.abs(a - b) <= NEAR then
					k.tiny, k.tinyMax = k.tiny + 1, math.max(k.tinyMax, math.abs(a - b))
				else
					local size = type(a) == "number" and type(b) == "number" and (math.abs(a - b) > 1 and "other height" or "height within 1 u") or string.format("trace %s, map %s", type(a) == "number" and "z" or tostring(a), type(b) == "number" and "z" or tostring(b))
					local kind = size .. "; the engine meets " .. whatIsThere(fn, room, entities, ...)
					k.wrong = k.wrong + 1
					k.kinds[kind] = (k.kinds[kind] or 0) + 1

					if k.kinds[kind] <= KEEP then
						local w = {}
						for i, v in ipairs({...}) do w[i] = string.format("%.3f", v) end
						k.examples[#k.examples + 1] = string.format("W.%s(%s): trace %s %s, map %s %s; %s", fn, table.concat(w, ", "), tostring(a), tostring(a2), tostring(b), tostring(b2), kind)
					end
				end

				return a, a2
			end
		elseif f or g then
			problem("only one of the two worlds has W.%s", fn)
		end
	end

	return T
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------
-- One generation: the options of the command navmeshng_nav_prepare generate replace, with no file read or written

local function generate(provider, K)
	navmesh.Reset()
	job:frames(2)
	collectgarbage("collect")
	collectgarbage("collect")

	local r = {provider = provider, memStart = math.Round(collectgarbage("count") / 1024, 1)}
	local world, W = NG.World, nil

	-- the world the generation really used, and in check mode the engine's with the map's beside it
	NG.World = function(opt)
		if K then
			local o = table.Copy(opt)
			o.provider = "map"
			local M = world(o)
			if M.provider ~= "map" then problem("check: no map provider: %s", tostring(M.providerWhy)) end
			r.mapWorld = M
			o = table.Copy(opt)
			o.provider = "trace"
			W = checking(world(o), M, opt, K)
		elseif provider == "mirror" then
			local o = table.Copy(opt)
			o.provider = "map"
			local M = world(o)
			if M.provider ~= "map" then problem("mirror: no map provider: %s", tostring(M.providerWhy)) end
			W = world(opt)
			local f, g = W.floor, M.floor

			W.floor = function(x, y, z)
				local a = f(x, y, z)
				local b = a and g(x, y, z)

				return b and math.abs(a - b) <= NEAR and 2 * a - b or a
			end
		else
			W = world(opt)
		end

		return W
	end

	local phase, last, since, sliceEnd, mem = {}, "start", SysTime(), 0, 0
	local opts = {provider = provider == "mirror" and "trace" or provider, replace = true, cell = NP.FINE_CELL, cap = NavMeshNG.Cvar("navmeshng_fallback_generate_cap"), updateBlocked = true, entities = A.entities, headroom = A.headroom, say = function() end}

	opts.tick = function(_, _, ph)
		local now = SysTime()

		if ph ~= last then phase[last] = (phase[last] or 0) + now - since last, since = ph, now end
		if now > sliceEnd then coroutine.yield() end
	end

	local co = coroutine.create(function() return NP.Generate(opts) end)
	local busy, worst, ok, res, why = 0, 0, nil, nil, nil

	repeat
		local t = SysTime()
		sliceEnd = t + SLICE
		ok, res, why = coroutine.resume(co)
		local took = SysTime() - t
		busy, worst = busy + took, math.max(worst, took)
		mem = math.max(mem, collectgarbage("count") / 1024)
		if coroutine.status(co) ~= "dead" then
			local p = SysTime()
			job:yield()
			since = since + SysTime() - p -- a phase is counted in work, not in frames
		end
	until coroutine.status(co) == "dead"

	NG.World = world
	if not ok then error("the generation failed (" .. tostring(provider) .. "): " .. tostring(res) .. "\n" .. debug.traceback(co), 0) end

	phase[last] = (phase[last] or 0) + SysTime() - since
	for k, v in pairs(phase) do phase[k] = math.Round(v, 2) end
	r.seconds, r.worstSlice, r.phase, r.memPeak = math.Round(busy, 2), math.Round(worst, 3), phase, math.Round(mem, 1)

	if not res then r.refused = tostring(why) problem("%s: no mesh: %s", provider, r.refused) return r end

	r.used, r.why, r.cells, r.engineTraces = res.provider, W and W.providerWhy, res.cells, W and W.traces
	if res.provider ~= opts.provider and not K then problem("asked for %s, the mesh was made with %s (%s)", provider, tostring(res.provider), tostring(r.why)) end

	local M = r.mapWorld or W
	r.mapWorld = nil

	if M and M.counts then
		local calls, asked = 0, 0
		r.counts = {}

		for fn, c in pairs(M.counts) do
			local n, q = c.calls or c[1] or 0, c.asked or c[2] or 0
			calls, asked = calls + n, asked + q
			r.counts[fn] = {n, q}
		end

		r.calls, r.asked, r.askedPercent = calls, asked, calls > 0 and math.Round(asked / calls * 100, 1) or 0
	end

	settle()

	return r, readMesh()
end

-- ---------------------------------------------------------------------------------------------------------------------------------------------------

local world = NG.World
local ok, err = pcall(function()
	if A.selftest then return selftest() end
	if not world then error("this branch has no NG.World: nothing to compare", 0) end

	if A.check then
		out.check = {}
		job:progress(0, 1, "check")
		out.run = generate("trace", out.check)

		return
	end

	out.runs, out.compare = {}, {}

	local first
	local runs = A.runs or {"trace", "map"}

	for i, provider in ipairs(runs) do
		job:progress(i - 1, #runs, provider)
		local r, M = generate(provider)
		out.runs[i] = r

		if M then
			r.areas, r.links, r.ladders, r.spots = #M.areas, M.links, #M.ladders, M.spots

			-- the areas in one number, to compare two games (a dedicated server and a client)
			local t = {}
			for k, a in ipairs(M.areas) do t[k] = name(a) .. " " .. a.attr .. " " .. #a.to end
			table.sort(t)
			r.crc = util.CRC(table.concat(t, "\n"))
			if first then out.compare[i - 1] = compare(first, M) else first = M end
		end
	end
end)

NG.World = world

local back, whyBack = pcall(giveBack)
if not back then problem("the loaded mesh was not given back: %s", tostring(whyBack)) end
if not ok then out.error = tostring(err) end

return out
