--!strict
-- Gameplay balance and the cameras, in studs. The numbers come from GameData, which
-- roblox/tools/export-levels generates from crates/core (sim/data.rs, combat_rules.rs,
-- veterancy.rs, simulation_rules.rs, difficulty.rs) and crates/render (view_settings.rs):
-- change them in the Rust game and regenerate, never here. What this module adds is the
-- conversion to studs (`M`), the Roblox field names, and the few rules the Rust code keeps
-- private to their algorithm or the port plays its own way, each marked where it stands.

local GameData = require(script.Parent.GameData)

local M = 3 -- studs per metre

local Config = {}

Config.M = M
-- Roblox career points for introductory pickup hints and Team Battle bot help.
Config.StarterPoints = 100

-- A lone Team launch waits for the same client recovery window on both ends.
Config.OpeningSeconds = 60
Config.TextureFetchSeconds = 12
Config.OpeningMeshTag = "OpeningMesh"
Config.PackedHouseMotionTag = "PackedHouseMotion"
Config.PackedHouseHandoffTag = "PackedHouseHandoff"
Config.ParkedHousesName = "HouseBodies"
Config.HouseSkinBurialMargin = 0.3 * M
Config.MeshCutoutTransparency = 0.02

local function hex(value: number): Color3
	return Color3.fromHex(string.format("%06x", value))
end

Config.Solo = GameData.solo
-- Set by Match only on an isolated Solo Assault server.
Config.SoloActive = false

Config.Match = {
	roundTime = GameData.match.roundTime,
	inputLeaseSeconds = GameData.match.inputLeaseSeconds,
	scoreLimit = GameData.match.scoreLimit,
	teamSize = GameData.maps.Village.teamSize,
	respawnSeconds = GameData.match.respawnSeconds,
	spawnProtection = GameData.match.spawnProtection,
}

Config.Arena = {
	half = GameData.arenaHalf * M, -- the playable square's half size
	-- The boundary walls' cover (LevelData `Boundary`).
	wallThickness = 2 * M,
	wallHeight = 2.2 * M,
}

Config.Driving = {
	acceleration = GameData.driving.acceleration * M, -- studs/s² of bounded track acceleration
	hullTurnSpeed = GameData.driving.hullTurnSpeed, -- rad/s: a quarter turn takes about 0.45 s
	reverseSpeed = GameData.driving.reverseSpeed, -- fraction of forward speed in reverse gear
	deadzone = 0.05, -- tank_driving.rs `DRIVE_DEADZONE` (private there)
	speedBoost = GameData.driving.speedBoost,
}

export type VehicleStats = {
	id: string,
	name: string,
	health: number,
	speed: number,
	mass: number,
	muzzleReach: number,
	muzzleHeight: number,
	centerZ: number,
	-- Hull footprint (studs): width across, length along, hull height. The original's
	-- hull collider and shell hit box take the hull's measured bounds (hitboxes.rs).
	width: number,
	length: number,
	height: number,
	blurb: string,
}

-- Battle Setup's line under each vehicle: the port's own.
local BLURBS = {
	Scout = "Fast and light",
	Balanced = "All-rounder",
	Heavy = "Slow, tough",
	Humvee = "Hunter",
}

local function vehicle(id: string): VehicleStats
	local data = GameData.vehicles[id]
	return {
		id = id,
		name = data.name,
		health = data.health,
		speed = data.speed * M,
		mass = data.mass,
		muzzleReach = data.muzzleReach * M,
		muzzleHeight = data.muzzleHeight * M,
		centerZ = data.hull.centerZ * M,
		width = data.hull.width * M,
		length = data.hull.length * M,
		height = data.hull.height * M,
		blurb = BLURBS[id],
	}
end

-- The Hunter belongs to Team Battle support bots only. VehicleOrder is the player menu.
Config.Hunter = GameData.hunter
Config.Vehicles = {
	Scout = vehicle("Scout"),
	Balanced = vehicle("Balanced"),
	Heavy = vehicle("Heavy"),
	Humvee = vehicle("Humvee"),
}
Config.VehicleOrder = { "Scout", "Balanced", "Heavy" }

export type WeaponStats = {
	id: string,
	label: string,
	unit: string,
	interval: number,
	damage: number,
	speed: number,
	modelScale: number,
	bounces: number,
	color: Color3,
	perCrate: number,
	carryLimit: number,
	key: Enum.KeyCode?,
}

local function weapon(id: string): WeaponStats
	local data = GameData.weapons[id]
	return {
		id = id,
		label = data.label,
		unit = data.unit,
		interval = data.interval,
		damage = data.damage,
		speed = data.speed * M,
		modelScale = data.modelScale,
		bounces = data.bounces,
		color = hex(data.color),
		perCrate = data.perCrate,
		carryLimit = data.carryLimit,
	}
end

-- Only the five player rounds cycle through the ammunition strip.
Config.AmmoOrder = { "Standard", "Spread", "Rocket", "Ricochet", "Piercing" }
Config.Weapons = {} :: { [string]: WeaponStats }
for _, id in Config.AmmoOrder do
	Config.Weapons[id] = weapon(id)
end

Config.Weapons.Tow = weapon("Tow")

local combat = GameData.combat
Config.Combat = {
	towTurnRate = combat.towTurnRate,
	pathTolerance = combat.pathTolerance * M,
	playerFireRateMultiplier = combat.playerFireRateMultiplier,
	rapidReloadMultiplier = combat.rapidReloadMultiplier,
	spreadAngle = combat.spreadAngle,
	projectileLifetime = combat.projectileLifetime,
	rocketBlastRadius = combat.rocketBlastRadius * M,
	rocketTopSpeedMultiplier = combat.rocketTopSpeedMultiplier,
	rocketAccelerationSeconds = combat.rocketAccelerationSeconds,
	minimumBlastDamageFraction = combat.minimumBlastDamageFraction,
	blastImpulse = combat.blastImpulse * M,
	minimumBlastDistance = combat.minimumBlastDistance * M,
	coverBlastAllowance = combat.coverBlastAllowance,
	contactsPerShot = combat.contactsPerShot,
	contactTimeEpsilon = combat.contactTimeEpsilon,
	muzzleClearance = combat.muzzleClearance * M,
	bounceClearance = combat.bounceClearance * M,
	shellHitRadius = GameData.structure.shellHitRadius * M,
	-- Reference height for cover and the visual shell radius. Shots travel
	-- at the selected vehicle's muzzle height.
	shellHeight = 0.9 * M,
	shellRadius = 0.12 * M,
	interceptionRadius = combat.interceptionRadius * M,
	interceptionBlastRadius = combat.interceptionBlastRadius * M,
	drumBlastRadius = combat.drumBlastRadius * M,
	drumDamage = combat.drumDamage,
	shieldCapacity = combat.shieldCapacity,
}

-- How shells and blasts meet the structures built of parts (structure_physics.rs), in
-- the original's metres: TimberWall works in them.
Config.Structure = GameData.structure

local mine = GameData.mine
Config.Mine = {
	damage = mine.damage,
	armSeconds = mine.armSeconds,
	lifetimeSeconds = mine.lifetimeSeconds,
	cooldownSeconds = mine.cooldownSeconds,
	triggerRadius = mine.triggerRadius * M,
	blastRadius = mine.blastRadius * M,
	radius = mine.radius * M,
}

export type PickupStats = {
	id: string,
	name: string,
	color: Color3,
	duration: number,
	ammo: string?,
}

Config.Pickups = {} :: { [string]: PickupStats }
for id, data in GameData.pickups do
	Config.Pickups[id] = {
		id = id,
		name = data.name,
		color = hex(data.color),
		duration = data.duration,
		-- An ammunition crate shares its round's id.
		ammo = if Config.Weapons[id] then id else nil,
	}
end
Config.PickupRespawnSeconds = GameData.pickupRespawnSeconds

-- The rare laser defense crate (data.rs `LASER_DEFENSE`): while it lasts, an enemy round
-- heading for the tank has an even chance of being zapped as it comes into range, one
-- zap per recharge. Its crate first appears 25 s into a round and returns after 45 s.
local laser = GameData.laserDefense
Config.LaserDefense = {
	chance = laser.chance,
	range = laser.range * M,
	threatRadius = laser.threatRadius * M, -- rounds passing wider than this are left alone
	recharge = laser.recharge,
	initialDelay = laser.initialDelay,
	respawn = laser.respawn,
}
-- A tank collects a crate whose centre lies within this of its own, on the plan
-- (simulation.rs, `SIMULATION_RULES.pickup_radius`).
Config.PickupRadius = GameData.pickupRadius * M

export type Rank = {
	name: string,
	xp: number,
	damage: number,
	fireRate: number,
	health: number,
	repair: number,
}

Config.Ranks = table.clone(GameData.ranks) :: { Rank }
Config.KillXp = GameData.killXp
Config.RepairDelay = GameData.repairDelay

function Config.rankFor(xp: number): (Rank, number)
	local index = 1
	for i, rank in Config.Ranks do
		if xp >= rank.xp then
			index = i
		end
	end
	return Config.Ranks[index], index
end

Config.Difficulty = GameData.difficulty
Config.BotDifficulty = "Normal"

Config.Teams = {}
for _, team in GameData.teams do
	table.insert(Config.Teams, { name = team.name, color = hex(team.color) })
end

-- The overhead camera: fixed on the player's tank at about 52 degrees, default zoom
-- 34 m, looking straight at it. No lean, lag or automatic zoom (AGENTS.md). Metres,
-- seconds and radians, as in crates/render/src/presentation/view_settings.rs `CAMERA`
-- and `CAMERA_FEEL` and camera_rig.rs; Camera.luau converts with M.
Config.Camera = {
	aimPlaneHeight = GameData.camera.aimPlaneHeight * M,
	reticleHeight = GameData.camera.reticleHeight * M,
	-- Vertical field of view in degrees (`CAMERA.field_of_view`; the original's
	-- PerspectiveCamera takes it as fov_y, like Roblox's Camera.FieldOfView).
	fieldOfView = GameData.camera.fieldOfView,
	-- "Zoom" is not the eye's distance: the eye sits zoom × (0, height, back) from the
	-- followed point (camera_rig.rs OVERHEAD_HEIGHT and OVERHEAD_BACK), atan(0.93 /
	-- 0.72) = 52.3 degrees down and zoom × 1.176 away.
	zoom = GameData.camera.zoom,
	minZoom = GameData.camera.minZoom,
	maxZoom = GameData.camera.maxZoom,
	height = 0.93,
	back = 0.72,
	zoomStep = GameData.camera.zoomStep, -- per Shift + wheel notch (presentation/input.rs `ZOOM_STEP`)
	-- The followed point stands this high over the tank's ground position (FOLLOW_HEIGHT).
	followHeight = 0.7,
	-- The overview frames the arena's centre (at the ground) from ARENA × 1.8, and a
	-- larger map from as much further as it is larger (OVERVIEW_ZOOM, `frame_map`).
	overviewZoom = GameData.arenaHalf * 1.8,
	-- Shake only when the viewer is hit or destroyed, and never roll (`CAMERA_FEEL`):
	-- trauma 0..1 decays linearly; the shake grows with its square.
	traumaDecay = GameData.cameraFeel.traumaDecay,
	-- Radians at full trauma.
	shakeAngles = { yaw = GameData.cameraFeel.shakeYaw, pitch = GameData.cameraFeel.shakePitch },
	shakeFrequency = GameData.cameraFeel.shakeFrequency, -- Hz of the two-sine noise
	shakeChannelSpacing = 37.1,
	hurtTraumaPerDamage = GameData.cameraFeel.hurtTraumaPerDamage,
	maxHurtTrauma = GameData.cameraFeel.maxHurtTrauma,
	deathTrauma = GameData.cameraFeel.deathTrauma,
	-- A hit also kicks the camera along the shot (m/s) on a spring (rad/s, damping ratio)
	-- that never carries it more than `maxKickOffset` metres.
	hurtKick = GameData.cameraFeel.hurtKick,
	kickFrequency = GameData.cameraFeel.kickFrequency,
	kickDamping = GameData.cameraFeel.kickDamping,
	maxKickOffset = GameData.cameraFeel.maxKickOffset,
}

-- The vehicles' scale in the original (sim/model_data.rs `vehicle_scale`): its model
-- units times this are metres.
local VEHICLE_SCALE = {
	Scout = GameData.vehicles.Scout.scale,
	Balanced = GameData.vehicles.Balanced.scale,
	Heavy = GameData.vehicles.Heavy.scale,
	Humvee = GameData.vehicles.Humvee.scale,
}
Config.VehicleScale = VEHICLE_SCALE

-- The camera mounted on the player's turret (view_settings.rs `FIRST_PERSON`,
-- `first_person_eye` and the seat's share of `CAMERA_FEEL`). Metres, seconds and radians
-- unless named otherwise; the eye's offsets are the original's model units, which the
-- vehicle's `scale` turns into metres.
Config.FirstPerson = {
	fieldOfView = GameData.firstPerson.fieldOfView,
	-- Where the eye sits in the turret (+Z ahead, +X left), behind the mantlet and raised
	-- like a commander standing in the hatch: `height` and `forward` per vehicle, then
	-- this far left of the gun's axis (so the barrel runs in from the lower right), this
	-- much lower and this much further ahead.
	eyes = {
		Scout = {
			height = GameData.firstPerson.eyes.Scout.height,
			forward = GameData.firstPerson.eyes.Scout.forward,
			scale = VEHICLE_SCALE.Scout,
		},
		Balanced = {
			height = GameData.firstPerson.eyes.Balanced.height,
			forward = GameData.firstPerson.eyes.Balanced.forward,
			scale = VEHICLE_SCALE.Balanced,
		},
		Heavy = {
			height = GameData.firstPerson.eyes.Heavy.height,
			forward = GameData.firstPerson.eyes.Heavy.forward,
			scale = VEHICLE_SCALE.Heavy,
		},
	},
	eyeSide = GameData.firstPerson.eyeSide,
	eyeDrop = GameData.firstPerson.eyeDrop,
	eyeAhead = GameData.firstPerson.eyeAhead,
	-- A slight downward tilt shows the ground ahead without hiding the horizon.
	pitch = GameData.firstPerson.pitch,
	-- Mouse travel turns the view; a touch drive stick's sideways push (and here a
	-- gamepad's right stick) turns it at this rate at full push.
	mouseRadiansPerPixel = GameData.firstPerson.mouseRadiansPerPixel,
	stickTurnRadiansPerSecond = GameData.firstPerson.stickTurnRadiansPerSecond,
	-- The reticle floats on the shell lane `reticleRange` along the look, drawn as if
	-- `reticleDistance` from the eye at `reticleScale`.
	reticleDistance = GameData.firstPerson.reticleDistance,
	reticleScale = GameData.firstPerson.reticleScale,
	reticleRange = GameData.firstPerson.reticleRange,
	-- Pickups stand near eye height; fading them keeps tanks behind them visible.
	pickupOpacity = GameData.firstPerson.pickupOpacity,
	-- Switching views flies the camera between the overhead pose and the eye; the gaze
	-- stays on the tank until this share of the flight, then swings to the turret.
	transitionSeconds = GameData.firstPerson.transitionSeconds,
	transitionTurnStart = GameData.firstPerson.transitionTurnStart,
	-- Destroyed while seated, the camera eases out of the wreck to this far behind
	-- (along the look) and above the last eye, tilted down to watch it.
	destroyedBack = GameData.firstPerson.destroyedBack,
	destroyedRise = GameData.firstPerson.destroyedRise,
	destroyedPitch = GameData.firstPerson.destroyedPitch,
	destroyedStepSeconds = GameData.firstPerson.destroyedStepSeconds,
	-- The seat's feel (`CAMERA_FEEL`): shake share, share of the hull's pitch and roll it
	-- rides, degrees it widens at full speed, and the tread sway (one cycle per
	-- `bobMetres` driven, its bob in metres and roll in radians at full speed). Sway and
	-- widening ease toward the tank's speed over `fullSpeed` at `swayRate` per second.
	shake = GameData.cameraFeel.firstPersonShake,
	tilt = GameData.cameraFeel.firstPersonTilt,
	speedFieldOfView = GameData.cameraFeel.firstPersonSpeedFieldOfView,
	bobMetres = GameData.cameraFeel.firstPersonBobMetres,
	bob = GameData.cameraFeel.firstPersonBob,
	swayRoll = GameData.cameraFeel.firstPersonSwayRoll,
	fullSpeed = GameData.cameraFeel.fullSpeed,
	swayRate = GameData.cameraFeel.swayRate,
}

-- app.rs starting_zoom: a phone needs more of the field, especially upright.
local PHONE_ZOOM = 40

function Config.startingZoom(phone: boolean, size: Vector2): number
	if not phone then
		return Config.Camera.zoom
	end
	return if size.Y > size.X then Config.Camera.maxZoom else PHONE_ZOOM
end

return Config
