--!strict
-- The corner controls in crates/desktop/src/touch.rs and the two sticks in input.rs.
-- Coordinates are points in the device-safe area, shared by drawing and hit testing.
local stick = require(script.Parent.GameData).stick

local TouchInput = {}

local PHONE_SCREEN_SIDE = 600
local FIRE_AIM = 0.35
local FIRE_CANCEL = 0.25
local FIRE_HOLD = 0.22
local FIRE_WINDOW = 0.2

function TouchInput.phone(size: Vector2): boolean
	return math.min(size.X, size.Y) < PHONE_SCREEN_SIDE
end

-- PhoneBar, preserving the corner Roblox reserves for its menu. Split the
-- zoom and pause keys in portrait below that corner. A short landscape
-- screen keeps them together and shifts the score left to make room.
local PHONE_SCORE = 168
local PHONE_TOOLS = 95
local PHONE_ZOOM = 88
local TOOL_GAP = 9
local MENU_WIDTH = 110

function TouchInput.phoneBar(size: Vector2)
	local split = size.X < size.Y or size.X < 440
	local top = if split then 56 else 6
	local toolRight = size.X - 6
	local zoomRight = if split then 8 + PHONE_ZOOM else toolRight - PHONE_TOOLS - TOOL_GAP
	local left = if split then zoomRight + TOOL_GAP else MENU_WIDTH
	local right = if split
		then toolRight - PHONE_TOOLS - TOOL_GAP
		else zoomRight - PHONE_ZOOM - TOOL_GAP
	local half = math.max(0, math.min(PHONE_SCORE, right - left)) / 2
	local center = math.clamp(size.X / 2, left + half, math.max(left + half, right - half))
	return {
		top = top,
		toolRight = toolRight,
		zoomRight = zoomRight,
		score = center,
		scoreWidth = half * 2,
		scale = half * 2 / PHONE_SCORE,
	}
end

local function thumbKey(center: Vector2, reach: number, angle: number): Vector2
	local turn = math.rad(angle)
	return center - Vector2.new(math.sin(turn), math.cos(turn)) * reach
end

function TouchInput.layout(size: Vector2)
	local phone = TouchInput.phone(size)
	local side = if phone then 12 else 24
	local bottom = if phone then 12 else 28
	local radius = if phone then 75 else 88
	local drive = Vector2.new(side + radius, size.Y - bottom - radius)
	local fire = Vector2.new(size.X - drive.X, drive.Y)
	local mine = if phone then thumbKey(fire, 110, 117) else fire - Vector2.new(92, 92)
	-- In a very narrow upright device-safe area the mine would fall inside the
	-- drive stick. Mirror the ammo key above the drive stick instead.
	if phone and mine.X - 26 < drive.X + radius then
		mine = thumbKey(drive, 116, -15)
	end
	return {
		size = size,
		phone = phone,
		drive = drive,
		fire = fire,
		mine = mine,
		ammo = thumbKey(fire, 116, 15),
		radius = radius,
		ring = radius - (if phone then 14 else 18),
	}
end

export type Layout = typeof(TouchInput.layout(Vector2.zero))

function TouchInput.hit(layout: Layout, point: Vector2): string
	local offset = point - layout.drive
	if math.max(math.abs(offset.X), math.abs(offset.Y)) <= layout.radius then
		return "drive"
	elseif (point - layout.fire).Magnitude <= layout.radius then
		return "fire"
	else
		return "arena"
	end
end

export type Finger = {
	origin: Vector2,
	offset: Vector2,
	cockpitX: number?,
	stage: "pressed" | "holding" | "aiming" | "cancelled",
	since: number,
}

export type Shot = { expires: number, knob: Vector2? }

function TouchInput.move(finger: Finger, at: Vector2)
	-- Roblox Cockpit: use the actual landing point for horizontal travel.
	-- A thumb near the rim can hold FIRE without turning the camera.
	if finger.cockpitX then
		finger.offset = Vector2.new(at.X - finger.cockpitX, 0)
		return
	end
	finger.offset = at - finger.origin
	local push = finger.offset.Magnitude / stick.radius
	if push >= FIRE_AIM then
		finger.stage = "aiming"
	elseif finger.stage == "aiming" and push < FIRE_CANCEL then
		finger.stage = "cancelled"
	end
end

function TouchInput.begin(center: Vector2, at: Vector2, now: number, cockpitFire: boolean?): Finger
	local delta = at - center
	local shift = stick.anchorShift
	local finger: Finger = {
		origin = center
			+ Vector2.new(math.clamp(delta.X, -shift, shift), math.clamp(delta.Y, -shift, shift)),
		offset = Vector2.zero,
		cockpitX = if cockpitFire then at.X else nil,
		stage = "pressed",
		since = now,
	}
	TouchInput.move(finger, at)
	return finger
end

-- input.rs stick_push: the dead zone takes no speed out of a full push.
function TouchInput.drive(finger: Finger): Vector2
	local offset = finger.offset
	local distance = offset.Magnitude / stick.radius
	if distance <= stick.deadZone then
		return Vector2.zero
	end
	return offset.Unit * ((math.min(1, distance) - stick.deadZone) / (1 - stick.deadZone))
end

function TouchInput.knob(finger: Finger, fire: boolean): Vector2
	if
		fire
		and not finger.cockpitX
		and (finger.stage == "pressed" or finger.stage == "holding")
	then
		return Vector2.zero
	end
	local offset = finger.offset
	return if offset.Magnitude > stick.radius then offset.Unit * stick.radius else offset
end

-- A drag releases a shot along its last direction. Returning to the centre
-- cancels it. Lifting a hold stops firing immediately.
function TouchInput.lift(finger: Finger, now: number): Shot?
	if finger.stage == "pressed" or finger.stage == "aiming" then
		return {
			expires = now + FIRE_WINDOW,
			knob = if finger.stage == "aiming" then finger.offset else nil,
		}
	end
	return nil
end

function TouchInput.fire(
	finger: Finger?,
	shot: Shot?,
	now: number,
	firstPerson: boolean
): (boolean, Vector2?)
	if finger then
		if finger.stage == "pressed" and (firstPerson or now - finger.since >= FIRE_HOLD) then
			finger.stage = "holding"
		end
		return firstPerson or finger.stage == "holding",
			if finger.stage == "aiming" then finger.offset else nil
	end
	if shot and now < shot.expires then
		return true, shot.knob
	end
	return false, nil
end

return TouchInput
