-- Server entry point: build the world, seat players, and run the game at the physics
-- rate. Order each step as the original's Simulation::step does in spirit: match time
-- and commands, then rounds and their contacts, then pickups.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local MeshData = require(Shared.MeshData)
local Net = require(Shared.Net)

local Arena = require(script.Parent.Arena)
local Bots = require(script.Parent.Bots)
local CareerStore = require(script.Parent.CareerStore)
local Leaderboards = require(script.Parent.Leaderboards)
local TankFinish = require(Shared.TankFinish)
local DebugHook = require(script.Parent.DebugHook)
local Deployment = require(script.Parent.Deployment)
local HouseCollapse = require(script.Parent.HouseCollapse)
local Match = require(script.Parent.Match)
local Pickups = require(script.Parent.Pickups)
local ServerStats = require(script.Parent.ServerStats)
local StartupFailure = require(script.Parent.StartupFailure)
local Tanks = require(script.Parent.Tanks)
local TankVisuals = require(Shared.TankVisuals)
local TankModel = require(Shared.TankModel)
local Weapons = require(script.Parent.Weapons)

-- Replicate one template per paint before play. A shot never waits for a mesh
-- build or for a new server instance to arrive. MeshData recentres the vertices,
-- so preserve the authored origin for the tracer, plume and spinning disc.
local function prepareProjectiles()
	local indexes = MeshData.meshesFolder()
	local index = indexes and indexes:FindFirstChild("Projectiles")
	if not index then
		warn("Missing Projectiles mesh index, using simple rounds")
		return
	end
	local group = require(index :: ModuleScript) :: MeshData.Group
	MeshData.prepare(group)
	local folder = Instance.new("Folder")
	folder.Name = "Projectiles"
	for name, model in group.models do
		local part, center = MeshData.part(group, model[1].chunks[1])
		if part then
			part.Name = name
			part.Anchored = true
			part.CastShadow = false
			part.PivotOffset = CFrame.new(-center)
			part.Parent = folder
		end
	end
	folder.Parent = ReplicatedStorage
end

-- Both teams' support vehicles use server-built meshes. Publish one
-- carrier per chunk, before deployment, so the client can draw the hull
-- behind the hangar. Replication alone can leave just the barrel showing.
local function prepareHunters()
	TankVisuals.prepare("Humvee")
	local group = TankModel.meshes("Humvee")
	if not group then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "HunterMeshes"
	for id in group.chunks do
		local part = MeshData.part(group, id)
		if part then
			part.Transparency = 1
			part:AddTag(Config.OpeningMeshTag)
			part.Parent = folder
		end
	end
	folder.Parent = ReplicatedStorage
end

-- The opening vote has no live tanks to clone. Share static display copies of
-- the three player vehicles, using the same prepared assets as their first spawn.
local function prepareGarage()
	local folder = Instance.new("Folder")
	folder.Name = "GarageTanks"
	folder.Parent = ReplicatedStorage
	local function preparePair(id: string)
		for team = 1, 2 do
			local model = TankModel.build(id, team, Vector3.zero, 0)
			model:SetAttribute("OwnerUserId", -1)
			TankVisuals.dress(model)
			for _, part in model:GetChildren() do
				if part:IsA("BasePart") then
					if part.Transparency == 1 and part ~= model.PrimaryPart then
						part:Destroy()
					else
						part:ClearAllChildren()
						part.Anchored = true
						part.CanCollide = false
						part.CanQuery = false
						part.CanTouch = false
					end
				end
			end
			model.Name = id .. team
			model:SetAttribute("PreviewDescendants", #model:GetDescendants())
			model.Parent = folder
		end
	end
	-- Show the default hangar choice first without changing the carousel order.
	preparePair("Balanced")
	for _, id in Config.VehicleOrder do
		if id ~= "Balanced" then
			task.wait()
			preparePair(id)
		end
	end
end

Players.CharacterAutoLoads = false
-- A failed build must release the client into an error state. Keep the
-- traceback in server logs and replicate only the stage that failed.
local BUILD_PROGRESS_SECONDS = 0.1
local EMPTY_SERVER_GRACE = 1
ReplicatedStorage:SetAttribute("WorldReady", false)
ReplicatedStorage:SetAttribute("BuildFailed", nil)
ReplicatedStorage:SetAttribute("MenuReady", false)
local function attempt(stage: string, work: () -> ())
	local ok, reason = xpcall(work, debug.traceback)
	if not ok then
		warn(`Startup failed during {stage}: {reason}`)
		StartupFailure.report(stage)
	end
	return ok
end

Tanks.init()
CareerStore.init(function(player)
	local tank = Tanks.ofPlayer(player)
	if tank and tank.alive and tank.model then
		TankFinish.apply(tank.model, player:GetAttribute("CareerFinish"))
	end
end)
local soloMap = Deployment.openingMap()
if soloMap == "Neighborhood" then
	MeshData.useReservedNeighborhoodAtlases()
	HouseCollapse.keepBodiesInWorld()
end
if not attempt("match setup", function()
	Match.init(soloMap)
end) then
	return
end
ReplicatedStorage:SetAttribute("BuildMap", require(Shared.Layout).maps[Match.mapId()].name)

local Input = Net.remote("Input")
local Command = Net.remote("Command")
local Effect = Net.remote("Effect")

local function finite(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

-- Remotes are open to anything a client sends, so each payload is checked for type and
-- range and each player's events are rate limited by a token bucket. The fire rate needs
-- no limit here: the server fires on its own reload clock while the button is held.
type Bucket = { tokens: number, clock: number }
local INPUT_RATE = { perSecond = 40, burst = 40 } -- ~20 Hz aim plus fire-button changes
local COMMAND_RATE = { perSecond = 12, burst = 20 } -- ammo keys, wheel ticks, mines
local buckets: { [Player]: { input: Bucket, command: Bucket } } = {}

local function allow(player: Player, kind: "input" | "command"): boolean
	local entry = buckets[player]
	if not entry then
		if player.Parent ~= Players then
			return false
		end
		entry = {
			input = { tokens = INPUT_RATE.burst, clock = os.clock() },
			command = { tokens = COMMAND_RATE.burst, clock = os.clock() },
		}
		buckets[player] = entry
	end
	local rate = if kind == "input" then INPUT_RATE else COMMAND_RATE
	local bucket = entry[kind]
	local t = os.clock()
	bucket.tokens = math.min(rate.burst, bucket.tokens + (t - bucket.clock) * rate.perSecond)
	bucket.clock = t
	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens -= 1
	return true
end

Players.PlayerRemoving:Connect(function(player: Player)
	buckets[player] = nil
end)

local function receiveInput(
	player: Player,
	aim: any,
	firing: any,
	sequence: any,
	drive: any,
	edge: boolean,
	afterTrigger: any?
)
	if not allow(player, "input") or not finite(aim) or type(firing) ~= "boolean" then
		return
	end
	local tank = Tanks.ofPlayer(player)
	if
		Match.paused()
		or Match.phase() ~= "playing"
		or not tank
		or not tank.alive
		or not finite(sequence)
		or sequence <= tank.inputSequence
		or (finite(afterTrigger) and afterTrigger > tank.inputSequence)
	then
		return
	end
	-- A late unreliable packet must not press fire again after a release.
	tank.inputSequence = sequence
	tank.inputExpires = os.clock() + Config.Match.inputLeaseSeconds
	tank.aim = Driving.angleDelta(0, aim)
	tank.drive = if finite(drive)
		then math.clamp(
			drive,
			-Config.Vehicles[tank.vehicle].speed,
			Config.Vehicles[tank.vehicle].speed
		)
		else 0
	-- A release, or assist resuming on a different target, can arrive
	-- before the next weapons step. Keep the tapped bearing for one shot.
	if firing and (edge or not tank.firing) then
		tank.pressedAim = tank.aim
	end
	tank.firing = firing
	if firing or tank.drive ~= 0 then
		tank.participated = true
	end
	Tanks.publishAim(tank)
end

Input.OnServerEvent:Connect(function(player, aim, firing, sequence, drive, afterTrigger)
	receiveInput(player, aim, firing, sequence, drive, false, afterTrigger)
end)

Net.remote("Trigger").OnServerEvent:Connect(function(player, aim, firing, sequence, drive)
	receiveInput(player, aim, firing, sequence, drive, true)
end)

Command.OnServerEvent:Connect(function(player: Player, command: any)
	if
		not ReplicatedStorage:GetAttribute("MenuReady")
		or not allow(player, "command")
		or type(command) ~= "table"
	then
		return
	end
	local kind = command.kind
	if kind == "leaders" then
		Leaderboards.request(command.board)
		return
	elseif kind == "music" then
		CareerStore.setMusic(player, command.volume)
		return
	elseif kind == "finish" then
		CareerStore.equip(player, command.finish, command.slot)
		return
	elseif kind == "arrival" or kind == "deploy" or kind == "readySolo" then
		Deployment.request(player, command)
		return
	elseif kind == "pauseSolo" or kind == "endSolo" then
		Match.controlSolo(player, kind, command.paused)
		return
	elseif kind == "readyTeam" then
		Match.readyTeam(player, command.id)
		return
	elseif kind == "vote" then
		Match.vote(player, command)
		return
	elseif Match.paused() or Match.phase() ~= "playing" then
		return
	elseif kind == "vehicle" then
		local vehicle = command.vehicle
		if type(vehicle) == "string" and Config.Vehicles[vehicle] then
			Match.chooseVehicle(player, vehicle)
		end
		return
	end
	local tank = Tanks.ofPlayer(player)
	if not tank or not tank.alive or not tank.model or command.model ~= tank.model then
		return
	end
	local weapon = command.weapon
	if kind == "ammo" and type(weapon) == "string" and table.find(Config.AmmoOrder, weapon) then
		Tanks.select(tank, weapon)
		Tanks.publish(tank)
	elseif kind == "cycle" and (command.direction == 1 or command.direction == -1) then
		Tanks.cycle(tank, command.direction)
		Tanks.publish(tank)
	elseif kind == "mine" and Weapons.placeMine(tank) then
		Effect:FireClient(player, { kind = "minePlaced" })
	end
end)

-- Transferred Solo players start directly in their reserved room. Keep
-- their arrival gated until that map is ready.
if not soloMap then
	ReplicatedStorage:SetAttribute("MenuReady", true)
end
do
	task.defer(MeshData.namedImage, "textures_tanks_armor_wear")
	if soloMap == "Neighborhood" then
		task.defer(MeshData.namedImage, "textures_trees_atlas")
		task.defer(MeshData.namedImage, "textures_trees_atlas_opaque")
		task.defer(MeshData.namedImage, "textures_pickups_atlas")
		task.defer(MeshData.namedImage, "textures_houses_solar")
	end
	local jobs = {
		-- Start the CDN requests before decoding the local meshes.
		{
			"tanks",
			function()
				TankVisuals.prepare("Balanced")
				TankVisuals.botLiveries().Parent = ReplicatedStorage
				-- GarageStage retries incomplete previews. Neither a late preview
				-- nor a cosmetic error should delay the first round.
				task.defer(prepareGarage)
			end,
		},
		{ "supplies", Pickups.prepare },
		{
			"scenery",
			function()
				Arena.prepare(Match.mapId())
			end,
		},
		{ "effects", prepareProjectiles },
	}
	-- Reserved Solo rooms return to Team Battle by teleport. Only a room
	-- that can host a team round needs the Support bots' Hunter meshes.
	if not soloMap then
		table.insert(jobs, { "hunters", prepareHunters })
	end
	local finished = 0
	local pending = {}
	for _, job in jobs do
		pending[job[1]] = true
	end
	ReplicatedStorage:SetAttribute("BuildTotal", #jobs)
	ReplicatedStorage:SetAttribute("BuildProgress", 0)
	for _, job in jobs do
		task.spawn(function()
			if attempt(job[1], job[2]) then
				finished += 1
				pending[job[1]] = nil
				if finished == #jobs - 1 then
					ReplicatedStorage:SetAttribute("BuildLast", (next(pending)))
				end
				ReplicatedStorage:SetAttribute("BuildFinished", finished)
			end
		end)
	end
	local function waitForAssets(): boolean
		local lastReport = -math.huge
		while finished < #jobs do
			if ReplicatedStorage:GetAttribute("BuildFailed") then
				return false
			end
			if os.clock() - lastReport >= BUILD_PROGRESS_SECONDS then
				lastReport = os.clock()
				local done, queued = MeshData.buildProgress()
				if queued > 0 then
					ReplicatedStorage:SetAttribute("BuildProgress", done / queued)
				end
			end
			task.wait()
		end
		-- With server-side templates a whole Village can finish before the first
		-- player connects. Keep its thousands of descendants out of the initial
		-- menu snapshot. Never hold a connected player or a reserved Solo room.
		if not soloMap then
			local waited = 0
			while waited < EMPTY_SERVER_GRACE and not Players:GetPlayers()[1] do
				waited += task.wait()
			end
		end
		ReplicatedStorage:SetAttribute("BuildProgress", 1)
		return true
	end
	if
		not attempt("arena setup", function()
			Arena.build(Match.mapId(), waitForAssets, Match.untimedOpening)
			if not ReplicatedStorage:GetAttribute("BuildFailed") then
				Match.finishOpening()
			end
		end) or ReplicatedStorage:GetAttribute("BuildFailed")
	then
		return
	end
end
DebugHook.init()
ServerStats.start()
ReplicatedStorage:SetAttribute("WorldReady", true)
ReplicatedStorage:SetAttribute("MenuReady", true)
RunService.PreSimulation:Connect(function()
	if not Match.awaitingDeployment() and not Match.paused() and Match.phase() == "playing" then
		Tanks.runDown()
	end
end)
RunService.Heartbeat:Connect(function(dt: number)
	if Match.paused() then
		return
	end
	local stepStarted = os.clock()
	dt = math.min(dt, 1 / 20)
	Match.step(dt)
	local playing = Match.phase() == "playing"
	if not playing then
		-- A death can occur inside Weapons.step. Clear its remaining shots only
		-- once that pass has finished iterating over them.
		if #Weapons.shots > 0 or #Weapons.mines > 0 then
			Weapons.clear()
		end
		-- Between rounds every tank holds still. Bots stop their tracks here; a player's
		-- client stops its own (writing the movers of a client-owned hull would replicate
		-- over the owner's).
		for _, tank in Tanks.list do
			tank.firing = false
			if tank.isBot and tank.alive and tank.model then
				Driving.apply(tank.model, { heading = tank.heading, velocity = Vector2.zero })
			end
		end
		return
	end
	Bots.step(dt)
	Tanks.step(dt)
	Weapons.step(dt, true)
	if Match.phase() == "playing" then
		Pickups.step(dt)
	end
	ServerStats.recordStep(os.clock() - stepStarted)
end)
