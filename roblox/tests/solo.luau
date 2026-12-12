--!strict
-- Pin the Rust Solo Assault lineup, lane choice, combat and bot cadence.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local v = require("@lune/roblox").Vector3.new
	local Config = shared("Config")
	local Solo = shared("Solo")
	local Bots = shared("BotRules")
	local M = Config.M

	local function near(value: number, expected: number)
		assert(math.abs(value - expected) < 1e-5, `expected {expected}, got {value}`)
	end

	local function exposed()
		return true
	end

	test("Solo Assault starts in the middle lane against six evenly spaced enemies", function()
		assert(Config.Solo.time == 600 and Config.Solo.reinforcementSeconds == 1)
		assert(Solo.spawn(nil, 1) == v(-53 * M, 0, 0))
		assert(Solo.spawn(nil, 2) == v(-106 * M, 0, 0))
		local roster = { "Scout", "Guard", "Artillery", "Heavy", "Minelayer", "Support" }
		local vehicles = { "Scout", "Balanced", "Heavy", "Heavy", "Scout", "Balanced" }
		assert(Config.Solo.activeEnemies == #roster)
		for i, role in roster do
			local seat = Bots.soloSeat(i - 1)
			assert(seat.slot == i - 1 and seat.personality == role and not seat.ultra)
			assert(seat.vehicle == vehicles[i])
			local lane = Solo.spawn(i - 1, 2)
			near(lane.X / M, 53)
			near(lane.Z / M, -46 + (i - 1) * 18.4)
		end
	end)

	test("Solo reinforcements respect four metres of clearance and wait for a free lane", function()
		local bots = {}
		for slot = 0, 4 do
			table.insert(bots, Solo.spawn(slot, 1))
		end
		local last = Solo.spawn(5, 1)
		assert(Solo.reinforcement(last + v(-4 * M, 10, 0), bots, exposed) == nil)
		assert(Solo.reinforcement(last + v(-4.1 * M, 0, 0), bots, exposed) == last)
	end)

	test(
		"Solo lane scoring caps distance, breaks ties in order and penalizes sight and proximity",
		function()
			local first = Solo.spawn(0, 1)
			local second = Solo.spawn(1, 1)
			local last = Solo.spawn(5, 1)
			local far = Solo.spawn(nil, 1)
			assert(Solo.reinforcement(far, {}, exposed) == first)
			assert(Solo.reinforcement(far, { first + v(-4.5 * M, 0, 0) }, exposed) == second)
			local player = v(53 * M, 0, 0)
			assert(Solo.reinforcement(player, {}, exposed) == first)
			assert(Solo.reinforcement(player, {}, function(at: Vector3)
				return at ~= last
			end) == last)
		end
	)

	test("Solo bot health and damage scale independently of the player's tank", function()
		near(Solo.health(80, true, 2, 1), 32)
		near(Solo.health(140, true, 1, 1.2), 67.2)
		near(Solo.health(100, false, 1.25, 1.1), 137.5)
		near(Solo.botDamage(100, false, Config.Difficulty.Hard.damage), 46)
		near(Solo.botDamage(100, true, Config.Difficulty.Hard.damage), 40)
	end)

	test("Solo aim uses a second roll and the slower timings still take difficulty", function()
		local scout = Bots.profiles.Scout
		local hard = Config.Difficulty.Hard
		near(Bots.aimError(scout, hard, 1, 0), (0.27 - 0.2) * 0.65)
		near(Bots.aimError(scout, hard, 1, 1), (0.27 + 0.2) * 0.65)
		near(Bots.reaction(false, hard, 0, true), 0.7)
		near(Bots.reaction(false, hard, 1, true), 1.6 * 0.7)
		near(Bots.fireDelay(scout, false, "Standard", true, 2, hard, 0, true), 2 * 0.85)
		near(Bots.fireDelay(scout, false, "Standard", false, 1, hard, 1, true), 3 * 0.85)
		near(Bots.movementScale(scout, false, true), 0.65)
		near(Bots.turretTurnSpeed(scout, false, true), 1.5)
		near(Bots.SOLO_LEAD, 0.1)
	end)
end
