--!strict
-- The original's vector art rasterized into pixels (crates/desktop/src/ui/icons.rs
-- `rasterize`): SVG paths filled with exact horizontal coverage over four sub-rows, CSS
-- shadows blurred by three box blurs, layer over layer with straight alpha. The client
-- hands the pixels to an EditableImage (HudArt.luau); this module is pure, so the tests
-- run it under Lune.
--
-- It holds the art the HUD draws this way: Battle Setup's logo (its words in Anton's
-- outlines, tilted, with their shadows), the report's star and its buttons' marks, and
-- the victory banner's rays.

local VectorArt = {}

type Paint = "fill" | "evenOdd" | "shadow"

export type Layer = {
	paint: Paint,
	color: number,
	path: string,
	offset: { number }?,
	blur: number?,
	opacity: number?,
}

export type Tilt = { rotate: number, skewX: number, centre: { number } }

export type Source = {
	view: { number },
	scale: number,
	tilt: Tilt?,
	layers: { Layer },
}

export type Image = { width: number, height: number, pixels: buffer }

-- A polygon is a flat list of coordinates: x1, y1, x2, y2, …
type Polygon = { number }

-- Paths ----------------------------------------------------------------------------------

local CURVE_STEPS = 12

local function isDigit(byte: number): boolean
	return byte >= 48 and byte <= 57
end

local function isAlpha(byte: number): boolean
	return (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122)
end

-- The points of an SVG elliptical arc (endpoint form, SVG 1.1 F.6.5), after `from`.
local function arc(
	path: Polygon,
	fromX: number,
	fromY: number,
	radiusX: number,
	radiusY: number,
	rotation: number,
	large: boolean,
	sweep: boolean,
	toX: number,
	toY: number
)
	local rx, ry = math.abs(radiusX), math.abs(radiusY)
	if rx < 1e-6 or ry < 1e-6 or (fromX == toX and fromY == toY) then
		table.insert(path, toX)
		table.insert(path, toY)
		return
	end
	local sin, cos = math.sin(math.rad(rotation)), math.cos(math.rad(rotation))
	local halfX, halfY = (fromX - toX) / 2, (fromY - toY) / 2
	local x1 = cos * halfX + sin * halfY
	local y1 = -sin * halfX + cos * halfY
	local lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
	if lambda > 1 then
		rx *= math.sqrt(lambda)
		ry *= math.sqrt(lambda)
	end
	local numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
	local denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
	local sign = if large == sweep then -1 else 1
	local coefficient = sign * math.sqrt(math.max(0, numerator / denominator))
	local cx1 = coefficient * rx * y1 / ry
	local cy1 = -coefficient * ry * x1 / rx
	local centerX = cos * cx1 - sin * cy1 + (fromX + toX) / 2
	local centerY = sin * cx1 + cos * cy1 + (fromY + toY) / 2
	local function angle(ux: number, uy: number, vx: number, vy: number): number
		return math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)
	end
	local start = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
	local delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
	if not sweep and delta > 0 then
		delta -= 2 * math.pi
	elseif sweep and delta < 0 then
		delta += 2 * math.pi
	end
	local steps = math.max(2, math.ceil(math.abs(delta) / (math.pi / 16)))
	for step = 1, steps do
		local theta = start + delta * step / steps
		local s, c = math.sin(theta), math.cos(theta)
		table.insert(path, centerX + rx * c * cos - ry * s * sin)
		table.insert(path, centerY + rx * c * sin + ry * s * cos)
	end
end

local function cubic(
	path: Polygon,
	x0: number,
	y0: number,
	x1: number,
	y1: number,
	x2: number,
	y2: number,
	x3: number,
	y3: number
)
	for step = 1, CURVE_STEPS do
		local t = step / CURVE_STEPS
		local u = 1 - t
		local a, b, c, d = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
		table.insert(path, a * x0 + b * x1 + c * x2 + d * x3)
		table.insert(path, a * y0 + b * y1 + c * y2 + d * y3)
	end
end

-- An SVG path's subpaths as polygons (icons.rs `parse`): M, L, H, V, C, S, Q, A and Z,
-- absolute and relative, curves flattened.
function VectorArt.parse(data: string): { Polygon }
	local at = 1
	local length = #data
	local function skip()
		while at <= length do
			local byte = string.byte(data, at)
			if byte == 32 or byte == 44 or byte == 9 or byte == 10 or byte == 13 then
				at += 1
			else
				break
			end
		end
	end
	local function command(): number?
		skip()
		local byte = string.byte(data, at)
		if byte and isAlpha(byte) then
			at += 1
			return byte
		end
		return nil
	end
	local function atNumber(): boolean
		skip()
		local byte = string.byte(data, at)
		return byte ~= nil and (isDigit(byte) or byte == 45 or byte == 43 or byte == 46)
	end
	local function number(): number
		skip()
		local start = at
		local byte = string.byte(data, at)
		if byte == 45 or byte == 43 then
			at += 1
		end
		local dot = false
		while at <= length do
			byte = string.byte(data, at)
			if isDigit(byte) then
				at += 1
			elseif byte == 46 and not dot then
				dot = true
				at += 1
			elseif byte == 101 or byte == 69 then
				at += 1
				local next = string.byte(data, at)
				if next == 45 or next == 43 then
					at += 1
				end
			else
				break
			end
		end
		return tonumber(string.sub(data, start, at - 1)) or 0
	end
	-- An arc's flag, which may be written without a separator ("011").
	local function flag(): boolean
		skip()
		local byte = string.byte(data, at)
		at += 1
		return byte == 49
	end

	local paths: { Polygon } = {}
	local x, y = 0, 0
	local startX, startY = 0, 0
	local lastControlX: number?, lastControlY: number? = nil, nil
	local current = 77 -- M
	local open = false
	while true do
		local next = command()
		if next then
			current = next
		elseif not atNumber() then
			break
		end
		local relative = current >= 97
		local baseX, baseY = if relative then x else 0, if relative then y else 0
		local upper = if relative then current - 32 else current
		local controlX: number?, controlY: number? = nil, nil
		if upper == 77 then -- M
			x, y = baseX + number(), baseY + number()
			startX, startY = x, y
			table.insert(paths, { x, y })
			open = true
			-- Further pairs are lines.
			current = if relative then 108 else 76
		elseif upper == 90 then -- Z
			x, y = startX, startY
			open = false
		else
			if not open then
				table.insert(paths, { x, y })
				startX, startY = x, y
				open = true
			end
			local path = paths[#paths]
			if upper == 76 then -- L
				x, y = baseX + number(), baseY + number()
			elseif upper == 72 then -- H
				x = baseX + number()
			elseif upper == 86 then -- V
				y = baseY + number()
			elseif upper == 67 or upper == 83 then -- C, S
				local firstX, firstY
				if upper == 67 then
					firstX, firstY = baseX + number(), baseY + number()
				elseif lastControlX and lastControlY then
					firstX, firstY = 2 * x - lastControlX, 2 * y - lastControlY
				else
					firstX, firstY = x, y
				end
				local secondX, secondY = baseX + number(), baseY + number()
				local endX, endY = baseX + number(), baseY + number()
				cubic(path, x, y, firstX, firstY, secondX, secondY, endX, endY)
				controlX, controlY = secondX, secondY
				x, y = endX, endY
			elseif upper == 81 then -- Q
				local middleX, middleY = baseX + number(), baseY + number()
				local endX, endY = baseX + number(), baseY + number()
				cubic(
					path,
					x,
					y,
					x + (middleX - x) * 2 / 3,
					y + (middleY - y) * 2 / 3,
					endX + (middleX - endX) * 2 / 3,
					endY + (middleY - endY) * 2 / 3,
					endX,
					endY
				)
				x, y = endX, endY
			elseif upper == 65 then -- A
				local radiusX, radiusY, rotation = number(), number(), number()
				local large, sweep = flag(), flag()
				local endX, endY = baseX + number(), baseY + number()
				arc(path, x, y, radiusX, radiusY, rotation, large, sweep, endX, endY)
				x, y = endX, endY
			else
				-- An unknown command: stop rather than loop on it.
				break
			end
			if upper ~= 67 and upper ~= 83 and upper ~= 81 and upper ~= 65 then
				table.insert(path, x)
				table.insert(path, y)
			end
		end
		lastControlX, lastControlY = controlX, controlY
	end
	local kept = {}
	for _, path in paths do
		if #path > 2 then
			table.insert(kept, path)
		end
	end
	return kept
end

-- Coverage ------------------------------------------------------------------------------

-- Sub-rows per texel row: vertical antialiasing (horizontal coverage is exact).
local SUBROWS = 4

-- Add a sub-row's span from `start` to `finish` to the row starting at `base` (0-based
-- index of its first texel, plus one) in `coverage`.
local function addSpan(
	coverage: { number },
	base: number,
	width: number,
	start: number,
	finish: number
)
	start = math.max(start, 0)
	finish = math.min(finish, width)
	if finish <= start then
		return
	end
	local share = 1 / SUBROWS
	local first = math.floor(start)
	local last = math.min(math.ceil(finish), width) - 1
	for texel = first, last do
		local overlap = math.min(finish, texel + 1) - math.max(start, texel)
		if overlap > 0 then
			local index = base + texel
			coverage[index] += overlap * share
		end
	end
end

-- Each texel's covered share by `polygons` (closed implicitly), in texel units, row by
-- row from the top; nonzero winding unless `evenOdd`.
function VectorArt.coverage(
	polygons: { Polygon },
	evenOdd: boolean,
	width: number,
	height: number
): { number }
	-- The edges crossing each texel row, so that a row only looks at its own.
	local rows: { { number } } = table.create(height) :: any
	for row = 1, height do
		rows[row] = {}
	end
	local function rowOf(y: number): number
		return math.min(math.max(y, 0) // 1, height)
	end
	for _, polygon in polygons do
		local count = #polygon // 2
		for index = 0, count - 1 do
			local fromX, fromY = polygon[2 * index + 1], polygon[2 * index + 2]
			local nextIndex = (index + 1) % count
			local toX, toY = polygon[2 * nextIndex + 1], polygon[2 * nextIndex + 2]
			if fromY ~= toY then
				local low = rowOf(math.floor(math.min(fromY, toY)))
				local high = rowOf(math.ceil(math.max(fromY, toY)))
				for row = low, high - 1 do
					local list = rows[row + 1]
					table.insert(list, fromX)
					table.insert(list, fromY)
					table.insert(list, toX)
					table.insert(list, toY)
				end
			end
		end
	end
	local coverage = table.create(width * height, 0)
	local xs: { number } = {}
	local windings: { number } = {}
	local order: { number } = {}
	for row = 0, height - 1 do
		local edges = rows[row + 1]
		if #edges == 0 then
			continue
		end
		local base = row * width + 1
		for sub = 0, SUBROWS - 1 do
			local y = row + (sub + 0.5) / SUBROWS
			table.clear(xs)
			table.clear(windings)
			table.clear(order)
			for edge = 1, #edges, 4 do
				local fromX, fromY, toX, toY =
					edges[edge], edges[edge + 1], edges[edge + 2], edges[edge + 3]
				local lowX, lowY, highX, highY = fromX, fromY, toX, toY
				if fromY > toY then
					lowX, lowY, highX, highY = toX, toY, fromX, fromY
				end
				if y >= lowY and y < highY then
					table.insert(xs, lowX + (y - lowY) * (highX - lowX) / (highY - lowY))
					table.insert(windings, if toY > fromY then 1 else -1)
					table.insert(order, #xs)
				end
			end
			table.sort(order, function(a, b)
				return xs[a] < xs[b]
			end)
			local winding = 0
			for pair = 1, #order - 1 do
				winding += windings[order[pair]]
				local inside = if evenOdd then winding % 2 ~= 0 else winding ~= 0
				if inside then
					addSpan(coverage, base, width, xs[order[pair]], xs[order[pair + 1]])
				end
			end
		end
	end
	return coverage
end

-- Blur ----------------------------------------------------------------------------------

-- Average each of `count` values `stride` apart from `first` over the 2r + 1 around it,
-- zeros beyond the ends, with a running sum.
local function boxLine(
	values: { number },
	line: { number },
	first: number,
	stride: number,
	count: number,
	radius: number
)
	for index = 0, count - 1 do
		line[index + 1] = values[first + index * stride]
	end
	local share = 1 / (2 * radius + 1)
	local sum = 0
	for index = 1, math.min(radius, count) do
		sum += line[index]
	end
	for index = 0, count - 1 do
		local entering = index + radius
		if entering < count then
			sum += line[entering + 1]
		end
		values[first + index * stride] = sum * share
		local leaving = index - radius
		if leaving >= 0 then
			sum -= line[leaving + 1]
		end
	end
end

-- Blur `coverage` by a Gaussian `deviation` texels wide (`gaussian_blur`): three box
-- blurs each way, whose variances add up to its.
function VectorArt.blur(coverage: { number }, width: number, height: number, deviation: number)
	local function variance(radius: number): number
		return radius * (radius + 1) / 3
	end
	local small = math.floor((math.sqrt(1 + 4 * deviation * deviation) - 1) / 2)
	local large = math.clamp(
		math.floor(
			(deviation * deviation - 3 * variance(small)) / (variance(small + 1) - variance(small))
				+ 0.5
		),
		0,
		3
	)
	local line = table.create(math.max(width, height), 0)
	for pass = 0, 2 do
		local radius = if pass < large then small + 1 else small
		if radius > 0 then
			for row = 0, height - 1 do
				boxLine(coverage, line, row * width + 1, 1, width, radius)
			end
			for column = 0, width - 1 do
				boxLine(coverage, line, column + 1, width, height, radius)
			end
		end
	end
end

-- Rasterizing -----------------------------------------------------------------------------

local parsed: { [string]: { Polygon } } = {}

local function polygonsOf(path: string): { Polygon }
	local known = parsed[path]
	if not known then
		known = VectorArt.parse(path)
		parsed[path] = known
	end
	return known
end

local function toByte(channel: number): number
	return math.floor(math.clamp(channel, 0, 1) * 255 + 0.5)
end

-- `source`'s layers, one over the other, as RGBA bytes (straight alpha). `pause`, if
-- given, runs between layers, so a caller can spread the work over frames.
function VectorArt.rasterize(source: Source, pause: (() -> ())?): Image
	local viewX, viewY, viewWidth, viewHeight =
		source.view[1], source.view[2], source.view[3], source.view[4]
	local scale = source.scale
	local width, height = math.ceil(viewWidth * scale), math.ceil(viewHeight * scale)
	local count = width * height
	local red, green, blue, alpha =
		table.create(count, 0),
		table.create(count, 0),
		table.create(count, 0),
		table.create(count, 0)
	local tilt = source.tilt
	local centreX = if tilt then tilt.centre[1] else 0
	local centreY = if tilt then tilt.centre[2] else 0
	local skew = if tilt then math.tan(math.rad(tilt.skewX)) else 0
	local sin = if tilt then math.sin(math.rad(tilt.rotate)) else 0
	local cos = if tilt then math.cos(math.rad(tilt.rotate)) else 1
	for _, layer in source.layers do
		local offset = layer.offset or { 0, 0 }
		local blur = layer.blur or 0
		local opacity = layer.opacity or 1
		-- A shadow moves in the layer's own axes, before the tilt, like CSS.
		local polygons: { Polygon } = {}
		for _, polygon in polygonsOf(layer.path) do
			local moved: Polygon = table.create(#polygon) :: any
			for index = 1, #polygon, 2 do
				local x: number = polygon[index] + offset[1]
				local y: number = polygon[index + 1] + offset[2]
				if tilt then
					local dy = y - centreY
					local dx = x - centreX + skew * dy
					x = centreX + cos * dx - sin * dy
					y = centreY + sin * dx + cos * dy
				end
				moved[index] = (x - viewX) * scale
				moved[index + 1] = (y - viewY) * scale
			end
			table.insert(polygons, moved)
		end
		local coverage = VectorArt.coverage(polygons, layer.paint == "evenOdd", width, height)
		if blur > 0 then
			VectorArt.blur(coverage, width, height, blur / 2 * scale)
		end
		local r = bit32.band(bit32.rshift(layer.color, 16), 0xff) / 255
		local g = bit32.band(bit32.rshift(layer.color, 8), 0xff) / 255
		local b = bit32.band(layer.color, 0xff) / 255
		for index = 1, count do
			local share = math.min(coverage[index], 1) * opacity
			if share > 0 then
				-- Straight-alpha "over".
				local under = alpha[index]
				local out = share + under * (1 - share)
				local keep = under * (1 - share) / math.max(out, 1e-6)
				local add = share / math.max(out, 1e-6)
				red[index] = r * add + red[index] * keep
				green[index] = g * add + green[index] * keep
				blue[index] = b * add + blue[index] * keep
				alpha[index] = out
			end
		end
		if pause then
			pause()
		end
	end
	local pixels = buffer.create(count * 4)
	for index = 1, count do
		local a = toByte(alpha[index])
		if a > 0 then
			local at = (index - 1) * 4
			buffer.writeu8(pixels, at, toByte(red[index]))
			buffer.writeu8(pixels, at + 1, toByte(green[index]))
			buffer.writeu8(pixels, at + 2, toByte(blue[index]))
			buffer.writeu8(pixels, at + 3, a)
		end
	end
	return { width = width, height = height, pixels = pixels }
end

-- The victory banner's rays (recap.rs `banner_ground`): 24 wedges of 5 degrees round
-- their centre, gold fading to clear at `reach`, at `scale` texels a point; the centre
-- is the image's middle. Their strength is the image's opacity.
VectorArt.RAY_COLOR = 0xffcf38
VectorArt.RAY_ALPHA = 0.14
VectorArt.RAY_COUNT = 24
VectorArt.RAY_WIDTH = 5

function VectorArt.rays(reach: number, scale: number): Image
	local size = math.ceil(2 * reach * scale)
	local middle = size / 2
	local far = reach * scale
	local polygons = {}
	local spacing = 2 * math.pi / VectorArt.RAY_COUNT
	local wedge = math.rad(VectorArt.RAY_WIDTH)
	for ray = 0, VectorArt.RAY_COUNT - 1 do
		local angle = ray * spacing
		table.insert(polygons, {
			middle,
			middle,
			middle + math.cos(angle) * far,
			middle + math.sin(angle) * far,
			middle + math.cos(angle + wedge) * far,
			middle + math.sin(angle + wedge) * far,
		})
	end
	local coverage = VectorArt.coverage(polygons, false, size, size)
	-- Each wedge fades from its centre to its far edge, as the colours of a triangle
	-- whose centre is gold and whose far corners are clear.
	local depth = far * math.cos(wedge / 2)
	local pixels = buffer.create(size * size * 4)
	for row = 0, size - 1 do
		for column = 0, size - 1 do
			local share = coverage[row * size + column + 1]
			if share > 0 then
				local dx, dy = column + 0.5 - middle, row + 0.5 - middle
				local theta = math.atan2(dy, dx) % (2 * math.pi)
				local bisector = (theta // spacing) * spacing + wedge / 2
				local along = math.sqrt(dx * dx + dy * dy) * math.cos(theta - bisector)
				local fade = math.clamp(1 - along / depth, 0, 1)
				local a = toByte(math.min(share, 1) * VectorArt.RAY_ALPHA * fade)
				if a > 0 then
					local at = (row * size + column) * 4
					buffer.writeu8(pixels, at, bit32.rshift(VectorArt.RAY_COLOR, 16))
					buffer.writeu8(
						pixels,
						at + 1,
						bit32.band(bit32.rshift(VectorArt.RAY_COLOR, 8), 0xff)
					)
					buffer.writeu8(pixels, at + 2, bit32.band(VectorArt.RAY_COLOR, 0xff))
					buffer.writeu8(pixels, at + 3, a)
				end
			end
		end
	end
	return { width = size, height = size, pixels = pixels }
end

-- The art -------------------------------------------------------------------------------

-- The logo's words in its layout box (CSS pixels, y down): Anton's outlines, each letter
-- stretched into the box the page's Impact gave it (icons.rs `LOGO_SLOPPY`,
-- `LOGO_TANKS`, written by scripts/generate-logo-outlines.ts).
local LOGO_SLOPPY = table.concat({
	-- S
	"M7.15 22.5q-3.51 0-5.09-1.51-1.57-1.52-1.57-4.79v-2.27h5.31v2.85q0 0.7 0.23 1.06 0.23 0.37 0.79 0.37 0.61 0 0.83-0.29 0.22-0.29 0.22-1.01 0-0.97-0.22-1.6-0.22-0.64-0.77-1.23-0.55-0.58-1.54-1.38l-2.26-1.84q-2.59-2.09-2.59-4.8 0-2.82 1.54-4.31 1.55-1.49 4.45-1.49 3.53 0 5.03 1.63 1.5 1.63 1.5 5.07h-5.46v-1.64q0-0.37-0.24-0.57-0.24-0.2-0.68-0.2-0.53 0-0.76 0.24-0.23 0.24-0.23 0.62 0 0.41 0.27 0.91 0.27 0.49 1.09 1.15l2.9 2.39q0.88 0.71 1.63 1.52 0.74 0.8 1.19 1.87 0.46 1.08 0.46 2.62 0 3.08-1.35 4.86-1.35 1.77-4.68 1.77z",
	-- L
	"M15.22 22.05v-21.35h4.56v17.45h4.36v3.9z",
	-- O
	"M31.64 22.5q-3.11 0-4.76-1.61-1.66-1.6-1.66-4.62v-10.22q0-2.84 1.64-4.31 1.65-1.48 4.78-1.48 3.13 0 4.78 1.48 1.64 1.47 1.64 4.31v10.22q0 3.02-1.66 4.62-1.65 1.61-4.76 1.61zM31.68 18.21q0.99 0 0.99-1.73v-10.5q0-1.43-0.96-1.43-1.1 0-1.1 1.46v10.49q0 0.95 0.25 1.33 0.25 0.38 0.82 0.38z",
	-- P
	"M40.43 22.05v-21.35h6.48q2.04 0 3.24 0.81 1.21 0.8 1.72 2.27 0.52 1.47 0.52 3.48 0 1.94-0.43 3.39-0.44 1.46-1.56 2.26-1.12 0.81-3.16 0.81h-1.78v8.33zM45.46 9.63h0.11q1.23 0 1.5-0.6 0.27-0.59 0.27-1.84 0-1.16-0.27-1.75-0.26-0.58-1.24-0.58h-0.37z",
	-- P
	"M54.28 22.05v-21.35h6.48q2.04 0 3.24 0.81 1.21 0.8 1.72 2.27 0.52 1.47 0.52 3.48 0 1.94-0.43 3.39-0.44 1.46-1.56 2.26-1.12 0.81-3.16 0.81h-1.78v8.33zM59.31 9.63h0.11q1.23 0 1.5-0.6 0.27-0.59 0.27-1.84 0-1.16-0.27-1.75-0.26-0.58-1.24-0.58h-0.37z",
	-- Y
	"M70.89 22.05v-7.06l-4.07-14.29h5.33l1.27 6.96 1.27-6.96h5.32l-4.05 14.29v7.06z",
})
local LOGO_TANKS = table.concat({
	-- T
	"M4.94 55.08v-25.79h-4.87v-6.62h18.42v6.62h-4.87v25.79z",
	-- A
	"M17.12 55.08l3.85-32.41h13.73l3.78 32.41h-7.91l-0.56-5.15h-4.28l-0.49 5.15zM26.33 44.35h3.03l-1.67-15.75h0.09z",
	-- N
	"M40.19 55.08v-32.41h8.12l3.19 15.05-0.19-15.05h7.7v32.41h-7.74l-3.48-15.72 0.19 15.72z",
	-- K
	"M62.69 55.08v-32.41h8.18l-0.18 12.55 3.38-12.55h8.34l-4.43 14.86 5.33 17.55h-8.58l-3.99-15.22 0.17 15.22z",
	-- S
	"M93.78 55.76q-5.34 0-7.72-2.3-2.39-2.3-2.39-7.27v-3.45h8.06v4.34q0 1.06 0.35 1.61 0.34 0.55 1.2 0.55 0.92 0 1.25-0.44 0.34-0.43 0.34-1.53 0-1.47-0.33-2.43-0.33-0.97-1.17-1.86-0.83-0.89-2.33-2.11l-3.43-2.78q-3.94-3.18-3.94-7.29 0-4.28 2.34-6.55 2.35-2.26 6.75-2.26 5.36 0 7.64 2.47 2.27 2.47 2.27 7.71h-8.28v-2.5q0-0.55-0.36-0.86-0.37-0.3-1.03-0.3-0.81 0-1.16 0.36-0.35 0.36-0.35 0.95 0 0.62 0.41 1.37 0.4 0.74 1.65 1.75l4.4 3.62q1.34 1.09 2.47 2.31 1.13 1.22 1.82 2.85 0.69 1.63 0.69 3.97 0 4.69-2.05 7.38-2.05 2.69-7.1 2.69z",
})

-- The logo's layout box (`LOGO_BOX`: TANKS's width in Impact by the two lines) and the
-- view round it (`LOGO_VIEW`), which keeps room for the tilt and the shadows.
VectorArt.LOGO_BOX = { 104.36, 55.76 }
VectorArt.LOGO_MARGIN = 24
VectorArt.LOGO_VIEW = { -24, -24, 152, 104 }

local function fill(color: number, path: string): Layer
	return { paint = "fill", color = color, path = path }
end

-- The loading view's logo (index.html `.boot-brand`) is Battle Setup's with SLOPPY at
-- 44 px rather than 27, drawn this many times larger; its `text-shadow`s keep their
-- pixels, so in the box's units they shrink by as much. It centres SLOPPY over TANKS
-- (`justify-items: center`) where Battle Setup's sets it flush left: moved right by the
-- difference of the words' ink centres (generate-logo-outlines.ts `WORDS`).
VectorArt.BOOT_LOGO_SCALE = 44 / 27
VectorArt.BOOT_SLOPPY_SHIFT = (0.07 + 102.93) / 2 - (0.49 + 79.96) / 2

-- The logo shown at `zoom` times its layout box, with as many more texels: SLOPPY
-- (moved right by `sloppyShift` box units) over a gold TANKS, each word over its soft
-- shadow and its 3 px drop (CSS pixels, like the shadow's 6 px and blur), the second
-- word over the first.
local function logo(zoom: number, sloppyShift: number): Source
	local layers: { Layer } = {}
	local function word(
		path: string,
		shift: number,
		color: number,
		softColor: number,
		softOpacity: number,
		softBlur: number,
		dropColor: number
	)
		table.insert(layers, {
			paint = "shadow",
			color = softColor,
			path = path,
			offset = { shift, 6 / zoom },
			blur = softBlur / zoom,
			opacity = softOpacity,
		})
		table.insert(layers, {
			paint = "shadow",
			color = dropColor,
			path = path,
			offset = { shift, 3 / zoom },
			blur = 0,
			opacity = 1,
		})
		table.insert(layers, { paint = "fill", color = color, path = path, offset = { shift, 0 } })
	end
	word(LOGO_SLOPPY, sloppyShift, 0xffffff, 0x000000, 0xaa / 255, 18, 0x0b1a30)
	word(LOGO_TANKS, 0, 0xffcf38, 0xff9d1c, 0x55 / 255, 22, 0x7a4a0a)
	return {
		view = VectorArt.LOGO_VIEW,
		scale = 3 * zoom,
		tilt = {
			rotate = -4,
			skewX = -6,
			centre = { VectorArt.LOGO_BOX[1] / 2, VectorArt.LOGO_BOX[2] / 2 },
		},
		layers = layers,
	}
end

VectorArt.SOURCES = {
	-- Battle Setup's logo (`.setup-brand`).
	logo = logo(1, 0),
	-- The loading view's (`.boot-brand`), shown BOOT_LOGO_SCALE times larger.
	bootLogo = logo(VectorArt.BOOT_LOGO_SCALE, VectorArt.BOOT_SLOPPY_SHIFT),
	-- White 24-unit icons the screens tint.
	star = {
		view = { 0, 0, 24, 24 },
		scale = 3,
		layers = {
			fill(
				0xffffff,
				"M12 2l2.9 6.9 7.1.6-5.4 4.7 1.7 7.3L12 17.6l-6.3 3.9 1.7-7.3L2 9.5l7.1-.6z"
			),
		},
	} :: Source,
	again = {
		view = { 0, 0, 24, 24 },
		scale = 3,
		layers = {
			fill(
				0xffffff,
				"M12 4.5a7.5 7.5 0 1 1-7.1 9.9l2.1-.7A5.3 5.3 0 1 0 8.4 8L11 10.5H4V3.5l2.9 2.9A7.5 7.5 0 0 1 12 4.5z"
			),
		},
	} :: Source,
	setup = {
		view = { 0, 0, 24, 24 },
		scale = 3,
		layers = { fill(0xffffff, "M4 4h7v7H4zm9 0h7v7h-7zM4 13h7v7H4zm9 0h7v7h-7z") },
	} :: Source,
}

return VectorArt
