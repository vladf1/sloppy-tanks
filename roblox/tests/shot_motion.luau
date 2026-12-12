--!strict
return function(test: (string, () -> ()) -> (), shared: (string) -> any)
	local motion = shared("ShotMotion")
	local config = shared("Config")
	local M = config.M
	local V = require("@lune/roblox").Vector3
	test("a moving barrel starts the tracer at its tip without dragging the round along", function()
		local speed = config.Weapons.Standard.speed
		for _, hz in { 15, 30, 60, 120 } do
			for _, gap in { V.zero, V.xAxis * -1.63 * M, V.zAxis * 1.63 * M, V.zAxis * -1.63 * M } do
				local blend = motion.blendDistance(gap)
				local step = speed / hz
				local last = motion.offset(gap, 0, blend)
				assert(last == gap)
				for i = 1, math.ceil(blend / step) do
					local current = motion.offset(gap, i * step, blend)
					assert((current - last).Magnitude <= step * 0.12001)
					assert(current.Magnitude <= last.Magnitude)
					last = current
				end
				assert(last == V.zero)
			end
		end
	end)
	test("the barrel kicks up once and comes fully back to rest", function()
		local scale = config.VehicleScale.Balanced
		local kick = motion.kick(0.06, scale)
		assert(math.abs(kick.Position.Z / M - 0.5 * scale) < 1e-5)
		assert(kick.LookVector.Y > 0)
		assert(motion.kick(0.2, scale).Position.Z < kick.Position.Z)
		assert(motion.kick(motion.duration, scale).Position.Magnitude < 1e-5)
	end)
end
