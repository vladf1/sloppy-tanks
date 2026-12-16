--!strict
-- Every level: its authored cover and pickups (LevelData), its name and rules
-- (map_options.rs, extra_levels.rs, stress_test_level.rs, superstress_level.rs) and the
-- team spawn lanes (GameData), all generated from crates/core. Positions and sizes are
-- metres here, as in the Rust layouts; the arena builder converts them with Config.M.

local GameData = require(script.Parent.GameData)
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
	ramRadius: number?, -- ramming.rs ThinShape radius for a sapling or narrow post
	bays: number?,
	join: { openMin: boolean, openMax: boolean, post: boolean }?,
	-- A laid-out house's or yard wall's plan (house_layout.rs `HousePlan`).
	plan: { style: number, street: number, angle: number, garage: string }?,
	-- A timber wall's members as its structure numbers them (timber_layout.rs
	-- `timber_parts`): beams bottom up, then posts, then their stumps.
	members: { TimberMember }?,
}

-- One member of a timber wall: "Beam", "Post" or "Stump", its box (w along its grain,
-- h up, d through) centred at (x, y, z) from the wall's ground centre, turned `yaw`.
export type TimberMember = {
	kind: string,
	x: number,
	y: number,
	z: number,
	w: number,
	h: number,
	d: number,
	yaw: number,
	-- A post's or stump's model torn apart, in Meshes/Timber.
	torn: string?,
}

export type PickupPlacement = { kind: string, x: number, z: number }

export type LevelRules = {
	teamSize: number, -- tanks a side, players first and bots filling the rest
	humanHealthMultiplier: number, -- players' hulls (the stress levels' near-invulnerability)
	powerUpMultiplier: number, -- timed power-ups last this much longer
	ammoCrateMultiplier: number, -- ammunition crates hold this much more
	rebuildSeconds: number?, -- destroyed cover rises again after this long (Scrap Yard)
	-- The most fallen pieces at once (simulation_rules.rs MAX_FRAGMENTS, or the level's
	-- own); a house falling with too little room lands in coarser pieces.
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

local STANDARD_ARENA = GameData.arenaHalf -- model_data.rs `ARENA`, metres

-- The rules a room plays the level with (the standard rules merged with the level's
-- own). The stress levels' near-invulnerable players and boosted pickups find
-- regressions: weaken them in the Rust game, if ever, not here.
local function rules(id: string): LevelRules
	local data = GameData.maps[id]
	return {
		teamSize = data.teamSize,
		humanHealthMultiplier = data.humanHealthMultiplier,
		powerUpMultiplier = data.powerUpMultiplier,
		ammoCrateMultiplier = data.ammoCrateMultiplier,
		rebuildSeconds = data.rebuildSeconds,
		debrisBudget = data.debrisBudget,
	}
end

local function hex(value: number): Color3
	return Color3.fromHex(string.format("%06x", value))
end

-- LevelData writes a wall's members as rows ({ kind, x, y, z, w, h, d, yaw, torn? }),
-- one table for every wall laid out alike; each becomes members once.
local timberMembers: { [any]: { TimberMember } } = {}
local function members(rows: { { any } }?): { TimberMember }?
	if not rows then
		return nil
	end
	local found = timberMembers[rows]
	if not found then
		found = {}
		for _, row in rows do
			table.insert(found, {
				kind = row[1],
				x = row[2],
				y = row[3],
				z = row[4],
				w = row[5],
				h = row[6],
				d = row[7],
				yaw = row[8],
				torn = row[9],
			})
		end
		timberMembers[rows] = found
	end
	return found
end

local function level(id: string): MapInfo
	local data = (LevelData :: any)[id]
	local option = GameData.maps[id]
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
			ramRadius = entry.ramRadius,
			join = entry.join,
			plan = entry.plan,
			members = members(entry.members),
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
		name = option.name,
		extra = option.extra,
		scale = data.scale,
		half = STANDARD_ARENA * data.scale,
		cover = cover,
		pickups = pickups,
		rules = rules(id),
	}
end

local Layout = {}

Layout.maps = {} :: { [string]: MapInfo }
for _, id in GameData.mapOrder do
	Layout.maps[id] = level(id)
end

-- The standard rotation, one map a round, in ballot order. Extra levels join it
-- when the server's `ExtraLevels` attribute is set (see Match), as the original offers
-- them with ?debug.
Layout.order = {}
Layout.extraOrder = {}
for _, id in GameData.mapOrder do
	table.insert(if GameData.maps[id].extra then Layout.extraOrder else Layout.order, id)
end

-- A corner is a separate cover supporting the open ends of two perpendicular
-- walls. Match their authored faces, allowing the 4 cm joint clearance and
-- rounding in LevelData (timber_layout.rs).
local JOINT_GAP = 0.05
function Layout.cornerSupports(post: Cover, wall: Cover): boolean
	local join = wall.join
	if not post.join or not post.join.post or not join or join.post then
		return false
	end
	local alongX = wall.w > wall.d
	local dx, dz = post.x - wall.x, post.z - wall.z
	local along, across = if alongX then dx else dz, if alongX then dz else dx
	local reach = if alongX then (wall.w + post.w) / 2 else (wall.d + post.d) / 2
	local open = if along < 0 then join.openMin else join.openMax
	return open and math.abs(across) < JOINT_GAP and math.abs(math.abs(along) - reach) <= JOINT_GAP
end

-- The five team spawn lanes (arena.rs `spawn_positions`), Blue on the west and Red on
-- the east, at the map's scale.
function Layout.spawns(team: number, scale: number?): { Vector2 }
	local s = scale or 1
	local result = {}
	for _, lane in GameData.spawns[team] do
		table.insert(result, Vector2.new(lane.x * s, lane.z * s))
	end
	return result
end

return Layout
