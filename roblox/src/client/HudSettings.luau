--!strict
-- Settings (crates/desktop/src/ui/menus.rs `settings`): the armour plate with SETTINGS,
-- the corner X and the build line beside it, groups of rows each with its name, note and
-- control, and SAVE and CANCEL under them. Nothing changes until SAVE; CANCEL or the X
-- leave every setting as it was.
--
-- Roblox handles master volume. The game keeps its own touch controls and
-- graphics budget for this session.

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local PerfTier = require(Shared:WaitForChild("PerfTier"))

local Controls = require(script.Parent.Controls)
local HudBackdrop = require(script.Parent.HudBackdrop)
local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex

local HudSettings = {}

-- Dialog dimensions follow the desktop settings plate and its row spacing.
local WIDTH = 700
local PADDING = { 38, 30, 32 }
local TITLE_LINE = 58
local SETTING_ROW = 58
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

-- Effects Quality --------------------------------------------------------------------------

-- Driven by PerfTier: manual choices (`high`, `medium`, `low`) lock the budget directly,
-- while `auto` starts from device cues and adapts smoothly on slower hardware.
local graphics = "auto"
local tier: PerfTier.Budget = PerfTier.current()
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

local function applyBudget(nextTier: PerfTier.Budget)
	tier = nextTier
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

-- Applies the Effects Quality setting `name` (`auto`, `high`, `medium`, `low`).
local function applyGraphics(name: string)
	graphics = name
	PerfTier.setSetting(name :: PerfTier.Setting)
	applyBudget(PerfTier.current())
end

PerfTier.onChange(applyBudget)
applyBudget(PerfTier.current())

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
	local function control(rowTop: number): Rect
		local y = rowTop + CHOICE_OFFSET
		return Rect.new(controlLeft, y, controlLeft + controlWidth, y + CHOICE_HEIGHT)
	end
	local y = top + TITLE_LINE + FIRST_GROUP_GAP
	local draft = { touch = Controls.touchMode, graphics = graphics }
	local showTouch: (string) -> () = function(_value: string) end
	if Controls.offersTouchSetting() then
		y = group(content, side, width, y, "INPUT")
		showTouch = choice(content, control(y), "touch controls", TOUCH_CHOICES, function(value)
			draft.touch = value
			showTouch(value)
		end)
		y = row(content, side, width, y, "Touch controls", "Auto shows them on touchscreens")
		y += GROUP_GAP
	end
	y = group(content, side, width, y, "DISPLAY")
	local showGraphics: (string) -> () = function(_value: string) end
	showGraphics = choice(content, control(y), "effects quality", GRAPHICS_CHOICES, function(value)
		draft.graphics = value
		showGraphics(value)
	end)
	y = row(content, side, width, y, "Effects Quality", "Auto adjusts effects for smoother play")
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
		Controls.setTouchMode(draft.touch)
		applyGraphics(draft.graphics)
		close()
	end)
	return {
		open = function(onClosed: (() -> ())?)
			closedCallback = onClosed
			draft = { touch = Controls.touchMode, graphics = graphics }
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
