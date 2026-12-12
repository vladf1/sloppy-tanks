--!strict
-- crates/web/src/sounds.rs: the event mix, before the shell's volume control.
-- The listener rides the tank, so a zoom or a flight into the seat changes no gain.

local M = require(script.Parent.Config).M

local SoundPlanner = {}

local AUDIBLE_DISTANCE = 38 * M
local FADE_DISTANCE = 40 * M
local MIN_DISTANCE_GAIN = 0.05
local STEREO_DISTANCE = 25 * M

-- All variants in a family share its interval, in milliseconds on the frame clock.
local INTERVAL_MS: { [string]: number } = {
	hit = 80,
	shot = 35,
	explosion = 70,
	destruction = 80,
	laser = 50,
}
local GAIN: { [string]: number } = {
	hit = 0.14,
	shot = 0.25,
	explosion = 0.45,
	destruction = 0.24,
	laser = 0.12,
}
local OTHER_GAIN = 0.18

local SHOT_BY_WEAPON: { [string]: string } = {
	Standard = "shot",
	Spread = "shot-spread",
	Rocket = "shot-rocket",
	Tow = "shot-rocket",
	Ricochet = "shot-ricochet",
	Piercing = "shot-piercing",
}

function SoundPlanner.shot(weapon: string?): string
	return SHOT_BY_WEAPON[weapon or "Standard"] or "shot"
end

function SoundPlanner.destruction(cover: string?): string?
	if cover == "Drum" then
		return nil -- The drum's blast plays separately.
	elseif cover == "Tree" or cover == "Timber" or cover == "Cargo" then
		return "wood-break"
	end
	return "rubble-break"
end

local FAMILY: { [string]: string } =
	{ ["wood-break"] = "destruction", ["rubble-break"] = "destruction" }
for _, sample in SHOT_BY_WEAPON do
	FAMILY[sample] = "shot"
end

-- Returns linear gain (nil for silence) and pan along screen right. A distant sound
-- spends no interval. The player's own shot always plays and restarts the bots' wait.
function SoundPlanner.plan(
	last: { [string]: number },
	nowMs: number,
	name: string,
	offset: Vector3,
	right: Vector3,
	ownShot: boolean?
): (number?, number)
	local distance = math.sqrt(offset.X * offset.X + offset.Z * offset.Z)
	if distance > AUDIBLE_DISTANCE then
		return nil, 0
	end
	local kind = FAMILY[name] or name
	local interval = INTERVAL_MS[kind]
	if interval then
		if not ownShot and last[kind] and nowMs - last[kind] < interval then
			return nil, 0
		end
		last[kind] = nowMs
	end
	local fade = math.max(MIN_DISTANCE_GAIN, 1 - distance / FADE_DISTANCE)
	local across = offset.X * right.X + offset.Z * right.Z
	return (GAIN[kind] or OTHER_GAIN) * fade, math.clamp(across / STEREO_DISTANCE, -1, 1)
end

return SoundPlanner
