--!strict
-- Battle Setup's pieces (crates/desktop/src/ui/setup.rs and paint.rs): the trays and
-- folder tabs, the choice cards (map, battle format, difficulty), the play tab and its
-- person marks, the tank pictures, and the lettered buttons Battle Setup, Settings and
-- the battle sheet share.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local TankModel = require(Shared:WaitForChild("TankModel"))

local HudArt = require(script.Parent.HudArt)
local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)
local HudMapArt = require(script.Parent.HudMapArt)

local create = HudKit.create
local hex = HudKit.hex
local GOLD = HudKit.GOLD
local M = Config.M

local Parts = {}

-- The chosen card's fill (`--card-selected`) and an unchosen card's scene strength
-- (`.choice-card::before`: 55%, 80% under the pointer).
local CARD_SELECTED = hex(0x22477a)
local UNCHOSEN_SCENE = 0.55
local HOVERED_SCENE = 0.8
-- How far an unavailable battle format fades (`UNAVAILABLE_OPACITY`), and the maps out
-- of play beside a room's own (`OUT_OF_PLAY_OPACITY`).
Parts.UNAVAILABLE_OPACITY = 0.45
local OUT_OF_PLAY_OPACITY = 0.4
-- A map card's words (setup.rs `MAP_PADDING`, `MAP_NAME_LINE`, `MAP_DETAIL_GAP`,
-- `MAP_DETAIL_LINE`), the column its art keeps (`MAP_ART_COLUMN`), and the least card
-- with room for its line (`SPEC_LINE_WIDTH`, `MAP_DETAIL_HEIGHT`).
local MAP_PADDING = 12
local MAP_NAME_LINE = 18
local MAP_DETAIL_GAP = 3
local MAP_DETAIL_LINE = 16.2
local MAP_ART_COLUMN = 128
local SPEC_LINE_WIDTH = 200
local MAP_DETAIL_HEIGHT = 56
-- The art's height in its card and how far it runs past the right edge; the scrim under
-- the words, solid to and clear from these distances from the right (`map_scrim`).
local MAP_ART_SHARE = 0.74
local MAP_ART_PAST_EDGE = 6
local SCRIM_SOLID = 150
local SCRIM_CLEAR = 60
-- The room map's lock (16 by 18 units) and its gap after the words.
local LOCK_SIZE = Vector2.new(16, 18)
local LOCK_GAP = 12
-- A difficulty level's padding, name row and line (`DIFFICULTY_*`).
local DIFFICULTY_PADDING = 8
local DIFFICULTY_NAME_ROW = 30
local DIFFICULTY_LINE = 16.875
local DIFFICULTY_TEXT_INSET = 94
-- A battle poster's title size (`BATTLE_TITLE_SIZE`).
local BATTLE_TITLE_SIZE = 24

-- Text measuring ----------------------------------------------------------------------

local widths: { [string]: number } = {}

-- The width `text` takes in `font` at `size`. Yields the first time it meets a text.
function Parts.textWidth(text: string, font: Font, size: number): number
	local key = string.format("%s|%s|%s|%d", text, font.Family, tostring(font.Weight), size)
	local known = widths[key]
	if known then
		return known
	end
	local params = Instance.new("GetTextBoundsParams")
	params.Text = text
	params.Font = font
	params.Size = HudKit.textSize(font, size)
	params.Width = 100000
	local ok, bounds = pcall(function()
		return TextService:GetTextBoundsAsync(params)
	end)
	local width = if ok then (bounds :: Vector2).X else #text * size * 0.55
	widths[key] = width
	return width
end

-- Shapes -----------------------------------------------------------------------------

-- A ring inside `parent`'s edge (`StrokeKind::Inside`): UIStroke draws outside a frame's
-- border, so the ring's frame sits `thickness` in. Returns a function that restyles it.
function Parts.innerRing(
	parent: Instance,
	radius: number
): (Frame, (thickness: number, color: Color3, alpha: number) -> ())
	local frame = create("Frame", { BackgroundTransparency = 1, Parent = parent })
	local corner = HudKit.corner(radius)
	corner.Parent = frame
	local stroke = HudKit.stroke(HudKit.WHITE, 1, 1)
	stroke.Parent = frame
	local function style(thickness: number, color: Color3, alpha: number)
		frame.Position = UDim2.fromOffset(thickness, thickness)
		frame.Size = UDim2.new(1, -2 * thickness, 1, -2 * thickness)
		corner.CornerRadius = UDim.new(0, math.max(0, radius - thickness))
		stroke.Thickness = thickness
		stroke.Color = color
		stroke.Transparency = 1 - alpha
	end
	style(1, HudKit.WHITE, 0)
	return frame, style
end

-- Each of `n` nested layers' own opacity, innermost first, so that where layers k to n
-- overlap (band k, between layer k - 1's edge and layer k's) they add up to `bands[k]`.
-- `bands` falls outward and stays under 1.
local function layerAlphas(bands: { number }): { number }
	local alphas = table.create(#bands)
	local outside = 0
	for k = #bands, 1, -1 do
		alphas[k] = 1 - (1 - bands[k]) / (1 - outside)
		outside = bands[k]
	end
	return alphas
end

-- A radial wash's bands: the most and least ellipses it takes, and the widest band.
local RADIAL_LEAST_STEPS = 16
local RADIAL_MOST_STEPS = 32
local RADIAL_BAND = 4

-- A radial wash (`paint::radial` from `color` at `opacity` in the middle to clear at
-- `reach` of its radii, 0.7 unless given) as nested ellipses, since Roblox's gradients
-- are linear. Each band between two edges holds the straight fall's value at its
-- middle, and they are a few pixels wide, so the wash shows no rings (layers of one
-- colour, so their order does not matter). `steps` asks for more ellipses than the size
-- needs. Returns the wash and a function that recolours it.
function Parts.radial(
	parent: Instance,
	center: Vector2,
	radii: Vector2,
	color: Color3,
	opacity: number,
	steps: number?,
	reach: number?
): (Frame, (color: Color3, opacity: number) -> ())
	local share = reach or 0.7
	local count = math.clamp(
		math.max(steps or 0, math.ceil(math.max(radii.X, radii.Y) * share / RADIAL_BAND)),
		RADIAL_LEAST_STEPS,
		RADIAL_MOST_STEPS
	)
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(0, 0),
		Parent = parent,
	})
	local discs = table.create(count)
	for step = 1, count do
		local edge = share * step / count
		discs[step] = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(2 * radii.X * edge, 2 * radii.Y * edge),
			Parent = holder,
		}, { HudKit.round() })
	end
	local function paint(newColor: Color3, newOpacity: number)
		local bands = table.create(count)
		for step = 1, count do
			bands[step] = newOpacity * (1 - (step - 0.5) / count)
		end
		for step, alpha in layerAlphas(bands) do
			discs[step].BackgroundColor3 = newColor
			discs[step].BackgroundTransparency = 1 - alpha
		end
	end
	paint(color, opacity)
	return holder, paint
end

-- A ring of `radius` through the middle of its `thickness`, centred at `center`.
local function ring(
	parent: Instance,
	center: Vector2,
	radius: number,
	thickness: number,
	color: Color3,
	alpha: number?
): Frame
	local frame = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(2 * radius - thickness, 2 * radius - thickness),
		Parent = parent,
	}, { HudKit.round() })
	HudKit.stroke(color, thickness, 1 - (alpha or 1)).Parent = frame
	return frame
end
Parts.ring = ring

-- The play tabs' person, or two people (the page's 24-unit tab icons, setup.rs
-- `player_icon`), `size` pixels square from `origin`: heads as rings, shoulders as the
-- upper halves of rings.
function Parts.personIcon(
	parent: Instance,
	origin: Vector2,
	size: number,
	multiplayer: boolean,
	ink: Color3
)
	local unit = size / 24
	local stroke = 1.8 * unit
	local function at(x: number, y: number): Vector2
		return origin + Vector2.new(x, y) * unit
	end
	local function shoulders(cx: number, foot: number, radius: number, from: number, to: number)
		-- The ring's upper part from `from` to `to` across, cut off at the foot.
		local left = at(from, foot - radius - 1)
		local right = at(to, foot)
		local clip = HudKit.clip(parent, left.X, left.Y, right.X - left.X, right.Y - left.Y)
		ring(clip, at(cx, foot) - left, radius * unit, stroke, ink)
	end
	if multiplayer then
		ring(parent, at(9, 8), 3.5 * unit, stroke, ink)
		shoulders(9, 20, 6.6, 1, 17)
		ring(parent, at(17, 7), 3 * unit, stroke, ink)
		shoulders(16.5, 18.5, 5.6, 16.6, 23)
	else
		ring(parent, at(12, 8), 4 * unit, stroke, ink)
		shoulders(12, 21, 7.4, 3, 21)
	end
end

-- The room map's lock (setup.rs `room_map_lock`): a shackle stroked 2 wide over a 14 by
-- 10 body rounded 2, in `color`, its box's top-left at `origin`.
function Parts.lock(parent: Instance, origin: Vector2, color: Color3): Frame
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(origin.X, origin.Y),
		Size = UDim2.fromOffset(LOCK_SIZE.X, LOCK_SIZE.Y),
		Parent = parent,
	})
	local top = HudKit.clip(holder, 0, 0, 16, 5.5)
	ring(top, Vector2.new(8, 5.5), 4, 2, color)
	HudKit.rect(holder, 3, 5.4, 2, 2.8, color)
	HudKit.rect(holder, 11, 5.4, 2, 2.8, color)
	HudKit.rect(holder, 1, 8, 14, 10, color, 1, 2)
	return holder
end

-- A close X (`close` icon) `size` across, centred at `center`.
function Parts.closeMark(parent: Instance, center: Vector2, size: number, color: Color3): Frame
	local holder = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(size, size),
		Parent = parent,
	})
	local unit = size / 24
	for _, turn in { 45, -45 } do
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = color,
			Position = UDim2.fromScale(0.5, 0.5),
			Rotation = turn,
			Size = UDim2.fromOffset(19.8 * unit, 2 * unit),
			Parent = holder,
		})
	end
	return holder
end

-- A dialog's corner X (paint.rs `close_button`): a faint glass square `size` across at
-- `corner` (its top-left), its rim and mark lighter under the pointer.
function Parts.closeButton(parent: Instance, corner: Vector2, size: number): TextButton
	local frame = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 1 - 0.06,
		Position = UDim2.fromOffset(corner.X, corner.Y),
		Size = UDim2.fromOffset(size, size),
		Parent = parent,
	}, { HudKit.corner(7) })
	local _, rim = Parts.innerRing(frame, 7)
	local mark = Parts.closeMark(frame, Vector2.new(size / 2, size / 2), 18, hex(0xc9dcee))
	local button = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = frame,
	})
	local function hover(on: boolean)
		frame.BackgroundTransparency = 1 - (if on then 0.13 else 0.06)
		rim(1, if on then hex(0xcfe8fa) else hex(0x9fd0ff), if on then 1 else 0.2)
		for _, bar in mark:GetChildren() do
			(bar :: Frame).BackgroundColor3 = if on then HudKit.WHITE else hex(0xc9dcee)
		end
	end
	hover(false)
	button.MouseEnter:Connect(function()
		hover(true)
	end)
	button.MouseLeave:Connect(function()
		hover(false)
	end)
	return button
end

-- Glass ------------------------------------------------------------------------------

-- The tray's glass (setup.rs `tray`): the tank well and the panels, their soft shadow,
-- their top corners square where a folder tab joins them.
function Parts.tray(
	parent: Instance,
	x: number,
	y: number,
	w: number,
	h: number,
	openLeft: boolean,
	openRight: boolean
): Frame
	-- `soft_shadow(rect, radius, [0, 10], 45, #0006)`.
	HudArt.softShadow(
		parent,
		Vector2.new(x, y),
		Vector2.new(w, h),
		16,
		Vector2.new(0, 10),
		45,
		HudKit.BLACK,
		0.4
	)
	local tray = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	}, {
		HudKit.corner(16),
		HudKit.vgradient({ { 0, hex(0x15305a) }, { 0.45, hex(0x11294d) }, { 1, hex(0x0d2242) } }),
	})
	local edge, edgeAlpha = hex(0x8fc4f0), 0.29
	-- Its 0.5 px hairline, as 1 px at about half the strength.
	local _, style = Parts.innerRing(tray, 16)
	style(1, edge, edgeAlpha * 0.6)
	-- A square corner: the tray's surface over the round one, with its own edges.
	local function squareCorner(left: boolean)
		local cornerX = if left then 0 else w - 16
		local patch = HudKit.rect(tray, cornerX, 0, 16, 16, hex(0x15305a))
		HudKit.rect(patch, 0, 0, 16, 1, edge, edgeAlpha * 0.6)
		HudKit.rect(patch, if left then 0 else 15, 0, 1, 16, edge, edgeAlpha * 0.6)
	end
	if openLeft then
		squareCorner(true)
	end
	if openRight then
		squareCorner(false)
	end
	return tray
end

-- An open folder tab over a tray (setup.rs `folder_tab`): the tray's own surface with its
-- outline, lit along its rounded top by `edge` (`inset 0 3px`), reaching a pixel down
-- over the tray's edge so the two are one. A gold edge glows under it.
function Parts.folderTab(
	parent: Instance,
	x: number,
	y: number,
	w: number,
	h: number,
	edge: Color3,
	edgeAlpha: number
): Frame
	local tab = HudKit.clip(parent, x, y, w, h)
	local surface = hex(0x15305a)
	create("Frame", {
		BackgroundColor3 = surface,
		Size = UDim2.fromOffset(w, h + 16),
		Parent = tab,
	}, { HudKit.corner(14) })
	create("Frame", {
		BackgroundColor3 = edge,
		BackgroundTransparency = 1 - edgeAlpha,
		Size = UDim2.fromOffset(w, h + 16),
		Parent = tab,
	}, { HudKit.corner(14) })
	create("Frame", {
		BackgroundColor3 = surface,
		Position = UDim2.fromOffset(0, 3),
		Size = UDim2.fromOffset(w, h + 16),
		Parent = tab,
	}, { HudKit.corner(14) })
	if edge == GOLD then
		Parts.radial(tab, Vector2.new(w / 2, 0), Vector2.new(w * 0.32, 22), GOLD, 0.25, nil, 1)
	end
	create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(1, 1),
		Size = UDim2.fromOffset(w - 2, h + 16),
		Parent = tab,
	}, { HudKit.corner(13), HudKit.stroke(hex(0x8fc4f0), 1, 1 - 0.29) })
	return tab
end

-- A dark well under a row of cards (`#071328` at 85%).
function Parts.well(parent: Instance, x: number, y: number, w: number, h: number): Frame
	return HudKit.rect(parent, x, y, w, h, hex(0x071328), 0.85, 14)
end

-- The section heading (paint.rs `section_label`): a gold bar and the display face, and a
-- note beside it (13 px, the tab line's blue) that the caller fills. Returns the note.
function Parts.sectionLabel(parent: Instance, position: Vector2, text: string): TextLabel
	HudKit.rect(parent, position.X - 2, position.Y, 8, 19, GOLD, 0.15, 2)
	HudKit.rect(parent, position.X, position.Y + 2, 4, 15, GOLD, 1, 1)
	local row = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X + 13, position.Y - 2),
		Size = UDim2.fromOffset(600, 24),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 10),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	HudKit.shadowed({
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 24),
		FontFace = HudKit.DISPLAY,
		TextSize = 19,
		TextColor3 = hex(0xeef5fc),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = text,
		Parent = row,
	})
	local note = HudKit.label({
		LayoutOrder = 2,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 24),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		TextColor3 = hex(0xd3e7f5),
		Text = "",
		Parent = row,
	})
	create("UIPadding", { PaddingTop = UDim.new(0, 3), Parent = note })
	return note
end

-- A word space in Roboto and Oswald, in ems.
local SPACE_WIDTH = 0.25

-- Fills `row` (a frame with a horizontal list layout) with `text`, a label a letter, so
-- the layout's padding spaces them: Roblox's text has no tracking.
local function setLetters(row: Frame, text: string, font: Font, size: number, color: Color3)
	for _, child in row:GetChildren() do
		-- A mark ahead of the letters (`buttonMark`) stays.
		if child:IsA("GuiObject") and child.LayoutOrder >= 0 then
			child:Destroy()
		end
	end
	for index, code in utf8.codes(text) do
		if code == 32 then
			-- A label of a lone space sizes to nothing: a word space stands in.
			create("Frame", {
				LayoutOrder = index,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(size * SPACE_WIDTH, size),
				Parent = row,
			})
			continue
		end
		HudKit.label({
			LayoutOrder = index,
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromScale(0, 1),
			FontFace = font,
			TextSize = size,
			TextColor3 = color,
			Text = utf8.char(code),
			Parent = row,
		})
	end
end

local function letterLayout(spacing: number, alignment: Enum.HorizontalAlignment): UIListLayout
	return create("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = alignment,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, spacing),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
end

-- Type with room between its letters (paint.rs `Lettering`), centred in `parent`.
-- Returns the row and a function that sets its text.
function Parts.spacedText(
	parent: Instance,
	font: Font,
	size: number,
	color: Color3,
	spacing: number
): (Frame, (string) -> ())
	local row = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = parent,
	}, { letterLayout(spacing, Enum.HorizontalAlignment.Center) })
	return row, function(text: string)
		setLetters(row, text, font, size, color)
	end
end

-- Spaced type as wide as its letters, `height` tall, placed by the caller (its
-- `Position` and `AnchorPoint`). Returns the row and a function that sets its text.
function Parts.letters(
	parent: Instance,
	font: Font,
	size: number,
	color: Color3,
	spacing: number,
	height: number
): (Frame, (string) -> ())
	local row = create("Frame", {
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, height),
		Parent = parent,
	}, { letterLayout(spacing, Enum.HorizontalAlignment.Left) })
	return row, function(text: string)
		setLetters(row, text, font, size, color)
	end
end

-- A button's mark before its label (paint.rs `lettered_button`'s icon): 16 points,
-- `BUTTON_ICON_GAP` before the letters, in the letters' row and ink.
local BUTTON_ICON = 16
local BUTTON_ICON_GAP = 8

local function buttonMark(row: Frame, name: string, color: Color3, spacing: number): ImageLabel
	local icon = HudArt.image(row, name, Vector2.zero, Vector2.new(BUTTON_ICON, BUTTON_ICON), color)
	icon.LayoutOrder = -2
	-- The layout's padding stands on either side of the gap's frame.
	create("Frame", {
		BackgroundTransparency = 1,
		LayoutOrder = -1,
		Size = UDim2.fromOffset(math.max(BUTTON_ICON_GAP - 2 * spacing, 0), BUTTON_ICON),
		Parent = row,
	})
	return icon
end

-- The gold button's warm glow (paint.rs `PRIMARY_GLOW`, `PRIMARY_GLOW_HOVER`): its
-- offset down, blur and strength, at rest and under the pointer.
local PRIMARY_GLOW_COLOR = hex(0xffb21c)
local PRIMARY_GLOW = { offset = 8, blur = 36, alpha = 0x33 / 255 }
local PRIMARY_GLOW_HOVER = { offset = 10, blur = 45, alpha = 0x66 / 255 }
local BUTTON_RADIUS = 10
-- How far a button rises under the pointer.
local HOVER_LIFT = 1

-- The gold primary button (paint.rs `lettered_button`, `ButtonStyle::Primary`): a warm
-- gradient with a light rim, a darker ledge along its foot and a soft glow, lifted a
-- pixel under the pointer, its glow growing. `icon` names a mark (HudArt) before the
-- label. Returns the button and a function that sets its label.
function Parts.primaryButton(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	text: string,
	font: Font?,
	textSize: number?,
	spacing: number?,
	icon: string?
): (TextButton, (string) -> ())
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	local function glow(style: { offset: number, blur: number, alpha: number }, lift: number)
		return HudArt.softShadow(
			holder,
			Vector2.new(0, -lift),
			size,
			BUTTON_RADIUS,
			Vector2.new(0, style.offset),
			style.blur,
			PRIMARY_GLOW_COLOR,
			style.alpha
		)
	end
	local restGlow = glow(PRIMARY_GLOW, 0)
	local hoverGlow = glow(PRIMARY_GLOW_HOVER, HOVER_LIFT)
	hoverGlow.Visible = false
	local face = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = holder,
	}, {
		HudKit.corner(BUTTON_RADIUS),
		HudKit.vgradient({
			{ 0, HudKit.mix(hex(0xffe46e), HudKit.WHITE, 0.6) },
			{ 1 / size.Y, hex(0xffe46e) },
			{ 0.48, GOLD },
			{ 1 - 3.5 / size.Y, hex(0xf4a91a) },
			{ 1 - 3 / size.Y, hex(0xc97d0e) },
			{ 1, hex(0xc97d0e) },
		}),
	})
	local ink = hex(0x1a2233)
	local letterSpacing = spacing or 1.5
	local row, setText =
		Parts.spacedText(face, font or HudKit.BOLD, textSize or 15, ink, letterSpacing)
	if icon then
		buttonMark(row, icon, ink, letterSpacing)
	end
	setText(text)
	local button = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = holder,
	})
	local function hover(on: boolean)
		face.Position = UDim2.fromOffset(0, if on then -HOVER_LIFT else 0)
		restGlow.Visible = not on
		hoverGlow.Visible = on
	end
	button.MouseEnter:Connect(function()
		hover(true)
	end)
	button.MouseLeave:Connect(function()
		hover(false)
	end)
	return button, setText
end

-- The secondary button (`ButtonStyle::Secondary`, or `Danger` when `danger`): a faint
-- glass fill inside a blue rim (red when it throws progress away), whiter under the
-- pointer. `icon` names a mark (HudArt) before the label.
function Parts.secondaryButton(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	text: string,
	danger: boolean?,
	icon: string?
): TextButton
	local holder = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 1 - 0.035,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	}, { HudKit.corner(BUTTON_RADIUS) })
	local _, rim = Parts.innerRing(holder, BUTTON_RADIUS)
	local ink = if danger then hex(0xffb2a7) else hex(0xe6f1f9)
	local spacing = 1.5
	local row, setText = Parts.spacedText(holder, HudKit.BOLD, 15, ink, spacing)
	local mark = if icon then buttonMark(row, icon, ink, spacing) else nil
	setText(text)
	local button = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = holder,
	})
	local function paint(hovered: boolean)
		holder.BackgroundTransparency = 1 - (if hovered then 0.09 else 0.035)
		-- A secondary button's ink goes white under the pointer; a danger one's stays.
		local shown = if hovered and not danger then HudKit.WHITE else ink
		for _, letter in row:GetChildren() do
			if letter:IsA("TextLabel") then
				letter.TextColor3 = shown
			end
		end
		if mark then
			mark.ImageColor3 = shown
		end
		if danger then
			rim(1.5, hex(0xff6f5e), 0.6)
		elseif hovered then
			rim(1.5, hex(0xcfe8fa), 1)
		else
			rim(1.5, hex(0x8bc2ec), 0.4)
		end
	end
	button.MouseEnter:Connect(function()
		paint(true)
	end)
	button.MouseLeave:Connect(function()
		paint(false)
	end)
	paint(false)
	return button
end

-- Tank pictures ------------------------------------------------------------------------

-- The original's tank pictures are renders (tools/tank-previews.ts) that icons.rs
-- `Art::tank` draws: a near-orthographic view from (8, 6, 6) toward (0, 0.6, 0.65) in
-- the model's frame (metres, +Z ahead) at one scale, 200 sheet pixels for 2.1875 m, each
-- tank cut from its 640 by 400 cell in a 560 by 300 window round its visible bounds.
-- Every chassis keeps that scale, so they stay comparable: a picture fits the window to
-- its box, not the tank's own bounds.
local PREVIEW_CAMERA_FROM = Vector3.new(8, 6, 6)
local PREVIEW_CAMERA_TARGET = Vector3.new(0, 0.6, 0.65)
local PREVIEW_PIXELS_PER_METRE = 200 / 2.1875
local PREVIEW_CELL = Vector2.new(640, 400)
local PREVIEW_WINDOW = Vector2.new(560, 300)
-- A narrow view from far back stands in for the orthographic camera: the tank's near
-- and far ends differ by a few percent in size, and the depth buffer still parts the
-- paint from the hull at that range.
local PREVIEW_FIELD_OF_VIEW = 5

-- Each chassis' window in its cell (`Art::tank`), its turn on the card (radians about
-- up, positive turns the nose toward the viewer: `POSE_YAW`) and its tracks' footprint,
-- width by length in metres (`FOOTPRINTS`).
local PORTRAITS = {
	Scout = { window = Vector2.new(64, 38), yaw = 0.2, footprint = Vector2.new(1.91, 3.72) },
	Balanced = { window = Vector2.new(75.5, 31), yaw = 0, footprint = Vector2.new(1.95, 4.27) },
	Heavy = { window = Vector2.new(58.5, 32.5), yaw = -0.16, footprint = Vector2.new(2.14, 4.7) },
}

-- The render's light (`SCENE`): a warm key from (5, 6, 3), over the flank, deck and
-- turret the card shows, its front shaded, and a dim warm hemisphere fill, here a flat
-- ambient of its sky's colour. A ViewportFrame has one light and no tone mapping, so the
-- cool rim light low from behind is left out.
local PREVIEW_SUN_FROM = Vector3.new(5, 6, 3)
local PREVIEW_SUN = hex(0xffeed8)
-- The render's fill is 42% of its sky, but Roblox's viewport, without the render's tone
-- mapping and rim light, left the cobalt hulls dull at that; 70% matched them by eye.
local PREVIEW_AMBIENT = hex(0xf4ece4):Lerp(HudKit.BLACK, 0.3)

-- The contact shadow painted under each render (`contactShadow`): the footprint grown
-- by `SHADOW_GROW` on the ground, blurred by 11 sheet pixels (the Gaussian's standard
-- deviation, here in metres) at 82% black, built as nested slabs out to
-- `SHADOW_REACH` deviations either side of the edge, each a hair (studs) below the last.
local SHADOW_GROUND = -0.17
local SHADOW_GROW = 0.35
local SHADOW_SPREAD = 11 / PREVIEW_PIXELS_PER_METRE
local SHADOW_OPACITY = 0.82
local SHADOW_REACH = 2.5
local SHADOW_LAYERS = 6
local SHADOW_LAYER_GAP = 0.02

-- A card tank's size in its box: its class's scale (catalog.rs `TANK_CARDS`, with the
-- desktop garage's heavy at 1) and the growth every card tank takes (setup.rs
-- `tank_card`).
local CLASS_SCALES = { Scout = 0.8, Balanced = 0.94, Heavy = 1.1 }
local CARD_GROWTH = 1.05

function Parts.cardTankScale(id: string, compact: boolean?): number
	local class = if id == "Heavy" and not compact then 1 else CLASS_SCALES[id] or 1
	return class * CARD_GROWTH
end

-- Lights a picture as the render is lit; a mirrored one has its light mirrored too.
local function lightPreview(viewport: ViewportFrame, mirrored: boolean)
	local side = if mirrored then -1 else 1
	viewport.Ambient = PREVIEW_AMBIENT
	viewport.LightColor = PREVIEW_SUN
	-- The way the light travels, from the sun toward the tank.
	viewport.LightDirection =
		-Vector3.new(PREVIEW_SUN_FROM.X * side, PREVIEW_SUN_FROM.Y, PREVIEW_SUN_FROM.Z)
end

-- A viewport for a tank's picture.
function Parts.viewport(parent: Instance, x: number, y: number, w: number, h: number): ViewportFrame
	local viewport = create("ViewportFrame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	lightPreview(viewport, false)
	viewport.CurrentCamera = create("Camera", { Parent = viewport })
	return viewport
end

-- Points the viewport's camera at a tank of kind `id` standing at the origin in its
-- model's frame, as the original draws its render in a box of the viewport's size: the
-- window fit to the box at `scale` of its height, centred. A mirrored picture (CSS
-- `scaleX(-1)`) is the view from the camera's mirror image across the tank's middle,
-- which the caller has turned the other way: a tank is near enough the same either side.
local function frameTank(viewport: ViewportFrame, id: string, mirrored: boolean, scale: number)
	local portrait = PORTRAITS[id] or PORTRAITS.Balanced
	local side = if mirrored then -1 else 1
	local target = PREVIEW_CAMERA_TARGET * M
	local from = Vector3.new(
		PREVIEW_CAMERA_FROM.X * side,
		PREVIEW_CAMERA_FROM.Y,
		PREVIEW_CAMERA_FROM.Z
	) * M
	local view = CFrame.lookAt(from, target)
	-- The window's centre: sheet pixels from the cell's centre, where the target falls.
	local offset = portrait.window + PREVIEW_WINDOW / 2 - PREVIEW_CELL / 2
	local center = target
		+ (view.RightVector * offset.X * side - view.UpVector * offset.Y)
			* (M / PREVIEW_PIXELS_PER_METRE)
	local width, height = viewport.Size.X.Offset, math.max(viewport.Size.Y.Offset, 1)
	local pictureHeight = math.min(height, width * PREVIEW_WINDOW.Y / PREVIEW_WINDOW.X) * scale
	local halfHeight = height / 2 * PREVIEW_WINDOW.Y / PREVIEW_PIXELS_PER_METRE / pictureHeight * M
	local distance = halfHeight / math.tan(math.rad(PREVIEW_FIELD_OF_VIEW) / 2)
	local camera = viewport:FindFirstChildOfClass("Camera") :: Camera
	camera.FieldOfView = PREVIEW_FIELD_OF_VIEW
	camera.CFrame = CFrame.lookAt(center - view.LookVector * distance, center)
end

-- The standard normal distribution's share below `x`, near enough (a logistic fit).
local function belowNormal(x: number): number
	return 1 / (1 + math.exp(-1.702 * x))
end

-- The render's soft contact shadow under a tank of kind `id`, turned by `turn` as the
-- tank is: black slabs on the ground, one colour, so their order does not matter.
local function contactShadow(model: Model, id: string, turn: CFrame)
	local portrait = PORTRAITS[id] or PORTRAITS.Balanced
	local reach = SHADOW_REACH * SHADOW_SPREAD
	local edges = table.create(SHADOW_LAYERS)
	local bands = table.create(SHADOW_LAYERS)
	local inner = -reach
	for layer = 1, SHADOW_LAYERS do
		local edge = reach * (2 * layer / SHADOW_LAYERS - 1)
		edges[layer] = edge
		bands[layer] = SHADOW_OPACITY * belowNormal(-(inner + edge) / 2 / SHADOW_SPREAD)
		inner = edge
	end
	for layer, alpha in layerAlphas(bands) do
		local half = portrait.footprint / 2 + Vector2.one * (SHADOW_GROW + edges[layer])
		create("Part", {
			Name = "ContactShadow",
			Anchored = true,
			CanCollide = false,
			CanQuery = false,
			CanTouch = false,
			CastShadow = false,
			Color = HudKit.BLACK,
			Material = Enum.Material.SmoothPlastic,
			Transparency = 1 - alpha,
			Size = Vector3.new(2 * half.X * M, 0.01, 2 * half.Y * M),
			CFrame = turn * CFrame.new(0, SHADOW_GROUND * M - layer * SHADOW_LAYER_GAP, 0),
			Parent = model,
		})
	end
end

-- Where a picture's tank comes from. The original's meshes carry their paint in their
-- vertex colours, one set of chunks a team (Meshes.Tanks: the Bruiser's hull is chunk
-- 19 in blue and 30 in red), and a MeshPart's colour only multiplies them, so a red tank
-- cannot be repainted blue here; nor can the client build a tank, whose mesh bytes stay
-- in ServerStorage. A picture copies, in order:
-- 1. the server's dressed template of that kind and team, `ReplicatedStorage.TankPreviews`
--    `<kind>-<team>`, where the server publishes one;
-- 2. else a tank of that kind and team the client has seen on the field, kept from the
--    first sighting, so the respawn picker still shows the player's own after it burns;
-- 3. else, unless the team is strict, one of the other team, as a stand-in the caller
--    replaces by asking again.
local TEMPLATES = "TankPreviews"
-- How long a newly dressed tank is given for its pieces to arrive before it is copied.
local DRESS_SETTLE_SECONDS = 1

local TankMeshes = require(Shared:WaitForChild("Meshes"):WaitForChild("Tanks")) :: any

-- Kept copies of dressed tanks at rest, by `<kind>-<team>`.
local restingCopies: { [string]: Model } = {}

local function copyKey(id: string, team: number): string
	return id .. "-" .. tostring(team)
end

-- How many mesh pieces a dressed tank of kind `id` and `team` wears (TankVisuals.dress:
-- every piece's chunks but the liveries', and one livery's), so a copy waits for all.
local function dressedPieces(id: string, team: number): number
	local kinds = TankMeshes.models[id]
	local model = kinds and kinds[team]
	if not model then
		return 0
	end
	local count, livery = 0, math.huge
	for _, piece in model do
		if string.sub(piece.name, 1, 7) == "livery-" then
			livery = math.min(livery, #piece.chunks)
		else
			count += #piece.chunks
		end
	end
	return count + (if livery == math.huge then 0 else livery)
end

-- Whether `model` is a dressed tank, alive.
local function dressed(model: Instance): boolean
	return model:IsA("Model")
		and model:GetAttribute("Dressed") == true
		and not model:GetAttribute("Wreck")
		and type(model:GetAttribute("Vehicle")) == "string"
		and type(model:GetAttribute("Team")) == "number"
end

-- Whether `model`, a dressed tank, wears every piece of its kind yet: only a whole one is
-- kept for good.
local function whole(model: Instance): boolean
	local id, team = model:GetAttribute("Vehicle") :: string, model:GetAttribute("Team") :: number
	local pieces = 0
	for _, part in model:GetDescendants() do
		if part:IsA("MeshPart") then
			pieces += 1
		end
	end
	return pieces >= dressedPieces(id, team)
end

-- A copy of a dressed tank at rest: anchored, its joints gone, its turret straight
-- ahead, and the original model's origin (on the ground under the hull, +Z ahead) at
-- the world's. Each part moves itself, since a clone of a welded tank does not always
-- follow `PivotTo` out of the world.
local function restingCopy(source: Model): Model?
	local ok, clone = pcall(function()
		local wasArchivable = source.Archivable
		source.Archivable = true
		local copy = source:Clone()
		source.Archivable = wasArchivable
		return copy
	end)
	if not ok or not clone then
		return nil
	end
	local hull = clone.PrimaryPart
	-- The turret as it rests, straight ahead: it and the pieces welded to it turn back
	-- from wherever the tank on the field aims.
	local straighten = CFrame.identity
	local onTurret: { BasePart } = {}
	local joint = hull and hull:FindFirstChild("TurretJoint")
	local turret = clone:FindFirstChild("Turret")
	if hull and joint and joint:IsA("Motor6D") and turret and turret:IsA("BasePart") then
		straighten = hull.CFrame
			* CFrame.new(joint.C0.Position)
			* joint.C1:Inverse()
			* turret.CFrame:Inverse()
		table.insert(onTurret, turret)
		for _, weld in clone:GetDescendants() do
			if weld:IsA("WeldConstraint") then
				if weld.Part0 == turret and weld.Part1 then
					table.insert(onTurret, weld.Part1)
				elseif weld.Part1 == turret and weld.Part0 then
					table.insert(onTurret, weld.Part0)
				end
			end
		end
	end
	for _, child in clone:GetDescendants() do
		if
			child:IsA("Constraint")
			or child:IsA("JointInstance")
			or child:IsA("WeldConstraint")
			or child:IsA("BillboardGui")
			or child:IsA("LuaSourceContainer")
		then
			child:Destroy()
		elseif child:IsA("BasePart") then
			child.Anchored = true
		end
	end
	for _, part in onTurret do
		part.CFrame = straighten * part.CFrame
	end
	local origin = if hull then hull.CFrame * TankModel.modelOrigin(hull) else clone:GetPivot()
	local toOrigin = origin:Inverse()
	for _, part in clone:GetDescendants() do
		if part:IsA("BasePart") then
			part.CFrame = toOrigin * part.CFrame
		end
	end
	clone.WorldPivot = toOrigin * clone.WorldPivot
	return clone
end

-- Keeps a resting copy of `model` (a whole tank) unless one of its kind and team is
-- kept already; returns the kept copy.
local function remember(model: Model): Model?
	local key =
		copyKey(model:GetAttribute("Vehicle") :: string, model:GetAttribute("Team") :: number)
	local kept = restingCopies[key]
	if not kept then
		kept = restingCopy(model)
		if kept then
			restingCopies[key] = kept
		end
	end
	return kept
end

-- Watches the field once, from the first picture on, keeping a copy of each kind and
-- team as it is first seen dressed.
local watching = false
local function watchField()
	if watching then
		return
	end
	watching = true
	task.spawn(function()
		local folder = workspace:WaitForChild("Tanks", math.huge) :: Instance
		local function consider(model: Instance)
			task.delay(DRESS_SETTLE_SECONDS, function()
				if model.Parent == folder and dressed(model) and whole(model) then
					remember(model :: Model)
				end
			end)
		end
		local function watch(model: Instance)
			if model:IsA("Model") then
				model:GetAttributeChangedSignal("Dressed"):Connect(function()
					consider(model)
				end)
				consider(model)
			end
		end
		folder.ChildAdded:Connect(watch)
		for _, model in folder:GetChildren() do
			watch(model)
		end
	end)
end

-- A resting copy of a tank of kind `id` for `team`'s picture, and whether it wears
-- that team's paint; nil if none is to be had.
local function previewSource(id: string, team: number, strictTeam: boolean?): (Model?, boolean)
	local key = copyKey(id, team)
	local templates = ReplicatedStorage:FindFirstChild(TEMPLATES)
	local template = templates and templates:FindFirstChild(key)
	if not restingCopies[key] and template and template:IsA("Model") then
		local copy = restingCopy(template)
		if copy then
			copy:SetAttribute("Team", team)
			restingCopies[key] = copy
		end
	end
	if restingCopies[key] then
		return restingCopies[key], true
	end
	-- A tank still taking its pieces on shows as it is, but is not kept.
	local function copyOf(model: Model): Model?
		return if whole(model) then remember(model) else restingCopy(model)
	end
	local folder = workspace:FindFirstChild("Tanks")
	local stand: Model? = nil
	for _, model in if folder then folder:GetChildren() else {} do
		if model:GetAttribute("Vehicle") == id and dressed(model) then
			if model:GetAttribute("Team") == team then
				return copyOf(model :: Model), true
			elseif not stand then
				stand = model :: Model
			end
		end
	end
	if strictTeam then
		return nil, false
	end
	local other = restingCopies[copyKey(id, if team == 1 then 2 else 1)]
	if other then
		return other, false
	end
	return if stand then copyOf(stand) else nil, false
end

-- A tank's picture: a copy of a dressed tank of its kind in `team`'s paint (see
-- `previewSource`), turret straight ahead, posed and framed as the original's render,
-- facing left, or right when `mirrored` (the poster's blue tank). `scale` sizes it in
-- its box as `Art::tank` does: a garage card's (`cardTankScale`) unless given. Returns
-- whether it shows the team's own paint; a stand-in of the other team shows meanwhile
-- unless `strictTeam`, and callers keep asking until it is replaced.
function Parts.fillPreview(
	viewport: ViewportFrame,
	id: string,
	team: number,
	mirrored: boolean?,
	strictTeam: boolean?,
	scale: number?
): boolean
	watchField()
	local shown = viewport:FindFirstChildOfClass("Model")
	if shown and shown:GetAttribute("Team") == team then
		return true
	end
	local source, exact = previewSource(id, team, strictTeam)
	if not source or (shown and not exact) then
		return false
	end
	if shown then
		shown:Destroy()
	end
	local clone = source:Clone()
	-- Turned as the card shows the chassis.
	local yaw = (PORTRAITS[id] or PORTRAITS.Balanced).yaw
	local turn = CFrame.Angles(0, if mirrored then -yaw else yaw, 0)
	for _, part in clone:GetDescendants() do
		if part:IsA("BasePart") then
			part.CFrame = turn * part.CFrame
		end
	end
	clone.WorldPivot = turn * clone.WorldPivot
	contactShadow(clone, id, turn)
	clone.Parent = viewport
	lightPreview(viewport, mirrored == true)
	frameTank(viewport, id, mirrored == true, scale or Parts.cardTankScale(id))
	return exact
end

-- Choice cards -------------------------------------------------------------------------

-- An unchosen card's fill (`--card`, `--card-hover`).
local function cardFill(hovered: boolean): Color3
	return if hovered then hex(0x1b3966) else hex(0x10264a)
end

export type ChoiceFrame = {
	glow: Frame,
	fill: Frame,
	set: (selected: boolean, hovered: boolean) -> (),
	-- One colour over the whole fill, unlit.
	flat: (color: Color3) -> (),
}

-- A selectable card's frame (setup.rs `choice_frame`): lit glass with a gold glow when
-- chosen, a darker well otherwise. The glow goes in `outside`, the fill in `inside`.
local function choiceFrame(outside: Instance, inside: Instance, size: Vector2): ChoiceFrame
	local glow = HudKit.rect(outside, -4, -4, size.X + 8, size.Y + 8, GOLD, 0.08, 14)
	local gradient = HudKit.vgradient({ { 0, HudKit.WHITE } })
	local fill = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = inside,
	}, { HudKit.corner(10), gradient })
	return {
		glow = glow,
		fill = fill,
		set = function(selected: boolean, hovered: boolean)
			glow.Visible = selected
			if selected then
				gradient.Color = HudKit.colors({
					{ 0, HudKit.mix(CARD_SELECTED, HudKit.WHITE, 0.07) },
					{ 0.6, CARD_SELECTED },
					{ 1, CARD_SELECTED },
				})
			else
				gradient.Color = ColorSequence.new(cardFill(hovered))
			end
		end,
		-- The fill stays white: the gradient carries the colour, and a UIGradient
		-- multiplies the frame's own.
		flat = function(color: Color3)
			glow.Visible = false
			gradient.Color = ColorSequence.new(color)
		end,
	}
end

-- A choice card's ring (setup.rs `choice_ring`): gold and 2 wide when chosen, a faint
-- hairline otherwise.
local function choiceRing(parent: Instance): (Frame, (selected: boolean) -> ())
	local frame, style = Parts.innerRing(parent, 10)
	return frame,
		function(selected: boolean)
			if selected then
				style(2, GOLD, 1)
			else
				style(1, hex(0x9fd0ff), 0.08)
			end
		end
end

local function hitButton(parent: Instance): TextButton
	return create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = parent,
	})
end

-- A badge after a map's name (`EXTRA`): white bold capitals on `color`.
local function badge(parent: Instance, order: number, text: string, color: Color3): Frame
	local holder = create("Frame", {
		LayoutOrder = order,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(42, MAP_NAME_LINE),
		Parent = parent,
	})
	local pill = HudKit.rect(holder, 0, 2, 42, 16, color, 1, 4)
	HudKit.label({
		Size = UDim2.fromScale(1, 1),
		TextSize = 10,
		TextColor3 = HudKit.WHITE,
		Text = text,
		Parent = pill,
	})
	return holder
end

export type MapState = {
	-- The map this player's MAP marks gold: the host's own choice.
	chosen: boolean,
	-- The room's map shown to a player who cannot change it: fixed, with a lock.
	fixed: boolean,
	-- Beside a fixed map, the others are out of play.
	outOfPlay: boolean,
	-- The map the room is playing now.
	inPlay: boolean,
	enabled: boolean,
}

export type MapCardView = {
	frame: Frame,
	button: TextButton,
	set: (MapState) -> (),
}

-- A map card (setup.rs `map_card`, `MapLayout::Row`): its name and line over its
-- landscape, washed in the map's tint. An extra level shows its tile and an EXTRA badge
-- in place of the art. A guest's card shows the room's map fixed, with a lock, and the
-- other maps out of play; the map being played wears a NOW badge.
function Parts.mapCard(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	id: string,
	name: string,
	description: string,
	tint: Color3,
	extra: boolean
): MapCardView
	local w, h = size.X, size.Y
	local frame = create("Frame", {
		Name = id,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	local body = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, { HudKit.corner(10) })
	local choice = choiceFrame(frame, body, size)
	HudKit.adopt(body, frame)
	-- The tint from 30% down to half strength at the foot.
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = body,
	}, { HudKit.vgradient({ { 0, tint } }, { { 0, 0 }, { 0.3, 0 }, { 1, 0.5 } }) })
	if extra then
		local side = h * 0.7
		local tile =
			HudKit.rect(body, w - h * 0.6 - side / 2, (h - side) / 2, side, side, tint, 0.6, 8)
		-- The tile's grid (`stress`, `yard`), drawn as its outline and two rules each way.
		local inset = side * 0.2
		local box = side - 2 * inset
		create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(inset + 1, inset + 1),
			Size = UDim2.fromOffset(box - 2, box - 2),
			Parent = tile,
		}, { HudKit.stroke(HudKit.WHITE, 2 * box / 16) })
		for _, share in { 1 / 3, 2 / 3 } do
			HudKit.rect(
				tile,
				inset,
				inset + box * share - box / 16,
				box,
				2 * box / 16,
				HudKit.WHITE
			)
			HudKit.rect(
				tile,
				inset + box * share - box / 16,
				inset,
				2 * box / 16,
				box,
				HudKit.WHITE
			)
		end
	elseif HudMapArt.has(id) then
		local artHeight = h * MAP_ART_SHARE
		local artWidth = artHeight * HudMapArt.VIEW.X / HudMapArt.VIEW.Y
		local art = create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(w - artWidth + MAP_ART_PAST_EDGE, h - artHeight),
			Size = UDim2.fromOffset(artWidth, artHeight),
			Parent = body,
		})
		HudMapArt.draw(art, id, artHeight)
		-- The scrim under the words: solid to 150 px from the right, clear from 60.
		local solid = math.max(0, (w - SCRIM_SOLID) / w)
		local clear = math.max(0.01, (w - SCRIM_CLEAR) / w)
		local stops = if solid > 0
			then { { 0, 1 }, { solid, 1 }, { clear, 0 }, { 1, 0 } }
			else { { 0, 1 }, { clear, 0 }, { 1, 0 } }
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Size = UDim2.fromScale(1, 1),
			Parent = body,
		}, { HudKit.hgradient({ { 0, hex(0x0b1b36) } }, stops) })
	end
	-- Until it is chosen a card shows its scene at part strength: its own fill over it.
	local dim = create(
		"Frame",
		{ Size = UDim2.fromScale(1, 1), Parent = body },
		{ HudKit.corner(10) }
	)
	-- The name over the line, the pair centred; badges follow the name.
	local detail = w >= SPEC_LINE_WIDTH and h >= MAP_DETAIL_HEIGHT
	local block = MAP_NAME_LINE + (if detail then MAP_DETAIL_GAP + MAP_DETAIL_LINE else 0)
	local top = (h - block) / 2
	local nameRow = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(MAP_PADDING, top),
		Size = UDim2.fromOffset(w - 2 * MAP_PADDING, MAP_NAME_LINE),
		Parent = body,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	HudKit.shadowed({
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, MAP_NAME_LINE),
		TextSize = 15,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = name,
		Parent = nameRow,
	}, 1)
	if extra then
		badge(nameRow, 2, "EXTRA", hex(0x6a5ea8))
	end
	local nowBadge = badge(nameRow, 3, "NOW", hex(0x2c6fa8))
	if detail then
		HudKit.label({
			Position = UDim2.fromOffset(MAP_PADDING, top + MAP_NAME_LINE + MAP_DETAIL_GAP),
			Size = UDim2.fromOffset(w - 2 * MAP_PADDING, MAP_DETAIL_LINE),
			FontFace = HudKit.REGULAR,
			TextSize = 12,
			TextColor3 = hex(0xc9def0),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = description,
			Parent = body,
		})
	end
	-- The lock: at the end of the words' column, or past the words where they run longer.
	local lock = Parts.lock(
		body,
		Vector2.new(w - MAP_ART_COLUMN - LOCK_SIZE.X, (h - LOCK_SIZE.Y) / 2),
		HudKit.TEXT_DIM
	)
	task.spawn(function()
		local words = Parts.textWidth(name, HudKit.BOLD, 15)
		if detail then
			words = math.max(words, Parts.textWidth(description, HudKit.REGULAR, 12))
		end
		local left = math.max(w - MAP_ART_COLUMN - LOCK_SIZE.X, MAP_PADDING + words + LOCK_GAP)
		lock.Position = UDim2.fromOffset(math.min(left, w - LOCK_SIZE.X - 8), (h - LOCK_SIZE.Y) / 2)
	end)
	-- The room map's muted ring (`room_map_ring`), hidden under the scrim by the words.
	local fixedRing = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(2, 2),
		Size = UDim2.new(1, -4, 1, -4),
		Parent = frame,
	}, { HudKit.corner(8) })
	local fixedStroke = HudKit.stroke(HudKit.TEXT_DIM, 2)
	fixedStroke.Parent = fixedRing
	if not extra then
		local hidden = math.max(0, (w - SCRIM_SOLID) / w)
		local shown = math.max(hidden + 0.01, (w - SCRIM_CLEAR) / w)
		create("UIGradient", {
			Transparency = HudKit.alphas({ { 0, 0 }, { hidden, 0 }, { shown, 1 }, { 1, 1 } }),
			Parent = fixedStroke,
		})
	end
	local ringFrame, setRing = choiceRing(frame)
	local button = hitButton(frame)
	local state: MapState =
		{ chosen = false, fixed = false, outOfPlay = false, inPlay = false, enabled = true }
	local hovered = false
	local function paint()
		local hover = hovered and state.enabled
		local chosen = state.chosen and not state.outOfPlay
		if state.fixed then
			choice.flat(CARD_SELECTED)
		else
			choice.set(chosen, hover)
		end
		if state.fixed and not state.chosen then
			dim.Visible = true
			dim.BackgroundColor3 = CARD_SELECTED
			dim.BackgroundTransparency = UNCHOSEN_SCENE
		elseif not state.chosen then
			dim.Visible = true
			dim.BackgroundColor3 = cardFill(hover)
			dim.BackgroundTransparency = if hover then HOVERED_SCENE else UNCHOSEN_SCENE
		else
			dim.Visible = false
		end
		nowBadge.Visible = state.inPlay
		lock.Visible = state.fixed
		fixedRing.Visible = state.fixed
		setRing(chosen)
		-- The ring hides on a fixed card and on the player's own map out of play.
		ringFrame.Visible = not state.fixed and not (state.outOfPlay and state.chosen)
		body.GroupTransparency = if state.outOfPlay then 1 - OUT_OF_PLAY_OPACITY else 0
	end
	button.MouseEnter:Connect(function()
		hovered = true
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	paint()
	return {
		frame = frame,
		button = button,
		set = function(new: MapState)
			state = new
			button.Active = new.enabled
			paint()
		end,
	}
end

export type BattleCardView = {
	frame: Frame,
	button: TextButton,
	set: (selected: boolean, available: boolean, detail: string) -> (),
	-- Fills the pictures from the tanks on the field; returns whether all are in.
	refresh: () -> boolean,
}

-- A tank of a battle poster: its kind, team, whether it faces right, and its box.
type PosterTank = { id: string, team: number, mirrored: boolean, box: Rect }

-- A battle format card (setup.rs `battle_card` with `GARAGE_TEAM_ART`): a tall poster of
-- tanks over its scene's washes, its name and line. Team Battle sets a red heavy over a
-- blue tank across a VS disc; Solo Assault a red tank before a blue squad.
function Parts.battleCard(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	name: string,
	team: boolean
): BattleCardView
	local w, h = size.X, size.Y
	local frame = create("Frame", {
		Name = name,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	local scene = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	}, { HudKit.corner(10) })
	local choice = choiceFrame(frame, scene, size)
	HudKit.adopt(scene, frame)
	-- The scene's washes (`battle_scene`), which tell a two-sided fight from a lone tank.
	local glows = if team
		then { { 1, 0.1, 0.6, 0.7, 0xff4d5e, 0.3 }, { 0, 0.1, 0.6, 0.7, 0x3ea6ff, 0.28 } }
		else {
			{ 0.5, 0.62, 0.46, 0.4, 0xffd686, 0.32 },
			{ 0.6, 0.35, 0.7, 0.7, 0xd0283f, 0.36 },
			{ 0.2, 0, 0.8, 0.6, 0x3ea6ff, 0.18 },
		}
	for _, glow in glows do
		Parts.radial(
			scene,
			Vector2.new(w * glow[1], h * glow[2]),
			Vector2.new(w * glow[3], h * glow[4]),
			hex(glow[5]),
			glow[6]
		)
	end
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = scene,
	}, { HudKit.vgradient({ { 0, hex(0x050c1a) } }, { { 0, 0 }, { 0.55, 0 }, { 1, 0.6 } }) })
	-- The tanks, placed as the poster's art places them.
	local tanks: { PosterTank } = {}
	if team then
		local artHeight = h - 68
		local tankWidth = w * 0.66
		local tankHeight = tankWidth * 300 / 560
		table.insert(tanks, {
			id = "Heavy",
			team = 2,
			mirrored = false,
			box = Rect.new(
				w * 0.98 - tankWidth,
				6 + artHeight * 0.06,
				w * 0.98,
				6 + artHeight * 0.06 + tankHeight
			),
		})
		local blueTop = 6 + artHeight * (1 - 0.04) - tankHeight
		table.insert(tanks, {
			id = "Balanced",
			team = 1,
			mirrored = true,
			box = Rect.new(w * 0.02, blueTop, w * 0.02 + tankWidth, blueTop + tankHeight),
		})
	else
		local artHeight = math.min(152, h - 68)
		local artTop = h - 62 - math.max((h - 220) / 2, 0) - artHeight
		for _, place in
			{
				{ "Scout", 0.07, 0.08, 0.36 },
				{ "Balanced", 0.37, 0, 0.3 },
				{ "Heavy", 0, 0.1, 0.36 },
			}
		do
			local tankHeight = artHeight * place[4]
			local tankWidth = tankHeight * 560 / 300
			local left = if place[1] == "Heavy" then w * 0.93 - tankWidth else w * place[2]
			local top = artTop + artHeight * place[3]
			table.insert(tanks, {
				id = place[1],
				team = 1,
				mirrored = false,
				box = Rect.new(left, top, left + tankWidth, top + tankHeight),
			})
		end
		local tankHeight = artHeight * 0.8
		local tankWidth = tankHeight * 560 / 300
		local top = artTop + artHeight - tankHeight
		table.insert(tanks, {
			id = "Balanced",
			team = 2,
			mirrored = false,
			box = Rect.new((w - tankWidth) / 2, top, (w + tankWidth) / 2, top + tankHeight),
		})
	end
	local viewports: { ViewportFrame } = {}
	for index, tank in tanks do
		viewports[index] =
			Parts.viewport(frame, tank.box.Min.X, tank.box.Min.Y, tank.box.Width, tank.box.Height)
	end
	local front = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = frame,
	})
	if team then
		local versus = Vector2.new(w / 2, 6 + (h - 68) / 2)
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = hex(0x10264a),
			Position = UDim2.fromOffset(versus.X, versus.Y),
			Size = UDim2.fromOffset(44, 44),
			Parent = front,
		}, { HudKit.round() })
		ring(front, versus, 21, 2, GOLD)
		HudKit.label({
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(versus.X, versus.Y + 1),
			Size = UDim2.fromOffset(44, 30),
			FontFace = HudKit.DISPLAY,
			TextSize = 20,
			TextColor3 = HudKit.GOLD_HOT,
			Text = "VS",
			Parent = front,
		})
	end
	HudKit.shadowed({
		Position = UDim2.fromOffset(16, h - 33 - BATTLE_TITLE_SIZE),
		Size = UDim2.fromOffset(w - 32, BATTLE_TITLE_SIZE + 4),
		FontFace = HudKit.DISPLAY,
		TextSize = BATTLE_TITLE_SIZE,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = string.upper(name),
		Parent = front,
	})
	local detailLabel = HudKit.label({
		Position = UDim2.fromOffset(16, h - 28),
		Size = UDim2.fromOffset(w - 32, 16),
		FontFace = HudKit.REGULAR,
		TextSize = 12,
		TextColor3 = hex(0xc9def0),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = front,
	})
	local _, setRing = choiceRing(front)
	-- An unchosen poster answers the pointer with a light rim.
	local _, hoverRim = Parts.innerRing(front, 10)
	local button = hitButton(frame)
	local selected, available, hovered = false, true, false
	local function paint()
		choice.set(selected, hovered and available)
		setRing(selected)
		if hovered and available and not selected then
			hoverRim(2, hex(0xcfe8ff), 0x59 / 255)
		else
			hoverRim(1, hex(0xcfe8ff), 0)
		end
		local fade = if available then 0 else 1 - Parts.UNAVAILABLE_OPACITY
		scene.GroupTransparency = fade
		front.GroupTransparency = fade
		for _, viewport in viewports do
			viewport.ImageTransparency = fade
		end
		choice.glow.BackgroundTransparency = 1 - 0.08 * (1 - fade)
	end
	button.MouseEnter:Connect(function()
		hovered = true
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	paint()
	return {
		frame = frame,
		button = button,
		set = function(isSelected: boolean, isAvailable: boolean, detail: string)
			selected, available = isSelected, isAvailable
			detailLabel.Text = detail
			button.Active = isAvailable
			paint()
		end,
		refresh = function(): boolean
			local complete = true
			for index, tank in tanks do
				-- A poster's box is the render's window: it fills it at full scale.
				complete = Parts.fillPreview(
					viewports[index],
					tank.id,
					tank.team,
					tank.mirrored,
					nil,
					1
				) and complete
			end
			return complete
		end,
	}
end

-- Strength bars for a difficulty (setup.rs `difficulty_bars`): one, two or three lit in
-- its colour, muted unless it is the chosen level.
local BARS_CHOSEN = { hex(0x5fe39a), GOLD, hex(0xff5d6c) }
local BARS_MUTED = { hex(0x3fae74), hex(0xc99a22), hex(0xc8404f) }
local BAR_HEIGHTS = { 10 / 24, 17 / 24, 1 }

export type DifficultyView = {
	frame: Frame,
	button: TextButton,
	set: (selected: boolean, enabled: boolean) -> (),
}

-- A difficulty level (setup.rs `difficulty_segment`): its name, what it changes and its
-- strength bars. `level` counts from 1.
function Parts.difficultySegment(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	level: number,
	name: string,
	detail: string
): DifficultyView
	local w, h = size.X, size.Y
	local frame = create("Frame", {
		Name = name,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	local choice = choiceFrame(frame, frame, size)
	-- Two lines of what it changes, under the name, the pair centred.
	local textHeight = 2 * DIFFICULTY_LINE
	local top = math.max((h - DIFFICULTY_NAME_ROW - textHeight) / 2, DIFFICULTY_PADDING)
	HudKit.shadowed({
		Position = UDim2.fromOffset(18, top),
		Size = UDim2.fromOffset(w - 36, 28),
		FontFace = HudKit.DISPLAY,
		TextSize = 24,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = string.upper(name),
		Parent = frame,
	})
	HudKit.label({
		Position = UDim2.fromOffset(18, top + DIFFICULTY_NAME_ROW),
		Size = UDim2.fromOffset(w - DIFFICULTY_TEXT_INSET, textHeight),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		LineHeight = DIFFICULTY_LINE / HudKit.textSize(HudKit.REGULAR, 13),
		TextColor3 = hex(0xd0e4f3),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextWrapped = true,
		Text = detail,
		Parent = frame,
	})
	local barsBox = Rect.new(w - 58.4, h / 2 - 15.6, w - 58.4 + 36.4, h / 2 + 15.6)
	local barWidth = barsBox.Width / 4
	local bars: { Frame } = {}
	for bar = 1, 3 do
		local height = barsBox.Height * BAR_HEIGHTS[bar]
		bars[bar] = HudKit.rect(
			frame,
			barsBox.Min.X + (bar - 1) * (barsBox.Width - barWidth) / 2,
			barsBox.Max.Y - height,
			barWidth,
			height,
			HudKit.WHITE,
			1,
			2
		)
	end
	local _, setRing = choiceRing(frame)
	local button = hitButton(frame)
	local selected, enabled, hovered = false, true, false
	local function paint()
		choice.set(selected, hovered and enabled)
		for bar, column in bars do
			if bar > level then
				column.BackgroundColor3 = HudKit.WHITE
				column.BackgroundTransparency = 1 - 0x1f / 255
			else
				column.BackgroundColor3 = if selected then BARS_CHOSEN[level] else BARS_MUTED[level]
				column.BackgroundTransparency = 0
			end
		end
		setRing(selected)
	end
	button.MouseEnter:Connect(function()
		hovered = true
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	paint()
	return {
		frame = frame,
		button = button,
		set = function(isSelected: boolean, isEnabled: boolean)
			selected, enabled = isSelected, isEnabled
			button.Active = isEnabled
			paint()
		end,
	}
end

-- A play tab (setup.rs `play_tab` with `WIDE_TAB`, open): the folder tab lit gold, its
-- gold badge with the people, its name in the display face and its line beside it.
-- Returns a function that sets the line.
function Parts.playTab(
	parent: Instance,
	x: number,
	y: number,
	w: number,
	h: number,
	multiplayer: boolean,
	name: string
): (string) -> ()
	local tab = Parts.folderTab(parent, x, y, w, h, GOLD, 1)
	local paddingLeft, badgeSize, gap = 17, 34, 12
	local middle = 10 + (h - 20) / 2
	local badgeFrame = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(paddingLeft, middle - badgeSize / 2),
		Size = UDim2.fromOffset(badgeSize, badgeSize),
		Parent = tab,
	}, { HudKit.corner(9), HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, GOLD } }) })
	Parts.personIcon(badgeFrame, Vector2.new(6, 6), badgeSize - 12, multiplayer, hex(0x1a2233))
	local row = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(paddingLeft + badgeSize + gap, middle - 15),
		Size = UDim2.fromOffset(w - paddingLeft * 2 - badgeSize - gap, 30),
		Parent = tab,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, gap),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local title = HudKit.label({
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 30),
		FontFace = HudKit.DISPLAY,
		TextSize = 23,
		TextColor3 = HudKit.WHITE,
		Text = name,
		Parent = row,
	})
	create("UIPadding", { PaddingTop = UDim.new(0, 2), Parent = title })
	local line = HudKit.label({
		LayoutOrder = 2,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 30),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		TextColor3 = hex(0xd3e7f5),
		Parent = row,
	})
	create("UIPadding", { PaddingTop = UDim.new(0, 6), Parent = line })
	return function(text: string)
		line.Text = text
	end
end

-- The corner plate's key (setup.rs `corner_buttons`): Settings' gear on a small plate.
function Parts.cornerGear(parent: Instance, x: number, y: number): TextButton
	local plateSize = 44
	HudKit.plate(parent, UDim2.fromOffset(x, y), Vector2.new(plateSize, plateSize), 9, nil)
	local cell = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(x + 4, y + 4),
		Size = UDim2.fromOffset(36, 36),
		Parent = parent,
	}, { HudKit.corner(7) })
	local icon = HudIcons.make(cell, "gear", Vector2.new(18, 18), 20, hex(0xe9f2fb))
	local button = hitButton(cell)
	button.MouseEnter:Connect(function()
		cell.BackgroundTransparency = 1 - 0.08
		HudIcons.tint(icon, HudKit.WHITE)
	end)
	button.MouseLeave:Connect(function()
		cell.BackgroundTransparency = 1
		HudIcons.tint(icon, hex(0xe9f2fb))
	end)
	return button
end

return Parts
