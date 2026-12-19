--!strict
-- RGB565 to opaque RGBA. Split at the channel boundary so the two lookup
-- tables cost just over 8 KiB and preserve the original rounding exactly.
local PhotoPixels = {}
local red = buffer.create(32 * 4)
local cyan = buffer.create(2048 * 4)
for i = 0, 31 do
	buffer.writeu32(red, i * 4, 0xff000000 + i * 255 // 31)
end
for i = 0, 2047 do
	local g = (i // 32) * 255 // 63
	local b = (i % 32) * 255 // 31
	buffer.writeu32(cyan, i * 4, g * 256 + b * 65536)
end

local PIXELS_PER_SLICE = 98304

function PhotoPixels.expand(
	packed: buffer,
	shot: { width: number, height: number },
	pause: () -> ()
): buffer
	local count = shot.width * shot.height
	local pixels = buffer.create(count * 4)
	for start = 0, count - 1, PIXELS_PER_SLICE do
		if start > 0 then
			pause()
		end
		for i = start, math.min(count, start + PIXELS_PER_SLICE) - 1 do
			local value = buffer.readu16(packed, i * 2)
			buffer.writeu32(
				pixels,
				i * 4,
				buffer.readu32(red, bit32.rshift(value, 11) * 4)
					+ buffer.readu32(cyan, bit32.band(value, 2047) * 4)
			)
		end
	end
	return pixels
end

return PhotoPixels
