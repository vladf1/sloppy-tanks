--!strict
-- sim/bot_strategy.rs and tests/integration/bot_movement.rs
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Navigation = shared("Navigation")
	local roblox = require("@lune/roblox")
	local M = shared("Config").M
	local step = 1 / 60
	local forward = roblox.Vector2.new(0, 1)
	local function at(x: number, z: number)
		return roblox.Vector3.new(x * M, 0, z * M)
	end
	local origin = at(0, 0)
	local function newState()
		return {
			lastPosition = origin,
			stuckClock = 0,
			recovery = 0,
			recoveryGoal = origin,
			recoveries = 0,
			nextDetour = 1,
			waypoints = { at(0, 12) },
			decision = 0.25,
		}
	end
	test("the first edge of a turning hull enters sight before the centre", function()
		local rules = shared("BotRules")
		local sight = 20 * M
		local frame = roblox.CFrame.new(at(0, 21.5))
		local size = roblox.Vector3.new(2, 1, 4) * M
		assert(rules.hullInSight(origin, sight, frame, size))
		assert(
			not rules.hullInSight(
				origin,
				sight,
				frame * roblox.CFrame.Angles(0, math.pi / 2, 0),
				size
			)
		)
		assert(
			not rules.hullInSight(origin, sight, roblox.CFrame.new(at(0, 22.1)), size),
			"no extra projectile allowance"
		)
		assert(
			not rules.hullInSight(origin, sight, roblox.CFrame.new(at(16, 16)), size),
			"exclude a corner beyond the radius"
		)
	end)

	test("a blocked patrol goal resolves to a reachable cell until the wall falls", function()
		local goal = at(0.5, 0.75)
		local wall = true
		local grid = Navigation.new(60 * M, function(p)
			return wall and p == at(0.75, 0.75)
		end)
		local last = grid.revision()
		assert(grid.destination(goal) == at(-0.75, -0.75))
		assert(grid.destination(at(-2, 0)) == at(-2, 0), "open goals keep their precise positions")
		wall = false
		grid.invalidate(goal, M)
		assert(grid.revision() ~= last)
		assert(grid.destination(goal) == goal)
	end)
	test(
		"a stalled bot follows a six-metre detour and alternates sides on repeated jams",
		function()
			local state = newState()
			local grid = Navigation.new(60 * M, function()
				return false
			end)
			for _ = 1, 71 do
				assert(not Navigation.recover(state, origin, forward, step, grid, 2))
			end
			assert(Navigation.recover(state, origin, forward, step, grid, 2))
			assert(state.recovery == 1.8 and (state.recoveryGoal - at(6, 0)).Magnitude < 0.001)
			assert((state.waypoints[#state.waypoints] - state.recoveryGoal).Magnitude < 1.2 * M)
			for _ = 1, 50 do
				assert(not Navigation.recover(state, origin, -forward, step, grid, 2))
				assert(state.recovery > 0 and state.recoveries == 1)
			end
			local arrived = state.recoveryGoal
			Navigation.recover(state, arrived, forward, step, grid, 2)
			assert(state.recovery == 0)
			for _ = 1, 72 do
				Navigation.recover(state, arrived, forward, step, grid, 2)
			end
			assert(state.recoveries == 2 and (state.recoveryGoal - origin).Magnitude < 0.001)
		end
	)
	test(
		"an unreachable side consumes the search budget without erasing the current path",
		function()
			local state = newState()
			local grid = Navigation.new(60 * M, function(p)
				return p.X > 2 * M and p.X < 4 * M
			end)
			state.stuckClock = 1.2
			local recovered, used = Navigation.recover(state, origin, forward, step, grid, 1)
			assert(not recovered and used == 1 and state.waypoints[1] == at(0, 12))
			assert(Navigation.recover(state, origin, forward, step, grid, 1))
			assert((state.recoveryGoal - at(-6, 0)).Magnitude < 0.001)
			local path = {}
			assert(not grid.find(origin, at(6, 0), path))
			assert(grid.find(origin, at(-6, 0), path))
		end
	)
	test("a slow crawl resets progress and a fully boxed-in bot requests a new decision", function()
		local state = newState()
		local grid = Navigation.new(60 * M, function(p)
			return p.Magnitude > 3 * M
		end)
		for tick = 1, 120 do
			assert(not Navigation.recover(state, at(0, tick / 60), forward, step, grid, 2))
		end
		assert(state.decision > 0 and state.recoveries == 0)
		state.stuckClock = 1.2
		assert(not Navigation.recover(state, at(0, 2), forward, step, grid, 2))
		assert(state.decision == 0 and state.stuckClock == 0)
	end)
end
