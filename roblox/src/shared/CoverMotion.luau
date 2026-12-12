--!strict
-- simulation.rs cover_parts and debris_physics.rs debris_material / blast_body.
-- Convert the material's friction to the mean with Rapier's 0.5 floor.
local Motion = {}
export type Profile = {
	mass: number,
	friction: number,
	bounce: number,
	blastSpeed: number,
	impulseLimit: number,
	rise: number,
}
local profiles: { [string]: Profile } = {
	-- quarry_barrier_shapes.rs DRAGON_TOOTH_MASS, at the quarry's 0.9 scale.
	Teeth = {
		mass = 9.6 * 0.9 ^ 3,
		friction = 0.575,
		bounce = 0.02,
		blastSpeed = 4,
		impulseLimit = 24,
		rise = 0.65,
	},
	Hedgehog = {
		mass = 6,
		friction = 0.725,
		bounce = 0.12,
		blastSpeed = 4,
		impulseLimit = 24,
		rise = 0.65,
	},
	Drum = {
		mass = 0.45,
		friction = 0.725,
		bounce = 0.12,
		blastSpeed = 14,
		impulseLimit = 12,
		rise = 0.85,
	},
}
function Motion.profile(kind: string): Profile?
	return profiles[kind]
end

function Motion.blast(
	profile: Profile,
	power: number,
	distance: number,
	reach: number
): (number, number)
	if power <= 0 or distance >= reach then
		return 0, 0
	end
	local strength = math.min(power / 60, 1.8) * (1 - distance / reach) ^ 2
	local impulse = math.min(profile.mass * profile.blastSpeed, profile.impulseLimit) * strength
	return impulse, impulse * profile.rise
end

return Motion
