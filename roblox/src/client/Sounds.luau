-- Positional sound effects. The original game's samples (public/audio/*.mp3) must be
-- uploaded to Roblox as audio assets before a game can play them; until an id is filled
-- in below, a sound falls back to the client's built-in explosion or stays silent.

local SoundService = game:GetService("SoundService")

local Sounds = {}

local BUILT_IN_EXPLOSION = "rbxasset://sounds/impact_explosion_03.mp3"

-- name → { id, volume }. Ids are rbxassetid:// strings of the uploaded samples.
local CATALOG: { [string]: { id: string?, volume: number, fallback: string? } } = {
	shot = { id = nil, volume = 0.45 },
	rocket = { id = nil, volume = 0.55 },
	ricochet = { id = nil, volume = 0.4 },
	hit = { id = nil, volume = 0.5 },
	explosion = { id = nil, volume = 0.7, fallback = BUILT_IN_EXPLOSION },
	tankDeath = { id = nil, volume = 0.9, fallback = BUILT_IN_EXPLOSION },
	["break"] = { id = nil, volume = 0.5 },
	pickup = { id = nil, volume = 0.5 },
}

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

function Sounds.play(name: string, position: Vector3?)
	local entry = CATALOG[name]
	local id = entry and (entry.id or entry.fallback)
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
