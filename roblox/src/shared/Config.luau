--!strict
-- Gameplay balance, ported from crates/core/src/sim/{data,combat_rules,veterancy}.rs.
-- The Rust game works in metres; Roblox in studs. Every distance and speed here is
-- converted once with `M`, so the numbers beside it read as the original metres.

local M = 3 -- studs per metre

local Config = {}

Config.M = M

-- The original reference speed: V-Tanks' dodge ratio kept at a 19.2 m/s shell, the
-- 20% tank pacing and the shared 13% increase (data.rs `reference_speed`).
local BASE_SPEED_MULTIPLIER = 1.13
local BASE_STANDARD_SHELL_SPEED = 19.2
local function referenceSpeed(multiplier: number): number
	return ((BASE_STANDARD_SHELL_SPEED * 184) / 535) * multiplier * 1.2 * BASE_SPEED_MULTIPLIER
end

Config.Match = {
	roundTime = 300,
	scoreLimit = 100,
	teamSize = 6,
	respawnSeconds = 3,
	spawnProtection = 2,
	intermissionSeconds = 12,
}

Config.Arena = {
	half = 60 * M, -- the playable square's half size
	wallThickness = 2 * M,
	wallHeight = 2.2 * M,
}

Config.Driving = {
	acceleration = 100 * M, -- studs/s² of bounded track acceleration
	hullTurnSpeed = 3.5, -- rad/s: a quarter turn takes about 0.45 s
	reverseSpeed = 0.8, -- fraction of forward speed in reverse gear
	deadzone = 0.05,
	speedBoost = 1.5,
}

export type VehicleStats = {
	id: string,
	name: string,
	health: number,
	speed: number,
	mass: number,
	-- Hull footprint (studs): width across, length along, hull height.
	width: number,
	length: number,
	height: number,
	blurb: string,
}

local function vehicle(
	id: string,
	name: string,
	health: number,
	speedMultiplier: number,
	mass: number,
	widthM: number,
	lengthM: number,
	heightM: number,
	blurb: string
): VehicleStats
	return {
		id = id,
		name = name,
		health = health,
		speed = referenceSpeed(speedMultiplier) * M,
		mass = mass,
		width = widthM * M,
		length = lengthM * M,
		height = heightM * M,
		blurb = blurb,
	}
end

Config.Vehicles = {
	Scout = vehicle("Scout", "SKIPPER", 80, 1.24, 1.0, 1.9, 3.0, 0.75, "Fast and light"),
	Balanced = vehicle("Balanced", "BRUISER", 100, 1.0, 1.45, 1.95, 3.4, 0.85, "All-rounder"),
	Heavy = vehicle("Heavy", "BIG RIG", 140, 0.76, 2.5, 2.25, 3.9, 0.95, "Slow, tough"),
}
Config.VehicleOrder = { "Scout", "Balanced", "Heavy" }

export type WeaponStats = {
	id: string,
	label: string,
	unit: string,
	interval: number,
	damage: number,
	speed: number,
	bounces: number,
	color: Color3,
	perCrate: number,
	carryLimit: number,
	key: Enum.KeyCode?,
}

local function weapon(
	id: string,
	label: string,
	unit: string,
	interval: number,
	damage: number,
	speedM: number,
	bounces: number,
	color: number,
	perCrate: number,
	carryLimit: number
): WeaponStats
	return {
		id = id,
		label = label,
		unit = unit,
		interval = interval,
		damage = damage,
		speed = speedM * M,
		bounces = bounces,
		color = Color3.fromHex(string.format("%06x", color)),
		perCrate = perCrate,
		carryLimit = carryLimit,
	}
end

local standardSpeed = BASE_STANDARD_SHELL_SPEED * BASE_SPEED_MULTIPLIER
Config.Weapons = {
	Standard = weapon(
		"Standard",
		"STANDARD",
		"SHELLS",
		0.85,
		40,
		standardSpeed,
		0,
		0xffdf00,
		0,
		math.huge
	),
	Spread = weapon(
		"Spread",
		"SPREAD",
		"SPREAD VOLLEYS",
		1.1,
		27,
		17.6 * BASE_SPEED_MULTIPLIER,
		0,
		0xff38d4,
		18,
		36
	),
	Rocket = weapon(
		"Rocket",
		"ROCKET",
		"ROCKETS",
		1.3,
		65,
		13.6 * BASE_SPEED_MULTIPLIER,
		0,
		0xff591c,
		12,
		24
	),
	Ricochet = weapon(
		"Ricochet",
		"RICOCHET",
		"RICOCHET SHELLS",
		0.85,
		60,
		standardSpeed,
		3,
		0xb19afc,
		24,
		48
	),
	Piercing = weapon(
		"Piercing",
		"PIERCING",
		"PIERCING SHELLS",
		0.85,
		40,
		standardSpeed,
		0,
		0x54e6dc,
		24,
		48
	),
}
Config.AmmoOrder = { "Standard", "Spread", "Rocket", "Ricochet", "Piercing" }

Config.Combat = {
	playerFireRateMultiplier = 1.2,
	rapidReloadMultiplier = 0.5,
	spreadAngle = 0.19,
	projectileLifetime = 10,
	rocketBlastRadius = 5.3 * M,
	rocketTopSpeedMultiplier = 2.5,
	rocketAccelerationSeconds = 1.0,
	minimumBlastDamageFraction = 0.25,
	blastImpulse = 9 * M,
	shellHeight = 0.9 * M, -- shells fly level at this height over the ground
	shellRadius = 0.12 * M,
	interceptionRadius = 0.8 * M,
	interceptionBlastRadius = 3 * M,
	drumBlastRadius = 6 * M,
	drumDamage = 75,
	shieldCapacity = 120,
}

Config.Mine = {
	damage = 100,
	armSeconds = 0.8,
	lifetimeSeconds = 25,
	cooldownSeconds = 7,
	triggerRadius = 2.5 * M,
	blastRadius = 5.7 * M,
	perTank = 4,
}

export type PickupStats = {
	id: string,
	name: string,
	color: Color3,
	duration: number,
	ammo: string?,
}

local function pickup(
	id: string,
	name: string,
	color: number,
	duration: number,
	ammo: string?
): PickupStats
	return {
		id = id,
		name = name,
		color = Color3.fromHex(string.format("%06x", color)),
		duration = duration,
		ammo = ammo,
	}
end

Config.Pickups = {
	Rapid = pickup("Rapid", "RAPID FIRE", 0xffb02a, 20),
	Spread = pickup("Spread", "SPREAD AMMO", 0xff38d4, 0, "Spread"),
	Rocket = pickup("Rocket", "ROCKET AMMO", 0xff591c, 0, "Rocket"),
	Ricochet = pickup("Ricochet", "RICOCHET AMMO", 0xb19afc, 0, "Ricochet"),
	Piercing = pickup("Piercing", "PIERCING AMMO", 0x54e6dc, 0, "Piercing"),
	Shield = pickup("Shield", "SHIELD", 0x4f94ff, 20),
	Speed = pickup("Speed", "SPEED BOOST", 0xf2f53a, 20),
	Repair = pickup("Repair", "REPAIR", 0x2edb6e, 0),
	Laser = pickup("Laser", "LASER DEFENSE", 0xe6f6ff, 20),
}
Config.PickupRespawnSeconds = 13

-- The rare laser defense crate (data.rs `LASER_DEFENSE`): while it lasts, an enemy round
-- heading for the tank has an even chance of being zapped as it comes into range, one
-- zap per recharge. Its crate first appears 25 s into a round and returns after 45 s.
Config.LaserDefense = {
	chance = 0.5,
	range = 7 * M,
	threatRadius = 3 * M, -- rounds passing wider than this are left alone
	recharge = 0.2,
	initialDelay = 25,
	respawn = 45,
}
Config.PickupRadius = 1.6 * M

export type Rank = {
	name: string,
	xp: number,
	damage: number,
	fireRate: number,
	health: number,
	repair: number,
}

Config.Ranks = {
	{ name = "Rookie", xp = 0, damage = 1.0, fireRate = 1.0, health = 1.0, repair = 0 },
	{ name = "Veteran", xp = 300, damage = 1.1, fireRate = 1.1, health = 1.1, repair = 0 },
	{ name = "Elite", xp = 750, damage = 1.2, fireRate = 1.15, health = 1.15, repair = 0.01 },
	{ name = "Heroic", xp = 1500, damage = 1.3, fireRate = 1.2, health = 1.2, repair = 0.02 },
} :: { Rank }
Config.KillXp = 50
Config.RepairDelay = 5

function Config.rankFor(xp: number): (Rank, number)
	local index = 1
	for i, rank in Config.Ranks do
		if xp >= rank.xp then
			index = i
		end
	end
	return Config.Ranks[index], index
end

Config.Difficulty = {
	Easy = { reaction = 1.2, aimError = 1.2, reload = 1.1, damage = 0.9 },
	Normal = { reaction = 1.0, aimError = 1.0, reload = 1.0, damage = 1.0 },
	Hard = { reaction = 0.7, aimError = 0.65, reload = 0.85, damage = 1.15 },
}
Config.BotDifficulty = "Normal"

Config.Teams = {
	{ name = "BLUE", color = Color3.fromHex("008cff") },
	{ name = "RED", color = Color3.fromHex("ff303e") },
}

-- The overhead camera: fixed on the player's tank at about 52 degrees, default zoom
-- 34 m, looking straight at it. No lean, lag or automatic zoom (AGENTS.md). Metres,
-- seconds and radians, as in crates/render/src/presentation/view_settings.rs `CAMERA`
-- and `CAMERA_FEEL` and camera_rig.rs; Camera.luau converts with M.
Config.Camera = {
	-- Vertical field of view in degrees (`CAMERA.field_of_view`; the original's
	-- PerspectiveCamera takes it as fov_y, like Roblox's Camera.FieldOfView).
	fieldOfView = 43,
	-- "Zoom" is not the eye's distance: the eye sits zoom × (0, height, back) from the
	-- followed point (camera_rig.rs OVERHEAD_HEIGHT and OVERHEAD_BACK), atan(0.93 /
	-- 0.72) = 52.3 degrees down and zoom × 1.176 away.
	zoom = 34,
	minZoom = 17,
	maxZoom = 52,
	height = 0.93,
	back = 0.72,
	zoomStep = 2, -- per Shift + wheel notch (presentation/input.rs `ZOOM_STEP`)
	-- The followed point stands this high over the tank's ground position (FOLLOW_HEIGHT).
	followHeight = 0.7,
	-- The overview frames the arena's centre (at the ground) from ARENA × 1.8, and a
	-- larger map from as much further as it is larger (OVERVIEW_ZOOM, `frame_map`).
	overviewZoom = 60 * 1.8,
	-- Shake only when the viewer is hit or destroyed, and never roll (`CAMERA_FEEL`):
	-- trauma 0..1 decays linearly; the shake grows with its square.
	traumaDecay = 2,
	shakeAngles = { yaw = 0.007, pitch = 0.007 }, -- radians at full trauma
	shakeFrequency = 9, -- Hz of the two-sine noise
	shakeChannelSpacing = 37.1,
	hurtTraumaPerDamage = 0.008,
	maxHurtTrauma = 0.45,
	deathTrauma = 0.6,
	-- A hit also kicks the camera along the shot (m/s) on a spring (rad/s, damping ratio)
	-- that never carries it more than `maxKickOffset` metres.
	hurtKick = 3.5,
	kickFrequency = 15,
	kickDamping = 0.55,
	maxKickOffset = 0.35,
}

-- The vehicles' scale in the original (sim/model_data.rs `vehicle_scale`): its model
-- units times this are metres.
local VEHICLE_SCALE = {
	Scout = (3.59 / 2.3) * (1.95 / 3.66),
	Balanced = 1.95 / 2.42,
	Heavy = (3.5 / 2.5) * (1.95 / 3.66) * 1.15,
}
Config.VehicleScale = VEHICLE_SCALE

-- The camera mounted on the player's turret (view_settings.rs `FIRST_PERSON`,
-- `first_person_eye` and the seat's share of `CAMERA_FEEL`). Metres, seconds and radians
-- unless named otherwise; the eye's offsets are the original's model units, which the
-- vehicle's `scale` turns into metres.
Config.FirstPerson = {
	fieldOfView = 58,
	-- Where the eye sits in the turret (+Z ahead, +X left), behind the mantlet and raised
	-- like a commander standing in the hatch: `height` and `forward` per vehicle, then
	-- this far left of the gun's axis (so the barrel runs in from the lower right), this
	-- much lower and this much further ahead.
	eyes = {
		Scout = { height = 2.22, forward = -0.55, scale = VEHICLE_SCALE.Scout },
		Balanced = { height = 2.32, forward = -0.75, scale = VEHICLE_SCALE.Balanced },
		Heavy = { height = 2.36, forward = -0.7, scale = VEHICLE_SCALE.Heavy },
	},
	eyeSide = 0.3,
	eyeDrop = 0.05,
	eyeAhead = -0.1,
	-- A slight downward tilt shows the ground ahead without hiding the horizon.
	pitch = -0.1,
	-- Mouse travel turns the view; a touch drive stick's sideways push (and here a
	-- gamepad's right stick) turns it at this rate at full push.
	mouseRadiansPerPixel = 0.0032,
	stickTurnRadiansPerSecond = 2.4,
	-- The reticle floats on the shell lane `reticleRange` along the look, drawn as if
	-- `reticleDistance` from the eye at `reticleScale`.
	reticleDistance = 12,
	reticleScale = 0.3,
	reticleRange = 25,
	-- Pickups stand near eye height; fading them keeps tanks behind them visible.
	pickupOpacity = 0.7,
	-- Switching views flies the camera between the overhead pose and the eye; the gaze
	-- stays on the tank until this share of the flight, then swings to the turret.
	transitionSeconds = 0.8,
	transitionTurnStart = 0.4,
	-- Destroyed while seated, the camera eases out of the wreck to this far behind
	-- (along the look) and above the last eye, tilted down to watch it.
	destroyedBack = 13,
	destroyedRise = 4,
	destroyedPitch = -0.36,
	destroyedStepSeconds = 0.6,
	-- The seat's feel (`CAMERA_FEEL`): shake share, share of the hull's pitch and roll it
	-- rides, degrees it widens at full speed, and the tread sway (one cycle per
	-- `bobMetres` driven, its bob in metres and roll in radians at full speed). Sway and
	-- widening ease toward the tank's speed over `fullSpeed` at `swayRate` per second.
	shake = 0.55,
	tilt = 0.65,
	speedFieldOfView = 6,
	bobMetres = 3.2,
	bob = 0.045,
	swayRoll = 0.016,
	fullSpeed = 8,
	swayRate = 5,
}

return Config
