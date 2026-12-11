--!strict
-- Incoming hit direction (presentation/camera_rig.rs `damage_angle`) and the
-- damage wedge and first-person edge light (desktop/src/ui/hud.rs `damage_ring`).
local Config = require(script.Parent.Config)
local feedback = require(script.Parent.GameData).feedback
local Driving = require(script.Parent.Driving)

local DamageRing = {}

local MIN_DISTANCE = 0.001 * Config.M
local PULSE_SECONDS = 0.5
local FADE_SECONDS = 0.5
local SPREAD = math.rad(48)
local MAX_BOOST = 0.6

-- Clockwise from screen up. Direct hits use the incoming shot's last leg, blasts
-- the vector from the hit tank to the blast, both in studs at the time of impact.
function DamageRing.angle(toSource: Vector3, overhead: CFrame, yaw: number?): number?
	if toSource.Magnitude < MIN_DISTANCE then
		return nil
	end
	if yaw then
		return Driving.angleDelta(math.atan2(toSource.X, toSource.Z), yaw)
	end
	local view = overhead:VectorToObjectSpace(toSource)
	return math.atan2(view.X, view.Y)
end

-- A ray from the centre to the perimeter in normalized screen coordinates.
function DamageRing.edge(angle: number): Vector2
	local dx, dy = math.sin(angle), -math.cos(angle)
	local reach = 0.5 / math.max(math.abs(dx), math.abs(dy))
	return Vector2.new(0.5 + dx * reach, 0.5 + dy * reach)
end

function DamageRing.frame(age: number, screen: Vector2): (number, number, number)
	local alpha = math.clamp((feedback.damageRingSeconds - age) / FADE_SECONDS, 0, 1)
	local pulse = math.max(0, 1 - age / PULSE_SECONDS) ^ 2
	local size = math.clamp(math.min(screen.X, screen.Y) * 0.3, 190, 290)
	return alpha, size * (1 + 0.14 * pulse), math.min(1, 0.8 * pulse / MAX_BOOST)
end

type Image = { width: number, height: number, pixels: buffer }
local function raster(
	width: number,
	height: number,
	sample: (number, number) -> (number, number, number, number)
): Image
	local pixels = buffer.create(width * height * 4)
	for row = 0, height - 1 do
		for col = 0, width - 1 do
			local r, g, b, a = sample((col + 0.5) / width, (row + 0.5) / height)
			local at = (row * width + col) * 4
			buffer.writeu8(pixels, at, math.round(r))
			buffer.writeu8(pixels, at + 1, math.round(g))
			buffer.writeu8(pixels, at + 2, math.round(b))
			buffer.writeu8(pixels, at + 3, math.round(255 * a))
		end
	end
	return { width = width, height = height, pixels = pixels }
end

-- Radius, red, green, blue, opacity. Only the rectangle containing the arc needs
-- texels: -0.75..0.75 across the radius and 1..0.4 above the centre.
local STOPS = {
	{ 0.70, 255, 42, 58, 0 },
	{ 0.82, 255, 42, 58, 0.2 },
	{ 0.91, 255, 68, 88, 0.85 },
	{ 0.94, 255, 210, 214, 1 },
	{ 0.965, 255, 58, 76, 0.8 },
	{ 1, 255, 58, 76, 0 },
}

-- Bake the extra opacity of the initial pulse as a separate layer so the peak
-- saturates while the arc's wings brighten. Neither texture changes per hit.
function DamageRing.arc(boost: boolean): Image
	return raster(240, 96, function(u, v)
		local x, y = (u - 0.5) * 1.5, 1 - v * 0.6
		local radius = math.sqrt(x * x + y * y)
		if radius >= STOPS[1][1] and radius <= 1 then
			local weight = math.max(0, 1 - math.abs(math.atan2(x, y)) / SPREAD)
			for i = 2, #STOPS do
				local a, b = STOPS[i - 1], STOPS[i]
				if radius <= b[1] then
					local t = (radius - a[1]) / (b[1] - a[1])
					local opacity = math.lerp(a[5], b[5], t)
					local alpha = opacity * weight
					if boost then
						local peak = opacity * math.min(1, weight * (1 + MAX_BOOST))
						alpha = if alpha < 1 then (peak - alpha) / (1 - alpha) else 0
					end
					return 255, math.lerp(a[3], b[3], t), math.lerp(a[4], b[4], t), alpha
				end
			end
		end
		return 255, 42, 58, 0
	end)
end

-- The pointer sits seven pixels outside the arc, its tip twelve above its base.
function DamageRing.pointer(): Image
	return raster(48, 48, function(u, v)
		local x, y = (u - 0.5) * 24, (v - 0.5) * 24
		local t = (y + 6) / 12
		if t >= 0 and t <= 1 and math.abs(x) <= 10 * t then
			return math.lerp(255, 224, t), math.lerp(179, 22, t), math.lerp(168, 46, t), 1
		end
		return 255, 42, 58, if x * x + y * y < 81 then 0.25 else 0
	end)
end

function DamageRing.glow(): Image
	return raster(64, 64, function(u, v)
		local r = 2 * math.sqrt((u - 0.5) ^ 2 + (v - 0.5) ^ 2)
		-- Both sides of the middle stop (0.42, 0.30) have slope -1.
		local alpha = math.max(0, 0.72 - r)
		return 255, 42, 58, alpha
	end)
end

return DamageRing
