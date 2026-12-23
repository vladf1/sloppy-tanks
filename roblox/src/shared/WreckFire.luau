--!strict
-- How a wreck burns and how long it lies, ported from crates/render's
-- effects/wreck_fire.rs and crates/core's sim/wrecks.rs and sim/debris_cleanup.rs: the
-- fire follows the hull and takes hold only once it rests, flames burn for
-- BURN_SECONDS, smoke rises for SMOULDER_SECONDS and both die down before the hull
-- sinks away. The server keeps the wreck for its rest; the client draws the fire
-- (WreckFires.luau). Metres and seconds.

local WreckFire = {}

-- At most this many wrecks burn at once; a new one takes the oldest one's slot.
WreckFire.MAX_BURNING_WRECKS = 12
-- Flames burn this long; smoke keeps rising for longer.
WreckFire.BURN_SECONDS = 12
WreckFire.SMOULDER_SECONDS = 24
-- A smoke puff's trip up the column (s), the column's height over the trip and how far
-- above the opening's top it starts, over the flame tips.
WreckFire.SMOKE_CYCLE = 3.4
WreckFire.COLUMN_HEIGHT = 8.5
WreckFire.COLUMN_BASE = 1.6
-- The puffs a column holds over one trip.
WreckFire.SMOKE_PUFFS = 12
-- How the climb slows and the puff widens over the trip (powers of its share).
WreckFire.COLUMN_CLIMB = 0.94
WreckFire.COLUMN_WIDENING = 0.85
-- The main opening's flame reach per square root of its diameter (m). The port's
-- wrecks always lose their turret, so the open turret ring is the only opening that
-- burns (`wreck_vents` for a hull); the other vents' 1.45 m flames belong to whole
-- wrecks, which the port does not leave.
WreckFire.MAIN_FLAME_HEIGHT = 3.8
-- Flames stand this deep in their opening (m), and fill this share of its radius.
WreckFire.FLAME_SINK = 0.04
WreckFire.MOUTH_RADIUS = 0.94
-- A hull counts as at rest below this speed (m/s); once caught, only a throw that
-- lifts or drops it faster than THROWN_CLIMB (m/s) blows the fire out. The fire takes
-- hold and dies back at these rates (1/s).
WreckFire.REST_SPEED = 1.2
WreckFire.THROWN_CLIMB = 2.0
WreckFire.CATCH_RATE = 3.0
WreckFire.DOUSE_RATE = 5.0
-- A death whose hull was never found smokes after this delay (s).
WreckFire.UNFOUND_CATCH_SECONDS = 1.2
-- A wreck resting on its roof smokes, but its covered opening cannot vent flame.
WreckFire.UPTURNED = -0.3
-- A cleared wreck's fire and smoke die away this fast (1/s); a hull's fire dies down at
-- most this fast (1/s) as its cleanup nears; the smoke left once it has.
WreckFire.CLEAR_RATE = 0.9
WreckFire.DIE_DOWN_RATE = 4.0
WreckFire.DIED_DOWN_SMOKE = 0.45
-- The thrown turret trails smoke while it is this young (s).
WreckFire.TRAIL_SECONDS = 2.6
-- Seconds between releases of embers at full burn, and the most released at once.
WreckFire.EMBER_INTERVAL = { 0.22, 1.05 }
WreckFire.EMBER_MOST = 5
-- The firelight hangs this high over the opening (m) and carries this steady share of
-- the fire, whatever the flames' flicker.
WreckFire.FIRE_LIGHT_HEIGHT = 3.2
WreckFire.FIRE_LIGHT_SHARE = 0.8
-- Oily black smoke at the fire, paling to charcoal as it climbs.
WreckFire.SOOT = 0x1f1d1c
WreckFire.SOOT_HIGH = 0x3f3e3f
-- The original's wind (m/s), which leans the column.
WreckFire.WIND = Vector3.new(0.9, 0, -0.35)

-- A landed wreck rests this long before it sinks away over its last CLEANUP_SECONDS
-- (wrecks.rs WRECK_REST, debris_cleanup.rs DEBRIS_CLEANUP_SECONDS); its fire dies down
-- over the DIE_DOWN_SECONDS before that (WRECK_FIRE_DIE_DOWN_SECONDS).
WreckFire.WRECK_REST = 9
WreckFire.CLEANUP_SECONDS = 1
WreckFire.DIE_DOWN_SECONDS = 1.5

-- `a × b` wrapped to 32 bits, as Rust's `wrapping_mul` on the bits (`a`, `b` < 2^32).
local function mul32(a: number, b: number): number
	local low = bit32.band(a, 0xffff) * b
	local high = bit32.band(bit32.rshift(a, 16) * b, 0xffff)
	return bit32.band(low + bit32.lshift(high, 16), 0xffffffff)
end

-- The stable cosmetic hash a destroyed tank's aftermath is chosen by
-- (tank_destruction.rs `destruction_hash`), from the match `seed` (32 bits), the tank's
-- id and its deaths; it draws nothing from any random stream.
function WreckFire.destructionHash(seed: number, id: number, deaths: number): number
	local hash = bit32.bxor(seed, mul32(id, 0x9e3779b1), mul32(deaths, 0x85ebca6b))
	hash = mul32(bit32.bxor(hash, bit32.rshift(hash, 16)), 0x7feb352d)
	hash = mul32(bit32.bxor(hash, bit32.rshift(hash, 15)), 0x846ca68b)
	return bit32.bxor(hash, bit32.rshift(hash, 16))
end

-- Hunter wrecks stay in one piece. The original's four throws and direction
-- bit use a second hash so the choice is independent of the burnout roll.
-- sim/tank_destruction.rs humvee_tumble, in metres and radians per second.
local throws = {
	{ height = 0.5, pitch = 0, roll = 5.5, yaw = 0 },
	{ height = 1, pitch = 0.6, roll = 6, yaw = 0.5 },
	{ height = 1.6, pitch = 4.7, roll = 0.7, yaw = 0.4 },
	{ height = 1.3, pitch = 2.8, roll = 3.8, yaw = 1.4 },
}

function WreckFire.hunterTumble(seed: number, id: number, deaths: number)
	local hash = WreckFire.destructionHash(bit32.bxor(seed, 0x51ed270b), id, deaths)
	local direction = if bit32.band(hash, 4) ~= 0 then 1 else -1
	local motion = throws[1 + hash % #throws]
	return motion.height, motion.pitch * direction, motion.roll * direction, motion.yaw * direction
end

-- Roblox breakups: most hulls still land on their tracks. One in six
-- jumps and twists, one in six rolls around its own long axis. Choose
-- separately from burnout and from the bot decision stream.
function WreckFire.hullTumble(seed: number, id: number, deaths: number): (number?, Vector3?)
	local hash = WreckFire.destructionHash(bit32.bxor(seed, 0xa3847651), id, deaths)
	local style = hash % 6
	local direction = if bit32.band(hash, 8) == 0 then 1 else -1
	if style == 0 then
		return 2.25, Vector3.new(0.9, 4.8, 0.65) * direction
	elseif style == 1 then
		return 3.0, Vector3.new(0.45, 1.1, 6.4) * direction
	end
	return nil, nil
end

-- Whether this death is a quiet burnout rather than a violent breakup (`tank_burnout`):
-- one in five.
function WreckFire.burnout(seed: number, id: number, deaths: number): boolean
	return WreckFire.destructionHash(seed, id, deaths) % 5 == 0
end

-- `geometry::math::smoothstep(x, min, max)`.
function WreckFire.smoothstep(x: number, min: number, max: number): number
	if x <= min then
		return 0
	end
	if x >= max then
		return 1
	end
	local t = (x - min) / (max - min)
	return t * t * (3 - 2 * t)
end
local smoothstep = WreckFire.smoothstep

-- The fuel left with `left` seconds until the hull is removed: 1 until the die-down,
-- 0 once its sink begins.
function WreckFire.fuel(left: number): number
	return smoothstep(left - WreckFire.CLEANUP_SECONDS, 0, WreckFire.DIE_DOWN_SECONDS)
end

export type Burn = {
	age: number,
	-- 0 while the hull flies, rising to 1 once it has come to rest.
	settled: number,
	-- The fire has taken hold, and burns on until the hull is thrown again.
	caught: boolean,
	-- 0 while the wreck lies there; rises to 1 once it is gone.
	cleared: number,
	-- 1 while the hull has time left; falls to 0 as its cleanup nears.
	fuel: number,
}

function WreckFire.newBurn(): Burn
	return { age = 0, settled = 0, caught = false, cleared = 0, fuel = 1 }
end

-- One frame of a burn: `velocity` is the hull's (m/s, nil while its hull is unfound),
-- `standing` whether the wreck still lies there and `left` its seconds until removal,
-- if known. Returns false once the burn is over.
function WreckFire.step(
	burn: Burn,
	dt: number,
	velocity: Vector3?,
	standing: boolean,
	left: number?
): boolean
	dt = math.max(dt, 0)
	burn.age += dt
	if left then
		burn.fuel = math.max(WreckFire.fuel(left), burn.fuel - dt * WreckFire.DIE_DOWN_RATE)
	end
	if not standing then
		burn.cleared = math.min(burn.cleared + dt * WreckFire.CLEAR_RATE, 1)
	end
	if burn.age >= WreckFire.SMOULDER_SECONDS or burn.cleared >= 1 then
		return false
	end
	-- Fire takes hold on a hull at rest and is blown out when it is thrown again; a
	-- burning hull shoved along the ground burns on.
	local resting
	if not velocity then
		resting = burn.age >= WreckFire.UNFOUND_CATCH_SECONDS
	elseif burn.caught then
		resting = math.abs(velocity.Y) < WreckFire.THROWN_CLIMB
	else
		resting = velocity.Magnitude < WreckFire.REST_SPEED
	end
	if resting then
		burn.settled = math.min(burn.settled + dt * WreckFire.CATCH_RATE, 1)
	else
		burn.settled = math.max(burn.settled - dt * WreckFire.DOUSE_RATE, 0)
	end
	if burn.settled >= 1 then
		burn.caught = true
	elseif burn.settled <= 0 then
		burn.caught = false
	end
	return true
end

-- How strongly the opening burns (0..1); none out of an upturned hull's covered ring.
function WreckFire.fire(burn: Burn, upturned: boolean): number
	if upturned then
		return 0
	end
	local burnSeconds = WreckFire.BURN_SECONDS
	return smoothstep(burn.settled, 0, 1)
		* (1 - smoothstep(burn.age, burnSeconds * 0.55, burnSeconds))
		* (1 - burn.cleared)
		* burn.fuel
end

-- How thick the column stands (0..1): over a wreck at rest, thinning after the flames
-- and as the hull's fuel runs out.
function WreckFire.smoke(burn: Burn): number
	local age = burn.age
	local burnSeconds, smoulder = WreckFire.BURN_SECONDS, WreckFire.SMOULDER_SECONDS
	return smoothstep(burn.settled, 0, 1)
		* (1 - smoothstep(age, smoulder * 0.55, smoulder))
		* (1 - burn.cleared)
		* (WreckFire.DIED_DOWN_SMOKE + (1 - WreckFire.DIED_DOWN_SMOKE) * burn.fuel)
		* (0.55 + 0.45 * (1 - smoothstep(age, burnSeconds * 0.6, burnSeconds)))
end

-- How far a flame reaches above its opening (m): `radius` the opening's (m), `vigour`
-- the wreck's own (0.85..1.2) and `level` the fire.
function WreckFire.flameHeight(radius: number, vigour: number, level: number): number
	local reach = math.sqrt(2 * radius) * vigour * WreckFire.MAIN_FLAME_HEIGHT
	return reach * (0.18 + 0.82 * level)
end

-- A smoke puff `a` of the way up the column (0..1): its rise (m), its radius before the
-- wreck's vigour (m) and its opacity before the column's strength.
function WreckFire.puff(a: number): (number, number, number)
	local rise = WreckFire.COLUMN_HEIGHT * a ^ WreckFire.COLUMN_CLIMB
	local radius = 1 + 2.9 * a ^ WreckFire.COLUMN_WIDENING
	local opacity = smoothstep(a, 0, 0.08) * (1 - smoothstep(a, 0.35, 1)) * 0.85
	return rise, radius, opacity
end

return WreckFire
