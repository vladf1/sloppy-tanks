-- Supply crates (pickups.rs): military supply on the field, each kind marked by a
-- painted band and a wisp of signal smoke in its colour. A crate a tank can use is
-- taken on contact and returns after a while.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Net = require(Shared.Net)
local PickupRules = require(Shared.PickupRules)
local Relief = require(Shared.Relief)

local Arena = require(script.Parent.Arena)
local MapVisuals = require(script.Parent.MapVisuals)
local Tanks = require(script.Parent.Tanks)

local M = Config.M
local Effect = Net.remote("Effect")

local Pickups = {}

export type Supply = {
	kind: string,
	position: Vector3,
	available: boolean,
	cooldown: number,
	cooldownDuration: number,
	signal: ParticleEmitter,
	signalStrength: number,
	model: Model,
}

Pickups.list = {} :: { Supply }

local WOOD = Color3.fromRGB(122, 94, 58)
local STEEL = Color3.fromRGB(74, 82, 64)

-- Where the signal smoke leaves the original's drop: its grenade by the pallet's
-- corner (`SMOKE_MARKER` × `SUPPLY_SCALE`), metres.
local SMOKE_MARKER = Vector3.new(1.1, 0.35, -0.82) * 1.2

-- Dresses a stand-in crate in the original's pallet and load once their meshes are
-- built, moving its signal smoke to the drop's grenade.
local function dress(model: Model)
	local box = model.PrimaryPart :: BasePart
	local place = box.CFrame * CFrame.new(0, -box.Size.Y / 2, 0)
	if MapVisuals.dressPickup(model:GetAttribute("Kind"), model, place) then
		local attachment = box:FindFirstChildOfClass("Attachment")
		if attachment then
			attachment.WorldPosition = (place * CFrame.new(SMOKE_MARKER * M)).Position
		end
	end
end

local function crate(kind: string, at: Vector3, id: number): (Model, ParticleEmitter)
	local stats = Config.Pickups[kind]
	local model = Instance.new("Model")
	model.Name = "Supply_" .. kind
	-- Ammunition and the laser set come in steel cases, the rest in wooden crates.
	local steel = stats.ammo ~= nil or kind == "Laser"
	local size = if steel then Vector3.new(1.3, 0.9, 0.8) * M else Vector3.new(1.4, 1.0, 1.1) * M
	local box = Instance.new("Part")
	box.Name = "Crate"
	box.Size = size
	box.CFrame = Relief.frame(at.X, at.Z, CFrame.Angles(0, PickupRules.turn(id), 0), size.Y / 2)
	box.Color = if steel then STEEL else WOOD
	box.Material = if steel then Enum.Material.DiamondPlate else Enum.Material.WoodPlanks
	box.Anchored = true
	box.CanCollide = false
	box.CanQuery = false
	box.Parent = model
	-- The kind's colour as a painted band round the middle.
	local band = Instance.new("Part")
	band.Name = "Band"
	band.Size = Vector3.new(size.X + 0.04, size.Y * 0.22, size.Z + 0.04)
	band.CFrame = box.CFrame
	band.Color = stats.color
	band.Material = Enum.Material.SmoothPlastic
	band.Anchored = true
	band.CanCollide = false
	band.CanQuery = false
	band.Parent = model
	-- A thin wisp of signal smoke so crates read across the field.
	local attachment = Instance.new("Attachment")
	attachment.Position = Vector3.new(0, size.Y / 2, 0)
	attachment.Parent = box
	local smoke = Instance.new("ParticleEmitter")
	smoke.Name = "Signal"
	smoke.Color = ColorSequence.new(stats.color, Color3.fromRGB(200, 200, 200))
	smoke.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.55),
		NumberSequenceKeypoint.new(1, 1),
	})
	smoke.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4 * M),
		NumberSequenceKeypoint.new(1, 1.4 * M),
	})
	smoke.Lifetime = NumberRange.new(2.2, 3)
	smoke.Enabled = false
	smoke.SpreadAngle = Vector2.new(8, 8)
	smoke.Acceleration = Vector3.new(0.6 * M, 0, 0)
	smoke.LightEmission = 0
	smoke.Parent = attachment
	model.PrimaryPart = box
	model:SetAttribute("Kind", kind)
	dress(model)
	return model, smoke
end

-- The port uses one emitter per pallet. Step its density and rise in bands
-- so a cooling crate does not replicate particle properties every frame.
local SIGNAL_STEPS = 20
local function signal(supply: Supply, progress: number)
	local strength = math.round(PickupRules.signal(progress) * SIGNAL_STEPS) / SIGNAL_STEPS
	if supply.signalStrength == strength then
		return
	end
	supply.signalStrength = strength
	local smoke = supply.signal
	smoke.Enabled = strength > 0
	if strength > 0 then
		smoke.Rate = 4 * strength
		local rise = math.sqrt(strength) * M
		smoke.Speed = NumberRange.new(1.2 * rise, 1.8 * rise)
	end
end

-- view.rs keeps the pallet on the ground between loads. A stand-in crate
-- without a pallet is hidden as a whole while the load is unavailable.
local function stock(supply: Supply, cooldown: number)
	local ready = cooldown <= 0
	supply.available = ready
	supply.cooldown = cooldown
	supply.cooldownDuration = cooldown
	supply.model:SetAttribute("Available", ready)
	for _, child in supply.model:GetDescendants() do
		if
			child:IsA("BasePart")
			and not child:GetAttribute("StandIn")
			and child.Name ~= "pallet"
		then
			child.Transparency = if ready then 0 else 1
		end
	end
	signal(supply, if ready then 1 else 0)
end

-- Builds the drops' meshes (yields), then dresses the crates already on the field.
function Pickups.prepare()
	MapVisuals.preparePickups()
	for _, supply in Pickups.list do
		dress(supply.model)
	end
end

function Pickups.build()
	for _, supply in Pickups.list do
		supply.model:Destroy()
	end
	Pickups.list = {}
	for index, placement in Arena.map.pickups do
		local at = Vector3.new(placement.x * M, 0, placement.z * M)
		-- simulation.rs reset assigns ids to the covers, then the pickups.
		local model, smoke = crate(placement.kind, at, #Arena.map.cover + index)
		model.Parent = Arena.folder
		local supply = {
			kind = placement.kind,
			position = at,
			available = true,
			cooldown = 0,
			cooldownDuration = 0,
			signal = smoke,
			signalStrength = -1,
			model = model,
		}
		table.insert(Pickups.list, supply)
		stock(supply, if placement.kind == "Laser" then Config.LaserDefense.initialDelay else 0)
	end
end

local function canCollect(tank: Tanks.Tank, kind: string): boolean
	return PickupRules.canCollect(
		tank,
		kind,
		if kind == "Repair" then Tanks.maxHealth(tank) else 0,
		Arena.map.rules.ammoCrateMultiplier
	)
end

local function collect(tank: Tanks.Tank, supply: Supply)
	local kind = supply.kind
	local stats = Config.Pickups[kind]
	local duration = stats.duration * Arena.map.rules.powerUpMultiplier
	local label = if duration > 0 then `{stats.name} · {duration}s` else stats.name
	if stats.ammo then
		local weapon = Config.Weapons[stats.ammo]
		local had = tank.ammo[stats.ammo] or 0
		local hadAdvanced = false
		for _, count in tank.ammo do
			if count > 0 then
				hadAdvanced = true
			end
		end
		-- The stress levels' crates hold (and tanks carry) more (pickups.rs).
		local boost = Arena.map.rules.ammoCrateMultiplier
		local now = math.min(weapon.carryLimit * boost, had + weapon.perCrate * boost)
		tank.ammo[stats.ammo] = now
		label = string.format("+%d %s", now - had, weapon.unit)
		-- A player with only Standard aboard loads the new rounds straight away.
		if not tank.isBot and not hadAdvanced then
			tank.selected = stats.ammo
		end
	elseif kind == "Repair" then
		tank.hp = Tanks.maxHealth(tank)
	elseif kind == "Shield" then
		tank.shield = Config.Combat.shieldCapacity
		tank.shieldTime = duration
	elseif kind == "Rapid" then
		tank.rapid = duration
	elseif kind == "Speed" then
		tank.speed = duration
	elseif kind == "Laser" then
		tank.laser = duration
	end
	tank.record.stats.pickups += 1
	stock(
		supply,
		if kind == "Laser" then Config.LaserDefense.respawn else Config.PickupRespawnSeconds
	)
	Tanks.publish(tank)
	Tanks.notice(tank, label, stats.color, kind)
	Effect:FireAllClients({
		kind = "pickup",
		position = Relief.lift(supply.position),
		color = stats.color,
		tankId = tank.id,
	})
end

-- Read each live hull once, as simulation.rs does for pickup_tank_positions.
local order: { number } = {}
local positions: { [number]: Vector3 } = {}
local PLANAR = Vector3.new(1, 0, 1)
function Pickups.step(dt: number)
	local last = PickupRules.seatOrder(Tanks.list, Config.SoloActive, order)
	table.clear(positions)
	for i, tank in Tanks.list do
		local at = tank.alive and Tanks.position(tank)
		if at then
			positions[i] = at * PLANAR
		end
	end
	for _, supply in Pickups.list do
		if not supply.available then
			supply.cooldown -= dt
			if supply.cooldown <= 0 then
				stock(supply, 0)
			else
				signal(supply, 1 - supply.cooldown / supply.cooldownDuration)
			end
			continue
		end
		for seat = 1, last do
			local i = order[seat]
			local at = i and positions[i]
			if at and (at - supply.position).Magnitude < Config.PickupRadius then
				local tank = Tanks.list[i]
				if canCollect(tank, supply.kind) then
					collect(tank, supply)
					break
				end
			end
		end
	end
end

Pickups.canCollect = canCollect
return Pickups
