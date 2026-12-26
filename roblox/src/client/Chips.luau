--!strict
-- What a broken panel throws (the original's chips, crates/render's effects
-- `structure_chips`): splintered boards and studs, flakes of plaster and, from a window,
-- shards of glass, flung out of the hole away from the blow, tumbling down onto the
-- ground, where they lie a while and sink away. Drawn by the client alone: nothing meets
-- them but the ground and each other.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local PerfTier = require(Shared.PerfTier)
local TimberChips = require(Shared.TimberChips)
local Relief = require(Shared.Relief)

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
-- The base chip budget (scaled by PerfTier.current().maxChips).
local BASE_MAX_CHIPS = 220
-- A chip still after this long rests for good (anchored: no more physics).
local SETTLE_AFTER = 2.5
-- A chip resting with its long axis steeper than this (the sine of its slope) is on
-- end; it is knocked over at NUDGE_SPIN (rad/s), up to NUDGES times, before it anchors.
local ON_END = 0.7
local NUDGE_SPIN = 6
local NUDGES = 2
-- How far below a resting chip (m) to look for what it lies on.
local RUBBLE_PROBE = 0.5

-- Kinds of chip: a board (siding, a stud), a flake of plaster, a shard of glass, a brick.
type Kind = { size: { Vector3 }, color: Color3?, material: Enum.Material, transparency: number? }
local PLASTER = Color3.fromRGB(0xb9, 0xab, 0x95)
local STUD = Color3.fromRGB(0xa8, 0x82, 0x55)
-- A board's paint, weathered this far toward bare timber: in the house's fresh cream,
-- they lay round the ruin like new white sticks, and at 0.45 the ruin's pile still
-- read as a fresh lumber stack.
local WEATHERED = 0.6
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

type Chip = {
	wood: TimberChips.Chip?,
	part: BasePart,
	born: number,
	lies: number,
	settled: boolean,
	still: number,
	nudges: number,
}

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
	if chip.wood then
		-- Excess over the budget drops immediately. A naturally expired
		-- chip sinks and shrinks over wood_chips.rs SHRINK seconds.
		if clock - chip.born < chip.lies then
			part:Destroy()
		else
			local shrink = TimberChips.SHRINK
			TweenService:Create(part, TweenInfo.new(shrink, Enum.EasingStyle.Linear), {
				Size = Vector3.one * 0.001,
				CFrame = part.CFrame
					- Vector3.yAxis * (Relief.level(part.Position).Y - TimberChips.CLEARANCE),
			}):Play()
			task.delay(shrink, function()
				part:Destroy()
			end)
		end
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
	cover: string?,
	position: Vector3,
	from: Vector3?,
	-- The broken part's size (m).
	size: number,
	color: Color3?,
	glass: boolean?,
	brick: boolean?,
	-- A sheet breaking up where it lies rather than a hole blown in it.
	lay: boolean?,
}

-- One chip of `kind` (scaled by `scale`), painted `paint` where it has no colour of its
-- own, set flying from `frame` at `velocity` (studs/s), tumbling.
local function throw(kind: Kind, scale: number, paint: Color3, frame: CFrame, velocity: Vector3)
	local part = Instance.new("Part")
	part.Size = pick(kind.size) * scale * M
	part.Color = kind.color or (if kind == BOARD then paint:Lerp(STUD, WEATHERED) else paint)
	part.Material = kind.material
	part.Transparency = kind.transparency or 0
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = PerfTier.current().chipShadows and part.Size.Magnitude > 0.5 * M
	part.CollisionGroup = "Debris"
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.CFrame = frame
	part.AssemblyLinearVelocity = velocity
	part.AssemblyAngularVelocity = Vector3.new(
		math.random() - 0.5,
		math.random() - 0.5,
		math.random() - 0.5
	) * 2 * SPIN
	part.Parent = holder()
	table.insert(lying, {
		part = part,
		born = clock,
		lies = LIE + LIE_SPREAD * math.random(),
		settled = false,
		still = 0,
		nudges = 0,
	})
end

-- The oldest go when too many lie.
local function trim()
	local cap = PerfTier.current().maxChips
	while #lying > cap do
		fade(table.remove(lying, 1) :: Chip)
	end
end

local function turned(): CFrame
	return CFrame.Angles(math.random() * 6.28, math.random() * 6.28, math.random() * 6.28)
end

-- The web game's flying slivers use lighter gravity than the wall itself
-- and meet only the ground. They share the other chips' per-device cap.
local cosmetic = Random.new()
local function roll(): number
	return cosmetic:NextNumber()
end
local WEDGE = CFrame.Angles(0, math.pi / 2, 0)
local function placeWood(part: BasePart, wood: TimberChips.Chip)
	-- The splinters fly over the level plane; they are drawn as high over the ground.
	local pose = Relief.lean(wood.position.X, wood.position.Z) * wood.rotation
	pose += Relief.lift(wood.position)
	part.CFrame = if wood.board then pose else pose * WEDGE
end

function Chips.timber(event: TimberChips.Event)
	if Relief.active then
		event = table.clone(event)
		event.position = Relief.level(event.position)
		event.from = event.from and Relief.level(event.from)
	end
	-- A debris hit carries no direction. As in splinter_face, pick one
	-- face for the whole spray so the long slivers fly off together.
	if event.face and not event.from then
		local yaw = roll() * math.pi * 2
		event = table.clone(event)
		event.from = event.position + Vector3.new(math.cos(yaw), 0, math.sin(yaw))
	end
	local tier = PerfTier.current()
	local count =
		math.max(1, math.round(TimberChips.count(event, roll) * tier.maxChips / BASE_MAX_CHIPS))
	for i = 1, count do
		local wood = TimberChips.make(event, i, roll)
		local part = Instance.new("Part")
		part.Name = "TimberChip"
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Material = Enum.Material.Wood
		part.Color = wood.color
		if wood.board then
			part.Size = wood.size
		else
			part.Shape = Enum.PartType.Wedge
			part.Size = Vector3.new(wood.size.Z, wood.size.Y, wood.size.X)
		end
		part.CastShadow = tier.chipShadows and wood.size.X > 0.5 * M
		placeWood(part, wood)
		part.Parent = holder()
		table.insert(lying, {
			part = part,
			wood = wood,
			born = clock,
			lies = LIE + roll() * LIE_SPREAD,
			settled = false,
			still = 0,
			nudges = 0,
		})
	end
	trim()
end

-- Throws the chips of one shatter.
-- A sheet that breaks up where it lies (`lay`) spreads its pieces over LAY_SPREAD of its
-- size and throws them at LAY_THROW of a blow's speed.
local LAY_SPREAD = 0.6
local LAY_THROW = 0.3

function Chips.shatter(event: Shatter)
	local share = PerfTier.current().maxChips / BASE_MAX_CHIPS
	local count = math.max(
		1,
		math.round(math.clamp(math.round(event.size * PER_METRE), FEWEST, MOST) * share)
	)
	local at = event.position
	local away = if event.from then (at - event.from) * Vector3.new(1, 0, 1) else Vector3.zero
	away = if away.Magnitude > 1e-3 then away.Unit else Vector3.new(1, 0, 0)
	local paint = event.color or Color3.fromRGB(0xd8, 0xcf, 0xbd)
	-- A sheet breaking up where it lies spreads its splinters over its own area and
	-- tosses them gently: thrown from its middle, they fanned out like pick-up sticks.
	local area = if event.lay then event.size * LAY_SPREAD * M else 0.5 * M
	local throwScale = if event.lay then LAY_THROW else 1
	local cargo = event.cover == "Cargo"
	local phase = if cargo then math.random() * math.pi * 2 else 0
	for i = 1, count do
		local kind = if event.glass
			then SHARD
			elseif event.brick then BRICK
			elseif i % 4 == 0 and not event.lay and not cargo then FLAKE
			elseif i % 4 == 3 then STUD_KIND
			else BOARD
		-- Out of the hole across its face, fanned about the way the blow drove.
		local sideways = Vector3.new(-away.Z, 0, away.X) * (math.random() - 0.5) * 1.6
		local direction = (away + sideways).Unit
		if cargo then
			-- All four sides give way together, scattering boards around the pallet.
			local angle = phase + 2 * math.pi * i / count
			direction = Vector3.new(math.cos(angle), 0, math.sin(angle))
		end
		local spread = Vector3.new(
			(math.random() - 0.5) * area,
			(math.random() - 0.3) * 0.5 * M,
			(math.random() - 0.5) * area
		)
		throw(
			kind,
			1,
			paint,
			CFrame.new(at + spread) * turned(),
			(direction * range(THROW_OUT) + Vector3.new(0, range(THROW_UP), 0)) * M * throwScale
		)
	end
	trim()
end

-- A fallen house's floor litter: LITTER pieces, LITTER_SCALE times a chip's size, drop
-- from LITTER_HEIGHT (m) over the floor within LITTER_SPAN of its half width and depth,
-- over LITTER_SPAN_TIME (s) from LITTER_AT, as the roof lands on what is left.
local LITTER = 42
local LITTER_SCALE = 1.7
local LITTER_HEIGHT = { 0.6, 1.8 }
local LITTER_SPAN = 0.92
local LITTER_AT = 0.25
local LITTER_SPAN_TIME = 1.1
-- And LITTER_OUT more thrown out through the walls as they go, from LITTER_OUT_HEIGHT
-- (m) over the floor's edge, outward at LITTER_OUT_THROW and up at LITTER_OUT_UP (m/s):
-- the original's ruin lies ringed with boards and frames, thickest at the front, where
-- every piece stayed inside the walls.
local LITTER_OUT = 18
local LITTER_OUT_HEIGHT = { 0.8, 2.4 }
local LITTER_OUT_THROW = { 1.5, 4.0 }
local LITTER_OUT_UP = { 0.5, 2.5 }
-- The thrown pieces lean this far toward the side the blows came from (a share of a
-- unit direction added to a random one): thrown every way alike, they piled on one
-- flank, where the original's spread widest forward over the porch and path.
local LITTER_OUT_FRONT = 0.9

export type Litter = {
	-- The floor's frame: its centre, turned as the house is.
	frame: CFrame,
	-- The floor's width and depth (studs).
	width: number,
	depth: number,
	color: Color3?,
	-- Where the blows came from.
	from: Vector3?,
	-- The share of a house's litter to throw (an entry's is less).
	share: number?,
}

-- Strews a fallen house's floor with its broken boards, studs and plaster.
function Chips.litter(event: Litter)
	local share = PerfTier.current().maxChips / BASE_MAX_CHIPS * (event.share or 1)
	local litterCount = math.max(4, math.round(LITTER * share))
	local litterOutCount = math.max(2, math.round(LITTER_OUT * share))
	local paint = event.color or Color3.fromRGB(0xd8, 0xcf, 0xbd)
	for i = 1, litterCount do
		-- Few flakes of plaster: pale squares strewn over the ruin read as confetti.
		local kind = if i % 12 == 0 then FLAKE elseif i % 2 == 1 then BOARD else STUD_KIND
		local x = (math.random() - 0.5) * event.width * LITTER_SPAN
		local z = (math.random() - 0.5) * event.depth * LITTER_SPAN
		local y = range(LITTER_HEIGHT) * M
		local at = event.frame * CFrame.new(x, y, z)
		local drift = Vector3.new(math.random() - 0.5, -1.5, math.random() - 0.5) * 1.5 * M
		task.delay(LITTER_AT + LITTER_SPAN_TIME * math.random(), function()
			throw(kind, LITTER_SCALE, paint, CFrame.new(at.Position) * turned(), drift)
			trim()
		end)
	end
	local front = Vector3.zero
	if event.from then
		local toward = event.frame:PointToObjectSpace(event.from) * Vector3.new(1, 0, 1)
		front = if toward.Magnitude > 1e-3 then toward.Unit * LITTER_OUT_FRONT else Vector3.zero
	end
	for i = 1, litterOutCount do
		local kind = if i % 9 == 0 then FLAKE elseif i % 2 == 1 then BOARD else STUD_KIND
		-- A point on the floor's edge, and the way out through it.
		local angle = math.random() * 2 * math.pi
		local way = (Vector3.new(math.cos(angle), 0, math.sin(angle)) + front).Unit
		local dx, dz = way.X, way.Z
		local reach = 0.5 / math.max(math.abs(dx) / event.width, math.abs(dz) / event.depth)
		local at = event.frame * CFrame.new(dx * reach, range(LITTER_OUT_HEIGHT) * M, dz * reach)
		local out = event.frame:VectorToWorldSpace(Vector3.new(dx, 0, dz))
		local velocity = (out * range(LITTER_OUT_THROW) + Vector3.new(0, range(LITTER_OUT_UP), 0))
			* M
		task.delay(LITTER_AT + LITTER_SPAN_TIME * math.random(), function()
			throw(kind, LITTER_SCALE, paint, CFrame.new(at.Position) * turned(), velocity)
			trim()
		end)
	end
end

local resting = RaycastParams.new()
resting.FilterType = Enum.RaycastFilterType.Exclude
resting.RespectCanCollide = true
local restingFolder: Instance? = nil

-- Whether `part` lies on a fallen piece of a building (the "Rubble" group) rather than
-- the ground.
local function onRubble(part: BasePart): boolean
	local h = holder()
	if restingFolder ~= h then
		restingFolder = h
		resting.FilterDescendantsInstances = { h }
	end
	local hit = workspace:Raycast(part.Position, Vector3.new(0, -RUBBLE_PROBE * M, 0), resting)
	return hit ~= nil and hit.Instance.CollisionGroup == "Rubble"
end

local function step(dt: number)
	if #lying == 0 then
		return
	end
	local match = ReplicatedStorage:FindFirstChild("Match")
	if match and match:GetAttribute("Paused") then
		return
	end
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
		if chip.wood and not chip.settled then
			chip.settled = TimberChips.step(chip.wood, dt, roll)
			placeWood(part, chip.wood)
			if chip.settled then
				chip.born = clock
			end
		elseif not chip.settled and age > 0.4 then
			if part.AssemblyLinearVelocity.Magnitude < 0.15 * M then
				chip.still += dt
			else
				chip.still = 0
			end
			local onEnd = math.abs(part.CFrame.RightVector.Y) > ON_END
			if (chip.still > 0.3 or age > SETTLE_AFTER + 4) and onEnd and chip.nudges < NUDGES then
				-- Come to rest on end, leaning on its neighbours: knock it over about the
				-- level axis across it, so no board stands frozen upright in the ruin.
				chip.nudges += 1
				chip.still = 0
				local across = part.CFrame.RightVector:Cross(Vector3.yAxis)
				if across.Magnitude > 1e-3 then
					local side = if math.random() < 0.5 then -1 else 1
					part.AssemblyAngularVelocity = across.Unit * NUDGE_SPIN * side
				end
			elseif chip.still > 0.3 or age > SETTLE_AFTER + 4 then
				chip.settled = true
				-- On fallen rubble it stays loose, to drop when the piece under it goes:
				-- anchored, it hung in the air where a roof slab broke up.
				part.Anchored = not onRubble(part)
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
