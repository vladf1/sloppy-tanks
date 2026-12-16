--!strict
-- The bots' roles and how hard they fight: the profiles and ammunition generated from
-- crates/core/src/sim/bot_personalities.rs (GameData), and ported by hand its roster,
-- cadence and fighting range, difficulty.rs (the Battle Setup tuning) and the constants
-- of ai.rs and bot_strategy.rs. Distances here are the original's metres; callers pass
-- studs where a function says so and it converts with Config.M. Angles are radians,
-- times seconds.

local Config = require(script.Parent.Config)
local GameData = require(script.Parent.GameData)

local M = Config.M

local BotRules = {}

-- Extra reaction time and aim spread only against new Team Battle drivers.
-- Career points advance with participation, even on a loss.
local STARTER_MARGIN = 0.25
function BotRules.starterScale(solo: boolean, points: number?): number
	if solo or points == nil then
		return 1
	end
	return 1 + STARTER_MARGIN * math.clamp(1 - points / Config.StarterPoints, 0, 1)
end

export type Profile = {
	chassis: string, -- the vehicle the role drives
	range: number, -- metres it keeps from its target while fighting
	sight: number, -- metres it sees, picks targets and fires within
	speed: number, -- share of the drive stick it pushes
	turn: number, -- turret slew, radians per second
	reload: number, -- seconds between its shots, before jitter and weapon floors
	aimError: number, -- the widest aim error it rolls, radians either side
	stationary: boolean, -- holds still inside its range instead of strafing
}

-- bot_personalities.rs `bot_profile_for` and `bot_ammo`, generated into GameData.
BotRules.profiles = {} :: { [string]: Profile }
-- Each role's favourite ammunition.
BotRules.favouriteAmmo = {} :: { [string]: string }
for role, data in GameData.bots do
	BotRules.profiles[role] = {
		chassis = data.chassis,
		range = data.range,
		sight = data.sight,
		speed = data.speed,
		turn = data.turn,
		reload = data.reload,
		aimError = data.aimError,
		stationary = data.stationary,
	}
	BotRules.favouriteAmmo[role] = data.ammo
end

-- The constants of ai.rs and bot_strategy.rs, private to them there.
BotRules.DECISION_MIN_SECONDS = 0.22
BotRules.DECISION_MAX_SECONDS = 0.42
BotRules.DECISION_STAGGER_SECONDS = 0.05 -- a new bot's first decision waits this per slot
BotRules.SPAWN_REACTION_SECONDS = 0.3
BotRules.TARGET_STICKINESS = 0.75
BotRules.HIT_ALARM_SECONDS = 4.0
BotRules.ATTACKER_PRIORITY = BotRules.TARGET_STICKINESS / 2
BotRules.MEMORY_SECONDS = 1.5
BotRules.AGGRESSIVE_MEMORY_SECONDS = 3.0
BotRules.REPAIR_SEEK_HEALTH_FRACTION = 0.4
BotRules.REPAIR_COLLECT_HEALTH_FRACTION = 0.8
BotRules.EFFECT_REFRESH_SECONDS = 2.0
BotRules.PREFERRED_AMMO_DISTANCE_BONUS = 3 -- metres
BotRules.MINE_RANGE = 17 -- metres
BotRules.SOLO_LEAD = 0.1
BotRules.LEAD = 0.65 -- share of the target's travel during the shell's flight aimed ahead
BotRules.FIRE_ANGLE = 0.2 -- radians the turret may still be off its aim when firing
BotRules.STATIONARY_FIRE_ANGLE = 0.13
BotRules.RELOAD_JITTER = { 0.1, 0.25 } -- seconds added to each shot's delay
BotRules.WEAPON_INTERVAL_FLOOR = 1.15 -- a bot never fires faster than this × the gun's interval
BotRules.ESCORT_OFFSET = 4 -- metres behind the escorted ally
BotRules.PATROL_ARRIVED = 2 -- metres
BotRules.FLANK_REACHED = 4 -- metres

-- bot_strategy.rs enemies_in_sight acquires an enemy as soon as its
-- contact hull enters the sight radius. The later fire check in ai.rs
-- still uses the distance to its centre. Project to the flat playfield.
function BotRules.hullInSight(from: Vector3, sight: number, hull: CFrame, size: Vector3): boolean
	local eye = hull:PointToObjectSpace(Vector3.new(from.X, hull.Position.Y, from.Z))
	local dx = math.max(0, math.abs(eye.X) - size.X / 2)
	local dz = math.max(0, math.abs(eye.Z) - size.Z / 2)
	return dx * dx + dz * dz <= sight * sight
end

-- ai.rs breach_target. Both the obstacle and its nearest standing part
-- must be on the intended route. A corner outside that arc is a detour.
BotRules.BREACH_FIRE_ANGLE = 0.15
local BREACH_RANGE = 14 * M
local BREACH_COSINE = math.cos(0.5)
function BotRules.onRoute(direction: Vector3, offset: Vector3, checkRange: boolean): boolean
	local distance = offset.Magnitude
	return (not checkRange or distance < BREACH_RANGE)
		and offset:Dot(direction) > distance * BREACH_COSINE
end

local function roster(team: number): { string }
	-- Matching frontline roles on each team, sniper and artillery alternating across
	-- the two backline slots. Team 1 is Blue.
	local blue = team == 1
	return {
		"Scout",
		"Guard",
		if blue then "Sniper" else "Artillery",
		"Heavy",
		"Minelayer",
		"Support",
		if blue then "Artillery" else "Sniper",
	}
end

-- A bot's role from its team slot and how many bots came before it (`bot_assignment`):
-- every tenth bot is ultra-aggressive.
function BotRules.assignment(slot: number, team: number, ordinal: number): (string, boolean)
	local list = roster(team)
	return list[slot % #list + 1], (ordinal + 1) % 10 == 0
end

-- Team Support slots have a dedicated vehicle. The profile itself remains
-- unchanged for Solo and for all other roles (tank_lifecycle.rs add_tank).
function BotRules.teamSeat(team: number, slot: number, humans: { number })
	local personality, ultra = BotRules.assignment(slot, team, BotRules.ordinal(team, slot, humans))
	return {
		slot = slot,
		personality = personality,
		ultra = ultra,
		vehicle = if personality == "Support"
			then "Humvee"
			else BotRules.profiles[personality].chassis,
	}
end

-- tank_lifecycle.rs add_tank: a Solo slot is its own bot ordinal. Support
-- drives the profile's Balanced tank, and no enemy is ultra-aggressive.
function BotRules.soloSeat(slot: number)
	local personality = BotRules.assignment(slot, 2, slot)
	return {
		slot = slot,
		personality = personality,
		ultra = false,
		vehicle = BotRules.profiles[personality].chassis,
	}
end

-- How many bots the original adds before the bot in `team`'s `slot`: it seats slot 0
-- of Blue, then of Red, then slot 1 of each and so on, players taking their team's
-- first slots (`humans[team]` of them).
function BotRules.ordinal(team: number, slot: number, humans: { number }): number
	local seat = slot * 2 + (team - 1)
	local count = 0
	for before = 0, seat - 1 do
		local beforeTeam = before % 2 + 1
		local beforeSlot = before // 2
		if beforeSlot >= (humans[beforeTeam] or 0) then
			count += 1
		end
	end
	return count
end

-- Roblox gives players more time to react and a wider margin to dodge.
-- Keep the exported profiles, mobility, damage and reload cadence intact.
local EASING = 1.15
local difficulties = {}
for id, base in Config.Difficulty do
	local tuning = table.clone(base)
	tuning.reaction *= EASING
	tuning.aimError *= EASING
	difficulties[id] = tuning
end

function BotRules.tuning(difficulty: string): { [string]: number }
	return difficulties[difficulty] or difficulties.Normal
end

-- The ammunition a bot loads when it sees its target (`preferred_ammo`): its favourite
-- while it lasts, else the first special it carries, else Standard.
function BotRules.preferredAmmo(personality: string, ammo: { [string]: number }): string
	local favourite = BotRules.favouriteAmmo[personality]
	if (ammo[favourite] or 0) > 0 then
		return favourite
	end
	for _, weapon in Config.AmmoOrder do
		if weapon ~= "Standard" and (ammo[weapon] or 0) > 0 then
			return weapon
		end
	end
	return "Standard"
end

-- Seconds between a bot's shots with `weapon` (`bot_reload`), before the difficulty.
function BotRules.reload(
	profile: Profile,
	ultra: boolean,
	jitter: number,
	weapon: string,
	rapid: boolean,
	fireRate: number
): number
	local base = profile.reload * (if ultra then 0.48 else 1)
	local floor = Config.Weapons[weapon].interval * BotRules.WEAPON_INTERVAL_FLOOR
	return math.max(base + jitter, floor)
		* (if rapid then Config.Combat.rapidReloadMultiplier else 1)
		/ fireRate
end

-- Radians per second the turret slews (ai.rs `turn_speed`).
function BotRules.turretTurnSpeed(profile: Profile, aggressive: boolean, solo: boolean?): number
	if solo then
		return 1.5
	end
	return if aggressive then math.max(5.2, profile.turn * 1.4) else profile.turn
end

-- Share of the drive stick a bot pushes (ai.rs `movement_scale`).
function BotRules.movementScale(profile: Profile, aggressive: boolean, solo: boolean?): number
	if solo then
		return 0.65
	end
	return if aggressive then math.min(1, profile.speed * 1.35 + 0.15) else profile.speed
end

-- How far the turret may be off its aim when it fires.
function BotRules.fireAngle(profile: Profile): number
	return if profile.stationary then BotRules.STATIONARY_FIRE_ANGLE else BotRules.FIRE_ANGLE
end

-- Seconds a bot takes before firing on a new target (bot_strategy.rs `react_to`), drawn
-- with `random` (a 0..1 roll) and scaled by the difficulty.
function BotRules.reaction(
	aggressive: boolean,
	tuning: { [string]: number },
	random: number,
	solo: boolean?
): number
	local low, high = 0.4, 0.8
	if solo then
		low, high = 1, 1.6
	elseif aggressive then
		low, high = 0.3, 0.5
	end
	return (low + (high - low) * random) * tuning.reaction
end

-- The aim error a decision rolls (bot_strategy.rs), from a 0..1 `random`, in radians.
-- Solo adds an independent roll before the difficulty scale.
function BotRules.aimError(
	profile: Profile,
	tuning: { [string]: number },
	random: number,
	soloRoll: number?
): number
	local extra = if soloRoll then (soloRoll * 2 - 1) * 0.2 else 0
	return ((random * 2 - 1) * profile.aimError + extra) * tuning.aimError
end

-- Seconds until the next shot may leave (ai.rs), with 0..1 rolls for the jitter.
function BotRules.fireDelay(
	profile: Profile,
	ultra: boolean,
	weapon: string,
	rapid: boolean,
	fireRate: number,
	tuning: { [string]: number },
	random: number,
	solo: boolean?
): number
	if solo then
		return (2 + random) * tuning.reload
	end
	local jitter = BotRules.RELOAD_JITTER[1]
		+ (BotRules.RELOAD_JITTER[2] - BotRules.RELOAD_JITTER[1]) * random
	return BotRules.reload(profile, ultra, jitter, weapon, rapid, fireRate) * tuning.reload
end

-- Where a fighting bot drives (`combat_movement`): toward its target beyond its range,
-- away inside it, else strafing to `strafe`'s side (or holding, for the stationary
-- roles). `dx`, `dz` lead to the target in studs; the result is a direction.
function BotRules.combatMovement(
	profile: Profile,
	ultra: boolean,
	dx: number,
	dz: number,
	strafe: number
): Vector2
	local d = math.sqrt(dx * dx + dz * dz)
	if d == 0 then
		d = 1
	end
	local range = (if ultra then 7 else profile.range) * M
	if d < range - 2 * M then
		return Vector2.new(-dx / d, -dz / d)
	end
	if d > range + 2.5 * M then
		return Vector2.new(dx / d, dz / d)
	end
	if profile.stationary and not ultra then
		return Vector2.zero
	end
	return Vector2.new((dz / d) * strafe, (-dx / d) * strafe)
end

-- How near a pickup must be for a bot to detour for it (bot_strategy.rs), metres.
function BotRules.pickupReach(profile: Profile, aggressive: boolean, engaged: boolean): number
	if profile.stationary and engaged then
		return 5
	elseif aggressive then
		return 7
	end
	return 12
end

-- Where a bot with nothing to fight heads (bot_strategy.rs): its flank waypoint, then a
-- random point deep on the enemy's side once there. `position` and the result are in
-- studs; `random` is a 0..1 roll used only for the deep point.
function BotRules.patrolGoal(
	team: number,
	slot: number,
	scale: number,
	position: Vector2,
	random: number
): Vector2
	local blue = team == 1
	local lanes = { -38, 0, 38 }
	local flank = Vector2.new(
		(if blue then 20 else -20) * scale,
		lanes[slot % 3 + 1] * (if blue then 1 else -1) * scale
	) * M
	if (position - flank).Magnitude < BotRules.FLANK_REACHED * M then
		return Vector2.new((if blue then 46 else -46) * scale, (-44 + 88 * random) * scale) * M
	end
	return flank
end

return BotRules
