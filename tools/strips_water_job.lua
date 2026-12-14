-- strips_water_job.lua (NAVSOTA1 R1 (c), MEASURE ONLY): which sampled cells stand in water? Reads the dump of strips_plan_job.lua (data/navmeshng_strips/<map>_<tag>.dat) and writes
-- data/navmeshng_strips/<map>_<tag>_water.dat: one byte per cell, in the dump's order: 1 = the point 2 u over the cell's floor is in water (util.PointContents has CONTENTS_WATER), 2 = also the point 60 u over it
-- (the body is under the surface), 0 = dry. Nothing else is touched. args: tag (default "best").
-- Run on the SAME map the dump was made on: lua_job {path = "<worktree>\\tools\\navmesh\\strips_water_job.lua", clock = "game", timeout_s = 600, args = {tag = "best"}}
-- Research read: R1 (c).

local A = job.args or {}
local TAG = A.tag or "best"
local name = string.format("navmeshng_strips/%s_%s.dat", game.GetMap(), TAG)
local f = file.Open(name, "rb", "DATA")

if not f then return {error = "no dump " .. name} end

if f:Read(4) ~= "GSTR" then f:Close() return {error = "not a dump"} end

f:ReadLong()
local cell = f:ReadLong()
local n = f:ReadLong()
f:ReadLong()
f:ReadLong()

local o = file.Open(string.format("navmeshng_strips/%s_%s_water.dat", game.GetMap(), TAG), "wb", "DATA")
local v1, v2 = Vector(0, 0, 0), Vector(0, 0, 0)
local CW = CONTENTS_WATER
local wet, deep = 0, 0
local band = bit.band

for c = 1, n do
	local ix, iy, z = f:ReadShort(), f:ReadShort(), f:ReadFloat()
	f:ReadByte()
	f:ReadLong()
	v1:SetUnpacked(ix * cell, iy * cell, z + 2)
	local w = 0

	if band(util.PointContents(v1), CW) ~= 0 then
		w = 1
		wet = wet + 1
		v2:SetUnpacked(ix * cell, iy * cell, z + 60)

		if band(util.PointContents(v2), CW) ~= 0 then w = 2 deep = deep + 1 end
	end

	o:WriteByte(w)

	if c % 20000 == 0 then job:step() end
end

o:Close()
f:Close()

return {map = game.GetMap(), cells = n, feet_in_water = wet, body_under = deep}
