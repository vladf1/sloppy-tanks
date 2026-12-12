--!strict
-- What a moving tank leaves on the ground, ported from crates/render's effects/tracks.rs
-- (tread marks: one grouser's imprint every SPACING metres under each track, fading
-- out by TRACK_LIFETIME), effects/track_dust.rs (puffs of the ground's dust kicked up
-- behind the trailing end of each track, per map) and effects/track_gravel.rs (the
-- quarry's thrown chips), with the looks of effects/looks.rs and
-- shaders/effects/track_mark.wgsl and dust.wgsl. The client draws them (Tracks.luau);
-- this module decides where and when, from each tank's pose frame to frame. Metres,
-- seconds and radians; heading 0 faces +Z and forward is (sin h, cos h).

local GameData = require(script.Parent.GameData)

local TrackLook = {}

-- A mark keeps its strength for FULL_SECONDS, then fades out by TRACK_LIFETIME
-- (track_mark.wgsl).
TrackLook.TRACK_LIFETIME = 24
TrackLook.FULL_SECONDS = 4
-- Marks laid this far apart along each track (times the vehicle scale), centred this
-- far behind the hull's middle, the tracks this far either side of it.
TrackLook.SPACING = 0.42
TrackLook.MARK_BEHIND = 1.1
TrackLook.TRACK_SIDE = 1.0
-- One imprint's width across the track and length along it (times the scale), and the
-- height its face stands over the ground (MARK_HEIGHT).
TrackLook.MARK_WIDTH = 0.48
TrackLook.MARK_LENGTH = 0.24
TrackLook.MARK_HEIGHT = 0.075
-- The Hunter leaves a pair of overlapping, fainter tire trails. The dimensions
-- and spacing are private to tracks.rs, the strength is exported from it.
export type Imprint = { spacing: number, width: number, length: number, strength: number }
local TREAD: Imprint = {
	spacing = TrackLook.SPACING,
	width = TrackLook.MARK_WIDTH,
	length = TrackLook.MARK_LENGTH,
	strength = 1,
}
local TIRE: Imprint = {
	spacing = 0.16,
	width = 0.18,
	length = 0.3,
	strength = GameData.humveeTrackStrength,
}

function TrackLook.imprint(vehicle: string?): Imprint
	return if vehicle == "Humvee" then TIRE else TREAD
end

-- The marks' colour and opacity (looks.rs TRACK_COLOR, TRACK_OPACITY): a dark,
-- unlit print over the ground.
TrackLook.TRACK_COLOR = 0x283222
TrackLook.TRACK_OPACITY = 0.38
-- The shader feathers each imprint's edges and presses its middle deepest; a single
-- flat print stands for the part denser than half its peak (`side` and `press` past
-- their half-way points) at that part's mean opacity there: the imprint (0.35..1 along,
-- times the soft sides), the ground's grain (0.6 + 0.5 × noise) and the shader's 0.9.
TrackLook.PRINT_WIDTH = 0.78
TrackLook.PRINT_LENGTH = 0.85
TrackLook.PRINT_OPACITY = TrackLook.TRACK_OPACITY * 0.8 * 0.85 * 0.9
-- Planar travel (m), turn (rad) or lift of the hull's floor over its rest (m) beyond
-- which a pose is a teleport or a jump rather than driving (TELEPORT_DISTANCE,
-- TELEPORT_TURN; AIRBORNE_HEIGHT 1.25 over a hull resting at 0.65).
TrackLook.TELEPORT_DISTANCE = 5
TrackLook.TELEPORT_TURN = 0.8
TrackLook.AIRBORNE_LIFT = 0.6

-- `sim::math::angle_delta(a, b)`: b - a wrapped into -π..π.
local function angleDelta(a: number, b: number): number
	local d = b - a
	return math.atan2(math.sin(d), math.cos(d))
end
TrackLook.angleDelta = angleDelta

local function smoothstep(x: number, min: number, max: number): number
	if x <= min then
		return 0
	elseif x >= max then
		return 1
	end
	local t = (x - min) / (max - min)
	return t * t * (3 - 2 * t)
end

-- How strongly a mark `age` seconds old still shows (0..1).
function TrackLook.markStrength(age: number): number
	return 1 - smoothstep(age, TrackLook.FULL_SECONDS, TrackLook.TRACK_LIFETIME)
end

export type Pose = {
	x: number,
	z: number,
	heading: number,
	-- Travel since the last mark or puff (m), and the quarry's gravel cooldown (s).
	pending: number,
	gravelCooldown: number,
}

-- A tank's last pose; the marks and the dust each keep their own, as the original's
-- trails and dust do.
function TrackLook.newPose(x: number, z: number, heading: number): Pose
	return { x = x, z = z, heading = heading, pending = 0, gravelCooldown = 0 }
end

-- Lays the tread marks a tank left moving from `pose` to (x, z, heading) at vehicle
-- `scale`: `lay(x, z, angle)` for every imprint, both tracks, evenly spaced at any frame
-- rate; nothing across a teleport, a jump or while `airborne` (`TrackTrails::update`).
-- Updates `pose`.
function TrackLook.stamp(
	pose: Pose,
	x: number,
	z: number,
	heading: number,
	scale: number,
	airborne: boolean,
	lay: (x: number, z: number, angle: number) -> (),
	imprint: Imprint?
)
	local distance = math.sqrt((x - pose.x) ^ 2 + (z - pose.z) ^ 2)
	local turn = angleDelta(pose.heading, heading)
	local spacing = (imprint or TREAD).spacing * scale
	local length = distance + math.abs(turn) * 1.5 * scale
	if
		distance > TrackLook.TELEPORT_DISTANCE
		or math.abs(turn) > TrackLook.TELEPORT_TURN
		or airborne
	then
		pose.pending = 0
	elseif length > 1e-6 then
		-- Subdivide travel so marks stay evenly spaced at any frame rate.
		local d = spacing - pose.pending
		while d <= length do
			local u = d / length
			local angle = pose.heading + turn * u
			local sin, cos = math.sin(angle), math.cos(angle)
			local cx = pose.x + (x - pose.x) * u - sin * TrackLook.MARK_BEHIND * scale
			local cz = pose.z + (z - pose.z) * u - cos * TrackLook.MARK_BEHIND * scale
			for _, side in { -1, 1 } do
				local offset = side * TrackLook.TRACK_SIDE * scale
				lay(cx + cos * offset, cz - sin * offset, angle)
			end
			d += spacing
		end
		pose.pending = (pose.pending + length) % spacing
	end
	pose.x, pose.z, pose.heading = x, z, heading
end

-- Track dust (`TrackDust`) ------------------------------------------------------------

-- Puffs a tank keeps in the air at once across the field (TRACK_DUST_CAPACITY).
TrackLook.DUST_CAPACITY = 384
-- A frame step beyond which the dust waits for the next one (MAX_STEP, s), and the
-- contact speed (m/s) below which tracks raise none (MIN_CONTACT_SPEED).
TrackLook.MAX_STEP = 0.1
TrackLook.MIN_CONTACT_SPEED = 1.5
-- A puff rises this fast (m/s) from this height (m) as it drifts.
TrackLook.DUST_RISE = 0.3
TrackLook.DUST_START_HEIGHT = 0.25
-- A billboard is this much flatter than wide.
TrackLook.DUST_SQUASH = 0.65
-- Over its life a puff grows from 0.7 to 2.5 times its size (0.7 + age × 1.8), fades in
-- over its first twelfth and out linearly.
TrackLook.DUST_GROWTH = { 0.7, 2.5 }
TrackLook.DUST_FADE_IN = 1 / 12

export type DustLook = {
	color: number,
	-- Puff spacing along each track (m, times the vehicle scale) and peak opacity.
	spacing: number,
	peak: number,
	-- Puff lives (s): the least and the random span added.
	life: { number },
	-- Size multiplier, and whether chips of gravel fly too.
	size: number,
	gravel: boolean,
}

-- What a map's tracks kick up, or nil where they raise none: the per-map colour,
-- spacing and peak of `TrackDust::update`. Plain grass floors (the Stress Grid) and
-- Senda raise no dust; the village raises it only on its dirt roads.
function TrackLook.dustLook(mapId: string): DustLook?
	if mapId == "Neighborhood" or mapId == "StressTest" then
		return nil
	elseif mapId == "Quarry" then
		return {
			color = 0xd6a27a,
			spacing = 1.0,
			peak = 0.46,
			life = { 0.55, 0.2 },
			size = 1.15,
			gravel = true,
		}
	elseif mapId == "Harbor" then
		return {
			color = 0xaeb0ab,
			spacing = 3.0,
			peak = 0.12,
			life = { 0.45, 0.2 },
			size = 1,
			gravel = false,
		}
	end
	return {
		color = 0xe1caa2,
		spacing = 2.1,
		peak = 0.38,
		life = { 0.45, 0.2 },
		size = 1,
		gravel = false,
	}
end

-- The quarry's chips (track_gravel.rs): how many may fly at once, how fast they fall
-- (m/s²), and how soon (s) a tank may throw more; and their colour (looks.rs).
TrackLook.GRAVEL_CAPACITY = 192
TrackLook.GRAVEL_GRAVITY = 12
TrackLook.GRAVEL_COOLDOWN = 0.12
TrackLook.GRAVEL_COLOR = 0xb09c7b

-- The half length of a vehicle's track, from its middle to where dust leaves it (m,
-- times the scale).
function TrackLook.halfLength(vehicle: string?): number
	return if vehicle == "Scout" then 2.1 else 2.6
end

-- Kicks up dust behind a tank moving from `pose` to (x, z, heading) over `dt` seconds
-- with planar velocity (vx, vz) m/s, at vehicle `scale` (`TrackDust::update`):
-- `emit(x, z, vx, vz, strength)` for each puff at the trailing end of each track (the
-- rear driving forward, the front in reverse), thrown out sideways harder the more the
-- tank slews; `gravel(x, z, vx, vz, strength)` for the quarry's chips. `onGround(x, z)`
-- says whether that ground raises dust. Updates `pose`.
function TrackLook.stir(
	pose: Pose,
	x: number,
	z: number,
	heading: number,
	vx: number,
	vz: number,
	dt: number,
	scale: number,
	vehicle: string?,
	airborne: boolean,
	dust: DustLook,
	onGround: (x: number, z: number) -> boolean,
	emit: (x: number, z: number, vx: number, vz: number, strength: number) -> (),
	gravel: (x: number, z: number, vx: number, vz: number, strength: number) -> ()
)
	local step = math.min(dt, TrackLook.MAX_STEP)
	local distance = math.sqrt((x - pose.x) ^ 2 + (z - pose.z) ^ 2)
	local speed = math.sqrt(vx * vx + vz * vz)
	local turn = angleDelta(pose.heading, heading)
	local sin, cos = math.sin(heading), math.cos(heading)
	local forward = vx * sin + vz * cos
	local lateral = math.abs(vx * cos - vz * sin)
	local strength = math.clamp(math.abs(turn) / step / 2.4 + (lateral / (speed + 1)) * 0.6, 0, 1)
	local halfLength = TrackLook.halfLength(vehicle) * scale
	-- The faster of translation and belt travel during a pivot, not both added.
	local contactTravel = math.max(distance, math.abs(turn) * scale)
	local spacing = dust.spacing * scale
	pose.gravelCooldown -= step
	if
		dt > TrackLook.MAX_STEP
		or distance > TrackLook.TELEPORT_DISTANCE
		or math.abs(turn) > TrackLook.TELEPORT_TURN
		or airborne
		or contactTravel / step < TrackLook.MIN_CONTACT_SPEED
	then
		pose.pending = 0
	elseif contactTravel > 1e-6 then
		local threw = false
		local d = spacing - pose.pending
		while d <= contactTravel do
			local u = math.clamp(d / contactTravel, 0, 1)
			local angle = pose.heading + turn * u
			local s, c = math.sin(angle), math.cos(angle)
			for _, side in { -1, 1 } do
				local trackSpeed = forward - ((side * turn) / step) * scale
				local direction = if trackSpeed >= 0 then 1 else -1
				local px = pose.x + (x - pose.x) * u - s * halfLength * direction + c * side * scale
				local pz = pose.z + (z - pose.z) * u - c * halfLength * direction - s * side * scale
				if onGround(px, pz) then
					local spread = 0.45 + strength * 0.35
					local pvx = -s * direction * 0.4 + c * side * spread
					local pvz = -c * direction * 0.4 - s * side * spread
					if
						dust.gravel
						and pose.gravelCooldown <= 0
						and (strength > 0.25 or speed > 10)
					then
						gravel(px, pz, pvx * 1.5, pvz * 1.5, strength)
						threw = true
					end
					emit(px, pz, pvx, pvz, strength)
				end
			end
			if threw then
				pose.gravelCooldown = TrackLook.GRAVEL_COOLDOWN
			end
			d += spacing
		end
		pose.pending = (pose.pending + contactTravel) % spacing
	end
	pose.x, pose.z, pose.heading = x, z, heading
end

return TrackLook
