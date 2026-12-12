-- Run on the opening vote with bun tools/studio.ts luau tests/round_layout.studio.luau Client.
-- Exercise Roblox's actual UIScale and inset math at both desktop zoom thresholds.
local gui = game.Players.LocalPlayer.PlayerGui.SloppyTanksHud
local vote = gui:FindFirstChild("Intermission", true)
assert(vote and vote:FindFirstChild("RoundVote"), "open the first ballot before testing")
assert(vote.Parent == gui and gui:FindFirstChild("Garage"), "round screens inherit battle HUD zoom")

local viewport = Instance.new("Frame")
viewport.Parent = gui
vote.Parent = viewport
local inset = game.GuiService:GetGuiInset().Y
local ok, problem = pcall(function()
	for _, size in
		{
			Vector2.new(1800, 1000),
			Vector2.new(2400, 1300),
			Vector2.new(1440, 900),
			Vector2.new(390, 844),
			Vector2.new(844, 390),
		}
	do
		viewport.Size = UDim2.fromOffset(size.X, size.Y)
		-- The HUD rebuilds the ballot when orientation changes.
		for _ = 1, 3 do
			game:GetService("RunService").RenderStepped:Wait()
		end
		local canvas = vote.RoundVote
		local button = canvas["LET’S GO!"]
		local top = canvas.AbsolutePosition - vote.AbsolutePosition
		local bottom = button.AbsolutePosition.Y - vote.AbsolutePosition.Y + button.AbsoluteSize.Y
		assert(top.Y >= inset and bottom <= size.Y, `vertical clipping at {size}`)
		assert(
			top.X >= 0 and top.X + canvas.AbsoluteSize.X <= size.X,
			`horizontal clipping at {size}`
		)
	end
end)
vote.Parent = gui
viewport:Destroy()
assert(ok, problem)
return "opening ballot fits all five viewports"
