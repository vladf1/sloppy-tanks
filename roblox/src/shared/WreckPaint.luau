--!strict
-- A wreck's burnt paint, ported from crates/core's models/wreck_model.rs (`scorch`:
-- soot blooms over the batched paint, heavier on faces turned up, with rust-brown
-- blistered patches) and crates/render's shaders/effects/wreck_aging.wgsl (the
-- presentation's charring as the wreck ages, from `wreck_brightness`: black soot round
-- the turret well, cool bare steel and dull rust past its ragged front, thin ash on
-- faces turned up and greyed patches of the paint on the sides). The original chars every pixel; the
-- port chars every vertex colour (WreckChar.luau), so its patches are as coarse as the
-- low-poly meshes.
--
-- Colours are linear RGB as Vector3s; positions are metres in the wreck's own frame,
-- x and z across the hull and y above the ground under it.

local WreckPaint = {}

-- The presentation darkens a wreck over this long after its death (effects_props.rs
-- WRECK_AGING_SECONDS), its brightness falling from 0.8 to 0.2.
WreckPaint.AGING_SECONDS = 2.5

function WreckPaint.brightness(secondsSinceDeath: number): number
	return 0.8 - 0.6 * math.clamp(secondsSinceDeath / WreckPaint.AGING_SECONDS, 0, 1)
end

local function srgbToLinear(c: number): number
	return if c <= 0.04045 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
end

local function linearToSrgb(c: number): number
	c = math.clamp(c, 0, 1)
	return if c <= 0.0031308 then c * 12.92 else 1.055 * c ^ (1 / 2.4) - 0.055
end

function WreckPaint.toLinear(color: Color3): Vector3
	return Vector3.new(srgbToLinear(color.R), srgbToLinear(color.G), srgbToLinear(color.B))
end

function WreckPaint.toColor3(linear: Vector3): Color3
	return Color3.new(linearToSrgb(linear.X), linearToSrgb(linear.Y), linearToSrgb(linear.Z))
end

local function hexLinear(hex: number): Vector3
	return WreckPaint.toLinear(Color3.fromHex(string.format("%06x", hex)))
end

-- WGSL's smoothstep, edges in either order.
local function smoothstep(edge0: number, edge1: number, x: number): number
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

local function fract(x: number): number
	return x - math.floor(x)
end

-- wreck_aging.wgsl's `wreck_hash` and `wreck_noise`: 2D value noise in [0, 1].
local function hash2(x: number, y: number): number
	local qx, qy, qz = fract(x * 0.1031), fract(y * 0.1031), fract(x * 0.1031)
	local d = qx * (qy + 33.33) + qy * (qz + 33.33) + qz * (qx + 33.33)
	qx, qy, qz = qx + d, qy + d, qz + d
	return fract((qx + qy) * qz)
end

local function noise2(x: number, y: number): number
	local cx, cy = math.floor(x), math.floor(y)
	local fx, fy = x - cx, y - cy
	local ux, uy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
	local a = hash2(cx, cy)
	local b = hash2(cx + 1, cy)
	local c = hash2(cx, cy + 1)
	local d = hash2(cx + 1, cy + 1)
	local low = a + (b - a) * ux
	local high = c + (d - c) * ux
	return low + (high - low) * uy
end

-- wreck_model.rs's 3D value noise on a unit lattice, in [0, 1]. Its integer corner
-- hash wraps 64-bit products Luau's numbers cannot hold, so the corners hash as the 2D
-- noise does, extended to three axes: the same smooth blotches, not the same ones.
local function hash3(x: number, y: number, z: number): number
	local qx, qy, qz = fract(x * 0.1031), fract(y * 0.1031), fract(z * 0.1031)
	local d = qx * (qy + 33.33) + qy * (qz + 33.33) + qz * (qx + 33.33)
	qx, qy, qz = qx + d, qy + d, qz + d
	return fract((qx + qy) * qz)
end

local function noise3(p: Vector3): number
	local cx, cy, cz = math.floor(p.X), math.floor(p.Y), math.floor(p.Z)
	local fx, fy, fz = p.X - cx, p.Y - cy, p.Z - cz
	local sx, sy, sz = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy), fz * fz * (3 - 2 * fz)
	local function lerp(a: number, b: number, t: number): number
		return a + (b - a) * t
	end
	local x00 = lerp(hash3(cx, cy, cz), hash3(cx + 1, cy, cz), sx)
	local x10 = lerp(hash3(cx, cy + 1, cz), hash3(cx + 1, cy + 1, cz), sx)
	local x01 = lerp(hash3(cx, cy, cz + 1), hash3(cx + 1, cy, cz + 1), sx)
	local x11 = lerp(hash3(cx, cy + 1, cz + 1), hash3(cx + 1, cy + 1, cz + 1), sx)
	return lerp(lerp(x00, x10, sy), lerp(x01, x11, sy), sz)
end

-- `scorch`: soot and blistered rust (sRGB), how much soot every vertex gets, how much
-- the blotches add and the extra on upward faces, the blotches' scale (per metre) and
-- how much of a rust patch shows.
local SOOT = hexLinear(0x1d1916)
local RUST = hexLinear(0x6b3b22)
local SOOT_MIN = 0.3
local SOOT_BLOTCH = 0.42
local SOOT_TOP = 0.12
local SCORCH_FREQUENCY = 2.3
local RUST_STRENGTH = 0.55

-- `burn_paint`: the pale ash a camouflaged hull's paint burns to, and the share of
-- the paint left on its lower sides.
local ASH = hexLinear(0xb3aba1)
local PAINT_LEFT = 0.35
-- The original burns its camouflage paint (the team paint) to ash and scorches its
-- other materials. The port's paint is vertex colours like the rest, so a colour this
-- saturated (sRGB max - min) counts as paint; steel, rubber and glass are greys.
local PAINT_CHROMA = 0.22
-- The burnt paint draws with the scorch tile (tank_surfaces.rs
-- `scorched_paint_material`, armor-scorch.webp) over its ash; per vertex the tile is its
-- mean colour, linear.
local SCORCH_TILE = Vector3.new(0.316, 0.277, 0.249)

function WreckPaint.isPaint(color: Color3): boolean
	return math.max(color.R, color.G, color.B) - math.min(color.R, color.G, color.B) > PAINT_CHROMA
end

-- A camouflaged hull's burnt paint (`burn_paint`): ash, keeping blotches of the paint
-- low on its sides, under the scorch tile.
function WreckPaint.burnPaint(paint: Vector3, at: Vector3, up: number): Vector3
	local blotch = noise3(at * SCORCH_FREQUENCY)
	local left = PAINT_LEFT * (1 - math.max(up, 0)) * smoothstep(0, 1, (blotch - 0.35) / 0.3)
	return (ASH + (paint * 0.7 - ASH) * left) * SCORCH_TILE
end

-- The batched wreck's scorched paint (`scorch`), from its live paint at `at` with
-- `up` its normal's upward part.
function WreckPaint.scorch(paint: Vector3, at: Vector3, up: number): Vector3
	local p = at * SCORCH_FREQUENCY
	local blotch = noise3(p)
	local rusty = smoothstep(0, 1, (noise3(p * 1.7 + Vector3.new(19.3, 19.3, 19.3)) - 0.58) / 0.12)
	local burnt = math.min(SOOT_MIN + SOOT_BLOTCH * blotch + SOOT_TOP * math.max(up, 0), 0.95)
	local rusted = paint + (RUST - paint) * rusty * RUST_STRENGTH
	return rusted + (SOOT - rusted) * burnt
end

-- wreck_aging.wgsl's metal, soot, ash and rust, linear. They lie far under their real
-- albedo: at the maps' exposure 0.05 already shows as a sunlit tan.
local WRECK_STEEL = Vector3.new(0.034, 0.038, 0.044)
local WRECK_PLATE_RUST = Vector3.new(0.052, 0.025, 0.014)
local WRECK_SOOT = Vector3.new(0.0125, 0.0115, 0.011)
local WRECK_ASH = Vector3.new(0.088, 0.086, 0.084)
-- The share of its colour burnt paint loses, so no wreck passes for a live tank, and
-- the light the fire takes from what is left.
local WRECK_COVER_FADE = 0.6
local WRECK_COVER_CHAR = 0.7
local WRECK_LUMA = Vector3.new(0.2126, 0.7152, 0.0722)
-- The fire's mouths are the turret well and the hatches: the soot is solid within
-- FIRE_CORE metres of the hull's middle at deck height, and gone past FIRE_REACH.
local FIRE_HEIGHT = 1.3
local FIRE_CORE = 0.5
local FIRE_REACH = 2.4

-- wreck_aging.wgsl's charring of the scorched `color` at `at`, normal's upward part
-- `up`: the colour it starts from and the char it goes to, which the wreck's age
-- blends (`aged`). Black soot round the fire's mouth with a ragged front, cool bare
-- steel blooming dull rust beyond it, greyed paint on the sides and thin ash on top.
function WreckPaint.charring(color: Vector3, at: Vector3, up: number): (Vector3, Vector3)
	local px, py = at.X * 1.1 + at.Y * 0.9, at.Z * 1.1 - at.Y * 0.6
	local blotch = noise2(px * 1.3 + 3.7, py * 1.3 + 1.9)
	local fleck = noise2(px * 4.7 + 7.1, py * 4.7 + 2.3)
	local low = 1 - smoothstep(0.3, 1.6, at.Y)
	local facing = smoothstep(0.2, 0.9, up)
	-- Soot streaks run up the sides from the fire, so the char has a grain.
	local streak = noise2(at.X * 2.3 + at.Z * 1.7, at.Y * 0.45)

	-- Bare plate: the folds between its dents dark, rust where the heat stripped it.
	local rusted = smoothstep(0.5, 0.72, (1 - blotch) * 0.65 + fleck * 0.35)
	local metal = WRECK_STEEL:Lerp(WRECK_PLATE_RUST * (0.7 + 0.6 * fleck), rusted * 0.7)
	metal *= 0.6 + 0.6 * noise2(px * 2.6 + 11.3, py * 2.6 + 4.9)

	-- What the fire left: greyed paint on the sides, thin ash on faces it can rest on.
	local grey = Vector3.new(1.12, 0.98, 0.86) * color:Dot(WRECK_LUMA)
	local paint = color:Lerp(grey, WRECK_COVER_FADE):Lerp(WRECK_ASH, facing)
	local kept = smoothstep(0.48, 0.72, 1 - streak * 0.6 - blotch * 0.3) * (1 - 0.7 * facing)
	local plate = metal:Lerp(paint * WRECK_COVER_CHAR, kept)

	-- The soot's front, torn by the blotches and drawn out along the streaks.
	local across = math.sqrt(at.X * at.X + at.Z * at.Z)
	local away = math.sqrt(across * across + (at.Y - FIRE_HEIGHT) ^ 2)
	local fire = 1 - smoothstep(FIRE_CORE, FIRE_REACH, away)
	local front = fire + (blotch - 0.5) * 0.7 + (fleck - 0.5) * 0.35 + (streak - 0.5) * 0.42
	local soot = smoothstep(0.2, 0.92, front)
	local char = plate:Lerp(WRECK_SOOT + plate * 0.22, soot)

	return color * (0.86 + 0.2 * blotch - 0.12 * low), char
end

-- The charred colour at `brightness` (`brightness`): half the paint goes at the
-- death, the rest as the fire works.
function WreckPaint.aged(start: Vector3, char: Vector3, brightness: number): Vector3
	local charred = 0.55 + (0.92 - 0.55) * smoothstep(0.8, 0.4, brightness)
	local color = start:Lerp(char, charred)
	return color * (1 + (0.85 + 0.15 * brightness / 0.8 - 1) * (1 - charred))
end

return WreckPaint
