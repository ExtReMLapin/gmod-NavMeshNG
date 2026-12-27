-- WHAT IS MADE FROM WHAT, AND WITH WHICH VERSION (owner, 2026-12-27; lua/navmeshng/sv_navparts.lua): each thing this addon computes and keeps has its own version. An update of one makes that one again, and what
-- depends on it, never what it depends on. GLuaTest format, server realm, one frame: made-up trees, a few areas high above the map, a made-up disk for the start of the map.

local PT, NL, NB, NP, NS, NSV
local undo = {}

local function stub(tbl, key, value)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = value
end

local function words(list) return table.concat(list, " ") end

-- two areas 200 u apart in height, far over the map, and the ladder between them as NL.Find gives it. A place of its own for each case: an area is removed at the end of the frame
local X, Z = -9000, 10400

local function scene()
	X = X + 700

	local x = X
	local low, high = navmesh.CreateNavArea(Vector(x, 9000, Z), Vector(x + 200, 9200, Z)), navmesh.CreateNavArea(Vector(x + 210, 9000, Z + 200), Vector(x + 310, 9200, Z + 200))
	undo[#undo + 1] = function()
		for _, a in ipairs({low, high}) do
			for _, l in ipairs(a:GetLadders()) do if l:IsValid() then l:Remove() end end

			a:Remove()
		end
	end

	local l = {kind = "entity", x = x + 205, y = 9100, nx = -1, ny = 0, width = 32, sx = x + 187, sy = 9100, bottom = {x + 187, 9100, Z}, top = {x + 230, 9100, Z + 200}}

	return l, low, high
end

-- a nav ladder of an older version, joined to both areas
local function placed(x, y, nx, ny, low, high)
	local lad = NL.Create(Vector(x, y, Z + 200), Vector(x, y, Z), 32, Vector(nx, ny, 0))
	NL.Join(lad, low, high)

	return lad
end

local function alone(area)
	local list = area:GetLadders()
	expect(#list).to.equal(1)

	return list[1]
end

-- the start of a map whose mesh is one of ours that is kept. o.parts: what its record says; o.ladders: the answer of the pass
local function start(o)
	local log = {}
	stub(NB, "ranFor", nil)
	stub(NB, "last", nil)
	stub(NavMeshNG, "EmitReady", function(source) log[#log + 1] = "ready:" .. source end)
	stub(PT, "Renewed", function(name) log[#log + 1] = "renewed:" .. name end)

	local W = {
		map = function() return "navparts_unit" end, busy = function() return o.busy or false end, liveAreas = function() return 5 end, readState = function() return {} end, writeState = function() end, announce = function() end,
		cvar = function(name) return name == "navmeshng_navboot_save" and (o.save or 1) or 1 end,
		say = function(text) log.said = (log.said or "") .. text .. "\n" end,
		verify = function() return {verdict = "ours_saved", action = "keep", reason = "test", ours = o.ours ~= false, gen = NP.GEN_VERSION, sha256 = "aa", parts = o.parts} end,
		ladders = function() log[#log + 1] = "ladders" if o.fails then error("boom of the pass") end return o.ladders end,
		stairs = function(done) log[#log + 1] = "stairs" if done then done(not o.stairsFail) end end,
		save = function() log[#log + 1] = "save" log.parts = NB.last.parts return true, {} end,
		note = function(sha, parts) log[#log + 1] = "note:" .. sha log.parts = parts end
	}

	expect(NB.Run(W).act).to.equal("keep")

	return words(log), log
end

return ({
	groupName = "NavMeshNG versions: each part its own, and what depends on it (server)",
	beforeAll = function()
		PT, NL, NB, NP, NS, NSV = NavMeshNG.NavParts, NavMeshNG.Require("NavLadder"), NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavSave
	end,
	beforeEach = function() expect(PT).to.exist() end,
	afterEach = function()
		for i = #undo, 1, -1 do undo[i]() end

		undo = {}
	end,
	cases = {
		{
			name = "the parts of this addon: each has a version, the tree has no circle and no unknown name, and the versions the code reads are those of the list",
			func = function()
				local ok, why = PT.Check()
				expect(why).to.beNil()
				expect(ok).to.beTrue()

				for _, name in ipairs({"mesh", "ladders", "zones", "rooms"}) do expect(PT.LIST[name].version >= 1).to.beTrue() end

				expect(NP.GEN_VERSION).to.equal(PT.LIST.mesh.version)
				expect(NP.GEN_OLDEST).to.equal(PT.LIST.mesh.oldest)
				expect(NavMeshNG.ZonesServer.RULE).to.equal(PT.LIST.zones.version)
				expect(NavMeshNG.RoomsServer.RULE).to.equal(PT.LIST.rooms.version)
				expect(words(PT.Dependents("ladders"))).to.equal("rooms")
				expect(words(PT.Dependents("rooms"))).to.equal("")
				expect(table.HasValue(PT.Dependents("mesh"), "zones")).to.beTrue()
			end
		},
		{
			name = "Check: a circle, also a long one or a part that needs itself, and a part that is not in the list are found, with the names",
			func = function()
				local function part(...) return {version = 1, needs = {...}} end

				for _, list in ipairs({{a = part("a")}, {a = part("b"), b = part("a")}, {top = part(), a = part("top", "c"), b = part("a"), c = part("b")}}) do
					local ok, why = PT.Check(list)
					expect(ok).to.beFalse()
					expect(why).to.contain("circle")
					expect(why).to.contain("a")
				end

				local ok, why = PT.Check({a = part("ghost")})
				expect(ok).to.beFalse()
				expect(why).to.contain("ghost")
			end
		},
		{
			name = "Dependents: two ways to one part (a Y, a diamond) give it once, and always after what it is made from",
			func = function()
				local list = {
					rooms = {version = 1, needs = {"zones", "ladders"}}, zones = {version = 1, needs = {"mesh"}}, mesh = {version = 1, needs = {}}, ladders = {version = 1, needs = {"mesh"}},
					roads = {version = 1, needs = {"rooms", "mesh"}}, apart = {version = 1, needs = {}}
				}
				expect((PT.Check(list))).to.beTrue()

				local all = PT.Dependents("mesh", list)
				local at = {}

				for i, name in ipairs(all) do
					expect(at[name]).to.beNil()
					at[name] = i
				end

				expect(#all).to.equal(4)
				expect(at.rooms > at.zones and at.rooms > at.ladders and at.roads > at.rooms).to.beTrue()
				expect(words(PT.Dependents("ladders", list))).to.equal("rooms roads")
			end
		},
		{
			name = "Old: under the oldest version kept, which is the version itself when nothing else is said; no version noted is older than all",
			func = function()
				local list = {mesh = {version = 9, oldest = 7, needs = {}}, zones = {version = 3, needs = {}}}
				expect(PT.Old("mesh", 6, list)).to.beTrue()
				expect(PT.Old("mesh", 7, list)).to.beFalse()
				expect(PT.Old("zones", 2, list)).to.beTrue()
				expect(PT.Old("zones", 3, list)).to.beFalse()
				expect(PT.Old("zones", 4, list)).to.beFalse() -- a newer addon was here: not worse
				expect(PT.Old("zones", nil, list)).to.beTrue()
				expect(PT.Old("mesh", nil, list)).to.beTrue()
			end
		},
		{
			name = "Renewed: what depends on the part drops its result, in order; the part itself and what it is made from do not; one that raises does not stop the others",
			func = function()
				local dropped = {}
				stub(PT, "LIST", {mesh = {version = 1, needs = {}}, ladders = {version = 1, needs = {"mesh"}}, rooms = {version = 1, needs = {"ladders"}}, roads = {version = 1, needs = {"rooms"}}, zones = {version = 1, needs = {"mesh"}}})
				stub(PT, "drops", {})
				stub(NavMeshNG, "ReportHookError", function(text) dropped.err = text end)

				for _, name in ipairs({"mesh", "ladders", "zones", "roads"}) do PT.OnRenewed(name, function() dropped[#dropped + 1] = name end) end

				PT.OnRenewed("rooms", function() error("boom of the rooms") end)
				PT.Renewed("ladders")
				expect(words(dropped)).to.equal("roads")
				expect(dropped.err).to.contain("boom of the rooms")
			end
		},
		{
			name = "new ladders on a kept mesh: the file of the rooms goes at once (a map change before they are computed would keep it); a generated mesh too; a mesh read from its file does not touch it",
			func = function()
				local S = NavMeshNG.RoomsServer
				local gone = {}
				stub(S, "Forget", function(path) gone[#gone + 1] = path end)
				stub(S, "Drop", function() end)
				stub(S, "Start", function() return false end)
				stub(NavMeshNG.ZonesServer, "Start", function() end)
				stub(NL, "TellLandings", function() end)
				stub(NavMeshNG.NavShow or {}, "MeshChanged", function() end)
				PT.Renewed("ladders")
				expect(#gone).to.equal(1)
				expect(gone[1]).to.contain("navmeshng_rooms/")

				local ready = NavMeshNG.ReadyInfo()
				local emit = NavMeshNG.Emit
				undo[#undo + 1] = function()
					if not ready then return NavMeshNG.ForgetReady() end

					NavMeshNG.Emit = function() end -- what was ready before the test, noted again without telling anybody
					NavMeshNG.EmitReady(ready.source, ready.ours, ready.areas)
					NavMeshNG.Emit = emit
				end
				NavMeshNG.EmitReady("loaded", true, 5)
				expect(#gone).to.equal(1)
				NavMeshNG.EmitReady("generated", true, 5)
				expect(#gone).to.equal(2)
			end
		},
		{
			name = "Refresh (engine): a ladder an older version placed on another side is made again at its place, joined to the same areas, and the old one is in no list of an area",
			func = function()
				local l, low, high = scene()
				local old = placed(l.sx, 9100 - 41, 0, 1, low, high)
				local id = old:GetID()
				local st = NL.Refresh({list = {l}, ladders = {old}})
				expect(st.made).to.equal(1)
				expect(st.changed).to.equal(1)
				expect(old:IsValid() and alone(low):GetID() == id).to.beFalse()
				expect(alone(low):GetID()).to.equal(alone(high):GetID())
				expect(alone(low):GetNormal()).to.equal(Vector(-1, 0, 0))
				expect(alone(low):GetTop():Distance2D(Vector(l.x, l.y, 0)) < 1.5).to.beTrue()

				-- the second time there is nothing to do
				st = NL.Refresh({list = {l}, ladders = {alone(low)}})
				expect(st.changed).to.equal(0)
				expect(st.same).to.equal(1)
			end
		},
		{
			name = "Refresh (engine): a ladder that cannot be joined at its new place keeps the old one; one of the mapper that the map does not list stays; two side by side do not take each other's",
			func = function()
				local l, low, high = scene()
				local old = placed(l.sx, 9100 - 41, 0, 1, low, high)
				local lost = table.Copy(l)
				lost.top = {l.top[1] + 400, 9100, Z + 200} -- no area there
				local st = NL.Refresh({list = {lost}, ladders = {old}})
				expect(st.unjoined).to.equal(1)
				expect(st.changed).to.equal(0)
				expect(alone(low):GetID()).to.equal(old:GetID())

				-- the mapper's, 80 u beside the line
				local other = placed(l.x, 9180, -1, 0, low, high)
				st = NL.Refresh({list = {l}, ladders = {old, other}})
				expect(st.changed).to.equal(1)
				expect(#low:GetLadders()).to.equal(2)
				expect(other:IsValid()).to.beTrue()

				-- a second one 40 u beside the first, both at their place but one
				local a, lowA, highA = scene()
				local b = table.Copy(a)
				b.y, b.sy, b.bottom[2], b.top[2] = 9140, 9140, 9140, 9140
				local right, wrong = placed(a.x, 9100, -1, 0, lowA, highA), placed(b.sx, 9140, 0, -1, lowA, highA)
				local keep = right:GetID()
				st = NL.Refresh({list = {a, b}, ladders = {wrong, right}})
				expect(st.same).to.equal(1)
				expect(st.changed).to.equal(1)
				expect(#lowA:GetLadders()).to.equal(2)

				local there = false

				for _, lad in ipairs(lowA:GetLadders()) do
					expect(lad:GetNormal()).to.equal(Vector(-1, 0, 0))
					there = there or lad:GetID() == keep
				end

				expect(there).to.beTrue()
			end
		},
		{
			name = "start of a map, our mesh kept, its ladders of an older version or of none noted: only they are made again, the rooms are told, then the mesh is announced and saved once with the new version; nothing is generated",
			func = function()
				for _, parts in ipairs({{}, {ladders = PT.LIST.ladders.version - 1}}) do
					local text, log = start({parts = parts, ladders = {changed = 3, same = 4}})
					expect(text).to.equal("ladders renewed:ladders stairs save ready:loaded")
					expect(log.parts.ladders).to.equal(PT.LIST.ladders.version)
					expect(log.said).to.contain("ladders")
				end

				expect((start({ladders = {changed = 1, same = 0}}))).to.contain("save") -- a record with no parts at all
			end
		},
		{
			name = "start of a map: ladders of this version, a mesh that is not ours: the pass does not run",
			func = function()
				expect((start({parts = {ladders = PT.LIST.ladders.version}, ladders = {changed = 3, same = 0}}))).to.equal("stairs ready:loaded")
				expect((start({ours = false, ladders = {changed = 3, same = 0}}))).to.equal("stairs ready:loaded")
			end
		},
		{
			name = "start of a map: nothing to change (most maps have no ladder): the version is noted in the record, no file is written again, the rooms stay",
			func = function()
				local text, log = start({parts = {}, ladders = {changed = 0, same = 0}})
				expect(text).to.equal("ladders stairs note:aa ready:loaded")
				expect(log.parts.ladders).to.equal(PT.LIST.ladders.version)
			end
		},
		{
			name = "start of a map: with navmeshng_navboot_save 0, when the stairs marks could not be read, or when a generation began meanwhile, the new ladders are used but the file is not written; the switch at 0 and a pass that raises leave all as it was",
			func = function()
				expect((start({ladders = {changed = 2, same = 0}, save = 0}))).to.equal("ladders renewed:ladders stairs ready:loaded")
				expect((start({ladders = {changed = 2, same = 0}, stairsFail = true}))).to.equal("ladders renewed:ladders stairs ready:loaded")
				expect((start({ladders = nil}))).to.equal("ladders stairs ready:loaded")

				local text, log = start({fails = true})
				expect(text).to.equal("ladders stairs ready:loaded")
				expect(log.said).to.contain("boom of the pass")
			end
		},
		{
			name = "the record of a save holds the versions of the parts; the check gives them back, the newest for the same bytes; NoteParts writes them into the record of a file that did not change, and in no other",
			func = function()
				local disk = {}
				local dir = NSV.BACKUP_DIR
				local W = {find = function() local t = {} for p in pairs(disk) do t[#t + 1] = string.sub(p, #dir + 2) end return t end, read = function(p) return disk[p] end, write = function(p, s) disk[p] = s end,
					json = function(t) return util.TableToJSON(t) end, unjson = function(s) return util.JSONToTable(s) end}

				local function record(name, sha, source, parts) disk[dir .. "/" .. name .. ".json"] = util.TableToJSON({map = "m", stamp = name, source = source, gen = 17, saved = {sha256 = sha}, parts = parts}) end

				record("a", "s1", "generator", {ladders = 1})
				record("b", "s1", "generator", {ladders = 2})
				record("c", "s2", "generator")
				record("d", "s3", "engine")

				local _, _, made = NS.SavedHashes("m", W)
				expect(made.s1.parts.ladders).to.equal(2)
				expect(made.s2.parts.ladders).to.beNil()

				expect(NSV.NoteParts(W, "s2", {ladders = 5})).to.equal(1)
				expect(NSV.NoteParts(W, "s3", {ladders = 5})).to.equal(0)
				expect(NSV.NoteParts(W, "nobody", {ladders = 5})).to.equal(0)
				_, _, made = NS.SavedHashes("m", W)
				expect(made.s2.parts.ladders).to.equal(5)
				expect(made.s2.gen).to.equal(17)
				expect(made.s1.parts.ladders).to.equal(2)

				local r = NS.Judge({map = "m", nav = "x", saved = {"s2"}, savedMade = made, sha = function() return "s2" end, mapHash = "h", oldest = 17})
				expect(r.action).to.equal("keep")
				expect(r.parts.ladders).to.equal(5)
			end
		},
		{
			name = "NP.MeshParts: what is generated now has the versions of now (no ladder part with navmeshng_navgen_ladders 0); a kept mesh has those of its record; one that is not ours has none",
			func = function()
				local origin = "generator"
				stub(NP, "MeshOrigin", function() return origin, 17 end)
				stub(NP, "BuiltNow", function() return true end)
				stub(NL, "Wanted", function() return true end)
				expect(NP.MeshParts().ladders).to.equal(PT.LIST.ladders.version)
				stub(NL, "Wanted", function() return false end)
				expect(NP.MeshParts().ladders).to.beNil()

				stub(NP, "BuiltNow", function() return false end)
				stub(NB, "last", {map = game.GetMap(), ours = true, gen = 17, parts = {ladders = 1}})
				expect(NP.MeshParts().ladders).to.equal(1)

				origin = "engine"
				expect(NP.MeshParts()).to.beNil()
			end
		}
	}
})
