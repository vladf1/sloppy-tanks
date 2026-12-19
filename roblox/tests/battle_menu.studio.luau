-- Run on a public hangar in Studio. Exercise the same picker and battle
-- sheet on local frames without changing the player's queued tank.
local p = game.Players.LocalPlayer
local scripts = p.PlayerScripts.SloppyTanks
local ui = p.PlayerGui.SloppyTanksHud
local menus = require(scripts.HudMenus)
local battle = require(scripts.HudBattle)
local roster = require(scripts.HudRoster)
local goals = require(scripts.HudDaily)
local score = require(scripts.HudScore)
local match = game.ReplicatedStorage.Match
assert(not match:GetAttribute("Solo"), "start on the Team hangar")
local view = Instance.new("Frame")
view.Size = UDim2.fromOffset(1440, 900)
view.Parent = ui
local chosen, paused = nil, false
local picker = menus.garage(view, function(id)
	chosen = id
end)
local sheet = battle.build(view, {
	endBattle = function() end,
	openSolo = function() end,
	settings = function() end,
	pause = function(value)
		paused = value
	end,
})
local function resize(size)
	view.Size = UDim2.fromOffset(size.X, size.Y)
	task.wait(0.12)
end
local function inBounds(frame, size)
	local pos = frame.AbsolutePosition - view.AbsolutePosition
	local finish = pos + frame.AbsoluteSize
	assert(
		pos.X >= -1 and pos.Y >= -1 and finish.X <= size.X + 1 and finish.Y <= size.Y + 1,
		"out of bounds " .. frame.Name .. " at " .. tostring(size)
	)
end
local function checkTargets(root, size)
	for _, node in root:GetDescendants() do
		if node:IsA("TextButton") then
			inBounds(node, size)
			if math.min(size.X, size.Y) < 600 then
				assert(
					math.min(node.AbsoluteSize.X, node.AbsoluteSize.Y) >= 43.5,
					`small {node.Name} at {size} ({node.AbsoluteSize})`
				)
			end
		end
	end
end
local function checkRoster(root, size)
	local tab = assert(root:FindFirstChild("PLAYERS", true))
	local back = assert(root:FindFirstChild("BackToBattle", true))
	assert(back.NextSelectionUp == tab and tab.NextSelectionDown == back)
	assert(not root:FindFirstChild("Roster", true), "players should build on demand")

	local side = if size.Y > size.X then 22 else 42
	local width = root.Size.X.Offset - 2 * side
	local pane = roster.build(root, Vector2.new(side, 0), width, 216)
	local list = {}
	for i = 1, 12 do
		table.insert(list, {
			id = i,
			team = if i <= 6 then 1 else 2,
			kills = 100,
			deaths = 10,
			userId = if i == 1 then p.UserId else -i,
		})
	end
	pane.refresh(list)
	task.wait()
	for _, card in { pane.frame.BLUE, pane.frame.RED } do
		inBounds(card, size)
		assert(not card.Drivers.Selectable, "six seats should fit without scrolling")
		for _, label in card:GetDescendants() do
			if label:IsA("TextLabel") and label.Visible and not label.Text:match("^P%d+$") then
				assert(label.TextFits, `clipped roster {label.Text} at {size}`)
				inBounds(label, size)
			end
		end
	end
	assert(pane.frame.BLUE.Drivers.You)
	pane.frame:Destroy()
end
local sizes = {
	Vector2.new(390, 844),
	Vector2.new(844, 390),
	Vector2.new(320, 568),
	Vector2.new(667, 375),
	Vector2.new(1440, 900),
}
local ok, reason = pcall(function()
	local bar =
		score.toolbar(view, { { icon = "menu", tip = "Battle menu (P)", action = function() end } })
	for _, solo in { false, true, false } do
		bar:SetAttribute("Solo", solo)
		task.wait()
		for _, icon in bar:GetChildren() do
			if icon:GetAttribute("Glyph") then
				assert(
					icon.Visible
						== (icon:GetAttribute("Glyph") == (if solo then "pause" else "menu"))
				)
			end
		end
		assert(bar:FindFirstChild(if solo then "Pause (P)" else "Battle menu (P)"))
	end
	bar:Destroy()
	picker.open("Heavy", 2)
	for _, size in sizes do
		resize(size)
		local root = view.Garage.PickTank
		local live = root:FindFirstChild("LiveClock", true)
		assert(live.TextFits and root:GetAttribute("Countdown"))
		assert(
			root["SELECT TANK"]:FindFirstChildOfClass("TextLabel").Text == "QUEUE BIG RIG",
			"lost selection"
		)
		local tall = size.Y > size.X
		assert(
			(root.Scout.AbsolutePosition.Y < root.Heavy.AbsolutePosition.Y) == tall,
			"wrong card layout"
		)
		inBounds(root, size)
		for _, node in root:GetDescendants() do
			if node:IsA("TextButton") then
				assert(
					node.AbsoluteSize.Y >= 43.5,
					node.Name .. " too small at " .. tostring(size) .. " " .. node.AbsoluteSize.Y
				)
				inBounds(node, size)
			elseif node:IsA("TextLabel") and node.Visible then
				assert(node.TextFits, "clipped picker " .. node.Text .. " at " .. tostring(size))
			end
		end
	end
	goals.open(view.Garage.PickTank)
	resize(sizes[1])
	assert(
		view.Garage.DailyGoals.Board.Countdown.Text
			== view.Garage.PickTank:GetAttribute("Countdown")
	)
	assert(not view.Garage.PickTank.Visible)
	picker.close()
	task.wait()
	assert(not chosen and not view.Garage:FindFirstChild("DailyGoals"))
	table.insert(sizes, Vector2.new(568, 320))
	sheet.open()
	for _, size in sizes do
		resize(size)
		local root = sheet.frame
		inBounds(root, size)
		local setup = assert(root:FindFirstChild("SoloAssault", true), "no Solo access mid-round")
		local back = assert(root:FindFirstChild("BackToBattle", true))
		local tank = assert(root:FindFirstChild("NextTank", true))
		local settings = assert(root:FindFirstChild("Settings", true))
		assert(not paused and setup.Visible and setup.Interactable)
		for _, button in { tank, setup, back, settings } do
			local left = button.AbsolutePosition.X
			local right = left + button.AbsoluteSize.X
			for _, glyph in button.Parent:GetDescendants() do
				if glyph:IsA("TextLabel") then
					assert(
						glyph.AbsolutePosition.X >= left - 1
							and glyph.AbsolutePosition.X + glyph.AbsoluteSize.X <= right + 1,
						"clipped " .. button.Name
					)
				end
			end
		end
		if size.Y > size.X then
			assert(setup.AbsolutePosition.Y >= tank.AbsolutePosition.Y + tank.AbsoluteSize.Y)
			assert(settings.AbsolutePosition.X >= setup.AbsolutePosition.X + setup.AbsoluteSize.X)
		else
			assert(setup.AbsolutePosition.X >= tank.AbsolutePosition.X + tank.AbsoluteSize.X)
			assert(back.AbsolutePosition.X >= setup.AbsolutePosition.X + setup.AbsoluteSize.X)
			assert(settings.AbsolutePosition.X >= back.AbsolutePosition.X + back.AbsoluteSize.X)
		end
		assert((root.Size.X.Offset == 420) == (size.Y > size.X), "battle menu did not rotate")
		checkTargets(root, size)
		checkRoster(root, size)
		for _, node in root:GetDescendants() do
			if node:IsA("TextLabel") and node.Text == "BATTLE LIVE" then
				assert(node.TextFits, "battle heading clipped")
			end
		end
	end
end)
sheet.close()
picker.close()
view:Destroy()
assert(ok, tostring(reason))
return "Live Team menu, mode icons, queue targets, orientation changes and panel cleanup passed"
