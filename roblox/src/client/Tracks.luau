-- What every moving tank leaves behind it, ported from crates/render's effects/tracks.rs,
-- track_dust.rs and track_gravel.rs; TrackLook.luau decides where and when. Tread marks:
-- one print per track every 0.42 m, or 0.16 m for tires (times the vehicle scale), lying
-- on the ground where the ray down finds it, full strength for 4 s and faded out by
-- 24 s. Track dust: puffs of the map's dust kicked up behind the trailing end of each
-- track, spaced by distance so they follow speed, thrown out sideways harder the more
-- the tank slews; on the quarry, chips of gravel too. Nothing is drawn across a respawn
-- or a jump.
--
-- The original draws its marks in one instanced call with a budget of 81,920 (30
-- boosted scouts' 24 s of trails). Each print here is a part, so the pool is
-- MARK_CAPACITY: when full the oldest, faintest print is reused. Their fade is written
-- in FADE_STEPS steps by a sweep that visits every print once every FADE_SWEEP_FRAMES
-- frames, so the cost per frame stays flat however long the trails.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BlastLook = require(Shared.BlastLook)
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local PerfTier = require(Shared.PerfTier)
local TrackLook = require(Shared.TrackLook)

local MeshData = require(Shared.MeshData)
local Relief = require(Shared.Relief)

local GroundHeight = require(script.Parent.GroundHeight)

local M = Config.M
local Tracks = {}

-- Prints kept at once (each a part, scaled by PerfTier), and how their fade is written.
local markCapacity = PerfTier.current().trackMarks
local FADE_STEPS = 16
local FADE_SWEEP_FRAMES = 20
-- A print's thickness (studs) under its face.
local MARK_THICKNESS = 0.04
-- The original's prints are unlit decals of TRACK_COLOR over the lit ground; a lit
-- smooth part of that colour reads the same in sun and darkens with the ground in shade.
local MARK_MATERIAL = Enum.Material.SmoothPlastic
-- The print's face: the exporter's bake of track_mark.wgsl (prints.rs), four variants
-- in a 2 × 2 atlas, its colour a fraction of PRINT_TINT times the mark colour and its
-- alpha the shader's imprint and grain. Until it loads no print is laid; if it cannot
-- load, prints fall back to flat boxes of the mark colour (PRINT_WIDTH, PRINT_OPACITY).
local PRINT_IMAGE = "effects_track_print"
local PRINT_TINT = 1.25
local ATLAS_CELLS = 2
-- A hull's floor rests this far over the ground (TankModel's clearance, m).
local REST_CLEARANCE = 0.05

-- Dust puffs (dust.wgsl): a soft round billboard, the soft glow texture spread so its
-- falloff matches the shader's (1 - smoothstep(0.1, 1, r)), unlit, in the map's colour.
local DUST_TEXTURE = "rbxasset://textures/particles/explosion01_implosion_main.dds"
local DUST_TEXTURE_ALPHA = 0.86
local DUST_SPREAD = 1.6
-- Roblox's squash widening a particle and flattening it, standing in for the
-- original's 0.65 aspect.
local DUST_SQUASH = -0.6
-- Every tank's puffs come from one emitter, whose sizes apply to the puffs in flight,
-- so they take the middle tracked vehicle's scale.
local DUST_VEHICLE_SCALE = Config.VehicleScale.Balanced
-- Gravel chips: tiny lit flecks.
local GRAVEL_SIZE = { 0.055, 0.05 }
local GRAVEL_LIFE = { 0.5, 0.22 }
local GRAVEL_RISE = { 1.6, 1.4 }
local GRAVEL_SCATTER = 0.8
-- Chips shrink away over their last moments (s), against their shortest life.
local GRAVEL_SHRINK = 0.14

type TankTrail = {
	marks: TrackLook.Pose,
	dust: TrackLook.Pose,
	imprint: TrackLook.Imprint,
}

local folder: Instance
local holder: Part
local marks: { Part } = {}
-- Each print's textured face, when the print image loaded.
local faces: { Texture } = {}
local printFace: "pending" | "textured" | "flat" = "pending"
local printContent: Content? = nil
local born: { number } = {}
local level: { number } = {}
local slotScale: { number } = {}
local slotImprint: { TrackLook.Imprint } = {}
-- The ring of prints: the next slot to write, how many are live, the sweep's place.
local head = 1
local count = 0
local sweep = 1
local clock = 0
local trails: { [Model]: TankTrail } = {}
local lastPhase: string? = nil
local markColor = Color3.fromHex(string.format("%06x", TrackLook.TRACK_COLOR))
local pendingParts: { BasePart } = {}
local pendingFrames: { CFrame } = {}

-- Dust and gravel: one emitter each, moved to every puff before it is emitted, and the
-- expiry of the puffs in flight in a ring as long as the original's capacity.
local dustAt: Attachment
local dust: ParticleEmitter
local dustExpiry: { number } = table.create(TrackLook.DUST_CAPACITY, 0)
local dustCursor = 1
local gravelAt: Attachment
local gravel: ParticleEmitter
local gravelExpiry: { number } = table.create(TrackLook.GRAVEL_CAPACITY, 0)
local gravelCursor = 1
local dustMap: string? = nil
local dustLook: TrackLook.DustLook? = nil
local random = Random.new()

local function mapId(): string
	local match = ReplicatedStorage:FindFirstChild("Match")
	return if match then match:GetAttribute("MapId") or "" else ""
end

-- Shows print `slot` at fade level `lvl` (0 hides it).
local function show(slot: number, lvl: number)
	local strength = slotImprint[slot].strength * lvl / FADE_STEPS
	if printFace == "textured" then
		faces[slot].Transparency = 1 - TrackLook.TRACK_OPACITY * strength
	else
		marks[slot].Transparency = 1 - TrackLook.PRINT_OPACITY * strength
	end
end

local function newMark(slot: number): Part
	local p = Instance.new("Part")
	p.Name = "TreadMark"
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Material = MARK_MATERIAL
	p.Color = markColor
	p.Transparency = 1
	if printFace == "textured" then
		local face = Instance.new("Texture")
		face.Face = Enum.NormalId.Top
		face.TextureContent = printContent :: Content
		face.Color3 =
			Color3.new(markColor.R * PRINT_TINT, markColor.G * PRINT_TINT, markColor.B * PRINT_TINT)
		face.Transparency = 1
		face.Parent = p
		faces[slot] = face
	end
	p.Parent = folder
	return p
end

-- Lays one print at (x, z) metres turned to `angle`, `scale` its vehicle's, on the
-- ground under it (`TrackTrails::lay`).
local function lay(
	x: number,
	z: number,
	angle: number,
	scale: number,
	above: number,
	imprint: TrackLook.Imprint
)
	if printFace == "pending" then
		return
	end
	local y = GroundHeight.at(x * M, z * M, above)
	if not y then
		return
	end
	local slot = head
	local part = marks[slot]
	if not part then
		part = newMark(slot)
		marks[slot] = part
	end
	if count == markCapacity then
		-- Full: the oldest, faintest print makes room.
		count -= 1
	end
	head = head % markCapacity + 1
	count += 1
	if slotScale[slot] ~= scale or slotImprint[slot] ~= imprint then
		slotImprint[slot] = imprint
		slotScale[slot] = scale
		if printFace == "textured" then
			local width = imprint.width * scale * M
			local length = imprint.length * scale * M
			part.Size = Vector3.new(width, MARK_THICKNESS, length)
			-- The variants in turn, each a cell of the atlas tiled over twice the print.
			local face = faces[slot]
			local cell = slot % (ATLAS_CELLS * ATLAS_CELLS)
			face.StudsPerTileU = width * ATLAS_CELLS
			face.StudsPerTileV = length * ATLAS_CELLS
			face.OffsetStudsU = width * (cell % ATLAS_CELLS)
			face.OffsetStudsV = length * (cell // ATLAS_CELLS)
		else
			part.Size = Vector3.new(
				imprint.width * TrackLook.PRINT_WIDTH * scale * M,
				MARK_THICKNESS,
				imprint.length * TrackLook.PRINT_LENGTH * scale * M
			)
		end
	end
	show(slot, FADE_STEPS)
	table.insert(pendingParts, part)
	table.insert(
		pendingFrames,
		CFrame.new(x * M, y + TrackLook.MARK_HEIGHT * M - MARK_THICKNESS / 2, z * M)
			* Relief.lean(x * M, z * M)
			* CFrame.Angles(0, angle, 0)
	)
	born[slot] = clock
	level[slot] = FADE_STEPS
end

-- Retires prints past their lifetime, oldest first, and writes the fade of a share of
-- the rest.
local function fade()
	while count > 0 do
		local tail = (head - count - 1) % markCapacity + 1
		if clock - (born[tail] or 0) < TrackLook.TRACK_LIFETIME then
			break
		end
		show(tail, 0)
		level[tail] = 0
		count -= 1
	end
	if count == 0 then
		return
	end
	local visits = math.ceil(count / FADE_SWEEP_FRAMES)
	local tail = (head - count - 1) % markCapacity + 1
	for _ = 1, visits do
		-- Keep the sweep inside the live ring.
		local offset = (sweep - tail) % markCapacity
		if offset >= count then
			sweep = tail
		end
		local lvl =
			math.floor(TrackLook.markStrength(clock - (born[sweep] or 0)) * FADE_STEPS + 0.5)
		if lvl ~= level[sweep] then
			level[sweep] = lvl
			show(sweep, lvl)
		end
		sweep = sweep % markCapacity + 1
	end
end

local function applyCapacity(nextCap: number)
	if nextCap == markCapacity then
		return
	end
	if nextCap < #marks then
		for slot = nextCap + 1, #marks do
			local p = marks[slot]
			if p then
				p:Destroy()
			end
			marks[slot] = nil
			faces[slot] = nil
			born[slot] = nil
			level[slot] = nil
			slotScale[slot] = nil
			slotImprint[slot] = nil
		end
	end
	markCapacity = nextCap
	for slot = 1, #marks do
		show(slot, 0)
		level[slot] = 0
	end
	count, head, sweep = 0, 1, 1
end

-- The map's dust (`look`), or none.
local function styleDust(look: TrackLook.DustLook?)
	dustLook = look
	if not look then
		return
	end
	local base = look.size * DUST_VEHICLE_SCALE * DUST_SPREAD * M
	-- (0.8 + 0.2 r) × the size, growing 0.7 → 2.5 times over the puff's life.
	local function key(at: number, growth: number): NumberSequenceKeypoint
		return NumberSequenceKeypoint.new(at, 0.9 * base * growth, 0.1 * base * growth)
	end
	dust.Size = NumberSequence.new({
		key(0, TrackLook.DUST_GROWTH[1]),
		key(1, TrackLook.DUST_GROWTH[2]),
	})
	local peak = math.clamp(1 - look.peak * (1 - TrackLook.DUST_FADE_IN) / DUST_TEXTURE_ALPHA, 0, 1)
	dust.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(TrackLook.DUST_FADE_IN, peak),
		NumberSequenceKeypoint.new(1, 1),
	})
	dust.Color = ColorSequence.new(Color3.fromHex(string.format("%06x", look.color)))
	dust.Lifetime = NumberRange.new(look.life[1], look.life[1] + look.life[2])
end

-- A puff of dust at (x, z) m moving (vx, vz) m/s, rising as it drifts, if the ring of
-- puffs in flight has room (TRACK_DUST_CAPACITY).
local function emitDust(x: number, z: number, vx: number, vz: number, y: number)
	if dustExpiry[dustCursor] > clock then
		return
	end
	local look = dustLook :: TrackLook.DustLook
	dustExpiry[dustCursor] = clock + look.life[1] + look.life[2]
	dustCursor = dustCursor % TrackLook.DUST_CAPACITY + 1
	local at = Vector3.new(x * M, y + TrackLook.DUST_START_HEIGHT * M, z * M)
	local velocity = Vector3.new(vx, TrackLook.DUST_RISE, vz) * M
	dustAt.WorldCFrame = CFrame.lookAt(at, at + velocity)
	dust.Speed = NumberRange.new(velocity.Magnitude)
	dust:Emit(1)
end

-- Chips of gravel thrown up from (x, z) m (`TrackGravel::emit`): one, or two when the
-- tank slews hard, while the ring of chips in flight has room.
local function emitGravel(x: number, z: number, vx: number, vz: number, strength: number, y: number)
	for _ = 1, if strength > 0.45 then 2 else 1 do
		if gravelExpiry[gravelCursor] > clock then
			return
		end
		gravelExpiry[gravelCursor] = clock + GRAVEL_LIFE[1] + GRAVEL_LIFE[2]
		gravelCursor = gravelCursor % TrackLook.GRAVEL_CAPACITY + 1
		local velocity = Vector3.new(
			vx + (random:NextNumber() - 0.5) * GRAVEL_SCATTER,
			GRAVEL_RISE[1] + random:NextNumber() * GRAVEL_RISE[2] + strength * 0.6,
			vz + (random:NextNumber() - 0.5) * GRAVEL_SCATTER
		) * M
		local at = Vector3.new(x * M, y + 0.15 * M, z * M)
		gravelAt.WorldCFrame = CFrame.lookAt(at, at + velocity)
		gravel.Speed = NumberRange.new(velocity.Magnitude)
		gravel:Emit(1)
	end
end

-- Forget every trail and clear the ground (a new round, `TrackTrails::reset`).
function Tracks.clear()
	for slot = 1, #marks do
		show(slot, 0)
		level[slot] = 0
	end
	count, head, sweep = 0, 1, 1
	table.clear(trails)
	dust:Clear()
	gravel:Clear()
	table.clear(pendingParts)
	table.clear(pendingFrames)
end

-- Live prints, for checks.
function Tracks.count(): number
	return count
end

local function step(dt: number)
	clock += dt
	local match = ReplicatedStorage:FindFirstChild("Match")
	local phase = if match then match:GetAttribute("Phase") else nil
	if phase == "playing" and lastPhase ~= nil and lastPhase ~= "playing" then
		Tracks.clear()
	end
	lastPhase = phase
	local map = mapId()
	if map ~= dustMap then
		dustMap = map
		styleDust(TrackLook.dustLook(map))
	end
	local look = dustLook
	local tanks = workspace:FindFirstChild("Tanks")
	if tanks then
		for _, model in tanks:GetChildren() do
			local hull = model:IsA("Model") and (model :: Model).PrimaryPart
			if not hull or model:GetAttribute("Wreck") then
				continue
			end
			local position = hull.Position
			local x, z = position.X / M, position.Z / M
			local heading = Driving.headingOf(hull.CFrame)
			local vehicle = model:GetAttribute("Vehicle")
			local scale = Config.VehicleScale[vehicle] or 1
			local ground = GroundHeight.at(position.X, position.Z, position.Y)
			local floor = position.Y - hull.Size.Y / 2
			local airborne = ground == nil
				or (floor - (ground :: number)) / M > REST_CLEARANCE + TrackLook.AIRBORNE_LIFT
			local trail = trails[model :: Model]
			if not trail then
				trails[model :: Model] = {
					marks = TrackLook.newPose(x, z, heading),
					dust = TrackLook.newPose(x, z, heading),
					imprint = TrackLook.imprint(vehicle),
				}
				continue
			end
			TrackLook.stamp(trail.marks, x, z, heading, scale, airborne, function(mx, mz, angle)
				lay(mx, mz, angle, scale, position.Y, trail.imprint)
			end, trail.imprint)
			-- Dust rises only while a round is played (`TrackDust::update`).
			if look and phase == "playing" then
				local velocity = hull.AssemblyLinearVelocity / M
				local y = ground or 0
				TrackLook.stir(
					trail.dust,
					x,
					z,
					heading,
					velocity.X,
					velocity.Z,
					dt,
					scale,
					vehicle,
					airborne,
					look,
					function(px, pz)
						return map ~= "Village" or BlastLook.villageDirt(px, pz)
					end,
					function(px, pz, vx, vz)
						emitDust(px, pz, vx, vz, y)
					end,
					function(px, pz, vx, vz, strength)
						emitGravel(px, pz, vx, vz, strength, y)
					end
				)
			else
				trail.dust.x, trail.dust.z, trail.dust.heading = x, z, heading
				trail.dust.pending = 0
			end
		end
	end
	-- Departed and wrecked tanks release their trails; their prints fade on.
	for model in trails do
		if model.Parent ~= tanks or model:GetAttribute("Wreck") then
			trails[model] = nil
		end
	end
	if #pendingParts > 0 then
		workspace:BulkMoveTo(pendingParts, pendingFrames, Enum.BulkMoveMode.FireCFrameChanged)
		table.clear(pendingParts)
		table.clear(pendingFrames)
	end
	fade()
end

function Tracks.init(effects: Instance)
	folder = effects
	holder = Instance.new("Part")
	holder.Name = "TrackDust"
	holder.Anchored = true
	holder.CanCollide = false
	holder.CanQuery = false
	holder.CanTouch = false
	holder.Transparency = 1
	holder.Size = Vector3.new(0.2, 0.2, 0.2)
	holder.Parent = folder
	dustAt = Instance.new("Attachment")
	dustAt.Parent = holder
	dust = Instance.new("ParticleEmitter")
	dust.Enabled = false
	dust.Texture = DUST_TEXTURE
	dust.EmissionDirection = Enum.NormalId.Front
	dust.SpreadAngle = Vector2.zero
	dust.LightInfluence = 0
	dust.Squash = NumberSequence.new(DUST_SQUASH)
	dust.Rotation = NumberRange.new(0, 360)
	dust.Parent = dustAt
	gravelAt = Instance.new("Attachment")
	gravelAt.Parent = holder
	gravel = Instance.new("ParticleEmitter")
	gravel.Enabled = false
	gravel.Texture = DUST_TEXTURE
	gravel.EmissionDirection = Enum.NormalId.Front
	gravel.SpreadAngle = Vector2.zero
	gravel.LightInfluence = 1
	gravel.Acceleration = Vector3.new(0, -TrackLook.GRAVEL_GRAVITY * M, 0)
	gravel.Lifetime = NumberRange.new(GRAVEL_LIFE[1], GRAVEL_LIFE[1] + GRAVEL_LIFE[2])
	gravel.Color = ColorSequence.new(Color3.fromHex(string.format("%06x", TrackLook.GRAVEL_COLOR)))
	-- The glow texture's dense heart is about half its width: a chip that size.
	local chip = (GRAVEL_SIZE[1] + GRAVEL_SIZE[2] / 2) * 2 * M
	local shrinkFrom = 1 - GRAVEL_SHRINK / GRAVEL_LIFE[1]
	gravel.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, chip, chip * 0.3),
		NumberSequenceKeypoint.new(shrinkFrom, chip, chip * 0.3),
		NumberSequenceKeypoint.new(1, 0),
	})
	gravel.Transparency = NumberSequence.new(0)
	gravel.Parent = gravelAt
	task.spawn(function()
		printContent = MeshData.namedImage(PRINT_IMAGE)
		printFace = if printContent then "textured" else "flat"
	end)
	PerfTier.onChange(function(budget)
		applyCapacity(budget.trackMarks)
	end)
	RunService.RenderStepped:Connect(step)
end

return Tracks
