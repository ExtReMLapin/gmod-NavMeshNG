-- A DOORWAY SET AT 45 DEGREES (test pass of 2026-12-22, found on rp_downtown_v4c_v2: the corner cafe whose door, a prop_door_rotating, stands at (-989, 324, -195)). Before the obstacle rule its room was joined
-- to the street only through its own window panes; the panes are walls now, and on the 26 u grid (navmeshng_nav_prepare generate coarse, and the grid a map too big for the fine one falls back to) the door
-- itself was never linked: 71 144 u^2 of room are an island. On the 13 u grid (the default) the door is linked. Pure: a made-up world, the product's options.

local NP, NG
local HALF, STEP = 13, 18
local W2 = 48 / 2 -- half the width of the doorway (door01_left.mdl)
local THICK = 4 -- half the thickness of the wall
local S = math.sqrt(0.5)
local REACH = HALF * 2 * S -- how far the corner of the body reaches along a diagonal

-- a wall along (1, -1) through (cx, cy) with a doorway in it, in a floor of 200 u around: the body (a box along the axes) against the two slabs of the wall
local function world(cx, cy)
	local W = {}

	local function free(x, y)
		local dx, dy = x - cx, y - cy
		local across, along = (dx + dy) * S, (dx - dy) * S

		return math.abs(across) >= THICK + REACH or math.abs(along) <= W2 - REACH
	end

	function W.fits(x, y) return free(x, y) end
	function W.fitsLow(x, y) return free(x, y) end

	function W.floor(x, y, zHint)
		if math.abs(x - cx) > 200 or math.abs(y - cy) > 200 or zHint < -20 or zHint > 64 then return nil end

		return 0
	end

	function W.below(x, y, zFrom)
		if zFrom < 0 or math.abs(x - cx) > 200 or math.abs(y - cy) > 200 then return nil, "none" end

		return 0, true
	end

	function W.sweep(ax, ay, _, bx, by)
		for i = 0, 40 do
			local t = i / 40

			if not free(ax + (bx - ax) * t, ay + (by - ay) * t) then return false end
		end

		return true
	end

	W.sweepLow = W.sweep

	function W.deep() return false end
	function W.clear() return true end
	function W.headroom(_, _, _, up) return up end

	return W
end

local function joined(cx, cy, cell)
	local W = world(cx, cy)
	local seeds = {{cx - 100, cy - 100, 0, true}, {cx + 100, cy + 100, 0, true}}
	local P = assert(NP.PlanMesh(W, {seeds = seeds}, NP.PlanOptions({cell = cell, cap = 1000000}, {memMB = 100000})))
	local C = NG.Connectivity(P.G, P.R, P.L, P.keep)

	-- one piece holds both sides
	return C.fractionCells > 0.9
end

return ({
	groupName = "NavMeshNG a doorway at 45 degrees (server, pure)",
	beforeEach = function()
		NP, NG = NavMeshNG.NavPrep, NavMeshNG.Require("NavGen")
		RunString(file.Read("tools/navgen_dev.lua", "MOD"), "tools/navgen_dev.lua")
	end,
	cases = {
		{
			name = "the body walks through it, straight across the wall",
			func = function()
				local W = world(-989.7, 324.6)
				expect(W.sweep(-1049.7, 264.6, 0, -929.7, 384.6, 0)).to.beTrue()
				expect(W.sweep(-1089.7, 324.6, 0, -889.7, 324.6, 0)).to.beFalse()
			end
		},
		{
			name = "the 13 u grid joins the two sides wherever the doorway falls on it",
			func = function()
				local cut = {}

				for dx = 0, 24, 6 do
					for dy = 0, 24, 6 do
						if not joined(-989.7 + dx, 324.6 + dy, 13) then cut[#cut + 1] = dx .. "," .. dy end
					end
				end

				expect(table.concat(cut, " ")).to.equal("")
			end
		},
		{
			name = "BUG: the 26 u grid does too (rp_downtown_v4c_v2, the cafe)",
			func = function()
				local cut = {}

				for dx = 0, 24, 6 do
					for dy = 0, 24, 6 do
						if not joined(-989.7 + dx, 324.6 + dy, 26) then cut[#cut + 1] = dx .. "," .. dy end
					end
				end

				expect(table.concat(cut, " ")).to.equal("")
			end
		}
	}
})
