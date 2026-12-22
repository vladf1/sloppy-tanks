-- Tank identities and lives. A tank record outlives its models: respawning builds a
-- new model for the same record, which keeps its score and team, while a life's rank,
-- ammunition and power-ups start again (as in the original's tank_lifecycle.rs).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AceHunt = require(Shared.AceHunt)
local CombatRecord = require(Shared.CombatRecord)
local Arcade = require(Shared.Arcade)
local CareerStore = require(script.Parent.CareerStore)
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local Ramming = require(Shared.Ramming)
local Relief = require(Shared.Relief)
local Solo = require(Shared.Solo)
local Spawn = require(Shared.Spawn)
local TankVisuals = require(Shared.TankVisuals)
local TankModel = require(Shared.TankModel)
local WreckFire = require(Shared.WreckFire)

local TankFinish = require(Shared.TankFinish)
local Arena = require(script.Parent.Arena)

local M = Config.M
local Knockback = Net.remote("Knockback")
local Feed = Net.remote("Feed")
local Effect = Net.remote("Effect")
local Hurt = Net.remote("Hurt")
local Notice = Net.remote("Notice")

local Tanks = {}

export type Tank = {
	id: number,
	name: string,
	team: number,
	vehicle: string,
	player: Player?,
	isBot: boolean,
	soloSlot: number?,
	brain: any,
	model: Model?,
	alive: boolean,
	life: number,
	hp: number,
	shield: number, -- shield points left
	shieldTime: number,
	rapid: number,
	speed: number,
	laser: number, -- seconds of laser defense left
	laserReady: number, -- os.clock() when the laser can zap again
	xp: number,
	lastCombat: number,
	ammo: { [string]: number },
	selected: string,
	cooldown: number,
	mineCooldown: number,
	aim: number,
	firing: boolean,
	pressedAim: number?,
	previousPosition: Vector3?,
	inputSequence: number,
	inputExpires: number,
	drive: number,
	heading: number,
	protection: number,
	respawnAt: number?,
	openingSlot: number?,
	kills: number,
	deaths: number,
	damageDealt: number,
	-- The round's tallies for the battle report (combat_record.rs): kills in this life
	-- and the most in any, when this life began and the longest finished one, and the
	-- projectiles fired and the direct hits on enemies among them.
	lifeKills: number,
	bestLifeKills: number,
	lifeStartedAt: number,
	longestLife: number,
	shots: number,
	directHits: number,
	record: CombatRecord.Record,
	participated: boolean,
	wantsVehicle: string?,
}

Tanks.list = {} :: { Tank }
Tanks.folder = nil :: Folder?
-- (victim, killer?, weapon?) after a kill counts; Match keeps the score.
Tanks.onKill = nil :: ((Tank, Tank?, string?) -> ())?
Tanks.acceptingRespawns = true
-- (victim, attacker?, weapon?) for every blow the victim takes; Bots notices its shooter.
Tanks.onHit = nil :: ((Tank, Tank?, string?) -> ())?

local nextId = 0
-- Give each human spawn a fresh sequence range, including across rounds.
-- One attribute per spawn keeps a model reference off every 20 Hz input.
-- At 20 Hz this leaves over nine days of continuous input in a single life.
local INPUT_RANGE = 2 ^ 24
local nextInputBase = 0
local reinforcementDelay = 0
local byModelMap: { [Instance]: Tank } = {}
local spawnQueryFolder: Instance? = nil
-- A sinking wreck piece ends this far below the ground beyond its own height (view.rs
-- SINK_MARGIN).
local SINK_MARGIN = 0.03 * M

local function now(): number
	return os.clock()
end

function Tanks.init()
	local old = workspace:FindFirstChild("Tanks")
	if old then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "Tanks"
	folder.Parent = workspace
	Tanks.folder = folder
end

function Tanks.create(options: {
	name: string,
	team: number,
	vehicle: string,
	player: Player?,
	isBot: boolean,
	soloSlot: number?,
}): Tank
	nextId += 1
	local tank: Tank = {
		id = nextId,
		name = options.name,
		team = options.team,
		vehicle = options.vehicle,
		player = options.player,
		isBot = options.isBot,
		soloSlot = options.soloSlot,
		brain = nil,
		model = nil,
		alive = false,
		life = 0,
		hp = 0,
		shield = 0,
		shieldTime = 0,
		rapid = 0,
		laser = 0,
		laserReady = 0,
		speed = 0,
		xp = 0,
		lastCombat = 0,
		ammo = {},
		selected = "Standard",
		cooldown = 0,
		mineCooldown = 0,
		aim = 0,
		firing = false,
		pressedAim = nil,
		inputSequence = 0,
		inputExpires = 0,
		drive = 0,
		heading = 0,
		protection = 0,
		respawnAt = now(),
		kills = 0,
		deaths = 0,
		damageDealt = 0,
		lifeKills = 0,
		bestLifeKills = 0,
		lifeStartedAt = now(),
		longestLife = 0,
		shots = 0,
		directHits = 0,
		record = CombatRecord.new(),
		participated = false,
		wantsVehicle = nil,
	}
	table.insert(Tanks.list, tank)
	return tank
end

function Tanks.maxHealth(tank: Tank): number
	local rank = Config.rankFor(tank.xp)
	if Config.SoloActive then
		return Solo.health(
			Config.Vehicles[tank.vehicle].health,
			tank.isBot,
			Arena.map.rules.humanHealthMultiplier,
			rank.health
		)
	end
	-- The stress levels give players a near-invulnerable hull (stress_test_level.rs).
	local level = if tank.isBot then 1 else Arena.map.rules.humanHealthMultiplier
	return Config.Vehicles[tank.vehicle].health * rank.health * level
end

-- The weapon the next shot uses: the selected ammunition while it lasts.
function Tanks.equipped(tank: Tank): string
	if tank.vehicle == "Humvee" then
		return "Tow"
	end
	if tank.selected ~= "Standard" and (tank.ammo[tank.selected] or 0) > 0 then
		return tank.selected
	end
	return "Standard"
end

function Tanks.select(tank: Tank, weapon: string)
	if weapon == "Standard" or (tank.ammo[weapon] or 0) > 0 then
		tank.selected = weapon
	elseif tank.player then
		Tanks.notice(tank, string.upper(weapon) .. " EMPTY — collect an ammo crate")
	end
end

-- Step through the stocked ammunition, Standard included (Q / E).
function Tanks.cycle(tank: Tank, direction: number)
	local order = Config.AmmoOrder
	local index = table.find(order, Tanks.equipped(tank)) or 1
	for _ = 1, #order do
		index = (index - 1 + direction) % #order + 1
		local weapon = order[index]
		if weapon == "Standard" or (tank.ammo[weapon] or 0) > 0 then
			tank.selected = weapon
			return
		end
	end
end

function Tanks.byModel(model: Instance?): Tank?
	if not model then
		return nil
	end
	local cached = byModelMap[model]
	if cached and cached.model == model then
		return cached
	end
	for _, tank in Tanks.list do
		if tank.model == model then
			byModelMap[model] = tank
			return tank
		end
	end
	return nil
end

-- The tank a hit part belongs to, alive or not.
function Tanks.ofPart(instance: Instance): Tank?
	local folder = Tanks.folder
	if not folder then
		return nil
	end
	local node: Instance? = instance
	while node and node.Parent ~= folder do
		node = node.Parent
	end
	return Tanks.byModel(node)
end

-- Where `tank` is for the rules: its hull's middle over the level plane (Relief).
function Tanks.position(tank: Tank): Vector3?
	local model = tank.model
	local hull = model and model.PrimaryPart
	return hull and Relief.level(hull.Position)
end

local SIGHT_HEIGHT = 1 * M -- simulation.rs `visible` casts this high over the ground

local sightParams = RaycastParams.new()
sightParams.FilterType = Enum.RaycastFilterType.Include
local sightCover: Instance? = nil

-- Whether cover leaves a sight line from `from` to `to` (simulation.rs `visible`): tanks
-- never block sight.
function Tanks.visible(from: Vector3, to: Vector3): boolean
	local cover = Arena.coverFolder
	if not cover then
		return true
	end
	local origin = Vector3.new(from.X, SIGHT_HEIGHT, from.Z)
	local offset = Vector3.new(to.X, SIGHT_HEIGHT, to.Z) - origin
	if offset.Magnitude < 0.01 * M then
		return true
	end
	if sightCover ~= cover then
		sightCover = cover
		sightParams.FilterDescendantsInstances = { cover }
	end
	return workspace:Raycast(origin, offset, sightParams) == nil
end

-- Spawn slots round a lane: the lane itself, then hull-sized steps sideways along the
-- team's edge and forward toward the middle, nearest first. Five lanes seat five tanks;
-- a team of fifteen respawning together needs the rest.
local SPAWN_GAP = 1 * M -- clear ground between neighbouring hulls
local SPAWN_SLOTS: { Vector2 } = {} -- (forward, sideways) in hull lengths and widths
for forward = 0, 3 do
	for _, side in { 0, 1, -1, 2, -2 } do
		table.insert(SPAWN_SLOTS, Vector2.new(forward, side))
	end
end
table.sort(SPAWN_SLOTS, function(a, b)
	return a.X * a.X * 2 + a.Y * a.Y < b.X * b.X * 2 + b.Y * b.Y
end)

-- Loose pieces never keep a tank from spawning or a pickup from landing: broken cover's
-- debris, which tanks drive through, and a timber wall's fallen members, which they shove.
local LOOSE_GROUPS = { Debris = true, Timber = true, TimberThrough = true }

local spawnQuery = OverlapParams.new()
spawnQuery.FilterType = Enum.RaycastFilterType.Include

local function overlapsSpawn(cframe: CFrame, size: Vector3, gap: number, part: BasePart): boolean
	local relative = cframe:ToObjectSpace(part.CFrame)
	local half = part.Size / 2
	local x, y, z = relative.XVector, relative.YVector, relative.ZVector
	local extentX = math.abs(x.X) * half.X + math.abs(y.X) * half.Y + math.abs(z.X) * half.Z
	local extentZ = math.abs(x.Z) * half.X + math.abs(y.Z) * half.Y + math.abs(z.Z) * half.Z
	return math.abs(relative.X) < size.X / 2 + extentX + gap
		and math.abs(relative.Z) < size.Z / 2 + extentZ + gap
end

-- Whether a hull of `size` placed at `cframe` (its footprint centre on the ground) would
-- overlap another tank or wreck, or solid cover, or poke past the arena's edge.
local function spawnBlocked(cframe: CFrame, size: Vector3, gap: number): boolean
	local reach = math.max(size.X, size.Z) / 2 + gap
	local half = Arena.half()
	if math.abs(cframe.X) + reach > half or math.abs(cframe.Z) + reach > half then
		return true
	end
	-- A hull built this very step may be missing from the spatial index. Wrecks
	-- also include detached colliders that have no place in the shell query.
	local folder = Tanks.folder
	for _, model in if folder then folder:GetChildren() else {} do
		if model:IsA("Model") then
			if model:GetAttribute("Wreck") then
				for _, piece in model:GetChildren() do
					if
						piece:IsA("BasePart")
						and piece.CanCollide
						and overlapsSpawn(cframe, size, gap, piece)
					then
						return true
					end
				end
			elseif model.PrimaryPart and overlapsSpawn(cframe, size, gap, model.PrimaryPart) then
				return true
			end
		end
	end
	-- Solid cover and stumps; the ground and its paint lie below the box, and loose
	-- debris never collides with tanks.
	if not Arena.folder then
		return false
	end
	if spawnQueryFolder ~= Arena.folder then
		spawnQueryFolder = Arena.folder
		spawnQuery.FilterDescendantsInstances = { Arena.folder }
	end
	local box = cframe * CFrame.new(0, 0.5 + size.Y / 2, 0)
	local padded = size + Vector3.new(gap, 0, gap)
	for _, part in workspace:GetPartBoundsInBox(box, padded, spawnQuery) do
		if part.CanCollide and not LOOSE_GROUPS[part.CollisionGroup] then
			return true
		end
	end
	return false
end

-- Keep the authored opening whenever the hull fits. Respawns rank the
-- lanes like the web game, then find room for the hull beside any wrecks.
local function chooseSpawn(tank: Tank, heading: number): Vector3
	if Config.SoloActive then
		return Solo.spawn(tank.soloSlot, Arena.map.scale)
	end
	local stats = Config.Vehicles[tank.vehicle]
	local size = Vector3.new(stats.width, stats.height, stats.length)
	local orientation = Driving.orientation(heading)
	if tank.openingSlot ~= nil then
		local at = Spawn.opening(tank.team, tank.openingSlot, Arena.map.scale)
		-- The second row can have slightly less than a metre of clearance.
		if not spawnBlocked(CFrame.new(at) * orientation, size, 0) then
			return at
		end
	end
	local lanes = Layout.spawns(tank.team, Arena.map.scale)
	local enemies, allies = {}, {}
	for _, other in Tanks.list do
		local position = other.alive and Tanks.position(other)
		if position then
			table.insert(if other.team == tank.team then allies else enemies, position)
		end
	end
	local scored = {}
	for index, lane in lanes do
		local at = Vector3.new(lane.X * M, 0, lane.Y * M)
		table.insert(
			scored,
			{ at = at, score = Spawn.score(at, enemies, allies, Tanks.visible), index = index }
		)
	end
	table.sort(scored, function(a, b)
		if a.score == b.score then
			return a.index < b.index
		end
		return a.score > b.score
	end)
	local forward = Vector3.new(if tank.team == 1 then 1 else -1, 0, 0)
	local sideways = Vector3.new(forward.Z, 0, -forward.X)
	for _, lane in scored do
		for _, slot in SPAWN_SLOTS do
			local at = lane.at
				+ forward * slot.X * (stats.length + SPAWN_GAP)
				+ sideways * slot.Y * (stats.width + SPAWN_GAP)
			if not spawnBlocked(CFrame.new(at) * orientation, size, SPAWN_GAP) then
				return at
			end
		end
	end
	-- Every slot is taken (a crowded level): the best lane, as before.
	return scored[1].at
end

local function setAttr(model: Model, name: string, value: any)
	if model:GetAttribute(name) ~= value then
		model:SetAttribute(name, value)
	end
end

local function tenth(seconds: number): number
	if seconds <= 0 then
		return 0
	end
	return math.ceil(seconds * 10) / 10
end

function Tanks.publish(tank: Tank)
	local model = tank.model
	if not model then
		return
	end
	setAttr(model, "Health", math.max(0, math.ceil(tank.hp)))
	setAttr(model, "MaxHealth", math.ceil(Tanks.maxHealth(tank)))
	setAttr(model, "Shield", math.ceil(tank.shield))
	setAttr(model, "Protected", tank.protection > 0)
	local rank, rankIndex = Config.rankFor(tank.xp)
	setAttr(model, "RankIndex", rankIndex)
	-- Other tanks' bars only need to know whether the shield is active.
	-- Bots never have a driver who needs a countdown or ammunition display.
	if tank.isBot then
		setAttr(model, "ShieldTime", if tank.shieldTime > 0 then 1 else 0)
		return
	end
	setAttr(model, "ShieldTime", tenth(tank.shieldTime))
	setAttr(model, "Rapid", tenth(tank.rapid))
	setAttr(model, "Laser", tenth(tank.laser))
	setAttr(model, "Boost", tenth(tank.speed))
	setAttr(model, "Rank", rank.name)
	setAttr(model, "Xp", tank.xp)
	setAttr(model, "Selected", Tanks.equipped(tank))
	setAttr(model, "MineCooldown", tenth(tank.mineCooldown))
	for _, weapon in Config.AmmoOrder do
		if weapon ~= "Standard" then
			setAttr(model, "Ammo_" .. weapon, tank.ammo[weapon] or 0)
		end
	end
end

function Tanks.spawn(tank: Tank, reinforcement: Vector3?)
	if tank.wantsVehicle then
		tank.vehicle = tank.wantsVehicle
		tank.wantsVehicle = nil
	end
	-- add_tank starts the hull at zero with only its turret downfield.
	-- respawn keeps both headings, including the first tick before driving.
	local returning = reinforcement ~= nil or tank.deaths > 0
	local heading = if returning then tank.heading else 0
	local at = reinforcement or chooseSpawn(tank, heading)
	tank.openingSlot = nil
	local model = TankModel.build(tank.vehicle, tank.team, at, heading)
	local hull = model.PrimaryPart :: BasePart
	Driving.stand(model, heading, hull.Position.Y - at.Y)
	model:SetAttribute("TankId", tank.id)
	model:SetAttribute("DisplayName", tank.name)
	model:SetAttribute("OwnerUserId", if tank.player then tank.player.UserId else 0)
	TankVisuals.dress(model)
	if tank.player then
		nextInputBase += INPUT_RANGE
		tank.inputSequence = nextInputBase
		tank.inputExpires = 0
		model:SetAttribute("InputBase", nextInputBase)
		TankFinish.apply(model, tank.player:GetAttribute("CareerFinish"))
	end
	model:SetAttribute("IsBot", tank.isBot)
	if tank.model then
		byModelMap[tank.model] = nil
	end
	tank.model = model
	byModelMap[model] = tank
	tank.alive = true
	tank.life += 1
	tank.lifeKills = 0
	tank.lifeStartedAt = now()
	tank.xp = 0
	tank.hp = Tanks.maxHealth(tank)
	tank.shield, tank.shieldTime, tank.rapid, tank.speed = 0, 0, 0, 0
	tank.laser, tank.laserReady = 0, 0
	tank.ammo = {}
	tank.selected = if tank.vehicle == "Humvee" then "Tow" else "Standard"
	tank.cooldown = 0
	tank.lastCombat = tank.lifeStartedAt
	tank.previousPosition = nil
	tank.drive = 0
	tank.mineCooldown = 0
	if not returning then
		tank.aim = if tank.team == 1 then math.pi / 2 else -math.pi / 2
	end
	tank.heading = heading
	tank.firing = false
	tank.pressedAim = nil
	tank.protection = Config.Match.spawnProtection
	tank.respawnAt = nil
	Tanks.publish(tank)
	model.Parent = Tanks.folder
	for _, p in model:GetDescendants() do
		if p:IsA("BasePart") then
			p.CollisionGroup = "Tanks"
		end
	end
	Tanks.assertOwner(tank)
	model:SetAttribute("Aim", tank.aim)
	if tank.player then
		tank.player:SetAttribute("TankId", tank.id)
	end
end

-- How tall the drawn parts of `root`'s assembly in `model` stand (studs).
local function assemblyHeight(model: Model, root: BasePart): number
	local top, bottom = -math.huge, math.huge
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") and part.Transparency < 1 and part:GetRootPart() == root then
			local frame, half = part.CFrame, part.Size / 2
			local reach = math.abs(frame.RightVector.Y) * half.X
				+ math.abs(frame.UpVector.Y) * half.Y
				+ math.abs(frame.LookVector.Y) * half.Z
			top = math.max(top, frame.Y + reach)
			bottom = math.min(bottom, frame.Y - reach)
		end
	end
	return if top > bottom then top - bottom else root.Size.Y
end

-- Sinks a wreck piece (`root`, with everything welded to it) out of sight over its
-- last second, as the original's cleanup does (debris_cleanup.rs).
local function sink(model: Model, root: BasePart)
	local depth = assemblyHeight(model, root) + SINK_MARGIN
	-- Leave no fixed obstacle while the last visible part sinks.
	root.CanCollide = false
	root.CanQuery = false
	root.Anchored = true
	TweenService:Create(
		root,
		TweenInfo.new(WreckFire.CLEANUP_SECONDS, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{ CFrame = root.CFrame - Vector3.new(0, depth, 0) }
	):Play()
end

-- How a destroyed tank comes apart (crates/core's sim/wrecks.rs `break_tank`): one
-- death in five is a quiet burnout whose hull holds and only hops; the rest break up,
-- the heavy hull shoved a little one way and the turret (with its gun, or the gun
-- apart in DETACHED_GUN of them) thrown WRECK_SEPARATION metres the other, mostly along
-- x so the pieces part across the overhead view, a quarter of turrets flung high by
-- the ammunition cooking off. Metres, seconds and radians.
local WRECK_SEPARATION = { 2.5, 5.0 }
local HULL_SHOVE = 0.35
local GUN_DROP = 2.0
local THROW_ANGLE = 0.45
local DETACHED_GUN = 0.4
local COOK_OFF_CHANCE = 0.25
-- Roblox gives the turret a higher arc and faster tumble. The landing
-- target stays the same, and the flight time still drives cleanup.
local HULL_PEAK = { 0.5, 1.2 }
local TURRET_PEAK = { 3.2, 5.2 }
local COOK_OFF_PEAK = { 6.0, 8.0 }
local BURNOUT_HOP = 0.35
local PIECE_SPIN = { 9.0, 14.0 }
local HULL_SPIN = { 0.8, 1.6 }
local HULL_TIP = 0.35
local BURNOUT_PITCH = 0.85
-- Where a landing blocked by cover looks next (m), in turn.
local CLEAR_LANDINGS = {
	{ 2.5, 0 },
	{ -2.5, 0 },
	{ 0, 2.5 },
	{ 0, -2.5 },
	{ 4, 4 },
	{ -4, 4 },
	{ 4, -4 },
	{ -4, -4 },
}
-- A landing keeps this far (m) from cover and from the arena's edge.
local LANDING_CLEARANCE = 1.5
local LANDING_EDGE = 3
-- The original's gravity (simulation_rules.rs GRAVITY, m/s²), lighter than Roblox's: a
-- wreck piece keeps its lift after landing so the tracks can overcome ground friction.
local WRECK_GRAVITY = 22
local LANDED_HEIGHT = 0.3
-- Wreck steel grips the ground and barely bounces (`add_wreck_piece`'s collider; the
-- live hull is frictionless for its tracks' mover). Every thrown piece takes it: a
-- turret on plain plastic bounced and rolled on its spin 2.5 to 3 m past where it
-- landed, twice the original's spread from the hull.
local WRECK_FRICTION = 0.95
local WRECK_ELASTICITY = 0.05
-- A whole hull (a burnout's) rests longer than a broken one (WHOLE_WRECK_REST).
local WHOLE_WRECK_REST = 11
-- A wreck's paint is scorched: soot over most of it with only a trace of the team's
-- colour left (wreck_model.rs's scorched paint, the presentation darkening it). A
-- textured piece's texture ignores the part's colour: the wreck drops it, as the
-- original repaints its camouflage (`burn_paint`), for ash under its soot, ASH_SCORCH
-- of the way to SOOT. The clients then char the vertex-coloured paint itself
-- (WreckChar.luau); this darkening holds where they cannot.
local SOOT = Color3.fromRGB(46, 43, 40)
local SCORCH = 0.5
local ASH = Color3.fromHex("b3aba1")
local ASH_SCORCH = 0.5

-- The match's stand-in seed for which deaths are burnouts (WreckFire.burnout).
local DESTRUCTION_SEED = Random.new():NextInteger(0, 0x7fffffff)
-- A check may force the next death's style ("burnout" or "breakup").
Tanks.forcedDeath = nil :: string?

local throwRandom = Random.new()
local function between(range: { number }): number
	return throwRandom:NextNumber(range[1], range[2])
end

local landingQuery = OverlapParams.new()
landingQuery.FilterType = Enum.RaycastFilterType.Include

-- Whether a piece landing at (x, z) metres would land on solid cover.
local function landingBlocked(x: number, z: number): boolean
	if not Arena.folder then
		return false
	end
	landingQuery.FilterDescendantsInstances = { Arena.folder }
	local box = CFrame.new(x * M, 2 * M, z * M)
	local reach = 2 * LANDING_CLEARANCE * M
	for _, part in workspace:GetPartBoundsInBox(box, Vector3.new(reach, 3 * M, reach), landingQuery) do
		if part.CanCollide and not LOOSE_GROUPS[part.CollisionGroup] then
			return true
		end
	end
	return false
end

-- Where a piece aimed at (x, z) metres lands: inside the arena, clear of cover.
local function landing(x: number, z: number): (number, number)
	local edge = Arena.half() / M - LANDING_EDGE
	x, z = math.clamp(x, -edge, edge), math.clamp(z, -edge, edge)
	if not landingBlocked(x, z) then
		return x, z
	end
	for _, offset in CLEAR_LANDINGS do
		local nx = math.clamp(x + offset[1], -edge, edge)
		local nz = math.clamp(z + offset[2], -edge, edge)
		if not landingBlocked(nx, nz) then
			return nx, nz
		end
	end
	return x, z
end

-- As in sim/wrecks.rs, every solid piece stays dynamic until cleanup. Let the
-- physics solver put it to sleep so a tank can wake and push it after landing.
local function release(root: BasePart)
	root.Massless = false
	root.CanCollide = true
	root.CollisionGroup = if Relief.active then "Wreck" else "Tanks"
	root.Anchored = false
	local props = root.CustomPhysicalProperties
	root.CustomPhysicalProperties = PhysicalProperties.new(
		if props then props.Density else 1,
		WRECK_FRICTION,
		WRECK_ELASTICITY,
		1,
		1
	)
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	local attachment = Instance.new("Attachment")
	attachment.Name = "WreckLift"
	attachment.Parent = root
	local lift = Instance.new("VectorForce")
	lift.Name = "WreckLift"
	lift.Attachment0 = attachment
	lift.RelativeTo = Enum.ActuatorRelativeTo.World
	lift.ApplyAtCenterOfMass = true
	lift.Force = Vector3.new(0, root.AssemblyMass * (workspace.Gravity - WRECK_GRAVITY * M), 0)
	lift.Parent = root
end

-- As with MovableCover, solve the contact alongside the player's tracks. With
-- the wreck on the server and the tank on the client even a loose hull can pin it.
-- Allow about 0.2 seconds at Scout speed for the handoff. Waiting for contact
-- let a fast client drive over a small turret before ownership reached it.
local PUSH_MARGIN = 0.2 * Config.Vehicles.Scout.speed
local PUSH_POLL = 0.05
local function followPusher(root: BasePart)
	local query = OverlapParams.new()
	query.FilterType = Enum.RaycastFilterType.Include
	query.FilterDescendantsInstances = { Tanks.folder }
	local size = root.Size + Vector3.one * (2 * PUSH_MARGIN)
	while root.Parent and not root.Anchored do
		local current = root:GetNetworkOwner()
		local pusher: Player? = nil
		for _, hull in workspace:GetPartBoundsInBox(root.CFrame, size, query) do
			-- Only a live hull has tracks. Prefer the current driver in a pile-up.
			if hull.Name == "Hull" and hull:FindFirstChild("Drive") and not hull.Anchored then
				local driver = hull:GetNetworkOwner()
				if driver and driver == current then
					pusher = driver
					break
				end
				pusher = pusher or driver
			end
		end
		if current ~= pusher then
			pcall(root.SetNetworkOwner, root, pusher)
		end
		task.wait(PUSH_POLL)
	end
end

-- Throw `root`'s assembly to land at (x, z) metres on ground `ground` (studs) after
-- rising `peak` metres, spinning at `spin` (rad/s, world); returns its flight time (s).
local function throw(
	root: BasePart,
	x: number,
	z: number,
	peak: number,
	spin: Vector3,
	ground: number
): number
	local start = root.Position / M
	-- It comes down to rest about LANDED_HEIGHT over the ground (`break_tank`'s 0.3).
	local drop = math.max(start.Y - ground / M - LANDED_HEIGHT, 0)
	local vy = math.sqrt(2 * WRECK_GRAVITY * peak)
	local flight = (vy + math.sqrt(vy * vy + 2 * WRECK_GRAVITY * drop)) / WRECK_GRAVITY
	root.AssemblyLinearVelocity = Vector3.new((x - start.X) / flight, vy, (z - start.Z) / flight)
		* M
	root.AssemblyAngularVelocity = spin
	task.delay(flight, followPusher, root)
	return flight
end

-- A random axis on the sphere (cartwheels and barrel rolls as often as yaw spins),
-- `rate` rad/s about it, its tip about the horizontal axes scaled by `tip`.
local function tumble(rate: number, tip: number): Vector3
	local axisY = throwRandom:NextNumber(-1, 1)
	local azimuth = throwRandom:NextNumber(0, 2 * math.pi)
	local radius = math.sqrt(1 - axisY * axisY)
	return Vector3.new(
		radius * math.cos(azimuth) * rate * tip,
		axisY * rate,
		radius * math.sin(azimuth) * rate * tip
	)
end

-- The dressed barrel and muzzle already travel with the gun.
local function detachGun(model: Model): BasePart?
	local gun = model:FindFirstChild("Barrel") :: BasePart?
	if not gun then
		return nil
	end
	local joint = gun:FindFirstChild("GunJoint")
	if joint then
		joint:Destroy()
	end
	return gun
end

-- A destroyed tank's model becomes a wreck (`break_tank`): scorched, and broken up or
-- hopping whole as above. Each piece lands, rests for the original's WRECK_REST (a
-- whole hull WHOLE_WRECK_REST), then sinks away; the clients' fires read when from
-- `WreckEnds` (server time).
local HUNTER_THROW = 0.25 -- sim/wrecks.rs HUMVEE_THROW
local function wreck(model: Model, burnout: boolean, tank: Tank)
	if tank.player then
		TankFinish.apply(model, nil)
	end
	local hull = model.PrimaryPart
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			child.CanQuery = false
			if child:IsA("MeshPart") and child.TextureID ~= "" then
				child.TextureID = ""
				child.Color = ASH:Lerp(SOOT, ASH_SCORCH)
			elseif child.Name ~= "Hull" then
				child.Color = child.Color:Lerp(SOOT, SCORCH)
			end
		elseif child:IsA("Constraint") then
			child:Destroy()
		end
	end
	model:SetAttribute("Wreck", true)
	model:SetAttribute("Burnout", burnout)
	local pieces: { BasePart } = {}
	local longest = 0
	if hull then
		local origin = hull.Position / M
		local velocity = hull.AssemblyLinearVelocity / M
		local ground = hull.Position.Y - hull.Size.Y / 2
		local turret = model:FindFirstChild("Turret") :: BasePart?
		local joint = hull:FindFirstChild("TurretJoint")
		if burnout or tank.vehicle == "Humvee" or not turret or not joint then
			-- The ammunition goes inside: a jolt, not a launch.
			local hop = BURNOUT_HOP + throwRandom:NextInteger(0, 2) * 0.08
			local pitch = if throwRandom:NextNumber() < 0.5 then BURNOUT_PITCH else -BURNOUT_PITCH
			release(hull)
			local x, z = origin.X + velocity.X * 0.2, origin.Z + velocity.Z * 0.2
			local spin = hull.CFrame.RightVector * pitch + Vector3.yAxis * pitch * 0.15
			local hunter = tank.vehicle == "Humvee" and not burnout
			local push = Vector3.zero
			if hunter then
				local height, tilt, roll, yaw =
					WreckFire.hunterTumble(DESTRUCTION_SEED, tank.id, tank.deaths)
				local c, s = math.cos(tank.heading), math.sin(tank.heading)
				hop = height
				spin = Vector3.new(c * tilt + s * roll, yaw, -s * tilt + c * roll)
				push = Vector3.new(-c * roll + s * tilt, 0, s * roll + c * tilt) * HUNTER_THROW
			end
			local flight = throw(hull, x, z, hop, spin, ground)
			if hunter then
				hull.AssemblyLinearVelocity = (Vector3.new(velocity.X, 0, velocity.Z) * 0.2 + push)
						* M
					+ Vector3.yAxis * hull.AssemblyLinearVelocity.Y
			end
			table.insert(pieces, hull)
			longest = flight + WHOLE_WRECK_REST - WreckFire.WRECK_REST
		else
			joint:Destroy()
			local gun = if throwRandom:NextNumber() < DETACHED_GUN then detachGun(model) else nil
			local separation = between(WRECK_SEPARATION)
			local angle = throwRandom:NextNumber(-THROW_ANGLE, THROW_ANGLE)
			local high = throwRandom:NextNumber() < COOK_OFF_CHANCE
			local throwX, throwZ = math.cos(angle), math.sin(angle)
			local function send(
				root: BasePart,
				side: number,
				drop: number,
				peak: number,
				spin: Vector3
			)
				local x, z = landing(
					origin.X + side * separation * throwX,
					origin.Z + side * separation * throwZ - drop
				)
				release(root)
				-- It comes down as far under or over the hull's foot as the ground does.
				local fall = Relief.height(x * M, z * M) - Relief.height(origin.X * M, origin.Z * M)
				local flight = throw(root, x, z, peak, spin, ground + fall)
				table.insert(pieces, root)
				longest = math.max(longest, flight)
			end
			local turretPeak = if high then COOK_OFF_PEAK else TURRET_PEAK
			local hop, turn = WreckFire.hullTumble(DESTRUCTION_SEED, tank.id, tank.deaths)
			send(
				hull,
				-HULL_SHOVE,
				0,
				hop or between(HULL_PEAK),
				if turn
					then hull.CFrame:VectorToWorldSpace(turn)
					else tumble(between(HULL_SPIN), HULL_TIP)
			)
			send(turret, 1, 0, between(turretPeak), tumble(between(PIECE_SPIN), 1))
			if gun then
				send(gun, 1, GUN_DROP, between(turretPeak), tumble(between(PIECE_SPIN), 1))
			end
		end
	end
	local rest = longest + WreckFire.WRECK_REST
	model:SetAttribute("WreckEnds", workspace:GetServerTimeNow() + rest + WreckFire.CLEANUP_SECONDS)
	task.delay(rest, function()
		if not model.Parent then
			return
		end
		for _, piece in pieces do
			if piece.Parent then
				sink(model, piece)
			end
		end
		task.delay(WreckFire.CLEANUP_SECONDS, function()
			model:Destroy()
		end)
	end)
end

-- sim/veterancy.rs earn_experience. Promotion preserves hull percentage and the
-- fraction of the reload left. The report remembers the peak even after respawn.
local function earnExperience(tank: Tank, amount: number)
	local before = Config.rankFor(tank.xp)
	tank.xp = math.min(tank.xp + amount, Config.Ranks[#Config.Ranks].xp)
	local after, index = Config.rankFor(tank.xp)
	if after ~= before then
		tank.record.stats.rank = math.max(tank.record.stats.rank, index - 1)
		tank.hp = math.min(Tanks.maxHealth(tank), tank.hp * after.health / before.health)
		local reloadScale = before.fireRate / after.fireRate
		tank.cooldown *= reloadScale
		if tank.brain then
			tank.brain.fireDelay *= reloadScale
		end
	end
end

function Tanks.kill(
	victim: Tank,
	killer: Tank?,
	weapon: string?,
	ownerLife: number?,
	launch: Vector3?,
	bounced: boolean?
)
	if not victim.alive then
		return
	end
	victim.alive = false
	victim.deaths += 1
	victim.record.revengeTarget = if killer and killer ~= victim then killer.id else nil
	victim.longestLife = math.max(victim.longestLife, now() - victim.lifeStartedAt)
	victim.hp = 0
	victim.pressedAim = nil
	victim.firing = false
	victim.laser = 0
	victim.ammo = {}
	victim.selected = "Standard"
	-- Solo ends with the player's first death. Bot replacements share one clock.
	victim.respawnAt = if Config.SoloActive then nil else now() + Config.Match.respawnSeconds
	local position = Tanks.position(victim) or Vector3.zero
	local multi, streak = 0, 0
	local feats, firstKO = nil, false
	local ace: AceHunt.Role? = nil
	local marked = false
	if killer and killer ~= victim and killer.team ~= victim.team then
		killer.kills += 1
		if killer.player then
			local metres = if launch
				then ((position - launch) * Vector3.new(1, 0, 1)).Magnitude / M
				else nil
			feats = Arcade.feats(killer.record.revengeTarget == victim.id, bounced == true, metres)
			firstKO = CareerStore.knockout(killer.player)
		end
		local current = CombatRecord.currentLife(killer.alive, killer.life, ownerLife)
		multi = CombatRecord.kill(
			killer.record,
			now(),
			victim.id,
			current,
			killer.hp,
			Tanks.maxHealth(killer),
			weapon
		)
		if current then
			killer.lifeKills += 1
			streak = killer.lifeKills
			if killer.player and killer.model then
				killer.model:SetAttribute("Streak", streak)
			end
			if Tanks.acceptingRespawns and not Config.SoloActive then
				marked = streak == AceHunt.MARKED
				if killer.model then
					setAttr(killer.model, "Hunted", AceHunt.marked(streak) or nil)
				end
				ace = AceHunt.role(streak, victim.lifeKills)
				-- Every feat reaches the feed. Only the first pays at round end.
				killer.record.ace = killer.record.ace or ace
			end
			killer.bestLifeKills = math.max(killer.bestLifeKills, killer.lifeKills)
		end
	end
	Feed:FireAllClients({
		killerId = killer and killer.player and killer.player.UserId,
		victimId = victim.player and victim.player.UserId,
		feats = feats,
		firstKO = firstKO or nil,
		ace = ace,
		marked = marked or nil,
		multi = multi,
		streak = streak,
		killer = killer and killer.name,
		killerTeam = killer and killer.team,
		victim = victim.name,
		victimTeam = victim.team,
		weapon = weapon or "Standard",
		killerBot = killer and killer.isBot,
		victimBot = victim.isBot,
	})
	-- A quiet burnout's hull holds (`tank_burnout`); only a breakup's blast tears the
	-- buildings beside it (damage.rs, the death structure blast): a watchtower's leg, a
	-- cottage's wall.
	local forced = Tanks.forcedDeath
	local burnout = if forced
		then forced == "burnout"
		else WreckFire.burnout(DESTRUCTION_SEED, victim.id, victim.deaths)
	if Tanks.position(victim) and not burnout then
		Arena.blastBuildings(
			position,
			"Death",
			1,
			{ owner = killer, ownerLife = ownerLife, weapon = "Death" }
		)
	end
	-- The clients' fire follows the wreck the model becomes.
	local model = victim.model
	Effect:FireAllClients({
		kind = "tankDeath",
		position = Relief.lift(position),
		team = victim.team,
		model = model,
		burnout = burnout,
	})
	if victim.player then
		Hurt:FireClient(victim.player, {
			died = true,
			model = model,
			killer = killer and killer.name,
			ownGoal = victim == killer,
		})
	end
	-- Humans drive on the owning client. Capture the replicated pose before
	-- the wreck can tumble. Bots already store the driver's heading.
	if victim.player and model and model.PrimaryPart then
		victim.heading = Driving.headingOf(model.PrimaryPart.CFrame)
	end
	victim.model = nil
	if model then
		setAttr(model, "Hunted", nil)
		model:SetAttribute("Health", 0)
		wreck(model, burnout, victim)
	end
	if Tanks.onKill then
		Tanks.onKill(victim, killer, weapon)
	end
end

-- Route all tank damage through here. Allies are immune (they still block shells, which
-- the projectile code decides); a tank may hurt itself with its own blasts.
function Tanks.damage(
	target: Tank,
	amount: number,
	attacker: Tank?,
	weapon: string?,
	toSource: Vector3?,
	ownerLife: number?,
	launch: Vector3?,
	bounced: boolean?
): number
	if not target.alive or amount <= 0 then
		return 0
	end
	-- Ordnance outliving a tank that left the match credits nobody.
	if attacker and not table.find(Tanks.list, attacker) then
		attacker = nil
	end
	if attacker and attacker ~= target and attacker.team == target.team then
		return 0
	end
	if target.protection > 0 then
		return 0
	end
	-- A bot's ordnance is scaled by the room's difficulty, as whoever fired it was
	-- (damage.rs): Easy's bots deal 10% less, Hard's 15% more.
	if attacker and attacker.isBot then
		local scale = (Config.Difficulty[Config.BotDifficulty] or Config.Difficulty.Normal).damage
		amount = if Config.SoloActive
			then Solo.botDamage(amount, target.isBot, scale)
			else amount * scale
	end
	if Tanks.onHit then
		Tanks.onHit(target, attacker, weapon)
	end
	local dealt = amount
	if target.shield > 0 then
		local absorbed = math.min(target.shield, amount)
		target.shield -= absorbed
		amount -= absorbed
		if target.shield <= 0 then
			target.shieldTime = 0
		end
	end
	local hullDamage = math.min(target.hp, amount)
	target.hp -= amount
	target.lastCombat = now()
	if attacker and attacker ~= target then
		attacker.damageDealt += hullDamage
		if attacker.player and hullDamage > 0 then
			Effect:FireClient(attacker.player, { kind = "playerHit" })
		end
		if
			hullDamage > 0 and CombatRecord.currentLife(attacker.alive, attacker.life, ownerLife)
		then
			earnExperience(attacker, hullDamage + (if target.hp <= 0 then Config.KillXp else 0))
		end
	end
	if target.hp <= 0 then
		Tanks.kill(target, attacker, weapon, ownerLife, launch, bounced)
	else
		-- damage.rs: a surviving hull hit emits Hurt. Send its X/Z displacement
		-- to the source at contact, before the client's own tank moves on.
		if target.player and hullDamage > 0 then
			Hurt:FireClient(target.player, { amount = hullDamage, toSource = toSource })
		end
		Tanks.publish(target)
	end
	if attacker and attacker.alive then
		Tanks.publish(attacker)
	end
	return dealt
end

function Tanks.notice(tank: Tank, text: string, color: Color3?, pickup: string?)
	if tank.player then
		Notice:FireClient(tank.player, { text = text, color = color, pickup = pickup })
	end
end

function Tanks.remove(tank: Tank)
	if tank.model then
		byModelMap[tank.model] = nil
		tank.model:Destroy()
		tank.model = nil
	end
	tank.alive = false
	local index = table.find(Tanks.list, tank)
	if index then
		table.remove(Tanks.list, index)
	end
end

-- The physics of a player's hull belong to their client, a bot's to the server. Roblox
-- can drop an assignment (a hull briefly welded to something anchored, a reparent), so
-- it is checked again a few times a second.
function Tanks.assertOwner(tank: Tank)
	local hull = tank.model and tank.model.PrimaryPart
	if not hull or hull.Anchored or not hull:IsDescendantOf(workspace) then
		return
	end
	local player = tank.player
	local owner = if player and player.Parent == Players then player else nil
	local ok, current = pcall(hull.GetNetworkOwner, hull)
	if not ok or current ~= owner then
		pcall(hull.SetNetworkOwner, hull, owner)
	end
end

-- The turret's world yaw for every client to draw (the owner draws its own from input).
-- Small changes are skipped so a still turret costs no replication.
local AIM_PUBLISH_STEP = 0.01 -- radians
function Tanks.publishAim(tank: Tank)
	local model = tank.model
	if not model then
		return
	end
	local shown = model:GetAttribute("Aim")
	if
		type(shown) ~= "number"
		or math.abs(Driving.angleDelta(shown, tank.aim)) > AIM_PUBLISH_STEP
	then
		model:SetAttribute("Aim", tank.aim)
	end
end

-- A client owns its hull's physics, so the server checks where it reports the hull: one
-- that moved faster than its tracks and a blast could push it, left the arena, took to
-- the air or sank under the ground goes back to its last good place (sunk, its hitboxes
-- sat below the shells while its own still left at shell height). Checked over short
-- windows rather than per step, as owned positions arrive in bursts.
local HULL_CHECK_INTERVAL = 0.25 -- seconds
local HULL_SPEED_ALLOWANCE = 1.5 -- times the boosted top speed, for replication jitter
local HULL_CHECK_SLACK = 3 * M -- studs
local MAX_HULL_HEIGHT = 6 * M -- studs above the ground
local HULL_RELEASE = 0.3 * M -- studs driven between checks before the server's pull lets go
local MIN_HULL_HEIGHT = -1 * M -- studs: the hull's centre a metre under the ground
type HullCheck = { model: Model, cframe: CFrame, clock: number }
-- Weak keys: a removed tank's entry goes with its record.
local hullChecks: { [Tank]: HullCheck } = setmetatable({}, { __mode = "k" }) :: any

local function checkOwnedHull(tank: Tank, t: number)
	local model = tank.model
	local hull = model and model.PrimaryPart
	if not model or not hull then
		return
	end
	local check = hullChecks[tank]
	if not check or check.model ~= model then
		hullChecks[tank] = { model = model, cframe = hull.CFrame, clock = t }
		return
	end
	local elapsed = t - check.clock
	if elapsed < HULL_CHECK_INTERVAL then
		return
	end
	local stats = Config.Vehicles[tank.vehicle]
	local topSpeed = stats.speed * Config.Driving.speedBoost * HULL_SPEED_ALLOWANCE
		+ Config.Combat.blastImpulse * 2
	local position = Relief.level(hull.Position)
	local moved = ((position - check.cframe.Position) * Vector3.new(1, 0, 1)).Magnitude
	local half = Arena.half()
	local plausible = position.X == position.X
		and moved <= topSpeed * elapsed + HULL_CHECK_SLACK
		and math.abs(position.X) <= half
		and math.abs(position.Z) <= half
		and position.Y <= MAX_HULL_HEIGHT
		and position.Y >= MIN_HULL_HEIGHT
	if plausible then
		-- The client moves the pull that holds its hull on rolling ground. The server's
		-- copy still aims at the spawn's height: were the hull ever handed back to the
		-- server, it would drag it there, under a hill, so it lets go once the hull drives.
		local stand = hull:FindFirstChild("Stand") :: AlignPosition?
		if stand and stand.Enabled and moved > HULL_RELEASE then
			stand.Enabled = false
		end
		check.cframe = hull.CFrame
	else
		model:PivotTo(check.cframe)
		hull.AssemblyLinearVelocity = Vector3.zero
		hull.AssemblyAngularVelocity = Vector3.zero
	end
	check.clock = t
end

-- Set a living tank down at (x, z) studs, its hull square on the ground, for Studio's
-- checks (DebugHook). A player's hull is taken from its client for the move, which the
-- owned-hull check would undo.
function Tanks.place(tank: Tank, x: number, z: number, heading: number)
	local model = tank.model
	local hull = model and model.PrimaryPart
	if not tank.alive or not model or not hull then
		return
	end
	hull:SetNetworkOwner(nil)
	local over = Relief.level(model:GetPivot().Position).Y
	model:PivotTo(Relief.frame(x, z, Driving.orientation(heading), over))
	hull.AssemblyLinearVelocity = Vector3.zero
	hull.AssemblyAngularVelocity = Vector3.zero
	Driving.apply(model, { heading = heading, velocity = Vector2.zero })
	hullChecks[tank] = nil
	task.delay(0.3, Tanks.assertOwner, tank)
end

function Tanks.ofPlayer(player: Player): Tank?
	for _, tank in Tanks.list do
		if tank.player == player then
			return tank
		end
	end
	return nil
end

-- Solo pause stops Heartbeat updates in Main. Freeze the physical hulls too,
-- then move absolute timestamps forward by the time spent in the menu.
local pausedAt: number? = nil
local frozen: { [Tank]: { hull: BasePart, linear: Vector3, angular: Vector3 } } = {}
function Tanks.setPaused(paused: boolean)
	if paused == (pausedAt ~= nil) then
		return
	end
	if paused then
		pausedAt = now()
		for _, tank in Tanks.list do
			local hull = tank.alive and tank.model and tank.model.PrimaryPart
			if hull and not hull.Anchored then
				frozen[tank] = {
					hull = hull,
					linear = hull.AssemblyLinearVelocity,
					angular = hull.AssemblyAngularVelocity,
				}
				hull.Anchored = true
			end
			-- A button released in the menu must not fire on resuming.
			tank.firing = false
			tank.pressedAim = nil
			tank.inputExpires = 0
		end
		return
	end

	local duration = now() - (pausedAt :: number)
	pausedAt = nil
	for _, tank in Tanks.list do
		local motion = frozen[tank]
		if motion and tank.model and tank.model.PrimaryPart == motion.hull then
			local hull = motion.hull
			hull.Anchored = false
			hull.AssemblyLinearVelocity = motion.linear
			hull.AssemblyAngularVelocity = motion.angular
			Tanks.assertOwner(tank)
		end
		tank.lifeStartedAt += duration
		tank.lastCombat += duration
		tank.laserReady += duration
		if tank.respawnAt then
			tank.respawnAt += duration
		end
		for i, clock in tank.record.recentKills do
			tank.record.recentKills[i] = clock + duration
		end
		local check = hullChecks[tank]
		if check then
			check.clock += duration
		end
	end
	table.clear(frozen)
end

-- Only a vacancy calls for a lane search. Reuse the first dead enemy in
-- roster order; a blocked field retries next tick without spending the delay.
local livingBots: { Vector3 } = {}
local function reinforceSolo(replacement: Tank)
	local player: Vector3? = nil
	table.clear(livingBots)
	for _, tank in Tanks.list do
		local at = tank.alive and Tanks.position(tank)
		if at then
			if tank.isBot then
				table.insert(livingBots, at)
			else
				player = at
			end
		end
	end
	if player and #livingBots < Config.Solo.activeEnemies then
		local at = Solo.reinforcement(player, livingBots, Tanks.visible)
		if at then
			Tanks.spawn(replacement, at)
			reinforcementDelay = Config.Solo.reinforcementSeconds
		end
	end
end

-- Timers, veteran repair and respawns. Publishing every tick would flood replication,
-- so attributes go out at a few hertz and on every change that matters.
local publishClock = 0
-- Apply the velocity change where the hull is simulated.
function Tanks.push(tank: Tank, delta: Vector3)
	local hull = tank.alive and tank.model and tank.model.PrimaryPart
	if not hull then
		return
	end
	if tank.player then
		Knockback:FireClient(tank.player, delta)
	else
		hull:ApplyImpulse(delta * hull.AssemblyMass)
	end
end

function Tanks.runDown()
	if #Arena.thin == 0 then
		return
	end
	for _, tank in Tanks.list do
		local hull = tank.alive and tank.model and tank.model.PrimaryPart
		if not hull then
			continue
		end
		local position = hull.Position
		local velocity = hull.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
		local forward = (hull.CFrame.LookVector * Vector3.new(1, 0, 1)).Unit
		local stats = Config.Vehicles[tank.vehicle]
		-- PlaneVelocity is set locally on player-owned tanks. Use only
		-- a leased forward/reverse command against the server's hull.
		local drive = if now() < tank.inputExpires then tank.drive else 0
		if tank.isBot then
			local mover = hull:FindFirstChild("Drive") :: LinearVelocity?
			if mover then
				drive = mover.PlaneVelocity:Dot(Vector2.new(forward.X, forward.Z))
			end
		end
		local struck = 0
		for _, cover in Arena.thin do
			local direction = Ramming.meets(
				cover.position - position,
				(cover.def.ramRadius :: number) * M,
				forward,
				velocity,
				stats,
				drive
			)
			if direction and Arena.runDown(cover, direction, tank) then
				struck += 1
			end
		end
		if struck > 0 then
			Tanks.push(tank, velocity * (Ramming.kept(stats.mass, struck) - 1))
		end
	end
end

function Tanks.step(dt: number)
	local t = now()
	local replacement: Tank? = nil
	local solo = Config.SoloActive and Tanks.acceptingRespawns
	if solo then
		reinforcementDelay = math.max(0, reinforcementDelay - dt)
	end
	publishClock += dt
	local publishing = publishClock >= 0.2
	if publishing then
		publishClock = 0
	end
	for _, tank in Tanks.list do
		if tank.alive then
			tank.cooldown = math.max(0, tank.cooldown - dt)
			tank.mineCooldown = math.max(0, tank.mineCooldown - dt)
			tank.protection = math.max(0, tank.protection - dt)
			tank.rapid = math.max(0, tank.rapid - dt)
			tank.laser = math.max(0, tank.laser - dt)
			tank.speed = math.max(0, tank.speed - dt)
			if tank.shieldTime > 0 then
				tank.shieldTime -= dt
				if tank.shieldTime <= 0 then
					tank.shieldTime, tank.shield = 0, 0
				end
			end
			local rank = Config.rankFor(tank.xp)
			if rank.repair > 0 and t - tank.lastCombat >= Config.RepairDelay then
				tank.hp = math.min(
					Tanks.maxHealth(tank),
					tank.hp + Tanks.maxHealth(tank) * rank.repair * dt
				)
			end
			if tank.player then
				-- A suspended phone may never deliver its last button-up.
				if t >= tank.inputExpires then
					tank.firing = false
					tank.pressedAim = nil
				end
				checkOwnedHull(tank, t)
			end
			local position = Tanks.position(tank)
			-- A tank knocked off the world (or flung by physics) is lost, not stuck.
			if position and position.Y < -20 then
				Tanks.kill(tank, nil, "Standard")
			elseif publishing then
				Tanks.publish(tank)
				Tanks.assertOwner(tank)
			end
		elseif tank.respawnAt and t >= tank.respawnAt and Tanks.acceptingRespawns then
			if tank.isBot or (tank.player and tank.player.Parent == Players) then
				Tanks.spawn(tank)
			end
		elseif solo and tank.isBot and not tank.respawnAt and not replacement then
			replacement = tank
		end
	end
	if replacement and reinforcementDelay == 0 and Tanks.acceptingRespawns then
		reinforceSolo(replacement)
	end
end

-- Drop every tank's model and bring them all back at once: a new round. The last
-- round's wrecks go with it, as the original's reset rebuilds its world.
function Tanks.resetAll()
	pausedAt = nil
	table.clear(frozen)
	reinforcementDelay = 0
	local folder = Tanks.folder
	for _, model in if folder then folder:GetChildren() else {} do
		if model:GetAttribute("Wreck") then
			model:Destroy()
		end
	end
	table.clear(byModelMap)
	for _, tank in Tanks.list do
		if tank.model then
			tank.model:Destroy()
			tank.model = nil
		end
		tank.alive = false
		tank.kills, tank.deaths, tank.damageDealt = 0, 0, 0
		tank.lifeKills, tank.bestLifeKills, tank.longestLife = 0, 0, 0
		tank.shots, tank.directHits = 0, 0
		tank.participated = false
		tank.record = CombatRecord.new()
		tank.respawnAt = now()
	end
end

Tanks.Driving = Driving
return Tanks
