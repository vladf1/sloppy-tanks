-- Burning wrecks, ported from crates/render's effects/wreck_fire.rs: after a tank's
-- death blast, flames roar up out of the open turret ring of the hull it leaves,
-- spitting embers and lighting the ground near it, and a thick black column of smoke
-- rises off the blaze and leans away on the wind, thinning to a smoulder until the
-- wreck is gone. The tossed turret trails smoke as it flies. The fire follows the hull
-- and takes hold only once it rests (WreckFire.luau holds the rules and timings). At
-- most MAX_BURNING_WRECKS burn at once; a new round puts every fire out.
--
-- The original's analytic puffs and baked flame plume become Roblox particles: the
-- column is an emitter whose particles live one trip up it, sized, coloured, faded and
-- leaned by the wind as the original's puffs are over that trip; the flame an emitter
-- at the ring whose rise follows the original's flame height.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local TankGeometry = require(Shared.TankGeometry)
local WreckFire = require(Shared.WreckFire)

local M = Config.M
local WreckFires = {}

local FIRE_TEXTURE = "rbxasset://textures/particles/fire_main.dds"
local SMOKE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
-- A flame particle's climb (s) and how many leave the ring each second at full burn.
local FLAME_LIFETIME = 0.6
local FLAME_RATE = 30
-- Flame colours from the root to the tips.
local FLAME_COLORS = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 236, 170)),
	ColorSequenceKeypoint.new(0.35, Color3.fromRGB(255, 160, 60)),
	ColorSequenceKeypoint.new(0.75, Color3.fromRGB(220, 80, 25)),
	ColorSequenceKeypoint.new(1, Color3.fromRGB(110, 40, 20)),
})
-- The firelight's colour (FIRE_LIGHT_COLOR). Roblox's PointLight has no physical units:
-- its brightness at full fire and its reach (m) stand in for the original's light of
-- intensity 13.
local FIRE_LIGHT_COLOR = Color3.fromHex("ff9a55")
local FIRE_LIGHT_BRIGHTNESS = 2
local FIRE_LIGHT_RANGE = 12
-- Embers (sparks.rs `EMBERS`): speed (m/s), life (s), fall (m/s²), width (m), scatter.
local EMBER_SPEED = NumberRange.new(1.2 * M, 4.5 * M)
local EMBER_LIFE = NumberRange.new(0.9, 2.0)
local EMBER_GRAVITY = 1.8
local EMBER_WIDTH = 0.08
local EMBER_SPREAD = 35
-- The turret's trail: puffs of a flight sampled TRAIL_SAMPLE apart, the last
-- TRAIL_PUFFS of them shown, each drifting `TRAIL_DRIFT` (m, times its share of the
-- trail) up and downwind.
local TRAIL_SAMPLE = 0.03
local TRAIL_PUFFS = 6
local TRAIL_DRIFT = Vector3.new(WreckFire.WIND.X, 0.6, WreckFire.WIND.Z) * 0.4
-- A burnout's fire against a cook-off's (BURNOUT_FIRE): the hull burns from the inside,
-- out of its hatches, so it reads as dead from across the field. Its turret stays on
-- and trails no smoke.
local BURNOUT_FIRE = 0.85
-- A wreck's burnt paint (wreck_model.rs `burn_paint`, `scorch`): the original repaints
-- its team paint as pale ash under a dark scorch tile. The port's meshes multiply their
-- vertex colours by the part's, which can darken the paint (the server sooted it) but
-- never grey it, so each client lays a sooty ash over the whole wreck, all of its
-- pieces. It goes with the wreck.
local ASH = Color3.fromRGB(96, 92, 86)
local ASH_TRANSPARENCY = 0.35
-- Only a strength change this large rewrites an emitter's sequences.
local REWRITE_STEP = 0.02

type Burner = {
	burn: WreckFire.Burn,
	model: Model?,
	hull: BasePart?,
	turret: BasePart?,
	ring: TankGeometry.Ring,
	vigour: number,
	-- The ring's last world position (studs), or the death's place while unfound.
	position: Vector3,
	anchor: Part,
	flame: ParticleEmitter,
	embers: ParticleEmitter,
	smokeAt: Attachment,
	smoke: ParticleEmitter,
	lightAt: Attachment,
	light: PointLight,
	trail: ParticleEmitter?,
	emberDelay: number,
	-- A burnout smokes without much fire.
	fireShare: number,
	-- The strengths last written into the emitters.
	shownSmoke: number,
	shownFlame: number,
	shownTrail: number,
}

local folder: Instance
local burners: { Burner? } = table.create(WreckFire.MAX_BURNING_WRECKS)
local cursor = 1
local random = Random.new()
local lastPhase: string? = nil

local SOOT = Color3.fromHex(string.format("%06x", WreckFire.SOOT))
local SOOT_HIGH = Color3.fromHex(string.format("%06x", WreckFire.SOOT_HIGH))

local function toLinear(c: number): number
	return if c <= 0.04045 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
end

local function toSrgb(c: number): number
	c = math.clamp(c, 0, 1)
	return if c <= 0.0031308 then c * 12.92 else 1.055 * c ^ (1 / 2.4) - 0.055
end

-- `a` of the way from `from` to `to`, mixed in linear light as the original mixes.
local function mixLinear(from: Color3, to: Color3, a: number): Color3
	local function channel(x: number, y: number): number
		local lx, ly = toLinear(x), toLinear(y)
		return toSrgb(lx + (ly - lx) * a)
	end
	return Color3.new(channel(from.R, to.R), channel(from.G, to.G), channel(from.B, to.B))
end

-- The column's soot paling to grey as a puff climbs.
local SMOKE_COLORS = (function()
	local keys = {}
	for _, a in { 0, 0.05, 0.3, 0.5, 0.7, 0.9, 1 } do
		local pale = WreckFire.smoothstep(a, 0.05, 0.9)
		table.insert(keys, ColorSequenceKeypoint.new(a, mixLinear(SOOT, SOOT_HIGH, pale)))
	end
	return ColorSequence.new(keys)
end)()

-- Shares of a puff's trip the column's sequences are sampled at.
local COLUMN_KEYS = { 0, 0.04, 0.08, 0.15, 0.25, 0.35, 0.5, 0.65, 0.8, 0.9, 1 }

local function columnSizes(vigour: number): NumberSequence
	local keys = {}
	for _, a in COLUMN_KEYS do
		local _, radius = WreckFire.puff(a)
		table.insert(keys, NumberSequenceKeypoint.new(a, 2 * radius * vigour * M))
	end
	return NumberSequence.new(keys)
end

local function columnTransparency(strength: number): NumberSequence
	local keys = {}
	for _, a in COLUMN_KEYS do
		local _, _, opacity = WreckFire.puff(a)
		table.insert(keys, NumberSequenceKeypoint.new(a, 1 - opacity * strength))
	end
	return NumberSequence.new(keys)
end

local function trailTransparency(fade: number): NumberSequence
	-- The newest puff is the densest (0.62), the oldest the faintest (0.22).
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1 - 0.62 * fade),
		NumberSequenceKeypoint.new(1, 1 - 0.22 * fade),
	})
end

local function flameSizes(mouth: number): NumberSequence
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.6 * mouth * M),
		NumberSequenceKeypoint.new(0.35, 1.4 * mouth * M),
		NumberSequenceKeypoint.new(1, 0.4 * mouth * M),
	})
end

local function flameTransparency(level: number): NumberSequence
	local hidden = 1 - math.clamp(level * 3, 0, 1)
	local function at(t: number): number
		return t + (1 - t) * hidden
	end
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, at(0.35)),
		NumberSequenceKeypoint.new(0.15, at(0.1)),
		NumberSequenceKeypoint.new(0.7, at(0.35)),
		NumberSequenceKeypoint.new(1, 1),
	})
end

-- The ring's top in the world, turned with the hull.
local function ringFrame(hull: BasePart, ring: TankGeometry.Ring): CFrame
	return hull.CFrame * TankGeometry.modelOrigin(hull.Size.Y) * CFrame.new(ring.top)
end

-- Remove the turret's trail; its turret may be gone already.
local function dropTrail(burner: Burner)
	local at = burner.trail and burner.trail.Parent
	if at then
		at:Destroy()
	end
	burner.trail = nil
end

local function release(burner: Burner)
	burner.anchor:Destroy()
	dropTrail(burner)
end

local function makeBurner(event: { [string]: any }): Burner
	local model: Model? = if typeof(event.model) == "Instance" and event.model:IsA("Model")
		then event.model
		else nil
	local hull = model and model.PrimaryPart
	local turret = model and model:FindFirstChild("Turret") :: BasePart?
	local vehicleId = model and model:GetAttribute("Vehicle")
	local ring =
		TankGeometry.wreckRing(if type(vehicleId) == "string" then vehicleId else "Balanced")
	local seed = random:NextNumber()
	local vigour = 0.85 + 0.35 * seed
	local mouth = ring.radius * WreckFire.MOUTH_RADIUS

	local frame = if hull
		then ringFrame(hull, ring)
		-- Unfound, it burns about where the hull stood (its centre, `position`).
		else CFrame.new((event.position :: Vector3) + Vector3.yAxis * ring.top.Y)
	local anchor = Instance.new("Part")
	anchor.Name = "WreckFire"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CastShadow = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(2 * mouth * M, 0.05, 2 * mouth * M)
	anchor.CFrame = frame

	-- Flames rise out of the ring's mouth along the hull's up.
	local flame = Instance.new("ParticleEmitter")
	flame.Name = "Flame"
	flame.Texture = FIRE_TEXTURE
	flame.Enabled = false
	flame.EmissionDirection = Enum.NormalId.Top
	flame.Rate = FLAME_RATE
	flame.Lifetime = NumberRange.new(FLAME_LIFETIME * 0.85, FLAME_LIFETIME * 1.15)
	flame.Speed = NumberRange.new(0)
	flame.SpreadAngle = Vector2.new(8, 8)
	flame.Size = flameSizes(mouth)
	flame.Transparency = flameTransparency(0)
	flame.Color = FLAME_COLORS
	flame.LightEmission = 1
	flame.LightInfluence = 0
	flame.Rotation = NumberRange.new(0, 360)
	flame.RotSpeed = NumberRange.new(-40, 40)
	flame.Parent = anchor

	local embers = Instance.new("ParticleEmitter")
	embers.Name = "Embers"
	embers.Enabled = false
	embers.EmissionDirection = Enum.NormalId.Top
	embers.Speed = EMBER_SPEED
	embers.Lifetime = EMBER_LIFE
	embers.SpreadAngle = Vector2.new(EMBER_SPREAD, EMBER_SPREAD)
	embers.Acceleration = Vector3.new(0, -EMBER_GRAVITY * M, 0)
	embers.Drag = 0.5
	embers.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 2 * EMBER_WIDTH * M),
		NumberSequenceKeypoint.new(1, 0),
	})
	embers.Color = ColorSequence.new(Color3.fromRGB(255, 190, 90), Color3.fromRGB(230, 70, 20))
	embers.LightEmission = 1
	embers.LightInfluence = 0
	embers.Parent = anchor

	-- The column stands upright over the fire, whatever the hull's tilt.
	local smokeAt = Instance.new("Attachment")
	smokeAt.Name = "Column"
	smokeAt.Parent = anchor
	smokeAt.WorldCFrame = CFrame.new(frame.Position + Vector3.yAxis * WreckFire.COLUMN_BASE * M)
	local smoke = Instance.new("ParticleEmitter")
	smoke.Name = "Smoke"
	smoke.Texture = SMOKE_TEXTURE
	smoke.Enabled = false
	smoke.EmissionDirection = Enum.NormalId.Top
	smoke.Rate = WreckFire.SMOKE_PUFFS / WreckFire.SMOKE_CYCLE
	smoke.Lifetime = NumberRange.new(WreckFire.SMOKE_CYCLE)
	smoke.Speed = NumberRange.new(WreckFire.COLUMN_HEIGHT / WreckFire.SMOKE_CYCLE * M)
	-- A puff's swirl wanders it about half a metre off the column's line.
	smoke.SpreadAngle = Vector2.new(4, 4)
	-- The wind leans the column more the higher it climbs: WIND × 0.9 × t² / cycle.
	smoke.Acceleration = WreckFire.WIND * (2 * 0.9 / WreckFire.SMOKE_CYCLE) * M
	smoke.Size = columnSizes(vigour)
	smoke.Transparency = columnTransparency(0)
	smoke.Color = SMOKE_COLORS
	smoke.LightInfluence = 1
	smoke.LightEmission = 0
	smoke.Rotation = NumberRange.new(0, 360)
	smoke.RotSpeed = NumberRange.new(-12, 12)
	smoke.Parent = smokeAt

	local lightAt = Instance.new("Attachment")
	lightAt.Name = "Light"
	lightAt.Parent = anchor
	lightAt.WorldCFrame =
		CFrame.new(frame.Position + Vector3.yAxis * WreckFire.FIRE_LIGHT_HEIGHT * M)
	local light = Instance.new("PointLight")
	light.Color = FIRE_LIGHT_COLOR
	light.Range = FIRE_LIGHT_RANGE * M
	light.Brightness = 0
	light.Shadows = false
	light.Enabled = false
	light.Parent = lightAt

	-- The tossed turret trails smoke as it flies. Client-side, so it never replicates,
	-- and it goes with the turret.
	local trail: ParticleEmitter? = nil
	if turret and not event.burnout then
		local at = Instance.new("Attachment")
		at.Name = "WreckTrail"
		at.Parent = turret
		local emitter = Instance.new("ParticleEmitter")
		emitter.Texture = SMOKE_TEXTURE
		emitter.Rate = 1 / TRAIL_SAMPLE
		local trailSeconds = TRAIL_SAMPLE * TRAIL_PUFFS
		emitter.Lifetime = NumberRange.new(trailSeconds)
		emitter.Speed = NumberRange.new(0)
		emitter.Acceleration = TRAIL_DRIFT * (2 / trailSeconds ^ 2) * M
		emitter.Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 2 * 0.4 * M),
			NumberSequenceKeypoint.new(1, 2 * 1.15 * M),
		})
		emitter.Transparency = trailTransparency(1)
		emitter.Color = ColorSequence.new(SOOT)
		emitter.LightInfluence = 1
		emitter.Rotation = NumberRange.new(0, 360)
		emitter.Parent = at
		trail = emitter
	end

	if model and not model:FindFirstChild("WreckAsh") then
		local ash = Instance.new("Highlight")
		ash.Name = "WreckAsh"
		ash.FillColor = ASH
		ash.FillTransparency = ASH_TRANSPARENCY
		ash.OutlineTransparency = 1
		ash.DepthMode = Enum.HighlightDepthMode.Occluded
		ash.Adornee = model
		ash.Parent = model
	end

	anchor.Parent = folder
	return {
		burn = WreckFire.newBurn(),
		model = model,
		hull = hull,
		turret = turret,
		ring = ring,
		vigour = vigour,
		position = frame.Position,
		anchor = anchor,
		flame = flame,
		embers = embers,
		smokeAt = smokeAt,
		smoke = smoke,
		lightAt = lightAt,
		light = light,
		trail = trail,
		emberDelay = 0,
		fireShare = if event.burnout then BURNOUT_FIRE else 1,
		shownSmoke = 0,
		shownFlame = -1,
		shownTrail = 1,
	}
end

-- A tank died: its wreck starts to burn, taking the oldest fire's slot when all are
-- burning. `event` is the server's tankDeath effect: `position`, and `model`, the wreck.
function WreckFires.start(event: { [string]: any })
	local old = burners[cursor]
	if old then
		release(old)
	end
	burners[cursor] = makeBurner(event)
	cursor = cursor % WreckFire.MAX_BURNING_WRECKS + 1
end

-- Put every fire out (a new round).
function WreckFires.clear()
	for i, burner in burners do
		if burner then
			release(burner)
			burners[i] = nil
		end
	end
	cursor = 1
end

-- How many wrecks burn now.
function WreckFires.active(): number
	local count = 0
	for _, burner in burners do
		if burner then
			count += 1
		end
	end
	return count
end

local function update(burner: Burner, dt: number): boolean
	local hull = burner.hull
	local model = burner.model
	local burn = burner.burn
	-- A fire burns as long as its hull lies there and dies with it; one whose hull was
	-- never found goes out when its tank could have respawned.
	local found = hull ~= nil and model ~= nil
	local standing = if found
		then (hull :: BasePart).Parent ~= nil and (model :: Model).Parent ~= nil
		else burn.age < Config.Match.respawnSeconds
	local velocity: Vector3? = nil
	local frame = burner.anchor.CFrame
	if found and standing then
		frame = ringFrame(hull :: BasePart, burner.ring)
		velocity = if dt > 0 then (frame.Position - burner.position) / dt / M else Vector3.zero
		burner.position = frame.Position
	end
	local ends = model and model:GetAttribute("WreckEnds")
	local left = if type(ends) == "number" then ends - workspace:GetServerTimeNow() else nil
	if not WreckFire.step(burn, dt, velocity, standing, left) then
		return false
	end

	local upturned = found and (hull :: BasePart).CFrame.UpVector.Y < WreckFire.UPTURNED
	local fire = WreckFire.fire(burn, upturned) * burner.fireShare
	local smoke = WreckFire.smoke(burn)
	if found and standing then
		burner.anchor.CFrame = frame
		burner.smokeAt.WorldCFrame =
			CFrame.new(frame.Position + Vector3.yAxis * WreckFire.COLUMN_BASE * M)
		burner.lightAt.WorldCFrame =
			CFrame.new(frame.Position + Vector3.yAxis * WreckFire.FIRE_LIGHT_HEIGHT * M)
	end

	-- The flames: their rise follows the original's flame height over the ring.
	local flame = burner.flame
	flame.Enabled = fire > 0.003
	if
		math.abs(fire - burner.shownFlame) > REWRITE_STEP
		or (fire == 0) ~= (burner.shownFlame == 0)
	then
		burner.shownFlame = fire
		local height = WreckFire.flameHeight(burner.ring.radius, burner.vigour, fire)
		flame.Speed = NumberRange.new(height * M / FLAME_LIFETIME)
		flame.Transparency = flameTransparency(fire)
	end
	local light = burner.light
	light.Enabled = fire > 0.003
	light.Brightness = FIRE_LIGHT_BRIGHTNESS * fire * WreckFire.FIRE_LIGHT_SHARE

	-- Embers now and then, more often the fiercer the fire.
	if fire > 0 then
		burner.emberDelay -= dt * fire
		if burner.emberDelay <= 0 then
			local interval = WreckFire.EMBER_INTERVAL
			burner.emberDelay = interval[1] + random:NextNumber() * (interval[2] - interval[1])
			burner.embers:Emit(1 + math.floor(random:NextNumber() ^ 2 * WreckFire.EMBER_MOST))
		end
	end

	-- The column.
	burner.smoke.Enabled = smoke > 0.003
	if
		math.abs(smoke - burner.shownSmoke) > REWRITE_STEP
		or (smoke == 0 and burner.shownSmoke ~= 0)
	then
		burner.shownSmoke = smoke
		burner.smoke.Transparency = columnTransparency(smoke)
	end

	-- The turret's trail burns out as it flies.
	local trail = burner.trail
	if trail then
		local fade = 1
			- WreckFire.smoothstep(
				burn.age,
				WreckFire.TRAIL_SECONDS * 0.55,
				WreckFire.TRAIL_SECONDS
			)
		trail.Enabled = fade > 0
		if math.abs(fade - burner.shownTrail) > REWRITE_STEP then
			burner.shownTrail = fade
			trail.Transparency = trailTransparency(fade)
		end
		if burn.age > WreckFire.TRAIL_SECONDS + TRAIL_SAMPLE * TRAIL_PUFFS then
			dropTrail(burner)
		end
	end
	return true
end

local function step(dt: number)
	-- A new round clears the field (`WreckFires::reset`).
	local match = ReplicatedStorage:FindFirstChild("Match")
	local phase = if match then match:GetAttribute("Phase") else nil
	if phase == "playing" and lastPhase ~= nil and lastPhase ~= "playing" then
		WreckFires.clear()
	end
	lastPhase = phase
	for i, burner in burners do
		if burner and not update(burner, dt) then
			release(burner)
			burners[i] = nil
		end
	end
end

function WreckFires.init(effects: Instance)
	folder = effects
	RunService.RenderStepped:Connect(step)
end

return WreckFires
