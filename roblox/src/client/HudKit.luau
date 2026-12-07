-- The HUD's look and its building blocks, ported from the egui shell's theme and painter
-- (crates/desktop/src/ui/theme.rs, paint.rs): dark steel-glass plates with a steel
-- hairline, gold for what is selected, blue and red for the teams, a condensed display face
-- for numbers and headings and a bold UI face for the rest. Sizes are the original's CSS
-- pixels (egui points); a ScreenGui's offsets are the same units.

local HudKit = {}

-- theme.rs and paint.rs, as sRGB hex.
local function hex(value: number): Color3
	return Color3.fromRGB(
		bit32.band(bit32.rshift(value, 16), 0xff),
		bit32.band(bit32.rshift(value, 8), 0xff),
		bit32.band(value, 0xff)
	)
end
HudKit.hex = hex

HudKit.INK_0 = hex(0x050a14)
HudKit.INK_1 = hex(0x0a1527)
HudKit.INK_2 = hex(0x102340)
HudKit.GOLD = hex(0xffcf38)
HudKit.GOLD_HOT = hex(0xffe58a)
HudKit.GOLD_DEEP = hex(0xff9d1c)
HudKit.BLUE = hex(0x3ea6ff)
HudKit.BLUE_DEEP = hex(0x1663c7)
HudKit.RED = hex(0xff4d5e)
HudKit.TEXT = hex(0xf4f9ff)
HudKit.TEXT_DIM = hex(0xa9c0d8)
HudKit.TEXT_LABEL = hex(0x8ed4ff)
HudKit.WHITE = Color3.new(1, 1, 1)
HudKit.BLACK = Color3.new(0, 0, 0)
-- The plates' steel glass (`--plate-fill`) and hairline (`--plate-edge`, 30% opaque).
HudKit.PLATE_TOP = hex(0x142a4e)
HudKit.PLATE_BOTTOM = hex(0x060f24)
HudKit.PLATE_EDGE = hex(0xa6d3ff)
HudKit.PLATE_EDGE_TRANSPARENCY = 1 - 0x4d / 255

-- The original's display type is Impact (Anton on the page): Oswald, a condensed
-- grotesque by Anton's designer, is Roblox's nearest. Its UI type is the system face
-- (Roboto on the page), which Roblox has.
HudKit.DISPLAY = Font.new(Font.fromEnum(Enum.Font.Oswald).Family, Enum.FontWeight.Bold)
HudKit.BOLD = Font.new(Font.fromEnum(Enum.Font.Roboto).Family, Enum.FontWeight.Bold)
HudKit.REGULAR = Font.new(Font.fromEnum(Enum.Font.Roboto).Family, Enum.FontWeight.Regular)

function HudKit.mix(a: Color3, b: Color3, t: number): Color3
	return a:Lerp(b, math.clamp(t, 0, 1))
end

-- The team's colour on the HUD (theme.rs `team_color`), not the paint on its tanks.
function HudKit.teamColor(team: number?): Color3
	return if team == 2 then HudKit.RED else HudKit.BLUE
end

-- The kill feed's and score bar's light and deep plate colours per team.
HudKit.TEAM_PLATES = {
	{ light = hex(0x2f8ff2), deep = hex(0x1252b0) },
	{ light = hex(0xff5367), deep = hex(0xb01b33) },
}

-- Instances --------------------------------------------------------------------------

-- Siblings draw in the order they were made unless a ZIndex is given: the original
-- paints in order, and Roblox leaves equal ZIndex siblings in no promised order.
local explicitZ: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local function nextZ(parent: Instance): number
	local top = 0
	for _, child in parent:GetChildren() do
		if child:IsA("GuiObject") and child.ZIndex > top then
			top = child.ZIndex
		end
	end
	return top + 1
end

local function adopt(child: Instance, parent: Instance)
	if child:IsA("GuiObject") and not explicitZ[child] then
		child.ZIndex = nextZ(parent)
	end
	child.Parent = parent
end
HudKit.adopt = adopt

function HudKit.create(className: string, props: { [string]: any }?, children: { Instance }?): any
	local instance = Instance.new(className)
	local parent = nil
	for key, value in props or {} do
		if key == "Parent" then
			parent = value
		else
			(instance :: any)[key] = value
		end
	end
	if props and props.ZIndex ~= nil then
		explicitZ[instance] = true
	end
	if instance:IsA("GuiObject") and (props == nil or props.BorderSizePixel == nil) then
		(instance :: any).BorderSizePixel = 0
	end
	for _, child in children or {} do
		adopt(child, instance)
	end
	if parent then
		adopt(instance, parent)
	end
	return instance
end
local create = HudKit.create

function HudKit.corner(radius: number): UICorner
	return create("UICorner", { CornerRadius = UDim.new(0, radius) })
end

-- A UICorner per corner is not a thing in Roblox: a frame rounded only along its top is
-- this rounded frame under a square one that covers its lower corners.
function HudKit.round(): UICorner
	return create("UICorner", { CornerRadius = UDim.new(0.5, 0) })
end

function HudKit.stroke(color: Color3, thickness: number, transparency: number?): UIStroke
	return create("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = color,
		Thickness = thickness,
		Transparency = transparency or 0,
	})
end

-- A colour sequence through `stops` ({share, Color3}), as the painter's gradients.
function HudKit.colors(stops: { { any } }): ColorSequence
	local points = {}
	for _, stop in stops do
		table.insert(points, ColorSequenceKeypoint.new(stop[1], stop[2]))
	end
	if points[1].Time > 0 then
		table.insert(points, 1, ColorSequenceKeypoint.new(0, stops[1][2]))
	end
	if points[#points].Time < 1 then
		table.insert(points, ColorSequenceKeypoint.new(1, stops[#stops][2]))
	end
	return ColorSequence.new(points)
end

-- A transparency sequence through `stops` ({share, opacity}): written as the original's
-- alphas, turned into Roblox's transparencies here.
function HudKit.alphas(stops: { { number } }): NumberSequence
	local points = {}
	for _, stop in stops do
		table.insert(points, NumberSequenceKeypoint.new(stop[1], 1 - stop[2]))
	end
	if points[1].Time > 0 then
		table.insert(points, 1, NumberSequenceKeypoint.new(0, 1 - stops[1][2]))
	end
	if points[#points].Time < 1 then
		table.insert(points, NumberSequenceKeypoint.new(1, 1 - stops[#stops][2]))
	end
	return NumberSequence.new(points)
end

-- A top-to-bottom gradient (`paint::vgradient`): colours and, optionally, alphas.
function HudKit.vgradient(colors: { { any } }, alphas: { { number } }?): UIGradient
	return create("UIGradient", {
		Rotation = 90,
		Color = HudKit.colors(colors),
		Transparency = if alphas then HudKit.alphas(alphas) else NumberSequence.new(0),
	})
end

-- A left-to-right gradient (`paint::hgradient`).
function HudKit.hgradient(colors: { { any } }, alphas: { { number } }?): UIGradient
	return create("UIGradient", {
		Rotation = 0,
		Color = HudKit.colors(colors),
		Transparency = if alphas then HudKit.alphas(alphas) else NumberSequence.new(0),
	})
end

-- A plain rectangle in pixels.
function HudKit.rect(
	parent: Instance,
	x: number,
	y: number,
	w: number,
	h: number,
	color: Color3,
	alpha: number?,
	radius: number?
): Frame
	local frame = create("Frame", {
		BackgroundColor3 = color,
		BackgroundTransparency = 1 - (alpha or 1),
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	if radius and radius > 0 then
		HudKit.corner(radius).Parent = frame
	end
	return frame
end

function HudKit.label(props: { [string]: any }): TextLabel
	local defaults: { [string]: any } = {
		BackgroundTransparency = 1,
		FontFace = HudKit.BOLD,
		TextColor3 = HudKit.TEXT,
		TextSize = 14,
		Text = "",
	}
	for key, value in props do
		defaults[key] = value
	end
	return create("TextLabel", defaults)
end

-- The properties a shadow's type copies from what it shadows.
local TYPE_PROPERTIES = {
	"FontFace",
	"TextSize",
	"Text",
	"TextColor3",
	"TextTransparency",
	"TextXAlignment",
	"TextYAlignment",
	"TextTruncate",
	"TextWrapped",
	"RichText",
}

-- Type with the painter's soft drop shadow (`paint::shadowed`): `props` place a black
-- copy `drop` pixels lower at `alpha`, and the type itself rides on it, `drop` higher, so
-- the pair lays out as one (in a list, or sized to its text). Returns the type; its
-- text, size, face and visibility carry to the shadow, which is its parent.
function HudKit.shadowed(props: { [string]: any }, drop: number?, alpha: number?): TextLabel
	local offset = drop or 1.5
	local shadowProps = table.clone(props)
	local position: UDim2 = props.Position or UDim2.new()
	shadowProps.Position = position + UDim2.fromOffset(0, offset)
	shadowProps.TextColor3 = HudKit.BLACK
	shadowProps.TextTransparency = 1 - (alpha or 0.55)
	local shadow = HudKit.label(shadowProps)
	local mainProps: { [string]: any } = {}
	for _, key in TYPE_PROPERTIES do
		mainProps[key] = props[key]
	end
	mainProps.Size = UDim2.fromScale(1, 1)
	mainProps.Position = UDim2.fromOffset(0, -offset)
	mainProps.Parent = shadow
	local main = HudKit.label(mainProps)
	main:GetPropertyChangedSignal("Text"):Connect(function()
		shadow.Text = main.Text
	end)
	main:GetPropertyChangedSignal("Visible"):Connect(function()
		shadow.Visible = main.Visible
	end)
	main:GetPropertyChangedSignal("TextSize"):Connect(function()
		shadow.TextSize = main.TextSize
	end)
	main:GetPropertyChangedSignal("FontFace"):Connect(function()
		shadow.FontFace = main.FontFace
	end)
	return main
end

-- Shapes -----------------------------------------------------------------------------

-- Fills the part of `clip` (a frame that clips its children) to the right of the line
-- from `from` to `to` (in its pixels, y down): a large square turned to lie along the
-- line. Polygons are built from these and rectangles.
function HudKit.halfPlane(clip: GuiObject, from: Vector2, to: Vector2, color: Color3): Frame
	local direction = (to - from).Unit
	local normal = Vector2.new(-direction.Y, direction.X)
	-- Far larger than any clip it fills: the clips are never longer than their edge.
	local reach = 4 * math.max((to - from).Magnitude, 64)
	local middle = (from + to) / 2 + normal * reach / 2
	return create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = color,
		Position = UDim2.fromOffset(middle.X, middle.Y),
		Rotation = math.deg(math.atan2(direction.Y, direction.X)),
		Size = UDim2.fromOffset(reach, reach),
		Parent = clip,
	})
end

-- A clipping box at (x, y), w × h.
function HudKit.clip(parent: Instance, x: number, y: number, w: number, h: number): Frame
	return create("Frame", {
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
end

-- A shape group: white pieces under one gradient, so a polygon built of rectangles and
-- half-planes fills as one (`paint::gradient_polygon`). The gradient tints the composed
-- group, which the white pieces take exactly.
function HudKit.shapeGroup(parent: Instance, size: Vector2, gradient: UIGradient?): CanvasGroup
	local group = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	if gradient then
		gradient.Parent = group
	end
	return group
end

-- The polygon `left` / `right` slanted: a w × h box whose left edge runs from its
-- top-left corner to `slantLeft` in at the foot (a negative slant runs the other way:
-- in at the top, out at the foot), and likewise the right edge; white pieces in `group`.
function HudKit.trapezoid(
	group: Instance,
	w: number,
	h: number,
	slantLeft: number,
	slantRight: number
)
	local white = HudKit.WHITE
	local left = math.abs(slantLeft)
	local right = math.abs(slantRight)
	HudKit.rect(group, left, 0, w - left - right, h, white)
	if left > 0 then
		local box = HudKit.clip(group, 0, 0, left, h)
		if slantLeft > 0 then
			-- Top-left corner to (left, h): the inside lies right of the edge going up.
			HudKit.halfPlane(box, Vector2.new(left, h), Vector2.new(0, 0), white)
		else
			HudKit.halfPlane(box, Vector2.new(0, h), Vector2.new(left, 0), white)
		end
	end
	if right > 0 then
		local box = HudKit.clip(group, w - right, 0, right, h)
		if slantRight > 0 then
			HudKit.halfPlane(box, Vector2.new(right, 0), Vector2.new(0, h), white)
		else
			HudKit.halfPlane(box, Vector2.new(0, 0), Vector2.new(right, h), white)
		end
	end
end

-- A 1 px line from `a` to `b`.
function HudKit.line(
	parent: Instance,
	a: Vector2,
	b: Vector2,
	color: Color3,
	alpha: number?,
	thickness: number?
): Frame
	local middle = (a + b) / 2
	local delta = b - a
	return create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = color,
		BackgroundTransparency = 1 - (alpha or 1),
		Position = UDim2.fromOffset(middle.X, middle.Y),
		Rotation = math.deg(math.atan2(delta.Y, delta.X)),
		Size = UDim2.fromOffset(delta.Magnitude, thickness or 1),
		Parent = parent,
	})
end

-- The armour plate (`paint::plate`): `size` with its top-left and bottom-right corners
-- cut by `cut`, steel glass from top to bottom, a wash of `tint` from the lower-left
-- corner, a sheen along the top, a shade along the foot and the steel hairline round it.
-- Returns the plate's frame and its tint wash, which the caller may recolour.
function HudKit.plate(
	parent: Instance,
	position: UDim2,
	size: Vector2,
	cut: number,
	tint: Color3?
): (Frame, Frame)
	local w, h = size.X, size.Y
	local plate = create("Frame", {
		BackgroundTransparency = 1,
		Position = position,
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	local group = HudKit.shapeGroup(
		plate,
		size,
		HudKit.vgradient(
			{ { 0, HudKit.PLATE_TOP }, { 1, HudKit.PLATE_BOTTOM } },
			{ { 0, 0.97 }, { 1, 0.99 } }
		)
	)
	local white = HudKit.WHITE
	HudKit.rect(group, cut, 0, w - 2 * cut, h, white)
	HudKit.rect(group, 0, cut, cut, h - cut, white)
	HudKit.rect(group, w - cut, 0, cut, h - cut, white)
	HudKit.halfPlane(
		HudKit.clip(group, 0, 0, cut, cut),
		Vector2.new(0, cut),
		Vector2.new(cut, 0),
		white
	)
	HudKit.halfPlane(
		HudKit.clip(group, w - cut, h - cut, cut, cut),
		Vector2.new(cut, 0),
		Vector2.new(0, cut),
		white
	)
	-- The tint's radial wash from the lower-left corner (0.7 of the width, 1.3 of the
	-- height), as a diagonal fade: Roblox gradients are linear.
	local wash = create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		BackgroundColor3 = tint or white,
		BackgroundTransparency = if tint then 0 else 1,
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.new(0.7, 0, 1, -cut),
		Parent = plate,
	}, {
		create("UIGradient", {
			Rotation = -35,
			Transparency = HudKit.alphas({ { 0, 0.22 }, { 0.55, 0.06 }, { 1, 0 } }),
		}),
	})
	HudKit.line(plate, Vector2.new(cut, 1.5), Vector2.new(w - 1, 1.5), white, 0.08, 1.5)
	HudKit.line(
		plate,
		Vector2.new(1, h - 1.5),
		Vector2.new(w - cut, h - 1.5),
		HudKit.BLACK,
		0.35,
		1.5
	)
	-- The hairline: four sides and the two cuts.
	local edge, alpha = HudKit.PLATE_EDGE, 0x4d / 255
	HudKit.rect(plate, cut, 0, w - cut, 1, edge, alpha)
	HudKit.rect(plate, w - 1, 0, 1, h - cut, edge, alpha)
	HudKit.rect(plate, 0, h - 1, w - cut, 1, edge, alpha)
	HudKit.rect(plate, 0, cut, 1, h - cut, edge, alpha)
	HudKit.line(plate, Vector2.new(0.5, cut), Vector2.new(cut, 0.5), edge, alpha)
	HudKit.line(plate, Vector2.new(w - cut, h - 0.5), Vector2.new(w - 0.5, h - cut), edge, alpha)
	return plate, wash
end

-- A ring that drains clockwise from the top (`paint::arc` from 0): two half rings in
-- clipping halves, each cut by a hard-edged gradient turned to the share. Returns the
-- ring's frame and a function that sets the share shown.
function HudKit.arc(
	parent: Instance,
	center: Vector2,
	radius: number,
	thickness: number,
	color: Color3
): (Frame, (number) -> ())
	local size = 2 * radius + thickness
	local holder = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(size, size),
		Parent = parent,
	})
	local step = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.499, 0),
		NumberSequenceKeypoint.new(0.501, 1),
		NumberSequenceKeypoint.new(1, 1),
	})
	local halves = {}
	for index = 1, 2 do
		local half = create("Frame", {
			BackgroundTransparency = 1,
			ClipsDescendants = true,
			Position = UDim2.fromScale(if index == 1 then 0.5 else 0, 0),
			Size = UDim2.fromScale(0.5, 1),
			Parent = holder,
		})
		local ring = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundTransparency = 1,
			-- The stroke sits outside the frame: the frame keeps inside its middle.
			Position = UDim2.fromScale(if index == 1 then 0 else 1, 0.5),
			Size = UDim2.fromOffset(2 * radius - thickness, 2 * radius - thickness),
			Parent = half,
		}, { HudKit.round() })
		local stroke = HudKit.stroke(color, thickness)
		stroke.Parent = ring
		local gradient = create("UIGradient", { Transparency = step, Parent = stroke })
		halves[index] = { half = half, gradient = gradient }
	end
	local function set(share: number)
		local turn = math.clamp(share, 0, 1) * 360
		-- The visible side of the cut is the half-turn behind the gradient's direction:
		-- turned to `turn` degrees it shows the clock from `turn - 180` to `turn`.
		halves[1].half.Visible = turn > 0.5
		halves[1].gradient.Rotation = math.min(turn, 180)
		halves[2].half.Visible = turn > 180
		halves[2].gradient.Rotation = turn
	end
	set(1)
	return holder, set
end

-- A screen-edge glow (`paint::frame_vignette`): four bands fading in from the edges.
-- Returns the holder, whose transparency the caller drives with `setEdgeGlow`.
function HudKit.edgeGlow(parent: Instance, inner: Color3, outer: Color3, reach: number): Frame
	local holder = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		GroupTransparency = 1,
		Visible = false,
		Parent = parent,
	})
	local sides = {
		{ UDim2.fromScale(0, 0), UDim2.fromScale(1, reach), 90 },
		{ UDim2.fromScale(0, 1 - reach), UDim2.fromScale(1, reach), -90 },
		{ UDim2.fromScale(0, 0), UDim2.fromScale(reach, 1), 0 },
		{ UDim2.fromScale(1 - reach, 0), UDim2.fromScale(reach, 1), 180 },
	}
	for _, side in sides do
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = side[1],
			Size = side[2],
			Parent = holder,
		}, {
			create("UIGradient", {
				Rotation = side[3],
				Color = HudKit.colors({ { 0, outer }, { 0.5, inner }, { 1, inner } }),
				Transparency = HudKit.alphas({ { 0, 0.5 }, { 0.45, 0.13 }, { 1, 0 } }),
			}),
		})
	end
	return holder
end

function HudKit.setEdgeGlow(glow: Frame, opacity: number)
	local group = glow :: any
	group.Visible = opacity > 0.01
	group.GroupTransparency = 1 - math.clamp(opacity, 0, 1)
end

-- A key cap (`paint::kbd`): blue glass with a hairline and white bold type, its height
-- the type's line and padding unless given (`paint::kbd_in`'s box).
function HudKit.keyCap(
	parent: Instance,
	center: Vector2,
	text: string,
	size: number,
	width: number,
	boxHeight: number?
): Frame
	local height = boxHeight or size * 1.3 + 10
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = hex(0x050c18),
		Position = UDim2.fromOffset(center.X, center.Y + 1),
		Size = UDim2.fromOffset(width, height),
		Parent = parent,
	}, { HudKit.corner(4) })
	local face = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(width, height),
		Parent = parent,
	}, {
		HudKit.corner(4),
		HudKit.vgradient({ { 0, hex(0x3d659e) }, { 1, hex(0x1f3b66) } }),
		HudKit.stroke(hex(0x8bb9dc), 1, 0.6),
	})
	HudKit.label({
		Size = UDim2.fromScale(1, 1),
		TextSize = size,
		TextColor3 = HudKit.WHITE,
		Text = text,
		Parent = face,
	})
	return face
end

-- The hull's colour along its ramp (crates/web/src/hud.rs `hull_ramp`): green while
-- sound, through amber and orange to red as it drains.
local HULL_RAMP = {
	{ 0.25, hex(0xff4d5e) },
	{ 0.4, hex(0xff8636) },
	{ 0.55, hex(0xf5c83c) },
	{ 0.7, hex(0x5fe39a) },
}
function HudKit.hullRamp(ratio: number): Color3
	local share = math.clamp(ratio, 0, 1)
	local upper = #HULL_RAMP
	for index, stop in HULL_RAMP do
		if share <= stop[1] then
			upper = index
			break
		end
	end
	local high = HULL_RAMP[upper]
	local low = HULL_RAMP[math.max(1, upper - 1)]
	if high[1] == low[1] then
		return high[2]
	end
	return low[2]:Lerp(high[2], math.clamp((share - low[1]) / (high[1] - low[1]), 0, 1))
end

-- The overhead bar's tones (crates/render/src/presentation/hud.rs `health_bar_state`).
HudKit.HEALTHY = hex(0x5fe39a)
HudKit.WARNING = hex(0xff9a3c)
HudKit.CRITICAL = hex(0xff4d5e)
function HudKit.hullTone(ratio: number): string
	if ratio <= 0.3 then
		return "critical"
	elseif ratio <= 0.6 then
		return "damaged"
	end
	return "healthy"
end

-- CSS `cubic-bezier(x1, y1, x2, y2)` at time `t` (hud.rs `cubic_bezier`).
function HudKit.cubicBezier(curve: { number }, t: number): number
	local x1, y1, x2, y2 = curve[1], curve[2], curve[3], curve[4]
	local function along(s: number, a: number, b: number): number
		local u = 1 - s
		return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
	end
	local low, high = 0, 1
	for _ = 1, 24 do
		local middle = (low + high) / 2
		if along(middle, x1, x2) < t then
			low = middle
		else
			high = middle
		end
	end
	return along((low + high) / 2, y1, y2)
end

return HudKit
