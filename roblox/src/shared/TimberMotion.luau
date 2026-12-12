--!strict
-- A timber wall member between leaving its slots and coming to rest.
-- sim/structure_physics.rs settle_structure_debris, Damping and lay_down_on_edge.
-- Positions and linear speeds here use studs.
local Config = require(script.Parent.Config)

local TimberMotion = {}
local M = Config.M
local LANDING_SPEED = 1.5 * M -- timber_structure.rs WALL_DEBRIS
local LANDED_SETTLE, SETTLE_AFTER, CREEP_AFTER = 0.8, 2, 1.6
local LAY_AFTER, LAY_SLOWER, LAY_RATE = 1, 0.5 * M, 2.5
local ON_END, LAID_STICK = 0.7, 0.35
local LOOSE_THROW_OUT, LOOSE_THROW_UP = 1.6, 2.4
local LOOSE_REACH, LOOSE_CORE_SHARE, LOOSE_CORE_MAX = 1.8, 0.35, 1

-- Both timber beams and fallen cottage panels use throw_structure_debris.
function TimberMotion.radii(reach: number, minimum: number): (number, number)
	local far = reach * LOOSE_REACH
	return far, math.clamp(far * LOOSE_CORE_SHARE, minimum, LOOSE_CORE_MAX)
end

function TimberMotion.throw(out: Vector3, strength: number, parts: number): Vector3
	return Vector3.new(out.X * LOOSE_THROW_OUT, LOOSE_THROW_UP, out.Z * LOOSE_THROW_OUT)
		* (strength / math.sqrt(parts))
		* M
end

export type Motion = {
	previous: Vector3,
	previousAge: number,
	age: number,
	landed: number?,
	laying: boolean,
}

function TimberMotion.start(velocity: Vector3): Motion
	return { previousAge = 0, previous = velocity, age = 0, landed = nil, laying = false }
end

function TimberMotion.wake(motion: Motion, velocity: Vector3, age: number)
	motion.previous = velocity
	motion.previousAge = age
	motion.age = 0
	motion.landed = 0
	motion.laying = false
end

-- break_loose_body: a direct hit (piercing or inside the blast core)
-- splinters a fallen post. Beams, and posts further out, fly whole.
function TimberMotion.kick(beam: boolean, direct: boolean, out: Vector3, strength: number): Vector3?
	if direct and not beam then
		return nil
	end
	return TimberMotion.throw(out, strength, 1)
end

-- In Roblox the solver owns contact, so turn a slow upright member with
-- angular velocity and let its foot find the ground. Never rotate a propped
-- piece through a standing neighbour, or rewrite the assembly's transform.
function TimberMotion.tipping(motion: Motion, axis: Vector3, speed: number): boolean
	local steep = math.abs(axis.Y)
	if steep <= LAID_STICK then
		return false
	end
	return motion.laying or (motion.age >= LAY_AFTER and speed <= LAY_SLOWER and steep > ON_END)
end

-- A landing changes the body's speed sharply. Ignore downward acceleration:
-- a long frame under gravity is not contact. A second throw starts a fresh
-- settling clock at the new velocity without extending the debris lifetime.
function TimberMotion.step(
	motion: Motion,
	dt: number,
	velocity: Vector3,
	spin: Vector3,
	tip: Vector3?
): (Vector3, Vector3)
	motion.age += dt
	if not motion.landed then
		local delta = velocity - motion.previous
		if Vector3.new(delta.X, math.max(0, delta.Y), delta.Z).Magnitude > LANDING_SPEED then
			motion.landed = motion.age
		end
	end
	local since = if motion.landed then motion.age - motion.landed else 0
	local linear, angular = 0.1, 0.3
	motion.laying = tip ~= nil
	if tip then
		local flat = Vector3.new(tip.X, 0, tip.Z)
		local toward = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.xAxis
		spin = tip:Cross(toward).Unit * LAY_RATE
	elseif since > CREEP_AFTER then
		linear, angular = 6, 6
	elseif since > LANDED_SETTLE or motion.age > SETTLE_AFTER then
		linear, angular = 2, 3
	end
	velocity /= 1 + linear * dt
	motion.previous = velocity
	return velocity, spin / (1 + angular * dt)
end

return TimberMotion
