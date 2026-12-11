--!strict
-- The Team Support bot's Hunter state (sim/humvee_tactics.rs). One per life.
-- The game clock advances only when the bot plays. All points are flat, in studs.
local Config = require(script.Parent.Config)
local M = Config.M
local Hunter = {}

local RANGE = 28 * M
local MIN_RANGE = 16 * M
local MAX_HOLD_RANGE = 32 * M
local ARRIVAL = 2 * M
local REPLAN_SECONDS = 1
local WITHDRAW_SECONDS = 4.5
local RELOAD_PAUSE = 0.6
local SEARCH_SECONDS = 5
local REPOSITION_DISTANCE = 4 * M
local THREAT_MOVED_DISTANCE = 4 * M
local FIRING_POINT_ARRIVAL = 3 * M
local HIDDEN_ESCAPE_BONUS = 40 * M
local MINIMUM_OPEN_GAIN = 5 * M
local ESCAPE_RADII = { 8 * M, 14 * M }
local DIRECTIONS = 12
local FLANK_ANGLES = { 0.3, 0.6, 0.9, -0.3, -0.6, 0 }
local CELL = 1.5 * M -- navigation.rs CELL_SIZE

export type World = {
	half: number,
	visible: (Vector3, Vector3) -> boolean,
	blocked: (Vector3) -> boolean,
	clear: (Vector3, Vector3) -> boolean,
}

export type State = {
	phase: "Attack" | "Withdraw" | "Hide",
	elapsed: number,
	escape: Vector3,
	firingPoint: Vector3,
	candidate: number,
	rejected: boolean,
	readyAt: number,
	replanAt: number,
	deadline: number,
	lastShot: Vector3?,
	plannedThreat: Vector3?,
	flank: number,
	aimSeconds: number,
	aimTarget: number?,
	departureAt: number,
	avoidance: Vector2,
	avoidanceTime: number,
}

function Hunter.new(team: number, position: Vector3): State
	return {
		phase = "Attack",
		elapsed = 0,
		escape = position,
		firingPoint = position,
		candidate = 0,
		rejected = false,
		readyAt = 0,
		replanAt = 0,
		deadline = 0,
		lastShot = nil,
		plannedThreat = nil,
		flank = if team == 1 then 1 else -1,
		aimSeconds = 0,
		aimTarget = nil,
		departureAt = 0,
		avoidance = Vector2.zero,
		avoidanceTime = 0,
	}
end

-- bot_strategy.rs: reduce the usual target score for each other visible enemy
-- near it. This keeps the first equal candidate in roster order.
local CROWD_RADIUS = 14 * M
local CROWD_PENALTY = 12 * M
function Hunter.choose<T>(seen: { T }, positions: { [T]: Vector3 }, scores: { [T]: number }): T?
	local best: T? = nil
	local high = -math.huge
	for _, candidate in seen do
		local value = scores[candidate]
		for _, other in seen do
			if
				other ~= candidate
				and (positions[other] - positions[candidate]).Magnitude < CROWD_RADIUS
			then
				value -= CROWD_PENALTY
			end
		end
		if value > high then
			best, high = candidate, value
		end
	end
	return best
end

-- navigation.rs point(index(position)): candidates land at cell centres.
local function point(world: World, position: Vector3): Vector3
	local count = math.ceil(2 * math.max(Config.Arena.half, world.half) / CELL)
	local half = count * CELL / 2
	local x = math.clamp(math.floor((position.X + half) / CELL), 0, count - 1)
	local z = math.clamp(math.floor((position.Z + half) / CELL), 0, count - 1)
	return Vector3.new((x + 0.5) * CELL - half, 0, (z + 0.5) * CELL - half)
end

local function offset(at: Vector3, angle: number, radius: number): Vector3
	return at + Vector3.new(math.sin(angle) * radius, 0, math.cos(angle) * radius)
end

-- Only check a route when it could beat the best clear one so far.
local function escape(world: World, from: Vector3, threat: Vector3): Vector3?
	local away = math.atan2(from.X - threat.X, from.Z - threat.Z)
	local distance = (from - threat).Magnitude
	local best: Vector3? = nil
	local high = -math.huge
	for _, radius in ESCAPE_RADII do
		for i = 0, DIRECTIONS - 1 do
			local at = point(world, offset(from, away + i * 2 * math.pi / DIRECTIONS, radius))
			local range = (at - threat).Magnitude
			if range < MIN_RANGE or world.blocked(at) then
				continue
			end
			local hidden = not world.visible(at, threat)
			local gain = range - distance
			if not hidden and gain < MINIMUM_OPEN_GAIN then
				continue
			end
			local score = (if hidden then HIDDEN_ESCAPE_BONUS else 0) + gain - (from - at).Magnitude
			if score > high and world.clear(from, at) then
				best, high = at, score
			end
		end
	end
	return best
end

local function retreat(state: State, world: World, at: Vector3, threat: Vector3)
	state.phase = "Withdraw"
	state.escape = escape(world, at, threat) or at
	state.readyAt = state.elapsed + REPLAN_SECONDS
	state.deadline = state.elapsed + WITHDRAW_SECONDS
end

-- A firing point must have an exit. Roblox computes winding paths asynchronously
-- in Bots; the same distance rule is checked on their returned waypoints.
function Hunter.safeWaypoint(at: Vector3, threat: Vector3): boolean
	return (at - threat).Magnitude >= MIN_RANGE - 2 * M
end

-- Resume the candidate loop on a later decision when the navigation grid
-- reports that the first choice would require a route through the enemy.
function Hunter.rejectPath(state: State)
	state.rejected = true
	state.replanAt = 0
end

-- Called on the normal decision cadence. Nil gives control back to the bot's
-- ordinary pickup and patrol decisions.
function Hunter.goal(
	state: State,
	world: World,
	at: Vector3,
	threat: Vector3,
	hasTarget: boolean,
	reload: number
): Vector3?
	local elapsed = state.elapsed
	local distance = (at - threat).Magnitude
	if state.phase == "Attack" and hasTarget and distance < MIN_RANGE then
		retreat(state, world, at, threat)
	end
	if state.phase ~= "Attack" then
		local reached = (at - state.escape).Magnitude < ARRIVAL
		if reached then
			state.phase = "Hide"
		end
		if
			elapsed >= state.replanAt
			and ((reached and world.visible(at, threat)) or distance < MIN_RANGE)
		then
			local nextPoint = escape(world, at, threat)
			if nextPoint then
				state.escape = nextPoint
				state.phase = "Withdraw"
				reached = false
			end
			state.replanAt = elapsed + REPLAN_SECONDS
		end
		if elapsed < state.readyAt or reload > 0 or (not reached and elapsed < state.deadline) then
			return state.escape
		end
		state.phase = "Attack"
		state.plannedThreat = nil
		state.replanAt = 0
	end

	if not hasTarget and (not state.lastShot or elapsed > state.deadline + SEARCH_SECONDS) then
		return nil
	end
	if elapsed < state.replanAt then
		return state.firingPoint
	end
	state.replanAt = elapsed + REPLAN_SECONDS
	local planned = state.plannedThreat
	local sameThreat = planned ~= nil and (planned - threat).Magnitude < THREAT_MOVED_DISTANCE
	if
		sameThreat
		and not state.rejected
		and not world.blocked(state.firingPoint)
		and world.visible(state.firingPoint, threat)
	then
		return state.firingPoint
	end

	local angle = math.atan2(at.X - threat.X, at.Z - threat.Z)
	local last = state.lastShot
	local hold = not last and distance >= MIN_RANGE and distance <= MAX_HOLD_RANGE
	local first = if hold then 0 else 1
	if sameThreat and state.rejected then
		first = state.candidate + 1
	end
	state.rejected = false
	for i = first, #FLANK_ANGLES do
		local candidate = if i == 0
			then at
			else offset(threat, angle + FLANK_ANGLES[i] * state.flank, RANGE)
		local goal = point(world, candidate)
		if
			(last and (goal - last).Magnitude < REPOSITION_DISTANCE)
			or world.blocked(goal)
			or not world.visible(goal, threat)
		then
			continue
		end
		local exit = escape(world, goal, threat)
		if exit then
			state.escape = exit
			state.candidate = i
			state.firingPoint = goal
			state.plannedThreat = threat
			return goal
		end
	end
	retreat(state, world, at, threat)
	return state.escape
end

function Hunter.inPosition(state: State, at: Vector3, threat: Vector3): boolean
	return state.phase == "Attack"
		and not state.rejected
		and state.plannedThreat ~= nil
		and (at - threat).Magnitude >= MIN_RANGE
		and (at - state.firingPoint).Magnitude < FIRING_POINT_ARRIVAL
end

function Hunter.steady(
	state: State,
	target: number?,
	clear: boolean,
	reload: number,
	dt: number
): boolean
	if target ~= state.aimTarget then
		state.aimSeconds = 0
		state.aimTarget = target
	end
	if not target or not clear or reload > 0 then
		state.aimSeconds = 0
		return false
	end
	state.aimSeconds += dt
	return state.aimSeconds >= Config.Hunter.aimSeconds
end

function Hunter.holding(state: State): boolean
	return state.aimSeconds > 0 or state.elapsed < state.departureAt
end

-- Only the server's successful launch callback advances the cycle.
function Hunter.fired(state: State, at: Vector3, reload: number)
	state.lastShot = at
	state.flank *= -1
	state.aimSeconds = 0
	state.departureAt = state.elapsed + Config.Hunter.departureSeconds
	state.phase = "Withdraw"
	state.readyAt = state.elapsed + reload + RELOAD_PAUSE
	state.deadline = state.elapsed + WITHDRAW_SECONDS
	state.replanAt = state.elapsed + REPLAN_SECONDS
	state.avoidanceTime = 0
end

return Hunter
