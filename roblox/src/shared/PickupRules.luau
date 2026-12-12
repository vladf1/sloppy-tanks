--!strict
-- Crate eligibility, simultaneous contacts and the signal over a returning supply.
local Config = require(script.Parent.Config)
local PickupRules = {}

type Seat = { team: number, isBot: boolean, brain: { slot: number }? }
type Inventory = { hp: number, vehicle: string, ammo: { [string]: number } }

-- simulation.rs checks tanks in seat order, not the order the server happened
-- to create them. In Team, humans occupy the slots left by fill bots (including
-- mid-round replacements). A temporarily dead tank keeps its place in the order.
-- Solo already seats its player first and reuses the same six enemies.
function PickupRules.seatOrder(tanks: { Seat }, solo: boolean, order: { number }): number
	table.clear(order)
	if solo then
		for i = 1, #tanks do
			order[i] = i
		end
		return #tanks
	end
	local last = 0
	for i, tank in tanks do
		if tank.isBot and tank.brain then
			local seat = 2 * tank.brain.slot + tank.team
			order[seat] = i
			last = math.max(last, seat)
		end
	end
	for i, tank in tanks do
		if not tank.isBot or not tank.brain then
			local seat = tank.team
			while order[seat] do
				seat += 2
			end
			order[seat] = i
			last = math.max(last, seat)
		end
	end
	return last
end

-- pickups.rs collect_pickup and ammunition.rs can_collect_ammo. Repair
-- compares actual HP, even when the rounded HUD already reads full.
function PickupRules.canCollect(
	tank: Inventory,
	kind: string,
	maxHealth: number,
	multiplier: number
): boolean
	if kind == "Repair" then
		return tank.hp < maxHealth
	end
	local ammo = Config.Pickups[kind].ammo
	if not ammo then
		return true
	end
	return tank.vehicle ~= "Humvee"
		and (tank.ammo[ammo] or 0) < Config.Weapons[ammo].carryLimit * multiplier
end

-- render/effects/pickups.rs supply_turn. Cosmetic variation must never
-- consume the bots' random stream.
local SUPPLY_TURN = 0.12
function PickupRules.turn(id: number): number
	local hash = math.abs(math.sin((id + 0.5) * 12.9898 + 78.233) * 43758.5453) % 1
	return (hash - 0.5) * 2 * SUPPLY_TURN
end

-- render/effects/pickups.rs FIZZLE_FROM and FIZZLE. An empty drop goes
-- dark briefly, then smoulders more strongly as its load approaches.
local FIZZLE_FROM = 0.06
function PickupRules.signal(progress: number): number
	if progress < FIZZLE_FROM then
		return 0
	end
	if progress >= 1 then
		return 1
	end
	local t = (progress - FIZZLE_FROM) / (1 - FIZZLE_FROM)
	return 0.35 + (0.9 - 0.35) * t * t * (3 - 2 * t)
end

return PickupRules
