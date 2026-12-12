--!strict
-- Deterministic counterparts of the web game's tests/integration/humvee.rs.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local roblox = require("@lune/roblox")
	local Hunter = shared("Hunter")
	local Navigation = shared("Navigation")
	local Config = shared("Config")
	local BotRules = shared("BotRules")
	local M = Config.M
	local function point(x: number, z: number)
		return roblox.Vector3.new(x * M, 0, z * M)
	end
	local origin, target = point(0, 0), point(0, 28)
	local function yes()
		return true
	end
	local function no()
		return false
	end
	local open = { half = Config.Arena.half, visible = yes, clear = yes, blocked = no }

	test("only Team Support slots become Hunters, including repeats on larger maps", function()
		for team = 1, 2 do
			for slot = 1, 14 do
				local seat = BotRules.teamSeat(team, slot, { 1, 0 })
				assert((seat.vehicle == "Humvee") == (slot == 5 or slot == 12))
				if seat.vehicle == "Humvee" then
					assert(seat.personality == "Support")
				else
					assert(seat.vehicle == BotRules.profiles[seat.personality].chassis)
				end
			end
		end
		assert(BotRules.soloSeat(5).vehicle == "Balanced")
		assert(not table.find(Config.VehicleOrder, "Humvee"))
	end)

	test("Hunter target scoring avoids groups and leaves ties in roster order", function()
		local positions = { point(1, 10), point(-1, 10), point(20, 0) }
		local scores = { -10 * M, -10 * M, -20 * M }
		assert(Hunter.choose({ 1, 2, 3 }, positions, scores) == 3)
		assert(Hunter.choose({ 1, 2 }, positions, scores) == 1)
		assert(Hunter.choose({ 1, 3 }, positions, scores) == 1)
		assert(Hunter.choose({}, positions, scores) == nil)
	end)

	test("a Hunter keeps a planned position and moves only after a successful launch", function()
		local state = Hunter.new(1, origin)
		local first = Hunter.goal(state, open, origin, target, true, 0)
		assert(state.phase == "Attack" and Hunter.inPosition(state, origin, target))
		assert((state.escape - target).Magnitude > 28 * M)
		assert(Hunter.goal(state, open, origin, target, true, 0) == first)
		assert(not Hunter.steady(state, 5, false, 0, 0.1))
		assert(state.phase == "Attack" and state.lastShot == nil)
		Hunter.fired(state, origin, 2.7)
		assert(state.phase == "Withdraw" and state.readyAt > 2.7)
		assert(Hunter.holding(state) and state.flank == -1)
		local escape = state.escape
		state.elapsed = 0.66
		assert(not Hunter.holding(state))
		assert(Hunter.goal(state, open, escape, target, true, 0) == escape)
		assert(state.phase == "Hide")
		state.elapsed = math.max(state.readyAt, state.deadline) + 0.1
		local nextPoint = Hunter.goal(state, open, escape, target, true, 0)
		assert(state.phase == "Attack" and (nextPoint - origin).Magnitude >= 5 * M)
	end)

	test("a rejected Hunter route advances to the next position without looping", function()
		local state = Hunter.new(1, origin)
		local positions = {}
		for _ = 1, 7 do
			local goal = Hunter.goal(state, open, origin, target, true, 0)
			assert(state.phase == "Attack" and not positions[goal])
			positions[goal] = true
			Hunter.rejectPath(state)
			assert(not Hunter.inPosition(state, goal, target))
		end
		Hunter.goal(state, open, origin, target, true, 0)
		assert(state.phase == "Withdraw")
	end)

	test("Hunters settle for a continuous clear interval on the same target", function()
		local state = Hunter.new(2, origin)
		assert(not Hunter.steady(state, 3, true, 0, 0.5) and Hunter.holding(state))
		assert(not Hunter.steady(state, 4, true, 0, 0.5))
		assert(not Hunter.steady(state, 4, false, 0, 0.5) and not Hunter.holding(state))
		assert(not Hunter.steady(state, 4, true, 0.1, 0.5) and not Hunter.holding(state))
		for _ = 1, 44 do
			assert(not Hunter.steady(state, 4, true, 0, 1 / 60))
		end
		assert(Hunter.steady(state, 4, true, 0, 1 / 60))
	end)

	test("a Hunter prefers concealment, backs off a close enemy and patrols when idle", function()
		local state = Hunter.new(2, origin)
		assert(Hunter.goal(state, open, origin, target, false, 0) == nil)
		local arena = table.clone(open)
		arena.visible = function(at: any)
			return at.X < 4 * M
		end
		Hunter.goal(state, arena, origin, target, true, 0)
		assert(state.phase == "Attack" and not arena.visible(state.escape))
		local close = point(0, 10)
		local exit = Hunter.goal(state, open, origin, close, true, 0)
		assert(state.phase == "Withdraw" and (exit - close).Magnitude > 10 * M)
		assert(not Hunter.inPosition(state, origin, close))
		assert(not Hunter.safeWaypoint(point(0, 16), target))
	end)

	test("a Hunter steers around a blocked leg and keeps its turn briefly", function()
		local state = Hunter.new(2, origin)
		local forward = roblox.Vector2.new(0, 1)
		local function probe(direction: any, length: number): number
			return if direction.Y > 0.9 then 0 else length
		end
		local function clear(_: any, length: number): number
			return length
		end
		local turn = Navigation.steer(state, true, forward, 0.1, probe)
		assert(turn.X > 0.6 and turn.Y > 0.6)
		assert(Navigation.steer(state, true, forward, 0.1, clear) == turn)
		assert(Navigation.steer(state, true, forward, 0.6, clear) == forward)
	end)
end
