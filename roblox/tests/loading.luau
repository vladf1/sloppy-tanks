--!strict
local Clock = require("../src/first/LoadingClock")
local PhotoPixels = require("../src/client/PhotoPixels")
return function(test)
	test("hangar photos preserve all RGB565 colors across decode slices", function()
		local shot = { width = 896, height = 504 }
		local count = shot.width * shot.height
		local packed = buffer.create(count * 2)
		-- An odd stride visits every colour, wrapping repeatedly inside a slice.
		local function value(i)
			return (i * 13971 + 123) % 65536
		end
		local previous = 0
		for i = 0, count - 1 do
			local pixel = value(i)
			buffer.writeu16(packed, i * 2, (pixel - previous) % 65536)
			previous = pixel
		end
		local pauses = 0
		local pixels = PhotoPixels.expand(packed, shot, function()
			pauses += 1
		end)
		assert(pauses > 0 and pauses < 6)
		for i = 0, count - 1 do
			local v = value(i)
			local r = (v // 2048) * 255 // 31
			local g = (v // 32 % 64) * 255 // 63
			local b = (v % 32) * 255 // 31
			assert(buffer.readu32(pixels, i * 4) == 0xff000000 + r + g * 256 + b * 65536)
		end
	end)
	test("a silent server exposes recovery even before initial replication", function()
		local clock = Clock.new(5)
		assert(not clock.stalled(30), "a 25-second download should still be connecting")
		assert(not clock.stalled(64.99))
		assert(clock.stalled(65))
		assert(clock.advance(0.1, 66))
		assert(not clock.stalled(85.99))
		assert(clock.stalled(86))
	end)
	test("only forward loading progress extends the wait for a server reply", function()
		local clock = Clock.new(0)
		assert(clock.advance(0.6, 9))
		assert(not clock.advance(0.5, 17))
		assert(not clock.advance(0.6, 28))
		assert(clock.progress == 0.6)
		assert(clock.stalled(29))
		assert(clock.advance(0.95, 30))
		assert(not clock.stalled(49.99))
		assert(clock.stalled(50))
	end)
end
