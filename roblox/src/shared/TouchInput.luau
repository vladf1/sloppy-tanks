--!strict
-- The corner controls in crates/desktop/src/touch.rs and the two sticks in input.rs.
-- Coordinates are points in the device-safe area, shared by drawing and hit testing.
local stick = require(script.Parent.GameData).stick

local TouchInput = {}
TouchInput.labelSize = Vector2.new(76, 20)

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
local MENU_WIDTH = 110

-- With the score below Roblox's menu and the sight close beneath it, one
-- line between the two raised thumb keys must hold the mission and notice.
local function compactFeedback(size: Vector2): boolean
	return size.X < 410 and size.Y < 420
end

function TouchInput.phoneBar(size: Vector2)
	-- On a 416 × 320 viewport the lower row would cover the ammo key.
	-- Tighten the gaps before giving the score less than 100 points.
	local split = size.X < size.Y or size.X < 410
	local gap = if not split and size.X < 440 then 5 else 9
	local top = if split then 56 else 6
	local toolRight = size.X - 6
	local zoomRight = if split then 8 + PHONE_ZOOM else toolRight - PHONE_TOOLS - gap
	local left = if split then zoomRight + gap else MENU_WIDTH
	local right = if split then toolRight - PHONE_TOOLS - gap else zoomRight - PHONE_ZOOM - gap
	local half = math.max(0, math.min(PHONE_SCORE, right - left)) / 2
	local center = math.clamp(size.X / 2, left + half, math.max(left + half, right - half))
	local compact = compactFeedback(size)
	return {
		top = top,
		compact = compact,
		coachLeft = if compact then 64 else 12,
		noticeLeft = if compact then math.min(230, size.X - 140) else 230,
		noticeRight = size.X - (if compact then 62 else 8),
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
	local ring = radius - (if phone then 14 else 18)
	local drive = Vector2.new(side + radius, size.Y - bottom - radius)
	local fire = Vector2.new(size.X - drive.X, drive.Y)
	local mine = if phone then thumbKey(fire, 110, 117) else fire - Vector2.new(92, 92)
	-- On narrow screens the Cockpit hull readout sits between the thumb
	-- keys. On short ones swing ammo lower to clear the feed and tools.
	local short = size.Y <= 350 or compactFeedback(size)
	local ammo = if short
		then thumbKey(fire, 108, -31)
		elseif size.X < 444 then thumbKey(fire, 116, -18)
		else thumbKey(fire, 116, 15)
	-- If the mine would fall inside DRIVE, move it above that stick.
	if phone and mine.X - 26 < drive.X + radius then
		mine = thumbKey(drive, 116, if short then 28 else 18)
	end
	return {
		size = size,
		phone = phone,
		drive = drive,
		fire = fire,
		mine = mine,
		ammo = ammo,
		radius = radius,
		ring = ring,
		labelOffset = Vector2.new(0, if phone then ring else 84),
	}
end

export type Layout = typeof(TouchInput.layout(Vector2.zero))

-- The FIRE label sits at the rim. Measure a drag from the landing point
-- there, or pressing the word itself aims straight down before the thumb moves.
function TouchInput.hit(layout: Layout, point: Vector2): (string, Vector2?)
	local offset = point - layout.drive
	if math.max(math.abs(offset.X), math.abs(offset.Y)) <= layout.radius then
		return "drive", nil
	end
	local fire = point - layout.fire
	local label = fire - layout.labelOffset
	local half = TouchInput.labelSize / 2
	if math.abs(label.X) <= half.X and math.abs(label.Y) <= half.Y then
		return "fire", point
	elseif fire.Magnitude <= layout.radius then
		return "fire", nil
	else
		return "arena", nil
	end
end

export type Finger = {
	origin: Vector2,
	dragOrigin: Vector2?,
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
	finger.offset = at - (finger.dragOrigin or finger.origin)
	local push = finger.offset.Magnitude / stick.radius
	if push >= FIRE_AIM then
		finger.stage = "aiming"
	elseif finger.stage == "aiming" and push < FIRE_CANCEL then
		finger.stage = "cancelled"
	end
end

function TouchInput.begin(
	center: Vector2,
	at: Vector2,
	now: number,
	cockpitFire: boolean?,
	dragOrigin: Vector2?
): Finger
	local delta = at - center
	local shift = stick.anchorShift
	local finger: Finger = {
		origin = center
			+ Vector2.new(math.clamp(delta.X, -shift, shift), math.clamp(delta.Y, -shift, shift)),
		dragOrigin = dragOrigin,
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
