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
-- Not mapped, for want of a Roblox equivalent: the original's drawn sky (gradient,
-- clouds, ridges; the overhead camera, looking 52 degrees down through a 21.5-degree
-- half field of view, never sees it; first person's pale sky and blue distance come
-- from the Atmosphere at full strength, `Look.seatAtmosphere`), cloud shadows, the sky rim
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
	-- `Atmosphere`: the sky's horizon (what thick haze becomes) times its intensity,
	-- the cool aerial tint thin haze shifts toward, the exposure and the sun's halo.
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
	-- `Grade`: saturation, vibrance (extra saturation for muted colours) and contrast.
	saturation: number,
	vibrance: number,
	contrast: number,
}

-- Pine Village: a crisp, clear late morning (theme.rs `Theme::Village`). Extra levels
-- (`Theme::Custom`) take this look.
local VILLAGE: Theme = {
	sunPosition = Vector3.new(-45, 46, 28),
	sunColor = 0xffeacc,
	sunIntensity = 4.0,
	fillColor = 0x9eb6da,
	fillGround = 0x8c8c5e,
	fillIntensity = 1.8,
	horizon = 0xc6dcee,
	skyIntensity = 1.15,
	aerial = 0x86a4c8,
	exposure = 1.06,
	hazeDensity = 0.0016,
	hazeStart = 55,
	hazeMax = 0.8,
	farDensity = 0.009,
	farStart = 135,
	sunScatter = 0.3,
	mist = 0.2,
	bounce = 0.08,
	saturation = 1.15,
	vibrance = 0.4,
	contrast = 1.1,
}

-- Harbor Havoc: a low, golden late afternoon over a cool sea.
local HARBOR: Theme = {
	sunPosition = Vector3.new(-50, 30, 38),
	sunColor = 0xffcf9c,
	sunIntensity = 3.9,
	fillColor = 0xa0b2cc,
	fillGround = 0x8e8a82,
	fillIntensity = 1.85,
	horizon = 0xe2dcd4,
	skyIntensity = 1.15,
	aerial = 0x7c9cc4,
	exposure = 1.15,
	hazeDensity = 0.0009,
	hazeStart = 55,
	hazeMax = 0.8,
	farDensity = 0.009,
	farStart = 125,
	sunScatter = 0.3,
	mist = 0.18,
	bounce = 0.08,
	saturation = 1.18,
	vibrance = 0.4,
	contrast = 1.1,
}

-- Dusty Dig: a bright, hot desert day under a raking sun.
local QUARRY: Theme = {
	sunPosition = Vector3.new(-50, 34, 29),
	sunColor = 0xffeedc,
	sunIntensity = 4.1,
	fillColor = 0x9cb4da,
	fillGround = 0xbc8862,
	fillIntensity = 1.55,
	horizon = 0xd6dde4,
	skyIntensity = 1.1,
	aerial = 0xb69c86,
	exposure = 0.86,
	hazeDensity = 0.0013,
	hazeStart = 55,
	hazeMax = 0.78,
	farDensity = 0.0026,
	farStart = 110,
	sunScatter = 0.45,
	mist = 0.16,
	bounce = 0.1,
	saturation = 1.12,
	vibrance = 0.3,
	contrast = 1.1,
}

-- The Neighborhood (Senda): the village's sky fill under an early-afternoon autumn sun
-- (SENDA_SUN, SENDA_FILL, SENDA_FILL_GROUND) and `senda_atmosphere`'s warmer haze.
local SENDA: Theme = table.clone(VILLAGE)
SENDA.sunPosition = Vector3.new(-42, 52, 36)
SENDA.sunColor = 0xffe8cc
SENDA.sunIntensity = 4.1
SENDA.fillGround = 0xa08e74
SENDA.horizon = 0xdcd8cc
SENDA.aerial = 0x92a2bc
SENDA.hazeDensity = 0.0018
SENDA.farDensity = 0.007
SENDA.sunScatter = 0.4

local THEMES: { [string]: Theme } = {
	Village = VILLAGE,
	Harbor = HARBOR,
	Quarry = QUARRY,
	Neighborhood = SENDA,
}

-- The share of the sky fill that still reaches the deepest crease: the original's
-- ambient occlusion never takes more than 55% of the light (output.wgsl
-- OCCLUSION_FLOOR). Roblox's Ambient lights every surface and OutdoorAmbient only
-- those that see the sky, so this share of the fill goes to Ambient and the rest to
-- OutdoorAmbient: open ground takes the whole fill, a hull's underside this share.
local OCCLUSION_FLOOR = 0.45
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
-- Roblox dims and cools its own sun as it sinks, which the calibration above (made under
-- Pine Village's sun, 41 degrees up) does not see: under the harbor's 25-degree sun the
-- apron's lit concrete and lanes came out at about half the original's light and greyer
-- than its golden afternoon. Measured on the harbor's west spawn against the original's
-- frame from the same camera: extra exposure in stops, and the sun's tint share.
local LOW_SUN_CALIBRATION: { [string]: { stops: number, sunTint: number } } = {
	Harbor = { stops = 0.6, sunTint = 0.8 },
}
-- Roblox's Atmosphere hazes a steep overhead view far more than its Density suggests:
-- at the formula's value the field took a cool veil the original's frames lack.
local ATMOSPHERE_CALIBRATION = 0.3
-- The share of the original's haze the Atmosphere carries for each camera. The overhead
-- one looks steeply down, through which the original thins its haze to
-- STEEP_RAY_RESIDUAL, and Roblox's Atmosphere, measured from that view, takes
-- ATMOSPHERE_CALIBRATION of it on top. The seat in the turret looks along the ground
-- (pitch -0.1 rad, its rays far shallower than common.wgsl's STEEP_RAY_HAZY), where the
-- original's haze runs at full strength (`haze_weights` level 1): the sky behind it
-- pales toward the horizon colour and the far ranges go to the aerial tint. Roblox's
-- Atmosphere still renders denser than the formula there (at the formula's full value a
-- playtest washed out the far ranges the original shows crisp), so the seat takes the
-- same calibration.
local OVERHEAD_HAZE_SHARE = STEEP_RAY_RESIDUAL * ATMOSPHERE_CALIBRATION
local SEATED_HAZE_SHARE = ATMOSPHERE_CALIBRATION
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
local SUN_GRID_LATITUDE = 5
local SUN_GRID_CLOCK = 0.25
local SUN_FINEST_CLOCK = 1e-4
local SUN_MOST_MOVES = 2000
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

function Look.apply(mapId: string)
	local theme = THEMES[mapId] or VILLAGE
	local lowSun = LOW_SUN_CALIBRATION[mapId] or { stops = 0, sunTint = SUN_TINT }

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
		lowSun.sunTint
	)
	Lighting.GlobalShadows = true
	Lighting.ShadowSoftness = SHADOW_SOFTNESS

	-- The sky fill on an upward face: fillColor × fillIntensity / π.
	local fill = linear(theme.fillColor, theme.fillIntensity / math.pi)
	Lighting.OutdoorAmbient = color(fill * (1 - OCCLUSION_FLOOR))
	Lighting.Ambient = color(fill * OCCLUSION_FLOOR)
	-- OutdoorAmbient carries the whole sky fill; Roblox's sky-derived fill would add a
	-- second one.
	Lighting.EnvironmentDiffuseScale = 0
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
	-- display 0.26 (`TONE` mid), about where an ACES fit does, so Roblox's own tone
	-- mapper stands in for it.
	Lighting.ExposureCompensation = math.log(theme.exposure, 2) + lowSun.stops

	-- Aerial haze. The original's atmosphere replaces its linear fog, as Roblox's
	-- Atmosphere does; thick haze takes the sky's horizon, thin haze away from the sun
	-- the cool aerial tint (`haze_tint_over`), so Color is the horizon and Decay (the
	-- hue away from the sun) the aerial tint. Offset 0 melts the distance into the sky
	-- as the original's far fade does.
	Lighting.FogStart = 0
	Lighting.FogEnd = 100000
	applyAtmosphere(Look.atmosphere(mapId, 0))

	-- A plain sky (Roblox's default skybox, paled by the Atmosphere; the original draws
	-- its own) with the sun shown, as the original draws its disc.
	local sky = child("Sky")
	sky.CelestialBodiesShown = true
	sky.StarCount = 0

	-- The grade (output.wgsl `grade`): saturation (its hue steps are in the exported
	-- colours, export-levels grade.rs; vibrance, measured, would only push the earth
	-- further toward orange), contrast about
	-- mid grey, no tint (the highlights' warm toning, at most 8-12% on the brightest
	-- tenth of a frame, is left out), no lift, gain or vignette.
	local grade = child("ColorCorrectionEffect")
	grade.Enabled = true
	grade.Brightness = 0
	grade.Contrast = theme.contrast - 1
	grade.Saturation = theme.saturation - 1
	grade.TintColor = Color3.new(1, 1, 1)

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
