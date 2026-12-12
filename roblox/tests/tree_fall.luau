--!strict
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame

return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local TreeMotion = shared("TreeMotion")
	local Config = shared("Config")
	local M = Config.M

	test("tree cut is rooted at ground height and the first turn keeps the cut still", function()
		local at = Vector3.new(-36 * M, Config.Combat.shellHeight, -45 * M)
		local ground, pivot = TreeMotion.cut(at, 0.551)
		assert(
			math.abs(ground) < 1e-5 and math.abs(pivot.Y - 0.551 * M) < 1e-5,
			"cut height measured from ground"
		)
		local center = pivot + Vector3.new(0, 2.4 * M, 0)
		local way = Vector3.new(0.976793, 0, 0.214186)
		local spin, velocity = TreeMotion.tip(way, pivot, center)
		assert(math.abs(spin.Magnitude - 0.35) < 1e-5, "initial tipping speed")
		assert(
			(velocity - way.Unit * (2.4 * M * 0.35)).Magnitude < 1e-5,
			"motion follows crown weight"
		)
		assert((velocity + spin:Cross(pivot - center)).Magnitude < 1e-5, "cut stays still")
	end)

	test("tree low bough snaps when its rotated wood touches ground", function()
		local wood = Vector3.new(2, 0.1, 0.1) * M
		local level = CFrame.new(0, 1.1 * M, 0)
		assert(not TreeMotion.touching(level, wood, 0), "horizontal wood clear")
		assert(
			TreeMotion.touching(level * CFrame.Angles(0, 0, math.pi / 2), wood, 0),
			"rotated tip grounds"
		)
	end)

	test("tree landing waits for a hard ground stop and follows the moving crown", function()
		local size = Vector3.new(5, 0.6, 0.6) * M
		local stop = Vector3.new(0, 4 * M, 0)
		local released = CFrame.new(0, M, 0) * CFrame.Angles(0, 0, math.rad(20))
		local down = CFrame.new(1 * M, 0.3 * M, 2 * M) * CFrame.Angles(0, math.pi / 2, 0)
		assert(not TreeMotion.landed(released, size, 0, stop), "no dust at hinge release")
		assert(not TreeMotion.landed(down, size, 0, -stop), "no dust in freefall")
		assert(not TreeMotion.landed(down, size, 0, stop * 0.5), "no dust on gentle landing")
		assert(TreeMotion.landed(down, size, 0, stop), "dust on impact")
		local center, direction, length = TreeMotion.crown(down, size.X, 0, 0.5, 2.5, 5.5)
		assert((center - Vector3.new(1, 0, 1) * M).Magnitude < 1e-5, "crown center after sliding")
		assert((direction + Vector3.zAxis).Magnitude < 1e-5, "dust follows the log")
		assert(math.abs(length - 3 * M) < 1e-5, "dust spans canopy")
	end)
end
