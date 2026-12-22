-- T10 ROBUSTNESS SWEEP (2026-12-22): the room of the 3D skybox when the sky_camera stands inside a building of the toy. Found on gm_construct_rainy (Workshop 3367068498): the hidden faces of the
-- toy's buildings are TOOLS/TOOLSNODRAW, ES.ShellBox takes the first nodraw brush of a line for the wall of the room, so the box left out is 445 x 637 u in a room of 24 575 x 24 575 and the generator
-- meshes the toy: 21 833 of its 24 702 areas, 177 s and 1.3 GB of Lua instead of about 13 s and 0.12 GB on gm_construct. The nodraw rule is for a FLOOR under the toy's ground (gm_flatgrass).
-- Pure: made-up traces. GLuaTest format, server realm.

local ES

-- walls = {{axis = "x" | "y" | "z", at = number, tex = texture, sky = bool}}: the line meets the nearest one ahead of it
local function tracer(walls)
	return function(from, to)
		local best, bestT

		for _, w in ipairs(walls) do
			local a, b = from[w.axis], to[w.axis]

			if a ~= b then
				local t = (w.at - a) / (b - a)
				if t > 1e-9 and t <= 1 and (not bestT or t < bestT) then best, bestT = w, t end
			end
		end

		if not best then return {Hit = false, HitPos = to, HitSky = false, HitTexture = "**empty**"} end

		return {Hit = true, HitPos = from + (to - from) * bestT, HitSky = best.sky or false, HitTexture = best.tex}
	end
end

local SKY = "TOOLS/TOOLSSKYBOX"
-- the measures of gm_construct_rainy, the camera at the origin
local function room(floorTex)
	return {
		{axis = "x", at = -10859, tex = SKY, sky = true}, {axis = "x", at = 13715, tex = SKY, sky = true},
		{axis = "y", at = -13932, tex = SKY, sky = true}, {axis = "y", at = 10642, tex = SKY, sky = true},
		{axis = "z", at = 4240, tex = SKY, sky = true}, {axis = "z", at = -751, tex = floorTex, sky = floorTex == SKY}
	}
end

local function with(walls, more)
	for _, w in ipairs(more) do walls[#walls + 1] = w end

	return walls
end

return {
	groupName = "T10 sweep: the 3D skybox with the camera inside a toy building (server, pure)",
	beforeAll = function() ES = NavMeshNG.Require("EngineSeeds") end,
	cases = {
		{
			name = "the nodraw inside of a toy building is not the wall of the room: the box goes to the sky brushes on the four sides",
			func = function()
				local building = {
					{axis = "x", at = -327, tex = "TOOLS/TOOLSNODRAW"}, {axis = "x", at = -354, tex = "GM_CONSTRUCT/CONSTRUCT_CONCRETE_GROUND"},
					{axis = "x", at = 116, tex = "TOOLS/TOOLSNODRAW"}, {axis = "x", at = 470, tex = "GM_CONSTRUCT/CONSTRUCT_CONCRETE_GROUND"},
					{axis = "y", at = -232, tex = "TOOLS/TOOLSNODRAW"}, {axis = "y", at = 403, tex = "TOOLS/TOOLSNODRAW"}
				}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(with(room("TOOLS/TOOLSNODRAW"), building)))

				expect(sealed).to.beTrue()
				expect(box[1]).to.beLessThan(-10800)
				expect(box[2]).to.beLessThan(-13900)
				expect(box[4]).to.beGreaterThan(13700)
				expect(box[5]).to.beGreaterThan(10600)
			end
		},
		{
			name = "a nodraw slab under the toy's ground still closes the room at the bottom (gm_flatgrass)",
			func = function()
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(with(room("TOOLS/TOOLSNODRAW"), {{axis = "z", at = -300, tex = "**displacement**"}, {axis = "z", at = -9000, tex = "DEV/GROUND"}})))

				expect(sealed).to.beTrue()
				expect(box[3]).to.beGreaterThan(-900) -- not down to the real map under it
				expect(box[3]).to.beLessThan(-750)
			end
		},
		{
			name = "sky brushes on the four sides and on top, a painted floor and nothing under it (d3_breen_01): the room is closed, down to the lowest floor of the toy",
			func = function()
				-- it was "not sealed", so NP.SkyboxFor left nothing out: 37 311 of the 39 447 areas of d3_breen_01 are in the toy, 238 s and 1.2 GB (d2_lostcoast, gm_fork: same answer)
				local walls = room(SKY)
				walls[#walls] = {axis = "z", at = -85, tex = "METAL/CITADEL_METALWALL076A"}
				walls[#walls + 1] = {axis = "z", at = -735, tex = "COMPOSITE/CITYMAP002A"}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(walls))

				expect(sealed).to.beTrue()
				expect(box[3]).to.beLessThan(-735)
			end
		},
		-- the void between the room and the rest of the map: ES.ShellBox(p, trace, void), void(q) = q is outside of the world and in no brush
		{
			name = "a painted floor with the void and then the real map under it: the room ends at its own floor, the map under it is not left out",
			func = function()
				local walls = room("DEV/GROUND")
				with(walls, {{axis = "z", at = -1759, tex = "CONCRETE/ROOF"}, {axis = "z", at = -11151, tex = "DEV/GROUND"}})
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(walls), function(q) return q.z < -767 and q.z > -1759 end)

				expect(sealed).to.beTrue()
				expect(box[3]).to.beLessThan(-750)
				expect(box[3]).to.beGreaterThan(-900)
			end
		},
		{
			name = "a painted side wall with the void behind it, then the sky brush of the real map: the line stops at the void and the room is not closed by sky",
			func = function()
				local walls = room(SKY)
				walls[2] = {axis = "x", at = 3000, tex = "BRICK/WALL"}
				walls[#walls + 1] = {axis = "x", at = 9000, tex = SKY, sky = true}
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(walls), function(q) return q.x > 3016 and q.x < 8000 end)

				expect(sealed).to.beFalse()
				expect(box[4]).to.beLessThan(3100)
			end
		},
		{
			name = "a nodraw side wall with the void behind it closes the room; the void inside a hollow toy building does not end the line",
			func = function()
				local walls = room(SKY)
				walls[2] = {axis = "x", at = 3000, tex = "TOOLS/TOOLSNODRAW"}
				with(walls, {{axis = "x", at = 400, tex = "BRICK/WALL"}, {axis = "x", at = 9000, tex = SKY, sky = true}})
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), tracer(walls), function(q) return q.x > 416 and q.x < 600 or q.x > 3016 and q.x < 8000 end)

				expect(sealed).to.beTrue()
				expect(box[4]).to.beGreaterThan(2999)
				expect(box[4]).to.beLessThan(3100)
			end
		},
		{
			name = "a sky brush that a brush of the toy runs into has no face for a line that comes out of that brush (d2_coast_01, d3_c17_12): it is met from the void behind it",
			func = function()
				local walls = room(SKY)
				walls[1] = {axis = "x", at = -64, tex = "TOOLS/TOOLSNODRAW"}
				local forward = tracer(walls)
				local function trace(from, to)
					if from.x < to.x and from.x < -2704 then return {Hit = true, HitPos = Vector(-2704, 0, 0), HitSky = true, HitTexture = SKY} end

					return forward(from, to)
				end
				local box, sealed = ES.ShellBox(Vector(0, 0, 0), trace, function(q) return q.x < -2704 end)

				expect(sealed).to.beTrue()
				expect(box[1]).to.beLessThan(-2703)
				expect(box[1]).to.beGreaterThan(-2800)
			end
		},
		{
			name = "the engine's line sees the world only: a brush entity (the fog planes of gm_blighthouse_pr and gm_chinatown3, the clouds of gm_fugu_lawson) is no wall of the room",
			func = function()
				local real, filter = util.TraceLine
				util.TraceLine = function(t) filter = t.filter return real(t) end
				local ok, err = pcall(ES.ShellBox, Vector(0, 0, 0))
				util.TraceLine = real

				assert(ok, err)
				expect(type(filter)).to.equal("function")
				expect(filter(game.GetWorld())).to.beTrue()
				expect(filter(ents.FindByClass("player_manager")[1])).to.beFalse()
			end
		}
	}
}
