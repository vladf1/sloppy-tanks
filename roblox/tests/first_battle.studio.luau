-- Client, during the first Team Battle of a fresh Studio playtest. Use a
-- separate module instance and simulated clock so this leaves live HUD state alone.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local scripts = player.PlayerScripts.SloppyTanks
local module = scripts.HudCoach:Clone()
module.Parent = scripts
local Coach = require(module)
local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(320, 568)
frame.BackgroundTransparency = 1
frame.Parent = gui
local tank = Instance.new("Model")
local ok, message = pcall(function()
	Coach.init(frame)
	Coach.layout(Vector2.new(320, 568), true)
	local function update(t, cockpit)
		Coach.update(t, tank, true, true, true, cockpit == true)
		game:GetService("RunService").RenderStepped:Wait()
		local shown = if frame.FirstKO.Visible then frame.FirstKO else frame.Mission
		assert(shown.Visible and shown.AbsoluteSize.X <= frame.AbsoluteSize.X, "phone card width")
		local labels = {}
		for _, child in shown:GetChildren() do
			if child:IsA("TextLabel") then
				assert(child.TextFits, "truncated: " .. child.Text)
				table.insert(labels, child.Text)
			end
		end
		return table.concat(labels, " ")
	end
	tank:SetAttribute("Team", 1)
	assert(update(1):find("Drag"), "initial touch hint")
	assert(update(9):find("stick right"), "Blue opening direction")
	tank:SetAttribute("Team", 2)
	assert(update(9):find("stick left"), "Red opening direction")
	assert(update(9, true):find("stick up"), "cockpit direction")
	Coach.input(true, false)
	assert(update(10):find("Tap fire"), "next step")
	assert(update(10, true):find("Drag FIRE"), "cockpit teaches turning while firing")
	Coach.input(true, true)
	assert(update(11):find("Tap tanks under arrows"), "identify enemies without team colour")
	assert(update(11, true):find("Aim at tanks under arrows"), "cockpit uses the same enemy marker")
	assert(update(18):find("0 KOs"), "finish reward before a knockout")
	assert(update(22):find("FIRST KO"), "return to knockout goal")
	Coach.firstKO(24)
	Coach.pickup("Shield", 24.2)
	assert(update(24.2):find("CAREER POINTS"), "bonus priority")
	assert(update(28):find("Absorbs"), "shield hint")
	Coach.pickup("Shield", 31)
	assert(not update(32):find("Absorbs"), "repeat pickup")
	local hints = require(game.ReplicatedStorage.Shared.Arcade).pickupHints
	for id, hint in hints do
		if id ~= "Shield" then
			Coach.pickup(id, 33)
			assert(update(34):find(hint, 1, true), "missing " .. id)
		end
	end
	Coach.update(34, nil, true, true, true, false)
	assert(not frame.Mission.Visible and not frame.FirstKO.Visible, "hidden during menu")
	Coach.firstKO(40)
	Coach.update(40.01, nil, true, true, true, false)
	assert(update(45):find("CAREER POINTS"), "bonus expired behind respawn")
	assert(not update(49):find("CAREER POINTS"), "bonus never expired")
	Coach.enemyMarked()
	assert(update(51):find("ACE HUNT"), "missing enemy ace tip")
	tank:SetAttribute("Hunted", true)
	tank:SetAttribute("Streak", 3)
	assert(update(52):find("2 KOs to escape"), "missing escape objective")
	tank:SetAttribute("Streak", 4)
	assert(update(53):find("1 KO to escape"), "stale escape count")
	tank:SetAttribute("Streak", 5)
	tank:SetAttribute("Hunted", nil)
	Coach.ace("Escape")
	assert(update(54):find("ESCAPED!"), "escape not shown")
	Coach.ace("Hunt")
	assert(not update(58):find("ACE DOWN"), "duplicate bonus announcement")
	Coach.roundOver()
	for _, feedFirst in { true, false } do
		tank:SetAttribute("Streak", 3)
		tank:SetAttribute("Hunted", not feedFirst)
		if not feedFirst then
			assert(update(58.1):find("MARKED"))
		end
		Coach.ace("Hunt")
		assert(update(58.2):find("ACE DOWN"), "third KO hid hunt")
		tank:SetAttribute("Hunted", true)
		assert(update(59):find("ACE DOWN"), "late mark hid hunt")
		assert(update(62):find("2 KOs"), "mark did not return")
		Coach.roundOver()
	end
	tank:SetAttribute("Hunted", nil)
	tank:SetAttribute("Streak", 1)
	Coach.ace("Hunt")
	assert(update(59):find("ACE DOWN"), "missing hunt after reset")
	local daily = require(game.ReplicatedStorage.Shared.DailyGoals)
	local day = daily.day(workspace:GetServerTimeNow())
	local goals = daily.goals(day)
	Coach.daily(day, 2, 1)
	Coach.daily(day, 3, goals[3].target)
	Coach.daily(day, 2, goals[2].target)
	assert(update(59.5):find("ACE DOWN"), "daily interrupted Hunt")
	assert(update(63):find(goals[2].objective, 1, true), "first target missing")
	assert(update(64):find(goals[2].target .. "/" .. goals[2].target), "stale halfway hint")
	assert(update(67):find(goals[3].objective, 1, true), "second simultaneous target missing")
	Coach.roundOver()
	frame.Size = UDim2.fromOffset(320, 320)
	Coach.layout(Vector2.new(320, 320), true)
	local function compact(t, text)
		Coach.update(t, tank, true, true, true, true)
		task.wait()
		local label = frame.CompactMission
		assert(
			label.Visible and label.Text:find(text, 1, true) and label.TextFits,
			"clipped compact " .. label.Text
		)
	end
	Coach.enemyMarked()
	compact(70, "Hunt")
	Coach.ace("Hunt")
	compact(71, "ACE DOWN")
	Coach.daily(day, 2, goals[2].target)
	local _, today = daily.notice(goals[2], goals[2].target)
	compact(75, today)
	Coach.roundOver()
	Coach.daily(day - 1, 2, 1)
	Coach.update(76, tank, true, true, true, true)
	assert(not frame.CompactMission.Text:find(today, 1, true), "stale objective")
	-- Three consecutive days starting at zero cover all six mid-round metrics.
	for sample = 0, 2 do
		for index, goal in daily.goals(sample) do
			if index > 1 then
				local _, line = daily.notice(goal, goal.target)
				frame.CompactMission.Text = line
				task.wait()
				assert(frame.CompactMission.TextFits, "clipped compact " .. line)
			end
		end
	end
end)
tank:Destroy()
frame:Destroy()
module:Destroy()
assert(ok, tostring(message))
return "first battle phone, bonus and pickups passed"
