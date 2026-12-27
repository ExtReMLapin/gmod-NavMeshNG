-- NAV-CROUCHGATE (navcrouch2, 2026-12-13): the gate was RED with the product's cover (decomp best) and CROUCH on (cross_fail 6 against 3). Two of the pairs were the engine's low room at
-- (-2938, -962, -13): a CROUCH cell whose roof is 45.6 u over the floor, so the crouched body (45 u) "fits" by 0.6 u at the cell centre, but the area made of the cell reaches half a cell
-- further, up to 1.5 u higher on the ramp, and every sweep starts 1 u above the floor: the body hit the roof at the area's edge. A third was the same thing under a STANDING roof edge at
-- (-1970, 6325, -229): 0.3 u to spare at the cell and a ramp of 0.27 under half a cell. The fix: the `fits` tests of NG.TraceWorld ask for opt.headroom (NG.DEFAULTS.headroom = 2 u,
-- convar navmeshng_navgen_headroom) more free air over the body. GLuaTest format, server realm; the world cases need gm_construct (they pass on another map).
--   NG.TraceWorld({headroom = n})   W.fits / W.fitsLow prove the body with n u more of free air over its top
--   NG.DEFAULTS.headroom            2
--   NP.Headroom(override)           the convar, clamped to 0..6

local NG, NP

local function onConstruct()
	return game.GetMap() == "gm_construct"
end

return ({
	groupName = "NavMeshNG navmesh generator free air over the body (NAV-CROUCHGATE, server)",
	beforeEach = function()
		NavMeshNG.Include("navmeshng/navgen/sv_navgen.lua")
		NG = NavMeshNG.NavGen
		NP = NavMeshNG.NavPrep or NavMeshNG.NavPrepare
	end,
	cases = {
		{
			name = "the default is 2 u (the lift of an area), the convar exists with that default and a written reason, NP.Headroom clamps it to 0..6, GEN_VERSION moved",
			func = function()
				expect(NG.DEFAULTS.headroom).to.equal(2)
				expect(GetConVar("navmeshng_navgen_headroom")).to.exist()
				expect(GetConVar("navmeshng_navgen_headroom"):GetDefault()).to.equal("2")
				expect(#GetConVar("navmeshng_navgen_headroom"):GetHelpText() > 200).to.beTrue()
				expect(NP.Headroom()).to.equal(2)
				expect(NP.Headroom(9)).to.equal(6)
				expect(NP.Headroom(-3)).to.equal(0)
				expect(NP.Headroom(0)).to.equal(0)
				expect(NP.GEN_VERSION >= 10).to.beTrue()
			end
		},
		{
			name = "a mesh made with another headroom has another cache signature (the default adds nothing: a cache of the default stays valid)",
			func = function()
				local cv = GetConVar("navmeshng_navgen_headroom")
				local old = cv:GetString()
				local base = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16

				cv:SetString("4")
				local other = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16
				cv:SetString("0")
				local zero = NP.CacheSig({map = "gm_construct", bsp = 1}).nm16
				cv:SetString(old)

				expect(base ~= other).to.beTrue()
				expect(base ~= zero).to.beTrue()
				expect(other ~= zero).to.beTrue()
				expect(NP.CacheSig({map = "gm_construct", bsp = 1}).nm16).to.equal(base)
			end
		},
		{
			name = "gm_construct low room (-2938, -962): the crouched body fits by 0.6 u at the cell with no headroom (the old rule, the gate's red pair), not with the default",
			func = function()
				if not onConstruct() then return end

				local exact, wide = NG.TraceWorld({headroom = 0, crouchHeight = 45}), NG.TraceWorld({crouchHeight = 45}) -- the crouched body of that time
				local z = exact.floor(-2938, -962, -13)

				expect(z).to.exist()
				expect(exact.fitsLow(-2938, -962, z)).to.beTrue()
				expect(wide.fitsLow(-2938, -962, z)).to.beFalse() -- 45.6 u of air: 45 + 2 asked
			end
		},
		{
			name = "gm_construct: the same hull passes a plain room, a corridor and the standing body in open air with the default headroom (nothing is lost where the roof is high)",
			func = function()
				if not onConstruct() then return end

				local wide = NG.TraceWorld()
				-- the roof of the map (open sky over the floor) and the lake room: the standing body has far more than 74 u
				local z = wide.floor(800, -1500, 1140)

				expect(z).to.exist()
				expect(wide.fits(800, -1500, z)).to.beTrue()
				expect(wide.fitsLow(800, -1500, z)).to.beTrue()
			end
		},
		{
			name = "gm_construct (-1885, 6409): a standing cell with under 1 u of air to spare under a roof edge is kept with headroom 0, dropped at 2 (the roof edge of the same low room)",
			func = function()
				if not onConstruct() then return end

				local W0, W2 = NG.TraceWorld({headroom = 0}), NG.TraceWorld({headroom = 2})
				local z = W0.floor(-1885, 6409, -230)

				expect(z).to.exist()
				expect(W0.fits(-1885, 6409, z)).to.beTrue()
				expect(W2.fits(-1885, 6409, z)).to.beFalse()
			end
		}
	}
})
