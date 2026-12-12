--!strict
-- sim/navigation.rs: hull-inflated cells, four neighbours and A* ties in
-- discovery order. The server samples the actual arena's colliders on first
-- use. All bots share one bounded grid and scratch space for sequential searches.
local M = require(script.Parent.Config).M
local Navigation = {}
local CELL = 1.5 * M
local SEARCH_RADIUS = 8
local STEPS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local REBUILD_PADDING = 2 * M

local function push(heap: { number }, key: number)
	local child = #heap + 1
	while child > 1 do
		local parent = child // 2
		if heap[parent] <= key then
			break
		end
		heap[child] = heap[parent]
		child = parent
	end
	heap[child] = key
end

local function pop(heap: { number }): number
	local first, last = heap[1], heap[#heap]
	heap[#heap] = nil
	if #heap == 0 then
		return first
	end
	local parent = 1
	while 2 * parent <= #heap do
		local child = 2 * parent
		if child < #heap and heap[child + 1] < heap[child] then
			child += 1
		end
		if last <= heap[child] then
			break
		end
		heap[parent] = heap[child]
		parent = child
	end
	heap[parent] = last
	return first
end

function Navigation.new(half: number, blocked: (Vector3) -> boolean)
	local width = math.max(80, math.ceil(half * 2 / CELL))
	local edge = width * CELL / 2
	local capacity = width * width
	local occupied: { boolean? } = table.create(capacity)
	local function axis(x: number): number
		return math.clamp(math.floor((x + edge) / CELL), 0, width - 1)
	end
	local function cell(x: number, z: number): number
		return 1 + axis(x) + axis(z) * width
	end
	local function point(id: number): Vector3
		local x, z = (id - 1) % width, (id - 1) // width
		return Vector3.new((x + 0.5) * CELL - edge, 0, (z + 0.5) * CELL - edge)
	end
	local function solid(id: number): boolean
		if occupied[id] == nil then
			occupied[id] = blocked(point(id))
		end
		return occupied[id] == true
	end
	local function nearest(at: Vector3): number
		local x, z = axis(at.X), axis(at.Z)
		for radius = 0, SEARCH_RADIUS do
			for b = math.max(0, z - radius), math.min(width - 1, z + radius) do
				for a = math.max(0, x - radius), math.min(width - 1, x + radius) do
					local id = b * width + a + 1
					if not solid(id) then
						return id
					end
				end
			end
		end
		return cell(at.X, at.Z)
	end

	-- A destination can be in a solid cell even if A* finds a nearby open
	-- endpoint. Save the corrected goal too, so the final approach can finish.
	local function isBlocked(at: Vector3): boolean
		return solid(cell(at.X, at.Z))
	end
	local function destination(at: Vector3): Vector3
		return if isBlocked(at) then point(nearest(at)) else at
	end
	-- navigation.rs wall_off. A failed search already visited its whole
	-- connected region. Retry only if the occupancy changed or the new
	-- destination is within it.
	local region: { number } = table.create(capacity, 0)
	local regionFloor = 1
	local search = 0
	local version = 0
	local function revision(): number
		return version
	end
	local function invalidate(at: Vector3, extent: number)
		version += 1
		regionFloor = search + 1
		local radius = extent + REBUILD_PADDING
		for z = axis(at.Z - radius), axis(at.Z + radius) do
			for x = axis(at.X - radius), axis(at.X + radius) do
				occupied[z * width + x + 1] = nil
			end
		end
	end

	local function clear(from: Vector3, to: Vector3): boolean
		local dx, dz = to.X - from.X, to.Z - from.Z
		local steps = math.max(1, math.ceil(math.sqrt(dx * dx + dz * dz) / (CELL / 3)))
		for i = 0, steps do
			local t = i / steps
			if solid(cell(from.X + dx * t, from.Z + dz * t)) then
				return false
			end
		end
		return true
	end

	local heap: { number } = {}
	local order: { number } = table.create(capacity)
	local discovered: { number } = table.create(capacity)
	local parent: { number } = table.create(capacity)
	local cost: { number } = table.create(capacity)
	local stamp: { number } = table.create(capacity, 0)
	local function find(from: Vector3, to: Vector3, path: { Vector3 }): boolean
		table.clear(path)
		local start, goal = nearest(from), nearest(to)
		if start == goal then
			return clear(from, to)
		end
		if solid(goal) or (region[start] >= regionFloor and region[start] ~= region[goal]) then
			return false
		end
		search += 1
		table.clear(heap)
		local count = 0
		local gx, gz = (goal - 1) % width, (goal - 1) // width
		local function reach(id: number, previous: number, distance: number)
			if stamp[id] ~= search then
				count += 1
				stamp[id], order[id], discovered[count] = search, count, id
			end
			parent[id], cost[id] = previous, distance
			local heuristic = math.abs((id - 1) % width - gx) + math.abs((id - 1) // width - gz)
			-- The low digits are the original discovery ordinal even if a
			-- cheaper path replaces a pending entry for this cell.
			push(heap, (distance + heuristic) * capacity + order[id] - 1)
		end
		reach(start, start, 0)
		while #heap > 0 do
			local id = discovered[pop(heap) % capacity + 1]
			if stamp[id] == -search then
				continue
			end
			if id == goal then
				local index = cost[id]
				while id ~= start do
					path[index] = point(id)
					index -= 1
					id = parent[id]
				end
				return true
			end
			stamp[id] = -search
			local x, z = (id - 1) % width, (id - 1) // width
			local distance = cost[id] + 1
			for _, step in STEPS do
				local a, b = x + step[1], z + step[2]
				if a < 0 or b < 0 or a >= width or b >= width then
					continue
				end
				local nextId = b * width + a + 1
				if
					stamp[nextId] == -search
					or (stamp[nextId] == search and cost[nextId] <= distance)
				then
					continue
				end
				if not solid(nextId) then
					reach(nextId, id, distance)
				end
			end
		end
		if not solid(start) then
			for i = 1, count do
				region[discovered[i]] = search
			end
		end
		return false
	end
	return {
		find = find,
		clear = clear,
		invalidate = invalidate,
		blocked = isBlocked,
		destination = destination,
		revision = revision,
	}
end
export type Grid = {
	blocked: (Vector3) -> boolean,
	destination: (Vector3) -> Vector3,
	revision: () -> number,
	find: (Vector3, Vector3, { Vector3 }) -> boolean,
	clear: (Vector3, Vector3) -> boolean,
	invalidate: (Vector3, number) -> (),
}

-- bot_movement.rs recover_bot. Progress is cumulative, so slowly backing
-- out counts. Take the first reachable detour, alternating sides on each jam.
local STUCK_SECONDS = 1.2
local PROGRESS_DISTANCE = 0.8 * M
local MOVEMENT_DEADZONE = 0.1
local DETOUR_DISTANCE = 6 * M
local RECOVERY_SECONDS = 1.8
local TURNS = { math.pi / 2, -math.pi / 2, math.pi, math.pi / 4 }
local detour: { Vector3 } = {}

type Recovery = {
	lastPosition: Vector3,
	stuckClock: number,
	recovery: number,
	recoveryGoal: Vector3,
	recoveries: number,
	nextDetour: number,
	waypoints: { Vector3 },
	decision: number,
}
-- Searches share the server's per-step budget. If it runs out, resume
-- with the untried directions next step, leaving the current path intact.
function Navigation.recover(
	state: Recovery,
	position: Vector3,
	desired: Vector2,
	dt: number,
	grid: Grid,
	budget: number
): (boolean, number)
	state.recovery = math.max(0, state.recovery - dt)
	if
		(position - state.lastPosition).Magnitude > PROGRESS_DISTANCE
		or desired.Magnitude < MOVEMENT_DEADZONE
	then
		state.lastPosition = position
		state.stuckClock = 0
		state.nextDetour = 1
	else
		state.stuckClock += dt
	end
	if state.recovery > 0 and (position - state.recoveryGoal).Magnitude < PROGRESS_DISTANCE then
		state.recovery = 0
	end
	if state.stuckClock < STUCK_SECONDS or state.recovery > 0 then
		return false, 0
	end
	local heading = math.atan2(desired.X, desired.Y)
	local side = if state.recoveries % 2 == 0 then 1 else -1
	local used = 0
	for i = state.nextDetour, #TURNS do
		local angle = heading + side * TURNS[i]
		local goal = position + Vector3.new(math.sin(angle), 0, math.cos(angle)) * DETOUR_DISTANCE
		if grid.blocked(goal) then
			continue
		end
		if used >= budget then
			state.nextDetour = i
			return false, used
		end
		used += 1
		if grid.find(position, goal, detour) and #detour > 0 then
			state.waypoints, detour = detour, state.waypoints
			state.recoveryGoal = goal
			state.recovery = RECOVERY_SECONDS
			state.recoveries += 1
			state.lastPosition = position
			state.nextDetour = 1
			state.stuckClock = 0
			return true, used
		end
	end
	state.stuckClock = 0
	state.nextDetour = 1
	state.decision = 0
	return false, used
end

-- sim/bot_movement.rs: probe the same candidate turns, keeping right on ties.
local CLEAR_FRACTION = 0.9
local MINIMUM_CLEARANCE = 0.2 * M
local COMMITMENT_SECONDS = 0.55
local ANGLES = {
	math.pi / 4,
	math.pi / 2,
	-math.pi / 4,
	-math.pi / 2,
	math.pi * 0.75,
	-math.pi * 0.75,
	math.pi,
}
export type Steering = { avoidance: Vector2, avoidanceTime: number }
function Navigation.steer(
	state: Steering,
	hunter: boolean,
	desired: Vector2,
	dt: number,
	clearance: (Vector2, number) -> number
): Vector2
	local lookahead = if hunter then 2.4 * M else 1.5 * M
	state.avoidanceTime = math.max(0, state.avoidanceTime - dt)
	local speed = desired.Magnitude
	if speed < 0.01 then
		state.avoidanceTime = 0
		return Vector2.zero
	end
	local direction = desired.Unit
	if
		state.avoidanceTime > 0
		and state.avoidance.Magnitude > 0
		and clearance(state.avoidance, lookahead) >= lookahead * CLEAR_FRACTION
	then
		return state.avoidance * speed
	end
	if clearance(direction, lookahead) >= lookahead * CLEAR_FRACTION then
		return desired
	end
	local best, high, room = Vector2.zero, -math.huge, 0
	for _, angle in ANGLES do
		local c, s = math.cos(angle), math.sin(angle)
		local side =
			Vector2.new(direction.X * c + direction.Y * s, direction.Y * c - direction.X * s)
		local bias = c + 0.35 * side:Dot(state.avoidance)
		if 4 + bias > high then
			local open = clearance(side, lookahead)
			local score = math.min(1, open / lookahead) * 4 + bias
			if open > MINIMUM_CLEARANCE and score > high then
				best, high, room = side, score, open
			end
		end
	end
	state.avoidance = best
	state.avoidanceTime = COMMITMENT_SECONDS
	return best * (speed * math.min(1, room / lookahead))
end

return Navigation
