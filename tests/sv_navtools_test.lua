-- THE BUTTONS OF OUR TOOLS OF THE TOOL GUN (lua/navmeshng/sv_navtools.lua), GLuaTest, server realm: a made-up player presses the keys.

local real, pressed

local function player(mode, class, super)
	return {
		Alive = function() return true end,
		InVehicle = function() return false end,
		IsSuperAdmin = function() return super ~= false end,
		GetInfo = function() return mode end,
		GetActiveWeapon = function() return {IsValid = function() return true end, GetClass = function() return class or "gmod_tool" end} end
	}
end

return {
	groupName = "NavMeshNG the buttons of our tools",
	beforeEach = function()
		real, pressed = NavMeshNG.ToolButtons, {}
		NavMeshNG.ToolButtons = {navmeshng_compare = function(_, button) pressed[#pressed + 1] = button end}
	end,
	afterEach = function() NavMeshNG.ToolButtons = real end,
	cases = {
		{
			name = "BUG (the clicks did nothing when one aimed at the void): each button is heard by its key, whatever one aims at; not with another tool, another weapon, another key, nor for a player who is no super admin",
			func = function()
				local press = hook.GetTable().KeyPress.navmeshng_tools

				for _, key in ipairs({IN_ATTACK, IN_ATTACK2, IN_RELOAD, IN_JUMP}) do press(player("navmeshng_compare"), key) end

				expect(table.concat(pressed, " ")).to.equal("0 1 2")
				press(player("rope"), IN_ATTACK)
				press(player("navmeshng_compare", "weapon_physgun"), IN_ATTACK)
				press(player("navmeshng_compare", "gmod_tool", false), IN_ATTACK)
				expect(#pressed).to.equal(3)
			end
		},
		{
			name = "the tools that have buttons are in the tool gun, and the tool gun itself does nothing with their clicks",
			func = function()
				local tools = weapons.GetStored("gmod_tool").Tool

				for mode in pairs(real) do
					expect(tools[mode]).to.exist()
					for _, k in ipairs({"LeftClick", "RightClick", "Reload"}) do expect(tools[mode][k](tools[mode], {}) and true or false).to.beFalse() end
				end
			end
		}
	}
}
