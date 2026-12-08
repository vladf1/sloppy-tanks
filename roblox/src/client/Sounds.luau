-- Positional sound effects: the original game's samples (public/audio/<name>.mp3,
-- uploaded by roblox/tools/upload-audio.ts into AudioAssets), played as the web game's
-- sounds.rs picks them, at its gains (doubled: Roblox's volume is not Web Audio's gain).
-- Blasts and deaths play the client's built-in explosion recording, fuller than the
-- original's short synthesised one.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local AudioAssets = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("AudioAssets"))

local Sounds = {}

local BUILT_IN_EXPLOSION = "rbxasset://sounds/impact_explosion_03.mp3"

-- Sample name -> its asset and volume (sounds.rs SHOT_GAIN 0.25, EXPLOSION_GAIN 0.45,
-- DESTRUCTION_GAIN 0.24, OTHER_GAIN 0.18, LASER_GAIN 0.12, HIT_GAIN 0.14).
local function sample(name: string, volume: number): { id: string?, volume: number }
	return { id = AudioAssets[name], volume = volume }
end
local CATALOG: { [string]: { id: string?, volume: number } } = {
	shot = sample("shot", 0.5),
	["shot-spread"] = sample("shot-spread", 0.5),
	["shot-rocket"] = sample("shot-rocket", 0.5),
	["shot-ricochet"] = sample("shot-ricochet", 0.5),
	["shot-piercing"] = sample("shot-piercing", 0.5),
	explosion = { id = BUILT_IN_EXPLOSION, volume = 0.9 },
	["wood-break"] = sample("wood-break", 0.5),
	["rubble-break"] = sample("rubble-break", 0.5),
	impact = sample("impact", 0.36),
	pickup = sample("pickup", 0.36),
	hit = sample("hit", 0.3),
	laser = sample("laser", 0.25),
	promotion = sample("promotion", 0.36),
}

-- A weapon's firing sound (sounds.rs `shot_sound`).
local SHOT_BY_WEAPON: { [string]: string } = {
	Standard = "shot",
	Spread = "shot-spread",
	Rocket = "shot-rocket",
	Tow = "shot-rocket",
	Ricochet = "shot-ricochet",
	Piercing = "shot-piercing",
}

function Sounds.shot(weapon: string?): string
	return SHOT_BY_WEAPON[weapon or "Standard"] or "shot"
end

-- What a cover breaking sounds like (sounds.rs `destruction_sound`): wood for trees and
-- timber, nothing for a drum (its blast plays), rubble for the rest.
function Sounds.destruction(cover: string?): string?
	if cover == "Drum" then
		return nil
	elseif cover == "Tree" or cover == "Timber" then
		return "wood-break"
	end
	return "rubble-break"
end

local MAX_DISTANCE = 300
local MAX_PLAYING = 24
-- Longer than any effect sample: a sound that never loads never fires Ended, so it is
-- released after this many seconds instead of holding a playing slot for good.
local MAX_SOUND_SECONDS = 8

local playing = 0
local holder: Part? = nil

local function emitterAt(position: Vector3): Attachment
	if not holder or not holder.Parent then
		local part = Instance.new("Part")
		part.Name = "SoundHolder"
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.Transparency = 1
		part.Size = Vector3.one
		part.CFrame = CFrame.new()
		part.Parent = workspace
		holder = part
	end
	local attachment = Instance.new("Attachment")
	attachment.WorldPosition = position
	attachment.Parent = holder
	return attachment
end

function Sounds.play(name: string?, position: Vector3?)
	if not name then
		return
	end
	local entry = CATALOG[name]
	local id = entry and entry.id
	if not id or playing >= MAX_PLAYING then
		return
	end
	local sound = Instance.new("Sound")
	sound.SoundId = id
	sound.Volume = entry.volume
	sound.RollOffMaxDistance = MAX_DISTANCE
	sound.PlaybackSpeed = 0.94 + math.random() * 0.12
	local parent: Instance = SoundService
	local attachment: Attachment? = nil
	if position then
		attachment = emitterAt(position)
		parent = attachment :: Attachment
	end
	sound.Parent = parent
	playing += 1
	local released = false
	local function release()
		if released then
			return
		end
		released = true
		playing -= 1
		if attachment then
			attachment:Destroy()
		else
			sound:Destroy()
		end
	end
	sound.Ended:Once(release)
	task.delay(MAX_SOUND_SECONDS, release)
	sound:Play()
end

return Sounds
