--!strict
-- What Battle Setup offers, as display data keyed by the Roblox ids: the map cards, the
-- battle formats and the difficulties (crates/web/src/catalog.rs `MAP_CARDS`,
-- `BATTLE_FORMATS`, `DIFFICULTY_OPTIONS`). Map names and rosters stay in Layout, the
-- difficulty's numbers in Config; this adds only the words and colours around them.
-- The server validates the host's picks against these tables too.

local Catalog = {}

export type MapCard = {
	-- The card's line, and a shorter one for the extra levels' narrower cards.
	description: string,
	shortDescription: string?,
	-- The colour the card is washed in.
	tint: number,
}

Catalog.MAP_CARDS = {
	Village = { description = "Quiet lanes. Loud tanks.", tint = 0x2f7d4f },
	Harbor = { description = "Salt air. Hot steel.", tint = 0x2c6fa8 },
	Quarry = { description = "Open pits. Dig a shortcut.", tint = 0xa8733a },
	Neighborhood = { description = "Cul-de-sacs. Clay roofs.", tint = 0xc0794a },
	StressTest = {
		description = "30 tanks · 83 destructibles · cottages fall, barriers stand",
		shortDescription = "30 tanks · 83 destructibles",
		tint = 0x6a5ea8,
	},
	Superstress = {
		description = "Compact yard · 30 tanks · cover rebuilds and debris lingers",
		shortDescription = "Compact yard · cover rebuilds",
		tint = 0x8a5a44,
	},
} :: { [string]: MapCard }

export type BattleFormat = { id: string, name: string, detail: string }

-- Team Battle's line is the room's own (its roster and score limit), filled in by the
-- sheet. Solo Assault is not ported: its card shows, out of play, with this line.
Catalog.BATTLE_FORMATS = {
	{ id = "Team", name = "Team Battle", detail = "%d vs %d · Respawns · First to %d" },
	{ id = "Solo", name = "Solo Assault", detail = "Survive endless enemies" },
} :: { BattleFormat }
Catalog.SOLO_UNAVAILABLE = "Not in Roblox rooms yet · coming soon"

export type DifficultyOption = { id: string, name: string, detail: string }

-- In the order Battle Setup lists them; `id` keys Config.Difficulty.
Catalog.DIFFICULTY_OPTIONS = {
	{
		id = "Easy",
		name = "Easy",
		detail = "Slower, less accurate bots · you take 10% less damage",
	},
	{
		id = "Normal",
		name = "Normal",
		detail = "Bots aim well and react fast · the intended fight",
	},
	{
		id = "Hard",
		name = "Hard",
		detail = "Sharp, fast-reloading bots · you take 15% more damage",
	},
} :: { DifficultyOption }

function Catalog.difficulty(id: string): DifficultyOption?
	for _, option in Catalog.DIFFICULTY_OPTIONS do
		if option.id == id then
			return option
		end
	end
	return nil
end

-- The sound volume Settings starts at and marks on its slider, and the step the slider
-- moves in (catalog.rs `DEFAULT_VOLUME`, `SLIDER_STEP`).
Catalog.DEFAULT_VOLUME = 0.6
Catalog.SLIDER_STEP = 0.05

return Catalog
