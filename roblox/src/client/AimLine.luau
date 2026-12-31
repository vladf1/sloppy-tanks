--!strict
-- Touch replaces the pointer with the visible path in presentation/aim_line.rs.
-- Flat boxes approximate models.rs's ink and outline. Reuse the same adornments
-- as the line grows and shrinks, bounded by MAX_MARKS and the round's bounces.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Relief = require(Shared.Relief)
local TouchAim = require(Shared.TouchAim)

local M = Config.M
local MAX_MARKS = 60
local SPACING, MARCH_SPEED = 1.2, 2.2
local REACH, TANK_REACH, FADE = 26, 70, 7
local MUZZLE_FADE, BOUNCE_GAP, END_GAP = 1.2, 0.8, 0.7
local RELOADING = 0.3
local BRACKET_MARGIN, BRACKET_OPEN, BRACKET_CLOSE_SECONDS = 0.35, 1.6, 0.18
local PALE = Color3.fromRGB(255, 249, 218)
local HOT = Color3.fromRGB(255, 90, 46)
local OUTLINE = Color3.fromRGB(8, 22, 38)
local AIM_OUTLINE = 0.07

local AimLine = {}
-- Studio can omit AlwaysOnTop adornments from a capture. Scale the aiming
-- plane about the eye, preserving every projected point while bringing it
-- clear of roofs. Separate ink from outline to avoid coplanar flicker.
AimLine.DEPTH = 0.25
local THICKNESS = 0.005
local INK_LIFT = Vector3.yAxis * (THICKNESS * 1.1)
local LEFT_TURN = CFrame.Angles(0, 0.56, 0)
local RIGHT_TURN = CFrame.Angles(0, -0.56, 0)

type Mark = {
	outline: BoxHandleAdornment,
	ink: BoxHandleAdornment,
	width: number,
	depth: number,
	unit: number,
	tint: Color3?,
	opacity: number,
}
local pool: { Mark } = {}
local used = 0
local bracketed: Model? = nil
local closed = 0
local march = 0
local anchor: BasePart
local unit = M
local tint = PALE

local function newBox(): BoxHandleAdornment
	local box = Instance.new("BoxHandleAdornment")
	box.Adornee = anchor
	box.AdornCullingMode = Enum.AdornCullingMode.Never
	box.Parent = anchor
	return box
end

local function mark(pose: CFrame, width: number, depth: number, opacity: number)
	used += 1
	local slot = pool[used]
	if not slot then
		slot = { outline = newBox(), ink = newBox(), width = 0, depth = 0, unit = 0, opacity = -1 }
		slot.outline.Color3 = OUTLINE
		pool[used] = slot
	end
	local outline, ink = slot.outline, slot.ink
	-- The path is reckoned on the rules' plane and drawn lying on the ground.
	if Relief.active then
		pose = Relief.frame(pose.X, pose.Z, pose.Rotation, 0)
	end
	local at = pose.Rotation + pose.Position * AimLine.DEPTH
	outline.CFrame = at
	ink.CFrame = at + INK_LIFT
	-- A marching chevron usually changes only its pose. A shorter path can
	-- reuse the same pair for a bounce, a stop or a target corner.
	if slot.width ~= width or slot.depth ~= depth or slot.unit ~= unit then
		slot.width, slot.depth, slot.unit = width, depth, unit
		outline.Size = Vector3.new(
			(width + 2 * AIM_OUTLINE) * unit * AimLine.DEPTH,
			THICKNESS,
			(depth + 2 * AIM_OUTLINE) * unit * AimLine.DEPTH
		)
		ink.Size =
			Vector3.new(width * unit * AimLine.DEPTH, THICKNESS, depth * unit * AimLine.DEPTH)
	end
	if slot.tint ~= tint then
		slot.tint = tint
		ink.Color3 = tint
	end
	if slot.opacity ~= opacity then
		slot.opacity = opacity
		outline.Transparency = 1 - opacity
		ink.Transparency = 1 - opacity
	end
end

local function brackets(target: Model?, hot: boolean, dt: number)
	if target ~= bracketed then
		bracketed = target
		closed = 0
	end
	local hull = target and target.PrimaryPart
	if not hull then
		return
	end
	closed = math.min(1, closed + dt / BRACKET_CLOSE_SECONDS)
	local extra = (BRACKET_MARGIN + BRACKET_OPEN * (1 - closed) ^ 2) * M
	local halfX, halfZ = hull.Size.X / 2 + extra, hull.Size.Z / 2 + extra
	local opacity = closed * (if hot then 1 else 0.65)
	local pose = CFrame.new(hull.Position.X, 0, hull.Position.Z)
		* CFrame.Angles(0, Driving.headingOf(hull.CFrame), 0)
	for sx = -1, 1, 2 do
		for sz = -1, 1, 2 do
			local corner = pose * CFrame.new(sx * halfX, 0, sz * halfZ)
			mark(corner * CFrame.new(-sx * 0.5 * unit, 0, -sz * 0.12 * unit), 1, 0.24, opacity)
			mark(corner * CFrame.new(-sx * 0.12 * unit, 0, -sz * 0.5 * unit), 0.24, 1, opacity)
		end
	end
end

local function smooth(x: number): number
	local t = math.clamp(x, 0, 1)
	return t * t * (3 - 2 * t)
end

local function reloadOpacity(charge: number, shown: number, at: number, spacing: number): number
	return if charge >= 1
		then 1
		else RELOADING + (1 - RELOADING) * smooth((charge * shown - at) / spacing + 0.5)
end

local function draw(path: TouchAim.Path, charge: number, dt: number)
	local total = 0
	for _, leg in path.legs do
		total += leg.length
	end
	local shown = math.min(total, unit * (if path.hitTank then TANK_REACH else REACH))
	local spacing = SPACING * unit
	local fade = shown < total or not path.stopped
	local function opacity(at: number): number
		local lit = reloadOpacity(charge, shown, at, spacing)
		local tail = if fade then smooth((shown - at) / (FADE * unit)) else 1
		return lit * tail * smooth(at / (MUZZLE_FADE * unit))
	end
	march = (march + dt * MARCH_SPEED / SPACING) % 1
	local left = CFrame.new(-0.18 * unit, 0, 0)
	local right = CFrame.new(0.18 * unit, 0, 0)
	local at = march * spacing
	local start = 0
	for index, leg in path.legs do
		local finish = start + leg.length
		local origin = CFrame.new(leg.start.X, 0, leg.start.Z)
			* CFrame.Angles(0, math.atan2(leg.direction.X, leg.direction.Z), 0)
		while at < math.min(finish, shown - END_GAP * unit, MAX_MARKS * spacing) do
			if
				(index == 1 or at - start > BOUNCE_GAP * unit)
				and (not leg.bounce or finish - at > BOUNCE_GAP * unit)
			then
				local center = origin * CFrame.new(0, 0, at - start)
				local ink = opacity(at)
				mark(center * left * LEFT_TURN, 0.22, 0.69, ink)
				mark(center * right * RIGHT_TURN, 0.22, 0.69, ink)
			end
			at += spacing
		end
		if finish > shown then
			break
		end
		local tip = origin * CFrame.new(0, 0, leg.length)
		if leg.bounce then
			mark(
				CFrame.new(tip.Position) * CFrame.Angles(0, math.pi / 4, 0),
				0.425,
				0.425,
				opacity(finish)
			)
		elseif path.stopped and not path.hot then
			-- The stop bar must survive the chevrons' muzzle fade even at zero range.
			mark(tip, 1.24, 0.2, reloadOpacity(charge, shown, finish, spacing))
		end
		start = finish
	end
	brackets(path.target, path.hot, dt)
end

function AimLine.update(
	part: BasePart,
	path: TouchAim.Path?,
	scale: number,
	charge: number,
	dt: number
)
	local previous = used
	used = 0
	if path then
		anchor = part
		local eye = workspace.CurrentCamera.CFrame.Position
		anchor.CFrame =
			CFrame.new(eye:Lerp(Vector3.yAxis * Config.Camera.reticleHeight, AimLine.DEPTH))
		unit = scale * M
		tint = if path.hot then HOT else PALE
		draw(path, charge, dt)
	else
		bracketed = nil
	end
	for i = previous + 1, used do
		pool[i].outline.Visible = true
		pool[i].ink.Visible = true
	end
	for i = used + 1, previous do
		pool[i].outline.Visible = false
		pool[i].ink.Visible = false
	end
end

return AimLine
