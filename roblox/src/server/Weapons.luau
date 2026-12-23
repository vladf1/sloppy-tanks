-- Firing, rounds in flight, blasts and mines. Rounds fly level at shell height and are
-- swept with a ray each step, so a fast shell never skips a thin fence. Clients draw
-- the same flights from the Shot / ShotUpdate / ShotEnd events; nothing per frame is sent.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Buildings = require(Shared.Buildings)
local Config = require(Shared.Config)
local Contacts = require(Shared.Contacts)
local GameData = require(Shared.GameData)
local Net = require(Shared.Net)
local Relief = require(Shared.Relief)
local TankModel = require(Shared.TankModel)
local Tow = require(Shared.Tow)

local Arena = require(script.Parent.Arena)
local HouseCollapse = require(script.Parent.HouseCollapse)
local MovableCover = require(script.Parent.MovableCover)
local Tanks = require(script.Parent.Tanks)
local TimberWall = require(script.Parent.TimberWall)

local M = Config.M
local Combat = Config.Combat
local ShotEvent = Net.remote("Shot")
local ShotUpdate = Net.remote("ShotUpdate")
local ShotEnd = Net.remote("ShotEnd")
local Effect = Net.remote("Effect")

local Weapons = {}
-- Bots installs the Hunter's withdrawal here to avoid a circular require.
Weapons.onTowFired = nil :: ((Tanks.Tank) -> ())?

type Shot = {
	id: number,
	owner: Tanks.Tank,
	ownerLife: number,
	target: Tanks.Tank?,
	targetLife: number?,
	path: Tow.Path?,
	team: number,
	weapon: string,
	position: Vector3,
	velocity: Vector3,
	damage: number,
	launch: Vector3, -- Only for the knockout caption, in studs at fire time.
	bounces: number,
	pierce: number,
	age: number,
	fresh: boolean,
	ignoreOwner: boolean,
	piercedShot: number?,
	laserChecked: { [number]: boolean }, -- tank ids whose laser already took its chance
	directHit: boolean, -- counted as a direct hit for the battle report
}

type Mine = {
	id: number,
	owner: Tanks.Tank,
	ownerLife: number,
	team: number,
	position: Vector3,
	arm: number,
	life: number,
	damage: number,
	part: BasePart,
}

local shots: { Shot } = {}
local mines: { Mine } = {}
local nextShotId = 0
local coverOnlyParams = RaycastParams.new()
coverOnlyParams.FilterType = Enum.RaycastFilterType.Include
coverOnlyParams.IgnoreWater = true
local filterCover: Instance? = nil
local function refreshFilter()
	if filterCover ~= Arena.coverFolder then
		filterCover = Arena.coverFolder
		coverOnlyParams.FilterDescendantsInstances = if filterCover then { filterCover } else {}
	end
end

local function removeMine(index: number): Mine
	local mine = table.remove(mines, index) :: Mine
	mine.part:Destroy()
	return mine
end

-- Blast damage falls off with distance, but never below a quarter inside the radius.
-- Allies are spared; the blast's owner is not (the original's self-damage rule).
function Weapons.blast(
	position: Vector3,
	radius: number,
	damage: number,
	owner: Tanks.Tank?,
	weapon: string,
	ownerLife: number?,
	launch: Vector3?
)
	Effect:FireAllClients({
		kind = "explosion",
		position = Relief.lift(position),
		radius = radius,
		weapon = weapon,
	})
	-- damage.rs removes the whole group before recursing. A chain keeps
	-- its initiator (including life), even through another player's mine.
	local chained = nil
	for i = #mines, 1, -1 do
		if ((mines[i].position - position) * Vector3.new(1, 0, 1)).Magnitude < radius then
			chained = chained or {}
			table.insert(chained, removeMine(i))
		end
	end
	if chained then
		for i = #chained, 1, -1 do
			local mine = chained[i]
			Weapons.blast(
				mine.position,
				Config.Mine.blastRadius,
				mine.damage,
				owner,
				"Mine",
				ownerLife
			)
		end
	end
	local cause = { owner = owner, ownerLife = ownerLife, weapon = weapon }
	for _, tank in Tanks.list do
		local at = tank.alive and Tanks.position(tank)
		if at then
			local flat = (at - position) * Vector3.new(1, 0, 1)
			local distance = flat.Magnitude
			if distance <= radius then
				local factor = math.max(Combat.minimumBlastDamageFraction, 1 - distance / radius)
				local ally = owner and tank ~= owner and tank.team == owner.team
				if not ally then
					Tanks.damage(tank, damage * factor, owner, weapon, -flat, ownerLife, launch)
					Tanks.push(
						tank,
						Contacts.push(flat, factor, Config.Vehicles[tank.vehicle].mass)
					)
				end
			end
		end
	end
	-- Plain cover in reach takes full damage. Structures have their own falloff.
	Arena.blastBuildings(position, weapon, damage, cause)
	MovableCover.blast(position, radius, damage)
	for _, cover in Arena.covers do
		if
			cover.alive
			and Arena.isDestructible(cover)
			and not Buildings.levelling(cover.def)
			and cover.def.kind ~= "Timber"
			and cover.def.kind ~= "Cargo"
		then
			local footprint = math.max(cover.def.w, cover.def.d) * M * Combat.coverBlastAllowance
			local distance = ((cover.position - position) * Vector3.new(1, 0, 1)).Magnitude
			if distance < radius + footprint then
				-- Trees still approximate the structure wave with falloff.
				local factor = if Buildings.isStructure(cover.def.kind)
					then math.max(
						Combat.minimumBlastDamageFraction,
						1 - math.max(0, distance - footprint) / radius
					)
					else 1
				Arena.damage(cover, damage * factor, position, cause)
			end
		end
	end
end

Arena.onDrumExploded = function(_cover, position, cause)
	-- Arena marks a drum dead before invoking us. Resolve it before the next contact.
	local owner = cause and cause.owner
	Weapons.blast(
		position,
		Combat.drumBlastRadius,
		Combat.drumDamage,
		owner,
		"Drum",
		cause and cause.ownerLife
	)
end

local function fireInterval(tank: Tanks.Tank, weapon: string): number
	local rank = Config.rankFor(tank.xp)
	local interval = Config.Weapons[weapon].interval
	if tank.rapid > 0 then
		interval *= Combat.rapidReloadMultiplier
	end
	-- A bot's gun cycles like anyone's; its difficulty and role space its shots in Bots.
	local rate = rank.fireRate * (if tank.isBot then 1 else Combat.playerFireRateMultiplier)
	return interval / rate
end

-- ai.rs friendly_blocks_shot and weapons.rs probe the same current hulls.
-- Return the unobstructed distance and the tank that ends the lane, if any.
function Weapons.firstHull(
	tank: Tanks.Tank,
	origin: Vector3,
	direction: Vector3,
	distance: number
): (number, Tanks.Tank?)
	local first: Tanks.Tank? = nil
	for _, candidate in Tanks.list do
		local body = candidate ~= tank
			and candidate.alive
			and candidate.model
			and candidate.model.PrimaryPart
		if body then
			local forward = (body.CFrame.LookVector * Vector3.new(1, 0, 1)).Unit
			local hit = Contacts.hull(
				origin - body.Position,
				direction,
				forward,
				Config.Vehicles[candidate.vehicle],
				distance
			)
			if hit then
				distance = hit
				first = candidate
			end
		end
	end
	return distance, first
end

function Weapons.fire(tank: Tanks.Tank, pressedAim: number?): boolean
	local model = tank.model
	if not tank.alive or not model or tank.cooldown > 0 then
		return false
	end
	local weapon = Tanks.equipped(tank)
	-- A Hunter may remember an enemy behind cover. Reject that stale request
	-- before spending a cooldown or changing any other gameplay state.
	local target: Tanks.Tank? = nil
	if weapon == "Tow" then
		target = tank.brain and tank.brain.target
		if not target or not Tow.valid(tank.team, target, nil) then
			return false
		end
		local at = Tanks.position(target)
		if not at or not Tanks.visible((model.PrimaryPart :: BasePart).Position, at) then
			return false
		end
	end
	local stats = Config.Weapons[weapon]
	tank.cooldown = fireInterval(tank, weapon)
	tank.protection = 0
	tank.lastCombat = os.clock()
	local hull = model.PrimaryPart :: BasePart
	local vehicle = Config.Vehicles[tank.vehicle]
	local origin = Vector3.new(hull.Position.X, vehicle.muzzleHeight, hull.Position.Z)
	local aim = pressedAim or tank.aim
	local muzzle = TankModel.muzzle(model, aim)
	local direction = Vector3.new(math.sin(aim), 0, math.cos(aim))
	-- weapons.rs traces to the combat muzzle. The visible muzzle can be
	-- farther away, and another tank can be closer than either one.
	refreshFilter()
	local reach = vehicle.muzzleReach
	local blocked = workspace:Raycast(origin, direction * reach, coverOnlyParams)
	local spawnDistance = if blocked then blocked.Distance else reach
	spawnDistance = Weapons.firstHull(tank, origin, direction, spawnDistance)
	if spawnDistance < reach then
		spawnDistance = math.max(0, spawnDistance - Combat.muzzleClearance)
	end
	local rank = Config.rankFor(tank.xp)
	-- A bot's difficulty scales what it deals to tanks, in Tanks.damage, not to cover.
	local damage = stats.damage * rank.damage
	local offsets = if weapon == "Spread"
		then { -Combat.spreadAngle, 0, Combat.spreadAngle }
		else { 0 }
	for _, offset in offsets do
		local angle = aim + offset
		local velocity = Vector3.new(math.sin(angle), 0, math.cos(angle)) * stats.speed
		nextShotId += 1
		local position = origin + direction * spawnDistance
		local shot: Shot = {
			id = nextShotId,
			owner = tank,
			ownerLife = tank.life,
			team = tank.team,
			weapon = weapon,
			position = position,
			target = target,
			targetLife = if target then target.life else nil,
			path = if target then { position = position, velocity = velocity, age = 0 } else nil,
			velocity = velocity,
			damage = damage,
			launch = origin,
			bounces = stats.bounces,
			pierce = if weapon == "Piercing" then 1 else 0,
			age = 0,
			fresh = true,
			ignoreOwner = true,
			piercedShot = nil,
			laserChecked = {},
			directHit = false,
		}
		table.insert(shots, shot)
		tank.shots += 1
		ShotEvent:FireAllClients({
			id = shot.id,
			position = shot.position,
			velocity = velocity,
			weapon = weapon,
			team = tank.team,
			shooter = tank.id,
			-- The replicated pickup timer can lag the shot by one update.
			rapid = if tank.player and offset == 0 and tank.rapid > 0 then true else nil,
			sidePellet = if offset ~= 0 then true else nil,
			-- Where the server had the barrel's tip: each client measures from it to the
			-- tip it draws, to launch the round from there.
			muzzle = Relief.level(muzzle),
		})
	end
	if weapon == "Tow" then
		if tank.isBot and Weapons.onTowFired then
			Weapons.onTowFired(tank)
		end
	elseif weapon ~= "Standard" then
		tank.ammo[weapon] = math.max(0, (tank.ammo[weapon] or 0) - 1)
		if tank.ammo[weapon] <= 0 then
			tank.selected = "Standard"
			Tanks.notice(tank, stats.label .. " EMPTY — switched to STANDARD (unlimited)")
		end
	end
	Tanks.publish(tank)
	return true
end

-- presentation/models.rs mine_lift and effects/spawn_pad_decks.rs. Only the
-- drawing rises over a pad. Test the mine's entire disc once at placement,
-- in metres from the spawn point with +X toward the arena on either side.
local MINE_RADIUS = Config.Mine.radius / M
local function overPolygon(x: number, z: number, radius: number, sides: number): boolean
	local r = math.sqrt(x * x + z * z)
	local half = math.pi / sides
	local angle = math.atan2(x, z) % (2 * half) - half
	return r <= radius + MINE_RADIUS
		and r * math.cos(angle) <= radius * math.cos(half) + MINE_RADIUS
end

local function overBox(x: number, z: number, w: number, d: number, yaw: number): boolean
	local c, s = math.cos(yaw), math.sin(yaw)
	local dx = math.max(0, math.abs(x * c - z * s) - w / 2)
	local dz = math.max(0, math.abs(x * s + z * c) - d / 2)
	return dx * dx + dz * dz <= MINE_RADIUS * MINE_RADIUS
end

-- One arm of the plinth's ground arrows, mirrored across Z.
local ARROW = { { -0.28, 0.55 }, { -0.48, 0.37 }, { -0.1, 0 }, { 0.28, 0 } }
local function overArrow(x: number, z: number): boolean
	local a = ARROW[#ARROW]
	local inside = true
	for _, b in ARROW do
		local dx, dz = x - a[1], math.abs(z) - a[2]
		local ex, ez = b[1] - a[1], b[2] - a[2]
		inside = inside and ex * dz >= ez * dx
		local t = math.clamp((dx * ex + dz * ez) / (ex * ex + ez * ez), 0, 1)
		if (dx - t * ex) ^ 2 + (dz - t * ez) ^ 2 <= MINE_RADIUS * MINE_RADIUS then
			return true
		end
		a = b
	end
	return inside
end

-- Highest tier first. Harbor has a painted ring, Quarry has gravel, dashes
-- and a wedge, and the other maps share the village plinth at their scale.
local function deckHeight(id: string, x: number, z: number): number
	local r = math.sqrt(x * x + z * z)
	if id == "Harbor" then
		if r >= 2.1 - MINE_RADIUS and r <= 2.3 + MINE_RADIUS then
			return 0.11
		end
		return if overPolygon(x, z, 2.65, 12) then 0.1 else 0
	elseif id == "Quarry" then
		if
			overBox(x - 0.322, z - 0.527, 2.2, 0.26, 0.5)
			or overBox(x - 0.322, z + 0.527, 2.2, 0.26, -0.5)
		then
			return 0.145
		end
		if overPolygon(x, z, 2.15, 20) then
			return 0.13
		end
		for i = 0, 11 do
			local a = i * math.pi / 6
			if overBox(x - math.cos(a) * 2.38, z - math.sin(a) * 2.38, 0.45, 0.45, 0) then
				return 0.13
			end
		end
		return if overPolygon(x, z, 2.6, 20) then 0.105 else 0
	end
	if overBox(x, z, 0.7, 0.7, math.pi / 4) then
		return 0.2325
	end
	for i = -2, 2 do
		if overBox(x - i * 0.26, math.abs(z) - 1.25, 0.18, 0.4, 0) then
			return 0.228
		end
	end
	if overPolygon(x, z, 1.98, 8) then
		return 0.2055
	end
	if r >= 2.05 - MINE_RADIUS and r <= 2.3 + MINE_RADIUS then
		return 0.198
	end
	if overPolygon(x, z, 2.37, 32) then
		return 0.1875
	end
	for i = 0, 7 do
		local a = i * math.pi / 4
		if overPolygon(x - math.cos(a) * 2.58, z - math.sin(a) * 2.58, 0.075, 8) then
			return 0.1875
		end
	end
	if overPolygon(x, z, 2.52, 8) then
		return 0.1575
	end
	if overPolygon(x, z, 2.75, 8) then
		return 0.13
	end
	return if overArrow(x - 3.1, z) or overArrow(x - 3.8, z) then 0.09 else 0
end

local function mineLift(position: Vector3): number
	local x, z = position.X / M, position.Z / M
	local map = Arena.map
	-- Even the smallest map's lanes are farther apart than two pads.
	local reach = 3.8 + 0.28 + MINE_RADIUS
	for team, lanes in GameData.spawns do
		for _, lane in lanes do
			local dx, dz = x - lane.x * map.scale, z - lane.z * map.scale
			if math.abs(dx) <= reach and math.abs(dz) <= reach then
				return deckHeight(map.id, if team == 1 then dx else -dx, dz)
			end
		end
	end
	return 0
end

function Weapons.placeMine(tank: Tanks.Tank): boolean
	local position = tank.alive and Tanks.position(tank)
	if not position or tank.mineCooldown > 0 then
		return false
	end
	tank.mineCooldown = Config.Mine.cooldownSeconds
	tank.lastCombat = os.clock()
	local rank = Config.rankFor(tank.xp)
	local lift = mineLift(position)
	local flat = CFrame.Angles(0, 0, math.pi / 2) -- Roblox cylinders run along local X.
	local part = Instance.new("Part")
	part.Name = "Mine"
	part.Shape = Enum.PartType.Cylinder
	part.Size = Vector3.new(0.17 * M, 2 * Config.Mine.radius, 2 * Config.Mine.radius)
	part.CFrame = Relief.frame(position.X, position.Z, flat, (lift + 0.12) * M)
	part.Color = Color3.fromRGB(56, 79, 71)
	part.Material = Enum.Material.Metal
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part:SetAttribute("Team", tank.team)
	local light = Instance.new("Part")
	light.Name = "Light"
	-- A blue disc or red diamond still reads when the hues look alike.
	local cap = Relief.frame(position.X, position.Z, CFrame.identity, (lift + 0.24) * M)
	if tank.team == 1 then
		light.Shape = Enum.PartType.Cylinder
		light.Size = Vector3.new(0.07, 0.34, 0.34) * M
		light.CFrame = cap * flat
	else
		light.Shape = Enum.PartType.Block
		light.Size = Vector3.new(0.34, 0.07, 0.34) * M
		light.CFrame = cap * CFrame.Angles(0, math.pi / 4, 0)
	end
	light.Color = Config.Teams[tank.team].color
	light.Material = Enum.Material.Neon
	light.Anchored = true
	light.CanCollide = false
	light.CanQuery = false
	light.Parent = part
	part.Parent = Arena.folder
	nextShotId += 1
	table.insert(mines, {
		id = nextShotId,
		owner = tank,
		ownerLife = tank.life,
		team = tank.team,
		position = Vector3.new(position.X, 0, position.Z),
		arm = Config.Mine.armSeconds,
		life = Config.Mine.lifetimeSeconds,
		damage = Config.Mine.damage * rank.damage,
		part = part,
	})
	Tanks.publish(tank)
	return true
end

local function endShot(index: number, position: Vector3, how: string, radius: number?)
	local shot = shots[index]
	table.remove(shots, index)
	ShotEnd:FireAllClients({
		id = shot.id,
		position = Relief.lift(position),
		how = how,
		weapon = shot.weapon,
		radius = radius,
	})
	-- An expired or zapped rocket vanishes without a blast.
	if shot.weapon == "Rocket" and how == "hit" then
		Weapons.blast(
			position,
			Combat.rocketBlastRadius,
			shot.damage,
			shot.owner,
			"Rocket",
			shot.ownerLife,
			shot.launch
		)
	end
end

-- Reflect a round off a surface in the ground plane.
local function reflect(velocity: Vector3, normal: Vector3): Vector3
	local flat = Vector3.new(normal.X, 0, normal.Z)
	if flat.Magnitude < 1e-3 then
		return -velocity
	end
	flat = flat.Unit
	return velocity - 2 * velocity:Dot(flat) * flat
end

-- projectiles.rs strike_structure_part: a fused round bursts inside a
-- breached face. The next ray can cross the opening left in the frame.
local function strikeStructure(
	shot: Shot,
	result: RaycastResult,
	cover: Arena.CoverState,
	wall: any,
	member: number?
): (string, Vector3?)
	local along = Vector3.new(shot.velocity.X, 0, shot.velocity.Z)
	along = if along.Magnitude > 1e-6 then along.Unit else Vector3.new(0, 0, -1)
	local force = shot.weapon == "Rocket" or shot.weapon == "Piercing"
	local broke = if wall and member
		then Arena.strikeTimber(wall, member, shot.damage, force, result.Position, along, shot)
		else Arena.strikeCargo(
			cover,
			result.Position,
			shot.damage,
			force,
			shot,
			result.Instance
		)
	if force then
		return if shot.weapon == "Piercing" then "pass" else "stop", nil
	end
	local burst = if broke
		then result.Position + along * Config.Structure.fuseDistance * M
		else result.Position
	Arena.structureBurst(burst, shot.damage, shot)
	return "stop", burst
end

-- Returns whether the shot flew on through a shattered post.
local function strikeLying(shot: Shot, lying: RaycastResult): boolean
	local point = lying.Position
	TimberWall.impact(lying.Instance, point)
	if shot.weapon == "Piercing" then
		return TimberWall.pierceLying(lying.Instance, shot.damage, point)
	elseif shot.weapon ~= "Rocket" then
		Arena.structureBurst(point, shot.damage, shot)
	end
	return false
end

-- projectiles.rs Contact::Tank. Piercing crosses structures and one
-- opposing shot, but even an allied hull stops it. A returning bounce
-- cannot hurt its owner. Rockets still burst at a friendly contact.
local function hitHull(shot: Shot, hitTank: Tanks.Tank)
	if hitTank.team == shot.team then
		return
	end
	-- A round's first contact with an unprotected enemy is a direct hit for the report
	-- (projectiles.rs `recap_hit`), whatever it does then.
	if
		not shot.directHit
		and hitTank.team ~= shot.team
		and hitTank.protection <= 0
		and table.find(Tanks.list, shot.owner)
	then
		shot.directHit = true
		shot.owner.directHits += 1
	end
	if shot.weapon ~= "Rocket" then
		-- projectiles.rs Contact::Tank puts the source a metre back along the
		-- last leg, even for an off-centre hit or a shot that bounced.
		Tanks.damage(
			hitTank,
			shot.damage,
			shot.owner,
			shot.weapon,
			-shot.velocity.Unit * M,
			shot.ownerLife,
			shot.launch,
			shot.bounces < Config.Weapons[shot.weapon].bounces
		)
	end
end

local function contact(shot: Shot, result: RaycastResult): (string, Vector3?)
	local timber, wall, member = Arena.timberMember(result.Instance)
	if timber and wall and member then
		return strikeStructure(shot, result, timber, wall, member)
	end
	local cover = Arena.coverOf(result.Instance)
	if cover then
		if cover.def.kind == "Cargo" then
			return strikeStructure(shot, result, cover, nil, nil)
		end
		-- Dragon's teeth take the shove whatever the round does next.
		MovableCover.hit(cover, shot.weapon, shot.velocity, result.Position)
		local destructible = Arena.isDestructible(cover)
		-- A cover the original builds of parts (projectiles.rs `strike_structure_part`):
		-- an armour-piercing round breaks through it and flies on, keeping its piercing
		-- for a tank behind; nothing glances off it, a ricochet round bursting on it as a
		-- standard shell does.
		local structure = destructible and Buildings.isStructure(cover.def.kind)
		if destructible and shot.weapon ~= "Rocket" then
			Arena.damage(
				cover,
				Buildings.hitDamage(cover.def, shot.weapon, shot.damage),
				result.Position,
				shot
			)
		end
		if structure then
			return if shot.weapon == "Piercing" then "pass" else "stop"
		end
		if not cover.alive then
			return "stop"
		end
		if shot.bounces > 0 and shot.weapon ~= "Rocket" then
			shot.bounces -= 1
			shot.ignoreOwner = false
			shot.velocity = reflect(shot.velocity, result.Normal)
			return "bounce"
		end
		return "stop"
	end
	-- A fallen house's stubs of wall stop a shell, as the original's do.
	if result.Instance:GetAttribute("Ruin") then
		local house = HouseCollapse.breakSill(result.Instance, result.Position)
		if house and Arena.onFootprintChanged then
			Arena.onFootprintChanged(house)
		end
		return "stop"
	end
	return "pass"
end

local laserRandom = Random.new()

-- A Hunter turning away after firing, changing targets or dying cannot redirect a
-- projectile. Only the original mark steers it, until that life ends.
local function updatePath(shot: Shot, path: Tow.Path, dt: number)
	local target = shot.target
	if target then
		local at = if Tow.valid(shot.team, target, shot.targetLife)
			then Tanks.position(target)
			else nil
		if at then
			shot.velocity = Tow.turn(shot.velocity, at - shot.position, dt)
		else
			shot.target = nil
			shot.targetLife = nil
		end
	end
	-- Keep checking after losing the mark. Even a very small final turn may
	-- eventually leave the last straight path that clients are drawing.
	if Tow.changePath(path, shot.position, shot.velocity, shot.age, dt) then
		ShotUpdate:FireAllClients({
			id = shot.id,
			position = shot.position,
			velocity = shot.velocity,
			age = shot.age,
		})
	end
end

-- Each step uses the hull's actual replicated displacement, including motion
-- between two client updates. Never join a wreck to its replacement.
type Hull = { tank: Tanks.Tank, at: Vector3, velocity: Vector3, forward: Vector3 }
local hulls: { Hull } = {}
local function snapshot(dt: number): number
	local count, defenses = 0, 0
	for _, tank in Tanks.list do
		local body = tank.alive and tank.model and tank.model.PrimaryPart
		if body then
			local at = body.Position
			if #shots > 0 then
				count += 1
				local h = hulls[count] or {} :: any
				h.tank = tank
				h.at = at
				h.velocity = (at - (tank.previousPosition or at)) / dt
				h.forward = (body.CFrame.LookVector * Vector3.new(1, 0, 1)).Unit
				hulls[count] = h
				if tank.laser > 0 then
					defenses += 1
				end
			end
			tank.previousPosition = at
		end
	end
	for i = #hulls, count + 1, -1 do
		hulls[i] = nil
	end
	return defenses
end

-- Compare all contacts on one timeline, including reloads of laser defense.
-- A bounce or destruction changes the very next query (projectiles.rs).
local function nextContact(remaining: number, clock: number)
	local time = remaining
	local index, kind, other = 0, "", 0
	local result: RaycastResult? = nil
	local edge = Arena.half() + Config.Arena.wallThickness * math.max(1, Arena.map.scale)
	local timber = TimberWall.lyingFilter()
	for i, s in shots do
		local p, v = s.position, s.velocity
		local expiry = Combat.projectileLifetime - s.age
		if v.X ~= 0 then
			expiry = math.min(expiry, (math.sign(v.X) * edge - p.X) / v.X)
		end
		if v.Z ~= 0 then
			expiry = math.min(expiry, (math.sign(v.Z) * edge - p.Z) / v.Z)
		end
		if expiry <= time then
			index, kind, time = i, "expired", math.max(0, expiry)
		end
		local travel = v * time
		if time > 0 then
			local hit = workspace:Raycast(p, travel, coverOnlyParams)
			local lying = if timber then TimberWall.lyingInPath(p, travel, timber) else nil
			if lying and (not hit or lying.Distance < hit.Distance) then
				index, kind, result, time =
					i, "lying", lying, math.min(time, lying.Distance / v.Magnitude)
			elseif hit then
				index, kind, result, time =
					i, "cover", hit, math.min(time, hit.Distance / v.Magnitude)
			end
		end
		for j, h in hulls do
			local tank = h.tank
			if not tank.alive or (s.ignoreOwner and tank == s.owner) then
				continue
			end
			-- A new shot starts at the post-physics muzzle. Movement before
			-- its launch cannot intercept it, even after a bounce this step.
			local motion = if s.fresh then Vector3.zero else h.velocity
			local at = h.at - motion * remaining
			local offset, relative = p - at, v - motion
			local contactTime =
				Contacts.hull(offset, relative, h.forward, Config.Vehicles[tank.vehicle], time)
			if contactTime and (contactTime < time or index == 0) then
				index, kind, other, time = i, "hull", j, contactTime
			end
			if tank.laser > 0 and tank.team ~= s.team and not s.laserChecked[tank.id] then
				local t = Contacts.laser(offset, relative, tank.laserReady - clock, time)
				if t and (t < time or index == 0) and Tanks.visible(at + motion * t, p + v * t) then
					index, kind, other, time = i, "laser", j, t
				end
			end
		end
		for j, mine in mines do
			local t = Contacts.entry(
				p - mine.position,
				v,
				Config.Mine.radius + Combat.shellHitRadius,
				time
			)
			if t and (t < time or index == 0) then
				index, kind, other, time = i, "mine", j, t
			end
		end
	end
	for i, a in shots do
		for j = i + 1, #shots do
			local b = shots[j]
			if a.team == b.team or a.piercedShot == b.id or b.piercedShot == a.id then
				continue
			end
			local t = Contacts.entry(
				a.position - b.position,
				a.velocity - b.velocity,
				Combat.interceptionRadius,
				time
			)
			if
				t
				and (t < time or index == 0)
				and Tanks.visible(a.position + a.velocity * t, b.position + b.velocity * t)
			then
				index, kind, other, time = i, "pair", j, t
			end
		end
	end
	return time, index, kind, other, result
end

local function intercept(i: number, j: number)
	local a, b = shots[i], shots[j]
	local middle = (a.position + b.position) / 2
	local keepA, keepB = a.pierce > 0, b.pierce > 0
	local radius = nil
	if keepA or keepB then
		if keepA then
			a.pierce -= 1
		end
		if keepB then
			b.pierce -= 1
		end
		if keepA and keepB then
			a.piercedShot = b.id
			b.piercedShot = a.id
		end
		Effect:FireAllClients({ kind = "pierce", position = Relief.lift(middle) })
	else
		-- One shared blast. Each side takes one standard hit from the other
		-- side, without setting off any nearby drums or mines.
		radius = if a.weapon == "Rocket" or b.weapon == "Rocket"
			then Combat.rocketBlastRadius
			else Combat.interceptionBlastRadius
		Effect:FireAllClients({
			kind = "explosion",
			position = Relief.lift(middle),
			radius = radius,
			weapon = "Interception",
		})
		for _, tank in Tanks.list do
			local at = tank.alive and Tanks.position(tank)
			if at then
				local offset = (middle - at) * Vector3.new(1, 0, 1)
				if offset.Magnitude < radius then
					local enemy = if tank.team == a.team then b else a
					Tanks.damage(
						tank,
						Config.Weapons.Standard.damage,
						enemy.owner,
						"Interception",
						offset,
						enemy.ownerLife
					)
				end
			end
		end
	end
	local how = if keepA or keepB then "pierced" else "intercepted"
	if not keepB then
		endShot(j, middle, how, radius)
	end
	if not keepA then
		endShot(i, middle, how, radius)
	end
end

local function resolve(
	i: number,
	kind: string,
	other: number,
	result: RaycastResult?,
	clock: number
)
	local s = shots[i]
	if kind == "expired" then
		endShot(i, s.position, "expired")
	elseif kind == "laser" then
		local tank = hulls[other].tank
		s.laserChecked[tank.id] = true
		if laserRandom:NextNumber() < Config.LaserDefense.chance then
			tank.laserReady = clock + Config.LaserDefense.recharge
			Effect:FireAllClients({
				kind = "laser",
				from = hulls[other].at
					+ Vector3.new(0, Config.Vehicles[tank.vehicle].height + 0.6 * M, 0),
				to = Relief.lift(s.position),
				shot = s.id,
				color = Config.Pickups.Laser.color,
				weapon = s.weapon,
			})
			endShot(i, s.position, "zapped")
		end
	elseif kind == "pair" then
		intercept(i, other)
	elseif kind == "mine" then
		local mine = removeMine(other)
		endShot(i, s.position, "mine")
		Weapons.blast(
			mine.position,
			Config.Mine.blastRadius,
			mine.damage,
			s.owner,
			"Mine",
			s.ownerLife
		)
	elseif kind == "hull" then
		hitHull(s, hulls[other].tank)
		endShot(i, s.position, "hit")
	elseif result then
		if kind == "lying" then
			if not strikeLying(s, result) then
				endShot(i, result.Position, "hit")
			end
			return
		end
		local outcome, ended = contact(s, result)
		if outcome == "stop" then
			endShot(i, ended or result.Position, "hit")
		elseif outcome == "bounce" then
			s.position = result.Position + result.Normal * Combat.bounceClearance
			ShotUpdate:FireAllClients({ id = s.id, position = s.position, velocity = s.velocity })
		else
			s.position = result.Position + s.velocity.Unit * Combat.muzzleClearance
		end
	end
end

local function stepShots(dt: number)
	local defenses = snapshot(dt)
	if #shots == 0 then
		return
	end
	for _, s in shots do
		local step = math.min(dt, math.max(0, Combat.projectileLifetime - s.age))
		if s.path then
			updatePath(s, s.path, step)
		end
		if s.weapon == "Rocket" then
			s.velocity = Contacts.accelerate(s.velocity, step)
		end
	end
	local remaining = dt
	local start = os.clock()
	local budget = #shots * (Combat.contactsPerShot + defenses) + 1
	while remaining > Combat.contactTimeEpsilon and #shots > 0 and budget > 0 do
		local time, i, kind, other, result = nextContact(remaining, start + (dt - remaining))
		for _, s in shots do
			s.position += s.velocity * time
			s.age += time
		end
		remaining -= time
		if i == 0 then
			break
		end
		resolve(i, kind, other, result, start + (dt - remaining))
		budget -= 1
	end
	for _, shot in shots do
		shot.fresh = false
	end
end

-- As in mines.rs, an earlier trigger can consume later mines. Visit
-- identities in placement order and skip entries removed by that chain.
local pending: { Mine } = {}
local function stepMines(dt: number)
	for i, mine in mines do
		pending[i] = mine
	end
	for _, mine in pending do
		local i = table.find(mines, mine)
		if not i then
			continue
		end
		mine.arm -= dt
		mine.life -= dt
		if mine.arm <= 0 then
			for _, tank in Tanks.list do
				local at = tank.alive and tank.team ~= mine.team and Tanks.position(tank)
				if
					at
					and ((at - mine.position) * Vector3.new(1, 0, 1)).Magnitude
						< Config.Mine.triggerRadius
				then
					removeMine(i)
					Weapons.blast(
						mine.position,
						Config.Mine.blastRadius,
						mine.damage,
						mine.owner,
						"Mine",
						mine.ownerLife
					)
					break
				end
			end
		end
		if mine.life <= 0 and mines[i] == mine then
			removeMine(i)
		end
	end
	table.clear(pending)
end

function Weapons.step(dt: number, playing: boolean)
	if not playing or dt <= 0 then
		return
	end
	refreshFilter()
	for _, tank in Tanks.list do
		local pressedAim = tank.pressedAim
		tank.pressedAim = nil
		if (tank.firing or pressedAim ~= nil) and tank.alive then
			Weapons.fire(tank, pressedAim)
		end
	end
	stepShots(dt)
	stepMines(dt)
end

-- A tank leaving the match takes its mines and rounds in flight with it, so nothing it
-- left behind scores for a record that no longer plays.
function Weapons.forget(tank: Tanks.Tank)
	for i = #mines, 1, -1 do
		if mines[i].owner == tank then
			mines[i].part:Destroy()
			table.remove(mines, i)
		end
	end
	for i = #shots, 1, -1 do
		if shots[i].owner == tank then
			endShot(i, shots[i].position, "expired")
		end
	end
end

function Weapons.clear()
	table.clear(hulls)
	for _, mine in mines do
		mine.part:Destroy()
	end
	table.clear(mines)
	for i = #shots, 1, -1 do
		endShot(i, shots[i].position, "expired")
	end
end

-- Exposed for bots: the live rounds and mines.
Weapons.shots = shots
Weapons.mines = mines
Weapons.fireInterval = fireInterval

return Weapons
