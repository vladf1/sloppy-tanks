-- The bot brain, a compact port of the original's ai.rs / bot_strategy.rs ideas: pick a
-- target, keep a fighting range with a clear lane, strafe while firing, detour for repairs
-- and ammunition, path round cover, and back out when stuck. Bots drive with the same
-- Driving.step players use, so they obey the same hull limits.

local PathfindingService = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)

local Arena = require(script.Parent.Arena)
local Pickups = require(script.Parent.Pickups)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)

local M = Config.M
local Bots = {}

local THINK_INTERVAL = 0.12
local PATH_INTERVAL = 1.4
local VISION_RANGE = 75 * M
local PREFERRED_RANGE = { 14 * M, 30 * M }
local STUCK_SECONDS = 0.9
local RECOVERY_SECONDS = 0.8
local BASE_AIM_ERROR = 0.045 -- radians of aim noise at Normal
local BASE_REACTION = 0.35 -- seconds before firing on a newly seen target
local SPECIAL_PREFERENCE = { "Rocket", "Piercing", "Ricochet", "Spread" }

type Brain = {
	thinkClock: number,
	target: Tanks.Tank?,
	targetSeenAt: number,
	goal: Vector3?,
	waypoints: { Vector3 },
	waypointIndex: number,
	pathClock: number,
	pathBusy: boolean,
	pathFailed: boolean, -- the last search found no path: wait out pathClock before retrying
	move: Vector2,
	strafeSide: number,
	strafeClock: number,
	lastPosition: Vector3?,
	stuckClock: number,
	recovery: number,
	recoveryMove: Vector2,
	aimError: number,
}

local function newBrain(): Brain
	return {
		thinkClock = math.random() * THINK_INTERVAL,
		target = nil,
		targetSeenAt = 0,
		goal = nil,
		waypoints = {},
		waypointIndex = 1,
		pathClock = 0,
		pathBusy = false,
		pathFailed = false,
		move = Vector2.zero,
		strafeSide = if math.random() < 0.5 then -1 else 1,
		strafeClock = 0,
		lastPosition = nil,
		stuckClock = 0,
		recovery = 0,
		recoveryMove = Vector2.zero,
		aimError = 0,
	}
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local losParams = RaycastParams.new()
losParams.FilterType = Enum.RaycastFilterType.Include

-- What a shell fired from `from` toward `to` meets first: "clear", "ally" or "cover".
local function lane(tank: Tanks.Tank, from: Vector3, target: Tanks.Tank, to: Vector3): string
	losParams.FilterDescendantsInstances = { Arena.coverFolder, Tanks.folder }
	local origin = Vector3.new(from.X, Config.Combat.shellHeight, from.Z)
	local offset = Vector3.new(to.X, Config.Combat.shellHeight, to.Z) - origin
	local result = workspace:Raycast(origin, offset, losParams)
	while result do
		local hit = Tanks.ofPart(result.Instance)
		if hit == tank then
			-- Skip our own hull and keep looking past it.
			origin = result.Position + offset.Unit * 0.2 * M
			offset = Vector3.new(to.X, Config.Combat.shellHeight, to.Z) - origin
			if offset.Magnitude < 0.1 then
				return "clear"
			end
			result = workspace:Raycast(origin, offset, losParams)
		elseif hit == target then
			return "clear"
		elseif hit and hit.team == tank.team then
			return "ally"
		elseif hit and not hit.alive then
			origin = result.Position + offset.Unit * 0.2 * M
			offset = Vector3.new(to.X, Config.Combat.shellHeight, to.Z) - origin
			result = workspace:Raycast(origin, offset, losParams)
		elseif hit then
			return "clear" -- another enemy in the lane is a fine thing to hit
		else
			return "cover"
		end
	end
	return "clear"
end

-- Enemies in range for one choice, reused between thinks. With 15 a side every enemy is
-- in range, so they are tried best case first and the lane raycasts stop once no other
-- could win: a few casts a think instead of one per enemy.
local candidates: { Tanks.Tank } = {}
local candidateBound: { [Tanks.Tank]: number } = {} -- its score if its lane is clear
local candidatePosition: { [Tanks.Tank]: Vector3 } = {}
local function byBound(a: Tanks.Tank, b: Tanks.Tank): boolean
	return candidateBound[a] < candidateBound[b]
end

local function chooseTarget(tank: Tanks.Tank, position: Vector3): (Tanks.Tank?, boolean)
	table.clear(candidates)
	table.clear(candidateBound)
	table.clear(candidatePosition)
	for _, other in Tanks.list do
		local at = other.alive and other.team ~= tank.team and Tanks.position(other)
		if at then
			local distance = flat(at - position).Magnitude
			if distance < VISION_RANGE * 1.6 then
				-- Prefer visible, close and wounded targets; stick with the current one a bit.
				candidateBound[other] = distance
					- (1 - other.hp / Tanks.maxHealth(other)) * 10 * M
					- (if other == tank.brain.target then 8 * M else 0)
				candidatePosition[other] = at
				table.insert(candidates, other)
			end
		end
	end
	table.sort(candidates, byBound)
	local best, bestScore, bestVisible = nil, math.huge, false
	for _, other in candidates do
		local bound = candidateBound[other]
		if bound >= bestScore then
			break
		end
		local at = candidatePosition[other]
		local visible = flat(at - position).Magnitude < VISION_RANGE
			and lane(tank, position, other, at) == "clear"
		local score = bound + (if visible then 0 else 40 * M)
		if score < bestScore then
			best, bestScore, bestVisible = other, score, visible
		end
	end
	return best, bestVisible
end

local function nearestSupply(
	tank: Tanks.Tank,
	position: Vector3,
	wanted: (string) -> boolean,
	range: number
): Vector3?
	local best, bestDistance = nil, range
	for _, supply in Pickups.list do
		if supply.available and wanted(supply.kind) and Pickups.canCollect(tank, supply.kind) then
			local distance = flat(supply.position - position).Magnitude
			if distance < bestDistance then
				best, bestDistance = supply.position, distance
			end
		end
	end
	return best
end

-- Searches running at once across all bots. Thirty tanks' round start would otherwise
-- queue thirty ComputeAsync calls together and every route would arrive late.
local MAX_PATHS_IN_FLIGHT = 4
local pathsInFlight = 0

local function requestPath(tank: Tanks.Tank, brain: Brain, from: Vector3, to: Vector3)
	if brain.pathBusy or pathsInFlight >= MAX_PATHS_IN_FLIGHT then
		return -- a bot turned away keeps its route and asks again at its next think
	end
	brain.pathBusy = true
	pathsInFlight += 1
	brain.pathClock = PATH_INTERVAL * (0.8 + math.random() * 0.4)
	task.spawn(function()
		local stats = Config.Vehicles[tank.vehicle]
		local path = PathfindingService:CreatePath({
			AgentRadius = stats.width * 0.6,
			AgentHeight = stats.height * 2,
			AgentCanJump = false,
			AgentCanClimb = false,
			WaypointSpacing = 5 * M,
		})
		local ok = pcall(function()
			path:ComputeAsync(Vector3.new(from.X, 1, from.Z), Vector3.new(to.X, 1, to.Z))
		end)
		pathsInFlight -= 1
		brain.pathBusy = false
		brain.pathFailed = not (ok and path.Status == Enum.PathStatus.Success)
		if not brain.pathFailed then
			local points = {}
			for _, waypoint in path:GetWaypoints() do
				table.insert(points, waypoint.Position)
			end
			brain.waypoints = points
			brain.waypointIndex = math.min(2, #points)
		else
			brain.waypoints = {}
		end
	end)
end

local function bestAmmo(tank: Tanks.Tank): string
	for _, weapon in SPECIAL_PREFERENCE do
		if (tank.ammo[weapon] or 0) > 0 then
			return weapon
		end
	end
	return "Standard"
end

local function think(tank: Tanks.Tank, brain: Brain, position: Vector3, dt: number)
	local difficulty = Config.Difficulty[Config.BotDifficulty]
	local target, visible = chooseTarget(tank, position)
	if target ~= brain.target then
		brain.target = target
		brain.targetSeenAt = os.clock()
		brain.aimError = (math.random() * 2 - 1) * BASE_AIM_ERROR * 2 * difficulty.aimError
	end
	if not visible then
		brain.targetSeenAt = os.clock()
	end

	-- Where to go: a repair when hurt, ammunition when nearby, else the fight.
	local goal: Vector3? = nil
	local hurt = tank.hp / Tanks.maxHealth(tank) < 0.4
	if hurt then
		goal = nearestSupply(tank, position, function(kind)
			return kind == "Repair" or kind == "Shield"
		end, 60 * M)
	end
	if not goal then
		goal = nearestSupply(tank, position, function(kind)
			return Config.Pickups[kind].ammo ~= nil
				or kind == "Rapid"
				or kind == "Speed"
				or kind == "Laser"
		end, if visible then 10 * M else 22 * M)
	end
	local targetPosition = target and Tanks.position(target)
	local engaging = false
	if not goal and targetPosition then
		local distance = flat(targetPosition - position).Magnitude
		if visible and distance < PREFERRED_RANGE[2] then
			engaging = true
		else
			goal = targetPosition
		end
	end
	if not goal and not targetPosition then
		goal = Vector3.zero
	end

	-- Movement.
	brain.strafeClock -= dt
	if brain.strafeClock <= 0 then
		brain.strafeSide = -brain.strafeSide
		brain.strafeClock = 1.5 + math.random() * 2
	end
	if engaging and targetPosition then
		local toTarget = flat(targetPosition - position)
		local distance = toTarget.Magnitude
		local forward = toTarget.Unit
		local side = Vector3.new(forward.Z, 0, -forward.X) * brain.strafeSide
		local closing = if distance > PREFERRED_RANGE[2] * 0.85
			then 0.6
			elseif distance < PREFERRED_RANGE[1] then -0.6
			else 0
		local move = side + forward * closing
		brain.move = Vector2.new(move.X, move.Z).Unit
		brain.waypoints = {}
	elseif goal then
		brain.pathClock -= dt
		local goalMoved = brain.goal == nil or flat(goal - brain.goal).Magnitude > 6 * M
		local needsPath = #brain.waypoints == 0 and not brain.pathFailed
		if goalMoved or brain.pathClock <= 0 or needsPath then
			brain.goal = goal
			requestPath(tank, brain, position, goal)
		end
		local waypoint = brain.waypoints[brain.waypointIndex]
		while waypoint and flat(waypoint - position).Magnitude < 3 * M do
			brain.waypointIndex += 1
			waypoint = brain.waypoints[brain.waypointIndex]
		end
		local toward = flat((waypoint or goal) - position)
		if toward.Magnitude > 1 * M then
			brain.move = Vector2.new(toward.X, toward.Z).Unit
		else
			brain.move = Vector2.zero
		end
	end

	-- Weapons: lead the target, hold fire on a blocked or allied lane.
	tank.firing = false
	if targetPosition and target then
		local hull = target.model and target.model.PrimaryPart
		local velocity = hull and hull.AssemblyLinearVelocity or Vector3.zero
		local weapon = bestAmmo(tank)
		tank.selected = weapon
		local speed = Config.Weapons[weapon].speed
		local distance = flat(targetPosition - position).Magnitude
		local lead = targetPosition + flat(velocity) * (distance / speed) * 0.8
		local toLead = flat(lead - position)
		tank.aim = math.atan2(toLead.X, toLead.Z) + brain.aimError
		if visible and distance < VISION_RANGE then
			local ready = os.clock() - brain.targetSeenAt >= BASE_REACTION * difficulty.reaction
			if ready and lane(tank, position, target, targetPosition) == "clear" then
				tank.firing = true
				-- Each shot re-rolls the aim noise.
				if tank.cooldown <= 0 then
					brain.aimError = (math.random() * 2 - 1) * BASE_AIM_ERROR * difficulty.aimError
				end
			end
		end
		-- A mine behind when an enemy closes in from the rear.
		if distance < 9 * M and tank.mineCooldown <= 0 and math.random() < 0.25 then
			local forward = Driving.forward(tank.heading)
			if flat(targetPosition - position).Unit:Dot(forward) < -0.3 then
				Weapons.placeMine(tank)
			end
		end
	end
end

local function step(tank: Tanks.Tank, dt: number)
	local model = tank.model
	local hull = model and model.PrimaryPart
	if not model or not hull then
		return
	end
	local brain: Brain = tank.brain
	local position = hull.Position
	brain.thinkClock -= dt
	if brain.thinkClock <= 0 then
		brain.thinkClock = THINK_INTERVAL
		think(tank, brain, position, THINK_INTERVAL)

		-- Stuck: pushing on the tracks but going nowhere.
		if brain.lastPosition and brain.move.Magnitude > 0.5 and brain.recovery <= 0 then
			if flat(position - brain.lastPosition).Magnitude < 0.15 * M then
				brain.stuckClock += THINK_INTERVAL
			else
				brain.stuckClock = 0
			end
			if brain.stuckClock > STUCK_SECONDS then
				brain.stuckClock = 0
				brain.recovery = RECOVERY_SECONDS
				local back = -Driving.forward(tank.heading)
				local twist = Vector3.new(back.Z, 0, -back.X) * (math.random() - 0.5)
				local away = back + twist
				brain.recoveryMove = Vector2.new(away.X, away.Z).Unit
				brain.waypoints = {}
			end
		end
		brain.lastPosition = position
	end
	local move = brain.move
	if brain.recovery > 0 then
		brain.recovery -= dt
		move = brain.recoveryMove
	end
	local stats = Config.Vehicles[tank.vehicle]
	local result = Driving.step(tank.heading, move, stats.speed, tank.speed > 0, true, dt)
	tank.heading = result.heading
	Driving.apply(model, result)
	Tanks.publishAim(tank)
end

function Bots.attach(tank: Tanks.Tank)
	tank.brain = newBrain()
end

function Bots.step(dt: number)
	for _, tank in Tanks.list do
		if tank.isBot and tank.alive then
			if not tank.brain then
				Bots.attach(tank)
			end
			step(tank, dt)
		end
	end
end

return Bots
