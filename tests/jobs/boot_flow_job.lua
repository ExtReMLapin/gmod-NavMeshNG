-- THE AUTOMATIC BOOT FLOW ON A REAL MAP, LOAD AFTER LOAD (T03, 2026-12-22), gmod-mcp lua_job, realm server. Run it just after each map load: it waits for the end of the run and says what the flow did, then run
-- tests/sv_t03_boot_live_test.lua (the file against the memory). Nothing is changed by this job but data/t03_boot/<map>.json (what the load before this one left: the SHA-256 of the file, the counts).
--
-- Use a COPY of a map, named t03_boot_<something>.bsp, with no .nav, on a server where navmeshng_navboot is 1 when the map starts. A run writes maps/<map>.nav, data/navmeshng_nav/<map>_cache.json and
-- data/navmeshng_navbackup/<map>_*: delete them with the copy. The story, with args.expect for each load:
--   1. no .nav: "generate"      2. again: "keep"      3. another version of the map under the same name: "generate" (with the same file size too)      4. again: "keep"
--   5. the .nav replaced by another one or edited: "generate"      6. the level changed in the middle of a generation, then loaded again: "generate", then "keep"
-- args: {expect = "generate" | "keep" (nil: not checked), forget = true (no comparison with the load before)}. Returns the figures and problems = {} when all is right.

local opt = job.args or {}
local NB, NP, NS, NR = NavMeshNG.NavBoot, NavMeshNG.NavPrep, NavMeshNG.NavSnap, NavMeshNG.NavRead
local map = game.GetMap()
local path, store = "maps/" .. map .. ".nav", "t03_boot/" .. map .. ".json"
local out = {map = map, problems = {}}

local function problem(...) out.problems[#out.problems + 1] = string.format(...) end

if not job:wait(function() return NB.ranFor == map end, 60) then return {error = "the boot flow did not run: is navmeshng_navboot 1 on this server when the map starts?"} end
if not job:wait(function() return not NB.Working() end, 1800) then return {error = "the boot flow did not end"} end

local last = NB.last
out.verdict, out.act, out.why = last.verdict, last.plan.act, last.plan.why
out.fromCache = last.plan.act == "generate" and NP.last and NP.last.fromCache or false
out.seconds = NP.last and NP.last.seconds
out.ladders = NP.last and NP.last.ladders
out.carry = NP.last and NP.last.carry

local data = file.Read(path, "MOD")
local mesh, why = NR.Parse(data or "")

if mesh then
	out.file = NR.Counts(mesh)
	out.file.sha256, out.file.bytes = util.SHA256(data), #data
else
	problem("%s cannot be read: %s", path, tostring(why))
end

out.live = NavMeshNG.NavSave.RealWorld().counts()
out.live.areas = navmesh.GetNavAreaCount()
out.mapHash = NS.MapHash()

if opt.expect and out.act ~= opt.expect then problem("the flow did \"%s\", expected \"%s\" (%s)", out.act, opt.expect, tostring(out.why)) end

local before = util.JSONToTable(file.Read(store, "DATA") or "")

if before and not opt.forget and mesh then
	out.before = before

	if out.act == "keep" and before.sha256 ~= out.file.sha256 then problem("the mesh was kept but the file is not the one of the load before") end
	if out.act == "keep" and before.mapHash ~= out.mapHash then problem("the mesh was kept on another version of the map") end
	if out.act == "generate" and before.mapHash ~= out.mapHash and out.fromCache then problem("the map is another version, and the mesh was read from the cache of the old one") end
end

for _, k in ipairs({"areas", "links", "spots", "ladders"}) do
	if mesh and out.live[k] ~= out.file[k] then problem("%s: %d in memory, %d in the file", k, out.live[k], out.file[k]) end
end

if mesh then
	file.CreateDir("t03_boot")
	file.Write(store, util.TableToJSON({sha256 = out.file.sha256, mapHash = out.mapHash, act = out.act, counts = out.file}))
end

return out
