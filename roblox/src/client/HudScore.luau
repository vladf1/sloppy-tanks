-- The score bar and the corner toolbar (crates/desktop/src/ui/hud.rs `score_bar`,
-- `toolbar`): two team plates cut toward the clock between them, each with a bar racing
-- toward the score limit and your side in gold with a YOUR TEAM tab, and the clock with
-- the goal under it; and the glass toolbar in the top-right corner.

local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

local HudScore = {}

-- The desktop score bar (hud.rs): plate and clock widths for its fixed labels, the
-- plates' height and slant, the insets of the names and scores, and the YOUR TEAM tab.
local PLATE_WIDTH = 156
local CLOCK_WIDTH = 136
local SOLO_CLOCK_WIDTH = 188
local HEIGHT = 62
local SLANT = 16
local LABEL_INSET = 24
local SCORE_INSET = 18
local TAB_WIDTH = 118
local TAB_HEIGHT = 19
-- With the tab under a plate.
HudScore.SIZE = Vector2.new(2 * PLATE_WIDTH + CLOCK_WIDTH, HEIGHT + 26)

-- The toolbar's buttons and its plate's padding.
local BUTTON = 38
HudScore.TOOLBAR_TOP = 14

export type ScoreState = {
	scores: { number },
	limit: number,
	clock: string,
	overtime: boolean,
	yourTeam: number?,
	solo: boolean?,
	kills: number?,
	enemies: number?,
}

-- The plate's light-to-deep gradient with the gloss over its top 46% baked in: white at
-- a fifth over the top, fading out by 46%.
local function plateColors(light: Color3, deep: Color3): ColorSequence
	local stops = {}
	for _, t in { 0, 0.23, 0.46, 1 } do
		local gloss = if t < 0.46 then 0.2 * (1 - t / 0.46) else 0
		table.insert(stops, { t, light:Lerp(deep, t):Lerp(HudKit.WHITE, gloss) })
	end
	return HudKit.colors(stops)
end

local function teamPlate(parent: Instance, team: number, x: number)
	local colors = HudKit.TEAM_PLATES[team]
	local holder = create("Frame", {
		Name = if team == 1 then "Blue" else "Red",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(x, 0),
		Size = UDim2.fromOffset(PLATE_WIDTH, HEIGHT + 26),
		Parent = parent,
	})
	local group = HudKit.shapeGroup(
		holder,
		Vector2.new(PLATE_WIDTH, HEIGHT),
		create("UIGradient", { Rotation = 90, Color = plateColors(colors.light, colors.deep) })
	)
	HudKit.trapezoid(
		group,
		PLATE_WIDTH,
		HEIGHT,
		if team == 1 then SLANT else 0,
		if team == 2 then SLANT else 0
	)
	-- Your side's gold: a rim along the top over a glow fading down.
	local gold = create("Frame", {
		Name = "Gold",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(PLATE_WIDTH, HEIGHT),
		Visible = false,
		Parent = holder,
	})
	-- The gradient carries the gold; a gold fill under it would square the colour.
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(0, 3),
		Size = UDim2.fromOffset(PLATE_WIDTH, 13),
		Parent = gold,
	}, { HudKit.vgradient({ { 0, HudKit.GOLD } }, { { 0, 0.4 }, { 1, 0 } }) })
	HudKit.rect(gold, 0, 0, PLATE_WIDTH, 3, HudKit.GOLD)
	local middle = HEIGHT / 2 - 2
	local left = team == 1
	local name = HudKit.shadowed({
		AnchorPoint = Vector2.new(if left then 0 else 1, 0.5),
		Position = UDim2.fromOffset(
			if left then LABEL_INSET else PLATE_WIDTH - LABEL_INSET,
			middle
		),
		Size = UDim2.fromOffset(60, 18),
		FontFace = HudKit.BOLD,
		TextSize = 14,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = if left then Enum.TextXAlignment.Left else Enum.TextXAlignment.Right,
		Text = if left then "BLUE" else "RED",
		Parent = holder,
	})
	local score = HudKit.shadowed({
		AnchorPoint = Vector2.new(if left then 1 else 0, 0.5),
		Position = UDim2.fromOffset(
			if left then PLATE_WIDTH - SCORE_INSET else SCORE_INSET,
			middle
		),
		Size = UDim2.fromOffset(70, 44),
		FontFace = HudKit.DISPLAY,
		TextSize = 38,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = if left then Enum.TextXAlignment.Right else Enum.TextXAlignment.Left,
		Text = "0",
		Parent = holder,
	})
	-- The race bar fills from the clock's side.
	local trackLeft = if left then 22 else 8
	local trackWidth = PLATE_WIDTH - 30
	local track = HudKit.rect(holder, trackLeft, HEIGHT - 7, trackWidth, 3, hex(0x0a1428), 0.33, 2)
	local glow = create("Frame", {
		AnchorPoint = Vector2.new(if left then 1 else 0, 0.5),
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 0.7,
		Position = UDim2.new(if left then 1 else 0, if left then 1.5 else -1.5, 0.5, 0),
		Size = UDim2.new(0, 3, 1, 3),
		Parent = track,
	}, { HudKit.corner(3) })
	local fill = create("Frame", {
		AnchorPoint = Vector2.new(if left then 1 else 0, 0),
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromScale(if left then 1 else 0, 0),
		Size = UDim2.fromScale(0, 1),
		Parent = track,
	}, { HudKit.corner(2) })
	-- A gold tab under the plate names it YOUR TEAM.
	local tab = create("Frame", {
		Name = "YourTeam",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset((PLATE_WIDTH - TAB_WIDTH) / 2, HEIGHT + 9 - TAB_HEIGHT / 2),
		Size = UDim2.fromOffset(TAB_WIDTH, TAB_HEIGHT),
		Visible = false,
		Parent = holder,
	})
	local tabGroup = HudKit.shapeGroup(
		tab,
		Vector2.new(TAB_WIDTH, TAB_HEIGHT),
		HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } })
	)
	HudKit.trapezoid(tabGroup, TAB_WIDTH, TAB_HEIGHT, 8, 8)
	HudKit.label({
		Size = UDim2.fromScale(1, 1),
		TextSize = 12,
		TextColor3 = hex(0x10213a),
		Text = "YOUR TEAM",
		Parent = tab,
	})
	return {
		holder = holder,
		name = name,
		score = score,
		gold = gold,
		tab = tab,
		track = track,
		fill = fill,
		glow = glow,
	}
end

-- Builds the score bar in `parent`; returns its frame and an update function.
function HudScore.build(parent: Instance): (Frame, (ScoreState) -> ())
	local bar = create("Frame", {
		Name = "Score",
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromOffset(HudScore.SIZE.X, HudScore.SIZE.Y),
		Parent = parent,
	})
	local plates = {
		teamPlate(bar, 1, 0),
		teamPlate(bar, 2, PLATE_WIDTH + CLOCK_WIDTH),
	}
	-- The clock between the plates.
	local clock = create("Frame", {
		Name = "Clock",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(PLATE_WIDTH, 0),
		Size = UDim2.fromOffset(CLOCK_WIDTH, HEIGHT),
		Parent = bar,
	})
	local function face(width: number, cut: number)
		local group = HudKit.shapeGroup(
			clock,
			Vector2.new(width, HEIGHT),
			HudKit.vgradient({ { 0, hex(0x0f2140) }, { 1, hex(0x07111f) } })
		)
		HudKit.trapezoid(group, width, HEIGHT, 0, cut)
		return group
	end
	local teamFace = face(CLOCK_WIDTH, 0)
	local soloFace = face(SOLO_CLOCK_WIDTH, SLANT)
	local rule = HudKit.rect(clock, 0, HEIGHT - 1, CLOCK_WIDTH, 1, hex(0x9fd0ff), 0.2)
	local time = HudKit.shadowed({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0, 20),
		Size = UDim2.fromOffset(CLOCK_WIDTH, 34),
		FontFace = HudKit.DISPLAY,
		TextSize = 30,
		TextColor3 = HudKit.WHITE,
		Text = "5:00",
		Parent = clock,
	})
	local objective = HudKit.label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0, 42),
		Size = UDim2.new(1, 0, 0, 16),
		TextSize = 13,
		TextColor3 = HudKit.GOLD_HOT,
		Text = "",
		Parent = clock,
	})

	local shown: { [string]: any } = {}
	local function update(state: ScoreState)
		local limit = math.max(1, state.limit)
		local solo = state.solo == true
		local newMode = shown.solo ~= solo or shown.limit ~= limit
		if newMode then
			shown.solo = solo
			local width = if solo then SOLO_CLOCK_WIDTH else CLOCK_WIDTH
			bar.Size = if solo
				then UDim2.fromOffset(PLATE_WIDTH + width, HEIGHT)
				else UDim2.fromOffset(HudScore.SIZE.X, HudScore.SIZE.Y)
			teamFace.Visible, soloFace.Visible = not solo, solo
			clock.Size = UDim2.fromOffset(if solo then width - 12 else width, HEIGHT)
			rule.Size = UDim2.fromOffset(if solo then width - SLANT else width, 1)
			plates[1].name.Text = if solo then "KILLS" else "BLUE"
			plates[1].track.Visible = not solo
			plates[2].holder.Visible = not solo
		end
		if newMode or shown.overtime ~= state.overtime then
			objective.Text = if solo
				then "SURVIVE · ONE LIFE"
				elseif state.overtime then "OVERTIME"
				else `FIRST TO {limit} KOs`
		end
		for team, plate in plates do
			local score = if solo then state.kills or 0 else state.scores[team] or 0
			local scoreKey = "score" .. team
			local scoreChanged = shown[scoreKey] ~= score
			if scoreChanged then
				shown[scoreKey] = score
				plate.score.Text = tostring(score)
			end
			local yours = not solo and state.yourTeam == team
			local yoursKey = "yours" .. team
			if shown[yoursKey] ~= yours then
				shown[yoursKey] = yours
				plate.gold.Visible = yours
				plate.tab.Visible = yours
				plate.track.BackgroundColor3 = if yours then hex(0x1a1200) else hex(0x0a1428)
				plate.track.BackgroundTransparency = if yours then 1 - 0.54 else 1 - 0.33
				local ink = if yours then HudKit.GOLD_HOT else HudKit.WHITE
				plate.fill.BackgroundColor3 = ink
				plate.glow.BackgroundColor3 = ink
			end
			if scoreChanged or shown.limit ~= limit then
				local share = math.clamp(score / limit, 0, 1)
				plate.fill.Size = UDim2.fromScale(share, 1)
				-- The glow is the fill grown 1.5 px all round, so a side with no kills yet
				-- still shows it as a dot at the clock's end of its hairline.
				plate.glow.Size = UDim2.new(share, 3, 1, 3)
			end
		end
		shown.limit = limit
		if shown.clock ~= state.clock or shown.overtime ~= state.overtime then
			shown.clock, shown.overtime = state.clock, state.overtime
			-- Overtime waits for a kill: the clock says so, smaller and in red.
			time.Text = if state.overtime then "NEXT KILL" else state.clock
			HudKit.setTextSize(time, if state.overtime then 22 else 30)
			time.TextColor3 = if state.overtime then hex(0xff8a96) else HudKit.WHITE
		end
	end
	return bar, update
end

export type Tool = { icon: string, tip: string, action: () -> () }

-- The toolbar's icon ink: plain, under the pointer, and on a lit (gold) button.
local ICON_INK = hex(0xe9f2fb)
function HudScore.toolbar(parent: Instance, tools: { Tool }): (Frame, Vector2)
	local size = Vector2.new(BUTTON * #tools + 6, BUTTON + 6)
	local holder = create("Frame", {
		Name = "Toolbar",
		AnchorPoint = Vector2.new(1, 0),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	HudKit.plate(holder, UDim2.new(), size, 9, nil)

	for index, tool in tools do
		local x = 3 + (index - 1) * BUTTON
		local hover = HudKit.rect(holder, x + 1, 4, BUTTON - 2, BUTTON - 2, HudKit.WHITE, 0.08, 7)
		hover.Visible = false
		if index > 1 then
			HudKit.rect(holder, x, 3 + 9, 1, BUTTON - 18, hex(0x9fd0ff), 0.14)
		end
		local icon = HudIcons.make(
			holder,
			tool.icon,
			Vector2.new(x + BUTTON / 2, 3 + BUTTON / 2),
			20,
			ICON_INK
		)
		local button = create("TextButton", {
			Name = tool.tip,
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, 3),
			Size = UDim2.fromOffset(BUTTON, BUTTON),
			Text = "",
			Parent = holder,
		})
		local hovered = false
		local function paint()
			hover.Visible = hovered
			HudIcons.tint(icon, if hovered then HudKit.WHITE else ICON_INK)
		end
		button.MouseEnter:Connect(function()
			hovered = true
			paint()
		end)
		button.MouseLeave:Connect(function()
			hovered = false
			paint()
		end)
		if tool.icon == "menu" then
			local menu = icon
			local pause = HudIcons.make(
				holder,
				"pause",
				Vector2.new(x + BUTTON / 2, 3 + BUTTON / 2),
				20,
				ICON_INK
			)
			pause.Visible = false
			holder:GetAttributeChangedSignal("Solo"):Connect(function()
				local solo = holder:GetAttribute("Solo") == true
				menu.Visible = not solo
				pause.Visible = solo
				icon = if solo then pause else menu
				button.Name = if solo then "Pause (P)" else tool.tip
				paint()
			end)
		end
		button.Activated:Connect(tool.action)
	end
	return holder, size
end

-- The compact score pill in ui/hud.rs phone_score. No team names or progress
-- strips: the two scores, the clock and the goal share the top row of keys.
function HudScore.phone(parent: Instance): (Frame, (ScoreState) -> ())
	local bar = create("Frame", {
		Name = "PhoneScore",
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundColor3 = hex(0x07111f),
		Size = UDim2.fromOffset(168, 44),
		Visible = false,
		Parent = parent,
	}, { HudKit.corner(9), HudKit.stroke(hex(0x9fd0ff), 1, 0.75) })
	local function text(holder: Frame, top: number, height: number, size: number, color: Color3)
		return HudKit.label({
			Position = UDim2.fromOffset(0, top),
			Size = UDim2.new(1, 0, 0, height),
			TextSize = size,
			FontFace = if size > 12 then HudKit.DISPLAY else HudKit.BOLD,
			TextColor3 = color,
			Parent = holder,
		})
	end
	local scores, tags, rims, plates = {}, {}, {}, {}
	for side = 1, 2 do
		local plate = HudKit.rect(bar, if side == 1 then 0 else 120, 0, 48, 44, HudKit.WHITE, 1, 9)
		plates[side] = plate
		local light = if side == 1 then hex(0x2f8ff2) else hex(0xff5367)
		local deep = if side == 1 then hex(0x1252b0) else hex(0xb01b33)
		HudKit.vgradient({ { 0, light }, { 1, deep } }).Parent = plate
		rims[side] = HudKit.stroke(HudKit.GOLD, 2)
		rims[side].Parent = plate
		scores[side] = text(plate, 0, 28, 19, HudKit.WHITE)
		tags[side] = text(plate, 25, 16, 11, HudKit.GOLD_HOT)
		tags[side].Text = "YOU"
	end
	local time = text(bar, 2, 22, 16, HudKit.WHITE)
	local goal = text(bar, 24, 16, 10, HudKit.GOLD_HOT)
	-- The phone HUD samples every frame, but the displayed clock and
	-- scores usually stay unchanged for a second. Compare values, not tables.
	local shownSolo, shownTeam, shownClock, shownOvertime, shownLimit
	local shownBlue, shownRed
	return bar,
		function(state: ScoreState)
			local solo = state.solo == true
			local blue = if solo then state.kills or 0 else state.scores[1]
			local red = if solo then 0 else state.scores[2]
			if
				shownSolo == solo
				and shownTeam == state.yourTeam
				and shownClock == state.clock
				and shownOvertime == state.overtime
				and shownLimit == state.limit
				and shownBlue == blue
				and shownRed == red
			then
				return
			end
			shownSolo, shownTeam, shownClock = solo, state.yourTeam, state.clock
			shownOvertime, shownLimit = state.overtime, state.limit
			shownBlue, shownRed = blue, red
			bar.Size = UDim2.fromOffset(if solo then 120 else 168, 44)
			plates[2].Visible = not solo
			time.Position = UDim2.fromOffset(if solo then 24 else 0, 2)
			goal.Position = UDim2.fromOffset(if solo then 24 else 0, 24)
			for side = 1, 2 do
				local yours = not solo and side == state.yourTeam
				rims[side].Enabled = yours
				tags[side].Text = if solo then "KILLS" else "YOU"
				tags[side].Visible = solo or yours
				scores[side].Position = UDim2.fromOffset(0, if solo or yours then 0 else 8)
				scores[side].Text = tostring(if side == 1 then blue else red)
			end
			time.Text = if state.overtime then "OT" else state.clock
			goal.Text = if solo
				then "SURVIVE"
				elseif state.overtime then "NEXT KO"
				else tostring(state.limit) .. " KOs"
		end
end

return HudScore
