--!strict
-- How the original's buildings give way to each round and blast, as the port's hit
-- points. In the original a cottage, a Neighborhood house and a watchtower are
-- structures built of parts (crates/core/src/sim/structure.rs, house_structure.rs,
-- tower_structure.rs): a shell breaks the part it strikes and bursts round it, and the
-- building counts as destroyed (levelled) once its roof is down or under 45% of its
-- parts stand, a watchtower once a leg goes. No count of hits decides it there; the
-- port keeps one pool of hit points per cover, so each round or blast takes the share
-- of it that brings the building down in as many of them as the original takes.
--
-- The counts were measured on the original (sloppy-core, every house and watchtower of
-- the Village, the Neighborhood, the Stress Grid and the Scrap Yard): rounds fired level
-- at shell height round all four faces of a house, at a leg of a watchtower; the
-- median count to level it. Mines, fuel drums and a tank blowing up go off a metre from
-- a wall. Rounds landing on a cottage again and again at one spot can fail to level it
-- in the original (they fly through the hole they made), and a single blast beside it
-- only tears the wall it meets; a pool of hit points cannot, so those count as the
-- typical spread of hits does.
--
-- Positions and sizes are metres, as in Layout.

local Config = require(script.Parent.Config)

local Buildings = {}

export type Levelling = {
	Standard: number,
	Spread: number, -- pellets
	Rocket: number,
	Ricochet: number,
	Piercing: number,
	Mine: number,
	Drum: number,
	Death: number, -- a tank blowing up beside it (combat_rules.rs `death_structure_blast`)
}

-- Rounds and blasts to level each kind of building.
Buildings.LEVELLING = {
	-- A cottage (the Village's, the stress levels'). Mines and tank deaths beside one only
	-- tear the wall they meet: alone they never level it there.
	Cottage = {
		Standard = 15,
		Spread = 22,
		Rocket = 3,
		Ricochet = 11,
		Piercing = 22,
		Mine = 23,
		Drum = 5,
		Death = 30,
	} :: Levelling,
	-- A Neighborhood house (a laid-out plan): framed coarser, so it comes down sooner.
	House = {
		Standard = 9,
		Spread = 15,
		Rocket = 5,
		Ricochet = 6,
		Piercing = 14,
		Mine = 19,
		Drum = 7,
		Death = 30,
	} :: Levelling,
	-- A watchtower falls when a leg goes: a leg (strength 90) takes a shell's strike and
	-- its burst; a rocket or an armour-piercing round breaks it outright.
	Tower = {
		Standard = 3,
		Spread = 3,
		Rocket = 1,
		Ricochet = 1,
		Piercing = 1,
		Mine = 2,
		Drum = 2,
		Death = 2,
	} :: Levelling,
}

-- How a blast's pressure on a structure falls off with the gap (m) from it to the
-- building (structure_physics.rs `STRUCTURE_BLAST_REACH`, combat_rules.rs): rockets and
-- mines evenly to nothing at half their blast radius, a drum and a dying tank whole out
-- to a metre and then as the inverse square of the distance. `at` is the gap the counts
-- above were measured at.
type Falloff = { reach: number, core: number?, at: number }
local STRUCTURE_BLAST_REACH = 0.5
local BLAST_WAVE_CORE = 1
local FALLOFF: { [string]: Falloff } = {
	Rocket = { reach = Config.Combat.rocketBlastRadius / Config.M * STRUCTURE_BLAST_REACH, at = 0 },
	Mine = { reach = Config.Mine.blastRadius / Config.M * STRUCTURE_BLAST_REACH, at = 1 },
	Drum = { reach = Config.Combat.drumBlastRadius / Config.M, core = BLAST_WAVE_CORE, at = 1 },
	Death = { reach = 3, core = BLAST_WAVE_CORE, at = 1 },
}

-- The damage the counts were measured with: each weapon's own, a mine's and a drum's.
-- A tank blowing up has no damage of its own here: it always counts as one.
local function reference(weapon: string): number?
	local stats = Config.Weapons[weapon]
	if stats then
		return stats.damage
	elseif weapon == "Mine" then
		return Config.Mine.damage
	elseif weapon == "Drum" then
		return Config.Combat.drumDamage
	end
	return nil
end

-- The kinds the original builds of parts (structure_physics.rs `structural`): a round
-- strikes one of their parts and flies on or bursts there, never glancing off. So are the
-- entries before the Neighborhood's houses.
local STRUCTURAL = { House = true, Tower = true, Timber = true, Cargo = true, Tree = true }

function Buildings.isStructure(def: { kind: string, home: number? }): boolean
	return STRUCTURAL[def.kind] == true or def.home ~= nil
end

-- Whether a cover comes apart wall by wall (HouseCollapse): a house, or the office and
-- entry before one.
function Buildings.isHouse(def: { kind: string, home: number? }): boolean
	return def.kind == "House" or def.home ~= nil
end

-- The levelling counts for a cover, if it is a building.
function Buildings.levelling(def: { kind: string, plan: any? }): Levelling?
	if def.kind == "House" then
		return if def.plan then Buildings.LEVELLING.House else Buildings.LEVELLING.Cottage
	elseif def.kind == "Tower" then
		return Buildings.LEVELLING.Tower
	end
	return nil
end

-- The hit points a round of `weapon` dealing `amount` takes off a building of `hp`, or
-- `amount` itself for any other cover. A stronger round (a veteran's) takes more.
function Buildings.hitDamage(
	def: { kind: string, plan: any?, hp: number },
	weapon: string,
	amount: number
): number
	local counts = Buildings.levelling(def)
	local count = counts and (counts :: any)[weapon]
	local base = reference(weapon)
	if not count or not base then
		return amount
	end
	return def.hp / count * amount / base
end

-- The gap (m) from the point (x, z) to cover `def`'s footprint, turned with it.
function Buildings.gap(
	def: { x: number, z: number, w: number, d: number, turn: number },
	x: number,
	z: number
): number
	local dx, dz = x - def.x, z - def.z
	local cos, sin = math.cos(def.turn), math.sin(def.turn)
	-- Into the box's frame: its w along the turned X (Roblox's turn about +Y).
	local along = dx * cos - dz * sin
	local across = dx * sin + dz * cos
	local outX = math.max(0, math.abs(along) - def.w / 2)
	local outZ = math.max(0, math.abs(across) - def.d / 2)
	return math.sqrt(outX * outX + outZ * outZ)
end

local function share(falloff: Falloff, gap: number): number
	if gap >= falloff.reach then
		return 0
	end
	local core = falloff.core
	if core then
		return (core / math.max(gap, core)) ^ 2
	end
	return 1 - gap / falloff.reach
end

-- The hit points a blast of `weapon` dealing `amount` at (x, z) takes off a building,
-- by its gap to the building: nothing past its reach, the share measured at the
-- calibration gap more when closer. Nil for cover that is not a building (the blast's
-- own falloff decides there).
function Buildings.blastDamage(
	def: {
		kind: string,
		plan: any?,
		hp: number,
		x: number,
		z: number,
		w: number,
		d: number,
		turn: number,
	},
	weapon: string,
	amount: number,
	x: number,
	z: number
): number?
	local counts = Buildings.levelling(def)
	local falloff = FALLOFF[weapon]
	if not counts or not falloff then
		return nil
	end
	local count = (counts :: any)[weapon] :: number
	local base = reference(weapon) or amount
	local scale = share(falloff, Buildings.gap(def, x, z)) / share(falloff, falloff.at)
	return def.hp / count * amount / base * scale
end

-- How far (m) from a building a tank blowing up reaches it.
Buildings.DEATH_REACH = FALLOFF.Death.reach

return Buildings
