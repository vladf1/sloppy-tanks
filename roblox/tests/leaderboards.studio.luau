-- Run from a Client probe in Studio. Fixtures stay local to the test client.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local scripts = player.PlayerScripts.SloppyTanks
local leaders = require(scripts.HudLeaders)
local podium = require(scripts.HudPodium)
local storage = game.ReplicatedStorage
local view = Instance.new("Frame")
view.Name = "RankTest"
view.Parent = gui
local rows = {}
for i = 1, 10 do
	table.insert(rows, {
		userId = if i == 3 then player.UserId else -i,
		score = 100000 - i,
		name = "Driver " .. i,
	})
end
local snapshot = game.HttpService:JSONEncode({ rows = rows })
local function driver(id, stars)
	return {
		userId = -id,
		id = id,
		name = "Driver " .. id,
		team = 2,
		kills = 18 - id,
		deaths = 1,
		damage = 1200,
		stars = stars,
	}
end

local function checkStars(root, expected)
	for _, tile in root:GetChildren() do
		local badge = tile:FindFirstChild("ServiceStars")
		if badge then
			local count = badge.Count.Text
			assert(expected[count] == badge.Unit.Text, "unexpected star badge " .. count)
			expected[count] = nil
			assert(badge.Count.TextFits and badge.Unit.TextFits, "truncated star count " .. count)
			local portrait = tile.Frame
			assert(
				portrait.AbsolutePosition.X + portrait.AbsoluteSize.X < badge.AbsolutePosition.X
					and badge.AbsolutePosition.X + badge.AbsoluteSize.X
						< tile.AbsolutePosition.X + tile.AbsoluteSize.X,
				"star badge outside its corner"
			)
		end
	end
	assert(not next(expected), "missing star badge")
end
local function check(root, size)
	local offset = root.AbsolutePosition - view.AbsolutePosition
	assert(
		offset.X >= -1
			and offset.Y >= -1
			and offset.X + root.AbsoluteSize.X <= size.X + 1
			and offset.Y + root.AbsoluteSize.Y <= size.Y + 1,
		"clipped at " .. tostring(size)
	)
	for _, node in root:GetDescendants() do
		if (node:IsA("TextLabel") or node:IsA("TextButton")) and node.Visible then
			assert(node.TextFits, "truncated " .. node.Text .. " at " .. tostring(size))
		end
	end
end
local original = storage:GetAttribute("TopPoints")
local ok, problem = pcall(function()
	for _, size in { Vector2.new(390, 844), Vector2.new(844, 390), Vector2.new(1440, 900) } do
		view.Size = UDim2.fromOffset(size.X, size.Y)
		local owner = Instance.new("Frame")
		owner.Parent = view
		owner:SetAttribute("Countdown", "0:08")
		leaders.open(owner)
		task.wait(0.15)
		assert(not owner.Visible, "leaderboard owner still visible")
		local root = view.Leaderboards.Rankings
		check(root, size)
		for _, count in { 1, 5 } do
			storage:SetAttribute(
				"TopPoints",
				game.HttpService:JSONEncode({ rows = table.move(rows, 1, count, 1, {}) })
			)
			task.wait(0.05)
			local first = root:FindFirstChild("Rank1", true)
			assert(first and first.Size.Y.Offset > 200, "missing top player")
			if count > 1 then
				local second = root:FindFirstChild("Rank2", true)
				assert(
					first.AbsolutePosition.Y + first.AbsoluteSize.Y < second.AbsolutePosition.Y
						or first.AbsolutePosition.X + first.AbsoluteSize.X
							< second.AbsolutePosition.X,
					"ranks overlap"
				)
			end
			check(root, size)
		end
		storage:SetAttribute("TopPoints", snapshot)
		task.wait(0.1)
		assert(root:FindFirstChild("Rank10", true), "missing tenth player")
		check(root, size)
		owner:Destroy()
		task.wait()
		assert(not view:FindFirstChild("Leaderboards"), "overlay outlived its owner")
		storage:SetAttribute("TopPoints", original)
		podium.show(view, {
			winner = 1,
			scores = { 60, 42 },
			rows = {
				{
					userId = player.UserId,
					id = 1,
					team = 1,
					kills = 19,
					deaths = 2,
					bestSpree = 12,
					damage = 2250,
					name = "Driver",
					stars = 1,
					records = { kills = true, bestLife = true, damage = true },
					earned = 25,
					reason = "25 PLAY",
				},
				driver(2, 24),
				driver(3, 999),
			},
		}, size.Y > size.X, false)
		task.wait(0.1)
		assert(#view:GetChildren() == 1, "confetti replayed on layout change")
		checkStars(view.Results, { ["1"] = "STAR", ["24"] = "STARS", ["999"] = "STARS" })
		local ribbon = view.Results.PersonalBest
		assert(ribbon:FindFirstChildOfClass("TextLabel").TextFits, "personal bests truncated")
		assert(
			ribbon.AbsolutePosition.Y + ribbon.AbsoluteSize.Y
				< view.Results.Career.AbsolutePosition.Y,
			"record overlaps rewards"
		)
		view:ClearAllChildren()
		podium.show(view, {
			winner = 2,
			scores = { 3, 31 },
			rows = {
				driver(2, 1000),
				driver(3, 0),
				{ userId = 0, id = 4, name = "Bot", team = 1, kills = 3, deaths = 0, bot = true },
			},
		}, size.Y > size.X, false)
		task.wait()
		checkStars(view.Results, { ["999+"] = "STARS" })
		view:ClearAllChildren()
	end
end)
storage:SetAttribute("TopPoints", original)
view:Destroy()
assert(ok, problem)
return "leaderboards, podium records and Service Star counts fit three viewports"
