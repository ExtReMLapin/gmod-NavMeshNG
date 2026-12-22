-- PERSISTENCE ON A REAL MAP (t05, 2026-12-22), gmod-mcp lua_job, realm server: is a mesh THE SAME after each of its round trips? Every area (by its corners: ids change), its attributes, place and hiding
-- spots, every link in its direction with the side it leaves by (and its length, which a file does not hold), every ladder (ends, width, side, the area of each slot, the up and down lists of the areas) is compared, not counted. args.steps, in the order given:
--   build    a fresh generation in place of the loaded mesh, its cache written          note     the mesh in memory is the reference, also in data/navmeshng_t05/<map>.txt (it survives a map load)
--   cache    generate replace, that must read the cache                                 file     maps/<map>.nav parsed (NR.Parse)
--   restore  maps/<map>.nav parsed and rebuilt in memory (NR.Rebuild)                   live     the mesh in memory as it is (after a map load: what the engine read)
--   load     navmesh.Load() of maps/<map>.nav                                           save     navmeshng_nav_save confirm: WRITES maps/<map>.nav, only when args.write is the name of the loaded map
--   decorate a place, an AVOID mark, a one-way link and a hiding spot added by hand on one area in ten
-- Use save on a COPY of a map. Each comparison gives {missing, extra, changed} per kind (0 everywhere = identical) and a few samples. Without a reference in memory the one on disk is read.

local opt = job.args or {}
local NP, NR, NS, HD = NavMeshNG.NavPrep, NavMeshNG.NavRead, NavMeshNG.NavSave, NavMeshNG.Require("NavHiding")
local MAP = game.GetMap()
local FILE, REF = "maps/" .. MAP .. ".nav", "navmeshng_t05/" .. MAP .. ".txt"
local out = {map = MAP, steps = {}}
local DIR = {[0] = "0 -1", "1 0", "0 1", "-1 0"}

local function num(x) return string.format("%.1f", math.Round(x, 1) + 0) end

local function at(x, y, z) return num(x) .. " " .. num(y) .. " " .. num(z) end

local function cornerKey(c) return util.CRC(table.concat(c, " ")) .. "@" .. at((tonumber(c[1]) + tonumber(c[7])) / 2, (tonumber(c[2]) + tonumber(c[8])) / 2, tonumber(c[3])) end

local function describe(attr, place, spots)
	table.sort(spots)

	return attr .. "|" .. place .. "|" .. table.concat(spots, ";")
end

local function live()
	local F, key = {areas = {}, links = {}, lengths = {}, ladders = {}, lists = {}}, {}
	local all, lads = navmesh.GetAllNavAreas(), {}

	for i, a in ipairs(all) do
		local c = {}

		for k = 0, 3 do local p = a:GetCorner(k) c[#c + 1], c[#c + 2], c[#c + 3] = num(p.x), num(p.y), num(p.z) end

		key[a:GetID()] = cornerKey(c)
		local spots = {}

		for _, f in ipairs({1, 2, 4, 8}) do for _, p in ipairs(a:GetHidingSpots(f)) do spots[#spots + 1] = f .. ":" .. at(p.x, p.y, p.z) end end

		F.areas[key[a:GetID()]] = describe(a:GetAttributes(), a:GetPlace() or "", spots)
		if i % 64 == 0 then job:step() end
	end

	for i, a in ipairs(all) do
		local mine = key[a:GetID()]

		for _, l in ipairs(a:GetAdjacentAreaDistances()) do
			local k = mine .. " > " .. key[l.area:GetID()]
			F.links[k] = (F.links[k] or "") .. "side " .. l.dir .. " "
			F.lengths[k .. " " .. l.dir] = string.format("%.0f", l.dist)
		end

		for side = 0, 1 do
			for _, l in ipairs(a:GetLaddersAtSide(side)) do
				local e = lads[l:GetID()] or {l = l, [0] = {}, [1] = {}}
				lads[l:GetID()] = e
				e[side][#e[side] + 1] = mine
			end
		end

		if i % 64 == 0 then job:step() end
	end

	for _, e in pairs(lads) do
		local l = e.l
		local t, b, n = l:GetTop(), l:GetBottom(), l:GetNormal()
		local slots = {}

		for k, get in ipairs({"GetTopForwardArea", "GetTopLeftArea", "GetTopRightArea", "GetTopBehindArea", "GetBottomArea"}) do
			local a = l[get](l)
			slots[k] = IsValid(a) and key[a:GetID()] or "-"
		end

		local id = at(t.x, t.y, t.z) .. " / " .. at(b.x, b.y, b.z)
		table.sort(e[0])
		table.sort(e[1])
		F.ladders[id] = num(l:GetWidth()) .. "|" .. (math.Round(n.x) + 0) .. " " .. (math.Round(n.y) + 0) .. "|" .. table.concat(slots, ",")
		F.lists[id] = "up " .. table.concat(e[0], ",") .. " down " .. table.concat(e[1], ",")
	end

	return F
end

local function parsed(mesh)
	local F, key = {areas = {}, links = {}, ladders = {}}, {}

	for i, a in ipairs(mesh.areas) do
		local c = {num(a.nw[1]), num(a.nw[2]), num(a.nw[3]), num(a.se[1]), num(a.nw[2]), num(a.neZ), num(a.se[1]), num(a.se[2]), num(a.se[3]), num(a.nw[1]), num(a.se[2]), num(a.swZ)}
		key[a.id] = cornerKey(c)
		local spots = {}

		for _, s in ipairs(a.spots) do
			for _, f in ipairs({1, 2, 4, 8}) do if bit.band(s[4], f) ~= 0 then spots[#spots + 1] = f .. ":" .. at(s[1], s[2], s[3]) end end
		end

		F.areas[key[a.id]] = describe(a.attr, mesh.places[a.place] or "", spots)
		if i % 64 == 0 then job:step() end
	end

	for _, a in ipairs(mesh.areas) do
		for n, id in ipairs(a.out) do
			local k = key[a.id] .. " > " .. tostring(key[id])
			F.links[k] = (F.links[k] or "") .. "side " .. a.side[n] .. " "
		end
	end

	for _, l in ipairs(mesh.ladders) do
		local slots = {}

		for k = 1, 5 do slots[k] = key[l.slots[k]] or "-" end

		F.ladders[at(l.top[1], l.top[2], l.top[3]) .. " / " .. at(l.bottom[1], l.bottom[2], l.bottom[3])] = num(l.width) .. "|" .. DIR[l.dir] .. "|" .. table.concat(slots, ",")
	end

	return F
end

local KINDS = {"areas", "links", "lengths", "ladders", "lists"}

local function write(F)
	local lines = {}

	for _, kind in ipairs(KINDS) do for k, v in pairs(F[kind]) do lines[#lines + 1] = kind .. "\t" .. k .. "\t" .. v end end

	file.CreateDir("navmeshng_t05")
	file.Write(REF, table.concat(lines, "\n"))
end

local function read()
	local text = file.Read(REF, "DATA")

	if not text then return nil end

	local F = {areas = {}, links = {}, lengths = {}, ladders = {}, lists = {}}

	for _, l in ipairs(string.Explode("\n", text)) do
		local p = string.Explode("\t", l)
		F[p[1]][p[2]] = p[3]
	end

	return F
end

local ref

local function against(F)
	ref = ref or read()

	if not ref then return {error = "no reference: put the step note first"} end

	local r = {same = true}

	for _, kind in ipairs(KINDS) do
		if F[kind] then
			local n, d = 0, {missing = 0, extra = 0, changed = 0, samples = {}}

			local function add(what, k, a, b)
				d[what] = d[what] + 1
				r.same = false
				if #d.samples < 4 then d.samples[#d.samples + 1] = what .. " " .. k .. (a and (": " .. a .. " -> " .. b) or "") end
			end

			for k, v in pairs(ref[kind]) do
				n = n + 1

				if F[kind][k] == nil then add("missing", k) elseif F[kind][k] ~= v then add("changed", k, v, F[kind][k]) end
			end

			for k, v in pairs(F[kind]) do if ref[kind][k] == nil then add("extra", k, "", v) end end

			d.reference = n
			r[kind] = d
		end
	end

	return r
end

local function idle()
	job:frames(5)
	job:wait(function() return not NP.Busy() and not HD.Busy() end, 900)
	job:frames(5)
end

local function generate(cached)
	local res, why, ended
	local ok, busy = NP.Start({cell = NavMeshNG.Cvar("navmeshng_fallback_generate_cell"), replace = true, updateBlocked = true, cacheRead = cached, cacheWrite = true}, function(a, b) res, why, ended = a, b, true end)

	if not ok then error(busy, 0) end

	job:wait(function() return ended end, 900)

	if not res then error(why or "no answer", 0) end

	idle()

	return {areas = res.areas, fromCache = res.fromCache or false, miss = NP.cacheMiss, seconds = math.Round(res.seconds, 1), ladders = res.ladders and res.ladders.made, carry = res.carry, cacheSaved = res.cacheSaved, cacheError = res.cacheSaveError}
end

local function bytes()
	local mesh, why = NR.Parse(file.Read(FILE, "MOD"))

	if not mesh then error(why, 0) end

	return mesh
end

local STEPS = {
	build = function() return generate(false) end,
	cache = function() local r = generate(true) r.against = against(live()) return r end,
	note = function() ref = live() write(ref) return {areas = table.Count(ref.areas), links = table.Count(ref.links), ladders = table.Count(ref.ladders), engineAreas = navmesh.GetNavAreaCount()} end,
	live = function() return {against = against(live())} end,
	file = function() return {against = against(parsed(bytes()))} end,
	restore = function()
		local r = NR.Rebuild(bytes(), {waitFrame = function() job:yield() end, yield = function() job:step() end})
		idle()
		r.against = against(live())

		return r
	end,
	load = function() navmesh.Load() idle() return {against = against(live())} end,
	save = function()
		if opt.write ~= MAP then return {error = "args.write must be " .. MAP} end

		return {lines = NS.Command(NULL, "save", {"confirm"})}
	end,
	decorate = function()
		local list = navmesh.GetAllNavAreas()
		local n = {places = 0, marks = 0, oneWay = 0, spots = 0}

		for i = 1, #list, 10 do
			local a = list[i]
			a:SetPlace(({[0] = "Kitchen", "Bridge", "Roof"})[i % 3]) -- names the engine knows: SetPlace ignores any other
			a:AddAttributes(128)
			a:AddHidingSpot(a:GetCenter(), 8)
			n.places, n.marks, n.spots = n.places + 1, n.marks + 1, n.spots + 1
			local b = a:GetAdjacentAreas()[1]

			if b and b:IsConnected(a) then b:Disconnect(a) n.oneWay = n.oneWay + 1 end
		end

		return n
	end
}

idle()

for i, name in ipairs(opt.steps or {"note"}) do
	local t0 = SysTime()
	local ok, r = pcall(STEPS[name] or function() error("no such step", 0) end)
	r = ok and r or {error = tostring(r)}
	r.step, r.took = name, math.Round(SysTime() - t0, 1)
	out.steps[i] = r
	job:report(name)
end

return out
