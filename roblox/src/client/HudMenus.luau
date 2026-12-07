-- The menus over the battle: Battle Setup's tank choice (crates/desktop/src/ui/setup.rs:
-- the glass sheet with the logo, YOUR TANK and its showroom cards, the key strip and
-- GO), the respawn card (respawn.rs: who wrecked the tank, the countdown ring and the
-- next tank) and the round's report.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex
local player = Players.LocalPlayer

local HudMenus = {}

-- The tank cards' classes (crates/web/src/catalog.rs `TANK_CARDS`).
local TANK_CARDS = {
	Scout = { class = "Light scout", color = hex(0x5fd8ff) },
	Balanced = { class = "Balanced tank", color = hex(0xffcf38) },
	Heavy = { class = "Heavy tank", color = hex(0xff8a4c) },
}
local KM_PER_HOUR = 3.6

-- What wrecked a tank, as the respawn card names it (feedback.rs `damage_label`).
local DAMAGE_LABELS = {
	Standard = "Standard shell",
	Spread = "Spread shot",
	Rocket = "Rocket blast",
	Ricochet = "Ricochet shell",
	Piercing = "Piercing shell",
	Mine = "Mine explosion",
	Drum = "Exploding barrel",
}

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

-- A tank's picture: a clone of a dressed tank of its kind already on the field (the
-- original's meshes, which the server builds), in a viewport turned three-quarters on.
-- Returns whether it found one.
local function fillPreview(viewport: ViewportFrame, id: string, team: number): boolean
	if viewport:FindFirstChildOfClass("Model") then
		return true
	end
	local folder = workspace:FindFirstChild("Tanks")
	if not folder then
		return false
	end
	local best: Model? = nil
	for _, model in folder:GetChildren() do
		if
			model:IsA("Model")
			and model:GetAttribute("Vehicle") == id
			and model:GetAttribute("Dressed")
			and not model:GetAttribute("Wreck")
		then
			if model:GetAttribute("Team") == team or best == nil then
				best = model
			end
		end
	end
	if not best then
		return false
	end
	local ok, clone = pcall(function()
		local wasArchivable = best.Archivable
		best.Archivable = true
		local copy = best:Clone()
		best.Archivable = wasArchivable
		return copy
	end)
	if not ok or not clone then
		return false
	end
	for _, child in clone:GetDescendants() do
		if
			child:IsA("Constraint")
			or child:IsA("BillboardGui")
			or child:IsA("LuaSourceContainer")
		then
			child:Destroy()
		elseif child:IsA("BasePart") then
			child.Anchored = true
		end
	end
	local hull = clone.PrimaryPart
	local origin = if hull then hull.CFrame else clone:GetPivot()
	-- The hull's own heading, undone: every card shows its tank the same way round.
	clone:PivotTo(origin.Rotation:Inverse() * clone:GetPivot() - origin.Position)
	clone.Parent = viewport
	local _, extents = clone:GetBoundingBox()
	local reach = extents.Magnitude
	local camera = viewport:FindFirstChildOfClass("Camera") :: Camera
	camera.FieldOfView = 30
	local from = Vector3.new(1, 0.62, -0.9).Unit * reach * 1.9
	camera.CFrame = CFrame.lookAt(from, Vector3.new(0, -extents.Y * 0.1, 0))
	return true
end

export type Card = {
	frame: Frame,
	button: TextButton,
	setSelected: (boolean) -> (),
	refresh: (number) -> (),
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
	-- The spotlight: a soft ellipse round the stage, as nested discs fading out.
	local spots = {}
	for step = 1, 3 do
		local scale = 1 - (step - 1) * 0.28
		spots[step] = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromScale(0.5, 0.42),
			Size = UDim2.fromScale(0.84 * scale, 0.77 * scale),
			Parent = room,
		}, { HudKit.round() })
	end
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
			AnchorPoint = Vector2.new(1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(w - padding, 15),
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
	-- The stage the tank stands on, under the name line.
	local stage = if compact
		then { x = 6, y = 31, w = w - 12, h = h - 31 - 40 }
		else { x = w * 0.075, y = 73 - 48, w = w * 0.85, h = 96 }
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = hex(0x020a14),
		BackgroundTransparency = 0.6,
		Position = UDim2.fromOffset(stage.x + stage.w / 2, stage.y + stage.h * 0.88),
		Size = UDim2.fromOffset(stage.h * 1.6, stage.h * 0.2),
		Parent = frame,
	}, { HudKit.round() })
	local viewport = create("ViewportFrame", {
		BackgroundTransparency = 1,
		Ambient = Color3.fromRGB(150, 160, 180),
		LightColor = Color3.fromRGB(255, 244, 225),
		LightDirection = Vector3.new(-0.4, -1, -0.3),
		Position = UDim2.fromOffset(stage.x, stage.y),
		Size = UDim2.fromOffset(stage.w, stage.h),
		Parent = frame,
	})
	viewport.CurrentCamera = create("Camera", { Parent = viewport })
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
			TextXAlignment = if right then Enum.TextXAlignment.Right else Enum.TextXAlignment.Left,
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
		for _, disc in spots do
			disc.BackgroundColor3 = spot
			disc.BackgroundTransparency = 1 - spotAlpha / 3
		end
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
		refresh = function(team: number)
			fillPreview(viewport, id, team)
		end,
	}
end

-- The gold primary button (paint.rs `lettered_button`, `ButtonStyle::Primary`): a
-- warm gradient with a light rim, a darker ledge along its foot and a soft glow.
local function primaryButton(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	text: string
): (TextButton, TextLabel)
	local holder = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	HudKit.rect(holder, -6, 2, size.X + 12, size.Y + 12, hex(0xffb21c), 0.12, 16)
	local face = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = holder,
	}, {
		HudKit.corner(10),
		HudKit.vgradient({
			{ 0, HudKit.mix(hex(0xffe46e), HudKit.WHITE, 0.6) },
			{ 1 / size.Y, hex(0xffe46e) },
			{ 0.48, HudKit.GOLD },
			{ 1 - 3.5 / size.Y, hex(0xf4a91a) },
			{ 1 - 3 / size.Y, hex(0xc97d0e) },
			{ 1, hex(0xc97d0e) },
		}),
	})
	local label = HudKit.label({
		Size = UDim2.fromScale(1, 1),
		FontFace = HudKit.DISPLAY,
		TextSize = 30,
		TextColor3 = hex(0x1a2233),
		Text = text,
		Parent = face,
	})
	local button = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = holder,
	})
	button.MouseEnter:Connect(function()
		face.Position = UDim2.fromOffset(0, -1)
	end)
	button.MouseLeave:Connect(function()
		face.Position = UDim2.fromOffset(0, 0)
	end)
	return button, label
end

-- The section heading (paint.rs `section_label`): a gold bar and the display face.
local function sectionLabel(parent: Instance, position: Vector2, text: string)
	HudKit.rect(parent, position.X - 2, position.Y, 8, 19, HudKit.GOLD, 0.15, 2)
	HudKit.rect(parent, position.X, position.Y + 2, 4, 15, HudKit.GOLD, 1, 1)
	HudKit.shadowed({
		Position = UDim2.fromOffset(position.X + 13, position.Y - 2),
		Size = UDim2.fromOffset(300, 24),
		FontFace = HudKit.DISPLAY,
		TextSize = 19,
		TextColor3 = hex(0xeef5fc),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = text,
		Parent = parent,
	})
end

-- The logo (`.setup-brand`): SLOPPY over a gold TANKS on tight lines, tilted a little,
-- each word over its hard drop.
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
end

-- A key strip (setup.rs `KEY_STRIP`): key caps and what they do, in one line.
local KEY_STRIP = {
	{ { "W", "A", "S", "D" }, "Drive" },
	{ { "Mouse" }, "Aim" },
	{ { "Left click" }, "Fire" },
	{ { "Right click" }, "Mine" },
	{ { "1-5", "Q", "E" }, "Ammo" },
	{ { "T" }, "Tank" },
}

local function keyStrip(parent: Instance, position: Vector2, width: number)
	local strip = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(width, 26),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local order = 0
	for _, item in KEY_STRIP do
		for _, key in item[1] do
			order += 1
			create("Frame", {
				LayoutOrder = order,
				AutomaticSize = Enum.AutomaticSize.X,
				BackgroundColor3 = HudKit.WHITE,
				Size = UDim2.fromOffset(0, 22),
				Parent = strip,
			}, {
				HudKit.corner(4),
				HudKit.vgradient({ { 0, hex(0x3d659e) }, { 1, hex(0x1f3b66) } }),
				HudKit.stroke(hex(0x8bb9dc), 1, 0.6),
				create(
					"UIPadding",
					{ PaddingLeft = UDim.new(0, 7), PaddingRight = UDim.new(0, 7) }
				),
				create("UISizeConstraint", { MinSize = Vector2.new(22, 22) }),
				HudKit.label({
					AutomaticSize = Enum.AutomaticSize.X,
					Size = UDim2.fromOffset(0, 22),
					TextSize = 11,
					TextColor3 = HudKit.WHITE,
					Text = key,
				}),
			})
		end
		order += 1
		HudKit.label({
			LayoutOrder = order,
			AutomaticSize = Enum.AutomaticSize.X,
			FontFace = HudKit.REGULAR,
			Size = UDim2.fromOffset(0, 22),
			TextSize = 13,
			TextColor3 = HudKit.TEXT_DIM,
			Text = item[2] .. "  ",
			Parent = strip,
		})
	end
end

export type Setup = {
	frame: Frame,
	open: (boolean, string?, number) -> (),
	close: () -> (),
	isOpen: () -> boolean,
}

-- Battle Setup's sheet at 1280 × 800 (setup.rs): the glass, the logo, the battle's line,
-- YOUR TANK and its three showroom cards, the key strip and GO.
local SETUP_SIZE = Vector2.new(846, 396)
HudMenus.SETUP_SIZE = SETUP_SIZE

function HudMenus.setup(parent: Instance, onDeploy: (string) -> ()): Setup
	local w, h = SETUP_SIZE.X, SETUP_SIZE.Y
	local frame = create("Frame", {
		Name = "BattleSetup",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(w, h),
		Visible = false,
		Parent = parent,
	})
	create("UIScale", { Parent = frame })
	-- The sheet's glass (`sheet_glass`) over its soft shadow.
	HudKit.rect(frame, -10, 14, w + 20, h + 20, HudKit.BLACK, 0.35, 24)
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = frame,
	}, {
		HudKit.corner(16),
		HudKit.vgradient(
			{ { 0, hex(0x12294c) }, { 0.6, hex(0x091629) }, { 1, hex(0x070f1f) } },
			{ { 0, 0.9 }, { 0.6, 0.94 }, { 1, 0.96 } }
		),
		HudKit.stroke(hex(0xa9d4ff), 1, 0.82),
	})
	HudKit.rect(frame, 16, 0, w - 32, 1, HudKit.WHITE, 0.11)
	logo(frame, Vector2.new(38, 24))
	-- The battle: the format card's name and line, and the map.
	HudKit.label({
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromOffset(w - 38, 30),
		Size = UDim2.fromOffset(420, 26),
		FontFace = HudKit.DISPLAY,
		TextSize = 24,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "TEAM BATTLE",
		Parent = frame,
	})
	local line = HudKit.label({
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromOffset(w - 38, 60),
		Size = UDim2.fromOffset(520, 18),
		FontFace = HudKit.REGULAR,
		TextSize = 13,
		TextColor3 = hex(0xd3e7f5),
		TextXAlignment = Enum.TextXAlignment.Right,
		Parent = frame,
	})
	sectionLabel(frame, Vector2.new(38, 106), "YOUR TANK")
	local cards: { [string]: Card } = {}
	local cardSize = Vector2.new(246, 158)
	local gap = (w - 76 - 3 * cardSize.X) / 2
	local chosen = Config.VehicleOrder[2]
	local function choose(id: string)
		chosen = id
		for other, card in cards do
			card.setSelected(other == id)
		end
	end
	for index, id in Config.VehicleOrder do
		local card = vehicleCard(
			frame,
			Vector2.new(38 + (index - 1) * (cardSize.X + gap), 138),
			cardSize,
			id,
			false
		)
		card.button.Activated:Connect(function()
			choose(id)
		end)
		cards[id] = card
	end
	choose(chosen)
	keyStrip(frame, Vector2.new(38, h - 64), w - 76 - 210)
	local go, goLabel =
		primaryButton(frame, Vector2.new(w - 38 - 190, h - 84), Vector2.new(190, 56), "GO!")
	local function close()
		frame.Visible = false
	end
	go.Activated:Connect(function()
		close()
		onDeploy(chosen)
	end)
	return {
		frame = frame,
		open = function(first: boolean, current: string?, team: number)
			if current and cards[current] then
				choose(current)
			end
			goLabel.Text = if first then "GO!" else "NEXT LIFE"
			goLabel.TextSize = if first then 30 else 24
			local match = ReplicatedStorage:FindFirstChild("Match")
			local map = match and match:GetAttribute("MapName")
			line.Text = string.format(
				"%d vs %d · Respawns · First to %d%s",
				Config.Match.teamSize,
				Config.Match.teamSize,
				(match and match:GetAttribute("ScoreLimit")) or Config.Match.scoreLimit,
				if map then " · " .. map else ""
			)
			for _, card in cards do
				card.refresh(team)
			end
			frame.Visible = true
		end,
		close = close,
		isOpen = function()
			return frame.Visible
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
	HudKit.plate(frame, UDim2.new(), Vector2.new(w, h), RESPAWN_CUT, nil)
	-- The head's red treatment: a wash from the left, a bar down the left edge under the
	-- cut corner, and a rule under it all.
	local headBottom = HEAD_HEIGHT + 14
	create("Frame", {
		BackgroundColor3 = HudKit.RED,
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
				card.refresh(team)
			end
			frame.Visible = true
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

export type Report = { frame: Frame, show: (any) -> (), hide: () -> () }

function HudMenus.report(parent: Instance): Report
	local w, h = 600, 440
	local frame = create("Frame", {
		Name = "Report",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(w, h),
		Visible = false,
		Parent = parent,
	})
	create("UIScale", { Parent = frame })
	HudKit.plate(frame, UDim2.new(), Vector2.new(w, h), RESPAWN_CUT, nil)
	HudKit.label({
		Position = UDim2.fromOffset(24, 18),
		Size = UDim2.fromOffset(w - 48, 15),
		TextSize = 12,
		TextColor3 = HudKit.TEXT_LABEL,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "BATTLE REPORT",
		Parent = frame,
	})
	local title = HudKit.shadowed({
		Position = UDim2.fromOffset(24, 34),
		Size = UDim2.fromOffset(w - 48, 44),
		FontFace = HudKit.DISPLAY,
		TextSize = 38,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = frame,
	})
	local nextMap = HudKit.label({
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 24, 1, -16),
		Size = UDim2.new(1, -48, 0, 16),
		TextSize = 13,
		TextColor3 = HudKit.GOLD_HOT,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = frame,
	})
	HudKit.rect(frame, 0, 88, w, 1, hex(0x9fd0ff), 0.1)
	local body = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(24, 100),
		Size = UDim2.new(1, -48, 1, -140),
		Parent = frame,
	})
	local columns = {}
	for team = 1, 2 do
		columns[team] = create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.new((team - 1) * 0.5, if team == 2 then 8 else 0, 0, 0),
			Size = UDim2.new(0.5, -8, 1, 0),
			Parent = body,
		}, {
			create("UIListLayout", {
				Padding = UDim.new(0, 4),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		})
	end
	return {
		frame = frame,
		show = function(result)
			for _, column in columns do
				for _, child in column:GetChildren() do
					if child:IsA("GuiObject") then
						child:Destroy()
					end
				end
			end
			local winner = result.winner and Config.Teams[result.winner]
			title.Text = if winner
				then string.format(
					"%s WINS  %d – %d",
					winner.name,
					result.scores[1],
					result.scores[2]
				)
				else string.format("DRAW  %d – %d", result.scores[1], result.scores[2])
			title.TextColor3 = if winner then HudKit.teamColor(result.winner) else HudKit.WHITE
			nextMap.Text = if result.nextMap
				then "NEXT MAP · " .. string.upper(result.nextMap)
				else ""
			table.sort(result.rows, function(a, b)
				if a.kills ~= b.kills then
					return a.kills > b.kills
				end
				return a.deaths < b.deaths
			end)
			for team = 1, 2 do
				create("Frame", {
					LayoutOrder = 0,
					BackgroundTransparency = 1,
					Size = UDim2.new(1, 0, 0, 22),
					Parent = columns[team],
				}, {
					HudKit.label({
						Size = UDim2.fromScale(1, 1),
						FontFace = HudKit.DISPLAY,
						TextSize = 18,
						TextColor3 = HudKit.teamColor(team),
						TextXAlignment = Enum.TextXAlignment.Left,
						Text = Config.Teams[team].name,
					}),
					HudKit.label({
						Size = UDim2.fromScale(1, 1),
						TextSize = 11,
						TextColor3 = HudKit.TEXT_DIM,
						TextXAlignment = Enum.TextXAlignment.Right,
						Text = "KILLS · DEATHS · DAMAGE",
					}),
				})
			end
			for index, row in result.rows do
				local you = row.userId == player.UserId
				local line = create("Frame", {
					LayoutOrder = index,
					BackgroundColor3 = if you then HudKit.GOLD else hex(0x0a1830),
					BackgroundTransparency = if you then 0.82 else 0.35,
					Size = UDim2.new(1, 0, 0, 24),
					Parent = columns[row.team] or columns[1],
				}, { HudKit.corner(4) })
				HudKit.rect(line, 0, 0, 3, 24, HudKit.teamColor(row.team))
				HudKit.label({
					Position = UDim2.fromOffset(10, 0),
					Size = UDim2.new(0.6, -10, 1, 0),
					TextSize = 13,
					TextColor3 = if you then HudKit.GOLD_HOT else HudKit.WHITE,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					RichText = true,
					Text = string.upper(row.name)
						.. (if row.bot then '  <font color="#b4c2cf" size="9">BOT</font>' else ""),
					Parent = line,
				})
				HudKit.label({
					AnchorPoint = Vector2.new(1, 0),
					Position = UDim2.new(1, -8, 0, 0),
					Size = UDim2.fromScale(0.4, 1),
					FontFace = HudKit.DISPLAY,
					TextSize = 15,
					TextColor3 = HudKit.TEXT,
					TextXAlignment = Enum.TextXAlignment.Right,
					Text = string.format("%d · %d · %d", row.kills, row.deaths, row.damage),
					Parent = line,
				})
			end
			frame.Visible = true
		end,
		hide = function()
			frame.Visible = false
		end,
	}
end

return HudMenus
