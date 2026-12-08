--!strict
-- Settings (crates/desktop/src/ui/menus.rs `settings`): the armour plate with SETTINGS,
-- the corner X and the build line beside it, groups of rows each with its name, note and
-- control, and SAVE and CANCEL under them. Nothing changes until SAVE; CANCEL or the X
-- leave every setting as it was.
--
-- The original's groups: SOUND & INPUT (Sound, and Touch controls where a keyboard plays
-- too), DISPLAY (Graphics) and ABOUT. Fullscreen and the window are Roblox's, and so is
-- DEVELOPER's only switch here (extra levels are the server's `ExtraLevels`), so neither
-- has a row. Everything lasts the session: the volume as the player's `SoundVolume`
-- attribute through the `Effects` sound group, touch controls in Controls, and graphics
-- as the work this client drops (`GRAPHICS_TIERS`).

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")

local Catalog = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Catalog"))

local Controls = require(script.Parent.Controls)
local HudBackdrop = require(script.Parent.HudBackdrop)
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
-- Where a choice's well stands in its row (`CHOICE_OFFSET`), its height and its
-- segments' (`setting_choice`), and a group heading's tracking.
local CHOICE_OFFSET = 10
local CHOICE_HEIGHT = 38
local CHOICE_SEGMENT = 32
local GROUP_TRACKING = 2

-- Settings' choices, each a value and its name (menus.rs `TOUCH_SETTINGS`, catalog.rs
-- `GRAPHICS_OPTIONS`).
local TOUCH_CHOICES = { { "auto", "Auto" }, { "on", "On" }, { "off", "Off" } }
local GRAPHICS_CHOICES = {
	{ "auto", "Auto" },
	{ "high", "High" },
	{ "medium", "Medium" },
	{ "low", "Low" },
}

-- Graphics --------------------------------------------------------------------------

-- What each Graphics tier keeps of the work this client can drop, after the original's
-- tiers (quality.rs `Tier::features`: Medium drops fine detail, Low bloom and half the
-- shadow map): the share of the continuous particle emitters' rate (smoke, fire, crate
-- signals), the bloom, and the scenery's and cover's shadows (Roblox has no shadow
-- resolution to halve; the tanks keep theirs). Auto leaves the server's look whole and
-- frame rate to Roblox's own automatic graphics quality, which scales the rest.
type Tier = { particles: number, bloom: boolean, sceneryShadows: boolean }
local GRAPHICS_TIERS: { [string]: Tier } = {
	auto = { particles = 1, bloom = true, sceneryShadows = true },
	high = { particles = 1, bloom = true, sceneryShadows = true },
	medium = { particles = 0.5, bloom = true, sceneryShadows = true },
	low = { particles = 0.3, bloom = false, sceneryShadows = false },
}

local graphics = "auto"
local tier = GRAPHICS_TIERS.auto
-- The emitters' own rates, the parts whose shadows this client turned off, and the
-- bloom it turned off, so a richer tier puts them back.
local emitterRates: { [ParticleEmitter]: number } = setmetatable({}, { __mode = "k" }) :: any
local shadowless: { [BasePart]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local bloomOff: BloomEffect? = nil
local writingRate = false
local watching = false

local function setRate(emitter: ParticleEmitter)
	writingRate = true
	emitter.Rate = (emitterRates[emitter] or emitter.Rate) * tier.particles
	writingRate = false
end

local function trackEmitter(emitter: ParticleEmitter)
	emitterRates[emitter] = emitter.Rate
	setRate(emitter)
	-- A rate the effect sets later is its own, scaled in turn.
	emitter:GetPropertyChangedSignal("Rate"):Connect(function()
		if not writingRate then
			emitterRates[emitter] = emitter.Rate
			setRate(emitter)
		end
	end)
end

local function isTank(part: Instance): boolean
	local tanks = workspace:FindFirstChild("Tanks")
	return tanks ~= nil and part:IsDescendantOf(tanks)
end

local function shade(part: BasePart)
	if not tier.sceneryShadows and part.CastShadow and not isTank(part) then
		part.CastShadow = false
		shadowless[part] = true
	end
end

local function watchWorld(descendant: Instance)
	if descendant:IsA("ParticleEmitter") then
		trackEmitter(descendant)
	elseif descendant:IsA("BasePart") then
		shade(descendant)
	end
end

local function applyBloom()
	local bloom = Lighting:FindFirstChildOfClass("BloomEffect")
	if not tier.bloom and bloom and bloom.Enabled then
		bloom.Enabled = false
		bloomOff = bloom
	elseif tier.bloom and bloomOff then
		bloomOff.Enabled = true
		bloomOff = nil
	end
end

-- Applies the Graphics tier `name`. The world is watched from the first tier that drops
-- anything, so Auto and High cost nothing.
local function applyGraphics(name: string)
	graphics = name
	tier = GRAPHICS_TIERS[name] or GRAPHICS_TIERS.auto
	local drops = tier.particles < 1 or not tier.bloom or not tier.sceneryShadows
	if drops and not watching then
		watching = true
		for _, descendant in workspace:GetDescendants() do
			if descendant:IsA("ParticleEmitter") then
				trackEmitter(descendant)
			end
		end
		workspace.DescendantAdded:Connect(watchWorld)
		Lighting.ChildAdded:Connect(function()
			applyBloom()
		end)
	end
	for emitter in emitterRates do
		setRate(emitter)
	end
	if tier.sceneryShadows then
		for part in shadowless do
			part.CastShadow = true
		end
		table.clear(shadowless)
	elseif watching then
		for _, descendant in workspace:GetDescendants() do
			if descendant:IsA("BasePart") then
				shade(descendant)
			end
		end
	end
	applyBloom()
end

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
	local heading, setHeading =
		Parts.letters(plate, HudKit.BOLD, 13, HudKit.TEXT_LABEL, GROUP_TRACKING, 28)
	heading.Position = UDim2.fromOffset(left, top)
	setHeading(label)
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

-- A named choice that lifts out of its dark well in gold (menus.rs `setting_choice`):
-- equal segments in `rect`, the chosen one gold with a deeper line along its foot, one
-- under the pointer lit faintly. `id` names its buttons as the original's labels do.
-- Returns a function that shows the chosen value.
type ChoiceCell = { value: string, lit: Frame, hover: Frame, text: TextLabel, hovered: boolean }
local function choice(
	plate: Instance,
	rect: Rect,
	id: string,
	choices: { { string } },
	onPick: (string) -> ()
): (string) -> ()
	HudKit.rect(plate, rect.Min.X, rect.Min.Y, rect.Width, rect.Height, hex(0x050d1c), 0.8, 10)
	local count = #choices
	local segment = (rect.Width - 6 - 3 * (count - 1)) / count
	local chosen = ""
	local cells: { ChoiceCell } = {}
	local function paint()
		for _, cell in cells do
			local selected = cell.value == chosen
			cell.lit.Visible = selected
			cell.hover.Visible = cell.hovered and not selected
			cell.text.TextColor3 = if selected then hex(0x1a2233) else hex(0xb9cfe2)
		end
	end
	for index, option in choices do
		local x = rect.Min.X + 3 + (index - 1) * (segment + 3)
		local y = rect.Min.Y + 3
		local hover = HudKit.rect(plate, x, y, segment, CHOICE_SEGMENT, HudKit.WHITE, 0.07, 7)
		local lit = HudKit.rect(plate, x, y, segment, CHOICE_SEGMENT, HudKit.WHITE, 1, 7)
		HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } }).Parent = lit
		HudKit.rect(lit, 7, CHOICE_SEGMENT - 2, segment - 14, 2, hex(0xc97d0e))
		local text = HudKit.label({
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(segment, CHOICE_SEGMENT),
			TextSize = 13,
			Text = option[2],
			Parent = plate,
		})
		local button = create("TextButton", {
			Name = string.format("%s: %s", id, option[2]),
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(segment, CHOICE_SEGMENT),
			Text = "",
			Parent = plate,
		})
		local cell: ChoiceCell =
			{ value = option[1], lit = lit, hover = hover, text = text, hovered = false }
		table.insert(cells, cell)
		button.MouseEnter:Connect(function()
			cell.hovered = true
			paint()
		end)
		button.MouseLeave:Connect(function()
			cell.hovered = false
			paint()
		end)
		button.Activated:Connect(function()
			onPick(option[1])
		end)
	end
	return function(value: string)
		chosen = value
		paint()
	end
end

function HudSettings.build(parent: Instance): Settings
	local side, top, bottom = PADDING[1], PADDING[2], PADDING[3]
	local width = WIDTH - 2 * side
	local controlWidth = math.min(376, width * 0.61)
	local controlLeft = side + width - controlWidth

	-- The arena stays readable behind the dialog, blurred and darkest at the edges
	-- (`dim_backdrop`); it takes the clicks meant for the sheet under it.
	local backdrop = create("TextButton", {
		Name = "SettingsBackdrop",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Visible = false,
		Parent = parent,
	})
	HudBackdrop.dim(backdrop)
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
	local function control(rowTop: number, offset: number, controlHeight: number): Rect
		return Rect.new(
			controlLeft,
			rowTop + offset,
			controlLeft + controlWidth,
			rowTop + offset + controlHeight
		)
	end
	-- Sound, and touch controls where a keyboard plays too: a touch-only device has no
	-- other controls, so it keeps no choice of them (touch.rs `offers_setting`).
	local touchSetting = Controls.offersTouchSetting()
	local y = group(
		content,
		side,
		width,
		top + TITLE_LINE + FIRST_GROUP_GAP,
		if touchSetting then "SOUND & INPUT" else "SOUND"
	)
	local draft = { volume = volume(), touch = Controls.touchMode, graphics = graphics }
	local showVolume: (number) -> () = function(_value: number) end
	showVolume = slider(
		content,
		control(y, SLIDER_OFFSET, 26),
		Catalog.DEFAULT_VOLUME,
		function(value)
			draft.volume = value
			showVolume(value)
		end
	)
	y = row(content, side, width, y, "Sound", "Effects and engine noise")
	local showTouch: (string) -> () = function(_value: string) end
	if touchSetting then
		showTouch = choice(
			content,
			control(y, CHOICE_OFFSET, CHOICE_HEIGHT),
			"touch controls",
			TOUCH_CHOICES,
			function(value)
				draft.touch = value
				showTouch(value)
			end
		)
		y = row(content, side, width, y, "Touch controls", "Auto shows them on touchscreens")
	end
	y = group(content, side, width, y + GROUP_GAP, "DISPLAY")
	local showGraphics: (string) -> () = function(_value: string) end
	showGraphics = choice(
		content,
		control(y, CHOICE_OFFSET, CHOICE_HEIGHT),
		"graphics",
		GRAPHICS_CHOICES,
		function(value)
			draft.graphics = value
			showGraphics(value)
		end
	)
	y = row(content, side, width, y, "Graphics", "Auto keeps the frame rate smooth")
	-- The original's privacy and support pages are the site's; a Roblox experience links
	-- nowhere off Roblox, whose own are in its menu.
	y = group(content, side, width, y + GROUP_GAP, "ABOUT")
	y = row(content, side, width, y, "Privacy & support", "Roblox's own, in the Roblox menu")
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

	-- Whoever opened Settings (the battle sheet, the toolbar) learns when it closes.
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
		applyVolume(draft.volume)
		Controls.setTouchMode(draft.touch)
		applyGraphics(draft.graphics)
		close()
	end)
	return {
		open = function(onClosed: (() -> ())?)
			closedCallback = onClosed
			draft = { volume = volume(), touch = Controls.touchMode, graphics = graphics }
			showVolume(draft.volume)
			showTouch(draft.touch)
			showGraphics(draft.graphics)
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
