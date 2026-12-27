-- Run on the client in Studio. Rotate both device layouts without saving changes.
local player = game.Players.LocalPlayer
local scripts = player.PlayerScripts.SloppyTanks
local settings = require(scripts.HudSettings)
local controls = require(scripts.Controls)
local original = controls.offersTouchSetting
local viewport = Instance.new("Frame")
viewport.Parent = player.PlayerGui.SloppyTanksHud

local sizes = {
	Vector2.new(1440, 900),
	Vector2.new(390, 844),
	Vector2.new(844, 390),
	Vector2.new(320, 568),
	Vector2.new(568, 320),
	Vector2.new(390, 320),
	Vector2.new(1440, 900),
}

-- Rotation replaces the rows and Roblox can report zero or stale TextBounds
-- for the first frame. Check two consecutive measurements before testing fit.
local function settle(frame, size)
	local deadline = os.clock() + 3
	local previous
	repeat
		task.wait()
		local rows = frame.Rows
		local state = { rows, frame.AbsoluteSize, frame.AbsolutePosition, rows.AbsoluteCanvasSize }
		local ready = viewport.AbsoluteSize == size
		for _, node in rows:GetChildren() do
			if node:IsA("TextLabel") then
				ready = ready and node.TextBounds.X > 0
				table.insert(state, node.TextBounds)
				table.insert(state, node.AbsolutePosition)
			end
		end
		if ready and previous and #state == #previous then
			local stable = true
			for index, value in state do
				if previous[index] ~= value then
					stable = false
					break
				end
			end
			if stable then
				return
			end
		end
		previous = if ready then state else nil
	until os.clock() >= deadline
	error(`settings did not settle at {size}`)
end

local function checkLayout(frame, size, offer)
	local rows = frame.Rows
	local music = assert(rows:FindFirstChild("MusicSlider"))
	local effects = rows:FindFirstChild("effects quality: Auto")
	local touch = rows:FindFirstChild("touch controls: Auto")
	assert(effects and (touch ~= nil) == offer, "wrong choices for device")
	local start = frame.AbsolutePosition - viewport.AbsolutePosition
	local finish = start + frame.AbsoluteSize
	assert(
		start.X >= -1 and start.Y >= -1 and finish.X <= size.X + 1 and finish.Y <= size.Y + 1,
		"plate out of bounds"
	)
	local compact = size.X < 1000
	local label, note
	for _, node in frame:GetDescendants() do
		if node:IsA("TextButton") and (compact or not offer) then
			assert(
				node.AbsoluteSize.X >= 43.5 and node.AbsoluteSize.Y >= 43.5,
				`small target {node.Name} at {size}`
			)
		elseif node:IsA("TextLabel") then
			if node.Text == "Effects Quality" then
				label = node
			elseif string.find(node.Text, "^Auto adjusts") then
				note = node
			end
			if node.Text == "Medium" or node.Text == "Touch controls" then
				assert(node.TextFits and node.TextSize >= 15, `crowded {node.Text} at {size}`)
			end
			assert(
				node.Text ~= "Sound" and node.Text ~= "Mute" and node.Text ~= "Loud",
				"Roblox owns volume"
			)
			assert(node.Text ~= "Privacy & support", "redundant About row")
		end
	end
	assert(label and label.TextFits and note and note.TextFits, `clipped Effects Quality at {size}`)
	if size.X <= 390 then
		assert(
			note.AbsolutePosition.Y + note.AbsoluteSize.Y < effects.AbsolutePosition.Y,
			"choice overlaps stacked note"
		)
	else
		assert(
			note.AbsolutePosition.X + note.TextBounds.X < effects.AbsolutePosition.X,
			"choice overlaps note"
		)
	end
	local save = frame:FindFirstChild("Save", true)
	local cancel = frame:FindFirstChild("Cancel", true)
	local fold = rows.AbsolutePosition.Y + rows.AbsoluteSize.Y
	assert(
		save.AbsolutePosition.Y > fold and cancel.AbsolutePosition.Y > fold,
		"actions overlap choices"
	)
	if rows.AbsoluteCanvasSize.Y > rows.AbsoluteSize.Y + 1 then
		assert(rows.ScrollingEnabled, "cannot scroll to hidden options")
		local savePosition, cancelPosition = save.AbsolutePosition, cancel.AbsolutePosition
		rows.CanvasPosition = Vector2.new(0, rows.AbsoluteCanvasSize.Y - rows.AbsoluteSize.Y)
		task.wait()
		assert(
			save.AbsolutePosition == savePosition and cancel.AbsolutePosition == cancelPosition,
			"actions scrolled offscreen"
		)
	end
	assert(music.AbsolutePosition.Y + music.AbsoluteSize.Y <= fold + 1, "last row unreachable")
	local first = touch or effects
	return first.Position.Y.Offset + first.Size.Y.Offset / 2
end

local ok, problem = pcall(function()
	assert(player:GetAttribute("SoundVolume") == nil, "game still sets its own master volume")
	local firstRow = {}
	for _, offer in { true, false } do
		controls.offersTouchSetting = function()
			return offer
		end
		local dialog = settings.build(viewport)
		controls.offersTouchSetting = original
		dialog.open()
		for index, size in sizes do
			viewport.Size = UDim2.fromOffset(size.X, size.Y)
			settle(viewport.Settings, size)
			local center = checkLayout(viewport.Settings, size, offer)
			firstRow[index] = firstRow[index] or center
			assert(
				math.abs(center - firstRow[index]) <= 0.5,
				`hidden input section left a gap at {size}`
			)
		end
		dialog.close()
		assert(not dialog.isOpen(), "failed to close")
		viewport:ClearAllChildren()
	end
end)
controls.offersTouchSetting = original
viewport:Destroy()
assert(ok, problem)
return "settings fit keyboard and touch-only layouts with reachable controls and pinned actions"
