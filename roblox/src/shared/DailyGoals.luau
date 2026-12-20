--!strict
-- Both modes contribute to the same UTC day, determined at round end.
-- Store each goal's best single round so overlapping servers can merge by max.
local Daily = {}
Daily.SECONDS = 86400
Daily.BONUS = 5

export type Goal = { metric: string, target: number, title: string, objective: string }
export type Scores = { [string]: number }
export type History = { [string]: Scores }

local finish = {
	metric = "played",
	target = 1,
	title = "ROLL OUT",
	objective = "Finish a round and earn points",
}
local field = {
	{ metric = "pickups", target = 2, title = "SUPPLY RUN", objective = "Collect 2 pickups" },
	{
		metric = "coverDestroyed",
		target = 4,
		title = "WRECKING CREW",
		objective = "Destroy 4 pieces of cover",
	},
	{ metric = "damage", target = 150, title = "HEAVY HITTER", objective = "Deal 150 hull damage" },
}
local skill = {
	{ metric = "kills", target = 3, title = "HAT TRICK", objective = "Score 3 KOs" },
	{
		metric = "longestLife",
		target = 90,
		title = "STAYING POWER",
		objective = "Survive 90 seconds in one life",
	},
	{
		metric = "bestLife",
		target = 2,
		title = "DOUBLE TROUBLE",
		objective = "Score 2 KOs in one life",
	},
}

function Daily.day(seconds: number): number
	return math.floor(seconds / Daily.SECONDS)
end

function Daily.goals(day: number): { Goal }
	return { finish, field[day % #field + 1], skill[(day + math.floor(day / #field)) % #skill + 1] }
end

-- One shot can cross both marks between samples. Only announce the higher
-- one, with the same capped count the board will show if the round qualifies.
function Daily.milestone(goal: Goal, value: number, previous: number): number?
	if value >= goal.target then
		return if previous < goal.target then goal.target else nil
	end
	local half = math.ceil(goal.target / 2)
	return if previous < half and value >= half then value else nil
end

-- Compact missions have no second line for the objective. Name what the
-- counter measures, especially the two KO goals with different reset rules.
local compactNotices: { [string]: string } = {
	played = "Daily · Qualify %s",
	pickups = "Daily · %s pickups",
	coverDestroyed = "Daily · Destroy cover %s",
	damage = "Daily · %s hull damage",
	kills = "Daily · %s round KOs",
	longestLife = "Daily · %ss in one life",
	bestLife = "Daily · %s KOs in one life",
}

function Daily.notice(goal: Goal, value: number): (string, string)
	local progress = `{value}/{goal.target}`
	return `DAILY   {progress}`, string.format(compactNotices[goal.metric], progress)
end

function Daily.boardText(day: number, complete: boolean): (string, string, string)
	if complete then
		local tomorrow = Daily.goals(day + 1)
		return "TOMORROW", tomorrow[2].objective, tomorrow[3].objective
	end
	return "Each goal uses your best round that ends today.",
		"Drive or fire on a regular map in Team Battle or Solo.",
		"Survive at least 1 min in Solo. Ending early won’t count."
end

-- A qualifying round always finishes Roll Out. Until it arrives, the other
-- values could still belong to yesterday. Keep board order on a tie.
-- The second return says whether this goal reached its in-battle milestone.
function Daily.hint(goals: { Goal }, values: { number }): (string?, boolean)
	if values[1] < finish.target then
		return nil, false
	end
	local closest: Goal? = nil
	local best = 0
	for i, goal in goals do
		local value = values[i]
		if value < goal.target and (not closest or value / goal.target > best / closest.target) then
			closest, best = goal, value
		end
	end
	if not closest then
		return nil, false
	end
	-- Each try starts at zero, so a remaining count would promise cumulative progress.
	local record = if closest.metric == "longestLife"
		then `Best {best}s`
		elseif closest.metric == "bestLife" then `Best {best}`
		else `Round best {best}`
	return `DAILY +{Daily.BONUS} · {closest.objective} · {record}`,
		Daily.milestone(closest, best, 0) ~= nil
end

function Daily.round(day: number, stats: Scores): History
	local scores = table.clone(stats)
	scores.played = 1
	return { [tostring(day)] = scores }
end

function Daily.latest(history: History): number?
	-- Ignore noncanonical keys and dates beyond the supported calendar.
	local latest: number? = nil
	if type(history) == "table" then
		for key, scores in history do
			local day = if type(key) == "string" then tonumber(key) else nil
			if
				day
				and day >= 0
				and day <= 3000000
				and tostring(day) == key
				and day % 1 == 0
				and type(scores) == "table"
				and (not latest or day > latest)
			then
				latest = day
			end
		end
	end
	return latest
end

local function score(history: History, key: string, goal: Goal): number
	local scores = if type(history) == "table" then history[key] else nil
	local n = if type(scores) == "table" then scores[goal.metric] else nil
	return if type(n) == "number"
			and n > 0
			and n < math.huge
		then math.min(math.floor(n), goal.target)
		else 0
end

-- The second day lets a delayed save land on either side of midnight. Never
-- resurrect older entries or repay a completed goal on an UpdateAsync retry.
function Daily.merge(saved: History, incoming: History): (History, number)
	local latest = math.max(Daily.latest(saved) or -1, Daily.latest(incoming) or -1)
	local merged: History = {}
	local bonus = 0
	for day = latest, math.max(0, latest - 1), -1 do
		local key = tostring(day)
		local scores: Scores = {}
		for _, goal in Daily.goals(day) do
			local before = score(saved, key, goal)
			local best = math.max(before, score(incoming, key, goal))
			if best > 0 then
				scores[goal.metric] = best
			end
			if before < goal.target and best == goal.target then
				bonus += Daily.BONUS
			end
		end
		if next(scores) then
			merged[key] = scores
		end
	end
	return merged, bonus
end

return Daily
