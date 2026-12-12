--!strict
-- The planar part of sim/projectiles.rs and hitboxes.rs. Distances in studs,
-- velocities per second. All tests return time within the remaining sweep.
local Config = require(script.Parent.Config)
local Combat = Config.Combat
local Contacts = {}

function Contacts.entry(offset: Vector3, velocity: Vector3, radius: number, limit: number): number?
	local x, z = offset.X, offset.Z
	local c = x * x + z * z - radius * radius
	if c <= 0 then
		return 0
	end
	local vx, vz = velocity.X, velocity.Z
	local approach = x * vx + z * vz
	if approach >= 0 then
		return nil
	end
	local speed2 = vx * vx + vz * vz
	local disc = approach * approach - speed2 * c
	if disc < 0 then
		return nil
	end
	local t = (-approach - math.sqrt(disc)) / speed2
	return if t <= limit then t else nil
end

-- Sweep against the translated hull in its local frame. The interval must
-- overlap both slabs, including shots starting inside a close target.
local function slab(p: number, v: number, half: number): (number, number)
	if v == 0 then
		if math.abs(p) > half then
			return math.huge, -math.huge
		end
		return -math.huge, math.huge
	end
	local a, b = (-half - p) / v, (half - p) / v
	return math.min(a, b), math.max(a, b)
end

function Contacts.hull(
	offset: Vector3,
	relative: Vector3,
	forward: Vector3,
	stats: Config.VehicleStats,
	limit: number
): number?
	local radius = Combat.shellHitRadius
	local x, z = forward.X, forward.Z
	local a, b =
		slab(z * offset.X - x * offset.Z, z * relative.X - x * relative.Z, stats.width / 2 + radius)
	if a > limit or b < 0 then
		return nil
	end
	local c, d = slab(
		x * offset.X + z * offset.Z - stats.centerZ,
		x * relative.X + z * relative.Z,
		stats.length / 2 + radius
	)
	local enter = math.max(0, a, c)
	return if enter <= math.min(limit, b, d) then enter else nil
end

-- damage.rs explode applies impulse to the Rapier mass. The port's physical
-- masses use a different scale, so give each owner the equivalent delta-v.
function Contacts.push(flat: Vector3, factor: number, mass: number): Vector3
	return flat
		* (
			Combat.blastImpulse
			* factor
			/ (math.max(Combat.minimumBlastDistance, flat.Magnitude) * mass)
		)
end

function Contacts.laser(
	offset: Vector3,
	relative: Vector3,
	recharge: number,
	limit: number
): number?
	local speed2 = relative.X ^ 2 + relative.Z ^ 2
	local approach = offset.X * relative.X + offset.Z * relative.Z
	if speed2 < 1e-8 or approach >= 0 then
		return nil
	end
	local settings = Config.LaserDefense
	if offset.X ^ 2 + offset.Z ^ 2 - approach ^ 2 / speed2 > settings.threatRadius ^ 2 then
		return nil
	end
	local entry = Contacts.entry(offset, relative, settings.range, limit)
	if not entry then
		return nil
	end
	local t = math.max(entry, recharge)
	if t > limit or (t > entry and approach + speed2 * t >= 0) then
		return nil
	end
	return t
end

function Contacts.accelerate(velocity: Vector3, dt: number): Vector3
	local base = Config.Weapons.Rocket.speed
	local top = base * Combat.rocketTopSpeedMultiplier
	local speed = velocity.Magnitude
	if speed == 0 or speed >= top then
		return velocity
	end
	local acceleration = (top - base) / Combat.rocketAccelerationSeconds
	return velocity.Unit * math.min(top, speed + acceleration * dt)
end

return Contacts
