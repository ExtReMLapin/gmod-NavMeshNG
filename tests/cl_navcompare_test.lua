-- THE TOOL "Compare navmeshes", CLIENT (lua/navmeshng/cl_navcompare.lua, the stool navmeshng_compare) and the three meshes the viewer can hold (cl_navshow.lua), GLuaTest, client realm (on a server this file has no case).

local T, V
local saved

return ({
	groupName = "NavMeshNG compare two navmeshes (client)",
	beforeEach = function()
		if SERVER then return end

		T, V = NavMeshNG.CompareTool, NavMeshNG.NavShowView
		saved = {state = T.state, shown = T.shown, active = T.active, compare = V.Compare, forget = V.Forget, play = surface.PlaySound, say = T.Say}
		surface.PlaySound = function() end
		saved.asked, saved.forgot = {}, {}
		V.Compare = function(which) saved.asked[#saved.asked + 1] = tostring(which) end
		V.Forget = function(which) saved.forgot[#saved.forgot + 1] = which end
		T.Say = function(text) saved.said = text end
		T.active = true
	end,
	afterEach = function()
		if SERVER then return end

		T.state, T.shown, T.active, V.Compare, V.Forget, surface.PlaySound, T.Say = saved.state, saved.shown, saved.active, saved.compare, saved.forget, saved.play, saved.say
	end,
	cases = CLIENT and {
		{
			name = "the tool is in the tool gun with its texts, and its clicks never fire it",
			func = function()
				local tool = weapons.GetStored("gmod_tool").Tool.navmeshng_compare
				expect(tool).to.exist()

				for _, k in ipairs({"name", "desc", "left", "right", "reload"}) do
					local key = "tool.navmeshng_compare." .. k
					expect(language.GetPhrase(key)).toNot.equal(key)
				end

				for _, k in ipairs({"LeftClick", "RightClick", "Reload"}) do expect(tool[k](tool, {})).to.beFalse() end
			end
		},
		{
			name = "the clicks change what is drawn; the one that is not there says what to do",
			func = function()
				T.state, T.shown = {before = {areas = 5, links = 1, ladders = 0}}, "before"
				T.Show("after")
				expect(T.shown).to.equal("before")
				expect(saved.said).to.contain("press R")
				T.state.after = {areas = 3, links = 1, ladders = 0}
				T.Show("after")
				expect(T.shown).to.equal("after")
				T.Show("before")
				expect(table.concat(saved.asked, " ")).to.equal("after before")
			end
		},
		{
			name = "ours is shown when it comes; when the comparison ends, what is gone is forgotten and the mesh of the map is shown",
			func = function()
				local two = {areas = 5, links = 1, ladders = 0}
				T.state, T.shown = {before = two}, "before"
				T.OnState({before = two, after = two}, "Both are ready.")
				expect(T.shown).to.equal("after")
				expect(saved.said).to.equal("Both are ready.")
				T.Show("before")
				T.OnState({before = two, after = two}, "Nothing to do")
				expect(T.shown).to.equal("before")
				T.Show("after")
				T.OnState({}, "")
				expect(T.shown).to.equal("before")
				expect(table.concat(saved.forgot, " ")).to.equal("before after")
			end
		},
		{
			name = "the title says which one it is, in its colour, and the numbers of both",
			func = function()
				T.state, T.shown = {source = "from the addon \"better navmesh\" (Workshop 28)", version = 40, before = {areas = 3786, links = 12, ladders = 2}}, "before"
				local title, color, sub, rows = T.Lines()
				expect(title).to.equal("BEFORE")
				expect(sub).to.equal("The navmesh the game uses, from the addon \"better navmesh\" (Workshop 28)")
				expect(rows[1].areas).to.equal("3,786")
				expect(rows[1].on and not rows[2].on).to.beTrue()
				expect(rows[2].areas).to.equal("-")
				T.shown = "after"
				local other, blue, by = T.Lines()
				expect(other).to.equal("AFTER")
				expect(by).to.contain("version 40")
				expect(color ~= blue).to.beTrue()
				-- somebody broke a window and wondered why it stays red (owner, 2026-12-30)
				expect(T.Note()).to.contain("does not change")
				T.shown = "before"
				expect(T.Note()).to.beNil()
			end
		},
		{
			name = "BUG (the game stopped, 'overflow'): the panel and the screen of the tool gun drawn in turn, whose heights differ, make no font again",
			func = function()
				local real = {ScrH = ScrH, font = surface.CreateFont, rect = surface.DrawRect, line = surface.DrawLine, text = draw.SimpleText, box = draw.RoundedBox, activate = T.Activate}
				local made = 0
				surface.CreateFont = function(...) made = made + 1 return real.font(...) end
				surface.DrawRect, surface.DrawLine, draw.SimpleText, draw.RoundedBox, T.Activate = function() end, function() end, function() end, function() end, function() end

				local ok, err = pcall(function()
					for i = 1, 5 do
						ScrH = real.ScrH
						T.DrawHUD()
						if i == 1 then made = 0 end
						ScrH = function() return 256 end
						T.DrawScreen(256, 256)
					end
				end)

				ScrH, surface.CreateFont, surface.DrawRect, surface.DrawLine, draw.SimpleText, draw.RoundedBox, T.Activate = real.ScrH, real.font, real.rect, real.line, real.text, real.box, real.activate
				expect(ok and "" or tostring(err)).to.equal("")
				expect(made).to.equal(0)
			end
		},
		{
			name = "the question of R is shown in large while the server waits, on the screen and on the tool gun, and goes with the next answer",
			func = function()
				local real, texts = draw.SimpleText, {}
				local rect = surface.DrawRect
				draw.SimpleText, surface.DrawRect = function(t) texts[#texts + 1] = t end, function() end
				T.OnState({}, "", 6)
				local asking = T.Asking()
				local ok, err = pcall(T.DrawScreen, 256, 256)
				draw.SimpleText, surface.DrawRect = real, rect
				expect(ok and "" or tostring(err)).to.equal("")
				expect(asking).to.beGreaterThan(0.9)
				expect(texts[1]).to.equal("R AGAIN")
				T.OnState({}, "", 0)
				expect(T.Asking()).to.beNil()
			end
		},
		{
			name = "a long message is cut into lines, a long word alone keeps its line",
			func = function()
				expect(table.concat(T.Wrap("one two three", 7, string.len), "|")).to.equal("one two|three")
				expect(table.concat(T.Wrap("extraordinary a b", 5, string.len), "|")).to.equal("extraordinary|a b")
			end
		},
		{
			name = "each mesh has its own data: what comes for one does not touch the others, and an error in between puts the live one back",
			func = function()
				local live = V.S
				V.In("a test", function() V.S.n = 7 end) -- made-up names: the copies of somebody who compares stay whole
				expect(V.S == live).to.beTrue()
				expect(V.In("a test", function() return V.S.n end)).to.equal(7)
				expect(V.In("another", function() return V.S.n end)).to.equal(0)
				expect(pcall(V.In, "a test", error, "x")).to.beFalse()
				expect(V.S == live).to.beTrue()
				saved.forget("a test")
				expect(V.In("a test", function() return V.S.n end)).to.equal(0)
			end
		}
	} or {}
})
