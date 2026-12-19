--!strict
-- The ballot keeps counting while the player browses. The owner tears down
-- this view on deployment, menu close or ballot replacement.
local Players = game:GetService("Players")
local Storage = game:GetService("ReplicatedStorage")
local Http = game:GetService("HttpService")
local Gui = game:GetService("GuiService")
local Shared = Storage:WaitForChild("Shared")
local Report = require(Shared.BattleReport)
local Net = require(Shared.Net)
local Career = require(Shared.Career)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)

local player = Players.LocalPlayer
local HudLeaders = {}
local RETRY_SECONDS = 12
local REFRESH_SECONDS = 65
local tabs = {
	{ key = "Points", title = "POINTS", field = "CareerPoints", hint = "Lifetime points" },
	{ key = "KOs", title = "ROUND KOs", field = "BestKOs", hint = "Team Battle   /   One round" },
	{ key = "Streak", title = "STREAK", field = "BestStreak", hint = "Team Battle   /   One life" },
}
local records = {
	{ field = "BestKOs", title = "TEAM KOs" },
	{ field = "BestStreak", title = "STREAK" },
	{ field = "BestDamage", title = "DAMAGE" },
	{ field = "SoloKOs", title = "SOLO KOs" },
	{ field = "SoloTime", title = "SOLO TIME" },
}
local medals = { K.GOLD, K.hex(0xc5e1ff), K.hex(0xffad79) }
local mint = K.hex(0x74f6cb)
local function value(field: string): string
	if player:GetAttribute("CareerStatus") == "Loading" then
		return "…"
	end
	local score = player:GetAttribute(field) or 0
	return if field == "SoloTime" then Report.duration(score) else Report.thousands(score)
end

local function displayName(row: any): string
	if row.userId == player.UserId then
		return "YOU"
	end
	return if row.name ~= "" then row.name else "Player " .. row.userId
end

-- With just a few finishers, give the leader a podium instead of ten empty slots.
local function spotlight(list: Frame, row: any, x: number, y: number, width: number, title: string)
	local card = K.rect(list, x, y, width, 284, K.WHITE, 1, 18)
	card.Name = "Rank1"
	K.vgradient({ { 0, K.hex(0x63441e) }, { 0.55, K.hex(0x233e60) }, { 1, K.hex(0x10233e) } }).Parent =
		card
	K.stroke(K.GOLD, 2).Parent = card
	local stars = if title == "POINTS" then Career.serviceProgress(row.score) else 0
	local rank = if stars > 0 then "#1   ·   " .. Career.serviceLabel(stars) else "#1"
	UI.text(card, rank, 0, 6, width, 46, if stars > 0 then 24 else 35, K.GOLD, true, true)
	UI.portrait(card, row.userId, width / 2 - 48, 61, 96, K.GOLD)
	UI.text(card, displayName(row), 12, 165, width - 24, 48, 27, K.WHITE, false, true)
	UI.text(
		card,
		Report.thousands(row.score) .. "   " .. title,
		12,
		217,
		width - 24,
		50,
		32,
		K.GOLD,
		true,
		true
	)
end

function HudLeaders.open(owner: Frame, initialTab: number?)
	local parent = owner.Parent :: Frame
	if not owner.Visible or not parent or parent:FindFirstChild("Leaderboards") then
		return
	end
	local previous = Gui.SelectedObject
	owner.Visible = false
	local shade = K.create("Frame", {
		Name = "Leaderboards",
		Active = true,
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = K.WHITE,
		Parent = parent,
	}, { K.vgradient({ { 0, K.hex(0x17375e) }, { 1, K.hex(0x060f21) } }) })
	local tall = parent.AbsoluteSize.Y > parent.AbsoluteSize.X
	local w, h = if tall then 540 else 970, if tall then 942 else 622
	local root = UI.canvas(shade, "Rankings", w, h)
	local connections = {}
	local function connect(signal: RBXScriptSignal, fn: () -> ())
		table.insert(connections, signal:Connect(fn))
	end
	connect(owner.Destroying, function()
		shade:Destroy()
	end)
	shade.Destroying:Once(function()
		for _, connection in connections do
			connection:Disconnect()
		end
	end)
	local back = UI.action(root, "BACK", 0, 4, 106, 52, false, function()
		shade:Destroy()
		owner.Visible = true
		if previous and previous.Parent then
			Gui.SelectedObject = previous
		end
	end)
	if previous then
		Gui.SelectedObject = back
	end
	UI.text(root, "GLOBAL TOP 10", 126, 0, w - 225, 60, if tall then 33 else 44, K.WHITE, true)
	local timer = UI.text(root, "", w - 94, 0, 94, 60, 27, K.GOLD, true, true)
	local function countdown()
		timer.Text = owner:GetAttribute("Countdown") or ""
	end
	connect(owner:GetAttributeChangedSignal("Countdown"), countdown)
	countdown()

	local selected = 1
	local buttons = {}
	local hint = UI.text(root, "", 0, 136, w - 190, 32, 17, K.TEXT_LABEL)
	local mine = UI.text(root, "", w - 190, 136, 190, 32, 20, mint, true)
	mine.TextXAlignment = Enum.TextXAlignment.Right
	local list = K.rect(root, 0, 179, w, h - 316, K.INK_1, 0)
	local footer = h - 128
	UI.text(root, "PERSONAL BESTS", 0, footer, w, 36, 25, K.GOLD, true)
	local bestLabels = {}
	local cell = (w - 4 * 12) / 5
	for i, record in records do
		local tile =
			K.rect(root, (i - 1) * (cell + 12), footer + 43, cell, 80, K.hex(0x173559), 1, 10)
		local accent = if i <= 3 then K.TEXT_LABEL else mint
		K.stroke(accent, 1, 0.65).Parent = tile
		UI.text(tile, record.title, 0, 6, cell, 24, if tall then 14 else 16, accent, true, true)
		bestLabels[i] =
			UI.text(tile, "", 0, 29, cell, 44, if tall then 25 else 31, K.WHITE, true, true)
	end

	local function render()
		list:ClearAllChildren()
		local tab = tabs[selected]
		local raw = Storage:GetAttribute("Top" .. tab.key)
		local result = if raw then Http:JSONDecode(raw) else nil
		local rows = if result then result.rows else {}
		local failed = result and result.failed
		hint.Text = if failed
			then "Refresh failed  /  Try again soon"
			elseif result and result.studio then "Studio only"
			else tab.hint
		local place = ""
		for i, row in rows do
			if row.userId == player.UserId then
				place = "  #" .. i
			end
		end
		mine.Text = "YOU" .. place .. "   /   " .. value(tab.field)
		for i, record in records do
			bestLabels[i].Text = value(record.field)
		end
		if #rows == 0 then
			local y = (h - 316) / 2
			UI.portrait(list, player.UserId, w / 2 - 44, y - 109, 88, K.GOLD)
			UI.text(
				list,
				if not result
					then "LOADING RANKINGS…"
					elseif failed then "RANKINGS OFFLINE"
					else "TAKE THE FIRST SPOT",
				0,
				y,
				w,
				52,
				34,
				K.GOLD,
				true,
				true
			)
			if result and not failed then
				UI.text(
					list,
					if selected == 1
						then "Finish a battle to earn your first points."
						else "Score a KO and finish a Team Battle.",
					0,
					y + 60,
					w,
					32,
					18,
					K.TEXT_LABEL,
					false,
					true
				)
			end
			return
		end
		local width = if tall then w else (w - 18) / 2
		local step = if tall then 62 else 61
		local sparse = #rows <= 5
		if sparse then
			local x = if #rows == 1 then (w - width) / 2 else 0
			local y = if tall then (h - 316 - 284 - (#rows - 1) * step) / 2 else 10
			spotlight(list, rows[1], x, y, width, tab.title)
		end
		for i, row in rows do
			if sparse and i == 1 then
				continue
			end
			local x = if tall or (not sparse and i <= 5) then 0 else width + 18
			local y = (if tall then i - 1 else (i - 1) % 5) * step
			if sparse then
				local offset = (h - 316 - (#rows - 1) * step) / 2
				y = offset + (if tall then 162 else 0) + (i - 2) * step
			end
			local me = row.userId == player.UserId
			local accent = medals[i] or K.TEXT_LABEL
			local tile = K.rect(list, x, y, width, step - 8, K.WHITE, 1, 10)
			tile.Name = "Rank" .. i
			K.hgradient({
				{
					0,
					if me
						then K.hex(0x106660)
						elseif i == 1 then K.hex(0x774a13)
						else K.hex(0x234770),
				},
				{ 1, K.hex(0x10233e) },
			}).Parent =
				tile
			if me or i == 1 then
				K.stroke(if me then mint else K.GOLD, 2).Parent = tile
			end
			UI.text(tile, "#" .. i, 0, 0, 60, step - 8, 23, accent, true, true)
			UI.portrait(tile, row.userId, 64, 8, 37, accent)
			local stars = if tab.key == "Points" then Career.serviceProgress(row.score) else 0
			if stars > 0 then
				UI.text(
					tile,
					Career.serviceLabel(stars),
					118,
					27,
					width - 255,
					22,
					14,
					K.GOLD,
					true
				)
			end
			UI.text(
				tile,
				displayName(row),
				118,
				0,
				width - 255,
				if stars > 0 then 31 else step - 8,
				18,
				if me then mint else K.WHITE
			)
			local score = UI.text(
				tile,
				Report.thousands(row.score),
				width - 133,
				0,
				116,
				step - 8,
				25,
				accent,
				true
			)
			score.TextXAlignment = Enum.TextXAlignment.Right
		end
	end
	local function selectTab(index: number)
		selected = index
		shade:SetAttribute("Tab", index)
		for i, button in buttons do
			local active = i == index
			button.BackgroundColor3 = if active then K.GOLD else K.hex(0x254970)
			button.TextColor3 = if active then K.INK_1 else K.WHITE
		end
		render()
		Net.remote("Command"):FireServer({ kind = "leaders", board = tabs[index].key })
	end
	local tabWidth = (w - 28) / 3
	for i, tab in tabs do
		local button = K.create("TextButton", {
			Name = tab.key,
			Text = tab.title,
			FontFace = K.DISPLAY,
			TextSize = K.textSize(K.DISPLAY, 21),
			Position = UDim2.fromOffset((i - 1) * (tabWidth + 14), 76),
			Size = UDim2.fromOffset(tabWidth, 51),
			Parent = root,
		}, { K.corner(11) })
		button.Activated:Connect(function()
			selectTab(i)
		end)
		buttons[i] = button
		connect(Storage:GetAttributeChangedSignal("Top" .. tab.key), function()
			if selected == i then
				render()
			end
		end)
	end
	for _, field in
		{
			"CareerPoints",
			"CareerStatus",
			"BestKOs",
			"BestStreak",
			"BestDamage",
			"SoloKOs",
			"SoloTime",
		}
	do
		connect(player:GetAttributeChangedSignal(field), render)
	end
	selectTab(initialTab or 1)
	-- Recover from an unavailable page without requiring another tap.
	local pending: thread
	local function refresh()
		if not shade.Parent then
			return
		end
		local name = tabs[selected].key
		local raw = Storage:GetAttribute("Top" .. name)
		local retry = not raw or Http:JSONDecode(raw).failed
		Net.remote("Command"):FireServer({ kind = "leaders", board = name })
		pending = task.delay(if retry then RETRY_SECONDS else REFRESH_SECONDS, refresh)
	end
	pending = task.delay(RETRY_SECONDS, refresh)
	shade.Destroying:Once(function()
		if coroutine.status(pending) == "suspended" then
			task.cancel(pending)
		end
	end)
end

return HudLeaders
