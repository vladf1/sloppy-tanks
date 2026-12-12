--!strict
-- Solo Assault (sim/tank_lifecycle.rs and simulation.rs). As in the rest of the
-- port, positions are in studs; spawn scoring and the Rust settings are in metres.
local Config = require(script.Parent.Config)
local Layout = require(script.Parent.Layout)
local Spawn = require(script.Parent.Spawn)

local Solo = {}
local M = Config.M
local rules = Config.Solo
local MIN_CLEARANCE = 4 -- simulation.rs reinforce_solo, metres from any living tank

-- The player starts in the middle Blue lane. The six Red slots, unlike team
-- lanes, are spread evenly south to north regardless of the map scale.
function Solo.spawn(slot: number?, scale: number): Vector3
	if slot == nil then
		local lane = Layout.spawns(1, scale)[3]
		return Vector3.new(lane.X * M, 0, lane.Y * M)
	end
	local span = rules.spawnHalfSpanZ
	local z = -span + (slot % rules.activeEnemies) * (2 * span) / (rules.activeEnemies - 1)
	return Vector3.new(rules.spawnX * M, 0, z * M)
end

function Solo.reinforcement(
	player: Vector3,
	bots: { Vector3 },
	visible: (Vector3, Vector3) -> boolean
): Vector3?
	local best, highest = nil, -math.huge
	local enemies = { player }
	for slot = 0, rules.activeEnemies - 1 do
		local at = Solo.spawn(slot, 1)
		local value = Spawn.score(at, enemies, bots, visible, MIN_CLEARANCE)
		if value > highest then
			best, highest = at, value
		end
	end
	return best
end

-- simulation.rs max_health rounds after applying both the mode and rank.
function Solo.health(base: number, bot: boolean, humanMultiplier: number, rank: number): number
	local level = if bot then rules.enemyHealthMultiplier else humanMultiplier
	return math.round(base * level * rank * 100) / 100
end

-- damage.rs applies Solo to every bot hit, difficulty only against the player.
function Solo.botDamage(amount: number, targetBot: boolean, difficulty: number): number
	return amount * (if targetBot then 1 else difficulty) * rules.enemyDamageMultiplier
end

return Solo
