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
local function check(canvas, button, size)
	local top = canvas.AbsolutePosition - viewport.AbsolutePosition
	local garage, first = canvas.GARAGE, canvas.Stock
	local scale = canvas.UIScale.Scale
	local board = canvas.LEADERBOARDS
	assert(
		board.AbsolutePosition.X - garage.AbsolutePosition.X - garage.AbsoluteSize.X
			>= 11 * scale - 1,
		"leaderboard spacing"
	)
	assert(board:FindFirstChildOfClass("TextLabel").TextFits, "leaderboards clipped")
	assert(garage:FindFirstChildOfClass("TextLabel").TextFits, "garage clipped")
	local function gap(a, b)
		return b.AbsolutePosition.Y - a.AbsolutePosition.Y - a.AbsoluteSize.Y
	end
	assert(gap(button, garage) >= 20 * scale - 1, `crowded launch row at {size}`)
	assert(gap(garage, first) >= 20 * scale - 1, `crowded garage row at {size}`)
	local previous = first
	for _, id in { "Solar", "Mint", "Nova", "Prism" } do
		local tile = canvas[id]
		local space = tile.AbsolutePosition.X
			- previous.AbsolutePosition.X
			- previous.AbsoluteSize.X
		assert(
			space >= (if canvas.Size.X.Offset < 640 then 10 else 17) * scale - 1,
			`crowded trails at {size}`
		)
		previous = tile
	end
	local bottom = first.AbsolutePosition.Y - viewport.AbsolutePosition.Y + first.AbsoluteSize.Y
	assert(size.Y - bottom >= 12 + 12 * scale - 1, `crowded bottom edge at {size}`)
	assert(top.Y >= inset and bottom <= size.Y, `vertical clipping at {size}`)
	assert(top.X >= 0 and top.X + canvas.AbsoluteSize.X <= size.X, `horizontal clipping at {size}`)
end

-- Use a separate picker so the player's active selection stays untouched.
local menus = require(game.Players.LocalPlayer.PlayerScripts.SloppyTanks.HudMenus)
local picker = menus.garage(viewport, function() end)
local ok, problem = pcall(function()
	picker.open("Scout", 1, nil)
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
		check(vote.RoundVote, vote.RoundVote["LET’S GO!"], size)
		check(viewport.Garage.PickTank, viewport.Garage.PickTank["SELECT TANK"], size)
	end
end)
picker.close()
vote.Parent = gui
viewport:Destroy()
assert(ok, problem)
return "opening ballot and Next Tank fit all five viewports"
