-- Run locally on the hangar. Force the phone branch for the fixture only.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local controls = require(scripts.Controls)
local reports = require(scripts.HudReport)
local garage = require(scripts.HudGarage)
local host = Instance.new("Frame")
host.Parent = player.PlayerGui.SloppyTanksHud
local report = reports.build(host)
local original = controls.phone
local originalNote = garage.noteRewards
local originalPoints = player:GetAttribute("CareerPoints")
local ok, reason = pcall(function()
	-- Keep these simulated rewards out of the visit's discovery badges.
	local startPoints, endPoints
	garage.noteRewards = function(before, points)
		startPoints, endPoints = before, points
	end
	controls.phone = function()
		return true
	end
	for _, scenario in
		{
			{
				outcome = "TANK DESTROYED",
				elapsed = 138.4,
				time = "2:18",
				earned = 16,
				points = 40,
				daily = 5,
				previous = { kills = 2, longestLife = 115, damage = 900 },
				records = true,
				cause = { weapon = "Interception", killer = "THUNDERCLAP" },
				caption = "Shell collision blast  ·  THUNDERCLAP",
			},
			{
				outcome = "TANK DESTROYED",
				elapsed = 90,
				time = "1:30",
				earned = 7,
				points = 40,
				previous = { kills = 123, longestLife = 180 },
				killLabel = "KOs · BEST 123",
				cause = { weapon = "Mine", ownGoal = true, killer = "Driver" },
				caption = "Mine explosion  ·  Self-inflicted",
			},
			{
				outcome = "TANK DESTROYED",
				elapsed = 90,
				time = "1:30",
				earned = 7,
				points = 40,
				previous = { kills = 6, longestLife = 180 },
				killLabel = "KOs · TIED BEST",
				cause = { weapon = "Drum" },
				caption = "Exploding barrel",
			},
			{
				outcome = "SURVIVED",
				elapsed = 600,
				cause = { weapon = "Mine" },
				time = "10:00",
				earned = 50,
				mastery = { "Trail" },
				points = 50,
				daily = 10,
			},
			{
				outcome = "TANK DESTROYED",
				elapsed = 187.5,
				time = "3:07",
				earned = 15,
				mastery = { "Trail" },
				points = 140,
			},
			{
				outcome = "BATTLE ENDED",
				elapsed = 37.3,
				time = "0:37",
				earned = 0,
				points = 0,
				early = true,
				cause = { weapon = "Rocket" },
			},
			{ outcome = "TANK DESTROYED", elapsed = 18.3, time = "0:18", earned = 0, points = 405 },
			{
				outcome = "TANK DESTROYED",
				elapsed = 30,
				time = "0:30",
				earned = 0,
				points = 25,
				firstKO = true,
			},
		}
	do
		player:SetAttribute("CareerPoints", scenario.points)
		host.Size = UDim2.fromOffset(390, 844)
		report.show({
			solo = true,
			mapName = "Neighborhood",
			mapId = "Neighborhood",
			difficulty = "Normal",
			winner = if scenario.elapsed == 600 then 1 else 2,
			elapsed = scenario.elapsed,
			endedEarly = scenario.early,
			cause = scenario.cause,
			scores = { 0, 0 },
			rows = {
				{
					id = 1,
					userId = player.UserId,
					team = 1,
					kills = 6,
					deaths = 1,
					damage = 859,
					previous = scenario.previous,
					earned = scenario.earned,
					daily = scenario.daily,
					mastery = scenario.mastery,
					firstKO = scenario.firstKO,
					postPoints = if scenario.firstKO then scenario.points else nil,
					reason = if scenario.early
						then "RUN ENDED EARLY"
						elseif scenario.earned == 0 then "SURVIVE 60s TO EARN"
						else "25 PLAY",
				},
			},
		})
		local frame = report.frame
		local holder = frame:FindFirstChild("Outcome", true).Parent
		if scenario.firstKO then
			local result = frame:FindFirstChild("Career", true)
			assert(startPoints == 20 and endPoints == 25, "missed the first-KO reward")
			assert(result.EQUIP.Visible and result.TrailReveal.Visible)
			assert(result.Breakdown.Text == "SURVIVE 60s TO EARN")
			local shown = {}
			for _, node in result:GetChildren() do
				if node:IsA("TextLabel") and node.Visible then
					shown[node.Text] = true
				end
			end
			assert(shown["+5"] and shown["FIRST KO"] and shown["SOLAR FLARE UNLOCKED!"])
		elseif scenario.mastery then
			local result = frame:FindFirstChild("Career", true)
			assert(result.EQUIP.Visible and result.TrailReveal.Visible)
			if scenario.points == 50 then
				assert(string.find(result.RewardHint.Text, "AURORA"))
			else
				local found = false
				for _, node in result:GetChildren() do
					if node:IsA("TextLabel") and node.Text == "AURORA UNLOCKED!" then
						found = true
					end
				end
				assert(found)
			end
		end
		assert(holder.Outcome.Text == scenario.outcome)
		assert(holder.Arena.Text == "NEIGHBORHOOD   ·   NORMAL")
		local cause = holder:FindFirstChild("Cause")
		assert((cause and cause.Text) == scenario.caption, "unexpected Solo cause")
		assert(
			holder.longestLife.Value.Text == scenario.time
				and holder.kills.Value.Text == "6"
				and holder.damage.Value.Text == "859"
		)
		assert(holder.kills.Label.Text == (scenario.killLabel or "KOs"), holder.kills.Label.Text)
		if scenario.records then
			assert(
				holder.Records.Text == "2 NEW PERSONAL BESTS"
					and holder.longestLife:FindFirstChildOfClass("ImageLabel")
					and holder.kills:FindFirstChildOfClass("ImageLabel")
					and not holder.damage:FindFirstChildOfClass("ImageLabel")
			)
		else
			assert(not holder:FindFirstChild("Records"))
			assert(
				not holder.kills:FindFirstChildOfClass("ImageLabel"),
				"unexpected KO record star"
			)
		end
		for _, size in
			{
				Vector2.new(320, 568),
				Vector2.new(568, 320),
				Vector2.new(390, 844),
				Vector2.new(844, 390),
			}
		do
			host.Size = UDim2.fromOffset(size.X, size.Y)
			frame.UIScale.Scale = math.min(
				1,
				(size.X - 32) / frame.Size.X.Offset,
				(size.Y - 32) / frame.Size.Y.Offset
			)
			task.wait()
			if cause then
				assert(
					cause.AbsolutePosition.Y
						>= holder.Outcome.AbsolutePosition.Y + holder.Outcome.AbsoluteSize.Y - 1
				)
				assert(
					cause.AbsolutePosition.Y + cause.AbsoluteSize.Y
						<= holder.kills.AbsolutePosition.Y
				)
			end
			local again, menu =
				frame:FindFirstChild("PlayAgain", true), frame:FindFirstChild("MainMenu", true)
			assert(
				again.AbsolutePosition.X + again.AbsoluteSize.X < menu.AbsolutePosition.X
					and again.AbsolutePosition.Y == menu.AbsolutePosition.Y
			)
			for _, node in frame:GetDescendants() do
				if node:IsA("TextButton") and node.Visible then
					assert(
						node.AbsoluteSize.Y >= 43.5,
						"small action " .. node.Name .. " at " .. tostring(size)
					)
				elseif node:IsA("TextLabel") and node.Visible and #node.Text > 1 then
					assert(node.TextFits, "clipped " .. node.Text .. " at " .. tostring(size))
				end
			end
		end
		report.hide()
	end
end)
controls.phone = original
-- The last report still watches CareerPoints while hidden. Let its deferred
-- Destroying handler disconnect before restoring the live reward callback.
host:Destroy()
task.wait()
garage.noteRewards = originalNote
player:SetAttribute("CareerPoints", originalPoints)
assert(ok, tostring(reason))
return "Solo results fit four phone sizes for losses, wins, early ends and personal bests"
