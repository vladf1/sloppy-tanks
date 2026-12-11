-- The menus over the battle: Battle Setup (crates/desktop/src/ui/setup.rs `sheet`: the
-- glass sheet with the logo and the Settings gear, YOUR TANK and its showroom cards, the
-- room's tab over MAP, BATTLE and DIFFICULTY, GO and the key strip), the respawn card
-- (respawn.rs: who wrecked the tank, the countdown ring and the next tank) and the
-- round's report.
--
-- In Team Battle, players share one room, as in the original's multiplayer game. Its
-- longest-connected player hosts it, and the host's MAP and DIFFICULTY steer the room
-- (Match.pickMap, Match.setDifficulty). Solo Assault keeps those choices local until GO.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Config = require(Shared:WaitForChild("Config"))
local Layout = require(Shared:WaitForChild("Layout"))
local Net = require(Shared:WaitForChild("Net"))

local HudArt = require(script.Parent.HudArt)
local HudBackdrop = require(script.Parent.HudBackdrop)
local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)
local Phone = require(script.Parent.HudPhoneSetup)
local Tablet = require(script.Parent.HudTabletSetup)
local HudReport = require(script.Parent.HudReport)
local HudSettings = require(script.Parent.HudSettings)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudMenus = {}
-- Opens Settings over the sheet (the battle sheet's SETTINGS uses it too); `onClosed`
-- runs when it closes. Battle Setup builds Settings, so this works once it is set up.
HudMenus.openSettings = function(_onClosed: (() -> ())?) end
-- Opens Battle Setup for a player of `team` (the battle report's BATTLE SETUP uses it),
-- once it is set up.
HudMenus.openSetup = function(_team: number) end

-- The tank cards' classes (crates/web/src/catalog.rs `TANK_CARDS`).
local TANK_CARDS = {
	Scout = { class = "Light scout", color = hex(0x5fd8ff) },
	Balanced = { class = "Balanced tank", color = hex(0xffcf38) },
	Heavy = { class = "Heavy tank", color = hex(0xff8a4c) },
}
local KM_PER_HOUR = 3.6

-- What wrecked a tank, as the respawn card names it (feedback.rs `damage_label`).
local DAMAGE_LABELS = require(Shared:WaitForChild("BattleReport")).DAMAGE_LABELS

local function hitPoints(id: string): number
	return Config.Vehicles[id].health
end

local function kmPerHour(id: string): number
	return math.floor(Config.Vehicles[id].speed / Config.M * KM_PER_HOUR + 0.5)
end

-- A tank's stat as a share of the most any tank has.
local function shareOfMost(id: string, stat: (string) -> number): number
	local most = 1
	for _, other in Config.VehicleOrder do
		most = math.max(most, stat(other))
	end
	return stat(id) / most
end

export type Card = {
	frame: Frame,
	button: TextButton,
	setSelected: (boolean) -> (),
	-- Fills the picture once its image has loaded; returns whether it has.
	refresh: (number) -> boolean,
}

-- A tank card (setup.rs `vehicle_card`): a little showroom with a spotlight on the tank,
-- its name and class, and its hull and speed as bars; the chosen tank glows gold.
-- `compact` is the respawn card's, which marks the chosen tank NEXT instead of a class.
local function vehicleCard(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	id: string,
	compact: boolean,
	weight: number?
): Card
	local w, h = size.X, size.Y
	local stats = Config.Vehicles[id]
	local card = TANK_CARDS[id]
	local frame = create("Frame", {
		Name = id,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	})
	local glow = HudKit.rect(frame, -4, -4, w + 8, h + 8, HudKit.GOLD, 0.12, 14)
	local room = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = frame,
	}, { HudKit.corner(10) })
	local roomGradient = HudKit.vgradient({ { 0, HudKit.WHITE } })
	roomGradient.Parent = room
	-- The spotlight: a soft ellipse round the stage; `paint` recolours it.
	local _, paintSpot = Parts.radial(
		room,
		Vector2.new(w / 2, h * 0.42),
		Vector2.new(w * 0.6, h * 0.55),
		HudKit.WHITE,
		0
	)
	local tall = not compact and not weight and h >= 185
	local padding = if compact or weight then 10 else 14
	HudKit.shadowed({
		Position = UDim2.fromOffset(padding, if weight and h < 110 then 5 else 10),
		Size = UDim2.fromOffset(w - 2 * padding, if weight then 20 else if compact then 24 else 28),
		FontFace = HudKit.DISPLAY,
		TextSize = if weight then 17 else if compact then 20 else 24,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = stats.name,
		Parent = frame,
	})
	local nextPill: Frame? = nil
	local classTag: Frame? = nil
	local classDot: Frame? = nil
	local classText: TextLabel? = nil
	local picture: Frame
	if weight then
		picture = Phone.showroom(frame, size, weight, card.color)
	elseif compact then
		nextPill = HudKit.rect(frame, w - 61, 10, 51, 19, HudKit.GOLD, 1, 4)
		HudKit.label({
			Size = UDim2.fromScale(1, 1),
			TextSize = 12,
			TextColor3 = hex(0x10213a),
			Text = "NEXT",
			Parent = nextPill,
		})
	else
		-- The class tag, led by a dot in the class's colour.
		local tag = create("Frame", {
			AnchorPoint = Vector2.new(if tall then 0 else 1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundColor3 = HudKit.WHITE,
			Position = if tall
				then UDim2.fromOffset(padding, 44)
				else UDim2.fromOffset(w - padding, 15),
			Size = UDim2.fromOffset(0, 19),
			Parent = frame,
		}, {
			HudKit.corner(5),
			create("UIPadding", { PaddingLeft = UDim.new(0, 18), PaddingRight = UDim.new(0, 8) }),
		})
		classDot = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = card.color,
			Position = UDim2.new(0, -8, 0.5, 0),
			Size = UDim2.fromOffset(6, 6),
			Parent = tag,
		}, { HudKit.round() })
		classText = HudKit.label({
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 19),
			TextSize = 11,
			Text = string.upper(card.class),
			Parent = tag,
		})
		classTag = tag
	end
	if not weight then
		-- The stage the tank stands on, under the name line.
		local stage = if compact
			then { x = 6, y = 31, w = w - 12, h = h - 31 - 40 }
			else { x = w * 0.075, y = if tall then 58 else 25, w = w * 0.85, h = 96 }
		-- The tank's soft ground shadow, as wide as the tank the card shows.
		local scale = Parts.cardTankScale(id, compact) / 1.05
		Parts.radial(
			frame,
			Vector2.new(stage.x + stage.w / 2, stage.y + stage.h * 0.88),
			Vector2.new(stage.h * 1.2 * scale, stage.h * 0.16),
			hex(0x020a14),
			0.55,
			nil,
			1
		)
		picture = Parts.tankPicture(frame, stage.x, stage.y, stage.w, stage.h)
		-- Hull and speed as bars that fill by each tank's share of the best.
		local specTop = h - 26 - 11
		local half = (w - 2 * padding - 16) / 2
		local thickness = if compact then 6 else 4
		local rows = {
			{
				hitPoints(id) .. " HIT POINTS",
				shareOfMost(id, hitPoints),
				hex(0x6fc6ff),
				hex(0xb8e4ff),
			},
			{ kmPerHour(id) .. " KM/H", shareOfMost(id, kmPerHour), HudKit.GOLD_HOT, HudKit.GOLD },
		}
		for index, row in rows do
			local x = padding + (index - 1) * (half + 16)
			local right = index == 2
			HudKit.label({
				Position = UDim2.fromOffset(x, specTop + 4),
				Size = UDim2.fromOffset(half, 16),
				TextSize = 11,
				TextColor3 = hex(0xdbe9f6),
				TextXAlignment = if right
					then Enum.TextXAlignment.Right
					else Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Text = row[1],
				Parent = frame,
			})
			local track = HudKit.rect(frame, x, specTop + 24, half, thickness, HudKit.WHITE, 0.1, 2)
			create("Frame", {
				AnchorPoint = Vector2.new(if right then 1 else 0, 0),
				BackgroundColor3 = HudKit.WHITE,
				Position = UDim2.fromScale(if right then 1 else 0, 0),
				Size = UDim2.fromScale(row[2], 1),
				Parent = track,
			}, { HudKit.hgradient({ { 0, row[3] }, { 1, row[4] } }) })
		end
	end
	local ring = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(1, 1),
		Size = UDim2.new(1, -2, 1, -2),
		Parent = frame,
	}, { HudKit.corner(9) })
	local ringStroke = HudKit.stroke(hex(0x9fd0ff), 1, 0.87)
	ringStroke.Parent = ring
	local button = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = frame,
	})
	local selected = false
	local hovered = false
	-- The showroom's glass (setup.rs `showroom`): lit gold when chosen, lifted 2 px and
	-- brighter under the pointer.
	local function paint()
		local top, bottom, spot, spotAlpha
		if selected then
			top, bottom, spot, spotAlpha = hex(0x1f4a80), hex(0x0e2546), hex(0xffd36a), 0.23
		elseif hovered then
			top, bottom, spot, spotAlpha = hex(0x183a6a), hex(0x0c1d3a), hex(0x4f93db), 0.33
		else
			top, bottom, spot, spotAlpha = hex(0x14305a), hex(0x0a1830), hex(0x3d7cc2), 0.27
		end
		local band = 10 / h
		roomGradient.Color =
			HudKit.colors({ { 0, top }, { band, top }, { 1 - band, bottom }, { 1, bottom } })
		paintSpot(spot, spotAlpha)
		glow.Visible = selected
		ringStroke.Color = if selected then HudKit.GOLD else hex(0x9fd0ff)
		ringStroke.Thickness = if selected then 2 else 1
		ringStroke.Transparency = if selected then 0 else 0.87
		frame.Position =
			UDim2.fromOffset(position.X, position.Y - (if hovered and not selected then 2 else 0))
		if nextPill then
			nextPill.Visible = selected
		end
		if classTag and classDot and classText then
			classTag.BackgroundColor3 = if selected then HudKit.GOLD else HudKit.WHITE
			classTag.BackgroundTransparency = if selected then 0 else 0.93
			classDot.BackgroundColor3 = if selected then hex(0x1a2233) else card.color
			classText.TextColor3 = if selected then hex(0x1a2233) else hex(0xcfe3f5)
		end
	end
	button.MouseEnter:Connect(function()
		hovered = true
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	paint()
	return {
		frame = frame,
		button = button,
		setSelected = function(value: boolean)
			if selected ~= value then
				selected = value
				paint()
			end
		end,
		refresh = function(team: number): boolean
			return Parts.fillPreview(
				picture,
				id,
				team,
				nil,
				if weight
					then Parts.cardTankScale(id, true) * 1.1 / 1.05
					elseif compact then Parts.cardTankScale(id, true)
					else nil
			)
		end,
	}
end

-- The logo (`.setup-brand`, icons.rs `Art::logo`): the original's picture, its words in
-- Anton's outlines, rasterized from its paths (HudArt). Until it is in, or where the
-- client makes no EditableImages, SLOPPY over a gold TANKS in Roblox's type stands in,
-- tilted a little, each word over its hard drop.
local function logo(parent: Instance, position: Vector2)
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Rotation = -4,
		Size = UDim2.fromOffset(110, 58),
		Parent = parent,
	})
	for _, word in
		{
			{ "SLOPPY", 27, 0, HudKit.WHITE, hex(0x0b1a30) },
			{ "TANKS", 41, 18, HudKit.GOLD, hex(0x7a4a0a) },
		}
	do
		for _, drop in { 3, 0 } do
			HudKit.label({
				Position = UDim2.fromOffset(0, word[3] + drop),
				Size = UDim2.fromOffset(140, word[2]),
				FontFace = HudKit.DISPLAY,
				TextSize = word[2],
				TextColor3 = if drop > 0 then word[5] else word[4],
				TextXAlignment = Enum.TextXAlignment.Left,
				Text = word[1],
				Parent = holder,
			})
		end
	end
	HudArt.logo(parent, position, function(ready: boolean)
		if ready then
			holder:Destroy()
		end
	end)
end

-- The key strip (setup.rs `key_strip`, `KEY_STRIP`): key caps and what they do, one line
-- centred under the sheet; on a touch screen, the touch line (`TOUCH_STRIP`). The keys
-- are this place's: T opens Battle Setup, as the original's Esc opens its controls.
local KEY_STRIP = {
	{ { "W", "A", "S", "D" }, "Drive" },
	{ { "Mouse" }, "Aim" },
	{ { "Left click" }, "Fire" },
	{ { "Right click" }, "Mine" },
	{ { "1-5", "Q", "E" }, "Ammo" },
	{ { "T" }, "Tank" },
}
local TOUCH_STRIP = {
	{ { "Left stick" }, "Drive" },
	{ { "Touch the arena" }, "Aim & fire" },
	{ { "Mine button" }, "Mine" },
	{ { "Eye button" }, "First person" },
}
-- The caps' and labels' sizes (`KEY_SIZE`, `KEY_LABEL_SIZE`), the room after a cap and
-- before a label, and between hints (`KEY_HINT_GAP`).
local KEY_SIZE = 12
local KEY_LABEL_SIZE = 13
local KEY_GAP = 3
local KEY_LABEL_GAP = 7
local KEY_HINT_GAP = 18
-- A cap's room each side of its label and its least width (`paint::kbd_width`).
local KEY_PADDING = 8
local KEY_MIN_WIDTH = 24

local function keyStrip(parent: Instance, center: Vector2, touch: boolean?)
	local hints = if touch
			or (UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled)
		then TOUCH_STRIP
		else KEY_STRIP
	local strip = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(0, 28),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, KEY_GAP),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local order = 0
	local capHeight = KEY_SIZE * 1.3 + 10
	for index, item in hints do
		for _, key in item[1] do
			order += 1
			-- The cap (`paint::kbd_width`: the text and 8 each side, at least 24 wide) is a
			-- face over its shade a pixel lower. The face holds the letter as a child: a
			-- UIGradient tints its parent's text too, so a label could not carry it. Only
			-- the face sizes the cell: a child sized from the cell would widen it.
			local cell = create("Frame", {
				LayoutOrder = order,
				AutomaticSize = Enum.AutomaticSize.X,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(0, capHeight + 1),
				Parent = strip,
			})
			create("Frame", {
				BackgroundColor3 = hex(0x050c18),
				Position = UDim2.fromOffset(0, 1),
				Size = UDim2.new(1, 0, 0, capHeight),
				ZIndex = 1,
				Parent = cell,
			}, { HudKit.corner(4) })
			local face = create("Frame", {
				AutomaticSize = Enum.AutomaticSize.X,
				BackgroundColor3 = HudKit.WHITE,
				Size = UDim2.fromOffset(0, capHeight),
				ZIndex = 2,
				Parent = cell,
			}, {
				HudKit.corner(4),
				HudKit.vgradient({ { 0, hex(0x3d659e) }, { 1, hex(0x1f3b66) } }),
				HudKit.stroke(hex(0x8bb9dc), 1, 0.6),
				create("UIPadding", {
					PaddingLeft = UDim.new(0, KEY_PADDING),
					PaddingRight = UDim.new(0, KEY_PADDING),
				}),
			})
			local letter = HudKit.label({
				AutomaticSize = Enum.AutomaticSize.X,
				Size = UDim2.fromScale(0, 1),
				TextSize = KEY_SIZE,
				TextColor3 = HudKit.WHITE,
				Text = key,
				ZIndex = 3,
				Parent = face,
			})
			-- The minimum goes on the letter: an automatically sized frame applies its
			-- own minimum before adding its padding, which made every one-letter cap 40.
			create("UISizeConstraint", {
				MinSize = Vector2.new(KEY_MIN_WIDTH - 2 * KEY_PADDING, 0),
				Parent = letter,
			})
		end
		order += 1
		local label = HudKit.label({
			LayoutOrder = order,
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, capHeight),
			TextSize = KEY_LABEL_SIZE,
			TextColor3 = hex(0xdbe8f4),
			Text = item[2],
			Parent = strip,
		})
		create("UIPadding", {
			PaddingLeft = UDim.new(0, KEY_LABEL_GAP - KEY_GAP),
			PaddingRight = UDim.new(0, if index < #hints then KEY_HINT_GAP - KEY_GAP else 0),
			Parent = label,
		})
	end
end

-- The sheet's glass (setup.rs `sheet_glass`) under the whole sheet: its soft shadow and
-- faint blue glow, the gradient pane, its hairline and the light along its top.
local function sheetGlass(parent: Instance, rect: Rect)
	local w, h = rect.Width, rect.Height
	-- Its soft drop shadow (`0 40px 140px #000c`) and the faint blue glow round it.
	HudArt.softShadow(
		parent,
		rect.Min,
		Vector2.new(w, h),
		16,
		Vector2.new(0, 40),
		200,
		HudKit.BLACK,
		0.7
	)
	HudArt.softShadow(
		parent,
		rect.Min,
		Vector2.new(w, h),
		16,
		Vector2.zero,
		170,
		hex(0x2a6fd0),
		0.13
	)
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(rect.Min.X, rect.Min.Y),
		Size = UDim2.fromOffset(w, h),
		Parent = parent,
	}, {
		HudKit.corner(16),
		HudKit.vgradient(
			{ { 0, hex(0x12294c) }, { 0.6, hex(0x091629) }, { 1, hex(0x070f1f) } },
			{ { 0, 0.9 }, { 0.6, 0.94 }, { 1, 0.96 } }
		),
		HudKit.stroke(hex(0xa9d4ff), 1, 0.82),
	})
	HudKit.rect(parent, rect.Min.X + 16, rect.Min.Y, w - 32, 1, HudKit.WHITE, 0.11)
end

export type SoloOptions = { mapId: string, difficulty: string }

export type Setup = {
	frame: Frame,
	open: (boolean, string?, number, SoloOptions?) -> (),
	showError: (string) -> (),
	layout: (Vector2, boolean, boolean) -> Vector2,
	close: () -> (),
	isOpen: () -> boolean,
}

-- Battle Setup's sheet (setup.rs `sheet`) on its 1280 × 800 design canvas: the frame's
-- box is the sheet's (`FRAME`), and every part sits at the original's design coordinates.
local DESIGN = Vector2.new(1280, 800)
local FRAME = Rect.new(32.5, 25.25, 1247.5, 774.75)
local SETUP_SIZE = Vector2.new(FRAME.Width, FRAME.Height)
HudMenus.SETUP_SIZE = SETUP_SIZE
-- Where the parts sit (`TANK_TAB`, `TANK_WELL`, `PANELS`, the corner plate's right end)
-- and the gap between map cards (`CARD_GAP`).
local TANK_TAB = Rect.new(60, 135, 304, 195)
local TANK_WELL = Rect.new(60, 194, 331, 708)
local PANELS = Rect.new(350, 194, 1220, 708)
local CORNER_PLATE = Vector2.new(1175, 64)
local CARD_GAP = 7
-- The panels' inside (`PANELS` less 14), the right column's width and the gap before it.
local INNER = Rect.new(PANELS.Min.X + 14, PANELS.Min.Y + 14, PANELS.Max.X - 14, PANELS.Max.Y - 14)
local RIGHT_WIDTH = 302
local RIGHT_LEFT = INNER.Max.X - RIGHT_WIDTH
local LEFT_WIDTH = RIGHT_LEFT - 22 - INNER.Min.X

-- What the room's state says Battle Setup shows: the map in play, the host's pending
-- pick, the difficulty, who hosts and the score limit (Match publishes them).
type Room = {
	returning: boolean,
	current: string,
	picked: string,
	difficulty: string,
	hostId: number,
	hostName: string,
	scoreLimit: number,
}

local function room(): Room
	local match = ReplicatedStorage:FindFirstChild("Match")
	local function attribute(name: string, default: any): any
		local value = match and match:GetAttribute(name)
		return if value == nil then default else value
	end
	return {
		returning = attribute("Solo", false),
		current = attribute("MapId", Layout.order[1]),
		picked = attribute("PickedMapId", ""),
		difficulty = attribute("Difficulty", Config.BotDifficulty),
		hostId = attribute("HostUserId", 0),
		hostName = attribute("HostName", ""),
		scoreLimit = attribute("ScoreLimit", Config.Match.scoreLimit),
	}
end

-- The maps a room offers: the rotation's, and the extra levels where the server's
-- `ExtraLevels` attribute adds them (as the original offers them with `--debug`).
local function offeredMaps(): { string }
	local list = table.clone(Layout.order)
	if workspace:GetAttribute("ExtraLevels") == true then
		for _, id in Layout.extraOrder do
			table.insert(list, id)
		end
	end
	return list
end

-- How often and how long an open sheet looks again for the tanks its pictures clone.
local PREVIEW_RETRY_SECONDS = 0.5
local PREVIEW_TRIES = 120

local function send(payload: { [string]: any })
	Net.remote("Command"):FireServer(payload)
end

function HudMenus.setup(parent: Instance, onDeploy: (string, SoloOptions?) -> ()): Setup
	-- The dusk battlefield under the sheet (`backdrop::backdrop`).
	local _, showBackdropWith = HudBackdrop.setup(parent :: GuiObject)
	local frame = create("Frame", {
		Name = "BattleSetup",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(SETUP_SIZE.X, SETUP_SIZE.Y),
		Visible = false,
		Parent = parent,
	})
	create("UIScale", { Parent = frame })
	showBackdropWith(frame)
	local canvas = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(-FRAME.Min.X, -FRAME.Min.Y),
		Size = UDim2.fromOffset(DESIGN.X, DESIGN.Y),
		Parent = frame,
	})
	local settings = HudSettings.build(parent)
	HudMenus.openSettings = settings.open
	sheetGlass(canvas, FRAME)
	-- Where the page's sheet puts `.setup-brand` at 1280 × 800.
	logo(canvas, Vector2.new(71, 53))
	Parts.cornerGear(canvas, CORNER_PLATE.X, CORNER_PLATE.Y).Activated:Connect(function()
		settings.open()
	end)

	-- The tank column; its tab covers the tray's edge.
	Parts.tray(
		canvas,
		TANK_WELL.Min.X,
		TANK_WELL.Min.Y,
		TANK_WELL.Width,
		TANK_WELL.Height,
		true,
		false
	)
	Parts.folderTab(
		canvas,
		TANK_TAB.Min.X,
		TANK_TAB.Min.Y,
		TANK_TAB.Width,
		TANK_TAB.Height,
		hex(0x9fd0ff),
		0.4
	)
	HudKit.rect(canvas, TANK_TAB.Min.X + 16, TANK_TAB.Min.Y + 18, 6, 24, HudKit.GOLD, 1, 3)
	HudKit.label({
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.fromOffset(TANK_TAB.Min.X + 34, TANK_TAB.Min.Y + 31),
		Size = UDim2.fromOffset(200, 30),
		FontFace = HudKit.DISPLAY,
		TextSize = 23,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "YOUR TANK",
		Parent = canvas,
	})
	local cards: { [string]: Card } = {}
	local touchView: Phone.View? = nil
	local firstPick = true
	local previewTeam = 1
	local chosen = Config.VehicleOrder[2]
	local function choose(id: string)
		chosen = id
		if touchView then
			touchView.selectTank(id)
		end
		for other, card in cards do
			card.setSelected(other == id)
		end
	end
	for index, id in Config.VehicleOrder do
		local card = vehicleCard(
			canvas,
			Vector2.new(72, 206 + (index - 1) * 165.5),
			Vector2.new(246, 158),
			id,
			false
		)
		card.button.Activated:Connect(function()
			choose(id)
		end)
		cards[id] = card
	end
	choose(chosen)

	-- The active play tab follows the battle format selected below.
	Parts.tray(canvas, PANELS.Min.X, PANELS.Min.Y, PANELS.Width, PANELS.Height, true, false)
	local tabWidth = (PANELS.Width - 6) / 2
	local setTabLine = Parts.playTab(canvas, PANELS.Min.X, 135, tabWidth, 60)

	-- MAP across the panel. In Team Battle, guests see the host's pick fixed.
	local mapNote = Parts.sectionLabel(canvas, Vector2.new(INNER.Min.X, 208), "MAP")
	Parts.well(canvas, INNER.Min.X, 235, INNER.Width, 82)
	local mapRow = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(INNER.Min.X + 5, 240),
		Size = UDim2.fromOffset(INNER.Width - 10, 72),
		Parent = canvas,
	})
	local mapCards: { [string]: Parts.MapCardView } = {}
	-- A host's click shows at once, ahead of the room's answer.
	local pendingMap: string? = nil
	local pendingDifficulty: string? = nil
	local refresh: () -> () = function() end
	local solo = false
	local draft: SoloOptions? = nil
	local message: string? = nil

	-- Extra levels are Team Battle only (catalog.rs unavailable_on). A guest
	-- can start Solo even if the host has chosen one of those levels.
	local function soloDraft(mapId: string, difficulty: string): SoloOptions
		return {
			mapId = if table.find(Layout.order, mapId) then mapId else Layout.order[1],
			difficulty = if Catalog.difficulty(difficulty)
				then difficulty
				else Config.BotDifficulty,
		}
	end

	local function pickMode(single: boolean)
		if not firstPick or solo == single then
			return
		end
		if single and not draft then
			local state = room()
			draft = soloDraft(
				pendingMap or (if state.picked ~= "" then state.picked else state.current),
				pendingDifficulty or state.difficulty
			)
		end
		solo = single
		message = nil
		refresh()
	end

	local function pickMap(id: string)
		if solo then
			if draft and table.find(Layout.order, id) then
				draft.mapId = id
				refresh()
			end
		elseif not room().returning and room().hostId == player.UserId then
			pendingMap = id
			send({ kind = "map", id = id })
			refresh()
		end
	end

	local function pickDifficulty(id: string)
		if solo then
			if draft then
				draft.difficulty = id
				refresh()
			end
		elseif not room().returning and room().hostId == player.UserId then
			pendingDifficulty = id
			send({ kind = "difficulty", value = id })
			refresh()
		end
	end

	local function buildMaps()
		for _, child in mapRow:GetChildren() do
			child:Destroy()
		end
		table.clear(mapCards)
		local list = offeredMaps()
		local count = #list
		local width = (mapRow.Size.X.Offset - CARD_GAP * (count - 1)) / count
		for index, id in list do
			local info = Layout.maps[id]
			local card = Catalog.MAP_CARDS[id]
			local view = Parts.mapCard(
				mapRow,
				Vector2.new((index - 1) * (width + CARD_GAP), 0),
				Vector2.new(width, 72),
				id,
				info.name,
				card.shortDescription or card.description,
				hex(card.tint),
				info.extra
			)
			view.button.Activated:Connect(function()
				pickMap(id)
			end)
			mapCards[id] = view
		end
	end
	buildMaps()

	-- BATTLE: two posters down the panel's height.
	Parts.sectionLabel(canvas, Vector2.new(INNER.Min.X, 330), "BATTLE")
	Parts.well(canvas, INNER.Min.X, 357, LEFT_WIDTH, 693 - 357)
	local posterWidth = (LEFT_WIDTH - 16) / 2
	local posters: { Parts.BattleCardView } = {}
	for index, format in Catalog.BATTLE_FORMATS do
		posters[index] = Parts.battleCard(
			canvas,
			Vector2.new(INNER.Min.X + 5 + (index - 1) * (posterWidth + 6), 362),
			Vector2.new(posterWidth, 326),
			format.name,
			format.id == "Team"
		)
		local button = posters[index].button
		button.Name = format.name
		button.Activated:Connect(function()
			pickMode(format.id == "Solo")
		end)
	end

	-- DIFFICULTY, and GO under it.
	local difficultyNote = Parts.sectionLabel(canvas, Vector2.new(RIGHT_LEFT, 330), "DIFFICULTY")
	Parts.well(canvas, RIGHT_LEFT, 357, RIGHT_WIDTH, 618 - 357)
	local segments: { [string]: Parts.DifficultyView } = {}
	for index, option in Catalog.DIFFICULTY_OPTIONS do
		local segment = Parts.difficultySegment(
			canvas,
			Vector2.new(RIGHT_LEFT + 5, 362 + (index - 1) * 85.5),
			Vector2.new(RIGHT_WIDTH - 10, 79),
			index,
			option.name,
			option.detail
		)
		segment.button.Activated:Connect(function()
			pickDifficulty(option.id)
		end)
		segments[option.id] = segment
	end
	-- GO's type (`GO_LETTERING`: the display face at 40 with 4 between letters).
	local go, setGoText = Parts.primaryButton(
		canvas,
		Vector2.new(RIGHT_LEFT, 631),
		Vector2.new(RIGHT_WIDTH, 62),
		"GO!",
		HudKit.DISPLAY,
		40,
		4
	)

	HudKit.rect(
		canvas,
		TANK_WELL.Min.X,
		722,
		PANELS.Max.X - TANK_WELL.Min.X,
		1,
		hex(0x9fd0ff),
		0.12
	)
	keyStrip(canvas, Vector2.new(DESIGN.X / 2, 745))

	-- The room's state into the sheet: the tab's line, who picks, the maps and the level.
	refresh = function()
		local state = room()
		local isHost = not state.returning and state.hostId == player.UserId
		local players = #Players:GetPlayers()
		setTabLine(
			solo,
			if solo
				then "Solo Assault"
				else string.format(
					"Online room · %d player%s",
					players,
					if players == 1 then "" else "s"
				)
		)
		mapNote.TextColor3 = if message then hex(0xffafb2) else hex(0xd3e7f5)
		if message then
			mapNote.Text = message
			difficultyNote.Text = ""
		elseif solo then
			mapNote.Text = if workspace:GetAttribute("ExtraLevels")
				then "Standard maps only"
				else ""
			difficultyNote.Text = ""
		elseif state.returning then
			mapNote.Text = "Join a public room · the host picks the map"
			difficultyNote.Text = "The host’s pick"
		elseif isHost then
			mapNote.Text = "You host this room · your pick plays next"
			difficultyNote.Text = ""
		else
			local host = if state.hostName ~= "" then state.hostName else "The host"
			mapNote.Text = host .. " hosts this room · their pick plays next"
			difficultyNote.Text = "The host's pick"
		end
		if
			pendingMap
			and (state.picked == pendingMap or (state.picked == "" and state.current == pendingMap))
		then
			pendingMap = nil
		end
		if pendingDifficulty == state.difficulty then
			pendingDifficulty = nil
		end
		local localPick = if solo then draft else nil
		local map = Layout.maps[state.current]
		local teamSize = if map then map.rules.teamSize else Config.Match.teamSize
		local choices: Parts.Choices = {
			mapNote = mapNote.Text,
			teamDetail = string.format(
				Catalog.BATTLE_FORMATS[1].detail,
				teamSize,
				teamSize,
				state.scoreLimit
			),
			first = firstPick,
			solo = solo,
			canPick = solo or isHost,
			current = state.current,
			picked = if localPick
				then localPick.mapId
				else pendingMap or (if state.picked ~= "" then state.picked else state.current),
			difficulty = if localPick
				then localPick.difficulty
				else pendingDifficulty or state.difficulty,
			message = message,
		}
		for id, card in mapCards do
			card.set(Parts.mapState(id, Layout.maps[id].extra, choices))
		end
		for index, format in Catalog.BATTLE_FORMATS do
			local team = format.id == "Team"
			local selected = (format.id == "Solo") == solo
			local poster = posters[index]
			poster.frame.Visible = firstPick or selected
			poster.frame.Position = UDim2.fromOffset(
				if firstPick
					then INNER.Min.X + 5 + (index - 1) * (posterWidth + 6)
					else INNER.Min.X + (LEFT_WIDTH - posterWidth) / 2,
				362
			)
			poster.set(selected, firstPick, if team then choices.teamDetail else format.detail)
		end
		if touchView then
			touchView.update(choices)
		end
		for id, segment in segments do
			segment.set(id == choices.difficulty, choices.canPick)
		end
	end
	refresh()
	task.spawn(function()
		local match = ReplicatedStorage:WaitForChild("Match", math.huge)
		for _, name in
			{ "MapId", "PickedMapId", "Difficulty", "HostUserId", "HostName", "ScoreLimit", "Solo" }
		do
			match:GetAttributeChangedSignal(name):Connect(refresh)
		end
		refresh()
	end)
	Players.PlayerAdded:Connect(refresh)
	Players.PlayerRemoving:Connect(function()
		task.defer(refresh)
	end)
	local opened = 0
	local function close()
		frame.Visible = false
		settings.close()
	end
	local function deploy()
		if not frame.Visible then
			return
		end
		close()
		message = nil
		onDeploy(chosen, if solo and draft then table.clone(draft) else nil)
	end
	go.Activated:Connect(deploy)
	local orientation: boolean? = nil
	local tablet = false
	local function layout(size: Vector2, small: boolean, touch: boolean): Vector2
		local stacked = touch and not small and size.X < 1240
		canvas.Visible = not (small or stacked)
		if touchView then
			touchView.frame.Visible = not canvas.Visible
		end
		if canvas.Visible then
			return SETUP_SIZE
		end
		local upright = size.Y > size.X
		if not touchView or orientation ~= upright or tablet ~= stacked then
			if touchView then
				touchView.frame:Destroy()
			end
			orientation = upright
			tablet = stacked
			local actions: Phone.Actions = {
				choose = choose,
				mode = pickMode,
				map = pickMap,
				difficulty = pickDifficulty,
				deploy = deploy,
				settings = function()
					settings.open()
				end,
			}
			if stacked then
				touchView = Tablet.build(
					frame,
					upright,
					offeredMaps(),
					actions,
					vehicleCard,
					sheetGlass,
					logo,
					function(holder, position)
						keyStrip(holder, position, true)
					end
				)
			else
				touchView = Phone.build(
					frame,
					upright,
					offeredMaps(),
					actions,
					vehicleCard,
					sheetGlass,
					logo
				)
			end
			touchView.selectTank(chosen)
			touchView.refresh(previewTeam)
			refresh()
		end
		local bounds = touchView.frame.Size
		return Vector2.new(bounds.X.Offset, bounds.Y.Offset)
	end
	workspace:GetAttributeChangedSignal("ExtraLevels"):Connect(function()
		buildMaps()
		orientation = nil
		if touchView then
			local size = (parent :: GuiObject).AbsoluteSize
			local bounds =
				layout(size, touchView.frame.Visible and not tablet, touchView.frame.Visible)
			local scale = frame:FindFirstChildOfClass("UIScale")
			if scale and not canvas.Visible then
				scale.Scale = math.min(size.X / bounds.X, size.Y / bounds.Y)
			end
		end
		refresh()
	end)
	local sheet: Setup
	sheet = {
		frame = frame,
		layout = layout,
		open = function(first: boolean, current: string?, team: number, options: SoloOptions?)
			firstPick = first
			message = nil
			solo = options ~= nil
			if options then
				draft = soloDraft(options.mapId, options.difficulty)
			end
			previewTeam = team
			if current and cards[current] then
				choose(current)
			end
			setGoText(if first then "GO!" else "NEXT LIFE")
			refresh()
			frame.Visible = true
			-- The pictures are uploaded images, which the first open can come before: look
			-- again while the sheet stays open until every picture is in.
			opened += 1
			local this = opened
			task.spawn(function()
				for _ = 1, PREVIEW_TRIES do
					local complete = if touchView then touchView.refresh(team) else true
					for _, card in cards do
						complete = card.refresh(team) and complete
					end
					for _, poster in posters do
						complete = poster.refresh() and complete
					end
					if complete or not frame.Visible or opened ~= this then
						return
					end
					task.wait(PREVIEW_RETRY_SECONDS)
				end
			end)
		end,
		showError = function(reason: string)
			message = reason
			refresh()
			frame.Visible = true
		end,
		close = close,
		isOpen = function()
			return frame.Visible
		end,
	}
	HudMenus.openSetup = function(team: number)
		sheet.open(false, nil, team)
	end
	return sheet
end

-- The respawn card ------------------------------------------------------------------

export type Death = {
	killer: string?,
	killerTeam: number?,
	ownGoal: boolean,
	weapon: string?,
}

export type Respawn = {
	frame: Frame,
	show: (Death, string, number) -> (),
	hide: () -> (),
	update: (number, number, string) -> (),
}

-- The card (respawn.rs `card`): its widest, its room from the bottom edge, its cut.
HudMenus.RESPAWN_WIDTH = 720
HudMenus.RESPAWN_BOTTOM = 48
HudMenus.RESPAWN_TOP_ROOM = 96
local RESPAWN_CUT = 14
local HEAD_HEIGHT = 96
local CARDS_HEIGHT = 170
local CHOICE_HEAD = 28
HudMenus.RESPAWN_HEIGHT = 14 + HEAD_HEIGHT + 12 + CHOICE_HEAD + CARDS_HEIGHT + 16
-- The countdown's ring, its gold band, its digits and caption.
local RING = 80
local RING_BAND = 5

function HudMenus.respawn(parent: Instance, onPick: (string) -> ()): Respawn
	local w, h = HudMenus.RESPAWN_WIDTH, HudMenus.RESPAWN_HEIGHT
	local frame = create("Frame", {
		Name = "Respawn",
		AnchorPoint = Vector2.new(0.5, 1),
		BackgroundTransparency = 1,
		Position = UDim2.new(0.5, 0, 1, -HudMenus.RESPAWN_BOTTOM),
		Size = UDim2.fromOffset(w, h),
		Visible = false,
		Parent = parent,
	})
	create("UIScale", { Parent = frame })
	-- A dark red glow rises from the screen's bottom edge behind the card.
	HudBackdrop.respawnGlow(parent, frame)
	HudKit.plate(frame, UDim2.new(), Vector2.new(w, h), RESPAWN_CUT, nil)
	-- The head's red treatment: a wash from the left, a bar down the left edge under the
	-- cut corner, and a rule under it all.
	local headBottom = HEAD_HEIGHT + 14
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(RESPAWN_CUT, 0),
		Size = UDim2.fromOffset(w * 0.55 - RESPAWN_CUT, headBottom),
		Parent = frame,
	}, { HudKit.hgradient({ { 0, HudKit.RED } }, { { 0, 0.1 }, { 1, 0 } }) })
	create("Frame", {
		BackgroundColor3 = HudKit.RED,
		BackgroundTransparency = 1 - 0.12,
		Position = UDim2.fromOffset(0, RESPAWN_CUT),
		Size = UDim2.fromOffset(RESPAWN_CUT, headBottom - RESPAWN_CUT),
		Parent = frame,
	})
	HudKit.rect(frame, 0, RESPAWN_CUT, 4, headBottom - RESPAWN_CUT, HudKit.RED)
	HudKit.rect(frame, 0, headBottom, w, 1, hex(0x9fd0ff), 0.1)

	-- Who did it.
	local eyebrow = HudKit.label({
		Position = UDim2.fromOffset(22, 14),
		Size = UDim2.fromOffset(300, 15),
		TextSize = 12,
		TextColor3 = hex(0xff8592),
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = frame,
	})
	local name = HudKit.label({
		Position = UDim2.fromOffset(22, 29),
		Size = UDim2.fromOffset(w - 22 - 250, 46),
		FontFace = HudKit.DISPLAY,
		TextSize = 38,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = frame,
	})
	local tags = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(22, 80),
		Size = UDim2.fromOffset(w - 22 - 250, 25),
		Parent = frame,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 10),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})

	-- The countdown: the ring with the seconds in gold, its band draining, and beside it
	-- the caption over a gold rule that drains toward the ring.
	local ringCenter = Vector2.new(w - 18 - RING / 2, 14 + (headBottom - 28) / 2)
	local radius = RING / 2
	HudKit.rect(
		frame,
		ringCenter.X - radius - 10,
		ringCenter.Y - radius - 10,
		RING + 20,
		RING + 20,
		HudKit.GOLD,
		0.08,
		radius + 10
	)
	HudKit.rect(
		frame,
		ringCenter.X - radius,
		ringCenter.Y - radius,
		RING,
		RING,
		HudKit.WHITE,
		0.1,
		radius
	)
	local _, setRing = HudKit.arc(frame, ringCenter, radius - RING_BAND / 2, RING_BAND, HudKit.GOLD)
	local faceRadius = radius - RING_BAND
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(ringCenter.X, ringCenter.Y),
		Size = UDim2.fromOffset(2 * faceRadius, 2 * faceRadius),
		Parent = frame,
	}, {
		HudKit.round(),
		HudKit.vgradient({ { 0, hex(0x1d3a66) }, { 1, hex(0x07122a) } }),
	})
	local digitsShade = HudKit.label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(ringCenter.X, ringCenter.Y + 2),
		Size = UDim2.fromOffset(RING, RING),
		FontFace = HudKit.DISPLAY,
		TextSize = 52,
		TextColor3 = hex(0x7a5a00),
		Parent = frame,
	})
	local digits = HudKit.label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(ringCenter.X, ringCenter.Y),
		Size = UDim2.fromOffset(RING, RING),
		FontFace = HudKit.DISPLAY,
		TextSize = 52,
		TextColor3 = HudKit.GOLD_HOT,
		Parent = frame,
	})
	local captionRight = ringCenter.X - radius - 14
	HudKit.shadowed({
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromOffset(captionRight, ringCenter.Y - 5),
		Size = UDim2.fromOffset(160, 16),
		TextSize = 13,
		TextColor3 = hex(0xc4d5e7),
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "RESPAWN IN",
		Parent = frame,
	})
	local ruleWidth = 92
	local rule = HudKit.rect(
		frame,
		captionRight - ruleWidth,
		ringCenter.Y + 9,
		ruleWidth,
		3,
		HudKit.WHITE,
		0.12,
		2
	)
	local ruleFill = create("Frame", {
		AnchorPoint = Vector2.new(1, 0),
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromScale(1, 1),
		Parent = rule,
	}, { HudKit.hgradient({ { 0, HudKit.GOLD_DEEP }, { 1, HudKit.GOLD_HOT } }) })

	-- The choice of the next tank.
	local choiceTop = headBottom + 12
	local title = HudKit.label({
		AutomaticSize = Enum.AutomaticSize.X,
		Position = UDim2.fromOffset(18, choiceTop),
		Size = UDim2.fromOffset(0, 18),
		TextSize = 14,
		TextColor3 = hex(0xeef5fc),
		Text = "CHOOSE YOUR NEXT TANK",
		Parent = frame,
	})
	HudKit.label({
		Position = UDim2.fromOffset(18 + 210, choiceTop + 1),
		Size = UDim2.fromOffset(300, 18),
		FontFace = HudKit.REGULAR,
		TextSize = 12,
		TextColor3 = hex(0xa9c0d8),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "It rolls out when the timer ends",
		Parent = frame,
	})
	title.TextXAlignment = Enum.TextXAlignment.Left
	local cards: { [string]: Card } = {}
	local cardWidth = (w - 36 - 2 * 10) / 3
	for index, id in Config.VehicleOrder do
		local card = vehicleCard(
			frame,
			Vector2.new(18 + (index - 1) * (cardWidth + 10), choiceTop + CHOICE_HEAD),
			Vector2.new(cardWidth, CARDS_HEIGHT),
			id,
			true
		)
		card.button.Activated:Connect(function()
			onPick(id)
		end)
		cards[id] = card
	end

	local function tag(order: number, text: string, icon: string?)
		local chip = create("Frame", {
			LayoutOrder = order,
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundColor3 = hex(0x2c1219),
			Size = UDim2.fromOffset(0, 25),
			Parent = tags,
		}, {
			HudKit.corner(7),
			create("UIPadding", {
				PaddingLeft = UDim.new(0, if icon then 28 else 0),
				PaddingRight = UDim.new(0, if icon then 8 else 0),
			}),
		})
		if icon then
			create("Frame", {
				BackgroundColor3 = HudKit.WHITE,
				Position = UDim2.fromOffset(-28, 6),
				Size = UDim2.new(1, 36, 1, -12),
				Parent = chip,
			}, { HudKit.vgradient({ { 0, hex(0x3a1420) }, { 1, hex(0x22101a) } }) })
			HudKit.stroke(hex(0xff7c88), 1, 0.6).Parent = chip
			HudIcons.make(chip, icon, Vector2.new(-13, 12.5), 18, hex(0xff7c88))
		else
			chip.BackgroundTransparency = 1
		end
		HudKit.label({
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 25),
			TextSize = 12,
			TextColor3 = if icon then HudKit.WHITE else hex(0xb9cadb),
			Text = text,
			Parent = chip,
		})
	end

	local total = Config.Match.respawnSeconds
	-- Each showing asks again for the cards' tanks until they wear the team's paint.
	local showings = 0
	return {
		frame = frame,
		show = function(death: Death, wanted: string, team: number)
			for _, child in tags:GetChildren() do
				if child:IsA("GuiObject") then
					child:Destroy()
				end
			end
			if death.ownGoal then
				eyebrow.Text = "OWN GOAL"
				name.Text = "YOU"
			elseif death.killer then
				eyebrow.Text = "DESTROYED BY"
				name.Text = string.upper(death.killer)
			else
				eyebrow.Text = "DESTROYED BY"
				name.Text = "THE YARD"
			end
			name.TextColor3 = if death.killerTeam == 1
				then hex(0x9ad6ff)
				elseif death.killerTeam == 2 then hex(0xffa0a9)
				else HudKit.WHITE
			local label = death.weapon and DAMAGE_LABELS[death.weapon]
			if label then
				tag(1, string.upper(label), HudIcons.cause(death.weapon))
			end
			-- The killer's tank, while it is still on the field.
			local folder = workspace:FindFirstChild("Tanks")
			if death.killer and not death.ownGoal and folder then
				for _, model in folder:GetChildren() do
					if
						model:GetAttribute("DisplayName") == death.killer
						and not model:GetAttribute("Wreck")
					then
						local stats = Config.Vehicles[model:GetAttribute("Vehicle") or ""]
						if stats then
							tag(2, stats.name, nil)
						end
						break
					end
				end
			end
			for id, card in cards do
				card.setSelected(id == wanted)
			end
			frame.Visible = true
			showings += 1
			local this = showings
			task.spawn(function()
				for _ = 1, PREVIEW_TRIES do
					local complete = true
					for _, card in cards do
						complete = card.refresh(team) and complete
					end
					if complete or showings ~= this or not frame.Visible then
						return
					end
					task.wait(PREVIEW_RETRY_SECONDS)
				end
			end)
		end,
		hide = function()
			frame.Visible = false
		end,
		update = function(_now: number, left: number, wanted: string)
			local share = if total > 0 then math.clamp(left / total, 0, 1) else 0
			local seconds = tostring(math.max(0, math.ceil(left)))
			digits.Text = seconds
			digitsShade.Text = seconds
			setRing(share)
			ruleFill.Size = UDim2.fromScale(share, 1)
			for id, card in cards do
				card.setSelected(id == wanted)
			end
		end,
	}
end

-- The round's report -----------------------------------------------------------------

export type Report = HudReport.Report

-- The battle report (HudReport); its BATTLE SETUP opens Battle Setup.
function HudMenus.report(parent: Instance): Report
	return HudReport.build(parent, function(team: number)
		HudMenus.openSetup(team)
	end)
end

return HudMenus
