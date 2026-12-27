--!strict
-- crates/web/src/sounds.rs: the event mix, before the shell's volume control.
-- The listener rides the tank, so a zoom or a flight into the seat changes no gain.

local Arcade = require(script.Parent.Arcade)
local M = require(script.Parent.Config).M

local SoundPlanner = {}
-- audio.rs Layer::Battle, for the four maps in Layout.order.
local scores: { [string]: string } = {
	Village = "battle-village",
	Harbor = "battle-harbor",
	Quarry = "battle-quarry",
	Neighborhood = "battle-neighborhood",
}
function SoundPlanner.score(map: string?, playing: boolean, paused: boolean): (string?, number)
	if not playing then
		return "garage", 0.60
	end
	return scores[map or ""], if paused then 0.075 else 0.34
end

local AUDIBLE_DISTANCE = 38 * M
local FADE_DISTANCE = 40 * M
local MIN_DISTANCE_GAIN = 0.05
local STEREO_DISTANCE = 25 * M

-- On Roblox a single network update can deliver a whole volley. Preserve a
-- pair of close impacts and a separate report from each distant flank so
-- incoming fire still reads over the rest of the room.
local CLOSE_IMPACT = 12 * M
local IMPACT_INTERVAL_MS = 25

-- Each event plays immediately, before we know what else the server will send.
-- A close effect checks its own clock and restarts both, so only a far-then-close
-- pair can play within one interval.
local CLOSE_CLOCK: { [string]: string } = {
	shot = "closeShot",
	destruction = "closeDestruction",
	landing = "closeLanding",
	laser = "closeLaser",
	explosion = "closeExplosion",
	bounce = "closeBounce",
	spreadHit = "closeSpreadHit",
}

-- All variants in a family share its interval, in milliseconds on the frame clock.
local INTERVAL_MS: { [string]: number } = {
	hit = 80,
	shot = 35,
	explosion = 70,
	destruction = 80,
	landing = 260,
	laser = 50,
	-- A special KO in Feed can also raise RankIndex on the next HUD update.
	promotion = 100,
}
local GAIN: { [string]: number } = {
	hit = 0.14,
	shot = 0.25,
	explosion = 0.45,
	destruction = 0.24,
	landing = 0.24,
	laser = 0.12,
}
local OTHER_GAIN = 0.18

-- Roblox cues reuse the uploaded clips. A bounce rings higher than the muzzle,
-- and the three Spread pellets landing together make one heavier impact. Keep
-- their clocks separate from the muzzle, a final stop, and the player's hit tick.
type Cue = { sample: string, pitch: number, gain: number, intervalMs: number? }
local cues: { [string]: Cue } = {
	bounce = {
		sample = "shot-ricochet",
		pitch = 1.43,
		gain = 0.14,
		intervalMs = IMPACT_INTERVAL_MS,
	},
	pierce = { sample = "impact", pitch = 1.45, gain = 0.18 },
	spreadHit = { sample = "impact", pitch = 0.77, gain = 0.21, intervalMs = 30 },
	minePlaced = { sample = "mine-set", pitch = 1, gain = 0.18 },
	ammoEmpty = { sample = "impact", pitch = 1.8, gain = 0.1, intervalMs = 350 },
	knockout = { sample = "pickup", pitch = 1.45, gain = 0.14 },
	tankSelect = { sample = "impact", pitch = 0.52, gain = 0.14, intervalMs = 75 },
	vote = { sample = "impact", pitch = 1.25, gain = 0.1, intervalMs = 75 },
	equip = { sample = "pickup", pitch = 1.25, gain = 0.14, intervalMs = 100 },
	deploy = { sample = "promotion", pitch = 1.25, gain = 0.13, intervalMs = 400 },
	victory = { sample = "victory", pitch = 1, gain = 0.46 },
	defeat = { sample = "defeat", pitch = 1, gain = 0.46 },
}
SoundPlanner.cues = cues

-- Match the feed's milestones. Holding a streak is quieter than reaching a new tier.
function SoundPlanner.knockout(multi: number, streak: number, first: boolean): (string, number?)
	local tier = Arcade.tier(streak)
	if first or multi >= 2 or tier > Arcade.tier(streak - 1) then
		return "promotion", 1 + 0.07 * math.min(4, multi - 1) + 0.06 * (tier - 1)
	end
	return "knockout", nil
end

local SHOT_BY_WEAPON: { [string]: string } = {
	Standard = "shot",
	Spread = "shot-spread",
	Rocket = "shot-rocket",
	Tow = "shot-rocket",
	Ricochet = "shot-ricochet",
	Piercing = "shot-piercing",
}

-- The guided Hunter missile has a higher launch report than an ordinary rocket.
local TOW_RATE = 1.32
function SoundPlanner.shot(weapon: string?): (string, number?)
	return SHOT_BY_WEAPON[weapon or "Standard"] or "shot", if weapon == "Tow" then TOW_RATE else nil
end

function SoundPlanner.destruction(cover: string?): string?
	if cover == "Drum" then
		return nil -- The drum's blast plays separately.
	elseif cover == "Tree" or cover == "Timber" or cover == "Cargo" then
		return "wood-break"
	end
	return "rubble-break"
end

local FAMILY: { [string]: string } = {
	["tree-fell"] = "destruction",
	["tree-land"] = "landing",
	["tower-land"] = "landing",
	["roof-land"] = "landing",
	["wood-break"] = "destruction",
	["rubble-break"] = "destruction",
}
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
	local across = offset.X * right.X + offset.Z * right.Z
	local kind = FAMILY[name] or name
	local cue = cues[name]
	local gain = if cue then cue.gain else GAIN[kind] or OTHER_GAIN
	local interval = if cue then cue.intervalMs else INTERVAL_MS[kind]
	if kind == "impact" then
		interval = IMPACT_INTERVAL_MS
		if distance > CLOSE_IMPACT then
			kind = if across < 0 then "farLeft" else "farRight"
		elseif last.impact and nowMs - last.impact < IMPACT_INTERVAL_MS then
			kind = "secondImpact"
		end
	end
	if interval then
		local close = if ownShot or distance <= CLOSE_IMPACT then CLOSE_CLOCK[kind] else nil
		local previous = last[close or kind]
		if not ownShot and previous and nowMs - previous < interval then
			return nil, 0
		end
		if close then
			last[close] = nowMs
		end
		last[kind] = nowMs
	end
	local fade = math.max(MIN_DISTANCE_GAIN, 1 - distance / FADE_DISTANCE)
	return gain * fade, math.clamp(across / STEREO_DISTANCE, -1, 1)
end

return SoundPlanner
