-- T01 LADDERS on a REAL map (2026-12-22), gmod-mcp lua_job, realm server. What navladder_job.lua does not look at: it compares the ladders of the mesh with what the map holds, read here by other means than
-- NL.Find (the line of each func_useableladder, its dismounts, the contents of the world).
--   1) MISSING: a func_useableladder a body can stand at both ends of (on the floor under the lower end of its line, and on a dismount or floor near the upper one) and that has no nav ladder there
--   2) GHOST: a nav ladder with no ladder in the world where it is (no line of an entity, no CONTENTS_LADDER along it)
--      HEIGHT: a nav ladder more than 24 u shorter than the ladder (d1_canals_07, 7395 2084: 3 u of 143, the wall point given to the engine was 0.03 u in the wall)
--   3) SIDE: the normal of a nav ladder points into the wall it hangs on (a body is on the side the normal shows)
--   4) ORPHAN / TWICE: after a second build, a nav ladder that no area holds, or two at one place
--   5) PATH: PathFollower:Compute with a cost function that takes ladders goes over each ladder up and down; with one that refuses ladders (-1) it goes over none
-- args: {build = false} looks at the mesh in memory (after a save and a map load), {builds = 2}, {save = true} writes maps/<map>.nav with the engine (only for a map of your own), {paths = 12}, {survey = true} = no build
-- and no path, only NL.Find against the map (a big map in a few seconds).

local opt = job.args or {}
local NP, NL, NG = NavMeshNG.NavPrep, NavMeshNG.Require("NavLadder"), NavMeshNG.Require("NavGen")
local out = {map = game.GetMap(), problems = {}, notes = {}}

local function problem(...) out.problems[#out.problems + 1] = string.format(...) end
local function note(...) out.notes[#out.notes + 1] = string.format(...) end
local function s(v) return string.format("%d %d %d", v.x, v.y, v.z) end

local W = NG.TraceWorld({entities = NavMeshNG.Cvar("navmeshng_navgen_entities"), headroom = NP.Headroom()})
local list, st

if not opt.survey and opt.build ~= false then
	for i = 1, opt.builds or 1 do
		local res, why, ended
		local started, busy = NP.Start({replace = true, cacheRead = false, cacheWrite = false}, function(r, w) res, why, ended = r, w, true end)

		if not started then return {error = busy} end

		job:wait(function() return ended end, 900)

		if not res then return {error = why or "no answer"} end

		note("build %d: %d areas in %.1f s, ladders found %s made %s unjoined %s oneWay %s, carried %s", i, res.areas, res.seconds, res.ladders and res.ladders.found, res.ladders and res.ladders.made,
			res.ladders and res.ladders.unjoined, res.ladders and res.ladders.oneWay, res.carry and res.carry.ladders and res.carry.ladders.made)

		if res.ladders and (res.ladders.oneWay or 0) > 0 then problem("%d ladders are not joined both ways", res.ladders.oneWay) end
	end
end

list, st = NL.Find(W)
out.find = {entities = st.entities, brushes = st.brushes, usable = st.usable, same = st.same, refused = st.refused, why = st.why, bspError = st.bspError}

-- what stands for a ladder of the mesh: the nav ladders in memory, or the list of NL.Find (survey)
local lads, holders, maxId = {}, {}, 0

if opt.survey then
	for _, l in ipairs(list) do
		lads[#lads + 1] = {top = Vector(l.x, l.y, l.top[3]), bottom = Vector(l.x, l.y, l.bottom[3]), n = Vector(l.nx, l.ny, 0), foot = Vector(unpack(l.bottom)), land = Vector(unpack(l.top)), kind = l.kind}
	end
else
	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, l in ipairs(a:GetLadders()) do
			local id = l:GetID()

			if not holders[id] then
				holders[id] = true
				maxId = math.max(maxId, id)
				lads[#lads + 1] = {l = l, top = l:GetTop(), bottom = l:GetBottom(), n = l:GetNormal(), low = l:GetBottomArea(), high = l:GetTopForwardArea()}
			end
		end

		if i % 500 == 0 then job:step() end
	end

	-- 4) the ladders no area holds, and those that are there twice
	local orphans = 0

	for id = 1, maxId + 200 do
		local l = navmesh.GetNavLadderByID(id)

		if l and l:IsValid() and not holders[id] then orphans = orphans + 1 end
	end

	out.orphans = orphans

	if orphans > 0 then problem("%d nav ladders that no area holds", orphans) end

	for i, a in ipairs(lads) do
		if not IsValid(a.low) or not IsValid(a.high) then problem("the ladder at %s has an end with no area", s(a.top)) end

		for j = 1, i - 1 do
			local b = lads[j]

			if a.top:Distance(b.top) < 32 and a.bottom:Distance(b.bottom) < 32 then problem("two nav ladders at %s", s(a.top)) end
		end
	end
end

out.inMesh = #lads

-- the ladders of the map, read here
local lines = {}

for _, e in ipairs(ents.FindByClass("func_useableladder")) do
	local a, b = e:LocalToWorld(e:GetInternalVariable("point0")), e:LocalToWorld(e:GetInternalVariable("point1"))

	if a.z < b.z then a, b = b, a end

	lines[#lines + 1] = {top = a, bottom = b, disabled = e:GetInternalVariable("m_bDisabled") or false, name = e:GetName(), incline = a:Distance2D(b)}
end

local dismounts = {}

for _, e in ipairs(ents.FindByClass("info_ladder_dismount")) do dismounts[#dismounts + 1] = e:GetPos() end

local function standNear(p, reach)
	for d = 0, reach, 8 do
		for a = 0, d > 0 and 315 or 0, 45 do
			local x, y = p.x + math.cos(math.rad(a)) * d, p.y + math.sin(math.rad(a)) * d
			local z = W.floor(x, y, p.z)

			if z and (W.fits(x, y, z) or W.fitsLow(x, y, z)) then
				local up = math.max(z, p.z) + 8
				local tr = util.TraceLine({start = Vector(p.x, p.y, up), endpos = Vector(x, y, up), mask = MASK_SOLID_BRUSHONLY})

				if not tr.Hit then return Vector(x, y, z) end
			end
		end
	end
end

-- 1) and 3)
out.lines = {}

for i, l in ipairs(lines) do
	local foot = standNear(l.bottom, 32)
	local top

	for _, p in ipairs(dismounts) do
		if not top and p:Distance(l.top) < 100 and p.z > l.bottom.z + 24 then top = standNear(p, 16) end
	end

	local got

	for _, a in ipairs(lads) do
		if math.abs(a.top.z - l.top.z) < 80 and math.abs(a.bottom.z - l.bottom.z) < 90 and (a.top:Distance2D(l.top) < 90 or a.top:Distance2D(l.bottom) < 90) then got = a end
	end

	out.lines[i] = string.format("%s -> %s%s%s: foot %s top %s, nav ladder %s", s(l.bottom), s(l.top), l.disabled and " DISABLED" or "", l.incline > 1 and string.format(" inclined %d u", l.incline) or "",
		foot and s(foot) or "none", top and s(top) or "none", got and (s(got.bottom) .. " -> " .. s(got.top) .. " normal " .. s(got.n)) or "NONE")

	if foot and top and not got then problem("MISSING: the ladder %s -> %s (a body stands at %s and at %s)%s", s(l.bottom), s(l.top), s(foot), s(top), l.disabled and " DISABLED by the map" or "") end

	if got then
		-- the feet of the nav ladder: under the lower end of the line
		if got.foot and got.foot:Distance2D(l.bottom) > 60 then problem("FOOT: the ladder %s -> %s has its foot at %s, %d u beside the lower end of its line", s(l.bottom), s(l.top), s(got.foot), got.foot:Distance2D(l.bottom)) end

		-- the line the climber follows is on the side of the normal
		local mid = (got.top + got.bottom) / 2
		local tr = util.TraceLine({start = mid + got.n * 2, endpos = mid - got.n * 24, mask = MASK_SOLID_BRUSHONLY})
		local land = got.land or IsValid(got.high) and got.high:GetClosestPointOnArea(l.top) or nil

		if land and top and (land - l.top):Dot(got.n) > 48 and not tr.Hit then problem("SIDE: the ladder %s -> %s faces %s but its landing is on that side", s(l.bottom), s(l.top), s(got.n)) end
	end
end

-- 2)
for _, a in ipairs(lads) do
	local real = false

	for _, l in ipairs(lines) do
		local lo, hi = math.max(a.bottom.z, l.bottom.z), math.min(a.top.z, l.top.z)

		if hi > lo and math.min(a.top:Distance2D(l.top), a.top:Distance2D(l.bottom)) < 100 then real = true end
	end

	if not real then
		for z = a.bottom.z + 4, a.top.z, 8 do
			for d = -8, 8, 1 do
				if bit.band(util.PointContents(Vector(a.top.x, a.top.y, z) + a.n * d), CONTENTS_LADDER) ~= 0 then real = true break end
			end

			if real then break end
		end
	end

	-- the engine moves the end of a nav ladder that starts in a solid to the first free height: a body sent to its bottom goes nowhere
	local want

	for _, l in ipairs(opt.survey and {} or list) do
		if Vector(l.x, l.y, 0):Distance2D(a.top) < 4 and a.top.z > l.bottom[3] and a.top.z < l.top[3] + 24 then want = l end
	end

	if want and (math.abs(a.bottom.z - want.bottom[3]) > 24 or math.abs(a.top.z - want.top[3]) > 24) then
		problem("HEIGHT: the nav ladder at %d %d goes from %d to %d, the ladder of the map from %d to %d", want.x, want.y, a.bottom.z, a.top.z, want.bottom[3], want.top[3])
	end

	if not real then problem("GHOST: nav ladder %s -> %s, no ladder there", s(a.bottom), s(a.top)) end
end

if opt.survey then return out end

-- 5) the path search
local function cost(noLadder)
	return function(area, from, ladder, _, length)
		if not IsValid(from) then return 0 end
		if IsValid(ladder) and noLadder then return -1 end

		return from:GetCostSoFar() + (IsValid(ladder) and ladder:GetLength() or length > 0 and length or area:GetCenter():Distance(from:GetCenter()))
	end
end

scripted_ents.Register({Type = "nextbot", Base = "base_nextbot", Initialize = function(e) e:SetModel("models/player/kleiner.mdl") end, RunBehaviour = function() while true do coroutine.yield() end end}, "t01_ladder_bot")

local bot

local function over(from, to, id, noLadder)
	bot:SetPos(from + Vector(0, 0, 2))
	bot.loco:SetVelocity(vector_origin)
	job:frames(12)

	local p = Path("Follow")
	local whole = p:Compute(bot, to, cost(noLadder))
	local this, any = false, 0

	for _, seg in ipairs(p:IsValid() and p:GetAllSegments() or {}) do
		if seg.ladder and seg.ladder.IsValid and seg.ladder:IsValid() then
			any = any + 1

			if seg.ladder:GetID() == id then this = true end
		end
	end

	return whole and true or false, this, any
end

local ok, err = pcall(function()
	bot = ents.Create("t01_ladder_bot")
	bot:Spawn()
	out.paths = {}
	out.up, out.down = 0, 0

	for i = 1, math.min(#lads, opt.paths or 12) do
		local a = lads[i]

		if IsValid(a.low) and IsValid(a.high) then
			local foot, top = a.low:GetClosestPointOnArea(a.bottom), a.high:GetClosestPointOnArea(a.top)
			local upWhole, up = over(foot, top, a.l:GetID())
			local downWhole, down = over(top, foot, a.l:GetID())
			local _, _, refused = over(foot, top, a.l:GetID(), true)

			if up then out.up = out.up + 1 end
			if down then out.down = out.down + 1 end

			out.paths[i] = string.format("%s -> %s: up %s %s, down %s %s", s(a.bottom), s(a.top), upWhole and "whole" or "PARTIAL", up and "over it" or "ANOTHER WAY", downWhole and "whole" or "PARTIAL", down and "over it" or "another way")

			if not upWhole then problem("PATH: no whole path up the ladder at %s", s(a.top)) end
			if not downWhole then problem("PATH: no whole path down the ladder at %s", s(a.top)) end
			if refused > 0 then problem("PATH: a cost of -1 for ladders and the path still goes over %d", refused) end
		end
	end
end)

if IsValid(bot) then bot:Remove() end
if not ok then out.error = err end

if opt.save then
	navmesh.Save()
	out.saved = true
end

return out
