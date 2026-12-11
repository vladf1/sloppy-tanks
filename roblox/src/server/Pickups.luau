-- Supply crates (pickups.rs): military supply on the field, each kind marked by a
-- painted band and a wisp of signal smoke in its colour. A crate a tank can use is
-- taken on contact and returns after a while.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Net = require(Shared.Net)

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
	local place = CFrame.new(box.Position.X, 0, box.Position.Z) * box.CFrame.Rotation
	if MapVisuals.dressPickup(model:GetAttribute("Kind"), model, place) then
		local attachment = box:FindFirstChildOfClass("Attachment")
		if attachment then
			attachment.WorldPosition = (place * CFrame.new(SMOKE_MARKER * M)).Position
		end
	end
end

local function crate(kind: string, at: Vector3): Model
	local stats = Config.Pickups[kind]
	local model = Instance.new("Model")
	model.Name = "Supply_" .. kind
	-- Ammunition and the laser set come in steel cases, the rest in wooden crates.
	local steel = stats.ammo ~= nil or kind == "Laser"
	local size = if steel then Vector3.new(1.3, 0.9, 0.8) * M else Vector3.new(1.4, 1.0, 1.1) * M
	local box = Instance.new("Part")
	box.Name = "Crate"
	box.Size = size
	box.CFrame = CFrame.new(at + Vector3.new(0, size.Y / 2, 0))
		* CFrame.Angles(0, math.rad(math.random(-20, 20)), 0)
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
	smoke.Rate = 4
	smoke.Speed = NumberRange.new(1.2 * M, 1.8 * M)
	smoke.SpreadAngle = Vector2.new(8, 8)
	smoke.Acceleration = Vector3.new(0.6 * M, 0, 0)
	smoke.LightEmission = 0
	smoke.Parent = attachment
	model.PrimaryPart = box
	model:SetAttribute("Kind", kind)
	dress(model)
	return model
end

local function setVisible(supply: Supply, visible: boolean)
	for _, child in supply.model:GetDescendants() do
		if child:IsA("BasePart") and not child:GetAttribute("StandIn") then
			child.Transparency = if visible then 0 else 1
		elseif child:IsA("ParticleEmitter") then
			child.Enabled = visible
		end
	end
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
	for _, placement in Arena.map.pickups do
		local at = Vector3.new(placement.x * M, 0, placement.z * M)
		local model = crate(placement.kind, at)
		model.Parent = Arena.folder
		local supply = {
			kind = placement.kind,
			position = at,
			available = true,
			cooldown = 0,
			model = model,
		}
		table.insert(Pickups.list, supply)
		if placement.kind == "Laser" then
			supply.available = false
			supply.cooldown = Config.LaserDefense.initialDelay
			setVisible(supply, false)
		end
	end
end

-- Whether the tank can use this crate: no repair at full hull, no ammunition past the
-- carry limit.
local function canCollect(tank: Tanks.Tank, kind: string): boolean
	local stats = Config.Pickups[kind]
	if kind == "Repair" then
		return tank.hp < Tanks.maxHealth(tank) - 0.5
	end
	if stats.ammo then
		if tank.vehicle == "Humvee" then
			return false
		end
		local weapon = Config.Weapons[stats.ammo]
		return (tank.ammo[stats.ammo] or 0)
			< weapon.carryLimit * Arena.map.rules.ammoCrateMultiplier
	end
	return true
end

local function collect(tank: Tanks.Tank, supply: Supply)
	local kind = supply.kind
	local stats = Config.Pickups[kind]
	local duration = stats.duration * Arena.map.rules.powerUpMultiplier
	local label = stats.name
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
	supply.available = false
	supply.cooldown = if kind == "Laser"
		then Config.LaserDefense.respawn
		else Config.PickupRespawnSeconds
	setVisible(supply, false)
	Tanks.publish(tank)
	Tanks.notice(tank, label, stats.color)
	Effect:FireAllClients({
		kind = "pickup",
		position = supply.position,
		color = stats.color,
		tankId = tank.id,
	})
end

function Pickups.step(dt: number)
	for _, supply in Pickups.list do
		if not supply.available then
			supply.cooldown -= dt
			if supply.cooldown <= 0 then
				supply.available = true
				setVisible(supply, true)
			end
			continue
		end
		for _, tank in Tanks.list do
			local at = tank.alive and Tanks.position(tank)
			if at then
				-- The original's rule: the crate's centre within the radius of the hull's
				-- (simulation.rs), whatever the vehicle's size.
				if
					((at - supply.position) * Vector3.new(1, 0, 1)).Magnitude
						< Config.PickupRadius
					and canCollect(tank, supply.kind)
				then
					collect(tank, supply)
					break
				end
			end
		end
	end
end

Pickups.canCollect = canCollect
return Pickups
