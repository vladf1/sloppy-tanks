--!strict
local roblox = require("@lune/roblox")
local Vector2 = roblox.Vector2
local Vector3 = roblox.Vector3

return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local Ring = shared("DamageRing")
	local config = shared("Config")
	local overhead =
		roblox.CFrame.lookAt(Vector3.new(0, config.Camera.height, config.Camera.back), Vector3.zero)

	test("a hit bears clockwise from up in overhead and turret views", function()
		local north, east = Vector3.new(0, 0, -3), Vector3.new(3, 0, 0)
		assert(Ring.angle(Vector3.zero, overhead) == nil, "no direction at a blast's centre")
		assert(math.abs(Ring.angle(north, overhead)) < 0.001, "north is up")
		assert(math.abs(Ring.angle(east, overhead) - math.pi / 2) < 0.001, "east is right")
		assert(Ring.angle(east + north, overhead) > math.pi / 4, "overhead foreshortens depth")
		assert(Ring.angle(east, overhead, math.pi / 2) == 0, "straight ahead in the turret")
		assert(Ring.angle(east, overhead, 0) == -math.pi / 2, "left when looking south")
		assert(Ring.edge(0) == Vector2.new(0.5, 0), "top edge")
		assert(Ring.edge(math.pi / 2) == Vector2.new(1, 0.5), "right edge")
		assert((Ring.edge(-math.pi / 4) - Vector2.zero).Magnitude < 0.001, "top left")
	end)

	test("the hit arc pulses first, holds and then fades on both screen sizes", function()
		local small, large = Vector2.new(844, 390), Vector2.new(1920, 1080)
		local alpha, size, boost = Ring.frame(0, small)
		assert(alpha == 1 and math.abs(size - 216.6) < 0.001 and boost == 1, "phone at contact")
		alpha, size, boost = Ring.frame(0.5, large)
		assert(alpha == 1 and size == 290 and boost == 0, "desktop after the pulse")
		local duration = shared("GameData").feedback.damageRingSeconds
		alpha, size = Ring.frame(duration - 0.25, small)
		assert(alpha == 0.5 and size == 190, "half faded")
		assert(Ring.frame(duration, large) == 0, "expired")
	end)

	test("the hit arc leaves the centre clear and glows symmetrically", function()
		local function alpha(image, x, y)
			return buffer.readu8(image.pixels, (y * image.width + x) * 4 + 3)
		end
		local arc, pulse = Ring.arc(false), Ring.arc(true)
		assert(alpha(arc, 120, 9) > 240, "bright crest")
		assert(alpha(arc, 120, 75) == 0 and alpha(arc, 0, 0) == 0, "clear inside and outside")
		assert(alpha(arc, 60, 22) == alpha(arc, 179, 22), "equal wings")
		assert(alpha(pulse, 60, 22) > 0, "pulse brightens the sides")
		local tip, glow = Ring.pointer(), Ring.glow()
		assert(alpha(tip, 24, 24) == 255 and alpha(tip, 0, 0) == 0, "pointer")
		assert(alpha(glow, 32, 32) > 170 and alpha(glow, 31, 0) == 0, "edge fade")
	end)
end
