-- The server half of the navmesh viewer (lua/navmeshng/sv_navshow.lua): the live mesh read into flat arrays, cut into paced batches, and who may ask for it. GLuaTest format, server realm.
--   a. the convars: the switch is a cheat convar replicated to the clients (off by default), the drawing settings are replicated too
--   b. Snapshot reads the live mesh: as many areas as the engine has, every link between two known areas, a corner order that makes x0 <= x1
--   c. Plan cuts a snapshot into batches: a begin, the areas in chunks, the links in chunks, an end; nothing lost, nothing twice, a chunk never over the cap
--   d. Allowed: sv_cheats on, or an admin, or a single-player game; nobody else
--   e. the area number fits the 18 bits of the message (a mesh bigger than that is cut and says so)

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
		}
	}
})
