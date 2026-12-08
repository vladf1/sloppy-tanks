--!strict
-- What a broken panel throws (the original's chips, crates/render's effects
-- `structure_chips`): splintered boards and studs, flakes of plaster and, from a window,
-- shards of glass, flung out of the hole away from the blow, tumbling down onto the
-- ground, where they lie a while and sink away. Drawn by the client alone: nothing meets
-- them but the ground and each other.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Config = require(ReplicatedStorage:WaitForChild("Shared").Config)

local M = Config.M

local Chips = {}

-- Per shatter: about three chips a metre of the broken part, four to nine
-- (clamp(round(size * 3), 4, 9)).
local PER_METRE = 3
local FEWEST, MOST = 4, 9
-- How hard they fly (m/s): out of the hole away from the blow, and up.
local THROW_OUT = { 2.2, 5.0 }
local THROW_UP = { 1.5, 4.0 }
local SPIN = 9
-- How long a chip lies (s) before it sinks away over FADE seconds.
local LIE, LIE_SPREAD = 16, 8
local FADE = 1
-- The most chips lying at once: the oldest go first.
local MOST_LYING = 220
-- A chip still after this long rests for good (anchored: no more physics).
local SETTLE_AFTER = 2.5

-- Kinds of chip: a board (siding, a stud), a flake of plaster, a shard of glass, a brick.
type Kind = { size: { Vector3 }, color: Color3?, material: Enum.Material, transparency: number? }
local PLASTER = Color3.fromRGB(0xb9, 0xab, 0x95)
local STUD = Color3.fromRGB(0xa8, 0x82, 0x55)
local BOARD: Kind = {
	size = {
		Vector3.new(0.7, 0.03, 0.16),
		Vector3.new(1.0, 0.03, 0.14),
		Vector3.new(0.45, 0.04, 0.12),
	},
	material = Enum.Material.WoodPlanks,
}
local STUD_KIND: Kind = {
	size = { Vector3.new(0.8, 0.05, 0.09), Vector3.new(0.5, 0.05, 0.09) },
	color = STUD,
	material = Enum.Material.Wood,
}
local FLAKE: Kind = {
	size = {
		Vector3.new(0.22, 0.03, 0.18),
		Vector3.new(0.3, 0.03, 0.2),
		Vector3.new(0.16, 0.03, 0.14),
	},
	color = PLASTER,
	material = Enum.Material.Plaster,
}
local SHARD: Kind = {
	size = { Vector3.new(0.18, 0.012, 0.12), Vector3.new(0.12, 0.012, 0.1) },
	color = Color3.fromRGB(0xc8, 0xdc, 0xe6),
	material = Enum.Material.Glass,
	transparency = 0.35,
}
local BRICK: Kind = {
	size = { Vector3.new(0.22, 0.07, 0.11), Vector3.new(0.12, 0.07, 0.1) },
	color = Color3.fromRGB(0x9a, 0x4b, 0x36),
	material = Enum.Material.Brick,
}

type Chip = { part: BasePart, born: number, lies: number, settled: boolean, still: number }

local lying: { Chip } = {}
local folder: Folder? = nil
local clock = 0

local function holder(): Folder
	if folder and folder.Parent then
		return folder
	end
	local made = Instance.new("Folder")
	made.Name = "Chips"
	made.Parent = workspace
	folder = made
	return made
end

local function fade(chip: Chip)
	local part = chip.part
	if not part.Parent then
		return
	end
	part.Anchored = true
	part.CanCollide = false
	TweenService
		:Create(part, TweenInfo.new(FADE, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Transparency = 1,
			CFrame = part.CFrame - Vector3.new(0, 0.1 * M, 0),
		})
		:Play()
	task.delay(FADE, function()
		part:Destroy()
	end)
end

local function pick<T>(list: { T }): T
	return list[math.random(1, #list)]
end

local function range(span: { number }): number
	return span[1] + math.random() * (span[2] - span[1])
end

export type Shatter = {
	position: Vector3,
	from: Vector3?,
	-- The broken part's size (m).
	size: number,
	color: Color3?,
	glass: boolean?,
	brick: boolean?,
}

-- Throws the chips of one shatter.
function Chips.shatter(event: Shatter)
	local count = math.clamp(math.round(event.size * PER_METRE), FEWEST, MOST)
	local at = event.position
	local away = if event.from then (at - event.from) * Vector3.new(1, 0, 1) else Vector3.zero
	away = if away.Magnitude > 1e-3 then away.Unit else Vector3.new(1, 0, 0)
	local paint = event.color or Color3.fromRGB(0xd8, 0xcf, 0xbd)
	local parent = holder()
	for i = 1, count do
		local kind = if event.glass
			then SHARD
			elseif event.brick then BRICK
			elseif i % 4 == 0 then FLAKE
			elseif i % 4 == 3 then STUD_KIND
			else BOARD
		local part = Instance.new("Part")
		part.Size = pick(kind.size) * M
		part.Color = kind.color or paint
		part.Material = kind.material
		part.Transparency = kind.transparency or 0
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = part.Size.Magnitude > 0.5 * M
		part.CollisionGroup = "Debris"
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
		-- Out of the hole across its face, fanned about the way the blow drove.
		local sideways = Vector3.new(-away.Z, 0, away.X) * (math.random() - 0.5) * 1.6
		local direction = (away + sideways).Unit
		local spread = Vector3.new(math.random() - 0.5, math.random() - 0.3, math.random() - 0.5)
			* 0.5
			* M
		part.CFrame = CFrame.new(at + spread)
			* CFrame.Angles(math.random() * 6.28, math.random() * 6.28, math.random() * 6.28)
		part.AssemblyLinearVelocity = (
			direction * range(THROW_OUT) + Vector3.new(0, range(THROW_UP), 0)
		) * M
		part.AssemblyAngularVelocity = Vector3.new(
			math.random() - 0.5,
			math.random() - 0.5,
			math.random() - 0.5
		) * 2 * SPIN
		part.Parent = parent
		table.insert(lying, {
			part = part,
			born = clock,
			lies = LIE + LIE_SPREAD * math.random(),
			settled = false,
			still = 0,
		})
	end
	-- The oldest go when too many lie.
	while #lying > MOST_LYING do
		fade(table.remove(lying, 1) :: Chip)
	end
end

local function step(dt: number)
	clock += dt
	local kept = 0
	for _, chip in lying do
		local part = chip.part
		if not part.Parent then
			continue
		end
		local age = clock - chip.born
		if age >= chip.lies then
			fade(chip)
			continue
		end
		if not chip.settled and age > 0.4 then
			if part.AssemblyLinearVelocity.Magnitude < 0.15 * M then
				chip.still += dt
			else
				chip.still = 0
			end
			if chip.still > 0.3 or age > SETTLE_AFTER + 4 then
				chip.settled = true
				part.Anchored = true
			end
		end
		kept += 1
		lying[kept] = chip
	end
	for i = #lying, kept + 1, -1 do
		lying[i] = nil
	end
end

RunService.Heartbeat:Connect(step)

return Chips
