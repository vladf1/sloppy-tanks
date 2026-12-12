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
		local graphics = frame:FindFirstChild("graphics: Auto", true)
		local touch = frame:FindFirstChild("touch controls: Auto", true)
		assert(graphics and (touch ~= nil) == offer, "wrong choices for device")
		local first = touch or graphics
		firstRow = firstRow or first.Position.Y
		assert(first.Position.Y == firstRow, "hidden input section left a gap")
		for _, node in frame:GetDescendants() do
			if node:IsA("TextLabel") then
				assert(node.Text ~= "Sound" and node.Text ~= "Mute" and node.Text ~= "Loud")
			end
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
