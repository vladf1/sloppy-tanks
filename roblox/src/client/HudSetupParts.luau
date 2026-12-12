--!strict
-- Shared dialog controls, tank portraits and lettering.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local MeshData = require(Shared:WaitForChild("MeshData"))

local BackdropArt = require(script.Parent.BackdropArt)
local HudArt = require(script.Parent.HudArt)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex
local GOLD = HudKit.GOLD

local Parts = {}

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

-- Single shared radial falloff texture (64x64 white-to-clear gradient), tinted per
-- wash via ImageColor3 / ImageTransparency: 1 ImageLabel & 1 draw call instead of
-- 16-32 nested rounded Frames per radial glow.
local RADIAL_TEXELS = 64
local RADIAL_STOPS = { { 0, 0xffffff, 1 }, { 1, 0xffffff, 0 } }

-- A radial wash (`paint::radial` from `color` at `opacity` in the middle to clear at
-- `reach` of its radii, 0.7 unless given) painted with one shared gradient texture.
-- Returns the wash container and a function that recolours it.
function Parts.radial(
	parent: Instance,
	center: Vector2,
	radii: Vector2,
	color: Color3,
	opacity: number,
	_steps: number?,
	reach: number?
): (Frame, (color: Color3, opacity: number) -> ())
	local share = reach or 0.7
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(0, 0),
		Parent = parent,
	})
	local image = create("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(2 * radii.X * share, 2 * radii.Y * share),
		ImageColor3 = color,
		ImageTransparency = 1 - math.clamp(opacity, 0, 1),
		Parent = holder,
	})
	HudArt.paint(image, "radial-unit", function()
		return BackdropArt.wash(RADIAL_TEXELS, 0.5, 0.5, RADIAL_STOPS, false)
	end)
	local function paint(newColor: Color3, newOpacity: number)
		image.ImageColor3 = newColor
		image.ImageTransparency = 1 - math.clamp(newOpacity, 0, 1)
	end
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

-- The original's tank pictures are renders (scripts/generate-previews.mjs) that icons.rs
-- `Art::tank` cuts from its sheet, a 560 by 300 window a tank. The exporter
-- (export-levels previews.rs) stacks each team's three windows, Scout, Balanced, Heavy
-- from the top, into an atlas of their own, and a flipped one for pictures that face
-- right; they are uploaded images, so a picture shows the original's own render in the
-- right paint as soon as its atlas loads, with no tank built or copied for it.
local PREVIEW_WINDOW = Vector2.new(560, 300)
local PREVIEW_ROWS = { Scout = 0, Balanced = 1, Heavy = 2 }
local PREVIEW_TEAMS = { "blue", "red" }

-- Each atlas's content once loaded, or false while it loads or if it cannot.
local atlases: { [string]: Content | false } = {}

-- The atlas named `name` if it has loaded; else starts loading it.
local function atlas(name: string): Content?
	local loaded = atlases[name]
	if loaded == nil then
		atlases[name] = false
		task.spawn(function()
			atlases[name] = MeshData.namedImage(name) or false
		end)
		return nil
	end
	return loaded or nil
end

-- A card tank's size in its box: its class's scale (catalog.rs `TANK_CARDS`, with the
-- desktop garage's heavy at 1) and the growth every card tank takes (setup.rs
-- `tank_card`).
local CLASS_SCALES = { Scout = 0.8, Balanced = 0.94, Heavy = 1.1 }
local CARD_GROWTH = 1.05

function Parts.cardTankScale(id: string, compact: boolean?): number
	local class = if id == "Heavy" and not compact then 1 else CLASS_SCALES[id] or 1
	return class * CARD_GROWTH
end

-- A box for a tank's picture.
function Parts.tankPicture(parent: Instance, x: number, y: number, w: number, h: number): Frame
	return create("Frame", {
		Name = "TankPicture",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
end

-- Shows a tank of kind `id` in `team`'s paint in `box` (`Art::tank`): its window fit to
-- the box at `scale` (a garage card's, `cardTankScale`, unless given) and centred,
-- facing left, or right when `mirrored` (the poster's blue tank). Returns whether it
-- shows; callers ask again until it does, while its atlas loads.
function Parts.fillPreview(
	box: Frame,
	id: string,
	team: number,
	mirrored: boolean?,
	scale: number?
): boolean
	local name = `previews_tanks_{PREVIEW_TEAMS[team] or PREVIEW_TEAMS[1]}`
		.. if mirrored then "_mirrored" else ""
	local content = atlas(name)
	if not content then
		return false
	end
	local fit = scale or Parts.cardTankScale(id)
	local aspect = PREVIEW_WINDOW.X / PREVIEW_WINDOW.Y
	local height = box.Size.Y.Offset * fit
	if height * aspect > box.Size.X.Offset * fit then
		height = box.Size.X.Offset * fit / aspect
	end
	local picture = box:FindFirstChildOfClass("ImageLabel")
		or create("ImageLabel", {
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			ImageRectSize = PREVIEW_WINDOW,
			Parent = box,
		})
	picture.ImageContent = content
	picture.ImageRectOffset = Vector2.new(0, (PREVIEW_ROWS[id] or 1) * PREVIEW_WINDOW.Y)
	picture.Size = UDim2.fromOffset(height * aspect, height)
	return true
end

return Parts
