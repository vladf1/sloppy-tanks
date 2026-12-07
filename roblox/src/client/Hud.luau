-- The HUD, built in code: score and clock, hull and shield, power-ups, the ammo strip and
-- mine, the kill feed (the kill confirmation: no banners over the field), notices, the
-- tank picker, the round report, nameplates over tanks and the touch stick.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Net = require(Shared.Net)

local Controls = require(script.Parent.Controls)

local player = Players.LocalPlayer
local Hud = {}
Hud.onChooseVehicle = nil :: ((string) -> ())?

local FONT = Enum.Font.GothamBold
local FONT_HEAVY = Enum.Font.GothamBlack
local PANEL = Color3.fromRGB(20, 22, 20)
local TEXT = Color3.fromRGB(240, 238, 228)
local OVERTIME_COLOR = Color3.fromRGB(255, 210, 90)
local MAP_COLOR = Color3.fromRGB(200, 198, 186)
local MUTED = Color3.fromRGB(170, 170, 160)
local HULL_GREEN = Color3.fromRGB(70, 200, 100)
local SHIELD_BLUE = Color3.fromRGB(79, 148, 255)
local FEED_SECONDS = 7
local FEED_ROWS = 6
local NOTICE_SECONDS = 2.6

local gui: ScreenGui
local scoreLabels: { TextLabel } = {}
local clockLabel: TextLabel
local overtimeLabel: TextLabel
local reportNext: TextLabel
local statusFrame: Frame
local nameLabel: TextLabel
local hullBar: Frame
local hullText: TextLabel
local shieldBar: Frame
local powerLabel: TextLabel
local ammoSlots: { [string]: { frame: TextButton, count: TextLabel, stroke: UIStroke } } = {}
local mineSlot: { frame: TextButton, fill: Frame }
local feedFrame: Frame
local feedEntries: { { frame: Frame, born: number } } = {}
local noticeLabel: TextLabel
local noticeUntil = 0
local deathLabel: TextLabel
local picker: Frame
local report: Frame
local reportBody: Frame
local reportTitle: TextLabel
local stickBase: Frame
local stickKnob: Frame
local nameplates: { [Model]: BillboardGui } = {}
local diedAt: number? = nil
local killerName: string? = nil
local chosen = false

local function create(className: string, props: { [string]: any }, children: { Instance }?): any
	local instance = Instance.new(className)
	for key, value in props do
		if key ~= "Parent" then
			(instance :: any)[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = instance
	end
	if props.Parent then
		instance.Parent = props.Parent
	end
	return instance
end

local function corner(radius: number): UICorner
	return create("UICorner", { CornerRadius = UDim.new(0, radius) })
end

local function label(props: { [string]: any }): TextLabel
	local defaults = {
		BackgroundTransparency = 1,
		Font = FONT,
		TextColor3 = TEXT,
		TextScaled = false,
		TextSize = 16,
	}
	for key, value in props do
		defaults[key] = value
	end
	return create("TextLabel", defaults)
end

local function panel(props: { [string]: any }): Frame
	local defaults =
		{ BackgroundColor3 = PANEL, BackgroundTransparency = 0.25, BorderSizePixel = 0 }
	for key, value in props do
		defaults[key] = value
	end
	return create("Frame", defaults, { corner(8) })
end

local function formatTime(seconds: number): string
	seconds = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function buildScoreboard()
	local frame = panel({
		Name = "Score",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 8),
		Size = UDim2.fromOffset(260, 46),
		Parent = gui,
	})
	for i, team in Config.Teams do
		local x = if i == 1 then 0 else 1
		local holder = create("Frame", {
			BackgroundColor3 = team.color,
			BackgroundTransparency = 0.15,
			AnchorPoint = Vector2.new(x, 0.5),
			Position = UDim2.new(x, if i == 1 then 4 else -4, 0.5, 0),
			Size = UDim2.fromOffset(80, 38),
			Parent = frame,
		}, { corner(6) })
		scoreLabels[i] = label({
			Size = UDim2.fromScale(1, 1),
			Font = FONT_HEAVY,
			TextSize = 26,
			Text = "0",
			Parent = holder,
		})
	end
	clockLabel = label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(90, 30),
		Font = FONT_HEAVY,
		TextSize = 22,
		Text = "5:00",
		Parent = frame,
	})
	overtimeLabel = label({
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 1, 4),
		Size = UDim2.fromOffset(220, 18),
		TextSize = 14,
		Text = "",
		TextColor3 = OVERTIME_COLOR,
		Parent = frame,
	})
end

local function bar(parent: Instance, y: number, color: Color3): (Frame, TextLabel)
	local back = create("Frame", {
		BackgroundColor3 = Color3.fromRGB(50, 50, 46),
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(10, y),
		Size = UDim2.new(1, -20, 0, 14),
		Parent = parent,
	}, { corner(4) })
	local fill = create("Frame", {
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = back,
	}, { corner(4) })
	local text = label({
		Size = UDim2.fromScale(1, 1),
		TextSize = 12,
		Text = "",
		ZIndex = 2,
		Parent = back,
	})
	return fill, text
end

local function buildStatus()
	statusFrame = panel({
		Name = "Status",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 10, 1, -10),
		Size = UDim2.fromOffset(250, 92),
		Parent = gui,
	})
	nameLabel = label({
		Position = UDim2.fromOffset(10, 4),
		Size = UDim2.new(1, -20, 0, 20),
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
		Parent = statusFrame,
	})
	hullBar, hullText = bar(statusFrame, 28, HULL_GREEN)
	shieldBar = bar(statusFrame, 46, SHIELD_BLUE)
	powerLabel = label({
		Position = UDim2.fromOffset(10, 64),
		Size = UDim2.new(1, -20, 0, 20),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = 13,
		TextColor3 = Color3.fromRGB(255, 210, 90),
		Text = "",
		Parent = statusFrame,
	})
end

local function buildAmmo()
	local strip = create("Frame", {
		Name = "Ammo",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -10),
		Size = UDim2.fromOffset(6 * 84, 62),
		Parent = gui,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	for i, weapon in Config.AmmoOrder do
		local stats = Config.Weapons[weapon]
		local button = create("TextButton", {
			Name = weapon,
			LayoutOrder = i,
			AutoButtonColor = true,
			BackgroundColor3 = PANEL,
			BackgroundTransparency = 0.25,
			Size = UDim2.fromOffset(78, 62),
			Text = "",
			Parent = strip,
		}, { corner(8) })
		-- A stroke inside a TextButton outlines its text unless told to draw the border.
		local stroke = create("UIStroke", {
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
			Color = stats.color,
			Thickness = 0,
			Parent = button,
		})
		create("Frame", {
			BackgroundColor3 = stats.color,
			BorderSizePixel = 0,
			Position = UDim2.fromOffset(8, 6),
			Size = UDim2.new(1, -16, 0, 4),
			Parent = button,
		}, { corner(2) })
		label({
			Position = UDim2.fromOffset(0, 14),
			Size = UDim2.new(1, 0, 0, 16),
			TextSize = 12,
			Text = string.format("%d %s", i, stats.label),
			Parent = button,
		})
		local count = label({
			Position = UDim2.fromOffset(0, 32),
			Size = UDim2.new(1, 0, 0, 24),
			Font = FONT_HEAVY,
			TextSize = 20,
			Text = if weapon == "Standard" then "∞" else "0",
			Parent = button,
		})
		button.Activated:Connect(function()
			Controls.command({ kind = "ammo", weapon = weapon })
		end)
		ammoSlots[weapon] = { frame = button, count = count, stroke = stroke }
	end
	local mine = create("TextButton", {
		Name = "Mine",
		LayoutOrder = 10,
		BackgroundColor3 = PANEL,
		BackgroundTransparency = 0.25,
		Size = UDim2.fromOffset(78, 62),
		Text = "",
		ClipsDescendants = true,
		Parent = strip,
	}, { corner(8) })
	local fill = create("Frame", {
		BackgroundColor3 = Color3.fromRGB(120, 120, 110),
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 0),
		Parent = mine,
	})
	label({
		Size = UDim2.fromScale(1, 1),
		TextSize = 13,
		Text = "MINE\n(RMB / F)",
		Parent = mine,
	})
	mine.Activated:Connect(function()
		Controls.command({ kind = "mine" })
	end)
	mineSlot = { frame = mine, fill = fill }
end

local function buildFeed()
	feedFrame = create("Frame", {
		Name = "Feed",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -10, 0, 60),
		Size = UDim2.fromOffset(330, FEED_ROWS * 26),
		Parent = gui,
	}, {
		create("UIListLayout", {
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
end

local feedOrder = 0
local function addFeed(entry)
	feedOrder += 1
	local function name(text: string?, team: number?, bot: boolean?): string
		if not text then
			return ""
		end
		local color = if team then Config.Teams[team].color else TEXT
		local suffix = if bot then ' <font color="#999988" size="11">BOT</font>' else ""
		return string.format('<font color="#%s">%s</font>%s', color:ToHex(), text, suffix)
	end
	local weapon = Config.Weapons[entry.weapon]
	local how = if weapon
		then weapon.label
		elseif entry.weapon == "Mine" then "MINE"
		elseif entry.weapon == "Drum" then "DRUM"
		else ""
	local text
	if entry.killer and entry.killer ~= entry.victim then
		text = string.format(
			'%s  <font color="#bbbbaa" size="11">[%s]</font>  %s',
			name(entry.killer, entry.killerTeam, entry.killerBot),
			how,
			name(entry.victim, entry.victimTeam, entry.victimBot)
		)
	else
		text = string.format(
			'%s  <font color="#bbbbaa" size="11">self-destructed</font>',
			name(entry.victim, entry.victimTeam, entry.victimBot)
		)
	end
	local mine = entry.killer == player.DisplayName or entry.victim == player.DisplayName
	local row = panel({
		LayoutOrder = feedOrder,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 22),
		BackgroundTransparency = if mine then 0.05 else 0.35,
		Parent = feedFrame,
	})
	create(
		"UIPadding",
		{ PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = row }
	)
	label({
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 22),
		RichText = true,
		TextSize = 14,
		Text = text,
		Parent = row,
	})
	table.insert(feedEntries, { frame = row, born = os.clock() })
	while #feedEntries > FEED_ROWS do
		table.remove(feedEntries, 1).frame:Destroy()
	end
end

local function buildNotices()
	noticeLabel = label({
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -86),
		Size = UDim2.fromOffset(500, 26),
		Font = FONT_HEAVY,
		TextSize = 20,
		TextStrokeTransparency = 0.4,
		Text = "",
		Parent = gui,
	})
	deathLabel = label({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.32),
		Size = UDim2.fromOffset(560, 60),
		Font = FONT_HEAVY,
		TextSize = 24,
		TextStrokeTransparency = 0.3,
		Text = "",
		Parent = gui,
	})
end

local function card(parent: Instance, vehicleId: string, order: number)
	local stats = Config.Vehicles[vehicleId]
	local button = create("TextButton", {
		LayoutOrder = order,
		BackgroundColor3 = Color3.fromRGB(46, 50, 42),
		Size = UDim2.fromOffset(170, 150),
		Text = "",
		AutoButtonColor = true,
		Parent = parent,
	}, {
		corner(10),
		create("UIStroke", {
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
			Color = Color3.fromRGB(120, 130, 100),
			Thickness = 1,
		}),
	})
	label({
		Position = UDim2.fromOffset(0, 12),
		Size = UDim2.new(1, 0, 0, 28),
		Font = FONT_HEAVY,
		TextSize = 22,
		Text = stats.name,
		Parent = button,
	})
	label({
		Position = UDim2.fromOffset(0, 42),
		Size = UDim2.new(1, 0, 0, 18),
		TextSize = 13,
		TextColor3 = MUTED,
		Text = stats.blurb,
		Parent = button,
	})
	local rows = {
		{ "HULL", stats.health / 140 },
		{ "SPEED", stats.speed / Config.Vehicles.Scout.speed },
	}
	for i, row in rows do
		label({
			Position = UDim2.fromOffset(12, 68 + (i - 1) * 26),
			Size = UDim2.fromOffset(50, 18),
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = row[1],
			Parent = button,
		})
		local back = create("Frame", {
			BackgroundColor3 = Color3.fromRGB(30, 32, 28),
			BorderSizePixel = 0,
			Position = UDim2.fromOffset(62, 72 + (i - 1) * 26),
			Size = UDim2.new(1, -74, 0, 10),
			Parent = button,
		}, { corner(3) })
		create("Frame", {
			BackgroundColor3 = Color3.fromRGB(200, 190, 120),
			BorderSizePixel = 0,
			Size = UDim2.fromScale(row[2], 1),
			Parent = back,
		}, { corner(3) })
	end
	label({
		Position = UDim2.new(0, 0, 1, -30),
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = 14,
		TextColor3 = Color3.fromRGB(255, 210, 90),
		Text = "DEPLOY",
		Parent = button,
	})
	button.Activated:Connect(function()
		chosen = true
		picker.Visible = false
		if Hud.onChooseVehicle then
			Hud.onChooseVehicle(vehicleId)
		end
	end)
end

local function buildPicker()
	picker = panel({
		Name = "Picker",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(600, 270),
		BackgroundTransparency = 0.1,
		ZIndex = 10,
		Parent = gui,
	})
	label({
		Position = UDim2.fromOffset(0, 14),
		Size = UDim2.new(1, 0, 0, 34),
		Font = FONT_HEAVY,
		TextSize = 30,
		Text = "SLOPPY TANKS",
		Parent = picker,
	})
	label({
		Position = UDim2.fromOffset(0, 48),
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = 14,
		TextColor3 = MUTED,
		Text = "TEAM BATTLE · 6 v 6 · first to " .. Config.Match.scoreLimit .. " kills",
		Parent = picker,
	})
	local row = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 84),
		Size = UDim2.new(1, 0, 0, 160),
		Parent = picker,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			Padding = UDim.new(0, 14),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	for i, id in Config.VehicleOrder do
		card(row, id, i)
	end
	-- The tank button reopens the picker; a change applies on the next life.
	local change = create("TextButton", {
		Name = "ChangeTank",
		BackgroundColor3 = PANEL,
		BackgroundTransparency = 0.25,
		Position = UDim2.fromOffset(10, 10),
		Size = UDim2.fromOffset(100, 30),
		Font = FONT,
		TextSize = 13,
		TextColor3 = TEXT,
		Text = "TANK (T)",
		Parent = gui,
	}, { corner(6) })
	change.Activated:Connect(function()
		picker.Visible = not picker.Visible
	end)
	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and input.KeyCode == Enum.KeyCode.T and chosen then
			picker.Visible = not picker.Visible
		end
	end)
end

local function buildReport()
	report = panel({
		Name = "Report",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(560, 420),
		BackgroundTransparency = 0.08,
		Visible = false,
		ZIndex = 20,
		Parent = gui,
	})
	reportTitle = label({
		Position = UDim2.fromOffset(0, 12),
		Size = UDim2.new(1, 0, 0, 36),
		Font = FONT_HEAVY,
		TextSize = 28,
		Text = "",
		Parent = report,
	})
	reportNext = label({
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, -10),
		Size = UDim2.new(1, 0, 0, 20),
		TextSize = 15,
		Text = "",
		TextColor3 = MAP_COLOR,
		Parent = report,
	})
	reportBody = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(16, 60),
		Size = UDim2.new(1, -32, 1, -76),
		Parent = report,
	}, {
		create("UIGridLayout", {
			CellSize = UDim2.new(0.5, -6, 0, 22),
			CellPadding = UDim2.fromOffset(12, 4),
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			FillDirectionMaxCells = 14,
		}),
	})
end

local function showReport(result)
	for _, child in reportBody:GetChildren() do
		if child:IsA("TextLabel") then
			child:Destroy()
		end
	end
	local winner = result.winner and Config.Teams[result.winner]
	reportTitle.Text = if winner
		then winner.name .. " WINS  " .. result.scores[1] .. " – " .. result.scores[2]
		else "DRAW"
	reportTitle.TextColor3 = if winner then winner.color else TEXT
	reportNext.Text = if result.nextMap then "NEXT MAP: " .. string.upper(result.nextMap) else ""
	table.sort(result.rows, function(a, b)
		if a.team ~= b.team then
			return a.team < b.team
		end
		return a.kills > b.kills
	end)
	for i, row in result.rows do
		local color = Config.Teams[row.team].color
		local you = row.userId == player.UserId
		label({
			LayoutOrder = (row.team - 1) * 100 + i,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextSize = 14,
			RichText = true,
			Text = string.format(
				'<font color="#%s">%s%s</font>  %d / %d  <font color="#999988">%d dmg</font>',
				color:ToHex(),
				if you then "▶ " else "",
				row.name .. (if row.bot then " ·BOT" else ""),
				row.kills,
				row.deaths,
				row.damage
			),
			Parent = reportBody,
		})
	end
	report.Visible = true
	task.delay(Config.Match.intermissionSeconds - 0.5, function()
		report.Visible = false
	end)
end

local function buildStick()
	stickBase = create("Frame", {
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0.8,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(140, 140),
		Visible = false,
		Parent = gui,
	}, { corner(70) })
	stickKnob = create("Frame", {
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0.45,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(56, 56),
		Visible = false,
		Parent = gui,
	}, { corner(28) })
end

-- A nameplate with a hull bar over every tank; the player's own shows only the bar.
local function nameplate(model: Model)
	local hull = model.PrimaryPart
	if not hull or nameplates[model] then
		return
	end
	local team = model:GetAttribute("Team") or 1
	local own = model:GetAttribute("OwnerUserId") == player.UserId
	local board = create("BillboardGui", {
		Name = "Nameplate",
		Adornee = hull,
		AlwaysOnTop = true,
		Size = UDim2.fromOffset(110, 34),
		StudsOffsetWorldSpace = Vector3.new(0, 3.2 * Config.M, 0),
		MaxDistance = 400,
		ResetOnSpawn = false,
		-- Billboards draw from PlayerGui, not from inside a ScreenGui.
		Parent = gui.Parent,
	})
	if not own then
		label({
			Size = UDim2.new(1, 0, 0, 16),
			TextSize = 13,
			TextStrokeTransparency = 0.4,
			Text = (model:GetAttribute("DisplayName") or "")
				.. (if model:GetAttribute("IsBot") then " ·BOT" else ""),
			TextColor3 = Config.Teams[team].color:Lerp(Color3.new(1, 1, 1), 0.35),
			Parent = board,
		})
	end
	local back = create("Frame", {
		Name = "Back",
		BackgroundColor3 = Color3.fromRGB(20, 20, 18),
		BorderSizePixel = 0,
		Position = UDim2.new(0.15, 0, 0, 19),
		Size = UDim2.new(0.7, 0, 0, 6),
		Parent = board,
	}, { corner(3) })
	create("Frame", {
		Name = "Fill",
		BackgroundColor3 = Config.Teams[team].color,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = back,
	}, { corner(3) })
	create("Frame", {
		Name = "Shield",
		BackgroundColor3 = SHIELD_BLUE,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 0, 1, 1),
		Size = UDim2.fromOffset(0, 3),
		Parent = back,
	})
	nameplates[model] = board
end

local function updateNameplates()
	local folder = workspace:FindFirstChild("Tanks")
	if folder then
		for _, model in folder:GetChildren() do
			if model:IsA("Model") and not model:GetAttribute("Wreck") then
				nameplate(model)
			end
		end
	end
	for model, board in nameplates do
		if not model.Parent or model:GetAttribute("Wreck") then
			board:Destroy()
			nameplates[model] = nil
		else
			local back = board:FindFirstChild("Back") :: Frame
			local health = model:GetAttribute("Health") or 0
			local max = math.max(1, model:GetAttribute("MaxHealth") or 1)
			local fill = back:FindFirstChild("Fill") :: Frame
			fill.Size = UDim2.fromScale(math.clamp(health / max, 0, 1), 1)
			local shield = back:FindFirstChild("Shield") :: Frame
			shield.Size = UDim2.new(
				math.clamp((model:GetAttribute("Shield") or 0) / Config.Combat.shieldCapacity, 0, 1),
				0,
				0,
				3
			)
		end
	end
end

function Hud.init()
	gui = create("ScreenGui", {
		Name = "SloppyTanksHud",
		ResetOnSpawn = false,
		IgnoreGuiInset = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	buildScoreboard()
	buildStatus()
	buildAmmo()
	buildFeed()
	buildNotices()
	buildStick()
	buildReport()
	buildPicker()

	Net.remote("Feed").OnClientEvent:Connect(addFeed)
	Net.remote("Notice").OnClientEvent:Connect(function(notice)
		noticeLabel.Text = notice.text
		noticeLabel.TextColor3 = notice.color or TEXT
		noticeUntil = os.clock() + NOTICE_SECONDS
	end)
	Net.remote("Hurt").OnClientEvent:Connect(function(event)
		if event.died then
			diedAt = os.clock()
			killerName = event.killer
		end
	end)
	Net.remote("RoundOver").OnClientEvent:Connect(showReport)
end

function Hud.update(own: Model?, _dt: number)
	local match = ReplicatedStorage:FindFirstChild("Match")
	if match then
		scoreLabels[1].Text = tostring(match:GetAttribute("Score1") or 0)
		scoreLabels[2].Text = tostring(match:GetAttribute("Score2") or 0)
		clockLabel.Text = formatTime(match:GetAttribute("TimeLeft") or 0)
		overtimeLabel.Text = if match:GetAttribute("Overtime")
			then "OVERTIME — NEXT KILL WINS"
			else string.upper(match:GetAttribute("MapName") or "")
		overtimeLabel.TextColor3 = if match:GetAttribute("Overtime")
			then OVERTIME_COLOR
			else MAP_COLOR
	end

	local alive = own ~= nil and own.Parent ~= nil and not own:GetAttribute("Wreck")
	statusFrame.Visible = alive
	if alive and own then
		diedAt = nil
		local vehicle = Config.Vehicles[own:GetAttribute("Vehicle")]
		local rank = own:GetAttribute("Rank") or "Rookie"
		nameLabel.Text =
			string.format("%s  ·  %s", vehicle and vehicle.name or "", string.upper(rank))
		local health = own:GetAttribute("Health") or 0
		local max = math.max(1, own:GetAttribute("MaxHealth") or 1)
		hullBar.Size = UDim2.fromScale(math.clamp(health / max, 0, 1), 1)
		hullBar.BackgroundColor3 = if health / max < 0.3
			then Color3.fromRGB(230, 70, 60)
			else HULL_GREEN
		hullText.Text = string.format("HULL %d / %d", health, max)
		local shield = own:GetAttribute("Shield") or 0
		shieldBar.Size = UDim2.fromScale(math.clamp(shield / Config.Combat.shieldCapacity, 0, 1), 1)
		local powers = {}
		if own:GetAttribute("Protected") then
			table.insert(powers, "SPAWN PROTECTION")
		end
		for _, item in
			{
				{ "Rapid", "RAPID" },
				{ "Boost", "SPEED" },
				{ "ShieldTime", "SHIELD" },
				{ "Laser", "LASER" },
			}
		do
			local left = own:GetAttribute(item[1]) or 0
			if left > 0 then
				table.insert(powers, string.format("%s %ds", item[2], math.ceil(left)))
			end
		end
		powerLabel.Text = table.concat(powers, "  ·  ")
		local selected = own:GetAttribute("Selected") or "Standard"
		for weapon, slot in ammoSlots do
			if weapon ~= "Standard" then
				local count = own:GetAttribute("Ammo_" .. weapon) or 0
				slot.count.Text = tostring(count)
				slot.frame.BackgroundTransparency = if count > 0 then 0.25 else 0.6
			end
			slot.stroke.Thickness = if weapon == selected then 3 else 0
		end
		local cooldown = own:GetAttribute("MineCooldown") or 0
		mineSlot.fill.Size =
			UDim2.fromScale(1, math.clamp(cooldown / Config.Mine.cooldownSeconds, 0, 1))
	end

	if diedAt then
		local left = Config.Match.respawnSeconds - (os.clock() - diedAt)
		local by = if killerName then "DESTROYED BY " .. killerName else "DESTROYED"
		deathLabel.Text = if left > 0
			then string.format("%s\nrespawning in %d", by, math.ceil(left))
			else by
	else
		deathLabel.Text = ""
	end

	noticeLabel.Visible = os.clock() < noticeUntil
	for i = #feedEntries, 1, -1 do
		if os.clock() - feedEntries[i].born > FEED_SECONDS then
			table.remove(feedEntries, i).frame:Destroy()
		end
	end

	local stick = Controls.stick
	stickBase.Visible = stick ~= nil
	stickKnob.Visible = stick ~= nil
	if stick then
		stickBase.Position = UDim2.fromOffset(stick.center.X, stick.center.Y)
		stickKnob.Position = UDim2.fromOffset(stick.knob.X, stick.knob.Y)
	end

	updateNameplates()
end

return Hud
