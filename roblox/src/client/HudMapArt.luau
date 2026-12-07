--!strict
-- Battle Setup's map landscapes (crates/desktop/src/ui/icons.rs `art-village`,
-- `art-harbor`, `art-quarry`, `art-neighborhood`: the page's SVG art, the right three
-- quarters of a 240 × 80 scene), rebuilt from rectangles, half-planes and discs, since a
-- place made by code has no uploaded images. Each fill keeps its SVG colour and order;
-- curves are flattened to polylines through their quarter points, and the pines' tiers
-- to whole triangles (the tier above covers the overlap, in the same colour).

local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

local HudMapArt = {}

-- The art's view box (icons.rs `MAP_ART_VIEW`): from x = 60, 180 by 80 units.
HudMapArt.VIEW = Vector2.new(180, 80)
local VIEW_LEFT = 60

type Canvas = { parent: Instance, k: number }

local function px(canvas: Canvas, x: number, y: number): Vector2
	return Vector2.new((x - VIEW_LEFT) * canvas.k, y * canvas.k)
end

local function box(canvas: Canvas, color: number, x: number, y: number, w: number, h: number)
	local at = px(canvas, x, y)
	HudKit.rect(canvas.parent, at.X, at.Y, w * canvas.k, h * canvas.k, hex(color))
end

-- The ground under the polyline `points` (left to right) down to `bottom`: a rectangle
-- under each segment's lower end and, over it, the segment's slope as a half-plane in its
-- own clipping box.
local function hill(canvas: Canvas, color: number, points: { Vector2 }, bottom: number)
	local fill = hex(color)
	for index = 1, #points - 1 do
		local a, b = points[index], points[index + 1]
		local low = math.max(a.Y, b.Y)
		local from = px(canvas, a.X, low)
		local width = (b.X - a.X) * canvas.k
		if bottom > low then
			-- Half a pixel wider, so neighbouring columns leave no hairline between them.
			HudKit.rect(canvas.parent, from.X, from.Y, width + 0.5, (bottom - low) * canvas.k, fill)
		end
		if a.Y ~= b.Y then
			local high = math.min(a.Y, b.Y)
			local corner = px(canvas, a.X, high)
			local height = (low - high) * canvas.k
			local clip = HudKit.clip(canvas.parent, corner.X, corner.Y, width, height)
			-- Left to right, the half-plane right of the edge is the one under it.
			HudKit.halfPlane(
				clip,
				Vector2.new(0, (a.Y - high) * canvas.k),
				Vector2.new(width, (b.Y - high) * canvas.k),
				fill
			)
		end
	end
end

-- The shape from the flat line `top` down to the polyline `points` (left to right).
local function hanging(canvas: Canvas, color: number, top: number, points: { Vector2 })
	local fill = hex(color)
	for index = 1, #points - 1 do
		local a, b = points[index], points[index + 1]
		local high = math.min(a.Y, b.Y)
		local width = (b.X - a.X) * canvas.k
		if high > top then
			local from = px(canvas, a.X, top)
			HudKit.rect(canvas.parent, from.X, from.Y, width + 0.5, (high - top) * canvas.k, fill)
		end
		if a.Y ~= b.Y then
			local low = math.max(a.Y, b.Y)
			local corner = px(canvas, a.X, high)
			local clip =
				HudKit.clip(canvas.parent, corner.X, corner.Y, width, (low - high) * canvas.k)
			-- Right to left, the half-plane right of the edge is the one over it.
			HudKit.halfPlane(
				clip,
				Vector2.new(width, (b.Y - high) * canvas.k),
				Vector2.new(0, (a.Y - high) * canvas.k),
				fill
			)
		end
	end
end

local function triangle(canvas: Canvas, color: number, apex: Vector2, half: number, base: number)
	hill(
		canvas,
		color,
		{ Vector2.new(apex.X - half, base), apex, Vector2.new(apex.X + half, base) },
		base
	)
end

-- A pine of three tiers from its tip at (x, top), `scale` times the 30-unit pine.
local PINE_TIERS = { { 0, 13.5, 7.14 }, { 8.6, 24, 11.22 }, { 17, 30, 13.26 } }
local function pine(canvas: Canvas, color: number, x: number, top: number, scale: number)
	for _, tier in PINE_TIERS do
		triangle(
			canvas,
			color,
			Vector2.new(x, top + tier[1] * scale),
			tier[3] * scale,
			top + tier[2] * scale
		)
	end
end

local function disc(canvas: Canvas, color: number, x: number, y: number, radius: number)
	local center = px(canvas, x, y)
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = hex(color),
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(2 * radius * canvas.k, 2 * radius * canvas.k),
		Parent = canvas.parent,
	}, { HudKit.round() })
end

local function v(x: number, y: number): Vector2
	return Vector2.new(x, y)
end

local DRAW: { [string]: (Canvas) -> () } = {}

DRAW.Village = function(c)
	-- `M60 80c20-22 50-30 90-28s70 12 90 4v24z` and `M100 80c25-14 60-18 90-12s40 4 50 0v12z`.
	hill(c, 0x3c8a52, {
		v(60, 80),
		v(76.9, 66.1),
		v(97.5, 57),
		v(121.9, 52.4),
		v(150, 52),
		v(178.1, 54.6),
		v(202.5, 57.8),
		v(223.1, 59),
		v(240, 56),
	}, 80)
	hill(c, 0x2a6a40, {
		v(100, 80),
		v(120.4, 71.4),
		v(143.1, 66.5),
		v(166.8, 65.4),
		v(190, 68),
		v(222.5, 71.8),
		v(240, 68),
	}, 80)
	pine(c, 0x1f5534, 118, 32, 1)
	pine(c, 0x1a4a2d, 132, 24, 1.2)
	pine(c, 0x1a4a2d, 226, 24, 1.1333)
	pine(c, 0x1f5534, 214, 36, 0.8667)
	box(c, 0xefe6cf, 160, 52, 34, 18)
	triangle(c, 0xb8463a, v(177, 38), 22, 53)
	box(c, 0x5a3b28, 173, 60, 7, 10)
	box(c, 0x7fb3d9, 163, 56, 6, 5)
	box(c, 0x7fb3d9, 185, 56, 6, 5)
end

DRAW.Harbor = function(c)
	-- The gantry crane, its cab, the stacked containers and the water with its glints.
	box(c, 0xe0aa35, 150, 18, 4, 50)
	box(c, 0xe0aa35, 176, 18, 4, 50)
	box(c, 0xe0aa35, 144, 16, 66, 5)
	box(c, 0xe0aa35, 196, 21, 3, 14)
	box(c, 0x2b2f3a, 190, 35, 14, 8)
	box(c, 0xc2502f, 118, 52, 30, 14)
	box(c, 0x2f7f70, 150, 52, 30, 14)
	box(c, 0x3b5fa8, 134, 38, 30, 14)
	box(c, 0xd48a2a, 182, 52, 30, 14)
	box(c, 0x1f5f99, 60, 68, 180, 12)
	box(c, 0x5aa6dd, 90, 70, 22, 2)
	box(c, 0x5aa6dd, 150, 74, 30, 2)
	box(c, 0x5aa6dd, 200, 69, 20, 2)
end

DRAW.Quarry = function(c)
	-- The pit's terraced walls, nearest last, their lit lips and two fallen rocks.
	hill(c, 0xc98f4e, {
		v(110, 44),
		v(124, 38),
		v(154, 38),
		v(162, 48),
		v(182, 48),
		v(192, 34),
		v(220, 34),
		v(240, 46),
	}, 80)
	hill(
		c,
		0xa8703a,
		{ v(110, 58), v(140, 58), v(146, 52), v(186, 52), v(194, 60), v(240, 60) },
		80
	)
	hill(c, 0x8a5a2e, { v(150, 80), v(156, 70), v(180, 70), v(186, 74), v(240, 74) }, 80)
	hanging(c, 0xe3b072, 38, { v(124, 38), v(128, 42), v(148, 42), v(154, 38) })
	hanging(c, 0xe3b072, 34, { v(192, 34), v(194, 38), v(212, 38), v(220, 34) })
	hill(c, 0x7a4e28, { v(125, 74), v(128, 70), v(136, 70), v(139, 74) }, 74)
	hill(c, 0x7a4e28, { v(204, 71), v(206, 66), v(216, 66), v(218, 71) }, 71)
end

DRAW.Neighborhood = function(c)
	-- A stucco house under clay, its front gable over the garage and a one-storey wing
	-- under its own hip, a street tree and the kerb.
	hill(c, 0x6f9a52, {
		v(60, 80),
		v(76.9, 73.6),
		v(97.5, 69.5),
		v(121.9, 67.6),
		v(150, 68),
		v(178.1, 69.7),
		v(202.5, 71),
		v(223.1, 70.8),
		v(240, 68),
	}, 80)
	box(c, 0xd9cfbd, 60, 75, 180, 5)
	box(c, 0xd2ad7a, 146, 46, 58, 29)
	hill(c, 0xc79f6c, { v(176, 44), v(191, 32), v(206, 44) }, 75)
	hill(c, 0x9a4f3c, { v(140, 47), v(153, 35), v(195, 35), v(208, 47) }, 47)
	-- The gable's fascia (`M172 45l19-15 19 15h-5l-14-10-14 10z`) as two slanted bars.
	local fascia = hex(0x8a4434)
	HudKit.line(c.parent, px(c, 174.5, 45), px(c, 191, 32.5), fascia, 1, 3.1 * c.k)
	HudKit.line(c.parent, px(c, 191, 32.5), px(c, 207.5, 45), fascia, 1, 3.1 * c.k)
	box(c, 0xdcb888, 122, 59, 30, 16)
	hill(c, 0x9a4f3c, { v(117, 60), v(134, 49), v(156, 60) }, 60)
	box(c, 0x5a3b28, 182, 60, 20, 15)
	box(c, 0x5a3b28, 181, 46, 20, 8)
	for _, window in { { 184, 48, 7, 5 }, { 193, 48, 7, 5 }, { 154, 51, 8, 7 }, { 130, 64, 9, 6 } } do
		box(c, 0xf1ead8, window[1], window[2], window[3], window[4])
	end
	box(c, 0x4e6b78, 150, 51, 3, 7)
	box(c, 0x6b4a33, 226, 60, 3, 15)
	disc(c, 0x2f6a3e, 227.5, 55, 11)
end

function HudMapArt.has(id: string): boolean
	return DRAW[id] ~= nil
end

-- Draws map `id`'s landscape into `parent`, `height` pixels tall from its top-left.
function HudMapArt.draw(parent: Instance, id: string, height: number)
	local draw = DRAW[id]
	if draw then
		draw({ parent = parent, k = height / HudMapArt.VIEW.Y })
	end
end

return HudMapArt
