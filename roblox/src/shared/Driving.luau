--!strict
-- Track steering, ported from crates/core/src/sim/tank_driving.rs `drive_hull`. The
-- stick names a world direction; the hull turns toward the nearer end of itself and
-- drives, shedding speed through sharp turns. Whoever owns the tank's physics runs
-- this: the player's client for their own tank, the server for bots.

local Config = require(script.Parent.Config)
local Relief = require(script.Parent.Relief)

local Driving = {}

local function angleDelta(from: number, to: number): number
	return (to - from + math.pi) % (2 * math.pi) - math.pi
end
Driving.angleDelta = angleDelta

-- The heading's forward direction on the X/Z plane: heading 0 faces +Z.
function Driving.forward(heading: number): Vector3
	return Vector3.new(math.sin(heading), 0, math.cos(heading))
end

-- The hull's orientation for a heading: its -Z (LookVector) faces forward.
function Driving.orientation(heading: number): CFrame
	return CFrame.Angles(0, heading + math.pi, 0)
end

function Driving.headingOf(cframe: CFrame): number
	local look = cframe.LookVector
	return math.atan2(look.X, look.Z)
end

export type DriveResult = { heading: number, velocity: Vector2 }

-- `move` is the stick in world X/Z (length up to 1). Returns the new heading and the
-- planar velocity the tracks pull toward.
function Driving.step(
	heading: number,
	move: Vector2,
	topSpeed: number,
	boosted: boolean,
	reverseGear: boolean,
	dt: number
): DriveResult
	local settings = Config.Driving
	local magnitude = move.Magnitude
	local speed = topSpeed * (if boosted then settings.speedBoost else 1)
	local drive = 0
	if magnitude > settings.deadzone then
		local desired = math.atan2(move.X, move.Y)
		local reverse = reverseGear and math.abs(angleDelta(heading, desired)) > math.pi / 2 + 1e-6
		local target = desired + (if reverse then math.pi else 0)
		local turn = angleDelta(heading, target)
		local maxTurn = settings.hullTurnSpeed * dt
		heading += math.clamp(turn, -maxTurn, maxTurn)
		local alignment = math.max(0, math.cos(angleDelta(heading, target)))
		drive = math.min(magnitude, 1)
			* speed
			* alignment
			* alignment
			* (if reverse then -settings.reverseSpeed else 1)
	end
	heading = (heading + math.pi) % (2 * math.pi) - math.pi
	return {
		heading = heading,
		velocity = Vector2.new(math.sin(heading) * drive, math.cos(heading) * drive),
	}
end

-- Rolling ground (Relief) carries a live hull at its own height and lean, not on the
-- slabs that hold up loose things: their lips would jolt it. This pull is what holds it
-- there, stiff enough to follow the steepest street at a boosted Scout's speed.
local STAND_RESPONSIVENESS = 120
local STAND_FORCE = 40 -- times the hull's weight

-- Stands a newly built `model` on rolling ground, its hull's middle `height` over it.
function Driving.stand(model: Model, heading: number, height: number)
	local hull = model.PrimaryPart
	if not hull or not Relief.active then
		return
	end
	local at = hull.Position
	model:PivotTo(Relief.frame(at.X, at.Z, Driving.orientation(heading), height))
	hull:SetAttribute("Standing", height)
	local stand = Instance.new("AlignPosition")
	stand.Name = "Stand"
	stand.Mode = Enum.PositionAlignmentMode.OneAttachment
	stand.Attachment0 = hull:FindFirstChild("Root") :: Attachment
	stand.ForceLimitMode = Enum.ForceLimitMode.PerAxis
	stand.ForceRelativeTo = Enum.ActuatorRelativeTo.World
	stand.MaxAxesForce = Vector3.new(0, hull.AssemblyMass * workspace.Gravity * STAND_FORCE, 0)
	stand.Responsiveness = STAND_RESPONSIVENESS
	stand.Position = hull.Position
	stand.Parent = hull
	local align = hull:FindFirstChild("Align") :: AlignOrientation?
	if align then
		align.CFrame = hull.CFrame.Rotation
	end
end

-- Point a tank's movers at the drive result. The LinearVelocity's force limit bounds
-- the acceleration, so knockback keeps its momentum as in the original's impulses.
function Driving.apply(model: Model, result: DriveResult)
	local hull = model.PrimaryPart
	if not hull then
		return
	end
	local mover = hull:FindFirstChild("Drive") :: LinearVelocity?
	local align = hull:FindFirstChild("Align") :: AlignOrientation?
	if mover then
		mover.PlaneVelocity = result.velocity
	end
	local facing = Driving.orientation(result.heading)
	local stand = hull:FindFirstChild("Stand") :: AlignPosition?
	if stand then
		local at = hull.Position
		local height = hull:GetAttribute("Standing") :: number
		local frame = Relief.frame(at.X, at.Z, facing, height)
		stand.Position = frame.Position
		-- The server lets go of a player's hull once its client drives it (Tanks.luau).
		if not stand.Enabled then
			stand.Enabled = true
		end
		facing = frame.Rotation
	end
	if align then
		align.CFrame = facing
	end
end

return Driving
