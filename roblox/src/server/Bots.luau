-- The bot brain, ported from crates/core/src/sim/ai.rs and bot_strategy.rs: each bot
-- plays a role (BotRules: Scout, Guard, Sniper, Heavy, Minelayer, Support, Artillery)
-- with its own sight, range, turret slew, cadence and aim error. A decision every
-- 0.22-0.42 s picks the nearest enemy it can see (or the one that just shot it), a
-- fresh aim error and a goal: a repair when hurt, a pickup close by, the target, or its
-- flank when nothing is in sight. Every step it slews the turret toward a led aim and
-- fires once it has reacted, the turret is on, and no ally stands in the lane; the
-- personality's cadence spaces its shots. Bots drive with the same Driving.step players
-- use, path round cover on the original's grid and back out when stuck.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BotRules = require(Shared.BotRules)
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Hunter = require(Shared.Hunter)
local Navigation = require(Shared.Navigation)

local Arena = require(script.Parent.Arena)
local Pickups = require(script.Parent.Pickups)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)

local M = Config.M
local Bots = {}

local PATH_INTERVAL = 1.4
local WAYPOINT_RADIUS = 0.55 * M
local GOAL_RADIUS = 0.25 * M
local LOOKAHEAD_WAYPOINTS = 8
local BRAKING_DISTANCE = 1.5 * M
local PATH_GOAL_DRIFT = 4 * M -- a goal this far from the route's end asks for a new route
local STUCK_SECONDS = 0.9
local STUCK_CHECK_SECONDS = 0.12
local RECOVERY_SECONDS = 0.8

export type Seat = { slot: number, personality: string, ultra: boolean, vehicle: string }

type Brain = {
	hunter: Hunter.State?,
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
	steering: Navigation.Steering,
	pathFailed: boolean, -- the last search found no path: wait out pathClock before retrying
	stuckCheck: number,
	lastPosition: Vector3?,
	stuckClock: number,
	recovery: number,
	recoveryMove: Vector2,
}

local function newBrain(seat: Seat): Brain
	return {
		hunter = nil,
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
		steering = { avoidance = Vector2.zero, avoidanceTime = 0 },
		pathFailed = false,
		stuckCheck = 0,
		lastPosition = nil,
		stuckClock = 0,
		recovery = 0,
		recoveryMove = Vector2.zero,
	}
end

-- A new life starts with a clear head (tank_lifecycle.rs `respawn`), its first decision
-- staggered by its slot as the original's tanks are.
local function resetLife(tank: Tanks.Tank, brain: Brain, position: Vector3)
	brain.life = tank.life
	brain.steering.avoidance = Vector2.zero
	brain.steering.avoidanceTime = 0
	brain.hunter = if tank.vehicle == "Humvee" then Hunter.new(tank.team, position) else nil
	brain.mode = "Advance"
	brain.decision = if (Config.SoloActive or brain.hunter) and tank.deaths > 0
		then 0
		else brain.slot * BotRules.DECISION_STAGGER_SECONDS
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

local visible = Tanks.visible

-- navigation.rs grows obstacles by the game's hull clearance. Probe the
-- current collidable cover here so a new opening is useful on the next plan.
local CLEARANCE = 1.35 * M
local PROBE_HEIGHT = 0.5 * M
local navBox = Vector3.new(2 * CLEARANCE, PROBE_HEIGHT, 2 * CLEARANCE)
local navLift = Vector3.new(0, PROBE_HEIGHT, 0)
local navOverlap = OverlapParams.new()
navOverlap.FilterType = Enum.RaycastFilterType.Include
navOverlap.RespectCanCollide = true
navOverlap.MaxParts = 1
local navFolder: Instance? = nil
local grid: Navigation.Grid? = nil
local hunterWorld: Hunter.World = {
	half = Config.Arena.half,
	visible = visible,
	blocked = function(at)
		if math.max(math.abs(at.X), math.abs(at.Z)) + CLEARANCE > Arena.half() then
			return true
		end
		return #workspace:GetPartBoundsInBox(CFrame.new(at + navLift), navBox, navOverlap) > 0
	end,
	clear = function(from, to)
		-- Planning and waypoint following must agree near a cell corner.
		return (grid :: Navigation.Grid).clear(from, to)
	end,
}
Arena.onFootprintChanged = function(cover)
	if grid then
		-- Include rotated cover and the hull margin beyond its last cell.
		grid.invalidate(cover.position, (cover.def.w + cover.def.d) * M / 2 + CLEARANCE)
	end
end
-- simulation.rs refresh_breachable_covers: keep map order, including
-- destroyed entries so a rebuild can put them back in play.
local breachable: { Arena.CoverState } = {}
local members: { [Model]: { BasePart } } = setmetatable({}, { __mode = "k" }) :: any

-- structure_physics.rs breach_point: the nearest standing timber member
-- or tower leg at shell height. A fallen member leaves the cover model.
local function breachPoint(cover: Arena.CoverState, position: Vector3): Vector3?
	if cover.def.kind == "Concrete" then
		return flat(cover.position)
	end
	local model = cover.model
	local parts = members[model]
	if not parts then
		parts = {}
		for _, part in model:GetChildren() do
			if
				part:IsA("BasePart")
				and part.CanQuery
				and (part.Name == "Member" or part.Name == "Leg" or part.Name == "Hit")
				and math.abs(part.Position.Y - M) <= part.Size.Y / 2
			then
				table.insert(parts, part)
			end
		end
		members[model] = parts
	end
	local nearest, distance = nil, math.huge
	for _, part in parts do
		if part.Parent == model then
			local at = flat(part.Position)
			local d = (at - position).Magnitude
			if d < distance then
				nearest, distance = at, d
			end
		end
	end
	return nearest
end

local function breachTarget(position: Vector3, goal: Vector3): Vector3?
	local route = flat(goal - position)
	if route.Magnitude < GOAL_RADIUS then
		return nil
	end
	local direction = route.Unit
	for _, cover in breachable do
		if cover.alive and BotRules.onRoute(direction, flat(cover.position) - position, true) then
			local point = breachPoint(cover, position)
			if point and BotRules.onRoute(direction, point - position, false) then
				return point
			end
		end
	end
	return nil
end

local function prepareNavigation()
	if navFolder ~= Arena.folder then
		navFolder = Arena.folder
		table.clear(breachable)
		table.clear(members)
		for _, cover in Arena.covers do
			local kind = cover.def.kind
			if
				Arena.isDestructible(cover)
				and (kind == "Timber" or kind == "Tower" or kind == "Concrete")
			then
				table.insert(breachable, cover)
			end
		end
		-- A fallen member may roll or disappear. Only steering sees debris.
		navOverlap.FilterDescendantsInstances = { Arena.coverFolder, Arena.stumpFolder }
		navOverlap.CollisionGroup = "Tanks"
		hunterWorld.half = Arena.half()
		grid = Navigation.new(hunterWorld.half, hunterWorld.blocked)
	end
end

-- Unlike route planning, local steering also sees other vehicles and loose
-- obstacles. Reuse the cast across steering calls, excluding the moving bot.
local steerRay = RaycastParams.new()
steerRay.RespectCanCollide = true
steerRay.CollisionGroup = "Tanks"
local function steer(brain: Brain, model: Model, hull: BasePart, move: Vector2, dt: number): Vector2
	steerRay.FilterDescendantsInstances = { model }
	local origin = hull.Position
	-- Leave a little room above the floor when a hull rocks on its tracks.
	local size = hull.Size * Vector3.new(1, 0.9, 1)
	return Navigation.steer(
		brain.hunter or brain.steering,
		brain.hunter ~= nil,
		move,
		dt,
		function(direction, length)
			local toward = Vector3.new(direction.X, 0, direction.Y)
			local hit = workspace:Blockcast(
				CFrame.lookAt(origin, origin + toward),
				size,
				toward * length,
				steerRay
			)
			return if hit then hit.Distance else length
		end
	)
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

-- The arena's floor and narrow alleys frequently give Roblox's avatar
-- pathfinder NoPath even when a tank has room. Use the same planar cells
-- as the Rust game. Bound work on crowded maps and stagger new searches.
local MAX_SEARCHES_PER_STEP = 2
local searches = 0
local function requestPath(brain: Brain, from: Vector3, to: Vector3)
	local nav = grid :: Navigation.Grid
	if searches >= MAX_SEARCHES_PER_STEP then
		return
	end
	searches += 1
	brain.pathClock = PATH_INTERVAL * (0.8 + math.random() * 0.4)
	brain.pathGoal = to
	brain.waypointIndex = 1
	brain.pathFailed = not nav.find(from, to, brain.waypoints)
	local hunter = brain.hunter
	if
		hunter
		and hunter.phase == "Attack"
		and hunter.firingPoint == to
		and hunter.plannedThreat
	then
		for _, point in brain.waypoints do
			if not Hunter.safeWaypoint(point, hunter.plannedThreat) then
				brain.pathFailed = true
				break
			end
		end
		if brain.pathFailed then
			table.clear(brain.waypoints)
			brain.pathGoal = nil
			brain.goal = nil
			Hunter.rejectPath(hunter)
		end
	end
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
local threats: { Tanks.Tank } = {}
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
	local solo = Config.SoloActive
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
	local hunter = brain.hunter
	local target: Tanks.Tank? = nil
	if hunter then
		table.clear(threats)
		for _, other in enemies do
			if aggressive or visible(position, enemyPosition[other]) then
				table.insert(threats, other)
			end
		end
		target = Hunter.choose(threats, enemyPosition, enemyScore)
	else
		table.sort(enemies, byScore)
		for _, other in enemies do
			if aggressive or visible(position, enemyPosition[other]) then
				target = other
				break
			end
		end
	end

	local function reactTo(chosen: Tanks.Tank)
		if chosen ~= previousTarget then
			brain.reaction = BotRules.reaction(aggressive, tuning, math.random(), solo)
		end
	end
	if target then
		reactTo(target)
		brain.target = target
		brain.memory = if aggressive
			then BotRules.AGGRESSIVE_MEMORY_SECONDS
			else BotRules.MEMORY_SECONDS
		brain.lastSeen = enemyPosition[target]
		if not hunter then
			brain.goal = brain.lastSeen
		end
		brain.mode = "Fight"
	elseif attacker then
		-- Nobody in sight: turn toward the shooter and close in to find it.
		reactTo(attacker)
		brain.target = attacker
		brain.memory = brain.alarm
		brain.lastSeen = brain.attackedFrom
		if not hunter then
			brain.goal = brain.attackedFrom
		end
		brain.mode = "Fight"
	elseif brain.memory <= 0 then
		brain.target = nil
		brain.mode = "Advance"
	end
	brain.aimError =
		BotRules.aimError(profile, tuning, math.random(), if solo then math.random() else nil)

	if hunter then
		local goal = Hunter.goal(
			hunter,
			hunterWorld,
			position,
			brain.lastSeen,
			brain.target ~= nil and brain.memory > 0,
			math.max(tank.cooldown, brain.fireDelay)
		)
		if goal then
			brain.mode = if hunter.phase == "Attack" then "Fight" else "Retreat"
			brain.pickupTarget = nil
			if brain.goal ~= goal then
				brain.waypoints = {}
				brain.pathGoal = nil
				brain.pathFailed = false
			end
			brain.goal = goal
			if
				(goal - position).Magnitude > WAYPOINT_RADIUS
				and not hunterWorld.clear(position, goal)
			then
				if brain.pathGoal ~= goal or brain.pathClock <= 0 then
					requestPath(brain, position, goal)
				end
			else
				table.clear(brain.waypoints)
				brain.pathGoal = nil
			end
			return if aggressive then nil else target
		end
	end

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
	elseif solo and target == nil and brain.mode == "Advance" then
		-- bot_strategy.rs: every Solo role, even Support, closes on the
		-- player while advancing, including when out of sight.
		for _, other in Tanks.list do
			local at = not other.isBot and other.alive and Tanks.position(other)
			if at then
				brain.goal = flat(at)
				break
			end
		end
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
	if
		not solo
		and not hunter
		and target == nil
		and brain.mode == "Advance"
		and brain.personality == "Support"
	then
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
			requestPath(brain, position, goal)
		end
	end
	return if aggressive then nil else target
end

-- bot_movement.rs route_direction: skip only visible corners and brake
-- toward the last cell. A failed search must not drive into a wall.
local function routeDirection(brain: Brain, position: Vector3): Vector2
	local goal = brain.goal
	if not goal then
		return Vector2.zero
	end
	local nav = grid :: Navigation.Grid
	local points = brain.waypoints
	local index = brain.waypointIndex
	while points[index] and (points[index] - position).Magnitude < WAYPOINT_RADIUS do
		index += 1
	end
	for i = index + 1, math.min(index + LOOKAHEAD_WAYPOINTS - 1, #points) do
		if not nav.clear(position, points[i]) then
			break
		end
		index = i
	end
	brain.waypointIndex = index
	local waypoint = points[index]
	if not waypoint and not nav.clear(position, goal) then
		return Vector2.zero
	end
	local toward = flat((waypoint or goal) - position)
	local distance = toward.Magnitude
	if distance < GOAL_RADIUS then
		return Vector2.zero
	end
	local speed = if index < #points then 1 else math.min(1, distance / BRAKING_DISTANCE)
	return Vector2.new(toward.X, toward.Z) * (speed / distance)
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
	local solo = Config.SoloActive
	local aggressive = brain.ultra
	local tuning = BotRules.tuning(Config.BotDifficulty)
	local turnSpeed = BotRules.turretTurnSpeed(profile, aggressive, solo)
	local function turn(desired: number): number
		local limit = turnSpeed * dt
		return tank.aim + math.clamp(Driving.angleDelta(tank.aim, desired), -limit, limit)
	end
	local hunter = brain.hunter
	if hunter then
		hunter.elapsed += dt
	end
	local preferred = if hunter then "Tow" else BotRules.preferredAmmo(brain.personality, tank.ammo)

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
	local hunterLane = false
	local targetInSight = false
	tank.selected = "Standard"
	local target = brain.target
	local hullAt = if target and listed(target) then Tanks.position(target) else nil
	if target and hullAt and brain.memory > 0 then
		local actual = flat(hullAt)
		-- Reuse a decision's ray only on the tick it was cast (ai.rs).
		-- A tank that just slipped behind cover must stop supplying live aim.
		local seen = sighted == target or visible(position, actual)
		if seen then
			targetInSight = true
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
		local leadScale = if solo then BotRules.SOLO_LEAD else BotRules.LEAD
		local lead = velocity * (d * leadScale / Config.Weapons[preferred].speed)
		local aimAt = q + lead - position
		local desired = math.atan2(aimAt.X, aimAt.Z) + brain.aimError
		tank.aim = turn(desired)
		if hunter then
			hunterLane = seen and Hunter.inPosition(hunter, position, q)
		end
		fire = seen
			and (not hunter or hunterLane)
			and d <= profile.sight * M
			and brain.reaction <= 0
			and math.abs(Driving.angleDelta(tank.aim, desired)) < BotRules.fireAngle(profile)
		if not hunter and brain.mode == "Fight" and seen and brain.recovery <= 0 then
			-- ai.rs role is half the tank index; Solo seats the player first.
			local role = if solo then (brain.slot + 1) // 2 else brain.slot
			local strafe = if role % 2 == 0 then -1 else 1
			move = BotRules.combatMovement(
				profile,
				aggressive,
				q.X - position.X,
				q.Z - position.Z,
				strafe
			)
		end
		if
			not solo
			and brain.personality == "Minelayer"
			and d < BotRules.MINE_RANGE * M
			and tank.mineCooldown <= 0
		then
			Weapons.placeMine(tank)
		end
	elseif move.Magnitude > 0 then
		tank.aim = turn(math.atan2(move.X, move.Y))
	end

	-- ai.rs: a visible opponent owns the turret even during reaction time.
	-- Otherwise a route-clearing shot spends the same reload as a combat shot.
	if not hunter and not targetInSight and brain.goal then
		local point = breachTarget(position, brain.goal)
		if point then
			local offset = point - position
			local desired = math.atan2(offset.X, offset.Z)
			tank.aim = turn(desired)
			firingRange = offset.Magnitude
			fire = math.abs(Driving.angleDelta(tank.aim, desired)) < BotRules.BREACH_FIRE_ANGLE
		end
	end

	-- The lanes only need checking for a shot that can leave now.
	if
		fire
		and (brain.fireDelay <= 0 or hunterLane)
		and allyBlocks(tank, position, tank.aim, Tanks.equipped(tank), firingRange)
	then
		fire = false
		hunterLane = false
	end
	if hunter then
		local steady = Hunter.steady(
			hunter,
			if target then target.id else nil,
			hunterLane,
			math.max(tank.cooldown, brain.fireDelay),
			dt
		)
		fire = fire and steady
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
			math.random(),
			solo
		)
	end
	tank.firing = fire

	if hunter and Hunter.holding(hunter) then
		brain.stuckClock = 0
		move = Vector2.zero
	else
		checkStuck(tank, brain, position, move, dt)
		if brain.recovery > 0 then
			brain.recovery -= dt
			move = brain.recoveryMove
		end
		move = steer(brain, model, hull, move, dt)
	end
	local length = math.max(1, move.Magnitude)
	move = move / length * BotRules.movementScale(profile, aggressive, solo)
	local stats = Config.Vehicles[tank.vehicle]
	-- tank_driving.rs: a hunter turns around to retreat, except when stuck.
	local reverse = not hunter or brain.recovery > 0
	local result = Driving.step(tank.heading, move, stats.speed, tank.speed > 0, reverse, dt)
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
	return BotRules.teamSeat(team, slot, humans)
end

Bots.soloSeat = BotRules.soloSeat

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
	prepareNavigation()
	searches = 0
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

Weapons.onTowFired = function(tank: Tanks.Tank)
	local brain: Brain? = tank.brain
	local at = Tanks.position(tank)
	if brain and brain.hunter and at then
		local hunter = brain.hunter
		Hunter.fired(hunter, flat(at), math.max(tank.cooldown, brain.fireDelay))
		brain.mode = "Retreat"
		brain.recovery = 0
		brain.goal = hunter.escape
		brain.pathGoal = nil
		brain.waypoints = {}
	end
end

Tanks.onHit = noticeHit

return Bots
