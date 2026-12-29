-- NAVREVIEW1-d / NM-14 (2026-12-13): the map's func_nav_avoid / func_nav_prefer / func_nav_blocker brushes after OUR generator replaced the mesh.
-- Measured live (tools/func_nav_generated_job.lua, gm_lakeview, 13 610 areas made in Lua): a brush spawned after the mesh marks the areas whose centre is inside it
-- (FUNC_COST, or blocked + NAV_MESH_NAV_BLOCKER), but a brush that already existed when the mesh was replaced leaves NO mark on the new areas (FUNC_COST 1 -> 0, blocked 1 -> 0, still 0
-- after 3 s): the marks are put by the entity when it spawns or gets an input, not by the mesh. The engine's own code does the marking: firing Enable (avoid, prefer) or BlockNav
-- (blocker) again puts them back (measured). Research read: section on func_nav_*, lua/navmeshng/navgen/sv_navcarry.lua.
-- GLuaTest format, server realm, one frame: the entities are behind the seam NB.State.FuncNavEntities / NB.State.Fire, the effect on a real mesh is the job above.

local NB
local saved = {}
local real = {}

local undo, made = {}, {}
local ID = "navmeshng_navblocked_cost" -- the hooks and the timer of the watch

local function stub(tbl, key, v)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = v
end

-- a real area high over the map
local function area(x, attr)
	local p = Vector(-9000 + x, 17000, 9500)
	local a = navmesh.CreateNavArea(p, p + Vector(100, 100, 0))
	a:SetAttributes(attr or 0)
	made[#made + 1] = a

	return a
end

-- what the engine does 0.2 s after a cost brush is made or gets an input (measured on a server: tests/jobs/navfuncnav_job.lua): FUNC_COST in the place of every mark
local function wipe(...)
	for _, a in ipairs({...}) do a:SetAttributes(NAV_MESH_FUNC_COST) end
end

local function event(name, ...) return hook.GetTable()[name][ID](...) end

local function setConvar(name, value)
	local c = GetConVar(name)
	saved[name] = saved[name] or c:GetString()
	c:SetString(value)
end

-- a fake brush: the class, the start_disabled / StartDisabled key, validity, and a Fire that records the input into `log`
local function fakeEnt(class, o, log)
	o = o or {}
	local e = {class = class}

	function e:IsValid() return o.invalid ~= true end
	function e:GetClass() return class end
	function e:GetInternalVariable(name)
		if o.startDisabled and (name == "start_disabled" or name == "StartDisabled") then return true end

		return false
	end
	function e:Fire(input) if log then log[#log + 1] = class .. ":" .. input end end

	return e
end

return ({
	groupName = "NavMeshNG func_nav_* brushes after a generation (server)",
	beforeAll = function()
		NB = NavMeshNG.NavBlocked
		real.Entities = NB and NB.State.FuncNavEntities
	end,
	afterEach = function()
		if NB then
			NB.State.FuncNavEntities = real.Entities
		end

		timer.Remove(ID)
		for _, a in ipairs(made) do if IsValid(a) then a:Remove() end end
		for i = #undo, 1, -1 do undo[i]() end
		undo, made = {}, {}

		for name, v in pairs(saved) do
			GetConVar(name):SetString(v)
		end

		saved = {}
	end,
	cases = {
		{
			name = "NM-14 the convar exists and defaults to 1 (the marks of a brush are lost when the mesh is replaced)",
			func = function()
				expect(NB).to.exist()
				expect(type(NB.FuncNav)).to.equal("function")

				local c = GetConVar("navmeshng_navgen_func_nav")

				expect(c).to.exist()
				expect(c:GetDefault()).to.equal("1")
			end,
		},
		{
			name = "NM-14 an enabled avoid and prefer get Enable again, a blocker gets BlockNav, once each",
			func = function()
				local fired = {}
				local ents_ = {fakeEnt("func_nav_avoid", nil, fired), fakeEnt("func_nav_prefer", nil, fired), fakeEnt("func_nav_blocker", nil, fired)}

				NB.State.FuncNavEntities = function() return ents_ end

				local r = NB.FuncNav("test")

				expect(#fired).to.equal(3)
				expect(table.HasValue(fired, "func_nav_avoid:Enable")).to.beTrue()
				expect(table.HasValue(fired, "func_nav_prefer:Enable")).to.beTrue()
				expect(table.HasValue(fired, "func_nav_blocker:BlockNav")).to.beTrue()
				expect(r.avoid).to.equal(1)
				expect(r.prefer).to.equal(1)
				expect(r.blocker).to.equal(1)
			end,
		},
		{
			name = "NM-14 a brush that starts disabled is left alone (the map enables it itself)",
			func = function()
				local fired = {}

				NB.State.FuncNavEntities = function() return {fakeEnt("func_nav_avoid", {startDisabled = true}, fired), fakeEnt("func_nav_blocker", {startDisabled = true}, fired)} end

				NB.FuncNav("test")

				expect(#fired).to.equal(0)
			end,
		},
		{
			name = "NM-14 navmeshng_navgen_func_nav 0 fires nothing",
			func = function()
				local fired = {}

				setConvar("navmeshng_navgen_func_nav", "0")
				NB.State.FuncNavEntities = function() return {fakeEnt("func_nav_avoid", nil, fired)} end

				local r = NB.FuncNav("test")

				expect(#fired).to.equal(0)
				expect(r).to.beNil()
			end,
		},
		{
			name = "NM-14 an invalid entity and a map with none are no error",
			func = function()
				local fired = {}

				NB.State.FuncNavEntities = function() return {fakeEnt("func_nav_avoid", {invalid = true}, fired)} end
				expect((pcall(NB.FuncNav, "test"))).to.beTrue()
				NB.State.FuncNavEntities = function() return {} end

				local r = NB.FuncNav("test")

				expect(#fired).to.equal(0)
				expect(r.avoid + r.prefer + r.blocker).to.equal(0)
			end,
		},
		{
			name = "cost brushes: the marks the engine wipes under one are back at the next look, beside its own; each time it wipes",
			func = function()
				local a, b, none = area(0, NAV_MESH_CROUCH + NAV_MESH_AVOID), area(200, NAV_MESH_STAIRS), area(400)
				stub(NB.State, "CostAreas", function() return {a, b, none} end)
				NB.KeepMarks()

				for _ = 1, 2 do
					wipe(a, b, none)
					NB.GiveBack()
					expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
					expect(b:GetAttributes()).to.equal(NAV_MESH_STAIRS + NAV_MESH_FUNC_COST)
					expect(none:GetAttributes()).to.equal(NAV_MESH_FUNC_COST)
				end

				-- wiped, and another brush gets an input before the next look
				wipe(a)
				NB.KeepMarks()
				expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
			end,
		},
		{
			name = "cost brushes: a mark that somebody takes off, or that the engine takes off itself, stays off",
			func = function()
				local a = area(0, NAV_MESH_CROUCH + NAV_MESH_RUN + NAV_MESH_FUNC_COST)
				stub(NB.State, "CostAreas", function() return {a} end)
				NB.KeepMarks()
				a:SetAttributes(NAV_MESH_CROUCH + NAV_MESH_RUN) -- the brush is off
				NB.GiveBack()
				expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_RUN)
				a:SetAttributes(NAV_MESH_CROUCH)
				NB.GiveBack()
				wipe(a)
				NB.GiveBack()
				expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_FUNC_COST)
			end,
		},
		{
			name = "cost brushes: the AVOID of a damage zone is back too, goes with the zone, and no save has it; the one of the mapper stays, even when the zone looks in the frame of the wipe",
			func = function()
				local NH = NavMeshNG.NavHurt
				local ours, his = area(0, NAV_MESH_CROUCH), area(200, NAV_MESH_AVOID)
				local lo = ours:GetCorner(0)
				local zone = {key = "z", on = true, solids = {{x0 = lo.x, y0 = lo.y, z0 = lo.z - 10, x1 = lo.x + 300, y1 = lo.y + 100, z1 = lo.z + 60}}}
				stub(NH, "S", NH.New())
				stub(NH.State, "Zones", function() return {zone} end)
				stub(NB.State, "CostAreas", function() return {ours, his} end)
				NH.Pass()
				expect(ours:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_AVOID)
				NB.KeepMarks()

				wipe(ours, his)
				zone.key = "moved a little"
				NH.Pass()
				expect(ours:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
				expect(his:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)

				wipe(ours, his)
				local saved_
				NH.Whole(function() saved_ = {ours:GetAttributes(), his:GetAttributes()} end)
				expect(saved_[1]).to.equal(NAV_MESH_CROUCH + NAV_MESH_FUNC_COST)
				expect(saved_[2]).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)

				zone.on = false
				NH.Pass()
				expect(ours:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_FUNC_COST)
				expect(his:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
			end,
		},
		{
			name = "cost brushes: the AVOID of the mapper is not taken for the one of the moving water when the water looks in the frame of the wipe",
			func = function()
				local NW = NavMeshNG.NavWater
				local a = area(0, NAV_MESH_AVOID)
				local wet = true
				stub(NW, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
				stub(NW.State, "Waters", function() return {{x0 = -9000, y0 = 17000, x1 = -8900, y1 = 17100, key = "w"}} end)
				stub(NW.State, "Areas", function() return {a} end)
				stub(NW.State, "Deep", function() return wet end)
				stub(NB.State, "CostAreas", function() return {a} end)
				NB.KeepMarks()
				wipe(a)
				expect(NW.Pass()).to.equal(1)
				expect(a:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
				wet = false
				expect(NW.Pass()).to.equal(0)
				expect(a:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
			end,
		},
		{
			name = "cost brushes: a mark of the moment that its owner takes off during that second stays off, on an area that has no other mark (a zone turned off, the water gone, a new mesh)",
			func = function()
				local NH, NW = NavMeshNG.NavHurt, NavMeshNG.NavWater
				local a = area(0)
				local lo = a:GetCorner(0)
				local zone = {key = "z", on = true, solids = {{x0 = lo.x, y0 = lo.y, z0 = lo.z - 10, x1 = lo.x + 100, y1 = lo.y + 100, z1 = lo.z + 60}}}
				local wet = false
				stub(NH, "S", NH.New())
				stub(NH.State, "Zones", function() return {zone} end)
				stub(NW, "S", {cuts = {}, marks = {}, ladders = {}, deep = {}})
				stub(NW.State, "Waters", function() return {{x0 = -9000, y0 = 17000, x1 = -8900, y1 = 17100, key = "w"}} end)
				stub(NW.State, "Areas", function() return {a} end)
				stub(NW.State, "Deep", function() return wet end)
				stub(NB.State, "CostAreas", function() return {a} end)
				NB.KeepMarks()

				local function check(on, off)
					on()
					NB.GiveBack()
					wipe(a)
					NB.GiveBack()
					expect(a:GetAttributes()).to.equal(NAV_MESH_AVOID + NAV_MESH_FUNC_COST)
					off()
					NB.GiveBack()
					expect(a:GetAttributes()).to.equal(NAV_MESH_FUNC_COST)
				end

				check(NH.Pass, function() zone.on = false NH.Pass() end)
				zone.on = true
				check(NH.Pass, NH.Pause)
				check(function() wet = true NW.Pass() end, function() wet = false NW.Pass() end)
				check(function() wet = true NW.Pass() end, NW.Pause)

				-- the engine wipes, and a generation begins before the next look: what is not ours is still there
				a:SetAttributes(NAV_MESH_CROUCH)
				NB.GiveBack()
				NH.Pass()
				wipe(a)
				NH.Pause()
				expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_FUNC_COST)
			end,
		},
		{
			name = "cost brushes: watched for a second from the frame one is made, gets an input or goes, never without one; navmeshng_navgen_func_nav 0 = never",
			func = function()
				local a, now, asked = area(0, NAV_MESH_CROUCH), 100, 0
				stub(NB.State, "CostAreas", function() asked = asked + 1 return {a} end)
				stub(NB.State, "Now", function() return now end)
				stub(timer, "Simple", function(_, fn) fn() end)

				for _, class in ipairs({"func_nav_blocker", "func_door", "trigger_hurt"}) do
					event("AcceptInput", fakeEnt(class), "Enable")
					event("OnEntityCreated", fakeEnt(class))
					event("EntityRemoved", fakeEnt(class))
				end

				expect(asked).to.equal(0)
				expect(timer.Exists(ID)).to.beFalse()

				for i, class in ipairs({"func_nav_avoid", "func_nav_prefer"}) do
					expect(event("AcceptInput", fakeEnt(class), "Disable")).to.beNil()
					event("OnEntityCreated", fakeEnt(class))
					event("EntityRemoved", fakeEnt(class))
					expect(asked).to.equal(i * 3)
				end

				expect(timer.Exists(ID)).to.beTrue()
				now = 100.9
				NB.LookAtMarks()
				expect(timer.Exists(ID)).to.beTrue()
				now = 101.1
				wipe(a)
				NB.LookAtMarks()
				expect(a:GetAttributes()).to.equal(NAV_MESH_CROUCH + NAV_MESH_FUNC_COST)
				expect(timer.Exists(ID)).to.beFalse()

				setConvar("navmeshng_navgen_func_nav", "0")
				event("AcceptInput", fakeEnt("func_nav_avoid"), "Enable")
				expect(asked).to.equal(6)
			end,
		},
	},
})
