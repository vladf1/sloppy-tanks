--!strict
-- Builds a tank from parts: an invisible collision hull that carries the physics and
-- the movers, track or wheel visuals welded to it, and a turret on a Motor6D whose C0
-- turns it. The turret's -Z, like the hull's, faces where it points.

local Config = require(script.Parent.Config)
local Driving = require(script.Parent.Driving)
local MeshData = require(script.Parent.MeshData)
local TankGeometry = require(script.Parent.TankGeometry)

local M = Config.M
local TankModel = {}

-- Hunters are a separate export so the original tanks retain their uploaded chunk
-- ids. Both the muzzle lookup and the visible model must read the same group.
local groups: { [string]: MeshData.Group } = {}
function TankModel.meshes(vehicleId: string): MeshData.Group?
	local name = if vehicleId == "Humvee" then "Hunters" else "Tanks"
	if not groups[name] then
		local folder = MeshData.meshesFolder()
		local mod = folder and folder:FindFirstChild(name)
		if not mod then
			return nil
		end
		groups[name] = require(mod :: ModuleScript) :: MeshData.Group
	end
	return groups[name]
end

local TRACK_COLOR = Color3.fromRGB(38, 38, 36)
local METAL_COLOR = Color3.fromRGB(58, 60, 56)
local GROUND_CLEARANCE = 0.05 * M
-- How far the shell hitbox reaches above shell height, so a hull rocking on its
-- suspension still meets a level shell.
local HITBOX_MARGIN = 0.25 * M
-- The steering's angular acceleration limit (rad/s²). Unbounded torque let two hulls
-- spawned into each other fling apart; this still turns at full rate within a frame or
-- two and holds the hull upright against bumps.
local MAX_TURN_ACCELERATION = 400

-- The original model's origin (+Z ahead, raised over the ground under the hull's centre
-- as the original draws it: TankGeometry.MODEL_RISE) in the hull part's frame, whose -Z
-- is ahead. The hull part rests on the ground.
function TankModel.modelOrigin(hull: BasePart): CFrame
	return TankGeometry.modelOrigin(hull.Size.Y)
end

-- Where the original's muzzle sits in its model, turret straight ahead (studs; the
-- exported frames carry the vehicle's scale).
local function originalMuzzle(vehicleId: string, teamIndex: number): Vector3?
	local group = TankModel.meshes(vehicleId)
	local kinds = group and group.models[vehicleId]
	local model = kinds and kinds[teamIndex]
	local index = model and MeshData.find(model, "muzzle")
	if not index then
		return nil
	end
	return MeshData.restFrames(model)[index].Position
end

local function part(name: string, size: Vector3, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.CanCollide = false
	-- hitboxes.rs tests the hull footprint alone. Hidden stand-ins (in
	-- particular the barrel) must never extend a hit or block a firing lane.
	p.CanQuery = false
	p.CanTouch = false
	p.Massless = true
	p.CastShadow = true
	return p
end

local function weld(base: BasePart, attached: BasePart, offset: CFrame)
	attached.CFrame = base.CFrame * offset
	attached.Parent = base.Parent
	local w = Instance.new("WeldConstraint")
	w.Part0 = base
	w.Part1 = attached
	w.Parent = attached
end

-- The team colour, muted toward a paint a tank would wear.
local function paint(team: Color3): Color3
	return team:Lerp(Color3.fromRGB(70, 78, 60), 0.35)
end

-- Stand-ins while the original meshes are loading or unavailable. The Hunter
-- follows the axle positions, cab roof and hood of models/humvee_model.rs.
local function hunterHull(hull: BasePart, body: Color3, teamColor: Color3, unit: number)
	local origin = TankModel.modelOrigin(hull)
	local function place(name: string, size: Vector3, position: Vector3, color: Color3)
		local piece = part(name, size * unit, color)
		weld(hull, piece, origin * CFrame.new(position * unit))
		return piece
	end
	place("Body", Vector3.new(1.85, 0.72, 4.78), Vector3.new(0, 0.72, 0), body)
	place(
		"Cab",
		Vector3.new(1.94, 0.57, 2.25),
		Vector3.new(0, 1.35, -0.16),
		Color3.fromHex("1f3a40")
	)
	place("Roof", Vector3.new(2.02, 0.12, 2.35), Vector3.new(0, 1.64, -0.16), body)
	place("TeamBand", Vector3.new(0.48, 0.04, 1.24), Vector3.new(0, 1.09, 1.63), teamColor)
	for _, side in { -1, 1 } do
		for _, axle in { -1.32, 1.3 } do
			local at = Vector3.new(side, 0.25, axle * 1.16)
			local wheel = place("Wheel", Vector3.new(0.31, 0.98, 0.98), at, TRACK_COLOR)
			wheel.Shape = Enum.PartType.Cylinder
			local hub = place("Hub", Vector3.new(0.33, 0.47, 0.47), at, body)
			hub.Shape = Enum.PartType.Cylinder
		end
	end
end

local function trackedHull(hull: BasePart, body: Color3, teamColor: Color3)
	local w, h, l = hull.Size.X, hull.Size.Y, hull.Size.Z
	-- Visible lower hull between the tracks, and the deck above them.
	local trackWidth = w * 0.24
	weld(
		hull,
		part("Body", Vector3.new(w - trackWidth * 2, h * 0.7, l * 0.96), body),
		CFrame.new(0, -h * 0.05, 0)
	)
	weld(
		hull,
		part("Deck", Vector3.new(w * 1.02, h * 0.28, l * 0.9), body),
		CFrame.new(0, h * 0.32, l * 0.02)
	)
	weld(
		hull,
		part(
			"Glacis",
			Vector3.new(w * 0.9, h * 0.25, l * 0.12),
			body:Lerp(Color3.new(0, 0, 0), 0.15)
		),
		CFrame.new(0, h * 0.18, -l * 0.47)
	)
	for _, side in { -1, 1 } do
		local track =
			part("Track", Vector3.new(trackWidth, h * 0.72, l), TRACK_COLOR, Enum.Material.Slate)
		weld(hull, track, CFrame.new(side * (w / 2 - trackWidth / 2), -h * 0.12, 0))
		-- The team's band along the fender, so sides read at a glance from above.
		local band = part(
			"TeamBand",
			Vector3.new(trackWidth * 0.9, h * 0.06, l * 0.7),
			teamColor,
			Enum.Material.SmoothPlastic
		)
		weld(hull, band, CFrame.new(side * (w / 2 - trackWidth / 2), h * 0.48, 0))
	end
end

function TankModel.build(
	vehicleId: string,
	teamIndex: number,
	position: Vector3,
	heading: number
): Model
	local stats = Config.Vehicles[vehicleId]
	local teamColor = Config.Teams[teamIndex].color
	local body = paint(teamColor)
	local w, h, l = stats.width, stats.height, stats.length

	local model = Instance.new("Model")
	model.Name = stats.name

	local hull = part("Hull", Vector3.new(w, h, l), body)
	hull.Transparency = 1
	hull.CanQuery = true
	hull.CanCollide = true
	hull.Massless = false
	-- Frictionless: the tracks' mover alone drives and brakes the hull.
	local volume = w * h * l
	hull.CustomPhysicalProperties =
		PhysicalProperties.new(math.clamp(stats.mass * 600 / volume, 0.01, 100), 0, 0, 100, 100)
	hull.CFrame = CFrame.new(position + Vector3.new(0, h / 2 + GROUND_CLEARANCE, 0))
		* Driving.orientation(heading)
	hull.Parent = model
	model.PrimaryPart = hull

	-- Shells fly level at shell height, above the lighter hulls' decks, so the hull's
	-- footprint gets an invisible volume up past that height for shells and lane checks
	-- to meet. It neither collides nor weighs anything, so it changes no physics.
	local hitboxTop = math.max(h, Config.Combat.shellHeight - GROUND_CLEARANCE + HITBOX_MARGIN)
	-- hitboxes.rs adds the shell radius to each side for lane queries.
	local padding = 2 * Config.Combat.shellHitRadius
	local hitbox = part("Hitbox", Vector3.new(w + padding, hitboxTop, l + padding), body)
	hitbox.Transparency = 1
	hitbox.CastShadow = false
	hitbox.CanQuery = true
	weld(hull, hitbox, CFrame.new(0, (hitboxTop - h) / 2, -stats.centerZ))

	local hunter = vehicleId == "Humvee"
	local unit = TankGeometry.modelScale(vehicleId) * M
	if hunter then
		hunterHull(hull, body, teamColor, unit)
	else
		trackedHull(hull, body, teamColor)
	end

	local turretSize = if hunter
		then Vector3.new(1.25, 0.36, 1.25) * unit
		else Vector3.new(w * 0.58, h * 0.55, l * 0.42)
	local turret = part("Turret", turretSize, body:Lerp(Color3.new(1, 1, 1), 0.06))
	turret.Parent = model
	local joint = Instance.new("Motor6D")
	joint.Name = "TurretJoint"
	joint.Part0 = hull
	joint.Part1 = turret
	-- The original turns its turret about the vertical through the hull's centre.
	local roof = if hunter then TankGeometry.MODEL_RISE - h / 2 + 1.7 * unit else h / 2
	joint.C0 = CFrame.new(0, roof + turretSize.Y / 2, 0)
	joint.Parent = hull
	turret.CFrame = hull.CFrame * joint.C0

	local hatch =
		part("Hatch", Vector3.new(turretSize.X * 0.35, 0.12 * M, turretSize.Z * 0.35), METAL_COLOR)
	weld(
		turret,
		hatch,
		CFrame.new(turretSize.X * 0.15, turretSize.Y / 2 + 0.06 * M, turretSize.Z * 0.12)
	)

	local barrelLength = if hunter then 2.4 * unit else l * 0.55
	local barrel = part(
		"Barrel",
		Vector3.new(0.22 * M, 0.22 * M, barrelLength),
		METAL_COLOR,
		Enum.Material.Metal
	)
	local offset = if hunter
		then CFrame.new(0, 0.25 * unit, -0.5 * unit)
		else CFrame.new(0, 0.02 * M, -turretSize.Z / 2 - barrelLength / 2 + 0.1 * M)
	-- Only clients animate this massless child. The server retains the
	-- neutral muzzle and the hull alone owns driving and collision.
	barrel.CFrame = turret.CFrame * offset
	barrel.Parent = model
	local gun = Instance.new("Motor6D")
	gun.Name = "GunJoint"
	gun.Part0 = turret
	gun.Part1 = barrel
	gun.C1 = CFrame.new(0, 0, barrelLength / 2)
	gun.C0 = offset * gun.C1
	gun.Parent = barrel
	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = Vector3.new(0, 0, -barrelLength / 2)
	muzzle.Parent = barrel
	-- Shells leave from the original's muzzle, which the clients draw.
	local original = originalMuzzle(vehicleId, teamIndex)
	if original then
		local world = hull.CFrame * TankModel.modelOrigin(hull) * original
		muzzle.Position = barrel.CFrame:PointToObjectSpace(world)
	end

	-- The movers: planar velocity on the tracks and an upright, steered heading.
	local root = Instance.new("Attachment")
	root.Name = "Root"
	root.Parent = hull
	local drive = Instance.new("LinearVelocity")
	drive.Name = "Drive"
	drive.Attachment0 = root
	drive.RelativeTo = Enum.ActuatorRelativeTo.World
	drive.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	drive.PrimaryTangentAxis = Vector3.new(1, 0, 0)
	drive.SecondaryTangentAxis = Vector3.new(0, 0, 1)
	drive.ForceLimitMode = Enum.ForceLimitMode.Magnitude
	drive.MaxForce = hull.Mass * Config.Driving.acceleration
	drive.PlaneVelocity = Vector2.zero
	drive.Parent = hull
	local align = Instance.new("AlignOrientation")
	align.Name = "Align"
	align.Mode = Enum.OrientationAlignmentMode.OneAttachment
	align.Attachment0 = root
	align.Responsiveness = 60
	-- The hull's moment of inertia about its vertical axis bounds the steering torque.
	align.MaxTorque = hull.Mass * (w * w + l * l) / 12 * MAX_TURN_ACCELERATION
	align.CFrame = Driving.orientation(heading)
	align.Parent = hull

	model:SetAttribute("Vehicle", vehicleId)
	model:SetAttribute("Team", teamIndex)
	return model
end

-- Turn the turret to a world yaw, given the hull's current orientation.
function TankModel.aim(model: Model, worldYaw: number)
	local hull = model.PrimaryPart
	local joint = hull and hull:FindFirstChild("TurretJoint") :: Motor6D?
	if not hull or not joint then
		return
	end
	local relative = worldYaw - Driving.headingOf(hull.CFrame)
	joint.C0 = CFrame.new(joint.C0.Position) * CFrame.Angles(0, relative, 0)
end

-- The muzzle's world position with the turret turned to a world yaw, or the hull centre
-- if the model lost its barrel. Computed from the joint rather than read off the barrel:
-- the server never turns turrets (each client draws them), so its barrel points ahead.
function TankModel.muzzle(model: Model, worldYaw: number): Vector3
	local hull = model.PrimaryPart :: BasePart
	local joint = hull:FindFirstChild("TurretJoint") :: Motor6D?
	local turret = model:FindFirstChild("Turret") :: BasePart?
	local barrel = model:FindFirstChild("Barrel")
	local muzzle = barrel and barrel:FindFirstChild("Muzzle") :: Attachment?
	if not joint or not turret or not muzzle then
		return hull.Position
	end
	-- The barrel is welded to the turret, so the muzzle's place on the turret is fixed.
	local onTurret = turret.CFrame:PointToObjectSpace(muzzle.WorldPosition)
	local relative = worldYaw - Driving.headingOf(hull.CFrame)
	local aimed = hull.CFrame * CFrame.new(joint.C0.Position) * CFrame.Angles(0, relative, 0)
	return aimed * onTurret
end

return TankModel
