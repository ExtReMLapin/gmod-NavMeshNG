-- NavCarry (NAVSPLIT2, 2026-12-13): the two cases that tested NavMeshNG.NavCarry (lua/navmeshng/navgen/sv_navcarry.lua of the nav addon: places, mapper marks and ladders carried over to a
-- replaced mesh) were in tests/sv_navparity_test.lua (the parity of the soldier addon); they moved here with the generator's own tests, unchanged. GLuaTest format, server realm, pure.

local NC

-- a fake nav area for NavCarry: only what the code calls, checking its arguments
local function area(id, pos, opt)
	opt = opt or {}
	local a = {id = id, pos = pos, place = "", attrs = 0, calls = {}}

	function a:GetID() return self.id end
	function a:GetCenter() return self.pos end
	function a:GetCorner(k)
		assert(isnumber(k) and k >= 0 and k <= 3, "corner index")
		local h = opt.half or 50
		local d = ({[0] = Vector(-h, -h, 0), Vector(h, -h, 0), Vector(h, h, 0), Vector(-h, h, 0)})[k]

		return self.pos + d
	end
	function a:SetPlace(p) assert(isstring(p), "a place name") self.place = p end
	function a:AddAttributes(m) assert(isnumber(m), "a bit mask") self.attrs = bit.bor(self.attrs, m) end
	function a:IsValid() return true end

	return a
end

return ({
	groupName = "NavMeshNG navmesh carry-over NavCarry (server, pure)",
	beforeEach = function()
		NC = NavMeshNG.NavCarry
	end,
	cases = {
		{
			name = "NavCarry.Match: a point takes the old area under it (inside its rectangle, height within Z_TOL), the nearest floor of two layers; none outside",
			func = function()
				local snap = {areas = {
					{x0 = 0, y0 = 0, x1 = 300, y1 = 300, zlo = 0, zhi = 0, place = "Ground", marks = 0},
					{x0 = 0, y0 = 0, x1 = 300, y1 = 300, zlo = 200, zhi = 200, place = "Roof", marks = NAV_MESH_AVOID},
					{x0 = 600, y0 = 0, x1 = 700, y1 = 100, zlo = 0, zhi = 10, place = "", marks = NAV_MESH_DONT_HIDE},
				}, ladders = {}}
				expect(NC.Match(snap, 100, 100, 5).place).to.equal("Ground")
				expect(NC.Match(snap, 100, 100, 190).place).to.equal("Roof")
				expect(NC.Match(snap, 650, 50, 0).marks).to.equal(NAV_MESH_DONT_HIDE)
				expect(NC.Match(snap, 100, 100, 100)).to.beNil() -- between the floors: neither
				expect(NC.Match(snap, 400, 100, 0)).to.beNil()
				expect(NC.Match(snap, -500, -500, 0)).to.beNil()
			end
		},
		{
			name = "NavCarry.GiveAreas: the new areas get the place and the marks of the old one under their centre; SameLadder spots a ladder already made",
			func = function()
				local snap = {areas = {{x0 = 0, y0 = 0, x1 = 300, y1 = 300, zlo = 0, zhi = 0, place = "Hall", marks = NAV_MESH_AVOID + NAV_MESH_WALK}}, ladders = {}}
				local a, b = area(1, Vector(100, 100, 0)), area(2, Vector(900, 900, 0))
				local r = NC.GiveAreas(snap, {a, b})
				expect(r.places).to.equal(1)
				expect(r.marks).to.equal(1)
				expect(a.place).to.equal("Hall")
				expect(a.attrs).to.equal(NAV_MESH_AVOID + NAV_MESH_WALK)
				expect(b.place).to.equal("")
				expect(NC.SameLadder({top = Vector(0, 0, 100), bottom = Vector(0, 0, 0)}, {{top = Vector(10, 0, 100), bottom = Vector(0, 10, 0)}})).to.beTrue()
				expect(NC.SameLadder({top = Vector(0, 0, 100), bottom = Vector(0, 0, 0)}, {{top = Vector(300, 0, 100), bottom = Vector(300, 0, 0)}})).to.beFalse()
			end
		}
	}
})
