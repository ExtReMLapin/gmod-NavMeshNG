-- THE MESH VIEW OF ONE SUPER ADMIN (sv_navshow.lua): the message navmeshng_navshow_me, sent by the box of the Q menu. It works with the server's switch
-- navmeshng_navshow at 0 (that switch and its cheat rule are untouched).
return {
	groupName = "NavMeshNG viewer: a super admin asks for the mesh for itself (server)",
	cases = {
		{
			name = "the panel's rebuild button works for a remote super admin with the server-only rule on; an admin and a guest still start nothing",
			func = function()
				local S, NB = NavMeshNG.ZonesServer, NavMeshNG.NavBoot
				local start, only = S.Start, NB.ServerOnly
				local started = {}
				NB.ServerOnly = function() return true end

				local ok, err = pcall(function()
					for _, role in ipairs({"guest", "admin", "super"}) do
						S.Start = function() started[#started + 1] = role end

						concommand.GetTable()["navmeshng_zones_rebuild"]({IsValid = function() return true end, IsAdmin = function() return role ~= "guest" end,
							IsSuperAdmin = function() return role == "super" end, IsListenServerHost = function() return false end, ChatPrint = function() end,
							PrintMessage = function() end, Nick = function() return role end}, "navmeshng_zones_rebuild", {}, "")
					end
				end)
				S.Start, NB.ServerOnly = start, only
				expect(ok and "" or err).to.equal("")
				expect(table.concat(started, " ")).to.equal("super")
			end
		},
		{
			name = "a super admin and the host of a listen server get one send, an admin and a guest get nothing, a send in progress is not restarted",
			func = function()
				local NS = NavMeshNG.NavShow
				local send, sending = NS.Send, NS.Sending
				local sent, busy = {}, false
				local show = GetConVar("navmeshng_navshow")
				local was = show:GetString()
				show:SetString("0")
				NS.Send = function(ply) sent[#sent + 1] = ply.role end
				NS.Sending = function() return busy end

				local function ply(role)
					return {role = role, IsValid = function() return true end, IsAdmin = function() return role == "admin" or role == "super" end,
						IsSuperAdmin = function() return role == "super" end, IsListenServerHost = function() return role == "host" end}
				end

				local receive = net.Receivers["navmeshng_navshow_me"]
				local ok, err = pcall(function()
					for _, role in ipairs({"guest", "admin", "super", "host"}) do receive(0, ply(role)) end
					busy = true
					receive(0, ply("super"))
				end)
				NS.Send, NS.Sending = send, sending
				show:SetString(was)
				expect(ok and "" or err).to.equal("")
				expect(table.concat(sent, " ")).to.equal("super host")
			end
		},
		{
			name = "the mesh is another one (the end of a generation): who has the old one is told once, and the send that still runs stops",
			func = function()
				local NS = NavMeshNG.NavShow
				local start, write, send = net.Start, net.WriteUInt, net.Send
				local told = {}
				local ply = {IsValid = function() return true end, UserID = function() return 9002 end, IsAdmin = function() return true end}
				local ok, err = pcall(function()
					expect(NS.Send(ply)).to.beTrue()
					expect(NS.Sending(ply)).to.beTrue()
					net.Start = function(name) told[#told + 1] = name end
					net.WriteUInt = function(v) told[#told + 1] = v end
					net.Send = function(to) told[#told + 1] = to == ply and "ply" or "?" end
					expect(NS.MeshChanged()).to.equal(1)
					expect(NS.MeshChanged()).to.equal(0) -- told once: the client asks again when it still wants it
				end)
				net.Start, net.WriteUInt, net.Send = start, write, send
				local left = NS.Sending(ply)
				timer.Remove("navmeshng_navshow_send_9002")
				expect(ok and "" or tostring(err)).to.equal("")
				expect(left).to.beFalse()
				expect(table.concat(told, " ")).to.equal("navmeshng_navshow 0 ply")
				expect(hook.GetTable().NavMeshNG_MeshReady.navmeshng_navshow).to.exist()
			end
		},
	}
}
