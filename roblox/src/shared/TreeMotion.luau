--!strict
-- Geometry of a snapped tree, in studs. Its log is a cylinder running along local X
-- from the cut to the top. The exported crown bounds are in metres above the roots.
local Config = require(script.Parent.Config)

local TreeMotion = {}
local M = Config.M
-- sim/structure_physics.rs TIP_RATE, GROUND_TOUCH and tree_structure.rs TREE_LANDING_SPEED
local TIP_RATE = 0.35
local GROUND_TOUCH = 0.2 * M
local LANDING_SPEED = 3 * M

function TreeMotion.cut(at: Vector3, stump: number): (number, Vector3)
	-- Arena positions cover at shell height. The stump's roots reach below the floor.
	local ground = at.Y - Config.Combat.shellHeight
	return ground, Vector3.new(at.X, ground + stump * M, at.Z)
end

-- Start turning about the cut with the velocity that keeps the cut still.
function TreeMotion.tip(way: Vector3, pivot: Vector3, center: Vector3): (Vector3, Vector3)
	local spin = Vector3.new(0, 1, 0):Cross(way.Unit) * TIP_RATE
	return spin, spin:Cross(center - pivot)
end

-- The low corner of the moving bough's wood, ignoring its leaf cards.
function TreeMotion.touching(frame: CFrame, size: Vector3, ground: number): boolean
	local extent = math.abs(frame.RightVector.Y) * size.X
		+ math.abs(frame.UpVector.Y) * size.Y
		+ math.abs(frame.LookVector.Y) * size.Z
	return frame.Y - extent / 2 <= ground + GROUND_TOUCH
end

-- A hard stop near the floor, at the crown end of the cylinder. Clearing the
-- stump or striking a building partway down must not raise dust on the ground.
function TreeMotion.landed(frame: CFrame, size: Vector3, ground: number, change: Vector3): boolean
	local axis = frame.RightVector
	local rim = size.Y / 2 * math.sqrt(math.max(0, 1 - axis.Y * axis.Y))
	local low = frame.Y + axis.Y * size.X / 2 - rim
	-- Retain the horizontal impulse, but ignore gravity on a long frame.
	local stop = Vector3.new(change.X, math.max(0, change.Y), change.Z)
	return low <= ground + GROUND_TOUCH and stop.Magnitude > LANDING_SPEED
end

function TreeMotion.crown(
	frame: CFrame,
	height: number,
	ground: number,
	stump: number,
	bottom: number,
	top: number
): (Vector3, Vector3, number)
	local axis = frame.RightVector
	local center = frame.Position + axis * (((bottom + top) / 2 - stump) * M - height / 2)
	local along = Vector3.new(axis.X, 0, axis.Z)
	local direction = if along.Magnitude > 1e-3 then along.Unit else Vector3.xAxis
	return Vector3.new(center.X, ground, center.Z), direction, (top - bottom) * M * along.Magnitude
end

return TreeMotion
