--!strict
-- Player input as one reading per frame: the drive direction in world X/Z, the turret's
-- world yaw and the fire button. The camera looks north-up (screen up is world -Z), so a
-- screen direction maps straight onto the ground. One-shot actions (mines, ammo) go out
-- as commands the server applies once.
--
-- Keyboard and mouse: WASD / arrows steer, the mouse aims, hold left click to fire, right
-- click or F drops a mine, 1-5 pick ammunition, Q / E / the wheel cycle it, Shift + wheel
-- zooms, V toggles first person. Gamepad: left stick drives, right stick aims, R2 fires,
-- L2 mines, L1 / R1 cycle, Y toggles first person. Touch (unless Settings turns it off):
-- the corner sticks drive and aim. A finger on the field aims and fires directly.
--
-- In first person (FirstPerson.luau) the drive turns with the view, the locked mouse's
-- travel turns it (Camera.luau reads that), and so do a finger dragged across the field,
-- the touch stick's sideways push (which then no longer strafes) and the right stick
-- (crates/desktop/src/input.rs `stick_turns`, `look`).

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)

local TouchInput = require(Shared.TouchInput)
local TouchAim = require(Shared.TouchAim)
local AimGuide = require(script.Parent.AimGuide)
local FirstPerson = require(script.Parent.FirstPerson)

local Controls = {}
Controls.onCommand = nil :: ((any) -> ())?
Controls.onZoom = nil :: ((number) -> ())?
Controls.onToggleView = nil :: (() -> ())?
-- The overhead camera's pose while the drawn camera is in or flying to the turret.
Controls.overheadView = nil :: CFrame?
Controls.drive = nil :: TouchInput.Finger?
Controls.fire = nil :: TouchInput.Finger?
Controls.path = nil :: TouchAim.Path?
Controls.learned = false
local layout: TouchInput.Layout? = nil
local shot: TouchInput.Shot? = nil
local fireTouch: InputObject? = nil
local mouseLast = false

-- Settings' Touch controls (touch.rs `plays_by_touch`): "auto" plays by touch once a
-- finger lands, "on" always offers the touch layout, "off" leaves touches on the arena
-- alone. A touch-only device always plays by touch, whatever the setting.
Controls.touchMode = "auto"

local GAMEPAD_DEADZONE = 0.2

local held: { [Enum.KeyCode]: boolean } = {}
local mouseFiring = false
local gamepadFiring = false
local gamepadAim: Vector2? = nil
local gamepadMove = Vector2.zero
local stickTouch: InputObject? = nil
local stickVector = Vector2.zero
local aimTouch: InputObject? = nil
local usingTouch = false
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

local function clearTouch()
	stickTouch = nil
	stickVector = Vector2.zero
	Controls.drive = nil
	Controls.fire = nil
	Controls.path = nil
	fireTouch = nil
	aimTouch = nil
	shot = nil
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

function Controls.release()
	table.clear(held)
	mouseFiring = false
	gamepadFiring = false
	gamepadMove = Vector2.zero
	gamepadAim = nil
	clearTouch()
	gamepadTurn = 0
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

-- The default avatar joystick must not eat the first finger on DRIVE.
GuiService.TouchControlsEnabled = false

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if input.UserInputType == Enum.UserInputType.Touch then
		if touchOff() then
			return
		end
		usingTouch = true
		gamepadAim = nil
		mouseLast = false
		local area = layout
		if processed or not area or GuiService.MenuIsOpen then
			return
		end
		local position = touchPoint(input)
		local control = TouchInput.hit(area, position)
		if control == "drive" then
			if not stickTouch then
				stickTouch = input
				Controls.drive = TouchInput.begin(area.drive, position, os.clock())
				stickVector = TouchInput.drive(Controls.drive)
			end
		elseif control == "fire" then
			if not fireTouch then
				fireTouch = input
				Controls.fire = TouchInput.begin(area.fire, position, os.clock())
				Controls.learned = true
			end
		elseif not aimTouch then
			aimTouch = input
			aimTouchX = input.Position.X
			Controls.learned = true
		end
		return
	end
	if processed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		mouseLast = true
		gamepadAim = nil
		mouseFiring = true
	elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
		command({ kind = "mine" })
	else
		if KEY_DIRECTIONS[input.KeyCode] then
			held[input.KeyCode] = true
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
			gamepadFiring = true
		elseif input.KeyCode == Enum.KeyCode.V or input.KeyCode == Enum.KeyCode.ButtonY then
			if Controls.onToggleView then
				Controls.onToggleView()
			end
		end
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		mouseFiring = false
	elseif input == stickTouch then
		stickTouch = nil
		stickVector = Vector2.zero
		Controls.drive = nil
	elseif input == fireTouch then
		local fire = Controls.fire
		shot = if fire and input.UserInputState == Enum.UserInputState.End
			then TouchInput.lift(fire, os.clock())
			else nil
		Controls.fire = nil
		fireTouch = nil
	elseif input == aimTouch then
		aimTouch = nil
	else
		held[input.KeyCode] = nil
		if input.KeyCode == Enum.KeyCode.ButtonR2 then
			gamepadFiring = false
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
		input.UserInputType == Enum.UserInputType.MouseMovement
		and input.Delta.Magnitude > 0
		and not touchOnly()
		and not (stickTouch or fireTouch or aimTouch)
	then
		mouseLast = true
		gamepadAim = nil
	elseif input == aimTouch then
		lookPixels += input.Position.X - aimTouchX
		aimTouchX = input.Position.X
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
		gamepadTurn = if math.abs(v.X) > GAMEPAD_DEADZONE then v.X else 0
	end
end)

-- The ray through a viewport point of the overhead pose, which the drawn camera leaves
-- while it flies to or from the turret: overhead aim reads that pose (camera_rig.rs
-- `aim`), so the turret never swings toward where the flying camera happens to look.
local function overheadRay(camera: Camera, view: CFrame, point: Vector2): Ray
	local size = camera.ViewportSize
	local tanHalf = math.tan(math.rad(Config.Camera.fieldOfView) / 2)
	local x = (point.X / size.X * 2 - 1) * tanHalf * size.X / size.Y
	local y = (1 - point.Y / size.Y * 2) * tanHalf
	return Ray.new(view.Position, view:VectorToWorldSpace(Vector3.new(x, y, -1).Unit))
end

-- Where a screen point meets the plane shells fly in.
-- Touch positions are GUI coordinates (below the top bar); the mouse location is not.
local function groundPoint(camera: Camera, screen: Vector2, gui: boolean): Vector3?
	local view = Controls.overheadView
	local ray
	if view then
		local inset = if gui then GuiService:GetGuiInset() else Vector2.zero
		ray = overheadRay(camera, view, screen + inset)
	elseif gui then
		ray = camera:ScreenPointToRay(screen.X, screen.Y)
	else
		ray = camera:ViewportPointToRay(screen.X, screen.Y)
	end
	local height = Config.Camera.aimPlaneHeight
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

function Controls.read(tank: Model?, camera: Camera, previous: number): Reading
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
		-- In first person the stick's sideways push turns the view instead of strafing.
		move = if FirstPerson.enabled then Vector2.new(0, stickVector.Y) else stickVector
	end

	local aim: number? = nil
	local hull = tank and tank.PrimaryPart
	local trigger, knob = TouchInput.fire(Controls.fire, shot, os.clock(), FirstPerson.enabled)
	local touchAims = layout and not mouseLast and not gamepadAim and not FirstPerson.enabled
	if tank and hull and touchAims then
		local pointer: number? = nil
		local manual: number? = nil
		local pos = hull.Position
		if aimTouch then
			local at = aimTouch.Position
			local ground = groundPoint(camera, Vector2.new(at.X, at.Y), true)
			if ground then
				pointer = math.atan2(ground.X - pos.X, ground.Z - pos.Z)
			end
		elseif knob then
			-- aim_assist.rs stick_bearing: a drag is in screen space. Project
			-- from the tank to account for the camera's foreshortening.
			local at = AimGuide.project(
				camera,
				Controls.overheadView,
				Vector3.new(pos.X, Config.Camera.aimPlaneHeight, pos.Z)
			)
			local ground = groundPoint(camera, Vector2.new(at.X, at.Y) + knob.Unit, false)
			if ground then
				manual = math.atan2(ground.X - pos.X, ground.Z - pos.Z)
			end
		end
		aim, Controls.path =
			AimGuide.update(tank, camera, Controls.overheadView, previous, pointer, manual)
		-- page.rs touch_fires: while the line is hot, fire as the gun reloads.
		trigger = trigger or (Controls.path ~= nil and Controls.path.hot)
	else
		if Controls.path then
			Controls.path = nil
			AimGuide.clear()
		end
		if gamepadAim then
			aim = math.atan2(gamepadAim.X, gamepadAim.Y)
		elseif hull and not FirstPerson.enabled then
			local ground = groundPoint(camera, UserInputService:GetMouseLocation(), false)
			if ground then
				local offset = ground - hull.Position
				if Vector2.new(offset.X, offset.Z).Magnitude > 0.5 then
					aim = math.atan2(offset.X, offset.Z)
				end
			end
		end
	end
	return {
		move = move,
		aim = aim,
		firing = mouseFiring or gamepadFiring or aimTouch ~= nil or trigger,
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
	-- Show its setup before the first tap so the tapped card cannot move.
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
