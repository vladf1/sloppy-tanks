--!strict
-- Roblox career points are cumulative. Equipping a finish never spends points
-- or affects the vehicle's stats, team paint or per-life veterancy.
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
local SOLO_MIN_SECONDS = 60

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

function Career.item(slot: string, id: any, points: number): Finish?
	local items = Career.catalog[slot]
	if items then
		for _, item in items do
			if item.id == id and points >= item.cost then
				return item
			end
		end
	end
	return nil
end

function Career.find(id: any, points: number): Finish?
	return Career.item("Trail", id, points)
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

-- A match can cross two milestones. Offer the first for one-tap equip
-- and name the second so the player knows to find it in the garage.
function Career.rewardPreview(points: number, earned: number): (string?, Finish?, Finish?)
	local slot, first = Career.nextUnlock(math.max(0, points - earned))
	if first and points >= first.cost then
		local _, second = Career.nextUnlock(first.cost)
		if second and points >= second.cost then
			return slot, first, second
		end
	end
	return slot, first, nil
end

function Career.reward(
	active: boolean,
	won: boolean,
	medals: number,
	soloSeconds: number?,
	endedEarly: boolean
)
	if endedEarly then
		return 0, "RUN ENDED EARLY"
	end
	if not active then
		return 0, "DRIVE OR FIRE TO EARN"
	end
	if soloSeconds ~= nil and soloSeconds < SOLO_MIN_SECONDS then
		return 0, "SURVIVE " .. SOLO_MIN_SECONDS .. "s TO EARN"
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
	return play + (if won then VICTORY else 0) + medals * MEDAL, table.concat(parts, "   +   ")
end

-- A server sends its cumulative earnings on every save. Remember the most
-- recent sessions to make a retry safe even after a teleport to another room.
local RECEIPTS = 16
export type Receipt = { id: string, earned: number }
export type Gear = { [string]: { id: string, changed: number } }
-- The original trail stays in finish/changed for profiles saved before the garage.
-- Keep separate clocks so equipping paint cannot undo a flag from another visit.
local function readGear(raw: any, points: number): Gear
	local selections: Gear = {}
	for _, slot in { "Paint", "Flag" } do
		local choice = if type(raw) == "table" then raw[slot] else nil
		if type(choice) == "table" and Career.item(slot, choice.id, points) then
			selections[slot] = { id = choice.id, changed = tonumber(choice.changed) or 0 }
		else
			selections[slot] = { id = "Stock", changed = 0 }
		end
	end
	return selections
end

export type Profile = {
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
	return {
		daily = Daily.merge(data.daily, {}),
		bests = Career.mergeBests({}, data.bests),
		gear = readGear(data.gear, points),
		firstKO = data.firstKO == true,
		points = points,
		finish = if Career.find(data.finish, points) then data.finish else "Stock",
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
	daily: Daily.History?
): Profile
	local data = Career.read(raw)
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
	if changed > data.changed and Career.find(finish, data.points) then
		data.finish, data.changed = finish, changed
	end
	if gear then
		for slot, choice in readGear(gear, data.points) do
			if choice.changed > data.gear[slot].changed then
				data.gear[slot] = choice
			end
		end
	end
	return data
end

return Career
