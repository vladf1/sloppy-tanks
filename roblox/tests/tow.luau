--!strict
-- Team Hunter parity with integration/humvee.rs and integration/net_timing.rs.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local v = require("@lune/roblox").Vector3.new
	local Config = shared("Config")
	local Tow = shared("Tow")
	local SoundPlanner = shared("SoundPlanner")
	local M = Config.M
	local stats = Config.Weapons.Tow

	test("Hunter shots use the rocket sound but have no player ammo slot", function()
		local sample, rate = SoundPlanner.shot("Tow")
		local rocket, pitch = SoundPlanner.shot("Rocket")
		assert(sample == "shot-rocket" and sample == rocket, "share the rocket sample")
		assert(
			rate and rate > 1.2 and pitch == nil,
			"distinct Hunter launch above normal variation"
		)
		assert(
			not table.find(Config.AmmoOrder, "Tow") and not Config.Pickups.Tow,
			"hidden from player inventory"
		)
		assert(stats.carryLimit == math.huge and stats.bounces == 0, "unlimited, no bounce")
		assert(
			stats.interval == 2.35 and stats.damage == 75 and stats.speed == 22.5 * M,
			"shared balance"
		)
	end)

	test("a Hunter mark cannot follow a respawn or teammate", function()
		local enemy = { team = 2, alive = true, life = 5 }
		assert(not Tow.valid(1, nil, nil), "absent")
		assert(not Tow.valid(2, enemy, nil), "same team")
		assert(Tow.valid(1, enemy, nil), "enemy")
		assert(Tow.valid(1, enemy, 5), "matching life")
		enemy.alive = false
		assert(not Tow.valid(1, enemy, 5), "dead")
		enemy.alive = true
		enemy.life += 1
		assert(not Tow.valid(1, enemy, 5), "replacement life")
		assert(Tow.valid(1, enemy, nil), "new mark")
	end)

	test("Hunter turns are capped and preserve speed across the yaw seam", function()
		local speed = stats.speed
		local turned = Tow.turn(v(0, 0, speed), v(12, 5, 24) * M, 0.1)
		assert(math.abs(math.atan2(turned.X, turned.Z) - 0.135) < 1e-6, "turn limit")
		assert(
			turned.Y == 0 and math.abs(turned.Magnitude - speed) < 1e-4,
			"level at constant speed"
		)
		local back = v(-0.01, 0, -1).Unit * speed
		local near = v(0.01, 0, -1)
		assert(
			(Tow.turn(back, near, 0.1) - near.Unit * speed).Magnitude < 1e-4,
			"short way across seam"
		)
		assert(Tow.turn(v(0, 0, 0), near, 0.1) == v(0, 0, 0), "zero speed")
	end)

	test("Hunter curves stay inside web path tolerance with sparse client corrections", function()
		local dt = 1 / 60
		local at = v(-8, 1, 4) * M
		local velocity = v(0, 0, stats.speed)
		local path = { position = at, velocity = velocity, age = 0 }
		local count = 0
		for tick = 0, 59 do
			local age = tick * dt
			velocity = Tow.turn(velocity, v(18, 1, 30) * M - at, dt)
			if Tow.changePath(path, at, velocity, age, dt) then
				count += 1
			end
			at += velocity * dt
			local drawn = path.position + path.velocity * (age + dt - path.age)
			assert(
				(drawn - at).Magnitude <= Config.Combat.pathTolerance + 1e-4,
				"drawn path drifted"
			)
		end
		assert(count > 1 and count < 30, "expected sparse path updates")
	end)
end
