-- Run as Client in Solo. Exercise the pause sheet in an isolated frame without
-- changing the active match or the user's settings.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local battle = require(scripts.HudBattle)
local gui = player.PlayerGui.SloppyTanksHud
assert(game.ReplicatedStorage.Match:GetAttribute("Solo"), "start a Solo battle")
local view = Instance.new("Frame")
view.BackgroundTransparency = 1
view.Size = UDim2.fromOffset(320, 568)
view.Parent = gui
local pauses = 0
local sheet = battle.build(view, {
	endBattle = function() end,
	openSolo = function() end,
	settings = function() end,
	pause = function(held)
		pauses += if held then 1 else -1
	end,
})
local ok, problem = pcall(function()
	sheet.open()
	for _, size in
		{
			Vector2.new(320, 568),
			Vector2.new(568, 320),
			Vector2.new(390, 844),
			Vector2.new(844, 390),
		}
	do
		view.Size = UDim2.fromOffset(size.X, size.Y)
		task.wait(0.12)
		local root = sheet.frame
		assert(root.Visible and pauses == 1, "rotation should keep one pause")
		for _, name in { "BATTLE", "CONTROLS", "Resume", "EndBattle", "Settings" } do
			local node = assert(root:FindFirstChild(name, true), name)
			local pos = node.AbsolutePosition - view.AbsolutePosition
			local finish = pos + node.AbsoluteSize
			assert(
				node.Visible
					and pos.X >= -1
					and pos.Y >= -1
					and finish.X <= size.X + 1
					and finish.Y <= size.Y + 1,
				`clipped {name} at {size}`
			)
			assert(
				math.min(node.AbsoluteSize.X, node.AbsoluteSize.Y) >= 43.5,
				`small {name} at {size}: {node.AbsoluteSize}`
			)
		end
	end
end)
sheet.close()
view:Destroy()
assert(ok, tostring(problem))
assert(pauses == 0, "resume left a pause behind")
return "Solo controls and actions fit portrait and landscape with one pause"
