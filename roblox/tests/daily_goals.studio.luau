-- Client-only fixtures. Never writes to the server's profile.
local player = game.Players.LocalPlayer
local view = Instance.new("Frame")
view.Parent = player.PlayerGui.SloppyTanksHud
local board = require(player.PlayerScripts.SloppyTanks.HudDaily)
local career = require(player.PlayerScripts.SloppyTanks.HudCareer)
local daily = require(game.ReplicatedStorage.Shared.DailyGoals)
local day = daily.day(workspace:GetServerTimeNow())
local original = player:GetAttributes()
local function check(root, size)
	local offset = root.AbsolutePosition - view.AbsolutePosition
	assert(
		offset.X >= -1
			and offset.Y >= -1
			and offset.X + root.AbsoluteSize.X <= size.X + 1
			and offset.Y + root.AbsoluteSize.Y <= size.Y + 1,
		"board clipped at " .. tostring(size)
	)
	for _, node in root:GetDescendants() do
		if node:IsA("TextLabel") and node.Visible then
			assert(node.TextFits, "truncated " .. node.Text .. " at " .. tostring(size))
		end
	end
end
local function hasText(root, text)
	for _, node in root:GetDescendants() do
		if node:IsA("TextLabel") and node.Text == text and node.Visible then
			return true
		end
	end
	return false
end
local ok, reason = pcall(function()
	for _, w in { 360, 540, 970 } do
		local root = Instance.new("Frame")
		root.Parent = view
		career.result(root, 0, 0, w, 65, "25 PLAY   +   15 WIN   +   10 AWARDS", 15)
		task.wait()
		local label = root.Career.Breakdown
		assert(
			label.TextFits and string.find(label.Text, "15 DAILY"),
			"missing or clipped daily reward at " .. w
		)
		root:Destroy()
	end
	-- Result can arrive first, and the day can change while a Solo report is open.
	local goals = daily.goals(day)
	player:SetAttribute("BestStreak", 5)
	player:SetAttribute("BestKOs", 12)
	player:SetAttribute("SoloTime", 180)
	player:SetAttribute("DailyDay", day - 1)
	player:SetAttribute("Daily1", 1)
	player:SetAttribute("Daily2", goals[2].target)
	player:SetAttribute("Daily3", goals[3].target - 1)
	local report = Instance.new("Frame")
	report.Parent = view
	career.result(report, 0, 0, 360, 25, "BATTLE", nil, nil, false, 625)
	local hint = report.Career.RewardHint
	task.wait()
	assert(hint.Visible and hint.TextFits and string.find(hint.Text, "HONOR GUARD"), hint.Text)
	player:SetAttribute("DailyDay", day)
	task.wait()
	assert(
		hint.Visible and hint.TextFits and string.find(hint.Text, goals[3].objective, 1, true),
		hint.Text
	)
	player:SetAttribute("BestStreak", 4)
	task.wait()
	assert(hint.Visible and string.find(hint.Text, "SKY ACE"), hint.Text)
	player:SetAttribute("BestStreak", 2)
	task.wait()
	assert(hint.Visible and hint.TextFits and string.find(hint.Text, "DAILY"), hint.Text)
	player:SetAttribute("BestKOs", 6)
	task.wait()
	assert(hint.Visible and string.find(hint.Text, "EMBER"), hint.Text)
	player:SetAttribute("BestKOs", 12)
	player:SetAttribute("BestStreak", 5)
	player:SetAttribute("SoloTime", 120)
	task.wait()
	assert(hint.Visible and string.find(hint.Text, "DAILY"), hint.Text)
	player:SetAttribute("Daily3", goals[3].target)
	task.wait()
	assert(hint.Visible and string.find(hint.Text, "AURORA"), hint.Text)
	player:SetAttribute("SoloTime", 180)
	task.wait()
	assert(hint.Visible and hint.TextFits and string.find(hint.Text, "HONOR GUARD"), hint.Text)
	report:Destroy()

	-- A qualifying first run can have a closer daily than the 3-minute trail.
	-- The result may arrive before the current profile and its daily progress.
	player:SetAttribute("SoloTime", 89)
	player:SetAttribute("Daily2", 0)
	player:SetAttribute("Daily3", goals[3].target - 1)
	player:SetAttribute("CareerStatus", "Loading")
	local run = Instance.new("Frame")
	run.Parent = view
	career.result(run, 0, 0, 360, 12, "BATTLE", 5, nil, true, 12)
	local replay = run.Career.RewardHint
	task.wait()
	assert(replay.Visible and string.find(replay.Text, "AURORA"), replay.Text)
	player:SetAttribute("CareerStatus", "Studio")
	task.wait()
	assert(replay.Visible and replay.TextFits and string.find(replay.Text, "DAILY"), replay.Text)
	player:SetAttribute("DailyDay", day - 1)
	task.wait()
	assert(replay.Visible and string.find(replay.Text, "AURORA"), replay.Text)
	player:SetAttribute("DailyDay", day)
	player:SetAttribute("SoloTime", 90)
	task.wait()
	assert(replay.Visible and string.find(replay.Text, "AURORA"), replay.Text)
	run:Destroy()

	local rule, modes, solo = daily.boardText(day, false)
	local tomorrow = daily.goals(day + 1)
	for _, size in
		{
			Vector2.new(320, 568),
			Vector2.new(568, 320),
			Vector2.new(390, 844),
			Vector2.new(844, 390),
			Vector2.new(667, 375),
			Vector2.new(1440, 900),
		}
	do
		player:SetAttribute("DailyDay", day - 1)
		for i, goal in daily.goals(day) do
			player:SetAttribute("Daily" .. i, goal.target)
		end
		view.Size = UDim2.fromOffset(size.X, size.Y)
		local owner = Instance.new("Frame")
		owner.Parent = view
		owner:SetAttribute("Countdown", "0:09")
		local button = board.button(owner, 0, 0, 234, 84)
		board.open(owner)
		task.wait()
		local root = view.DailyGoals.Board
		assert(root.BACK.AbsoluteSize.Y >= 43.5, "small back button at " .. tostring(size))
		assert(not owner.Visible and root.Countdown.Text == "0:09")
		assert(
			hasText(button, "0/3") and hasText(root, "0 / 15 PTS EARNED"),
			"carried over an old day"
		)
		assert(
			hasText(root, rule) and hasText(root, modes) and hasText(root, solo),
			"missing rules"
		)
		check(root, size)
		owner:SetAttribute("Countdown", "0:08")
		player:SetAttribute("Daily2", 1)
		player:SetAttribute("DailyDay", day)
		task.wait()
		assert(root.Countdown.Text == "0:08" and hasText(button, "2/3"))
		assert(hasText(root.Goal2, "1 / " .. daily.goals(day)[2].target))
		assert(hasText(root, rule) and not hasText(root, "TOMORROW"), "premature preview")
		check(root, size)
		player:SetAttribute("Daily2", daily.goals(day)[2].target)
		player:SetAttribute("CareerStatus", "Loading")
		task.wait()
		assert(hasText(root, "LOADING…") and not hasText(root, "TOMORROW"), "loading preview")
		player:SetAttribute("CareerStatus", original.CareerStatus)
		task.wait()
		assert(hasText(button, "3/3") and hasText(root, "COMPLETE   +15 PTS"))
		assert(
			hasText(root, "TOMORROW")
				and hasText(root, tomorrow[2].objective)
				and hasText(root, tomorrow[3].objective),
			"missing tomorrow’s challenges"
		)
		assert(
			hasText(root.Goal2, goals[2].objective) and hasText(root.Goal3, goals[3].objective),
			"changed today’s cards"
		)
		check(root, size)
		player:SetAttribute("DailyDay", day - 1)
		task.wait()
		assert(hasText(root, rule) and not hasText(root, "TOMORROW"), "stale preview")
		owner:Destroy()
		task.wait()
		assert(not view:FindFirstChild("DailyGoals"), "board outlived vote")
	end
end)
view:Destroy()
for _, field in
	{
		"DailyDay",
		"Daily1",
		"Daily2",
		"Daily3",
		"CareerStatus",
		"BestStreak",
		"BestKOs",
		"SoloTime",
	}
do
	player:SetAttribute(field, original[field])
end
assert(ok, tostring(reason))
return "Daily progress, next challenges, date reset, countdown and teardown fit six viewports"
