--!strict
-- Lays every tank's gun over rolling ground on the straight line its shell will fly
-- (shell_flight.rs `lay_gun`), and says where a shell drawn from it goes. On a level map
-- nothing here changes anything.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Contacts = require(Shared.Contacts)
local Driving = require(Shared.Driving)
local Relief = require(Shared.Relief)
local ShellFlight = require(Shared.ShellFlight)

local Guns = {}

-- How fast (1/s) a gun is laid on a new line.
local LAY_RATE = 10
local FLAT = Vector3.new(1, 0, 1)

type Gun = {
	-- The joint's own frame, which the gun is laid about.
	rest: CFrame,
	joint: Motor6D,
	-- Where the gun turns up and down: its world height, and how far ahead of the hull's
	-- middle along the gun.
	height: number,
	ahead: number,
	at: Vector3,
	-- The slope it is drawn at, and how far its line falls below that (a lob's curve).
	slope: number,
	drop: number,
	-- Whether it has been laid yet: the first time it takes its line at once.
	laid: boolean,
}
local guns: { [Model]: Gun } = {}

local coverParams = RaycastParams.new()
coverParams.FilterType = Enum.RaycastFilterType.Include
coverParams.IgnoreWater = true
local tracedCover: Instance? = nil

-- What a shell leaving `from` (level) at `velocity` meets first but `gunner`: how far on,
-- and how much higher than its landing height it may strike there. Tanks drive on as they
-- do now.
function Guns.meet(from: Vector3, velocity: Vector3, gunner: Model?): (number, number)
	local flat = velocity * FLAT
	local speed = flat.Magnitude
	local heading = flat / speed
	local arena = workspace:FindFirstChild("Arena")
	local cover = arena and arena:FindFirstChild("Cover")
	if tracedCover ~= cover then
		tracedCover = cover
		coverParams.FilterDescendantsInstances = if cover then { cover } else {}
	end
	local length, reach = speed * Config.Combat.projectileLifetime, ShellFlight.OPEN_REACH
	local lane = Vector3.new(from.X, Config.M, from.Z)
	local hit = cover and workspace:Raycast(lane, heading * length, coverParams)
	if hit then
		length = hit.Distance
		reach = ShellFlight.coverReach(hit.Instance.Position.Y + hit.Instance.Size.Y / 2)
	end
	local tanks = workspace:FindFirstChild("Tanks")
	for _, tank in if tanks then tanks:GetChildren() else {} do
		local body = tank:IsA("Model") and tank ~= gunner and tank.PrimaryPart
		local vehicle = body and Config.Vehicles[tank:GetAttribute("Vehicle") or ""]
		if body and vehicle and not tank:GetAttribute("Wreck") then
			local time = Contacts.hull(
				(lane - body.Position) * FLAT,
				flat - body.AssemblyLinearVelocity * FLAT,
				(body.CFrame.LookVector * FLAT).Unit,
				vehicle,
				length / speed
			)
			if time then
				length, reach = time * speed, ShellFlight.TANK_REACH
			end
		end
	end
	return length, reach
end

local function gunOf(model: Model): (Gun?, Attachment?)
	local barrel = model:FindFirstChild("Barrel")
	local joint = barrel and barrel:FindFirstChild("GunJoint")
	local muzzle = barrel and barrel:FindFirstChild("Muzzle")
	if not joint or not joint:IsA("Motor6D") or not muzzle or not muzzle:IsA("Attachment") then
		return nil, nil
	end
	local gun = guns[model]
	if not gun or gun.joint ~= joint then
		gun = {
			rest = joint.C0,
			joint = joint,
			height = 0,
			ahead = 0,
			at = Vector3.zero,
			slope = 0,
			drop = 0,
			laid = false,
		}
		guns[model] = gun
	end
	return gun, muzzle
end

-- Lay `model`'s gun, its turret turned to world `yaw`, on what it aims at. A second call
-- in a frame passes no time and only turns the gun with its turret.
function Guns.lay(model: Model, yaw: number, dt: number)
	if not Relief.active then
		return
	end
	local hull = model.PrimaryPart
	local turretJoint = hull and hull:FindFirstChild("TurretJoint") :: Motor6D?
	local gun, muzzle = gunOf(model)
	if not hull or not turretJoint or not gun or not muzzle then
		return
	end
	local heading = Driving.forward(yaw)
	-- The gun's axis runs through the muzzle, whatever its joint's own height.
	local bore = Vector3.new(muzzle.Position.X, muzzle.Position.Y, 0)
	local rest = hull.CFrame * turretJoint.C0 * gun.rest
	local pivot = rest * bore
	gun.at = Relief.level(hull.Position)
	gun.height = pivot.Y
	gun.ahead = ((pivot - hull.Position) * FLAT):Dot(heading)
	if dt > 0 or not gun.laid then
		local selected = model:GetAttribute("Selected")
		local stats = Config.Weapons[selected or "Standard"] or Config.Weapons.Standard
		local start = (gun.at + heading * gun.ahead) * FLAT
		local length, reach = Guns.meet(start, heading * stats.speed, model)
		local line = ShellFlight.laid(start, heading, gun.height, length, reach)
		local slope, drop = ShellFlight.slope(line, 0), 4 * line.lob / line.length ^ 2
		if gun.laid then
			local gone = 1 - math.exp(-LAY_RATE * dt)
			slope = gun.slope + (slope - gun.slope) * gone
			drop = gun.drop + (drop - gun.drop) * gone
		end
		gun.slope, gun.drop, gun.laid = slope, drop, true
	end
	local along = rest:VectorToObjectSpace(heading + Vector3.new(0, gun.slope, 0)).Unit
	gun.joint.C0 = gun.rest * Guns.turn(along)
end

-- The least turn that points a gun (ahead is -Z) along `direction`, both in its frame.
function Guns.turn(direction: Vector3): CFrame
	local axis = Vector3.new(0, 0, -1):Cross(direction)
	if axis.Magnitude < 1e-6 then
		return CFrame.identity
	end
	return CFrame.fromAxisAngle(axis.Unit, math.atan2(axis.Magnitude, -direction.Z))
end

-- The height of `model`'s line of fire `ahead` studs from its hull's middle, as its gun is
-- drawn, and its slope. Nil on a level map.
function Guns.lineHeight(model: Model?, ahead: number): (number?, number?)
	local gun = model and guns[model]
	if not gun or not gun.laid or not Relief.active then
		return nil, nil
	end
	local s = ahead - gun.ahead
	return gun.height + (gun.slope - gun.drop * s) * s, gun.slope
end

-- The line of a shell `shooter` has just fired, level at `at`; without its gun, from
-- where it is.
function Guns.fired(shooter: Model?, at: Vector3, velocity: Vector3): ShellFlight.Line
	local heading = (velocity * FLAT).Unit
	local gun = shooter and guns[shooter]
	local start, from = at, Relief.height(at.X, at.Z) + at.Y
	if gun then
		start = at - heading * ((at - gun.at) * FLAT):Dot(heading) + heading * gun.ahead
		from = gun.height
	end
	local length, reach = Guns.meet(start, velocity, shooter)
	return ShellFlight.laid(start, heading, from, length, reach)
end

-- Forgets the guns of tanks that are gone.
function Guns.prune(folder: Instance)
	for model, gun in guns do
		if model.Parent ~= folder or model:GetAttribute("Wreck") then
			gun.joint.C0 = gun.rest
			guns[model] = nil
		end
	end
end

return Guns
