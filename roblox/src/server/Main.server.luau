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
local DebugHook = require(script.Parent.DebugHook)
local Match = require(script.Parent.Match)
local Pickups = require(script.Parent.Pickups)
local ServerStats = require(script.Parent.ServerStats)
local Tanks = require(script.Parent.Tanks)
local TankVisuals = require(Shared.TankVisuals)
local Weapons = require(script.Parent.Weapons)

Players.CharacterAutoLoads = false
-- Clients keep their loading view (ReplicatedFirst Loading) up until this turns true:
-- the first round's map, the tanks and the supply drops are built from the original's
-- meshes first, together, so no one sees the stand-in parts they replace.
-- How often the build reports its progress to the loading views.
local BUILD_PROGRESS_SECONDS = 0.1

local scriptStarted = os.clock()
ReplicatedStorage:SetAttribute("WorldReady", false)
Tanks.init()
DebugHook.init()
do
	local building = 3
	local waiter = coroutine.running()
	local waiting = false
	local function built()
		building -= 1
		if building == 0 and waiting then
			waiting = false
			task.defer(waiter)
		end
	end
	task.spawn(function()
		TankVisuals.prepare(Tanks.folder)
		built()
	end)
	task.spawn(function()
		Pickups.prepare()
		built()
	end)
	task.spawn(function()
		Arena.prepare(Match.mapId())
		built()
	end)
	-- The loading view fills its bar with how far the models' downloads and builds have
	-- come (MeshData.buildProgress).
	ReplicatedStorage:SetAttribute("BuildProgress", 0)
	local updater = task.spawn(function()
		while building > 0 do
			task.wait(BUILD_PROGRESS_SECONDS)
			ReplicatedStorage:SetAttribute("BuildProgress", MeshData.buildProgress())
		end
	end)
	if building > 0 then
		waiting = true
		coroutine.yield()
	end
	task.cancel(updater)
	ReplicatedStorage:SetAttribute("BuildProgress", 1)
end
-- What the first world's build waited on, for the loading views to log: a live server's
-- downloads are what Studio's cache hides.
local buildReport = string.format(
	"%.2f s after the server's scripts started: %s",
	os.clock() - scriptStarted,
	MeshData.buildReport()
)
Match.init()
ServerStats.start()
print(`Main: the world was ready {buildReport}`)
ReplicatedStorage:SetAttribute("BuildReport", buildReport)
ReplicatedStorage:SetAttribute("WorldReady", true)

local Input = Net.remote("Input")
local Command = Net.remote("Command")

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

Input.OnServerEvent:Connect(function(player: Player, aim: any, firing: any)
	if not allow(player, "input") or not finite(aim) or type(firing) ~= "boolean" then
		return
	end
	local tank = Tanks.ofPlayer(player)
	if not tank or not tank.alive then
		return
	end
	tank.aim = Driving.angleDelta(0, aim)
	tank.firing = firing and Match.phase() == "playing"
	Tanks.publishAim(tank)
end)

Command.OnServerEvent:Connect(function(player: Player, command: any)
	if not allow(player, "command") or type(command) ~= "table" then
		return
	end
	local kind = command.kind
	if kind == "vehicle" then
		local vehicle = command.vehicle
		if type(vehicle) == "string" and Config.Vehicles[vehicle] then
			Match.chooseVehicle(player, vehicle)
		end
		return
	elseif kind == "map" then
		-- Battle Setup's MAP and DIFFICULTY: only the room's host steers them, and Match
		-- checks that along with the choice.
		if type(command.id) == "string" then
			Match.pickMap(player, command.id)
		end
		return
	elseif kind == "difficulty" then
		if type(command.value) == "string" then
			Match.setDifficulty(player, command.value)
		end
		return
	end
	local tank = Tanks.ofPlayer(player)
	if not tank or not tank.alive then
		return
	end
	local weapon = command.weapon
	if kind == "ammo" and type(weapon) == "string" and Config.Weapons[weapon] then
		Tanks.select(tank, weapon)
		Tanks.publish(tank)
	elseif kind == "cycle" and (command.direction == 1 or command.direction == -1) then
		Tanks.cycle(tank, command.direction)
		Tanks.publish(tank)
	elseif kind == "mine" and Match.phase() == "playing" then
		Weapons.placeMine(tank)
	end
end)

RunService.Heartbeat:Connect(function(dt: number)
	local stepStarted = os.clock()
	dt = math.min(dt, 1 / 20)
	Match.step(dt)
	local playing = Match.phase() == "playing"
	if playing then
		Bots.step(dt)
	else
		-- Between rounds every tank holds still. Bots stop their tracks here; a player's
		-- client stops its own (writing the movers of a client-owned hull would replicate
		-- over the owner's).
		for _, tank in Tanks.list do
			tank.firing = false
			if tank.isBot and tank.alive and tank.model then
				Driving.apply(tank.model, { heading = tank.heading, velocity = Vector2.zero })
			end
		end
	end
	Tanks.step(dt)
	Weapons.step(dt, playing)
	Pickups.step(dt)
	ServerStats.recordStep(os.clock() - stepStarted)
end)
