-- THE SIDE OF A LINK THROUGH EVERY ROUND TRIP (t11, 2026-12-22). A path leaves an area by the side its link is on; CNavArea:ConnectTo works the side out from the middles of the two areas, so a fall that
-- NG.ConnectBy put on the side where the edge is came back from the cache, from a .nav and from the undo of the sliver pass on another side. Everything here is compared on REAL engine areas: the
-- side and the length of each link. GLuaTest format, server realm, one frame; the live mesh is not touched. The whole real map: tests/jobs/t05_persistence_job.lua.

local NP, NR, NG, NSL
local MAP = "t11_unit_sides"
local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn
end

local function cleanUp()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- a place of its own for each case: a removed area is still there until the end of the frame
local column = 0

local function place()
	column = column + 1

	return Vector(-7000 + (column % 5) * 1400, 2000 + math.floor(column / 5) * 1400, 9000)
end

-- the areas made by the code under test are remembered (and removed at the end); navmesh.Reset is held back
local function watchEngine()
	local m = {areas = {}}
	local new = navmesh.CreateNavArea

	undo[#undo + 1] = function() for _, a in ipairs(m.areas) do if a:IsValid() then a:Remove() end end end
	stub(navmesh, "Reset", function() end)
	stub(navmesh, "CreateNavArea", function(...) local a = new(...) m.areas[#m.areas + 1] = a return a end)
	stub(NavMeshNG.Bridge, "Changed", function() end)
	stub(NavMeshNG.Require("NavBlocked"), "Ask", function() end)
	stub(NavMeshNG.Require("NavLadder"), "Find", function() return {}, {usable = 0, refused = 0, entities = 0, brushes = 0, why = {}} end)

	return m
end

-- every link between the areas of the list: "i>j side length", sorted
local function links(list)
	local index, out = {}, {}

	for i, a in ipairs(list) do index[a:GetID()] = i end

	for i, a in ipairs(list) do
		for _, l in ipairs(a:GetAdjacentAreaDistances()) do out[#out + 1] = string.format("%d>%s side %d, %.0f u", i, tostring(index[l.area:GetID()]), l.dir, l.dist) end
	end

	table.sort(out)

	return table.concat(out, "\n")
end

-- an upper floor over a lower one that runs on under it, with falls by each of its sides, a pair linked by TWO sides, two areas that touch at a corner only (ConnectTo refuses them) and plain neighbours
local function mesh(p)
	local function area(x0, y0, x1, y1, z)
		local a = navmesh.CreateNavArea(p + Vector(x0, y0, z), p + Vector(x1, y1, z))
		a:SetCorner(1, p + Vector(x1, y0, z + 3.3))

		return a
	end

	local a = {area(100, 100, 200, 160, 200), area(0, 0, 400, 300, 0), area(200, 100, 260, 160, 200), area(260, 160, 300, 220, 200), area(120, 160, 180, 190, 200)}

	for d = 1, 4 do NG.ConnectBy(a[({1, 3, 4, 5})[d]], a[2], d) end

	NG.ConnectBy(a[1], a[2], 3) -- a second side for the same pair
	NG.ConnectBy(a[3], a[4], 3)
	a[1]:ConnectTo(a[3])
	a[3]:ConnectTo(a[1])
	a[1]:ConnectTo(a[5])

	return a
end

local function since(m, n)
	local list = {}

	for i = n + 1, #m.areas do list[#list + 1] = m.areas[i] end

	return list
end

-- fn(old areas) makes the mesh again; the links of the areas it made are the same
local function same(fn)
	local m = watchEngine()
	local old = mesh(place())
	local n, first = #m.areas, links(old)
	expect(first).to.contain("1>2 side 1,")
	expect(first).to.contain("1>2 side 2,")
	expect(#string.Explode("\n", first)).to.equal(9)
	stub(navmesh, "GetAllNavAreas", function() local l = since(m, n) return #l > 0 and l or old end)
	stub(navmesh, "GetNavAreaCount", function() return #since(m, n) end)
	fn(old)
	local new = since(m, n)
	expect(#new).to.equal(#old)
	expect(links(new)).to.equal(first)
end

local function sig() return NP.CacheSig({map = MAP, bsp = 4242, cell = 13}) end

local function cached()
	undo[#undo + 1] = function() file.Delete(NP.CachePath(MAP)) end
	expect(NP.SaveCache(sig())).to.equal(NP.CachePath(MAP))
end

-- the bytes of a version 16 .nav with these engine areas, their links by side as CNavArea::Save writes them
local function navBytes(list)
	local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
	local function u32(n) return u16(n % 65536) .. u16(math.floor(n / 65536)) end

	local function f32(x)
		if x == 0 then return "\0\0\0\0" end

		local m, e = math.frexp(math.abs(x))
		local man, E = math.floor((m * 2 - 1) * 8388608 + 0.5), e + 126

		return u16(man % 65536) .. string.char(math.floor(man / 65536) % 128 + (E % 2) * 128, (x < 0 and 128 or 0) + math.floor(E / 2))
	end

	local s = {u32(0xFEEDFACE), u32(16), u32(0), u32(4242), "\1", u16(0), "\0", u32(#list)}

	for _, a in ipairs(list) do
		local nw, se = a:GetCorner(0), a:GetCorner(2)
		s[#s + 1] = u32(a:GetID()) .. u32(0) .. f32(nw.x) .. f32(nw.y) .. f32(nw.z) .. f32(se.x) .. f32(se.y) .. f32(se.z) .. f32(a:GetCorner(1).z) .. f32(a:GetCorner(3).z)

		for d = 0, 3 do
			local to = a:GetAdjacentAreasAtSide(d)
			s[#s + 1] = u32(#to)

			for _, b in ipairs(to) do s[#s + 1] = u32(b:GetID()) end
		end

		s[#s + 1] = "\0" .. u32(0) .. u16(0) .. u32(0) .. u32(0) .. string.rep("\0", 24) .. u32(0) .. u32(0) -- no spot, encounter path, place, ladder; the times and the light; nothing visible
	end

	return table.concat(s) .. u32(0)
end

return ({
	groupName = "t11: the side and the length of every link survive the cache, the snapshot, the .nav and the undo (server)",
	beforeEach = function()
		NP, NR, NG, NSL = NavMeshNG.NavPrep, NavMeshNG.NavRead, NavMeshNG.Require("NavGen"), NavMeshNG.NavSliver
	end,
	afterEach = cleanUp,
	cases = {
		{
			name = "the cache read by `generate replace` (NP.SaveCache, NP.ReadCache, NP.GenerateFromCache)",
			func = function()
				same(function()
					cached()
					local snap, why = NP.ReadCache(sig())
					expect(why).to.beNil()
					NP.GenerateFromCache({replace = true, hiding = false, carry = false}, snap)
				end)
			end
		},
		{
			name = "the cache of the map start (NP.LoadCache)",
			func = function()
				same(function()
					stub(NavMeshNG.Require("NavHiding"), "Schedule", function() end)
					cached()
					expect(NP.LoadCache(sig())).to.equal(5)
				end)
			end
		},
		{
			name = "the snapshot file of NP.Save, read back with NP.DecodeSnapshot and laid down",
			func = function()
				same(function()
					stub(game, "GetMap", function() return MAP end)
					undo[#undo + 1] = function() file.Delete(NP.SavePath(MAP)) file.Delete((string.gsub(NP.SavePath(MAP), "%.json$", "_old.json"))) end
					local path, n = NP.Save()
					expect(n).to.equal(5)
					NP.ApplySnapshot(NP.DecodeSnapshot(util.JSONToTable(file.Read(path, "DATA"))), {hiding = false})
				end)
			end
		},
		{
			name = "a .nav (NR.Parse, NR.Rebuild): the side is the list of the file the link is in; a link by a corner, that ConnectTo refuses, is made too",
			func = function()
				same(function(old)
					local file_, why = NR.Parse(navBytes(old))
					expect(why).to.beNil()
					local res = NR.Rebuild(file_, {keepBlocked = true})
					expect(res.links).to.equal(9)
					expect(res.unlinked).to.equal(0)
				end)
			end
		},
		{
			name = "a cache and a snapshot written before the sides were kept still load: every link is there, on the side the engine chooses",
			func = function()
				local m = watchEngine()
				local p = place()
				local box = {p.x, p.y, p.z, p.x + 50, p.y, p.z, p.x + 50, p.y + 50, p.z, p.x, p.y + 50, p.z}
				local box2 = {}

				for k = 1, 12 do box2[k] = box[k] + (k % 3 == 1 and 50 or 0) end

				local snap = {areas = {{id = 7, c = box, to = {8}}, {id = 8, c = box2, to = {7}}}}
				local t = util.JSONToTable(util.TableToJSON(NP.EncodeCache(snap, sig())))
				t.packed.sides = nil
				local P = t.packed
				t.sum = util.CRC(P.ids .. "|" .. P.corners .. "|" .. P.links .. "|" .. P.attrs .. "|" .. P.jumps) -- the check sum as it was
				local got, why = NP.CheckCache(t, sig())
				expect(why).to.beNil()
				local e = NP.EncodeSnapshot(snap, {map = MAP, bspSize = 1})
				e.sides = nil
				local text = NP.TextSnapshot(e)
				text.sides = nil

				for _, s in ipairs({got, NP.DecodeSnapshot(e), NP.DecodeSnapshot(text)}) do
					local n = #m.areas
					NP.ApplySnapshot(s, {hiding = false})
					expect(links(since(m, n))).to.equal("1>2 side 1, 50 u\n2>1 side 3, 50 u")
				end
			end
		},
		{
			name = "a cache whose sides were edited or cut is refused (check sum)",
			func = function()
				watchEngine()
				local old = mesh(place())
				stub(navmesh, "GetAllNavAreas", function() return old end)
				local t = NP.EncodeCache(NP.Snapshot(), sig())
				expect(isstring(t.packed.sides)).to.beTrue()
				t.packed.sides = "0" .. t.packed.sides
				local snap, why = NP.CheckCache(t, sig())
				expect(snap).to.beNil()
				expect(why).to.equal("check sum")
			end
		},
		{
			name = "the sliver pass: a link on two sides is cut whole, and navmeshng_navsliver_undo gives each link back on its side, with its length",
			func = function()
				watchEngine()
				local old = mesh(place())
				local first = links(old)
				undo[#undo + 1] = function() NSL.Reset() end
				NSL.Reset()
				stub(NavMeshNG, "Host", nil)
				stub(NSL.State, "Areas", function() return old end)
				stub(NSL.State, "Busy", function() return false end)
				stub(NSL.State, "Repairing", function() return false end)
				stub(NSL.State, "Print", function() end)
				stub(NSL, "PlanMesh", function() return {isolate = {}, precise = {}, perch = {{1, 2}, {3, 2}, {3, 4}}, steep = {{4, 2}}, stats = {isolate = 0, precise = 0, perch = 3, steep = 1}} end)
				expect(NSL.Run({}).removed).to.equal(4)
				expect(old[1]:IsConnected(old[2])).to.beFalse()
				expect(#string.Explode("\n", links(old))).to.equal(4)
				expect(NSL.Undo()).to.equal(4)
				expect(links(old)).to.equal(first)
			end
		}
	}
})
