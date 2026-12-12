--!strict
-- The opening formation and subsequent lane choices. Positions are in studs
-- and scoring is in metres, as in simulation.rs spawn_score.
local Config = require(script.Parent.Config)
local Layout = require(script.Parent.Layout)
local Spawn = {}
local M = Config.M
local scoring = Config.Solo.spawnScoring

-- tank_lifecycle.rs add_tank. Each later row starts three metres farther
-- infield, independently of map scale. Slot zero belongs to the first player.
function Spawn.opening(team: number, slot: number, scale: number): Vector3
	local lanes = Layout.spawns(team, scale)
	local lane = lanes[slot % #lanes + 1]
	local offset = (slot // #lanes) * 3
	return Vector3.new(lane.X + (if team == 1 then offset else -offset), 0, lane.Y) * M
end

local function distance(a: Vector3, b: Vector3): number
	local x, z = a.X - b.X, a.Z - b.Z
	return math.sqrt(x * x + z * z) / M
end

-- Only Solo reinforcements wait when every lane is crowded.
function Spawn.score(
	at: Vector3,
	enemies: { Vector3 },
	allies: { Vector3 },
	visible: (Vector3, Vector3) -> boolean,
	minimumClearance: number?
): number
	local score = scoring.maximumEnemyDistance
	for _, enemy in enemies do
		local d = distance(at, enemy)
		if minimumClearance and d <= minimumClearance then
			return -math.huge
		end
		if visible(at, enemy) then
			d -= scoring.visibleEnemyPenalty
		end
		score = math.min(score, d)
	end
	for _, ally in allies do
		local d = distance(at, ally)
		if minimumClearance and d <= minimumClearance then
			return -math.huge
		end
		score -= math.max(0, scoring.allyClearance - d) * scoring.allyProximityPenalty
	end
	return score
end

return Spawn
