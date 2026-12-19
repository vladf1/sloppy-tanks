-- Client, in the hangar. No touch emulator needed.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local controls = require(scripts.Controls)
local input = require(game.ReplicatedStorage.Shared.TouchInput)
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
	local function bounds(node)
		local at = node.AbsolutePosition - view.AbsolutePosition
		local edge = at + node.AbsoluteSize
		assert(at.X >= 0 and at.Y >= 0 and edge.X <= size.X and edge.Y <= size.Y, node.Name)
		return Rect.new(at, edge)
	end
	for _, tag in { root.DriveLabel, root.FireLabel } do
		bounds(tag)
		assert(tag.Visible and tag:FindFirstChildOfClass("TextLabel").TextFits)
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
	local fire = input.begin(layout.fire, layout.fire, 0)
	controls.fire = fire
	input.move(fire, layout.fire + Vector2.new(52, 0))
	hud.update(state)
	assert(not root.FireLabel.Visible, "label over thumb")
	input.move(fire, layout.fire)
	hud.update(state)
	assert(
		root.FireLabel.Visible
			and root.FireLabel:FindFirstChildOfClass("TextLabel").Text == "CANCEL"
	)
	state.compass = nil
	hud.update(state)
	assert(not root.Hull.Visible)
	hud.update(nil)
	assert(not root.Visible and not controls.fire)
	root:Destroy()
end
local ok, reason = pcall(function()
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
return "Phone stick hints, cancel and Cockpit clearances passed"
