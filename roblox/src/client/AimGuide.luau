--!strict
-- Sample the displayed scene for the touch sticks. The Roblox port uses the
-- same level rays as its server (Weapons.luau) in place of shell_path.rs's
-- footprint approximations. The server still decides every hit and reload.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local TankModel = require(Shared.TankModel)
local TouchAim = require(Shared.TouchAim)

local AimGuide = {}
local M = Config.M
-- aim_assist.rs, NDC. Include half-visible tanks at the screen edge.
local SCREEN_MARGIN = 0.05
local CONTACT_CLEARANCE = 0.05 * M -- Weapons.luau
local flat = Vector3.new(1, 0, 1)
local elevation = Vector3.new(0, Config.Combat.shellHeight, 0)
local tracked: Model? = nil
local candidates: { TouchAim.Candidate } = {}
local path: TouchAim.Path =
	{ legs = {}, target = nil, hot = false, stopped = false, hitTank = false }
local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Include
params.IgnoreWater = true
local include: { Instance } = {}

function AimGuide.clear()
	tracked = nil
	path.target = nil
	table.clear(path.legs)
	table.clear(candidates)
	table.clear(include)
	params.FilterDescendantsInstances = {}
end

local function enemy(model: Model, team: number): boolean
	local otherTeam = model:GetAttribute("Team")
	return otherTeam ~= nil
		and otherTeam ~= team
		and not model:GetAttribute("Protected")
		and not model:GetAttribute("Wreck")
end

function AimGuide.project(camera: Camera, overhead: CFrame?, point: Vector3): Vector3
	if overhead then
		return TouchAim.project(overhead, camera.ViewportSize, point)
	end
	local p = camera:WorldToViewportPoint(point)
	return p
end

local function visible(camera: Camera, overhead: CFrame?, point: Vector3): boolean
	local p = AimGuide.project(camera, overhead, point)
	local half = camera.ViewportSize / 2
	return p.Z > 0
		and math.abs(p.X - half.X) <= half.X * (1 + SCREEN_MARGIN)
		and math.abs(p.Y - half.Y) <= half.Y * (1 + SCREEN_MARGIN)
end

local function tankOf(instance: Instance, tanks: Instance): Model?
	local model = instance
	while model.Parent and model.Parent ~= tanks do
		model = model.Parent
	end
	return if model:IsA("Model") and model.Parent == tanks then model else nil
end

local function trace(
	viewer: Model,
	tanks: Instance,
	from: Vector3,
	angle: number,
	stats: Config.WeaponStats,
	target: Model?
)
	table.clear(path.legs)
	local direction = Driving.forward(angle)
	local range = stats.speed * Config.Combat.projectileLifetime
	local muzzle = ((TankModel.muzzle(viewer, angle) - from) * flat).Magnitude
	local struck: Model? = nil
	for index = 1, stats.bounces + 1 do
		local result = workspace:Raycast(from, direction * range, params)
		local length = if result then result.Distance else range
		local skip = if index == 1 then math.min(muzzle, length) else 0
		struck = if result then tankOf(result.Instance, tanks) else nil
		local bounce = result ~= nil and struck == nil and index <= stats.bounces
		table.insert(path.legs, {
			start = from + direction * skip,
			direction = direction,
			length = length - skip,
			bounce = bounce,
		})
		path.stopped = result ~= nil
		if not result or not bounce then
			break
		end
		-- After the first bounce the viewer's own hull can block the lane.
		if index == 1 then
			params:AddToFilter(viewer)
		end
		range -= length
		local normal = result.Normal * flat
		if normal.Magnitude > 0 then
			normal = normal.Unit
			direction -= 2 * direction:Dot(normal) * normal
		else
			direction = -direction
		end
		from = result.Position + direction * CONTACT_CLEARANCE
	end
	path.hitTank = struck ~= nil
	path.hot = struck ~= nil and enemy(struck, viewer:GetAttribute("Team"))
	path.target = if path.hot then struck else target
	if not path.hot and target and target.PrimaryPart then
		path.hot =
			TouchAim.passes(path.legs, target.PrimaryPart.Position, target.PrimaryPart.Size.Z)
	end
end

function AimGuide.update(
	viewer: Model,
	camera: Camera,
	overhead: CFrame?,
	previous: number,
	pointer: number?,
	manual: number?
): (number, TouchAim.Path?)
	local tanks = workspace:FindFirstChild("Tanks")
	local hull = viewer.PrimaryPart
	if not tanks or not hull then
		return previous, nil
	end
	local from = hull.Position * flat + elevation
	local team = viewer:GetAttribute("Team")
	local stats = Config.Weapons[viewer:GetAttribute("Selected") or "Standard"]
		or Config.Weapons.Standard
	local arena = workspace:FindFirstChild("Arena")
	local cover = arena and arena:FindFirstChild("Cover")
	table.clear(include)
	if cover then
		table.insert(include, cover)
	end
	for _, tank in tanks:GetChildren() do
		if tank ~= viewer and tank:IsA("Model") and not tank:GetAttribute("Wreck") then
			table.insert(include, tank)
		end
	end
	params.FilterDescendantsInstances = include
	local angle, target = pointer, nil
	if not pointer then
		table.clear(candidates)
		for _, tank in include do
			if tank == cover or not tank:IsA("Model") or not enemy(tank, team) then
				continue
			end
			local other = tank.PrimaryPart
			if other and visible(camera, overhead, other.Position) then
				local delta = (other.Position - from) * flat
				local hit = workspace:Raycast(from, delta, params)
				if not hit or hit.Instance:IsDescendantOf(tank) then
					table.insert(candidates, {
						tank = tank,
						distance = delta.Magnitude,
						angle = TouchAim.bearing(delta, other.AssemblyLinearVelocity, stats.speed),
					})
				end
			end
		end
		angle, target = TouchAim.choose(candidates, tracked, manual)
		if target or not manual then
			tracked = target
		end
	end
	local yaw = angle or previous
	trace(viewer, tanks, from, yaw, stats, target)
	return yaw, path
end

return AimGuide
