-- Solo Assault runs in a separate room and ends on death or survival.
-- Team Battle: six a side (fifteen on the stress levels), humans first and bots filling the rest. First to the score
-- limit, or the higher score when the clock runs out, wins; a timed tie goes to next-kill
-- overtime. The round's state lives in attributes on ReplicatedStorage.Match.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Teams = game:GetService("Teams")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BattleReport = require(Shared.BattleReport)
local BotRules = require(Shared.BotRules)
local Catalog = require(Shared.Catalog)
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)

local Arena = require(script.Parent.Arena)
local Bots = require(script.Parent.Bots)
local Pickups = require(script.Parent.Pickups)
local Tanks = require(script.Parent.Tanks)
local Weapons = require(script.Parent.Weapons)
local FallenPieces = require(script.Parent.FallenPieces)
local MovableCover = require(script.Parent.MovableCover)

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
-- The room's host is its longest-connected player, as the original's room belongs to the
-- player who opened it. The host's MAP in Battle Setup becomes the next round's map
-- (`pickedId`, cleared once a round starts on it) and their DIFFICULTY sets the bots'.
local joinOrder: { [Player]: number } = {}
local joinCount = 0
local pickedId: string? = nil
-- A fresh room has a fully built field behind Battle Setup, but its bots, spawn
-- protection and round clock only start with the first GO. Late joins and tank
-- changes must never stop or rewind a live battle.
local roundStartedAt: number? = nil
local paused = false
local soloPlayer: Player? = nil
local soloRound = 0

function Match.paused(): boolean
	return paused
end

-- Only the opening roster has fixed lanes. Late joiners and subsequent
-- lives still need to avoid players and wrecks already on the field.
local function planOpening()
	local nextHuman = { 0, 0 }
	for _, tank in Tanks.list do
		if tank.isBot then
			tank.openingSlot = tank.brain.slot
		else
			tank.openingSlot = nextHuman[tank.team]
			nextHuman[tank.team] += 1
		end
	end
end

function Match.deploy()
	if not roundStartedAt then
		planOpening()
		roundStartedAt = os.clock()
	end
end

function Match.awaitingDeployment(): boolean
	return roundStartedAt == nil
end

-- A host's pick restarts the round on it at once while the round is this young, or when
-- the host has the room to themself; otherwise it waits for the round to end, so a fight
-- other players are in is never cut short.
local RESTART_GRACE_SECONDS = 20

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
	if pickedId then
		return pickedId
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

-- The longest-connected player still here.
local function host(): Player?
	local best: Player? = nil
	for _, player in Players:GetPlayers() do
		local order = joinOrder[player]
		if order and (best == nil or order < (joinOrder[best] or math.huge)) then
			best = player
		end
	end
	return best
end

local function noteJoin(player: Player)
	if not joinOrder[player] then
		joinCount += 1
		joinOrder[player] = joinCount
	end
end

local function setAttr(name: string, value: any)
	if state:GetAttribute(name) ~= value then
		state:SetAttribute(name, value)
	end
end

local function publish()
	local hostPlayer = host()
	setAttr("HostUserId", if hostPlayer then hostPlayer.UserId else 0)
	setAttr("HostName", if hostPlayer then hostPlayer.DisplayName else "")
	setAttr("NextMapId", followingId())
	setAttr("PickedMapId", pickedId or "")
	setAttr("Difficulty", Config.BotDifficulty)
	setAttr("Phase", phase)
	setAttr("Solo", Config.SoloActive)
	setAttr("Paused", paused)
	if Config.SoloActive then
		local enemies, kills = 0, 0
		for _, tank in Tanks.list do
			if tank.isBot then
				if tank.alive then
					enemies += 1
				end
			else
				kills = tank.kills
			end
		end
		setAttr("Enemies", enemies)
		setAttr("Kills", kills)
	end
	setAttr("TimeLeft", math.ceil(math.max(0, timeLeft)))
	setAttr("Score1", scores[1])
	setAttr("Score2", scores[2])
	setAttr("Overtime", overtime)
	setAttr("ScoreLimit", Config.Match.scoreLimit)
	setAttr("MapName", currentMap().name)
	setAttr("MapId", currentId)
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
local function balanceBots(newRound: boolean?)
	if Config.SoloActive then
		return
	end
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
			-- Each bot takes the next team slot's role and drives its chassis, as the
			-- original's fill bots do (bot_personalities.rs `bot_assignment`).
			local seat = Bots.seat(team, side.bots, { sides[1].humans, sides[2].humans })
			local bot = Tanks.create({
				name = unusedBotName(),
				team = team,
				vehicle = seat.vehicle,
				isBot = true,
			})
			Bots.attach(bot, seat)
			table.insert(side.bots, bot)
		end
		-- Team slots start after the humans. On the opening GO there are
		-- already six waiting bots, and simply dismissing one can lose the
		-- Support slot. Reassign only before spawn, never during a fight.
		if newRound or not roundStartedAt then
			for i, bot in side.bots do
				local seat = BotRules.teamSeat(
					team,
					side.humans + i - 1,
					{ sides[1].humans, sides[2].humans }
				)
				bot.vehicle = seat.vehicle
				Bots.attach(bot, seat)
			end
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
	-- Every tank's tally, bots too, for the battle sheet's team rank (battle_report.rs
	-- `team_place`): "tankId,team,kills,deaths,userId" a tank, ";" between them.
	local standings = {}
	for _, tank in Tanks.list do
		local player = tank.player
		local stats = player and player:FindFirstChild("leaderstats")
		if stats then
			(stats :: any).Kills.Value = tank.kills;
			(stats :: any).Deaths.Value = tank.deaths
		end
		table.insert(
			standings,
			string.format(
				"%d,%d,%d,%d,%d",
				tank.id,
				tank.team,
				tank.kills,
				tank.deaths,
				if player then player.UserId else 0
			)
		)
	end
	if state then
		state:SetAttribute("Standings", table.concat(standings, ";"))
	end
end

-- A player picks (or changes) their tank. The first pick seats them on the smaller team.
function Match.chooseVehicle(player: Player, vehicle: string)
	if Config.SoloActive or not table.find(Config.VehicleOrder, vehicle) then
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
		Match.deploy()
		return
	end
	if tank.alive then
		-- Takes effect on the next life, as in the original's pause-and-pick.
		tank.wantsVehicle = vehicle
	else
		-- The latest pick wins over one made before this death.
		tank.vehicle = vehicle
		tank.wantsVehicle = nil
	end
end

local function finish(winner: number?, endedEarly: boolean?, cause: any?)
	if paused then
		Tanks.setPaused(false)
		paused = false
	end
	phase = "over"
	intermission = Config.Match.intermissionSeconds
	Tanks.acceptingRespawns = false
	for _, tank in Tanks.list do
		tank.firing = false
		tank.firePressed = false
	end
	-- Every tank's line for the battle report (HudReport.luau): the boards' tallies and
	-- the round's numbers its owner's report shows (round_recap.rs `recap_stats`).
	local rows = {}
	local clock = os.clock()
	for _, tank in Tanks.list do
		table.insert(rows, {
			id = tank.id,
			name = tank.name,
			team = tank.team,
			bot = tank.isBot,
			vehicle = tank.vehicle,
			kills = tank.kills,
			deaths = tank.deaths,
			damage = BattleReport.jsRound(tank.damageDealt),
			highlights = if tank.player then tank.record.stats else nil,
			bestSpree = tank.bestLifeKills,
			longestLife = BattleReport.longestLife(
				tank.longestLife,
				tank.lifeStartedAt,
				clock,
				tank.alive
			),
			shots = tank.shots,
			hits = tank.directHits,
			userId = if tank.player then tank.player.UserId else 0,
		})
	end
	RoundOver:FireAllClients({
		winner = winner,
		scores = { scores[1], scores[2] },
		rows = rows,
		overtime = overtime,
		endedEarly = endedEarly == true,
		solo = Config.SoloActive,
		elapsed = if Config.SoloActive then Config.Solo.time - timeLeft else nil,
		cause = cause,
		kills = state:GetAttribute("Kills"),
		enemies = state:GetAttribute("Enemies"),
		mapId = currentId,
		mapName = currentMap().name,
		difficulty = Config.BotDifficulty,
		nextMap = nextMap().name,
	})
	if Config.SoloActive then
		Tanks.setPaused(true)
		MovableCover.setPaused(true)
		FallenPieces.setPaused(true)
	end
	publish()
end

local function startRound(mapId: string)
	currentId = mapId
	pickedId = nil
	if roundStartedAt then
		roundStartedAt = os.clock()
	end
	scores = { 0, 0 }
	timeLeft = if Config.SoloActive then Config.Solo.time else Config.Match.roundTime
	overtime = false
	phase = "playing"
	Weapons.clear()
	MovableCover.setPaused(false)
	FallenPieces.reset()
	Arena.build(currentMap().id)
	Pickups.build()
	Tanks.resetAll()
	Tanks.acceptingRespawns = true
	-- Levels differ in team size: seat or dismiss bots for this one.
	if state and not Config.SoloActive then
		balanceHumans()
		balanceBots(true)
		if roundStartedAt then
			planOpening()
		end
	end
	syncLeaderstats()
	publish()
end

-- Only Deployment may switch room types. A public room is never rebuilt to
-- host another player's solo run, even when it currently has one occupant.
local function resetRoster()
	for i = #Tanks.list, 1, -1 do
		removeTank(Tanks.list[i])
	end
end

function Match.startSolo(player: Player, vehicle: string, mapId: string, difficulty: string)
	resetRoster()
	Config.SoloActive = true
	Config.BotDifficulty = difficulty
	soloPlayer = player
	player.Team = robloxTeams[1]
	Tanks.create({
		name = player.DisplayName,
		team = 1,
		vehicle = vehicle,
		player = player,
		isBot = false,
	})
	for slot = 0, Config.Solo.activeEnemies - 1 do
		local seat = Bots.soloSeat(slot)
		local bot = Tanks.create({
			name = unusedBotName(),
			team = 2,
			vehicle = seat.vehicle,
			isBot = true,
			soloSlot = slot,
		})
		Bots.attach(bot, seat)
	end
	roundStartedAt = nil
	startRound(mapId)
	soloRound += 1
	local arena = assert(Arena.folder, "Solo requires a built arena")
	arena:SetAttribute("SoloRound", soloRound)
	return soloRound
end

-- In a local Studio file there is no public place to return to.
function Match.restoreTeam()
	resetRoster()
	Config.SoloActive = false
	soloPlayer = nil
	roundStartedAt = nil
	startRound(currentId)
end

function Match.controlSolo(player: Player, action: string, value: boolean?)
	if player ~= soloPlayer or phase ~= "playing" or not roundStartedAt then
		return
	end
	if action == "endSolo" then
		finish(nil, true)
	elseif action == "pauseSolo" and type(value) == "boolean" and paused ~= value then
		paused = value
		Tanks.setPaused(paused)
		MovableCover.setPaused(paused)
		FallenPieces.setPaused(paused)
		publish()
	end
end

Tanks.onKill = function(victim, killer, weapon)
	if phase ~= "playing" then
		return
	end
	-- match_state.rs award_kill. Only an enemy kill can decide overtime.
	if not Config.SoloActive and killer and killer.team ~= victim.team then
		scores[killer.team] += 1
	end
	syncLeaderstats()
	publish()
	if Config.SoloActive then
		if not victim.isBot then
			finish(2, false, {
				killer = killer and killer.name,
				vehicle = killer and killer.vehicle,
				ownGoal = killer == victim,
				weapon = weapon or "Standard",
			})
		end
		return
	end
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
	startRound(forcedLevel() or currentId)
	Players.PlayerAdded:Connect(function(player)
		noteJoin(player)
		leaderstats(player)
		publish()
	end)
	for _, player in Players:GetPlayers() do
		noteJoin(player)
		leaderstats(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		joinOrder[player] = nil
		if player == soloPlayer then
			FallenPieces.setPaused(false)
			if paused then
				Tanks.setPaused(false)
				MovableCover.setPaused(false)
				paused = false
			end
			if game.PlaceId == 0 then
				Match.restoreTeam()
			else
				resetRoster()
				soloPlayer = nil
				roundStartedAt = nil
			end
			return
		end
		local tank = Tanks.ofPlayer(player)
		if tank then
			removeTank(tank)
		end
		balanceBots()
		publish()
	end)
	publish()
end

local publishClock = 0
function Match.step(dt: number)
	publishClock += dt
	if phase == "playing" then
		Arena.step(dt)
		if not overtime then
			timeLeft = math.max(0, timeLeft - dt)
		end
		if timeLeft <= 0 and not overtime then
			timeLeft = 0
			if Config.SoloActive then
				finish(1)
			elseif scores[1] == scores[2] then
				overtime = true
			else
				finish(if scores[1] > scores[2] then 1 else 2)
			end
		end
	elseif not Config.SoloActive then
		intermission -= dt
		if intermission <= 0 then
			startRound(followingId())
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

function Match.isHost(player: Player): boolean
	return host() == player
end

-- The host picks the next map from Battle Setup's MAP row: any map of the rotation (the
-- extra levels only where the server offers them). Early in a round, or with no one
-- else in the room, the round restarts on it now; otherwise it plays next.
function Match.pickMap(player: Player, id: string)
	if Config.SoloActive or not Match.isHost(player) or not table.find(rotation(), id) then
		return
	end
	pickedId = if id == currentId then nil else id
	local alone = #Players:GetPlayers() <= 1
	local young = not roundStartedAt or os.clock() - roundStartedAt < RESTART_GRACE_SECONDS
	if pickedId and phase == "playing" and (alone or young) and not forcedLevel() then
		startRound(pickedId)
	else
		publish()
	end
end

-- The host sets the bots' difficulty from Battle Setup. The server's Config.BotDifficulty
-- is what Bots and Weapons read each time a bot thinks or fires, so it takes effect at
-- once; clients read it from the Difficulty attribute.
function Match.setDifficulty(player: Player, id: string)
	if
		Config.SoloActive
		or not Match.isHost(player)
		or not Catalog.difficulty(id)
		or not Config.Difficulty[id]
	then
		return
	end
	Config.BotDifficulty = id
	publish()
end

return Match
