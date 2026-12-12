--!strict
-- Roblox career points are cumulative. Equipping a finish never spends points
-- or affects the vehicle's stats, team paint or per-life veterancy.
local Career = {}

Career.finishes = {
	{ id = "Stock", name = "Stock", cost = 0, from = 0x7794b0, to = 0x374f70 },
	{ id = "Solar", name = "Solar Flare", cost = 25, from = 0xffec63, to = 0xff6022 },
	{ id = "Mint", name = "Mint Rush", cost = 100, from = 0x96ffb8, to = 0x00cfed },
	{ id = "Nova", name = "Supernova", cost = 250, from = 0xff81ed, to = 0x8445ff },
	{ id = "Prism", name = "Prism", cost = 500, from = 0x64faff, to = 0xff67b4 },
}
export type Finish = typeof(Career.finishes[1])
local PLAY = 25
local VICTORY = 15
local MEDAL = 5
local SOLO_MIN_SECONDS = 60

function Career.find(id: any, points: number): Finish?
	for _, item in Career.finishes do
		if item.id == id and points >= item.cost then
			return item
		end
	end
	return nil
end

function Career.nextFinish(points: number): Finish?
	for _, item in Career.finishes do
		if points < item.cost then
			return item
		end
	end
	return nil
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
	local parts = { PLAY .. " PLAY" }
	if won then
		table.insert(parts, VICTORY .. " WIN")
	end
	if medals > 0 then
		table.insert(parts, medals * MEDAL .. (if medals == 1 then " AWARD" else " AWARDS"))
	end
	return PLAY + (if won then VICTORY else 0) + medals * MEDAL, table.concat(parts, "   +   ")
end

-- A server sends its cumulative earnings on every save. Remember the most
-- recent sessions to make a retry safe even after a teleport to another room.
local RECEIPTS = 16
export type Receipt = { id: string, earned: number }
export type Profile = {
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
	firstKO: boolean?
): Profile
	local data = Career.read(raw)
	data.firstKO = data.firstKO or firstKO == true
	local recent: { Receipt } = {}
	local credited = 0
	for _, receipt in data.receipts do
		if receipt.id == session then
			credited = receipt.earned
		elseif #recent < RECEIPTS - 1 then
			table.insert(recent, receipt)
		end
	end
	data.points += math.max(0, earned - credited)
	table.insert(recent, 1, { id = session, earned = math.max(earned, credited) })
	data.receipts = recent
	if changed > data.changed and Career.find(finish, data.points) then
		data.finish, data.changed = finish, changed
	end
	return data
end

return Career
