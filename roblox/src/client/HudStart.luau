--!strict
-- The first player can set up either mode while the arena builds. Keep
-- drafts local until deployment so Solo choices never cast public votes.
local Storage = game:GetService("ReplicatedStorage")
local ContentProvider = game:GetService("ContentProvider")
local player = game:GetService("Players").LocalPlayer
local Shared = Storage:WaitForChild("Shared")
local Layout = require(Shared.Layout)
local Catalog = require(Shared.Catalog)
local Config = require(Shared.Config)
local Career = require(Shared.Career)
local Plan = require(Shared.DeploymentPlan)
local Vote = require(Shared.RoundVote)
local Art = require(script.Parent.HudArt)
local Sounds = require(script.Parent.Sounds)
local Hangar = require(script.Parent.HangarArt)
local Parts = require(script.Parent.HudSetupParts)
local Garage = require(script.Parent.HudGarage)
local Stage = require(script.Parent.GarageStage)
local Leaders = require(script.Parent.HudLeaders)
local Goals = require(script.Parent.HudDaily)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local HudMenus = require(script.Parent.HudMenus)
local HudStart = {}
local hex, V = K.hex, Vector2.new

export type Options = { mapId: string, camera: string, difficulty: string }
export type Draft = {
	solo: boolean,
	teamTank: string,
	soloTank: string,
	map: string,
	camera: string,
	options: Options,
}
export type Actions = {
	deploy: (string, Options) -> (),
	settings: () -> (),
	teamLink: string?,
	onSolo: ((Draft) -> ())?,
	teamLive: boolean?,
}

function HudStart.draft(map: string, vehicle: string, phone: boolean): Draft
	return {
		solo = false,
		teamTank = vehicle,
		soloTank = vehicle,
		map = map,
		camera = "Classic",
		options = Plan.soloDraft(map, phone, nil),
	}
end

-- A 320 x 568 portrait leaves 486 points below the top bar and margins.
-- Keep every row at least 44 points high even at that scale.
local PORTRAIT_BUTTON = 68
local PREVIEW_DRAW_LIMIT = 2

local function fetching(uri: string?): boolean
	return uri ~= nil and ContentProvider:GetAssetFetchStatus(uri) == Enum.AssetFetchStatus.Loading
end

local function previewLoading(parts: { Instance }): boolean
	for _, part in parts do
		if
			part:IsA("MeshPart")
			and (fetching(part.MeshContent.Uri) or fetching(part.TextureContent.Uri))
		then
			return true
		end
	end
	return false
end

function HudStart.layout(size: Vector2): string
	if size.Y > size.X then
		return "portrait"
	end
	-- A sixth row no longer fits on short phones. Move the navigation
	-- beside the logo, leaving five full-height rows for match setup.
	return if size.Y < 375 or size.X < 600 then "short" else "wide"
end

local function navigation(
	root: Frame,
	h: number,
	compact: boolean,
	right: number,
	open: () -> (),
	settings: () -> ()
)
	local gap = if compact then (if h == PORTRAIT_BUTTON then 10 else 12) else 18
	local g, w = if compact then h else 190, if compact then h else 160
	local x, y = right - h - g - w - 2 * gap, 0
	Goals.button(root, if compact then x - gap - h else 374, y, if compact then h else 234, h)
	local garage = Hangar.button(root, "GARAGE", x, y, g, h, open)
	garage.BackgroundColor3 = hex(0x423172)
	local mid = h / 2
	local icon = K.rect(garage, if compact then mid - 19 else 0, 0, 38, h, K.BLACK, 0)
	local color = hex(0xdcb6ff)
	K.line(icon, V(9, mid - 4), V(19, mid - 11), color, 1, 2)
	K.line(icon, V(19, mid - 11), V(29, mid - 4), color, 1, 2)
	for _, side in { 9, 29 } do
		K.rect(icon, side - 1, mid - 4, 2, 13, color)
	end
	for i = 0, 2 do
		K.rect(icon, 13, mid - 3 + i * 4, 12, 2, color)
	end
	if not compact then
		UI.text(garage, "GARAGE", 34, 0, g - 36, h, 19, K.WHITE, true)
	end
	local points = UI.text(garage, "", 110, 0, 76, h, 14, K.GOLD_HOT, false, true)
	points.Visible = not compact
	if not compact then
		K.rect(garage, 105, mid - 12, 1, 24, hex(0xa897df), 0.7)
	end
	local board = Hangar.button(root, "LEADERBOARDS", x + g + gap, y, w, h, function()
		Leaders.open(root)
	end)
	Art.icon(board, "cup", V(if compact then w / 2 else 19, mid), 28, K.GOLD)
	if not compact then
		UI.text(board, "LEADERBOARDS", 35, 0, w - 39, h, 16, K.WHITE, true)
	end
	local prefs = Hangar.button(root, "SETTINGS", x + g + w + gap * 2, y, h, h, settings)
	Art.icon(prefs, "sliders", V(h / 2, mid), if compact then 30 else 36, K.TEXT_LABEL)
	return points, Garage.markEntry(root, garage)
end

function HudStart.build(
	parent: Frame,
	tall: boolean,
	maps: { string },
	draft: Draft,
	team: number,
	actions: Actions,
	play: () -> ()
)
	local short = HudStart.layout(parent.AbsoluteSize) == "short"
	local w = if tall then 432 elseif short then 1020 else 1100
	local h = if tall then 746 elseif short then 468 else 564
	local side = if tall then PORTRAIT_BUTTON else 84
	local stageWidth = if tall then w else w - 492
	local root = UI.canvas(parent, "QuickPlay", w, h, if short then 8 else nil)
	local backdrop = K.rect(root, -2 * w, -2 * h, 5 * w, 5 * h, hex(0x071832))
	backdrop.Name = "Backdrop"
	Hangar.backdrop(root, tall, short)
	local function vehicle()
		return if draft.solo then draft.soloTank else draft.teamTank
	end
	local points, updateBadge = navigation(
		root,
		side,
		tall or short,
		if short then stageWidth else w,
		function()
			Garage.open(root, vehicle(), team)
		end,
		actions.settings
	)
	local display = K.rect(
		root,
		0,
		if tall then 74 elseif short then 90 else 72,
		stageWidth,
		if tall then 226 elseif short then 304 else 422,
		K.BLACK,
		0
	)
	display.Name = "Display"
	local show = Stage.build(display, team, true)
	local viewport = display:FindFirstChild("Turntable") :: ViewportFrame
	local world = viewport:FindFirstChildOfClass("WorldModel") :: WorldModel
	local fallback = Parts.tankPicture(display, 0, 0, display.Size.X.Offset, display.Size.Y.Offset)
	-- A viewport can start its own draw requests after the model is complete.
	-- Keep the existing roster picture until it can show the whole tank.
	local current: Model? = nil
	local waitingFor: string? = nil
	local firstDraw = true
	local function reveal()
		firstDraw = false
		viewport.ImageTransparency = 0
		fallback.Visible = false
	end
	local function ready()
		if not fallback.Parent then
			return
		end
		local copy = world:FindFirstChildOfClass("Model")
		if not copy then
			current = nil
			fallback.Visible = true
		elseif copy ~= current then
			current = copy
			local parts = copy:GetChildren()
			-- A just-completed preload may still start a fetch on the next
			-- frame. Keep an immediate, warm switch free of a picture flash.
			if not firstDraw and waitingFor ~= vehicle() and not previewLoading(parts) then
				reveal()
				return
			end
			viewport.ImageTransparency = 1
			fallback.Visible = true
			task.spawn(function()
				local deadline = os.clock() + PREVIEW_DRAW_LIMIT
				task.wait()
				repeat
					task.wait()
					if current ~= copy or copy.Parent ~= world or not fallback.Parent then
						return
					end
				until not previewLoading(parts) or os.clock() >= deadline
				reveal()
			end)
		end
		if fallback.Visible then
			Parts.fillPreview(fallback, vehicle(), team)
		end
	end
	world.ChildAdded:Connect(ready)
	world.ChildRemoved:Connect(ready)
	local center, row, span =
		stageWidth / 2, if tall then 274 else h - side, if tall then 340 else 432
	local name = UI.text(
		root,
		"",
		center - 112,
		row,
		224,
		side * 0.63,
		if tall then 26 else 37,
		K.WHITE,
		true,
		true
	)
	local class = UI.text(
		root,
		"",
		center - 112,
		row + side * 0.63,
		224,
		side * 0.37,
		if tall then 13 else 17,
		K.TEXT_LABEL,
		false,
		true
	)
	local function style()
		if not root.Parent then
			return
		end
		updateBadge()
		local id = vehicle()
		name.Text = Config.Vehicles[id].name
		class.Text = string.upper(HudMenus.TANK_CARDS[id].class)
		points.Text = if player:GetAttribute("CareerStatus") == "Loading"
			then "…"
			else (player:GetAttribute("CareerPoints") or 0) .. " PTS"
		show(
			id,
			player:GetAttribute("CareerPaint") or "Stock",
			player:GetAttribute("CareerFlag") or "Stock",
			player:GetAttribute("CareerFinish") or "Stock"
		)
		ready()
		waitingFor = if current then nil else id
	end
	for _, dir in { -1, 1 } do
		local arrow = Hangar.button(
			root,
			if dir < 0 then "PreviousTank" else "NextTank",
			center + dir * (span - side) / 2 - side / 2,
			row,
			side,
			side,
			function()
				local order = Config.VehicleOrder
				local index = table.find(order, vehicle()) or 2
				local id = order[(index - 1 + dir) % #order + 1]
				Sounds.play("tankSelect")
				if draft.solo then
					draft.soloTank = id
				else
					draft.teamTank = id
				end
				style()
			end
		)
		Hangar.arrow(arrow, side / 2, side / 2, dir, if tall then 13 else 17)
	end
	for _, field in { "CareerPaint", "CareerFlag", "CareerFinish", "CareerPoints", "CareerStatus" } do
		local changed = player:GetAttributeChangedSignal(field):Connect(style)
		root.Destroying:Once(function()
			changed:Disconnect()
		end)
	end
	for _, goal in Career.mastery do
		local changed = player:GetAttributeChangedSignal(goal.field):Connect(updateBadge)
		root.Destroying:Once(function()
			changed:Disconnect()
		end)
	end
	root:GetPropertyChangedSignal("Visible"):Connect(function()
		display.Visible = root.Visible
	end)
	task.defer(function()
		if fallback.Parent and fallback.Visible then
			ready()
		end
	end)

	local gap = 12
	local x, width = if tall then 0 else w - 470, if tall then w else 470
	local y = if short then 0 else (if tall then row else 0) + side + gap
	local launchH = if tall then 70 else 84
	local choiceH = launchH
	-- The mode-specific row always occupies the same space. Lay out
	-- every shared control once so a second tap hits the same target.
	local difficultyH = side
	local rulesY = h - launchH - gap - difficultyH
	local choiceY = rulesY - gap - choiceH
	local cardH = (choiceY - y - 2 * gap) / 2
	local refresh: () -> ()
	local teamCard = Hangar.mode(root, false, x, y, width, cardH, tall, function()
		if actions.teamLink then
			play()
		elseif draft.solo then
			Sounds.play("vote")
			draft.solo = false
			refresh()
		end
	end)
	local soloCard = Hangar.mode(root, true, x, y + cardH + gap, width, cardH, tall, function()
		if draft.solo then
			return
		end
		Sounds.play("vote")
		draft.solo = true
		if actions.onSolo then
			actions.onSolo(draft)
		end
		refresh()
	end)
	local half = (width - gap) / 2
	local mapChoice = Hangar.choice(root, "MAP", x, choiceY, half, choiceH, function()
		local selected = if draft.solo then draft.options.mapId else draft.map
		Hangar.picker(
			root,
			"MAP",
			if draft.solo then Layout.order else maps,
			selected,
			tall,
			function(id)
				if id == selected then
					return
				end
				Sounds.play("vote")
				if draft.solo then
					draft.options.mapId = id
				else
					draft.map = id
				end
				refresh()
			end,
			if draft.solo then draft.options.difficulty else nil
		)
	end)
	local viewChoice = Hangar.choice(
		root,
		"CAMERA",
		x + half + gap,
		choiceY,
		half,
		choiceH,
		function()
			local selected = if draft.solo then draft.options.camera else draft.camera
			Hangar.picker(root, "CAMERA", Vote.VIEWS, selected, tall, function(id)
				if id == selected then
					return
				end
				Sounds.play("vote")
				if draft.solo then
					draft.options.camera = id
				else
					draft.camera = id
				end
				refresh()
			end)
		end
	)
	local rules = Hangar.rules(root, x, rulesY, width, difficultyH, tall)
	local difficulty = K.rect(root, x, rulesY, width, difficultyH, K.BLACK, 0)
	difficulty.Name = "Difficulty"
	UI.text(difficulty, "DIFFICULTY", 0, 0, 96, difficultyH, if tall then 13 else 15, K.TEXT_LABEL)
	local optionWidth = (width - 100 - 2 * gap) / 3
	local options = {}
	for i, option in Catalog.DIFFICULTY_OPTIONS do
		local button = Hangar.button(
			difficulty,
			option.id,
			100 + (optionWidth + gap) * (i - 1),
			0,
			optionWidth,
			difficultyH,
			function()
				if draft.options.difficulty == option.id then
					return
				end
				Sounds.play("vote")
				draft.options.difficulty = option.id
				refresh()
			end
		)
		local title = UI.text(
			button,
			string.upper(option.name),
			0,
			0,
			optionWidth,
			difficultyH,
			if tall then 16 else 19,
			K.WHITE,
			true,
			true
		)
		title.Name = "Title"
		local best = UI.text(
			button,
			"",
			0,
			difficultyH / 2 - 1,
			optionWidth,
			difficultyH / 2,
			if tall then 13 else 15,
			K.GOLD_HOT,
			true,
			true
		)
		best.Name = "BestTime"
		options[option.id] = button
	end
	local function updateBests()
		mapChoice(
			if draft.solo then draft.options.mapId else draft.map,
			if draft.solo then draft.options.difficulty else nil
		)
		local hasRecord = false
		for id, button in options do
			local field = Career.soloFields(draft.options.mapId, id)
			local seconds = player:GetAttribute(field)
			hasRecord = hasRecord or seconds ~= nil
			if seconds then
				button.BestTime.Text, button.BestTime.TextColor3 = Hangar.soloBest(seconds)
			else
				button.BestTime.Text, button.BestTime.TextColor3 = "—", K.TEXT_DIM
			end
		end
		for _, button in options do
			button.BestTime.Visible = hasRecord
			button.Title.Size = UDim2.fromOffset(
				optionWidth,
				if hasRecord then difficultyH / 2 + 4 else difficultyH
			)
		end
	end
	local records = player.AttributeChanged:Connect(function(field)
		if string.sub(field, 1, 9) == "SoloTime_" then
			updateBests()
		end
	end)
	root.Destroying:Once(function()
		records:Disconnect()
	end)
	local launch = UI.action(root, "PLAY", x, h - launchH, width, launchH, true, function()
		if draft.solo then
			Sounds.play("deploy")
			actions.deploy(draft.soloTank, table.clone(draft.options))
		else
			play()
		end
	end)
	local label = launch:FindFirstChildOfClass("TextLabel") :: TextLabel
	K.setTextSize(label, if tall then 30 else 36)
	label.Position = UDim2.fromOffset(14, 0)
	Art.icon(
		launch,
		"resume",
		V(width * 0.29, launchH / 2 - (if actions.teamLive then 10 else 0)),
		36,
		K.INK_1
	)
	for _, edge in { 0, width - 50 } do
		for i = 0, 2 do
			K.line(
				launch,
				V(edge + 4 + i * 12, launchH - 9),
				V(edge + 21 + i * 12, 9),
				hex(0xb36105),
				0.18,
				7
			)
		end
	end
	local status = UI.text(launch, "", 0, launchH - 27, width, 22, 14, K.INK_1, false, true)
	local function updateStatus()
		local building = not Storage:GetAttribute("WorldReady") and not draft.solo
		label.Text = if draft.solo then "START SOLO" else "TO BATTLE!"
		label.Size =
			UDim2.fromOffset(width, if building or actions.teamLive then launchH - 20 else launchH)
		local total = Storage:GetAttribute("BuildTotal")
		local finished = Storage:GetAttribute("BuildFinished") or 0
		status.Text = if actions.teamLive
			then "Team play continues. Starting Solo leaves the match."
			elseif Storage:GetAttribute("WorldReady") or draft.solo then ""
			elseif total and finished < total then `Preparing arena · {finished} of {total}`
			else "Preparing arena…"
	end
	for _, field in { "WorldReady", "BuildFinished", "BuildTotal" } do
		local changed = Storage:GetAttributeChangedSignal(field):Connect(updateStatus)
		root.Destroying:Once(function()
			changed:Disconnect()
		end)
	end
	refresh = function()
		local isSolo = draft.solo
		teamCard(isSolo, draft.map, actions.teamLink)
		soloCard(isSolo, draft.map, nil)
		rules.Visible = not isSolo
		viewChoice(if isSolo then draft.options.camera else draft.camera)
		difficulty.Visible = isSolo
		updateBests()
		for id, button in options do
			local selected = id == draft.options.difficulty
			button.BackgroundColor3 = hex(if selected then 0x245583 else 0x142e52)
			button.UIStroke.Color = if selected then K.GOLD else K.PLATE_EDGE
		end
		updateStatus()
		style()
	end
	refresh()
	return root
end
return HudStart
