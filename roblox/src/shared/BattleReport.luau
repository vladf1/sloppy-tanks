--!strict
-- The battle report in words (crates/web/src/battle_report.rs): the outcome, its title
-- and sentence, the stat tiles with their standout, the hero tile's measure against the
-- personal best, the personal-bests note and the team board's order and MVP. The client
-- lays them out (HudReport.luau); neither it nor the server derives them.
--
-- Also the round's tallies the server keeps per tank for it (crates/core/src/sim/
-- combat_record.rs, round_recap.rs `recap_stats`): kills in one life, the longest life,
-- projectiles fired and direct hits.

local Config = require(script.Parent.Config)

local BattleReport = {}

-- The hero tile and the tiles beside it (`FEATURED`), with each one's label; accuracy
-- follows them. The other metrics keep Metric::ALL order for the highlights.
BattleReport.FEATURED = { "kills", "damage", "bestLife", "longestLife" }
local HIGHLIGHTS = {
	"rank",
	"busiestMinute",
	"multikill",
	"clutchKills",
	"revengeKills",
	"posthumousKills",
	"mineKills",
	"coverDestroyed",
	"pickups",
}
local LABELS: { [string]: string } = {
	kills = "Kills",
	damage = "Damage dealt",
	bestLife = "Best spree",
	longestLife = "Longest life",
	rank = "Top rank",
	busiestMinute = "Busiest minute",
	multikill = "Best multikill",
	clutchKills = "Clutch kills",
	revengeKills = "Revenge kills",
	posthumousKills = "Grave kills",
	mineKills = "Mine kills",
	coverDestroyed = "Cover razed",
	pickups = "Pickups",
}

-- Accuracy worth lighting (`STANDOUT_ACCURACY`, `STANDOUT_SHOTS`) and a spree worth
-- lighting (`STANDOUT_SPREE`).
local STANDOUT_ACCURACY = 0.6
local STANDOUT_SHOTS = 5
local STANDOUT_SPREE = 3

export type Outcome = "won" | "lost" | "draw" | "endedAhead" | "endedBehind" | "endedEven" | "ended"

-- The respawn card and the sentence ending a solo run share these names (feedback.rs).
BattleReport.DAMAGE_LABELS = {
	Standard = "Standard shell",
	Spread = "Spread shot",
	Rocket = "Rocket blast",
	Tow = "TOW missile",
	Ricochet = "Ricochet shell",
	Piercing = "Piercing shell",
	Mine = "Mine explosion",
	Drum = "Exploding barrel",
	Interception = "Shell collision blast",
	Death = "Explosion",
	Explosion = "Explosion",
} :: { [string]: string }

export type Cause = { killer: string?, weapon: string?, ownGoal: boolean? }

-- What the report needs of the match (the RoundOver payload, Match.luau `finish`).
export type MatchResult = {
	scores: { number },
	winner: number?,
	overtime: boolean?,
	endedEarly: boolean?,
	solo: boolean?,
	cause: Cause?,
}

-- A tank's line on the boards.
export type Row = {
	id: number,
	name: string,
	team: number,
	kills: number,
	deaths: number,
}

export type Stats = { [string]: number }

export type Tile = {
	label: string,
	value: string,
	footer: string,
	record: boolean,
	standout: boolean,
}

export type Progress = { text: string, record: boolean, meter: number? }

-- Numbers ------------------------------------------------------------------------------

-- JavaScript's `Math.round`: halves round up.
local function jsRound(value: number): number
	return math.floor(value + 0.5)
end
BattleReport.jsRound = jsRound

-- `m:ss`, the menus' one clock format. Negative times read 0:00.
function BattleReport.duration(seconds: number): string
	local value = math.max(0, seconds)
	return string.format("%d:%02d", math.floor(value / 60), math.floor(value % 60))
end

-- 1234 as "1,234".
function BattleReport.thousands(value: number): string
	local rounded = jsRound(value)
	local digits = tostring(math.abs(rounded))
	local grouped = {}
	for index = 1, #digits do
		if index > 1 and (#digits - index + 1) % 3 == 0 then
			table.insert(grouped, ",")
		end
		table.insert(grouped, string.sub(digits, index, index))
	end
	return (if rounded < 0 then "-" else "") .. table.concat(grouped)
end

-- "1 kill", "3 kills".
function BattleReport.countLine(count: number, noun: string): string
	return string.format("%d %s%s", count, noun, if count == 1 then "" else "s")
end

-- "BIG RIG" in a sentence: "Big Rig".
function BattleReport.titleCase(name: string): string
	local words = {}
	for _, word in string.split(name, " ") do
		table.insert(
			words,
			string.upper(string.sub(word, 1, 1)) .. string.lower(string.sub(word, 2))
		)
	end
	return table.concat(words, " ")
end

-- "BLUE" as the report says it: "Blue team".
local function teamLabel(name: string): string
	return BattleReport.titleCase(name) .. " team"
end

-- The `side` as the viewer on `team` reads it: "Your team", or "Blue team".
local function sideLabel(side: number, team: number, names: { string }): string
	return if side == team then "Your team" else teamLabel(names[side])
end

-- The team ahead, or nil when the scores are level.
local function leadingTeam(scores: { number }): number?
	if scores[1] == scores[2] then
		return nil
	end
	return if scores[1] > scores[2] then 1 else 2
end

-- The outcome --------------------------------------------------------------------------

-- A win or a lead held, which the report crowns in gold.
function BattleReport.won(outcome: Outcome): boolean
	return outcome == "won" or outcome == "endedAhead"
end

-- A loss or a battle ended behind.
function BattleReport.lost(outcome: Outcome): boolean
	return outcome == "lost" or outcome == "endedBehind"
end

-- A solo loss opens with the same sentence as the engine's death report.
local function deathSentence(cause: Cause): string
	local killer = cause.killer
	local label = cause.weapon and BattleReport.DAMAGE_LABELS[cause.weapon]
	local weapon = ""
	if label then
		local lower = string.lower(label)
		weapon = (if string.match(lower, "^[aeiou]") then "an " else "a ") .. lower
	end
	if cause.ownGoal then
		return "You destroyed yourself" .. (if label then " with " .. weapon else "") .. "."
	elseif killer and killer ~= "" then
		return killer .. " destroyed you" .. (if label then " with " .. weapon else "") .. "."
	end
	return "You were destroyed" .. (if label then " by " .. weapon else "") .. "."
end

-- How the round came out for the viewer's `team`, its title and the sentence under it
-- (`outcome`). A battle ended early has no winner: it is called by where the viewer's
-- team stood, never a victory or a defeat the score never decided.
function BattleReport.outcome(
	result: MatchResult,
	team: number,
	names: { string }
): (Outcome, string, string)
	if result.solo then
		if result.endedEarly then
			return "ended", "BATTLE ENDED", "Run ended early."
		elseif result.winner == team then
			return "won", "SURVIVED", "Ten minutes. One tank. Still standing."
		end
		local death = if result.cause then deathSentence(result.cause) .. " " else ""
		return "lost", "TANK DESTROYED", death .. "One more run?"
	end
	local scores = result.scores
	local leader = leadingTeam(scores)
	local margin = math.abs(scores[1] - scores[2])
	if result.endedEarly then
		local lede = if leader
			then string.format(
				"%s led by %s when you ended the battle.",
				sideLabel(leader, team, names),
				BattleReport.countLine(margin, "kill")
			)
			else "The teams were level when you ended the battle."
		if leader == nil then
			return "endedEven", "STALEMATE", lede
		elseif leader == team then
			return "endedAhead", "LEAD HELD", lede
		end
		return "endedBehind", "CUT SHORT", lede
	end
	-- The plates carry the scores; the sentence names who was ahead and by how much.
	local side = sideLabel(result.winner or 1, team, names)
	local how = if result.overtime
		then " in overtime"
		elseif margin > 0 then string.format(" by %d", margin)
		else ""
	local lede = string.format("%s took the round%s.", side, how)
	local winner = result.winner or leader
	if winner == nil then
		return "draw", "DRAW", lede
	elseif winner == team then
		return "won", "VICTORY", lede
	end
	return "lost", "DEFEAT", lede
end

-- Personal bests -----------------------------------------------------------------------

function BattleReport.statsOf(row: any, soloSeconds: number?): Stats
	local stats: Stats = if row and row.highlights then table.clone(row.highlights) else {}
	stats.kills = if row then row.kills else 0
	stats.damage = if row then BattleReport.jsRound(row.damage) else 0
	stats.bestLife = if row then row.bestSpree or 0 else 0
	stats.longestLife = if soloSeconds
		then math.floor(soloSeconds)
		elseif row then row.longestLife or 0
		else 0
	return stats
end

-- The round's `stats` against the bests saved before it (`save_personal_bests`): the
-- bests after the round and the metrics it improved. With nothing saved yet the round
-- sets the bests without improving any.
function BattleReport.compareBests(
	saved: Stats?,
	stats: Stats
): (Stats, { [string]: boolean }, number)
	local best = table.clone(stats)
	local improved = {}
	local count = 0
	if saved then
		for metric in LABELS do
			local previous = saved[metric]
			if previous and previous >= 0 then
				local value = stats[metric] or 0
				best[metric] = math.max(previous, value)
				if value > previous then
					improved[metric] = true
					count += 1
				end
			end
		end
	end
	return best, improved, count
end

-- The tiles ----------------------------------------------------------------------------

-- Put the weapon first so even a truncated attacker name leaves the cause intact.
function BattleReport.phoneCause(outcome: Outcome, cause: Cause?): string?
	if outcome ~= "lost" or not cause then
		return nil
	end
	local weapon = cause.weapon and BattleReport.DAMAGE_LABELS[cause.weapon]
	local source = if cause.ownGoal then "Self-inflicted" else cause.killer
	if not source or source == "" then
		return weapon
	elseif weapon then
		return `{weapon}  ·  {source}`
	end
	return if cause.ownGoal then source else `Destroyed by {source}`
end

-- The Solo phone card has no kills meter. Like battle_report.rs, compare
-- with the prior score only. An improvement already has a star.
function BattleReport.phoneKillLabel(kills: number, previous: Stats?): string
	local best = previous and previous.kills
	if best and best > kills then
		return "KOs · BEST " .. BattleReport.thousands(best)
	elseif kills > 0 and best == kills then
		return "KOs · TIED BEST"
	end
	return "KOs"
end

local function metricValue(metric: string, value: number): string
	if metric == "longestLife" then
		return BattleReport.duration(value)
	end
	return BattleReport.thousands(value)
end

-- The one small tile lit as the round's standout (`standout`): a personal best first,
-- then sharp shooting, then a long spree; nil when nothing stands out. Returns a metric,
-- or "accuracy".
function BattleReport.standout(
	stats: Stats,
	improved: { [string]: boolean },
	shots: number,
	hits: number
): string?
	for index = 2, #BattleReport.FEATURED do
		local metric = BattleReport.FEATURED[index]
		if improved[metric] then
			return metric
		end
	end
	if shots >= STANDOUT_SHOTS and hits / shots >= STANDOUT_ACCURACY then
		return "accuracy"
	end
	if (stats.bestLife or 0) >= STANDOUT_SPREE then
		return "bestLife"
	end
	return nil
end

-- Kills first, which the report draws as the hero tile, then the featured metrics and
-- the hit rate (`tiles`).
function BattleReport.tiles(
	stats: Stats,
	best: Stats,
	improved: { [string]: boolean },
	shots: number,
	hits: number
): { Tile }
	local lit = BattleReport.standout(stats, improved, shots, hits)
	local tiles: { Tile } = {}
	for _, metric in BattleReport.FEATURED do
		local stat, record = stats[metric] or 0, improved[metric] == true
		local footer = ""
		if metric ~= "kills" then
			if record then
				footer = "NEW BEST"
			elseif (best[metric] or 0) > stat then
				footer = "BEST " .. metricValue(metric, best[metric])
			end
		end
		table.insert(tiles, {
			label = LABELS[metric],
			value = metricValue(metric, stat),
			footer = footer,
			record = record,
			standout = lit == metric,
		})
	end
	table.insert(tiles, {
		label = "Accuracy",
		value = if shots > 0 then string.format("%d%%", jsRound(hits / shots * 100)) else "—",
		footer = string.format("%d / %d HITS", hits, shots),
		record = false,
		standout = lit == "accuracy",
	})
	return tiles
end

-- The hero tile's measure of the round's kills against the best (`best_progress`). A
-- meter only measures a gap: a record or a tie is named in gold, with no bar.
function BattleReport.progress(
	kills: number,
	best: number?,
	improved: boolean,
	ranked: boolean?
): Progress
	-- A prior run can have other metrics without a kill count. The current
	-- score cannot tie itself, even when the rest of the record is loaded.
	if best == nil or best < 0 then
		local unit = if kills == 0 then " KO" else " KOs"
		return {
			text = if ranked
				then "Next goal · " .. BattleReport.thousands(kills + 1) .. unit
				else "UNRANKED RUN",
			record = false,
			meter = nil,
		}
	elseif improved then
		return { text = "NEW PERSONAL BEST", record = true, meter = nil }
	elseif best > kills then
		return {
			text = string.format(
				"%s short of your best · %s",
				BattleReport.thousands(best - kills),
				BattleReport.thousands(best)
			),
			record = false,
			meter = math.clamp(kills / best, 0, 1),
		}
	elseif kills > 0 then
		return { text = "Ties your personal best", record = true, meter = nil }
	end
	return { text = "No kills this round", record = false, meter = 0 }
end

-- What the round did to the personal bests (`note`): nil when nothing improved.
function BattleReport.note(
	improved: number,
	mapName: string,
	difficulty: string
): (string?, string?)
	if improved <= 0 then
		return nil, nil
	end
	return string.format("%d NEW PERSONAL BEST%s", improved, if improved == 1 then "" else "S"),
		string.format("on %s · %s", mapName, difficulty)
end

-- Highlights (battle_report.rs `details`) and feats (round_recap.rs `combat_feats`).
local MAX_DETAILS = 3
local MAX_FEATS = 3
local NOTABLE_MULTIKILL = 3

export type Detail = { label: string, value: string, record: boolean }
export type Feat = { title: string, detail: string }

-- A personal best gives even a quiet metric a line, ahead of the other highlights.
function BattleReport.details(stats: Stats, improved: { [string]: boolean }): { Detail }
	local details: { Detail } = {}
	for _, records in { true, false } do
		for _, metric in HIGHLIGHTS do
			local value = stats[metric] or 0
			local record = improved[metric] == true
			local notable = metric ~= "busiestMinute"
				and metric ~= "pickups"
				and (metric ~= "multikill" or value >= NOTABLE_MULTIKILL)
			if record == records and value > 0 and (record or notable) then
				table.insert(details, {
					label = LABELS[metric],
					value = if metric == "rank"
						then Config.Ranks[math.min(value + 1, #Config.Ranks)].name
						else BattleReport.thousands(value),
					record = record,
				})
				if #details == MAX_DETAILS then
					return details
				end
			end
		end
	end
	return details
end

-- The same priority, thresholds and singulars as the web game's gold slips.
function BattleReport.feats(stats: Stats, shots: number, hits: number): { Feat }
	local feats: { Feat } = {}
	local function add(title: string, detail: string)
		if #feats < MAX_FEATS then
			table.insert(feats, { title = title, detail = detail })
		end
	end
	if (stats.multikill or 0) >= NOTABLE_MULTIKILL then
		add("ONE-TANK ARMY", `{stats.multikill} kills in five seconds`)
	end
	if (stats.clutchKills or 0) >= 2 then
		add("TOO ANGRY TO DIE", `{stats.clutchKills} kills at 25% hull or less`)
	end
	if (stats.posthumousKills or 0) > 0 then
		add(
			"DEAD BUT DANGEROUS",
			BattleReport.countLine(stats.posthumousKills, "kill")
				.. " from a previous life's ordnance"
		)
	end
	if (stats.mineKills or 0) >= 2 then
		add("MIND YOUR STEP", `{stats.mineKills} mine-blast kills`)
	end
	if (stats.revengeKills or 0) > 0 then
		add("NOTHING PERSONAL", BattleReport.countLine(stats.revengeKills, "score") .. " settled")
	end
	if (stats.coverDestroyed or 0) >= 10 then
		add("URBAN REDEVELOPMENT", `{stats.coverDestroyed} pieces of cover demolished`)
	end
	if shots >= 20 and hits / shots >= 0.65 then
		add(
			"SURGICAL STRIKES",
			`{jsRound(hits / shots * 100)}% direct hit rate across {shots} projectiles`
		)
	end
	if (stats.longestLife or 0) >= 180 then
		add("HARD TO KILL", BattleReport.duration(stats.longestLife) .. " without getting wrecked")
	end
	if (stats.busiestMinute or 0) >= 5 then
		add("RUSH HOUR", `{stats.busiestMinute} kills in your busiest minute`)
	end
	if stats.rank == 3 then
		add("LOCAL LEGEND", "Reached Heroic rank")
	end
	return feats
end

-- The boards ---------------------------------------------------------------------------

-- The scoreboard's order (`by_score`): most kills, then fewest wrecks, then by name with
-- letters alike whatever their case, lower case first on a tie.
local function before(a: Row, b: Row): boolean
	if a.kills ~= b.kills then
		return a.kills > b.kills
	end
	if a.deaths ~= b.deaths then
		return a.deaths < b.deaths
	end
	local foldedA, foldedB = string.lower(a.name), string.lower(b.name)
	if foldedA ~= foldedB then
		return foldedA < foldedB
	end
	return a.name > b.name
end
BattleReport.before = before

-- `team`'s rows in the scoreboard's order (`ranked`).
function BattleReport.ranked(rows: { Row }, team: number): { Row }
	local members = {}
	for _, row in rows do
		if row.team == team then
			table.insert(members, row)
		end
	end
	table.sort(members, before)
	return members
end

-- The round's most valuable tank's id (`most_valuable`): the most kills, fewest wrecks
-- breaking a tie; nil before anyone scores.
function BattleReport.mostValuable(rows: { Row }): number?
	local best: Row? = nil
	for _, row in rows do
		if best == nil or before(row, best) then
			best = row
		end
	end
	return if best and best.kills > 0 then best.id else nil
end

-- The server's tallies -----------------------------------------------------------------

-- The longest life so far: the longest finished one, or the current one if longer
-- (combat_record.rs `longest_life`), in whole seconds as the report shows it.
function BattleReport.longestLife(
	longest: number,
	lifeStarted: number,
	now: number,
	alive: boolean
): number
	return math.floor(math.max(longest, if alive then now - lifeStarted else 0))
end

return BattleReport
