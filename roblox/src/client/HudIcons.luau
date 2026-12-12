-- The HUD's icons (crates/desktop/src/ui/icons.rs, the page's SVG symbols in a 24-unit
-- box), rebuilt from rectangles, rounded bars, discs and rings: a place made by code has
-- no uploaded images. Every weapon points right, the way the kill feed reads. Each icon
-- is one group, so a faded icon fades as a whole rather than darkening where its
-- pieces overlap.

local HudKit = require(script.Parent.HudKit)

local create = HudKit.create

local HudIcons = {}

type Builder = {
	parent: Instance,
	k: number,
	-- The parent's origin in the icon's units: a clipping box's pieces are placed
	-- relative to it.
	x: number,
	y: number,
}

local function piece(b: Builder, props: { [string]: any }): Frame
	props.Parent = b.parent
	props.BackgroundColor3 = HudKit.WHITE
	local frame = create("Frame", props)
	frame:SetAttribute("Ink", true)
	return frame
end

-- A rectangle (x, y, w, h in units), turned `rotation` degrees about its middle and
-- rounded `radius` units.
local function box(
	b: Builder,
	x: number,
	y: number,
	w: number,
	h: number,
	rotation: number?,
	radius: number?
)
	local frame = piece(b, {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset((x + w / 2 - b.x) * b.k, (y + h / 2 - b.y) * b.k),
		Size = UDim2.fromOffset(w * b.k, h * b.k),
		Rotation = rotation or 0,
	})
	if radius and radius > 0 then
		HudKit.corner(radius * b.k).Parent = frame
	end
	return frame
end

-- A bar with round ends from `from` to `to`, `thickness` units thick.
local function bar(b: Builder, from: Vector2, to: Vector2, thickness: number)
	local middle = (from + to) / 2
	local delta = to - from
	local frame = piece(b, {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset((middle.X - b.x) * b.k, (middle.Y - b.y) * b.k),
		Size = UDim2.fromOffset((delta.Magnitude + thickness) * b.k, thickness * b.k),
		Rotation = math.deg(math.atan2(delta.Y, delta.X)),
	})
	HudKit.round().Parent = frame
	return frame
end

-- A rectangle with square ends from `from` to `to`.
local function band(b: Builder, from: Vector2, to: Vector2, thickness: number)
	local middle = (from + to) / 2
	local delta = to - from
	return piece(b, {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset((middle.X - b.x) * b.k, (middle.Y - b.y) * b.k),
		Size = UDim2.fromOffset(delta.Magnitude * b.k, thickness * b.k),
		Rotation = math.deg(math.atan2(delta.Y, delta.X)),
	})
end

local function disc(b: Builder, cx: number, cy: number, r: number)
	local frame = box(b, cx - r, cy - r, 2 * r, 2 * r)
	HudKit.round().Parent = frame
	return frame
end

-- A ring of radius `r` to the middle of its `thickness`.
local function ring(b: Builder, cx: number, cy: number, r: number, thickness: number)
	local inner = r - thickness / 2
	local frame = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset((cx - b.x) * b.k, (cy - b.y) * b.k),
		Size = UDim2.fromOffset(2 * inner * b.k, 2 * inner * b.k),
		Parent = b.parent,
	}, { HudKit.round() })
	local stroke = HudKit.stroke(HudKit.WHITE, thickness * b.k)
	stroke:SetAttribute("Ink", true)
	stroke.Parent = frame
	return frame
end

-- A square turned 45 degrees: everything within `half` of its middle, measured along
-- both axes together (|dx| + |dy|).
local function diamond(b: Builder, cx: number, cy: number, half: number)
	local side = half * math.sqrt(2)
	return box(b, cx - side / 2, cy - side / 2, side, side, 45)
end

-- Pieces inside the box (x, y, w, h), clipped to it.
local function clipped(
	b: Builder,
	x: number,
	y: number,
	w: number,
	h: number,
	draw: (Builder) -> ()
)
	local frame = create("Frame", {
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Position = UDim2.fromOffset((x - b.x) * b.k, (y - b.y) * b.k),
		Size = UDim2.fromOffset(w * b.k, h * b.k),
		Parent = b.parent,
	})
	draw({ parent = frame, k = b.k, x = x, y = y })
end

local function v(x: number, y: number): Vector2
	return Vector2.new(x, y)
end

local DRAW: { [string]: (Builder) -> () } = {}

-- A shell (`M5 9h8.6c3.2 0 6 1.4 7.9 3-1.9 1.6-4.7 3-7.9 3H5z` and its rim): the body,
-- the base rim behind it, and the ogive nose from (13.6, 9 ± 3) to its point at
-- (21.5, 12), each half the inside of the circle tangent to the body there (radius
-- (7.9² + 3²) / 6) clipped to its side of the axis.
local NOSE_LENGTH = 7.9
local NOSE_RADIUS = (NOSE_LENGTH * NOSE_LENGTH + 9) / 6
DRAW.standard = function(b)
	box(b, 2, 8.4, 2, 7.2)
	box(b, 5, 9, 8.7, 6)
	clipped(b, 13.6, 9, NOSE_LENGTH, 3, function(inner)
		disc(inner, 13.6, 9 + NOSE_RADIUS, NOSE_RADIUS)
	end)
	clipped(b, 13.6, 12, NOSE_LENGTH, 3, function(inner)
		disc(inner, 13.6, 15 - NOSE_RADIUS, NOSE_RADIUS)
	end)
end

DRAW.spread = function(b)
	bar(b, v(5.4, 12), v(15.5, 12), 2.8)
	bar(b, v(5.6, 5.2), v(15.4, 8.8), 2.8)
	bar(b, v(5.6, 18.8), v(15.4, 15.2), 2.8)
end

DRAW.rocket = function(b)
	box(b, 1.5, 11, 3.5, 2)
	box(b, 6, 10, 8, 4)
	bar(b, v(15.4, 12), v(19.1, 12), 6.8)
	band(b, v(4.6, 5), v(9.2, 10.4), 2.6)
	band(b, v(4.6, 19), v(9.2, 13.6), 2.6)
end

DRAW.ricochet = function(b)
	bar(b, v(2, 6.4), v(8.4, 15.2), 2.6)
	bar(b, v(8.4, 15.2), v(13.6, 7.8), 2.6)
	bar(b, v(13.6, 7.8), v(17.2, 13), 2.6)
	diamond(b, 18.4, 15, 3.6)
end

DRAW.piercing = function(b)
	box(b, 2, 10.8, 13.6, 2.4)
	clipped(b, 15.2, 6.6, 7.6, 10.8, function(inner)
		diamond(inner, 15.2, 12, 7.3)
	end)
	box(b, 8.2, 3, 2.6, 6.3)
	box(b, 8.2, 14.7, 2.6, 6.3)
end

DRAW.mine = function(b)
	disc(b, 12, 12.5, 6.3)
	for step = 0, 7 do
		local angle = step * math.pi / 4
		local cx = 12 + math.sin(angle) * 8.4
		local cy = 12.5 - math.cos(angle) * 8.4
		box(b, cx - 1.1, cy - 1.6, 2.2, 3.2, math.deg(angle))
	end
end

DRAW.drum = function(b)
	box(b, 5, 3, 14, 5, 0, 1)
	box(b, 5, 9.6, 14, 4.8)
	box(b, 5, 16, 14, 5, 0, 1)
end

DRAW.blast = function(b)
	box(b, 5.4, 5.4, 13.2, 13.2, 0)
	box(b, 5.4, 5.4, 13.2, 13.2, 45)
	box(b, 7, 7, 10, 10, 22.5)
end

DRAW.skull = function(b)
	box(b, 3.5, 2, 17, 14.5, 0, 7.5)
	box(b, 6.5, 12, 11, 8.5, 0, 1.5)
	-- The eyes are holes in the original: here dark wells.
	for _, x in { 8.6, 15.4 } do
		local eye = disc(b, x, 11.2, 2)
		eye:SetAttribute("Ink", nil)
		eye.BackgroundColor3 = HudKit.hex(0x0b1424)
	end
end

DRAW.hull = function(b)
	box(b, 8.2, 2.5, 7.6, 19, 0, 1)
	box(b, 1.5, 9.2, 21, 5.6, 0, 1)
end

DRAW.shield = function(b)
	box(b, 3, 2.6, 18, 9.4, 0, 1.5)
	clipped(b, 3, 9, 18, 14, function(inner)
		diamond(inner, 12, 9, 13.8)
	end)
end

DRAW.rapid = function(b)
	for _, x in { 0, 8.5 } do
		band(b, v(3.2 + x, 5.6), v(8.6 + x, 12.6), 3.4)
		band(b, v(8.6 + x, 11.4), v(3.2 + x, 18.4), 3.4)
	end
end

DRAW.boost = function(b)
	band(b, v(14.2, 2), v(6.6, 12.6), 3.4)
	box(b, 5, 10.9, 11, 3)
	box(b, 9.4, 9.8, 10, 3)
	band(b, v(17.6, 11.2), v(9.4, 21.6), 3.4)
end

DRAW.target = function(b)
	ring(b, 12, 12, 7.5, 2.2)
	box(b, 10.9, 1, 2.2, 6)
	box(b, 10.9, 17, 2.2, 6)
	box(b, 1, 10.9, 6, 2.2)
	box(b, 17, 10.9, 6, 2.2)
end

DRAW.repair = function(b)
	bar(b, v(4.4, 19.6), v(12.2, 11.8), 3.6)
	ring(b, 15.6, 8.2, 3.9, 3.2)
end

DRAW.gear = function(b)
	ring(b, 12, 12, 6.6, 2)
	for step = 0, 7 do
		local angle = step * math.pi / 4
		local cx = 12 + math.sin(angle) * 9
		local cy = 12 - math.cos(angle) * 9
		box(b, cx - 1.6, cy - 1.5, 3.2, 3, math.deg(angle), 0.4)
	end
	ring(b, 12, 12, 3.2, 1.8)
end

-- First person's toggle: an almond outline from (2, 12) to (22, 12), 6.2 units tall
-- each way, as two ring arcs, and the pupil.
DRAW.eye = function(b)
	local chord, rise = 10, 6.2
	local radius = (chord * chord + rise * rise) / (2 * rise)
	clipped(b, 0, 0, 24, 12, function(inner)
		ring(inner, 12, 12 - rise + radius, radius, 2)
	end)
	clipped(b, 0, 12, 24, 12, function(inner)
		ring(inner, 12, 12 + rise - radius, radius, 2)
	end)
	disc(b, 12, 12, 3)
end

DRAW.pause = function(b)
	box(b, 6.5, 4, 4, 16)
	box(b, 13.5, 4, 4, 16)
end

-- Recolour an icon: its ink to `color`, the whole of it at `alpha`.
function HudIcons.tint(icon: Instance, color: Color3, alpha: number?)
	for _, child in icon:GetDescendants() do
		if child:GetAttribute("Ink") then
			if child:IsA("UIStroke") then
				child.Color = color
			elseif child:IsA("GuiObject") then
				child.BackgroundColor3 = color
			end
		end
	end
	if icon:IsA("CanvasGroup") then
		icon.GroupTransparency = 1 - (alpha or 1)
	end
end

-- The icon `name` (an unknown name draws the skull) at `size` pixels, centred at
-- `center` in `parent`, in `color` at `alpha`.
function HudIcons.make(
	parent: Instance,
	name: string,
	center: Vector2,
	size: number,
	color: Color3,
	alpha: number?
): CanvasGroup
	local icon = create("CanvasGroup", {
		Name = "Icon",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(size, size),
		Parent = parent,
	})
	icon:SetAttribute("Glyph", name)
	local draw = DRAW[name] or DRAW.skull
	draw({ parent = icon, k = size / 24, x = 0, y = 0 })
	HudIcons.tint(icon, color, alpha)
	return icon
end

-- Swap an icon for another glyph in place, keeping its place, size and tint.
function HudIcons.swap(icon: CanvasGroup, name: string, color: Color3, alpha: number?)
	if icon:GetAttribute("Glyph") == name then
		HudIcons.tint(icon, color, alpha)
		return
	end
	for _, child in icon:GetChildren() do
		child:Destroy()
	end
	icon:SetAttribute("Glyph", name)
	local draw = DRAW[name] or DRAW.skull
	draw({ parent = icon, k = icon.Size.X.Offset / 24, x = 0, y = 0 })
	HudIcons.tint(icon, color, alpha)
end

-- The weapon icon for a kill (crates/web/src/feedback.rs `cause_icon`).
function HudIcons.cause(weapon: string?): string
	local causes = {
		Standard = "standard",
		Spread = "spread",
		Rocket = "rocket",
		Tow = "rocket",
		Ricochet = "ricochet",
		Piercing = "piercing",
		Mine = "mine",
		Drum = "drum",
		Explosion = "blast",
		Interception = "blast",
	}
	return weapon and causes[weapon] or "skull"
end

-- An unlimited round's count (`count_mark`): a thin ∞ as two rings side by side, the
-- display face having none, `size` the type size it stands for. Its frame is centred
-- on `center`.
function HudIcons.infinity(parent: Instance, center: Vector2, size: number, color: Color3): Frame
	local width = 0.62 * size
	local height = 0.37 * size
	local stroke = math.max(1, 0.06 * size)
	local holder = create("Frame", {
		Name = "Infinity",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y + 1),
		Size = UDim2.fromOffset(width, height),
		Parent = parent,
	})
	local loop = width / 2
	for index = 0, 1 do
		local frame = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundTransparency = 1,
			Position = UDim2.new(0, loop / 2 + index * (width - loop), 0.5, 0),
			Size = UDim2.fromOffset(loop - stroke, height - stroke),
			Parent = holder,
		}, { HudKit.round() })
		local line = HudKit.stroke(color, stroke)
		line:SetAttribute("Ink", true)
		line.Parent = frame
	end
	return holder
end

return HudIcons
