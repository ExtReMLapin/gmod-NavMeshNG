-- NAVSPEED4 ( list rank 3): `navmeshng_nav_prepare generate replace` reads the mesh cache (data/navmeshng_nav/<map>_cache.json) when its signature fits,
-- instead of building the mesh again (65 s on gm_lakeview, 0.5 s to read), and writes it after a fresh generation. GLuaTest format, server realm, pure (made-up meshes, a made-up map name;
-- the real map, the byte-identical mesh and the "a changed option forces a fresh generation" run on gm_lakeview are in tools/cache_replace_job.lua).
--   NP.ParseArgs(args).fresh               `fresh` skips the cache for this one command
--   NP.CacheAllowed(a, opts) -> ok, why    the cache is read / written for `generate replace` of the product path (seeds from the spawns), not with `fresh`, seed=mesh, a made-up world or the convar at 0
--   NP.CacheSig(opt)                       one field per input of the mesh: GEN_VERSION, the map file, the cell, the decomposition, every option that changes the areas (nm16 and opts)
--   NP.EncodeCache(snap, sig, extra) / NP.CheckCache(t, sig)   full precision corners (nine significant digits: the same float as the engine's), the climb links `snap.jumps`, the time `snap.at`
--   NP.WriteCache(snap, sig, extra) -> path   NP.ReadCache(sig) -> snap | nil, why   NP.CacheNote(snap) -> the line the command says
-- Research read: 6.2, 9 (rank 3).

local NP
local savedCvars = {}
local files = {}

local function setCvar(name, value)
	local c = GetConVar(name)
	savedCvars[name] = savedCvars[name] or c:GetString()
	c:SetString(tostring(value))
end

local function snapOf(z)
	return {areas = {
		{id = 11, c = {0, 0, z, 26, 0, z, 26, 26, z + 1, 0, 26, z + 1}, to = {12}, attr = 4096},
		{id = 12, c = {26, 0, z, 52, 0, z, 52, 26, z, 26, 26, z}, to = {11}, attr = 0},
		{id = 13, c = {52, 0, z + 40, 78, 0, z + 40, 78, 26, z + 40, 52, 26, z + 40}, to = {}, attr = 1},
	}}
end

return ({
	groupName = "NAVSPEED4 cache read by generate replace (server, pure)",
	beforeAll = function()
		NP = NavMeshNG.NavPrep
	end,
	afterEach = function()
		for name, v in pairs(savedCvars) do GetConVar(name):SetString(v) end

		savedCvars = {}

		for _, p in ipairs(files) do file.Delete(p) end

		files = {}
	end,
	cases = {
		{
			name = "ParseArgs: `fresh` is a word of `generate`, alone it is unknown",
			func = function()
				local a = NP.ParseArgs({"generate", "replace", "fresh"})
				expect(a.fresh).to.beTrue()
				expect(#a.unknown).to.equal(0)
				expect(NP.ParseArgs({"generate", "replace"}).fresh).to.beFalse()
				expect(#NP.ParseArgs({"fresh"}).unknown).to.equal(1)
			end
		},
		{
			name = "CacheAllowed: only a `generate replace` from the spawns, never with fresh, seed=mesh, a made-up world or the convar at 0",
			func = function()
				local ok = NP.CacheAllowed(NP.ParseArgs({"generate", "replace"}))
				expect(ok).to.beTrue()
				expect((NP.CacheAllowed(NP.ParseArgs({"generate", "replace", "fresh"})))).to.beFalse()
				expect((NP.CacheAllowed(NP.ParseArgs({"generate", "replace", "seed=mesh"})))).to.beFalse()
				expect((NP.CacheAllowed(NP.ParseArgs({"generate"})))).to.beFalse() -- not a replacement: the mesh is empty, the fallback has its own cache
				expect((NP.CacheAllowed(NP.ParseArgs({"generate", "replace"}), {world = {}}))).to.beFalse()
				expect((NP.CacheAllowed(NP.ParseArgs({"generate", "replace"}), {spec = {seeds = {}}}))).to.beFalse()
				setCvar("navmeshng_nav_cache_generate", 0)
				local no, why = NP.CacheAllowed(NP.ParseArgs({"generate", "replace"}))
				expect(no).to.beFalse()
				expect(why).to.equal("navmeshng_nav_cache_generate is 0")
			end
		},
		{
			name = "CacheSig: GEN_VERSION, the map file, the cell, the decomposition and every option that changes the mesh each change the signature (a cache of another mesh is never read)",
			func = function()
				local base = NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13})
				expect((NP.SigEqual(base, NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13})))).to.beTrue()
				expect((NP.SigEqual(base, NP.CacheSig({map = "gm_x", bsp = 1235, cell = 13})))).to.beFalse()
				expect((NP.SigEqual(base, NP.CacheSig({map = "gm_x", bsp = 1234, cell = 26})))).to.beFalse()

				local old = table.Copy(base)
				old.gen = base.gen - 1
				expect((NP.SigEqual(old, base))).to.beFalse()

				-- name, a value other than the default
				local options = {
					{"navmeshng_navgen_water", 1}, {"navmeshng_navgen_skybox", 0}, {"navmeshng_navgen_crouch", 0}, {"navmeshng_navgen_decomp", "greedy"},
					{"navmeshng_navgen_attributes", 0}, {"navmeshng_fallback_generate_links", 0}, {"navmeshng_navgen_borders", 0}, {"navmeshng_navgen_edge_rows", 0}, {"navmeshng_navgen_merge", 0}, {"navmeshng_navgen_touch_links", 0},
					{"navmeshng_navgen_shift_hold", 0}, {"navmeshng_navgen_relink", 0}, {"navmeshng_navgen_prune_local", 0}, {"navmeshng_navgen_ledge_walk", 0}, {"navmeshng_navgen_drop_slivers", 0},
					{"navmeshng_navgen_stair_exempt", 0}, {"navmeshng_navgen_entities", 0}, {"navmeshng_navgen_bsp_seeds", 0}, {"navmeshng_navgen_edge_reach", 0}, {"navmeshng_navgen_nudge", 0},
					{"navmeshng_navgen_step_sweep", 0}, {"navmeshng_navgen_stairs_flights", 0}, {"navmeshng_navwater", 0},
					{"navmeshng_navhurt", 0}, {"navmeshng_navbreak", 0}, {"navmeshng_navtrain", 0}, {"navmeshng_navgate", 0},
				}

				for _, o in ipairs(options) do
					local c = GetConVar(o[1])
					expect(c).to.exist()
					local was = c:GetString()
					local value = tostring(o[2])

					-- an option already at the value of the test: use the other one
					if was == value then value = (tonumber(was) or 0) == 0 and "1" or "0" end

					setCvar(o[1], value)
					local changed = NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13})
					expect((NP.SigEqual(base, changed))).to.beFalse()
					setCvar(o[1], was)
					expect((NP.SigEqual(base, NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13})))).to.beTrue()
				end
			end
		},
		{
			name = "EncodeCache / CheckCache: full precision corners (the engine's float), climb links and the time of the build come back; an old format 1 file is refused",
			func = function()
				local sig = NP.CacheSig({map = "gm_x", bsp = 1234, cell = 13})
				local snap = snapOf(-1234.56787)
				snap.areas[1].c[3] = 0.1
				snap.areas[2].c[6] = 12.3456789

				local t = util.JSONToTable(util.TableToJSON(NP.EncodeCache(snap, sig, {jumps = {{1, 3}, {2, 3}}, at = 1760000000})))
				local back, why = NP.CheckCache(t, sig)
				expect(why).to.beNil()
				expect(#back.areas).to.equal(3)

				-- the same float32 as the original in the engine's Vector (a 0.1 rounding would not be)
				expect(Vector(0, 0, back.areas[1].c[3]).z).to.equal(Vector(0, 0, 0.1).z)
				expect(Vector(0, 0, back.areas[2].c[6]).z).to.equal(Vector(0, 0, 12.3456789).z)
				expect(Vector(0, 0, back.areas[1].c[6]).z).to.equal(Vector(0, 0, -1234.56787).z)
				expect(back.jumps[1][1]).to.equal(1)
				expect(back.jumps[1][2]).to.equal(3)
				expect(#back.jumps).to.equal(2)
				expect(back.at).to.equal(1760000000)
				expect(back.areas[3].attr).to.equal(1)

				-- no climb links: an empty list, not nil
				local plain = NP.CheckCache(util.JSONToTable(util.TableToJSON(NP.EncodeCache(snapOf(0), sig))), sig)
				expect(#plain.jumps).to.equal(0)

				-- a file of the earlier format (rounded corners) is refused
				local old = table.Copy(sig)
				old.format = NP.CACHE_FORMAT - 1
				local _, w = NP.CheckCache(util.JSONToTable(util.TableToJSON(NP.EncodeCache(snapOf(0), old))), sig)
				expect(w).to.equal("signature: format")
				expect(NP.CACHE_FORMAT).to.equal(2)

				-- the check sum covers the climb links too
				t.packed.jumps = "9,9," .. t.packed.jumps
				local _, w2 = NP.CheckCache(t, sig)
				expect(w2).to.equal("check sum")
			end
		},
		{
			name = "WriteCache / ReadCache: a file of the map is read back when the signature fits, with the reason when it does not; nothing is written outside data/",
			func = function()
				local sig = NP.CacheSig({map = "gm_navspeed4_test", bsp = 4242, cell = 13})
				local path = NP.CachePath(sig.map)
				files[#files + 1] = path
				file.Delete(path)

				local none, why0 = NP.ReadCache(sig)
				expect(none).to.beNil()
				expect(why0).to.equal("no cache file")

				local written = NP.WriteCache(snapOf(5), sig, {jumps = {{2, 3}}, at = 1760000000})
				expect(written).to.equal(path)
				expect(file.Exists(path, "DATA")).to.beTrue()
				expect(string.sub(path, 1, 14)).to.equal("navmeshng_nav/")

				local snap, why = NP.ReadCache(sig)
				expect(why).to.beNil()
				expect(#snap.areas).to.equal(3)
				expect(snap.at).to.equal(1760000000)
				expect(snap.jumps[1][2]).to.equal(3)

				local other = table.Copy(sig)
				other.cell = 26
				local no, why2 = NP.ReadCache(other)
				expect(no).to.beNil()
				expect(why2).to.equal("signature: cell")

				setCvar("navmeshng_navgen_water", GetConVar("navmeshng_navgen_water"):GetInt() == 0 and 1 or 0) -- the other value than the default (the water rule is ON by default since NAVWADE1)
				local no2, why3 = NP.ReadCache(NP.CacheSig({map = "gm_navspeed4_test", bsp = 4242, cell = 13}))
				expect(no2).to.beNil()
				expect(why3).to.equal("signature: nm16")
			end
		},
		{
			name = "CacheNote: says that the mesh was read from the cache and when it was generated",
			func = function()
				local line = NP.CacheNote({at = 1760000000, areas = {{}, {}, {}}})
				expect(string.find(line, "read from the cache", 1, true)).to.exist()
				expect(string.find(line, "generated at " .. os.date("%Y-%m-%d %H:%M", 1760000000), 1, true)).to.exist()
				expect(string.find(line, "3 walking areas", 1, true)).to.exist()
				expect(string.find(line, "fresh", 1, true)).to.exist() -- how to force a generation
			end
		},
	}
})
