-- The overhead camera: a fixed offset on the player's tank at about 52 degrees, looking
-- straight at it, north up. No lean toward the pointer, no lagging springs and no
-- automatic zoom. It shakes only when the viewer is hit or destroyed, and never rolls.
-- While destroyed it holds over where the tank died.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)

local Controls = require(script.Parent.Controls)

local Camera = {}

local settings = Config.Camera
local target: Model? = nil
local focus = Vector3.zero
local distance = settings.distance
local trauma = 0
local overview = true

-- The map that is up decides the overview's height (the levels differ in size).
local function arenaHalf(): number
	local match = ReplicatedStorage:FindFirstChild("Match")
	local map = match and Layout.maps[match:GetAttribute("MapId") or ""]
	return if map then map.half * Config.M else Config.Arena.half
end

function Camera.camera(): Camera
	return workspace.CurrentCamera
end

function Camera.follow(model: Model)
	target = model
	overview = false
end

-- Hit or destroyed: add trauma; the shake is trauma² so small hits stay small.
function Camera.shake(amount: number)
	trauma = math.min(1, trauma + amount)
end

function Camera.zoom(steps: number)
	distance =
		math.clamp(distance + steps * settings.zoomStep, settings.minDistance, settings.maxDistance)
end

function Camera.init()
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	camera.FieldOfView = 50
	Controls.onZoom = Camera.zoom
	RunService:BindToRenderStep(
		"SloppyTanksCamera",
		Enum.RenderPriority.Camera.Value + 1,
		function(dt: number)
			camera.CameraType = Enum.CameraType.Scriptable
			local hull = target and target.Parent and target.PrimaryPart
			if hull then
				focus = Vector3.new(hull.Position.X, 0, hull.Position.Z)
			end
			local d = if overview then arenaHalf() * 2.4 else distance
			local offset =
				Vector3.new(0, math.sin(settings.pitch) * d, math.cos(settings.pitch) * d)
			local cframe = CFrame.lookAt(focus + offset, focus)
			if trauma > 0 then
				local shake = trauma * trauma
				local t = os.clock() * 40
				local yaw = math.noise(t, 1.7) * 0.03 * shake
				local pitch = math.noise(t, 9.3) * 0.03 * shake
				cframe = cframe * CFrame.Angles(pitch, yaw, 0)
				trauma = math.max(0, trauma - settings.shakeDecay * dt * 0.5)
			end
			camera.CFrame = cframe
		end
	)
end

return Camera
