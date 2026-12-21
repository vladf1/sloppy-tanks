-- Client probe. Apply late profile updates to a local preview in both orientations.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local start = require(scripts.HudStart)
local hangar = require(scripts.HangarArt)
local layout = require(game.ReplicatedStorage.Shared.Layout)
local career = require(game.ReplicatedStorage.Shared.Career)
local original = player:GetAttributes()
local times = {}
for _, map in layout.order do
	local field = career.soloFields(map, "Hard")
	table.insert(times, field)
end
local host = Instance.new("Frame")
host.Parent = player.PlayerGui.SloppyTanksHud
local ok, reason = pcall(function()
	for _, size in
		{
			Vector2.new(320, 568),
			Vector2.new(568, 320),
			Vector2.new(390, 844),
			Vector2.new(844, 390),
			Vector2.new(1440, 900),
		}
	do
		local tall = size.Y > size.X
		host.Size = UDim2.fromOffset(size.X, size.Y)
		player:SetAttribute("SoloTime_Harbor_Easy", 600)
		for _, field in times do
			player:SetAttribute(field, nil)
		end
		player:SetAttribute("SoloKOs_Harbor_Hard", nil)
		player:SetAttribute("SoloTime_Village_Hard", 599)
		local draft = start.draft("Harbor", "Balanced", false)
		draft.solo = true
		draft.options.difficulty = "Hard"
		local root = start.build(
			host,
			tall,
			layout.order,
			draft,
			1,
			{ settings = function() end },
			function() end
		)
		local row = root.Difficulty
		assert(
			row.Easy.BestTime.Text == "CLEARED  10:00"
				and row.Hard.BestTime.Text == "—"
				and row.Easy.Title.Size == row.Hard.Title.Size,
			"mismatched difficulty records on opening"
		)
		hangar.picker(root, "MAP", layout.order, "Harbor", tall, function() end, "Hard")
		local panel = root.Picker.Frame
		task.wait()
		assert(panel.AbsoluteSize.Y <= root.AbsoluteSize.Y + 1, "map picker exceeds safe area")
		for _, button in panel:GetDescendants() do
			if button:IsA("TextButton") then
				assert(
					button.AbsoluteSize.Y >= 43.5,
					`small {button.Name} in picker at {size} ({button.AbsoluteSize.Y})`
				)
			end
		end
		assert(
			not panel.Harbor.PersonalBest.Visible and panel.Village.PersonalBest.Visible,
			"wrong map records"
		)
		local function checkCount(cleared)
			local count = `{cleared}/{#layout.order}`
			assert(panel.ClearedMaps.Text == count .. " MAPS CLEARED", "wrong map total")
			assert(
				root.MAP.Heading.Text == "MAP   ·   " .. count .. " CLEARED",
				"wrong hangar total"
			)
		end
		checkCount(0)
		local village = panel.Village.PersonalBest:FindFirstChildOfClass("TextLabel")
		assert(string.find(village.Text, "BEST  9:59", 1, true), "9:59 should remain a best")
		player:SetAttribute("SoloTime_Harbor_Hard", 185)
		player:SetAttribute("SoloKOs_Harbor_Hard", 1)
		task.wait()
		assert(
			row.Hard.BestTime.Text == "BEST  3:05" and row.Easy.BestTime.Text == "CLEARED  10:00",
			"late record changed another difficulty"
		)
		local chip = panel.Harbor.PersonalBest
		local text = chip:FindFirstChildOfClass("TextLabel")
		assert(chip.Visible and text.Text == "BEST  3:05   ·   1 KO", "missing late record")
		player:SetAttribute("SoloKOs_Harbor_Hard", 105)
		task.wait()
		assert(text.Text == "BEST  3:05   ·   105 KOs", "missing KO record")
		player:SetAttribute("SoloTime_Harbor_Hard", 600)
		task.wait()
		checkCount(1)
		assert(
			text.Text == "CLEARED  10:00   ·   105 KOs"
				and row.Hard.BestTime.Text == "CLEARED  10:00",
			"full clear must retain both records"
		)
		for _, field in times do
			player:SetAttribute(field, 600)
		end
		task.wait()
		checkCount(#layout.order)
		for _, parent in { row, panel, root.MAP } do
			for _, label in parent:GetDescendants() do
				if label:IsA("TextLabel") and label.Visible then
					assert(label.TextFits, "clipped " .. label.Text .. " at " .. tostring(size))
				end
			end
		end
		root.Picker:Destroy()
		hangar.picker(root, "MAP", layout.order, "Harbor", tall, function() end)
		assert(not root.Picker:FindFirstChild("PersonalBest", true), "Solo badge on Team map")
		assert(not root.Picker:FindFirstChild("ClearedMaps", true), "Solo total on Team map")
		root:Destroy()
	end
end)
host:Destroy()
for _, key in times do
	player:SetAttribute(key, original[key])
end
for _, key in { "SoloTime_Harbor_Easy", "SoloKOs_Harbor_Hard" } do
	player:SetAttribute(key, original[key])
end
assert(ok, tostring(reason))
return "Solo clears, times, KO records, late load, picker targets and Team isolation passed at five sizes"
