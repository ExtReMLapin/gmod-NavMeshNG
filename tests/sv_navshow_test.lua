-- The server half of the navmesh viewer (lua/navmeshng/sv_navshow.lua): the live mesh read into flat arrays, cut into paced batches, and who may ask for it. GLuaTest format, server realm.
--   a. the convars: the switch is a cheat convar replicated to the clients (off by default), the drawing settings are replicated too
--   b. Snapshot reads the live mesh: as many areas as the engine has, every link between two known areas, a corner order that makes x0 <= x1
--   c. Plan cuts a snapshot into batches: a begin, the areas in chunks, the links in chunks, an end; nothing lost, nothing twice, a chunk never over the cap
--   d. Allowed: sv_cheats on, or an admin, or a single-player game; nobody else
--   e. the area number fits the 18 bits of the message (a mesh bigger than that is cut and says so)
--   h. Unused: the parts of the ladders of the map that no nav ladder covers

local NS

return ({
	groupName = "NavMeshNG navshow (server)",
	beforeEach = function()
		if not NavMeshNG.NavShow then NavMeshNG.Include("navmeshng/sv_navshow.lua") end
		NS = NavMeshNG.NavShow
	end,
	cases = {
		{
			name = "a. the switch is a replicated cheat convar, off by default; the drawing settings are replicated; there is one distance, no height setting",
			func = function()
				expect(NS).to.exist()
				local cv = GetConVar("navmeshng_navshow")
				expect(cv).to.exist()
				expect(cv:GetString()).to.equal("0")
				expect(cv:IsFlagSet(FCVAR_CHEAT)).to.beTrue()
				expect(cv:IsFlagSet(FCVAR_REPLICATED)).to.beTrue()

				for _, name in ipairs({"navmeshng_navshow_radius", "navmeshng_navshow_max_draw", "navmeshng_navshow_lift", "navmeshng_navshow_fast"}) do
					local c = GetConVar(name)
					expect(c).to.exist()
					expect(c:IsFlagSet(FCVAR_REPLICATED)).to.beTrue()
				end

				expect(GetConVar("navmeshng_navshow_radius"):GetInt()).to.equal(2500)
				expect(GetConVar("navmeshng_navshow_max_draw"):GetInt()).to.equal(1500)
				-- ONE distance for the three axes (owner 2026-12-14): there is no separate height setting
				expect(GetConVar("navmeshng_navshow_height")).to.beNil()
			end
		},
		{
			name = "b. Snapshot reads the live mesh: same number of areas, links between known areas, x0 <= x1 and y0 <= y1",
			func = function()
				local live = navmesh.GetAllNavAreas()
				expect(#live > 0).to.beTrue()
				local snap = NS.Snapshot()
				expect(snap.n).to.equal(#live)

				for i = 1, snap.n do
					expect(snap.x0[i] <= snap.x1[i]).to.beTrue()
					expect(snap.y0[i] <= snap.y1[i]).to.beTrue()
				end

				local want = 0

				for _, a in ipairs(live) do want = want + #a:GetAdjacentAreas() end

				expect(snap.links.n).to.equal(want)

				for k = 1, snap.links.n do
					expect(snap.links.i[k] >= 1 and snap.links.i[k] <= snap.n).to.beTrue()
					expect(snap.links.j[k] >= 1 and snap.links.j[k] <= snap.n).to.beTrue()
				end

				-- the first area: its corners are the engine's
				local a = live[1]
				local nw, se = a:GetCorner(0), a:GetCorner(2)
				expect(snap.x0[1]).to.equal(nw.x)
				expect(snap.y0[1]).to.equal(nw.y)
				expect(snap.x1[1]).to.equal(se.x)
				expect(snap.zNW[1]).to.equal(nw.z)
				expect(snap.zSE[1]).to.equal(se.z)
			end
		},
		{
			name = "c. Plan: a begin, the areas in chunks, the links in chunks, an end; nothing lost, nothing twice, never over the cap",
			func = function()
				local plan = NS.Plan(1000, 2500)
				expect(plan[1].kind).to.equal(NS.K_BEGIN)
				expect(plan[#plan].kind).to.equal(NS.K_END)
				local areas, links, lastA, lastL = 0, 0, 0, 0

				for _, b in ipairs(plan) do
					if b.kind == NS.K_AREAS then
						expect(b.from).to.equal(lastA + 1) -- in order, no gap
						expect(b.to - b.from + 1 <= NS.AREAS_PER_MSG).to.beTrue()
						areas = areas + (b.to - b.from + 1)
						lastA = b.to
					elseif b.kind == NS.K_LINKS then
						expect(b.from).to.equal(lastL + 1)
						expect(b.to - b.from + 1 <= NS.LINKS_PER_MSG).to.beTrue()
						links = links + (b.to - b.from + 1)
						lastL = b.to
					end
				end

				expect(areas).to.equal(1000)
				expect(links).to.equal(2500)

				-- an empty mesh: just the begin and the end
				local empty = NS.Plan(0, 0)
				expect(#empty).to.equal(2)
			end
		},
		{
			name = "d. Allowed: sv_cheats on, an admin, or a single-player game; nobody else",
			func = function()
				local admin = {IsAdmin = function() return true end}
				local user = {IsAdmin = function() return false end}
				expect(NS.Allowed(user, false, false)).to.beFalse()
				expect(NS.Allowed(user, true, false)).to.beTrue() -- cheats on
				expect(NS.Allowed(admin, false, false)).to.beTrue()
				expect(NS.Allowed(user, false, true)).to.beTrue() -- single player
			end
		},
		{
			-- found on a real client (listen server): the switch set from the server did not reach the client's own change callback, so no mesh was ever asked for. The server now sends by itself
			-- when the switch goes on (to the players it may send to), and the number of sends says so.
			name = "f. the switch going on makes the server send by itself: NS.OnSwitch(1) sends to the allowed humans and returns how many; 0 sends nothing; it is registered on the convar",
			func = function()
				expect(NS.OnSwitch).to.exist()
				expect(NS.OnSwitch(0)).to.equal(0)

				local ids = {}

				for _, cb in ipairs(cvars.GetConVarCallbacks("navmeshng_navshow", true) or {}) do
					ids[#ids + 1] = tostring(cb[2] or cb.id)
				end

				expect(table.concat(ids, ",")).to.contain("navmeshng_navshow_send")

				-- with no human on the test server nobody is sent to; the number is what the function really started
				local humans = #player.GetHumans()
				local want = 0
				local cheats, single = GetConVar("sv_cheats"):GetBool(), game.SinglePlayer()

				for _, p in ipairs(player.GetHumans()) do
					if NS.Allowed(p, cheats, single) then want = want + 1 end
				end

				expect(NS.OnSwitch(1)).to.equal(want)
				expect(humans >= 0).to.beTrue()

				for _, p in ipairs(player.GetHumans()) do timer.Remove("navmeshng_navshow_send_" .. p:UserID()) end
			end
		},
		{
			name = "e. the area number fits the 18 bits of the message: a bigger mesh is cut at 262 143 and says so",
			func = function()
				local plan, cut = NS.Plan(300000, 10)
				expect(cut).to.beTrue()
				local areas = 0

				for _, b in ipairs(plan) do
					if b.kind == NS.K_AREAS then areas = areas + (b.to - b.from + 1) end
				end

				expect(areas).to.equal(262143)
				local _, cut2 = NS.Plan(1000, 10)
				expect(cut2).to.beFalse()
			end
		},
		{
			name = "f. NewSnapshot and ReadArea read an area the way Snapshot does (the shockwave builds its snapshot over frames from them); Snapshot still reads the links",
			func = function()
				local live = navmesh.GetAllNavAreas()
				local full = NS.Snapshot()
				expect(full.links.n > 0).to.beTrue()

				local snap = NS.NewSnapshot(#live)
				expect(snap.n).to.equal(#live)
				expect(snap.links.n).to.equal(0)

				for i = 1, #live do NS.ReadArea(snap, live[i], i) end

				for i = 1, full.n do
					for _, key in ipairs({"x0", "y0", "x1", "y1", "zNW", "zNE", "zSE", "zSW"}) do
						expect(snap[key][i]).to.equal(full[key][i])
					end
				end
			end
		},
		{
			name = "g. the writer of one area is shared (NS.WriteArea), for the shockwave",
			func = function()
				expect(isfunction(NS.WriteArea)).to.beTrue()
			end
		},
		{
			name = "h. what no nav ladder covers of a ladder of the map: under it, between two, over it, on its own line; the whole of one that has none (owner, 2026-12-29: d1_canals_03, a ladder that goes on under the grate)",
			func = function()
				-- a func_useableladder: its wall 18 u behind the line of the climber, who is on its +y side
				local function entity(x, y, z0, z1)
					return {foot = Vector(x, y - 18, z0), head = Vector(x, y - 18, z1), normal = Vector(0, 1, 0), width = 32, entity = true, x0 = x, y0 = y, x1 = x, y1 = y}
				end

				local function nav(x, y, z0, z1, ny)
					return {foot = Vector(x, y, z0), head = Vector(x, y, z1), normal = Vector(0, ny or 1, 0), width = 30, joins = {}}
				end

				local function told(map, ladders)
					local out = {}

					for i, r in ipairs(NS.Unused(map, ladders)) do
						expect(r.unused).to.beTrue()
						expect(#r.joins).to.equal(0)
						out[i] = string.format("%d %d %d..%d", r.foot.x, r.foot.y, r.foot.z, r.head.z)
					end

					return table.concat(out, ", ")
				end

				local grate = entity(-2296, -963, -1676, -1052)
				-- the nav ladder is 1 u out of the wall: the rest goes on from it, not beside it
				expect(told({grate}, {nav(-2296, -980, -1263, -1040)})).to.equal("-2296 -980 -1676..-1263")
				expect(told({grate}, {nav(-2296, -981, -1263, -1040), nav(-2296, -981, -1700, -1500)})).to.equal("-2296 -981 -1500..-1263")
				expect(told({grate}, {nav(-2296, -981, -1700, -1400)})).to.equal("-2296 -981 -1400..-1052")
				expect(told({grate}, {nav(-2296, -981, -1704, -1263), nav(-2296, -981, -1263, -1040)})).to.equal("")
				expect(told({grate}, {})).to.equal("-2296 -981 -1676..-1052")
				expect(NS.Unused({grate}, {})[1].width).to.equal(32)
				expect(NS.Unused({grate}, {nav(-2296, -980, -1263, -1040)})[1].width).to.equal(30)

				-- an end that goes on a little past its floor (a rail to hold) leads somewhere
				expect(told({entity(0, 0, 0, 240)}, {nav(0, -18, 10, 200)})).to.equal("")

				-- the ladder on the other side of the same wall, and one beside it, are others
				expect(told({entity(0, 0, 0, 200)}, {nav(0, -20, 0, 200, -1)})).to.equal("0 -18 0..200")
				expect(told({entity(0, 0, 0, 200)}, {nav(64, -18, 0, 200)})).to.equal("0 -18 0..200")
				-- and so is one over it
				expect(told({entity(0, 0, 0, 200)}, {nav(0, -18, 300, 500)})).to.equal("0 -18 0..200")
			end
		},
		{
			name = "h2. a ladder brush in the place of an entity is the same ladder; one of its own is told too, whichever side is climbed; a flat one (the edge of a pool) is none",
			func = function()
				local function brush(z0, z1)
					return {foot = Vector(0, -14, z0), head = Vector(0, -14, z1), normal = Vector(0, 1, 0), width = 32, x0 = -16, y0 = -18, x1 = 16, y1 = -14}
				end

				local line = {foot = Vector(0, -18, 0), head = Vector(0, -18, 200), normal = Vector(0, 1, 0), width = 32, entity = true, x0 = 0, y0 = 0, x1 = 0, y1 = 0}
				local function count(map, ladders) return #NS.Unused(map, ladders) end

				expect(count({line, brush(0, 200)}, {})).to.equal(1)
				expect(count({brush(0, 200)}, {})).to.equal(1)
				expect(count({brush(0, 200)}, {{foot = Vector(0, -14, 0), head = Vector(0, -14, 200), normal = Vector(0, 1, 0), width = 32}})).to.equal(0)
				expect(count({brush(0, 200)}, {{foot = Vector(0, -18, 0), head = Vector(0, -18, 200), normal = Vector(0, -1, 0), width = 32}})).to.equal(0)
				expect(count({brush(-1, 0)}, {})).to.equal(0)
			end
		},
		{
			name = "h3. a ladder that leans: the rest follows its slope",
			func = function()
				local leans = {foot = Vector(0, 0, 0), head = Vector(0, -100, 400), normal = Vector(0, 1, 0), width = 32, entity = true, x0 = 0, y0 = -82, x1 = 0, y1 = 18}
				local rest = NS.Unused({leans}, {{foot = Vector(0, -50, 200), head = Vector(0, -100, 400), normal = Vector(0, 1, 0), width = 32}})
				expect(#rest).to.equal(1)
				expect(rest[1].foot:Distance(Vector(0, 0, 0)) < 0.01).to.beTrue()
				expect(rest[1].head:Distance(Vector(0, -50, 200)) < 0.01).to.beTrue()
			end
		},
		{
			name = "h5. BUG: a nav ladder goes down to the floor it leads to, the ladder of the map may end over it (the fence of rp_city17_build210, 150 u up; gm_k9, 128 u): it is drawn from where that one begins, not on the bare wall; a leaning one stays on its line, one that is none of the map's stays whole",
			func = function()
				local function map(z0, z1) return {foot = Vector(0, 0, z0), head = Vector(0, 0, z1), normal = Vector(1, 0, 0), width = 32, x0 = 18, y0 = 0, x1 = 18, y1 = 0} end
				local function nav(z0, z1) return {foot = Vector(0, 0, z0), head = Vector(0, 0, z1), normal = Vector(1, 0, 0), width = 32, joins = {}} end
				local function drawn(list, l) local r = NS.Clip(list, l) return r.foot.z .. ".." .. r.head.z end

				expect(drawn({map(128, 288)}, nav(0, 288))).to.equal("128..288")
				expect(drawn({map(128, 288), map(60, 128)}, nav(0, 288))).to.equal("60..288")
				expect(drawn({map(-40, 288)}, nav(0, 288))).to.equal("0..288")
				expect(drawn({}, nav(0, 288))).to.equal("0..288")

				local leans = nav(0, 200)
				leans.head = Vector(-100, 0, 200)
				local low = map(100, 200)
				low.foot, low.head, low.x0, low.x1 = Vector(-50, 0, 100), Vector(-100, 0, 200), -82, -32
				expect(NS.Clip({low}, leans).foot:Distance(Vector(-50, 0, 100)) < 0.01).to.beTrue()
			end
		},
		{
			name = "h4. the ladders of the loaded map are read (its entities and its brushes), and a snapshot holds the rest of them",
			func = function()
				local map = NS.MapLadders()
				local entities = 0

				for _, m in ipairs(map) do
					expect(m.foot.z < m.head.z).to.beTrue()
					expect(m.normal:Length() > 0.99).to.beTrue()
					expect(m.x0 <= m.x1 and m.y0 <= m.y1).to.beTrue()
					if m.entity then entities = entities + 1 end
				end

				expect(entities).to.equal(#ents.FindByClass("func_useableladder"))

				local real = NS.MapLadders
				NS.MapLadders = function() return {{foot = Vector(9000, 9000, 0), head = Vector(9000, 9000, 300), normal = Vector(1, 0, 0), width = 32, x0 = 9000, y0 = 9000, x1 = 9000, y1 = 9000}} end
				local ok, snap = pcall(NS.Snapshot)
				NS.MapLadders = real
				expect(ok).to.beTrue()
				expect(#snap.unused).to.equal(1)
				expect(snap.unused[1].head).to.equal(Vector(9000, 9000, 300))
			end
		}
	}
})
