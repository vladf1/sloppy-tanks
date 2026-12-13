-- Optional vehicle selection and the respawn card. Public rounds start from HudVote.
local UI = require(script.Parent.RoundUI)
local HudCareer = require(script.Parent.HudCareer)
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Vote = require(Shared:WaitForChild("RoundVote"))
local Catalog = require(Shared:WaitForChild("Catalog"))
local Config = require(Shared:WaitForChild("Config"))
local Layout = require(Shared:WaitForChild("Layout"))

local HudBackdrop = require(script.Parent.HudBackdrop)
local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)

local create = HudKit.create
local hex = HudKit.hex

local HudMenus = {}
-- The tank cards' classes (crates/web/src/catalog.rs `TANK_CARDS`).
HudMenus.TANK_CARDS = {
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
	compact: boolean
): Card
	local w, h = size.X, size.Y
	local stats = Config.Vehicles[id]
	local card = HudMenus.TANK_CARDS[id]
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
	local tall = not compact and h >= 185
	local padding = if compact then 10 else 14
	HudKit.shadowed({
		Position = UDim2.fromOffset(padding, 10),
		Size = UDim2.fromOffset(w - 2 * padding, if compact then 24 else 28),
		FontFace = HudKit.DISPLAY,
		TextSize = if compact then 20 else 24,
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
	if compact then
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
	do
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
				if compact then Parts.cardTankScale(id, true) else nil
			)
		end,
	}
end

export type SoloOptions = { mapId: string, difficulty: string, camera: string }
local PREVIEW_RETRY_SECONDS = 0.5
local PREVIEW_TRIES = 120

-- An optional tank picker during play. Private Solo choices stay here, entirely
-- outside the public map vote. Sharing cards keeps the respawn art consistent.
function HudMenus.garage(parent: ScreenGui, deploy: (string, SoloOptions?) -> ())
	local shade = create("Frame", {
		Name = "Garage",
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		BackgroundColor3 = HudKit.INK_1,
		BackgroundTransparency = 0,
		Active = true,
		Parent = parent,
	})
	local page: Frame? = nil
	local errorText: TextLabel? = nil
	local function close()
		shade.Visible = false
		if page then
			page:Destroy()
			page = nil
		end
		errorText = nil
	end
	local function open(current: string?, team: number, options: SoloOptions?, returning: boolean?)
		close()
		shade.Visible = true
		local selected = current or "Balanced"
		local bottom = if options then 569 else 310
		local actionsBottom = bottom + 57
		local root = UI.canvas(shade, "PickTank", 772, actionsBottom + HudCareer.HEIGHT)
		HudCareer.collection(root, actionsBottom, 772, function()
			return selected
		end, team)
		page = root
		UI.text(
			root,
			if options then "SOLO ASSAULT" else "NEXT TANK",
			0,
			0,
			770,
			54,
			40,
			HudKit.WHITE,
			true
		)
		errorText = UI.text(
			root,
			if options
				then "One life  /  Survive ten minutes"
				else "Your choice takes effect on respawn",
			0,
			56,
			760,
			29,
			19,
			HudKit.TEXT_LABEL
		)
		local cards: { [string]: Card } = {}
		for index, id in Config.VehicleOrder do
			local card = vehicleCard(
				root,
				Vector2.new((index - 1) * 262, 103),
				Vector2.new(248, 188),
				id,
				false
			)
			cards[id] = card
			card.setSelected(selected == id)
			card.button.Activated:Connect(function()
				selected = id
				for key, item in cards do
					item.setSelected(key == id)
				end
			end)
		end
		task.spawn(function()
			for _ = 1, PREVIEW_TRIES do
				if page ~= root then
					return
				end
				local ready = true
				for _, item in cards do
					ready = item.refresh(team) and ready
				end
				if ready then
					return
				end
				task.wait(PREVIEW_RETRY_SECONDS)
			end
		end)
		local function optionsRow(
			ids: { string },
			y: number,
			active: string,
			onSelect: (string) -> ()
		)
			local keys = {}
			local width = (772 - 12 * (#ids - 1)) / #ids
			local function paint()
				for id, key in keys do
					key.BackgroundColor3 = if id == active then HudKit.GOLD else hex(0x1a3858)
					key.TextColor3 = if id == active then HudKit.INK_0 else HudKit.WHITE
				end
			end
			for i, id in ids do
				local key = create("TextButton", {
					Name = id,
					Text = if Layout.maps[id]
						then Layout.maps[id].name
						elseif id == "Classic" then "Classic  /  Top-down"
						elseif id == "Cockpit" then "Cockpit  /  First-person"
						else id,
					FontFace = HudKit.BOLD,
					TextSize = 21,
					Size = UDim2.fromOffset(width, 60),
					Position = UDim2.fromOffset((width + 12) * (i - 1), y),
					Parent = root,
				}, { HudKit.corner(9) })
				keys[id] = key
				key.Activated:Connect(function()
					active = id
					onSelect(id)
					paint()
				end)
			end
			paint()
		end
		if options then
			optionsRow(Layout.order, 316, options.mapId, function(id)
				options.mapId = id
			end)
			local levels = {}
			for _, option in Catalog.DIFFICULTY_OPTIONS do
				table.insert(levels, option.id)
			end
			optionsRow(levels, 395, options.difficulty, function(id)
				options.difficulty = id
			end)
			optionsRow(Vote.VIEWS, 474, options.camera, function(id)
				options.camera = id
			end)
		end
		UI.action(
			root,
			if returning then "TEAM BATTLE" else "BACK",
			0,
			bottom,
			242,
			57,
			false,
			function()
				if returning then
					deploy("Balanced", nil)
				else
					close()
				end
			end
		)
		UI.action(
			root,
			if options then "START SOLO" else "SELECT TANK",
			260,
			bottom,
			512,
			57,
			true,
			function()
				deploy(selected, options)
				if not options then
					close()
				end
			end
		)
	end
	return {
		open = open,
		close = close,
		isOpen = function()
			return shade.Visible
		end,
		showError = function(message: string)
			if errorText then
				errorText.Text = message
				errorText.TextColor3 = HudKit.GOLD
			end
		end,
	}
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
				eyebrow.Text = "WELL, THAT BACKFIRED"
				name.Text = "YOU"
			elseif death.killer then
				eyebrow.Text = "DESTROYED BY"
				name.Text = string.upper(death.killer)
			else
				eyebrow.Text = "THE MAP FOUGHT BACK"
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

return HudMenus
