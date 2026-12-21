--!strict
-- Read-only. The round result already includes every completed bonus.
local Gui = game:GetService("GuiService")
local player = game:GetService("Players").LocalPlayer
local Daily = require(game:GetService("ReplicatedStorage").Shared.DailyGoals)
local Art = require(script.Parent.HudArt)
local Hangar = require(script.Parent.HangarArt)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local HudDaily = {}
local V, hex = Vector2.new, K.hex
local mint = hex(0x6ff5ba)

-- Only the open board needs a ticking clock. A hangar left open overnight
-- wakes at the day boundary even if no player attributes change.
local function watch(
	root: GuiObject,
	draw: (number, { Daily.Goal }, { number }, boolean, number) -> (),
	clock: TextLabel?
)
	local connections = {}
	local timer: thread?
	local day = -1
	local function update()
		if not root.Parent then
			return
		end
		day = Daily.day(workspace:GetServerTimeNow())
		local goals = Daily.goals(day)
		local today = player:GetAttribute("DailyDay") == day
		local values = {}
		local total = 0
		for i, goal in goals do
			local value = if today then player:GetAttribute("Daily" .. i) or 0 else 0
			values[i] = value
			if value >= goal.target then
				total += 1
			end
		end
		draw(total, goals, values, player:GetAttribute("CareerStatus") == "Loading", day)
	end
	local function tickClock()
		if not root.Parent then
			return
		end
		local now = workspace:GetServerTimeNow()
		if Daily.day(now) ~= day then
			update()
		end
		local left = (day + 1) * Daily.SECONDS - now
		if clock then
			local seconds = math.ceil(left)
			clock.Text = string.format(
				"RESETS IN   %02d:%02d:%02d",
				math.floor(seconds / 3600),
				math.floor(seconds / 60) % 60,
				seconds % 60
			)
		end
		timer = task.delay(if clock then 1 else math.max(1, left), tickClock)
	end
	for _, field in { "DailyDay", "Daily1", "Daily2", "Daily3", "CareerStatus" } do
		table.insert(connections, player:GetAttributeChangedSignal(field):Connect(update))
	end
	root.Destroying:Once(function()
		for _, connection in connections do
			connection:Disconnect()
		end
		if timer and coroutine.status(timer) == "suspended" then
			task.cancel(timer)
		end
	end)
	tickClock()
end

function HudDaily.watchHint(root: Frame, draw: (string?, boolean) -> ())
	watch(root, function(_, goals, values, loading)
		if loading then
			draw(nil, false)
		else
			local hint, halfway = Daily.hint(goals, values)
			draw(hint, halfway)
		end
	end, nil)
end

local function card(root: Frame, tall: boolean, index: number, image: string, accent: Color3)
	local w, h = if tall then 480 else 306, if tall then 158 else 340
	local x, y =
		if tall then 0 else (index - 1) * (w + 21),
		if tall then 174 + (index - 1) * (h + 18) else 154
	local panel = K.rect(root, x, y, w, h, hex(0x112847), 1, 14)
	panel.Name = "Goal" .. index
	local rim = K.stroke(hex(0x416687), 2)
	rim.Parent = panel
	local picture = UI.photo(panel, image, if tall then 154 else w, if tall then h else 185)
	local gradient = if tall then K.hgradient else K.vgradient
	gradient({ { 0, K.WHITE } }, { { 0, 1 }, { 0.60, 1 }, { 1, 0 } }).Parent = picture
	local badge = K.rect(panel, 14, 14, 42, 42, hex(0x08182e), 0.95, 21)
	local number = UI.text(badge, "0" .. index, 0, 0, 42, 42, 21, K.WHITE, true, true)
	local star = Art.icon(badge, "star", V(21, 21), 27, K.GOLD)
	local left, top = if tall then 156 else 18, if tall then 12 else 172
	local width = w - left - 18
	local title = UI.text(panel, "", left, top, width, 40, 28, accent, true)
	local description = UI.text(panel, "", left, top + 41, width, 28, 16, K.WHITE)
	local track = K.rect(panel, left, h - 68, width, 9, hex(0x06162c), 1, 5)
	local fill = K.rect(track, 0, 0, 0, 9, accent, 1, 5)
	local count = UI.text(panel, "", left, h - 51, 119, 36, 20, K.TEXT_LABEL, true)
	local reward = UI.text(panel, "", left + 120, h - 51, width - 120, 36, 21, K.GOLD, true)
	reward.TextXAlignment = Enum.TextXAlignment.Right
	return function(goal: Daily.Goal, value: number, loading: boolean)
		local done = value >= goal.target
		title.Text = goal.title
		description.Text = goal.objective
		count.Text = if loading then "…" else value .. " / " .. goal.target
		reward.Text = if done then "EARNED  +" .. Daily.BONUS else "+" .. Daily.BONUS .. " PTS"
		reward.TextColor3 = if done then mint else K.GOLD
		fill.Size = UDim2.fromScale(math.min(1, value / goal.target), 1)
		fill.BackgroundColor3 = if done then mint else accent
		rim.Color = if done then mint else hex(0x416687)
		star.Visible = done
		number.Visible = not done
	end
end

function HudDaily.open(owner: Frame)
	local parent = owner.Parent :: Frame
	if not parent or not owner.Visible or parent:FindFirstChild("DailyGoals") then
		return
	end
	local previous = Gui.SelectedObject
	owner.Visible = false
	local shade = K.create("Frame", {
		Name = "DailyGoals",
		Active = true,
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = K.WHITE,
		Parent = parent,
	}, { K.vgradient({ { 0, hex(0x153c62) }, { 0.6, hex(0x0b1d39) }, { 1, hex(0x060f21) } }) })
	local tall = parent.AbsoluteSize.Y > parent.AbsoluteSize.X
	local w, h = if tall then 480 else 960, if tall then 800 else 580
	local root = UI.canvas(shade, "Board", w, h)
	-- In a short landscape viewport the back button spans both header rows.
	local back = UI.action(root, "BACK", 0, 0, 110, if tall then 74 else 120, false, function()
		shade:Destroy()
		owner.Visible = true
		if previous and previous.Parent then
			Gui.SelectedObject = previous
		end
	end)
	if previous then
		Gui.SelectedObject = back
	end
	UI.text(root, "DAILY GOALS", 124, 0, w - 220, 64, if tall then 36 else 48, K.WHITE, true)
	local timer = UI.text(root, "", w - 94, 0, 94, 64, 27, K.GOLD, true, true)
	timer.Name = "Countdown"
	local function countdown()
		timer.Text = owner:GetAttribute("Countdown") or ""
	end
	countdown()
	local changed = owner:GetAttributeChangedSignal("Countdown"):Connect(countdown)
	local closed = owner.Destroying:Once(function()
		shade:Destroy()
	end)
	shade.Destroying:Once(function()
		changed:Disconnect()
		closed:Disconnect()
	end)
	local offset = if tall then 0 else 124
	local span = w - offset
	local strip = K.rect(
		root,
		offset,
		if tall then 88 else 68,
		span,
		if tall then 70 else 52,
		hex(0x071a31),
		0.78,
		12
	)
	local mid = strip.Size.Y.Offset / 2
	Art.icon(strip, "star", V(27, mid), 26, K.GOLD)
	local summary = UI.text(strip, "", 49, 0, span - 252, mid * 2, 21, K.GOLD, true)
	local reset = UI.text(strip, "", span - 206, 0, 188, mid * 2, 19, K.TEXT_LABEL, true)
	reset.TextXAlignment = Enum.TextXAlignment.Right
	local cards = {
		card(root, tall, 1, "Team", K.TEXT_LABEL),
		card(root, tall, 2, "Harbor", hex(0xffb15a)),
		card(root, tall, 3, "Solo", hex(0xe5b0ff)),
	}
	local line = if tall then 33 else 26
	local top = h - 3 * line - 3
	local heading = UI.text(root, "", 0, top, w, line, 19, K.WHITE, false, true)
	local first = UI.text(root, "", 0, top + line, w, line, 17, K.TEXT_LABEL, false, true)
	local second = UI.text(root, "", 0, top + 2 * line, w, line, 17, K.TEXT_LABEL, false, true)
	local shownDay: number? = nil
	watch(shade, function(total, goals, values, loading, day)
		local complete = not loading and total == #goals
		summary.Text = if loading
			then "LOADING…"
			elseif complete then "COMPLETE   +" .. total * Daily.BONUS .. " PTS"
			else total * Daily.BONUS .. " / " .. #goals * Daily.BONUS .. " PTS EARNED"
		for i, draw in cards do
			draw(goals[i], values[i], loading)
		end
		local previewDay = if complete then day + 1 else 0
		if previewDay ~= shownDay then
			shownDay = previewDay
			heading.Text, first.Text, second.Text = Daily.boardText(day, complete)
			heading.TextColor3 = if complete then mint else K.WHITE
		end
	end, reset)
end

function HudDaily.button(root: Frame, x: number, y: number, w: number, h: number)
	local button = Hangar.button(root, "DAILY GOALS", x, y, w, h, function()
		HudDaily.open(root)
	end)
	button.BackgroundColor3 = hex(0x103f54)
	local tiny = w < 100
	local compact = w < 195
	local left = if compact then 8 else 48
	if not compact then
		Art.icon(button, "star", V(25, h / 2), 28, K.GOLD)
	end
	UI.text(
		button,
		if tiny then "GOALS" elseif compact then "DAILY" else "DAILY GOALS",
		left,
		0,
		if tiny then w - 16 else w - left - 52,
		h - 9,
		if tiny then 17 else 19,
		K.WHITE,
		true,
		tiny
	)
	local count = UI.text(button, "", w - 53, 0, 48, h - 9, 18, K.GOLD, true, true)
	count.Visible = not tiny
	local pips = {}
	local step = (w - left - 6) / 3
	for i = 1, 3 do
		pips[i] =
			K.rect(button, left + (i - 1) * step, h / 2 + 12, step - 4, 5, hex(0x55778c), 1, 3)
	end
	watch(button, function(total, goals, values, loading)
		count.Text = if loading then "…" else total .. "/" .. #goals
		count.TextColor3 = if total == #goals then mint else K.GOLD
		for i, pip in pips do
			pip.BackgroundColor3 = if values[i] >= goals[i].target then mint else hex(0x55778c)
		end
	end, nil)
	return button
end

return HudDaily
