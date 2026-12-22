-- T09: the list of the files (lua/navmeshng/files.lua) against the files that exist, read through the same path as the addon (a mounted folder, an addon folder or a .gma). GLuaTest format, server
-- realm, no side effect. The .gma itself (the ignore list of addon.json, gmad) is checked by tests/jobs/t09_client_gma.py.

local function strip(text)
	return (text:gsub("%-%-[^\n]*", ""))
end

local function listed()
	local all = {["navmeshng/files.lua"] = true}

	for _, kind in ipairs({"core", "shared", "client", "server"}) do
		for _, e in ipairs(NavMeshNG.LISTS[kind]) do
			all[NavMeshNG.FILES[e] and ("navmeshng/navgen/" .. NavMeshNG.FILES[e]) or e] = kind
		end
	end

	for _, f in pairs(NavMeshNG.FILES) do all["navmeshng/navgen/" .. f] = all["navmeshng/navgen/" .. f] or "server" end

	return all
end

-- the paths a source file names in include, AddCSLuaFile or NavMeshNG.Include
local function named(text)
	local out = {}

	for _, pattern in ipairs({'include%(%s*"([^"]+%.lua)"', 'Include%(%s*"([^"]+%.lua)"', 'AddCSLuaFile%(%s*"([^"]+%.lua)"'}) do
		for path in text:gmatch(pattern) do out[#out + 1] = path end
	end

	return out
end

local function existing()
	local out = {}

	for _, dir in ipairs({"navmeshng/", "navmeshng/navgen/"}) do
		for _, f in ipairs((file.Find(dir .. "*.lua", "LUA"))) do out[#out + 1] = dir .. f end
	end

	return out
end

return ({
	groupName = "NavMeshNG packaging: the file list (T09, server)",
	cases = {
		{
			name = "a. every file of the list, and every file that a source names in an include, exists",
			func = function()
				local missing, seen = {}, 0
				local all = listed()

				for path in pairs(listed()) do
					for _, p in ipairs(named(strip(NavMeshNG.Read(path) or ""))) do all[p] = all[p] or "include" end
				end

				for path in pairs(all) do
					seen = seen + 1

					if not NavMeshNG.exists(path) then missing[#missing + 1] = path end
				end

				table.sort(missing)
				expect(table.concat(missing, ", ")).to.equal("")
				expect(seen >= 36).to.beTrue()
			end
		},
		{
			name = "b. no file is forgotten: each .lua of lua/navmeshng is in the list or included by a file of the list (a file nothing loads is dead weight, or a feature that never runs)",
			func = function()
				local known, orphans = listed(), {}

				for path in pairs(listed()) do
					for _, p in ipairs(named(strip(NavMeshNG.Read(path) or ""))) do known[p] = true end
				end

				local files = existing()
				expect(#files >= 36).to.beTrue()

				for _, path in ipairs(files) do if not known[path] then orphans[#orphans + 1] = path end end

				expect(table.concat(orphans, ", ")).to.equal("")
			end
		},
		{
			name = "c. every module asked for with NavMeshNG.Require has its file or is loaded already",
			func = function()
				local lost, asked = {}, 0

				for path in pairs(listed()) do
					for name in strip(NavMeshNG.Read(path) or ""):gmatch('Require%(%s*"([%w_]+)"') do
						asked = asked + 1

						if not NavMeshNG.FILES[name] and NavMeshNG[name] == nil then lost[#lost + 1] = name .. " (" .. path .. ")" end
					end
				end

				expect(asked > 20).to.beTrue()
				expect(table.concat(lost, ", ")).to.equal("")
			end
		},
		{
			name = "d. the realms: what goes to the players is core, bridge, sh_ and cl_ files, never a sv_ file; the client files and the messages they use are declared by the server",
			func = function()
				for _, kind in ipairs({"core", "shared", "client"}) do
					for _, path in ipairs(NavMeshNG.LISTS[kind]) do expect(path:find("/sv_", 1, true)).to.beNil() end
				end

				for _, path in ipairs(NavMeshNG.LISTS.server) do expect(path:find("/cl_", 1, true)).to.beNil() end

				local messages = 0

				for _, path in ipairs(NavMeshNG.LISTS.client) do
					for name in strip(NavMeshNG.Read(path)):gmatch('net%.%a+%(%s*"([^"]+)"') do
						messages = messages + 1
						expect(util.NetworkStringToID(name) > 0).to.beTrue()
					end
				end

				expect(messages >= 3).to.beTrue()
			end
		}
	}
})
