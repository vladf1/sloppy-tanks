--!strict
-- Same clock and drags as desktop/input.rs, and the same layouts as touch.rs.
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local roblox = require("@lune/roblox")
	local v = roblox.Vector2.new
	local v3 = roblox.Vector3.new
	local input = shared("TouchInput")
	local aim = shared("TouchAim")
	local stick = shared("GameData").stick
	local M = shared("Config").M

	test("stick projection stays in the overhead view during a seat transition", function()
		local view = roblox.CFrame.lookAt(v3(-60, 90, 15), v3(-60, 0, -60))
		for _, size in { v(750, 381), v(401, 778) } do
			local center = aim.project(view, size, v3(-60, 0, -60))
			assert(math.abs(center.X - size.X / 2) < 0.001)
			assert(math.abs(center.Y - size.Y / 2) < 0.001)
			local slope = math.tan(math.rad(shared("Config").Camera.fieldOfView) / 2)
			local corner = view:PointToWorldSpace(v3(10 * slope * size.X / size.Y, 10 * slope, -10))
			local pixel = aim.project(view, size, corner)
			assert(math.abs(pixel.X - size.X) < 0.001 and math.abs(pixel.Y) < 0.001)
			assert(aim.project(view, size, view:PointToWorldSpace(v3(0, 0, 5))).Z < 0)
		end
	end)

	test("phone zoom and pause keep 44-point keys clear of the score after rotation", function()
		for _, size in
			{ v(320, 410), v(320, 416), v(320, 568), v(390, 844), v(466, 678), v(414, 896) }
		do
			for _, screen in { size, v(size.Y, size.X) } do
				local bar = input.phoneBar(screen)
				local left = bar.score - bar.scoreWidth / 2
				local right = bar.score + bar.scoreWidth / 2
				local toolLeft = bar.toolRight - 95
				assert(bar.scoreWidth >= 100 and bar.zoomRight - 88 >= 0)
				assert(right < toolLeft and bar.toolRight <= screen.X)
				if screen.Y > screen.X then
					assert(bar.top >= 56 and bar.zoomRight < left)
				else
					assert(left >= 110 and right < bar.zoomRight - 88 and bar.zoomRight < toolLeft)
					local layout = input.layout(screen)
					assert(bar.top + 51 < layout.ammo.Y - 26, "ammo and pause must never overlap")
				end
			end
		end
	end)

	test("compact phones leave room for the Cockpit hull and the top row of controls", function()
		for _, screen in
			{ v(320, 480), v(374, 600), v(390, 844), v(360, 320), v(416, 320), v(568, 320) }
		do
			local layout = input.layout(screen)
			local ammo = layout.ammo
			local mine = layout.mine
			assert(ammo.X + 26 <= screen.X and mine.X - 26 >= 0, "thumb key off screen")
			assert((ammo - layout.fire).Magnitude > layout.radius + 26, "ammo overlaps FIRE")
			assert(
				mine.X - 26 > layout.drive.X + layout.radius
					or mine.Y + 26 < layout.drive.Y - layout.radius,
				"mine overlaps DRIVE"
			)
			if screen.X < screen.Y then
				local plateRight = screen.X / 2 + 74
				assert(ammo.X - 26 > plateRight, "ammo covers the hull")
				assert(
					mine.X + 26 < screen.X - plateRight or mine.Y - 26 > screen.Y - 158,
					"mine covers the hull"
				)
			else
				assert(ammo.Y - 26 >= 114, "ammo covers the first feed line")
				assert(mine.Y - 26 > input.phoneBar(screen).top + 47, "mine overlaps zoom")
			end
		end
	end)

	test("corner sticks leave the upper left arena free and room for both thumb keys", function()
		for _, size in
			{ v(320, 568), v(390, 844), v(844, 390), v(667, 375), v(1180, 820), v(669, 951) }
		do
			local layout = input.layout(size)
			assert(input.hit(layout, layout.drive) == "drive")
			assert(input.hit(layout, layout.fire) == "fire")
			assert(
				input.hit(layout, v(80, 160)) == "arena",
				"an arena finger must not take the drive stick"
			)
			assert(layout.mine.X >= 26 and layout.mine.Y <= size.Y - 26)
			if layout.phone then
				assert((layout.mine - layout.ammo).Magnitude > 52)
				for _, key in { layout.mine, layout.ammo } do
					assert((layout.fire - key).Magnitude > layout.ring + 26)
					assert((layout.drive - key).Magnitude > layout.ring + 26)
				end
			end
		end
		assert(input.layout(v(466, 678)).phone)
		assert(not input.layout(v(669, 951)).phone)
	end)

	test(
		"a drive origin moves a little under the thumb, with a dead zone and a full-speed rim",
		function()
			local center = v(100, 100)
			local drive = input.begin(center, center + v(40, 0), 0)
			assert(drive.origin.X == center.X + stick.anchorShift)
			input.move(drive, drive.origin + v(0, -stick.radius * 0.1))
			assert(input.drive(drive).Magnitude == 0)
			input.move(drive, drive.origin + v(0, -stick.radius * 0.56))
			assert(math.abs(input.drive(drive).Y + 0.5) < 1e-5)
			input.move(drive, drive.origin + v(0, -stick.radius * 2))
			assert(input.drive(drive).Y == -1)
			assert(input.knob(drive, false).Y == -stick.radius)
		end
	)

	test("a tap survives the next input tick and a hold releases without an extra shot", function()
		local center = v(0, 0)
		local fire = input.begin(center, v(3, 2), 0)
		assert(not input.fire(fire, nil, 0.05, false))
		local tap = input.lift(fire, 0.1)
		assert(input.fire(nil, tap, 0.15, false))
		assert(not input.fire(nil, tap, 0.301, false))
		fire = input.begin(center, center, 0)
		assert(not input.fire(fire, nil, 0.219, false))
		assert(input.fire(fire, nil, 0.22, false))
		assert(input.lift(fire, 2.22) == nil)
	end)

	test(
		"a drag aims until release, dragging back cancels, and the turret view fires immediately",
		function()
			local center = v(0, 0)
			local fire = input.begin(center, center, 0)
			input.move(fire, v(stick.radius, 0))
			local firing, direction = input.fire(fire, nil, 1, false)
			assert(not firing and direction.X == stick.radius)
			local released, heldDirection = input.fire(nil, input.lift(fire, 1), 1.1, false)
			assert(released and heldDirection == direction)
			input.move(fire, v(0, stick.radius * 0.3))
			assert(fire.stage == "aiming")
			input.move(fire, v(0, stick.radius * 0.1))
			assert(fire.stage == "cancelled" and input.lift(fire, 2) == nil)
			input.move(fire, v(0, stick.radius))
			assert(fire.stage == "aiming")
			assert(input.fire(input.begin(center, center, 3), nil, 3, true))
		end
	)

	test("touch follows a target through small range changes and respects a manual drag", function()
		local one = { tank = 1, angle = 0, distance = 10 * M }
		local two = { tank = 2, angle = 1, distance = 13 * M }
		local candidates = { one, two }
		assert(aim.choose(candidates, nil, nil) == 0)
		assert(aim.choose(candidates, 2, nil) == 1)
		two.distance = 15 * M
		assert(aim.choose(candidates, 2, nil) == 0)
		local angle, target = aim.choose(candidates, 1, 0.95)
		assert(math.abs(angle - 1) < 1e-9 and target == 2, "snap onto a new tank")
		local partial = aim.choose(candidates, nil, 0.3)
		assert(partial > 0 and partial < 0.3)
		assert(aim.choose(candidates, nil, math.pi) == math.pi)
		assert(aim.choose({}, nil, nil) == nil)
	end)

	test("a moving target receives half lead and no automatic shot through a blocker", function()
		local offset, velocity = v3(0, 0, 10 * M), v3(4 * M, 0, 0)
		assert(math.abs(aim.bearing(offset, velocity, 10 * M) - math.atan2(2, 10)) < 1e-6)
		local leg = { start = v3(0, 0, 0), direction = v3(0, 0, 1), length = 9 * M }
		local target = v3(2 * M, 0, 10 * M)
		assert(not aim.passes({ leg }, target, 3 * M))
		leg.length = 11 * M
		assert(aim.passes({ leg }, target, 3 * M))
		assert(not aim.passes({ leg }, v3(5 * M, 0, 10 * M), 3 * M))
	end)
end
