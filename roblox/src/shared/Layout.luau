--!strict
-- Every level: its authored cover and pickups (generated from crates/core into
-- LevelData), its name, size and rules (extra_levels.rs, stress_test_level.rs,
-- superstress_level.rs), and the team spawn lanes. Positions and sizes are metres here,
-- as in the Rust layouts; the arena builder converts them with Config.M.

local LevelData = require(script.Parent.LevelData)

export type Cover = {
	-- Boundary, Tree, House, Timber, Drum, Tower, Container, Cargo, Concrete, Rock,
	-- Teeth (dragon's teeth) or Hedgehog.
	kind: string,
	x: number,
	z: number,
	w: number,
	d: number,
	h: number,
	hp: number,
	color: Color3,
	turn: number, -- radians about +Y; the box's w runs along its turned X
	bays: number?,
	join: { openMin: boolean, openMax: boolean, post: boolean }?,
	-- A laid-out house's or yard wall's plan (house_layout.rs `HousePlan`).
	plan: { style: number, street: number, angle: number, garage: string }?,
}

export type PickupPlacement = { kind: string, x: number, z: number }

export type LevelRules = {
	teamSize: number, -- tanks a side, players first and bots filling the rest
	humanHealthMultiplier: number, -- players' hulls (the stress levels' near-invulnerability)
	powerUpMultiplier: number, -- timed power-ups last this much longer
	ammoCrateMultiplier: number, -- ammunition crates hold this much more
	rebuildSeconds: number?, -- destroyed cover rises again after this long (Scrap Yard)
	-- The most fallen pieces at once, if not the standard 80 (simulation_rules.rs
	-- MAX_FRAGMENTS); a house falling with too little room lands in coarser pieces.
	debrisBudget: number?,
}

export type MapInfo = {
	id: string,
	name: string,
	extra: boolean, -- an extra level: off the normal rotation
	scale: number, -- the yard's size against the standard arena
	half: number, -- the playable square's half size, metres
	cover: { Cover },
	pickups: { PickupPlacement }, -- already at the map's scale, metres
	rules: LevelRules,
}

local STANDARD_ARENA = 60 -- model_data.rs `ARENA`, metres

local STANDARD_RULES: LevelRules = {
	teamSize = 6,
	humanHealthMultiplier = 1,
	powerUpMultiplier = 1,
	ammoCrateMultiplier = 1,
}

-- The stress levels' 30-tank roster: players get a near-invulnerable hull and every
-- pickup is boosted (stress_test_level.rs). Do not weaken them: they find regressions.
local STRESS_RULES: LevelRules = {
	teamSize = 15,
	humanHealthMultiplier = 10000,
	powerUpMultiplier = 10,
	ammoCrateMultiplier = 10,
}

local function hex(value: number): Color3
	return Color3.fromHex(string.format("%06x", value))
end

local function level(id: string, name: string, extra: boolean, rules: LevelRules): MapInfo
	local data = (LevelData :: any)[id]
	local cover: { Cover } = {}
	for _, entry in data.cover do
		table.insert(cover, {
			kind = entry.kind,
			x = entry.x,
			z = entry.z,
			w = entry.w,
			d = entry.d,
			h = entry.h,
			hp = entry.hp,
			color = hex(entry.color),
			turn = entry.turn or 0,
			bays = entry.bays,
			join = entry.join,
			plan = entry.plan,
		})
	end
	local pickups: { PickupPlacement } = {}
	for _, placement in data.pickups or LevelData.sharedPickups do
		table.insert(pickups, {
			kind = placement.kind,
			x = placement.x * data.scale,
			z = placement.z * data.scale,
		})
	end
	return {
		id = id,
		name = name,
		extra = extra,
		scale = data.scale,
		half = STANDARD_ARENA * data.scale,
		cover = cover,
		pickups = pickups,
		rules = rules,
	}
end

local Layout = {}

Layout.maps = {
	Village = level("Village", "Pine Village", false, STANDARD_RULES),
	Harbor = level("Harbor", "Harbor Havoc", false, STANDARD_RULES),
	Quarry = level("Quarry", "Dusty Dig", false, STANDARD_RULES),
	Neighborhood = level("Neighborhood", "Neighborhood", false, STANDARD_RULES),
	StressTest = level("StressTest", "Stress Grid", true, STRESS_RULES),
	Superstress = level("Superstress", "Scrap Yard", true, {
		teamSize = STRESS_RULES.teamSize,
		humanHealthMultiplier = STRESS_RULES.humanHealthMultiplier,
		powerUpMultiplier = STRESS_RULES.powerUpMultiplier,
		ammoCrateMultiplier = STRESS_RULES.ammoCrateMultiplier,
		rebuildSeconds = 6, -- superstress_level.rs `REBUILD_SECONDS`
		debrisBudget = 240, -- superstress_level.rs `SUPERSTRESS_MAX_FRAGMENTS`
	}),
} :: { [string]: MapInfo }

-- The standard rotation, one map a round. Extra levels join it when the server's
-- `ExtraLevels` attribute is set (see Match), as the original offers them with ?debug.
Layout.order = { "Village", "Harbor", "Quarry", "Neighborhood" }
Layout.extraOrder = { "StressTest", "Superstress" }

-- The five team spawn lanes (arena.rs `spawn_positions`), Blue on the west and Red on
-- the east, at the map's scale.
function Layout.spawns(team: number, scale: number?): { Vector2 }
	local s = scale or 1
	local result = {}
	for _, z in { -46, -23, 0, 23, 46 } do
		if team == 1 then
			table.insert(result, Vector2.new(-53 * s, z * s))
		else
			table.insert(result, Vector2.new(53 * s, -z * s))
		end
	end
	return result
end

return Layout
