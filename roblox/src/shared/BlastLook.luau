--!strict
-- How a blast looks over its life, ported from crates/render's effects/explosions.rs
-- (the analytic, pooled blasts), effects/ground.rs (what dust each map's ground throws)
-- and shaders/effects/blast_ring.wgsl and puff.wgsl (the decals' and puffs' looks):
-- a white flash core and its orange bloom, a fireball of lobes bursting out of the
-- source that cool from white through orange into the soot they carry, smoke rolling
-- off its top, a skirt of the ground's own dust racing out low, a hot shockwave, a dusty
-- ring and a scorch that cools and fades over SCORCH_LIFETIME. The client draws it
-- (Blasts.luau); this module holds the rules and numbers and answers, for any moment,
-- where each puff is, how big, how dense and how hot. Metres, seconds and radians;
-- colours are linear RGB triples like the original's, `toColor` turns them to sRGB.

local BlastLook = {}

-- Blasts live at once; a new one takes the oldest one's slot (MAX_EXPLOSIONS).
BlastLook.MAX_EXPLOSIONS = 40
-- A plain blast's lifetime (EXPLOSION_LIFETIME); tank blasts take their look's.
BlastLook.EXPLOSION_LIFETIME = 2.8
-- The puff budget of one blast (PUFFS_PER_BLAST): a tank's fireball, column, skirt and
-- turret jet fit inside it. The web's fireball has 11 lobes and 5 licks (FIRE_PUFFS); the
-- port's two lobes and two licks fewer keep its emitters and overdraw down.
BlastLook.PUFFS_PER_BLAST = 34
BlastLook.FIRE_PUFFS = 12
-- The last of them: licks of flame that tear off the ball's top, climb away from it and
-- burn out small (FIRE_LICKS).
BlastLook.FIRE_LICKS = 3
BlastLook.SMOKE_PUFFS = 5
BlastLook.SKIRT_PUFFS = 7
BlastLook.JET_PUFFS = 3
-- A burnout's billows of fire and smoke rolling up off the hull (BURNOUT_BILLOWS) and
-- the thin exhaust-like smoke after them, which takes the first column slots.
BlastLook.BILLOW_PUFFS = 4
BlastLook.EXHAUST_PUFFS = 3
-- Scorches left on the ground at once, the oldest making room, and how long one lasts,
-- fading over its last 45% (MAX_SCORCHES, SCORCH_LIFETIME, `scorch_decals`).
BlastLook.MAX_SCORCHES = 40
BlastLook.SCORCH_LIFETIME = 45
BlastLook.SCORCH_FADE_FROM = 0.55
-- A scorch's diameter per blast kind at scale 1 (`event`'s `scorch`).
BlastLook.SCORCH_DIAMETER = { Blast = 6.8, Barrel = 8.0, Tank = 9.6, Burnout = 7.0 }
-- A burnout (one death in five: the ammunition goes inside the hull, which stays
-- whole) lasts this long, and its fireball is this share of a cook-off's.
BlastLook.BURNOUT_LIFETIME = 3.6
BlastLook.BURNOUT_FIRE_SCALE = 0.72
-- The dust ring shows for the first RING_SECONDS, spreading from RING_START to
-- RING_START + RING_SPREAD (times the scale); the shockwave for SHOCK_SECONDS.
BlastLook.RING_SECONDS = 0.75
BlastLook.SHOCK_SECONDS = 0.42
BlastLook.RING_START = 0.65
BlastLook.RING_SPREAD = 3.6
BlastLook.SHOCK_START = 0.6
BlastLook.SHOCK_SPREAD = 5.4
-- Decals stand this high over the ground (m).
BlastLook.RING_HEIGHT = 0.07
BlastLook.SCORCH_HEIGHT = 0.062
-- Where in its band the ring is densest and where the shock's crest runs, as a share of
-- its radius (blast_ring.wgsl kinds 0 and 1).
BlastLook.RING_PEAK = 0.84
BlastLook.SHOCK_CREST = 0.92
-- The flash core: how long it burns (s), its diameter (m, times the scale) and HDR
-- colour, then the wider orange bloom round it.
BlastLook.FLASH_SECONDS = 0.1
BlastLook.FLASH_SIZE = 3.2
BlastLook.FLASH_COLOR = { 3.4, 2.9, 2.2 }
BlastLook.BLOOM_SECONDS = 0.15
BlastLook.BLOOM_SIZE = 3.4
BlastLook.BLOOM_COLOR = { 1.8, 0.62, 0.12 }
-- The flash core and bloom stand this high (m, times the scale): on open ground, and
-- on a vehicle's deck, which hid a flash in the middle of its hull.
BlastLook.FLASH_HEIGHT = 0.9
BlastLook.HULL_FLASH_HEIGHT = 1.8
-- The light a blast throws: peak intensity (times its scale), reach (m), height over
-- the blast (m, times its scale, plus a lift), and its flash and fire terms.
BlastLook.BLAST_LIGHT = 34
BlastLook.BLAST_LIGHT_DISTANCE = 15
BlastLook.LIGHT_HEIGHT = 4.2
BlastLook.LIGHT_LIFT = 0.8
local BLAST_FLASH = 0.55
local BLAST_FLASH_DECAY = 12
local BLAST_FIRE_LIGHT_MEAN = 0.85
local BLAST_FIRE_LIGHT_WAVER = 0.04
-- The light's colour at the white flash (its first FLASH_LIGHT_SECONDS) and in the fire.
BlastLook.FLASH_LIGHT_COLOR = 0xffe4c8
BlastLook.FIRE_LIGHT_COLOR = 0xffa465
BlastLook.FLASH_LIGHT_SECONDS = 0.07
-- The wind every blast's smoke drifts on (m/s, x and z).
BlastLook.WIND = { 0.9, -0.35 }

-- Heat every fireball lobe adds over its first frames, falling away with this time
-- constant (s): the blast is white-hot before it is orange.
local FLASH_HEAT = 1.3
local FLASH_HEAT_SECONDS = 0.04
-- The hottest a fireball puff starts; heat falls by e^COOLING over a look's fire life.
local FIRE_HEAT = 1.6
local COOLING = 2.8
-- Upward acceleration of a blast's soot once its fire is out (m/s²), and how long its
-- soot takes to pale.
local SOOT_BUOYANCY = 5.0
local SOOT_SECONDS = 1.7
-- How dense a lobe's soot is once its fire is out and the least time (s) it takes to
-- thin away: over a vehicle, whose wreck must stay in sight, and over open ground.
local HULL_SOOT = { 0.66, 0.85 }
local GROUND_SOOT = { 0.5, 1.3 }
-- How fast each lick climbs (m/s, slowest and span, times the scale) and how long (s) its
-- soot takes to thin away.
local LICK_CLIMB = { 3.6, 5.0 }
local LICK_SOOT = 0.6
-- How dense a blast's column is at its thickest.
local COLUMN_DENSITY = 0.62
-- The share of its density a blast's column has at its foot, over what blew up, and how
-- brightly a burning vehicle lights that foot from below (0..1).
local COLUMN_FOOT = 0.4
local COLUMN_EMBERS = 0.3
-- The way to the sun over the ground (x, z), and how much brighter a column's billows
-- stand on that side than in its middle, and its lee darker.
local SUNWARD = { -0.87, 0.49 }
local SUNWARD_SHADE = 0.35
-- A fire puff burns out (thins to nothing from its rim) as its heat falls through this.
local BURN_OUT = { 0.1, 0.42 }
-- A vehicle's fireball bursts out of its turret ring as one mass that rolls out over the
-- hull and breaks into black smoke from its rim: the ring its outer lobes start on (m,
-- times the scale), how high, where its middle lobes start, and how high they jet as a
-- share of the eruption's column.
local HULL_SEAMS = 0.35
local HULL_SEAM_HEIGHT = 0.85
local HULL_HATCH_HEIGHT = 1.35
local HULL_COLUMN = 0.7
-- How far its outer lobes roll out (m, least and span, times the look's spread), how much
-- smaller the furthest are, how much faster they burn to soot, and how much sooner its
-- second pop comes.
local HULL_ROLL = { 0.45, 1.25 }
local HULL_ROLL_TAPER = 0.4
local RIM_COOLING = 1.3
local HULL_LATE = 0.4
-- A blast on open ground bursts from a fist-sized heart low over the ground, its lobes
-- bigger and closer packed (spread, lobe size).
local GROUND_SEAMS = 0.4
local GROUND_LOBES = { 0.8, 1.39 }
local GROUND_COLUMN = 0.75
local GROUND_SEAM_HEIGHT = 0.3
local GROUND_HATCH_HEIGHT = 0.55

-- Smoke colours (sRGB hex).
local SMOKE = 0x4b4c4f
local TANK_SMOKE = 0x2f2f31

export type Shape = {
	seams: number,
	arc: number,
	reach: number,
	rise: number,
	column: number,
	lateFrom: number,
	late: number,
	size: number,
}

-- Four eruptions, picked at random and never twice running (SHAPES): a ring of fire out
-- of every seam, a flank blown out of one side with a pop on the other, a geyser up the
-- middle, and a small burst swallowed by a bigger second one.
local TAU = 2 * math.pi
BlastLook.SHAPES = {
	{
		seams = 7,
		arc = TAU,
		reach = 1.0,
		rise = 0.8,
		column = 1.0,
		lateFrom = 99,
		late = 0,
		size = 1.0,
	},
	{
		seams = 6,
		arc = 3.8,
		reach = 1.4,
		rise = 0.7,
		column = 0.8,
		lateFrom = 8,
		late = 0.13,
		size = 1.08,
	},
	{
		seams = 4,
		arc = TAU,
		reach = 0.75,
		rise = 0.6,
		column = 1.9,
		lateFrom = 99,
		late = 0,
		size = 0.92,
	},
	{
		seams = 6,
		arc = TAU,
		reach = 0.85,
		rise = 0.9,
		column = 1.25,
		lateFrom = 5,
		late = 0.11,
		size = 1.0,
	},
} :: { Shape }

export type Look = {
	lifetime: number,
	fireSize: number,
	fireSpread: number,
	fireLife: number,
	fireRise: number,
	smoke: number,
	smokeSize: number,
	smokeRise: number,
	drift: number,
}

local function look(
	lifetime: number,
	fireSize: number,
	fireSpread: number,
	fireLife: number,
	fireRise: number,
	smoke: number,
	smokeSize: number,
	smokeRise: number,
	drift: number
): Look
	return {
		lifetime = lifetime,
		fireSize = fireSize,
		fireSpread = fireSpread,
		fireLife = fireLife,
		fireRise = fireRise,
		smoke = smoke,
		smokeSize = smokeSize,
		smokeRise = smokeRise,
		drift = drift,
	}
end

-- A plain blast (BLAST), the three tank deaths cycled so consecutive ones differ
-- (TANK_BLASTS) and the three drum blasts (BARREL_BLASTS).
BlastLook.BLAST = look(2.8, 0.98, 0.85, 0.5, 1.2, SMOKE, 0.92, 2.6, 0.35)
BlastLook.TANK_BLASTS = {
	look(4.2, 1.15, 0.9, 0.6, 1.8, TANK_SMOKE, 1.25, 3.4, 0.3),
	look(3.9, 1.22, 1.12, 0.56, 1.1, 0x343335, 1.3, 2.8, 0.25),
	look(4.0, 1.1, 1.0, 0.58, 1.4, 0x323234, 1.22, 3.1, 1.2),
}
BlastLook.BARREL_BLASTS = {
	look(6.0, 1.02, 0.76, 0.5, 1.9, 0x2a292b, 1.1, 3.0, 0.3),
	look(6.0, 0.97, 0.68, 0.5, 2.1, 0x282729, 1.05, 3.2, 1.3),
	look(6.0, 0.99, 0.72, 0.5, 2.2, 0x2d2b2d, 1.08, 3.3, 0.6),
}

-- `geometry::math::smoothstep(x, min, max)`.
function BlastLook.smoothstep(x: number, min: number, max: number): number
	if x <= min then
		return 0
	end
	if x >= max then
		return 1
	end
	local t = (x - min) / (max - min)
	return t * t * (3 - 2 * t)
end
local smoothstep = BlastLook.smoothstep

-- `1 - e^(-rate·age)`: fast at first, settling toward 1.
function BlastLook.settle(age: number, rate: number): number
	return 1 - math.exp(-age * rate)
end
local settle = BlastLook.settle

-- A repeatable 0..1 value for a puff (`hash`), Rust's `fract().abs()`.
function BlastLook.hash(value: number): number
	local v = math.sin(value * 12.9898 + 78.233) * 43758.5453
	local whole = if v >= 0 then math.floor(v) else math.ceil(v)
	return math.abs(v - whole)
end
local hash = BlastLook.hash

-- How hot a fireball puff burns `age` seconds in, with `rate` its cooling.
local function fireHeat(age: number, rate: number): number
	return FIRE_HEAT * math.exp(-age * rate)
end
BlastLook.fireHeat = fireHeat

-- 1 while a puff at `heat` burns, falling to 0 as it burns out.
local function burning(heat: number): number
	return smoothstep(heat, BURN_OUT[1], BURN_OUT[2])
end
BlastLook.burning = burning

-- A plain blast's scale from its radius (m): a shell's interception stays a pop, a
-- rocket or a mine a fist of fire no bigger than a tank's own death (`blast_scale`).
function BlastLook.blastScale(size: number): number
	return math.clamp(size / 5.2, 0.55, 1.1)
end

-- A tank death's size by vehicle (damage.rs: Scout 2.6, Heavy 3.6, the rest 3.0); its
-- scale is size / 3 times up to 15% more.
function BlastLook.deathSize(vehicle: string?): number
	return if vehicle == "Scout" then 2.6 elseif vehicle == "Heavy" then 3.6 else 3.0
end

local function linear(hex: number): { number }
	local function channel(shift: number): number
		local c = bit32.extract(hex, shift, 8) / 255
		return if c <= 0.04045 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
	end
	return { channel(16), channel(8), channel(0) }
end
BlastLook.linear = linear

local function scaled(color: { number }, factor: number): { number }
	return { color[1] * factor, color[2] * factor, color[3] * factor }
end
BlastLook.scaled = scaled

-- A linear colour as sRGB channels 0..1, clamped.
function BlastLook.toSrgb(color: { number }): (number, number, number)
	local function channel(c: number): number
		c = math.clamp(c, 0, 1)
		return if c <= 0.0031308 then c * 12.92 else 1.055 * c ^ (1 / 2.4) - 0.055
	end
	return channel(color[1]), channel(color[2]), channel(color[3])
end

-- An HDR colour the way the original's output pass shows it (output.wgsl `filmic`):
-- a filmic curve per channel, mixed FILMIC_HUE_KEEP of the way to the hue-keeping
-- mapping, very hot colours bleaching to white. The curve is ACES's fitted one standing
-- in for the original's tuned curve. Returns linear display RGB.
local FILMIC_HOT = { 1.5, 7.0 }
local FILMIC_HUE_KEEP = 0.4
local function filmicCurve(x: number): number
	return math.min(1, (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14))
end
function BlastLook.toneMap(color: { number }): { number }
	local r, g, b = math.max(color[1], 0), math.max(color[2], 0), math.max(color[3], 0)
	local peak = math.max(r, g, b)
	if peak <= 1e-6 then
		return { 0, 0, 0 }
	end
	local toned = { filmicCurve(r), filmicCurve(g), filmicCurve(b) }
	local tonedPeak = math.max(toned[1], toned[2], toned[3])
	local hot = smoothstep(peak, FILMIC_HOT[1], FILMIC_HOT[2])
	local result = {}
	for i, c in { r, g, b } do
		local kept = tonedPeak * (c / peak + (1 - c / peak) * hot * hot)
		result[i] = toned[i] + (kept - toned[i]) * FILMIC_HUE_KEEP
	end
	return result
end

-- The puff shader's blackbody ramp (puff.wgsl `puff_fire`), linear HDR.
function BlastLook.fireRamp(t: number): { number }
	local function mix(a: { number }, b: { number }, k: number): { number }
		return { a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k }
	end
	local c = mix({ 0.32, 0.04, 0.01 }, { 1.05, 0.11, 0.015 }, smoothstep(t, 0.03, 0.18))
	c = mix(c, { 2.0, 0.42, 0.035 }, smoothstep(t, 0.18, 0.4))
	c = mix(c, { 2.8, 0.95, 0.1 }, smoothstep(t, 0.4, 0.7))
	c = mix(c, { 3.6, 1.85, 0.4 }, smoothstep(t, 0.75, 1.1))
	c = mix(c, { 4.6, 3.3, 1.6 }, smoothstep(t, 1.15, 1.6))
	return c
end

-- A fire puff's temperature over the card: the shader's ranges from the rim to the
-- dense core (heat × 0.14..1.2); a particle carries one colour, this share of its heat,
-- and covers its soot by `fireCover` of it.
BlastLook.FIRE_TEMPERATURE = 0.7
function BlastLook.fireCover(heat: number): number
	return smoothstep(heat * BlastLook.FIRE_TEMPERATURE, 0.05, 0.32)
end

-- puff.wgsl's erosion frays an ageing puff in from its rim, and the baked puff
-- texture (`effects_puff`) is drawn fresh, so a particle shrinks instead: the radius
-- holding half a puff's ink falls to about 1 - 0.85 erosion of a fresh one's (0.49 at
-- erosion 0.6) while the ink left inside it stays as dense (integrated over the
-- shader's noise). Drawn at full size, old billows piled into one heavy dome over a
-- wreck. The share of its size a puff of `erosion` draws at.
local ERODED_REACH = 0.85
function BlastLook.frayed(erosion: number): number
	return 1 - ERODED_REACH * erosion
end

-- The underglow a fire lights the smoke over it with (puff.wgsl), linear HDR.
BlastLook.UNDERGLOW_COLOR = { 1.9, 0.5, 0.07 }

export type Draw = { r: { number }, cos: number, sin: number }

export type Blast = {
	kind: string, -- "Blast", "Tank", "Burnout" or "Barrel"
	scale: number,
	hullScale: number,
	lifetime: number,
	phase: number,
	shape: Shape,
	look: Look,
	tempo: number,
	-- Linear colour of the ground's dust where it went off.
	dust: { number },
	vehicle: boolean,
	phaseCos: number,
	phaseSin: number,
	build: number,
	fireball: { Draw },
	column: { Draw },
	skirt: { Draw },
}

local function draw(r: { number }, angle: number): Draw
	return { r = r, cos = math.cos(angle), sin = math.sin(angle) }
end

-- A blast of `kind` at `scale` with its cosmetic `phase` (0..2π), eruption `shape`
-- (1..4), look `variant` (1..3, tanks and drums) and `tempo`; `dust` is the ground's dust
-- there (linear). Its per-puff hashes and bearings follow from the phase (`BlastDraws`).
function BlastLook.new(
	kind: string,
	scale: number,
	phase: number,
	shape: number,
	variant: number,
	tempo: number,
	dust: { number }
): Blast
	local chosen = BlastLook.SHAPES[shape]
	local blastLook = if kind == "Tank" or kind == "Burnout"
		then BlastLook.TANK_BLASTS[variant]
		elseif kind == "Barrel" then BlastLook.BARREL_BLASTS[variant]
		else BlastLook.BLAST
	local fireball = {}
	for j = 0, BlastLook.FIRE_PUFFS - 1 do
		local r3 = hash(phase * 2.71 + j * 2.239)
		local angle
		if j < chosen.seams then
			local k = (j + 0.5) / chosen.seams - 0.5
			angle = phase + k * chosen.arc + (r3 - 0.5) * chosen.arc / chosen.seams * 0.7
		else
			angle = phase + j * 2.399
		end
		fireball[j + 1] = draw({
			hash(phase * 0.53 + j * 1.371),
			hash(phase * 1.91 + j * 0.713),
			r3,
			hash(phase * 3.17 + j * 0.389),
		}, angle)
	end
	local column = {}
	for j = 0, BlastLook.SMOKE_PUFFS - 1 do
		-- Golden-angle placement keeps the column's billows from lining up.
		column[j + 1] = draw({
			hash(phase * 0.91 + j * 3.137),
			hash(phase * 1.37 + j * 1.618),
			hash(phase * 2.11 + j * 0.433),
		}, phase + j * 2.399)
	end
	local skirt = {}
	for j = 0, BlastLook.SKIRT_PUFFS - 1 do
		local r = {
			hash(phase + j * 1.913),
			hash(phase * 1.7 + j * 0.577),
			hash(phase * 2.3 + j * 2.719),
		}
		-- Uneven gaps and reaches: a burst of billows, not a stamped ring.
		skirt[j + 1] = draw(r, phase + j * 2.399 + (r[2] - 0.5) * 1.1)
	end
	local burnout = kind == "Burnout"
	return {
		kind = kind,
		-- A burnout's fireball, skirt and ring are the hull-held share of a cook-off's;
		-- its flare and exhaust keep the hull's scale.
		scale = if burnout then scale * BlastLook.BURNOUT_FIRE_SCALE else scale,
		hullScale = scale,
		lifetime = if burnout then BlastLook.BURNOUT_LIFETIME else blastLook.lifetime,
		phase = phase,
		shape = chosen,
		look = blastLook,
		tempo = tempo,
		dust = dust,
		vehicle = kind == "Tank" or burnout,
		phaseCos = math.cos(phase),
		phaseSin = math.sin(phase),
		build = hash(phase * 4.13 + 0.37),
		fireball = fireball,
		column = column,
		skirt = skirt,
	}
end

-- One puff at a moment: its offset from the blast's foot (m; y over the ground), its
-- radius (m), opacity, heat (0 for smoke and dust), the colour of its smoke or dust
-- (linear) and the fire's glow on its underside (0..1).
export type Puff = {
	x: number,
	y: number,
	z: number,
	size: number,
	opacity: number,
	heat: number,
	color: { number },
	underglow: number,
	-- How far the puff has frayed in from its rim (puff.wgsl's erosion, 0..1).
	erosion: number,
}

local function isLick(j: number): boolean
	return j > BlastLook.FIRE_PUFFS - BlastLook.FIRE_LICKS
end

-- When (blast seconds) a puff starts and how long it lasts, by group and index (1..).
function BlastLook.span(b: Blast, group: string, j: number): (number, number)
	local jf = j - 1
	if group == "fireball" then
		local r = b.fireball[j].r
		local late = if jf < b.shape.lateFrom
			then 0
			else b.shape.late * (if b.vehicle then HULL_LATE else 1)
		-- Once its soot has thinned to nothing the lobe is spent; a lick leaves little.
		local soot = if isLick(j)
			then LICK_SOOT
			else (if b.vehicle then HULL_SOOT else GROUND_SOOT)[2] + 0.7 * r[3]
		return r[1] * 0.035 + late, b.look.fireLife * 0.5 + soot
	elseif group == "column" then
		local r = b.column[j].r
		local born = 0.085 + jf * 0.05 + r[1] * 0.04
		-- By 85% of its life the billow has thinned to nothing.
		return born, (b.look.lifetime - born) * 0.85
	elseif group == "skirt" then
		local r = b.skirt[j].r
		return r[1] * 0.07, 1.1 + 0.8 * r[3]
	elseif group == "billow" then
		local born = 0.02 + jf * 0.05
		return born, BlastLook.BURNOUT_LIFETIME - 0.3 - born
	elseif group == "exhaust" then
		local born = jf * 0.18
		return born, BlastLook.BURNOUT_LIFETIME - born
	else
		-- A turret jet's gout burns out as its heat falls to BURN_OUT's foot.
		return 0.05 + jf * 0.07, math.log(FIRE_HEAT / BURN_OUT[1]) / (4.5 + jf * 0.8)
	end
end

-- A moving emitter only needs x, y and z at the puff's age. The full samplers
-- also use these trajectories when baking the size and colour sequences once.
export type Motion = (Blast, number, number) -> (number, number, number, ...number)

-- The fireball (`fireball`): lobes of white-hot fire burst out of the source within a
-- few frames and fly out and up; each cools from its rim through orange and deep red
-- into the soot it carries, which climbs on its own heat at its own rate, swells, pales
-- and thins on the wind. `t` is blast time (age × tempo).
local function lobeMotion(b: Blast, j: number, age: number)
	local s = b.scale
	local shape = b.shape
	local blastLook = b.look
	local source, seamHeight, hatchHeight, spread, lobe, column
	if b.vehicle then
		source, seamHeight, hatchHeight = HULL_SEAMS, HULL_SEAM_HEIGHT, HULL_HATCH_HEIGHT
		spread, lobe, column = 1.0, 1.0, shape.column * HULL_COLUMN
	else
		source, seamHeight, hatchHeight = GROUND_SEAMS, GROUND_SEAM_HEIGHT, GROUND_HATCH_HEIGHT
		spread, lobe, column = GROUND_LOBES[1], GROUND_LOBES[2], shape.column * GROUND_COLUMN
	end
	-- Every blast its own build: some squat and wide, some tall and narrow.
	spread *= 0.78 + 0.44 * b.build
	column *= 1.15 - 0.4 * b.build
	local d = b.fireball[j]
	local r1, r2, r3 = d.r[1], d.r[2], d.r[3]
	local seam = j - 1 < shape.seams
	-- Most of the way out within a tenth of a second.
	local out = settle(age, 22 + 10 * r2)
	local reach, height, size
	if seam then
		local least, span = 0.26, 0.46
		if b.vehicle then
			least, span = HULL_ROLL[1], HULL_ROLL[2]
		end
		reach = source + (least + span * r3) * shape.reach * blastLook.fireSpread * spread * out
		height = seamHeight + 0.3 * r2 + 1.0 * shape.rise * out
		-- A few big lobes among smaller ones, all wide enough to meet their neighbours:
		-- one rolling fireball, not a ring of pops.
		size = 0.24 + (0.53 + 0.7 * r1 * r1) * out
		if b.vehicle then
			size *= 1.32 - HULL_ROLL_TAPER * r3
		end
	elseif isLick(j) then
		-- Still climbing when the ball has stopped growing, and thinning out.
		reach = 0.2 + (0.4 + 0.9 * r3) * out
		height = hatchHeight
			+ 0.35 * column * out
			+ (LICK_CLIMB[1] + LICK_CLIMB[2] * r2) * settle(age, 2.6) / 2.6
		size = 0.16 + (0.3 + 0.32 * r1) * out
	else
		reach = 0.1 + 0.5 * r3 * out
		height = hatchHeight + column * (1 + 1.3 * r3) * settle(age, 6 + 3 * r2)
		size = 0.2 + (0.44 + 0.62 * r1 * r1) * out
	end
	local sootAge = math.max(age - blastLook.fireLife * 0.5, 0)
	local buoyancy = SOOT_BUOYANCY * (0.55 + 0.9 * r2)
	local climb = 0.5 * buoyancy * sootAge * sootAge
	local lift = (height + blastLook.fireRise * age * 0.6) * s + climb * math.sqrt(s)
	reach = (reach + 0.35 * sootAge) * s
	local carry = sootAge * sootAge * 0.5
	local wind = BlastLook.WIND
	return d.cos * reach + b.phaseCos * age * blastLook.drift * 0.5 + wind[1] * carry,
		lift,
		d.sin * reach + b.phaseSin * age * blastLook.drift * 0.5 + wind[2] * carry,
		size * lobe,
		sootAge
end

function BlastLook.lobe(b: Blast, j: number, t: number): Puff?
	local born, life = BlastLook.span(b, "fireball", j)
	local age = t - born
	if age <= 0 or age >= life then
		return nil
	end
	local x, y, z, size, sootAge = lobeMotion(b, j, age)
	local s, blastLook = b.scale, b.look
	local r = b.fireball[j].r
	-- White-hot for the flash's first frames, then the lobe's own cooling.
	-- A vehicle's rim turns to soot first, so its ball blackens from outside in.
	local rim = if b.vehicle and j <= b.shape.seams then RIM_COOLING * r[3] else 0
	local flash = if j > b.shape.lateFrom then 0.4 * FLASH_HEAT else FLASH_HEAT
	local heat = fireHeat(age, COOLING / blastLook.fireLife * (0.72 + 0.6 * r[4] + rim))
		+ flash * math.exp(-age / FLASH_HEAT_SECONDS)
	local fire = burning(heat)
	-- The burning part shrinks back a little as it cools; the soot keeps spreading.
	size = size * (0.84 + 0.16 * fire) * s * blastLook.fireSize * b.shape.size
		+ (0.29 + 0.26 * r[2]) * sootAge * math.sqrt(s)
	local pale = smoothstep(sootAge, 0.1, 0.1 + SOOT_SECONDS)
	-- Fire is dense; its soot is a veil that thins as it climbs and spreads.
	local soot = if b.vehicle then HULL_SOOT else GROUND_SOOT
	local veil = soot[1] + (0.98 - soot[1]) * fire
	local gone = 1 - smoothstep(sootAge, 0.2, soot[2] + 0.7 * r[3])
	return {
		x = x,
		y = y,
		z = z,
		size = size,
		opacity = math.min(age / 0.015, 1) * veil * gone,
		heat = heat,
		color = scaled(linear(blastLook.smoke), 0.42 + 0.75 * pale),
		underglow = math.min(heat / 0.45, 1) * 0.85,
		erosion = math.max(smoothstep(sootAge, 0, 1.4 + 0.6 * r[3]) * 0.85, 0.25 * (1 - fire)),
	}
end

-- The smoke rolling off the top of the fireball (`column`): puffs born small just above
-- the fire that rise on its heat, swell, thin out and drift on the wind, their
-- undersides lit by the fire while it burns.
local function columnMotion(b: Blast, j: number, age: number)
	local s = b.scale
	local blastLook = b.look
	local d = b.column[j]
	local r1, r2, r3 = d.r[1], d.r[2], d.r[3]
	local spread = (0.25 + 0.95 * settle(age, 1.6)) * s * (0.55 + 0.6 * r3)
	local rise = blastLook.smokeRise * math.sqrt(s) * (0.7 + 0.5 * r2)
	local y = (1.3 + 0.5 * r1) * s
		+ rise * settle(age, 0.8) / 0.8
		+ 0.5 * SOOT_BUOYANCY * 0.5 * age * age
	local carry = age * (0.6 + 0.3 * y)
	local wind = BlastLook.WIND
	return d.cos * spread + wind[1] * carry + b.phaseCos * age * blastLook.drift * 0.4,
		y,
		d.sin * spread + wind[2] * carry + b.phaseSin * age * blastLook.drift * 0.4
end

function BlastLook.column(b: Blast, j: number, t: number): Puff?
	local born, ends = BlastLook.span(b, "column", j)
	local age = t - born
	if age <= 0 or age >= ends then
		return nil
	end
	local x, y, z = columnMotion(b, j, age)
	local s, blastLook = b.scale, b.look
	local fire = burning(fireHeat(t, COOLING / blastLook.fireLife))
	-- The burning hull goes on lighting the column's foot after the fireball.
	if b.kind == "Tank" then
		fire = math.max(fire, COLUMN_EMBERS * (1 - smoothstep(t, 0.8, 2.6)))
	end
	local life = blastLook.lifetime - born
	local d = b.column[j]
	local r2, r3 = d.r[2], d.r[3]
	local sunward = SUNWARD[1] * d.cos + SUNWARD[2] * d.sin
	local size = (0.55 + 1.25 * math.sqrt(age)) * s * blastLook.smokeSize * (0.8 + 0.4 * r2)
	-- The same smoke spread over a bigger billow is thinner.
	local thin = math.clamp(1.15 * s * blastLook.smokeSize / size, 0.3, 1) ^ 0.8
	return {
		x = x,
		y = y,
		z = z,
		size = size,
		-- Thinning as it climbs, so the column frays out overhead.
		opacity = math.min(age / 0.2, 1)
			* COLUMN_DENSITY
			* thin
			* (COLUMN_FOOT + (1 - COLUMN_FOOT) * smoothstep(y, 1.6 * s, 3.4 * s))
			* (1 - 0.55 * smoothstep(y, 2.5 * s, 7.5 * s))
			* (1 - smoothstep(age, life * 0.3, life * 0.85)),
		heat = 0,
		-- It leaves the fire black with soot and pales as it spreads.
		color = scaled(
			linear(blastLook.smoke),
			(0.85 + 0.2 * r3)
				* (0.5 + 0.5 * smoothstep(age, 0.1, 1.1))
				* (1 + SUNWARD_SHADE * sunward)
		),
		underglow = fire * (1 - smoothstep(age, 0.3, 1.5)),
		erosion = smoothstep(age, life * 0.25, life) * 0.85,
	}
end

-- The ground's dust racing out low from under the blast (`skirt`): billows of different
-- sizes and timing that roll out, spread and thin away.
local function skirtMotion(b: Blast, j: number, age: number)
	local s = b.scale
	local d = b.skirt[j]
	local r1, r2, r3 = d.r[1], d.r[2], d.r[3]
	local reach = (0.9 + (1.9 + 2.4 * r3) * settle(age, 3 + 3 * r2)) * s
	local size = (0.5 + 0.3 * r1 + (0.75 + 0.5 * r2) * math.sqrt(age)) * s
	local wind = BlastLook.WIND
	return d.cos * reach + wind[1] * age * 0.9,
		0.1 * s + size * 0.15,
		d.sin * reach + wind[2] * age * 0.9,
		size
end

function BlastLook.skirt(b: Blast, j: number, t: number): Puff?
	local born, ends = BlastLook.span(b, "skirt", j)
	local age = t - born
	if age <= 0 or age >= ends then
		return nil
	end
	local x, y, z, size = skirtMotion(b, j, age)
	local s = b.scale
	local r2, r3 = b.skirt[j].r[2], b.skirt[j].r[3]
	return {
		x = x,
		y = y,
		z = z,
		size = size,
		opacity = math.min(age / 0.05, 1)
			* (0.2 + 0.14 * r3)
			* (1 - smoothstep(age, 0.25, ends))
			* math.clamp(0.9 * s / size, 0.35, 1),
		heat = 0,
		color = scaled(b.dust, 0.8 + 0.25 * r2),
		underglow = 0,
		erosion = smoothstep(age, 0.2, ends) * 0.55,
	}
end

-- A tank's ammunition cooking off (`turret_jet`): gouts of fire shooting up from the
-- turret ring, each leaning its own way and burning out as it climbs.
local function jetMotion(b: Blast, j: number, age: number)
	local s = b.scale
	local jf = j - 1
	local r1 = hash(b.phase * 1.21 + jf * 0.917)
	local r2 = hash(b.phase * 0.67 + jf * 1.733)
	local lean = b.phase + jf * 2.399
	local off = (0.15 + 0.55 * r1) * math.min(jf, 1)
	local wind = BlastLook.WIND
	return math.cos(lean) * off + wind[1] * age * 0.6,
		(1.2 + (3.2 + 3 * r2) * settle(age, 3) * (1 - 0.22 * jf)) * s,
		math.sin(lean) * off + wind[2] * age * 0.6,
		r1,
		r2
end

function BlastLook.jet(b: Blast, j: number, t: number): Puff?
	local born, ends = BlastLook.span(b, "jet", j)
	local age = t - born
	if age <= 0 or age >= ends then
		return nil
	end
	local x, y, z, r1, r2 = jetMotion(b, j, age)
	local s, jf = b.scale, j - 1
	local heat = fireHeat(age, 4.5 + jf * 0.8)
	return {
		x = x,
		y = y,
		z = z,
		size = (0.4 + 0.35 * r1 + (0.6 + 0.5 * r2) * math.sqrt(age)) * s,
		opacity = math.min(age / 0.04, 1) * 0.95 * burning(heat),
		heat = heat,
		color = scaled(linear(b.look.smoke), 0.7),
		underglow = 0,
		erosion = (1 - smoothstep(heat, 0.3, 1.2)) * 0.8,
	}
end

-- A burnout's billows (`burnout_flare`): gouts of fire and black smoke rolling up off
-- the hull, much smaller than a cook-off's fireball, each burning out on its own.
local function billowMotion(b: Blast, j: number, age: number)
	local s = b.hullScale
	local jf = j - 1
	local angle = b.phase + jf * 2.399
	local reach = (0.3 + 0.5 * settle(age, 6)) * s
	local wind = BlastLook.WIND
	return math.cos(angle) * reach + wind[1] * age * 0.5,
		(1.0 + 2.2 * settle(age, 2.5) + 0.3 * jf) * s,
		math.sin(angle) * reach + wind[2] * age * 0.5
end

function BlastLook.billow(b: Blast, j: number, t: number): Puff?
	local born, life = BlastLook.span(b, "billow", j)
	local age = t - born
	if age <= 0 or age >= life then
		return nil
	end
	local x, y, z = billowMotion(b, j, age)
	local s, jf = b.hullScale, j - 1
	local heat = fireHeat(age, 4.2 + jf * 0.6)
	return {
		x = x,
		y = y,
		z = z,
		size = (0.75 + 0.9 * math.sqrt(age)) * s,
		opacity = math.min(age / 0.03, 1)
			* 0.9
			* (1 - smoothstep(age, 0.6, BlastLook.BURNOUT_LIFETIME - 0.3)),
		heat = heat,
		color = scaled(linear(TANK_SMOKE), 0.6),
		underglow = math.min(heat / 0.45, 1) * 0.8,
		erosion = smoothstep(age, 0.4, BlastLook.BURNOUT_LIFETIME) * 0.8,
	}
end

-- A burnout's thin exhaust-like smoke rising off the hull after its billows
-- (`burnout`), its underside lit a moment by the fire inside.
local function exhaustMotion(b: Blast, j: number, age: number)
	local s = b.hullScale
	local jf = j - 1
	local wind = BlastLook.WIND
	return wind[1] * age * 0.6, (1.1 + jf * 0.3 + age * 0.85) * s, wind[2] * age * 0.6
end

function BlastLook.exhaust(b: Blast, j: number, t: number): Puff?
	if j > BlastLook.EXHAUST_PUFFS then
		return nil
	end
	local born, life = BlastLook.span(b, "exhaust", j)
	local age = t - born
	if age <= 0 or age >= life then
		return nil
	end
	local x, y, z = exhaustMotion(b, j, age)
	local s = b.hullScale
	return {
		x = x,
		y = y,
		z = z,
		size = (0.4 + math.sqrt(age) * 0.5) * s,
		opacity = math.min(age * 7, 1) * (1 - smoothstep(t, 1.5, 2.7)) * 0.6,
		heat = 0,
		color = linear(TANK_SMOKE),
		underglow = 0.6 * math.exp(-age * 3),
		erosion = smoothstep(t, 1.0, 2.7) * 0.8,
	}
end

BlastLook.motion = {
	fireball = lobeMotion,
	column = columnMotion,
	skirt = skirtMotion,
	jet = jetMotion,
	billow = billowMotion,
	exhaust = exhaustMotion,
} :: { [string]: Motion }

-- Sparks a fiery blast throws (sparks.rs `Burst`): count, speed (m/s), life (s), width
-- (m), HDR colour, fall (m/s², negative rises), drag (1/s), scatter radius (m), the
-- seconds they leave over, and the height (m) they leave from. Hot sparks streak out
-- and arc down, cooling to deep red; embers ride the fire's heat up, flickering.
export type Burst = {
	count: number,
	speed: { number },
	life: { number },
	width: number,
	color: { number },
	gravity: number,
	drag: number,
	scatter: number,
	stagger: number,
	height: number,
}
BlastLook.BLAST_SPARKS = {
	count = 20,
	speed = { 6, 22 },
	life = { 0.35, 1.2 },
	width = 0.12,
	color = { 3.4, 1.15, 0.2 },
	gravity = 14,
	drag = 1.5,
	scatter = 0.9,
	stagger = 0.14,
	height = 0.9,
} :: Burst
BlastLook.EMBERS = {
	count = 14,
	speed = { 1.2, 4.5 },
	life = { 0.9, 2.0 },
	width = 0.08,
	color = { 3.6, 0.95, 0.14 },
	gravity = -1.8,
	drag = 2.2,
	scatter = 0.6,
	stagger = 0.3,
	height = 1.3,
} :: Burst
-- How many of each a blast kind throws (`sparks_for`): a kill's are the most, a
-- burnout's few.
BlastLook.SPARK_COUNTS = { Tank = 40, Burnout = 6 }
BlastLook.EMBER_COUNTS = { Tank = 22, Burnout = 5 }

-- A blast's sparks fly faster the bigger it is (`sparks_for`): their speed's factor
-- for a blast of `size` (m).
function BlastLook.sparkSpeed(size: number): number
	return math.clamp(size / 4.5, 0.7, 1.25)
end

-- Clods of the ground a fiery blast throws up and out, and the torn hull plate a kill
-- scatters round its wreck (particles.rs `clods`, `scrap`): counts, lives (s, least
-- and spread), sizes (m), the scrap's scorched steel (sRGB) and how long the hot ones
-- glow (s). They fall at PIECE_GRAVITY, bounce off the ground keeping CLOD_BOUNCE of
-- their fall and CLOD_SLIDE of their slide, slide to a stop at SLIDE_DRAG (1/s), and
-- shrink away over their last CLOD_SHRINK of life.
BlastLook.CLODS = 14
BlastLook.CLOD_LIFE = { 5, 3 }
BlastLook.CLOD_SIZE = { 0.1, 0.2 }
BlastLook.CLOD_HOT = 0.4
BlastLook.SCRAP = 10
BlastLook.SCRAP_LIFE = { 16, 8 }
BlastLook.SCRAP_SIZE = { 0.1, 0.18 }
BlastLook.SCRAP_HOT = 0.3
BlastLook.SCRAP_COLORS = { 0x55534d, 0x6a5444, 0x45433f }
BlastLook.CLOD_GLOW = { 2.2, 0.62, 0.09 }
BlastLook.PIECE_GRAVITY = 15
BlastLook.CLOD_BOUNCE = 0.32
BlastLook.CLOD_SLIDE = 0.55
BlastLook.SLIDE_DRAG = 18
BlastLook.CLOD_SHRINK = 0.2
-- A clod's and a plate's shape (times its size), and how high over the ground (times
-- its size) its middle lies when it rests.
BlastLook.CHIP_STRETCH = { 1.0, 0.62, 0.84 }
BlastLook.PLATE_STRETCH = { 1.5, 0.26, 1.05 }
BlastLook.CHIP_REST = 0.55
BlastLook.PLATE_REST = 0.26

-- The clods each ground throws (ground.rs `Soil`, sRGB), by the dust it raises.
local CLOD_COLORS = {
	[0xc29a6b] = { 0x6b4a2c, 0x8a6440, 0x4d3520 },
	[0x77706a] = { 0x4a3a26, 0x3f5a26, 0x5c4a30 },
	[0xa9a7a0] = { 0x7d7b76, 0x5e5c58, 0x9a978f },
	[0xd4a07a] = { 0xa86a48, 0xc68a60, 0x80503a },
}
function BlastLook.clodColors(dust: number): { number }
	return CLOD_COLORS[dust] or CLOD_COLORS[BlastLook.MEADOW_DUST]
end

-- The dust ring's radius (m) `t` seconds in and how strongly it shows (blast_ring.wgsl
-- kind 0's fade), or nil once it is gone.
function BlastLook.ring(b: Blast, t: number): (number?, number)
	if t >= BlastLook.RING_SECONDS or t < 0 then
		return nil, 0
	end
	local radius = (BlastLook.RING_START + BlastLook.RING_SPREAD * settle(t, 5)) * b.scale
	return radius, smoothstep(t, 0, 0.05) * (1 - smoothstep(t, 0.1, 0.7))
end

-- The shockwave's radius (m) and strength `t` seconds in, or nil once it is gone; and
-- how hot (0..1) its front still glows.
function BlastLook.shock(b: Blast, t: number): (number?, number, number)
	if t >= BlastLook.SHOCK_SECONDS or t < 0 then
		return nil, 0, 0
	end
	local radius = (BlastLook.SHOCK_START + BlastLook.SHOCK_SPREAD * settle(t, 7)) * b.scale
	local strength = (1 - t / BlastLook.SHOCK_SECONDS) ^ 2
	return radius, strength, 1 - smoothstep(t, 0, 0.07)
end

-- How brightly the blast lights its surroundings `t` seconds in (`fire_light`): the
-- flash's spike, then the flickering fireball until it burns out.
function BlastLook.fireLight(b: Blast, t: number): number
	local flash = math.exp(-t * BLAST_FLASH_DECAY)
	local fire = burning(fireHeat(t, COOLING / b.look.fireLife))
	local flicker = BLAST_FIRE_LIGHT_MEAN
		+ BLAST_FIRE_LIGHT_WAVER * math.sin(t * 37 + b.phase * 5) * math.sin(t * 23 + b.phase)
	return BLAST_FLASH * flash + 0.6 * fire * flicker
end

-- The blast's light: intensity and height (m) over its foot (`lights`).
function BlastLook.light(b: Blast, t: number): (number, number)
	local s = b.scale
	return BlastLook.BLAST_LIGHT * s * BlastLook.fireLight(b, t),
		BlastLook.LIGHT_HEIGHT * s + BlastLook.LIGHT_LIFT
end

-- How strongly a scorch shows at `age` (`scorch_decals`: it appears within 0.08 s and
-- fades over the last 45% of its life), and how hot its embers still glow (the
-- shader's `cool`, e^(-age/1.8), plus the smoulder that lingers to 14 s).
function BlastLook.scorch(age: number): (number, number)
	local lifetime = BlastLook.SCORCH_LIFETIME
	if age >= lifetime then
		return 0, 0
	end
	local strength = (1 - smoothstep(age, lifetime * BlastLook.SCORCH_FADE_FROM, lifetime))
		* smoothstep(age, 0, 0.08)
	local embers = math.exp(-age / 1.8) + 0.14 * (1 - smoothstep(age, 4, 14))
	return strength, math.min(embers, 1)
end

-- What each map's ground throws up (ground.rs `Soil` dust, sRGB): a village lane's
-- brown dirt, its meadows' dark earth, the harbor's grey concrete grit, the quarry's
-- pale sand. Senda's paving throws concrete grit, its lawns earth.
-- Hung in the air a blast's dust greys and darkens (`blast_dust`): the lanes' ochre at
-- full strength read as mustard clouds.
local LIFTED_MUTING = 0.35
local LIFTED_SHADE = 0.82
function BlastLook.lifted(dust: { number }): { number }
	local grey = 0.2126 * dust[1] + 0.7152 * dust[2] + 0.0722 * dust[3]
	local lifted = {}
	for i, c in dust do
		lifted[i] = (c + (grey - c) * LIFTED_MUTING) * LIFTED_SHADE
	end
	return lifted
end

BlastLook.LANE_DUST = 0xc29a6b
BlastLook.MEADOW_DUST = 0x77706a
BlastLook.CONCRETE_DUST = 0xa9a7a0
BlastLook.SAND_DUST = 0xd4a07a

-- The Pine Village road strips (village_roads.rs): centre, width along x, depth along z.
local ARENA = 60
local ROAD_SHOULDER = 0.7
local VILLAGE_ROADS = {
	{ x = -52, z = 0, w = 10, d = ARENA * 2 - 2 },
	{ x = 0, z = 0, w = 18, d = ARENA * 2 - 2 },
	{ x = 52, z = 0, w = 10, d = ARENA * 2 - 2 },
	{ x = 0, z = -38, w = ARENA * 2 - 2, d = 8 },
	{ x = 0, z = 0, w = ARENA * 2 - 2, d = 12 },
	{ x = 0, z = 38, w = ARENA * 2 - 2, d = 8 },
}

-- Whether (x, z) lies on a village road's solid dirt, inside its frayed shoulder
-- (`is_village_dirt`).
function BlastLook.villageDirt(x: number, z: number): boolean
	for _, road in VILLAGE_ROADS do
		if
			math.abs(x - road.x) <= road.w / 2 - ROAD_SHOULDER
			and math.abs(z - road.z) <= road.d / 2 - ROAD_SHOULDER
		then
			return true
		end
	end
	return false
end

local function segmentDistance(px: number, pz: number, a: { number }, b: { number }): number
	local ex, ez = b[1] - a[1], b[2] - a[2]
	local length2 = ex * ex + ez * ez
	local t = if length2 > 0
		then math.clamp(((px - a[1]) * ex + (pz - a[2]) * ez) / length2, 0, 1)
		else 0
	local dx, dz = px - a[1] - t * ex, pz - a[2] - t * ez
	return math.sqrt(dx * dx + dz * dz)
end

-- Whether world point (x, z) lies on Senda's paving: a street with its parkways and
-- sidewalks, or a cul-de-sac (senda_layout.rs `is_senda_paved`), from the exported
-- street lines (`streets` and `culDeSacs` of NeighborhoodData).
function BlastLook.sendaPaved(data: any, x: number, z: number): boolean
	for _, street in data.streets do
		local margin = street.half
			+ math.max(
				street.left.parkway + street.left.walk,
				street.right.parkway + street.right.walk
			)
		local points = street.points
		for i = 1, #points - 1 do
			if segmentDistance(x, z, points[i], points[i + 1]) < margin then
				return true
			end
		end
	end
	for _, circle in data.culDeSacs do
		local dx, dz = x - circle.x, z - circle.z
		if dx * dx + dz * dz < circle.radius * circle.radius then
			return true
		end
	end
	return false
end

-- The dust (sRGB hex) the ground of map `mapId` throws at world point (x, z) metres
-- (`Ground::from_theme` and `soil`: every map but the harbor, quarry and Senda takes
-- the village's, extra levels included). `senda` is NeighborhoodData, if loaded.
function BlastLook.groundDust(mapId: string, x: number, z: number, senda: any?): number
	if mapId == "Harbor" then
		return BlastLook.CONCRETE_DUST
	elseif mapId == "Quarry" then
		return BlastLook.SAND_DUST
	elseif mapId == "Neighborhood" then
		return if senda and BlastLook.sendaPaved(senda, x, z)
			then BlastLook.CONCRETE_DUST
			else BlastLook.MEADOW_DUST
	end
	return if BlastLook.villageDirt(x, z) then BlastLook.LANE_DUST else BlastLook.MEADOW_DUST
end

return BlastLook
