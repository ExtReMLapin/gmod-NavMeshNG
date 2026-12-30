-- THE IN/OUT MAP OF THE SERVER (lua/navmeshng/sv_zones.lua), GLuaTest, server realm. The world is made up: areas, rays, files and messages are stubs.
--   NavMeshNG.ZonesServer (S): .SampleNode(x, y, z) -> indoor, ceil   .Points(areas, yield) -> list   .Fingerprint(areas, yield)
--   .Start({force, sync}) / .Drop() / .Busy()   hooks NavMeshNG_ZonesStarted(info), NavMeshNG_ZonesFinished(ok, why), NavMeshNG_ZonesReady({map, boxes, source})

local S, Z
local saved, files, sent, seen, world

local ID = "navmeshng_test_zones"

-- a flat square area of side s with its NW corner at (x, y)
local function area(x, y, s, z)
	z = z or 0

	return {
		GetCorner = function(_, i) return i == 0 and Vector(x, y, z) or Vector(x + s, y + s, z) end,
		GetCenter = function() return Vector(x + s / 2, y + s / 2, z) end,
		GetZ = function() return z end,
		IsValid = function(a) return not a.gone end,
	}
end

-- a world of rays: roof(x, y) = the ceiling height over a point (nil = sky), wall = the distance of the walls around
local function trace(p)
	local up = p.endpos.z - p.start.z > 1000
	local out = {Hit = false, HitSky = false, HitPos = p.endpos, Fraction = 1}

	if up then
		local h = world.roof and world.roof(p.start.x, p.start.y, p.start.z)
		if h then out.Hit, out.HitPos, out.HitSky = true, Vector(p.start.x, p.start.y, h), world.sky == true end
	elseif world.wall then
		out.Hit, out.Fraction = true, world.wall / p.start:Distance(p.endpos)
	end

	return out
end

local function hooks()
	for _, name in ipairs({"NavMeshNG_ZonesStarted", "NavMeshNG_ZonesFinished", "NavMeshNG_ZonesReady"}) do
		hook.Add(name, ID, function(a, b) seen[#seen + 1] = {name = (string.gsub(name, "^NavMeshNG_", "")), a = a, b = b} end)
	end
end

local function names()
	local t = {}
	for _, e in ipairs(seen) do t[#t + 1] = e.name end

	return table.concat(t, " ")
end

return ({
	groupName = "NavZones: the server makes the in/out map from the areas (server)",
	beforeAll = function()
		S, Z = NavMeshNG.ZonesServer, NavMeshNG.Zones
	end,
	beforeEach = function()
		saved = {areas = S.Areas, trace = S.Trace, read = S.Read, write = S.Write, send = S.Send, progress = S.Progress, index = Z.index, bytes = S.bytes, info = S.info, start = S.Start}
		files, sent, seen, world = {}, {}, {}, {}
		S.Trace = trace
		S.Areas = function() return world.areas end
		S.Read = function(path) return files[path] end
		S.Write = function(path, bytes) files[path] = bytes return true end
		S.Send = function(target, bytes) sent[#sent + 1] = {target = target, bytes = bytes} end
		S.Progress = function() end
		world.areas = {area(0, 0, 256), area(1024, 0, 256)}
		-- the first square is a room, the second is in the open
		world.roof = function(x) return x < 512 and 200 or nil end
		world.wall = 300
		saved.release = NavMeshNG.NavBoot.Release
		NavMeshNG.NavBoot.Release = function() return world.automatic ~= false end -- a test server has it off
		hooks()
	end,
	afterEach = function()
		for _, name in ipairs({"NavMeshNG_ZonesStarted", "NavMeshNG_ZonesFinished", "NavMeshNG_ZonesReady"}) do hook.Remove(name, ID) end

		S.Areas, S.Trace, S.Read, S.Write, S.Send, S.Progress, Z.index, S.bytes, S.info, S.Start = saved.areas, saved.trace, saved.read, saved.write, saved.send, saved.progress, saved.index, saved.bytes, saved.info, saved.start
		NavMeshNG.NavBoot.Release = saved.release
	end,
	cases = {
		{
			name = "one point: a roof that is not the sky is indoors, however wide or high; the sky is outdoors",
			func = function()
				local indoor, ceil = S.SampleNode(100, 100, 0)
				expect(indoor).to.beTrue()
				expect(ceil > 0).to.beTrue()
				world.wall = nil -- no wall within reach: a big hangar
				expect((S.SampleNode(100, 100, 0))).to.beTrue()
				world.roof = function() return 3000 end -- and a very high one
				expect((S.SampleNode(100, 100, 0))).to.beTrue()
				world.sky = true -- the same hit is the sky brush
				indoor, ceil = S.SampleNode(100, 100, 0)
				expect(indoor).to.beFalse()
				expect(ceil).to.equal(0)
				world.sky, world.roof = nil, function() return nil end -- nothing above
				expect((S.SampleNode(100, 100, 0))).to.beFalse()
				expect(Z.IsCovered).to.equal(nil)
			end
		},
		{
			name = "the points of the areas: one per 128 cell inside, the centre of a small area, never twice the same cell",
			func = function()
				expect(#S.Points({area(0, 0, 256)})).to.equal(4)
				local p = S.Points({area(10, 10, 20)})
				expect(#p).to.equal(1)
				expect(p[1].x).to.equal(20)
				expect(#S.Points({area(0, 0, 256), area(0, 0, 256)})).to.equal(4)
			end
		},
		{
			name = "an area removed while the points or the number of the mesh are worked out is left out, with no error",
			func = function()
				for _, work in ipairs({S.Points, S.Fingerprint}) do
					for at = 1, work == S.Points and 4 or 2 do
						local a, b, step = area(0, 0, 256), area(1024, 0, 256), 0
						b.GetCorner = function(self, i)
							if self.gone then error("Tried to use a NULL CNavArea!") end

							return i == 0 and Vector(1024, 0, 0) or Vector(1280, 256, 0)
						end

						local out = work({a, b}, function()
							step = step + 1
							if step == at then b.gone = true end
						end)

						if at <= 2 then expect(work == S.Points and #out or out).to.equal(work == S.Points and 4 or S.Fingerprint({a})) end
					end
				end
			end
		},
		{
			name = "a cell an area only reaches into gets its own point (a narrow passage across two cells: the case of the owner on gm_lakeview)",
			func = function()
				local points = S.Points({area(-26, 10, 65)})
				local cells = {}

				for _, p in ipairs(points) do
					cells[#cells + 1] = NavMeshNG.ZoneMap.CellOf(p.x)
					expect(p.x >= -26 and p.x <= 39 and p.y >= 10 and p.y <= 75).to.beTrue()
				end

				table.sort(cells)
				expect(table.concat(cells, " ")).to.equal("-1 0")
			end
		},
		{
			name = "the air above a floor carries its answer: a jump in a tunnel does not take the ground above it, and asking costs no ray",
			func = function()
				-- a tunnel floor at 0 (roof at 300) and, over it, open ground at 384
				world.areas = {area(0, 0, 256, 0), area(0, 0, 256, 384)}
				world.roof = function(_, _, z) return z < 300 and 300 or nil end
				S.Start({sync = true})
				local rays = 0
				S.Trace = function(p) rays = rays + 1 return trace(p) end
				expect(Z.IsIndoor(Vector(100, 100, 0))).to.beTrue()
				expect(Z.IsIndoor(Vector(100, 100, 90))).to.beTrue()
				expect(Z.IsIndoor(Vector(100, 100, 250))).to.beTrue()
				expect(Z.IsIndoor(Vector(100, 100, 384))).to.beFalse()
				expect(Z.IsIndoor(Vector(100, 100, 450))).to.beFalse()
				expect(rays).to.equal(0)
				expect(Z.Floor).to.equal(nil)
			end
		},
		{
			name = "the air of one room stays over that room: it does not spread indoors over the open ground around (the sea of gm_blighthouse_pr)",
			func = function()
				-- a room of one cell with a high roof, in the middle of open ground
				world.areas = {area(512, 512, 128)}

				for x = 0, 8 do
					for y = 0, 8 do
						if x ~= 4 or y ~= 4 then world.areas[#world.areas + 1] = area(x * 128, y * 128, 128) end
					end
				end

				world.roof = function(x, y) return x >= 512 and x < 640 and y >= 512 and y < 640 and 600 or nil end
				S.Start({sync = true})
				expect(Z.IsIndoor(Vector(576, 576, 300))).to.beTrue()
				expect(Z.IsIndoor(Vector(832, 576, 300))).to.beFalse()
				expect(Z.IsIndoor(Vector(576, 832, 300))).to.beFalse()
			end
		},
		{
			name = "where there is no navmesh there is no box: outdoors, even beside a room",
			func = function()
				world.areas = {area(0, 0, 128)} -- a room of one cell, nothing walkable around
				world.roof = function() return 200 end
				S.Start({sync = true})
				expect(Z.IsIndoor(Vector(64, 64, 0))).to.beTrue()
				expect(Z.IsIndoor(Vector(192, 64, 0))).to.beFalse()
				expect(Z.IsIndoor(Vector(64, -64, 0))).to.beFalse()
			end
		},
		{
			name = "the bar goes forward over the whole computation (the points, their rays, the air above them), never back, and ends",
			func = function()
				world.areas = {}

				for x = 0, 19 do
					for y = 0, 9 do world.areas[#world.areas + 1] = area(x * 128, y * 128, 128) end
				end

				local shares, rays, before, after, ended = {}, 0, 0, 0, false
				S.Trace = function(p) rays = rays + 1 return trace(p) end

				S.Progress = function(_, done, total, finished)
					shares[#shares + 1] = done / total
					if rays == 0 then before = before + 1 end
					if finished then ended = true elseif done / total > 0.9 then after = after + 1 end
				end

				S.Start({sync = true})
				expect(#shares > 10).to.beTrue()
				expect(before > 1).to.beTrue()
				expect(after > 0).to.beTrue()
				expect(ended).to.beTrue()
				for i = 2, #shares do expect(shares[i] >= shares[i - 1]).to.beTrue() end
			end
		},
		{
			name = "a mesh ready: computed with the hooks, written, sent; the answers are there, unknown is outside",
			func = function()
				S.Start({sync = true})
				expect(names()).to.equal("ZonesStarted ZonesFinished ZonesReady")
				expect(seen[1].a.areas).to.equal(2)
				expect(seen[2].a).to.beTrue()
				expect(seen[3].a.source).to.equal("computed")
				expect(seen[3].a.boxes > 0).to.beTrue()
				expect(Z.IsIndoor(Vector(100, 100, 0))).to.beTrue()
				expect(Z.IsIndoor(Vector(1100, 100, 0))).to.beFalse()
				expect(Z.IsIndoor(Vector(9000, 9000, 0))).to.beFalse()
				expect(table.Count(files)).to.equal(1)
				expect(#sent).to.equal(1)
				expect(sent[1].bytes).to.equal(files[next(files)])
			end
		},
		{
			name = "the same mesh again: the file is read, no computation; another mesh, or force: computed again",
			func = function()
				S.Start({sync = true})
				seen = {}
				S.Start({sync = true})
				expect(names()).to.equal("ZonesReady")
				expect(seen[1].a.source).to.equal("loaded")
				seen = {}
				world.areas = {area(0, 0, 256), area(1024, 0, 256), area(2048, 0, 256)}
				S.Start({sync = true})
				expect(names()).to.equal("ZonesStarted ZonesFinished ZonesReady")
				seen = {}
				S.Start({sync = true, force = true})
				expect(names()).to.equal("ZonesStarted ZonesFinished ZonesReady")
			end
		},
		{
			name = "'Generate automatically' off: a mesh the engine loaded computes nothing, the file of before is read; a mesh made by hand computes (owner, 2026-12-30: whoever unticks it wants no wait at the start)",
			func = function()
				local real, asked = S.Start, nil
				S.Start = function(opts) asked = opts or {} return true end
				world.automatic = false
				NavMeshNG.EmitReady("loaded", false, 2)
				expect(asked.saved).to.beTrue()
				NavMeshNG.EmitReady("generated", true, 2)
				expect(asked.saved == true).to.beFalse()
				world.automatic = true
				NavMeshNG.EmitReady("loaded", false, 2)
				expect(asked.saved == true).to.beFalse()
				S.Start = real
				S.Start({sync = true, saved = true})
				expect(names()).to.equal("")
				expect(table.Count(files)).to.equal(0)
				S.Start({sync = true})
				seen = {}
				S.Start({sync = true, saved = true})
				expect(names()).to.equal("ZonesReady")
			end
		},
		{
			name = "the fingerprint does not depend on the order of the areas and changes with a corner",
			func = function()
				local a, b = area(0, 0, 256), area(1024, 0, 256)
				expect(S.Fingerprint({a, b})).to.equal(S.Fingerprint({b, a}))
				expect(S.Fingerprint({a, b})).toNot.equal(S.Fingerprint({a, area(1024, 0, 255)}))
			end
		},
		{
			name = "a generation drops the map; a ready mesh starts it again (our own hooks)",
			func = function()
				S.Start({sync = true})
				NavMeshNG.EmitStarted({map = game.GetMap()})
				expect(Z.index).to.equal(nil)
				expect(Z.IsIndoor(Vector(100, 100, 0))).to.beFalse()
				expect(sent[#sent].bytes).to.equal(nil)
				local started = 0
				S.Start = function() started = started + 1 end
				NavMeshNG.EmitReady("generated", true, 2)
				expect(started).to.equal(1)
			end
		},
		{
			name = "a computation that stops before its end (an error, a mesh that is gone, a rebuild with the switch off) ends its bar as not done",
			func = function()
				local real = {every = NavMeshNG.EveryTick, stop = NavMeshNG.StopTick, slice = NavMeshNG.SliceSeconds, cvar = NavMeshNG.Cvar, halt = ErrorNoHalt, bar = NavMeshNG.NavAfter.Bar}
				local tick, bars, off, broken = nil, {}, false, false
				NavMeshNG.EveryTick = function(_, fn) tick = fn end
				NavMeshNG.StopTick = function() tick = nil end
				NavMeshNG.SliceSeconds = function() return -1 end -- the frame is handed back at each step
				NavMeshNG.Cvar = function(name) if off and name == "navmeshng_zones" then return 0 end return real.cvar(name) end
				NavMeshNG.NavAfter.Bar = function(_, phase, done, total, finished, ok) bars[#bars + 1] = phase .. " " .. tostring(finished == true) .. " " .. tostring(ok) end
				ErrorNoHalt = function() end
				S.Progress = saved.progress

				S.Trace = function(p)
					if broken then error("made up", 0) end

					return trace(p)
				end

				local ok, err = pcall(function()
					for _, how in ipairs({"drop", "off", "error"}) do
						bars, seen, off, broken = {}, {}, false, false
						S.Start({force = true})
						for _ = 1, 4 do tick() end
						expect(names()).to.equal("ZonesStarted")

						if how == "drop" then
							S.Drop()
						elseif how == "off" then
							off = true
							S.Start({force = true})
						else
							broken = true
							for _ = 1, 20 do if tick then tick() end end
						end

						expect(how .. ": " .. names()).to.equal(how .. ": ZonesStarted ZonesFinished")
						expect(seen[2].a).to.beFalse()
						expect(how .. ": " .. tostring(bars[#bars])).to.equal(how .. ": zones true false")
						expect(S.Busy()).to.beFalse()
					end

					-- one that reaches its end says so, and once it is over there is nothing left to end
					off, broken = false, false
					S.Start({sync = true, force = true})
					expect(bars[#bars]).to.equal("zones true true")
					local n = #bars
					S.Drop()
					expect(#bars).to.equal(n)
				end)
				NavMeshNG.EveryTick, NavMeshNG.StopTick, NavMeshNG.SliceSeconds, NavMeshNG.Cvar, ErrorNoHalt, NavMeshNG.NavAfter.Bar = real.every, real.stop, real.slice, real.cvar, real.halt, real.bar

				if not ok then error(err, 0) end
			end
		},
		{
			name = "no area, or the switch off: nothing is made",
			func = function()
				world.areas = {}
				S.Start({sync = true})
				expect(names()).to.equal("")
				local cv = NavMeshNG.Cvar
				NavMeshNG.Cvar = function(name) if name == "navmeshng_zones" then return 0 end return cv(name) end
				world.areas = {area(0, 0, 256)}
				S.Start({sync = true})
				NavMeshNG.Cvar = cv
				expect(names()).to.equal("")
			end
		},
	}
})
