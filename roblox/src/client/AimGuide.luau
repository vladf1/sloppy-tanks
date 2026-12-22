--!strict
-- Sample the displayed scene for the touch sticks. The Roblox port uses the
-- same level rays as its server (Weapons.luau) in place of shell_path.rs's
-- footprint approximations. The server still decides every hit and reload.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Relief = require(Shared.Relief)
local Contacts = require(Shared.Contacts)
local TouchAim = require(Shared.TouchAim)

local AimGuide = {}
-- aim_assist.rs, NDC. Include half-visible tanks at the screen edge.
local SCREEN_MARGIN = 0.05
local flat = Vector3.new(1, 0, 1)
local tracked: Model? = nil
local candidates: { TouchAim.Candidate } = {}
local path: TouchAim.Path =
	{ legs = {}, target = nil, hot = false, stopped = false, hitTank = false }
local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Include
params.IgnoreWater = true
local include: { Instance } = {}
local coverParams = RaycastParams.new()
coverParams.FilterType = Enum.RaycastFilterType.Include
coverParams.IgnoreWater = true
local tracedCover: Instance? = nil

function AimGuide.clear()
	tracked = nil
	path.target = nil
	table.clear(path.legs)
	table.clear(candidates)
	table.clear(include)
	params.FilterDescendantsInstances = {}
	tracedCover = nil
	coverParams.FilterDescendantsInstances = {}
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
	-- aim_assist.rs on_screen projects all hulls on the same aim plane.
	local at = Relief.lift(Vector3.new(point.X, Config.Camera.aimPlaneHeight, point.Z))
	local p = AimGuide.project(camera, overhead, at)
	local half = camera.ViewportSize / 2
	return p.Z > 0
		and math.abs(p.X - half.X) <= half.X * (1 + SCREEN_MARGIN)
		and math.abs(p.Y - half.Y) <= half.Y * (1 + SCREEN_MARGIN)
end

-- shell_path.rs uses the same expanded, turned hull footprint as the
-- simulation. A thin ray misses edge hits and hulls containing its origin.
local function hitHull(from: Vector3, direction: Vector3, length: number): (Model?, number)
	local struck: Model? = nil
	for _, tank in include do
		if tank:IsA("Model") and tank.PrimaryPart then
			local body = tank.PrimaryPart
			local vehicle = Config.Vehicles[tank:GetAttribute("Vehicle") or ""]
			if vehicle then
				local forward = (body.CFrame.LookVector * flat).Unit
				local hit = Contacts.hull(
					from - Relief.level(body.Position),
					direction,
					forward,
					vehicle,
					length
				)
				if hit and hit < length then
					struck, length = tank, hit
				end
			end
		end
	end
	return struck, length
end

-- Whether nothing stands between `from` and the hull of `tank`, `delta` away. On rolling
-- ground the hulls stand off the plane the level rays follow, so their footprints answer
-- for them, as they do for the shot itself.
local function sighted(tank: Model, from: Vector3, delta: Vector3): boolean
	if Relief.active then
		if delta.Magnitude < 1e-3 then
			return true
		elseif workspace:Raycast(from, delta, coverParams) then
			return false
		end
		local struck = hitHull(from, delta.Unit, delta.Magnitude)
		return struck == nil or struck == tank
	end
	local hit = workspace:Raycast(from, delta, params)
	return hit == nil or hit.Instance:IsDescendantOf(tank)
end

local function trace(
	viewer: Model,
	muzzle: number,
	from: Vector3,
	angle: number,
	stats: Config.WeaponStats,
	target: Model?
)
	table.clear(path.legs)
	local direction = Driving.forward(angle)
	local range = stats.speed * Config.Combat.projectileLifetime
	local struck: Model? = nil
	for index = 1, stats.bounces + 1 do
		if index == 2 then
			-- A returning bounce meets our own hull as well.
			table.insert(include, viewer)
		end
		local result = workspace:Raycast(from, direction * range, coverParams)
		local length: number
		struck, length = hitHull(from, direction, if result then result.Distance else range)
		local skip = if index == 1 then math.min(muzzle, length) else 0
		local bounce = result ~= nil and struck == nil and index <= stats.bounces
		table.insert(path.legs, {
			start = from + direction * skip,
			direction = direction,
			length = length - skip,
			bounce = bounce,
		})
		path.stopped = result ~= nil or struck ~= nil
		if not result or not bounce then
			break
		end
		range -= length
		local normal = result.Normal * flat
		if normal.Magnitude >= 1e-3 then
			normal = normal.Unit
			direction -= 2 * direction:Dot(normal) * normal
		else
			direction = -direction
		end
		from = result.Position + result.Normal * Config.Combat.bounceClearance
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
	local vehicle = Config.Vehicles[viewer:GetAttribute("Vehicle") or ""]
	if not vehicle then
		return previous, nil
	end
	local from = Vector3.new(hull.Position.X, vehicle.muzzleHeight, hull.Position.Z)
	local team = viewer:GetAttribute("Team")
	local stats = Config.Weapons[viewer:GetAttribute("Selected") or "Standard"]
		or Config.Weapons.Standard
	local arena = workspace:FindFirstChild("Arena")
	local cover = arena and arena:FindFirstChild("Cover")
	if tracedCover ~= cover then
		tracedCover = cover
		coverParams.FilterDescendantsInstances = if cover then { cover } else {}
	end
	table.clear(include)
	if cover then
		table.insert(include, cover)
	end
	for _, tank in tanks:GetChildren() do
		if tank ~= viewer and tank:IsA("Model") and not tank:GetAttribute("Wreck") then
			table.insert(include, tank)
		end
	end
	local angle, target = pointer, nil
	if not pointer then
		table.clear(candidates)
		local filterReady = false
		for _, tank in include do
			if tank == cover or not tank:IsA("Model") or not enemy(tank, team) then
				continue
			end
			local other = tank.PrimaryPart
			if other and visible(camera, overhead, other.Position) then
				-- Roblox copies the list. Only a candidate's sight ray needs
				-- that copy, even when the first one is blocked.
				if not filterReady then
					params.FilterDescendantsInstances = include
					filterReady = true
				end
				local delta = (other.Position - from) * flat
				if sighted(tank, from, delta) then
					table.insert(candidates, {
						tank = tank,
						distance = delta.Magnitude,
						angle = TouchAim.bearing(delta, other.AssemblyLinearVelocity, stats.speed),
					})
				end
			end
		end
		local locked
		angle, target, locked = TouchAim.choose(candidates, tracked, manual)
		if target or not manual then
			tracked = target
		end
		-- A partial pull can still hit a hull, but gets no extra slack for lead.
		if not locked then
			target = nil
		end
	end
	local yaw = angle or previous
	trace(viewer, vehicle.muzzleReach, from, yaw, stats, target)
	return yaw, path
end

return AimGuide
