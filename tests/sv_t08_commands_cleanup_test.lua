-- navmeshng_nav_cleanup deletes files: its arguments and its two convars, with a made-up list of files and file.Delete replaced by a record. Nothing on the disk is read or deleted.
-- GLuaTest format, server realm, one frame.

local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn

	return was
end

-- the value of a convar for the case, through the addon's own change callback (core.lua, store): the archived convar of the server is not touched
local function cache(name, value)
	for _, c in ipairs(cvars.GetConVarCallbacks(name) or {}) do
		if c[2] == "navmeshng_cache" then return c[1](name, "", value) end
	end

	error("no cache callback on " .. name)
end

local function cvar(values)
	for name, v in pairs(values) do
		undo[#undo + 1] = function() cache(name, GetConVar(name):GetString()) end
		cache(name, tostring(v))
	end
end

local function restore()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

local NM
local deleted, printed
local real = {}
local DAY = 86400

local function age(days)
	return os.time() - days * DAY
end

local function cleanup(...)
	deleted = {}

	return NM.Cleanup(NULL, {...})
end

local function text(lines)
	return table.concat(lines, "\n")
end

return ({
	groupName = "NavMeshNG navmeshng_nav_cleanup: arguments and convars (server)",
	beforeEach = function()
		undo, deleted = {}, {}
		NM = NavMeshNG.NavMem
		stub(NavMeshNG, "Host", nil)
		real.Delete = stub(file, "Delete", function(path) deleted[#deleted + 1] = path end)
		real.ListOurFiles = stub(NM, "ListOurFiles", function()
			return {
				{path = "navmeshng_navbackup/a_20260101-000000.nav.dat", time = age(100), size = 10}, {path = "navmeshng_navbackup/a_20260101-000000.json", time = age(100), size = 1},
				{path = "navmeshng_navbackup/a_20260102-000000.nav.dat", time = age(99), size = 10}, {path = "navmeshng_navbackup/a_20260103-000000.nav.dat", time = age(98), size = 10},
				{path = "navmeshng_navbackup/a_20260104-000000.nav.dat", time = age(97), size = 10}, {path = "navmeshng_navdiff/old.json", time = age(60), size = 5}, {path = "navmeshng_navdiff/week.json", time = age(7), size = 5},
				{path = "navmeshng_navdiff/now.json", time = age(0), size = 5}, {path = "navmeshng_nav/a_cache.json", time = age(60), size = 5}, {path = "navmeshng_navdiff/../../maps/gm_construct.nav", time = age(900), size = 5}
			}
		end)
		cvar({navmeshng_nav_cleanup_days = "30", navmeshng_nav_keep_backups = "3"})
	end,
	afterEach = restore,
	cases = {
		{
			name = "with the defaults: the preview deletes nothing; confirm deletes the files over 30 days but the 3 newest backups, the caches and a path that climbs out",
			func = function()
				cleanup()
				expect(#deleted).to.equal(0)
				cleanup("CONFIRM")
				table.sort(deleted)
				expect(table.concat(deleted, " ")).to.equal("navmeshng_navbackup/a_20260101-000000.json navmeshng_navbackup/a_20260101-000000.nav.dat navmeshng_navdiff/old.json")
				cleanup("caches", "confirm")
				expect(#deleted).to.equal(4)
				cleanup("days", "90", "confirm")
				expect(#deleted).to.equal(2)
			end
		},
		{
			name = "BUG: the command the preview gives to copy deletes what the preview listed: `days 90` is repeated in it (without it the default 30 deletes more than was shown)",
			func = function()
				local preview = text(cleanup("days", "90"))
				local shown = 0

				for _ in string.gmatch(preview, "would delete data/") do shown = shown + 1 end

				expect(shown).to.equal(2)
				local cmd = string.match(preview, "to do it: navmeshng_nav_cleanup ([^\n]+)")
				expect(cmd).to.exist()
				cleanup(unpack(string.Explode(" ", string.Trim(cmd))))
				expect(#deleted).to.equal(shown)
			end
		},
		{
			name = "BUG: a negative age is refused: `days -1 confirm` would delete a file written this second",
			func = function()
				cleanup("days", "-1", "confirm")

				for _, path in ipairs(deleted) do expect(path).toNot.equal("navmeshng_navdiff/now.json") end
			end
		},
		{
			name = "the same with the convar: navmeshng_nav_cleanup_days -1 deletes nothing and says so",
			func = function()
				cvar({navmeshng_nav_cleanup_days = "-1"})
				expect(text(cleanup("confirm"))).to.contain("0 or more")
				expect(#deleted).to.equal(0)
			end
		},
		{
			name = "the record (.json) of the newest save of a map is kept with keep_backups 0 as well: it says that the mesh in use is ours; its copy of the replaced file goes",
			func = function()
				local plan = NM.CleanupPlan({
					{path = "navmeshng_navbackup/a_b_20260101-000000.json", time = age(100), size = 1}, {path = "navmeshng_navbackup/a_b_20260102-000000.json", time = age(99), size = 1},
					{path = "navmeshng_navbackup/a_b_20260102-000000.nav.dat", time = age(99), size = 10}, {path = "navmeshng_navbackup/a_20260101-000000.json", time = age(100), size = 1}
				}, os.time(), {days = 30, keepBackups = 0})
				local kept = {}

				for _, f in ipairs(plan.keep) do kept[#kept + 1] = string.match(f.path, "[^/]+$") end

				table.sort(kept)
				expect(table.concat(kept, " ")).to.equal("a_20260101-000000.json a_b_20260102-000000.json")
			end
		},
		{
			name = "a restore that failed left a newer record with no saved mesh: the record kept is the newest one of a save that ended, it is the one of the .nav in use",
			func = function()
				local dir, now = "navmeshng_navbackup/", os.time()
				file.CreateDir("navmeshng_navbackup")

				local function put(name, text)
					undo[#undo + 1] = function() real.Delete(dir .. name) end
					file.Write(dir .. name, text)
				end

				put("t08_unit_20260101-000000.json", util.TableToJSON({map = "t08_unit", saved = {sha256 = "aa"}}))
				put("t08_unit_20260102-000000.json", util.TableToJSON({map = "t08_unit", saved = {sha256 = "bb"}}))
				put("t08_unit_20260103-000000.json", util.TableToJSON({map = "t08_unit", restoredFrom = "x"}))
				put("t08_unit_20260103-000000.nav.dat", "x")
				put("t08_unit_20260104-000000.nav.dat", "x") -- its record could not be written
				local files = {}

				for _, f in ipairs(real.ListOurFiles()) do
					if string.find(f.path, "t08_unit", 1, true) then
						f.time = now - 40 * DAY
						files[#files + 1] = f
					end
				end

				expect(#files).to.equal(5)
				local kept = NM.CleanupPlan(files, now, {days = 30, keepBackups = 0}).keep
				expect(#kept).to.equal(1)
				expect(kept[1].path).to.equal(dir .. "t08_unit_20260102-000000.json")
			end
		},
		{
			name = "a number that is not one (nan, a word, nothing) in `days` never deletes a recent file and raises no error",
			func = function()
				for _, v in ipairs({"nan", "abc", "", "1e400"}) do
					cleanup("days", v, "confirm")

					for _, path in ipairs(deleted) do
						expect(path).toNot.equal("navmeshng_navdiff/now.json")
						expect(path).toNot.equal("navmeshng_navdiff/week.json")
					end
				end

				cleanup("confirm", "days")
				expect(#deleted).to.equal(3)
			end
		},
		{
			name = "BUG: navmeshng_nav_keep_backups or navmeshng_nav_cleanup_days that is empty or a word falls back to its default, with no error",
			func = function()
				for _, name in ipairs({"navmeshng_nav_keep_backups", "navmeshng_nav_cleanup_days"}) do
					for _, v in ipairs({"", "abc"}) do
						cvar({navmeshng_nav_cleanup_days = "30", navmeshng_nav_keep_backups = "3", [name] = v})
						local ok, err = pcall(cleanup, "confirm")
						expect(name .. " '" .. v .. "': " .. (ok and "ok" or tostring(err))).to.equal(name .. " '" .. v .. "': ok")
						expect(#deleted).to.equal(3)
					end
				end
			end
		},
		{
			name = "keep_backups 0 or negative keeps none, a huge one keeps all; the caches stay unless asked, whatever the convars",
			func = function()
				for _, c in ipairs({{"0", 5}, {"-5", 5}, {"1000000", 0}}) do
					cvar({navmeshng_nav_cleanup_days = "30", navmeshng_nav_keep_backups = c[1]})
					cleanup("confirm")
					local backups = 0

					for _, path in ipairs(deleted) do
						if string.StartWith(path, "navmeshng_navbackup/") then backups = backups + 1 end

						expect(path).toNot.equal("navmeshng_nav/a_cache.json")
					end

					expect(c[1] .. ": " .. backups).to.equal(c[1] .. ": " .. c[2])
				end
			end
		}
	}
})
