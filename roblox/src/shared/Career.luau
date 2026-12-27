--!strict
-- Roblox career points are cumulative. Equipping a finish never spends points
-- or affects the vehicle's stats, team paint or per-life veterancy.
local AceHunt = require(script.Parent.AceHunt)
local Config = require(script.Parent.Config)
local BattleReport = require(script.Parent.BattleReport)
local Daily = require(script.Parent.DailyGoals)
local Career = {}
Career.FIRST_KO_BONUS = 5

-- Team records span all regular arenas. Solo comparisons belong to a map and difficulty.
export type Bests = { [string]: BattleReport.Stats }

function Career.soloMode(map: string, difficulty: string): string
	return "Solo|" .. map .. "|" .. difficulty
end

-- Player attributes cannot contain the profile key's vertical bars.
function Career.soloFields(map: string, difficulty: string): (string, string)
	local suffix = "_" .. map .. "_" .. difficulty
	return "SoloTime" .. suffix, "SoloKOs" .. suffix
end

function Career.mergeBests(saved: Bests, incoming: Bests?): Bests
	local merged = table.clone(saved)
	if type(incoming) == "table" then
		for mode, stats in incoming do
			if type(mode) == "string" and type(stats) == "table" then
				local clean = {}
				for name, value in stats do
					if
						type(name) == "string"
						and type(value) == "number"
						and value >= 0
						and value < math.huge
					then
						clean[name] = math.floor(value)
					end
				end
				merged[mode] = BattleReport.compareBests(saved[mode], clean)
			end
		end
	end
	return merged
end

Career.finishes = {
	{ id = "Stock", rarity = "Common", name = "Stock", cost = 0, from = 0x7794b0, to = 0x374f70 },
	{
		id = "Solar",
		rarity = "Common",
		name = "Solar Flare",
		cost = 25,
		from = 0xffec63,
		to = 0xff6022,
	},
	{
		id = "Mint",
		rarity = "Rare",
		name = "Mint Rush",
		cost = 100,
		from = 0x96ffb8,
		to = 0x00cfed,
	},
	{
		id = "Nova",
		rarity = "Epic",
		name = "Supernova",
		cost = 250,
		from = 0xff81ed,
		to = 0x8445ff,
	},
	{
		id = "Prism",
		rarity = "Legendary",
		name = "Prism",
		cost = 500,
		from = 0x64faff,
		to = 0xff67b4,
	},
}
export type Finish = typeof(Career.finishes[1])
local PLAY = 25
local VICTORY = 15
local MEDAL = 5
Career.SOLO_MIN_SECONDS = 60

-- Each slot is independent. A player can try a new look on the first visit.
Career.catalog = {
	Paint = {
		{
			id = "Stock",
			name = "Team Issue",
			rarity = "Common",
			cost = 0,
			from = 0x83caff,
			to = 0x275aab,
		},
		{
			id = "Rally",
			name = "Pit Crew",
			rarity = "Common",
			cost = 0,
			from = 0xffed97,
			to = 0x20263c,
		},
		{
			id = "Arctic",
			name = "Arctic Camo",
			rarity = "Rare",
			cost = 50,
			from = 0xc3fbff,
			to = 0x387abc,
		},
		{
			id = "Orchid",
			name = "Neon Tiger",
			rarity = "Epic",
			cost = 175,
			from = 0xff8cdc,
			to = 0x6d25bb,
		},
		{
			id = "Lava",
			name = "Molten Core",
			rarity = "Legendary",
			cost = 400,
			from = 0xffc13f,
			to = 0xe93619,
		},
	},
	Trail = Career.finishes,
	Flag = {
		{
			id = "Stock",
			name = "No Flag",
			rarity = "Common",
			cost = 0,
			from = 0x7794b0,
			to = 0x374f70,
		},
		{
			id = "Checkers",
			name = "Checkered",
			rarity = "Common",
			cost = 0,
			from = 0xffffff,
			to = 0x17243b,
		},
		{
			id = "Wave",
			name = "High Tide",
			rarity = "Rare",
			cost = 75,
			from = 0x73ffdb,
			to = 0x1653bd,
		},
		{
			id = "Comet",
			name = "Nightfall",
			rarity = "Epic",
			cost = 200,
			from = 0xfc93ff,
			to = 0x552b9a,
		},
		{
			id = "Royal",
			name = "Gold Rush",
			rarity = "Legendary",
			cost = 350,
			from = 0xffe265,
			to = 0x492849,
		},
	},
} :: { [string]: { Finish } }
Career.slots = { "Paint", "Trail", "Flag" }
Career.fields =
	{ Paint = "CareerPaint", Trail = "CareerFinish", Flag = "CareerFlag" } :: { [string]: string }

-- After Prism, the Garage's Next card offers one Service Star reward per
-- slot. Like the stars themselves, ownership follows lifetime points.
local FIRST_STAR = Career.finishes[#Career.finishes].cost
local STAR_STEP = 250
Career.service = {
	Paint = {
		id = "Honor",
		name = "Honor Guard",
		rarity = "Service",
		cost = FIRST_STAR + STAR_STEP,
		from = 0xffcf54,
		to = 0x10203b,
	},
	Trail = {
		id = "Dust",
		name = "Gold Dust",
		rarity = "Service",
		cost = FIRST_STAR + 2 * STAR_STEP,
		from = 0xfff9dd,
		to = 0xc48023,
	},
	Flag = {
		id = "Stars",
		name = "Four Stars",
		rarity = "Service",
		cost = FIRST_STAR + 3 * STAR_STEP,
		from = 0xffcf54,
		to = 0x10203b,
	},
} :: { [string]: Finish }

function Career.nextService(points: number): (string?, Finish?)
	if points >= FIRST_STAR then
		for _, slot in Career.slots do
			local item = Career.service[slot]
			if points < item.cost then
				return slot, item
			end
		end
	end
	return nil, nil
end

-- Mastery uses the same personal records the leaderboards display. A player
-- who already reached a target owns the reward without a migration or claim.
export type Challenge = {
	item: Finish,
	field: string,
	target: number,
	objective: string,
}
Career.mastery = {
	Paint = {
		item = {
			id = "Ace",
			name = "Sky Ace",
			rarity = "Mastery",
			cost = 0,
			from = 0x42ffea,
			to = 0x49228a,
		},
		field = "BestStreak",
		target = 5,
		objective = "Team · 5 KOs in one life",
	},
	Trail = {
		item = {
			id = "Aurora",
			name = "Aurora",
			rarity = "Mastery",
			cost = 0,
			from = 0x94ffcf,
			to = 0x493cff,
		},
		field = "SoloTime",
		target = 180,
		objective = "Solo · Survive 3 min",
	},
	Flag = {
		item = {
			id = "Ember",
			name = "Ember",
			rarity = "Mastery",
			cost = 0,
			from = 0xffcf48,
			to = 0x99182b,
		},
		field = "BestKOs",
		target = 12,
		objective = "Team · 12 KOs in a round",
	},
} :: { [string]: Challenge }

function Career.masteryScore(slot: string, bests: Bests): number
	local team = bests.Team or {}
	if slot == "Paint" then
		return team.bestLife or 0
	elseif slot == "Flag" then
		return team.kills or 0
	end
	local seconds = 0
	for mode, stats in bests do
		if string.sub(mode, 1, 5) == "Solo|" then
			seconds = math.max(seconds, stats.longestLife or 0)
		end
	end
	return seconds
end

-- On quiet results, point out the closest goal in the mode just played.
function Career.masteryHint(
	solo: boolean,
	streak: number,
	kills: number,
	seconds: number
): (string?, Finish?)
	local paint, flag, trail = Career.mastery.Paint, Career.mastery.Flag, Career.mastery.Trail
	if solo then
		if seconds < trail.target then
			return BattleReport.duration(seconds)
				.. " / "
				.. BattleReport.duration(trail.target)
				.. " SURVIVED",
				trail.item
		end
	elseif
		streak < paint.target
		and (kills >= flag.target or streak / paint.target >= kills / flag.target)
	then
		return `{streak} / {paint.target} KOs IN ONE LIFE`, paint.item
	elseif kills < flag.target then
		return `{kills} / {flag.target} KOs IN ONE ROUND`, flag.item
	end
	return nil, nil
end

-- The rendering paths pass math.huge to preview even locked finishes.
function Career.item(slot: string, id: any, points: number, bests: Bests?): Finish?
	local items = Career.catalog[slot]
	if items then
		for _, item in items do
			if item.id == id and points >= item.cost then
				return item
			end
		end
		local service = Career.service[slot]
		if id == service.id and points >= service.cost then
			return service
		end
		local challenge = Career.mastery[slot]
		if
			id == challenge.item.id
			and (
				points == math.huge
				or (bests and Career.masteryScore(slot, bests) >= challenge.target)
			)
		then
			return challenge.item
		end
	end
	return nil
end

function Career.find(id: any, points: number, bests: Bests?): Finish?
	return Career.item("Trail", id, points, bests)
end

function Career.nextUnlock(points: number): (string?, Finish?)
	local slot: string?, target: Finish? = nil, nil
	for _, category in Career.slots do
		for _, item in Career.catalog[category] do
			if item.cost > points and (not target or item.cost < target.cost) then
				slot, target = category, item
			end
		end
	end
	return slot, target
end

-- Lifetime service is a display of existing points. Returning players already
-- qualify, including on cached leaderboard rows, with no separate save or claim.
function Career.serviceProgress(points: number): (number, number, number)
	if points < FIRST_STAR then
		return 0, FIRST_STAR - points, points / FIRST_STAR
	end
	local extra = points - FIRST_STAR
	local progress = extra % STAR_STEP
	return 1 + math.floor(extra / STAR_STEP), STAR_STEP - progress, progress / STAR_STEP
end

function Career.serviceLabel(stars: number): string
	return if stars == 1 then "1 SERVICE STAR" else `{stars} SERVICE STARS`
end

-- Guarantee the first trail keeps its one-tap equip. Between point milestones
-- give the button to a newly earned mastery, including after the final milestone.
function Career.resultRewards(
	points: number,
	earned: number,
	mastery: { string }?,
	firstKO: boolean?
): (string?, Finish?, string?, number)
	-- The first-KO bonus is already in the balance, outside the round payout.
	local before = math.max(0, points - earned - (if firstKO then Career.FIRST_KO_BONUS else 0))
	local slot, target = Career.nextUnlock(before)
	-- Quiet veteran rounds still show the star count and its progress.
	if not target then
		local category, service = Career.nextService(before)
		if service and points >= service.cost then
			slot, target = category, service
		end
	end
	local extras = {}
	local current = target
	while current and current.cost <= points do
		local _, following = Career.nextUnlock(current.cost)
		if following and following.cost <= points then
			table.insert(extras, following.name)
		end
		current = following
	end
	if mastery then
		for _, category in mastery do
			local item = Career.mastery[category].item
			if target and points >= target.cost then
				table.insert(extras, item.name)
			else
				slot, target = category, item
			end
		end
	end
	return slot, target, if #extras > 0 then table.concat(extras, " + ") else nil, before
end

function Career.reward(
	active: boolean,
	won: boolean,
	medals: number,
	soloSeconds: number?,
	endedEarly: boolean,
	ace: AceHunt.Role?
): (number, string, AceHunt.Role?)
	if endedEarly then
		return 0, "RUN ENDED EARLY", nil
	end
	if not active then
		return 0, "DRIVE OR FIRE TO EARN", nil
	end
	if soloSeconds ~= nil and soloSeconds < Career.SOLO_MIN_SECONDS then
		return 0, "SURVIVE " .. Career.SOLO_MIN_SECONDS .. "s TO EARN", nil
	end
	-- Pay Solo participation at the team round rate, up to one full round.
	local play = if soloSeconds
		then math.floor(PLAY * math.min(1, soloSeconds / Config.Match.roundTime))
		else PLAY
	local parts = { play .. " PLAY" }
	if won then
		table.insert(parts, VICTORY .. " WIN")
	end
	if medals > 0 then
		table.insert(parts, medals * MEDAL .. (if medals == 1 then " AWARD" else " AWARDS"))
	end
	local earned = play + (if won then VICTORY else 0) + medals * MEDAL
	-- The result names this bonus separately from participation, wins and awards.
	local role = if soloSeconds == nil then ace else nil
	return earned + (if role then AceHunt.BONUS else 0), table.concat(parts, "   +   "), role
end

-- A server sends its cumulative earnings on every save. Remember the most
-- recent sessions to make a retry safe even after a teleport to another room.
local RECEIPTS = 16
export type Receipt = { id: string, earned: number }
export type Gear = { [string]: { id: string, changed: number } }
-- The original trail stays in finish/changed for profiles saved before the garage.
-- Keep separate clocks so equipping paint cannot undo a flag from another visit.
local function readGear(raw: any, points: number, bests: Bests): Gear
	local selections: Gear = {}
	for _, slot in { "Paint", "Flag" } do
		local choice = if type(raw) == "table" then raw[slot] else nil
		if type(choice) == "table" and Career.item(slot, choice.id, points, bests) then
			selections[slot] = { id = choice.id, changed = tonumber(choice.changed) or 0 }
		else
			selections[slot] = { id = "Stock", changed = 0 }
		end
	end
	return selections
end

export type Music = { volume: number, changed: number }
export type Profile = {
	music: Music,
	daily: Daily.History,
	bests: Bests,
	gear: Gear,
	firstKO: boolean,
	points: number,
	finish: string,
	changed: number,
	receipts: { Receipt },
}

function Career.read(raw: any): Profile
	local data = if type(raw) == "table" then raw else {}
	local points = math.max(0, math.floor(tonumber(data.points) or 0))
	local bests = Career.mergeBests({}, data.bests)
	return {
		music = if type(data.music) == "table"
				and type(data.music.volume) == "number"
				and data.music.volume >= 0
				and data.music.volume <= 100
			then {
				volume = math.round(data.music.volume),
				changed = tonumber(data.music.changed) or 0,
			}
			else { volume = 50, changed = 0 },
		daily = Daily.merge(data.daily, {}),
		bests = bests,
		gear = readGear(data.gear, points, bests),
		firstKO = data.firstKO == true,
		points = points,
		finish = if Career.find(data.finish, points, bests) then data.finish else "Stock",
		changed = tonumber(data.changed) or 0,
		receipts = if type(data.receipts) == "table" then data.receipts else {},
	}
end

function Career.merge(
	raw: any,
	session: string,
	earned: number,
	finish: string,
	changed: number,
	firstKO: boolean?,
	gear: Gear?,
	bests: Bests?,
	daily: Daily.History?,
	music: Music?
): Profile
	local data = Career.read(raw)
	if music and music.changed > data.music.changed then
		data.music = music
	end
	data.bests = Career.mergeBests(data.bests, bests)
	-- The account flag is also the receipt across retries and server transfers.
	if firstKO and not data.firstKO then
		data.firstKO = true
		data.points += Career.FIRST_KO_BONUS
	end
	local recent: { Receipt } = {}
	local credited = 0
	for _, receipt in data.receipts do
		if receipt.id == session then
			credited = receipt.earned
		elseif #recent < RECEIPTS - 1 then
			table.insert(recent, receipt)
		end
	end
	-- Daily bonuses belong to the account, never to a visit's receipt.
	local history, bonus = Daily.merge(data.daily, daily or {})
	data.daily = history
	data.points += math.max(0, earned - credited) + bonus
	table.insert(recent, 1, { id = session, earned = math.max(earned, credited) })
	data.receipts = recent
	if changed > data.changed and Career.find(finish, data.points, data.bests) then
		data.finish, data.changed = finish, changed
	end
	if gear then
		for slot, choice in readGear(gear, data.points, data.bests) do
			if choice.changed > data.gear[slot].changed then
				data.gear[slot] = choice
			end
		end
	end
	return data
end

return Career
