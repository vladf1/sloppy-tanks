-- Client, in the public hangar. Drive the countdown and next tank on a local
-- copy, including rotation and a trip to the battle sheet during the wait.
local player = game.Players.LocalPlayer
local menus = require(player.PlayerScripts.SloppyTanks.HudMenus)
local shared = game.ReplicatedStorage.Shared
local config = require(shared.Config)
local touch = require(shared.TouchInput)
local view = Instance.new("Frame")
view.BackgroundTransparency = 1
view.Parent = player.PlayerGui.SloppyTanksHud
local v = Vector2.new
local function resize(size)
	view.Size = UDim2.fromOffset(size.X, size.Y)
	game:GetService("RunService").RenderStepped:Wait()
end

local ok, reason = pcall(function()
	local selected
	local function pick(id)
		selected = id
	end
	local respawn = menus.respawn(view, pick, true)
	local frame = view.Respawn
	local death = { killer = "Tank", killerTeam = 2, weapon = "Interception", ownGoal = false }
	respawn.show(death, "Balanced", 1)
	respawn.update(0, config.Match.respawnSeconds, "Balanced")
	local function button(id)
		return frame[id]:FindFirstChildOfClass("TextButton")
	end
	assert(button("Balanced").Role.Text == "NEXT", "missing starting choice")
	assert(frame.Seconds.Text == tostring(config.Match.respawnSeconds), "missing start time")
	respawn.update(1.5, 1.5, "Heavy")
	for _, size in { v(320, 568), v(568, 320), v(320, 320), v(844, 390), v(390, 844) } do
		resize(size)
		local start = frame.AbsolutePosition - view.AbsolutePosition
		local finish = start + frame.AbsoluteSize
		assert(frame.Visible and view.RespawnGlow.Visible, "hidden death card")
		assert(
			start.X >= 0 and finish.X <= size.X and finish.Y < size.Y,
			"outside device-safe area"
		)
		assert(start.Y > touch.phoneBar(size).top + 52, "covered battle menu or score")
		assert(
			frame.Killer.Text == "TANK" and frame.Weapon.Text == "Shell collision blast",
			"missing enemy or weapon"
		)
		assert(frame.Seconds.Text == "2", "rotation reset the countdown")
		local edge = frame.AbsolutePosition.X
		for _, id in config.VehicleOrder do
			local key = button(id)
			assert(
				key.Selectable and key.Interactable and key.AbsoluteSize.Y >= 44,
				"cannot select tank"
			)
			assert(
				key.AbsolutePosition.X > edge and key.AbsoluteSize.X >= 44,
				"tank choices overlap"
			)
			edge = key.AbsolutePosition.X + key.AbsoluteSize.X
			assert(
				edge < frame.AbsolutePosition.X + frame.AbsoluteSize.X,
				"tank choice extends past panel"
			)
			assert(
				key.Role.Text == (if id == "Heavy" then "NEXT" else config.Vehicles[id].blurb),
				"wrong queued tank or role"
			)
		end
		for _, node in frame:GetDescendants() do
			if node:IsA("TextLabel") then
				assert(node.TextFits, `clipped {node.Text} at {size}`)
			end
		end
	end
	respawn.hide()
	task.wait()
	assert(not frame.Visible and not view.RespawnGlow.Visible, "death card behind menu")
	respawn.show(death, "Heavy", 1)
	respawn.update(2.9, 0.1, "Heavy")
	assert(
		frame.Seconds.Text == "1" and button("Heavy").Role.Text == "NEXT",
		"lost selection or time on return"
	)
	respawn.show({ ownGoal = true, weapon = "Mine" }, "Scout", 1)
	assert(
		frame.Killer.Text == "YOU" and frame.Weapon.Text == "Mine explosion",
		"wrong self-damage message"
	)
	respawn.show({ ownGoal = false }, "Balanced", 2)
	assert(frame.Killer.Text == "THE YARD" and frame.Weapon.Text == "", "stale weapon or killer")
	respawn.hide()
	frame:Destroy()
	resize(v(1440, 900))
	assert(not view:FindFirstChild("RespawnGlow"), "orphan glow after switching to desktop")
	local desktop = menus.respawn(view, pick, false)
	assert(
		desktop.frame.AbsoluteSize == v(menus.RESPAWN_WIDTH, menus.RESPAWN_HEIGHT),
		"desktop size changed"
	)
	assert(desktop.frame.Heavy:FindFirstChildOfClass("TextButton"), "desktop choice missing")
	assert(not selected, "displaying the selection changed the queued tank")
end)
view:Destroy()
assert(ok, tostring(reason))
return "Phone respawn countdown, role labels, layout, rotation and cleanup passed"
