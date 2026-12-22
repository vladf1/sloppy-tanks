--!strict
-- Each map's light, sky and atmosphere, ported from the original's
-- crates/render/src/presentation/theme.rs (`theme_look`, `theme_atmosphere`,
-- `senda_atmosphere`) and the shaders that use them: standard.wgsl `shade_standard`
-- (sun, sky fill, ground bounce), common.wgsl `haze_weights` (aerial haze) and
-- output.wgsl (exposure, filmic curve, grade, bloom). The server calls Look.apply on
-- every map build; Lighting and its children replicate to the clients.
--
-- How the original lights a surface (Three's conventions: colours are sRGB hex decoded
-- to linear, intensities multiply them, the diffuse BRDF divides by π):
--   radiance = albedo / π × (sunColor × sunIntensity × max(n·l, 0) × shadow
--                            + hemisphere(fillGround → fillColor) × fillIntensity)
--              + albedo × bounce (faces the sun misses)
-- and Roblox's (its forward shader: Lamp0 is the sun, Lamp1 the opposite light, colours
-- sRGB decoded to linear, no π):
--   radiance = albedo × (Brightness × sunColor × max(n·l, 0) × shadow
--                        + Brightness × ColorShift_Bottom × max(-n·l, 0)
--                        + OutdoorAmbient × skyVisibility + Ambient)
-- so Brightness takes the original's sun / π, OutdoorAmbient + Ambient its sky fill / π
-- on an upward face (the ground, roofs and decks most of an overhead frame shows) and
-- ColorShift_Bottom its ground bounce. Roblox derives the sun's own colour from the
-- time of day, which takes the place of the original's warm key (see Look.apply).
--
-- The original's drawn sky is its gradient here, painted into the Sky's faces (`skyFace`;
-- the overhead camera, looking 52 degrees down through a 21.5-degree half field of view,
-- never sees it), and its aerial haze over the far scenery is baked into the exported
-- colours as first person sees it (export-levels haze.rs).
-- Not mapped, for want of a Roblox equivalent: the sky's clouds, drawn ranges and
-- brighter sunward side (Roblox's own sun glare stands in), cloud shadows, the sky rim
-- light, the dome's directional fill (walls get a third of the sky), the fill's turn to
-- neutral grey in sunlight, contact-hardening shadow penumbrae, its ambient occlusion
-- (Roblox's Future lighting occludes OutdoorAmbient by itself), the grade's red hulls kept
-- from pink (its lime and earth steps are in the exported colours), split
-- toning, sharpening and dithering.

local Lighting = game:GetService("Lighting")

local Look = {}

type Theme = {
	-- theme.rs `ThemeLook`: where the sun stands seen from the arena centre (metres,
	-- x/z as the port's X/Z, y up), its colour and intensity, and the hemisphere fill.
	sunPosition: Vector3,
	sunColor: number,
	sunIntensity: number,
	fillColor: number,
	fillGround: number,
	fillIntensity: number,
	-- `Atmosphere`: the sky's zenith and horizon (what thick haze becomes) times its
	-- intensity, the cool aerial tint thin haze shifts toward, the exposure and the
	-- sun's halo.
	zenith: number,
	horizon: number,
	skyIntensity: number,
	aerial: number,
	exposure: number,
	-- `Haze`: extinction per metre near the ground and where it begins, the most it
	-- hides, the far layer's extinction and start, the sunward glow and the low mist.
	hazeDensity: number,
	hazeStart: number,
	hazeMax: number,
	farDensity: number,
	farStart: number,
	sunScatter: number,
	mist: number,
	-- `Ground::bounce`: share of the sun's brightness reaching shade off the ground.
	bounce: number,
	-- `Grade`: gain, saturation, vibrance (extra saturation for muted colours) and contrast.
	gain: Color3,
	saturation: number,
	vibrance: number,
	contrast: number,
}

-- Pine Village: a crisp, clear late morning (theme.rs `Theme::Village`). Extra levels
-- (`Theme::Custom`) take this look.
local VILLAGE: Theme = {
	sunPosition = Vector3.new(-52, 45, 20),
	sunColor = 0xffe9c5,
	sunIntensity = 5.6,
	-- Only just cool: the grade widens a blue one, which turned the shaded dirt to slate.
	fillColor = 0xaeb7be,
	fillGround = 0xb0a498,
	fillIntensity = 3.2,
	zenith = 0x2e6cc6,
	horizon = 0xc6dcee,
	skyIntensity = 1.15,
	aerial = 0x86a4c8,
	exposure = 0.84,
	hazeDensity = 0.0026,
	hazeStart = 55,
	hazeMax = 0.8,
	farDensity = 0.009,
	farStart = 135,
	sunScatter = 0.3,
	mist = 0.4,
	bounce = 0.14,
	-- The dirt streets keep their red-brown.
	gain = Color3.new(1, 0.97, 1),
	saturation = 1.18,
	vibrance = 0.45,
	contrast = 1.1,
}

-- Harbor Havoc: a low, golden late afternoon over a cool sea.
local HARBOR: Theme = {
	sunPosition = Vector3.new(-50, 30, 38),
	sunColor = 0xffc88c,
	sunIntensity = 6.2,
	fillColor = 0xb8bac0,
	fillGround = 0x8e8a82,
	fillIntensity = 2.3,
	zenith = 0x2e68c0,
	horizon = 0xe2dcd4,
	skyIntensity = 1.15,
	aerial = 0x7c9cc4,
	exposure = 1.25,
	hazeDensity = 0.002,
	hazeStart = 55,
	hazeMax = 0.8,
	farDensity = 0.009,
	farStart = 125,
	sunScatter = 0.3,
	mist = 0.35,
	bounce = 0.08,
	gain = Color3.new(1, 1, 1),
	saturation = 1.21,
	vibrance = 0.4,
	contrast = 1.1,
}

-- Dusty Dig: a bright, hot desert day under a raking sun.
local QUARRY: Theme = {
	sunPosition = Vector3.new(-50, 34, 29),
	sunColor = 0xfff0d2,
	sunIntensity = 5.4,
	fillColor = 0x9cb8dc,
	fillGround = 0xdcc2a2,
	fillIntensity = 2.65,
	zenith = 0x2a68c8,
	horizon = 0xd6dde4,
	skyIntensity = 1.1,
	aerial = 0xb69c86,
	exposure = 0.59,
	hazeDensity = 0.0022,
	hazeStart = 55,
	hazeMax = 0.78,
	farDensity = 0.0026,
	farStart = 110,
	sunScatter = 0.45,
	mist = 0.3,
	bounce = 0.3,
	gain = Color3.new(1, 1, 1),
	saturation = 1.18,
	vibrance = 0.3,
	contrast = 1.1,
}

-- The Neighborhood (Senda): a late afternoon in the foothills (SENDA_SUN, SENDA_FILL,
-- SENDA_FILL_GROUND) under `senda_atmosphere`'s warm dust.
local SENDA: Theme = table.clone(VILLAGE)
SENDA.sunPosition = Vector3.new(-50, 40, 32)
SENDA.sunColor = 0xffe2c0
SENDA.sunIntensity = 6.9
SENDA.fillColor = 0xa4b1c7
SENDA.fillGround = 0x9a968e
SENDA.fillIntensity = 3.7
SENDA.zenith = 0x3270c4
SENDA.horizon = 0xe6d8c4
SENDA.aerial = 0xa8a4a8
SENDA.exposure = 0.93
SENDA.hazeDensity = 0.0016
SENDA.farDensity = 0.007
SENDA.sunScatter = 0.4
SENDA.mist = 0.2
SENDA.bounce = 0.1
SENDA.saturation = 1.17
SENDA.vibrance = 0.32
SENDA.contrast = 1.18
SENDA.gain = Color3.new(1, 1, 1)

local THEMES: { [string]: Theme } = {
	Village = VILLAGE,
	Harbor = HARBOR,
	Quarry = QUARRY,
	Neighborhood = SENDA,
}

-- The share of the sky fill that still reaches the deepest crease: the original's
-- ambient occlusion never takes more than 35% of the light (output.wgsl
-- OCCLUSION_FLOOR). Roblox's Ambient lights every surface and OutdoorAmbient only
-- those that see the sky, so this share of the fill goes to Ambient and the rest to
-- OutdoorAmbient: open ground takes the whole fill, a hull's underside this share.
local OCCLUSION_FLOOR = 0.65
-- Gameplay cameras look steeply down, through which the original thins its haze to
-- this share (common.wgsl STEEP_RAY_RESIDUAL); and the far haze never hides more than
-- FAR_HAZE_MOST of a surface.
local STEEP_RAY_RESIDUAL = 0.3
local FAR_HAZE_MOST = 0.78
-- Roblox's Atmosphere.Density has no published extinction law. It is set to the share
-- of the original's haze a gameplay camera sees on ground this far from its eye, the
-- far side of the overview: the arena stays clear, the backdrop takes a faint tint.
local HAZE_REFERENCE_DISTANCE = 200
-- Atmosphere.Haze and Glare run 0..10 where the original's mist and sunward glow run
-- 0..1.
local ATMOSPHERE_SCALE = 10
-- Glossy finishes reflect the sky at this strength (standard.wgsl ATMOSPHERE_REFLECTION);
-- matte ones not at all, which Roblox's materials decide by their own roughness.
local SKY_REFLECTION = 0.45
-- Bloom only what is hotter than sunlit white: emissives, fire and the sun (theme.rs
-- `BLOOM`, strength and threshold in linear scene units, before exposure).
local BLOOM_STRENGTH = 0.12
local BLOOM_THRESHOLD = 3.0
-- Roblox's default bloom spread (pixels): the original's chain reaches a few tank
-- lengths, from a quarter to a sixteenth of the canvas.
local BLOOM_SIZE = 24
-- Roblox's default: the original's 3×3 tent gives penumbrae about 20 cm wide.
local SHADOW_SOFTNESS = 0.2
-- Roblox's lighting and tone mapper do not follow the formulas above at face value.
-- Measured on flat SmoothPlastic cards under Pine Village's light, against the
-- original's frames (its grass, earth and a mid-grey card's expected value): the sun's
-- Brightness must be this many times the formula's for a lit mid grey to land where
-- the original's filmic curve puts it ...
local SUN_CALIBRATION = 2.6
-- ... and its colour (ColorShift_Top) tints far harder than the original's warm key,
-- so it takes this share of the sun's hue (0 white, 1 the full colour).
local SUN_TINT = 0.5
-- ... and the whole frame still came out about a third of a stop dark against the
-- original's: over Pine Village's overview its earth's median value was 0.54 against
-- 0.62 and its meadows' 0.46 against 0.50. This many stops more put them at 0.61 and
-- 0.53 (more washed the meadows out: tone mapping takes saturation as it brightens).
local EXPOSURE_CALIBRATION = 0.25
-- ... and its tone mapper crushes what the sun misses: at the formula's value the
-- village's shaded grass came out at rgb 0, 16, 15 against the original's 19, 47, 27
-- and its shaded earth at 19, 15, 14 against 49, 40, 36, so tanks sank into black. The
-- sky fill takes this many times the formula's light, which lands both ...
local FILL_CALIBRATION = 2.4
-- ... and this share of the fill's hue: in full, its blue turned the sunlit meadow mint
-- (rgb 91, 141, 75 against 87, 136, 62).
local FILL_TINT = 0.45
-- Roblox dims and cools its own sun as it sinks, which the calibration above (made under
-- Pine Village's sun, 41 degrees up) does not see: under the harbor's 25-degree sun the
-- apron's lit concrete and lanes came out at about half the original's light and greyer
-- than its golden afternoon. Measured on the harbor's west spawn against the original's
-- frame from the same camera: extra exposure in stops, and the sun's tint share. At
-- 0.6 stops and 0.8 the concrete still came out about 9% bright and less golden than
-- the original's (red over blue 1.42 against 1.64). The stops are on top of
-- EXPOSURE_CALIBRATION, which this calibration predates: the harbor's total stays the
-- 0.5 it was measured at (with the calibration in full its apron's warm concrete came
-- out at median value 0.56 against the original's 0.46).
local MAP_SUN_CALIBRATION: { [string]: { stops: number, sunTint: number } } = {
	-- The original's later look (its tone curve's higher middle, warmer and closer suns)
	-- came out bright here: the Harbor's lit concrete at rgb 202, 175, 134 against 172,
	-- 145, 107 and its lanes at 132, 109, 75 against 114, 100, 84.
	Harbor = { stops = -0.3, sunTint = 0.9 },
	-- Half the sun's hue left Dusty Dig's soil pink; all of it, with the frame another
	-- 0.3 stops down, left the field dim and yellow (its sand 184, 116, 59 against 184,
	-- 136, 89).
	Quarry = { stops = -0.2, sunTint = 0.9 },
	-- Streets 154, 143, 143 against 147, 134, 118, but its roofs, which face the sun, were
	-- bleached: 231, 197, 176 against 188, 132, 95.
	Neighborhood = { stops = -0.46, sunTint = 1 },
	Village = { stops = -0.12, sunTint = SUN_TINT },
}
-- Roblox's Atmosphere hazes a steep overhead view far more than its Density suggests:
-- at the formula's value the field took a cool veil the original's frames lack.
local ATMOSPHERE_CALIBRATION = 0.3
-- The share of the original's haze the Atmosphere carries for each camera. The overhead
-- one looks steeply down, through which the original thins its haze to
-- STEEP_RAY_RESIDUAL, and Roblox's Atmosphere, measured from that view, takes
-- ATMOSPHERE_CALIBRATION of it on top. The seat in the turret looks along the ground,
-- where the original's haze runs at full strength (`haze_weights` level 1), but that
-- haze is in the far scenery's exported colours (export-levels haze.rs) and the pale
-- horizon in the Sky's faces: the Atmosphere at more than the overhead share would haze
-- the ranges twice (at the formula's full value a playtest washed them out), so the seat
-- keeps the overhead share.
local OVERHEAD_HAZE_SHARE = STEEP_RAY_RESIDUAL * ATMOSPHERE_CALIBRATION
local SEATED_HAZE_SHARE = OVERHEAD_HAZE_SHARE
-- The original's sky reflection rides on its own sky; Roblox's default skybox is a
-- saturated blue that turned glossy finishes (the creek above all) navy.
local SKY_REFLECTION_CALIBRATION = 0.35
-- How far the sun may miss the original's direction, degrees, before Look warns.
local SUN_TOLERANCE = 0.5

local function toLinear(channel: number): number
	return if channel <= 0.04045 then channel / 12.92 else ((channel + 0.055) / 1.055) ^ 2.4
end

local function toSrgb(channel: number): number
	local c = math.clamp(channel, 0, 1)
	return if c <= 0.0031308 then c * 12.92 else 1.055 * c ^ (1 / 2.4) - 0.055
end

-- An sRGB hex colour in linear light, times `scale` (color.rs `hex_to_linear_scaled`).
local function linear(hex: number, scale: number?): Vector3
	local s = scale or 1
	local r = bit32.extract(hex, 16, 8) / 255
	local g = bit32.extract(hex, 8, 8) / 255
	local b = bit32.extract(hex, 0, 8) / 255
	return Vector3.new(toLinear(r), toLinear(g), toLinear(b)) * s
end

-- A linear colour as the sRGB Color3 Roblox's lighting properties take.
local function color(value: Vector3): Color3
	return Color3.new(toSrgb(value.X), toSrgb(value.Y), toSrgb(value.Z))
end

local function luminance(value: Vector3): number
	return value.X * 0.2126 + value.Y * 0.7152 + value.Z * 0.0722
end

-- The original's haze over ground `distance` metres from the eye (common.wgsl
-- `haze_weights` at ground height outside the arena square), 0..1.
local function hazeAmount(theme: Theme, distance: number): number
	local near = theme.hazeDensity * math.max(distance - theme.hazeStart, 0)
	local farTravel = math.max(distance - theme.farStart, 0)
	local far = theme.farDensity * farTravel * farTravel / (farTravel + 40)
	local nearAmount = math.min(1 - math.exp(-near), theme.hazeMax)
	local farAmount = (1 - math.exp(-far)) * FAR_HAZE_MOST
	return math.min(1 - (1 - nearAmount) * (1 - farAmount), theme.hazeMax)
end

-- Roblox places the sun by ClockTime and GeographicLatitude (with the Earth's tilt);
-- rather than lean on an unpublished formula, search for the pair whose
-- Lighting:GetSunDirection() matches the original's: a grid, then a pattern search.
-- The original sets its sun by direction alone, and Roblox reaches every direction at
-- least as high above the horizon as its tilt.
-- Coarse-to-fine search over Roblox's ClockTime / GeographicLatitude: 7 × 16 = 112
-- coarse probes instead of 3,552, followed by pattern refinement (~40 probes), cached
-- per sun vector so repeated map builds take two property writes.
local SUN_GRID_LATITUDE = 30
local SUN_GRID_CLOCK = 1.5
local SUN_FINEST_CLOCK = 1e-4
local SUN_MOST_MOVES = 400
local sunSettings: { [string]: { clock: number, latitude: number, miss: number } } = {}

local function placeSun(toward: Vector3)
	local key = tostring(toward)
	local found = sunSettings[key]
	if not found then
		local target = toward.Unit
		local bestClock, bestLatitude, bestAlignment = 12, 0, -math.huge
		local function try(clock: number, latitude: number): boolean
			clock %= 24
			latitude = math.clamp(latitude, -90, 90)
			Lighting.ClockTime = clock
			Lighting.GeographicLatitude = latitude
			local alignment = Lighting:GetSunDirection():Dot(target)
			if alignment > bestAlignment then
				bestClock, bestLatitude, bestAlignment = clock, latitude, alignment
				return true
			end
			return false
		end
		for latitude = -90, 90, SUN_GRID_LATITUDE do
			for clock = 0, 24 - SUN_GRID_CLOCK, SUN_GRID_CLOCK do
				try(clock, latitude)
			end
		end
		local clockStep, latitudeStep = SUN_GRID_CLOCK, SUN_GRID_LATITUDE
		local moves = 0
		while clockStep > SUN_FINEST_CLOCK and moves < SUN_MOST_MOVES do
			moves += 1
			local moved = try(bestClock + clockStep, bestLatitude)
				or try(bestClock - clockStep, bestLatitude)
				or try(bestClock, bestLatitude + latitudeStep)
				or try(bestClock, bestLatitude - latitudeStep)
			if not moved then
				clockStep /= 2
				latitudeStep /= 2
			end
		end
		found = {
			clock = bestClock,
			latitude = bestLatitude,
			miss = math.deg(math.acos(math.clamp(bestAlignment, -1, 1))),
		}
		sunSettings[key] = found
		if found.miss > SUN_TOLERANCE then
			warn(string.format("Look: the sun misses the original's by %.2f degrees", found.miss))
		end
	end
	Lighting.ClockTime = found.clock
	Lighting.GeographicLatitude = found.latitude
end

-- Lighting's child of `className` (Roblox draws only one Atmosphere and one Sky), made
-- if missing.
local function child(className: string): any
	local existing = Lighting:FindFirstChildOfClass(className)
	if existing then
		return existing
	end
	local made = Instance.new(className)
	made.Parent = Lighting
	return made
end

export type Atmosphere = {
	density: number,
	offset: number,
	color: Color3,
	decay: Color3,
	haze: number,
	glare: number,
}

-- A map's Atmosphere for a camera `seated` of the way (0 overhead, 1 in the turret)
-- from the overhead view to first person's (see OVERHEAD_HAZE_SHARE).
function Look.atmosphere(mapId: string, seated: number): Atmosphere
	local theme = THEMES[mapId] or VILLAGE
	local t = math.clamp(seated, 0, 1)
	local share = OVERHEAD_HAZE_SHARE + (SEATED_HAZE_SHARE - OVERHEAD_HAZE_SHARE) * t
	return {
		density = hazeAmount(theme, HAZE_REFERENCE_DISTANCE) * share,
		offset = 0,
		color = color(linear(theme.horizon, theme.skyIntensity)),
		decay = color(linear(theme.aerial, theme.skyIntensity)),
		haze = theme.mist * ATMOSPHERE_SCALE * share,
		glare = theme.sunScatter * ATMOSPHERE_SCALE,
	}
end

local function applyAtmosphere(look: Atmosphere)
	local atmosphere = child("Atmosphere")
	atmosphere.Density = look.density
	atmosphere.Offset = look.offset
	atmosphere.Color = look.color
	atmosphere.Decay = look.decay
	atmosphere.Haze = look.haze
	atmosphere.Glare = look.glare
end

-- The seat's haze, set on this client's Atmosphere as the camera flies into the turret
-- (`seated` its share of the flight) and back. Overhead the server's values stand, so
-- this writes only while the seat's share or the map changes, once more on the way back
-- to 0, and again if the server's values replaced the seat's (a new map's build).
local seatedNow: { map: string?, seated: number, density: number? } =
	{ map = nil, seated = 0, density = nil }
function Look.seatAtmosphere(mapId: string, seated: number)
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
	if not atmosphere or (seated == 0 and seatedNow.seated == 0) then
		return
	end
	if
		seated == seatedNow.seated
		and mapId == seatedNow.map
		and atmosphere.Density == seatedNow.density
	then
		return
	end
	applyAtmosphere(Look.atmosphere(mapId, seated))
	seatedNow.map, seatedNow.seated, seatedNow.density = mapId, seated, atmosphere.Density
end

-- The sky's faces. The original draws its sky's gradient (common.wgsl `sky_dome`: the
-- zenith blending into the horizon by this power of 1 - up) ...
local SKY_HORIZON_EXPONENT = 3.2
-- ... and tone-maps it with its filmic curve (theme.rs `TONE`, gpu/mod.rs `tone_curve`,
-- output.wgsl `filmic`), the scene's mid grey landing on TONE_MID ...
local TONE_CONTRAST = 1.35
local TONE_SHOULDER = 0.98
local TONE_MID = 0.3
local TONE_WHITE = 3.6
local SCENE_MID = 0.18
local FILMIC_HUE_KEEP = 0.4
-- ... before its grade, which the ColorCorrectionEffect applies over the whole frame,
-- the sky included. The sky is a smooth elevation gradient; 64 px a side bilinearly
-- filters cleanly at a quarter of the memory and build time.
local SKY_FACE_SIZE = 64
-- Roblox's Sky faces by property, with the direction through each face's pixel
-- (`u` across from the left, `v` down from the top, both -1..1) as its elevation's sine:
-- only the gradient's rise from the horizon matters, so the side faces' azimuths and the
-- top face's turn do not.
local SKY_FACES = {
	SkyboxUpContent = "up",
	SkyboxDownContent = "down",
	SkyboxFrontContent = "side",
	SkyboxBackContent = "side",
	SkyboxLeftContent = "side",
	SkyboxRightContent = "side",
}

local TONE_CONTRAST_SHOULDER = TONE_CONTRAST * TONE_SHOULDER
local FILMIC_MID = SCENE_MID ^ TONE_CONTRAST
local FILMIC_MID_SHOULDER = SCENE_MID ^ TONE_CONTRAST_SHOULDER
local FILMIC_WHITE = TONE_WHITE ^ TONE_CONTRAST
local FILMIC_WHITE_SHOULDER = TONE_WHITE ^ TONE_CONTRAST_SHOULDER
local FILMIC_B = (FILMIC_WHITE - FILMIC_MID / TONE_MID)
	/ (FILMIC_WHITE_SHOULDER - FILMIC_MID_SHOULDER)
local FILMIC_C = FILMIC_WHITE - FILMIC_WHITE_SHOULDER * FILMIC_B

local function filmicCurve(x: number): number
	if x <= 0 then
		return 0
	end
	return math.min(x ^ TONE_CONTRAST / (x ^ TONE_CONTRAST_SHOULDER * FILMIC_B + FILMIC_C), 1)
end

-- Pre-decoded linear zenith and horizon delta per theme, avoiding repeated hex decoding
-- inside skyFace's pixel loops.
type SkyColors = { zenith: Vector3, span: Vector3, exposure: number }
local skyColorsCache: { [Theme]: SkyColors } = {}

local function skyColorsOf(theme: Theme): SkyColors
	local cached = skyColorsCache[theme]
	if cached then
		return cached
	end
	local zenith = linear(theme.zenith, theme.skyIntensity)
	local horizon = linear(theme.horizon, theme.skyIntensity)
	cached = { zenith = zenith, span = horizon - zenith, exposure = theme.exposure }
	skyColorsCache[theme] = cached
	return cached
end

local function skyColorFrom(colors: SkyColors, up: number): Color3
	local towardHorizon = (1 - math.clamp(up, 0, 1)) ^ SKY_HORIZON_EXPONENT
	local scene = (colors.zenith + colors.span * towardHorizon) * colors.exposure
	-- `filmic`: the curve per channel, part of the way toward the brightest channel's
	-- curve with the others keeping their ratio (the sky is never hot enough to bleach).
	local peak = math.max(scene.X, scene.Y, scene.Z)
	local toned = Vector3.new(filmicCurve(scene.X), filmicCurve(scene.Y), filmicCurve(scene.Z))
	local kept = scene * (filmicCurve(peak) / math.max(peak, 1e-6))
	return color(toned + (kept - toned) * FILMIC_HUE_KEEP)
end

-- The original's sky `up` (the sine of the elevation; below the horizon its horizon
-- colour) on its display, before the grade.
function Look.skyColor(mapId: string, up: number): Color3
	return skyColorFrom(skyColorsOf(THEMES[mapId] or VILLAGE), up)
end

local function writePixel(pixels: buffer, at: number, r: number, g: number, b: number)
	buffer.writeu8(pixels, at, r)
	buffer.writeu8(pixels, at + 1, g)
	buffer.writeu8(pixels, at + 2, b)
	buffer.writeu8(pixels, at + 3, 255)
end

-- One Sky face (`kind` "up", "down" or "side") as RGBA bytes, rows from the top.
-- Exploits face symmetry and constant below-horizon rows to cut pixel evaluations by ~10x.
function Look.skyFace(mapId: string, kind: string, size: number): buffer
	local pixels = buffer.create(size * size * 4)
	local colors = skyColorsOf(THEMES[mapId] or VILLAGE)
	if kind == "down" then
		local sky = skyColorFrom(colors, -1)
		local r, g, b = math.round(sky.R * 255), math.round(sky.G * 255), math.round(sky.B * 255)
		for i = 0, size * size - 1 do
			writePixel(pixels, i * 4, r, g, b)
		end
		return pixels
	end
	local halfCol = math.ceil(size / 2)
	if kind == "side" then
		local horizon = skyColorFrom(colors, 0)
		local hr, hg, hb =
			math.round(horizon.R * 255), math.round(horizon.G * 255), math.round(horizon.B * 255)
		for row = 0, size - 1 do
			local v = (row + 0.5) / size * 2 - 1
			local rowBase = row * size
			if v >= 0 then
				for column = 0, size - 1 do
					writePixel(pixels, (rowBase + column) * 4, hr, hg, hb)
				end
			else
				local v2 = 1 + v * v
				for column = 0, halfCol - 1 do
					local u = (column + 0.5) / size * 2 - 1
					local up = -v / math.sqrt(v2 + u * u)
					local sky = skyColorFrom(colors, up)
					local r, g, b =
						math.round(sky.R * 255), math.round(sky.G * 255), math.round(sky.B * 255)
					writePixel(pixels, (rowBase + column) * 4, r, g, b)
					local mirror = size - 1 - column
					if mirror ~= column then
						writePixel(pixels, (rowBase + mirror) * 4, r, g, b)
					end
				end
			end
		end
		return pixels
	end
	-- "up": 4-way symmetric across horizontal and vertical midlines.
	local halfRow = math.ceil(size / 2)
	for row = 0, halfRow - 1 do
		local v = (row + 0.5) / size * 2 - 1
		local v2 = 1 + v * v
		local mirrorRow = size - 1 - row
		for column = 0, halfCol - 1 do
			local u = (column + 0.5) / size * 2 - 1
			local up = 1 / math.sqrt(v2 + u * u)
			local sky = skyColorFrom(colors, up)
			local r, g, b =
				math.round(sky.R * 255), math.round(sky.G * 255), math.round(sky.B * 255)
			local mirrorCol = size - 1 - column
			writePixel(pixels, (row * size + column) * 4, r, g, b)
			if mirrorCol ~= column then
				writePixel(pixels, (row * size + mirrorCol) * 4, r, g, b)
			end
			if mirrorRow ~= row then
				writePixel(pixels, (mirrorRow * size + column) * 4, r, g, b)
				if mirrorCol ~= column then
					writePixel(pixels, (mirrorRow * size + mirrorCol) * 4, r, g, b)
				end
			end
		end
	end
	return pixels
end

-- Each map's Sky faces as data-model content, built once on the server (yields) and
-- replicated with the Sky; nil where Roblox could not build them.
local skyFaces: { [string]: { [string]: Content }? } = {}
local function buildSky(mapId: string): { [string]: Content }?
	local key = if THEMES[mapId] then mapId else "Village"
	if skyFaces[key] ~= nil then
		return skyFaces[key]
	end
	local AssetService = game:GetService("AssetService")
	local built: { [string]: Content } = {}
	local made, problem = pcall(function()
		local byKind: { [string]: Content } = {}
		for property, kind in SKY_FACES do
			if not byKind[kind] then
				local size = Vector2.new(SKY_FACE_SIZE, SKY_FACE_SIZE)
				local image = AssetService:CreateEditableImage({ Size = size })
				image:WritePixelsBuffer(Vector2.zero, size, Look.skyFace(key, kind, SKY_FACE_SIZE))
				local result, content =
					AssetService:CreateDataModelContentAsync(Content.fromObject(image))
				image:Destroy()
				if result ~= Enum.CreateContentResult.Success then
					error(tostring(result))
				end
				byKind[kind] = content
			end
			built[property] = byKind[kind]
		end
	end)
	if not made then
		warn(`Look: the sky's faces failed: {problem}`)
	end
	skyFaces[key] = if made then built else nil
	return skyFaces[key]
end

-- Paints the map's sky into the Sky's faces, unless another map's build replaced the
-- map meanwhile.
local skyFor: string? = nil
local function paintSky(sky: Sky, mapId: string)
	skyFor = mapId
	task.spawn(function()
		local faces = buildSky(mapId)
		if not faces or skyFor ~= mapId then
			return
		end
		local faceTarget: any = sky
		for property, content in faces do
			local set, problem = pcall(function()
				faceTarget[property] = content
			end)
			if not set then
				warn(`Look: the Sky takes no {property}: {problem}`)
				return
			end
		end
	end)
end

function Look.apply(mapId: string)
	local theme = THEMES[mapId] or VILLAGE
	local mapSun = MAP_SUN_CALIBRATION[mapId] or { stops = 0, sunTint = SUN_TINT }

	-- The sun: Roblox's sun at the original's direction (`sun_position` toward the
	-- target at the origin). Its light, the original's sun / π, gives Brightness its
	-- luminance; Roblox's own time-of-day sun colour supplies the warmth (warmer for
	-- the harbor's lower sun, as the original's is), so ColorShift_Top stays black.
	placeSun(theme.sunPosition)
	local brightness = luminance(linear(theme.sunColor, theme.sunIntensity / math.pi))
	Lighting.Brightness = brightness * SUN_CALIBRATION
	Lighting.ColorShift_Top = Color3.new(1, 1, 1):Lerp(
		Color3.fromRGB(
			bit32.extract(theme.sunColor, 16, 8),
			bit32.extract(theme.sunColor, 8, 8),
			bit32.extract(theme.sunColor, 0, 8)
		),
		mapSun.sunTint
	)
	Lighting.GlobalShadows = true
	Lighting.ShadowSoftness = SHADOW_SOFTNESS

	-- The sky fill on an upward face: fillColor × fillIntensity / π.
	local fill = linear(theme.fillColor, theme.fillIntensity / math.pi) * FILL_CALIBRATION
	fill = (Vector3.one * luminance(fill)):Lerp(fill, FILL_TINT)
	Lighting.OutdoorAmbient = color(fill * (1 - OCCLUSION_FLOOR))
	Lighting.Ambient = color(fill * OCCLUSION_FLOOR)
	-- OutdoorAmbient carries the whole sky fill; Roblox's sky-derived fill would add a
	-- second one.
	Lighting.EnvironmentDiffuseScale = 0
	-- Roblox's environment specular also carries much of the light in shade: without it a
	-- roof slope facing away from the sun went from value 0.59 to 0.09. The leaf cards,
	-- which it turned teal, get a rough material instead (MeshData `dress`).
	Lighting.EnvironmentSpecularScale = SKY_REFLECTION * SKY_REFLECTION_CALIBRATION

	-- Ground bounce (gpu/mod.rs `atmosphere_uniform` `bounce`): the ground fill's hue at
	-- `bounce` × the sun's luminance / π, in full on a wall the sun misses. Roblox's
	-- opposite light reaches such a wall at cos(sun elevation) × Brightness.
	local ground = linear(theme.fillGround, theme.fillIntensity)
	local sunLevel = luminance(linear(theme.sunColor, theme.sunIntensity))
	local bounce = ground / math.max(luminance(ground), 1e-4) * (theme.bounce * sunLevel / math.pi)
	local across = math.sqrt(1 - theme.sunPosition.Unit.Y ^ 2)
	Lighting.ColorShift_Bottom = color(bounce / (brightness * SUN_CALIBRATION * across))

	-- The output: exposure in stops; the filmic curve lands scene mid grey 0.18 on
	-- display 0.30 (`TONE` mid); Roblox's own tone mapper stands in for it, with the
	-- stops measured per map above.
	Lighting.ExposureCompensation = math.log(theme.exposure, 2)
		+ EXPOSURE_CALIBRATION
		+ mapSun.stops

	-- Aerial haze. The original's atmosphere replaces its linear fog, as Roblox's
	-- Atmosphere does; thick haze takes the sky's horizon, thin haze away from the sun
	-- the cool aerial tint (`haze_tint_over`), so Color is the horizon and Decay (the
	-- hue away from the sun) the aerial tint. Offset 0 melts the distance into the sky
	-- as the original's far fade does.
	Lighting.FogStart = 0
	Lighting.FogEnd = 100000
	applyAtmosphere(Look.atmosphere(mapId, 0))

	-- The original's sky gradient (`skyFace`) with the sun shown, as the original draws
	-- its disc.
	local sky = child("Sky")
	sky.CelestialBodiesShown = true
	sky.StarCount = 0
	paintSky(sky, mapId)

	-- The grade (output.wgsl `grade`): saturation (its hue steps are in the exported
	-- colours, export-levels grade.rs; vibrance, measured, would only push the earth
	-- further toward orange), contrast about
	-- mid grey, the gain as the tint (the highlights' warm toning, at most 8-12% on the brightest
	-- tenth of a frame, is left out), no lift or vignette.
	local grade = child("ColorCorrectionEffect")
	grade.Enabled = true
	grade.Brightness = 0
	grade.Contrast = theme.contrast - 1
	grade.Saturation = theme.saturation - 1
	grade.TintColor = theme.gain

	local bloom = child("BloomEffect")
	bloom.Enabled = true
	bloom.Intensity = BLOOM_STRENGTH
	bloom.Threshold = BLOOM_THRESHOLD
	bloom.Size = BLOOM_SIZE

	-- The original has no sun rays, depth of field or blur over the field.
	for _, other in Lighting:GetChildren() do
		if
			other:IsA("SunRaysEffect")
			or other:IsA("DepthOfFieldEffect")
			or other:IsA("BlurEffect")
		then
			other.Enabled = false
		end
	end
end

return Look
