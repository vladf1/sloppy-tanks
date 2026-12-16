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
		assert(not owner.Visible)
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
					records = { kills = true, bestLife = true, damage = true },
					earned = 25,
					reason = "25 PLAY",
				},
			},
		}, size.Y > size.X, false)
		task.wait(0.1)
		assert(#view:GetChildren() == 1, "confetti replayed on layout change")
		local ribbon = view.Results.PersonalBest
		assert(ribbon:FindFirstChildOfClass("TextLabel").TextFits, "personal bests truncated")
		assert(
			ribbon.AbsolutePosition.Y + ribbon.AbsoluteSize.Y
				< view.Results.Career.AbsolutePosition.Y,
			"record overlaps rewards"
		)
		view:ClearAllChildren()
	end
end)
storage:SetAttribute("TopPoints", original)
view:Destroy()
assert(ok, problem)
return "leaderboards fit three viewports and podium records clear the rewards"
