--!strict
-- Invert pack-vote-shots.ts. One 256 KiB palette serves all the photos.
-- Build the green/blue entries once so expanding red needs no divisions.
local PhotoPixels = {}
local palette = buffer.create(65536 * 4)
do
	local cyan = buffer.create(2048 * 4)
	for i = 0, 2047 do
		local g = (i // 32) * 255 // 63
		local b = (i % 32) * 255 // 31
		buffer.writeu32(cyan, i * 4, g * 256 + b * 65536)
	end
	for r = 0, 31 do
		local red = 0xff000000 + r * 255 // 31
		for i = 0, 2047 do
			buffer.writeu32(palette, (r * 2048 + i) * 4, red + buffer.readu32(cyan, i * 4))
		end
	end
end

-- Four equal slices for the 896 × 504 hangar picture, two bytes per RGB565 delta.
local PACKED_BYTES_PER_SLICE = 896 * 126 * 2

function PhotoPixels.expand(
	packed: buffer,
	shot: { width: number, height: number },
	pause: () -> ()
): buffer
	local packedBytes = shot.width * shot.height * 2
	local pixels = buffer.create(packedBytes * 2)
	local value = 0
	for start = 0, packedBytes - 1, PACKED_BYTES_PER_SLICE do
		if start > 0 then
			pause()
		end
		for offset = start, math.min(packedBytes, start + PACKED_BYTES_PER_SLICE) - 2, 2 do
			value = (value + buffer.readu16(packed, offset)) % 65536
			buffer.writeu32(pixels, offset * 2, buffer.readu32(palette, value * 4))
		end
	end
	return pixels
end

return PhotoPixels
