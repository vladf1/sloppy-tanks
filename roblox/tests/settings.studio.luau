-- Run on the client in Studio. Exercise both device layouts without saving changes.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local settings = require(scripts.HudSettings)
local controls = require(scripts.Controls)
local original = controls.offersTouchSetting
local viewport = Instance.new("Frame")
viewport.Size = UDim2.fromScale(1, 1)
viewport.Parent = player.PlayerGui.SloppyTanksHud

local ok, problem = pcall(function()
	assert(player:GetAttribute("SoundVolume") == nil, "game still sets its own master volume")
	local firstRow
	for _, offer in { true, false } do
		controls.offersTouchSetting = function()
			return offer
		end
		local dialog = settings.build(viewport)
		controls.offersTouchSetting = original
		dialog.open()
		local frame = viewport.Settings
		local effects = frame:FindFirstChild("effects quality: Auto", true)
		local touch = frame:FindFirstChild("touch controls: Auto", true)
		assert(effects and (touch ~= nil) == offer, "wrong choices for device")
		local first = touch or effects
		firstRow = firstRow or first.Position.Y
		assert(first.Position.Y == firstRow, "hidden input section left a gap")
		local label
		for _, node in frame:GetDescendants() do
			if node:IsA("TextLabel") then
				if node.Text == "Effects Quality" then
					label = node
				end
				assert(node.Text ~= "Sound" and node.Text ~= "Mute" and node.Text ~= "Loud")
				assert(node.Text ~= "Privacy & support", "redundant About row")
			end
		end
		assert(label, "missing Effects Quality label")
		for _, size in { Vector2.new(1440, 900), Vector2.new(390, 844), Vector2.new(844, 390) } do
			viewport.Size = UDim2.fromOffset(size.X, size.Y)
			task.wait()
			assert(
				label.TextFits
					and label.AbsolutePosition.X + label.TextBounds.X
						< effects.AbsolutePosition.X,
				`crowded Effects Quality at {size}`
			)
		end
		dialog.close()
		assert(not dialog.isOpen())
		viewport:ClearAllChildren()
	end
end)
controls.offersTouchSetting = original
viewport:Destroy()
assert(ok, problem)
return "settings fit keyboard and touch-only layouts without a volume control"
