--!strict
-- ramming.rs RamHull, in studs. Only a tree or post whose exported
-- ThinShape has a radius can be run down. Check before the solver stops us.
local Config = require(script.Parent.Config)
local M = Config.M
local LOOKAHEAD = 3 / 60
local MARGIN = 0.05 * M
local MIN_SPEED = 0.5 * M
local SIDEWAYS = 0.8
local DRAG, MAX_DRAG = 0.2, 0.5
local Ramming = {}

function Ramming.meets(
	to: Vector3,
	radius: number,
	forward: Vector3,
	velocity: Vector3,
	stats: Config.VehicleStats,
	drive: number?
): Vector3?
	local speed = velocity.Magnitude
	local blocked = speed < MIN_SPEED
	if blocked then
		-- The solver may already have stopped the hull against the post.
		-- A command can only break touching cover, never extend the sweep.
		if not drive or math.abs(drive) < MIN_SPEED then
			return nil
		end
		velocity = forward * drive
	end
	if to:Dot(velocity) <= 0 then
		return nil
	end
	local right = Vector3.new(forward.Z, 0, -forward.X)
	local side = to:Dot(right)
	local front = to:Dot(forward) - stats.centerZ
	local width = stats.width / 2 + radius + MARGIN
	local length = stats.length / 2 + radius + MARGIN
	if math.abs(side) > width or math.abs(front) > length then
		if blocked then
			return nil
		end
		local ahead = velocity * LOOKAHEAD
		if
			math.abs(side - ahead:Dot(right)) > width
			or math.abs(front - ahead:Dot(forward)) > length
		then
			return nil
		end
	end
	return velocity.Unit + right * (if side < 0 then -SIDEWAYS else SIDEWAYS)
end

function Ramming.kept(mass: number, struck: number): number
	return (1 - math.min(MAX_DRAG, DRAG / mass)) ^ struck
end

return Ramming
