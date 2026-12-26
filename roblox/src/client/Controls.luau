--!strict
-- Player input as one reading per frame: the drive direction in world X/Z, the turret's
-- world yaw and the fire button. The camera looks north-up (screen up is world -Z), so a
-- screen direction maps straight onto the ground. One-shot actions (mines, ammo) go out
-- as commands the server applies once.
--
-- Keyboard and mouse: WASD / arrows steer, the mouse aims, hold Space or left click to fire, right
-- click or F drops a mine, 1-5 pick ammunition, Q / E / the wheel cycle it, Shift + wheel
-- zooms. Gamepad: left stick drives, right stick aims, R2 fires,
-- L2 mines, L1 / R1 cycle. Touch (unless Settings turns it off):
-- the corner sticks drive and aim. A finger on the field aims and fires directly.
--
-- In first person (FirstPerson.luau) the drive turns with the view, the locked mouse's
-- travel turns it (Camera.luau reads that), and so do a finger dragged across the field,
-- a sideways push on either touch stick, and the gamepad right stick
-- (crates/desktop/src/input.rs `stick_turns`, `look`).

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)

local PlayerInput = require(Shared.PlayerInput)
local TouchInput = require(Shared.TouchInput)
local TouchAim = require(Shared.TouchAim)
local Relief = require(Shared.Relief)
local AimGuide = require(script.Parent.AimGuide)
local FirstPerson = require(script.Parent.FirstPerson)

local Controls = {}
Controls.onCommand = nil :: ((any) -> ())?
Controls.onZoom = nil :: ((number) -> ())?
-- Unshaken overhead pose, even during a flight to or from the turret.
Controls.overheadView = nil :: CFrame?
Controls.drive = nil :: TouchInput.Finger?
Controls.fire = nil :: TouchInput.Finger?
Controls.path = nil :: TouchAim.Path?
local layout: TouchInput.Layout? = nil
local shot: TouchInput.Shot? = nil
local pendingShot: TouchInput.Shot? = nil
local fireTouch: InputObject? = nil
local mouseLast = false

-- Settings' Touch controls: "auto" follows touch and mouse on hybrid devices,
-- "on" always offers the touch layout, "off" leaves touches on the arena
-- alone. A touch-only device always plays by touch, whatever the setting.
Controls.touchMode = "auto"

local GAMEPAD_DEADZONE = 0.2
local TOUCH_MOUSE_GUARD = 0.2

local buttons = PlayerInput.new()
local gamepadPreferred = UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
local gamepadAim: Vector2? = nil
local gamepadMove = Vector2.zero
local stickTouch: InputObject? = nil
local stickVector = Vector2.zero
local aimTouch: InputObject? = nil
local pendingTap: Vector2? = nil
local priorTap: Vector2? = nil
local tapStart = Vector3.zero
local usingTouch = false
local mouseAfter = 0
-- First person's look: horizontal pixels a field finger dragged since the last frame,
-- that finger's last X, and the right stick's sideways push.
local lookPixels = 0
local aimTouchX = 0
local gamepadTurn = 0

local function command(payload: any)
	if Controls.onCommand then
		Controls.onCommand(payload)
	end
end
Controls.command = command

local ammoOrder = Config.AmmoOrder
local AMMO_KEYS = {
	[Enum.KeyCode.One] = ammoOrder[1],
	[Enum.KeyCode.Two] = ammoOrder[2],
	[Enum.KeyCode.Three] = ammoOrder[3],
	[Enum.KeyCode.Four] = ammoOrder[4],
	[Enum.KeyCode.Five] = ammoOrder[5],
	[Enum.KeyCode.KeypadOne] = ammoOrder[1],
	[Enum.KeyCode.KeypadTwo] = ammoOrder[2],
	[Enum.KeyCode.KeypadThree] = ammoOrder[3],
	[Enum.KeyCode.KeypadFour] = ammoOrder[4],
	[Enum.KeyCode.KeypadFive] = ammoOrder[5],
}

local function clearTouch()
	stickTouch = nil
	stickVector = Vector2.zero
	Controls.drive = nil
	Controls.fire = nil
	Controls.path = nil
	fireTouch = nil
	aimTouch = nil
	pendingTap = nil
	priorTap = nil
	shot = nil
	pendingShot = nil
	lookPixels = 0
	AimGuide.clear()
end

-- Hidden sticks never claim the arena. A wreck or a screen rotation releases
-- existing fingers too, even if they never move again.
function Controls.setLayout(nextLayout: TouchInput.Layout?)
	if nextLayout ~= layout then
		clearTouch()
		layout = nextLayout
	end
end

local function clearGamepad()
	gamepadMove = Vector2.zero
	gamepadAim = nil
	gamepadTurn = 0
end

function Controls.release()
	buttons = PlayerInput.new()
	clearGamepad()
	clearTouch()
end

UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
	gamepadPreferred = UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
end)

-- A controller can disappear without a final stick or trigger release.
UserInputService.GamepadDisconnected:Connect(function()
	clearGamepad()
	PlayerInput.fire(buttons, "gamepad", false)
end)

-- Stop the default character controls and camera from claiming these keys.
local function sink(_action: string, state: Enum.UserInputState, input: InputObject)
	if input.KeyCode == Enum.KeyCode.Space then
		if state == Enum.UserInputState.Begin then
			if not UserInputService:GetFocusedTextBox() then
				PlayerInput.fire(buttons, "space", true)
			end
		elseif state == Enum.UserInputState.End or state == Enum.UserInputState.Cancel then
			PlayerInput.fire(buttons, "space", false)
		end
	end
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

-- A device with no keyboard plays by touch alone.
local function touchOnly(): boolean
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

-- Whether Settings offers Touch controls (touch.rs `offers_setting`): not where touch is
-- the only way to play.
function Controls.offersTouchSetting(): boolean
	return not touchOnly()
end

local function touchOff(): boolean
	return Controls.touchMode == "off" and not touchOnly()
end

function Controls.setTouchMode(mode: string)
	Controls.touchMode = mode
	if touchOff() then
		usingTouch = false
		clearTouch()
	end
end

-- InputObject coordinates start below the top bar. The HUD draws in the
-- viewport's device-safe area, ignoring that bar.
local function touchPoint(input: InputObject): Vector2
	return Vector2.new(input.Position.X, input.Position.Y) + GuiService:GetGuiInset()
end

local function useMouse()
	if (mouseLast and not gamepadAim) or stickTouch or fireTouch or aimTouch or touchOnly() then
		return
	end
	if usingTouch then
		-- A tap, including a menu selection, can also deliver mouse events.
		if
			UserInputService.PreferredInput ~= Enum.PreferredInput.KeyboardAndMouse
			or os.clock() < mouseAfter
		then
			return
		end
		usingTouch = false
	end
	mouseLast = true
	gamepadAim = nil
end

-- The default avatar joystick must not eat the first finger on DRIVE.
GuiService.TouchControlsEnabled = false

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if input.UserInputType == Enum.UserInputType.Touch then
		if touchOff() then
			return
		end
		usingTouch = true
		mouseAfter = os.clock() + TOUCH_MOUSE_GUARD
		gamepadAim = nil
		mouseLast = false
		local area = layout
		if processed or not area or GuiService.MenuIsOpen then
			return
		end
		local position = touchPoint(input)
		local control, dragOrigin = TouchInput.hit(area, position)
		if control == "drive" then
			if not stickTouch then
				stickTouch = input
				Controls.drive = TouchInput.begin(area.drive, position, os.clock())
				stickVector = TouchInput.drive(Controls.drive)
			end
		elseif control == "fire" then
			if not fireTouch then
				fireTouch = input
				Controls.fire = TouchInput.begin(
					area.fire,
					position,
					os.clock(),
					FirstPerson.enabled,
					dragOrigin
				)
			end
		elseif not aimTouch then
			aimTouch = input
			priorTap = pendingTap
			pendingTap = position
			tapStart = input.Position
			aimTouchX = tapStart.X
		end
		return
	end
	if processed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		useMouse()
		PlayerInput.fire(buttons, "mouse", true)
	elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
		command({ kind = "mine" })
	else
		if input.UserInputType == Enum.UserInputType.Keyboard then
			buttons.keys[input.KeyCode] = true
		end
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
			PlayerInput.fire(buttons, "gamepad", true)
		end
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.Touch then
		mouseAfter = os.clock() + TOUCH_MOUSE_GUARD
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		PlayerInput.fire(buttons, "mouse", false)
	elseif input == stickTouch then
		stickTouch = nil
		stickVector = Vector2.zero
		Controls.drive = nil
	elseif input == fireTouch then
		local fire = Controls.fire
		shot = if fire and input.UserInputState == Enum.UserInputState.End
			then TouchInput.lift(fire, os.clock())
			else nil
		pendingShot = shot or pendingShot
		Controls.fire = nil
		fireTouch = nil
	elseif input == aimTouch then
		-- A cancelled touch cannot replace a completed tap from the same
		-- heartbeat. Once read has sampled the new aim, both are consumed.
		if pendingTap and input.UserInputState ~= Enum.UserInputState.End then
			pendingTap = priorTap
		elseif pendingTap and input.Position ~= tapStart then
			-- Like input.rs move_arena, a swipe entirely between samples fires
			-- where it ended. Keep the inset already applied on landing.
			local travel = input.Position - tapStart
			pendingTap += Vector2.new(travel.X, travel.Y)
		end
		priorTap = nil
		aimTouch = nil
	elseif input.UserInputType ~= Enum.UserInputType.Touch then
		buttons.keys[input.KeyCode] = nil
		if input.KeyCode == Enum.KeyCode.ButtonR2 then
			PlayerInput.fire(buttons, "gamepad", false)
		end
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject, processed: boolean)
	if input == stickTouch and Controls.drive then
		TouchInput.move(Controls.drive, touchPoint(input))
		stickVector = TouchInput.drive(Controls.drive)
	elseif input == fireTouch and Controls.fire then
		TouchInput.move(Controls.fire, touchPoint(input))
	elseif
		input.UserInputType == Enum.UserInputType.MouseMovement and input.Delta.Magnitude > 0
	then
		useMouse()
	elseif input == aimTouch then
		lookPixels += input.Position.X - aimTouchX
		aimTouchX = input.Position.X
	elseif input.UserInputType == Enum.UserInputType.MouseWheel and not processed then
		local shift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
		if shift then
			if Controls.onZoom then
				Controls.onZoom(-math.sign(input.Position.Z))
			end
		else
			local direction = PlayerInput.wheel(buttons, input.Position.Z, os.clock() * 1000)
			if direction ~= 0 then
				command({ kind = "cycle", direction = direction })
			end
		end
	elseif input.KeyCode == Enum.KeyCode.Thumbstick1 then
		local v = Vector2.new(input.Position.X, -input.Position.Y)
		gamepadMove = if v.Magnitude > GAMEPAD_DEADZONE then v else Vector2.zero
	elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
		local v = Vector2.new(input.Position.X, -input.Position.Y)
		gamepadAim = if v.Magnitude > 0.4 then v else gamepadAim
		gamepadTurn = if math.abs(v.X) > GAMEPAD_DEADZONE then v.X else 0
	end
end)

local function groundPoint(camera: Camera, screen: Vector2): Vector3?
	return PlayerInput.ground(Controls.overheadView or camera.CFrame, camera.ViewportSize, screen)
end

export type Reading = {
	move: Vector2,
	aim: number?,
	firing: boolean,
	manualFire: boolean,
	aimPressed: boolean,
}

function Controls.read(tank: Model?, camera: Camera, previous: number): Reading
	local stick = gamepadMove
	if stickTouch then
		-- In first person only the touch stick's sideways push turns the view.
		stick = if FirstPerson.enabled then Vector2.new(0, stickVector.Y) else stickVector
	end
	local move = PlayerInput.move(buttons, stick)
	local aim: number? = nil
	local hull = tank and tank.PrimaryPart
	-- A second press can arrive before the previous lift is sampled. In
	-- Classic give the release one reading before resuming the stick. Cockpit
	-- always fires on press, so keep sampling the live finger there.
	local now = os.clock()
	local released = not FirstPerson.enabled and pendingShot ~= nil and now < pendingShot.expires
	local trigger, knob = TouchInput.fire(
		if released then nil else Controls.fire,
		pendingShot or shot,
		now,
		FirstPerson.enabled
	)
	pendingShot = nil
	-- Send a Classic tap or aimed release immediately even if assist was
	-- already firing. Only the first sample needs the reliable trigger.
	local aimPressed = not FirstPerson.enabled and (pendingTap ~= nil or (released and knob ~= nil))
	local point = if aimTouch then touchPoint(aimTouch) else pendingTap
	pendingTap = nil
	local manualFire = PlayerInput.takeFire(buttons) or point ~= nil or trigger
	local autoFire = false
	local touchAims = layout
		and not FirstPerson.enabled
		and (point ~= nil or aimPressed or (not mouseLast and not gamepadAim))
	if tank and hull and touchAims then
		local pointer: number? = nil
		local manual: number? = nil
		local pos = hull.Position
		if point then
			local ground = groundPoint(camera, point)
			if ground then
				pointer = math.atan2(ground.X - pos.X, ground.Z - pos.Z)
			end
		elseif knob then
			-- aim_assist.rs stick_bearing: a drag is in screen space. Project
			-- from the tank to account for the camera's foreshortening.
			local at = AimGuide.project(
				camera,
				Controls.overheadView,
				Relief.lift(Vector3.new(pos.X, Config.Camera.aimPlaneHeight, pos.Z))
			)
			local ground = groundPoint(camera, Vector2.new(at.X, at.Y) + knob.Unit)
			if ground then
				manual = math.atan2(ground.X - pos.X, ground.Z - pos.Z)
			end
		end
		aim, Controls.path =
			AimGuide.update(tank, camera, Controls.overheadView, previous, pointer, manual)
		-- Keep tracking through CANCEL and spawn protection. Only a deliberate
		-- shot should give up protection on a newly deployed tank.
		autoFire = not manualFire
			and (not Controls.fire or Controls.fire.stage ~= "cancelled")
			and Controls.path ~= nil
			and Controls.path.hot
			and not tank:GetAttribute("Protected")
	else
		if Controls.path then
			Controls.path = nil
			AimGuide.clear()
		end
		if gamepadAim then
			aim = math.atan2(gamepadAim.X, gamepadAim.Y)
		elseif hull and not FirstPerson.enabled and not gamepadPreferred then
			-- The gamepad has no visible cursor. Keep the spawn bearing until aimed.
			local ground = groundPoint(camera, UserInputService:GetMouseLocation())
			if ground then
				local offset = ground - hull.Position
				aim = math.atan2(offset.X, offset.Z)
			end
		end
	end
	return {
		move = move,
		aim = aim,
		firing = manualFire or autoFire,
		manualFire = manualFire,
		aimPressed = aimPressed,
	}
end

-- First person's look since the last call: pixels of horizontal travel (a finger on
-- the field; Camera.luau adds the locked mouse's) and the stick push that turns the view
-- (-1..1, right positive).
function Controls.takeLook(): (number, number)
	local pixels = lookPixels
	lookPixels = 0
	local stick = 0
	if FirstPerson.enabled then
		stick = if stickTouch then stickVector.X else gamepadTurn
		-- Let a deliberate right-thumb drag steer independently of throttle.
		-- Resting on FIRE keeps the usual one-thumb turn on DRIVE.
		local fire = Controls.fire
		if fire and fire.cockpitX then
			local turn = TouchInput.drive(fire).X
			if turn ~= 0 then
				stick = turn
			end
		end
	end
	return pixels, stick
end

-- Whether the player plays by touch: the touch layout shows and the mouse stays free.
function Controls.touchEnabled(): boolean
	if touchOnly() then
		return true
	elseif Controls.touchMode == "on" then
		return true
	elseif Controls.touchMode == "off" then
		return false
	end
	-- A phone can have a hardware keyboard (including the Studio emulator).
	-- Use the touch layout before the first tap so the tapped card cannot move.
	local camera = workspace.CurrentCamera
	return usingTouch
		or (
			UserInputService.TouchEnabled
			and camera ~= nil
			and TouchInput.phone(camera.ViewportSize)
		)
end

function Controls.phone(size: Vector2): boolean
	return Controls.touchEnabled() and TouchInput.phone(size)
end

return Controls
