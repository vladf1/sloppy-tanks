--!strict
-- The original game's samples (public/audio/<name>.mp3, uploaded by
-- roblox/tools/upload-audio.ts). SoundPlanner chooses what the tank hears.

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AudioAssets = require(Shared:WaitForChild("AudioAssets"))
local SoundPlanner = require(Shared:WaitForChild("SoundPlanner"))
local FirstPerson = require(script.Parent.FirstPerson)

local Sounds = {}
local player = Players.LocalPlayer
local last: { [string]: number } = {}

-- Roblox's volume calibration for the original Web Audio gains.
local VOLUME_SCALE = 2
local MAX_PLAYING = 24
-- About half a semitone either way on gunfire. Keep the chimes and hit tick in tune.
local PITCH_VARIATION = 0.03
local random = Random.new()
local BUILT_IN_EXPLOSION = "rbxasset://sounds/impact_explosion_03.mp3"

-- A Sound has no pan control. Place its point source on a semicircle in the
-- listener's frame, inside the full-volume radius. This holds the planned pan
-- for the sample's lifetime as on the page. Emitting at the world point would
-- fade even the player's own shot by the camera's distance above the tank.
local PAN_RADIUS = 5
local holder = Instance.new("Part")
holder.Name = "SoundHolder"
holder.Anchored = true
holder.CanCollide = false
holder.CanQuery = false
holder.CanTouch = false
holder.Transparency = 1
holder.Size = Vector3.one
holder.Parent = workspace

RunService:BindToRenderStep("SloppyTanksSounds", Enum.RenderPriority.Camera.Value + 2, function()
	local camera = workspace.CurrentCamera
	if camera then
		holder.CFrame = camera.CFrame
	end
end)

type Voice = { emitter: Attachment, sound: Sound }

local function voice(name: string, id: string): Voice
	local emitter = Instance.new("Attachment")
	emitter.Parent = holder
	local sound = Instance.new("Sound")
	sound.RollOffMinDistance = PAN_RADIUS * 2
	sound.Name = name
	sound.SoundId = id
	sound.Parent = emitter
	return { emitter = emitter, sound = sound }
end

-- Prime one voice per sample during loading. Never queue stale
-- sounds during the download. Local place copies may lack access to private
-- audio, so keep the built-in blast as a fallback there.
local samples: { [string]: Voice } = {}
local preload: { Instance } = {}
for name, id in AudioAssets do
	local sample = voice(name, id)
	samples[name] = sample
	table.insert(preload, sample.sound)
end
task.spawn(function()
	pcall(function()
		ContentProvider:PreloadAsync(preload)
	end)
	if not samples.explosion.sound.IsLoaded then
		samples.explosion.sound.SoundId = BUILT_IN_EXPLOSION
	end
end)

-- Overlapping samples borrow extra voices. Even at the cap a personal cue
-- can restart its own voice, so a burst of impacts cannot swallow it.
local MAX_OVERLAP = MAX_PLAYING - #preload
local overlaps: { Voice } = {}
local function borrow(sample: Voice, personal: boolean): Voice?
	if not sample.sound.Playing then
		return sample
	end
	for _, spare in overlaps do
		if not spare.sound.Playing then
			-- Overlapping bursts often reuse the same clip on the same voice.
			if spare.sound.SoundId ~= sample.sound.SoundId then
				spare.sound.Name = sample.sound.Name
				spare.sound.SoundId = sample.sound.SoundId
			end
			return spare
		end
	end
	if #overlaps < MAX_OVERLAP then
		local spare = voice(sample.sound.Name, sample.sound.SoundId)
		table.insert(overlaps, spare)
		return spare
	end
	return if personal then sample else nil
end

-- camera_rig.rs listener_right: halfway through the camera's turn, switch
-- from overhead right to turret right. Camera.Focus follows the tank on X/Z.
local function listenerRight(): Vector3
	if FirstPerson.seatTurn(FirstPerson.seatBlend) < 0.5 then
		return Vector3.xAxis
	end
	local yaw = if FirstPerson.enabled then FirstPerson.yaw else FirstPerson.aim
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

function Sounds.play(name: string?, position: Vector3?, ownShot: boolean?, pitch: number?)
	local camera = workspace.CurrentCamera
	-- The hangar can accept input before our team replicates. Only sounds
	-- on the field need a seat.
	if not name or not camera or (position and not player.Team) then
		return
	end
	local cue = SoundPlanner.cues[name]
	local sample = samples[if cue then cue.sample else name]
	if not sample or not sample.sound.IsLoaded then
		return
	end
	local offset = if position then position - camera.Focus.Position else Vector3.zero
	local gain, pan = SoundPlanner.plan(last, time() * 1000, name, offset, listenerRight(), ownShot)
	if not gain then
		return
	end
	local chosen = borrow(sample, ownShot == true or position == nil)
	if not chosen then
		return
	end
	chosen.emitter.Position = Vector3.new(pan, 0, -math.sqrt(1 - pan * pan)) * PAN_RADIUS
	chosen.sound.Volume = gain * VOLUME_SCALE
	if cue then
		pitch = cue.pitch
	elseif not pitch and position and name ~= "pickup" and name ~= "laser" then
		pitch = random:NextNumber(1 - PITCH_VARIATION, 1 + PITCH_VARIATION)
	end
	chosen.sound.PlaybackSpeed = pitch or 1
	chosen.sound:Play()
end

return Sounds
