--!strict
-- Round counters beyond the score and life timers (sim/combat_record.rs). A record
-- belongs to one seat occupant for one round. Death never clears its rolling windows.

local AceHunt = require(script.Parent.AceHunt)
local CombatRecord = {}

local MAX_RECENT_KILLS = 4096
local MINUTE = 60
local MULTIKILL_WINDOW = 5
local CLUTCH_FRACTION = 0.25

export type Record = {
	stats: { [string]: number },
	recentKills: { number },
	revengeTarget: number?,
	ace: AceHunt.Role?,
}

function CombatRecord.new(): Record
	return {
		stats = {
			rank = 0,
			busiestMinute = 0,
			multikill = 0,
			clutchKills = 0,
			revengeKills = 0,
			posthumousKills = 0,
			mineKills = 0,
			coverDestroyed = 0,
			trees = 0,
			pickups = 0,
		},
		recentKills = {},
		revengeTarget = nil,
		ace = nil,
	}
end

-- A previous life's ordnance counts toward the round but never awards XP, a spree
-- or a low-health kill to the replacement tank (damage.rs, veterancy.rs).
function CombatRecord.currentLife(alive: boolean, life: number, ownerLife: number?): boolean
	return alive and (ownerLife == nil or ownerLife == life)
end

-- Only called on credited enemy kills. Both rolling intervals exclude the left
-- endpoint, so a kill exactly five seconds ago no longer counts for a multikill.
function CombatRecord.kill(
	record: Record,
	now: number,
	victimId: number,
	currentLife: boolean,
	hp: number,
	maxHealth: number,
	weapon: string?
): number
	local stats = record.stats
	local recent = record.recentKills
	while #recent >= MAX_RECENT_KILLS or (recent[1] and now - recent[1] >= MINUTE) do
		table.remove(recent, 1)
	end
	table.insert(recent, now)
	local multi = 0
	for index = #recent, 1, -1 do
		if now - recent[index] >= MULTIKILL_WINDOW then
			break
		end
		multi += 1
	end
	stats.busiestMinute = math.max(stats.busiestMinute, #recent)
	stats.multikill = math.max(stats.multikill, multi)
	if not currentLife then
		stats.posthumousKills += 1
	elseif hp <= maxHealth * CLUTCH_FRACTION then
		stats.clutchKills += 1
	end
	if victimId == record.revengeTarget then
		stats.revengeKills += 1
		record.revengeTarget = nil
	end
	if weapon == "Mine" then
		stats.mineKills += 1
	end
	return multi
end

return CombatRecord
