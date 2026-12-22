-- The two undo commands after the mesh they are about was replaced, on a REAL map (gmod-mcp lua_job, realm server). The map is loaded with a .nav the repair and the sliver pass have something to do on
-- (a copy of gm_lakeview). The job runs both passes, replaces the mesh IN MEMORY (nothing is saved), runs both undos and compares the links of the new mesh before and after: not one may change.
--   args.mode = "restore" (default): what navmeshng_nav_restore <name> confirm does: args.nav (default maps/<map>.nav) rebuilt by NavRead.Rebuild. With the file that is loaded it is
--     green (the same ids are the same areas); with ANOTHER mesh of the map (a backup of the mesh there was before ours, or of ours) it is RED on ea6eb10: undo works on unrelated areas.
--   args.mode = "generate": navmeshng_nav_prepare generate replace (args.cell, 26). Green on ea6eb10: the areas are removed one by one, so the engine goes on counting and no id comes back.
-- Reload the map afterwards. Returns {ok, repaired, cut, areas, links, firstId, lost, gained, samples}.

local opt = job.args or {}
local NP, NR, NSL = NavMeshNG.NavPrep, NavMeshNG.NavRepair, NavMeshNG.NavSliver

job:wait(function() return not NR.Running() and not NSL.Running() and not NP.Busy() end, 120)
NR.Run({})
NSL.Run({})
local out = {map = game.GetMap(), repaired = NR.Added(), cut = NSL.Count(), areasBefore = navmesh.GetNavAreaCount()}

local res, why, ended

if opt.mode == "generate" then
	local started, busy = NP.Start({replace = true, cell = opt.cell or 26, updateBlocked = true}, function(r, w) res, why, ended = r, w, true end)

	if not started then return {error = busy} end

	job:wait(function() return ended end, 900)
else
	local mesh, bad = NavMeshNG.NavRead.Parse(file.Read(opt.nav or ("maps/" .. game.GetMap() .. ".nav"), "GAME") or "")

	if not mesh then return {error = bad} end

	res = NavMeshNG.NavRead.Rebuild(mesh)
	job:frames(3)
end

if not res then return {error = why or "no answer"} end

local function links()
	local set, n = {}, 0

	for i, a in ipairs(navmesh.GetAllNavAreas()) do
		for _, b in ipairs(a:GetAdjacentAreas()) do
			n = n + 1
			set[a:GetID() .. ">" .. b:GetID()] = {a, b}
		end

		if i % 500 == 0 then job:step() end
	end

	return set, n
end

local before, n = links()
out.areas, out.links, out.firstId = res.areas, n, navmesh.GetAllNavAreas()[1]:GetID()
out.undoneRepair, out.undoneSliver = NR.Undo(), NSL.Undo()
local after = links()
out.lost, out.gained, out.samples = 0, 0, {}

local function sample(kind, p)
	if #out.samples < 6 then out.samples[#out.samples + 1] = string.format("%s: %s -> %s (%d u apart)", kind, tostring(p[1]:GetCenter()), tostring(p[2]:GetCenter()), p[1]:GetCenter():Distance(p[2]:GetCenter())) end
end

for k, p in pairs(before) do if not after[k] then out.lost = out.lost + 1 sample("lost", p) end end
for k, p in pairs(after) do if not before[k] then out.gained = out.gained + 1 sample("gained", p) end end

out.ok = out.lost == 0 and out.gained == 0

return out
