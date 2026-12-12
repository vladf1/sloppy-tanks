-- Firing, rounds in flight, blasts and mines. Rounds fly level at shell height and are
-- swept with a ray each step, so a fast shell never skips a thin fence. Clients draw
-- the same flights from the Shot / ShotUpdate / ShotEnd events; nothing per frame is sent.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Buildings = require(Shared.Buildings)
local Config = require(Shared.Config)
local Net = require(Shared.Net)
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
local Knockback = Net.remote("Knockback")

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
	bounces: number,
	pierce: number,
	age: number,
	ignoreOwner: boolean,
	pierced: { [Instance]: boolean },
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
local MAX_CONTACTS_PER_STEP = 8
local CONTACT_CLEARANCE = 0.05

local params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Include
params.IgnoreWater = true
local coverOnlyParams = RaycastParams.new()
coverOnlyParams.FilterType = Enum.RaycastFilterType.Include
coverOnlyParams.IgnoreWater = true
local filterCover: Instance? = nil
local filterTanks: Instance? = nil

local function refreshFilter()
	if Arena.coverFolder == filterCover and Tanks.folder == filterTanks then
		return
	end
	filterCover = Arena.coverFolder
	filterTanks = Tanks.folder
	local include = {}
	if filterCover then
		table.insert(include, filterCover)
		coverOnlyParams.FilterDescendantsInstances = { filterCover }
	else
		coverOnlyParams.FilterDescendantsInstances = {}
	end
	if filterTanks then
		table.insert(include, filterTanks)
	end
	params.FilterDescendantsInstances = include
end

-- Blast damage falls off with distance, but never below a quarter inside the radius.
-- Allies are spared; the blast's owner is not (the original's self-damage rule).
function Weapons.blast(
	position: Vector3,
	radius: number,
	damage: number,
	owner: Tanks.Tank?,
	weapon: string,
	ownerLife: number?
)
	Effect:FireAllClients({
		kind = "explosion",
		position = position,
		radius = radius,
		weapon = weapon,
	})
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
					Tanks.damage(tank, damage * factor, owner, weapon, -flat, ownerLife)
					local hull = tank.model and tank.model.PrimaryPart
					if hull and tank.alive then
						local push = if distance > 0.1 then flat.Unit else Vector3.new(0, 0, 1)
						local velocityChange = push * Combat.blastImpulse * factor
						if tank.player then
							-- A player's client owns its hull's physics, where a server impulse
							-- does nothing: the owner applies the push.
							Knockback:FireClient(tank.player, velocityChange)
						else
							hull:ApplyImpulse(velocityChange * hull.AssemblyMass)
						end
					end
				end
			end
		end
	end
	-- Buildings take the original's structure blast (Buildings.blastDamage); other cover
	-- inside the blast takes the same falloff as tanks. A broken drum chains its own blast.
	Arena.blastBuildings(position, weapon, damage, cause)
	MovableCover.blast(position, radius, damage)
	for _, cover in Arena.covers do
		if
			cover.alive
			and Arena.isDestructible(cover)
			and not Buildings.levelling(cover.def)
			and cover.def.kind ~= "Timber"
		then
			local footprint = math.max(cover.def.w, cover.def.d) * M * 0.35
			local distance = ((cover.position - position) * Vector3.new(1, 0, 1)).Magnitude
			if distance <= radius + footprint then
				local factor = math.max(
					Combat.minimumBlastDamageFraction,
					1 - math.max(0, distance - footprint) / radius
				)
				Arena.damage(cover, damage * factor, position, cause)
			end
		end
	end
	-- Mines caught in a blast go off too.
	for i = #mines, 1, -1 do
		local mine = mines[i]
		if ((mine.position - position) * Vector3.new(1, 0, 1)).Magnitude < radius then
			table.remove(mines, i)
			mine.part:Destroy()
			task.defer(
				Weapons.blast,
				mine.position,
				Config.Mine.blastRadius,
				mine.damage,
				mine.owner,
				"Mine",
				mine.ownerLife
			)
		end
	end
end

Arena.onDrumExploded = function(_cover, position, cause)
	local owner = cause and cause.owner
	-- Defer so a chain of drums resolves one blast at a time, each exactly once.
	task.defer(
		Weapons.blast,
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

function Weapons.fire(tank: Tanks.Tank): boolean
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
	local origin = Vector3.new(hull.Position.X, Combat.shellHeight, hull.Position.Z)
	local muzzle = TankModel.muzzle(model, tank.aim)
	local direction = Vector3.new(math.sin(tank.aim), 0, math.cos(tank.aim))
	-- Trace from the hull's centre to the muzzle so a barrel poking into cover cannot
	-- shoot through it.
	local reach = ((muzzle - hull.Position) * Vector3.new(1, 0, 1)).Magnitude
	refreshFilter()
	local blocked = if filterCover
		then workspace:Raycast(origin, direction * reach, coverOnlyParams)
		else nil
	local spawnDistance = if blocked
		then math.max(0, blocked.Distance - CONTACT_CLEARANCE)
		else reach
	local rank = Config.rankFor(tank.xp)
	-- A bot's difficulty scales what it deals to tanks, in Tanks.damage, not to cover.
	local damage = stats.damage * rank.damage
	local offsets = if weapon == "Spread"
		then { -Combat.spreadAngle, 0, Combat.spreadAngle }
		else { 0 }
	for _, offset in offsets do
		local angle = tank.aim + offset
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
			bounces = stats.bounces,
			pierce = if weapon == "Piercing" then 1 else 0,
			age = 0,
			ignoreOwner = true,
			pierced = {},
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
			sidePellet = if offset ~= 0 then true else nil,
			-- Where the server had the barrel's tip: each client measures from it to the
			-- tip it draws, to launch the round from there.
			muzzle = muzzle,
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

function Weapons.placeMine(tank: Tanks.Tank): boolean
	local position = tank.alive and Tanks.position(tank)
	if not position or tank.mineCooldown > 0 then
		return false
	end
	tank.mineCooldown = Config.Mine.cooldownSeconds
	tank.lastCombat = os.clock()
	-- Each tank keeps a few mines on the field; the oldest goes when it lays another.
	local owned = 0
	for i = #mines, 1, -1 do
		if mines[i].owner == tank then
			owned += 1
			if owned >= Config.Mine.perTank then
				mines[i].part:Destroy()
				table.remove(mines, i)
			end
		end
	end
	local rank = Config.rankFor(tank.xp)
	local part = Instance.new("Part")
	part.Name = "Mine"
	part.Shape = Enum.PartType.Cylinder
	part.Size = Vector3.new(0.18 * M, 0.9 * M, 0.9 * M)
	part.CFrame = CFrame.new(position.X, 0.09 * M, position.Z) * CFrame.Angles(0, 0, math.pi / 2)
	part.Color = Color3.fromRGB(64, 70, 52)
	part.Material = Enum.Material.Metal
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part:SetAttribute("Team", tank.team)
	part.Parent = Arena.folder
	local light = Instance.new("Part")
	light.Name = "Light"
	light.Shape = Enum.PartType.Ball
	light.Size = Vector3.new(0.15, 0.15, 0.15) * M
	light.CFrame = CFrame.new(position.X, 0.2 * M, position.Z)
	light.Color = Config.Teams[tank.team].color
	light.Material = Enum.Material.Neon
	light.Anchored = true
	light.CanCollide = false
	light.CanQuery = false
	light.Parent = part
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

local function endShot(index: number, position: Vector3, how: string)
	local shot = shots[index]
	table.remove(shots, index)
	ShotEnd:FireAllClients({ id = shot.id, position = position, how = how, weapon = shot.weapon })
	-- An expired or zapped rocket vanishes without a blast.
	if shot.weapon == "Rocket" and how ~= "expired" and how ~= "zapped" then
		Weapons.blast(
			position,
			Combat.rocketBlastRadius,
			shot.damage,
			shot.owner,
			"Rocket",
			shot.ownerLife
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

-- A round meeting a timber wall's standing member (projectiles.rs
-- `strike_structure_part`): a rocket breaks it and bursts (its blast at the shot's end);
-- an armour-piercing round breaks it and flies on; any other breaks it if it can and,
-- fused, flies on FUSE_DISTANCE through the gap to burst there (at once, as the port
-- sweeps it), or bursts where it struck. Returns the outcome and where the round ended.
local function strikeTimber(
	shot: Shot,
	result: RaycastResult,
	wall: any,
	index: number
): (string, Vector3?)
	local along = Vector3.new(shot.velocity.X, 0, shot.velocity.Z)
	along = if along.Magnitude > 1e-6 then along.Unit else Vector3.new(0, 0, -1)
	if shot.weapon == "Rocket" then
		Arena.strikeTimber(wall, index, shot.damage, true, result.Position, along, shot)
		return "stop", nil
	elseif shot.weapon == "Piercing" then
		Arena.strikeTimber(wall, index, shot.damage, true, result.Position, along, shot)
		return "pass", nil
	end
	local broke = Arena.strikeTimber(wall, index, shot.damage, false, result.Position, along, shot)
	local burst = if broke
		then result.Position + along * Config.Structure.fuseDistance * M
		else result.Position
	Arena.timberBurst(burst, shot.damage, shot)
	return "stop", burst
end

-- Returns whether the shot flew on through a shattered post.
local function strikeLying(shot: Shot, lying: RaycastResult): boolean
	local point = lying.Position
	TimberWall.impact(lying.Instance, point)
	if shot.weapon == "Piercing" then
		return TimberWall.pierceLying(lying.Instance, shot.damage, point)
	elseif shot.weapon ~= "Rocket" then
		Arena.timberBurst(point, shot.damage, shot)
	end
	return false
end

-- Resolve one contact. Returns "stop", "bounce" or "pass", and where a stopped round
-- ended when not where it met the part.
local function contact(shot: Shot, result: RaycastResult): (string, Vector3?)
	local hitTank = Tanks.ofPart(result.Instance)
	if hitTank then
		if not hitTank.alive then
			return "pass"
		end
		if
			(hitTank == shot.owner and shot.ignoreOwner) or shot.pierced[hitTank.model :: Instance]
		then
			return "pass"
		end
		if hitTank.team == shot.team and hitTank ~= shot.owner then
			-- Allies block the lane without losing hull or shield.
			return "stop"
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
		-- The model as hit: a killing round wrecks the tank, which clears `hitTank.model`.
		local hitModel = hitTank.model :: Instance
		if shot.weapon ~= "Rocket" then
			-- projectiles.rs Contact::Tank puts the source a metre back along the
			-- last leg, even for an off-centre hit or a shot that bounced.
			Tanks.damage(
				hitTank,
				shot.damage,
				shot.owner,
				shot.weapon,
				-shot.velocity.Unit * M,
				shot.ownerLife
			)
		end
		if shot.pierce > 0 then
			shot.pierce -= 1
			shot.pierced[hitModel] = true
			return "pass"
		end
		return "stop"
	end
	local _, wall, member = Arena.timberMember(result.Instance)
	if wall and member then
		return strikeTimber(shot, result, wall, member)
	end
	local cover = Arena.coverOf(result.Instance)
	if cover then
		-- Dragon's teeth take the shove whatever the round does next.
		MovableCover.hit(cover, shot.weapon, shot.velocity, result.Position)
		local destructible = Arena.isDestructible(cover)
		-- A cover the original builds of parts (projectiles.rs `strike_structure_part`):
		-- an armour-piercing round breaks through it and flies on, keeping its piercing
		-- for a tank behind; nothing glances off it, a ricochet round bursting on it as a
		-- standard shell does.
		local structure = destructible and Buildings.isStructure(cover.def.kind)
		if destructible and shot.weapon ~= "Rocket" then
			local broke = Arena.damage(
				cover,
				Buildings.hitDamage(cover.def, shot.weapon, shot.damage),
				result.Position,
				shot
			)
			if broke and shot.weapon == "Piercing" then
				return "pass"
			end
		end
		if structure then
			return if shot.weapon == "Piercing" then "pass" else "stop"
		end
		if shot.pierce > 0 and destructible then
			shot.pierce -= 1
			return "pass"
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

-- Cover between a laser and a round shields the round (laser_defense.rs `visible`).
local laserParams = RaycastParams.new()
laserParams.FilterType = Enum.RaycastFilterType.Include
laserParams.IgnoreWater = true

local laserRandom = Random.new()

-- When, within the next `dt`, an enemy laser first gets a clear chance at this round:
-- its relative motion must bring it inside the laser's range, inbound and within the
-- threat radius, at a moment the laser has recharged. Returns the tank and that time.
local function laserChance(shot: Shot, dt: number): (Tanks.Tank?, number)
	local settings = Config.LaserDefense
	local now = os.clock()
	for _, tank in Tanks.list do
		if
			not tank.alive
			or tank.laser <= 0
			or tank.team == shot.team
			or shot.laserChecked[tank.id]
		then
			continue
		end
		local model = tank.model
		local hull = model and model.PrimaryPart
		if not hull then
			continue
		end
		local tankVelocity = hull.AssemblyLinearVelocity
		local dx = shot.position.X - hull.Position.X
		local dz = shot.position.Z - hull.Position.Z
		local vx = shot.velocity.X - tankVelocity.X
		local vz = shot.velocity.Z - tankVelocity.Z
		local speed2 = vx * vx + vz * vz
		local approach = dx * vx + dz * vz
		if speed2 < 1e-8 or approach >= 0 then
			continue
		end
		local distance2 = dx * dx + dz * dz
		if distance2 - approach * approach / speed2 > settings.threatRadius ^ 2 then
			continue
		end
		local c = distance2 - settings.range ^ 2
		local discriminant = approach * approach - speed2 * c
		if discriminant < 0 then
			continue
		end
		local entry = if c <= 0 then 0 else (-approach - math.sqrt(discriminant)) / speed2
		if entry < 0 then
			continue
		end
		local time = math.max(entry, tank.laserReady - now)
		if time > dt then
			continue
		end
		if time > entry then
			local stillInbound = approach + speed2 * time < 0
			local exit = (-approach + math.sqrt(discriminant)) / speed2
			if not stillInbound or time > exit then
				continue
			end
		end
		local target = shot.position + shot.velocity * time
		local origin = Vector3.new(hull.Position.X, target.Y, hull.Position.Z) + tankVelocity * time
		laserParams.FilterDescendantsInstances = if Arena.coverFolder
			then { Arena.coverFolder }
			else {}
		if workspace:Raycast(origin, target - origin, laserParams) then
			continue
		end
		return tank, time
	end
	return nil, 0
end

-- Give every enemy laser in reach its one chance at the round; returns true if zapped.
local function tryLaser(index: number, dt: number): boolean
	local shot = shots[index]
	while true do
		local tank, time = laserChance(shot, dt)
		if not tank then
			return false
		end
		shot.laserChecked[tank.id] = true
		if laserRandom:NextNumber() < Config.LaserDefense.chance then
			tank.laserReady = os.clock() + time + Config.LaserDefense.recharge
			local at = shot.position + shot.velocity * time
			local hull = (tank.model :: Model).PrimaryPart :: BasePart
			Effect:FireAllClients({
				kind = "laser",
				from = hull.Position
					+ Vector3.new(0, Config.Vehicles[tank.vehicle].height + 0.6 * M, 0),
				to = at,
				color = Config.Pickups.Laser.color,
				weapon = shot.weapon,
			})
			endShot(index, at, "zapped")
			return true
		end
	end
end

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

local function stepShot(index: number, dt: number): boolean
	local shot = shots[index]
	local half = Arena.half() + 4 * M
	if
		shot.age + dt > Combat.projectileLifetime
		or math.abs(shot.position.X) > half
		or math.abs(shot.position.Z) > half
	then
		endShot(index, shot.position, "expired")
		return false
	end
	if shot.path then
		updatePath(shot, shot.path, dt)
	end
	shot.age += dt
	if shot.weapon == "Rocket" and shot.age < Combat.rocketAccelerationSeconds then
		-- Rockets build up to their top speed over their first second.
		local base = Config.Weapons.Rocket.speed
		local top = base * Combat.rocketTopSpeedMultiplier
		local speed = base + (top - base) * math.min(1, shot.age / Combat.rocketAccelerationSeconds)
		shot.velocity = shot.velocity.Unit * speed
	end
	if tryLaser(index, dt) then
		return false
	end
	local remaining = dt
	for _ = 1, MAX_CONTACTS_PER_STEP do
		local travel = shot.velocity * remaining
		local result = workspace:Raycast(shot.position, travel, params)
		-- A timber wall's fallen member lying under the shell's path, if it comes first.
		local lying = TimberWall.lyingInPath(shot.position, travel)
		if lying and (not result or lying.Distance < result.Distance) then
			if strikeLying(shot, lying) then
				-- The broken member is gone. Keep the shell on its own
				-- line, above the low cast's point on the post.
				local fraction = lying.Distance / travel.Magnitude
				shot.position += travel * fraction
				remaining *= 1 - fraction
				continue
			end
			endShot(index, lying.Position, "hit")
			return false
		end
		if not result then
			shot.position += travel
			return true
		end
		local fraction = result.Distance / math.max(travel.Magnitude, 1e-6)
		remaining *= 1 - fraction
		local outcome, ended = contact(shot, result)
		local direction = travel.Unit
		if outcome == "stop" then
			endShot(index, ended or result.Position, "hit")
			return false
		elseif outcome == "bounce" then
			shot.position = result.Position + shot.velocity.Unit * CONTACT_CLEARANCE * M
			ShotUpdate:FireAllClients({
				id = shot.id,
				position = shot.position,
				velocity = shot.velocity,
			})
		else
			-- Pass through: step just past this part and keep sweeping.
			shot.position = result.Position + direction * (CONTACT_CLEARANCE * M + 0.3 * M)
			if Tanks.ofPart(result.Instance) and shot.weapon == "Piercing" then
				ShotUpdate:FireAllClients({
					id = shot.id,
					position = shot.position,
					velocity = shot.velocity,
				})
			end
		end
	end
	return true
end

-- Rounds of opposing teams that meet knock each other out of the air; a piercing round
-- survives the meeting once.
local function interceptions()
	local radius = Combat.interceptionRadius
	local i = 1
	while i <= #shots do
		local a = shots[i]
		local removedA = false
		local j = i + 1
		while j <= #shots do
			local b = shots[j]
			if a.team ~= b.team and (a.position - b.position).Magnitude < radius then
				local middle = (a.position + b.position) / 2
				local keepA, keepB = a.pierce > 0, b.pierce > 0
				if keepA then
					a.pierce -= 1
				end
				if keepB then
					b.pierce -= 1
				end
				if not keepB then
					endShot(j, middle, "intercepted")
				else
					j += 1
				end
				if not keepA then
					endShot(i, middle, "intercepted")
					removedA = true
					break
				end
			else
				j += 1
			end
		end
		if not removedA then
			i += 1
		end
	end
end

-- Triggered mines blast after the sweep: a blast takes the mines it catches off the list,
-- which would shift the indices still to visit.
local function stepMines(dt: number)
	local triggeredMines: { Mine } = {}
	local triggerSq = Config.Mine.triggerRadius * Config.Mine.triggerRadius
	for i = #mines, 1, -1 do
		local mine = mines[i]
		mine.arm -= dt
		mine.life -= dt
		local triggered = false
		if mine.arm <= 0 then
			local mx, mz = mine.position.X, mine.position.Z
			for _, tank in Tanks.list do
				local at = tank.alive and tank.team ~= mine.team and Tanks.position(tank)
				if at then
					local dx, dz = at.X - mx, at.Z - mz
					if dx * dx + dz * dz < triggerSq then
						triggered = true
						break
					end
				end
			end
		end
		if triggered then
			table.remove(mines, i)
			mine.part:Destroy()
			table.insert(triggeredMines, mine)
		elseif mine.life <= 0 then
			table.remove(mines, i)
			mine.part:Destroy()
		end
	end
	for _, mine in triggeredMines do
		Weapons.blast(
			mine.position + Vector3.new(0, 0.5 * M, 0),
			Config.Mine.blastRadius,
			mine.damage,
			mine.owner,
			"Mine",
			mine.ownerLife
		)
	end
end

-- Between rounds nothing fires and mines lie dormant; rounds already in flight land.
function Weapons.step(dt: number, playing: boolean)
	refreshFilter()
	if playing then
		for _, tank in Tanks.list do
			if tank.firing and tank.alive then
				Weapons.fire(tank)
			end
		end
	end
	local i = 1
	while i <= #shots do
		if stepShot(i, dt) then
			i += 1
		end
	end
	interceptions()
	if playing then
		stepMines(dt)
	end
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
