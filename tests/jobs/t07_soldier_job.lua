-- T07 (2026-12-22): the SAME map generated with the real soldier addon and without him, in one server (merged mount, see tests/sv_t07_soldier_bridge_test.lua). gmod-mcp lua_job, realm server.
-- NOTHING is saved, but the mesh in memory is replaced: use a map of your own. Variants: "with" (the soldier there), "without" (NavMeshNG.Host hidden).
-- For each: areas, links, ladders (none twice, each joined at both ends), and how many areas and
-- links are not in the first variant. args: {variants = {...}, ids = true (are the numbers of the ladders used again after a reset?)}

local opt = job.args or {}
local NP, NL = NavMeshNG.NavPrep, NavMeshNG.Require("NavLadder")
local host = NavMeshNG.Host
local out = {map = game.GetMap(), soldier = GSOL ~= nil and GSOL.NavObstacle ~= nil and host ~= nil, variants = {}, problems = {}}

if not out.soldier then return {error = "the soldier addon is not loaded"} end

local function problem(...) out.problems[#out.problems + 1] = string.format(...) end

local setup = {
	with = function() end,
	without = function() NavMeshNG.Host = nil end
}

local function restore() NavMeshNG.Host = host end

-- every area by its corners and its attributes, every link by its two areas
local function read()
	local areas, links, key, lads, nl = {}, {}, {}, {}, 0
	local all = navmesh.GetAllNavAreas()

	for i, a in ipairs(all) do
		local s = {}

		for k = 0, 3 do
			local p = a:GetCorner(k)
			s[#s + 1] = string.format("%.0f %.0f %.0f", p.x, p.y, p.z)
		end

		local id = table.concat(s, ",")
		key[a:GetID()] = id
		areas[id] = a:GetCenter()

		for _, l in ipairs(a:GetLadders()) do lads[l:GetID()] = l end

		if i % 200 == 0 then job:step() end
	end

	for i, a in ipairs(all) do
		for _, n in ipairs(a:GetAdjacentAreas()) do
			links[util.CRC(key[a:GetID()] .. ">" .. key[n:GetID()])] = {a:GetCenter(), n:GetCenter()}
			nl = nl + 1
		end

		if i % 100 == 0 then job:step() end
	end

	return {areas = areas, links = links, n = #all, nl = nl, lads = lads}
end

local function minus(a, b)
	local n, sample = 0, {}

	for k, v in pairs(a) do
		if b[k] == nil then
			n = n + 1

			if #sample < 6 then sample[#sample + 1] = istable(v) and tostring(v[1]) .. " > " .. tostring(v[2]) or tostring(v) end
		end
	end

	return {n = n, sample = sample}
end

local first

local function variant(name)
	setup[name]()
	local res, why, ended
	local spec = NP.CollectSpec({})
	local started, busy = NP.Start({replace = true, carry = false, hiding = false, cell = opt.cell}, function(r, w) res, why, ended = r, w, true end)

	if not started then restore() problem("%s: %s", name, tostring(busy)) return end

	job:wait(function() return ended end, 900)
	restore()

	if not res then problem("%s: %s", name, tostring(why)) return end

	local m = read()
	local v = {areas = m.n, links = m.nl, seconds = res.seconds, nodes = #spec.nodes, ladders = res.ladders, inMesh = table.Count(m.lads)}
	local list = {}

	for id, l in pairs(m.lads) do
		if not (IsValid(l:GetBottomArea()) and IsValid(l:GetTopForwardArea())) then problem("%s: ladder %d has an end with no area", name, id) end

		for _, o in ipairs(list) do
			if o:GetTop():Distance2D(l:GetTop()) < 48 and math.min(o:GetTop().z, l:GetTop().z) - math.max(o:GetBottom().z, l:GetBottom().z) > 24 and o:GetNormal():Dot(l:GetNormal()) > 0.5 then problem("%s: ladders %d and %d are the same one, top %s", name, o:GetID(), id, tostring(l:GetTop())) end
		end

		list[#list + 1] = l

		if host.Cvar("gsol_ladders") == 1 and name == "with" then
			local r = GSOL.Ladder.Route(l, "up")

			if r[#r]:Distance(l:GetTop()) > 160 then problem("%s: the soldier's climb of ladder %d ends %.0f u from its top", name, id, r[#r]:Distance(l:GetTop())) end
		end
	end

	if first then
		v.notInFirst, v.missing = minus(m.areas, first.areas), minus(first.areas, m.areas)
		v.linksNotInFirst, v.linksMissing = minus(m.links, first.links), minus(first.links, m.links)
	end

	first = first or m
	out.variants[name] = v
end

local ok, err = pcall(function()
	for _, name in ipairs(opt.variants or {"with", "without"}) do variant(name) end

	if opt.ids then
		local function id()
			local l = NL.Create(Vector(0, 0, 9100), Vector(0, 0, 9000), 32, Vector(1, 0, 0))
			local n = l:GetID()
			l:Remove()

			return n
		end

		out.ids = {before = id()}
		out.ids.again = id()
		navmesh.Reset()
		out.ids.afterReset = id()
	end
end)

restore()
GSOL.Nav.Changed("t07 job")

if not ok then out.error = tostring(err) end

return out
