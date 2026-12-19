--!strict
-- The battle sheet: the original's pause menu (crates/desktop/src/ui/menus.rs `pause`,
-- its facts from crates/web/src/battle_report.rs `pause_report`) on its armour plate:
-- the mode and map over the title, the score on the two team plates, where the battle
-- stands, tabs for facts, live Team players and controls, and
-- END BATTLE, RESUME and SETTINGS.
--
-- Shared battles keep running under BATTLE LIVE. A private Solo Assault waits while
-- PAUSED, including visits to Settings and the confirmation before ending early.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Config = require(Shared:WaitForChild("Config"))

local Controls = require(script.Parent.Controls)
local FirstPerson = require(script.Parent.FirstPerson)
local HudBackdrop = require(script.Parent.HudBackdrop)
local HudKit = require(script.Parent.HudKit)
local HudRoster = require(script.Parent.HudRoster)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudBattle = {}

-- The dialog (`pause`: 780 wide, padding 42 at the sides, 34 over and 36 under), the
-- eyebrow and title lines (`EYEBROW_LINE`, `TITLE_LINE`), the corner X, the tabs, the
-- panes' shared height, the fact rows and padding (`FACT_ROW`, `FACT_PADDING`) and the
-- actions (`END_BATTLE_MARGIN`, `END_BATTLE_HAIRLINE`).
local WIDTH = 780
local PHONE_WIDTH = 420
local PHONE_PADDING = 22
local PHONE_MARGIN = 8
local PHONE_BUTTON_HEIGHT = 64
local SHORT_BUTTON_HEIGHT = 100
local SHORT_HEIGHT = 440
local TALL_HEIGHT = 660
local TALLY_HEIGHT = 72
local PADDING = { 42, 34, 36 }
local EYEBROW_LINE = 22
local TITLE_LINE = 58
local CLOSE_SIZE = 32
local CLOSE_INSET = 12
local TAB_HEIGHT = 38
local PANE_HEIGHT = 216
local FACT_COLUMNS = 3
local FACT_ROW = 107.5
local FACT_PADDING = { 14, 16, 12 }
local BUTTON_HEIGHT = 48
local END_WIDTH = 160
local END_BATTLE_MARGIN = 22
local END_BATTLE_HAIRLINE = 12
local ACTION_GAP = 10
-- The score plates (`score_plates`): the room between them, how far each outer side
-- slants, their height, and the gold glow under the viewer's rim (`YOURS_GLOW`).
local SCORE_COLON = 18
local PLATE_SLANT = 10
local PLATE_HEIGHT = 54
local YOURS_GLOW = {
	{ 3, 0.225 },
	{ 5, 0.177 },
	{ 8, 0.113 },
	{ 11, 0.065 },
	{ 14, 0.033 },
	{ 18, 0.011 },
	{ 22, 0 },
}
local DIALOG_MARGIN = 24
-- How often the open sheet follows the round: the clock reads in whole seconds.
local REFRESH_SECONDS = 0.25

-- The controls card's lines (catalog.rs `KEYBOARD_CONTROLS`) as Roblox plays them
-- (Controls.luau): Esc belongs to Roblox, so the last line, the original's Pause, is
-- this sheet's own key.
local CONTROL_LINES = {
	{ "Drive", { "W", "A", "S", "D" }, "" },
	{ "Aim", { "Mouse" }, "" },
	{ "Fire", { "Left click", "Space" }, "hold" },
	{ "Drop mine", { "Right click", "F" }, "" },
	{ "Ammo", { "Q", "E", "1–5" }, "" },
	{ "Zoom", { "Shift", "Wheel" }, "" },
	{ "Change tank", { "T" }, "team only" },
	{ "Battle menu", { "P" }, "" },
}
local GAMEPAD_LINES = {
	{ "Drive", { "Left stick" }, "" },
	{ "Aim / turn", { "Right stick" }, "" },
	{ "Fire", { "R2" }, "hold" },
	{ "Drop mine", { "L2" }, "" },
	{ "Ammo", { "L1", "R1" }, "" },
	{ "Battle menu", { "Y" }, "" },
}
local TOUCH_LINES = {
	{ "Drive", { "Left stick" }, "" },
	{ "Aim and fire", { "Tap the arena" }, "" },
	{ "Aim a shot", { "Drag FIRE, then lift" }, "" },
	{ "Cancel shot", { "Slide FIRE to center" }, "" },
	{ "Drop mine", { "Mine button" }, "" },
	{ "Ammo", { "Tap ammo icon" }, "" },
	{ "View / zoom", { "Eye button / − or +" }, "" },
}
local COCKPIT_LINES = {
	{ "Drive", { "Left stick up or down" }, "" },
	{ "Turn", { "Left stick sideways" }, "" },
	{ "Shoot ahead", { "Hold FIRE" }, "" },
	{ "Turn and fire", { "Slide FIRE sideways" }, "" },
	{ "Drop mine", { "Mine button" }, "" },
	{ "Ammo", { "Tap ammo icon" }, "" },
	{ "Top-down", { "Eye button" }, "" },
}
local TIP = "Crates refill special ammo. Standard shells never run out."

export type Actions = {
	pause: ((boolean) -> ())?,
	-- END BATTLE: the solo report or the shared battle’s tank picker.
	endBattle: () -> (),
	openSolo: () -> (),
	-- SETTINGS: opens Settings and calls `onClosed` when it closes.
	settings: (onClosed: () -> ()) -> (),
}

export type Battle = {
	frame: Frame,
	open: () -> (),
	close: () -> (),
	toggle: () -> (),
	isOpen: () -> boolean,
}

-- What the round says, read from the match state and the viewer's tank ----------------

type Tally = HudRoster.Tally

-- The viewer's tank on the field, if it lives.
local function ownTank(): Model?
	local folder = workspace:FindFirstChild("Tanks")
	if not folder then
		return nil
	end
	for _, model in folder:GetChildren() do
		if
			model:IsA("Model")
			and model:GetAttribute("OwnerUserId") == player.UserId
			and not model:GetAttribute("Wreck")
		then
			return model
		end
	end
	return nil
end

local function ownTeam(own: Model?, mine: Tally?): number
	local team = own and own:GetAttribute("Team")
	if type(team) == "number" then
		return team
	end
	if mine then
		return mine.team
	end
	if player.Team then
		for index, info in Config.Teams do
			if string.upper(player.Team.Name) == info.name then
				return index
			end
		end
	end
	return 1
end

-- 1st, 2nd, 3rd, 4th … 11th, 12th, 13th, 21st (`ordinal`, in lower case as the fact).
local function ordinal(value: number): string
	local suffix = "th"
	if not (value % 100 >= 11 and value % 100 <= 13) then
		suffix = ({ "st", "nd", "rd" })[value % 10] or "th"
	end
	return tostring(value) .. suffix
end

-- "1 kill", "3 kills" (`count_line`).
local function countLine(count: number, noun: string): string
	return string.format("%d %s%s", count, noun, if count == 1 then "" else "s")
end

-- "BLUE" as a sentence says it: "Blue team" (`team_label`).
local function teamLabel(team: number): string
	local name = Config.Teams[team].name
	return string.upper(string.sub(name, 1, 1)) .. string.lower(string.sub(name, 2)) .. " team"
end

-- `m:ss`; negative times read 0:00 (`duration`).
local function duration(seconds: number): string
	local whole = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", whole // 60, whole % 60)
end

type Standing = { text: string, tone: "level" | "ahead" | "behind" }

-- Who leads, in words, and how many kills the viewer's team still needs (`pause_standing`,
-- `standing_line`): none in overtime, where the next kill decides.
local function standing(
	scores: { number },
	team: number,
	limit: number,
	overtime: boolean
): Standing
	local text: string
	local tone: "level" | "ahead" | "behind"
	if scores[1] == scores[2] then
		text = string.format("Level at %d each", scores[1])
		tone = "level"
	else
		local leader = if scores[1] > scores[2] then 1 else 2
		local side = if leader == team then "Your team" else teamLabel(leader)
		text = string.format("%s leads by %d", side, math.abs(scores[1] - scores[2]))
		tone = if leader == team then "ahead" else "behind"
	end
	if limit > 0 and not overtime then
		text ..= " · " .. countLine(math.max(0, limit - scores[team]), "kill") .. " to win"
	end
	return { text = text, tone = tone }
end

type Fact = { label: string, value: string, note: string }

type Report = {
	eyebrow: string,
	scores: { number },
	team: number,
	standing: Standing,
	kills: number,
	survived: string,
	facts: { Fact },
}

-- The sheet's words for the round now (`pause_report`).
local function report(match: Instance, compact: boolean, list: { Tally }): Report
	local solo = match:GetAttribute("Solo") == true
	local own = ownTank()
	local mine: Tally? = nil
	for _, tally in list do
		if tally.userId == player.UserId then
			mine = tally
		end
	end
	local team = ownTeam(own, mine)
	local scores = { match:GetAttribute("Score1") or 0, match:GetAttribute("Score2") or 0 }
	local limit = match:GetAttribute("ScoreLimit") or 0
	local overtime = match:GetAttribute("Overtime") == true
	local phase = match:GetAttribute("Phase")
	local timeLeft = match:GetAttribute("TimeLeft") or 0
	local clock = if phase ~= "playing"
		then "Round over"
		elseif overtime then if compact then "Overtime" else "Overtime · next kill wins"
		else duration(timeLeft) .. " left"
	local difficulty = Catalog.difficulty(match:GetAttribute("Difficulty") or "")
	local vehicleId = own and own:GetAttribute("Vehicle")
	local vehicle = if type(vehicleId) == "string" then Config.Vehicles[vehicleId] else nil
	local stats = player:FindFirstChild("leaderstats")
	local kills = if solo
		then match:GetAttribute("Kills") or (mine and mine.kills) or 0
		elseif stats and stats:FindFirstChild("Kills") then (stats :: any).Kills.Value
		else 0
	local deaths = if stats and stats:FindFirstChild("Deaths")
		then (stats :: any).Deaths.Value
		else 0
	-- The viewer's place on their own team by kills, then fewest wrecks (`team_place`).
	local rank = "—"
	if mine and not solo then
		local side = {}
		for _, tally in list do
			if tally.team == mine.team then
				table.insert(side, tally)
			end
		end
		table.sort(side, function(a: Tally, b: Tally): boolean
			if a.kills ~= b.kills then
				return a.kills > b.kills
			elseif a.deaths ~= b.deaths then
				return a.deaths < b.deaths
			end
			return a.id < b.id
		end)
		for place, tally in side do
			if tally == mine then
				rank = string.format("%s of %d", ordinal(place), #side)
			end
		end
	end
	return {
		eyebrow = (if solo then "SOLO ASSAULT · " else "TEAM BATTLE · ")
			.. string.upper(match:GetAttribute("MapName") or ""),
		kills = kills,
		survived = duration(math.floor(Config.Solo.time - timeLeft)),
		scores = scores,
		team = team,
		standing = if solo
			then { text = "The battle waits until you resume.", tone = "level" }
			else standing(scores, team, limit, overtime),
		facts = {
			if solo
				then { label = "Objective", value = "Survive", note = "One life" }
				else {
					label = "Objective",
					value = string.format("First to %d", limit),
					note = "",
				},
			{ label = "Clock", value = clock, note = "" },
			{
				label = "Difficulty",
				value = if difficulty then difficulty.name else "Normal",
				note = "",
			},
			{
				label = "Your tank",
				value = if vehicle then string.upper(vehicle.name) else "—",
				note = if own then tostring(own:GetAttribute("Rank") or "Rookie") else "",
			},
			{
				label = "Kills / deaths",
				value = string.format("%d / %d", kills, deaths),
				note = "this battle",
			},
			if solo
				then {
					label = "Bots",
					value = tostring(match:GetAttribute("Enemies") or 0),
					note = "active",
				}
				else { label = "Team rank", value = rank, note = "by kills" },
		},
	}
end

-- Drawing ------------------------------------------------------------------------------

-- A text setter that skips a text already shown: spaced type rebuilds its letters.
local function changes(set: (string) -> ()): (string) -> ()
	local shown: string? = nil
	return function(text: string)
		if text ~= shown then
			shown = text
			set(text)
		end
	end
end

local TONES = {
	level = hex(0xa9c0d8),
	ahead = hex(0x5fe39a),
	behind = hex(0xff4d5e),
}

-- The score on two team plates (`score_plates`), the viewer's side rimmed in gold and
-- saying YOU, anchored by its right edge's middle at `rightCenter`. Measures its text,
-- so it yields the first time.
local function scorePlates(
	parent: Instance,
	rightCenter: Vector2,
	scores: { number },
	team: number
): Frame
	local names = { Config.Teams[1].name, Config.Teams[2].name }
	local function label(index: number): string
		return names[index] .. (if index == team then " · YOU" else "")
	end
	local widths = {}
	for index = 1, 2 do
		local score = Parts.textWidth(tostring(scores[index]), HudKit.DISPLAY, 34)
		local text = label(index)
		local name = Parts.textWidth(text, HudKit.BOLD, 11) + 1.6 * utf8.len(text)
		widths[index] = math.max(score, name, 30) + 28 + 10
	end
	local total = widths[1] + SCORE_COLON + widths[2]
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(rightCenter.X - total, rightCenter.Y - PLATE_HEIGHT / 2),
		Size = UDim2.fromOffset(total, PLATE_HEIGHT),
		Parent = parent,
	})
	for index = 1, 2 do
		local x = if index == 1 then 0 else widths[1] + SCORE_COLON
		local width = widths[index]
		-- Blue leans in at its left, red at its right, so each plate's gradient, gloss,
		-- and the viewer's rim and glow follow the slant.
		local function plate(gradient: UIGradient): CanvasGroup
			local group = HudKit.shapeGroup(holder, Vector2.new(width, PLATE_HEIGHT), gradient)
			group.Position = UDim2.fromOffset(x, 0)
			HudKit.trapezoid(
				group,
				width,
				PLATE_HEIGHT,
				if index == 1 then -PLATE_SLANT else 0,
				if index == 2 then PLATE_SLANT else 0
			)
			return group
		end
		local light, deep = hex(0x2f8ff2), hex(0x1252b0)
		if index == 2 then
			light, deep = hex(0xff5367), hex(0xb01b33)
		end
		plate(HudKit.vgradient({ { 0, light }, { 1, deep } }))
		-- The glossy top half (`#ffffff33` to clear at 50%).
		plate(HudKit.vgradient({ { 0, HudKit.WHITE } }, { { 0, 0.2 }, { 0.5, 0 } }))
		if index == team then
			-- The gold rim, then its soft glow band by band down the fall-off.
			local alphas = { { 0, 1 }, { 3 / PLATE_HEIGHT - 0.001, 1 } }
			for _, step in YOURS_GLOW do
				table.insert(alphas, { step[1] / PLATE_HEIGHT, step[2] })
			end
			plate(HudKit.vgradient({ { 0, HudKit.GOLD } }, alphas))
		end
		local center = x + width / 2 + (if index == 1 then 5 else -5)
		HudKit.shadowed({
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(center, 22),
			Size = UDim2.fromOffset(width, 40),
			FontFace = HudKit.DISPLAY,
			TextSize = 34,
			TextColor3 = HudKit.WHITE,
			Text = tostring(scores[index]),
			Parent = holder,
		})
		local name, setName = Parts.letters(holder, HudKit.BOLD, 11, HudKit.WHITE, 1.6, 14)
		name.AnchorPoint = Vector2.new(0.5, 0.5)
		name.Position = UDim2.fromOffset(center, 45)
		setName(label(index))
		for _, letter in name:GetChildren() do
			if letter:IsA("TextLabel") then
				if letter.LayoutOrder > #names[index] then
					letter.TextColor3 = HudKit.GOLD_HOT
				else
					letter.TextTransparency = 0.2
				end
			end
		end
	end
	HudKit.label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(widths[1] + SCORE_COLON / 2, PLATE_HEIGHT / 2),
		Size = UDim2.fromOffset(SCORE_COLON, 40),
		FontFace = HudKit.DISPLAY,
		TextSize = 30,
		TextColor3 = hex(0x6f88a3),
		Text = ":",
		Parent = holder,
	})
	return holder
end
HudBattle.scorePlates = scorePlates

type FactCell = { caption: (string) -> (), value: TextLabel, note: (string) -> () }

-- The grid of facts (`facts`): 3 columns of caption, value and an optional qualifier on
-- one lighter ground, the cells a point apart, the grid's outer corners rounded.
local function factGrid(
	parent: Instance,
	origin: Vector2,
	width: number,
	count: number
): { FactCell }
	local narrow = width < PHONE_WIDTH
	local rows = math.ceil(count / FACT_COLUMNS)
	local cellWidth = (width - (FACT_COLUMNS - 1)) / FACT_COLUMNS
	local top, side = FACT_PADDING[1], if narrow then 5 else FACT_PADDING[2]
	local grid = HudKit.rect(
		parent,
		origin.X,
		origin.Y,
		width,
		rows * (FACT_ROW + 1) - 1,
		hex(0x9fd0ff),
		0.08,
		12
	)
	-- The cells' group rounds the grid's corners; each cell is square inside it.
	local clip = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = grid,
	}, { HudKit.corner(12) })
	local cells: { FactCell } = {}
	for index = 1, count do
		local column = (index - 1) % FACT_COLUMNS
		local row = (index - 1) // FACT_COLUMNS
		local cell = HudKit.rect(
			clip,
			column * (cellWidth + 1),
			row * (FACT_ROW + 1),
			cellWidth,
			FACT_ROW,
			hex(0x060f1f),
			0.9
		)
		local caption, setCaption = Parts.letters(
			cell,
			HudKit.BOLD,
			if narrow then 11 else 12,
			hex(0xa9c6dc),
			if narrow then 0.4 else 1.4,
			14.4
		)
		caption.AnchorPoint = Vector2.new(0.5, 0)
		caption.Position = UDim2.fromOffset(cellWidth / 2, top)
		local value = HudKit.label({
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromOffset(cellWidth / 2, top + 14.4 + 7),
			Size = UDim2.fromOffset(cellWidth - 2 * side, 40),
			FontFace = HudKit.DISPLAY,
			TextSize = 28,
			TextColor3 = HudKit.WHITE,
			TextWrapped = true,
			Parent = cell,
		})
		local note, setNote = Parts.letters(cell, HudKit.BOLD, 12, hex(0xa9c6dc), 1, 14.4)
		note.AnchorPoint = Vector2.new(0.5, 0)
		note.Position = UDim2.fromOffset(cellWidth / 2, top + 14.4 + 7 + 40 + 3)
		cells[index] = { caption = changes(setCaption), value = value, note = changes(setNote) }
	end
	return cells
end

-- The controls card (`controls_card`, two columns): each action, its keys and a note
-- over a faint hairline, then the TIP chip and its line. Measures the keys, so it yields.
local function controlsCard(
	parent: Instance,
	origin: Vector2,
	width: number,
	lines: typeof(CONTROL_LINES)
)
	local narrow = width < PHONE_WIDTH
	local columns = if narrow then 1 else 2
	local line = if narrow then (if #lines <= 6 then 26 else 20) else 40
	local padX, padY = 18, 10
	local gap = 26
	local columnWidth = (width - 2 * padX - gap * (columns - 1)) / columns
	local rows = math.ceil(#lines / columns)
	local height = padY + rows * line + 12 + 23 + 12
	local well = HudKit.rect(parent, origin.X, origin.Y, width, height, hex(0x050d1c), 0.8, 12)
	for index, entry in lines do
		local left = padX + ((index - 1) % columns) * (columnWidth + gap)
		local y = padY + ((index - 1) // columns) * line + line / 2
		HudKit.rect(well, left, y + line / 2, columnWidth, 1, hex(0x9fd0ff), 0.07)
		HudKit.label({
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.fromOffset(left, y),
			Size = UDim2.fromOffset(104, 18),
			TextSize = 13,
			TextColor3 = hex(0xd6e6f5),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = entry[1],
			Parent = well,
		})
		local x = left + 106
		for _, key in entry[2] do
			local keyWidth = math.max(24, Parts.textWidth(key, HudKit.BOLD, 12) + 16)
			HudKit.keyCap(
				well,
				Vector2.new(x + keyWidth / 2, y),
				key,
				12,
				keyWidth,
				if narrow then line - 4 else nil
			)
			x += keyWidth + 4
		end
		if entry[3] ~= "" then
			local room = HudKit.clip(
				well,
				x + 6,
				y - line / 2,
				math.max(0, left + columnWidth - x - 6),
				line
			)
			HudKit.label({
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.fromOffset(0, line / 2),
				Size = UDim2.fromOffset(200, 16),
				FontFace = HudKit.REGULAR,
				TextSize = 11.5,
				TextColor3 = hex(0x8eaac4),
				TextXAlignment = Enum.TextXAlignment.Left,
				Text = entry[3],
				Parent = room,
			})
		end
	end
	local tipY = padY + rows * line + 12 + 11.5
	local chip = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(padX, tipY - 11.5),
		Size = UDim2.fromOffset(35, 23),
		Parent = well,
	}, { HudKit.corner(4), HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } }) })
	local _, setTip = Parts.spacedText(chip, HudKit.BOLD, 12, hex(0x1a2233), 1.5)
	setTip("TIP")
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(padX + 35 + 10, tipY),
		Size = UDim2.fromOffset(width - padX * 2 - 45, 16),
		FontFace = HudKit.REGULAR,
		TextSize = 12.5,
		TextColor3 = hex(0xc4dbee),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = if narrow then "Crates refill ammo. Standard is unlimited." else TIP,
		Parent = well,
	})
	return well
end

-- Dialog tabs with a gold underline on the chosen one (`tabs`). Returns a function that
-- marks the chosen one; `onPick` hears clicks.
local function tabs(
	parent: Instance,
	origin: Vector2,
	width: number,
	height: number,
	labels: { string },
	onPick: (number) -> ()
): ((number) -> (), { TextButton })
	HudKit.rect(parent, origin.X, origin.Y + height, width, 1, hex(0x9fd0ff), 0.14)
	local row = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(origin.X, origin.Y),
		Size = UDim2.fromOffset(width, height),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	type Tab = { wash: Frame, underline: Frame, hover: Frame, letters: Frame }
	local views: { Tab } = {}
	local buttons: { TextButton } = {}
	local chosen = 1
	local function paint(index: number, hovered: boolean)
		local view = views[index]
		local selected = index == chosen
		view.wash.Visible = selected
		view.underline.Visible = selected
		view.hover.Visible = hovered and not selected
		for _, letter in view.letters:GetChildren() do
			if letter:IsA("TextLabel") then
				letter.TextColor3 = if selected or hovered then HudKit.WHITE else hex(0xd3e2f0)
			end
		end
	end
	for index, text in labels do
		local spacing = 1.6 * (utf8.len(text) - 1) + 32
		local tab = create("TextButton", {
			Name = text,
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			LayoutOrder = index,
			-- About its width until the measure (which yields) comes back.
			Size = UDim2.fromOffset(#text * 13.5 * 0.62 + spacing, height),
			Text = "",
			Parent = row,
		})
		task.spawn(function()
			local measured = Parts.textWidth(text, HudKit.BOLD, 13.5)
			tab.Size = UDim2.fromOffset(math.max(height, measured + spacing), height)
		end)
		-- White under the gradient, which carries the colour: a UIGradient multiplies
		-- the frame's own colour, so gold under gold would draw gold squared.
		local wash = create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Size = UDim2.fromScale(1, 1),
			Parent = tab,
		}, { HudKit.vgradient({ { 0, HudKit.GOLD } }, { { 0, 0 }, { 0.2, 0 }, { 1, 0.15 } }) })
		local underline = create("Frame", {
			BackgroundColor3 = HudKit.GOLD,
			Position = UDim2.new(0, 0, 1, -3),
			Size = UDim2.new(1, 0, 0, 3),
			Parent = tab,
		})
		local hover = create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			BackgroundTransparency = 0.95,
			Size = UDim2.fromScale(1, 1),
			Parent = tab,
		}, { HudKit.corner(6) })
		-- Centred over the underline's 3 points, as in a tab with a bottom border.
		local lift = create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 1, -3),
			Parent = tab,
		})
		local letters, setLetters = Parts.spacedText(lift, HudKit.BOLD, 13.5, hex(0xd3e2f0), 1.6)
		setLetters(text)
		views[index] = { wash = wash, underline = underline, hover = hover, letters = letters }
		tab.MouseEnter:Connect(function()
			paint(index, true)
		end)
		tab.MouseLeave:Connect(function()
			paint(index, false)
		end)
		buttons[index] = tab
		tab.Activated:Connect(function()
			onPick(index)
		end)
	end
	local function mark(index: number)
		chosen = index
		for each in views do
			paint(each, false)
		end
	end
	return mark, buttons
end

-- The two gold tallies above the facts in a solo pause (menus.rs battle_pane).
local function tallyTile(
	parent: Frame,
	x: number,
	y: number,
	width: number,
	text: string,
	phone: boolean
): TextLabel
	local tile = HudKit.rect(parent, x, y, width, TALLY_HEIGHT - 10, HudKit.WHITE, 1, 12)
	HudKit.vgradient({ { 0, hex(0x172b4a) }, { 1, hex(0x0a162c) } }).Parent = tile
	local _, style = Parts.innerRing(tile, 12)
	style(1, HudKit.GOLD, 0.33)
	local pad = if phone then 10 else 18
	local caption, setText = Parts.letters(
		tile,
		HudKit.BOLD,
		if phone then 11 else 13,
		HudKit.WHITE,
		if phone then 1 else 2.4,
		16
	)
	caption.AnchorPoint = Vector2.new(1, 0.5)
	caption.Position = UDim2.new(1, -pad, 0.5, 0)
	setText(text)
	return HudKit.shadowed({
		Position = UDim2.fromOffset(pad, 0),
		Size = UDim2.fromScale(0.5, 1),
		FontFace = HudKit.DISPLAY,
		TextSize = if phone then 32 else 40,
		TextColor3 = HudKit.GOLD_HOT,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = tile,
	})
end

type Sheet = {
	holder: Frame,
	solo: boolean,
	phone: boolean,
	buttonHeight: number,
	refresh: (Instance) -> (),
	showControls: () -> (),
	currentTab: () -> number,
	cycleTab: () -> (),
}

-- Replace the sheet so a second tap in the same spot cannot end the run.
-- Resume stays the default when switching to a controller here, too.
local function endPrompt(frame: Frame, resume: () -> (), confirm: () -> ()): Frame
	local size = Vector2.new(PHONE_WIDTH, 224)
	frame.Size = UDim2.fromOffset(size.X, size.Y)
	local panel = create("Frame", {
		Name = "EndPrompt",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = frame,
	})
	HudKit.plate(panel, UDim2.new(), size, 14, nil)
	local width = size.X - 2 * PHONE_PADDING
	HudKit.shadowed({
		Position = UDim2.fromOffset(PHONE_PADDING, 18),
		Size = UDim2.fromOffset(width, 46),
		FontFace = HudKit.DISPLAY,
		TextSize = 34,
		TextColor3 = HudKit.WHITE,
		Text = "END SOLO EARLY?",
		Parent = panel,
	})
	HudKit.label({
		Name = "Forfeit",
		Position = UDim2.fromOffset(PHONE_PADDING, 66),
		Size = UDim2.fromOffset(width, 56),
		TextSize = 17,
		Text = "This run won’t count toward round points,\ndaily goals or personal bests.",
		Parent = panel,
	})
	local button = Vector2.new((width - ACTION_GAP) / 2, PHONE_BUTTON_HEIGHT)
	local y = size.Y - PHONE_PADDING - button.Y
	local keep = Parts.primaryButton(panel, Vector2.new(PHONE_PADDING, y), button, "RESUME")
	local stop = Parts.secondaryButton(
		panel,
		Vector2.new(PHONE_PADDING + button.X + ACTION_GAP, y),
		button,
		"END RUN",
		true
	)
	keep.Name = "Resume"
	stop.Name = "ConfirmEnd"
	keep.Activated:Connect(resume)
	stop.Activated:Connect(confirm)
	if
		UserInputService.PreferredInput == Enum.PreferredInput.Gamepad and not GuiService.MenuIsOpen
	then
		GuiService.SelectedObject = keep
	end
	return panel
end

local function buildSheet(
	frame: Frame,
	solo: boolean,
	phone: boolean,
	buttonHeight: number,
	initialTab: number,
	resumeBattle: () -> (),
	endBattle: () -> (),
	openSolo: () -> (),
	settings: () -> ()
): Sheet
	local side = if phone then PHONE_PADDING else PADDING[1]
	local compact = buttonHeight > BUTTON_HEIGHT
	local top = if phone then PHONE_PADDING elseif compact then 16 else PADDING[2]
	local bottom = if phone then PHONE_PADDING elseif compact then 16 else PADDING[3]
	local tabHeight = if compact then buttonHeight else TAB_HEIGHT
	local closeSize = if compact then buttonHeight else CLOSE_SIZE
	local teamPhone = phone and not solo
	local outerWidth = if phone then PHONE_WIDTH else WIDTH
	local width = outerWidth - 2 * side
	local holder = create(
		"Frame",
		{ BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = frame }
	)
	-- Everything on the plate goes in `content`, which joins the frame over the plate.
	local content = create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1) })

	-- The head: the eyebrow, the title and the score plates beside it.
	local y = top
	local eyebrow, setEyebrowLetters =
		Parts.letters(content, HudKit.BOLD, 12, HudKit.TEXT_LABEL, 2.4, 16)
	eyebrow.Position = UDim2.fromOffset(side, y)
	local setEyebrow = changes(setEyebrowLetters)
	eyebrow.Visible = not phone
	local titleTop = y + (if phone then 0 else EYEBROW_LINE)
	HudKit.shadowed({
		Position = UDim2.fromOffset(side, titleTop),
		Size = UDim2.fromOffset(width, TITLE_LINE),
		FontFace = HudKit.DISPLAY,
		TextSize = 50,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = if phone then Enum.TextXAlignment.Center else Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = if solo then "PAUSED" else "BATTLE LIVE",
		Parent = content,
	})
	local platesAt = Vector2.new(
		side + width - (if compact and not phone then closeSize else 0),
		titleTop + (if teamPhone then TITLE_LINE + 36 else 26)
	)
	local plates: Frame? = nil
	local platesKey = ""
	y = titleTop + TITLE_LINE + (if teamPhone then PLATE_HEIGHT + 6 else 0)

	-- The standing (`.dialog-standing`): an 8 point dot, glowing ahead or behind, and the
	-- line beside it.
	local lineY = y + (if solo then 10 else 6 + 4 + 19.5 / 2)
	local glow = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = content,
	})
	local dot = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(side + 4, lineY),
		Size = UDim2.fromOffset(8, 8),
		Parent = content,
	}, { HudKit.round() })
	dot.Visible = not solo
	local standingLine = HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(if solo then side else side + 17, lineY),
		Size = UDim2.fromOffset(
			if solo then width elseif phone then width - 17 else width - 17 - 300,
			20
		),
		FontFace = HudKit.REGULAR,
		TextSize = if solo then 14 else 15,
		TextColor3 = if solo then hex(0xc4dbee) else hex(0xd5e3f0),
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = content,
	})
	local shownTone = ""
	y += if phone and solo then 30 else 30 + 18

	-- Tabs over panes of one height, so switching never moves the buttons.
	local paneTop = y + tabHeight + 14
	local battlePane = create(
		"Frame",
		{ BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = content }
	)
	local controlsPane = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = content,
	})
	local kills, survived
	local factsTop = paneTop
	if solo then
		local half = (width - 10) / 2
		kills = tallyTile(battlePane, side, paneTop, half, "KILLS", phone)
		survived = tallyTile(battlePane, side + half + 10, paneTop, half, "SURVIVED", phone)
		factsTop += TALLY_HEIGHT
	end
	local cells = factGrid(battlePane, Vector2.new(side, factsTop), width, 6)
	-- Settings can switch the controls on a hybrid device after the sheet
	-- was built, so choose its card each time the sheet opens.
	local shownControls: typeof(CONTROL_LINES)? = nil
	local function showControls()
		if not controlsPane.Visible then
			return
		end
		local lines = if UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
			then GAMEPAD_LINES
			elseif Controls.touchEnabled() then (if FirstPerson.seatWanted
				then COCKPIT_LINES
				else TOUCH_LINES)
			else CONTROL_LINES
		if lines == shownControls then
			return
		end
		shownControls = lines
		controlsPane:ClearAllChildren()
		task.spawn(controlsCard, controlsPane, Vector2.new(side, paneTop), width, lines)
	end
	local roster: HudRoster.Panel? = nil
	local list: { Tally } = {}
	local selected = 1
	local markTab: (number) -> () = function(_index: number) end
	local buttons: { TextButton } = {}
	local labels = if solo then { "BATTLE", "CONTROLS" } else { "BATTLE", "PLAYERS", "CONTROLS" }
	local function pickTab(index: number)
		selected = index
		battlePane.Visible = index == 1
		controlsPane.Visible = index == #labels
		showControls()
		local players = not solo and index == 2
		if players then
			roster = roster
				or HudRoster.build(content, Vector2.new(side, paneTop), width, PANE_HEIGHT)
			roster.refresh(list)
		end
		if roster then
			roster.frame.Visible = players
		end
		markTab(index)
	end
	markTab, buttons = tabs(content, Vector2.new(side, y), width, tabHeight, labels, pickTab)
	pickTab(initialTab)
	y = factsTop + PANE_HEIGHT + (if phone then 16 else 20)

	-- Keep the live sheet's second row on portrait phones, sharing it
	-- between Solo setup and Settings. The private pause keeps End Battle.
	local soloWidth = if teamPhone then (width - ACTION_GAP) / 2 else END_WIDTH
	local leftWidth = if solo or phone then END_WIDTH else END_WIDTH + ACTION_GAP + soloWidth
	local resumeLeft = side + leftWidth + END_BATTLE_MARGIN + ACTION_GAP
	local secondaryWidth = if teamPhone
		then soloWidth
		elseif phone then width
		else (side + width - resumeLeft - ACTION_GAP) / 2.4
	local resumeWidth = if phone then side + width - resumeLeft else secondaryWidth * 1.4
	local endButton = Parts.secondaryButton(
		content,
		Vector2.new(side, y),
		Vector2.new(END_WIDTH, buttonHeight),
		if solo then "END BATTLE" else "NEXT TANK",
		solo,
		if solo then "end" else "setup"
	)
	if not solo then
		local setup = Parts.secondaryButton(
			content,
			if phone
				then Vector2.new(side, y + buttonHeight + ACTION_GAP)
				else Vector2.new(side + END_WIDTH + ACTION_GAP, y),
			Vector2.new(soloWidth, buttonHeight),
			"SOLO ASSAULT"
		)
		setup.Name = "SoloAssault"
		setup.Activated:Connect(openSolo)
	end
	HudKit.rect(
		content,
		side + leftWidth + END_BATTLE_HAIRLINE,
		y + 8,
		1,
		buttonHeight - 16,
		hex(0x9fd0ff),
		0.18
	)
	-- SETTINGS before RESUME, as the original paints them: the gold glow lies over it.
	local settingsButton = Parts.secondaryButton(
		content,
		if phone
			then Vector2.new(side + width - secondaryWidth, y + buttonHeight + ACTION_GAP)
			else Vector2.new(resumeLeft + resumeWidth + ACTION_GAP, y),
		Vector2.new(secondaryWidth, buttonHeight),
		"SETTINGS",
		false,
		"sliders"
	)
	local resume = Parts.primaryButton(
		content,
		Vector2.new(resumeLeft, y),
		Vector2.new(resumeWidth, buttonHeight),
		if solo then "RESUME" else "BACK TO BATTLE",
		nil,
		if not solo then 13 else nil,
		if not solo then 0.5 else nil,
		"resume"
	)
	local height = y + buttonHeight + bottom + (if phone then buttonHeight + ACTION_GAP else 0)
	frame.Size = UDim2.fromOffset(outerWidth, height)
	HudKit.plate(holder, UDim2.new(), Vector2.new(outerWidth, height), 14, nil)
	HudKit.adopt(content, holder)
	local close = Parts.closeButton(
		content,
		Vector2.new(outerWidth - CLOSE_INSET - closeSize, CLOSE_INSET),
		closeSize
	)

	resume.Name = if solo then "Resume" else "BackToBattle"
	endButton.Name = if solo then "EndBattle" else "NextTank"
	settingsButton.Name = "Settings"
	if not solo then
		resume.NextSelectionUp = buttons[2]
		buttons[2].NextSelectionDown = resume
	end
	close.Activated:Connect(resumeBattle)
	resume.Activated:Connect(resumeBattle)
	endButton.Activated:Connect(endBattle)
	settingsButton.Activated:Connect(settings)

	local function refresh(match: Instance)
		list = HudRoster.tallies(match)
		if roster and roster.frame.Visible then
			roster.refresh(list)
		end
		local now = report(match, teamPhone, list)
		setEyebrow(now.eyebrow)
		local key = string.format("%d:%d:%d", now.scores[1], now.scores[2], now.team)
		if kills and survived then
			kills.Text = tostring(now.kills)
			survived.Text = now.survived
		elseif key ~= platesKey then
			platesKey = key
			local fresh = scorePlates(content, platesAt, now.scores, now.team)
			if teamPhone then
				fresh.Position = UDim2.fromOffset(
					(outerWidth - fresh.Size.X.Offset) / 2,
					fresh.Position.Y.Offset
				)
			end
			if plates then
				plates:Destroy()
			end
			plates = fresh
		end
		standingLine.Text = now.standing.text
		local tone = TONES[now.standing.tone]
		dot.BackgroundColor3 = tone
		if now.standing.tone ~= shownTone then
			shownTone = now.standing.tone
			glow:ClearAllChildren()
			if shownTone ~= "level" then
				Parts.radial(glow, Vector2.new(side + 4, lineY), Vector2.new(12, 12), tone, 0.5, 3)
			end
		end
		for index, fact in now.facts do
			local cell = cells[index]
			cell.caption(string.upper(fact.label))
			local text = fact.value
			HudKit.setTextSize(
				cell.value,
				if teamPhone
					then (if #text > 9 then 18 else 22)
					elseif phone then 26
					elseif #text > 14 then 20
					else 28
			)
			cell.value.Text = text
			cell.note(string.upper(fact.note))
		end
	end

	return {
		holder = holder,
		solo = solo,
		phone = phone,
		buttonHeight = buttonHeight,
		refresh = refresh,
		showControls = showControls,
		cycleTab = function()
			pickTab(selected % #labels + 1)
		end,
		currentTab = function()
			return selected
		end,
	}
end

function HudBattle.build(parent: Instance, actions: Actions): Battle
	-- The battle shows through, blurred and darkest at the edges (`dim_backdrop`); it
	-- takes the clicks around the sheet, so none fires the gun on the field under it.
	local backdrop = create("TextButton", {
		Name = "BattleBackdrop",
		AutoButtonColor = false,
		Text = "",
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = parent,
	})
	HudBackdrop.dim(backdrop)
	local frame = create("Frame", {
		Name = "BattleSheet",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Visible = false,
		Parent = parent,
	})
	local scale = create("UIScale", { Parent = frame })
	local sheet: Sheet? = nil
	local prompt: Frame? = nil
	-- Controls sinks Tab to hide Roblox's player list. While this sheet
	-- owns input, use it to move between the three live battle tabs.
	local keys: RBXScriptConnection? = nil
	local function cycle(input: InputObject)
		local current = sheet
		if
			frame.Visible
			and current
			and not current.solo
			and input.KeyCode == Enum.KeyCode.Tab
			and not GuiService.MenuIsOpen
			and not UserInputService:GetFocusedTextBox()
		then
			current.cycleTab()
		end
	end
	local function disconnectKeys()
		if keys then
			keys:Disconnect()
			keys = nil
		end
	end
	frame.Destroying:Once(disconnectKeys)
	local function fit()
		if not sheet and not prompt then
			return
		end
		local room = (parent :: GuiObject).AbsoluteSize
		local margin = if sheet and sheet.buttonHeight == BUTTON_HEIGHT
			then DIALOG_MARGIN
			else PHONE_MARGIN
		local size = frame.Size
		scale.Scale = math.min(
			1,
			(room.X - 2 * margin) / size.X.Offset,
			(room.Y - 2 * margin) / size.Y.Offset
		)
	end
	local function layout(): (boolean, number)
		local room = (parent :: GuiObject).AbsoluteSize
		-- In landscape the wide plate leaves enough room for a single action
		-- row. Size its buttons before scaling so even 568 × 320 keeps 44 px.
		if room.X < room.Y and room.X < WIDTH then
			return true, PHONE_BUTTON_HEIGHT
		elseif room.Y < SHORT_HEIGHT then
			return false, SHORT_BUTTON_HEIGHT
		elseif room.Y < TALL_HEIGHT then
			return false, PHONE_BUTTON_HEIGHT
		end
		return false, BUTTON_HEIGHT
	end

	local opened = 0
	local paused = false
	local function hide()
		disconnectKeys()
		opened += 1
		frame.Visible = false
		backdrop.Visible = false
		if prompt then
			prompt:Destroy()
			prompt = nil
		end
	end
	local function resume()
		hide()
		if paused and actions.pause then
			actions.pause(false)
		end
		paused = false
	end
	local function endBattle()
		local current = sheet
		if not current or not frame.Visible then
			return
		end
		if not current.solo then
			hide()
			actions.endBattle()
			return
		end
		opened += 1
		current.holder:Destroy()
		sheet = nil
		prompt = endPrompt(frame, resume, function()
			-- Ending while paused must not advance another simulation tick.
			hide()
			paused = false
			actions.endBattle()
		end)
		fit()
	end

	-- Keep one sheet and rebuild only when changing mode or phone layout.
	local function open()
		if prompt then
			return
		end
		local match = ReplicatedStorage:WaitForChild("Match", math.huge)
		local solo = match:GetAttribute("Solo") == true
		local phone, buttonHeight = layout()
		if solo and not paused and actions.pause then
			paused = true
			actions.pause(true)
		end
		local current = sheet
		if
			not current
			or current.solo ~= solo
			or current.phone ~= phone
			or current.buttonHeight ~= buttonHeight
		then
			local initialTab = if current and current.solo == solo then current.currentTab() else 1
			if current then
				current.holder:Destroy()
			end
			current = buildSheet(
				frame,
				solo,
				phone,
				buttonHeight,
				initialTab,
				resume,
				endBattle,
				actions.openSolo,
				function()
					-- Keep a solo run paused throughout Settings.
					hide()
					actions.settings(open)
				end
			)
			sheet = current
		end
		opened += 1
		local this = opened
		local refresh = current.refresh
		current.showControls()
		fit()
		backdrop.Visible = true
		frame.Visible = true
		if not solo and not keys then
			keys = UserInputService.InputBegan:Connect(cycle)
		end
		task.spawn(function()
			while opened == this and frame.Visible do
				refresh(match)
				task.wait(REFRESH_SECONDS)
			end
		end)
	end
	(parent :: GuiObject):GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		local current = sheet
		local phone, buttonHeight = layout()
		if
			frame.Visible
			and current
			and (current.phone ~= phone or current.buttonHeight ~= buttonHeight)
		then
			open()
		else
			fit()
		end
	end)
	return {
		frame = frame,
		open = open,
		close = resume,
		toggle = function()
			if frame.Visible then
				resume()
			else
				open()
			end
		end,
		isOpen = function()
			return frame.Visible
		end,
	}
end

return HudBattle
