-- The overhead camera, ported from crates/render/src/presentation/camera_rig.rs
-- (`CameraRig::update`, `CameraShake`) with view_settings.rs `CAMERA` and `CAMERA_FEEL`:
-- the eye sits at a fixed offset of zoom × (0, 0.93, 0.72) metres from a point 0.7 m
-- over the player's tank (+Z is toward the viewer, so north is up) and looks straight
-- at it through a 43-degree vertical field of view. No lean toward the pointer, no
-- lagging springs and no automatic zoom. It shakes only when the viewer is hit or
-- destroyed, and never rolls. While destroyed it holds over where the tank died.
--
-- What Roblox does not let a script set: the near plane (the original's overhead near
-- is clamp(0.08 × zoom, 1, 8) m) and the far plane (320 m, past which the original's
-- scenery melts into the sky; Look.luau's Atmosphere stands in for that).

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)

local Controls = require(script.Parent.Controls)

local Camera = {}

local M = Config.M
local settings = Config.Camera
-- The kick spring's integration step (camera_rig.rs `CameraShake::step`).
local KICK_SUBSTEP = 1 / 240
local KICK_MAX_DT = 0.1

local target: Model? = nil
local follow = Vector3.zero -- the looked-at point, studs
local zoom = settings.zoom -- metres
local overview = true
local trauma = 0
local shakeClock = 0
local kickOffset = Vector3.zero -- metres, world
local kickVelocity = Vector3.zero

-- The overview's zoom for the map up (`frame_map`): a larger map from as much further,
-- a compact yard (the Scrap Yard) as the standard arena.
local function overviewZoom(): number
	local match = ReplicatedStorage:FindFirstChild("Match")
	local map = match and Layout.maps[match:GetAttribute("MapId") or ""]
	return settings.overviewZoom * math.max(if map then map.scale else 1, 1)
end

-- Smooth noise in -1..1: two incommensurate sines (`shake_noise`).
local function shakeNoise(t: number): number
	return 0.62 * math.sin(t * 2 * math.pi) + 0.38 * math.sin(t * 2.31 * 2 * math.pi + 1.3)
end

local function stepShake(dt: number)
	trauma = math.max(0, trauma - settings.traumaDecay * dt)
	shakeClock += dt
	local frequency, damping = settings.kickFrequency, settings.kickDamping
	local remaining = math.min(dt, KICK_MAX_DT)
	while remaining > 0 do
		local h = math.min(remaining, KICK_SUBSTEP)
		local pull = -frequency * frequency * kickOffset - 2 * damping * frequency * kickVelocity
		kickVelocity += pull * h
		kickOffset += kickVelocity * h
		remaining -= h
	end
	if kickOffset.Magnitude > settings.maxKickOffset then
		kickOffset = kickOffset.Unit * settings.maxKickOffset
	end
end

function Camera.camera(): Camera
	return workspace.CurrentCamera
end

function Camera.follow(model: Model)
	target = model
	overview = false
end

-- Add trauma (0..1); the shake grows with its square.
function Camera.shake(amount: number)
	trauma = math.min(1, trauma + math.max(amount, 0))
end

-- The viewer took `damage` from a shot or blast at `from` (`CameraRig::hurt`).
function Camera.hurt(damage: number, from: Vector3?)
	Camera.shake(math.min(damage * settings.hurtTraumaPerDamage, settings.maxHurtTrauma))
	if from then
		local push = Vector3.new(follow.X - from.X, 0, follow.Z - from.Z)
		if push.Magnitude > 1e-6 then
			kickVelocity += push.Unit * settings.hurtKick
		end
	end
end

-- The viewer was destroyed.
function Camera.destroyed()
	Camera.shake(settings.deathTrauma)
end

function Camera.zoom(steps: number)
	zoom = math.clamp(zoom + steps * settings.zoomStep, settings.minZoom, settings.maxZoom)
end

function Camera.init()
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	-- Roblox's default mode; the original's field of view is vertical too.
	pcall(function()
		camera.FieldOfViewMode = Enum.FieldOfViewMode.Vertical
	end)
	camera.FieldOfView = settings.fieldOfView
	Controls.onZoom = Camera.zoom
	RunService:BindToRenderStep(
		"SloppyTanksCamera",
		Enum.RenderPriority.Camera.Value + 1,
		function(dt: number)
			camera.CameraType = Enum.CameraType.Scriptable
			camera.FieldOfView = settings.fieldOfView
			local hull = target and target.Parent and target.PrimaryPart
			local drawnZoom
			if overview then
				-- The overview looks at the arena's centre on the ground.
				follow = Vector3.zero
				drawnZoom = overviewZoom()
			else
				if hull then
					follow =
						Vector3.new(hull.Position.X, settings.followHeight * M, hull.Position.Z)
				end
				drawnZoom = zoom
			end
			local eye = follow
				+ Vector3.new(0, drawnZoom * settings.height, drawnZoom * settings.back) * M
			local cframe = CFrame.lookAt(eye, follow)
			stepShake(dt)
			local shake = trauma * trauma
			if shake > 0 then
				-- Yaw, then pitch about the view (never roll).
				local t = shakeClock * settings.shakeFrequency
				local yaw = settings.shakeAngles.yaw * shake * shakeNoise(t)
				local pitch = settings.shakeAngles.pitch
					* shake
					* shakeNoise(t + settings.shakeChannelSpacing)
				cframe = cframe * CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
			end
			camera.CFrame = cframe + kickOffset * M
			-- Roblox centres lighting, shadow and level-of-detail quality on the focus.
			camera.Focus = CFrame.new(follow)
		end
	)
end

return Camera
