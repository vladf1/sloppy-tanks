-- The bot brain, ported from crates/core/src/sim/ai.rs and bot_strategy.rs: each bot
-- plays a role (BotRules: Scout, Guard, Sniper, Heavy, Minelayer, Support, Artillery)
-- with its own sight, range, turret slew, cadence and aim error. A decision every
-- 0.22-0.42 s picks the nearest enemy it can see (or the one that just shot it), a
-- fresh aim error and a goal: a repair when hurt, a pickup close by, the target, or its
-- flank when nothing is in sight. Every step it slews the turret toward a led aim and
-- fires once it has reacted, the turret is on, and no ally stands in the lane; the
-- personality's cadence spaces its shots. Bots drive with the same Driving.step players
-- use, path round cover through PathfindingService and back out when stuck.

local PathfindingService = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BotRules = require(Shared.BotRules)
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)

local Arena = require(script.Parent.Arena)
local Pickups = require(script.Parent.Pickups)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)

local M = Config.M
local Bots = {}

local PATH_INTERVAL = 1.4
local WAYPOINT_RADIUS = 3 * M
local GOAL_RADIUS = 1 * M
local PATH_GOAL_DRIFT = 4 * M -- a goal this far from the route's end asks for a new route
local STUCK_SECONDS = 0.9
local STUCK_CHECK_SECONDS = 0.12
local RECOVERY_SECONDS = 0.8
local SIGHT_HEIGHT = 1 * M -- simulation.rs `visible` casts this high over the ground

export type Seat = { slot: number, personality: string, ultra: boolean, vehicle: string }

type Brain = {
	slot: number,
	personality: string,
	ultra: boolean, -- ultra-aggressive: every tenth bot
	life: number, -- the tank's life this brain last reset for
	mode: string, -- "Advance", "Fight", "Retreat", "Pickup" or "Escort"
	decision: number,
	reaction: number,
	fireDelay: number,
	memory: number,
	aimError: number,
	target: Tanks.Tank?,
	lastSeen: Vector3,
	attacker: Tanks.Tank?,
	attackedFrom: Vector3,
	alarm: number,
	pickupTarget: Pickups.Supply?,
	goal: Vector3?,
	pathGoal: Vector3?,
	waypoints: { Vector3 },
	waypointIndex: number,
	pathClock: number,
	pathBusy: boolean,
	pathFailed: boolean, -- the last search found no path: wait out pathClock before retrying
	stuckCheck: number,
	lastPosition: Vector3?,
	stuckClock: number,
	recovery: number,
	recoveryMove: Vector2,
	sightClock: number,
	sightTarget: Tanks.Tank?,
	targetVisible: boolean,
}

local SIGHT_REFRESH_SECONDS = 0.1

local function newBrain(seat: Seat): Brain
	return {
		slot = seat.slot,
		personality = seat.personality,
		ultra = seat.ultra,
		life = -1,
		mode = "Advance",
		decision = 0,
		reaction = BotRules.SPAWN_REACTION_SECONDS,
		fireDelay = 0,
		memory = 0,
		aimError = 0,
		target = nil,
		lastSeen = Vector3.zero,
		attacker = nil,
		attackedFrom = Vector3.zero,
		alarm = 0,
		pickupTarget = nil,
		goal = nil,
		pathGoal = nil,
		waypoints = {},
		waypointIndex = 1,
		pathClock = 0,
		pathBusy = false,
		pathFailed = false,
		stuckCheck = 0,
		lastPosition = nil,
		stuckClock = 0,
		recovery = 0,
		recoveryMove = Vector2.zero,
		sightClock = 0,
		sightTarget = nil,
		targetVisible = false,
	}
end

-- A new life starts with a clear head (tank_lifecycle.rs `respawn`), its first decision
-- staggered by its slot as the original's tanks are.
local function resetLife(tank: Tanks.Tank, brain: Brain, position: Vector3)
	brain.life = tank.life
	brain.mode = "Advance"
	brain.decision = brain.slot * BotRules.DECISION_STAGGER_SECONDS
	brain.reaction = BotRules.SPAWN_REACTION_SECONDS
	brain.fireDelay = 0
	brain.memory = 0
	brain.target = nil
	brain.lastSeen = position
	brain.alarm = 0
	brain.attacker = nil
	brain.pickupTarget = nil
	brain.goal = nil
	brain.pathGoal = nil
	brain.waypoints = {}
	brain.waypointIndex = 1
	brain.pathClock = 0
	brain.pathFailed = false
	brain.lastPosition = nil
	brain.stuckClock = 0
	brain.recovery = 0
	brain.sightClock = 0
	brain.sightTarget = nil
	brain.targetVisible = false
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function between(low: number, high: number): number
	return low + (high - low) * math.random()
end

local function listed(tank: Tanks.Tank?): boolean
	return tank ~= nil and tank.alive and table.find(Tanks.list, tank) ~= nil
end

local sightParams = RaycastParams.new()
sightParams.FilterType = Enum.RaycastFilterType.Include
local sightCover: Instance? = nil

-- Whether cover leaves a sight line from `from` to `to` (simulation.rs `visible`): tanks
-- never block sight.
local function visible(from: Vector3, to: Vector3): boolean
	local cover = Arena.coverFolder
	if not cover then
		return true
	end
	local origin = Vector3.new(from.X, SIGHT_HEIGHT, from.Z)
	local offset = Vector3.new(to.X, SIGHT_HEIGHT, to.Z) - origin
	if offset.Magnitude < 0.01 * M then
		return true
	end
	if sightCover ~= cover then
		sightCover = cover
		sightParams.FilterDescendantsInstances = { cover }
	end
	return workspace:Raycast(origin, offset, sightParams) == nil
end

local laneParams = RaycastParams.new()
laneParams.FilterType = Enum.RaycastFilterType.Include
local laneFolder: Instance? = nil

-- Whether the first tank along a firing lane within `range` studs is an ally (ai.rs
-- `friendly_blocks_shot`): each pellet's lane for Spread.
local function allyBlocks(
	tank: Tanks.Tank,
	from: Vector3,
	aim: number,
	weapon: string,
	range: number
)
	local folder = Tanks.folder
	if not folder then
		return false
	end
	if laneFolder ~= folder then
		laneFolder = folder
		laneParams.FilterDescendantsInstances = { folder }
	end
	local offsets = if weapon == "Spread"
		then { -Config.Combat.spreadAngle, 0, Config.Combat.spreadAngle }
		else { 0 }
	for _, offset in offsets do
		local direction = Vector3.new(math.sin(aim + offset), 0, math.cos(aim + offset))
		local origin = Vector3.new(from.X, Config.Combat.shellHeight, from.Z)
		local left = range
		while left > 0 do
			local result = workspace:Raycast(origin, direction * left, laneParams)
			if not result then
				break
			end
			local hit = Tanks.ofPart(result.Instance)
			if hit and hit ~= tank and hit.alive then
				if hit.team == tank.team then
					return true
				end
				break
			end
			-- Our own hull or a wreck: look past it.
			local travelled = (result.Position - origin).Magnitude + 0.05 * M
			origin += direction * travelled
			left -= travelled
		end
	end
	return false
end

-- A shell from an enemy makes a bot reconsider at once, favouring the shooter even
-- beyond its sight, and look for it when nobody is in sight (bot_strategy.rs
-- `notice_hit`). Mines, drums and other blasts name no shooter a player could have seen.
local function noticeHit(target: Tanks.Tank, attacker: Tanks.Tank?, weapon: string?)
	local brain: Brain? = target.brain
	if
		not brain
		or not attacker
		or not weapon
		or not Config.Weapons[weapon]
		or attacker.team == target.team
		or not attacker.alive
	then
		return
	end
	brain.attacker = attacker
	brain.attackedFrom = flat(Tanks.position(attacker) or brain.attackedFrom)
	brain.alarm = BotRules.HIT_ALARM_SECONDS
	if brain.target ~= attacker then
		brain.decision = 0
	end
end

-- Searches running at once across all bots. Thirty tanks' round start would otherwise
-- queue thirty ComputeAsync calls together and every route would arrive late.
local MAX_PATHS_IN_FLIGHT = 4
local pathsInFlight = 0

local function requestPath(tank: Tanks.Tank, brain: Brain, from: Vector3, to: Vector3)
	if brain.pathBusy or pathsInFlight >= MAX_PATHS_IN_FLIGHT then
		return -- a bot turned away keeps its route and asks again at its next decision
	end
	brain.pathBusy = true
	brain.pathGoal = to
	pathsInFlight += 1
	brain.pathClock = PATH_INTERVAL * (0.8 + math.random() * 0.4)
	local life = tank.life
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
		if brain.life ~= life then
			return -- the tank died meanwhile; its next life routes afresh
		end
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

-- Whether a bot would detour for this crate now (bot_strategy.rs `useful`).
local function usefulSupply(tank: Tanks.Tank, supply: Pickups.Supply, maxHealth: number): boolean
	local kind = supply.kind
	if not supply.available or not Pickups.canCollect(tank, kind) then
		return false
	end
	local refresh = BotRules.EFFECT_REFRESH_SECONDS
	if kind == "Repair" then
		return tank.hp < maxHealth * BotRules.REPAIR_COLLECT_HEALTH_FRACTION
	elseif kind == "Rapid" then
		return tank.rapid < refresh
	elseif kind == "Speed" then
		return tank.speed < refresh
	elseif kind == "Laser" then
		return tank.laser < refresh
	elseif kind == "Shield" then
		return tank.shieldTime < refresh or tank.shield < Config.Weapons.Standard.damage
	end
	return true
end

local enemies: { Tanks.Tank } = {}
local enemyScore: { [Tanks.Tank]: number } = {}
local enemyPosition: { [Tanks.Tank]: Vector3 } = {}
local function byScore(a: Tanks.Tank, b: Tanks.Tank): boolean
	return enemyScore[a] > enemyScore[b]
end

-- A decision (bot_strategy.rs `update_bot_goal`): target, aim error, goal and route.
-- Returns the target it chose on seeing it, whose sight line this step need not cast
-- again.
local function decide(
	tank: Tanks.Tank,
	brain: Brain,
	position: Vector3,
	preferred: string
): Tanks.Tank?
	local profile = BotRules.profiles[brain.personality]
	local aggressive = brain.ultra
	local tuning = BotRules.tuning(Config.BotDifficulty)
	local previousMode, previousTarget = brain.mode, brain.target
	brain.decision = between(BotRules.DECISION_MIN_SECONDS, BotRules.DECISION_MAX_SECONDS)
	-- A recent shooter stays a candidate wherever it is, while the alarm lasts.
	local attacker = brain.alarm > 0 and listed(brain.attacker) and brain.attacker or nil
	if attacker and attacker.team == tank.team then
		attacker = nil
	end

	-- The enemies in sight range, nearest first: the current target counts nearer, the
	-- shooter nearer still; the first with a sight line wins.
	table.clear(enemies)
	table.clear(enemyScore)
	table.clear(enemyPosition)
	local sight = profile.sight * M
	for _, other in Tanks.list do
		local at = other.alive and other.team ~= tank.team and Tanks.position(other)
		if at then
			local distance = flat(at - position).Magnitude
			if distance <= sight or other == attacker then
				enemyScore[other] = -distance
					* (if other == previousTarget then BotRules.TARGET_STICKINESS else 1)
					* (if other == attacker then BotRules.ATTACKER_PRIORITY else 1)
				enemyPosition[other] = flat(at)
				table.insert(enemies, other)
			end
		end
	end
	table.sort(enemies, byScore)
	local target: Tanks.Tank? = nil
	for _, other in enemies do
		if aggressive or visible(position, enemyPosition[other]) then
			target = other
			break
		end
	end

	local function reactTo(chosen: Tanks.Tank)
		if chosen ~= previousTarget then
			brain.reaction = BotRules.reaction(aggressive, tuning, math.random())
		end
	end
	if target then
		reactTo(target)
		brain.target = target
		brain.memory = if aggressive
			then BotRules.AGGRESSIVE_MEMORY_SECONDS
			else BotRules.MEMORY_SECONDS
		brain.lastSeen = enemyPosition[target]
		brain.goal = brain.lastSeen
		brain.mode = "Fight"
	elseif attacker then
		-- Nobody in sight: turn toward the shooter and close in to find it.
		reactTo(attacker)
		brain.target = attacker
		brain.memory = brain.alarm
		brain.lastSeen = brain.attackedFrom
		brain.goal = brain.attackedFrom
		brain.mode = "Fight"
	elseif brain.memory <= 0 then
		brain.target = nil
		brain.mode = "Advance"
	end
	brain.aimError = BotRules.aimError(profile, tuning, math.random())

	-- Pickups: a repair when badly hurt, wherever it is; another useful crate close by.
	local maxHealth = Tanks.maxHealth(tank)
	local favourite = BotRules.favouriteAmmo[brain.personality]
	local nearest: Pickups.Supply? = nil
	local nearestScore = -math.huge
	local repair: Pickups.Supply? = nil
	local repairDistance = math.huge
	for _, supply in Pickups.list do
		if usefulSupply(tank, supply, maxHealth) then
			local distance = flat(supply.position - position).Magnitude
			local score = -distance
				+ (
					if Config.Pickups[supply.kind].ammo == favourite
						then BotRules.PREFERRED_AMMO_DISTANCE_BONUS * M
						else 0
				)
			if supply == brain.pickupTarget then
				score = math.huge -- keep heading for the crate it chose
			end
			if score > nearestScore then
				nearest, nearestScore = supply, score
			end
			if supply.kind == "Repair" and distance < repairDistance then
				repair, repairDistance = supply, distance
			end
		end
	end
	brain.pickupTarget = nil
	local engaged = target ~= nil or attacker ~= nil
	local reach = BotRules.pickupReach(profile, aggressive, engaged) * M
	local hurt = tank.hp < maxHealth * BotRules.REPAIR_SEEK_HEALTH_FRACTION
	if hurt and repair then
		brain.pickupTarget = repair
		brain.goal = repair.position
		brain.mode = "Retreat"
	elseif
		nearest
		and flat(nearest.position - position).Magnitude < reach
		and (not engaged or preferred == "Standard")
	then
		brain.pickupTarget = nearest
		brain.goal = nearest.position
		brain.mode = "Pickup"
	elseif brain.target == nil and brain.memory <= 0 then
		-- Keep the patrol point until arrival instead of flipping between a flank and a
		-- new random point every decision.
		local goal = brain.goal
		if
			previousMode ~= "Advance"
			or goal == nil
			or flat(goal - position).Magnitude < BotRules.PATROL_ARRIVED * M
		then
			local point = BotRules.patrolGoal(
				tank.team,
				brain.slot,
				Arena.map.scale,
				Vector2.new(position.X, position.Z),
				math.random()
			)
			brain.goal = Vector3.new(point.X, 0, point.Y)
		end
	end
	-- Support escorts the nearest frontline ally while nothing is in sight.
	if target == nil and brain.mode == "Advance" and brain.personality == "Support" then
		local closest, closestDistance = nil, math.huge
		for _, other in Tanks.list do
			local at = other ~= tank
				and other.alive
				and other.team == tank.team
				and not (other.brain and other.brain.personality == "Support")
				and Tanks.position(other)
			if at then
				local distance = flat(at - position).Magnitude
				if distance < closestDistance then
					closest, closestDistance = at, distance
				end
			end
		end
		if closest then
			local behind = (if tank.team == 1 then -1 else 1) * BotRules.ESCORT_OFFSET * M
			brain.goal = Vector3.new(closest.X + behind, 0, closest.Z)
			brain.mode = "Escort"
		end
	end

	-- The route: a new one when the goal moved off the last route's end or it ran out.
	local goal = brain.goal
	if goal and brain.recovery <= 0 then
		local drifted = brain.pathGoal == nil
			or flat(goal - brain.pathGoal).Magnitude > PATH_GOAL_DRIFT
		local needsPath = #brain.waypoints == 0
			and not brain.pathFailed
			and flat(goal - position).Magnitude > WAYPOINT_RADIUS
		if drifted or needsPath or brain.pathClock <= 0 then
			requestPath(tank, brain, position, goal)
		end
	end
	return if aggressive then nil else target
end

-- The stick toward the next waypoint, or the goal itself without a route.
local function routeDirection(brain: Brain, position: Vector3): Vector2
	local goal = brain.goal
	if not goal then
		return Vector2.zero
	end
	local waypoint = brain.waypoints[brain.waypointIndex]
	while waypoint and flat(waypoint - position).Magnitude < WAYPOINT_RADIUS do
		brain.waypointIndex += 1
		waypoint = brain.waypoints[brain.waypointIndex]
	end
	local toward = flat((waypoint or goal) - position)
	if toward.Magnitude > GOAL_RADIUS then
		return Vector2.new(toward.X, toward.Z).Unit
	end
	return Vector2.zero
end

-- Pushing on the tracks but going nowhere: back out at a slant for a moment.
local function checkStuck(
	tank: Tanks.Tank,
	brain: Brain,
	position: Vector3,
	move: Vector2,
	dt: number
)
	brain.stuckCheck -= dt
	if brain.stuckCheck > 0 then
		return
	end
	brain.stuckCheck = STUCK_CHECK_SECONDS
	if brain.lastPosition and move.Magnitude > 0.5 and brain.recovery <= 0 then
		if flat(position - brain.lastPosition).Magnitude < 0.15 * M then
			brain.stuckClock += STUCK_CHECK_SECONDS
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
			brain.pathGoal = nil
		end
	end
	brain.lastPosition = position
end

local function step(tank: Tanks.Tank, dt: number)
	local model = tank.model
	local hull = model and model.PrimaryPart
	if not model or not hull then
		return
	end
	local brain: Brain = tank.brain
	local position = flat(hull.Position)
	if brain.life ~= tank.life then
		resetLife(tank, brain, position)
	end
	local profile = BotRules.profiles[brain.personality]
	local aggressive = brain.ultra
	local tuning = BotRules.tuning(Config.BotDifficulty)
	local turnSpeed = BotRules.turretTurnSpeed(profile, aggressive)
	local function turn(desired: number): number
		local limit = turnSpeed * dt
		return tank.aim + math.clamp(Driving.angleDelta(tank.aim, desired), -limit, limit)
	end
	local preferred = BotRules.preferredAmmo(brain.personality, tank.ammo)

	brain.decision -= dt
	brain.reaction -= dt
	brain.fireDelay = math.max(0, brain.fireDelay - dt)
	brain.memory -= dt
	brain.alarm -= dt
	brain.pathClock -= dt
	local sighted: Tanks.Tank? = nil
	if brain.decision <= 0 then
		sighted = decide(tank, brain, position, preferred)
	end

	local move = routeDirection(brain, position)
	local fire = false
	local firingRange = 0
	tank.selected = "Standard"
	local target = brain.target
	local hullAt = if target and listed(target) then Tanks.position(target) else nil
	if target and hullAt and brain.memory > 0 then
		local actual = flat(hullAt)
		brain.sightClock -= dt
		local seen: boolean
		if sighted == target then
			seen = true
			brain.sightTarget = target
			brain.targetVisible = true
			brain.sightClock = SIGHT_REFRESH_SECONDS
		elseif brain.sightTarget ~= target or brain.sightClock <= 0 then
			seen = visible(position, actual)
			brain.sightTarget = target
			brain.targetVisible = seen
			brain.sightClock = SIGHT_REFRESH_SECONDS
		else
			seen = brain.targetVisible
		end
		if seen then
			tank.selected = preferred
		end
		if seen or aggressive then
			brain.lastSeen = actual
		end
		local q = brain.lastSeen
		local targetHull = target.model and target.model.PrimaryPart
		local velocity = if seen and targetHull
			then flat(targetHull.AssemblyLinearVelocity)
			else Vector3.zero
		local d = (q - position).Magnitude
		firingRange = d
		-- Lead by a share of the target's travel while the shell flies (velocity × time).
		local lead = velocity * (d * BotRules.LEAD / Config.Weapons[preferred].speed)
		local aimAt = q + lead - position
		local desired = math.atan2(aimAt.X, aimAt.Z) + brain.aimError
		tank.aim = turn(desired)
		fire = seen
			and d <= profile.sight * M
			and brain.reaction <= 0
			and math.abs(Driving.angleDelta(tank.aim, desired)) < BotRules.fireAngle(profile)
		if brain.mode == "Fight" and seen and brain.recovery <= 0 then
			local strafe = if brain.slot % 2 == 0 then -1 else 1
			move = BotRules.combatMovement(
				profile,
				aggressive,
				q.X - position.X,
				q.Z - position.Z,
				strafe
			)
		end
		if
			brain.personality == "Minelayer"
			and d < BotRules.MINE_RANGE * M
			and tank.mineCooldown <= 0
		then
			Weapons.placeMine(tank)
		end
	elseif move.Magnitude > 0 then
		tank.aim = turn(math.atan2(move.X, move.Y))
	end

	-- The lanes only need checking for a shot that can leave now.
	if
		fire
		and brain.fireDelay <= 0
		and allyBlocks(tank, position, tank.aim, Tanks.equipped(tank), firingRange)
	then
		fire = false
	end
	-- The personality's cadence: after each shot, wait its reload before the next.
	if brain.fireDelay > 0 or tank.cooldown > 0 then
		fire = false
	elseif fire then
		brain.fireDelay = BotRules.fireDelay(
			profile,
			aggressive,
			Tanks.equipped(tank),
			tank.rapid > 0,
			Config.rankFor(tank.xp).fireRate,
			tuning,
			math.random()
		)
	end
	tank.firing = fire

	checkStuck(tank, brain, position, move, dt)
	if brain.recovery > 0 then
		brain.recovery -= dt
		move = brain.recoveryMove
	end
	local length = math.max(1, move.Magnitude)
	move = move / length * BotRules.movementScale(profile, aggressive)
	local stats = Config.Vehicles[tank.vehicle]
	local result = Driving.step(tank.heading, move, stats.speed, tank.speed > 0, true, dt)
	tank.heading = result.heading
	Driving.apply(model, result)
	Tanks.publishAim(tank)
end

-- The next bot's seat on `team`: the first slot after the team's players that no bot
-- holds, its role there and the chassis that role drives. `humans` counts each team's
-- players.
function Bots.seat(team: number, bots: { Tanks.Tank }, humans: { number }): Seat
	local held = {}
	for _, bot in bots do
		local brain: Brain? = bot.brain
		if brain then
			held[brain.slot] = true
		end
	end
	local slot = humans[team] or 0
	while held[slot] do
		slot += 1
	end
	local personality, ultra = BotRules.assignment(slot, team, BotRules.ordinal(team, slot, humans))
	return {
		slot = slot,
		personality = personality,
		ultra = ultra,
		vehicle = BotRules.profiles[personality].chassis,
	}
end

function Bots.attach(tank: Tanks.Tank, seat: Seat?)
	tank.brain = newBrain(seat or Bots.seat(tank.team, {}, { 0, 0 }))
end

-- A capture's still field (DebugHook's `calm`, after the web page's): bots neither think,
-- move nor fire while it is on.
Bots.calm = false

-- A calm bot's command: stand where it is, holding its heading and its fire.
local function hold(tank: Tanks.Tank, dt: number)
	local model = tank.model
	if not model then
		return
	end
	tank.firing = false
	local stats = Config.Vehicles[tank.vehicle]
	local result = Driving.step(tank.heading, Vector2.zero, stats.speed, false, true, dt)
	tank.heading = result.heading
	Driving.apply(model, result)
end

function Bots.step(dt: number)
	for _, tank in Tanks.list do
		if tank.isBot and tank.alive then
			if not tank.brain then
				Bots.attach(tank)
			end
			if Bots.calm then
				hold(tank, dt)
			else
				step(tank, dt)
			end
		end
	end
end

Tanks.onHit = noticeHit

return Bots
