--!strict
-- Settings (crates/desktop/src/ui/menus.rs `settings`): the armour plate with SETTINGS,
-- the corner X and the build line beside it, groups of rows each with its name, note and
-- control, and SAVE and CANCEL under them. Nothing changes until SAVE; CANCEL or the X
-- leave every setting as it was.
--
-- Of the original's settings only Sound means something here: Roblox owns graphics,
-- fullscreen and the window, and a room has no debug tools or site links. The CONTROLS
-- group lists the keys for the view and the camera (the pause menu's controls card),
-- which on Roblox are where those choices live. The volume is kept for the session as the
-- player's `SoundVolume` attribute and applied through the `Effects` sound group.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")

local Catalog = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Catalog"))

local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudSettings = {}

-- The dialog beside its rows (`SETTINGS_WIDTH`, `SETTINGS_PADDING`: sides, top, bottom),
-- a row with its hairline (`SETTING_ROW`), where a slider stands in its row
-- (`SLIDER_OFFSET`), and the gaps over the first group, each later group and the
-- buttons. The corner X's side and inset, and the build line's gap before it.
local WIDTH = 700
local PADDING = { 38, 30, 32 }
local TITLE_LINE = 58
local SETTING_ROW = 58
local SLIDER_OFFSET = 6
local FIRST_GROUP_GAP = 5.5
local GROUP_GAP = 12
local ACTIONS_GAP = 22
local ACTIONS_HEIGHT = 48
local CLOSE_SIZE = 32
local CLOSE_INSET = 12
local BUILD_LINE_GAP = 12
-- The page's padding round a dialog (`DIALOG_MARGIN`).
local DIALOG_MARGIN = 24
-- The key caps of the controls rows (`.menu-help kbd`, 12 px).
local KEY_SIZE = 12

-- The controls a Roblox room plays with that the original keeps as settings or the
-- pause menu's controls card: each row's name, note and keys (Controls.luau).
local CONTROL_ROWS = {
	{ "First person", "Turret follows the mouse", { "V" } },
	{ "Zoom", "The overhead camera, in and out", { "Shift", "Wheel" } },
	{ "Battle Setup", "Change your tank, or the map as host", { "T" } },
	{ "Battle sheet", "The round so far, and the way to Battle Setup", { "P" } },
}

-- The sound group every effect plays through, so the volume reaches them all; Sounds
-- makes its sounds under SoundService and the SoundHolder part.
local effects = SoundService:FindFirstChild("Effects") :: SoundGroup?
if not effects then
	local group = Instance.new("SoundGroup")
	group.Name = "Effects"
	group.Parent = SoundService
	effects = group
end
local function adopt(sound: Instance)
	if sound:IsA("Sound") and sound.SoundGroup == nil then
		sound.SoundGroup = effects
	end
end
SoundService.DescendantAdded:Connect(adopt)
local function watchHolder(child: Instance)
	if child.Name == "SoundHolder" then
		child.DescendantAdded:Connect(adopt)
	end
end
workspace.ChildAdded:Connect(watchHolder)
for _, child in workspace:GetChildren() do
	watchHolder(child)
end

local function volume(): number
	local saved = player:GetAttribute("SoundVolume")
	return if type(saved) == "number" then saved else Catalog.DEFAULT_VOLUME
end

-- The default volume plays the samples as tuned; the slider scales from there.
local function applyVolume(value: number)
	player:SetAttribute("SoundVolume", value);
	(effects :: SoundGroup).Volume = value / Catalog.DEFAULT_VOLUME
end
applyVolume(volume())

export type Settings = {
	open: (onClosed: (() -> ())?) -> (),
	close: () -> (),
	isOpen: () -> boolean,
}

-- A group's heading over its hairline (`SettingRows::group`). Returns where its rows start.
local function group(
	plate: Instance,
	left: number,
	width: number,
	top: number,
	label: string
): number
	HudKit.label({
		Position = UDim2.fromOffset(left, top),
		Size = UDim2.fromOffset(width, 28),
		TextSize = 13,
		TextColor3 = HudKit.TEXT_LABEL,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = label,
		Parent = plate,
	})
	local rule = top + 28 + 5.5
	HudKit.rect(plate, left, rule - 0.5, width, 1, hex(0x9fd0ff), 0.1)
	return rule + 0.5
end

-- A row (`SettingRows::row`): its name with the note under it, and the hairline closing
-- it. Returns the row's bottom.
local function row(
	plate: Instance,
	left: number,
	width: number,
	top: number,
	name: string,
	note: string
): number
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(left, top + 19.5),
		Size = UDim2.fromOffset(width * 0.4, 18),
		TextSize = 14,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = name,
		Parent = plate,
	})
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(left, top + 39),
		Size = UDim2.fromOffset(width * 0.5, 18),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		TextColor3 = hex(0xb7cde1),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = note,
		Parent = plate,
	})
	local bottom = top + SETTING_ROW
	HudKit.rect(plate, left, bottom - 1, width, 1, hex(0x9fd0ff), 0.08)
	return bottom
end

-- The volume slider (menus.rs `slider`): a track with a gold fill to the thumb, a notch
-- at the default under it, the value as a percentage beside it and its ends named under
-- it. Returns a function that shows a value and one the drag reports to.
local function slider(
	plate: Instance,
	rect: Rect,
	default: number,
	onChange: (number) -> ()
): (number) -> ()
	local outputLeft = rect.Max.X - 58
	local track = Rect.new(rect.Min.X, rect.Min.Y + 10, outputLeft - 18, rect.Min.Y + 16)
	local trackFrame =
		HudKit.rect(plate, track.Min.X, track.Min.Y, track.Width, track.Height, hex(0x5d7898), 1, 3)
	local fill = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(0, 1),
		Parent = trackFrame,
	}, { HudKit.corner(3), HudKit.hgradient({ { 0, hex(0xff9d1c) }, { 1, HudKit.GOLD } }) })
	-- The default's notch stands under the track, where the thumb never covers it.
	local notchX = track.Min.X + track.Width * default
	HudKit.rect(plate, notchX - 1, track.Max.Y + 7, 2, 7, HudKit.WHITE, 0.75)
	local thumb = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(28, 28),
		Parent = plate,
	})
	local halo = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = HudKit.GOLD,
		BackgroundTransparency = 0.85,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(26, 26),
		Parent = thumb,
	}, { HudKit.round() })
	local knob = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = HudKit.GOLD,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(18, 18),
		Parent = thumb,
	}, { HudKit.round() })
	Parts.ring(thumb, Vector2.new(14, 14), 7.5, 3, hex(0xfff7d6))
	local output = HudKit.label({
		Position = UDim2.fromOffset(outputLeft, rect.Min.Y),
		Size = UDim2.fromOffset(58, 26),
		TextSize = 16,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Right,
		Parent = plate,
	})
	for index, ends in
		{ { "Mute", Enum.TextXAlignment.Left }, { "Loud", Enum.TextXAlignment.Right } }
	do
		HudKit.label({
			AnchorPoint = Vector2.new(if index == 1 then 0 else 1, 0.5),
			Position = UDim2.fromOffset(
				if index == 1 then track.Min.X else track.Max.X,
				track.Min.Y + 3 + 22
			),
			Size = UDim2.fromOffset(80, 16),
			TextSize = 13,
			TextColor3 = hex(0xb7cde1),
			TextXAlignment = ends[2],
			Text = ends[1],
			Parent = plate,
		})
	end
	local function show(value: number)
		fill.Size = UDim2.fromScale(value, 1)
		thumb.Position = UDim2.fromOffset(track.Min.X + track.Width * value, track.Min.Y + 3)
		output.Text = string.format("%d%%", math.floor(value * 100 + 0.5))
	end
	local hit = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(track.Min.X - 8, rect.Min.Y),
		Size = UDim2.fromOffset(track.Width + 16, 26),
		Text = "",
		Parent = plate,
	})
	local function hot(on: boolean)
		halo.Size = UDim2.fromOffset(if on then 28 else 26, if on then 28 else 26)
		knob.Size = UDim2.fromOffset(if on then 20 else 18, if on then 20 else 18)
	end
	-- The drag reads the pointer against the track as drawn, whatever the dialog's scale.
	local dragging: InputObject? = nil
	local function follow(x: number)
		local left = trackFrame.AbsolutePosition.X
		local width = math.max(1, trackFrame.AbsoluteSize.X)
		local share = math.clamp((x - left) / width, 0, 1)
		onChange(math.floor(share / Catalog.SLIDER_STEP + 0.5) * Catalog.SLIDER_STEP)
	end
	hit.InputBegan:Connect(function(input: InputObject)
		if
			input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		then
			dragging = input
			hot(true)
			follow(input.Position.X)
		end
	end)
	hit.MouseEnter:Connect(function()
		hot(true)
	end)
	hit.MouseLeave:Connect(function()
		if not dragging then
			hot(false)
		end
	end)
	UserInputService.InputChanged:Connect(function(input: InputObject)
		if
			dragging
			and (input == dragging or input.UserInputType == Enum.UserInputType.MouseMovement)
		then
			follow(input.Position.X)
		end
	end)
	UserInputService.InputEnded:Connect(function(input: InputObject)
		if
			dragging
			and (input == dragging or input.UserInputType == Enum.UserInputType.MouseButton1)
		then
			dragging = nil
			hot(false)
		end
	end)
	return show
end

-- Key caps for a controls row, right-aligned to `right`, centred on `middle`.
local function keys(plate: Instance, right: number, middle: number, labels: { string })
	local holder = create("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(right, middle),
		Size = UDim2.fromOffset(300, 26),
		Parent = plate,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	for index, label in labels do
		local width = math.max(24, Parts.textWidth(label, HudKit.BOLD, KEY_SIZE) + 16)
		local cell = create("Frame", {
			LayoutOrder = index,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(width, KEY_SIZE * 1.3 + 11),
			Parent = holder,
		})
		HudKit.keyCap(
			cell,
			Vector2.new(width / 2, (KEY_SIZE * 1.3 + 10) / 2),
			label,
			KEY_SIZE,
			width
		)
	end
end

function HudSettings.build(parent: Instance): Settings
	local side, top, bottom = PADDING[1], PADDING[2], PADDING[3]
	local width = WIDTH - 2 * side
	local controlWidth = math.min(376, width * 0.61)
	local controlLeft = side + width - controlWidth

	-- The arena stays readable behind the dialog, softened (`dim_backdrop`); it takes the
	-- clicks meant for the sheet under it.
	local backdrop = create("TextButton", {
		Name = "SettingsBackdrop",
		AutoButtonColor = false,
		BackgroundColor3 = hex(0x050c1a),
		BackgroundTransparency = 0.45,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Visible = false,
		Parent = parent,
	})
	local frame = create("Frame", {
		Name = "Settings",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Visible = false,
		Parent = parent,
	})
	local scale = create("UIScale", { Parent = frame })

	-- The rows first, from the top, to learn the plate's height.
	local content = create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1) })
	HudKit.shadowed({
		Position = UDim2.fromOffset(side, top),
		Size = UDim2.fromOffset(400, 58),
		FontFace = HudKit.DISPLAY,
		TextSize = 50,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = "SETTINGS",
		Parent = content,
	})
	local y = group(content, side, width, top + TITLE_LINE + FIRST_GROUP_GAP, "SOUND")
	local draft = volume()
	local show: (number) -> () = function(_value: number) end
	show = slider(
		content,
		Rect.new(controlLeft, y + SLIDER_OFFSET, controlLeft + controlWidth, y + SLIDER_OFFSET + 26),
		Catalog.DEFAULT_VOLUME,
		function(value: number)
			draft = value
			show(value)
		end
	)
	y = row(content, side, width, y, "Sound", "Effects and engine noise")
	y = group(content, side, width, y + GROUP_GAP, "CONTROLS")
	for _, control in CONTROL_ROWS do
		task.spawn(keys, content, side + width, y + SETTING_ROW / 2 - 1, control[3])
		y = row(content, side, width, y, control[1], control[2])
	end
	local actionsTop = y + ACTIONS_GAP
	local height = actionsTop + ACTIONS_HEIGHT + bottom
	frame.Size = UDim2.fromOffset(WIDTH, height)
	HudKit.plate(frame, UDim2.new(), Vector2.new(WIDTH, height), 14, nil)
	HudKit.adopt(content, frame)

	-- The corner X, and the build line beside it: the place's version.
	local corner = Vector2.new(WIDTH - CLOSE_INSET - CLOSE_SIZE, CLOSE_INSET)
	local closeButton = Parts.closeButton(content, corner, CLOSE_SIZE)
	HudKit.label({
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromOffset(corner.X - BUILD_LINE_GAP, corner.Y + CLOSE_SIZE / 2),
		Size = UDim2.fromOffset(300, 14),
		FontFace = HudKit.REGULAR,
		TextSize = 11,
		TextColor3 = HudKit.TEXT_DIM,
		TextTransparency = 0.3,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = string.format("Roblox · place v%d", game.PlaceVersion),
		Parent = content,
	})

	-- SAVE and CANCEL (`settings_actions`).
	local saveWidth = (width - 10) * 0.645
	local save = Parts.primaryButton(
		content,
		Vector2.new(side, actionsTop),
		Vector2.new(saveWidth, ACTIONS_HEIGHT),
		"SAVE"
	)
	local cancel = Parts.secondaryButton(
		content,
		Vector2.new(side + saveWidth + 10, actionsTop),
		Vector2.new(width - saveWidth - 10, ACTIONS_HEIGHT),
		"CANCEL"
	)

	-- Fit the dialog to the screen inside the page's margin.
	local function fit()
		local room = (parent :: GuiObject).AbsoluteSize
		scale.Scale =
			math.min(1, (room.X - 2 * DIALOG_MARGIN) / WIDTH, (room.Y - 2 * DIALOG_MARGIN) / height)
	end
	(parent :: GuiObject):GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
	fit()

	-- Whoever opened Settings (the battle sheet) learns when it closes, to come back.
	local closedCallback: (() -> ())? = nil
	local function close()
		local wasOpen = frame.Visible
		frame.Visible = false
		backdrop.Visible = false
		local callback = closedCallback
		closedCallback = nil
		if wasOpen and callback then
			callback()
		end
	end
	closeButton.Activated:Connect(close)
	cancel.Activated:Connect(close)
	save.Activated:Connect(function()
		applyVolume(draft)
		close()
	end)
	return {
		open = function(onClosed: (() -> ())?)
			closedCallback = onClosed
			draft = volume()
			show(draft)
			fit()
			backdrop.Visible = true
			frame.Visible = true
		end,
		close = close,
		isOpen = function()
			return frame.Visible
		end,
	}
end

return HudSettings
