--!strict
-- All point totals and the selected finish come back from the server.
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Career = require(Shared.Career)
local Net = require(Shared.Net)
local Sounds = require(script.Parent.Sounds)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)

local player = Players.LocalPlayer
local Garage = require(script.Parent.HudGarage)
local Leaders = require(script.Parent.HudLeaders)
local HudCareer = {}
local hex = K.hex
local function watch(root: Frame, update: () -> ())
	local connections = {}
	for _, field in { "CareerPoints", "CareerFinish", "CareerStatus", "CareerPaint", "CareerFlag" } do
		table.insert(connections, player:GetAttributeChangedSignal(field):Connect(update))
	end
	root.Destroying:Once(function()
		for _, connection in connections do
			connection:Disconnect()
		end
	end)
	update()
end

local function equip(item: Career.Finish, slot: string?)
	Net.remote("Command"):FireServer({ kind = "finish", finish = item.id, slot = slot })
	Sounds.play("pickup")
end

-- Twin speed streaks echo the trail a player sees behind the tracks.
local function swatch(parent: Instance, x: number, y: number, width: number, item: Career.Finish)
	local colors = { { 0, hex(item.to) }, { 1, hex(item.from) } }
	if item.id == "Prism" then
		table.insert(colors, 2, { 0.5, K.GOLD })
	end
	for i = 0, 1 do
		local offset = i * width * 0.13
		local line = K.rect(parent, x + offset, y + i * 9, width - offset, 6, K.WHITE, 1, 3)
		K.hgradient(colors, { { 0, 0.02 }, { 0.55, 1 }, { 1, 1 } }).Parent = line
		K.rect(line, width - offset - 9, 0, 8, 6, K.WHITE, 0.7, 3)
	end
end

local function progress(parent: Instance, x: number, y: number, w: number)
	local track = K.rect(parent, x, y, w, 10, hex(0x081529), 1, 5)
	local fill = K.rect(track, 0, 0, 0, 10, K.WHITE, 1, 5)
	K.hgradient({ { 0, hex(0xff873b) }, { 1, hex(0xffec69) } }).Parent = fill
	return fill
end

local function saveState(): string?
	local state = player:GetAttribute("CareerStatus")
	if state == "Loading" then
		return "LOADING CAREER…"
	end
	if state == "Retrying" then
		return "SAVE PENDING   /   RETRYING"
	end
	return nil
end

-- A compact garage remains available between rounds, even if the player
-- missed an unlock on the six-second result screen.
local ROW_GAP = 22
local ENTRY_HEIGHT = 44
local TILE_HEIGHT = 86
local BOTTOM_PAD = 14
HudCareer.HEIGHT = ROW_GAP + ENTRY_HEIGHT + ROW_GAP + TILE_HEIGHT + BOTTOM_PAD
function HudCareer.collection(
	root: Frame,
	actionsBottom: number,
	w: number,
	vehicle: () -> string,
	team: number
)
	local compact = w < 640
	local y = actionsBottom + ROW_GAP
	local tileY = y + ENTRY_HEIGHT + ROW_GAP
	local entryWidth = if compact then 185 else 240
	local entry = UI.action(root, "GARAGE", 0, y, entryWidth, ENTRY_HEIGHT, true, function()
		Garage.open(root, vehicle(), team)
	end)
	local title = entry:FindFirstChildOfClass("TextLabel") :: TextLabel
	K.setTextSize(title, if compact then 16 else 18)
	local gap = if compact then 12 else 18
	local boardWidth = if compact then 132 else 176
	local leaders = UI.action(
		root,
		"LEADERBOARDS",
		entryWidth + gap,
		y,
		boardWidth,
		ENTRY_HEIGHT,
		false,
		function()
			Leaders.open(root)
		end
	)
	K.setTextSize(
		leaders:FindFirstChildOfClass("TextLabel") :: TextLabel,
		if compact then 15 else 18
	)
	local left = entryWidth + boardWidth + 2 * gap
	local goal =
		UI.text(root, "", left, y - 2, w - left, 29, if compact then 14 else 18, K.TEXT_LABEL, true)
	goal.TextXAlignment = Enum.TextXAlignment.Right
	local fill = progress(root, left, y + ENTRY_HEIGHT - 10, w - left)
	local width = (w - gap * (#Career.finishes - 1)) / #Career.finishes
	local refresh = {}
	for i, item in Career.finishes do
		local rim = K.stroke(K.PLATE_EDGE, 1, 0.6)
		local tile = K.create("TextButton", {
			Name = item.id,
			Text = "",
			Parent = root,
			AutoButtonColor = true,
			BackgroundColor3 = K.WHITE,
			Position = UDim2.fromOffset((i - 1) * (width + gap), tileY),
			Size = UDim2.fromOffset(width, TILE_HEIGHT),
		}, {
			K.corner(10),
			rim,
			K.vgradient({ { 0, hex(item.to):Lerp(hex(0x0c1830), 0.64) }, { 1, hex(0x102139) } }),
		})
		swatch(tile, width * 0.1, 10, width * 0.8, item)
		UI.text(
			tile,
			string.upper(item.name),
			0,
			29,
			width,
			26,
			if compact then 15 else 19,
			K.WHITE,
			true,
			true
		)
		local status =
			UI.text(tile, "", 0, 55, width, 24, if compact then 13 else 15, K.TEXT_DIM, true, true)
		tile.Activated:Connect(function()
			if (player:GetAttribute("CareerPoints") or 0) >= item.cost then
				equip(item)
			end
		end)
		table.insert(refresh, function(points: number, selected: string)
			local owned = points >= item.cost
			local active = selected == item.id
			rim.Color = if active then K.GOLD else hex(item.from)
			rim.Thickness = if active then 3 else 1
			rim.Transparency = if active then 0 elseif owned then 0.2 else 0.75
			status.Text = if active
				then "EQUIPPED"
				elseif owned then "EQUIP"
				else item.cost .. " PTS"
			status.TextColor3 = if active
				then K.GOLD
				elseif owned then hex(item.from)
				else K.TEXT_DIM
			tile.Selectable = owned
			tile.AutoButtonColor = owned
		end)
	end
	watch(root, function()
		local points = player:GetAttribute("CareerPoints") or 0
		local _, nextItem = Career.nextUnlock(points)
		title.Text = "GARAGE    /    " .. points .. " PTS"
		goal.Text = if points == 0
			then "1 BATTLE  /  SOLAR FLARE"
			elseif nextItem then (nextItem.cost - points) .. " TO " .. string.upper(
				nextItem.name
			)
			else "COLLECTION COMPLETE"
		goal.Text = saveState() or goal.Text
		fill.Size = UDim2.fromScale(if nextItem then points / nextItem.cost else 1, 1)
		for _, paint in refresh do
			paint(points, player:GetAttribute("CareerFinish") or "Stock")
		end
	end)
end

HudCareer.RESULT_HEIGHT = 143
function HudCareer.result(
	root: Frame,
	x: number,
	y: number,
	w: number,
	earned: number,
	reason: string?
)
	local small = w < 660
	local phone = w < 450
	local panel = K.rect(root, x, y, w, 100, K.WHITE, 1, 14)
	panel.Name = "Career"
	K.hgradient({ { 0, hex(0x274566) }, { 0.6, hex(0x142d50) }, { 1, hex(0x183958) } }).Parent =
		panel
	local border = K.stroke(K.PLATE_EDGE, 2, 0.35)
	border.Parent = panel
	local amountWidth = if phone then 86 elseif small then 116 else 188
	local amount = UI.text(
		panel,
		"+" .. earned,
		0,
		4,
		amountWidth,
		60,
		if phone then 32 else 47,
		K.GOLD,
		true,
		true
	)
	UI.text(
		panel,
		"CAREER PTS",
		0,
		62,
		amountWidth,
		26,
		if phone then 13 else 17,
		K.TEXT_LABEL,
		true,
		true
	)
	local actionWidth = if phone then 78 elseif small then 118 else 195
	local width = w - amountWidth - actionWidth - 28
	local headline = UI.text(
		panel,
		"",
		amountWidth,
		10,
		width,
		34,
		if phone then 15 elseif small then 20 else 25,
		K.WHITE,
		true
	)
	local smallPrint =
		UI.text(panel, "", amountWidth, 63, width, 26, if phone then 12 else 16, K.TEXT_DIM, true)
	local fill = progress(panel, amountWidth, 49, width)
	local button = UI.action(
		panel,
		"EQUIP",
		w - actionWidth - 14,
		19,
		actionWidth,
		62,
		true,
		function()
			local total = player:GetAttribute("CareerPoints") or 0
			local slot, unlocked = Career.rewardPreview(total, earned)
			if unlocked and total >= unlocked.cost then
				equip(unlocked, slot)
			end
		end
	)
	local caption = button:FindFirstChildWhichIsA("TextLabel") :: TextLabel
	caption.TextSize = if phone then 14 elseif small then 20 else 25
	local preview = K.rect(panel, w - actionWidth - 14, 14, actionWidth, 72, K.INK_1, 0.4, 9)
	local nextReward =
		UI.text(panel, "", 0, 104, w, 27, if phone then 14 else 17, K.WHITE, true, true)
	local previous = -1
	watch(root, function()
		local points = player:GetAttribute("CareerPoints") or 0
		local before = math.max(0, points - earned)
		local slot, target, bonus = Career.rewardPreview(points, earned)
		local unlocked = target and points >= target.cost
		local selected = slot and target and player:GetAttribute(Career.fields[slot]) == target.id
		button.Visible = unlocked == true
		preview.Visible = not button.Visible
		caption.Text = if selected then "EQUIPPED" else "EQUIP"
		button.Interactable = not selected
		local item = target or Career.finishes[#Career.finishes]
		local label = string.upper(item.name)
		headline.Text = if unlocked
			then label .. " UNLOCKED!"
			elseif target then label .. "   /   " .. points .. " OF " .. item.cost
			else "COLLECTION COMPLETE"
		smallPrint.Text = saveState() or reason or ""
		local _, nextItem = Career.nextUnlock(points)
		nextReward.Visible = bonus ~= nil or (unlocked == true and nextItem ~= nil)
		if bonus then
			nextReward.TextColor3 = hex(bonus.from)
			nextReward.Text = "ALSO UNLOCKED   /   " .. string.upper(bonus.name)
		elseif nextReward.Visible and nextItem then
			nextReward.TextColor3 = hex(nextItem.from)
			nextReward.Text = string.format(
				"NEXT   /   %s   ·   %d PTS TO GO",
				string.upper(nextItem.name),
				nextItem.cost - points
			)
		end
		if points == previous then
			return
		end
		local first = previous < 0
		previous = points
		border.Color = if unlocked then K.GOLD else hex(item.from)
		headline.TextColor3 = if unlocked then K.GOLD else K.WHITE
		preview:ClearAllChildren()
		K.corner(9).Parent = preview
		if slot == "Trail" then
			swatch(preview, 6, 14, actionWidth - 14, item)
		elseif slot then
			UI.text(
				preview,
				string.upper(slot),
				0,
				6,
				actionWidth,
				28,
				if phone then 14 else 18,
				K.WHITE,
				true,
				true
			)
		end
		UI.text(
			preview,
			if target then (item.cost - points) .. " TO GO" else points .. " PTS",
			0,
			32,
			actionWidth,
			34,
			if phone then 13 else 18,
			hex(item.from),
			true,
			true
		)
		fill.Size = UDim2.fromScale(math.min(1, before / item.cost), 1)
		TweenService:Create(
			fill,
			TweenInfo.new(0.8, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
			{ Size = UDim2.fromScale(math.min(1, points / item.cost), 1) }
		):Play()
		if first and earned > 0 then
			UI.pop(amount)
		end
	end)
end
return HudCareer
