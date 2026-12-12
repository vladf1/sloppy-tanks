--!strict
-- The podium uses the battle report's standings. The two side awards are
-- for humans, including a player who never got an elimination.
local BattleReport = require(script.Parent.BattleReport)

local Awards = {}
type Row = BattleReport.Row & { bot: boolean, highlights: BattleReport.Stats? }
type Medal = { title: string, detail: string, row: Row }

local CATEGORIES = {
	{ key = "posthumousKills", title = "LAST LAUGH", detail = "KO", suffix = " after wrecking" },
	{ key = "trees", title = "LUMBERJACK", detail = "tree", suffix = " felled" },
	{ key = "revengeKills", title = "GRUDGE MATCH", detail = "revenge kill" },
	{ key = "clutchKills", title = "BARELY RUNNING", detail = "low-HP kill" },
	{ key = "pickups", title = "CRATE GOBLIN", detail = "pickup" },
	{ key = "coverDestroyed", title = "WRECKING CREW", detail = "obstacle", suffix = " smashed" },
	{ key = "mineKills", title = "SURPRISE PARTY", detail = "mine kill" },
	{ key = "deaths", title = "FREQUENT FLYER", detail = "wreck" },
	{ key = "kills", title = "TANK BUSTER", detail = "KO" },
}
local MAX_MEDALS = 2

function Awards.count(value: number, noun: string): string
	return tostring(value) .. " " .. noun .. (if value == 1 then "" else "s")
end

function Awards.results(rows: { Row }): ({ Row }, { Medal })
	local ranked = table.clone(rows)
	table.sort(ranked, BattleReport.before)
	local medals: { Medal } = {}
	local featured: { [number]: boolean } = {}
	local repeatWinners: { Medal } = {}
	for _, category in CATEGORIES do
		local best: Row? = nil
		local high = 0
		for _, row in ranked do
			if row.bot then
				continue
			end
			local value = if category.key == "deaths"
				then row.deaths
				elseif category.key == "kills" then row.kills
				else (row.highlights and row.highlights[category.key]) or 0
			if
				value > high
				or (value == high and best and featured[best.id] and not featured[row.id])
			then
				high, best = value, row
			end
		end
		if best then
			local medal = {
				title = category.title,
				detail = Awards.count(high, category.detail) .. (category.suffix or ""),
				row = best,
			}
			table.insert(if featured[best.id] then repeatWinners else medals, medal)
			featured[best.id] = true
			if #medals == MAX_MEDALS then
				break
			end
		end
	end
	for _, medal in repeatWinners do
		if #medals == MAX_MEDALS then
			break
		end
		table.insert(medals, medal)
	end
	return ranked, medals
end

function Awards.callout(multi: number): string
	if multi >= 4 then
		return "RAMPAGE!"
	end
	if multi == 3 then
		return "TRIPLE KILL!"
	end
	if multi == 2 then
		return "DOUBLE KILL!"
	end
	return "KNOCKOUT!"
end

return Awards
