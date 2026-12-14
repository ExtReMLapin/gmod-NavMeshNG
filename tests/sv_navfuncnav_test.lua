-- NAVREVIEW1-d / NM-14 (2026-12-13): the map's func_nav_avoid / func_nav_prefer / func_nav_blocker brushes after OUR generator replaced the mesh.
-- Measured live (tools/func_nav_generated_job.lua, gm_lakeview, 13 610 areas made in Lua): a brush spawned after the mesh marks the areas whose centre is inside it
-- (FUNC_COST, or blocked + NAV_MESH_NAV_BLOCKER), but a brush that already existed when the mesh was replaced leaves NO mark on the new areas (FUNC_COST 1 -> 0, blocked 1 -> 0, still 0
-- after 3 s): the marks are put by the entity when it spawns or gets an input, not by the mesh. The engine's own code does the marking: firing Enable (avoid, prefer) or BlockNav
-- (blocker) again puts them back (measured). Research read: section on func_nav_*, lua/navmeshng/navgen/sv_navcarry.lua.
-- GLuaTest format, server realm, one frame: the entities are behind the seam NB.State.FuncNavEntities / NB.State.Fire, the effect on a real mesh is the job above.

local NB
local saved = {}
local real = {}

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
	},
})
