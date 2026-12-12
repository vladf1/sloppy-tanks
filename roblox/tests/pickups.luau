--!strict
-- Rust ammunition.rs simultaneous collection and render/effects/pickups.rs.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Rules = shared("PickupRules")
	local Config = shared("Config")

	test("a repair heals even fractional damage hidden by the rounded HUD", function()
		local tank = { hp = 99.75, vehicle = "Balanced", ammo = {} }
		assert(Rules.canCollect(tank, "Repair", 100, 1))
		tank.hp = 100
		assert(not Rules.canCollect(tank, "Repair", 100, 1))
	end)

	test("contested crates use Blue and Red seats, skipping tanks at capacity", function()
		local tanks = {
			{
				team = 1,
				isBot = true,
				brain = { slot = 1 },
				vehicle = "Scout",
				ammo = { Rocket = 0 },
			},
			{
				team = 2,
				isBot = true,
				brain = { slot = 0 },
				vehicle = "Scout",
				ammo = { Rocket = 0 },
			},
			{ team = 1, isBot = false, vehicle = "Balanced", ammo = { Rocket = 24 } },
		}
		local order = {}
		local last = Rules.seatOrder(tanks, false, order)
		assert(last == 3 and order[1] == 3 and order[2] == 2 and order[3] == 1)
		local function winner(multiplier: number)
			for seat = 1, last do
				local i = order[seat]
				if Rules.canCollect(tanks[i], "Rocket", 100, multiplier) then
					return i
				end
			end
			return nil
		end
		assert(winner(1) == 2, "the full player's crate goes to Red slot zero")
		assert(winner(10) == 3, "the boosted player can carry more")
		tanks[2].vehicle = "Humvee"
		assert(winner(1) == 1, "the Hunter leaves it to Blue slot one")
		assert(Config.PickupRespawnSeconds == 13)
	end)

	test("a late join takes a vacated seat and Solo resets the collection order", function()
		local order = {}
		local blue = { team = 1, isBot = false }
		local red = { team = 2, isBot = false }
		local bot = { team = 2, isBot = true, brain = { slot = 0 } }
		local last = Rules.seatOrder({ bot, blue, red }, false, order)
		assert(last == 4 and order[1] == 2 and order[2] == 1 and order[3] == nil and order[4] == 3)
		assert(Rules.seatOrder({ blue, bot }, true, order) == 2)
		assert(order[1] == 1 and order[2] == 2 and order[4] == nil)
	end)

	test("empty pallets relight after six percent of their cooldown", function()
		assert(Rules.signal(0) == 0 and Rules.signal(0.059) == 0)
		assert(Rules.signal(0.06) == 0.35)
		assert(math.abs(Rules.signal(0.53) - 0.625) < 1e-6)
		assert(Rules.signal(0.99) < 0.9 and Rules.signal(1) == 1)
		assert(Config.LaserDefense.initialDelay == 25 and Config.LaserDefense.respawn == 45)
	end)

	test("the Rust supply turn is stable per drop and consumes no gameplay roll", function()
		assert(math.abs(Rules.turn(1) + 0.022941041) < 1e-7)
		assert(math.abs(Rules.turn(2) - 0.056030343) < 1e-7)
		for id = 1, 200 do
			assert(math.abs(Rules.turn(id)) <= 0.12)
		end
	end)
end
