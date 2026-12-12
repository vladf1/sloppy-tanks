--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local roblox = require("@lune/roblox")
	local v = roblox.Vector2.new
	local v3 = roblox.Vector3.new
	local k = roblox.Enum.KeyCode
	local input = shared("PlayerInput")

	test(
		"a click between heartbeats survives for one command and a hold releases immediately",
		function()
			for _, button in { "space", "mouse", "gamepad" } do
				local s = input.new()
				input.fire(s, button, true)
				input.fire(s, button, false)
				assert(input.takeFire(s) and not input.takeFire(s))
				input.fire(s, button, true)
				assert(input.takeFire(s) and input.takeFire(s))
				input.fire(s, button, false)
				assert(not input.takeFire(s))
			end
		end
	)

	test("releasing one trigger keeps an independent held button active", function()
		local s = input.new()
		input.fire(s, "mouse", true)
		input.fire(s, "space", true)
		assert(input.takeFire(s))
		input.fire(s, "mouse", false)
		assert(input.takeFire(s))
		input.fire(s, "space", false)
		assert(not input.takeFire(s))
	end)

	test("WASD and arrows are aliases and each axis overrides the stick independently", function()
		local s = input.new()
		s.keys[k.W] = true
		s.keys[k.Up] = true
		assert(input.move(s, v(0.5, 0.25)) == v(0.5, -1))
		s.keys[k.Right] = true
		assert(input.move(s, v(-0.5, 0.25)) == v(1, -1))
		s.keys[k.S] = true
		assert(input.move(s, v(0.5, 0.25)) == v(1, 0.25))
	end)

	test("wheel steps once per interval, even for long trackpad gestures", function()
		local s = input.new()
		assert(input.wheel(s, 0, 1000) == 0)
		assert(input.wheel(s, -3, 1000) == 1)
		assert(input.wheel(s, 1, 1119) == 0)
		assert(input.wheel(s, 1, 1120) == -1)
	end)

	test("overhead pointer and touch targets share the same aim plane at every zoom", function()
		local config = shared("Config")
		local camera = config.Camera
		local aim = shared("TouchAim")
		local at = v3(-120, camera.followHeight * config.M, 36)
		for _, zoom in { camera.minZoom, camera.zoom, camera.maxZoom } do
			local view =
				roblox.CFrame.lookAt(at + v3(0, camera.height, camera.back) * zoom * config.M, at)
			for _, size in { v(1280, 800), v(390, 844) } do
				for _, screen in { v(0, 0), size / 2, size } do
					local point = input.ground(view, size, screen)
					assert(math.abs(point.Y - camera.aimPlaneHeight) < 0.0001)
					local projected = aim.project(view, size, point)
					assert((v(projected.X, projected.Y) - screen).Magnitude < 0.01)
				end
			end
		end
	end)
end
