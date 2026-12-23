-- The camera, ported from crates/render/src/presentation/camera_rig.rs (`CameraRig::update`,
-- `place_eye`, `CameraShake`) with view_settings.rs `CAMERA`, `CAMERA_FEEL` and
-- `FIRST_PERSON`.
--
-- Overhead, the eye sits at a fixed offset of zoom × (0, 0.93, 0.72) metres from a point
-- 0.7 m over the player's tank (+Z is toward the viewer, so north is up) and looks
-- straight at it through a 43-degree vertical field of view. No lean toward the pointer,
-- no lagging springs and no automatic zoom. It shakes only when the viewer is hit or
-- destroyed. While destroyed it holds over where the tank died.
--
-- First person (FirstPerson.luau) seats it in the turret, 58 degrees wide: switching
-- flies it along the line between the overhead pose and the eye over 0.8 s, keeping the
-- gaze on the tank before swinging to the turret's heading. Seated, it rides part of the
-- hull's tilt and sways with the treads, shakes at 0.55 of the overhead's, and the mouse
-- (locked to the screen's centre) turns the view. Destroyed while seated, it eases back
-- and up out of the wreck and seats itself in the next tank directly; a new round starts
-- in the chosen view rather than flying into it.
--
-- What Roblox does not let a script set: the near plane (the original's overhead near
-- is clamp(0.08 × zoom, 1, 8) m) and the far plane (320 m, past which the original's
-- scenery melts into the sky; Look.luau's Atmosphere stands in for that).

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Layout = require(Shared.Layout)
local Look = require(Shared.Look)
local Relief = require(Shared.Relief)
local TankModel = require(Shared.TankModel)

local Controls = require(script.Parent.Controls)
local FirstPerson = require(script.Parent.FirstPerson)
local Guns = require(script.Parent.Guns)

local Camera = {}
-- Whether a menu covers the battle: the mouse is freed for it.
Camera.menuOpen = nil :: (() -> boolean)?

local M = Config.M
local settings = Config.Camera
local seat = Config.FirstPerson
-- The kick spring's integration step (camera_rig.rs `CameraShake::step`).
local KICK_SUBSTEP = 1 / 240
local KICK_MAX_DT = 0.1
-- The stretch of ground (studs) ahead of and behind a seated tank whose grade its view
-- takes, and how fast it takes it (1/s; camera_rig.rs `grade_ahead`).
local GRADE_AHEAD, GRADE_BEHIND, GRADE_RATE = 9 * M, 2 * M, 6

local target: Model? = nil
local follow = Vector3.zero -- the looked-at point, studs
local zoom: number? = nil -- the player's choice, kept across rotation and respawn
local overview = true
local reducedMotion = GuiService.ReducedMotionEnabled
local trauma = 0
local shakeClock = 0
local kickOffset = Vector3.zero -- metres, world
local kickVelocity = Vector3.zero

-- The seat (camera_rig.rs): a new round starts in the chosen view (`snap_seat`), held
-- until the round's tank exists; the last eye the camera sat in, which a player
-- destroyed while seated keeps watching from (studs); the step out of the wreck (0..1);
-- metres driven and the eased speed share (0..1) the seat's sway follows.
local snapSeat = true
local heldEye: Vector3? = nil
local destroyedStep = 0
local swayTravel = 0
local swaySpeed = 0
-- The seated view's lean into the grade ahead, radians up.
local grade = 0
-- A new round's tank brings its own aim for the look (presentation/view/build.rs
-- `begin_build`).
local adoptAim = true
local lastPhase: string? = nil
local mouseLocked = false

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

local function smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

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

-- This frame's shake (`CameraShake::sample`): yaw, then pitch about the view (never
-- roll), and the kick's offset in studs, both at `scale`.
local function sampleShake(scale: number): (CFrame, Vector3)
	local shake = trauma * trauma * scale
	local rotation = CFrame.identity
	if shake > 0 then
		local t = shakeClock * settings.shakeFrequency
		local yaw = settings.shakeAngles.yaw * shake * shakeNoise(t)
		local pitch = settings.shakeAngles.pitch
			* shake
			* shakeNoise(t + settings.shakeChannelSpacing)
		rotation = CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
	end
	return rotation, kickOffset * scale * M
end

-- The turret's frame in the original model's axes (+Z ahead, +X left, origin where the
-- original draws it over the ground under the hull's centre, TankModel.modelOrigin)
-- turned to world `yaw`, and the eye in it (studs): the eye's offsets are model units at
-- the vehicle's scale, as the drawn turret is. The turret turns about the hull's
-- vertical, so the frame rides the hull's tilt.
local function turretEye(hull: BasePart, vehicleId: string, yaw: number): (CFrame, Vector3)
	local eye = seat.eyes[vehicleId] or seat.eyes.Balanced
	local relative = yaw - Driving.headingOf(hull.CFrame)
	local turret = hull.CFrame * CFrame.Angles(0, relative, 0) * TankModel.modelOrigin(hull)
	local offset = Vector3.new(seat.eyeSide, eye.height - seat.eyeDrop, eye.forward + seat.eyeAhead)
	return turret, turret * (offset * eye.scale * M)
end

-- The hull's tilt the seat rides (`first_person_tilt` of the turret's lean) and the
-- tread sway's roll about the turret's forward axis, as one world rotation.
local function seatTilt(turret: CFrame, flight: number, roll: number): CFrame
	-- The ground's own lean is the view's grade ahead, not a tilt.
	local lean = Relief.lean(turret.Position.X, turret.Position.Z)
	local up = lean:VectorToObjectSpace(turret.UpVector)
	-- The arc from world up to the turret's up: about (0, 1, 0) × up.
	local axis = Vector3.new(up.Z, 0, -up.X)
	local tilt = CFrame.identity
	if axis.Magnitude > 1e-6 then
		local angle = math.atan2(axis.Magnitude, up.Y)
		tilt = CFrame.fromAxisAngle(axis.Unit, angle * seat.tilt * flight)
	end
	local forward = turret:VectorToWorldSpace(Vector3.zAxis)
	return tilt * CFrame.fromAxisAngle(forward, roll)
end

-- The ground's grade (radians up) from the followed tank toward `yaw`. On a grade the
-- seated view looks along the ground, and never rolls with a slope across it.
local function gradeAhead(yaw: number): number
	local function at(distance: number): number
		return Relief.height(
			follow.X + math.sin(yaw) * distance,
			follow.Z + math.cos(yaw) * distance
		)
	end
	return math.atan((at(GRADE_AHEAD) - at(-GRADE_BEHIND)) / (GRADE_AHEAD + GRADE_BEHIND))
end

-- Lock the mouse to the screen's centre while first person steers a running battle, so
-- its travel turns the view (pointer_lock.rs), and give it back otherwise. Roblox locks
-- again without a click, so a death frees it for the respawn card's tank choice.
local function holdMouse(wanted: boolean)
	if wanted then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
	elseif mouseLocked then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	end
	mouseLocked = wanted
end

local function clearMotion()
	trauma = 0
	kickOffset = Vector3.zero
	kickVelocity = Vector3.zero
	swaySpeed = 0
end

-- Clear both on entry and on exit so a hit during reduced motion can't kick
-- the camera when the player switches back.
GuiService:GetPropertyChangedSignal("ReducedMotionEnabled"):Connect(function()
	reducedMotion = GuiService.ReducedMotionEnabled
	clearMotion()
end)

-- Reset before the new model can arrive and adopt its starting aim (`settle`,
-- `begin_build`).
local function newRound()
	clearMotion()
	snapSeat = true
	heldEye = nil
	adoptAim = true
end

function Camera.camera(): Camera
	return workspace.CurrentCamera
end

function Camera.follow(model: Model)
	target = model
	overview = false
	if adoptAim then
		adoptAim = false
		local hull = model.PrimaryPart
		local aim = model:GetAttribute("Aim")
		if type(aim) ~= "number" then
			aim = if hull then Driving.headingOf(hull.CFrame) else FirstPerson.yaw
		end
		FirstPerson.yaw = Driving.angleDelta(0, aim)
	end
end

-- Add trauma (0..1); the shake grows with its square.
function Camera.shake(amount: number)
	trauma = math.min(1, trauma + math.max(amount, 0))
end

-- The kick points away from the source at contact (`CameraRig::hurt`).
function Camera.hurt(damage: number, toSource: Vector3?)
	Camera.shake(math.min(damage * settings.hurtTraumaPerDamage, settings.maxHurtTrauma))
	if toSource and toSource.Magnitude > 1e-6 then
		kickVelocity -= toSource.Unit * settings.hurtKick
	end
end

-- The viewer was destroyed.
function Camera.destroyed()
	Camera.shake(settings.deathTrauma)
end

local function currentZoom(camera: Camera): number
	local size = camera.ViewportSize
	return zoom or Config.startingZoom(Controls.phone(size), size)
end

function Camera.zoom(steps: number)
	zoom = math.clamp(
		currentZoom(Camera.camera()) + steps * settings.zoomStep,
		settings.minZoom,
		settings.maxZoom
	)
end

local function update(camera: Camera, dt: number)
	camera.CameraType = Enum.CameraType.Scriptable
	local match = ReplicatedStorage:FindFirstChild("Match")
	-- The camera is the first to draw a frame, so everything drawn after it finds the
	-- ground of the map that is up.
	Relief.use(if match then match:GetAttribute("MapId") else nil)
	local phase = if match then match:GetAttribute("Phase") else "playing"
	FirstPerson.enabled = match ~= nil and match:GetAttribute("Camera") == "Cockpit"
	if phase ~= "playing" and lastPhase == "playing" then
		newRound()
	end
	lastPhase = phase
	local playing = phase == "playing"
	local model = target
	local hasModel = model ~= nil and model.Parent ~= nil
	local hull = if model and hasModel then model.PrimaryPart else nil
	local alive = model ~= nil and hull ~= nil and not model:GetAttribute("Wreck")
	local menuOpen = GuiService.MenuIsOpen or (Camera.menuOpen ~= nil and Camera.menuOpen())

	-- The look: mouse travel while locked, a finger dragged on the field and the sticks,
	-- only while the tank can act (game.rs `aim`). The frame that locks the mouse moves
	-- it to the centre, which is no look.
	local steering = playing and alive and not menuOpen
	local wasLocked = mouseLocked
	holdMouse(FirstPerson.enabled and steering and not Controls.touchEnabled())
	local lookPixels, stickTurn = Controls.takeLook()
	if mouseLocked and wasLocked then
		lookPixels += UserInputService:GetMouseDelta().X
	end
	if FirstPerson.enabled and steering then
		FirstPerson.turn(lookPixels, stickTurn, dt)
	end

	local drawnZoom
	if overview then
		-- The overview looks at the arena's centre on the ground.
		follow = Vector3.zero
		drawnZoom = overviewZoom()
	else
		-- A wreck can slide away. Hold the last live point, as CameraRig
		-- uses the viewer's previous position throughout the respawn wait.
		if alive and hull then
			follow = Relief.lift(
				Vector3.new(hull.Position.X, settings.followHeight * M, hull.Position.Z)
			)
		end
		drawnZoom = currentZoom(camera)
	end
	local overheadEye = follow
		+ Vector3.new(0, drawnZoom * settings.height, drawnZoom * settings.back) * M
	local overhead = CFrame.lookAt(overheadEye, follow)

	local shakeRotation, shakeOffset = CFrame.identity, Vector3.zero
	if not reducedMotion then
		-- The seat's sway eases toward the tank's speed.
		local speed = 0
		if alive and hull then
			local velocity = hull.AssemblyLinearVelocity
			speed = Vector2.new(velocity.X, velocity.Z).Magnitude / M
			swayTravel += speed * dt
		end
		local swayTarget = if alive then math.min(speed / seat.fullSpeed, 1) else 0
		swaySpeed += (swayTarget - swaySpeed) * (1 - math.exp(-seat.swayRate * dt))

		stepShake(dt)
		shakeRotation, shakeOffset = sampleShake(lerp(1, seat.shake, FirstPerson.seatBlend))
	end

	-- In Cockpit a wreck keeps the seat's view until respawn.
	local seatedWhileDestroyed = not alive and heldEye ~= nil
	local seatWanted = FirstPerson.enabled and not overview and (alive or seatedWhileDestroyed)
	FirstPerson.seatWanted = seatWanted
	if snapSeat or not hasModel then
		-- Roblox spawns a round's tanks a moment after it starts: the snap waits for one.
		if alive then
			snapSeat = false
		end
		FirstPerson.seatBlend = if seatWanted then 1 else 0
	else
		local step = dt / seat.transitionSeconds
		FirstPerson.seatBlend =
			math.clamp(FirstPerson.seatBlend + (if seatWanted then step else -step), 0, 1)
	end
	local blend = FirstPerson.seatBlend
	if blend == 0 then
		heldEye = nil
	end
	destroyedStep = if seatedWhileDestroyed and seatWanted
		then math.min(1, destroyedStep + dt / seat.destroyedStepSeconds)
		else 0
	FirstPerson.inFirstPerson = blend == 1
	local flight = FirstPerson.seatFlight(blend)
	-- The seat looks out over the distance and the sky, which take the original's full
	-- aerial haze; overhead the server's thinned haze stands.
	Look.seatAtmosphere(if match then match:GetAttribute("MapId") or "" else "", flight)
	-- Speed widens a live seat's view; a destroyed one shows the plain lens.
	local speedFov = if alive then seat.speedFieldOfView * swaySpeed else 0
	camera.FieldOfView = lerp(settings.fieldOfView, seat.fieldOfView + speedFov, flight)

	local cframe
	if blend > 0 then
		-- In flight the camera keeps the overhead gaze on the tank, then turns to the
		-- turret's heading.
		local yaw = if FirstPerson.enabled then FirstPerson.yaw else FirstPerson.aim
		local gaze = overhead.LookVector
		local overheadPitch = math.asin(math.clamp(gaze.Y, -1, 1))
		local overheadYaw = math.atan2(-gaze.X, -gaze.Z)
		local turn = FirstPerson.seatTurn(blend)
		local step = smoothstep(destroyedStep)
		grade += (gradeAhead(yaw) - grade) * (1 - math.exp(-GRADE_RATE * dt))
		local seatPitch = lerp(seat.pitch, seat.destroyedPitch, step) + grade
		local rotation = CFrame.fromEulerAnglesYXZ(
			lerp(overheadPitch, seatPitch, turn),
			overheadYaw + Driving.angleDelta(overheadYaw, yaw + math.pi) * turn,
			0
		)
		local position = overheadEye
		local tilt = CFrame.identity
		if alive and hull and model then
			-- Seated in the turret as it is posed, riding the hull's tilt. Driving sways
			-- the seat side to side with the treads and bobs it twice a cycle, both
			-- growing with speed; standing still, it holds still.
			local turret, eye = turretEye(hull, model:GetAttribute("Vehicle") or "", yaw)
			local roll, bob = 0, 0
			if not reducedMotion then
				local phaseAngle = swayTravel / seat.bobMetres * 2 * math.pi
				local sway = swaySpeed * flight
				roll = seat.swayRoll * sway * math.sin(phaseAngle)
				bob = seat.bob * sway * math.abs(math.cos(phaseAngle * 2))
			end
			tilt = seatTilt(turret, flight, roll)
			position = overheadEye:Lerp(eye + turret.UpVector * bob * M, flight)
			heldEye = eye
			-- The drawn turret turns with the view in this same frame, so the barrel
			-- holds its place in the seat however the render steps are ordered.
			TankModel.aim(model, yaw)
			Guns.lay(model, yaw, 0)
		elseif heldEye then
			-- A destroyed tank has no turret to sit in: the camera steps back and up
			-- from the last eye, out of the wreck, still facing the look.
			local back = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
			local out = (back * seat.destroyedBack + Vector3.yAxis * seat.destroyedRise) * M
			position = overheadEye:Lerp(heldEye + out * step, flight)
		end
		cframe = CFrame.new(position + shakeOffset) * tilt * rotation * shakeRotation
	else
		cframe = CFrame.new(overheadEye + shakeOffset) * overhead.Rotation * shakeRotation
	end
	-- CameraRig::aim always picks against the steady overhead. The rendered
	-- shake when hit must not move the player's aim or automatic touch shot.
	Controls.overheadView = overhead
	camera.CFrame = cframe
	-- Roblox centres lighting, shadow and level-of-detail quality on the focus.
	camera.Focus = CFrame.new(follow)

	-- The reticle floats on the shell lane at a typical range: shells fly level at their
	-- height, below the eye, so on screen it sits under the horizon
	-- (`first_person_reticle`). It shows only while seated and aiming.
	FirstPerson.reticle = nil
	if FirstPerson.inFirstPerson and playing and alive and model then
		local vehicle = Config.Vehicles[model:GetAttribute("Vehicle") or ""]
		if not vehicle then
			return
		end
		local yaw = FirstPerson.yaw
		local lane = Relief.lift(
			Vector3.new(
				follow.X + math.sin(yaw) * seat.reticleRange * M,
				vehicle.muzzleHeight,
				follow.Z + math.cos(yaw) * seat.reticleRange * M
			)
		)
		-- Over rolling ground, where the gun is laid to be there.
		local laid = Guns.lineHeight(model, seat.reticleRange * M)
		if laid then
			lane = Vector3.new(lane.X, laid, lane.Z)
		end
		local point, inFront = camera:WorldToViewportPoint(lane)
		if inFront then
			local focal = camera.ViewportSize.Y / 2 / math.tan(math.rad(camera.FieldOfView) / 2)
			FirstPerson.reticle = {
				position = Vector2.new(point.X, point.Y),
				unit = focal * seat.reticleScale / seat.reticleDistance,
			}
		end
	end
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
			update(workspace.CurrentCamera, dt)
		end
	)
end

return Camera
