--!strict
-- Tablet Battle Setup (setup.rs stacked_setup). In portrait the three
-- difficulty rows and GO sit below the posters. In landscape they sit beside
-- them. Both layouts send the same choices to the owning setup sheet.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Catalog = require(Shared.Catalog)
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local HudKit = require(script.Parent.HudKit)
local Parts = require(script.Parent.HudSetupParts)
local Phone = require(script.Parent.HudPhoneSetup)
local Tablet = {}
local create = HudKit.create
local GAP = 6
local MAP_CARD = 70
local PAD = 5
local LABEL = 27

function Tablet.build(
	parent: Frame,
	upright: boolean,
	maps: { string },
	actions: Phone.Actions,
	makeCard: Phone.CardBuilder,
	glass: (Instance, Rect) -> (),
	logo: (Instance, Vector2) -> (),
	strip: (Instance, Vector2) -> ()
): Phone.View
	local width = if upright then 786 else 1040
	local left = 40
	local inside = width - left * 2
	local cardHeight = if upright then 190 else 166
	local tankY = 110
	local mapY = tankY + LABEL + cardHeight + 2 * PAD + 14
	local mapH = math.ceil(#maps / 2) * (MAP_CARD + GAP) - GAP + 2 * PAD
	local battleY = mapY + LABEL + mapH + 14
	local battleH = if upright then 194 else 336
	local battleW = if upright then inside else inside - 324
	local levelX = if upright then left else left + battleW + 22
	local levelY = if upright then battleY + LABEL + battleH + 14 else battleY
	local levelW = width - left - levelX
	local levelH = if upright then 60 else 79
	local levelWell = 3 * levelH + 2 * GAP + 2 * PAD
	local goY = levelY + LABEL + levelWell + 13
	local height = goY + 138
	local frame = create("Frame", {
		Name = "TabletSetup",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(width, height),
		Parent = parent,
	})
	glass(frame, Rect.new(0, 0, width, height))
	logo(frame, Vector2.new(25, 20))
	Parts.cornerGear(frame, width - 70, 39).Activated:Connect(actions.settings)
	Parts.tray(frame, 26, 94, width - 52, goY + 76 - 94, true, true)
	local tabStart = 149 -- clear the tilted wordmark and its shadow
	local tabWidth = (width - tabStart - 76 - GAP) / 2
	local tabs = {}
	for i = 1, 2 do
		local single = i == 1
		local x = tabStart + (i - 1) * (tabWidth + GAP)
		local tab = create("CanvasGroup", {
			Name = if single then "Single player" else "Multiplayer",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, 35),
			Size = UDim2.fromOffset(tabWidth, 60),
			Parent = frame,
		})
		local setLine = Parts.playTab(tab, 0, 0, tabWidth, 60)
		setLine(single, if single then "You versus the bots" else "Online room")
		local button = create(
			"TextButton",
			{ BackgroundTransparency = 1, Text = "", Size = UDim2.fromScale(1, 1), Parent = tab }
		)
		button.Activated:Connect(function()
			actions.mode(single)
		end)
		tabs[i] = tab
	end
	Parts.sectionLabel(frame, Vector2.new(left, tankY), "YOUR TANK")
	Parts.well(frame, left, tankY + LABEL, inside, cardHeight + 2 * PAD)
	local tanks: { [string]: Phone.Card } = {}
	local w = (inside - 2 * PAD - 2 * GAP) / 3
	for i, id in Config.VehicleOrder do
		local card = makeCard(
			frame,
			Vector2.new(left + PAD + (i - 1) * (w + GAP), tankY + LABEL + PAD),
			Vector2.new(w, cardHeight),
			id,
			false,
			nil
		)
		card.button.Activated:Connect(function()
			actions.choose(id)
		end)
		tanks[id] = card
	end
	local note = Parts.sectionLabel(frame, Vector2.new(left, mapY), "MAP")
	Parts.well(frame, left, mapY + LABEL, inside, mapH)
	local mapCards: { [string]: Parts.MapCardView } = {}
	local mapW = (inside - 2 * PAD - GAP) / 2
	for i, id in maps do
		local info = Layout.maps[id]
		local art = Catalog.MAP_CARDS[id]
		local x = left + PAD + ((i - 1) % 2) * (mapW + GAP)
		local y = mapY + LABEL + PAD + ((i - 1) // 2) * (MAP_CARD + GAP)
		local card = Parts.mapCard(
			frame,
			Vector2.new(x, y),
			Vector2.new(mapW, MAP_CARD),
			id,
			info.name,
			art.shortDescription or art.description,
			HudKit.hex(art.tint),
			info.extra
		)
		card.button.Activated:Connect(function()
			actions.map(id)
		end)
		mapCards[id] = card
	end
	Parts.sectionLabel(frame, Vector2.new(left, battleY), "BATTLE")
	Parts.well(frame, left, battleY + LABEL, battleW, battleH)
	local posters: { Parts.BattleCardView } = {}
	local posterW = (battleW - 2 * PAD - GAP) / 2
	local posterY = battleY + LABEL + PAD
	for i, format in Catalog.BATTLE_FORMATS do
		local pos = Vector2.new(left + PAD + (i - 1) * (posterW + GAP), posterY)
		local poster = Parts.battleCard(
			frame,
			pos,
			Vector2.new(posterW, battleH - 2 * PAD),
			format.name,
			format.id == "Team"
		)
		poster.button.Name = format.name
		poster.button.Activated:Connect(function()
			actions.mode(format.id == "Solo")
		end)
		posters[i] = poster
	end
	Parts.sectionLabel(frame, Vector2.new(levelX, levelY), "DIFFICULTY")
	Parts.well(frame, levelX, levelY + LABEL, levelW, levelWell)
	local levels: { [string]: Parts.DifficultyView } = {}
	for i, option in Catalog.DIFFICULTY_OPTIONS do
		local pos = Vector2.new(levelX + PAD, levelY + LABEL + PAD + (i - 1) * (levelH + GAP))
		local part = Parts.difficultySegment(
			frame,
			pos,
			Vector2.new(levelW - 2 * PAD, levelH),
			i,
			option.name,
			option.detail
		)
		part.button.Activated:Connect(function()
			actions.difficulty(option.id)
		end)
		levels[option.id] = part
	end
	local go, setGo = Parts.primaryButton(
		frame,
		Vector2.new(levelX, goY),
		Vector2.new(levelW, 62),
		"GO!",
		HudKit.DISPLAY,
		40,
		4
	)
	go.Activated:Connect(actions.deploy)
	HudKit.rect(frame, 26, height - 62, width - 52, 1, HudKit.hex(0x9fd0ff), 0.12)
	strip(frame, Vector2.new(width / 2, height - 34))
	return {
		frame = frame,
		selectTank = function(chosen)
			for id, card in tanks do
				card.setSelected(chosen == id)
			end
		end,
		refresh = function(team)
			local complete = true
			for _, card in tanks do
				complete = card.refresh(team) and complete
			end
			for _, poster in posters do
				complete = poster.refresh() and complete
			end
			return complete
		end,
		update = function(choices)
			for i, tab in tabs do
				tab.GroupTransparency = if (i == 1) == choices.solo then 0 else 0.45
				tab.Visible = choices.first or i == 2
			end
			note.Text = choices.mapNote
			note.TextColor3 = if choices.message then HudKit.hex(0xffafb2) else HudKit.hex(0xd3e7f5)
			for id, card in mapCards do
				card.set(Parts.mapState(id, Layout.maps[id].extra, choices))
			end
			for id, level in levels do
				level.set(choices.difficulty == id, choices.canPick)
			end
			for i, format in Catalog.BATTLE_FORMATS do
				local poster = posters[i]
				local team = format.id == "Team"
				poster.frame.Visible = choices.first or team
				local x = if choices.first
					then left + PAD + (i - 1) * (posterW + GAP)
					else left + (battleW - posterW) / 2
				poster.frame.Position = UDim2.fromOffset(x, posterY)
				poster.set(
					choices.solo == not team,
					choices.first,
					if team then choices.teamDetail else format.detail
				)
			end
			setGo(if choices.first then "GO!" else "NEXT LIFE")
		end,
	}
end
return Tablet
