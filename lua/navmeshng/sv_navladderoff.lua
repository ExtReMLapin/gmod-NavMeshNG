-- THE LADDERS THE MAP TURNS ON AND OFF (owner, 2026-12-30): a func_useableladder with StartDisabled, or that got the input Disable, cannot be climbed until the scenario sends Enable (the lower ladder of the crane of
-- d2_coast_04 comes down with its door). That is a state, not a wall: the generator makes its nav ladder and keeps the floors it leads to. While it is off, the nav ladder is taken off its two ends, so no path goes over it;
-- the areas still know it, and it is drawn without its lines. Looked at when a mesh is ready, after a map cleanup, and at each of the two inputs. IN MEMORY ONLY: a save, by anybody, sees it whole (LO.Whole).
--   LO.Refresh()                       puts every nav ladder in the state of its ladder
--   LO.Lift()                          gives everything back
--   LO.Whole(fn, ...) -> fn's answer   runs fn with all the ladders whole (NavWater.Whole goes through it)
-- Test seams: LO.State (Changed; asked = a look is due in the next frame). The switch is that of the ladders, navmeshng_navgen_ladders.

NavMeshNG = NavMeshNG or {}

local LO = NavMeshNG.NavLadderOff or {}
NavMeshNG.NavLadderOff = LO

local ID = "navmeshng_navladderoff"
local ENDS = {"BottomArea", "TopForwardArea", "TopLeftArea", "TopRightArea", "TopBehindArea"}
local BESIDE = 16 -- u: the line a climber follows is in front of its nav ladder, this far beside its middle at most
local REACH = Vector(256, 256, 256) -- the areas at the ends of a ladder are this near its line

LO.S = LO.S or {} -- {ladder, top (its place: after another mesh the number is another ladder's), ends = {[end] = {id, at}}}
LO.State = {}

function LO.State.Changed(areas)
	NavMeshNG.EmitChanged(areas)
end

local function areaOf(e)
	local a = navmesh.GetNavAreaByID(e.id)

	return IsValid(a) and a:GetCenter():DistToSqr(e.at) < 1 and a or nil
end

function LO.Lift()
	for _, m in ipairs(LO.S) do
		if m.ladder:IsValid() and m.ladder:GetTop() == m.top then
			for slot, e in pairs(m.ends) do
				local a = areaOf(e)
				if a and not IsValid(m.ladder["Get" .. slot](m.ladder)) then m.ladder["Set" .. slot](m.ladder, a) end
			end
		end
	end

	LO.S = {}
end

-- how far the line {top, bottom} is in front of a nav ladder; nil: it is not the line of that one
local function before(line, lad)
	local NL = NavMeshNG.Require("NavLadder")
	local top, bottom, n = lad:GetTop(), lad:GetBottom(), lad:GetNormal()
	local lo, hi = math.max(bottom.z, line.bottom.z), math.min(top.z, line.top.z)

	if hi - lo < math.min(top.z - bottom.z, line.top.z - line.bottom.z) / 2 then return nil end

	-- at the middle of the heights they share: both may be inclined
	local z = (lo + hi) / 2
	local function at(a, b) return b + (a - b) * ((z - b.z) / math.max(a.z - b.z, 1)) end
	local off = at(line.top, line.bottom) - at(top, bottom)
	local far, beside = math.abs(off.x * n.x + off.y * n.y), math.abs(off.x * n.y - off.y * n.x)

	return beside <= BESIDE and far <= NL.WALL_FAR + NL.CORNER and far or nil
end

-- the lines of the ladders of the map, and those of them that are off
local function linesOf()
	local NL = NavMeshNG.Require("NavLadder")
	local lines, off = {}, {}

	for _, e in ipairs(NL.Wanted() and ents.FindByClass("func_useableladder") or {}) do
		local top, bottom = NL.LineOf(e)

		if top and not NL.IsFake(e) then
			local line = {top = top, bottom = bottom, off = e:GetInternalVariable("m_bDisabled") == true}
			lines[#lines + 1] = line
			if line.off then off[#off + 1] = line end
		end
	end

	return lines, off
end

-- is the nearest line of a nav ladder off; of two at the same place, the one that is on counts
local function isOff(lad, lines)
	local mine, best = nil, math.huge

	for _, l in ipairs(lines) do
		local d = before(l, lad)
		if d and (d < best - 1 or d <= best + 1 and not l.off) then mine, best = l, d end
	end

	return mine ~= nil and mine.off
end

-- takes a nav ladder off its ends
local function take(lad)
	local m = {ladder = lad, top = lad:GetTop(), ends = {}}

	for _, slot in ipairs(ENDS) do
		local a = lad["Get" .. slot](lad)
		if IsValid(a) then m.ends[slot] = {id = a:GetID(), at = a:GetCenter()} end
	end

	for _, e in pairs(m.ends) do lad:Disconnect(areaOf(e)) end

	LO.S[#LO.S + 1] = m
end

local function put()
	local lines, off = linesOf()
	local seen = {}

	for _, line in ipairs(off) do
		local lo, hi = Vector(line.bottom), Vector(line.top)
		OrderVectors(lo, hi)

		for _, a in ipairs(navmesh.FindInBox(lo - REACH, hi + REACH)) do
			for _, lad in ipairs(a:GetLadders()) do
				if not seen[lad:GetID()] then
					seen[lad:GetID()] = true
					if isOff(lad, lines) then take(lad) end
				end
			end
		end
	end

	-- under a hatch nobody can open now (sv_navgate.lua)
	for _, lad in ipairs(NavMeshNG.NavGate.Ladders()) do
		if not seen[lad:GetID()] or not isOff(lad, lines) then take(lad) end
	end
end

function LO.Refresh()
	local NW, areas = NavMeshNG.NavWater, {}
	local wet = next(NW.S.deep) ~= nil

	local function touch()
		for _, m in ipairs(LO.S) do
			for _, e in pairs(m.ends) do areas[#areas + 1] = areaOf(e) end
		end
	end

	-- the water plans its ways out over the ladders that can be used
	if wet then NW.Lift() end

	touch()
	LO.Lift()
	put()
	touch()

	NW.S.oneWay = nil -- a ladder that is off was not seen there
	if wet then NW.Pass() end
	if #areas > 0 then LO.State.Changed(areas) end
end

function LO.Whole(fn, ...)
	if #LO.S == 0 then return fn(...) end

	LO.Lift()
	local r = {pcall(fn, ...)}
	put()

	if not r[1] then error(r[2], 0) end

	return unpack(r, 2, table.maxn(r))
end

hook.Add("NavMeshNG_MeshReady", ID, function() LO.Refresh() end)
hook.Add("NavMeshNG_GenerationStarted", ID, function() LO.Lift() end)
hook.Add("PostCleanupMap", ID, function() LO.Refresh() end)

-- the hook runs before the entity has obeyed: looked at in the next frame, once for all the inputs of this one. While the mesh is being renewed nothing is done: MeshReady comes
hook.Add("AcceptInput", ID, function(ent, input)
	if LO.State.asked or not IsValid(ent) or ent:GetClass() ~= "func_useableladder" then return end

	input = string.lower(input)

	if input ~= "enable" and input ~= "disable" then return end

	LO.State.asked = true

	timer.Simple(0, function()
		LO.State.asked = nil
		if NavMeshNG.ReadyInfo() then LO.Refresh() end
	end)
end)

return LO
