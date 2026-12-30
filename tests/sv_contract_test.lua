-- WHAT CONTRACT.md PROMISES TO THE AUTHOR OF A BOT (owner, 2026-12-30). What our own files do has its tests beside them (sv_navbreak, sv_navgate, sv_navwater, sv_navhurt, sv_navladderoff); here is what the page says of the
-- calls of an area and of a ladder. The path search of the game needs a bot that lives a few ticks: tests/jobs/contract_job.lua.
-- GLuaTest format, server realm, one frame. The areas are real, high over the spawn.

local made

local function area(ix, iy, up)
	local p = ents.FindByClass("info_player_start")[1]:GetPos() + Vector(ix * 100, iy * 100, 2500 + (up or 0))
	made[#made + 1] = navmesh.CreateNavArea(p, p + Vector(100, 100, 0))

	return made[#made]
end

return {
	groupName = "NavMeshNG the contract for the authors of bots",
	beforeEach = function() made = {} end,
	afterEach = function()
		for i = #made, 1, -1 do if made[i]:IsValid() then made[i]:Remove() end end
	end,
	cases = {
		{
			name = "a blocked area keeps its links and is still given by GetAdjacentAreas, GetNavArea and GetNearestNavArea",
			func = function()
				local A, B = area(0, 0), area(1, 0)
				local p = B:GetCenter() + Vector(0, 0, 5)
				A:ConnectTo(B)
				B:MarkAsBlocked()
				expect(B:IsBlocked()).to.beTrue()
				expect(table.HasValue(A:GetAdjacentAreas(), B)).to.beTrue()
				expect(navmesh.GetNavArea(p, 50) == B).to.beTrue()
				expect(navmesh.GetNearestNavArea(p, false, 200, false, false) == B).to.beTrue()
			end
		},
		{
			name = "a ladder one can only go down is held by the area at its top only, although it names the floor below; one that is off is still held, but names no area",
			func = function()
				local NL = NavMeshNG.Require("NavLadder")

				local function ladder(ix, drop)
					local low, high = area(ix, 0), area(ix, -1, 300)
					local c = low:GetCenter() - Vector(0, 40, 0)
					local lad = NL.Create(c + Vector(0, 0, 300), c, 32, Vector(0, 1, 0))
					made[#made + 1] = lad
					NL.Join(lad, low, high, drop)

					return lad, low, high
				end

				local lad, low, high = ladder(0, true)
				expect(#low:GetLadders()).to.equal(0)
				expect(#high:GetLadders()).to.equal(1)
				expect(lad:GetBottomArea() == low).to.beTrue()

				lad, low, high = ladder(6)
				expect(#low:GetLadders()).to.equal(1)
				for _, a in ipairs({low, high}) do lad:Disconnect(a) end -- as sv_navladderoff.lua does
				expect(#low:GetLadders()).to.equal(1)
				expect(IsValid(lad:GetBottomArea())).to.beFalse()
				expect(IsValid(lad:GetTopForwardArea())).to.beFalse()
			end
		},
		{
			name = "CONTRACT.md names the switch of each thing that is followed while the map runs",
			func = function()
				local page, n = file.Read("CONTRACT.md", "MOD") or "", 0

				for _, f in ipairs((file.Find("navmeshng/live/*.lua", "LUA"))) do
					for name in string.gmatch(file.Read("navmeshng/live/" .. f, "LUA") or "", 'AddCvar%("([%w_]+)"') do
						n = n + 1
						expect(string.find(page, "`" .. name .. "`", 1, true) ~= nil and name).to.equal(name)
					end
				end

				expect(n >= 5).to.beTrue()
			end
		}
	}
}
