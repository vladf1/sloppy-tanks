--!strict
-- setup.rs phone_setup: one row of showrooms and a map list upright, a two-column
-- map grid sideways. Both battle formats share the map and difficulty controls.
-- Use two design sizes
-- so rotating or resizing never grows HudArt's cache of sized shadows.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Catalog = require(Shared.Catalog)
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)

local create, hex = HudKit.create, HudKit.hex
local Phone = {}
local GAP = 7
local WEIGHTS = { "LIGHT", "MEDIUM", "HEAVY" }
local LEVEL_COLORS = { 0x3fb078, 0xffcf38, 0xd43d54 }

export type View = {
	frame: Frame,
	selectTank: (string) -> (),
	refresh: (number) -> boolean,
	update: (Parts.Choices) -> (),
}

-- phone_tank_card: weight steps replace the stat bars. The short card keeps
-- the tank to the right of its name and the tall one tucks it between the lines.
function Phone.showroom(parent: Frame, size: Vector2, index: number, color: Color3): Frame
	local w, h = size.X, size.Y
	local tall = h >= 110
	local x = if tall then w - 42 else 69
	local step = if tall then 7 else 9
	local y = h - (if tall then 17 else 14)
	HudKit.label({
		Position = UDim2.fromOffset(10, y - 7),
		Size = UDim2.fromOffset(56, 14),
		TextSize = 11,
		TextColor3 = color,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = WEIGHTS[index],
		Parent = parent,
	})
	for i = 1, #WEIGHTS do
		local on = i <= index
		HudKit.rect(
			parent,
			x + (step + 3) * (i - 1),
			y - 2,
			step,
			4,
			if on then color else HudKit.WHITE,
			if on then 1 else 0.16,
			2
		)
	end
	local stage = HudKit.clip(parent, 1, 1, w - 2, h - 2)
	if tall then
		return Parts.tankPicture(stage, 0, 24, w - 2, h - 44)
	end
	return Parts.tankPicture(stage, w / 2, 0, w / 2 - 12, h + 6)
end

export type Actions = {
	choose: (string) -> (),
	mode: (boolean) -> (),
	map: (string) -> (),
	difficulty: (string) -> (),
	deploy: () -> (),
	settings: () -> (),
}
export type Card = {
	button: TextButton,
	setSelected: (boolean) -> (),
	refresh: (number) -> boolean,
}
export type CardBuilder = (Instance, Vector2, Vector2, string, boolean, number?) -> Card

function Phone.build(
	parent: Frame,
	upright: boolean,
	maps: { string },
	actions: Actions,
	makeCard: CardBuilder,
	glass: (Instance, Rect) -> (),
	logo: (Instance, Vector2) -> ()
): View
	local columns = if upright then 1 else 2
	local rows = math.ceil(#maps / columns)
	local mapHeight = if upright then 48 else 40
	local mapWellHeight = 10 + rows * (mapHeight + GAP) - GAP
	local size = if upright
		then Vector2.new(390, 621 + mapWellHeight)
		else Vector2.new(844, 293 + mapWellHeight)
	local frame = create("Frame", {
		Name = "PhoneSetup",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	glass(frame, Rect.new(8, 8, size.X - 8, size.Y - 8))
	if upright then
		-- Keep the wordmark clear of Roblox's top-left menu.
		logo(frame, Vector2.new(143, 24))
	end
	local side = if upright then 24 else 20
	local tab = if upright then 294 else 20
	local trayWidth = size.X - 2 * side
	Parts.tray(
		frame,
		side,
		tab + 49,
		trayWidth,
		size.Y - tab - (if upright then 88 else 69),
		true,
		true
	)
	-- The landscape tab sits alongside Roblox's menu, which stays on top of
	-- every ScreenGui. Keep the icon and title together near the centre.
	local line = Parts.playTab(frame, side, tab, trayWidth, 50, if upright then nil else 245)
	Parts.cornerGear(frame, size.X - side - 48, tab + 3).Activated:Connect(actions.settings)

	local x = if upright then side else side + 10
	local y = if upright then 101 else 79
	local width = size.X - 2 * x
	local height = if upright then 140 else 56
	local w = (width - 10 - 2 * GAP) / 3
	Parts.sectionLabel(frame, Vector2.new(x, y), "YOUR TANK")
	Parts.well(frame, x, y + 26, width, height + 10)
	local tanks: { [string]: Card } = {}
	for i, id in Config.VehicleOrder do
		local card = makeCard(
			frame,
			Vector2.new(x + 5 + (i - 1) * (w + GAP), y + 31),
			Vector2.new(w, height),
			id,
			false,
			i
		)
		card.button.Activated:Connect(function()
			actions.choose(id)
		end)
		tanks[id] = card
	end

	x = side + 10
	width = size.X - 2 * x
	y = if upright then 354 else 179
	local note = Parts.sectionLabel(frame, Vector2.new(x, y), "MAP")
	note.AutomaticSize = Enum.AutomaticSize.None
	note.Size = UDim2.fromOffset(width - 66, 24)
	note.TextTruncate = Enum.TextTruncate.AtEnd
	note.TextXAlignment = Enum.TextXAlignment.Left
	y += 26
	Parts.well(frame, x, y, width, mapWellHeight)
	local cards: { [string]: Parts.MapCardView } = {}
	local cell = (width - 10 - (columns - 1) * GAP) / columns
	for i, id in maps do
		local map = Layout.maps[id]
		local p = Vector2.new(
			x + 5 + ((i - 1) % columns) * (cell + GAP),
			y + 5 + math.floor((i - 1) / columns) * (mapHeight + GAP)
		)
		local card = Parts.mapCard(
			frame,
			p,
			Vector2.new(cell, mapHeight),
			id,
			map.name,
			"",
			hex(Catalog.MAP_CARDS[id].tint),
			map.extra
		)
		card.button.Activated:Connect(function()
			actions.map(id)
		end)
		cards[id] = card
	end

	y += mapWellHeight + 8
	local goWidth = if upright then width else (width - 2 * GAP) / 3
	local wellWidth = if upright then width else width - goWidth - GAP
	Parts.well(frame, x, y, wellWidth, if upright then 111 else 62)
	local formatWidth = if upright
		then (wellWidth - 10 - GAP) / 2
		else (wellWidth - 10 - 2 * GAP) / 3
	local modes = {}
	for i, format in Catalog.BATTLE_FORMATS do
		local single = format.id == "Solo"
		local pos = Vector2.new(x + 5 + (i - 1) * (formatWidth + GAP), y + 5)
		local key = Parts.formatKey(
			frame,
			pos,
			Vector2.new(formatWidth, 50),
			format.name,
			not single,
			upright
		)
		key.button.Activated:Connect(function()
			actions.mode(single)
		end)
		modes[i] = function(choices: Parts.Choices)
			local selected = single == choices.solo
			key.frame.Visible = choices.first or selected
			key.frame.Position = UDim2.fromOffset(
				if choices.first then pos.X else x + 5 + (formatWidth + GAP) / 2,
				pos.Y
			)
			key.set(selected, choices.first)
		end
	end

	local levelWidth = if upright then wellWidth - 10 else formatWidth
	local levelButton = create("TextButton", {
		Name = "Difficulty",
		Text = "",
		BackgroundColor3 = hex(0x11294d),
		Position = UDim2.fromOffset(
			if upright then x + 5 else x + 5 + 2 * (formatWidth + GAP),
			if upright then y + 62 else y + 5
		),
		Size = UDim2.fromOffset(levelWidth, if upright then 44 else 50),
		Parent = frame,
	}, { HudKit.corner(9) })
	HudKit.label({
		Position = UDim2.fromOffset(12, 5),
		Size = UDim2.fromOffset(55, 12),
		Text = "BOTS",
		TextSize = 10,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = HudKit.TEXT_LABEL,
		Parent = levelButton,
	})
	local level = HudKit.label({
		Position = UDim2.fromOffset(12, 17),
		Size = UDim2.fromOffset(110, 21),
		TextSize = 18,
		FontFace = HudKit.DISPLAY,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = levelButton,
	})
	local steps = {}
	for i = 1, 3 do
		steps[i] = HudKit.rect(
			levelButton,
			levelWidth - 34 + (i - 1) * 8,
			32 - i * 6,
			5,
			i * 6,
			HudKit.WHITE,
			1,
			2
		)
	end
	local nextLevel = 1
	levelButton.Activated:Connect(function()
		actions.difficulty(Catalog.DIFFICULTY_OPTIONS[nextLevel].id)
	end)
	local go, setText = Parts.primaryButton(
		frame,
		Vector2.new(x + width - goWidth, if upright then y + 119 else y + 6),
		Vector2.new(goWidth, if upright then 64 else 56),
		"GO!",
		HudKit.DISPLAY,
		35,
		3
	)
	go.Name = "Deploy"
	go.Activated:Connect(actions.deploy)
	local goText = "GO!"
	return {
		frame = frame,
		selectTank = function(chosen)
			for id, card in tanks do
				card.setSelected(chosen == id)
			end
		end,
		refresh = function(teamId)
			local ready = true
			for _, card in tanks do
				ready = card.refresh(teamId) and ready
			end
			return ready
		end,
		update = function(choices: Parts.Choices)
			line(
				choices.solo,
				if upright then "" elseif choices.solo then "Solo Assault" else "Online room"
			)
			note.TextColor3 = if choices.message then hex(0xffafb2) else hex(0xd3e7f5)
			note.Text = if choices.message
				then choices.message
				elseif choices.solo then (if workspace:GetAttribute("ExtraLevels")
					then "Standard maps only"
					else "")
				elseif choices.canPick then "You host this room"
				else "Host’s pick"
			for _, updateMode in modes do
				updateMode(choices)
			end
			for id, card in cards do
				card.set(Parts.mapState(id, Layout.maps[id].extra, choices))
			end
			levelButton.Active = choices.canPick
			levelButton.Selectable = choices.canPick
			for i, option in Catalog.DIFFICULTY_OPTIONS do
				if option.id == choices.difficulty then
					level.Text = string.upper(option.name)
					nextLevel = i % #Catalog.DIFFICULTY_OPTIONS + 1
					for j, bar in steps do
						bar.BackgroundColor3 = if j <= i then hex(LEVEL_COLORS[i]) else HudKit.WHITE
						bar.BackgroundTransparency = if j <= i then 0 else 0.87
					end
				end
			end
			local text = if choices.first then "GO!" else "NEXT LIFE"
			if text ~= goText then
				setText(text)
				goText = text
			end
		end,
	}
end

return Phone
