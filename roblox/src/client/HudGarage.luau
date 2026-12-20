--!strict
-- Previewing a locked item is local. Only an explicit equip asks the server
-- to change the player's look. Voting continues behind this screen.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local Shared = ReplicatedStorage.Shared
local Career = require(Shared.Career)
local TankFinish = require(Shared.TankFinish)
local Report = require(Shared.BattleReport)
local Config = require(Shared.Config)
local Net = require(Shared.Net)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Stage = require(script.Parent.GarageStage)
local Sounds = require(script.Parent.Sounds)
local player = Players.LocalPlayer
local hex = K.hex
local Garage = {}
local rarity = {
	Common = K.TEXT_DIM,
	Rare = hex(0x5fdcff),
	Epic = hex(0xe59bff),
	Legendary = K.GOLD,
} :: { [string]: Color3 }
local headings = { Paint = "PAINT", Trail = "TRAILS", Flag = "FLAGS" } :: { [string]: string }

local function swatch(box: Frame, slot: string, item: Career.Finish, teamColor: Color3?)
	box:ClearAllChildren()
	K.corner(7).Parent = box
	local a = teamColor or hex(item.from)
	local b = if teamColor then teamColor:Lerp(K.INK_1, 0.6) else hex(item.to)
	-- UIGradient multiplies its base. Keep the supplied team colour intact.
	box.BackgroundColor3 = if teamColor then K.WHITE else b
	if item.id == "Stock" then
		K.hgradient({ { 0, a }, { 1, b } }).Parent = box
		K.rect(box, 18, 21, 28, 4, K.WHITE, 0.9, 2)
	elseif slot == "Flag" then
		box.BackgroundColor3 = K.INK_1
		K.rect(box, 13, 7, 3, 32, K.WHITE)
		K.rect(box, 16, 8, 34, 20, b)
		if item.id == "Royal" then
			K.rect(box, 23, 18, 20, 6, a)
			for i = 0, 2 do
				local height = if i == 1 then 8 else 5
				K.rect(box, 23 + i * 8, 18 - height, 4, height, a)
			end
		elseif item.id == "Comet" then
			K.rect(box, 16, 16, 21, 3, a)
			K.rect(box, 32, 13, 10, 10, a).Rotation = 45
		elseif item.id == "Checkers" then
			K.rect(box, 16, 8, 34, 20, a)
			for i = 0, 2 do
				K.rect(box, 16 + i * 11, 8 + i % 2 * 10, 11, 10, b)
			end
		else
			K.rect(box, 31, 8, 4, 20, K.WHITE)
			K.rect(box, 35, 8, 15, 20, a)
		end
	elseif slot == "Trail" then
		box.BackgroundColor3 = K.INK_1
		for i = 0, 1 do
			local stripe = K.rect(box, 7 + 7 * i, 13 + 11 * i, 42, 6, K.WHITE, 1, 3)
			K.hgradient({ { 0, b }, { 0.55, TankFinish.midpoint(item.id, a, b) }, { 1, a } }).Parent =
				stripe
		end
	elseif item.id == "Arctic" then
		for i = 0, 2 do
			K.rect(box, 6 + 17 * i, 8 + 10 * (i % 2), 18, 19, a)
			K.rect(box, 10 + 17 * i, 18 - 8 * (i % 2), 11, 14, hex(0x7aaad6))
		end
	else
		for i = 0, 2 do
			K.rect(box, 12 + 16 * i, 7, 8, 32, a).Rotation = if item.id == "Lava"
					and i == 1
				then -24
				else 24
		end
	end
end

local function equipped(slot: string): string
	return player:GetAttribute(Career.fields[slot]) or "Stock"
end

-- Only results introduce rewards. Keep false after viewing one so rebuilding
-- the same result on rotation cannot mark it new again.
local unseen: { [string]: { [string]: boolean } } = {}
for _, slot in Career.slots do
	unseen[slot] = {}
end

function Garage.noteRewards(before: number, points: number, mastery: { string }?)
	for _, slot in Career.slots do
		local rewards = unseen[slot]
		for _, item in Career.catalog[slot] do
			if before < item.cost and item.cost <= points and rewards[item.id] == nil then
				rewards[item.id] = true
			end
		end
		local service = Career.service[slot]
		if before < service.cost and service.cost <= points and rewards[service.id] == nil then
			rewards[service.id] = true
		end
		local id = Career.mastery[slot].item.id
		if mastery and table.find(mastery, slot) and rewards[id] == nil then
			rewards[id] = true
		end
		-- The podium can equip the featured reward before the Garage opens.
		rewards[equipped(slot)] = false
	end
end

function Garage.ready(): boolean
	local state = player:GetAttribute("CareerStatus")
	return state ~= nil and state ~= "Loading"
end

local function ownedItem(slot: string, id: string, points: number): Career.Finish?
	local goal = Career.mastery[slot]
	if id == goal.item.id then
		return if (player:GetAttribute(goal.field) or 0) >= goal.target then goal.item else nil
	end
	return Career.item(slot, id, points)
end

-- Use the podium's order: the first points unlock (including Solar Flare)
-- before mastery. Results can arrive before the profile attributes.
local function newReward(): (string?, string?)
	if not Garage.ready() then
		return nil, nil
	end
	local points = player:GetAttribute("CareerPoints") or 0
	local category: string? = nil
	local best: Career.Finish? = nil
	for _, slot in Career.slots do
		local rewards = unseen[slot]
		rewards[equipped(slot)] = false
		for id, fresh in rewards do
			local item = if fresh then ownedItem(slot, id, points) else nil
			if
				item and (not best or (item.cost > 0 and (best.cost == 0 or item.cost < best.cost)))
			then
				category, best = slot, item
			end
		end
	end
	return category, if best then best.id else nil
end

-- Refresh with the entry's profile updates and when returning from a preview.
function Garage.markEntry(owner: Frame, button: TextButton): () -> ()
	local badge =
		UI.text(button, "NEW", button.Size.X.Offset - 51, 2, 46, 20, 13, K.INK_1, true, true)
	badge.Name = "NewReward"
	badge.BackgroundColor3 = K.GOLD
	badge.BackgroundTransparency = 0
	K.corner(6).Parent = badge
	local function update()
		badge.Visible = newReward() ~= nil
	end
	owner:GetPropertyChangedSignal("Visible"):Connect(update)
	return update
end

function Garage.open(owner: Frame, vehicle: string, team: number, saved: { [string]: any }?)
	local parent = owner.Parent :: Frame
	if not owner.Visible or not parent or parent:FindFirstChild("CustomGarage") then
		return
	end
	local previous = GuiService.SelectedObject
	owner.Visible = false
	local shade = K.create("Frame", {
		Name = "CustomGarage",
		Active = true,
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = K.WHITE,
		Parent = parent,
	}, { K.vgradient({ { 0, hex(0x142e50) }, { 1, hex(0x050e1e) } }) })
	local tall = parent.AbsoluteSize.Y > parent.AbsoluteSize.X
	local w, h = if tall then 550 else 1050, if tall then 967 else 620
	local root = UI.canvas(shade, "Showroom", w, h)
	local slot = if saved then saved.Slot else "Paint"
	local selected = if saved then saved.Item else equipped(slot)
	-- A profile may arrive after opening the showroom. Only replace the
	-- default preview, never a choice the driver made while waiting.
	local following = if saved then saved.Following == true else true
	local chooseInitial = not saved
	local index = table.find(Config.VehicleOrder, vehicle) or 2
	local connections = {}
	local function close()
		if not shade.Parent then
			return
		end
		shade:Destroy()
		owner.Visible = true
		if previous and previous.Parent then
			GuiService.SelectedObject = previous
		end
	end
	table.insert(
		connections,
		owner.Destroying:Connect(function()
			shade:Destroy()
		end)
	)
	shade.Destroying:Once(function()
		for _, connection in connections do
			connection:Disconnect()
		end
	end)
	local back = UI.action(root, "BACK", 0, 3, 116, 54, false, close)
	if previous then
		GuiService.SelectedObject = back
	end
	UI.text(root, "GARAGE", 137, -3, w - 314, 65, if tall then 36 else 46, K.WHITE, true)
	local pointsLabel = UI.text(root, "", w - 175, 5, 175, 48, 26, K.GOLD, true)
	pointsLabel.TextXAlignment = Enum.TextXAlignment.Right
	local starLabel = UI.text(root, "", w - 175, 43, 175, 22, 15, K.GOLD_HOT, true)
	starLabel.TextXAlignment = Enum.TextXAlignment.Right
	local stageW, stageH = if tall then w else 579, if tall then 310 else 408
	local stage = K.rect(root, 0, 76, stageW, stageH, K.WHITE, 1, 17)
	stage.Name = "Display"
	K.vgradient({ { 0, hex(0x1c3d67) }, { 0.54, hex(0x376695) }, { 1, hex(0x0b1c34) } }).Parent =
		stage
	K.stroke(K.TEXT_LABEL, 2, 0.47).Parent = stage
	local show = Stage.build(stage, team)
	local name = UI.text(stage, "", 0, 9, stageW, 45, 27, K.WHITE, true, true)
	local hint = K.rect(stage, stageW / 2 - 84, stageH - 35, 168, 27, K.INK_1, 0.88, 12)
	local prompt = UI.text(hint, "DRAG TO ROTATE", 0, 0, 168, 27, 14, K.TEXT_LABEL, false, true)
	local function countdown()
		local clock = owner:GetAttribute("Countdown")
		local timed = clock and clock ~= ""
		prompt.Text = if not timed
			then "DRAG TO ROTATE"
			elseif owner.Name == "PickTank" then "LIVE   " .. clock
			else "VOTE ENDS  " .. clock
		prompt.TextColor3 = if timed then K.GOLD else K.TEXT_LABEL
	end
	table.insert(connections, owner:GetAttributeChangedSignal("Countdown"):Connect(countdown))
	countdown()
	local function preview()
		local function pick(category: string)
			return if category == slot then selected else equipped(category)
		end
		local id = Config.VehicleOrder[index]
		shade:SetAttribute("Vehicle", id)
		shade:SetAttribute("Slot", slot)
		shade:SetAttribute("Item", selected)
		shade:SetAttribute("Following", following)
		name.Text = Config.Vehicles[id].name
		show(id, pick("Paint"), pick("Flag"), pick("Trail"), slot)
	end
	for _, side in { -1, 1 } do
		UI.action(
			stage,
			if side < 0 then "◀" else "▶",
			if side < 0 then 14 else stageW - 69,
			10,
			55,
			49,
			false,
			function()
				index = (index - 1 + side) % #Config.VehicleOrder + 1
				Sounds.play("tankSelect")
				preview()
			end
		)
	end

	local left, top = if tall then 0 else 605, if tall then 483 else 76
	local width = w - left
	local nextY = if tall then 402 else 506
	local nextH = if tall then 65 else 105
	local cardW = (stageW - 12) / 2
	local function rewardCard(id: string, x: number, background: number)
		local button = K.create("TextButton", {
			Name = id,
			Text = "",
			BackgroundColor3 = hex(background),
			Position = UDim2.fromOffset(x, nextY),
			Size = UDim2.fromOffset(cardW, nextH),
			Parent = root,
		}, { K.corner(12) })
		local title = UI.text(
			button,
			"",
			13,
			if tall then 1 else 8,
			cardW - 26,
			if tall then 24 else 32,
			if tall then 16 else 19,
			K.WHITE,
			true
		)
		local detail = UI.text(
			button,
			"",
			13,
			if tall then 24 else 40,
			cardW - 26,
			if tall then 22 else 27,
			if tall then 14 else 16,
			K.TEXT_LABEL
		)
		local arrow = UI.text(
			button,
			"›",
			cardW - 35,
			if tall then 0 else 6,
			27,
			28,
			24,
			K.WHITE,
			true,
			true
		)
		arrow.Name = "Preview"
		local track = K.rect(button, 13, if tall then 49 else 77, cardW - 26, 8, K.INK_1, 1, 4)
		local fill = K.rect(track, 0, 0, 0, 8, K.GOLD, 1, 4)
		return button, title, detail, fill, arrow
	end
	local nextButton, nextText, remaining, progress = rewardCard("NextUnlock", 0, 0x142d4c)
	local masteryButton, masteryTitle, objective, record =
		rewardCard("Mastery", cardW + 12, 0x322451)
	local serviceEdge = K.stroke(K.GOLD, 2)
	serviceEdge.Parent = nextButton
	local masteryEdge = K.stroke(K.GOLD, 2)
	masteryEdge.Parent = masteryButton
	local rows, tabs = {}, {}
	local refresh: () -> ()
	local function selectItem(category: string, id: string, follow: boolean?)
		chooseInitial = false
		if slot ~= category or selected ~= id then
			Sounds.play("vote")
		end
		following = follow == true
		slot, selected = category, id
		refresh()
	end
	nextButton.Activated:Connect(function()
		local category, target = Career.nextUnlock(player:GetAttribute("CareerPoints") or 0)
		if category and target then
			selectItem(category, target.id)
		else
			selectItem(slot, Career.service[slot].id)
		end
	end)
	masteryButton.Activated:Connect(function()
		selectItem(slot, Career.mastery[slot].item.id)
	end)
	local tabW = (width - 20) / 3
	for i, category in Career.slots do
		local tab = K.create("TextButton", {
			Name = category,
			Text = "",
			FontFace = K.DISPLAY,
			TextSize = K.textSize(K.DISPLAY, 20),
			Position = UDim2.fromOffset(left + (i - 1) * (tabW + 10), top),
			Size = UDim2.fromOffset(tabW, 54),
			Parent = root,
		}, { K.corner(10) })
		tabs[category] = tab
		tab.Activated:Connect(function()
			selectItem(category, equipped(category), true)
		end)
	end
	local rowH = if tall then 59 else 66
	for i = 1, #Career.finishes do
		local edge = K.stroke(K.PLATE_EDGE, 2, 0.76)
		local button = K.create("TextButton", {
			Text = "",
			Position = UDim2.fromOffset(left, top + 68 + (i - 1) * (rowH + 9)),
			Size = UDim2.fromOffset(width, rowH),
			Parent = root,
		}, { K.corner(10), edge })
		local icon = K.rect(button, 10, (rowH - 46) / 2, 64, 46, K.WHITE)
		local label = UI.text(button, "", 87, 4, width - 202, 29, 20, K.WHITE, true)
		local grade = UI.text(button, "", 87, 32, width - 202, 22, 13, K.TEXT_DIM)
		local status = UI.text(button, "", width - 123, 0, 111, rowH, 16, K.TEXT_LABEL, true)
		status.TextXAlignment = Enum.TextXAlignment.Right
		button.Activated:Connect(function()
			selectItem(slot, Career.catalog[slot][i].id)
		end)
		rows[i] = function(item: Career.Finish, points: number)
			local active = selected == item.id
			local owned = points >= item.cost
			local color = rarity[item.rarity]
			if button.Name ~= item.id or icon:GetAttribute("Slot") ~= slot then
				button.Name = item.id
				icon:SetAttribute("Slot", slot)
				local issue = if slot == "Paint" and item.id == "Stock"
					then Config.Teams[team]
					else nil
				swatch(icon, slot, item, if issue then issue.color else nil)
				label.Text = string.upper(item.name)
					.. (if issue then "  /  " .. issue.name else "")
			end
			button.BackgroundColor3 = if active then hex(0x22496e) else hex(0x122a47)
			edge.Color = if active then K.GOLD else color
			edge.Transparency = if active then 0 else 0.79
			grade.Text = string.upper(item.rarity)
			grade.TextColor3 = color
			local fresh = owned and unseen[slot][item.id]
			status.Text = if equipped(slot) == item.id
				then "EQUIPPED"
				elseif fresh then "NEW"
				elseif owned then "OWNED"
				else item.cost .. " PTS"
			status.TextColor3 = if equipped(slot) == item.id or fresh
				then K.GOLD
				elseif owned then K.TEXT_LABEL
				else K.TEXT_DIM
		end
	end
	local function masteryBest(): number
		return player:GetAttribute(Career.mastery[slot].field) or 0
	end
	local action = UI.action(root, "EQUIP", left, h - 73, width, 66, true, function()
		if
			Garage.ready()
			and selected ~= equipped(slot)
			and ownedItem(slot, selected, player:GetAttribute("CareerPoints") or 0)
		then
			Net.remote("Command"):FireServer({ kind = "finish", slot = slot, finish = selected })
			Sounds.play("equip")
		end
	end)
	local caption = action:FindFirstChildOfClass("TextLabel") :: TextLabel
	K.setTextSize(caption, 24)
	refresh = function()
		local points = player:GetAttribute("CareerPoints") or 0
		local state = player:GetAttribute("CareerStatus")
		local ready = Garage.ready()
		if chooseInitial and ready then
			chooseInitial = false
			local category, reward = newReward()
			if category and reward then
				slot, selected, following = category, reward, false
			else
				-- After Prism each tab has its own Service Star card. Show
				-- the next one without previewing a locked item.
				slot = Career.nextService(points) or slot
			end
		end
		if following then
			selected = equipped(slot)
		end
		pointsLabel.Text = if not ready
			then "LOADING…"
			elseif state == "Retrying" then "SAVE PENDING"
			else points .. " PTS"
		-- Locked previews must not dismiss a reward the player has yet to earn.
		if unseen[slot][selected] and ready and ownedItem(slot, selected, points) then
			unseen[slot][selected] = false
		end
		for category, button in tabs do
			local rewards = unseen[category]
			rewards[equipped(category)] = false
			local fresh = false
			for id, pending in rewards do
				if pending and ready and ownedItem(category, id, points) then
					fresh = true
					break
				end
			end
			button.Text = headings[category] .. (if fresh then "  ·  NEW" else "")
			button.BackgroundColor3 = if category == slot then K.GOLD else hex(0x203c5e)
			button.TextColor3 = if category == slot
				then K.INK_1
				elseif fresh then K.GOLD
				else K.WHITE
		end
		for i, paint in rows do
			paint(Career.catalog[slot][i], points)
		end
		local _, target = Career.nextUnlock(points)
		serviceEdge.Enabled = not target and selected == Career.service[slot].id
		nextText.TextColor3 = if target then K.WHITE else K.GOLD
		if target then
			starLabel.Text = ""
			nextText.Text = "NEXT   /   " .. string.upper(target.name)
			local needed = target.cost - points
			remaining.Text = if needed == 1 then "1 point to go" else needed .. " points to go"
			progress.Size = UDim2.fromScale(points / target.cost, 1)
		else
			local stars, needed, fraction = Career.serviceProgress(points)
			starLabel.Text = Career.serviceLabel(stars)
			local service = Career.service[slot]
			local required = Career.serviceProgress(service.cost)
			local status = if equipped(slot) == service.id
				then "EQUIPPED"
				elseif unseen[slot][service.id] then "NEW"
				elseif points >= service.cost then "OWNED"
				else `STAR {required}`
			nextText.Text = string.upper(service.name) .. " / " .. status
			remaining.Text = if needed == 1
				then "1 pt to next star"
				else needed .. " pts to next star"
			progress.Size = UDim2.fromScale(fraction, 1)
		end
		local goal = Career.mastery[slot]
		local best = masteryBest()
		local mastered = best >= goal.target
		local viewing = selected == goal.item.id
		local color = hex(goal.item.from)
		masteryEdge.Enabled = viewing
		masteryTitle.TextColor3 = color
		masteryTitle.Text = "MASTERY   /   " .. string.upper(goal.item.name)
		local fresh = mastered and unseen[slot][goal.item.id]
		objective.TextColor3 = if fresh then K.GOLD else K.TEXT_LABEL
		objective.Text = if equipped(slot) == goal.item.id
			then "Equipped"
			elseif fresh then "NEW · Tap to preview"
			elseif mastered then (if viewing then "Unlocked" else "Unlocked · Tap to preview")
			else goal.objective
		record.BackgroundColor3 = color
		record.Size = UDim2.fromScale(math.min(1, best / goal.target), 1)
		local item = Career.item(slot, selected, math.huge)
		local using = selected == equipped(slot)
		local missing = if item then item.cost - points else 0
		action.Interactable = not using and missing <= 0 and (not viewing or mastered) and ready
		action.BackgroundColor3 = if action.Interactable then K.WHITE else hex(0x203e62)
		local gradient = action:FindFirstChildOfClass("UIGradient")
		if gradient then
			gradient.Enabled = action.Interactable
		end
		local edge = action:FindFirstChildOfClass("UIStroke")
		if edge then
			edge.Color = if action.Interactable then K.GOLD_HOT else hex(0x36597d)
		end
		caption.TextColor3 = if action.Interactable then K.INK_1 else K.TEXT_LABEL
		caption.Text = if not ready
			then "LOADING…"
			elseif using then "EQUIPPED"
			elseif viewing and not mastered then "BEST   /   " .. (if slot == "Trail"
				then Report.duration(best) .. " OF " .. Report.duration(goal.target)
				else best .. " OF " .. goal.target .. " KOs")
			elseif missing == 1 then "LOCKED   /   1 MORE PT"
			elseif missing > 0 then "LOCKED   /   " .. missing .. " MORE PTS"
			else "EQUIP " .. string.upper(slot)
		preview()
	end
	for _, field in
		{
			"CareerPoints",
			"CareerStatus",
			"CareerFinish",
			"CareerFlag",
			"CareerPaint",
			"BestStreak",
			"BestKOs",
			"SoloTime",
		}
	do
		table.insert(connections, player:GetAttributeChangedSignal(field):Connect(refresh))
	end
	refresh()
end
return Garage
