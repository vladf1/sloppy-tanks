-- Fiery blasts (rockets, mines, drums, intercepted shells) and tank deaths, ported from
-- crates/render's effects/explosions.rs; BlastLook.luau holds the rules and numbers. A
-- white flash core and orange bloom, a fireball of lobes that burst out, cool from
-- white through orange into soot and climb away on their own heat, smoke rolling up off
-- its top, the ground's dust racing out low, a hot shockwave and a dusty ring over the
-- ground, a scorch that cools and fades over 45 s, and the blast's light on everything
-- round it. A tank's death adds its ammunition cooking off up the turret ring.
--
-- The original rebuilds every puff each frame from its analytic path; here each puff is
-- one particle, the exporter's bake of the puff shader for smoke (`effects_puff`),
-- emitted when the puff is born and locked to
-- a tiny invisible part of its own that the blast moves along that same path every
-- frame (a locked particle follows its emitter's part, not an attachment's offset, so
-- each puff needs its own part), its size, density and colour over its life sampled
-- from the same functions into its emitter's sequences. Decals on flat parts, one part
-- per layer, stand in for the ground decals. Blasts are pooled (at most
-- MAX_EXPLOSIONS rigs, the oldest reused) and so are scorches (MAX_SCORCHES); a new
-- round clears them. No camera shake or pause anywhere here.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BlastLook = require(Shared.BlastLook)
local Config = require(Shared.Config)
local ImageAssets = require(Shared.ImageAssets) :: { [string]: { id: number, hash: string } }
local PerfTier = require(Shared.PerfTier)
local Relief = require(Shared.Relief)

local BlastDebris = require(script.Parent.BlastDebris)
local GroundHeight = require(script.Parent.GroundHeight)

local M = Config.M
local Blasts = {}

-- Roblox's own soft cloud (alpha up to about 0.33, lumpy) for smoke and dust, its soft
-- round glow (alpha 0.86 at its heart, gone by 0.6 of its half-width) for flashes, sparks
-- and the scorch's charred heart, and its soft ring for the ground rings.
local SMOKE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
-- A blast's soot puffs: puff.wgsl baked by the exporter (puffs.rs), four lumpy,
-- sun-lit billows in a 2 × 2 atlas, opaque at their hearts. Soft round cloud particles
-- stacked into one smooth, evenly shaded disc where the original's puffs pile up as
-- separate cauliflower lumps.
local PUFF_IMAGE = ImageAssets.effects_puff
local PUFF_TEXTURE = if PUFF_IMAGE then `rbxassetid://{PUFF_IMAGE.id}` else SMOKE_TEXTURE
local GLOW_TEXTURE = "rbxasset://textures/particles/explosion01_implosion_main.dds"
local RING_TEXTURE = "rbxasset://textures/particles/explosion01_shockwave_main.dds"
-- Fire lobes are Roblox's lumpy fireball: dense (alpha 0.65 over its heart), orange with
-- darker curls, so a lobe reads as burning gas with an edge rather than a soft glow. Its
-- own orange takes the fire ramp's tint, and BRIGHTNESS lifts a hot lobe's heart to the
-- original's yellow-white.
local FIRE_TEXTURE = "rbxasset://textures/particles/explosion01_core_main.dds"
local FIRE_ALPHA = 0.65
-- With the baked puff, fire lobes draw on it too, as the shader burns its fire in the
-- same lumpy ball: its sunlit lumps and shaded folds become the bright billows and
-- dark creases that split a fireball into lobes, where Roblox's fireball texture ran
-- them together into one blob. The fire burns hottest at the ball's core and cools
-- out to its rim, so it fills FIRE_CARD of the card; at 0.65 the young lobes still
-- merged into one ball half again as wide as the original's cluster, and at 0.5 a
-- fireball 0.1 s old (in captures that land on time) still burned over three times
-- the original's area.
local FIRE_CARD = 0.46
-- How much of the soot a lobe's fire hides: the original's young lobes show dark
-- creases of soot between them, where hiding it all left one even orange mass.
local FIRE_HIDES_SOOT = 0.75
-- The shader grades a lobe from a yellow-white heart to its orange rim; a particle is
-- one colour, so a hot lobe carries a second, small one at its heart: CORE_CARD of the
-- puff, the ramp at CORE_GLOW[1] + CORE_GLOW[2] × heat, showing from heat CORE_HEAT[1]
-- to fully at [2]. Without it the young fireball read as flat mustard lumps with no
-- hot centre.
local CORE_CARD = 0.3
local CORE_GLOW = { 0.45, 0.35 }
local CORE_HEAT = { 0.5, 1.1 }
local CORE_LIGHT_EMISSION = 0.5
local CORE_Z_OFFSET = 0.35
-- The shader's fire reaches out toward the rim the hotter the puff: a young lobe burns
-- through most of its ball, merging with its neighbours into one fireball, and its fire
-- draws back to FIRE_CARD of it as it cools (heat FIRE_FILL_HEAT[2] down to [1]). At
-- FIRE_CARD throughout, the fireball 0.1 s old was a ring of separate puffs round the
-- hull.
local FIRE_YOUNG_CARD = 0.6
local FIRE_FILL_HEAT = { 0.5, 1.3 }
-- On the baked puff the fire draws at its colour: brighter, its red clipped while its
-- green climbed, and every lobe turned yellow.
local FIRE_BRIGHTNESS = if PUFF_IMAGE then 1 else 3
-- The textures' densest alpha, which a fully opaque particle or decal shows.
local SMOKE_ALPHA = 0.33
-- The puff texture's density: the shader's own, opaque at a billow's heart, thinning
-- through its lumps to its rim (the cloud texture stood in with 0.25).
local PUFF_ALPHA = if PUFF_IMAGE then 1 else 0.25
-- The share of a puff's opacity it shows, by slot group: the baked billow carries the
-- shader's thinning to its rim, so soot shows its own opacity; the ground's dust
-- skirt stays thinner, low and wide, where it read as a flat tan disc.
local PUFF_FILL = if PUFF_IMAGE
	then { fireball = 1, column = 1.5, jet = 0.9, skirt = 0.5, billow = 0.8 }
	else { fireball = 1.3, column = 1.3, jet = 0.8, skirt = 0.3, billow = 0.55 }
-- How much the sun lights smoke: fully lit, the village's warm light turned the
-- original's grey soot beige; part-lit it keeps its grey and still shades.
local SMOKE_LIGHT_INFLUENCE = 0.5
local GLOW_ALPHA = 0.86
local RING_ALPHA = 0.34
-- Smoke and dust puffs emit this many overlapping particles, turned at random, so a
-- billow reaches the original's density (1 - (1 - 0.33)⁴ = 0.8 at most) and its lumps
-- differ from its neighbour's.
local SMOKE_LAYERS = if PUFF_IMAGE then 1 else 4
-- The baked puff's lighting comes from above, so its particles turn only a little;
-- each takes one of the atlas's four billows at random, held for its life.
local PUFF_TURN = 12
-- A puff of radius r fills to its rim at about 0.87 r (the puff shader's rim); the
-- cloud texture's density reaches 0.75 of its half-width. A fire lobe draws 0.7 as wide
-- as the puff: the fireball texture's soft edge stands in for the puff's rim, and
-- wider its lobes ran together into one blob.
local PUFF_RIM = 0.87
local SMOKE_REACH = 0.75
local FIRE_REACH = 1.4
-- Roblox draws a particle this many times wider than its Size (measured: a Size 10
-- square spans 12.2 studs beside a 10-stud part); every size here is the drawn one.
local PARTICLE_SPAN = 1.22
-- A glow sprite's particle is as wide as the sprite: the glow texture's falloff stands
-- in for the sprite's own.
local GLOW_SPREAD = 1 / PARTICLE_SPAN
-- The ring texture is densest this share of its half-width out (measured).
local RING_TEXTURE_PEAK = 0.43
-- Particles are locked to their puffs' parts, which the blast moves; puffs turn this
-- slowly (degrees/s): smoke drifts and rises, it never trembles.
local PUFF_SPIN = 8
-- A puff's part (studs): small enough that the emitter's box emits at its centre.
local PUFF_PART_SIZE = 0.05
-- Fire draws over the soot it turns into, unlit, with a little glow. Each overlapping
-- lobe adds its glow, so at 0.3 a merged young fireball summed to yellow-white.
local FIRE_Z_OFFSET = 0.3
local FIRE_LIGHT_EMISSION = 0.1
-- The shares of a puff's life its sequences are sampled at: dense early, where the fire
-- burns out within a few tenths of a second. 9 squared samples match the curve smoothly
-- with 36% fewer keypoint allocations per blast.
local KEY_COUNT = 9
local KEYS = table.create(KEY_COUNT)
for i = 0, KEY_COUNT - 1 do
	KEYS[i + 1] = (i / (KEY_COUNT - 1)) ^ 2
end
-- Roblox's PointLight has no physical units, and its falloff keeps far more of its
-- strength out toward its range than the original's pool (1/d^1.44, eased toward a
-- ceiling and dimmed on sunlit faces, which falls to about a third of its strength
-- beside the blast 9 m out and an eighth by 12 m): at 2/13 per unit (WreckFires' 2 for
-- 13) a rocket's flash (Brightness about 3.2, 45 studs) lit a cottage roof 30 studs off
-- bright orange. A rocket's flash now peaks near 0.8 and its fire near 0.4 (a tank's
-- death about 1.4 and 0.7), against a sun of about 2.5, and the light ends 10.5 m out,
-- where the original's pool on the ground has faded to a quarter.
local LIGHT_PER_INTENSITY = 1 / 26
local LIGHT_RANGE = 0.7 * BlastLook.BLAST_LIGHT_DISTANCE * M
-- Ground decals' thickness (studs) and how much higher (studs) each newer scorch lies
-- than the one before it, cycling through the pool, so overlapping scorches never fight.
local DECAL_THICKNESS = 0.05
local SCORCH_STEP = 0.0005
-- How much higher (studs) each layer of a scorch lies than the one under it.
local SCORCH_LAYER_STEP = 0.004
-- The scorch (blast_ring.wgsl kind 2) as stacked decals, each on a flat part of its own
-- as wide as its texture (a texture tiled smaller than its face repeats across it):
-- `span` is its width over the scorch's diameter, `texture` and `opacity` (of the
-- texture at its densest), `color` linear. The shader's burn is opaque soot to a third
-- of the radius and feathers out by 0.6 of it (0.87, 0.83, 0.76, 0.67, 0.48, 0.27,
-- 0.07 at tenths of the radius); three glow layers, browner and wider outward, fit it
-- within 0.05 at every tenth, so the heart is black and its edge brown soot fading
-- into the ground. Under them the soot rays blown out to 0.9 of the radius (the cloud
-- texture's lumps for the rays' noise, about 0.45 × their 0.3 average cover) and a rim
-- of thrown dirt in the ground's dust, a shade darker, peaking at 0.7 of the radius;
-- over them the embers round the heart.
type ScorchLayer = {
	name: string,
	span: number,
	texture: string,
	opacity: number,
	color: { number }?,
}
local SCORCH_LAYERS: { ScorchLayer } = {
	{ name = "dirt", span = 1.56, texture = RING_TEXTURE, opacity = 0.2 },
	{
		name = "rays",
		span = 1.1,
		texture = SMOKE_TEXTURE,
		opacity = 0.14,
		color = { 0.06, 0.047, 0.036 },
	},
	{
		name = "soot",
		span = 1.2,
		texture = GLOW_TEXTURE,
		opacity = 0.4 * GLOW_ALPHA,
		color = { 0.06, 0.047, 0.036 },
	},
	{
		name = "char",
		span = 1.1,
		texture = GLOW_TEXTURE,
		opacity = 0.7 * GLOW_ALPHA,
		color = { 0.028, 0.023, 0.019 },
	},
	{
		name = "heart",
		span = 1.0,
		texture = GLOW_TEXTURE,
		opacity = 0.6 * GLOW_ALPHA,
		color = { 0.01, 0.009, 0.008 },
	},
	{ name = "embers", span = 0.6, texture = SMOKE_TEXTURE, opacity = 0 },
}
local TEXTURE_ALPHA = {
	[SMOKE_TEXTURE] = SMOKE_ALPHA,
	[GLOW_TEXTURE] = GLOW_ALPHA,
	[RING_TEXTURE] = RING_ALPHA,
}
local SCORCH_DIRT_SHADE = 0.8
local SCORCH_EMBERS = 0.1
local EMBER_ALPHA = 0.3
local EMBER_COOL = { 1.1, 0.1, 0.02 }
local EMBER_HOT = { 3.2, 0.95, 0.15 }
-- The rings' densities against their textures', the shock's pale crest and its hot
-- front's colour. The shader's dust ring is a clumpy band (0.48 × its clumps) and the
-- shock a frayed crest (0.55), but the shockwave texture fills far inside its rim, so
-- at those densities each read as a flat tan disc round the blast; half as dense they
-- show as the original's faint rings.
local RING_OPACITY = 0.15
local SHOCK_OPACITY = 0.2
local SHOCK_HOT = { 1.6, 0.75, 0.28 }
-- How strongly fire lights the smoke over it from below, averaged over the puff. The
-- shader lights only a billow's belly where no fire covers it, over the sunlit soot;
-- spread over a whole particle even a tenth of it (0.13 of red against near-black
-- soot) turned the cloud round a fireball an even see-through brown.
local UNDERGLOW_SHARE = 0.03
-- The puff shader lights its lumpy ball by the sun and sky, albedo × (sun × 1.6 +
-- fill × 0.85) / π, which takes the soot's sunlit tops to about 1.6 times its albedo
-- before tone mapping; the part-lit particle keeps the shading but not that lift, so
-- the soot's colour carries some of it (1.3: the shader's shaded bellies and folds
-- keep the rest dark), and the billows read grey over the fire.
local SOOT_SUNLIT = if PUFF_IMAGE then 3 else 1.3
-- A lobe's fire burns hottest at its core and in its lumps (the shader's
-- (0.14 + 0.86 core²)(0.15 + 1.05 lobes), up to 1.2 of its heat), cooling to its rim.
-- A particle is one colour, so it takes the bright lumps' heat; the texture's darker
-- curls stand in for the cooler rim. At the core's plain heat a lobe was deep red by
-- 0.3 s, where the original's lumps are still orange. On the baked puff, whose grey
-- lumps carry no orange of their own, that heat drew the young fireball yellow-white:
-- it takes a narrow band of the ramp, FIRE_GLOW[1] + FIRE_GLOW[2] × heat: orange-gold
-- young, orange at 0.3 s, red-orange as it dies, with its lit lumps the brightest
-- (0.15 + 0.2 × heat still drew the youngest lobes amber). A
-- plain share of the heat could not hold both ends: at 0.6 (judged on captures that
-- landed 0.2 s late) a fireball 0.1 s old drew flat lemon yellow where the original's
-- is orange lobes round yellow hearts, and at 0.4 still amber.
local FIRE_GLOW = if PUFF_IMAGE then { 0.17, 0.15 } else { 0, 1.2 }
-- Sparks leave the fire up and out (sparks.rs `burst` lifts their heading by 0.4 to 1
-- of the burst's lift over its random bearing: 20 to 90 degrees up) and embers more
-- steeply. A spark draws as wide as its width over the glow texture's visible heart,
-- a little wider than the original's 1 px streaks would be at this camera, squashed
-- along its flight into a streak, and HDR-bright like the original's additive pool.
local SPARK_SPREAD = Vector2.new(70, 70)
local EMBER_SPREAD = Vector2.new(45, 45)
local GLOW_SPREAD_CORE = 0.6
local SPARK_WIDEN = 1.5
local SPARK_SQUASH = -0.8
local SPARK_BRIGHTNESS = 3
-- Flame tongues per blast (a cook-off's two up the turret ring) and their brightness.
local TONGUES = 2
local TONGUE_BRIGHTNESS = 2
-- A tongue's beam starts this share of its length below its base, narrows to this
-- share of its width at the tip, and its glow is this dense at full strength.
local TONGUE_ROOT = 0.2
local TONGUE_TAPER = 0.45
local TONGUE_DENSITY = 1

local function color3(linearColor: { number }): Color3
	local r, g, b = BlastLook.toSrgb(linearColor)
	return Color3.new(r, g, b)
end

local function hexColor(hex: number): Color3
	return Color3.fromRGB(
		bit32.extract(hex, 16, 8),
		bit32.extract(hex, 8, 8),
		bit32.extract(hex, 0, 8)
	)
end

-- A transparency that shows `opacity` through `layers` particles of a texture whose
-- densest alpha is `alpha`.
local function transparency(opacity: number, alpha: number, layers: number): number
	local each = 1 - (1 - math.clamp(opacity, 0, 0.999)) ^ (1 / layers)
	return math.clamp(1 - each / alpha, 0, 1)
end

type Slot = {
	group: string,
	index: number,
	part: Part,
	soot: ParticleEmitter,
	fire: ParticleEmitter?,
	core: ParticleEmitter?,
	coreReady: boolean,
	-- When (blast time) it is born and how long it lives; whether it has been emitted.
	born: number,
	life: number,
	emitted: boolean,
	motion: BlastLook.Motion?,
}

type Rig = {
	anchor: Part,
	slots: { Slot },
	glowAt: Attachment,
	flash: ParticleEmitter,
	bloom: ParticleEmitter,
	sparksAt: Attachment,
	sparks: ParticleEmitter,
	embersAt: Attachment,
	embers: ParticleEmitter,
	-- This blast's sparks and embers, and how many are still to leave the fire.
	sparkCount: number,
	emberCount: number,
	sparksLeft: number,
	embersLeft: number,
	tongues: { Tongue },
	lightAt: Attachment,
	light: PointLight,
	ring: Part,
	ringDecal: Decal,
	shock: Part,
	shockDecal: Decal,
	blast: BlastLook.Blast?,
	age: number,
	lifetime: number,
	-- When it went off (for reuse, oldest first).
	started: number,
}

type Scorch = {
	-- One part and decal per layer of SCORCH_LAYERS, in its order.
	parts: { Part },
	decals: { Decal },
	embers: Decal,
	age: number,
	-- The last strengths written, to skip unchanged writes.
	shown: number,
	shownEmbers: number,
}

local folder: Instance
local rigs: { Rig } = {}
local scorches: { Scorch } = {}
local scorchCursor = 1
local scorchSequence = 0
local clock = 0
local random = Random.new()
local lastShape = 0
local tankSequence = 0
local barrelSequence = 0
local lastPhase: string? = nil
local senda: any? = nil

local function flatPart(name: string): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Transparency = 1
	p.Size = Vector3.new(1, DECAL_THICKNESS, 1)
	p.Parent = folder
	return p
end

local function emitter(parent: Instance, texture: string, lit: boolean): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Enabled = false
	e.Texture = texture
	e.LockedToPart = true
	e.Speed = NumberRange.new(0)
	e.Rotation = NumberRange.new(0, 360)
	e.RotSpeed = NumberRange.new(-PUFF_SPIN, PUFF_SPIN)
	e.LightInfluence = if lit then SMOKE_LIGHT_INFLUENCE else 0
	e.Parent = parent
	return e
end

-- A puff's soot or fire: the baked billow, a random one of the atlas's four held for
-- its life, barely turned so its sunlit top stays up.
local function puffEmitter(parent: Instance, lit: boolean): ParticleEmitter
	local e = emitter(parent, PUFF_TEXTURE, lit)
	if PUFF_IMAGE then
		e.FlipbookLayout = Enum.ParticleFlipbookLayout.Grid2x2
		e.FlipbookMode = Enum.ParticleFlipbookMode.Loop
		e.FlipbookFramerate = NumberRange.new(0)
		e.FlipbookStartRandom = true
		e.Rotation = NumberRange.new(-PUFF_TURN, PUFF_TURN)
		e.RotSpeed = NumberRange.new(0)
	end
	return e
end

-- A fiery blast's sparks or embers (`burst`): streaks of hot metal that leave the
-- fire, arc down and cool to deep red, or embers that ride the fire's heat up,
-- flickering as they die. Their count and speed are set per blast.
local function sparkEmitter(
	parent: Instance,
	burst: BlastLook.Burst,
	ember: boolean
): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Enabled = false
	e.Texture = GLOW_TEXTURE
	e.EmissionDirection = Enum.NormalId.Top
	e.SpreadAngle = if ember then EMBER_SPREAD else SPARK_SPREAD
	e.Lifetime = NumberRange.new(burst.life[1], burst.life[2])
	e.Acceleration = Vector3.new(0, -burst.gravity * M, 0)
	e.Drag = burst.drag
	e.LightEmission = 1
	e.LightInfluence = 0
	e.Brightness = SPARK_BRIGHTNESS
	-- A hot spark draws as a streak along its flight; an ember as a fleck.
	e.Orientation = if ember
		then Enum.ParticleOrientation.FacingCamera
		else Enum.ParticleOrientation.VelocityParallel
	e.Rotation = NumberRange.new(0)
	local width = burst.width * SPARK_WIDEN * M
	local sizes, alphas, colors = {}, {}, {}
	for i = 0, 6 do
		local k = i / 6
		local fade = 1 - k
		table.insert(
			sizes,
			NumberSequenceKeypoint.new(k, width * (0.5 + 0.5 * fade) / GLOW_SPREAD_CORE)
		)
		local flicker = if ember then (if i % 2 == 0 then 1 else 0.55) else 1
		table.insert(
			alphas,
			NumberSequenceKeypoint.new(k, if i == 6 then 1 else 1 - math.sqrt(fade) * flicker)
		)
		local c = burst.color
		table.insert(
			colors,
			ColorSequenceKeypoint.new(
				k,
				color3(BlastLook.toneMap({
					c[1],
					c[2] * (0.4 + 0.6 * fade),
					c[3] * (0.1 + 0.9 * fade * fade),
				}))
			)
		)
	end
	e.Size = NumberSequence.new(sizes)
	e.Transparency = NumberSequence.new(alphas)
	e.Color = ColorSequence.new(colors)
	if not ember then
		e.Squash = NumberSequence.new(SPARK_SQUASH)
	end
	e.Parent = parent
	return e
end

type Tongue = { beam: Beam, base: Attachment, tip: Attachment }

-- A flame tongue: a camera-facing beam from its base up to its tip, white-hot at the
-- root and orange where it frays out.
local function makeTongue(anchor: Part): Tongue
	local base = Instance.new("Attachment")
	base.Parent = anchor
	local tip = Instance.new("Attachment")
	tip.Parent = anchor
	local beam = Instance.new("Beam")
	beam.Enabled = false
	beam.Texture = GLOW_TEXTURE
	beam.TextureMode = Enum.TextureMode.Stretch
	beam.TextureLength = 1
	beam.FaceCamera = true
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.Brightness = TONGUE_BRIGHTNESS
	beam.Segments = 4
	beam.Attachment0 = base
	beam.Attachment1 = tip
	local white = color3(BlastLook.toneMap(BlastLook.JET_COLOR))
	beam.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, white),
		ColorSequenceKeypoint.new(0.45, color3(BlastLook.toneMap(BlastLook.fireRamp(1.2)))),
		ColorSequenceKeypoint.new(1, color3(BlastLook.toneMap(BlastLook.fireRamp(0.5)))),
	})
	beam.Parent = anchor
	return { beam = beam, base = base, tip = tip }
end

local function makeRig(): Rig
	local anchor = flatPart("Blast")
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	local slots = {}
	local function add(group: string, count: number, fiery: boolean)
		for j = 1, count do
			local part = flatPart("BlastPuff")
			part.Size = Vector3.one * PUFF_PART_SIZE
			local fire = if fiery
				then (if PUFF_IMAGE
					then puffEmitter(part, false)
					else emitter(part, FIRE_TEXTURE, false))
				else nil
			if fire then
				fire.ZOffset = FIRE_Z_OFFSET
				fire.LightEmission = FIRE_LIGHT_EMISSION
				fire.Brightness = FIRE_BRIGHTNESS
			end
			local core = if fire and PUFF_IMAGE then puffEmitter(part, false) else nil
			if core then
				core.ZOffset = CORE_Z_OFFSET
				core.LightEmission = CORE_LIGHT_EMISSION
			end
			table.insert(slots, {
				group = group,
				index = j,
				part = part,
				soot = puffEmitter(part, true),
				fire = fire,
				core = core,
				coreReady = false,
				born = 0,
				life = 0,
				emitted = true,
				motion = nil,
			})
		end
	end
	add("fireball", BlastLook.FIRE_PUFFS, true)
	add("column", BlastLook.SMOKE_PUFFS, false)
	add("skirt", BlastLook.SKIRT_PUFFS, false)
	add("jet", BlastLook.JET_PUFFS, true)
	add("billow", BlastLook.BILLOW_PUFFS, true)
	local glowAt = Instance.new("Attachment")
	glowAt.Parent = anchor
	local flash = emitter(glowAt, GLOW_TEXTURE, false)
	flash.LightEmission = 1
	flash.RotSpeed = NumberRange.new(0)
	local bloom = emitter(glowAt, GLOW_TEXTURE, false)
	bloom.LightEmission = 1
	bloom.RotSpeed = NumberRange.new(0)
	local sparksAt = Instance.new("Attachment")
	sparksAt.Parent = anchor
	local sparks = sparkEmitter(sparksAt, BlastLook.BLAST_SPARKS, false)
	local embersAt = Instance.new("Attachment")
	embersAt.Parent = anchor
	local embers = sparkEmitter(embersAt, BlastLook.EMBERS, true)
	local tongues = {}
	for _ = 1, TONGUES do
		table.insert(tongues, makeTongue(anchor))
	end
	local lightAt = Instance.new("Attachment")
	lightAt.Parent = anchor
	local light = Instance.new("PointLight")
	light.Enabled = false
	light.Shadows = false
	light.Brightness = 0
	light.Range = LIGHT_RANGE
	light.Parent = lightAt
	local function ringPart(name: string): (Part, Decal)
		local p = flatPart(name)
		local decal = Instance.new("Decal")
		decal.Face = Enum.NormalId.Top
		decal.Texture = RING_TEXTURE
		decal.Transparency = 1
		decal.Parent = p
		return p, decal
	end
	local ring, ringDecal = ringPart("BlastRing")
	local shock, shockDecal = ringPart("BlastShock")
	return {
		anchor = anchor,
		slots = slots,
		glowAt = glowAt,
		flash = flash,
		bloom = bloom,
		sparksAt = sparksAt,
		sparks = sparks,
		embersAt = embersAt,
		embers = embers,
		sparkCount = 0,
		emberCount = 0,
		sparksLeft = 0,
		embersLeft = 0,
		tongues = tongues,
		lightAt = lightAt,
		light = light,
		ring = ring,
		ringDecal = ringDecal,
		shock = shock,
		shockDecal = shockDecal,
		blast = nil,
		age = 0,
		lifetime = 0,
		started = 0,
	}
end

-- A free rig, a new one while the pool has room, or the oldest blast's.
local function takeRig(): Rig
	local maxRigs = math.min(BlastLook.MAX_EXPLOSIONS, PerfTier.current().maxBlastRigs)
	local activeCount = 0
	local idle: Rig? = nil
	local oldest: Rig? = nil
	for _, rig in rigs do
		if rig.blast then
			activeCount += 1
			if not oldest or rig.started < oldest.started then
				oldest = rig
			end
		elseif not idle then
			idle = rig
		end
	end
	-- Enforce the active tier's rig cap even if a richer tier previously warmed more rigs.
	if activeCount >= maxRigs and oldest then
		return oldest
	end
	if idle then
		return idle
	end
	if #rigs < maxRigs or not oldest then
		local rig = makeRig()
		table.insert(rigs, rig)
		return rig
	end
	return oldest
end

local PUFFS: { [string]: (BlastLook.Blast, number, number) -> BlastLook.Puff? } = {
	fireball = BlastLook.lobe,
	column = BlastLook.column,
	skirt = BlastLook.skirt,
	jet = BlastLook.jet,
	billow = BlastLook.billow,
	exhaust = BlastLook.exhaust,
}

-- Which slot groups a blast of `kind` draws: only a kill's cook-off jets fire up the
-- turret ring, and only a burnout rolls billows off its hull.
local function draws(kind: string, slot: Slot): boolean
	local group = slot.group
	if group == "jet" then
		return kind == "Tank"
	elseif group == "billow" then
		return kind == "Burnout"
	elseif group == "column" and kind == "Burnout" then
		return slot.index <= BlastLook.EXHAUST_PUFFS
	end
	return true
end

-- Samples puff `slot` of `b` over its life into its emitters' sequences.
local function shapeSlot(b: BlastLook.Blast, slot: Slot)
	-- A burnout's column slots carry its exhaust.
	local group = if b.kind == "Burnout" and slot.group == "column" then "exhaust" else slot.group
	local puff = PUFFS[group]
	-- The thicker column for wrecks and drums hid whole roof sections in
	-- repeated impact captures. Ordinary blasts keep the web puff opacity.
	local fill = if PUFF_IMAGE
			and b.kind == "Blast"
			and group == "column"
		then 1
		else PUFF_FILL[slot.group]
	local born, life = BlastLook.span(b, group, slot.index)
	slot.born, slot.life = born, life
	local sizes, sootAlpha, sootColors = {}, {}, {}
	local fireSizes, fireAlpha, fireColors = {}, {}, {}
	local coreSizes, coreAlpha, coreColors = {}, {}, {}
	local fiery = slot.fire ~= nil
	local useCore = slot.core ~= nil and PerfTier.current().blastCoreEmitter
	slot.coreReady = useCore
	local lastSize, lastFrayed = 0.01, 1
	for k, share in KEYS do
		-- Just inside both ends of its life, where the puff is still defined; the last
		-- key shows it thinned to nothing.
		local p = puff(b, slot.index, born + math.clamp(share, 0.002, 0.999) * life)
		local opacity = if p and k < KEY_COUNT then p.opacity else 0
		local radius = if p then p.size else lastSize
		lastSize = radius
		local size = 2 * radius * PUFF_RIM * M / PARTICLE_SPAN
		-- The baked puff fills its card as the shader's does its quad (corners at ±r).
		local frayed = if p and PUFF_IMAGE then BlastLook.frayed(p.erosion) else lastFrayed
		lastFrayed = frayed
		local sootSize = if PUFF_IMAGE
			then 2 * radius * frayed * M / PARTICLE_SPAN
			else size / SMOKE_REACH
		local cover = if p and fiery then BlastLook.fireCover(p.heat) else 0
		local smoke = if p then p.color else { 0, 0, 0 }
		local glow = if p then p.underglow * UNDERGLOW_SHARE else 0
		local under = BlastLook.UNDERGLOW_COLOR
		local tinted = {
			smoke[1] * SOOT_SUNLIT + under[1] * glow,
			smoke[2] * SOOT_SUNLIT + under[2] * glow,
			smoke[3] * SOOT_SUNLIT + under[3] * glow,
		}
		table.insert(sizes, NumberSequenceKeypoint.new(share, sootSize))
		table.insert(
			sootAlpha,
			NumberSequenceKeypoint.new(
				share,
				-- Fire covers the soot it burns in (puff.wgsl); drawn apart, soot
				-- left showing round the lobes made one smooth orange dome.
				transparency(
					opacity * (1 - FIRE_HIDES_SOOT * cover) * fill,
					PUFF_ALPHA,
					SMOKE_LAYERS
				)
			)
		)
		table.insert(sootColors, ColorSequenceKeypoint.new(share, color3(tinted)))
		if fiery then
			local heat = if p then p.heat else 0
			local fireColor =
				BlastLook.toneMap(BlastLook.fireRamp(FIRE_GLOW[1] + FIRE_GLOW[2] * heat))
			table.insert(
				fireSizes,
				NumberSequenceKeypoint.new(
					share,
					if PUFF_IMAGE
						then sootSize
							* (
								FIRE_CARD
								+ (FIRE_YOUNG_CARD - FIRE_CARD)
									* BlastLook.smoothstep(
										heat,
										FIRE_FILL_HEAT[1],
										FIRE_FILL_HEAT[2]
									)
							)
						else size / FIRE_REACH
				)
			)
			table.insert(
				fireAlpha,
				NumberSequenceKeypoint.new(
					share,
					transparency(opacity * cover, if PUFF_IMAGE then 1 else FIRE_ALPHA, 1)
				)
			)
			table.insert(fireColors, ColorSequenceKeypoint.new(share, color3(fireColor)))
			if useCore then
				local coreGlow = BlastLook.fireRamp(CORE_GLOW[1] + CORE_GLOW[2] * heat)
				local hot = BlastLook.smoothstep(heat, CORE_HEAT[1], CORE_HEAT[2])
				table.insert(coreSizes, NumberSequenceKeypoint.new(share, sootSize * CORE_CARD))
				table.insert(
					coreAlpha,
					NumberSequenceKeypoint.new(share, transparency(opacity * hot, 1, 1))
				)
				table.insert(
					coreColors,
					ColorSequenceKeypoint.new(share, color3(BlastLook.toneMap(coreGlow)))
				)
			end
		end
	end
	local seconds = life / b.tempo
	local soot = slot.soot
	soot:Clear()
	soot.Lifetime = NumberRange.new(seconds)
	soot.Size = NumberSequence.new(sizes)
	soot.Transparency = NumberSequence.new(sootAlpha)
	soot.Color = ColorSequence.new(sootColors)
	local fire = slot.fire
	if fire then
		fire:Clear()
		fire.Lifetime = NumberRange.new(seconds)
		fire.Size = NumberSequence.new(fireSizes)
		fire.Transparency = NumberSequence.new(fireAlpha)
		fire.Color = ColorSequence.new(fireColors)
	end
	local core = slot.core
	if core then
		core:Clear()
		if useCore then
			core.Lifetime = NumberRange.new(seconds)
			core.Size = NumberSequence.new(coreSizes)
			core.Transparency = NumberSequence.new(coreAlpha)
			core.Color = ColorSequence.new(coreColors)
		end
	end
	slot.emitted = false
	slot.motion = BlastLook.motion[group]
end

-- A glow of `diameter` (m) that grows to 1.2 times and fades as (1 - k)² × `peak` over
-- `seconds`, in HDR `hdr` (sparks.rs `glow`, the blast's flash core and bloom).
local function shapeGlow(
	e: ParticleEmitter,
	diameter: number,
	seconds: number,
	hdr: { number },
	peak: number
)
	e:Clear()
	e.Lifetime = NumberRange.new(seconds)
	e.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.7 * diameter * M * GLOW_SPREAD),
		NumberSequenceKeypoint.new(1, 1.2 * diameter * M * GLOW_SPREAD),
	})
	local keys = {}
	for _, k in { 0, 0.25, 0.5, 0.75, 1 } do
		table.insert(
			keys,
			NumberSequenceKeypoint.new(k, transparency((1 - k) ^ 2 * peak, GLOW_ALPHA, 1))
		)
	end
	e.Transparency = NumberSequence.new(keys)
	e.Color = ColorSequence.new(color3(BlastLook.toneMap(hdr)))
	e:Emit(1)
end

local function groundY(x: number, z: number, above: number): number
	return GroundHeight.at(x, z, above) or 0
end

-- The frame of a flat mark reaching `reach` studs about (x, z) on ground `y`.
local function groundLie(x: number, z: number, y: number, reach: number): CFrame
	return if Relief.active then Relief.lay(x, z, reach) else CFrame.new(x, y, z)
end

-- Leave a scorch of `diameter` (m) at (x, z) studs on ground `y` (`stain`), in the
-- ground's `dust` (linear), turned by `phase`; the oldest makes room.
local function scorch(
	x: number,
	z: number,
	y: number,
	diameter: number,
	phase: number,
	dust: { number }
)
	local entry = scorches[scorchCursor]
	if not entry then
		local parts, decals = {}, {}
		for _, layer in SCORCH_LAYERS do
			local part = flatPart("Scorch")
			local decal = Instance.new("Decal")
			decal.Face = Enum.NormalId.Top
			decal.Texture = layer.texture
			decal.Transparency = 1
			decal.Parent = part
			table.insert(parts, part)
			table.insert(decals, decal)
		end
		entry = {
			parts = parts,
			decals = decals,
			embers = decals[#decals],
			age = 0,
			shown = -1,
			shownEmbers = -1,
		}
		scorches[scorchCursor] = entry
	end
	local e = entry :: Scorch
	scorchSequence += 1
	local width = diameter * M
	local lift = BlastLook.SCORCH_HEIGHT * M
		+ (scorchSequence % BlastLook.MAX_SCORCHES) * SCORCH_STEP
	local turn = CFrame.Angles(0, phase, 0)
	local lie = groundLie(x, z, y, width / 2)
	for i, layer in SCORCH_LAYERS do
		local part = e.parts[i]
		local span = width * layer.span
		part.Size = Vector3.new(span, DECAL_THICKNESS, span)
		local top = lift + (i - 1) * SCORCH_LAYER_STEP
		part.CFrame = lie * CFrame.new(0, top - DECAL_THICKNESS / 2, 0) * turn
		local color = layer.color
		if color then
			e.decals[i].Color3 = color3(color)
		end
	end
	-- The thrown dirt is the ground's own dust, a shade darker.
	e.decals[1].Color3 = color3(BlastLook.scaled(dust, SCORCH_DIRT_SHADE))
	e.age = 0
	e.shown = -1
	e.shownEmbers = -1
	scorchCursor = scorchCursor % BlastLook.MAX_SCORCHES + 1
end

-- Which SCORCH_LAYERS indices stay enabled per blastScorchLayers budget (1=heart,
-- 2=soot+heart, 3=dirt+soot+heart, 4+=all including embers) to cut ground overdraw.
local function scorchLayerActive(index: number, budgetLayers: number): boolean
	if budgetLayers >= #SCORCH_LAYERS then
		return true
	elseif budgetLayers >= 3 then
		return index == 1 or index == 3 or index == 5
	elseif budgetLayers == 2 then
		return index == 3 or index == 5
	end
	return index == 5
end

local function updateScorch(e: Scorch, dt: number)
	if e.age >= BlastLook.SCORCH_LIFETIME then
		return
	end
	e.age += dt
	local budgetLayers = PerfTier.current().blastScorchLayers
	local strength, embers = BlastLook.scorch(e.age)
	if math.abs(strength - e.shown) > 0.004 or (strength == 0 and e.shown ~= 0) then
		e.shown = strength
		for i, layer in SCORCH_LAYERS do
			if e.decals[i] ~= e.embers then
				e.decals[i].Transparency = if scorchLayerActive(i, budgetLayers)
					then transparency(layer.opacity * strength, TEXTURE_ALPHA[layer.texture], 1)
					else 1
			end
		end
	end
	local glow = if budgetLayers >= 4 then embers * strength * SCORCH_EMBERS else 0
	if math.abs(glow - e.shownEmbers) > 0.01 or (glow < 0.01 and e.shownEmbers ~= 0) then
		e.shownEmbers = if glow < 0.01 then 0 else glow
		local cool = math.exp(-e.age / 1.8)
		local ember = {
			EMBER_COOL[1] + (EMBER_HOT[1] - EMBER_COOL[1]) * cool,
			EMBER_COOL[2] + (EMBER_HOT[2] - EMBER_COOL[2]) * cool,
			EMBER_COOL[3] + (EMBER_HOT[3] - EMBER_COOL[3]) * cool,
		}
		e.embers.Color3 = color3(BlastLook.toneMap(ember))
		e.embers.Transparency = transparency(EMBER_ALPHA * e.shownEmbers, SMOKE_ALPHA, 1)
	end
end

local function mapId(): string
	local match = ReplicatedStorage:FindFirstChild("Match")
	return if match then match:GetAttribute("MapId") or "" else ""
end

-- The ground's dust (sRGB hex) where a blast at (x, z) studs went off.
local function groundDust(x: number, z: number): number
	local map = mapId()
	if map == "Neighborhood" and not senda then
		local data = Shared:FindFirstChild("NeighborhoodData")
		senda = if data then require(data :: ModuleScript) else nil
	end
	return BlastLook.groundDust(map, x / M, z / M, senda)
end

local function lightBlast(rig: Rig, b: BlastLook.Blast, t: number)
	local intensity, height = BlastLook.light(b, t)
	if not rig.light.Enabled or t == 0 then
		rig.lightAt.Position = Vector3.new(0, height * M, 0)
		rig.light.Enabled = true
	end
	rig.light.Brightness = intensity * LIGHT_PER_INTENSITY
	rig.light.Color = hexColor(
		if t < BlastLook.FLASH_LIGHT_SECONDS
			then BlastLook.FLASH_LIGHT_COLOR
			else BlastLook.FIRE_LIGHT_COLOR
	)
end

-- Set off a blast of `kind` ("Blast", "Tank", "Burnout" or "Barrel") at `position`
-- (studs; its foot is the ground under it) at `scale` and look `variant`, `size` (m) the
-- event's (`ExplosionEffects::event`, `sparks_for`, `clods`).
local function explode(
	kind: string,
	position: Vector3,
	scale: number,
	variant: number,
	tempo: number,
	size: number
)
	local x, z = position.X, position.Z
	local y = groundY(x, z, position.Y)
	local dustHex = groundDust(x, z)
	local dust = BlastLook.linear(dustHex)
	local phase = random:NextNumber() * 2 * math.pi
	-- A different eruption from the last one.
	local step = 1 + math.floor(random:NextNumber() * (#BlastLook.SHAPES - 1))
	lastShape = (lastShape + step) % #BlastLook.SHAPES
	local b = BlastLook.new(kind, scale, phase, lastShape + 1, variant, tempo, dust)
	local rig = takeRig()
	rig.blast = b
	rig.age = 0
	rig.lifetime = b.lifetime
	rig.started = clock
	rig.anchor.CFrame = CFrame.new(x, y, z)
	for _, slot in rig.slots do
		if draws(kind, slot) then
			shapeSlot(b, slot)
		else
			slot.motion = nil
			slot.soot:Clear()
			if slot.fire then
				slot.fire:Clear()
			end
			if slot.core then
				slot.core:Clear()
			end
		end
	end
	-- Low in the blast's middle: the flash core and its bloom. A burnout's flash stays
	-- inside the hull.
	rig.glowAt.Position = Vector3.new(0, BlastLook.FLASH_HEIGHT * scale * M, 0)
	rig.flash:Clear()
	rig.bloom:Clear()
	if kind ~= "Burnout" then
		shapeGlow(
			rig.flash,
			BlastLook.FLASH_SIZE * scale,
			BlastLook.FLASH_SECONDS / tempo,
			BlastLook.FLASH_COLOR,
			0.7
		)
		shapeGlow(
			rig.bloom,
			BlastLook.BLOOM_SIZE * scale,
			BlastLook.BLOOM_SECONDS / tempo,
			BlastLook.BLOOM_COLOR,
			0.3
		)
	end
	-- Sparks streak out of the fire and embers ride its heat up, over their stagger.
	local speed = BlastLook.sparkSpeed(size)
	local sparks, embers = BlastLook.BLAST_SPARKS, BlastLook.EMBERS
	rig.sparksAt.Position = Vector3.new(0, sparks.height * M, 0)
	rig.embersAt.Position = Vector3.new(0, embers.height * M, 0)
	rig.sparks.Speed = NumberRange.new(sparks.speed[1] * speed * M, sparks.speed[2] * speed * M)
	rig.embers.Speed = NumberRange.new(embers.speed[1] * M, embers.speed[2] * M)
	rig.sparkCount = BlastLook.SPARK_COUNTS[kind] or sparks.count
	rig.emberCount = BlastLook.EMBER_COUNTS[kind] or embers.count
	rig.sparksLeft, rig.embersLeft = rig.sparkCount, rig.emberCount
	-- Earth flung out of the fire, and a kill's torn hull plate.
	BlastDebris.throw(kind, Vector3.new(x, y, z), size, dustHex)
	if PerfTier.current().blastLights then
		lightBlast(rig, b, 0)
	else
		rig.light.Enabled = false
	end
	rig.ringDecal.Color3 = color3(dust)
	-- Fiery blasts char the ground where they went off.
	local diameter = BlastLook.SCORCH_DIAMETER[kind] or BlastLook.SCORCH_DIAMETER.Blast
	scorch(x, z, y, diameter * b.hullScale, phase, dust)
end

local function placeRing(p: Part, rig: Rig, radius: number, peak: number)
	local width = 2 * radius * peak / RING_TEXTURE_PEAK * M
	p.Size = Vector3.new(width, DECAL_THICKNESS, width)
	local at = rig.anchor.Position
	p.CFrame = groundLie(at.X, at.Z, at.Y, radius * M)
		* CFrame.new(0, BlastLook.RING_HEIGHT * M - DECAL_THICKNESS / 2, 0)
end

local function retire(rig: Rig)
	rig.blast = nil
	rig.light.Enabled = false
	rig.ringDecal.Transparency = 1
	rig.shockDecal.Transparency = 1
	rig.sparksLeft, rig.embersLeft = 0, 0
	for _, tongue in rig.tongues do
		tongue.beam.Enabled = false
	end
end

-- The share of a burst that has left the fire `t` seconds in: each spark waits
-- `stagger` × u × v for uniform u and v (`burst`), so most leave at once.
local function leftShare(t: number, stagger: number): number
	if t >= stagger then
		return 1
	end
	local k = math.max(t, 1e-6) / stagger
	return k * (1 - math.log(k))
end

-- Release the sparks and embers due by blast time `t`.
local function releaseSparks(rig: Rig, t: number)
	local due = rig.sparkCount
		- math.floor(rig.sparkCount * leftShare(t, BlastLook.BLAST_SPARKS.stagger) + 0.5)
	if rig.sparksLeft > due then
		rig.sparks:Emit(rig.sparksLeft - due)
		rig.sparksLeft = due
	end
	local emberDue = rig.emberCount
		- math.floor(rig.emberCount * leftShare(t, BlastLook.EMBERS.stagger) + 0.5)
	if rig.embersLeft > emberDue then
		rig.embers:Emit(rig.embersLeft - emberDue)
		rig.embersLeft = emberDue
	end
end

-- Stand the blast's flame tongues on its foot.
local function placeTongues(rig: Rig, b: BlastLook.Blast, t: number)
	for i, tongue in rig.tongues do
		local shape = BlastLook.tongue(b, i, t)
		if not shape then
			tongue.beam.Enabled = false
			continue
		end
		local direction = Vector3.new(shape.leanX, 1, shape.leanZ).Unit
		-- The glow texture is densest at its middle: the beam starts below the base
		-- so the white root sits at the hull.
		local root = Vector3.new(0, shape.base * M, 0)
			- direction * (TONGUE_ROOT * shape.length * M)
		tongue.base.Position = root
		tongue.tip.Position = root + direction * ((1 + TONGUE_ROOT) * shape.length * M)
		tongue.beam.Width0 = shape.width * M
		tongue.beam.Width1 = shape.width * TONGUE_TAPER * M
		tongue.beam.Transparency = NumberSequence.new(1 - shape.opacity * TONGUE_DENSITY)
		tongue.beam.Enabled = true
	end
end

-- This frame's puff parts and where they go, moved together, and the puffs born this
-- frame, emitted once their parts stand where they are born.
local moveParts: { BasePart } = {}
local moveFrames: { CFrame } = {}
local births: { Slot } = {}

local function advance(rig: Rig, dt: number)
	local b = rig.blast :: BlastLook.Blast
	rig.age += dt
	local t = rig.age * b.tempo
	if t >= rig.lifetime then
		retire(rig)
		return
	end
	local foot = rig.anchor.Position
	for _, slot in rig.slots do
		local motion = slot.motion
		local age = t - slot.born
		if not motion or age <= 0 or age >= slot.life then
			continue
		end
		local x, y, z = motion(b, slot.index, age)
		table.insert(moveParts, slot.part)
		table.insert(moveFrames, CFrame.new(foot + Vector3.new(x, y, z) * M))
		if not slot.emitted then
			slot.emitted = true
			table.insert(births, slot)
		end
	end
	local ringRadius, ringFade = BlastLook.ring(b, t)
	if ringRadius then
		placeRing(rig.ring, rig, ringRadius, BlastLook.RING_PEAK)
		rig.ringDecal.Transparency = transparency(ringFade * RING_OPACITY, RING_ALPHA, 1)
	else
		rig.ringDecal.Transparency = 1
	end
	releaseSparks(rig, t)
	placeTongues(rig, b, t)
	-- A burnout's hull holds its shockwave in.
	local shockRadius, strength, hot = BlastLook.shock(b, t)
	if shockRadius and b.kind ~= "Burnout" then
		placeRing(rig.shock, rig, shockRadius, BlastLook.SHOCK_CREST)
		rig.shockDecal.Transparency = transparency(strength * SHOCK_OPACITY, RING_ALPHA, 1)
		-- The crest is lifted dust, a shade paler than the ground, hot for an instant.
		local pale = { b.dust[1] * 1.12 + 0.03, b.dust[2] * 1.12 + 0.028, b.dust[3] * 1.12 + 0.024 }
		local k = hot * 0.45
		rig.shockDecal.Color3 = color3({
			pale[1] + (SHOCK_HOT[1] - pale[1]) * k,
			pale[2] + (SHOCK_HOT[2] - pale[2]) * k,
			pale[3] + (SHOCK_HOT[3] - pale[3]) * k,
		})
	else
		rig.shockDecal.Transparency = 1
	end
	if rig.light.Enabled then
		lightBlast(rig, b, t)
	end
end

-- An explosion event: `position` and `radius` (studs); `weapon` "Drum" marks a fuel
-- drum's blast, if the server says so.
function Blasts.explosion(event: { [string]: any })
	local size = (event.radius or 3 * M) / M
	local scale = BlastLook.blastScale(size)
	if event.weapon == "Drum" then
		barrelSequence += 1
		local tempo = 0.9 + random:NextNumber() * 0.2
		scale *= 0.74 + random:NextNumber() * 0.1
		explode("Barrel", event.position, scale, (barrelSequence - 1) % 3 + 1, tempo, size)
	else
		explode("Blast", event.position, scale, 1, 1, size)
	end
end

-- A tank's death: its kill blast, at the scale of its vehicle (`model`'s "Vehicle"); a
-- quiet burnout's (`burnout`) when its ammunition went inside a hull that held.
function Blasts.tankDeath(event: { [string]: any })
	local model = event.model
	local vehicle = if typeof(model) == "Instance" then model:GetAttribute("Vehicle") else nil
	tankSequence += 1
	local tempo = 0.9 + random:NextNumber() * 0.2
	local size = BlastLook.deathSize(vehicle)
	local scale = size / 3 * (1 + random:NextNumber() * 0.15)
	local kind = if event.burnout then "Burnout" else "Tank"
	explode(kind, event.position, scale, (tankSequence - 1) % 3 + 1, tempo, size)
end

-- Clear every blast and scorch (a new round).
function Blasts.clear()
	BlastDebris.clear()
	for _, rig in rigs do
		retire(rig)
		rig.sparks:Clear()
		rig.embers:Clear()
		for _, slot in rig.slots do
			slot.soot:Clear()
			if slot.fire then
				slot.fire:Clear()
			end
			if slot.core then
				slot.core:Clear()
			end
		end
	end
	for _, e in scorches do
		e.age = BlastLook.SCORCH_LIFETIME
		for _, decal in e.decals do
			decal.Transparency = 1
		end
	end
end

-- Live blasts and scorches, for checks.
function Blasts.counts(): (number, number)
	local blasts, marks = 0, 0
	for _, rig in rigs do
		if rig.blast then
			blasts += 1
		end
	end
	for _, e in scorches do
		if e.age < BlastLook.SCORCH_LIFETIME then
			marks += 1
		end
	end
	return blasts, marks
end

local function step(dt: number)
	clock += dt
	local match = ReplicatedStorage:FindFirstChild("Match")
	local phase = if match then match:GetAttribute("Phase") else nil
	if phase == "playing" and lastPhase ~= nil and lastPhase ~= "playing" then
		Blasts.clear()
	end
	lastPhase = phase
	for _, rig in rigs do
		if rig.blast then
			advance(rig, dt)
		end
	end
	if #moveParts > 0 then
		workspace:BulkMoveTo(moveParts, moveFrames, Enum.BulkMoveMode.FireCFrameChanged)
		table.clear(moveParts)
		table.clear(moveFrames)
	end
	local useCore = PerfTier.current().blastCoreEmitter
	for _, slot in births do
		slot.soot:Emit(SMOKE_LAYERS)
		if slot.fire then
			slot.fire:Emit(1)
		end
		-- A tier upgrade between shaping and birth must not emit the
		-- previous blast's core from a reused slot.
		if slot.core and slot.coreReady and useCore then
			slot.core:Emit(1)
		end
	end
	table.clear(births)
	for _, e in scorches do
		updateScorch(e, dt)
	end
end

local function destroyRig(rig: Rig)
	retire(rig)
	rig.anchor:Destroy()
	rig.ring:Destroy()
	rig.shock:Destroy()
	for _, slot in rig.slots do
		slot.part:Destroy()
	end
end

local function trimRigs(maxRigs: number)
	local limit = math.min(BlastLook.MAX_EXPLOSIONS, maxRigs)
	-- Retire oldest active rigs above the new cap.
	local active: { Rig } = {}
	for _, rig in rigs do
		if rig.blast then
			table.insert(active, rig)
		end
	end
	if #active > limit then
		table.sort(active, function(a, b)
			return a.started < b.started
		end)
		for i = 1, #active - limit do
			retire(active[i])
		end
	end
	-- Destroy excess idle rigs beyond the cap to reclaim instances and emitters.
	for i = #rigs, 1, -1 do
		if #rigs <= limit then
			break
		end
		if not rigs[i].blast then
			destroyRig(rigs[i])
			table.remove(rigs, i)
		end
	end
end

function Blasts.init(effects: Instance)
	folder = effects
	BlastDebris.init(effects)
	PerfTier.onChange(function(budget)
		trimRigs(budget.maxBlastRigs)
		for _, rig in rigs do
			local b = rig.blast
			if b and rig.light.Enabled ~= budget.blastLights then
				if budget.blastLights then
					lightBlast(rig, b, rig.age * b.tempo)
				else
					rig.light.Enabled = false
				end
			end
		end
		-- The strength can hold steady for 24 seconds. Reapply the new
		-- layer budget at the next update, without waiting for it to fade.
		for _, e in scorches do
			e.shown = -1
		end
	end)
	RunService.RenderStepped:Connect(step)
end

return Blasts
