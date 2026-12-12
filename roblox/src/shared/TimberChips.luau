--!strict
-- Timber splinters as in effects/wood_chips.rs. Unlike the heavy member
-- behind them, these touch only the ground and never change a match.
local Config = require(script.Parent.Config)
local M = Config.M
local TimberChips = {}

type Roll = () -> number
export type Event = {
	position: Vector3,
	from: Vector3?,
	color: Color3?,
	size: number,
	face: boolean?,
}
export type Chip = {
	position: Vector3,
	rotation: CFrame,
	size: Vector3,
	color: Color3,
	board: boolean,
	velocity: Vector3,
	axis: Vector3,
	spin: number,
	contacts: number,
	lean: number,
	settling: number,
	start: CFrame?,
	finish: CFrame?,
}

-- Length, width and thickness, each its minimum and random span (m).
local LONG = { 0.45, 0.3, 0.045, 0.03, 0.022, 0.012 }
local OFFCUT = { 0.25, 0.45, 0.08, 0.06, 0.025, 0.012 }
local BOARD = { 0.5, 0.5, 0.1, 0.06, 0.035, 0.015 }
local SLIVER = { 0.22, 0.3, 0.035, 0.035, 0.018, 0.012 }
local SHARD = { 0.2, 0.25, 0.05, 0.06, 0.02, 0.015 }
local CHIP = { 0.08, 0.08, 0.03, 0.03, 0.012, 0.01 }
local PALE, WARM = Color3.fromHex("e2c596"), Color3.fromHex("d2ad78")
local PLANK = Color3.fromHex("b47a49")
local GRAVITY = Vector3.new(0, 9.8 * M, 0)
TimberChips.CLEARANCE = 0.03 * M
TimberChips.SHRINK = 0.8
local SETTLE_SECONDS = 0.16
local STOPPED = 0.02 * M
local MAX_STEP = 0.05
local TAU = math.pi * 2

function TimberChips.count(event: Event, roll: Roll): number
	return if event.face
		then 10 + math.floor(roll() * 7)
		else math.clamp(math.round(event.size * 7), 8, 22)
end

local function cut(face: boolean, index: number, roll: Roll): { number }
	if face then
		if index <= 2 then
			return LONG
		elseif index == 3 then
			return OFFCUT
		end
	elseif index <= 2 then
		return if index == 1 then OFFCUT else BOARD
	end
	local n = roll()
	if n < (if face then 0.35 else 0.45) then
		return SLIVER
	end
	return if n < (if face then 0.6 else 0.8) then SHARD else CHIP
end

-- A single tinted wedge stands in for the web mesh with separate bare
-- ends. Split wood is pale, while most chips retain the struck beam's hue.
local function shade(wood: Color3, face: boolean, roll: Roll): Color3
	local n = roll()
	local light = 0.85 + roll() * 0.25
	if n < (if face then 0.15 else 0.12) then
		wood = PALE:Lerp(WARM, roll())
	elseif n >= (if face then 0.9 else 0.85) then
		light *= 0.8
	end
	return Color3.new(wood.R * light, wood.G * light, wood.B * light)
end

local function heading(yaw: number): Vector3
	return Vector3.new(math.cos(yaw), 0, math.sin(yaw))
end

local function unit(roll: Roll): Vector3
	local y = roll() * 2 - 1
	return heading(roll() * TAU) * math.sqrt(1 - y * y) + Vector3.yAxis * y
end

-- splinter_face: two long slivers and an offcut peel off a fallen beam.
-- shatter: the post or a knocked-out plank sheds pieces along the blow.
function TimberChips.make(event: Event, index: number, roll: Roll): Chip
	local face = event.face == true
	local along = if event.from then event.position - event.from else Vector3.zero
	if face then
		along = -along
	end
	local yaw = if math.abs(along.X) + math.abs(along.Z) > 1e-6
		then math.atan2(along.Z, along.X)
		else roll() * TAU
	local position, velocity: Vector3
	if face then
		local angle = if roll() < 0.22
			then (if roll() < 0.5 then -1 else 1) * (1.05 + roll() * 0.4)
			else (roll() - 0.5) * 1.22
		local elevation = 0.15 + roll() * 0.75
		local speed = 1 + roll() ^ 2 * 4
		local offset = heading(yaw) * 0.06 + heading(yaw + math.pi / 2) * (roll() - 0.5) * 0.3
		position = event.position + (offset + Vector3.yAxis * (roll() - 0.5) * 0.18) * M
		velocity = heading(yaw + angle) * speed * math.cos(elevation)
			+ Vector3.yAxis * speed * math.sin(elevation)
	else
		local spread = heading(roll() * TAU) * event.size * 0.45 * roll()
		local height = math.max(0.1, event.position.Y / M + (roll() - 0.5) * event.size * 0.4)
		position = Vector3.new(event.position.X, height * M, event.position.Z) + spread * M
		velocity = heading(yaw + (roll() - 0.5) * 1.6) * (1.5 + roll() * 4.5)
			+ Vector3.yAxis * (0.8 + roll() * 3.2)
	end
	local shape = cut(face, index, roll)
	local length = shape[1] + shape[2] * roll()
	return {
		position = position,
		velocity = velocity * M,
		size = Vector3.new(length, shape[5] + shape[6] * roll(), shape[3] + shape[4] * roll()) * M,
		color = shade(event.color or PLANK, face, roll),
		board = shape == OFFCUT,
		rotation = CFrame.fromAxisAngle(unit(roll), roll() * TAU),
		axis = unit(roll),
		spin = (8 + 17 * roll()) / (1 + 3 * length),
		contacts = 0,
		lean = (roll() - 0.5) * 0.28,
		settling = 0,
	}
end

local function floorHeight(chip: Chip): number
	local r, s = chip.rotation, chip.size
	local extent = math.abs(r.RightVector.Y) * s.X
		+ math.abs(r.UpVector.Y) * s.Y
		+ math.abs(r.LookVector.Y) * s.Z
	return TimberChips.CLEARANCE + 0.5 * extent
end

-- Return true once the chip is still. The centre follows the lower corner
-- throughout the tumble and ease onto its broad face, never sinking below it.
function TimberChips.step(chip: Chip, dt: number, roll: Roll): boolean
	local step = math.min(MAX_STEP, dt)
	local p, v = chip.position, chip.velocity
	if chip.start and chip.finish then
		local t = math.min(1, chip.settling + dt / SETTLE_SECONDS)
		chip.settling = t
		chip.rotation = chip.start:Lerp(chip.finish, t * t * (3 - 2 * t))
		p += v * step
		chip.velocity = v * math.exp(-7 * step)
		chip.position = Vector3.new(p.X, floorHeight(chip), p.Z)
		return t == 1 and chip.velocity.Magnitude < STOPPED
	end
	v -= GRAVITY * step
	p += v * step
	chip.rotation = CFrame.fromAxisAngle(chip.axis, chip.spin * step) * chip.rotation
	local floor = floorHeight(chip)
	if p.Y < floor and v.Y < 0 then
		p = Vector3.new(p.X, floor, p.Z)
		chip.contacts += 1
		local bounce = -v.Y * 0.25
		local settle = bounce < 0.9 * M or chip.contacts >= 3
		v = Vector3.new(v.X * 0.55, if settle then 0 else bounce, v.Z * 0.55)
		if settle then
			local grain = chip.rotation.RightVector
			local rollOver = if chip.rotation.UpVector.Y < 0 then math.pi else 0
			chip.start = chip.rotation
			chip.finish = CFrame.Angles(0, math.atan2(-grain.Z, grain.X), 0)
				* CFrame.Angles(rollOver + chip.lean, 0, 0)
		else
			chip.spin *= 0.55
			local axis = chip.axis + unit(roll)
			chip.axis = if axis.Magnitude > 1e-6 then axis.Unit else Vector3.yAxis
		end
	end
	chip.position, chip.velocity = p, v
	return false
end

return TimberChips
