--!strict
-- The battle report (crates/desktop/src/ui/recap.rs `results`), laid out from the words
-- BattleReport chooses (crates/web/src/battle_report.rs): the angled banner with the mode
-- and map, the outcome and its sentence and the score plates; the viewer's round, the
-- feats, kills beside their tank, stat tiles with the standout lit and highlights; the boards
-- with the MVP and the viewer's row; PLAY AGAIN and MAIN MENU.
--
-- The desktop layout at 1080 points (`RESULTS_WIDTH`), tighter on a short screen like
-- the original's; Hud scales it to the screen rather than restacking it. Personal bests
-- come from the server for this map and difficulty.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local BattleReport = require(Shared:WaitForChild("BattleReport"))
local Catalog = require(Shared:WaitForChild("Catalog"))
local Config = require(Shared:WaitForChild("Config"))

local Controls = require(script.Parent.Controls)
local HudArt = require(script.Parent.HudArt)
local HudBackdrop = require(script.Parent.HudBackdrop)
local HudBattle = require(script.Parent.HudBattle)
local HudKit = require(script.Parent.HudKit)
local HudCareer = require(script.Parent.HudCareer)
local UI = require(script.Parent.RoundUI)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudReport = {}

-- The report's width and side padding (`RESULTS_WIDTH`, `dialog_with_padding`'s 30),
-- the screen height at or under which it tightens (`compact`), the ENDED EARLY tag's
-- height (`EARLY_TAG_HEIGHT`), the gap between the viewer's round and the boards
-- (`BODY_GAP`), the banner's cut corner (`BANNER_CUT`) and the lede's line.
local WIDTH = 1080
local SIDE = 30
local COMPACT_SCREEN = 800
local EARLY_TAG_HEIGHT = 22.6
local BODY_GAP = 18
local BANNER_CUT = 14
local LEDE_LINE = 17
-- Where the victory rays meet, from the banner's corner, and the stripes' spacing.
local RAY_ORIGIN = Vector2.new(220, 80)
local STRIPE_SPACING = 12 / math.cos(math.pi / 6)
-- The viewer's round: the stat tiles a row and the gap between tiles, the widest the
-- hero's measure grows (`HERO_PROGRESS_WIDTH`) and the room the tank keeps at its right.
local TILE_COLUMNS = 4
local TILE_GAP = 8
local HERO_PROGRESS_WIDTH = 300
local HERO_TANK_ROOM = 270
-- The boards' header and MVP key (`BOARD_HEADER`, `BOARD_KEY`), the gap between them.
local BOARD_HEADER = 34
local BOARD_KEY = 30
local BOARD_GAP = 8
-- The buttons' height (`button_at`).
local BUTTON_HEIGHT = 48
local PHONE_WIDTH = 400
local PHONE_SIDE = 20
local PHONE_BUTTON_HEIGHT = 66
-- How often and how long the hero tile looks for a tank of the viewer's kind to show.
local TANK_RETRY_SECONDS = 0.5
local TANK_TRIES = 20

local TEAM_SIDE = { hex(0x3ea6ff), hex(0xff5367) }

export type ResultRow = {
	id: number,
	name: string,
	team: number,
	bot: boolean,
	kills: number,
	deaths: number,
	damage: number,
	userId: number,
	vehicle: string?,
	bestSpree: number?,
	longestLife: number?,
	shots: number?,
	hits: number?,
	highlights: BattleReport.Stats?,
	previous: BattleReport.Stats?,
	earned: number?,
	daily: number?,
	mastery: { string }?,
	postPoints: number?,
	firstKO: boolean?,
	reason: string?,
}

-- Match.luau `finish`'s RoundOver payload.
export type Result = BattleReport.MatchResult & {
	rows: { ResultRow },
	elapsed: number?,
	kills: number?,
	enemies: number?,
	mapId: string?,
	mapName: string?,
	difficulty: string?,
}

type Action = () -> ()
export type Report = { frame: Frame, show: (Result, Action?, Action?) -> (), hide: () -> () }

-- Pieces -------------------------------------------------------------------------------

-- Glass (`paint::glass`): a rounded top-to-bottom gradient inside a 1 point rim.
local function glass(
	parent: Instance,
	x: number,
	y: number,
	w: number,
	h: number,
	top: Color3,
	bottom: Color3,
	edge: Color3,
	edgeAlpha: number
): Frame
	local frame = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	}, { HudKit.corner(10), HudKit.vgradient({ { 0, top }, { 1, bottom } }) })
	local _, style = Parts.innerRing(frame, 10)
	style(1, edge, edgeAlpha)
	return frame
end

-- White pieces of a `w` × `h` box with its top-left corner cut, in a shape group.
local function cutBox(group: Instance, w: number, h: number)
	local white = HudKit.WHITE
	HudKit.rect(group, BANNER_CUT, 0, w - BANNER_CUT, h, white)
	HudKit.rect(group, 0, BANNER_CUT, BANNER_CUT, h - BANNER_CUT, white)
	HudKit.halfPlane(
		HudKit.clip(group, 0, 0, BANNER_CUT, BANNER_CUT),
		Vector2.new(0, BANNER_CUT),
		Vector2.new(BANNER_CUT, 0),
		white
	)
end

-- Draws through clips that cover the banner but for its cut corner (`in_banner`): a
-- staircase of strips down the cut, then the rest. `draw` builds in banner coordinates.
local CUT_STEPS = 2
local function inBanner(banner: Instance, w: number, h: number, draw: (Frame) -> ())
	local step = BANNER_CUT / CUT_STEPS
	local function through(x: number, y: number, clipW: number, clipH: number)
		local clip = HudKit.clip(banner, x, y, clipW, clipH)
		draw(create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(-x, -y),
			Size = UDim2.fromOffset(w, h),
			Parent = clip,
		}))
	end
	for index = 0, CUT_STEPS - 1 do
		local left = BANNER_CUT - (index + 0.5) * step
		through(left, index * step, w - left, step)
	end
	through(0, BANNER_CUT, w, h - BANNER_CUT)
end

-- A small tag in a board row (`board_tag`), its right end at `right`; returns its width.
local function boardTag(
	parent: Instance,
	right: number,
	centerY: number,
	text: string,
	mvp: boolean,
	yours: boolean
): number
	local width = Parts.textWidth(text, HudKit.BOLD, 11) + 0.5 * (utf8.len(text) - 1) + 10
	local x, y = right - width, centerY - 8
	if mvp then
		HudKit.rect(parent, x - 2, y - 2, width + 4, 20, hex(0xffb21c), 0.2, 5)
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(width, 16),
			Parent = parent,
		}, { HudKit.corner(4), HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, hex(0xff9d1c) } }) })
	elseif yours then
		HudKit.rect(parent, x, y, width, 16, HudKit.GOLD, 1, 4)
	else
		HudKit.rect(parent, x, y, width, 16, HudKit.WHITE, 0.1, 4)
	end
	local letters, setText = Parts.letters(
		parent,
		HudKit.BOLD,
		11,
		if mvp then hex(0x2a1a00) elseif yours then hex(0x1a2233) else hex(0xe6f1f9),
		0.5,
		16
	)
	letters.AnchorPoint = Vector2.new(0.5, 0.5)
	letters.Position = UDim2.fromOffset(x + width / 2, centerY)
	setText(text)
	return width
end

-- Spaced type whose letters fade to `alpha`.
local function fadeLetters(row: Frame, alpha: number)
	for _, letter in row:GetChildren() do
		if letter:IsA("TextLabel") then
			letter.TextTransparency = 1 - alpha
		end
	end
end

-- The banner ----------------------------------------------------------------------------

-- The side's light (`banner_light`): gold for a win or a lead held, else the viewer's team.
local function bannerLight(outcome: BattleReport.Outcome, team: number): Color3
	if BattleReport.won(outcome) then
		return hex(0xffb21c)
	end
	return if team == 2 then hex(0xff5367) else hex(0x3ea6ff)
end

-- The outcome's title colour (`title_color`).
local function titleColor(outcome: BattleReport.Outcome, team: number): Color3
	if BattleReport.won(outcome) then
		return HudKit.GOLD_HOT
	elseif BattleReport.lost(outcome) then
		return if team == 2 then hex(0xff8a96) else hex(0x9cc6ef)
	end
	return HudKit.WHITE
end

-- The banner's ground, stripes, rays, edge stripe, hairline and rule (`banner_ground`,
-- `banner_rule`) over `w` × `h` at the dialog's top.
local function banner(
	parent: Instance,
	w: number,
	h: number,
	outcome: BattleReport.Outcome,
	light: Color3,
	early: boolean
)
	local won = BattleReport.won(outcome)
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	-- A win is the panel's navy; a loss, a draw or an early end a dark wash fading into
	-- the side's light across it (`linear-gradient(100deg, …)`).
	local gradient = if won
		then HudKit.vgradient({ { 0, hex(0x172e52) }, { 1, hex(0x10233f) } })
		else create("UIGradient", {
			Rotation = 10,
			Color = HudKit.colors({ { 0, hex(0x1d2a40) }, { 0.6, light }, { 1, light } }),
			Transparency = HudKit.alphas({ { 0, 0.95 }, { 0.6, 0.14 }, { 1, 0 } }),
		})
	cutBox(HudKit.shapeGroup(holder, Vector2.new(w, h), gradient), w, h)
	-- `repeating-linear-gradient(-60deg, …)`: a 2 point stripe every 12 points across,
	-- through the banner but for its cut corner.
	local slant = h / math.sqrt(3)
	local function stripes(clip: Frame, offsetX: number, offsetY: number)
		local x = -slant
		while x < w do
			HudKit.line(
				clip,
				Vector2.new(x - offsetX, h - offsetY),
				Vector2.new(x + slant - offsetX, -offsetY),
				HudKit.WHITE,
				0.024,
				2
			)
			x += STRIPE_SPACING
		end
	end
	stripes(HudKit.clip(holder, BANNER_CUT, 0, w - BANNER_CUT, BANNER_CUT), BANNER_CUT, 0)
	stripes(HudKit.clip(holder, 0, BANNER_CUT, w, h - BANNER_CUT), 0, BANNER_CUT)
	if won then
		-- Lit from the top-left corner by the side's light and a gold glow, under gold rays
		-- from above the title.
		inBanner(holder, w, h, function(inner: Frame)
			Parts.radial(inner, Vector2.zero, Vector2.new(w * 0.7, h * 1.9), light, 0.34)
			Parts.radial(
				inner,
				Vector2.new(w * 0.06, 0),
				Vector2.new(w * 0.4, h * 1.4),
				HudKit.GOLD,
				0.15
			)
			local reach = HudArt.RAY_REACH
			local rays = HudArt.image(
				inner,
				"rays",
				RAY_ORIGIN - Vector2.new(reach, reach),
				Vector2.new(2 * reach, 2 * reach)
			)
			rays.ImageTransparency = if early then 0.4 else 0
		end)
	end
	-- The side's stripe down the left edge, a hairline along the foot, and the rule.
	HudKit.rect(holder, 0, BANNER_CUT, 4, h - BANNER_CUT, light)
	HudKit.rect(holder, 0, h - 1, w, 1, HudKit.WHITE, 0.12)
	if won then
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(0, h - 3),
			Size = UDim2.fromOffset(w, 3),
			Parent = holder,
		}, {
			HudKit.hgradient(
				{ { 0, HudKit.GOLD_HOT }, { 0.45, HudKit.GOLD } },
				{ { 0, 1 }, { 0.45, 1 }, { 0.9, 0 } }
			),
		})
	else
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(0, h - 2),
			Size = UDim2.fromOffset(w, 2),
			Parent = holder,
		}, { HudKit.hgradient({ { 0, light } }, { { 0, 1 }, { 0.7, 0 } }) })
	end
end

-- The viewer's round ----------------------------------------------------------------------

type Body = {
	viewer: ResultRow?,
	team: number,
	tiles: { BattleReport.Tile },
	feats: { BattleReport.Feat },
	details: { BattleReport.Detail },
	progress: BattleReport.Progress,
	noteRecord: string?,
	noteText: string?,
	compact: boolean,
}

-- Gold slips above the hero, wrapping as a row (recap.rs recap_body). Measure one
-- pattern per digit count so each new score doesn't grow the text cache.
local function featSlips(parent: Instance, origin: Vector2, width: number, body: Body): number
	if #body.feats == 0 then
		return origin.Y
	end
	local height = if body.compact then 39 else 43
	local x, y = origin.X, origin.Y
	local gold = hex(0xffda78)
	for _, feat in body.feats do
		local titleWidth = Parts.textWidth(feat.title, HudKit.BOLD, 11.5) + (#feat.title - 1) * 0.8
		local pattern = string.gsub(feat.detail, "%d", "0")
		local detailWidth = Parts.textWidth(pattern, HudKit.REGULAR, 11.5)
		local w = math.min(width, math.max(titleWidth + 16, detailWidth) + 20)
		if x > origin.X and x + w > origin.X + width then
			x = origin.X
			y += height + 6
		end
		local chip = HudKit.rect(parent, x, y, w, height, gold, 1, 8)
		HudKit.vgradient({ { 0, HudKit.WHITE } }, { { 0, 0.15 }, { 1, 0.05 } }).Parent = chip
		local _, edge = Parts.innerRing(chip, 8)
		edge(1, gold, 0.4)
		local top = if body.compact then 4 else 6
		HudArt.icon(chip, "star", Vector2.new(16, top + 7), 11.5, gold)
		local title, setTitle = Parts.letters(chip, HudKit.BOLD, 11.5, gold, 0.8, 14)
		title.Position = UDim2.fromOffset(26, top)
		setTitle(feat.title)
		HudKit.label({
			Position = UDim2.fromOffset(10, top + 15.5),
			Size = UDim2.fromOffset(w - 20, 14),
			FontFace = HudKit.REGULAR,
			TextSize = 11.5,
			TextColor3 = hex(0xe6dcc0),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = feat.detail,
			Parent = chip,
		})
		x += w + 6
	end
	return y + height + (if body.compact then 8 else 10)
end

local DETAIL_GAP = 10
local DETAIL_HEIGHT = 46

-- The strip under the tiles. In each cell the personal-best star and value centre
-- together, so a longer rank name leaves the same space on both sides.
local function highlights(
	parent: Instance,
	x: number,
	y: number,
	width: number,
	details: { BattleReport.Detail }
)
	local strip = HudKit.rect(parent, x, y, width, DETAIL_HEIGHT, hex(0x060f1f), 0.9, 10)
	local cellWidth = (width + 1) / #details
	for index, detail in details do
		local left = (index - 1) * cellWidth
		if index > 1 then
			HudKit.rect(strip, left - 1, 0, 1, DETAIL_HEIGHT, hex(0x9fd0ff), 0.08)
		end
		local center = left + (cellWidth - 1) / 2
		local label, setLabel = Parts.letters(strip, HudKit.BOLD, 11, hex(0xa6c4d8), 1, 14)
		label.AnchorPoint = Vector2.new(0.5, 0.5)
		label.Position = UDim2.fromOffset(center, 14)
		setLabel(string.upper(detail.label))
		local value, setValue = Parts.letters(
			strip,
			HudKit.DISPLAY,
			19,
			if detail.record then HudKit.GOLD_HOT else HudKit.WHITE,
			0.4,
			24
		)
		value.AnchorPoint = Vector2.new(0.5, 0.5)
		value.Position = UDim2.fromOffset(center, 32)
		setValue(string.upper(detail.value))
		if detail.record then
			local mark = HudKit.rect(value, 0, 0, 15.6, 24, HudKit.WHITE, 0)
			mark.LayoutOrder = -1
			HudArt.icon(mark, "star", Vector2.new(6, 12), 12, HudKit.GOLD)
		end
	end
end

-- The viewer's part of the report (`recap_body`) from `origin`, `width` wide, its hero
-- tile grown so the part is at least `fill` tall; returns the height used.
local function recapBody(
	parent: Instance,
	origin: Vector2,
	width: number,
	fill: number,
	body: Body
): number
	local compact = body.compact
	local y = featSlips(parent, origin, width, body)
	-- The hero tile takes what the part has to grow; under it the tiles and the note keep
	-- their own heights.
	local tileHeight = if compact then 78 else 83
	local below = TILE_GAP
		+ tileHeight
		+ (if body.noteText then 28 else 0)
		+ (if #body.details > 0 then DETAIL_GAP + DETAIL_HEIGHT else 0)
	local numberSize = if compact then 58 else 84
	-- Solo's full-width hero fits the progress beside the count (HeroLines::inline).
	local innerWidth = width - 2 - 18 - HERO_TANK_ROOM
	local measureWidth = math.min(HERO_PROGRESS_WIDTH, innerWidth)
	local inline = innerWidth > measureWidth
	local padding = if compact then 8 else 12
	local countLine = numberSize * 0.9
	local progress = body.progress
	local meter = if progress.record then nil else progress.meter
	local measureHeight = 4 + (if meter then 12 else 0) + 15.6
	local linesHeight = if inline then countLine else countLine + 4 + measureHeight
	local heroHeight = math.max(
		if compact then 88 else 104,
		2 + 2 * padding + linesHeight,
		fill - (y - origin.Y) - below
	)
	local heroX = origin.X
	glass(parent, heroX, y, width, heroHeight, hex(0x172b4a), hex(0x0a162c), HudKit.GOLD, 0.33)
	local wash = create("CanvasGroup", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(heroX + 1, y + 1),
		Size = UDim2.fromOffset(width - 2, heroHeight - 2),
		Parent = parent,
	}, { HudKit.corner(9) })
	Parts.radial(
		wash,
		Vector2.new(-1, heroHeight / 2 - 1),
		Vector2.new(width * 0.7, heroHeight * 0.9),
		HudKit.GOLD,
		0.15
	)
	-- `.recap-tank`: 300 by 158, 8 past the tile's right and 20 under its foot, clipped;
	-- the original's render of the viewer's kind, in their team's paint.
	local tankClip = HudKit.clip(parent, heroX, y, width, heroHeight)
	local picture = Parts.tankPicture(tankClip, width - 292, heroHeight - 138, 300, 158)
	local vehicle = body.viewer and body.viewer.vehicle
	if vehicle then
		task.spawn(function()
			for _ = 1, TANK_TRIES do
				if not picture.Parent or Parts.fillPreview(picture, vehicle, body.team) then
					return
				end
				task.wait(TANK_RETRY_SECONDS)
			end
		end)
	end

	-- The kills, KILLS, and the measure against the best.
	local left = heroX + 19
	local innerTop = y + 1 + padding
	local innerHeight = heroHeight - 2 - 2 * padding
	local top = innerTop + (innerHeight - linesHeight) / 2
	local count = create("Frame", {
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(left, top + 2),
		Size = UDim2.fromOffset(0, countLine),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 14),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	HudKit.shadowed({
		AutomaticSize = Enum.AutomaticSize.X,
		LayoutOrder = 1,
		Size = UDim2.fromOffset(0, countLine),
		FontFace = HudKit.DISPLAY,
		TextSize = numberSize,
		TextColor3 = HudKit.GOLD_HOT,
		Text = body.tiles[1].value,
		Parent = count,
	})
	local caption, setCaption = Parts.letters(count, HudKit.BOLD, 16, HudKit.WHITE, 3, 20)
	caption.LayoutOrder = 2
	setCaption("KILLS")
	local measure = create("Frame", {
		LayoutOrder = 3,
		BackgroundTransparency = 1,
		Position = if inline then UDim2.new() else UDim2.fromOffset(left, top + countLine + 4),
		Size = UDim2.fromOffset(measureWidth, measureHeight),
		Parent = if inline then count else parent,
	})
	local measureTop = 4
	if meter then
		HudKit.rect(measure, 0, measureTop, measureWidth, 6, HudKit.WHITE, 0.09, 3)
		if meter > 0 then
			create("Frame", {
				BackgroundColor3 = HudKit.WHITE,
				Position = UDim2.fromOffset(0, measureTop),
				Size = UDim2.fromOffset(measureWidth * math.clamp(meter, 0, 1), 6),
				Parent = measure,
			}, {
				HudKit.corner(3),
				HudKit.hgradient({
					{ 0, hex(0xff9d1c) },
					{ 0.5, HudKit.GOLD },
					{ 1, HudKit.GOLD_HOT },
				}),
			})
		end
		measureTop += 12
	end
	local lineY = measureTop + 7.8
	local textLeft = 0
	if progress.record then
		HudArt.icon(measure, "star", Vector2.new(7, lineY), 14, HudKit.GOLD)
		textLeft = 20
	end
	local line, setLine = Parts.letters(
		measure,
		HudKit.BOLD,
		13,
		if progress.record then HudKit.GOLD_HOT else hex(0xdbe8f4),
		1,
		16
	)
	line.AnchorPoint = Vector2.new(0, 0.5)
	line.Position = UDim2.fromOffset(textLeft, lineY)
	setLine(string.upper(progress.text))
	y += heroHeight + TILE_GAP

	-- The small tiles: damage, best spree, longest life and accuracy.
	local tileWidth = (width - (TILE_COLUMNS - 1) * TILE_GAP) / TILE_COLUMNS
	for index = 2, #body.tiles do
		local tile = body.tiles[index]
		local column = (index - 2) % TILE_COLUMNS
		local row = (index - 2) // TILE_COLUMNS
		local x = origin.X + column * (tileWidth + TILE_GAP)
		local tileTop = y + row * (tileHeight + TILE_GAP)
		if tile.record then
			glass(
				parent,
				x,
				tileTop,
				tileWidth,
				tileHeight,
				hex(0x2a2a2e),
				hex(0x14131a),
				hex(0xffda78),
				0.6
			)
		else
			glass(
				parent,
				x,
				tileTop,
				tileWidth,
				tileHeight,
				hex(0x0f2442),
				hex(0x081429),
				if tile.standout then hex(0xffda78) else hex(0xa6dfff),
				if tile.standout then 0.5 else 0.13
			)
		end
		if tile.standout then
			HudKit.rect(parent, x + 6, tileTop, tileWidth - 12, 3, HudKit.GOLD, 1, 1)
		end
		local center = x + tileWidth / 2
		local label, setLabel = Parts.letters(parent, HudKit.BOLD, 12, hex(0xa6c4d8), 1, 15)
		label.AnchorPoint = Vector2.new(0.5, 0)
		label.Position = UDim2.fromOffset(center, tileTop + (if compact then 8 else 11))
		setLabel(string.upper(tile.label))
		HudKit.shadowed({
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(center, tileTop + (if compact then 41 else 44)),
			Size = UDim2.fromOffset(tileWidth, 34),
			FontFace = HudKit.DISPLAY,
			TextSize = 28,
			TextColor3 = if tile.standout then HudKit.GOLD_HOT else HudKit.WHITE,
			Text = tile.value,
			Parent = parent,
		})
		if tile.footer ~= "" then
			local color = if tile.record then hex(0xffda78) else hex(0x8fb3cb)
			local footer = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				AutomaticSize = Enum.AutomaticSize.X,
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(center, tileTop + tileHeight - 15),
				Size = UDim2.fromOffset(0, 16),
				Parent = parent,
			}, {
				create("UIListLayout", {
					FillDirection = Enum.FillDirection.Horizontal,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					Padding = UDim.new(0, 4),
					SortOrder = Enum.SortOrder.LayoutOrder,
				}),
			})
			if tile.record then
				HudArt.image(footer, "star", Vector2.zero, Vector2.new(12, 12), color).LayoutOrder =
					1
			end
			HudKit.label({
				AutomaticSize = Enum.AutomaticSize.X,
				LayoutOrder = 2,
				Size = UDim2.fromOffset(0, 16),
				FontFace = if tile.record then HudKit.BOLD else HudKit.REGULAR,
				TextSize = 12,
				TextColor3 = color,
				Text = tile.footer,
				Parent = footer,
			})
		end
	end
	local rows = math.max(1, math.ceil((#body.tiles - 1) / TILE_COLUMNS))
	y += rows * (tileHeight + TILE_GAP) - TILE_GAP

	if #body.details > 0 then
		highlights(parent, origin.X, y + DETAIL_GAP, width, body.details)
		y += DETAIL_GAP + DETAIL_HEIGHT
	end

	-- What the round did to the personal bests.
	if body.noteText then
		y += 12
		local x = origin.X
		if body.noteRecord then
			HudArt.icon(parent, "star", Vector2.new(x + 6, y + 8), 13, HudKit.GOLD)
			x += 18
		end
		HudKit.label({
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.fromOffset(x, y + 8),
			Size = UDim2.fromOffset(width - (x - origin.X), 16),
			FontFace = HudKit.REGULAR,
			TextSize = 11.5,
			TextColor3 = if body.noteRecord then HudKit.GOLD_HOT else hex(0xa9c2d8),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = if body.noteRecord
				then body.noteRecord .. " " .. body.noteText
				else body.noteText,
			Parent = parent,
		})
		y += 16
	end
	return y - origin.Y
end

-- The boards ------------------------------------------------------------------------------

local function largestTeam(teams: { { ResultRow } }): number
	return math.max(#teams[1], #teams[2])
end

-- The boards' own height (`board_height`): a 30 point row a tank (22 past eight), and
-- the MVP key.
local function boardHeight(teams: { { ResultRow } }, mvp: number?): number
	local largest = largestTeam(teams)
	local rowHeight = if largest <= 8 then 30 else 22
	return BOARD_HEADER + math.max(largest, 1) * rowHeight + 6 + (if mvp then BOARD_KEY else 0)
end

-- The team scoreboard (`board`): each team's tanks by kills with their wrecks, the
-- viewer's row lit and the MVP tagged, stretched to `minimum`; returns the height used.
local function board(
	parent: Instance,
	origin: Vector2,
	width: number,
	teams: { { ResultRow } },
	mvp: number?,
	minimum: number
): number
	local teamWidth = (width - BOARD_GAP) / 2
	local largest = largestTeam(teams)
	local key = if mvp then BOARD_KEY else 0
	local bodyHeight =
		math.max(boardHeight(teams, mvp) - BOARD_HEADER - key, minimum - BOARD_HEADER - key)
	local rowHeight = (bodyHeight - 6) / math.max(largest, 1)
	for team = 1, 2 do
		local x = origin.X + (team - 1) * (teamWidth + BOARD_GAP)
		local top = origin.Y
		local side = TEAM_SIDE[team]
		local deep = HudKit.mix(hex(0x07122a), side, 0.45)
		HudKit.rect(parent, x, top, teamWidth, BOARD_HEADER + bodyHeight, hex(0x060f1f), 0.9, 10)
		-- The header, rounded only along its top, its side's colour fading in from the left.
		HudKit.rect(parent, x, top, teamWidth, BOARD_HEADER, hex(0x0b1830), 1, 10)
		HudKit.rect(parent, x, top + 10, teamWidth, BOARD_HEADER - 10, hex(0x0b1830))
		create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(x + 6, top),
			Size = UDim2.fromOffset(teamWidth - 12, BOARD_HEADER),
			Parent = parent,
		}, { HudKit.hgradient({ { 0, deep }, { 1, hex(0x0b1830) } }) })
		HudKit.rect(parent, x, top + 10, 6, BOARD_HEADER - 10, deep)
		HudKit.rect(parent, x, top + BOARD_HEADER - 2, teamWidth, 2, side)
		local name, setName = Parts.letters(parent, HudKit.BOLD, 13, HudKit.WHITE, 2, 16)
		name.AnchorPoint = Vector2.new(0, 0.5)
		name.Position = UDim2.fromOffset(x + 12, top + BOARD_HEADER / 2)
		setName(string.upper(Config.Teams[team].name))
		local killsX = x + teamWidth - 12 - 26 - 5
		local deathsX = x + teamWidth - 12
		for _, column in { { "K", killsX }, { "D", deathsX } } do
			HudKit.label({
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.fromOffset(column[2], top + BOARD_HEADER / 2),
				Size = UDim2.fromOffset(30, 16),
				TextSize = 13,
				TextColor3 = HudKit.WHITE,
				TextXAlignment = Enum.TextXAlignment.Right,
				Text = column[1],
				Parent = parent,
			})
		end
		local rim = create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, top),
			Size = UDim2.fromOffset(teamWidth, BOARD_HEADER + bodyHeight),
			Parent = parent,
		})
		local _, style = Parts.innerRing(rim, 10)
		style(1, hex(0xa6dfff), 0.12)
		for index, row in teams[team] do
			local lineTop = top + BOARD_HEADER + 3 + (index - 1) * rowHeight
			local yours = row.userId ~= 0 and row.userId == player.UserId
			if yours then
				create("Frame", {
					BackgroundColor3 = HudKit.WHITE,
					Position = UDim2.fromOffset(x, lineTop),
					Size = UDim2.fromOffset(teamWidth, rowHeight),
					Parent = parent,
				}, {
					HudKit.hgradient(
						{ { 0, HudKit.GOLD } },
						{ { 0, 0.25 }, { 0.6, 0.1 }, { 1, 0.07 } }
					),
				})
				HudKit.rect(parent, x, lineTop, 4, rowHeight, HudKit.GOLD)
				HudKit.rect(parent, x, lineTop - 0.5, teamWidth, 1, HudKit.GOLD, 0.4)
				HudKit.rect(parent, x, lineTop + rowHeight - 0.5, teamWidth, 1, HudKit.GOLD, 0.4)
			elseif index % 2 == 0 then
				HudKit.rect(parent, x, lineTop, teamWidth, rowHeight, HudKit.WHITE, 0.024)
			end
			local center = lineTop + rowHeight / 2
			local size = if rowHeight >= 30 then 16 else 14
			for _, column in
				{ { row.kills, killsX, HudKit.WHITE }, { row.deaths, deathsX, hex(0xb9c4d0) } }
			do
				HudKit.label({
					AnchorPoint = Vector2.new(1, 0.5),
					Position = UDim2.fromOffset(column[2], center),
					Size = UDim2.fromOffset(30, 20),
					TextSize = size,
					TextColor3 = column[3],
					TextXAlignment = Enum.TextXAlignment.Right,
					Text = tostring(column[1]),
					Parent = parent,
				})
			end
			local nameRight = killsX - 26
			if row.id == mvp then
				nameRight -= boardTag(parent, nameRight, center, "MVP", true, yours) + 5
			elseif yours and row.name ~= "YOU" then
				nameRight -= boardTag(parent, nameRight, center, "YOU", false, true) + 5
			end
			if row.bot then
				nameRight -= boardTag(parent, nameRight, center, "BOT", false, false) + 5
			end
			HudKit.label({
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.fromOffset(x + 12, center),
				Size = UDim2.fromOffset(math.max(0, nameRight - x - 16), 20),
				TextSize = if rowHeight >= 30 then 14 else 12.5,
				TextColor3 = if yours then HudKit.GOLD_HOT else hex(0xdbe8f4),
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Text = row.name,
				Parent = parent,
			})
		end
	end
	local height = BOARD_HEADER + bodyHeight
	if mvp then
		local keyY = origin.Y + height + 16
		boardTag(parent, origin.X + 34, keyY, "MVP", true, false)
		HudKit.label({
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.fromOffset(origin.X + 42, keyY),
			Size = UDim2.fromOffset(width - 42, 16),
			FontFace = HudKit.REGULAR,
			TextSize = 12.5,
			TextColor3 = hex(0xa9c2d8),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "Most kills · fewest deaths breaks a tie",
			Parent = parent,
		})
		height += BOARD_KEY
	end
	return height
end

-- The report ------------------------------------------------------------------------------

-- Keep the result and the next run together without scrolling on a short phone.
local function phoneStats(
	holder: Frame,
	top: number,
	stats: BattleReport.Stats,
	previous: BattleReport.Stats?,
	improved: { [string]: boolean }
)
	local gap = 8
	local width = (PHONE_WIDTH - PHONE_SIDE * 2 - 2 * gap) / 3
	local labels = { "SURVIVED", BattleReport.phoneKillLabel(stats.kills, previous), "DAMAGE" }
	for i, key in { "longestLife", "kills", "damage" } do
		local record = improved[key]
		local x = PHONE_SIDE + (i - 1) * (width + gap)
		local box = HudKit.rect(
			holder,
			x,
			top,
			width,
			74,
			if record then hex(0x263855) else hex(0x0c203d),
			1,
			11
		)
		box.Name = key
		HudKit.stroke(
			if record then HudKit.GOLD else HudKit.PLATE_EDGE,
			1,
			if record then 0.15 else 0.6
		).Parent =
			box
		local color = if record then HudKit.GOLD else HudKit.TEXT_LABEL
		local indent = if record then 16 else 0
		if record then
			HudArt.icon(box, "star", Vector2.new(17, 19), 15, HudKit.GOLD)
		end
		UI.text(box, labels[i], indent, 7, width - indent, 24, 14, color, true, true).Name = "Label"
		local value = stats[key] or 0
		local words = if key == "longestLife"
			then BattleReport.duration(value)
			else BattleReport.thousands(value)
		UI.text(
			box,
			words,
			2,
			29,
			width - 4,
			40,
			if #words > 5 then 24 else 29,
			HudKit.WHITE,
			true,
			true
		).Name =
			"Value"
	end
end

-- Side by side so the actions stay within thumb reach in either orientation.
local function actions(
	parent: Frame,
	y: number,
	phone: boolean,
	onAgain: Action,
	onMenu: Action
): number
	local side = if phone then PHONE_SIDE else SIDE
	local height = if phone then PHONE_BUTTON_HEIGHT else BUTTON_HEIGHT
	local width = (if phone then PHONE_WIDTH else WIDTH) - side * 2
	local setupWidth = (width - 10) / (if phone then 2 else 3)
	local setupLeft = side + width - setupWidth
	local again = Parts.primaryButton(
		parent,
		Vector2.new(side, y),
		Vector2.new(setupLeft - side - 10, height),
		"PLAY AGAIN",
		nil,
		nil,
		nil,
		"again"
	)
	local setup = Parts.secondaryButton(
		parent,
		Vector2.new(setupLeft, y),
		Vector2.new(setupWidth, height),
		"MAIN MENU",
		false,
		"setup"
	)
	again.Name = "PlayAgain"
	setup.Name = "MainMenu"
	again.Activated:Connect(onAgain)
	setup.Activated:Connect(onMenu)
	return y + height
end

function HudReport.build(parent: Instance): Report
	-- The battle shows through, blurred and darkest at the edges (`dim_backdrop`).
	local backdrop = create("Frame", {
		Name = "ReportBackdrop",
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = parent,
	})
	HudBackdrop.dim(backdrop)
	local frame = create("Frame", {
		Name = "Report",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(WIDTH, 640),
		Visible = false,
		Parent = parent,
	})
	create("UIScale", { Parent = frame })
	-- The tags' widths, measured ahead so the boards lay out without waiting.
	task.spawn(function()
		for _, text in { "MVP", "YOU", "BOT" } do
			Parts.textWidth(text, HudKit.BOLD, 11)
		end
	end)
	local content: Frame? = nil

	local function hide()
		frame.Visible = false
		backdrop.Visible = false
	end

	local function show(result: Result, onSoloAgain: Action?, onSoloMenu: Action?)
		if content then
			content:Destroy()
		end
		local holder = create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Parent = frame,
		})
		content = holder
		-- The plate goes under everything; it is sized once the content's height is known.
		local plateHolder = create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Parent = holder,
		})

		local screen = (parent :: GuiObject).AbsoluteSize
		local compact = screen.Y > 0 and screen.Y <= COMPACT_SCREEN
		local solo = result.solo == true
		local mode = if solo then "SOLO ASSAULT" else "TEAM BATTLE"
		local viewer: ResultRow? = nil
		for _, row in result.rows do
			if (solo and not row.bot) or (row.userId ~= 0 and row.userId == player.UserId) then
				viewer = row
			end
		end
		local team = if viewer then viewer.team else 1
		local names = { Config.Teams[1].name, Config.Teams[2].name }
		local outcome, title, lede = BattleReport.outcome(result, team, names)
		local won = BattleReport.won(outcome)
		local early = result.endedEarly == true
		local light = bannerLight(outcome, team)

		-- One life lasts exactly as long as the solo run. Use its simulation clock
		-- so the pause tally, the final time and the longest-life record agree.
		local stats = BattleReport.statsOf(viewer, if solo then result.elapsed else nil)
		local previous = if viewer then viewer.previous else nil
		local best, improved, improvedCount = BattleReport.compareBests(previous, stats)
		local function again()
			-- Only a solo run restarts here. Shared rounds start on the room clock.
			hide()
			if solo and onSoloAgain then
				onSoloAgain()
			end
		end
		local function setup()
			hide()
			if solo and onSoloMenu then
				onSoloMenu()
			end
		end
		local function present(width: number, height: number)
			frame.Size = UDim2.fromOffset(width, height)
			HudKit.plate(plateHolder, UDim2.new(), Vector2.new(width, height), BANNER_CUT, nil)
			backdrop.Visible = true
			frame.Visible = true
		end
		if solo and Controls.phone(screen) then
			local width = PHONE_WIDTH - 2 * PHONE_SIDE
			local bannerBottom = 82
			banner(holder, PHONE_WIDTH, bannerBottom, outcome, light, early)
			local location = string.upper(result.mapName or "Solo Assault")
			if result.difficulty then
				location ..= "   ·   " .. string.upper(result.difficulty)
			end
			-- Keep the banner height and both action targets on short screens.
			local cause = BattleReport.phoneCause(outcome, result.cause)
			UI.text(
				holder,
				location,
				PHONE_SIDE,
				if cause then 1 else 8,
				width,
				22,
				14,
				HudKit.WHITE,
				true,
				true
			).Name =
				"Arena"
			UI.text(
				holder,
				title,
				PHONE_SIDE,
				if cause then 20 else 28,
				width,
				if cause then 40 else 46,
				if cause then 30 else 35,
				titleColor(outcome, team),
				true,
				true
			).Name =
				"Outcome"
			if cause then
				UI.text(holder, cause, PHONE_SIDE, 60, width, 20, 14, HudKit.GOLD_HOT, false, true).Name =
					"Cause"
			end
			phoneStats(holder, bannerBottom + 12, stats, previous, improved)
			local careerTop = bannerBottom + 98
			if improvedCount > 0 then
				local record = BattleReport.note(improvedCount, "", "")
				UI.text(
					holder,
					record or "",
					PHONE_SIDE,
					careerTop - 6,
					width,
					26,
					16,
					HudKit.GOLD,
					true,
					true
				).Name =
					"Records"
				careerTop += 26
			end
			HudCareer.result(
				holder,
				PHONE_SIDE,
				careerTop,
				width,
				if viewer then viewer.earned or 0 else 0,
				if viewer then viewer.reason else nil,
				if viewer then viewer.daily else nil,
				if viewer then viewer.mastery else nil,
				true,
				if viewer then viewer.postPoints else nil,
				nil,
				nil,
				if viewer then viewer.firstKO else nil
			)
			present(
				PHONE_WIDTH,
				actions(holder, careerTop + HudCareer.RESULT_HEIGHT, true, again, setup) + 16
			)
			return
		end
		local shots = if viewer then viewer.shots or 0 else 0
		local hits = if viewer then viewer.hits or 0 else 0
		local difficulty = Catalog.difficulty(result.difficulty or "")
		local noteRecord, noteText = BattleReport.note(
			improvedCount,
			result.mapName or "",
			if difficulty then difficulty.name else ""
		)

		-- The banner: the eyebrow, the title, the score plates and the lede.
		local width = WIDTH - 2 * SIDE
		local insetTop = if compact then 14 else 22
		local insetBottom = if compact then 12 else 18
		local titleSize = if compact then 56 else 72
		local eyebrowHeight = if early and not solo then EARLY_TAG_HEIGHT else 15
		-- The display face sets its capitals lower in the line than Impact's 0.95 line box,
		-- so the title rises by a tenth of its size.
		local titleTop = insetTop + eyebrowHeight + 6 - titleSize * 0.1
		local titleHeight = titleSize * 0.95
		local ledeTop = titleTop + titleHeight + 18
		local bannerBottom = ledeTop + LEDE_LINE + insetBottom
		banner(holder, WIDTH, bannerBottom, outcome, light, early)

		local eyebrow = create("Frame", {
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(SIDE, insetTop),
			Size = UDim2.fromOffset(0, eyebrowHeight),
			Parent = holder,
		}, {
			create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				Padding = UDim.new(0, 14),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		})
		local eyebrowText, setEyebrow =
			Parts.letters(eyebrow, HudKit.BOLD, 12, HudKit.WHITE, 2.4, 15)
		eyebrowText.LayoutOrder = 1
		setEyebrow(mode .. " · " .. string.upper(result.mapName or ""))
		fadeLetters(eyebrowText, 0.8)
		if early and not solo then
			local tag = create("Frame", {
				AutomaticSize = Enum.AutomaticSize.X,
				BackgroundColor3 = HudKit.WHITE,
				LayoutOrder = 2,
				Size = UDim2.fromOffset(0, EARLY_TAG_HEIGHT),
				Parent = eyebrow,
			}, {
				HudKit.corner(5),
				HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } }),
				create("UIPadding", {
					PaddingLeft = UDim.new(0, 10),
					PaddingRight = UDim.new(0, 10),
				}),
			})
			local _, setTag =
				Parts.letters(tag, HudKit.BOLD, 13, hex(0x1a2233), 1.6, EARLY_TAG_HEIGHT)
			setTag("ENDED EARLY")
		end

		local titleProps = {
			Position = UDim2.fromOffset(SIDE, titleTop),
			Size = UDim2.fromOffset(width, titleHeight),
			FontFace = HudKit.DISPLAY,
			TextSize = titleSize,
			TextColor3 = titleColor(outcome, team),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = title,
			Parent = holder,
		}
		if won then
			-- Pale over gold, split at the type's middle, on a drop 4 points down.
			local shade = table.clone(titleProps)
			shade.Position = UDim2.fromOffset(SIDE, titleTop + 4)
			shade.TextColor3 = HudKit.BLACK
			shade.TextTransparency = 0.7
			HudKit.label(shade)
			titleProps.TextColor3 = HudKit.WHITE
			local main = HudKit.label(titleProps)
			create("UIGradient", {
				Rotation = 90,
				Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, hex(0xfffbe6)),
					ColorSequenceKeypoint.new(0.499, hex(0xfffbe6)),
					ColorSequenceKeypoint.new(0.5, HudKit.GOLD_HOT),
					ColorSequenceKeypoint.new(1, HudKit.GOLD_HOT),
				}),
				Parent = main,
			})
		else
			HudKit.shadowed(titleProps)
		end
		if not solo then
			task.spawn(function()
				-- Measuring the plates' type can yield past a newer report.
				pcall(function()
					local plates = HudBattle.scorePlates(
						holder,
						Vector2.new(SIDE + width, titleTop + titleHeight / 2),
						result.scores,
						if viewer then team else 0
					)
					if content ~= holder then
						plates:Destroy()
					end
				end)
			end)
		end
		HudKit.label({
			Position = UDim2.fromOffset(SIDE, ledeTop),
			Size = UDim2.fromOffset(width, LEDE_LINE),
			TextSize = 14,
			TextColor3 = hex(0xe7f1fb),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextWrapped = true,
			Text = lede,
			Parent = holder,
		})

		-- The viewer's round beside the boards, both columns ending on one line.
		local bodyTop = bannerBottom + (if compact then 12 else 16)
		local teams: { { ResultRow } } = {}
		local mvp: number? = nil
		local youWidth, fill = width, 0
		if not solo then
			local rows: { BattleReport.Row } = result.rows :: any
			teams = {
				BattleReport.ranked(rows, 1) :: any,
				BattleReport.ranked(rows, 2) :: any,
			}
			mvp = BattleReport.mostValuable(rows)
			youWidth = (width - BODY_GAP) * 1.25 / 2.25
			fill = boardHeight(teams, mvp)
		end
		local you = recapBody(holder, Vector2.new(SIDE, bodyTop), youWidth, fill, {
			viewer = viewer,
			team = team,
			tiles = BattleReport.tiles(stats, best, improved, shots, hits),
			feats = BattleReport.feats(stats, shots, hits),
			details = BattleReport.details(stats, improved),
			progress = BattleReport.progress(
				stats.kills,
				if previous then previous.kills else nil,
				improved.kills == true,
				solo and viewer ~= nil and (viewer.earned or 0) > 0
			),
			noteRecord = noteRecord,
			noteText = noteText,
			compact = compact,
		})
		local boardLeft = SIDE + youWidth + BODY_GAP
		local body = if solo
			then you
			else math.max(
				you,
				board(
					holder,
					Vector2.new(boardLeft, bodyTop),
					SIDE + width - boardLeft,
					teams,
					mvp,
					you
				)
			)

		-- PLAY AGAIN and MAIN MENU.
		local y = bodyTop + body + (if compact then 14 else 22)
		if solo and viewer then
			HudCareer.result(
				holder,
				SIDE,
				y,
				width,
				viewer.earned or 0,
				viewer.reason,
				viewer.daily,
				viewer.mastery,
				true,
				viewer.postPoints,
				nil,
				nil,
				viewer.firstKO
			)
			y += HudCareer.RESULT_HEIGHT
		end
		present(WIDTH, actions(holder, y, false, again, setup) + (if compact then 18 else 24))
	end

	return { frame = frame, show = show, hide = hide }
end

return HudReport
