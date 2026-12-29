-- THE TABLE OF THE FLAGS OF AN AREA (owner, 2026-12-29: every NAV_MESH flag, whether this addon sets it, and when). It is in DETAILS.md; the list of the flags is the game's own: the NAV_MESH_ globals of the server.
-- GLuaTest format, server realm, one frame.

return {
	groupName = "NavMeshNG the table of the NAV_MESH flags (server)",
	cases = {
		{
			name = "DETAILS.md has one line for each NAV_MESH_ global of the game, with its value, and none for a flag that does not exist; the flags the generator computes are said to be set",
			func = function()
				local rows, wrong, n = {}, {}, 0

				for name, value, set in string.gmatch(file.Read("DETAILS.md", "MOD") or "", "\n| `(NAV_MESH_[%u_]+)` | (%d+) | [^|\n]+ | (%l+)") do
					if rows[name] then wrong[#wrong + 1] = name .. ": two lines" end
					rows[name] = {value = tonumber(value), set = set}
				end

				for name, value in pairs(_G) do
					if isstring(name) and string.StartWith(name, "NAV_MESH_") then
						n = n + 1
						local row = rows[name]
						-- the last bit makes the global a negative number
						if not row then wrong[#wrong + 1] = name .. ": no line" elseif row.value ~= value % 2 ^ 32 then wrong[#wrong + 1] = name .. ": is " .. value % 2 ^ 32 end
					end
				end

				for name in pairs(rows) do
					if _G[name] == nil then wrong[#wrong + 1] = name .. ": the game has no such flag" end
				end

				for name in pairs(NavMeshNG.Require("NavGen").ATTR) do
					local row = rows["NAV_MESH_" .. name]
					if row and row.set ~= "yes" then wrong[#wrong + 1] = name .. ": the generator sets it" end
				end

				table.sort(wrong)
				expect(n > 0).to.beTrue()
				expect(table.concat(wrong, ", ")).to.equal("")
			end
		}
	}
}
