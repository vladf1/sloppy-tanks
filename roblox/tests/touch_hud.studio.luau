-- Client, in the hangar. No touch emulator needed.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local controls = require(scripts.Controls)
local input = require(game.ReplicatedStorage.Shared.TouchInput)
local capacity = require(game.ReplicatedStorage.Shared.Config).Combat.shieldCapacity
local kit = require(scripts.HudKit)
local touch = require(scripts.HudTouch)
local view = Instance.new("Frame")
view.Parent = player.PlayerGui.SloppyTanksHud
local function check(size)
	view.Size = UDim2.fromOffset(size.X, size.Y)
	local layout = input.layout(size)
	local hud = touch.build(view, layout)
	local root = hud.frame
	local state =
		{ hp = 75, maxHp = 100, compass = 0, mineCooldown = 0, selected = "Standard", ammo = {} }
	hud.update(state)
	task.wait()
	local mine = root.Mine:FindFirstChildOfClass("TextLabel")
	assert(mine and mine.Text == "MINE" and mine.TextFits, "touch mine label")
	local function bounds(node)
		local at = node.AbsolutePosition - view.AbsolutePosition
		local edge = at + node.AbsoluteSize
		assert(at.X >= 0 and at.Y >= 0 and edge.X <= size.X and edge.Y <= size.Y, node.Name)
		return Rect.new(at, edge)
	end
	for _, tag in { root.DriveLabel, root.FireLabel } do
		bounds(tag)
		assert(tag.Visible and tag:FindFirstChildOfClass("TextLabel").TextFits, tag.Name)
	end
	local bar = input.phoneBar(size)
	for _, node in { root.Hull, root.Hull.Compass } do
		local box = bounds(node)
		if bar.compact then
			assert(
				box.Min.X >= bar.zoomRight - 88 and box.Max.X <= bar.zoomRight,
				`zoom slot at {size}`
			)
			assert(box.Min.Y >= bar.top and box.Max.Y <= bar.top + 47, `toolbar at {size}`)
			assert(
				box.Max.X < bar.score - bar.scoreWidth / 2 and box.Max.X < bar.toolRight - 95,
				`score at {size}`
			)
			assert(box.Max.Y < size.Y * 0.415, `Cockpit sight at {size}`)
		else
			assert(box.Min.Y > size.Y / 2, "Cockpit sight obstructed at " .. tostring(size))
		end
		for _, control in { root.Mine, root["Next ammo"], root.Fire, root.Drive } do
			local other = bounds(control)
			assert(
				box.Min.X >= other.Max.X
					or box.Max.X <= other.Min.X
					or box.Min.Y >= other.Max.Y
					or box.Max.Y <= other.Min.Y,
				"overlap at " .. tostring(size)
			)
		end
	end
	local own = Instance.new("Model")
	local plate = root.Hull
	local hp = plate:FindFirstChildOfClass("TextLabel")
	local health, shield = plate.Health, plate.Health.Shield
	local function checkProtection(share)
		hud.update(state, own)
		assert(
			plate.Icon:GetAttribute("Glyph") == (if share > 0 then "shield" else "hull"),
			"wrong protection icon"
		)
		assert(shield.Visible == (share > 0), "wrong protection visibility")
		assert(share == 0 or shield.Size.X.Scale == share, "wrong remaining capacity")
		assert(
			hp.Text == tostring(state.hp) and health.Fill.Size.X.Scale == state.hp / state.maxHp,
			"shield replaced HP"
		)
		assert(
			health.Fill.BackgroundColor3 == kit.hullRamp(state.hp / state.maxHp),
			"shield recolored HP"
		)
	end
	checkProtection(0)
	own:SetAttribute("Protected", true)
	checkProtection(1)
	task.wait()
	local line = bounds(shield)
	assert(
		line.Min.Y >= bounds(plate).Min.Y and line.Max.Y < bounds(health).Min.Y,
		`shield over health bar at {size}`
	)
	assert(
		bounds(health).Max.Y <= bounds(plate).Max.Y and line.Min.X >= bounds(plate).Min.X,
		`meters outside plate at {size}`
	)
	assert(
		line.Min.X >= bounds(hp).Max.X or line.Min.Y >= bounds(hp).Max.Y - 1,
		`shield over HP at {size}`
	)
	assert(shield.BackgroundColor3 == kit.hex(0x6fe6ff), "expected cyan shield")
	local glyph = plate.Icon:GetChildren()[1]
	own:SetAttribute("ShieldTime", 8)
	own:SetAttribute("Shield", capacity / 2)
	checkProtection(1)
	own:SetAttribute("Protected", false)
	checkProtection(0.5)
	own:SetAttribute("Shield", capacity / 4)
	state.hp = 25
	checkProtection(0.25)
	assert(glyph.Parent == plate.Icon, "rebuilt the shield glyph while absorbing damage")
	own:SetAttribute("Shield", 0)
	checkProtection(0)
	own:SetAttribute("Shield", capacity)
	checkProtection(1)
	own:SetAttribute("ShieldTime", 0)
	checkProtection(0)
	own:Destroy()
	local fire = input.begin(layout.fire, layout.fire, 0)
	controls.fire = fire
	input.move(fire, layout.fire + Vector2.new(52, 0))
	hud.update(state)
	assert(not root.FireLabel.Visible, "label over thumb")
	input.move(fire, layout.fire)
	hud.update(state)
	assert(
		root.FireLabel.Visible
			and root.FireLabel:FindFirstChildOfClass("TextLabel").Text == "CANCEL",
		"missing cancel hint"
	)
	state.compass = nil
	hud.update(state)
	assert(not root.Hull.Visible, "Cockpit plate in overhead view")
	hud.update(nil)
	assert(not root.Visible and not controls.fire, "touch state survived close")
	root:Destroy()
end
local ok, reason = pcall(function()
	local panel = require(scripts.HudPanel).build(view)
	local socket = panel.frame.Mine
	local function key(device, expected)
		panel.setInput(device)
		task.wait()
		for _, item in socket:GetDescendants() do
			if item:IsA("TextLabel") and item.Text == expected then
				assert(item.TextFits, "clipped mine shortcut")
				return item
			end
		end
		error("missing mine shortcut " .. expected)
	end
	local caption = key(Enum.PreferredInput.Gamepad, "L2")
	assert(key(Enum.PreferredInput.KeyboardAndMouse, "RMB") == caption, "rebuilt mine shortcut")
	panel.frame:Destroy()
	for _, size in
		{
			Vector2.new(320, 320),
			Vector2.new(360, 320),
			Vector2.new(390, 320),
			Vector2.new(409, 320),
			Vector2.new(410, 320),
			Vector2.new(320, 410),
			Vector2.new(320, 420),
			Vector2.new(320, 480),
			Vector2.new(320, 568),
			Vector2.new(390, 844),
			Vector2.new(416, 320),
			Vector2.new(460, 320),
			Vector2.new(480, 320),
			Vector2.new(568, 320),
			Vector2.new(844, 390),
		}
	do
		check(size)
	end
end)
controls.setLayout(nil)
view:Destroy()
assert(ok, tostring(reason))
return "Phone stick hints, cancel, Cockpit clearances, spawn and shield meters passed"
