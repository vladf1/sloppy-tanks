--!strict
-- Settings (crates/desktop/src/ui/menus.rs `settings`): the armour plate with SETTINGS,
-- the corner X and the build line beside it, groups of rows each with its name, note and
-- control, and SAVE and CANCEL under them. Nothing changes until SAVE; CANCEL or the X
-- leave every setting as it was.
--
-- Roblox handles master volume. The game keeps its own touch controls and
-- graphics budget for this session.

local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local PerfTier = require(Shared:WaitForChild("PerfTier"))

local Net = require(Shared.Net)
local player = game:GetService("Players").LocalPlayer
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
-- The desktop shell stacks controls under their notes on narrow screens. Keep
-- a few fixed widths as HudArt caches each SAVE button shadow by its size.
local COMPACT_WIDTHS = { 540, 420, 356, 296 }
local COMPACT_MARGIN = 8
local STACKED_WIDTH = 420
local STACKED_ROW = 108
local TOUCH_TARGET = 44
-- A choice's well height (`setting_choice`) and a group heading's tracking.
local CHOICE_HEIGHT = 38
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
local tier: PerfTier.Budget = PerfTier.current()
-- The emitters' own rates, the parts whose shadows this client turned off, and the
-- bloom it turned off, so a richer tier puts them back.
type EmissionRate = { base: number, applied: number? }
local emitterRates: { [ParticleEmitter]: EmissionRate } = setmetatable({}, { __mode = "k" }) :: any
local shadowless: { [BasePart]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local bloomOff: BloomEffect? = nil
local watching = false

local function setRate(emitter: ParticleEmitter, rate: EmissionRate)
	-- Ignore immediate callbacks during the write and deferred ones reporting
	-- the rate Roblox stored. Only the effect itself changes the base rate.
	rate.applied = nil
	emitter.Rate = rate.base * tier.particles
	rate.applied = emitter.Rate
end

local function trackEmitter(emitter: ParticleEmitter)
	if emitterRates[emitter] then
		return
	end
	local rate: EmissionRate = { base = emitter.Rate }
	emitterRates[emitter] = rate
	setRate(emitter, rate)
	emitter:GetPropertyChangedSignal("Rate"):Connect(function()
		if rate.applied ~= nil and emitter.Rate ~= rate.applied then
			rate.base = emitter.Rate
			setRate(emitter, rate)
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
	local hadShadows = tier.sceneryShadows
	tier = nextTier
	local drops = tier.particles < 1 or not tier.bloom or not tier.sceneryShadows
	local startWatching = drops and not watching
	if startWatching then
		watching = true
		for _, descendant in workspace:GetDescendants() do
			watchWorld(descendant)
		end
		workspace.DescendantAdded:Connect(watchWorld)
		Lighting.ChildAdded:Connect(function()
			applyBloom()
		end)
	else
		for emitter, rate in emitterRates do
			setRate(emitter, rate)
		end
	end
	if tier.sceneryShadows then
		for part in shadowless do
			part.CastShadow = true
		end
		table.clear(shadowless)
	elseif hadShadows and not startWatching then
		for _, descendant in workspace:GetDescendants() do
			if descendant:IsA("BasePart") then
				shade(descendant)
			end
		end
	end
	applyBloom()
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
	note: string,
	stacked: boolean
): number
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(left, top + 19.5),
		Size = UDim2.fromOffset(if stacked then width else width * 0.4, 18),
		TextSize = 14,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = name,
		Parent = plate,
	})
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(left, top + 39),
		Size = UDim2.fromOffset(if stacked then width else width * 0.5, 18),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		TextColor3 = hex(0xb7cde1),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = note,
		Parent = plate,
	})
	local bottom = top + (if stacked then STACKED_ROW else SETTING_ROW)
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
	local height = rect.Height - 6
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
		local hover = HudKit.rect(plate, x, y, segment, height, HudKit.WHITE, 0.07, 7)
		local lit = HudKit.rect(plate, x, y, segment, height, HudKit.WHITE, 1, 7)
		HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } }).Parent = lit
		HudKit.rect(lit, 7, height - 2, segment - 14, 2, hex(0xc97d0e))
		local text = HudKit.label({
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(segment, height),
			TextSize = 13,
			Text = option[2],
			Parent = plate,
		})
		local button = create("TextButton", {
			Name = string.format("%s: %s", id, option[2]),
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(segment, height),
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

type Draft = { touch: string, graphics: PerfTier.Setting, music: number, edited: boolean }

local function musicSlider(rows: ScrollingFrame, rect: Rect, draft: Draft): () -> ()
	local width = rect.Width - 66
	local middle = rect.Height / 2
	local button = create("TextButton", {
		Name = "MusicSlider",
		Text = "",
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Position = UDim2.fromOffset(rect.Min.X, rect.Min.Y),
		Size = UDim2.fromOffset(rect.Width, rect.Height),
		Parent = rows,
	})
	local track = HudKit.rect(button, 10, middle - 4, width, 8, hex(0x050d1c), 0.9, 4)
	local fill = HudKit.rect(button, 10, middle - 4, width, 8, HudKit.GOLD, 1, 4)
	local thumb = HudKit.rect(button, 0, middle - 10, 20, 20, HudKit.WHITE, 1, 10)
	local label = HudKit.label({
		Position = UDim2.fromOffset(width + 20, 0),
		Size = UDim2.fromOffset(46, rect.Height),
		TextSize = 14,
		TextColor3 = HudKit.WHITE,
		Parent = button,
	})
	local function paint()
		local x = width * draft.music / 100
		thumb.Position = UDim2.fromOffset(x, middle - 10)
		fill.Size = UDim2.fromOffset(x, 8)
		label.Text = tostring(draft.music) .. "%"
	end
	local function set(value: number)
		draft.music = math.clamp(math.round(value), 0, 100)
		draft.edited = true
		paint()
	end
	local function drag(input: InputObject)
		-- Measure the rendered track so the inset and width include every UIScale.
		if track.AbsoluteSize.X > 0 then
			set(100 * (input.Position.X - track.AbsolutePosition.X) / track.AbsoluteSize.X)
		end
	end
	local held: InputObject? = nil
	local function release()
		held = nil
		rows.ScrollingEnabled = rows.AbsoluteCanvasSize.Y > rows.AbsoluteSize.Y
	end
	button.InputBegan:Connect(function(input: InputObject)
		if
			input.UserInputType == Enum.UserInputType.Touch
			or input.UserInputType == Enum.UserInputType.MouseButton1
		then
			held = input
			rows.ScrollingEnabled = false
			drag(input)
		end
	end)
	local moved = UserInputService.InputChanged:Connect(function(input)
		if
			held
			and (
				input == held
				or (
					held.UserInputType == Enum.UserInputType.MouseButton1
					and input.UserInputType == Enum.UserInputType.MouseMovement
				)
			)
		then
			drag(input)
		end
	end)
	local ended = UserInputService.InputEnded:Connect(function(input)
		if held and (input == held or input.UserInputType == Enum.UserInputType.MouseButton1) then
			release()
		end
	end)
	button.Destroying:Once(function()
		moved:Disconnect()
		ended:Disconnect()
	end)
	button.Activated:Connect(function(input: InputObject)
		if input.KeyCode == Enum.KeyCode.ButtonA or input.KeyCode == Enum.KeyCode.Return then
			set(if draft.music >= 100 then 0 else draft.music + 10)
		end
	end)
	return function()
		if held then
			release()
		end
		paint()
	end
end

local function buildSheet(
	frame: Frame,
	room: Vector2,
	offerTouch: boolean,
	draft: Draft,
	close: () -> ()
): () -> ()
	local compact = room.X < WIDTH + 2 * DIALOG_MARGIN or room.Y < 460
	local sheetWidth = WIDTH
	if room.X < WIDTH + 2 * COMPACT_MARGIN then
		for _, width in COMPACT_WIDTHS do
			sheetWidth = width
			if width + 2 * COMPACT_MARGIN <= room.X then
				break
			end
		end
	end
	local stacked = sheetWidth <= STACKED_WIDTH
	local side, top, bottom = PADDING[1], PADDING[2], PADDING[3]
	if compact then
		side, top, bottom = 16, 12, 12
	end
	local width = sheetWidth - 2 * side
	local controlWidth = if stacked then width else math.min(376, width - 240)
	local controlLeft = side + width - controlWidth
	local largeTargets = compact or not offerTouch or UserInputService.TouchEnabled
	local choiceHeight = if largeTargets then TOUCH_TARGET + 6 else CHOICE_HEIGHT
	local closeSize = if largeTargets then TOUCH_TARGET else CLOSE_SIZE
	local corner = Vector2.new(sheetWidth - CLOSE_INSET - closeSize, CLOSE_INSET)
	local content = create("ScrollingFrame", {
		Name = "Rows",
		ClipsDescendants = true,
		BackgroundTransparency = 1,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = HudKit.TEXT_LABEL,
	})
	HudKit.shadowed({
		Position = UDim2.fromOffset(side, top),
		Size = UDim2.fromOffset(corner.X - side, TITLE_LINE),
		FontFace = HudKit.DISPLAY,
		TextSize = if compact then 32 else 50,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = "SETTINGS",
		Parent = content,
	})
	local function control(rowTop: number): Rect
		local y = rowTop + (if stacked then 50 else (SETTING_ROW - choiceHeight) / 2)
		return Rect.new(controlLeft, y, controlLeft + controlWidth, y + choiceHeight)
	end
	local firstGroup = if compact then 58 else top + TITLE_LINE + FIRST_GROUP_GAP
	local y = firstGroup
	local showTouch: (string) -> () = function(_value: string) end
	if offerTouch then
		y = group(content, side, width, y, "INPUT")
		showTouch = choice(content, control(y), "touch controls", TOUCH_CHOICES, function(value)
			draft.touch = value
			showTouch(value)
		end)
		y = row(
			content,
			side,
			width,
			y,
			"Touch controls",
			"Auto shows them on touchscreens",
			stacked
		)
		y += GROUP_GAP
	end
	y = group(content, side, width, y, "DISPLAY")
	local showGraphics: (string) -> () = function(_value: string) end
	showGraphics = choice(content, control(y), "effects quality", GRAPHICS_CHOICES, function(value)
		draft.graphics = value :: PerfTier.Setting
		showGraphics(value)
	end)
	y = row(
		content,
		side,
		width,
		y,
		"Effects Quality",
		"Auto adjusts effects for smoother play",
		stacked
	)
	y = group(content, side, width, y + GROUP_GAP, "AUDIO")
	local showMusic = musicSlider(content, control(y), draft)
	y = row(content, side, width, y, "Music", "Menus and battles", stacked)
	-- Only the rows scroll in short windows. Keep the actions clear of the
	-- fold and the top of the plate below Roblox's menu buttons.
	local gap = if compact then 10 else ACTIONS_GAP
	local inset = GuiService:GetGuiInset().Y
	local margin = if compact then COMPACT_MARGIN else DIALOG_MARGIN
	local available = room.Y - inset - margin - gap - ACTIONS_HEIGHT - bottom
	local visible = math.clamp(available, 1, y)
	local actionsTop = visible + gap
	local height = actionsTop + ACTIONS_HEIGHT + bottom
	frame.Size = UDim2.fromOffset(sheetWidth, height)
	frame.Position = UDim2.new(0.5, 0, 0.5, math.max(0, inset - (room.Y - height) / 2))
	HudKit.plate(frame, UDim2.new(), Vector2.new(sheetWidth, height), 14, nil)
	content.Size = UDim2.fromOffset(sheetWidth, visible)
	content.CanvasSize = UDim2.fromOffset(0, y)
	content.ScrollingEnabled = visible < y
	HudKit.adopt(content, frame)

	-- Move the build line down beside the first group on narrow screens.
	local closeButton = Parts.closeButton(content, corner, closeSize)
	HudKit.label({
		AnchorPoint = Vector2.new(1, 0.5),
		Position = if stacked
			then UDim2.fromOffset(sheetWidth - side, firstGroup + 14)
			else UDim2.fromOffset(corner.X - BUILD_LINE_GAP, corner.Y + closeSize / 2),
		Size = UDim2.fromOffset(120, 14),
		FontFace = HudKit.REGULAR,
		TextSize = 11,
		TextColor3 = HudKit.TEXT_DIM,
		TextTransparency = 0.3,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = string.format("place v%d", game.PlaceVersion),
		Parent = content,
	})

	-- SAVE and CANCEL (`settings_actions`).
	local saveWidth = (width - 10) * 0.645
	local save = Parts.primaryButton(
		frame,
		Vector2.new(side, actionsTop),
		Vector2.new(saveWidth, ACTIONS_HEIGHT),
		"SAVE"
	)
	local cancel = Parts.secondaryButton(
		frame,
		Vector2.new(side + saveWidth + 10, actionsTop),
		Vector2.new(width - saveWidth - 10, ACTIONS_HEIGHT),
		"CANCEL"
	)

	save.Name = "Save"
	cancel.Name = "Cancel"
	closeButton.Name = "Close"
	closeButton.Activated:Connect(close)
	cancel.Activated:Connect(close)
	save.Activated:Connect(function()
		Controls.setTouchMode(draft.touch)
		if draft.edited then
			Net.remote("Command"):FireServer({ kind = "music", volume = draft.music })
		end
		-- Setting Auto again would discard its learned tier and timing windows.
		-- onChange alone applies the budget when the effective tier changes.
		if draft.graphics ~= PerfTier.setting() then
			PerfTier.setSetting(draft.graphics)
		end
		close()
	end)
	return function()
		content.CanvasPosition = Vector2.zero
		showTouch(draft.touch)
		showGraphics(draft.graphics)
		showMusic()
	end
end

function HudSettings.build(parent: Instance): Settings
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
	local offerTouch = Controls.offersTouchSetting()
	local draft: Draft =
		{ touch = Controls.touchMode, graphics = PerfTier.setting(), music = 50, edited = false }
	local lastRoom: Vector2? = nil
	local showDraft: (() -> ())? = nil
	local function fit()
		local room = (parent :: GuiObject).AbsoluteSize
		if room ~= lastRoom then
			lastRoom = room
			frame:ClearAllChildren()
			showDraft = buildSheet(frame, room, offerTouch, draft, close)
		end
		if showDraft then
			showDraft()
		end
	end
	local resized = (parent :: GuiObject)
		:GetPropertyChangedSignal("AbsoluteSize")
		:Connect(function()
			if frame.Visible then
				fit()
			end
		end)
	local musicChanged = player:GetAttributeChangedSignal("MusicVolume"):Connect(function()
		if frame.Visible and not draft.edited then
			draft.music = player:GetAttribute("MusicVolume") or 50
			fit()
		end
	end)
	frame.Destroying:Once(function()
		musicChanged:Disconnect()
		resized:Disconnect()
	end)
	return {
		open = function(onClosed: (() -> ())?)
			closedCallback = onClosed
			draft.music = player:GetAttribute("MusicVolume") or 50
			draft.edited = false
			draft.touch = Controls.touchMode
			draft.graphics = PerfTier.setting()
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
