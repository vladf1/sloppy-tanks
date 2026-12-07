-- Player input as one reading per frame: the drive direction in world X/Z, the turret's
-- world yaw and the fire button. The camera looks north-up (screen up is world -Z), so a
-- screen direction maps straight onto the ground. One-shot actions (mines, ammo) go out
-- as commands the server applies once.
--
-- Keyboard and mouse: WASD / arrows steer, the mouse aims, hold left click to fire, right
-- click or F drops a mine, 1-5 pick ammunition, Q / E / the wheel cycle it, Shift + wheel
-- zooms. Gamepad: left stick drives, right stick aims, R2 fires, L2 mines, L1 / R1 cycle.
-- Touch: the left third is a drive stick; touching the field elsewhere aims and fires.

local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)

local Controls = {}
Controls.onCommand = nil :: ((any) -> ())?
Controls.onZoom = nil :: ((number) -> ())?
-- (center, knob) in screen pixels while a touch drive stick is held, for the HUD.
Controls.stick = nil :: { center: Vector2, knob: Vector2 }?

local STICK_RADIUS = 70
local GAMEPAD_DEADZONE = 0.2

local held: { [Enum.KeyCode]: boolean } = {}
local mouseFiring = false
local gamepadFiring = false
local gamepadAim: Vector2? = nil
local gamepadMove = Vector2.zero
local stickTouch: InputObject? = nil
local stickCenter = Vector2.zero
local stickVector = Vector2.zero
local aimTouch: InputObject? = nil
local usingTouch = false

local function command(payload: any)
	if Controls.onCommand then
		Controls.onCommand(payload)
	end
end
Controls.command = command

local KEY_DIRECTIONS = {
	[Enum.KeyCode.W] = Vector2.new(0, -1),
	[Enum.KeyCode.Up] = Vector2.new(0, -1),
	[Enum.KeyCode.S] = Vector2.new(0, 1),
	[Enum.KeyCode.Down] = Vector2.new(0, 1),
	[Enum.KeyCode.A] = Vector2.new(-1, 0),
	[Enum.KeyCode.Left] = Vector2.new(-1, 0),
	[Enum.KeyCode.D] = Vector2.new(1, 0),
	[Enum.KeyCode.Right] = Vector2.new(1, 0),
}

local AMMO_KEYS = {
	[Enum.KeyCode.One] = "Standard",
	[Enum.KeyCode.Two] = "Spread",
	[Enum.KeyCode.Three] = "Rocket",
	[Enum.KeyCode.Four] = "Ricochet",
	[Enum.KeyCode.Five] = "Piercing",
}

function Controls.release()
	table.clear(held)
	mouseFiring = false
	gamepadFiring = false
	gamepadMove = Vector2.zero
	gamepadAim = nil
	stickTouch = nil
	stickVector = Vector2.zero
	Controls.stick = nil
	aimTouch = nil
end

-- Stop the default character controls and camera from claiming these keys.
local function sink()
	return Enum.ContextActionResult.Sink
end
ContextActionService:BindActionAtPriority(
	"SloppyTanksSink",
	sink,
	false,
	Enum.ContextActionPriority.High.Value,
	Enum.KeyCode.Space,
	Enum.KeyCode.Tab
)

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if input.UserInputType == Enum.UserInputType.Touch then
		usingTouch = true
		if processed then
			return
		end
		local position = Vector2.new(input.Position.X, input.Position.Y)
		local viewport = workspace.CurrentCamera.ViewportSize
		if position.X < viewport.X * 0.35 and not stickTouch then
			stickTouch = input
			stickCenter = position
			stickVector = Vector2.zero
			Controls.stick = { center = stickCenter, knob = stickCenter }
		elseif not aimTouch then
			aimTouch = input
		end
		return
	end
	if processed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		mouseFiring = true
	elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
		command({ kind = "mine" })
	elseif input.KeyCode ~= Enum.KeyCode.Unknown then
		held[input.KeyCode] = true
		local ammo = AMMO_KEYS[input.KeyCode]
		if ammo then
			command({ kind = "ammo", weapon = ammo })
		elseif input.KeyCode == Enum.KeyCode.Q or input.KeyCode == Enum.KeyCode.ButtonL1 then
			command({ kind = "cycle", direction = -1 })
		elseif input.KeyCode == Enum.KeyCode.E or input.KeyCode == Enum.KeyCode.ButtonR1 then
			command({ kind = "cycle", direction = 1 })
		elseif input.KeyCode == Enum.KeyCode.F or input.KeyCode == Enum.KeyCode.ButtonL2 then
			command({ kind = "mine" })
		elseif input.KeyCode == Enum.KeyCode.ButtonR2 then
			gamepadFiring = true
		end
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		mouseFiring = false
	elseif input == stickTouch then
		stickTouch = nil
		stickVector = Vector2.zero
		Controls.stick = nil
	elseif input == aimTouch then
		aimTouch = nil
	elseif input.KeyCode ~= Enum.KeyCode.Unknown then
		held[input.KeyCode] = nil
		if input.KeyCode == Enum.KeyCode.ButtonR2 then
			gamepadFiring = false
		end
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject, processed: boolean)
	if input == stickTouch then
		local offset = Vector2.new(input.Position.X, input.Position.Y) - stickCenter
		if offset.Magnitude > STICK_RADIUS then
			offset = offset.Unit * STICK_RADIUS
		end
		stickVector = offset / STICK_RADIUS
		Controls.stick = { center = stickCenter, knob = stickCenter + offset }
	elseif input.UserInputType == Enum.UserInputType.MouseWheel and not processed then
		local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
		if shift then
			if Controls.onZoom then
				Controls.onZoom(-input.Position.Z)
			end
		else
			command({ kind = "cycle", direction = if input.Position.Z > 0 then -1 else 1 })
		end
	elseif input.KeyCode == Enum.KeyCode.Thumbstick1 then
		local v = Vector2.new(input.Position.X, -input.Position.Y)
		gamepadMove = if v.Magnitude > GAMEPAD_DEADZONE then v else Vector2.zero
	elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
		local v = Vector2.new(input.Position.X, -input.Position.Y)
		gamepadAim = if v.Magnitude > 0.4 then v else gamepadAim
	end
end)

-- Where a screen point meets the plane shells fly in.
-- Touch positions are GUI coordinates (below the top bar); the mouse location is not.
local function groundPoint(camera: Camera, screen: Vector2, gui: boolean): Vector3?
	local ray = if gui
		then camera:ScreenPointToRay(screen.X, screen.Y)
		else camera:ViewportPointToRay(screen.X, screen.Y)
	local height = Config.Combat.shellHeight
	if math.abs(ray.Direction.Y) < 1e-4 then
		return nil
	end
	local t = (height - ray.Origin.Y) / ray.Direction.Y
	if t < 0 then
		return nil
	end
	return ray.Origin + ray.Direction * t
end

export type Reading = { move: Vector2, aim: number?, firing: boolean }

function Controls.read(tankPosition: Vector3?, camera: Camera): Reading
	local move = Vector2.zero
	for key, direction in KEY_DIRECTIONS do
		if held[key] then
			move += direction
		end
	end
	if move.Magnitude > 1 then
		move = move.Unit
	end
	if gamepadMove.Magnitude > 0 then
		move = gamepadMove
	end
	if stickTouch then
		move = stickVector
	end

	local aim: number? = nil
	if tankPosition then
		local screen: Vector2? = nil
		local gui = false
		if aimTouch then
			screen = Vector2.new(aimTouch.Position.X, aimTouch.Position.Y)
			gui = true
		elseif not usingTouch and not gamepadAim then
			screen = UserInputService:GetMouseLocation()
		end
		if screen then
			local point = groundPoint(camera, screen, gui)
			if point then
				local offset = point - tankPosition
				if Vector2.new(offset.X, offset.Z).Magnitude > 0.5 then
					aim = math.atan2(offset.X, offset.Z)
				end
			end
		elseif gamepadAim then
			aim = math.atan2(gamepadAim.X, gamepadAim.Y)
		end
	end
	return {
		move = move,
		aim = aim,
		firing = mouseFiring or gamepadFiring or aimTouch ~= nil,
	}
end

function Controls.touchEnabled(): boolean
	return usingTouch or UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

return Controls
