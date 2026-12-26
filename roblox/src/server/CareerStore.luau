--!strict
-- The server owns awards and equips. No DataStore call can stall a round.
-- Studio always uses an in-memory profile, even if API services are enabled.
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Career = require(Shared.Career)
local Catalog = require(Shared.Catalog)
local Layout = require(Shared.Layout)
local Daily = require(Shared.DailyGoals)
local Leaderboards = require(script.Parent.Leaderboards)
local CareerStore = {}

local store = if RunService:IsStudio()
	then nil
	else game:GetService("DataStoreService"):GetDataStore("SloppyTanksCareer_v1")
local SAVE_DELAY = 3
local RETRY_SECONDS = 5
-- Give the previous server time for its delayed save and a retry.
local TRANSFER_REFRESH_SECONDS = SAVE_DELAY + RETRY_SECONDS + 1
local MAX_CLOSE_ATTEMPTS = 3
type Session = {
	daily: Daily.History,
	bests: Career.Bests,
	indexed: { [string]: number },
	gear: Career.Gear,
	music: Career.Music,
	id: string,
	key: string,
	earned: number,
	changed: number,
	finish: string,
	points: number,
	firstKO: boolean,
	firstKOThisRound: boolean?,
	transferred: boolean,
	ready: boolean,
	dirty: boolean,
	saving: boolean,
	leaving: boolean,
}
local sessions: { [Player]: Session } = {}

local function publish(player: Player, s: Session, status: string)
	-- A saved mute must hold even when the first read stalls or retries.
	if s.ready or s.music.changed > 0 then
		player:SetAttribute("MusicVolume", s.music.volume)
	end
	player:SetAttribute("CareerPoints", s.points)
	local day = Daily.latest(s.daily)
	if day then
		local scores = s.daily[tostring(day)]
		for index, goal in Daily.goals(day) do
			player:SetAttribute("Daily" .. index, scores[goal.metric] or 0)
		end
	end
	player:SetAttribute("DailyDay", day)
	local team = s.bests.Team or {}
	player:SetAttribute("BestKOs", team.kills)
	player:SetAttribute("BestStreak", team.bestLife)
	player:SetAttribute("BestDamage", team.damage)
	local kills, seconds = 0, 0
	for mode, stats in s.bests do
		if mode ~= "Team" then
			kills = math.max(kills, stats.kills or 0)
			seconds = math.max(seconds, stats.longestLife or 0)
		end
	end
	-- Only expose the two figures the hangar shows, for playable maps.
	for _, map in Layout.order do
		for _, difficulty in Catalog.DIFFICULTY_OPTIONS do
			local best = s.bests[Career.soloMode(map, difficulty.id)]
			if best then
				local timeField, koField = Career.soloFields(map, difficulty.id)
				player:SetAttribute(timeField, best.longestLife)
				player:SetAttribute(koField, best.kills)
			end
		end
	end
	player:SetAttribute("SoloKOs", kills)
	player:SetAttribute("SoloTime", seconds)
	player:SetAttribute("FirstKO", s.firstKO)
	for slot, choice in s.gear do
		player:SetAttribute(Career.fields[slot], choice.id)
	end
	player:SetAttribute("CareerFinish", s.finish)
	player:SetAttribute("CareerStatus", if store then status else "Studio")
end

-- A knockout can arrive while a read or an earlier save is in flight.
local function pendingKO(s: Session, data: Career.Profile): number
	return if s.firstKO and not data.firstKO then Career.FIRST_KO_BONUS else 0
end

-- At most one writer per visit. A change during UpdateAsync stays dirty until
-- its own save, even if it happens during a teleport or a server shutdown.
local function flush(player: Player, s: Session)
	if s.saving or not s.ready or not store then
		return
	end
	s.saving = true
	local failures = 0
	while s.dirty do
		s.dirty = false
		local earned, finish, changed, firstKO = s.earned, s.finish, s.changed, s.firstKO
		local music = s.music
		local gear = table.clone(s.gear)
		local bests = table.clone(s.bests)
		local daily = s.daily
		local ok, data = pcall(function()
			return store:UpdateAsync(s.key, function(old)
				return Career.merge(
					old,
					s.id,
					earned,
					finish,
					changed,
					firstKO,
					gear,
					bests,
					daily,
					music
				)
			end)
		end)
		if ok then
			if s.music == music then
				s.music = data.music
			end
			s.bests = Career.mergeBests(s.bests, data.bests)
			Leaderboards.index(player.UserId, data, s.indexed)
			s.firstKO = s.firstKO or data.firstKO
			local history, pending = Daily.merge(data.daily, s.daily)
			s.daily = history
			s.points = data.points + (s.earned - earned) + pending + pendingKO(s, data)
			for slot, choice in data.gear do
				if s.gear[slot] == gear[slot] then
					s.gear[slot] = choice
				end
			end
			if s.changed == changed then
				s.finish, s.changed = data.finish, data.changed
			end
			publish(player, s, if s.dirty then "Saving" else "Saved")
			failures = 0
		else
			s.dirty = true
			failures += 1
			publish(player, s, "Retrying")
			if s.leaving and failures >= MAX_CLOSE_ATTEMPTS then
				warn("Career save failed for " .. s.key)
				break
			end
		end
		if s.dirty then
			task.wait(if s.leaving then 1 elseif ok then SAVE_DELAY else RETRY_SECONDS)
		end
	end
	s.saving = false
	if s.leaving then
		sessions[player] = nil
	end
end

local function queue(player: Player, s: Session)
	if store and not s.dirty then
		s.dirty = true
		if not s.saving then
			task.delay(SAVE_DELAY, flush, player, s)
		end
	end
	publish(player, s, if s.ready then "Saving" else "Loading")
end

local function join(player: Player)
	if sessions[player] then
		return
	end
	local s: Session = {
		daily = {},
		bests = {},
		indexed = {},
		gear = Career.read(nil).gear,
		music = Career.read(nil).music,
		id = HttpService:GenerateGUID(false),
		key = "player-" .. player.UserId,
		earned = 0,
		changed = 0,
		points = 0,
		finish = "Stock",
		firstKO = false,
		transferred = store ~= nil and player:GetJoinData().SourcePlaceId == game.PlaceId,
		ready = store == nil,
		dirty = false,
		saving = false,
		leaving = false,
	}
	sessions[player] = s
	publish(player, s, "Loading")
	if not store then
		return
	end
	task.spawn(function()
		while sessions[player] == s do
			local ok, raw = pcall(function()
				return store:GetAsync(s.key)
			end)
			if sessions[player] ~= s or s.ready then
				return
			end
			if ok then
				local data = Career.read(raw)
				s.gear = data.gear
				if data.music.changed >= s.music.changed then
					s.music = data.music
				end
				s.bests = Career.mergeBests(s.bests, data.bests)
				-- Backfill existing accounts and repair any missed secondary writes.
				Leaderboards.index(player.UserId, data, s.indexed)
				-- A knockout during this read may already belong to an older visit.
				if data.firstKO then
					s.firstKOThisRound = nil
				end
				s.firstKO = s.firstKO or data.firstKO
				local history, pending = Daily.merge(data.daily, s.daily)
				s.daily = history
				s.points = data.points + s.earned + pending + pendingKO(s, data)
				s.finish, s.changed = data.finish, data.changed
				s.ready = true
				publish(player, s, if s.dirty then "Saving" else "Saved")
				if s.transferred then
					-- Reconcile through the existing single writer. A second raw read
					-- could erase a local equip or count this visit's awards twice.
					task.delay(TRANSFER_REFRESH_SECONDS, function()
						if sessions[player] ~= s or s.leaving then
							return
						end
						s.dirty = true
						flush(player, s)
						s.transferred = false
					end)
				end
				if s.dirty then
					flush(player, s)
				end
				return
			end
			publish(player, s, "Loading")
			task.wait(RETRY_SECONDS)
		end
	end)
end

local function leave(player: Player)
	local s = sessions[player]
	if not s or s.leaving then
		return
	end
	s.leaving = true
	-- If loading failed, merge earned points and records. No default selection
	-- can overwrite a saved finish (its change time is zero).
	s.ready = true
	if not s.saving then
		task.spawn(flush, player, s)
	end
	if not s.saving then
		sessions[player] = nil
	end
end

function CareerStore.init(refresh: (Player) -> ())
	local function connect(player: Player)
		player:GetAttributeChangedSignal("CareerFinish"):Connect(function()
			refresh(player)
		end)
		join(player)
	end
	Players.PlayerAdded:Connect(connect)
	Players.PlayerRemoving:Connect(leave)
	for _, player in Players:GetPlayers() do
		connect(player)
	end
	game:BindToClose(function()
		for player in sessions do
			leave(player)
		end
		while next(sessions) or Leaderboards.busy() do
			task.wait(0.1)
		end
	end)
end

function CareerStore.award(
	player: Player,
	amount: number,
	mode: string,
	stats: { [string]: number }?,
	day: number
): ({ [string]: number }?, number, { string }?, number?, boolean?)
	local s = sessions[player]
	if not s or s.leaving then
		return nil, 0, nil, nil, nil
	end
	-- The first KO paid immediately. Include it in this result's unlock
	-- range exactly once, even when the run earned no round points.
	local firstKO = if s.ready then s.firstKOThisRound else nil
	s.firstKOThisRound = nil
	if amount <= 0 then
		return nil, 0, nil, if firstKO then s.points else nil, firstKO
	end
	local bonus = 0
	local before = s.bests
	local previous = if s.ready then before[mode] else nil
	if stats then
		s.bests = Career.mergeBests(s.bests, { [mode] = stats })
		s.daily, bonus = Daily.merge(s.daily, Daily.round(day, stats))
	end
	s.earned += amount
	-- Until the profile arrives we don't know which bonuses were already paid.
	local confirmed = if s.ready and not s.transferred then bonus else 0
	s.points += amount + confirmed
	queue(player, s)
	local rewards = {}
	if stats and s.ready and not s.transferred then
		for _, slot in Career.slots do
			local goal = Career.mastery[slot]
			if
				Career.masteryScore(slot, before) < goal.target
				and Career.masteryScore(slot, s.bests) >= goal.target
			then
				table.insert(rewards, slot)
			end
		end
	end
	-- Results can arrive before the corresponding player attributes replicate.
	return previous,
		confirmed,
		if #rewards > 0 then rewards else nil,
		if s.ready and not s.transferred then s.points else nil,
		firstKO
end

-- A knockout can precede the initial read. Preserve it during the merge,
-- but never announce a first while the saved state is unknown.
function CareerStore.knockout(player: Player): boolean
	local s = sessions[player]
	if not s or s.leaving or s.firstKO then
		return false
	end
	s.firstKO = true
	-- An incoming transfer can still have an unmerged KO from the old server.
	if not s.transferred then
		s.firstKOThisRound = true
	end
	local confirmed = s.ready and not s.transferred
	if confirmed then
		s.points += Career.FIRST_KO_BONUS
	end
	queue(player, s)
	return confirmed
end

function CareerStore.setMusic(player: Player, volume: any)
	local s = sessions[player]
	if
		not s
		or s.leaving
		or type(volume) ~= "number"
		or volume % 1 ~= 0
		or volume < 0
		or volume > 100
		or (s.music.volume == volume and (s.ready or s.music.changed > 0))
	then
		return
	end
	s.music = {
		volume = volume,
		changed = math.max(s.music.changed + 1, DateTime.now().UnixTimestampMillis),
	}
	queue(player, s)
end

function CareerStore.equip(player: Player, id: any, category: any?)
	local s = sessions[player]
	local slot = if category == nil then "Trail" else category
	if
		not s
		or not s.ready
		or s.leaving
		or type(slot) ~= "string"
		or not Career.item(slot, id, s.points, s.bests)
	then
		return
	end
	local now = DateTime.now().UnixTimestampMillis
	if slot == "Trail" then
		if s.finish == id then
			return
		end
		s.finish = id
		s.changed = math.max(s.changed + 1, now)
	else
		local old = s.gear[slot]
		if old.id == id then
			return
		end
		s.gear[slot] = { id = id, changed = math.max(old.changed + 1, now) }
	end
	queue(player, s)
end

return CareerStore
