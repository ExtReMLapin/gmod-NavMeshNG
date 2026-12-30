-- What a client can send to the server: the net messages of the addon. Only the viewer has one that goes this way ("navmeshng_navshow": a client asks for the mesh). The receiver is called as the
-- engine calls it (net.Receivers[name](bits, ply)); the timers are captured or removed, nothing is sent. GLuaTest format, server realm, one frame.

local undo = {}

local function stub(tbl, key, fn)
	local was = tbl[key]
	undo[#undo + 1] = function() tbl[key] = was end
	tbl[key] = fn

	return was
end

local function restore()
	for i = #undo, 1, -1 do undo[i]() end

	undo = {}
end

-- a player as the commands see one: role = "guest" | "admin" | "super" | "host"
local function fakePlayer(role, id)
	local p = {role = role, told = 0, longest = 0}
	local function heard(_, a, b)
		local text = tostring(b or a)
		p.told = p.told + 1
		p.longest = math.max(p.longest, #text)
	end

	p.IsValid = function() return true end
	p.IsBot = function() return false end
	p.IsAdmin = function() return role == "admin" or role == "super" or role == "host" end
	p.IsSuperAdmin = function() return role == "super" or role == "host" end
	p.IsListenServerHost = function() return role == "host" end
	p.Nick = function() return role .. " %s%d" end
	p.UserID = function() return id or 987000 end
	p.GetPos = function() return Vector(0, 0, 0) end
	p.ChatPrint = function(_, text) heard(_, text) end
	p.PrintMessage = function(_, kind, text) heard(_, kind, text) end

	return p
end

local NS, NW, F
local reads, timers

local function request(ply)
	return net.Receivers["navmeshng_navshow"](0, ply)
end

local function switch(value)
	local c = GetConVar("navmeshng_navshow")
	local was = c:GetString()
	undo[#undo + 1] = function() c:SetString(was) end
	c:SetString(value)
	expect(c:GetString()).to.equal(value)
end

-- sv_cheats of the bench server is 1: the rule is asked with the value of the case
local function cheats(on)
	local real = NS.Allowed
	stub(NS, "Allowed", function(ply, _, single) return real(ply, on, single) end)
end

return ({
	groupName = "NavMeshNG net messages from a client (server)",
	beforeEach = function()
		undo, timers, reads = {}, {}, 0
		NS, NW, F = NavMeshNG.NavShow, NavMeshNG.NavWave, NavMeshNG.Fault
		NW.Cancel()
		stub(NS, "holders", {}) -- nobody has the mesh yet
		stub(navmesh, "GetAllNavAreas", function() reads = reads + 1 return {} end)
		stub(NavMeshNG, "SafeTimer", function(name, delay, reps, fn) timers[name] = {delay = delay, reps = reps, fn = fn} end)
	end,
	afterEach = function()
		NW.Cancel()
		restore()
	end,
	cases = {
		{
			name = "the server listens to FIVE messages of the addon, navmeshng_navcompare_ask, navmeshng_navshow, navmeshng_navshow_me, navmeshng_rooms_want and navmeshng_zones_want: the shockwave and the progress bar only go to the clients",
			func = function()
				local list = {}

				for name in pairs(net.Receivers) do
					if string.sub(name, 1, 10) == "navmeshng_" then list[#list + 1] = name end
				end

				table.sort(list)
				expect(table.concat(list, " ")).to.equal("navmeshng_navcompare_ask navmeshng_navshow navmeshng_navshow_me navmeshng_rooms_want navmeshng_zones_want")
				expect(util.NetworkStringToID("navmeshng_navwave") > 0).to.beTrue()
				expect(util.NetworkStringToID("navmeshng_navprep_progress") > 0).to.beTrue()
			end
		},
		{
			name = "with the switch at 0 a request reads nothing and sends nothing, for a guest and for an admin",
			func = function()
				switch("0")

				for _, role in ipairs({"guest", "admin", "super"}) do request(fakePlayer(role)) end

				expect(reads).to.equal(0)
				expect(table.Count(timers)).to.equal(0)
			end
		},
		{
			name = "with the switch at 1 and sv_cheats 0 a guest gets nothing (the mesh is not even read), an admin gets one send; a player who is gone gives no error",
			func = function()
				switch("1")
				cheats(false)
				local faults = F.total
				request(fakePlayer("guest"))
				request(NULL)
				request(nil)
				expect(reads).to.equal(0)
				expect(table.Count(timers)).to.equal(0)
				request(fakePlayer("admin", 987011))
				expect(reads).to.equal(1)
				expect(timers["navmeshng_navshow_send_987011"]).to.exist()
				expect(F.total).to.equal(faults)
			end
		},
		{
			name = "BUG: a guest who repeats the request (sv_cheats 1, switch on) cannot make the server read the whole mesh each time: 200 requests in a frame, at most 2 reads",
			func = function()
				switch("1")
				cheats(true)
				local guest = fakePlayer("guest", 987012)

				for _ = 1, 200 do request(guest) end

				expect(reads >= 1).to.beTrue()
				expect(reads <= 2 and "at most 2 reads" or (reads .. " reads")).to.equal("at most 2 reads")
			end
		},
		{
			name = "a request is served again once the send to that player is over, also when its last batch raised an error",
			func = function()
				switch("1")
				cheats(true)
				local guest = fakePlayer("guest", 987017)
				request(guest)
				local t = timers["navmeshng_navshow_send_987017"]
				local real = net.Send
				stub(net, "Send", function() net.Abort() end)

				for _ = 1, t.reps - 1 do t.fn() end

				request(guest)
				expect(reads).to.equal(1)
				stub(net, "Send", function() net.Abort() error("made up") end)
				expect((pcall(t.fn))).to.beFalse()
				net.Send = real
				request(guest)
				expect(reads).to.equal(2)
			end
		},
		{
			name = "BUG: the switch going to 0 stops the send in progress (README: with the switch at 0 nothing runs, no timer)",
			func = function()
				stub(NavMeshNG, "SafeTimer", F.SafeTimer)
				switch("1")
				cheats(true)
				local name = "navmeshng_navshow_send_987013"
				undo[#undo + 1] = function() timer.Remove(name) end
				expect(NS.Send(fakePlayer("guest", 987013))).to.beTrue()
				expect(timer.Exists(name)).to.beTrue()
				switch("0")
				NS.OnSwitch("0") -- what the callback of the convar calls one frame later
				expect(timer.Exists(name)).to.beFalse()
			end
		},
		{
			name = "the switch going to 0 leaves the send that a super admin asked for himself (navmeshng_view_mesh), also when the switch had started it and his box was ticked meanwhile",
			func = function()
				stub(NavMeshNG, "SafeTimer", F.SafeTimer)
				switch("0")

				local function sendOf(ply) return "navmeshng_navshow_send_" .. ply:UserID() end
				local mine, guest, late = fakePlayer("super", 987018), fakePlayer("guest", 987019), fakePlayer("super", 987020)
				local box = {[mine] = 0, [guest] = 1, [late] = 0} -- a guest can tick it too: it gives him nothing

				for ply in pairs(box) do
					ply.GetInfoNum = function(_, name) return name == "navmeshng_view_mesh" and box[ply] or 0 end
					undo[#undo + 1] = function() timer.Remove(sendOf(ply)) end
				end

				net.Receivers["navmeshng_navshow_me"](0, mine) -- the engine tells his box a little later
				cheats(true)
				switch("1")
				NS.Send(guest)
				NS.Send(late)
				box[late] = 1
				switch("0")
				NS.OnSwitch("0")
				expect(timer.Exists(sendOf(guest))).to.beFalse()
				expect(NS.Sending(guest)).to.beFalse()

				for _, ply in ipairs({mine, late}) do
					expect(timer.Exists(sendOf(ply))).to.beTrue()
					expect(NS.Sending(ply)).to.beTrue()
				end

				-- he asks while the switch sends to him: the same send becomes his
				local again = fakePlayer("super", 987021)
				undo[#undo + 1] = function() timer.Remove(sendOf(again)) end
				again.GetInfoNum = function() return 0 end
				switch("1")
				NS.Send(again)
				net.Receivers["navmeshng_navshow_me"](0, again)
				switch("0")
				NS.OnSwitch("0")
				expect(timer.Exists(sendOf(again))).to.beTrue()
			end
		},
		{
			name = "the switch going on sends to the allowed humans only: with sv_cheats 0 the guests are left out",
			func = function()
				cheats(false)
				local guest, admin = fakePlayer("guest", 987014), fakePlayer("admin", 987015)
				stub(player, "GetHumans", function() return {guest, admin} end)
				expect(NS.OnSwitch("1")).to.equal(1)
				expect(timers["navmeshng_navshow_send_987014"]).to.beNil()
				expect(timers["navmeshng_navshow_send_987015"]).to.exist()

				for _, v in ipairs({"0", "-1", "", "abc"}) do expect(NS.OnSwitch(v)).to.equal(0) end
			end
		},
		{
			name = "BUG: an admin who repeats navmeshng_navwave_now while the mesh is being read is in the queue once (each place in it is a whole path search)",
			func = function()
				stub(navmesh, "GetNavAreaCount", function() return 3 end)
				local admin = fakePlayer("admin", 987016)
				local _, first = NW.Start({admin})
				expect(first).to.equal(1)
				local again = 0

				for _ = 1, 50 do
					local _, n = NW.Start({admin})
					again = again + n
				end

				expect(again).to.equal(0)
			end
		}
	}
})
