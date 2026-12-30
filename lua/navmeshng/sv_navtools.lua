-- THE BUTTONS OF OUR TOOLS OF THE TOOL GUN (lua/weapons/gmod_tool/stools/). The tool gun of the game does nothing when its trace hits nothing: flying outside the map one could not go from BEFORE to AFTER (owner, 2026-12-30).
-- So our tools hear the keys themselves; LeftClick, RightClick and Reload of the stools stay those of the game, which do nothing, so the gun never fires.
--   NavMeshNG.ToolButtons[<mode of the tool>] = fn(ply, button)     button: 0 left, 1 right, 2 reload

NavMeshNG = NavMeshNG or {}

NavMeshNG.ToolButtons = {
	navmeshng_compare = function(ply, button) NavMeshNG.NavCompare.Click(ply, button) end,
	navmeshng_roomview = function(ply, button)
		NavMeshNG.RoomsServer.Wanted()
		net.Start("navmeshng_roomtool")
		net.WriteUInt(button, 2)
		net.WriteBool(ply:KeyDown(IN_SPEED))
		net.Send(ply)
	end
}

util.AddNetworkString("navmeshng_roomtool")

local BUTTONS = {[IN_ATTACK] = 0, [IN_ATTACK2] = 1, [IN_RELOAD] = 2}

hook.Add("KeyPress", "navmeshng_tools", function(ply, key)
	local button = BUTTONS[key]

	if not button or not ply:Alive() or ply:InVehicle() then return end

	local weapon = ply:GetActiveWeapon()

	if not IsValid(weapon) or weapon:GetClass() ~= "gmod_tool" then return end

	local press = NavMeshNG.ToolButtons[ply:GetInfo("gmod_toolmode")]

	if press and ply:IsSuperAdmin() then press(ply, button) end
end)
