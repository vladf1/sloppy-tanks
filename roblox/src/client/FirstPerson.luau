-- The player's view from inside the turret, ported from
-- crates/render/src/presentation/first_person.rs (`FirstPersonLook`) and the seat state of
-- camera_rig.rs (`CameraRig`). It is presentation state: each frame it becomes the same
-- aim and drive the overhead pointer produces, so the server never knows which view is in
-- use. Camera.luau flies the camera into the seat and fills in the seat's fields; the
-- client's main loop, controls and HUD read them.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)

local settings = Config.FirstPerson

local FirstPerson = {}

-- The chosen view (V or the toolbar's eye), kept through deaths, menus and rounds.
FirstPerson.enabled = false
-- View and turret heading in the aim convention: facing (sin, cos) on X/Z.
FirstPerson.yaw = 0
-- The view is heading into the turret: the turret follows the look and the cockpit HUD
-- shows from the start of the flight.
FirstPerson.seatWanted = false
-- Camera progress from the overhead pose (0) to the turret eye (1).
FirstPerson.seatBlend = 0
-- The last frame was drawn from inside the turret.
FirstPerson.inFirstPerson = false
-- The turret's own aim, which a flight out of the seat turns back from.
FirstPerson.aim = 0
-- Where the reticle sits this frame in viewport pixels and how many pixels one of its
-- model units spans, while seated and aiming.
FirstPerson.reticle = nil :: { position: Vector2, unit: number }?

local function wrap(angle: number): number
	return Driving.angleDelta(0, angle)
end

-- Entering starts from the turret's current aim so the view never snaps.
function FirstPerson.toggle(aim: number)
	FirstPerson.enabled = not FirstPerson.enabled
	if FirstPerson.enabled then
		FirstPerson.yaw = wrap(aim)
	end
end

-- Positive mouse pixels or stick X turn to the right, which lowers yaw.
function FirstPerson.turn(pixels: number, stickX: number, dt: number)
	local turn = pixels * settings.mouseRadiansPerPixel
		+ stickX * settings.stickTurnRadiansPerSecond * dt
	FirstPerson.yaw = wrap(FirstPerson.yaw - turn)
end

-- Rotate screen-style movement (world -Z forward, +X right, as the overhead camera
-- reads it) into the world for a view facing `yaw` (`view_relative_move`). The overhead
-- camera faces yaw = π, where this is the identity. Capped at unit length, so a rotated
-- keyboard diagonal never drives faster than a straight one.
function FirstPerson.viewRelativeMove(move: Vector2, yaw: number): Vector2
	local sin, cos = math.sin(yaw), math.cos(yaw)
	local scale = 1 / math.max(move.Magnitude, 1)
	return Vector2.new(
		(-move.X * cos - move.Y * sin) * scale,
		(move.X * sin - move.Y * cos) * scale
	)
end

-- Forward input drives where the turret looks; strafing input heads to its sides.
function FirstPerson.steer(move: Vector2): Vector2
	if not FirstPerson.enabled then
		return move
	end
	return FirstPerson.viewRelativeMove(move, FirstPerson.yaw)
end

-- Clockwise screen angle of a world bearing, with the view's heading straight up.
function FirstPerson.screenAngle(bearing: number): number
	return Driving.angleDelta(bearing, FirstPerson.yaw)
end

local function easeInOut(t: number): number
	if t < 0.5 then
		return 4 * t * t * t
	end
	return 1 - (-2 * t + 2) ^ 3 / 2
end

-- How far along the line from the overhead pose to the eye the camera is at a blend.
function FirstPerson.seatFlight(blend: number): number
	return easeInOut(blend)
end

-- How far the camera has turned from the overhead gaze to the turret's heading.
function FirstPerson.seatTurn(blend: number): number
	local start = settings.transitionTurnStart
	return easeInOut(math.clamp((blend - start) / (1 - start), 0, 1))
end

return FirstPerson
