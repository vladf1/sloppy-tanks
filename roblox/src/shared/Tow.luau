--!strict
-- The Hunter's arcade projectile (sim/weapons.rs and sim/projectiles.rs).
-- The server owns the mark. Clients see short straight paths, never a target.
local Config = require(script.Parent.Config)
local Driving = require(script.Parent.Driving)

local Tow = {}

type TankLife = { life: number, alive: boolean, team: number }

-- A respawn reuses the same tank record. A mark belongs only to its original life.
function Tow.valid(team: number, target: TankLife?, life: number?): boolean
	return target ~= nil
		and target.alive
		and target.team ~= team
		and (life == nil or target.life == life)
end

-- Once per simulation step. The projectile keeps its speed and stays level.
function Tow.turn(velocity: Vector3, offset: Vector3, dt: number): Vector3
	local speed = velocity.Magnitude
	if speed == 0 then
		return velocity
	end
	local heading = math.atan2(velocity.X, velocity.Z)
	local desired = math.atan2(offset.X, offset.Z)
	local limit = Config.Combat.towTurnRate * dt
	local turn = math.clamp(Driving.angleDelta(heading, desired), -limit, limit)
	return Driving.forward(heading + turn) * speed
end

-- net/shot_paths.rs strays: refresh a straight path only when the drawn heading
-- or either end of this step would drift visibly. The speed never changes.
local HEADING_TOLERANCE = 0.05
export type Path = { position: Vector3, velocity: Vector3, age: number }

function Tow.changePath(
	path: Path,
	position: Vector3,
	velocity: Vector3,
	age: number,
	dt: number
): boolean
	local errorAtStart = path.position + path.velocity * (age - path.age) - position
	local errorAtEnd = errorAtStart + (path.velocity - velocity) * dt
	local angle = Driving.angleDelta(
		math.atan2(path.velocity.X, path.velocity.Z),
		math.atan2(velocity.X, velocity.Z)
	)
	if
		errorAtStart.Magnitude <= Config.Combat.pathTolerance
		and errorAtEnd.Magnitude <= Config.Combat.pathTolerance
		and math.abs(angle) <= HEADING_TOLERANCE
	then
		return false
	end
	path.position, path.velocity, path.age = position, velocity, age
	return true
end

return Tow
