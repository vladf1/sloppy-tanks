-- What the client draws from the server's events: rounds in flight (flown locally from
-- their launch, corrected at bounces and turns), muzzle flashes, explosions (Blasts.luau),
-- breaking cover, burning wrecks and pickup puffs; and, from the tanks it sees, their
-- tread marks and dust (Tracks.luau). Everything here is cosmetic; nothing feeds back.

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Contacts = require(Shared.Contacts)
local ImageAssets = require(Shared.ImageAssets)
local Net = require(Shared.Net)
local PerfTier = require(Shared.PerfTier)
local ShellFlight = require(Shared.ShellFlight)
local ShotMotion = require(Shared.ShotMotion)
local SoundPlanner = require(Shared.SoundPlanner)
local Relief = require(Shared.Relief)

local Blasts = require(script.Parent.Blasts)
local Camera = require(script.Parent.Camera)
local Chips = require(script.Parent.Chips)
local Guns = require(script.Parent.Guns)
local Sounds = require(script.Parent.Sounds)
local Tracks = require(script.Parent.Tracks)
local Trees = require(script.Parent.Trees)
local WreckFires = require(script.Parent.WreckFires)

local M = Config.M
local Effects = {}

type Plume = {
	smoke: ParticleEmitter,
	flame: Beam,
	tip: Attachment,
	spacing: number,
	rate: number?,
	scale: number,
	phase: number,
}

type Flight = {
	plume: Plume?,
	visualRise: number,
	spin: number?,
	part: BasePart,
	position: Vector3,
	velocity: Vector3,
	weapon: string,
	age: number,
	-- Where the round was first drawn: its tracer grows out of the muzzle from here.
	origin: Vector3,
	-- The tracer's tail end, and how long the tail grows to (studs); nil for missiles.
	tail: Attachment?,
	tailLength: number,
	correction: Vector3,
	blend: number,
	-- Its straight line over rolling ground (ShellFlight); nil on a level map.
	line: ShellFlight.Line?,
}

-- Ignore a stale barrel from another life.
local MAX_MUZZLE_CORRECTION = 6 * M

local flights: { [number]: Flight } = {}
local folder: Folder
local tanksById: { [number]: Model } = {}

-- Pool of reusable one-off burst anchors + emitters. Entries are only reused after
-- their previously emitted particles have expired (`freeAt`), so live particles are
-- never repainted mid-flight; if all pooled entries are busy, grow up to MAX_BURST_POOL
-- or fall back to a temporary Debris-managed anchor.
local MAX_BURST_POOL = 64
type BurstEntry = { part: Part, emitter: ParticleEmitter, freeAt: number }
local burstPool: { BurstEntry } = {}
local DEFAULT_BURST_TRANSPARENCY = NumberSequence.new({
	NumberSequenceKeypoint.new(0, 0.1),
	NumberSequenceKeypoint.new(1, 1),
})
local BURST_ROT_SPEED = NumberRange.new(-60, 60)
local BURST_ROTATION = NumberRange.new(0, 360)

-- Reusable muzzle flash pool, also gated by `freeAt` so active tweens finish cleanly.
local MAX_FLASH_POOL = 32
type FlashEntry = {
	part: Part,
	smoke: ParticleEmitter,
	flare: ParticleEmitter,
	sparks: ParticleEmitter,
	light: PointLight,
	freeAt: number,
}
local flashPool: { FlashEntry } = {}
local FLASH_COLOR = Color3.fromRGB(255, 220, 140)
local FLASH_DURATION = 0.07
local FLASH_TWEEN = TweenInfo.new(FLASH_DURATION)

local DUST_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
local DUST_COLOR = Color3.fromRGB(150, 132, 104)

local function effectPart(props: { [string]: any }): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Material = Enum.Material.Neon
	for key, value in props do
		(p :: any)[key] = value
	end
	p.Parent = folder
	return p
end

local function makeBurstAnchor(position: Vector3): (Part, ParticleEmitter)
	local anchor = effectPart({
		Name = "BurstAnchor",
		Transparency = 1,
		Size = Vector3.new(0.2, 0.2, 0.2),
		CFrame = CFrame.new(position),
	})
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.RotSpeed = BURST_ROT_SPEED
	emitter.Rotation = BURST_ROTATION
	emitter.Parent = anchor
	return anchor, emitter
end

-- A one-off burst of particles from a point, emitted from an idle pooled anchor whose
-- previous particles have already expired.
local function burst(
	position: Vector3,
	options: {
		color: ColorSequence,
		count: number,
		size: NumberSequence,
		speed: NumberRange,
		lifetime: NumberRange,
		transparency: NumberSequence?,
		acceleration: Vector3?,
		spread: number?,
		light: number?,
		drag: number?,
	}
)
	local scaled = math.max(1, math.round(options.count * PerfTier.current().particles))
	local now = os.clock()
	local entry: BurstEntry? = nil
	for i = 1, #burstPool do
		local candidate = burstPool[i]
		if candidate.part.Parent ~= folder then
			local anchor, emitter = makeBurstAnchor(position)
			candidate.part = anchor
			candidate.emitter = emitter
			candidate.freeAt = 0
			entry = candidate
			break
		elseif now >= candidate.freeAt then
			entry = candidate
			break
		end
	end
	local anchor: Part
	local emitter: ParticleEmitter
	local temporary = false
	if entry then
		anchor = entry.part
		emitter = entry.emitter
		entry.freeAt = now + options.lifetime.Max + 0.05
		anchor.CFrame = CFrame.new(position)
	elseif #burstPool < MAX_BURST_POOL then
		anchor, emitter = makeBurstAnchor(position)
		table.insert(burstPool, {
			part = anchor,
			emitter = emitter,
			freeAt = now + options.lifetime.Max + 0.05,
		})
	else
		anchor, emitter = makeBurstAnchor(position)
		temporary = true
	end
	emitter.Color = options.color
	emitter.Size = options.size
	emitter.Speed = options.speed
	emitter.Lifetime = options.lifetime
	emitter.Transparency = options.transparency or DEFAULT_BURST_TRANSPARENCY
	emitter.Acceleration = options.acceleration or Vector3.zero
	local spread = options.spread or 180
	emitter.SpreadAngle = Vector2.new(spread, spread)
	emitter.LightEmission = options.light or 0
	emitter.Drag = options.drag or 0
	emitter:Emit(scaled)
	if temporary then
		Debris:AddItem(anchor, options.lifetime.Max + 0.2)
	end
end

-- Shell tracers (crates/render/src/effects/tracers.rs): a streak in the firing team's
-- colour behind every shell, pellet and disc, with a hot glow on its head, so shots
-- read from the overhead camera as bright lines across the arena. Per munition: tail
-- length, streak width and head glow diameter (m), `tracer`; missiles carry their own
-- flame and smoke instead.
-- Body bounds from projectiles.rs authored and model_scale.
local TRACERS = {
	Standard = { tail = 5.5, width = 0.2, head = 1.1, body = Vector3.new(0.30, 0.30, 0.70) },
	Spread = { tail = 2.4, width = 0.13, head = 0.65, body = Vector3.one * (0.36 * 0.9) },
	Piercing = { tail = 7.0, width = 0.14, head = 0.9, body = Vector3.new(0.19, 0.19, 1.2) * 0.8 },
	Ricochet = { tail = 3.0, width = 0.18, head = 1.0, body = Vector3.new(0.62, 0.24, 0.62) * 0.65 },
} :: { [string]: { tail: number, width: number, head: number, body: Vector3 } }
-- effects/tracers.rs. Normalise the HDR tint for Color3 and recover its
-- intensity with the billboard's brightness.
local TRACER_GAIN = 3.6
local TRACER_WHITE = 0.7
local TRACER_OPACITY = 0.9
-- effects/projectiles.rs RICOCHET_SPIN, radians per second.
local RICOCHET_SPIN = 12
local WIDTH_PER_SPEED = 0.0035
-- streak.wgsl softens the sides of the line twice. A solid beam needs
-- only the bright centre of that envelope.
local BEAM_CORE = 0.39
-- The built-in sprite has transparent margins. Match its visible diameter
-- and the streak's edge fade against the web shot over the Village dirt.
local HALO_SIZE = 2
local HALO_OPACITY = 0.43
local BEAM_BRIGHTNESS = 1.75
local BEAM_EMISSION = 0.73
local GLOW_TEXTURE = "rbxasset://textures/particles/explosion01_implosion_main.dds"

local function tracerColor(team: number): Color3
	local color = Config.Teams[team].color
	local function channel(c: number): number
		return (c ^ 2.2 * TRACER_GAIN + TRACER_WHITE) / (TRACER_GAIN + TRACER_WHITE)
	end
	return Color3.new(channel(color.R), channel(color.G), channel(color.B))
end

-- effects/projectiles.rs authored, model_scale and rocket_exhaust. The two
-- missile models share the animated flame, with a narrower olive body for Tow.
local FLAME_COLOR = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.fromHex("ffd060")),
	ColorSequenceKeypoint.new(0.12, Color3.fromHex("ff9a28")),
	ColorSequenceKeypoint.new(0.45, Color3.fromHex("ff5c14")),
	ColorSequenceKeypoint.new(1, Color3.fromHex("c0280a")),
})
local SMOKE_LIFE = NumberRange.new(0.8, 1.5)
local exhaustDensity: number

local function missilePlume(part: BasePart, weapon: string, phase: number, scale: number): Plume
	local root = Instance.new("Attachment")
	root.Position = part.PivotOffset.Position + Vector3.new(0, 0, 0.5 * scale)
	root.Parent = part
	local tip = Instance.new("Attachment")
	tip.Parent = part
	local flame = Instance.new("Beam")
	flame.Attachment0 = root
	flame.Attachment1 = tip
	flame.Color = FLAME_COLOR
	flame.Transparency = NumberSequence.new(0, 0.28)
	flame.FaceCamera = true
	flame.LightInfluence = 0
	flame.LightEmission = 1
	flame.Width1 = 0
	flame.Segments = 4
	flame.Parent = root
	-- effects/rocket_smoke.rs: the distance between puffs is independent of
	-- speed. Unlike a tracer, the smoke stays in the world after impact.
	local smoke = Instance.new("ParticleEmitter")
	smoke.Texture = DUST_TEXTURE
	-- Dark enough to stand out as a line over pale ground: it shows where a rocket
	-- came from.
	smoke.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromHex("ffb35a")),
		ColorSequenceKeypoint.new(0.07, Color3.fromHex("85858a")),
		ColorSequenceKeypoint.new(1, Color3.fromHex("85858a")),
	})
	smoke.Size = NumberSequence.new(0.4 * M, 0.95 * M)
	smoke.Transparency = NumberSequence.new(0.28, 1)
	smoke.Lifetime = SMOKE_LIFE
	smoke.Speed = NumberRange.new(0.35 * M)
	smoke.SpreadAngle = Vector2.new(40, 40)
	smoke.LockedToPart = false
	smoke.Parent = root
	return {
		smoke = smoke,
		flame = flame,
		tip = tip,
		spacing = (if weapon == "Tow" then 0.3 else 0.22) * M,
		scale = scale,
		phase = phase,
	}
end

local function animatePlume(plume: Plume, age: number, speed: number)
	local phase = plume.phase
	local flicker = 1
		- 0.22
		+ 0.11 * (math.sin(age * 47 + phase) + math.sin(age * 29 + phase * 1.7))
	local pulse = 1 + 0.1 * math.cos(age * 29 + phase)
	plume.tip.Position = plume.flame.Attachment0.Position
		+ Vector3.new(0, 0, 1.05 * flicker * plume.scale)
	plume.flame.Width0 = 0.42 * plume.scale * pulse
	-- Thin only the lingering smoke. The motor stays visible at every tier.
	-- Once a rocket reaches top speed, avoid rewriting Rate every frame.
	local rate = speed / plume.spacing * exhaustDensity
	if rate ~= plume.rate then
		plume.rate = rate
		plume.smoke.Rate = rate
	end
end

local function flightPart(
	weapon: string,
	team: number,
	id: number
): (BasePart, Attachment?, number, Plume?)
	local templates = ReplicatedStorage:FindFirstChild("Projectiles")
	local template = templates and templates:FindFirstChild(`{weapon}{team}`)
	local tracer = TRACERS[weapon]
	local scale = Config.Weapons[weapon].modelScale * M
	local part: BasePart
	if template and template:IsA("MeshPart") then
		part = template:Clone()
		part.Parent = folder
	else
		-- A local place without mesh bytes still needs visible shots.
		part = effectPart({
			Size = if tracer then tracer.body * M else Vector3.new(0.4, 0.4, 1.37) * scale,
			Color = Config.Teams[team].color,
			Material = Enum.Material.SmoothPlastic,
		})
		local body = Instance.new("SpecialMesh")
		body.MeshType = Enum.MeshType.Sphere
		body.Parent = part
	end
	if not tracer then
		return part, nil, 0, missilePlume(part, weapon, id, scale)
	end
	local color = tracerColor(team)
	-- The streak: a beam from the head back along the flight, fading to its tail and
	-- tapering, at the munition's width (tracers.rs `tracer_streak`).
	local head = Instance.new("Attachment")
	head.Position = part.PivotOffset.Position
	head.Parent = part
	local tail = Instance.new("Attachment")
	tail.Position = head.Position
	tail.Parent = part
	local streak = Instance.new("Beam")
	streak.Attachment0 = head
	streak.Attachment1 = tail
	streak.Color = ColorSequence.new(color:Lerp(Color3.new(1, 1, 1), 0.34), color)
	streak.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1 - TRACER_OPACITY),
		NumberSequenceKeypoint.new(0.4, 1 - TRACER_OPACITY * math.exp(-0.4 * 3.2)),
		NumberSequenceKeypoint.new(1, 1),
	})
	streak.Width0 = (tracer.width * M + Config.Weapons[weapon].speed * WIDTH_PER_SPEED) * BEAM_CORE
	streak.Width1 = streak.Width0 * 0.67
	streak.LightEmission = BEAM_EMISSION
	streak.Brightness = BEAM_BRIGHTNESS
	streak.LightInfluence = 0
	streak.FaceCamera = true
	streak.Segments = 5
	streak.Parent = part
	-- A LockedToPart particle emitted offscreen can enter view offset from
	-- its shell and orbit a spinning disc. Draw directly at the beam head.
	local diameter = tracer.head * M * HALO_SIZE
	local halo = Instance.new("BillboardGui")
	halo.Size = UDim2.fromScale(diameter, diameter)
	halo.Adornee = head
	halo.AlwaysOnTop = false
	halo.LightInfluence = 0
	halo.Brightness = TRACER_GAIN + TRACER_WHITE
	local glow = Instance.new("ImageLabel")
	glow.Size = UDim2.fromScale(1, 1)
	glow.BackgroundTransparency = 1
	glow.Image = GLOW_TEXTURE
	glow.ImageColor3 = color
	glow.ImageTransparency = 1 - HALO_OPACITY
	glow.Parent = halo
	halo.Parent = head
	return part, tail, tracer.tail * M, nil
end

local function place(flight: Flight)
	local direction = if flight.velocity.Magnitude > 1e-3
		then flight.velocity.Unit
		else Vector3.new(0, 0, 1)
	local travelled = (flight.position - flight.origin).Magnitude
	local offset = ShotMotion.offset(flight.correction, travelled, flight.blend)
	local shown = flight.position + offset
	if flight.plume then
		shown += Vector3.new(0, flight.visualRise, 0)
		animatePlume(flight.plume, flight.age, flight.velocity.Magnitude)
	end
	-- The rules fly it level; over rolling ground it is drawn on its own straight line.
	local line = flight.line
	local heading, along = direction, 0
	if line then
		line = ShellFlight.follow(
			line,
			flight.position,
			flight.velocity,
			flight.weapon == "Tow",
			Guns.meet
		)
		flight.line = line
		along = ShellFlight.along(line, flight.position)
		shown = Vector3.new(shown.X, ShellFlight.height(line, along), shown.Z)
		heading += Vector3.new(0, ShellFlight.slope(line, along), 0)
	end
	local pose = CFrame.lookAt(shown, shown + heading)
	if flight.spin then
		pose *= CFrame.Angles(0, flight.spin + flight.age * RICOCHET_SPIN, 0)
	end
	flight.part:PivotTo(pose)
	-- The tracer grows out of the muzzle rather than reaching back into the tank that
	-- fired it, and after a bounce out of the bounce point.
	local tail = flight.tail
	if tail then
		-- Reconstruct where the head was at the tail's distance. Sliding
		-- the entire beam with the head would drag the muzzle end sideways.
		local length = math.min(travelled, flight.tailLength)
		local past = ShotMotion.offset(flight.correction, travelled - length, flight.blend)
		-- A spinning disc turns under its streak. Anchor the tail in world space.
		local last = flight.position - direction * length + past
		if line then
			last = Vector3.new(last.X, ShellFlight.height(line, along - length), last.Z)
		end
		tail.WorldPosition = last
	end
end

local function watchTanks(tanks: Instance)
	local function register(child: Instance)
		if not child:IsA("Model") then
			return
		end
		local function update()
			local id = child:GetAttribute("TankId")
			if type(id) == "number" and not child:GetAttribute("Wreck") then
				tanksById[id] = child
			elseif type(id) == "number" and tanksById[id] == child then
				tanksById[id] = nil
			end
		end
		update()
		child:GetAttributeChangedSignal("TankId"):Connect(update)
		child:GetAttributeChangedSignal("Wreck"):Connect(update)
	end
	for _, child in tanks:GetChildren() do
		register(child)
	end
	tanks.ChildAdded:Connect(register)
	tanks.ChildRemoved:Connect(function(child)
		local id = child:GetAttribute("TankId")
		if type(id) == "number" and tanksById[id] == child then
			tanksById[id] = nil
		end
	end)
end

-- From where the server launched a round to where it leaves the shooter's barrel as this
-- client draws it: the tip's offset across the ground, the round keeping its height.
local function launchCorrection(shot): Vector3
	if typeof(shot.muzzle) ~= "Vector3" or type(shot.shooter) ~= "number" then
		return Vector3.zero
	end
	local model = tanksById[shot.shooter]
	if not model or not model.Parent or model:GetAttribute("Wreck") then
		return Vector3.zero
	end
	local barrel = model:FindFirstChild("Barrel")
	local muzzle = barrel and barrel:FindFirstChild("Muzzle")
	if not muzzle or not muzzle:IsA("Attachment") then
		return Vector3.zero
	end
	local gap = (muzzle.WorldPosition - shot.muzzle) * Vector3.new(1, 0, 1)
	return if gap.Magnitude <= MAX_MUZZLE_CORRECTION then gap else Vector3.zero
end

local recoils: { [Motor6D]: { age: number, scale: number, model: Model } } = {}
local function recoil(shooter: number)
	local model = tanksById[shooter]
	local barrel = model and model:FindFirstChild("Barrel")
	local joint = barrel and barrel:FindFirstChild("GunJoint")
	if model and joint and joint:IsA("Motor6D") then
		recoils[joint] = {
			age = 0,
			scale = Config.VehicleScale[model:GetAttribute("Vehicle")] or 1,
			model = model,
		}
		joint.Transform = ShotMotion.kick(0, recoils[joint].scale)
	end
end

-- muzzle.rs: keep the flash and the puffs at the world position where
-- the barrel was fired. Reusing the anchor never drags old smoke with it.
local function makeFlash(): FlashEntry
	local part = effectPart({ Name = "MuzzleFlash", Size = Vector3.one * 0.1, Transparency = 1 })
	local tip = Instance.new("Attachment")
	tip.Position = Vector3.new(0, 0, -0.3 * M)
	tip.Parent = part

	local smoke = Instance.new("ParticleEmitter")
	smoke.Enabled = false
	smoke.Texture = DUST_TEXTURE
	smoke.Color = ColorSequence.new(Color3.fromHex("c8c4bc"))
	smoke.Size = NumberSequence.new(0.5 * M, 2.1 * M)
	smoke.Transparency = NumberSequence.new(0.5, 1)
	-- The wind draws it out as it thins (SMOKE_DRAW_RATE), so it lies as a haze rather
	-- than standing as round balls.
	smoke.Squash = NumberSequence.new(0, -0.5)
	smoke.Acceleration = Vector3.new(0.9, 0, -0.35) * M
	smoke.Lifetime = NumberRange.new(0.6, 1.2)
	smoke.Speed = NumberRange.new(1.5 * M, 4 * M)
	smoke.EmissionDirection = Enum.NormalId.Front
	smoke.SpreadAngle = Vector2.new(24, 24)
	smoke.Drag = 2
	smoke.Parent = part

	local flare = Instance.new("ParticleEmitter")
	flare.Enabled = false
	flare.Texture = GLOW_TEXTURE
	flare.Color = ColorSequence.new(FLASH_COLOR, Color3.fromRGB(255, 120, 42))
	flare.LightEmission = 1
	flare.LightInfluence = 0
	flare.Speed = NumberRange.new(0)
	flare.Transparency = NumberSequence.new(0, 1)
	flare.Lifetime = NumberRange.new(FLASH_DURATION)
	flare.Parent = tip

	local sparks = flare:Clone()
	sparks.EmissionDirection = Enum.NormalId.Front
	sparks.Orientation = Enum.ParticleOrientation.VelocityParallel
	sparks.Squash = NumberSequence.new(0.8)
	sparks.Speed = NumberRange.new(8 * M, 18 * M)
	sparks.Size = NumberSequence.new(0.34 * M, 0.1 * M)
	sparks.SpreadAngle = Vector2.new(70, 70)
	sparks.Lifetime = NumberRange.new(FLASH_DURATION, 0.15)
	sparks.Drag = 4
	sparks.Parent = part

	local light = Instance.new("PointLight")
	light.Color = FLASH_COLOR
	light.Range = 10 * M
	light.Brightness = 0
	light.Parent = tip
	return { part = part, smoke = smoke, flare = flare, sparks = sparks, light = light, freeAt = 0 }
end

local function takeFlash(now: number): FlashEntry
	for i, entry in flashPool do
		if entry.part.Parent ~= folder then
			local new = makeFlash()
			flashPool[i] = new
			return new
		elseif now >= entry.freeAt then
			return entry
		end
	end
	local entry = makeFlash()
	if #flashPool < MAX_FLASH_POOL then
		table.insert(flashPool, entry)
	else
		Debris:AddItem(entry.part, entry.smoke.Lifetime.Max + FLASH_DURATION)
	end
	return entry
end

local function muzzleFlash(position: Vector3, weapon: string, direction: Vector3)
	local size = if weapon == "Rocket" then 1.2 * M else 0.8 * M
	local now = os.clock()
	local flash = takeFlash(now)
	flash.freeAt = now + FLASH_DURATION + 0.02
	flash.part.CFrame = CFrame.lookAt(position, position + direction)
	local quality = PerfTier.current().particles
	flash.smoke:Emit(math.max(1, math.round(6 * quality)))
	flash.flare.Size = NumberSequence.new(3 * size, 4.2 * size)
	flash.flare:Emit(2)
	flash.sparks:Emit(math.max(1, math.round(10 * quality)))
	flash.light.Brightness = 2
	TweenService:Create(flash.light, FLASH_TWEEN, { Brightness = 0 }):Play()
end

local function impact(position: Vector3, weapon: string)
	local stats = Config.Weapons[weapon]
	burst(position, {
		color = ColorSequence.new(stats.color, Color3.fromRGB(255, 240, 200)),
		count = 8,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.25 * M),
			NumberSequenceKeypoint.new(1, 0),
		}),
		speed = NumberRange.new(3 * M, 7 * M),
		lifetime = NumberRange.new(0.15, 0.3),
		light = 1,
		drag = 3,
	})
	burst(position, {
		color = ColorSequence.new(DUST_COLOR),
		count = 4,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.4 * M),
			NumberSequenceKeypoint.new(1, 1.2 * M),
		}),
		speed = NumberRange.new(0.5 * M, 1.5 * M),
		lifetime = NumberRange.new(0.6, 1.0),
		transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.5),
			NumberSequenceKeypoint.new(1, 1),
		}),
		acceleration = Vector3.new(0, 1 * M, 0),
	})
end

local handlers = {}

-- game.rs player_hit: a quiet tick for enemy hull damage credited to us.
function handlers.playerHit()
	Sounds.play("hit")
end

function handlers.minePlaced()
	Sounds.play("minePlaced")
end

function handlers.pierce(event)
	impact(event.position, "Piercing")
	Sounds.play("pierce", event.position)
end

function handlers.explosion(event)
	Blasts.explosion(event)
	Sounds.play("explosion", event.position)
end

function handlers.tankDeath(event)
	Blasts.tankDeath(event)
	WreckFires.start(event)
	-- sounds.rs: a burnout stays inside the hull. A mine or rocket plays its own blast.
	if not event.burnout then
		Sounds.play("explosion", event.position)
	end
end

handlers["break"] = function(event)
	if event.cover == "Cargo" then
		Chips.shatter(event)
	end
	local color = event.color or DUST_COLOR
	burst(event.position, {
		color = ColorSequence.new(color, DUST_COLOR),
		count = 16,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.35 * M),
			NumberSequenceKeypoint.new(1, 0.1 * M),
		}),
		speed = NumberRange.new(3 * M, 7 * M),
		lifetime = NumberRange.new(0.5, 1.0),
		acceleration = Vector3.new(0, -12 * M, 0),
	})
	burst(event.position, {
		color = ColorSequence.new(DUST_COLOR),
		count = 8,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1 * M),
			NumberSequenceKeypoint.new(1, 2.5 * M),
		}),
		speed = NumberRange.new(0.5 * M, 1.5 * M),
		lifetime = NumberRange.new(1.2, 2.0),
		transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.45),
			NumberSequenceKeypoint.new(1, 1),
		}),
		acceleration = Vector3.new(0, 0.6 * M, 0),
	})
	Sounds.play(SoundPlanner.destruction(event.cover), event.position)
end

-- A fallen house's floor strewn with what broke up on it (Chips).
function handlers.litter(event)
	Chips.litter(event)
end

-- A panel of a house broken out by a blow: its chips flung from the hole (Chips), a
-- spray of splinters and a puff of plaster dust where it was.
function handlers.shatter(event)
	if event.cover == "Timber" then
		Chips.timber(event)
		-- A hit on a fallen member already plays the impact. Save the
		-- wood break for timber actually torn out of a standing wall.
		if not event.face then
			Sounds.play("wood-break", event.position)
		end
		return
	end
	Chips.shatter(event)
	local color = event.color or DUST_COLOR
	burst(event.position, {
		color = ColorSequence.new(color, DUST_COLOR),
		count = 10,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.18 * M),
			NumberSequenceKeypoint.new(1, 0.06 * M),
		}),
		speed = NumberRange.new(2.5 * M, 6 * M),
		lifetime = NumberRange.new(0.4, 0.8),
		acceleration = Vector3.new(0, -12 * M, 0),
	})
	burst(event.position, {
		color = ColorSequence.new(Color3.fromRGB(0xb9, 0xab, 0x95)),
		count = 5,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.6 * M),
			NumberSequenceKeypoint.new(1, 1.6 * M),
		}),
		speed = NumberRange.new(0.3 * M, 1.0 * M),
		lifetime = NumberRange.new(1.0, 1.8),
		transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.55),
			NumberSequenceKeypoint.new(1, 1),
		}),
		acceleration = Vector3.new(0, 0.5 * M, 0),
	})
	Sounds.play("wood-break", event.position)
end

-- A collapsed house's dust (the original's `Kind::HouseFall`, crates/render's
-- effects/explosions.rs `house_dust`): bursts where the walls strike the ground round
-- the footprint, one after another; the surge the roof drives out along the ground as
-- it lands; and plaster dust boiling up off the pile. Metres and seconds as there.
local HOUSE_IMPACT = 0.4
local HOUSE_LANDINGS = 0.9
local HOUSE_BILLOWS = 8
local HOUSE_FOOT = 2.7
local HOUSE_ROLL = 2.0
local SURGE_AT, SURGE_SPAN = 0.5, 0.35
-- Fewer and shorter-rolling surge billows than the original's 14 out to 3.8 m, the
-- ground ones at SURGE_GROUND of the original's opacity, and a core of seven at
-- CORE_FILL of it, rising CORE_RISE: drawn on the baked billow, its surge washed the
-- whole yard in an even haze, where the original's cloud is separate grey puffs,
-- thickest rising out of the room.
local SURGE_BILLOWS = 8
local SURGE_GROUND = 0.75
local CORE_FILL = 1.1
local SURGE_RATE = 2.2
local SURGE_REACH = 2.2
local SURGE_RISE = 1.6
-- The surge and core billows last a little past the original's 2.4 and 2.7 s: the
-- baked billow thins out sooner than the original's layered puffs. At half again as
-- long (judged from stills), a full-rate video showed the cloud burying the whole fall
-- for two and a half seconds, where the web's dust stays low and the fall shows.
local SURGE_END, SURGE_END_SPAN = 2.7, 0.8
local HOUSE_CORE = 7
local CORE_STAGGER = 0.07
local CORE_RATE = 0.9
local CORE_RISE = 2.8
local CORE_END, CORE_END_SPAN = 3.0, 0.8
-- Plaster, mortar and soot (0x8e8476) mixed three to one with the ground's dust.
local RUBBLE_DUST = Color3.fromRGB(144, 132, 115)
-- The original's wind (m/s), which carries its dust off at 0.3 of it.
local WIND = Vector3.new(0.9, 0, -0.35)
-- The texture's alpha over a puff's body (its densest is 0.33, as Blasts measures it,
-- and it thins to nothing at the rim, where the original's puffs stay dense), and the
-- particles a puff stacks to reach the original's opacity.
local DUST_ALPHA = 0.2
local DUST_LAYERS = 4
-- A fallen house's dust draws on the baked puff (the original's own lumpy billow, its
-- density in its alpha, as Blasts' smoke does), one particle per puff at its opacity,
-- a random one of the atlas's four held for its life and barely turned so its sunlit
-- top stays up: stacked from the soft cloud, the collapse filled the frame with an
-- even brown haze where the original's dust rolls out in lumpy billows.
local PUFF_IMAGE = ImageAssets.effects_puff
local PUFF_TEXTURE = if PUFF_IMAGE then `rbxassetid://{PUFF_IMAGE.id}` else DUST_TEXTURE
local PUFF_TURN = 12
-- The share of a puff's opacity the baked billow shows: at the original's opacity its
-- collapse dust barely showed in stills, but at 1.8 a full-rate video showed it a solid
-- wall over the fall, thicker and higher than the web's.
local PUFF_FILL = 1.2
-- How far the baked billow's shade is lifted toward full light: its own lit crown and
-- shadowed foot already shade it, and shaded again it read as brown haze where the
-- original's collapse dust is a pale grey cloud.
local PUFF_LIFT = 0.55
-- The baked billow's dust, mixed PUFF_PLASTER of the way to pale plaster: the
-- original's collapse cloud is grey, and the earth-mixed dust read as a sepia tint.
local PLASTER = Color3.fromRGB(176, 172, 164)
local PUFF_PLASTER = 0.85

-- One puff of dust born at `at` that moves `travel` (studs) and eases to a stop at
-- `rate` per second (the original's `settle`, 1 - e^(-rate t)), drifting with the wind,
-- swelling from `size` to `swell` (m, as the original's puffs) and thinning away by
-- `lifetime`.
local function dustPuff(
	at: Vector3,
	travel: Vector3,
	rate: number,
	size: number,
	swell: number,
	lifetime: number,
	opacity: number,
	shade: number,
	lumpy: boolean?
)
	local baked = lumpy == true and PUFF_IMAGE ~= nil
	local layers = if baked then 1 else DUST_LAYERS
	local alpha = if baked then 1 else DUST_ALPHA
	local speed = travel.Magnitude * rate
	local anchor = effectPart({
		Transparency = 1,
		Size = Vector3.new(0.2, 0.2, 0.2),
		CFrame = if speed > 1e-3 then CFrame.lookAt(at, at + travel) else CFrame.new(at),
	})
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Texture = if baked then PUFF_TEXTURE else DUST_TEXTURE
	emitter.EmissionDirection = Enum.NormalId.Front
	emitter.SpreadAngle = Vector2.new(4, 4)
	emitter.Speed = NumberRange.new(speed)
	-- Roblox's drag halves a particle's speed every 1/Drag s; the original's settle
	-- decays at `rate`. The wind's pull balances the drag at the original's drift.
	emitter.Drag = rate / math.log(2)
	emitter.Acceleration = WIND * 0.3 * rate * M
	emitter.Lifetime = NumberRange.new(lifetime)
	local lit = if baked then shade + (1 - shade) * PUFF_LIFT else shade
	emitter.Color = ColorSequence.new(
		(if baked then RUBBLE_DUST:Lerp(PLASTER, PUFF_PLASTER) else RUBBLE_DUST):Lerp(
			Color3.new(0, 0, 0),
			1 - math.clamp(lit, 0, 1)
		)
	)
	emitter.LightInfluence = 1
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 2 * size * M),
		NumberSequenceKeypoint.new(
			math.min(0.5, 1.2 / lifetime),
			2 * (size + 0.7 * (swell - size)) * M
		),
		NumberSequenceKeypoint.new(1, 2 * swell * M),
	})
	local fadeIn = math.min(0.05, 0.08 / lifetime)
	local thinFrom = math.clamp(0.6 / lifetime, fadeIn + 0.01, 0.9)
	-- `layers` particles at `each` show the original's `opacity` together.
	local shown = if baked then opacity * PUFF_FILL else opacity
	local each = 1 - (1 - math.clamp(shown, 0, 0.999)) ^ (1 / layers)
	local thin = math.clamp(1 - each / alpha, 0, 1)
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(fadeIn, thin),
		NumberSequenceKeypoint.new(thinFrom, thin),
		NumberSequenceKeypoint.new(1, 1),
	})
	if baked then
		emitter.FlipbookLayout = Enum.ParticleFlipbookLayout.Grid2x2
		emitter.FlipbookMode = Enum.ParticleFlipbookMode.Loop
		emitter.FlipbookFramerate = NumberRange.new(0)
		emitter.FlipbookStartRandom = true
		emitter.Rotation = NumberRange.new(-PUFF_TURN, PUFF_TURN)
		emitter.RotSpeed = NumberRange.new(0)
	else
		emitter.RotSpeed = NumberRange.new(-12, 12)
		emitter.Rotation = NumberRange.new(0, 360)
	end
	emitter.Parent = anchor
	emitter:Emit(layers)
	Debris:AddItem(anchor, lifetime + 0.2)
end

function handlers.roofLand(event)
	Sounds.play("roof-land", event.position)
end

function handlers.houseFall(event)
	local center: Vector3 = event.position
	-- An entry raises a share of a house's dust, from its own footprint.
	local share: number = event.share or 1
	local foot = HOUSE_FOOT * share
	local phase = math.random() * math.pi * 2
	local function around(angle: number, reach: number, height: number): Vector3
		return center + Vector3.new(math.cos(angle) * reach, height, math.sin(angle) * reach) * M
	end
	-- The surge: every other billow rolls along the ground, dark with soil; the rest
	-- climb off it paler and thinner.
	for j = 0, math.ceil(SURGE_BILLOWS * share) - 1 do
		local r1, r2, r3 = math.random(), math.random(), math.random()
		local ground = j % 2 == 0
		local angle = phase * 0.9
			+ j * 2 * math.pi / math.ceil(SURGE_BILLOWS * share)
			+ (r2 - 0.5) * 0.9
		local reach = foot * (0.6 + 0.25 * r3)
		local roll = SURGE_REACH * (0.65 + 0.35 * r2) * (if ground then 1 else 0.75)
		local rise = SURGE_RISE * (if ground then 0.2 else 1) * (0.5 + 0.5 * r1)
		local size = if ground then 1.3 + 0.5 * r2 else 1.0 + 0.4 * r2
		local swell = size + (if ground then 1.8 else 1.5)
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		task.delay(SURGE_AT + r1 * SURGE_SPAN, function()
			dustPuff(
				around(angle, reach, 0.08 + size * 0.3),
				(dir * roll + Vector3.new(0, rise, 0)) * M,
				SURGE_RATE * (0.8 + 0.4 * r3),
				size,
				swell,
				SURGE_END + SURGE_END_SPAN * r3,
				if ground then (0.56 + 0.12 * r1) * SURGE_GROUND else 0.32 + 0.1 * r1,
				(if ground then 0.5 else 0.78) + 0.12 * r3 + 0.1,
				true
			)
		end)
	end
	-- The walls striking the ground round the footprint.
	for j = 0, math.ceil(HOUSE_BILLOWS * share) - 1 do
		local r1, r2, r3 = math.random(), math.random(), math.random()
		local angle = phase + j * 2 * math.pi / math.ceil(HOUSE_BILLOWS * share) + (r2 - 0.5) * 0.5
		local size = 0.7 + 0.3 * r2
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		task.delay(HOUSE_IMPACT + r1 * HOUSE_LANDINGS, function()
			dustPuff(
				around(angle, foot * (0.85 + 0.3 * r3), 0.1 + size * 0.26),
				(dir * HOUSE_ROLL + Vector3.new(0, 0.4, 0)) * M,
				1.4 + 0.4 * r2,
				size,
				size + 1.3,
				2.2 + 0.8 * r3,
				0.36 + 0.1 * r1,
				0.74 + 0.2 * r3,
				true
			)
		end)
	end
	-- Plaster dust driven up out of the pile as the roof lands on it.
	for j = 0, math.ceil(HOUSE_CORE * share) - 1 do
		local r1, r2, r3 = math.random(), math.random(), math.random()
		local angle = phase * 1.7 + j * 2.399 + (r2 - 0.5) * 0.6
		local size = 0.8 + 0.3 * r2
		local height = CORE_RISE * (0.45 + 0.55 * j / HOUSE_CORE)
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		task.delay(SURGE_AT + j * CORE_STAGGER, function()
			dustPuff(
				around(angle, foot * (0.15 + 0.3 * r3), 0.6 + size * 0.3),
				(dir * 0.6 + Vector3.new(0, height, 0)) * M,
				CORE_RATE * (0.8 + 0.4 * r1),
				size,
				size + 1.2,
				CORE_END + CORE_END_SPAN * r3,
				(0.28 + 0.08 * r3) * CORE_FILL,
				0.6 + 0.3 * height / CORE_RISE + 0.08 * r2,
				true
			)
		end)
	end
	Sounds.play(if event.kind == "towerLand" then "tower-land" else "rubble-break", center)
end

handlers.towerLand = handlers.houseFall

-- A hit tree's dust: its puffs and how far (m) they roll out from the trunk.
local TREE_HIT_PUFFS = 3
local TREE_HIT_ROLL = 1.6

-- A shell's hit on a standing tree: its crown shudders and sheds leaves (Trees).
function handlers.treeHit(event)
	Trees.hit(event)
	-- Bark dust where the shell struck the trunk, rolling out low from under the crown
	-- (from above the crown hides the trunk, so a puff that stays there goes unseen).
	local base: Vector3 = event.pivot
	local phase = math.random() * math.pi * 2
	for k = 1, TREE_HIT_PUFFS do
		local angle = phase + k * 2 * math.pi / TREE_HIT_PUFFS + (math.random() - 0.5) * 0.7
		local out = Vector3.new(math.cos(angle), 0, math.sin(angle))
		dustPuff(
			base + out * 0.3 * M + Vector3.new(0, 0.4 * M, 0),
			(out * TREE_HIT_ROLL + Vector3.new(0, 0.3, 0)) * M,
			1.6,
			0.4,
			1.3,
			1.4 + 0.4 * math.random(),
			0.42,
			0.85
		)
	end
end

-- A tree felled: its butt snaps at the stump in splinters and a skirt of dust
-- (explosions.rs TREE_SNAP_DUST), and its crown sheds leaves as it goes over.
local BARK = Color3.fromRGB(0x6b, 0x4a, 0x2f)
function handlers.treeFell(event)
	Trees.fell(event)
	local cut: Vector3 = event.pivot
	for _ = 1, 2 do
		Chips.shatter({ position = cut, from = event.from, size = 3, color = BARK })
	end
	burst(cut, {
		color = ColorSequence.new(Color3.fromRGB(0xc9, 0xa8, 0x7a)),
		count = 12,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.12 * M),
			NumberSequenceKeypoint.new(1, 0.04 * M),
		}),
		speed = NumberRange.new(2 * M, 5 * M),
		lifetime = NumberRange.new(0.4, 0.8),
		acceleration = Vector3.new(0, -12 * M, 0),
	})
	burst(cut, {
		color = ColorSequence.new(DUST_COLOR),
		count = 5,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.5 * M),
			NumberSequenceKeypoint.new(1, 1.3 * M),
		}),
		speed = NumberRange.new(0.3 * M, 0.9 * M),
		lifetime = NumberRange.new(1.0, 1.6),
		transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.55),
			NumberSequenceKeypoint.new(1, 1),
		}),
		acceleration = Vector3.new(0, 0.4 * M, 0),
	})
	-- The snap's skirt of dust round the stump (explosions.rs TREE_SNAP_DUST).
	for k = 1, 4 do
		local angle = k * math.pi / 2 + math.random() * 0.8
		local out = Vector3.new(math.cos(angle), 0, math.sin(angle))
		dustPuff(
			cut + out * 0.3 * M,
			out * 0.9 * M + Vector3.new(0, 0.4 * M, 0),
			1.5,
			0.45,
			1.3,
			2.0,
			0.45,
			0.95
		)
	end
	Sounds.play("tree-fell", cut)
end

-- A felled crown striking the ground: dust thrown up along it (tree_structure.rs
-- TREE_DUST), drifting off with the wind.
local TREE_LAND_PUFFS = 6
function handlers.treeLand(event)
	Sounds.play("tree-land", event.position)
	local along: Vector3 = event.along
	local across = Vector3.new(-along.Z, 0, along.X)
	for i = 1, TREE_LAND_PUFFS do
		local t = (i - 0.5) / TREE_LAND_PUFFS - 0.5
		local at = Relief.lift(Relief.level(event.position) + along * t * event.length)
		local side = if i % 2 == 0 then 1 else -1
		dustPuff(
			at + Vector3.new(0, 0.3 * M, 0),
			across * side * (0.6 + math.random() * 0.8) * M + Vector3.new(0, 0.5 * M, 0),
			1.6,
			0.5,
			1.4 + math.random() * 0.5,
			2.2 + math.random() * 0.6,
			0.45,
			0.9
		)
	end
end

-- Laser defense: a brief pale flash from the tank's lens to the round it vaporised.
function handlers.laser(event)
	local from: Vector3, to: Vector3 = event.from, event.to
	-- The round it burns, where that is drawn.
	local burnt = event.shot and flights[event.shot]
	if burnt and burnt.line then
		to = burnt.part:GetPivot().Position
	end
	local length = (to - from).Magnitude
	if length < 0.1 then
		return
	end
	local beam = Instance.new("Part")
	beam.Name = "LaserFlash"
	beam.Anchored = true
	beam.CanCollide = false
	beam.CanQuery = false
	beam.CastShadow = false
	beam.Material = Enum.Material.Neon
	beam.Color = event.color
	beam.Size = Vector3.new(0.12 * M, 0.12 * M, length)
	beam.CFrame = CFrame.lookAt((from + to) / 2, to)
	beam.Parent = workspace
	TweenService
		:Create(
			beam,
			TweenInfo.new(0.15),
			{ Transparency = 1, Size = Vector3.new(0.02, 0.02, length) }
		)
		:Play()
	Debris:AddItem(beam, 0.2)
	impact(to, event.weapon)
	Sounds.play("laser", from)
end

function handlers.pickup(event)
	burst(event.position + Vector3.new(0, 0.6 * M, 0), {
		color = ColorSequence.new(event.color, Color3.fromRGB(220, 220, 220)),
		count = 10,
		size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.5 * M),
			NumberSequenceKeypoint.new(1, 1.4 * M),
		}),
		speed = NumberRange.new(1 * M, 2 * M),
		lifetime = NumberRange.new(0.6, 1.0),
		transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.4),
			NumberSequenceKeypoint.new(1, 1),
		}),
		acceleration = Vector3.new(0, 1.5 * M, 0),
	})
end

function Effects.init()
	folder = Instance.new("Folder")
	folder.Name = "Effects"
	folder.Parent = workspace
	local tanks = workspace:FindFirstChild("Tanks")
	if tanks then
		watchTanks(tanks)
	else
		workspace.ChildAdded:Connect(function(child)
			if child.Name == "Tanks" then
				watchTanks(child)
			end
		end)
	end
	WreckFires.init(folder)
	Blasts.init(folder)
	Tracks.init(folder)
	exhaustDensity = PerfTier.current().particles
	PerfTier.onChange(function(budget)
		exhaustDensity = budget.particles
	end)
	local paused = false

	Net.remote("Shot").OnClientEvent:Connect(function(shot)
		local part, tail, tailLength, plume = flightPart(shot.weapon, shot.team, shot.id)
		if plume and paused then
			plume.smoke.Enabled = false
		end
		-- Rust draws the Hunter shot at visual_y, above its simulation lane.
		local visualRise = if shot.weapon == "Tow" then shot.muzzle.Y - shot.position.Y else 0
		local correction = launchCorrection(shot)
		local flight: Flight = {
			plume = plume,
			visualRise = visualRise,
			spin = if shot.weapon == "Ricochet" then shot.id else nil,
			part = part,
			position = shot.position,
			velocity = shot.velocity,
			weapon = shot.weapon,
			age = 0,
			origin = shot.position,
			tail = tail,
			tailLength = tailLength,
			correction = correction,
			blend = ShotMotion.blendDistance(correction),
			line = if Relief.active
				then Guns.fired(tanksById[shot.shooter], shot.position, shot.velocity)
				else nil,
		}
		place(flight)
		flights[shot.id] = flight
		-- The original emits Shot once per volley, even with three flights.
		if not shot.sidePellet then
			local own = shot.shooter == Players.LocalPlayer:GetAttribute("TankId")
			local muzzle = shot.muzzle + correction
			local direction = shot.velocity.Unit
			local line = flight.line
			if line then
				-- Out of the gun as it is laid.
				local s = ShellFlight.along(line, muzzle)
				muzzle = Vector3.new(muzzle.X, ShellFlight.height(line, s), muzzle.Z)
				direction += Vector3.new(0, ShellFlight.slope(line, s), 0)
			end
			muzzleFlash(muzzle, shot.weapon, direction)
			recoil(shot.shooter)
			local sample, pitch = SoundPlanner.shot(shot.weapon)
			Sounds.play(sample, muzzle, own, pitch)
		end
	end)

	Net.remote("ShotUpdate").OnClientEvent:Connect(function(update)
		local flight = flights[update.id]
		-- A changed flight path has no impact. Keep time from launch so lag
		-- between successive events cannot drag a turning shot backwards.
		if update.age then
			if flight then
				flight.age = math.max(flight.age, update.age)
				flight.position = update.position + update.velocity * (flight.age - update.age)
				flight.velocity = update.velocity
				place(flight)
			end
			return
		end
		if flight then
			flight.position = update.position
			flight.velocity = update.velocity
			flight.origin = update.position
			flight.correction = Vector3.zero
			place(flight)
		end
		Sounds.play("bounce", Relief.lift(update.position))
	end)

	Net.remote("ShotEnd").OnClientEvent:Connect(function(ending)
		local flight = flights[ending.id]
		flights[ending.id] = nil
		if flight then
			if flight.plume and ending.how ~= "expired" then
				flight.plume.smoke.Enabled = false
				flight.plume.flame.Enabled = false
				flight.part.Transparency = 1
				Debris:AddItem(flight.part, SMOKE_LIFE.Max)
			else
				flight.part:Destroy()
			end
		end
		if ending.how == "hit" and ending.weapon ~= "Rocket" then
			impact(ending.position, ending.weapon)
			Sounds.play(
				if ending.weapon == "Spread" then "spreadHit" else "impact",
				ending.position
			)
		end
	end)

	Net.remote("Effect").OnClientEvent:Connect(function(event)
		local handler = handlers[event.kind]
		if handler then
			handler(event)
		end
	end)

	Net.remote("Hurt").OnClientEvent:Connect(function(event)
		if event.died then
			Camera.destroyed()
		else
			Camera.hurt(event.amount or 0, event.toSource)
		end
	end)

	RunService.RenderStepped:Connect(function(dt: number)
		local match = ReplicatedStorage:FindFirstChild("Match")
		local nowPaused = match ~= nil and match:GetAttribute("Paused") == true
		if paused ~= nowPaused then
			paused = nowPaused
			for _, flight in flights do
				if flight.plume then
					flight.plume.smoke.Enabled = not paused
				end
			end
		end
		if paused then
			return
		end
		for joint, kick in recoils do
			kick.age += dt
			if
				not joint.Parent
				or kick.model:GetAttribute("Wreck")
				or kick.age >= ShotMotion.duration
			then
				joint.Transform = CFrame.identity
				recoils[joint] = nil
			else
				joint.Transform = ShotMotion.kick(kick.age, kick.scale)
			end
		end
		for id, flight in flights do
			flight.age += dt
			if flight.weapon == "Rocket" then
				flight.velocity = Contacts.accelerate(flight.velocity, dt)
			end
			flight.position += flight.velocity * dt
			place(flight)
			if flight.age > Config.Combat.projectileLifetime + 1 then
				flight.part:Destroy()
				flights[id] = nil
			end
		end
	end)
end

return Effects
