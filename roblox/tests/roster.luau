--!strict
-- Real roster refreshes on replicated standings, without a Studio server.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local r = require("@lune/roblox")

return function(test, shared, root)
	local function loadRoster(players, kit, ui)
		local storage = { Shared = { Config = shared("Config") }, WaitForChild = rawget }
		local env = {
			game = { Players = players, ReplicatedStorage = storage, GetService = rawget },
			script = { Parent = { HudKit = kit, RoundUI = ui } },
			require = function(module)
				return module
			end,
			UDim2 = r.UDim2,
			Enum = r.Enum,
		}
		local source = fs.readFile(root .. "/src/client/HudRoster.luau")
		return luau.load(source, { environment = env })()
	end

	test("team rank shares a place only with teammates on equal kills and wrecks", function()
		local roster = loadRoster({}, {}, {})
		local match = { GetAttribute = rawget }
		local function check(rows, index, expected, note)
			local rank, actualNote = roster.teamRank(rows, rows[index])
			assert(rank == expected and actualNote == note, rank .. " / " .. actualNote)
		end
		match.Standings = "1,1,0,0,0;2,1,0,0,0;3,1,0,0,0;4,1,0,0,0;5,1,0,0,0;6,1,0,0,7"
		local rows = roster.tallies(match)
		check(rows, 6, "1st of 6", "tied")
		check(rows, 1, "1st of 6", "tied")
		match.Standings = "1,1,2,1,0;2,1,3,8,0;3,1,2,0,0;4,1,2,2,0;5,2,3,8,0;6,1,2,1,7"
		rows = roster.tallies(match)
		check(rows, 6, "3rd of 5", "tied")
		check(rows, 1, "3rd of 5", "tied")
		check(rows, 2, "1st of 5", "by kills")
		check(rows, 4, "5th of 5", "by kills")
	end)

	test("team roster follows late arrivals, wrecks, departures and rematch seats", function()
		local function create(class, props)
			local instance = r.Instance.new(class)
			for key, value in props do
				instance[key] = value
			end
			return instance
		end
		local kit = {
			create = create,
			mix = function() end,
			teamColor = function() end,
			rect = function(parent, x, y, w, h)
				return create("Frame", {
					Parent = parent,
					Position = r.UDim2.fromOffset(x, y),
					Size = r.UDim2.fromOffset(w, h),
				})
			end,
		}
		local portraits = 0
		local ui = {
			portrait = function()
				portraits += 1
			end,
			text = function(parent, text)
				return create("TextLabel", { Parent = parent, Text = text })
			end,
		}
		local players = { LocalPlayer = { UserId = 7 }, GetPlayerByUserId = rawget }
		local roster = loadRoster(players, kit, ui)
		local match = { GetAttribute = rawget }
		local panel = roster.build(r.Instance.new("Frame"), r.Vector2.zero, 696, 216)
		local function show(standings)
			match.Standings = standings
			panel.refresh(roster.tallies(match))
		end
		local function shows(node, text)
			for _, child in node:GetDescendants() do
				if child:IsA("TextLabel") and child.Visible and child.Text == text then
					return true
				end
			end
			return false
		end
		local blue, red = panel.frame.BLUE, panel.frame.RED
		show(nil)
		assert(shows(red, "Waiting for players"))
		show("1,1,4,0,7;2,2,0,0,0;3,2,0,0,0")
		assert(shows(blue, "YOU") and shows(blue, "4"))
		assert(shows(red, "RED · 0 players · 2 bots") and shows(red, "Bots only"))
		show("1,1,4,0,7;2,2,0,0,0;4,2,0,0,-1")
		assert(shows(red, "Joining…") and not shows(red, "Bots only"))
		players[-1] = { DisplayName = "Morgan" }
		show("1,1,4,0,7;2,2,0,0,0;4,2,12,3,-1")
		assert(shows(red, "RED · 1 player · 1 bot") and shows(red, "Morgan"))
		assert(shows(red.Drivers.Player, "12") and shows(red.Drivers.Player, "3"))
		assert(portraits == 2, "a changed score should reuse the avatar")
		show("1,1,0,0,7;4,1,0,0,-1;2,2,0,0,0")
		assert(shows(blue, "Morgan") and not shows(red, "Morgan") and not shows(blue, "12"))
		assert(blue.Drivers.Player.Position.Y.Offset > blue.Drivers.You.Position.Y.Offset)
		show("1,1,0,0,7;2,2,0,0,0")
		assert(not shows(blue, "Morgan") and not blue.Drivers:FindFirstChild("Player"))
		panel.frame:Destroy()
	end)
end
