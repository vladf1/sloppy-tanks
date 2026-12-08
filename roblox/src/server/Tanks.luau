-- Tank identities and lives. A tank record outlives its models: respawning builds a
-- new model for the same record, which keeps its score and team, while a life's rank,
-- ammunition and power-ups start again (as in the original's tank_lifecycle.rs).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local TankVisuals = require(Shared.TankVisuals)
local TankModel = require(Shared.TankModel)
local WreckFire = require(Shared.WreckFire)

local Arena = require(script.Parent.Arena)

local M = Config.M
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
	heading: number,
	protection: number,
	respawnAt: number?,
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
	wantsVehicle: string?,
}

Tanks.list = {} :: { Tank }
Tanks.folder = nil :: Folder?
-- (victim, killer?) after a kill counts; Match keeps the score.
Tanks.onKill = nil :: ((Tank, Tank?) -> ())?
Tanks.acceptingRespawns = true
-- (victim, attacker?, weapon?) for every blow the victim takes; Bots notices its shooter.
Tanks.onHit = nil :: ((Tank, Tank?, string?) -> ())?

local nextId = 0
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
}): Tank
	nextId += 1
	local tank: Tank = {
		id = nextId,
		name = options.name,
		team = options.team,
		vehicle = options.vehicle,
		player = options.player,
		isBot = options.isBot,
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
		wantsVehicle = nil,
	}
	table.insert(Tanks.list, tank)
	return tank
end

function Tanks.maxHealth(tank: Tank): number
	local rank = Config.rankFor(tank.xp)
	-- The stress levels give players a near-invulnerable hull (stress_test_level.rs).
	local level = if tank.isBot then 1 else Arena.map.rules.humanHealthMultiplier
	return Config.Vehicles[tank.vehicle].health * rank.health * level
end

-- The weapon the next shot uses: the selected ammunition while it lasts.
function Tanks.equipped(tank: Tank): string
	if tank.selected ~= "Standard" and (tank.ammo[tank.selected] or 0) > 0 then
		return tank.selected
	end
	return "Standard"
end

function Tanks.select(tank: Tank, weapon: string)
	if weapon == "Standard" or (tank.ammo[weapon] or 0) > 0 then
		tank.selected = weapon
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
	for _, tank in Tanks.list do
		if tank.model == model then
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

function Tanks.position(tank: Tank): Vector3?
	local model = tank.model
	local hull = model and model.PrimaryPart
	return hull and hull.Position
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

local spawnQuery = OverlapParams.new()
spawnQuery.FilterType = Enum.RaycastFilterType.Include

-- Whether a hull of `size` placed at `cframe` (its footprint centre on the ground) would
-- overlap another tank or wreck, or solid cover, or poke past the arena's edge.
local function spawnBlocked(cframe: CFrame, size: Vector3): boolean
	local reach = math.max(size.X, size.Z) / 2 + SPAWN_GAP
	local half = Arena.half()
	if math.abs(cframe.X) + reach > half or math.abs(cframe.Z) + reach > half then
		return true
	end
	-- Every hull in the folder, wrecks included: a model built this very step is not in
	-- the spatial index yet, and wrecks no longer answer queries.
	local folder = Tanks.folder
	for _, model in if folder then folder:GetChildren() else {} do
		local other = model:IsA("Model") and model.PrimaryPart
		if other then
			local relative = cframe:ToObjectSpace(other.CFrame)
			local otherHalf = other.Size / 2
			local x, y, z = relative.XVector, relative.YVector, relative.ZVector
			local extentX = math.abs(x.X) * otherHalf.X
				+ math.abs(y.X) * otherHalf.Y
				+ math.abs(z.X) * otherHalf.Z
			local extentZ = math.abs(x.Z) * otherHalf.X
				+ math.abs(y.Z) * otherHalf.Y
				+ math.abs(z.Z) * otherHalf.Z
			if
				math.abs(relative.X) < size.X / 2 + extentX + SPAWN_GAP
				and math.abs(relative.Z) < size.Z / 2 + extentZ + SPAWN_GAP
			then
				return true
			end
		end
	end
	-- Solid cover and stumps; the ground and its paint lie below the box, and loose
	-- debris never collides with tanks.
	if not Arena.folder then
		return false
	end
	spawnQuery.FilterDescendantsInstances = { Arena.folder }
	local box = cframe * CFrame.new(0, 0.5 + size.Y / 2, 0)
	local padded = size + Vector3.new(SPAWN_GAP, 0, SPAWN_GAP)
	for _, part in workspace:GetPartBoundsInBox(box, padded, spawnQuery) do
		if part.CanCollide and part.CollisionGroup ~= "Debris" then
			return true
		end
	end
	return false
end

-- Spawn at the lane farthest from the nearest tank, facing the arena's middle, in the
-- first of its slots no other hull or cover occupies.
local function chooseSpawn(tank: Tank, heading: number): Vector3
	local lanes = Layout.spawns(tank.team, Arena.map.scale)
	local scored = {}
	for _, lane in lanes do
		local at = Vector3.new(lane.X * M, 0, lane.Y * M)
		local nearest = math.huge
		for _, other in Tanks.list do
			local position = other.alive and Tanks.position(other)
			if position then
				nearest = math.min(nearest, ((position - at) * Vector3.new(1, 0, 1)).Magnitude)
			end
		end
		table.insert(scored, { at = at, score = nearest + math.random() * 4 * M })
	end
	table.sort(scored, function(a, b)
		return a.score > b.score
	end)
	local stats = Config.Vehicles[tank.vehicle]
	local size = Vector3.new(stats.width, stats.height, stats.length)
	local orientation = Driving.orientation(heading)
	local forward = Driving.forward(heading)
	local sideways = Vector3.new(forward.Z, 0, -forward.X)
	for _, lane in scored do
		for _, slot in SPAWN_SLOTS do
			local at = lane.at
				+ forward * slot.X * (stats.length + SPAWN_GAP)
				+ sideways * slot.Y * (stats.width + SPAWN_GAP)
			if not spawnBlocked(CFrame.new(at) * orientation, size) then
				return at
			end
		end
	end
	-- Every slot is taken (a crowded level): the best lane, as before.
	return scored[1].at
end

function Tanks.publish(tank: Tank)
	local model = tank.model
	if not model then
		return
	end
	model:SetAttribute("Health", math.max(0, math.ceil(tank.hp)))
	model:SetAttribute("MaxHealth", math.ceil(Tanks.maxHealth(tank)))
	model:SetAttribute("Shield", math.ceil(tank.shield))
	model:SetAttribute("ShieldTime", tank.shieldTime)
	model:SetAttribute("Rapid", tank.rapid)
	model:SetAttribute("Laser", tank.laser)
	model:SetAttribute("Boost", tank.speed)
	model:SetAttribute("Protected", tank.protection > 0)
	local rank, rankIndex = Config.rankFor(tank.xp)
	model:SetAttribute("Rank", rank.name)
	model:SetAttribute("RankIndex", rankIndex)
	model:SetAttribute("Xp", tank.xp)
	model:SetAttribute("Selected", Tanks.equipped(tank))
	model:SetAttribute("MineCooldown", tank.mineCooldown)
	for _, weapon in Config.AmmoOrder do
		if weapon ~= "Standard" then
			model:SetAttribute("Ammo_" .. weapon, tank.ammo[weapon] or 0)
		end
	end
end

function Tanks.spawn(tank: Tank)
	if tank.wantsVehicle then
		tank.vehicle = tank.wantsVehicle
		tank.wantsVehicle = nil
	end
	local heading = if tank.team == 1 then math.pi / 2 else -math.pi / 2
	local at = chooseSpawn(tank, heading)
	local model = TankModel.build(tank.vehicle, tank.team, at, heading)
	model:SetAttribute("TankId", tank.id)
	model:SetAttribute("DisplayName", tank.name)
	model:SetAttribute("OwnerUserId", if tank.player then tank.player.UserId else 0)
	TankVisuals.dress(model)
	model:SetAttribute("IsBot", tank.isBot)
	tank.model = model
	tank.alive = true
	tank.life += 1
	tank.lifeKills = 0
	tank.lifeStartedAt = now()
	tank.xp = 0
	tank.hp = Tanks.maxHealth(tank)
	tank.shield, tank.shieldTime, tank.rapid, tank.speed = 0, 0, 0, 0
	tank.laser, tank.laserReady = 0, 0
	tank.ammo = {}
	tank.selected = "Standard"
	tank.cooldown = 0.5
	tank.mineCooldown = 0
	tank.aim = heading
	tank.heading = heading
	tank.firing = false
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
	model:SetAttribute("Aim", heading)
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
	root.Anchored = true
	TweenService:Create(
		root,
		TweenInfo.new(WreckFire.CLEANUP_SECONDS, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{ CFrame = root.CFrame - Vector3.new(0, depth, 0) }
	):Play()
end

-- A destroyed tank's model becomes a wreck: anchored, scorched, its turret thrown. It
-- lies burning for the original's rest (WreckFire.WRECK_REST), then sinks away; the
-- clients' fires read when from `WreckEnds` (server time).
local function wreck(model: Model)
	local hull = model.PrimaryPart
	for _, child in model:GetDescendants() do
		if child:IsA("BasePart") then
			child.CanQuery = false
			if child.Name ~= "Hull" then
				child.Color = child.Color:Lerp(Color3.fromRGB(28, 26, 24), 0.75)
			end
		elseif child:IsA("Constraint") then
			child:Destroy()
		end
	end
	model:SetAttribute("Wreck", true)
	if hull then
		hull.Anchored = true
		local joint = hull:FindFirstChild("TurretJoint")
		local turret = model:FindFirstChild("Turret") :: BasePart?
		if joint and turret then
			joint:Destroy()
			-- The turret pops off with its barrel and hatch still welded to it.
			turret.Massless = false
			turret.CanCollide = true
			turret.CollisionGroup = "Debris"
			turret.AssemblyLinearVelocity =
				Vector3.new((math.random() - 0.5) * 6 * M, 9 * M, (math.random() - 0.5) * 6 * M)
			turret.AssemblyAngularVelocity = Vector3.new(
				math.random() - 0.5,
				math.random() - 0.5,
				math.random() - 0.5
			) * 10
		end
	end
	model:SetAttribute(
		"WreckEnds",
		workspace:GetServerTimeNow() + WreckFire.WRECK_REST + WreckFire.CLEANUP_SECONDS
	)
	task.delay(WreckFire.WRECK_REST, function()
		if not model.Parent then
			return
		end
		for _, name in { "Hull", "Turret" } do
			local piece = model:FindFirstChild(name)
			if piece and piece:IsA("BasePart") then
				sink(model, piece)
			end
		end
		task.delay(WreckFire.CLEANUP_SECONDS, function()
			model:Destroy()
		end)
	end)
end

function Tanks.kill(victim: Tank, killer: Tank?, weapon: string?)
	if not victim.alive then
		return
	end
	victim.alive = false
	victim.deaths += 1
	victim.longestLife = math.max(victim.longestLife, now() - victim.lifeStartedAt)
	victim.hp = 0
	victim.respawnAt = now() + Config.Match.respawnSeconds
	local position = Tanks.position(victim) or Vector3.zero
	if killer and killer ~= victim and killer.team ~= victim.team then
		killer.kills += 1
		killer.xp += Config.KillXp
		killer.lifeKills += 1
		killer.bestLifeKills = math.max(killer.bestLifeKills, killer.lifeKills)
	end
	Feed:FireAllClients({
		killer = killer and killer.name,
		killerTeam = killer and killer.team,
		victim = victim.name,
		victimTeam = victim.team,
		weapon = weapon or "Standard",
		killerBot = killer and killer.isBot,
		victimBot = victim.isBot,
	})
	-- The hull blowing up tears the buildings beside it (damage.rs, the death structure
	-- blast): a watchtower's leg, a cottage's wall.
	if Tanks.position(victim) then
		Arena.blastBuildings(position, "Death", 1, { owner = killer, weapon = "Death" })
	end
	-- The clients' fire follows the wreck the model becomes.
	local model = victim.model
	Effect:FireAllClients({
		kind = "tankDeath",
		position = position,
		team = victim.team,
		model = model,
	})
	if victim.player then
		Hurt:FireClient(victim.player, { died = true, killer = killer and killer.name })
	end
	victim.model = nil
	if model then
		model:SetAttribute("Health", 0)
		wreck(model)
	end
	if Tanks.onKill then
		Tanks.onKill(victim, killer)
	end
end

-- Route all tank damage through here. Allies are immune (they still block shells, which
-- the projectile code decides); a tank may hurt itself with its own blasts.
function Tanks.damage(
	target: Tank,
	amount: number,
	attacker: Tank?,
	weapon: string?,
	from: Vector3?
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
		amount *= (Config.Difficulty[Config.BotDifficulty] or Config.Difficulty.Normal).damage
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
		attacker.xp += hullDamage
		attacker.lastCombat = now()
	end
	if target.player then
		Hurt:FireClient(target.player, { amount = dealt, from = from })
	end
	if target.hp <= 0 then
		Tanks.kill(target, attacker, weapon)
	else
		Tanks.publish(target)
	end
	if attacker and attacker.alive then
		Tanks.publish(attacker)
	end
	return dealt
end

function Tanks.notice(tank: Tank, text: string, color: Color3?)
	if tank.player then
		Notice:FireClient(tank.player, { text = text, color = color })
	end
end

function Tanks.remove(tank: Tank)
	if tank.model then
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
-- that moved faster than its tracks and a blast could push it, left the arena or took to
-- the air goes back to its last good place. Checked over short windows rather than per
-- step, as owned positions arrive in bursts.
local HULL_CHECK_INTERVAL = 0.25 -- seconds
local HULL_SPEED_ALLOWANCE = 1.5 -- times the boosted top speed, for replication jitter
local HULL_CHECK_SLACK = 3 * M -- studs
local MAX_HULL_HEIGHT = 6 * M -- studs above the ground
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
	local position = hull.Position
	local moved = ((position - check.cframe.Position) * Vector3.new(1, 0, 1)).Magnitude
	local half = Arena.half()
	local plausible = position.X == position.X
		and moved <= topSpeed * elapsed + HULL_CHECK_SLACK
		and math.abs(position.X) <= half
		and math.abs(position.Z) <= half
		and position.Y <= MAX_HULL_HEIGHT
	if plausible then
		check.cframe = hull.CFrame
	else
		model:PivotTo(check.cframe)
		hull.AssemblyLinearVelocity = Vector3.zero
		hull.AssemblyAngularVelocity = Vector3.zero
	end
	check.clock = t
end

function Tanks.ofPlayer(player: Player): Tank?
	for _, tank in Tanks.list do
		if tank.player == player then
			return tank
		end
	end
	return nil
end

-- Timers, veteran repair and respawns. Publishing every tick would flood replication,
-- so attributes go out at a few hertz and on every change that matters.
local publishClock = 0
function Tanks.step(dt: number)
	local t = now()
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
			if rank.repair > 0 and t - tank.lastCombat > Config.RepairDelay then
				tank.hp = math.min(
					Tanks.maxHealth(tank),
					tank.hp + Tanks.maxHealth(tank) * rank.repair * dt
				)
			end
			if tank.player then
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
		end
	end
end

-- Drop every tank's model and bring them all back at once: a new round. The last
-- round's wrecks go with it, as the original's reset rebuilds its world.
function Tanks.resetAll()
	local folder = Tanks.folder
	for _, model in if folder then folder:GetChildren() else {} do
		if model:GetAttribute("Wreck") then
			model:Destroy()
		end
	end
	for _, tank in Tanks.list do
		if tank.model then
			tank.model:Destroy()
			tank.model = nil
		end
		tank.alive = false
		tank.kills, tank.deaths, tank.damageDealt = 0, 0, 0
		tank.lifeKills, tank.bestLifeKills, tank.longestLife = 0, 0, 0
		tank.shots, tank.directHits = 0, 0
		tank.respawnAt = now()
	end
end

Tanks.Driving = Driving
return Tanks
