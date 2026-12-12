--!strict
-- Presentation only. The server and sim/weapons.rs launch at the round's
-- world speed, independent of the motion of the hull.
local Config = require(script.Parent.Config)
local recoil = require(script.Parent.GameData).recoil
local ShotMotion = {}

-- A client can see a different barrel position at dispatch. Blending even
-- a 1.6 m difference away over 6 m added 40% of the shell speed sideways.
-- Smoothstep's steepest slope is 1.5. Stretch the blend for larger gaps
-- so it can never add or remove more than 12% of the round's velocity.
local MAX_SPEED_FRACTION = 0.12
local MIN_BLEND = 6 * Config.M

function ShotMotion.blendDistance(gap: Vector3): number
	return math.max(MIN_BLEND, gap.Magnitude * (1.5 / MAX_SPEED_FRACTION))
end

local function smooth(t: number): number
	return t * t * (3 - 2 * t)
end

function ShotMotion.offset(gap: Vector3, distance: number, blend: number): Vector3
	if distance >= blend then
		return Vector3.zero
	end
	return gap * (1 - smooth(distance / blend))
end

-- presentation/suspension.rs gun_recoil, with the shorter simulation
-- impulse underneath. The joint's local forward direction is -Z.
function ShotMotion.kick(age: number, scale: number): CFrame
	local simulated = smooth(math.max(0, 1 - age * recoil.recovery))
	local out = math.max(0, age - recoil.slam - recoil.hold)
	local drawn = if age < recoil.slam
		then age / recoil.slam
		else math.max(0, 1 - out / recoil.returnTime) ^ 3
	local amount = math.max(drawn, simulated)
	return CFrame.new(0, 0, amount * recoil.travel * scale * Config.M)
		* CFrame.Angles(amount * recoil.climb, 0, 0)
end

ShotMotion.duration = math.max(1 / recoil.recovery, recoil.slam + recoil.hold + recoil.returnTime)
return ShotMotion
