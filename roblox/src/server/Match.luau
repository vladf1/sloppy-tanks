-- Solo Assault runs in a separate room and ends on death or survival.
-- Team Battle: six a side (fifteen on the stress levels), humans first and bots filling the rest. First to the score
-- limit, or the higher score when the clock runs out, wins; a timed tie goes to next-kill
-- overtime. The round's state lives in attributes on ReplicatedStorage.Match.

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Teams = game:GetService("Teams")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Career = require(Shared.Career)
local Daily = require(Shared.DailyGoals)
local Awards = require(Shared.RoundAwards)
local CareerStore = require(script.Parent.CareerStore)
local BattleReport = require(Shared.BattleReport)
local BotRules = require(Shared.BotRules)
local Vote = require(Shared.RoundVote)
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
local Notice = Net.remote("Notice")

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
local currentId = Layout.order[1]
local camera = "Classic"
local ballot: Vote.Ballot? = nil
local ballotId = 0
local resultsUntil = 0
local loadingUntil = 0
local LOAD_LIMIT = 45
-- Include the client's last texture fetch and a round trip for readyTeam.
local TEAM_ACK_SECONDS = 5
local TEAM_LAUNCH_LIMIT = Config.OpeningSeconds + Config.TextureFetchSeconds + TEAM_ACK_SECONDS
local teamLaunchUntil = 0
local teamDifficulty = Config.BotDifficulty
local deployed = false
-- An opening vote can collect choices while the first arena is assembling.
-- Only the live ballot can authorize an early Play request.
local openingReady = false
local startRequested = false
-- Only an untimed Play that replaced the hangar's map needs a second
-- acknowledgement. Any other arrival releases this wait immediately.
local pendingTeamUser: number? = nil
local paused = false
local soloPlayer: Player? = nil
local soloRound = 0

-- Key by account so a respawn or a reconnect to this round never repeats
-- a milestone. Hold no player instances or references to finished rounds.
local noticeDay = -1
local noticeGoals: { Daily.Goal }
local notified: { [number]: { [number]: number } } = { [2] = {}, [3] = {} }

local function clearNotices()
	table.clear(notified[2])
	table.clear(notified[3])
end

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

function Match.awaitingDeployment(): boolean
	return not deployed
end

-- The outer team lanes can fill as soon as a second voter arrives.
function Match.untimedOpening(): boolean
	return ballot ~= nil and ballot.opening and ballot.deadline == nil
end

-- Clients are still fetching the field they are about to play on, or browsing the menu
-- over it: the arena's hidden pieces wait behind what they can see. A Solo launch waits
-- for those pieces too, so it asks for everything at once.
function Match.fieldLoading(): boolean
	return Match.untimedOpening() or (phase == "loading" and not Config.SoloActive)
end
Arena.fieldLoading = Match.fieldLoading

local function forcedLevel(): string?
	local forced = workspace:GetAttribute("Level")
	if type(forced) == "string" and Layout.maps[forced] then
		return forced
	end
	return nil
end

local function currentMap(): Layout.MapInfo
	return Layout.maps[currentId]
end

-- The id of the map the current (or, before `init`, the first) round plays.
function Match.mapId(): string
	return currentId
end

local function setAttr(name: string, value: any)
	if state:GetAttribute(name) ~= value then
		state:SetAttribute(name, value)
	end
end

local function publishBallot()
	setAttr("Ballot", if ballot then HttpService:JSONEncode(ballot) else nil)
end

local function publish()
	setAttr("Camera", camera)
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

-- Dressed can replicate ahead of the visible parts. Count only arenas
-- waiting on a single player, after pickups and scenery are both placed.
-- Rebuilding a map for the first time may still be fetching its meshes.
local function prepareLaunch()
	local arena = assert(Arena.folder, "Launch requires a built arena")
	if arena:GetAttribute("OpeningMeshes") ~= nil then
		return
	end
	local function count()
		local visible = 0
		for _, child in arena:GetDescendants() do
			if child:IsA("MeshPart") and child.Transparency < 1 then
				visible += 1
			end
		end
		arena:SetAttribute("OpeningMeshes", visible)
	end
	if arena:GetAttribute("Dressed") then
		count()
	else
		arena:GetAttributeChangedSignal("Dressed"):Once(count)
	end
end

local function beginVote(opening: boolean)
	if opening and openingReady then
		prepareLaunch()
	end
	startRequested = false
	local now = workspace:GetServerTimeNow()
	local forced = forcedLevel()
	ballotId += 1
	ballot = Vote.new(
		ballotId,
		if forced then { forced } else Layout.order,
		if opening then nil else currentId,
		now,
		currentId
	)
	for _, tank in Tanks.list do
		if tank.player then
			Vote.join(ballot, tank.player.UserId, now)
		end
	end
	phase = "voting"
	deployed = false
	setAttr("Results", nil)
	publishBallot()
	publish()
end

-- Solo waits for its client to see the new arena. Studio probes can also
-- start the opening field without a player. Live team rounds deploy after voting.
function Match.deploy()
	if openingReady and not deployed then
		ballot = nil
		publishBallot()
		planOpening()
		clearNotices()
		pendingTeamUser = nil
		deployed = true
		phase = "playing"
		publish()
	end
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
		if newRound or not deployed then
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

-- A player can vote before startup finishes. A late join takes a bot's place without
-- changing the camera, clock or level; during voting the same seat gets one vote.
function Match.join(player: Player)
	if Config.SoloActive or Tanks.ofPlayer(player) then
		return
	end
	pendingTeamUser = nil
	local team = smallerTeam()
	Tanks.create({
		name = player.DisplayName,
		team = team,
		vehicle = "Balanced",
		player = player,
		isBot = false,
	})
	player.Team = robloxTeams[team]
	balanceBots()
	syncLeaderstats()
	if ballot then
		Vote.join(ballot, player.UserId, workspace:GetServerTimeNow())
		if ballot.deadline then
			startRequested = false
		end
		publishBallot()
	end
end

function Match.chooseVehicle(player: Player, vehicle: string)
	local tank = Tanks.ofPlayer(player)
	if
		Config.SoloActive
		or not tank
		or phase ~= "playing"
		or not table.find(Config.VehicleOrder, vehicle)
	then
		return
	end
	if tank.alive then
		tank.wantsVehicle = vehicle
	else
		tank.vehicle = vehicle
		tank.wantsVehicle = nil
	end
end

local function participated(tank: Tanks.Tank): boolean
	return tank.participated or tank.kills > 0 or tank.damageDealt > 0
end

-- Match the report's units without building a result row or cloning its
-- highlights. Solo survival uses the simulation clock, which stops on pause.
local function goalValue(tank: Tanks.Tank, metric: string, clock: number): number
	if metric == "kills" then
		return tank.kills
	elseif metric == "bestLife" then
		return tank.bestLifeKills
	elseif metric == "damage" then
		return BattleReport.jsRound(tank.damageDealt)
	elseif metric == "longestLife" then
		return if Config.SoloActive
			then math.floor(Config.Solo.time - timeLeft)
			else BattleReport.longestLife(
				tank.longestLife,
				tank.lifeStartedAt,
				clock,
				tank.alive
			)
	end
	return tank.record.stats[metric] or 0
end

local function dailyProgress()
	if phase ~= "playing" or not table.find(Layout.order, currentId) then
		return
	end
	local day = Daily.day(workspace:GetServerTimeNow())
	if day ~= noticeDay then
		-- The day a round ends owns the entire round, even across midnight.
		noticeDay = day
		noticeGoals = Daily.goals(day)
		clearNotices()
	end
	local clock = os.clock()
	for _, tank in Tanks.list do
		local player = tank.player
		if not player or tank.isBot or not participated(tank) then
			continue
		end
		local id = player.UserId
		for index = 2, 3 do
			local goal = noticeGoals[index]
			local sent = notified[index]
			local previous = sent[id] or 0
			if previous >= goal.target then
				continue
			end
			local value = Daily.milestone(goal, goalValue(tank, goal.metric, clock), previous)
			if not value then
				continue
			end
			-- Show halfway progress right away. Revisit a completed goal
			-- once this run could actually earn its bonus. Pauses and replays
			-- follow the same simulation clock as Career.reward.
			if
				Config.SoloActive
				and value >= goal.target
				and Config.Solo.time - timeLeft < Career.SOLO_MIN_SECONDS
			then
				continue
			end
			-- Only consult the profile when there is something to announce.
			local status = player:GetAttribute("CareerStatus")
			if not status or status == "Loading" then
				break
			end
			local field = if index == 2 then "Daily2" else "Daily3"
			if
				player:GetAttribute("DailyDay") == day
				and (player:GetAttribute(field) or 0) >= goal.target
			then
				sent[id] = goal.target
			else
				sent[id] = value
				Notice:FireClient(player, { daily = index, day = day, value = value })
			end
		end
	end
end

-- Use the same medal winners the podium shows. Only seated humans who
-- actually played can earn points. Never trust client-submitted totals.
local function awardCareer(rows, winner, endedEarly)
	local day = Daily.day(workspace:GetServerTimeNow())
	local medalCounts = {}
	if not Config.SoloActive then
		local _, medals = Awards.results(rows)
		for _, medal in medals do
			medalCounts[medal.row.id] = (medalCounts[medal.row.id] or 0) + 1
		end
	end
	for index, tank in Tanks.list do
		if tank.player then
			local earned, reason, ace = Career.reward(
				participated(tank),
				tank.team == winner,
				medalCounts[tank.id] or 0,
				if Config.SoloActive then Config.Solo.time - timeLeft else nil,
				endedEarly == true,
				tank.record.ace
			)
			local row = rows[index]
			row.earned = earned
			row.reason = reason
			row.ace = ace
			local solo = Config.SoloActive
			local mode = if solo then Career.soloMode(currentId, Config.BotDifficulty) else "Team"
			local stats = if table.find(Layout.order, currentId)
				then BattleReport.statsOf(row, if solo then Config.Solo.time - timeLeft else nil)
				else nil
			local previous, bonus, mastery, postPoints, firstKO =
				CareerStore.award(tank.player, earned, mode, stats, day)
			row.mastery = mastery
			row.firstKO = firstKO
			if postPoints then
				row.postPoints = postPoints
				local stars = Career.serviceProgress(postPoints)
				row.stars = if stars > 0 then stars else nil
			end
			if bonus > 0 then
				row.earned += bonus
				row.daily = bonus
			end
			if solo then
				row.previous = previous
			elseif previous and stats then
				local _, improved = BattleReport.compareBests(previous, stats)
				row.records = improved
			end
		end
	end
end

local function finish(winner: number?, endedEarly: boolean?, cause: any?)
	if paused then
		Tanks.setPaused(false)
		paused = false
	end
	phase = "over"
	resultsUntil = workspace:GetServerTimeNow() + Vote.RESULT_SECONDS
	Tanks.acceptingRespawns = false
	for _, tank in Tanks.list do
		tank.firing = false
		tank.pressedAim = nil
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
	awardCareer(rows, winner, endedEarly)
	local result = {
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
	}
	if not Config.SoloActive then
		-- Replicate the short recap for people arriving during the results, too.
		setAttr("Results", HttpService:JSONEncode(result))
	else
		RoundOver:FireAllClients(result)
		Tanks.setPaused(true)
		MovableCover.setPaused(true)
		FallenPieces.setPaused(true)
	end
	publish()
end

local function buildRound(mapId: string, reuseOpening: boolean?)
	pendingTeamUser = nil
	currentId = mapId
	deployed = false
	ballot = nil
	publishBallot()
	setAttr("Results", nil)
	scores = { 0, 0 }
	timeLeft = if Config.SoloActive then Config.Solo.time else Config.Match.roundTime
	overtime = false
	phase = "loading"
	loadingUntil = workspace:GetServerTimeNow() + LOAD_LIMIT
	Weapons.clear()
	MovableCover.setPaused(false)
	FallenPieces.reset()
	if not reuseOpening then
		Arena.build(currentMap().id)
		Pickups.build()
	end
	Tanks.resetAll()
	Tanks.acceptingRespawns = true
	-- Levels differ in team size: seat or dismiss bots for this one.
	if state and not Config.SoloActive then
		balanceHumans()
		balanceBots(true)
	end
	syncLeaderstats()
	publish()
end

local function resolveVote(active: Vote.Ballot)
	local map, view = Vote.resolve(active)
	camera = view
	if active.opening and map == currentId then
		-- The arena is ready, but departures during the countdown can leave
		-- all humans on one team. Set the roster before assigning spawn lanes.
		balanceHumans()
		balanceBots(true)
		Match.deploy()
	else
		buildRound(map)
		if active.opening and not active.deadline and #active.voters == 1 then
			pendingTeamUser = active.voters[1].userId
			teamLaunchUntil = workspace:GetServerTimeNow() + TEAM_LAUNCH_LIMIT
			prepareLaunch()
			local arena = assert(Arena.folder, "Team launch requires a built arena")
			arena:SetAttribute("TeamLaunch", active.id)
		end
	end
end

function Match.readyTeam(player: Player, id: number)
	if pendingTeamUser == player.UserId and id == ballotId then
		pendingTeamUser = nil
	end
end

function Match.vote(player: Player, command: any)
	local active = ballot
	if not active then
		return
	end
	local changed, ready, vehicle =
		Vote.cast(active, player.UserId, command, workspace:GetServerTimeNow())
	if vehicle then
		local seat = Tanks.ofPlayer(player)
		if seat then
			-- A tank queued during the last life would otherwise win at spawn.
			seat.vehicle = vehicle
			seat.wantsVehicle = nil
		end
		if not command.map and not command.view then
			return
		end
	end
	if ready and not openingReady then
		startRequested = true
	elseif ready then
		resolveVote(active)
	elseif changed then
		startRequested = false
		publishBallot()
	end
end

-- Only Deployment may switch room types. A public room is never rebuilt to
-- host another player's solo run, even when it currently has one occupant.
local function resetRoster()
	for i = #Tanks.list, 1, -1 do
		removeTank(Tanks.list[i])
	end
end

function Match.startSolo(
	player: Player,
	vehicle: string,
	mapId: string,
	difficulty: string,
	view: string
)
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
	camera = view
	-- The reserved server staged this map from the validated transfer.
	-- A replay must rebuild because the previous run changed the arena.
	local untouched = ballot ~= nil and ballot.opening and currentId == mapId
	buildRound(mapId, untouched)
	prepareLaunch()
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
	Config.BotDifficulty = teamDifficulty
	buildRound(currentId)
	beginVote(true)
end

function Match.controlSolo(player: Player, action: string, value: boolean?)
	if player ~= soloPlayer or phase ~= "playing" or not deployed then
		return
	end
	if action == "endSolo" then
		finish(nil, true)
	elseif action == "pauseSolo" and type(value) == "boolean" and paused ~= value then
		paused = value
		-- An interruption can pause right after readySolo, before the first
		-- Heartbeat spawns the lineup. Spawn only pending opening seats, then
		-- freeze the hulls without stepping the clock or spawn protection.
		if paused and Tanks.acceptingRespawns then
			for _, tank in Tanks.list do
				if tank.openingSlot ~= nil and tank.respawnAt and not tank.alive then
					Tanks.spawn(tank)
				end
			end
		end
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

function Match.init(bootstrapMap: string?)
	state = Instance.new("Folder")
	state.Name = "Match"
	state.Parent = ReplicatedStorage
	setupTeams()
	currentId = forcedLevel()
		or (if bootstrapMap and Layout.maps[bootstrapMap] then bootstrapMap else currentId)
	beginVote(true)
	Players.PlayerAdded:Connect(function(player)
		leaderstats(player)
		publish()
	end)
	for _, player in Players:GetPlayers() do
		leaderstats(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		if ballot then
			Vote.leave(ballot, player.UserId)
			publishBallot()
		end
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
				deployed = false
			end
			return
		end
		local tank = Tanks.ofPlayer(player)
		if tank then
			removeTank(tank)
			local sides = counts()
			if sides[1].humans + sides[2].humans == 0 then
				if phase ~= "voting" or not ballot or not ballot.opening then
					buildRound(currentId)
				end
				beginVote(true)
				return
			end
		end
		balanceBots()
		syncLeaderstats()
		publish()
	end)
	publish()
end

-- Unlike buildRound, keep the seats, ballot and deadline published at startup.
function Match.finishOpening()
	Pickups.build()
	prepareLaunch()
	Tanks.resetAll()
	Tanks.acceptingRespawns = true
	balanceBots(true)
	syncLeaderstats()
	openingReady = true
	if startRequested and ballot and not ballot.deadline then
		startRequested = false
		resolveVote(ballot)
	end
end

local publishClock = 0
function Match.step(dt: number)
	if not openingReady then
		return
	end
	if phase ~= "playing" then
		if Config.SoloActive then
			return
		end
		local now = workspace:GetServerTimeNow()
		if phase == "over" and now >= resultsUntil then
			beginVote(false)
		elseif ballot and Vote.expired(ballot, now) then
			resolveVote(ballot)
		elseif
			phase == "loading"
			and (
				(not pendingTeamUser and Arena.folder and Arena.folder:GetAttribute("Dressed"))
				or now >= (if pendingTeamUser then teamLaunchUntil else loadingUntil)
			)
		then
			Match.deploy()
		end
		return
	end
	publishClock += dt
	Arena.step(dt)
	if not overtime then
		timeLeft = math.max(0, timeLeft - dt)
		if timeLeft <= 0 then
			timeLeft = 0
			if Config.SoloActive then
				finish(1)
			elseif scores[1] == scores[2] then
				overtime = true
			else
				finish(if scores[1] > scores[2] then 1 else 2)
			end
		end
	end
	if publishClock >= 0.5 then
		publishClock = 0
		publish()
		dailyProgress()
	end
end

function Match.phase(): string
	return phase
end

return Match
