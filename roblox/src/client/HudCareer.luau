--!strict
-- All point totals and the selected finish come back from the server.
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local AceHunt = require(Shared.AceHunt)
local Career = require(Shared.Career)
local TankFinish = require(Shared.TankFinish)
local Net = require(Shared.Net)
local Sounds = require(script.Parent.Sounds)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)

local player = Players.LocalPlayer
local Garage = require(script.Parent.HudGarage)
local Leaders = require(script.Parent.HudLeaders)
local Goals = require(script.Parent.HudDaily)
local HudCareer = {}
local hex = K.hex
local function watch(root: Frame, update: () -> ())
	local connections = {}
	for _, field in
		{
			"CareerPoints",
			"CareerFinish",
			"CareerStatus",
			"CareerPaint",
			"CareerFlag",
			"BestStreak",
			"BestKOs",
			"SoloTime",
		}
	do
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
	Sounds.play("equip")
end

-- Twin speed streaks echo the trail a player sees behind the tracks.
local function swatch(parent: Instance, x: number, y: number, width: number, item: Career.Finish)
	local colors = { { 0, hex(item.to) }, { 1, hex(item.from) } }
	if item.id == "Prism" or item.id == "Aurora" or item.id == "Dust" then
		table.insert(
			colors,
			2,
			{ 0.55, TankFinish.midpoint(item.id, hex(item.from), hex(item.to)) }
		)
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

-- Save only the open panel's presentation when its owner is rebuilt on rotation.
function HudCareer.restorePanel(parent: Instance): ((Frame, number) -> ())?
	local showroom = parent:FindFirstChild("CustomGarage")
	local rankings = parent:FindFirstChild("Leaderboards")
	if showroom then
		local preview = showroom:GetAttributes()
		return function(owner, team)
			Garage.open(owner, preview.Vehicle, team, preview)
		end
	elseif rankings then
		local tab = rankings:GetAttribute("Tab")
		return function(owner)
			Leaders.open(owner, tab)
		end
	elseif parent:FindFirstChild("DailyGoals") then
		return function(owner)
			Goals.open(owner)
		end
	end
	return nil
end

-- Keep the ballot focused on votes. The Garage owns all cosmetic choices.
local ROW_GAP = 22
local ENTRY_HEIGHT = 82
HudCareer.HEIGHT = ROW_GAP + ENTRY_HEIGHT + 58
function HudCareer.collection(
	root: Frame,
	actionsBottom: number,
	w: number,
	vehicle: () -> string,
	team: number,
	left: number?
)
	local x = left or 0
	local compact = w < 640
	local y = actionsBottom + ROW_GAP
	local gap = if compact then 12 else 18
	local width = (w - 2 * gap) / 3
	local entry = UI.action(root, "GARAGE", x, y, width, ENTRY_HEIGHT, false, function()
		Garage.open(root, vehicle(), team)
	end)
	local title = entry:FindFirstChildOfClass("TextLabel") :: TextLabel
	local updateBadge = Garage.markEntry(root, entry)
	K.setTextSize(title, if compact then 17 else 21)
	Goals.button(root, x + width + gap, y, width, ENTRY_HEIGHT)
	local leaders = UI.action(
		root,
		"LEADERBOARDS",
		x + 2 * (width + gap),
		y,
		width,
		ENTRY_HEIGHT,
		false,
		function()
			Leaders.open(root)
		end
	)
	K.setTextSize(
		leaders:FindFirstChildOfClass("TextLabel") :: TextLabel,
		if compact then 17 else 21
	)
	local line = y + ENTRY_HEIGHT + 12
	local amount = UI.text(root, "", x, line, 102, 30, 18, K.GOLD, true)
	local goal = UI.text(
		root,
		"",
		x + w - 214,
		line,
		214,
		30,
		if compact then 16 else 18,
		K.TEXT_LABEL,
		true
	)
	goal.Name = "NextReward"
	goal.TextXAlignment = Enum.TextXAlignment.Right
	local fill = progress(root, x + 108, line + 10, w - 335)
	watch(root, function()
		updateBadge()
		local points = player:GetAttribute("CareerPoints") or 0
		local _, nextItem = Career.nextUnlock(points)
		amount.Text = points .. " PTS"
		if nextItem then
			goal.Text = saveState()
				or (nextItem.cost - points) .. " TO " .. string.upper(nextItem.name)
			fill.Size = UDim2.fromScale(points / nextItem.cost, 1)
		else
			local stars, needed, fraction = Career.serviceProgress(points)
			local _, service = Career.nextService(points)
			local target = if service then string.upper(service.name) else `STAR {stars + 1}`
			goal.Text = saveState() or `{needed} TO {target}`
			fill.Size = UDim2.fromScale(fraction, 1)
		end
	end)
end

-- Compare only the unfinished prize selected by masteryHint. A completed
-- streak, for example, shouldn't hide a daily behind an early round KO goal.
local function earlyMastery(prize: Career.Finish): boolean
	for _, goal in Career.mastery do
		if goal.item == prize then
			return (player:GetAttribute(goal.field) or 0) < math.ceil(goal.target / 2)
		end
	end
	return false
end

HudCareer.RESULT_HEIGHT = 143
function HudCareer.result(
	root: Frame,
	x: number,
	y: number,
	w: number,
	earned: number,
	reason: string?,
	daily: number?,
	mastery: { string }?,
	solo: boolean?,
	postPoints: number?,
	largeEquip: boolean?,
	ace: AceHunt.Role?,
	firstKO: boolean?
)
	local small = w < 660
	local phone = w < 450
	local koOnly = firstKO and earned == 0
	local panel = K.rect(root, x, y, w, 100, K.WHITE, 1, 14)
	panel.Name = "Career"
	K.hgradient({ { 0, hex(0x274566) }, { 0.6, hex(0x142d50) }, { 1, hex(0x183958) } }).Parent =
		panel
	local border = K.stroke(K.PLATE_EDGE, 2, 0.35)
	border.Parent = panel
	local amountWidth = if phone then 86 elseif small then 116 else 188
	local amount = UI.text(
		panel,
		"+" .. (if koOnly then Career.FIRST_KO_BONUS else earned),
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
		if koOnly then "FIRST KO" else "CAREER PTS",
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
	if ace then
		local points = earned - AceHunt.BONUS - (daily or 0)
		local dailyLine = if daily and daily > 0 then ` + {daily} DAILY` else ""
		local title = if ace == "Escape" then "ESCAPE" else "HUNT"
		reason = `{AceHunt.BONUS} ACE {title} + {points} BATTLE{dailyLine}`
		smallPrint.TextColor3 = K.GOLD_HOT
	elseif daily and daily > 0 then
		reason = if small
			then `{daily} DAILY + {earned - daily} BATTLE`
			else `{daily} DAILY   +   {reason or ""}`
		smallPrint.TextColor3 = K.GOLD_HOT
	end
	smallPrint.Name = "Breakdown"
	local fill = progress(panel, amountWidth, 49, width)
	local actionHeight = if largeEquip then 90 elseif phone then 68 else 62
	local button = UI.action(
		panel,
		"EQUIP",
		w - actionWidth - 14,
		(100 - actionHeight) / 2,
		actionWidth,
		actionHeight,
		true,
		function()
			local total = postPoints or player:GetAttribute("CareerPoints") or 0
			local slot, unlocked = Career.resultRewards(total, earned, mastery, firstKO)
			if Garage.ready() and unlocked and total >= unlocked.cost then
				equip(unlocked, slot)
			end
		end
	)
	local caption = button:FindFirstChildWhichIsA("TextLabel") :: TextLabel
	if largeEquip then
		K.setTextSize(caption, if small then 21 else 26)
	else
		caption.TextSize = if phone then 14 elseif small then 20 else 25
	end
	local preview = K.rect(panel, w - actionWidth - 14, 14, actionWidth, 72, K.INK_1, 0.4, 9)
	local nextReward =
		UI.text(panel, "", 0, 104, w, 27, if phone then 14 else 17, K.WHITE, true, true)
	nextReward.Name = "RewardHint"
	local previous = -1
	local reveal = K.rect(panel, amountWidth, 46, width, 16, K.WHITE, 0, 0)
	reveal.Name = "TrailReveal"
	reveal.ClipsDescendants = true
	reveal.Visible = false
	local track = fill.Parent :: Frame
	local dailyHint: string? = nil
	local dailyHalfway = false
	local function update()
		local ready = Garage.ready()
		-- Before the first profile read, CareerPoints includes only this visit.
		-- A result snapshot, when supplied, already includes the saved points.
		if not postPoints and not ready then
			headline.Text = "LOADING CAREER…"
			headline.TextColor3 = K.WHITE
			smallPrint.Text = reason or ""
			button.Visible = false
			button.Interactable = false
			preview.Visible = false
			nextReward.Visible = false
			reveal.Visible = false
			track.Visible = false
			previous = -1
			return
		end
		local points = postPoints or player:GetAttribute("CareerPoints") or 0
		local slot, target, bonus, before = Career.resultRewards(points, earned, mastery, firstKO)
		-- Player attributes and results can arrive in either order. Only the
		-- snapshot from a loaded profile identifies this round's new rewards.
		if postPoints and points > before then
			Garage.noteRewards(before, points, mastery)
		end
		local unlocked = target and points >= target.cost
		local selected = slot and target and player:GetAttribute(Career.fields[slot]) == target.id
		button.Visible = unlocked == true
		preview.Visible = not button.Visible
		caption.Text = if not ready
			then "LOADING…"
			elseif selected then "EQUIPPED"
			elseif slot then "EQUIP" .. (if small then "\n" else " ") .. string.upper(slot)
			else "EQUIP"
		button.Interactable = ready and not selected
		local item = target or Career.finishes[#Career.finishes]
		local label = string.upper(item.name)
		local stars, needed, fraction = Career.serviceProgress(points)
		local oldStars, _, oldFraction = Career.serviceProgress(before)
		local newStar = stars > oldStars
		headline.Text = if unlocked
				and phone
				and item.rarity == "Service"
			then label .. "!"
			elseif unlocked then label .. " UNLOCKED!"
			elseif target then label .. "   /   " .. points .. " OF " .. item.cost
			elseif newStar then `SERVICE STAR {stars}!`
			else Career.serviceLabel(stars)
		smallPrint.Text = saveState() or reason or ""
		local _, nextItem = Career.nextUnlock(points)
		nextReward.Visible = bonus ~= nil or (unlocked == true and nextItem ~= nil)
		if bonus then
			nextReward.TextColor3 = K.GOLD_HOT
			nextReward.Text = (if phone then "GARAGE / " else "ALSO IN GARAGE   /   ")
				.. string.upper(bonus)
		elseif newStar and unlocked then
			nextReward.Visible = true
			nextReward.TextColor3 = K.GOLD_HOT
			nextReward.Text = `SERVICE STAR {stars} EARNED`
		elseif unlocked and nextItem then
			nextReward.TextColor3 = hex(nextItem.from)
			nextReward.Text = string.format(
				"NEXT   /   %s   ·   %d PTS TO GO",
				string.upper(nextItem.name),
				nextItem.cost - points
			)
		elseif earned > 0 then
			local streak = player:GetAttribute("BestStreak") or 0
			local kills = player:GetAttribute("BestKOs") or 0
			local seconds = player:GetAttribute("SoloTime") or 0
			local hint, prize = Career.masteryHint(solo == true, streak, kills, seconds)
			local prefix = ""
			if not prize and not dailyHint then
				hint, prize = Career.masteryHint(not solo, streak, kills, seconds)
				prefix = if solo then "TEAM   /   " else "SOLO   /   "
			end
			local preferDaily = dailyHalfway and not unlocked and prize and earlyMastery(prize)
			if hint and prize and not preferDaily then
				nextReward.Visible = true
				nextReward.TextColor3 = hex(prize.from)
				nextReward.Text = prefix .. string.upper(prize.name) .. "   ·   BEST " .. hint
			elseif dailyHint then
				nextReward.Visible = true
				nextReward.TextColor3 = K.GOLD_HOT
				nextReward.Text = dailyHint
			else
				local category, service = Career.nextService(points)
				if category and service then
					nextReward.Visible = true
					nextReward.TextColor3 = K.GOLD_HOT
					nextReward.Text =
						`STAR {stars + 1}   /   {string.upper(service.name)} {string.upper(category)}`
				end
			end
		end
		if points == previous then
			return
		end
		local first = previous < 0
		previous = points
		border.Color = if unlocked or not target then K.GOLD else hex(item.from)
		headline.TextColor3 = if unlocked or newStar then K.GOLD else K.WHITE
		preview:ClearAllChildren()
		K.corner(9).Parent = preview
		if slot == "Trail" then
			swatch(preview, 6, 14, actionWidth - 14, item)
		else
			UI.text(
				preview,
				if slot then string.upper(slot) else `STAR {stars + 1}`,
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
			(if target then item.cost - points else needed) .. " TO GO",
			0,
			32,
			actionWidth,
			34,
			if phone then 13 else 18,
			if target then hex(item.from) else K.GOLD,
			true,
			true
		)
		-- Show the newly earned trail in the progress slot while Equip is available.
		reveal.Visible = unlocked == true and slot == "Trail"
		track.Visible = not reveal.Visible
		if reveal.Visible then
			reveal:ClearAllChildren()
			swatch(reveal, 0, 0, width, item)
			reveal.Size = UDim2.fromOffset(0, 16)
			TweenService
				:Create(
					reveal,
					TweenInfo.new(0.65, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
					{
						Size = UDim2.fromOffset(width, 16),
					}
				)
				:Play()
			UI.rays(panel, w / 2 - 28)(hex(item.from))
		end
		local start = if target
			then (if item.cost == 0 then 0 else math.min(1, before / item.cost))
			else oldFraction
		local finish = if target
			then (if item.cost == 0 then 1 else math.min(1, points / item.cost))
			elseif newStar then 1
			else fraction
		fill.Size = UDim2.fromScale(start, 1)
		TweenService
			:Create(fill, TweenInfo.new(0.8, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {
				Size = UDim2.fromScale(finish, 1),
			})
			:Play()
		if first and earned > 0 then
			UI.pop(amount)
		end
	end
	watch(root, update)
	if earned > 0 and postPoints then
		Goals.watchHint(panel, function(hint, halfway)
			if dailyHint ~= hint or dailyHalfway ~= halfway then
				dailyHint, dailyHalfway = hint, halfway
				update()
			end
		end)
	end
end
return HudCareer
