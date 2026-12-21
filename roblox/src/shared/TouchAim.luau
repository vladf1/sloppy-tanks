--!strict
-- The overhead fire stick in presentation/aim_assist.rs and shell_path.rs.
-- Client-side only: it chooses the same yaw and fire flag a pointer would send.
local Config = require(script.Parent.Config)
local Driving = require(script.Parent.Driving)

local M = Config.M
local LEAD = 0.5
local KEEP_TARGET = 1.4
local SNAP_REACH = 1.6 * M
local PULL_REACH = 4.5 * M
local PULL_ANGLE = 0.45
local LEAD_SLACK = 3 * M

local TouchAim = {}

export type Candidate = { tank: Model, angle: number, distance: number }
export type Leg = { start: Vector3, direction: Vector3, length: number, bounce: boolean }
export type Path = {
	legs: { Leg },
	target: Model?,
	hot: boolean,
	stopped: boolean,
	hitTank: boolean,
}

-- Inverse of the overhead ray through a pixel. While the camera flies back
-- from first person both halves of stick aiming must still use this same view.
function TouchAim.project(view: CFrame, size: Vector2, point: Vector3): Vector3
	local p = view:PointToObjectSpace(point)
	if p.Z >= 0 then
		return Vector3.new(0, 0, -p.Z)
	end
	local focal = size.Y / (2 * math.tan(math.rad(Config.Camera.fieldOfView) / 2))
	return Vector3.new(size.X / 2 - focal * p.X / p.Z, size.Y / 2 + focal * p.Y / p.Z, -p.Z)
end

function TouchAim.bearing(offset: Vector3, velocity: Vector3, speed: number): number
	local point = offset + velocity * (offset.Magnitude / speed * LEAD)
	return math.atan2(point.X, point.Z)
end

-- Keep the previous target unless another is clearly nearer. A drag chooses the
-- nearest lane to its direction. Remember even a partial pull for the next tap,
-- but return a lock only when tracking or fully snapped.
function TouchAim.choose(
	candidates: { Candidate },
	tracked: Model?,
	manual: number?
): (number?, Model?, boolean)
	local best, kept = nil, nil
	local closest = math.huge
	local angle = manual
	for _, candidate in candidates do
		if manual then
			local off = Driving.angleDelta(manual, candidate.angle)
			local miss = candidate.distance * math.abs(math.sin(off))
			if math.abs(off) <= PULL_ANGLE and miss < math.min(PULL_REACH, closest) then
				closest = miss
				best = candidate
				angle = manual + off * math.min(1, (PULL_REACH - miss) / (PULL_REACH - SNAP_REACH))
			end
		else
			if candidate.tank == tracked then
				kept = candidate
			end
			if candidate.distance < closest then
				closest = candidate.distance
				best = candidate
			end
		end
	end
	if not manual then
		if kept and kept.distance <= closest * KEEP_TARGET then
			best = kept
		end
		angle = best and best.angle
	end
	return angle, best and best.tank, best ~= nil and (not manual or closest <= SNAP_REACH)
end

-- A led target can drive onto the line. A wall before the target's projection
-- still stops the line, even if the target is standing right behind it.
function TouchAim.passes(legs: { Leg }, at: Vector3, length: number): boolean
	for _, leg in legs do
		local delta = at - leg.start
		local along = delta:Dot(leg.direction)
		local aside = delta.X * leg.direction.Z - delta.Z * leg.direction.X
		if
			leg.length > 0
			and along >= 0
			and along <= leg.length
			and math.abs(aside) <= length / 2 + LEAD_SLACK
		then
			return true
		end
	end
	return false
end

return TouchAim
