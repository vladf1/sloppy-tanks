-- Team Battle: six a side (fifteen on the stress levels), humans first and bots filling the rest. First to the score
-- limit, or the higher score when the clock runs out, wins; a timed tie goes to next-kill
-- overtime. The round's state lives in attributes on ReplicatedStorage.Match.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Teams = game:GetService("Teams")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)

local Arena = require(script.Parent.Arena)
local Bots = require(script.Parent.Bots)
local Pickups = require(script.Parent.Pickups)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)

-- Level modules register their ground, builders and rules on the arena when loaded.
for _, level in script.Parent.Levels:GetChildren() do
	if level:IsA("ModuleScript") then
		require(level)
	end
end

local RoundOver = Net.remote("RoundOver")

local Match = {}

local BOT_NAMES = {
	"IRON JACK",
	"SIDEWINDER",
	"NITRO",
	"TREADHEAD",
	"HOTSHOT",
	"RIVET",
	"DUST DEVIL",
	"BULLSEYE",
	"SCRAP KING",
	"VEX",
	"BLACKTOP",
	"WRECKER",
	"FLINT",
	"GRIT",
	"BOLT",
	"ROAD RAGE",
	"CRATER",
	"SMOKESCREEN",
	"LOCKJAW",
	"RUMBLE",
	"CANNONBALL",
	"COPPERHEAD",
	"RUSTY",
	"BADGER",
	"DEADBOLT",
	"HELLCAT",
	"RICOCHET",
	"ROADBLOCK",
	"BUZZSAW",
	"CROWBAR",
	"THUNDERCLAP",
	"FLATLINE",
	"SLEDGE",
	"IRONCLAD",
	"REDLINE",
	"DIESEL",
	"DREADNOUGHT",
	"JUNKYARD",
	"SCORCH",
	"BRASS KNUCKLE",
}

local state: Folder
local robloxTeams: { Team } = {}
local scores = { 0, 0 }
local timeLeft = Config.Match.roundTime
local phase = "playing"
local overtime = false
local intermission = 0
-- The rotation advances one map a round; the round report names the next one. Two
-- Workspace attributes steer it on a server: `ExtraLevels` (true adds the Stress Grid
-- and the Scrap Yard) and `Level` (a map id every round plays, for testing a level).
local currentId = Layout.order[1]

local function forcedLevel(): string?
	local forced = workspace:GetAttribute("Level")
	if type(forced) == "string" and Layout.maps[forced] then
		return forced
	end
	return nil
end

local function rotation(): { string }
	local list = table.clone(Layout.order)
	if workspace:GetAttribute("ExtraLevels") == true then
		for _, id in Layout.extraOrder do
			table.insert(list, id)
		end
	end
	return list
end

local function followingId(): string
	local forced = forcedLevel()
	if forced then
		return forced
	end
	local list = rotation()
	local index = table.find(list, currentId) or 0
	return list[index % #list + 1]
end

local function currentMap(): Layout.MapInfo
	return Layout.maps[currentId]
end

-- The id of the map the current (or, before `init`, the first) round plays.
function Match.mapId(): string
	return currentId
end

local function nextMap(): Layout.MapInfo
	return Layout.maps[followingId()]
end

local function publish()
	state:SetAttribute("Phase", phase)
	state:SetAttribute("TimeLeft", math.max(0, timeLeft))
	state:SetAttribute("Score1", scores[1])
	state:SetAttribute("Score2", scores[2])
	state:SetAttribute("Overtime", overtime)
	state:SetAttribute("ScoreLimit", Config.Match.scoreLimit)
	state:SetAttribute("MapName", currentMap().name)
	state:SetAttribute("MapId", currentId)
end

local function setupTeams()
	for i, info in Config.Teams do
		local name = if i == 1 then "Blue" else "Red"
		local team = Teams:FindFirstChild(name) :: Team?
		if not team then
			team = Instance.new("Team")
			team.Name = name
			team.TeamColor = BrickColor.new(info.color)
			team.AutoAssignable = false
			team.Parent = Teams
		end
		robloxTeams[i] = team :: Team
	end
end

local function counts(): { { humans: number, bots: { Tanks.Tank } } }
	local result = { { humans = 0, bots = {} }, { humans = 0, bots = {} } }
	for _, tank in Tanks.list do
		if tank.isBot then
			table.insert(result[tank.team].bots, tank)
		else
			result[tank.team].humans += 1
		end
	end
	return result
end

local function unusedBotName(): string
	local used = {}
	for _, tank in Tanks.list do
		used[tank.name] = true
	end
	local free = {}
	for _, name in BOT_NAMES do
		if not used[name] then
			table.insert(free, name)
		end
	end
	return free[math.random(1, math.max(1, #free))] or "BOT"
end

-- A tank leaving the match takes its mines and rounds in flight with it.
local function removeTank(tank: Tanks.Tank)
	Weapons.forget(tank)
	Tanks.remove(tank)
end

-- Keep each side at the team size: humans take seats from bots, waiting or wrecked
-- bots first so a seat is not pulled out from under a fight.
local function balanceBots()
	local sides = counts()
	for team = 1, 2 do
		local side = sides[team]
		local wanted = math.max(0, currentMap().rules.teamSize - side.humans)
		table.sort(side.bots, function(a, b)
			return a.alive and not b.alive
		end)
		while #side.bots > wanted do
			local bot = table.remove(side.bots) :: Tanks.Tank
			removeTank(bot)
		end
		while #side.bots < wanted do
			local vehicle = Config.VehicleOrder[math.random(1, #Config.VehicleOrder)]
			local bot = Tanks.create({
				name = unusedBotName(),
				team = team,
				vehicle = vehicle,
				isBot = true,
			})
			Bots.attach(bot)
			table.insert(side.bots, bot)
		end
	end
end

-- Between rounds, even out the humans: while one side has two more, the latest to join
-- it changes sides. Mid-round nobody is moved; newcomers join the smaller side.
local function balanceHumans()
	local humans: { { Tanks.Tank } } = { {}, {} }
	for _, tank in Tanks.list do
		if not tank.isBot then
			table.insert(humans[tank.team], tank)
		end
	end
	while math.abs(#humans[1] - #humans[2]) > 1 do
		local from = if #humans[1] > #humans[2] then 1 else 2
		local moved = table.remove(humans[from]) :: Tanks.Tank
		moved.team = 3 - from
		table.insert(humans[moved.team], moved)
		if moved.player then
			moved.player.Team = robloxTeams[moved.team]
		end
	end
end

local function smallerTeam(): number
	local sides = counts()
	return if sides[1].humans <= sides[2].humans then 1 else 2
end

local function leaderstats(player: Player)
	-- PlayerAdded and the scan of players already here can both see one player.
	if player:FindFirstChild("leaderstats") then
		return
	end
	local stats = Instance.new("Folder")
	stats.Name = "leaderstats"
	local kills = Instance.new("IntValue")
	kills.Name = "Kills"
	kills.Parent = stats
	local deaths = Instance.new("IntValue")
	deaths.Name = "Deaths"
	deaths.Parent = stats
	stats.Parent = player
end

local function syncLeaderstats()
	for _, tank in Tanks.list do
		local player = tank.player
		local stats = player and player:FindFirstChild("leaderstats")
		if stats then
			(stats :: any).Kills.Value = tank.kills;
			(stats :: any).Deaths.Value = tank.deaths
		end
	end
end

-- A player picks (or changes) their tank. The first pick seats them on the smaller team.
function Match.chooseVehicle(player: Player, vehicle: string)
	if not Config.Vehicles[vehicle] then
		return
	end
	local tank = Tanks.ofPlayer(player)
	if not tank then
		local team = smallerTeam()
		tank = Tanks.create({
			name = player.DisplayName,
			team = team,
			vehicle = vehicle,
			player = player,
			isBot = false,
		})
		player.Team = robloxTeams[team]
		balanceBots()
		return
	end
	if tank.alive then
		-- Takes effect on the next life, as in the original's pause-and-pick.
		tank.wantsVehicle = vehicle
	else
		tank.vehicle = vehicle
	end
end

local function finish(winner: number?)
	phase = "over"
	intermission = Config.Match.intermissionSeconds
	Tanks.acceptingRespawns = false
	for _, tank in Tanks.list do
		tank.firing = false
	end
	local rows = {}
	for _, tank in Tanks.list do
		table.insert(rows, {
			name = tank.name,
			team = tank.team,
			bot = tank.isBot,
			kills = tank.kills,
			deaths = tank.deaths,
			damage = math.floor(tank.damageDealt),
			userId = if tank.player then tank.player.UserId else 0,
		})
	end
	RoundOver:FireAllClients({
		winner = winner,
		scores = { scores[1], scores[2] },
		rows = rows,
		nextMap = nextMap().name,
	})
	publish()
end

local function startRound(advance: boolean)
	if advance then
		currentId = followingId()
	else
		currentId = forcedLevel() or currentId
	end
	scores = { 0, 0 }
	timeLeft = Config.Match.roundTime
	overtime = false
	phase = "playing"
	Weapons.clear()
	Arena.build(currentMap().id)
	Pickups.build()
	Tanks.resetAll()
	Tanks.acceptingRespawns = true
	-- Levels differ in team size: seat or dismiss bots for this one.
	if state then
		balanceHumans()
		balanceBots()
	end
	syncLeaderstats()
	publish()
end

Tanks.onKill = function(victim, killer)
	if phase ~= "playing" then
		return
	end
	if killer and killer.team ~= victim.team then
		scores[killer.team] += 1
	elseif not killer or killer == victim then
		-- A self-destruction scores for the other side.
		scores[3 - victim.team] += 1
	end
	syncLeaderstats()
	publish()
	local limitReached = scores[1] >= Config.Match.scoreLimit
		or scores[2] >= Config.Match.scoreLimit
	if limitReached or (overtime and scores[1] ~= scores[2]) then
		finish(if scores[1] > scores[2] then 1 else 2)
	end
end

function Match.init()
	state = Instance.new("Folder")
	state.Name = "Match"
	state.Parent = ReplicatedStorage
	setupTeams()
	startRound(false)
	balanceBots()
	Players.PlayerAdded:Connect(leaderstats)
	for _, player in Players:GetPlayers() do
		leaderstats(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		local tank = Tanks.ofPlayer(player)
		if tank then
			removeTank(tank)
		end
		balanceBots()
	end)
end

local publishClock = 0
function Match.step(dt: number)
	publishClock += dt
	if phase == "playing" then
		Arena.step(dt)
		timeLeft -= dt
		if timeLeft <= 0 and not overtime then
			timeLeft = 0
			if scores[1] == scores[2] then
				overtime = true
			else
				finish(if scores[1] > scores[2] then 1 else 2)
			end
		end
	else
		intermission -= dt
		if intermission <= 0 then
			startRound(true)
		end
	end
	if publishClock >= 0.5 then
		publishClock = 0
		publish()
	end
end

function Match.phase(): string
	return phase
end

return Match
