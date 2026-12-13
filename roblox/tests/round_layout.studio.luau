-- Run on the opening vote with bun tools/studio.ts luau tests/round_layout.studio.luau Client.
-- Exercise Roblox's actual UIScale and inset math at both desktop zoom thresholds.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local vote = gui:FindFirstChild("Intermission", true)
assert(vote and vote:FindFirstChild("QuickPlay"), "open Play before testing")
assert(vote.Parent == gui and gui:FindFirstChild("Garage"), "round screens inherit battle HUD zoom")

local viewport = Instance.new("Frame")
viewport.Parent = gui
local scripts = player.PlayerScripts.SloppyTanks
local HudVote = require(scripts.HudVote)
local Vote = require(game.ReplicatedStorage.Shared.RoundVote)
local Layout = require(game.ReplicatedStorage.Shared.Layout)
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

local function checkOpening(size)
	local ballot = Vote.new(1, Layout.order, nil, 0, "Neighborhood")
	local screen = HudVote.build(
		viewport,
		ballot,
		size.Y > size.X,
		function() end,
		"Balanced",
		1,
		false
	)
	task.wait()
	local start = viewport.QuickPlay
	Vote.join(ballot, player.UserId, 0)
	screen.update(ballot)
	assert(start.Parent == viewport, "seat confirmation replaced early Play")
	local top = start.AbsolutePosition - viewport.AbsolutePosition
	assert(top.Y >= inset and top.Y + start.AbsoluteSize.Y <= size.Y, "Play outside safe area")
	assert(top.X >= 0 and top.X + start.AbsoluteSize.X <= size.X, "Play too wide")
	assert(not viewport:FindFirstChild("RoundVote"), "full vote built before setup")
	local buttons = {}
	for _, name in { "PLAY", "MAP & CAMERA", "SOLO ASSAULT", "GARAGE", "LEADERBOARDS" } do
		local button = start[name]
		local pos, extent = button.AbsolutePosition, button.AbsoluteSize
		assert(extent.Y >= 43.5, `small {name} at {size} ({extent.Y})`)
		for _, other in buttons do
			local delta = pos - other.AbsolutePosition
			assert(
				delta.Y >= other.AbsoluteSize.Y + 8 or delta.X >= other.AbsoluteSize.X + 8,
				`crowded {name} at {size}`
			)
		end
		for _, label in button:GetChildren() do
			if label:IsA("TextLabel") then
				assert(label.TextFits, `clipped {label.Text} at {size}`)
			end
		end
		table.insert(buttons, button)
	end
	Vote.join(ballot, -2, 3)
	screen.update(ballot)
	screen.tick(4)
	task.wait()
	local full = viewport.RoundVote
	assert(not start.Parent and not full["LET’S GO!"].Visible, "still offering solo start")
	assert(full:GetAttribute("Countdown") == "0:11", "shared timer missing")
	check(full, full["LET’S GO!"], size)
	full:Destroy()
end

-- Use a separate picker so the player's active selection stays untouched.
local menus = require(scripts.HudMenus)
local picker = menus.garage(viewport, function() end)
local ok, problem = pcall(function()
	local kit = require(scripts.HudKit)
	for _, size in
		{
			Vector2.new(1800, 1000),
			Vector2.new(2400, 1300),
			Vector2.new(1440, 900),
			Vector2.new(390, 844),
			Vector2.new(844, 390),
			Vector2.new(667, 375),
		}
	do
		viewport.Size = UDim2.fromOffset(size.X, size.Y)
		picker.open("Scout", 1, nil)
		task.wait()
		checkOpening(size)
		check(viewport.Garage.PickTank, viewport.Garage.PickTank["SELECT TANK"], size)
		picker.open("Scout", 1, { mapId = "Village", difficulty = "Normal", camera = "Cockpit" })
		task.wait()
		local solo = viewport.Garage.PickTank
		check(solo, solo["START SOLO"], size)
		assert(solo.Cockpit.TextFits and solo.Classic.TextFits, "Solo camera text clipped")
		assert(
			solo.Cockpit.BackgroundColor3 == kit.GOLD and solo.Classic.BackgroundColor3 ~= kit.GOLD,
			"Solo camera selection lost"
		)
	end
end)
picker.close()
viewport:Destroy()
assert(ok, problem)
return "Play, shared ballot, Next Tank and Solo camera options fit all six viewports"
