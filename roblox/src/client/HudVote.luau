--!strict
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local Vote = require(Shared.RoundVote)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Hangar = require(script.Parent.HangarArt)
local HudMenus = require(script.Parent.HudMenus)
local HudStart = require(script.Parent.HudStart)
local HudCareer = require(script.Parent.HudCareer)
local Sounds = require(script.Parent.Sounds)
local make, hex = K.create, K.hex
local LoadingView = require(game:GetService("ReplicatedFirst").SloppyTanks.LoadingView)
local OpeningAssets = require(script.Parent.OpeningAssets)
local HudVote = {}
local preparing = false
local me = Players.LocalPlayer.UserId
local GAP = 18
local FACE = 28

local function section(root: Frame, x: number, y: number, width: number, label: string)
	UI.text(root, label, x, y, 180, 28, 18, K.TEXT_LABEL, true)
	K.rect(root, x + 166, y + 14, width - 166, 2, K.PLATE_EDGE, 0.24)
end

-- Keep each button alive as votes move, including a gamepad's selection.
local function card(
	root: Frame,
	id: string,
	x: number,
	y: number,
	w: number,
	h: number,
	view: boolean,
	compact: boolean,
	vote: () -> ()
)
	local rim = K.stroke(K.PLATE_EDGE, 2, 0.68)
	local button = make("TextButton", {
		Name = id,
		Text = "",
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		BackgroundColor3 = hex(0x122b49),
		AutoButtonColor = false,
		Parent = root,
	}, { K.corner(12), rim })
	-- Keep the camera photos beside their names and the map photos above.
	-- Reserve the bottom of each card for the voters and count.
	local inset = if view then math.floor(w * (if compact then 0.4 else 0.46)) else 0
	local labelX = inset + 14
	local labelY = if view then (if compact then 2 else 13) elseif compact then h - 64 else h - 76
	if view then
		UI.photo(button, id, inset, h)
	else
		UI.photo(button, id, w, if compact then labelY + 4 else labelY - 6)
	end
	local title = UI.text(
		button,
		if view then string.upper(id) else string.upper(Layout.maps[id].name),
		labelX,
		labelY,
		w - labelX - 6,
		if compact then 32 else 36,
		if w < 190 then (if compact then 15 else 18) elseif compact then 21 else 24,
		K.WHITE,
		true
	)
	if view then
		UI.text(
			button,
			if id == "Classic" then "Top-down" else "First-person",
			labelX,
			labelY + (if compact then 30 else 36),
			w - labelX - 8,
			22,
			17,
			K.TEXT_DIM
		)
	end
	local check = K.rect(button, 9, if compact and not view then 2 else 9, 32, 32, K.GOLD, 1, 16)
	K.stroke(K.INK_1, 2, 0.35).Parent = check
	K.line(check, Vector2.new(8, 16), Vector2.new(14, 22), K.INK_1, 1, 4)
	K.line(check, Vector2.new(14, 22), Vector2.new(24, 10), K.INK_1, 1, 4)
	local faceY = h - (if compact then 33 else 38)
	local faces = K.rect(button, labelX, faceY, w - labelX - 6, FACE, K.BLACK, 0)
	local count = UI.text(button, "", w - 52, faceY - 1, 48, 30, 19, K.TEXT_DIM, true, true)
	local selected = false
	local hovered = false
	local function paint()
		check.Visible = selected
		title.TextColor3 = if selected then K.GOLD else K.WHITE
		rim.Color = if selected then K.GOLD else K.PLATE_EDGE
		rim.Thickness = if selected then 4 else 2
		rim.Transparency = if selected or hovered then 0 else 0.68
		button.BackgroundColor3 = if hovered or selected then hex(0x21456a) else hex(0x122b49)
	end
	button.MouseEnter:Connect(function()
		hovered = button.Interactable
		paint()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		paint()
	end)
	button.Activated:Connect(vote)
	return function(voters: { Vote.Choice }, choice: string?, alone: boolean)
		selected = choice == id
		paint()
		faces:ClearAllChildren()
		local ids = {}
		for _, voter in voters do
			local pick = if view then voter.view else voter.map
			if pick == id or (alone and selected) then
				table.insert(ids, voter.userId)
			end
		end
		local n = #ids
		count.Text = if alone then "" else tostring(n)
		local step = math.min(23, (w - labelX - 60 - FACE) / math.max(n - 1, 1))
		for index, userId in ids do
			UI.portrait(
				faces,
				userId,
				(index - 1) * step,
				0,
				FACE,
				if userId == me then K.GOLD else K.INK_1
			)
		end
	end
end

function HudVote.send(
	ballot: Vote.Ballot,
	map: string?,
	view: string?,
	ready: boolean?,
	vehicle: string?,
	fromHangar: boolean?
): boolean
	-- A pointer can be released after the deadline but before the next HUD tick.
	if preparing or Vote.expired(ballot, workspace:GetServerTimeNow()) then
		return false
	end
	if
		ready
		and ballot.opening
		and not ballot.deadline
		and map == ballot.suggested
		and not OpeningAssets.ready()
	then
		preparing = true
		local match = game.ReplicatedStorage:FindFirstChild("Match")
		local lastRaw, latest
		local returned = false
		local function backToHangar()
			returned = true
		end
		local function cancelled(): boolean
			if returned then
				return true
			end
			local raw = match and match:GetAttribute("Ballot")
			if not raw then
				latest = nil
				return true
			end
			if raw ~= lastRaw then
				lastRaw = raw
				latest = HttpService:JSONDecode(raw)
			end
			return latest.id ~= ballot.id or latest.deadline ~= nil
		end
		-- Only Quick Play still has a hangar to return to. Cancelling this
		-- wait leaves the asset worker and the player's draft untouched.
		local screen =
			LoadingView.show("PreparingField", nil, if fromHangar then backToHangar else nil)
		local proceed = OpeningAssets.waitForField(screen, cancelled)
		preparing = false
		screen.close()
		if returned then
			return false
		end
		if not proceed then
			-- Another voter joined during launch. Preserve the choice but
			-- never ask to start the field ahead of the countdown.
			if
				not latest
				or latest.id ~= ballot.id
				or not latest.deadline
				or Vote.expired(latest, workspace:GetServerTimeNow())
			then
				return false
			end
			ready = false
		end
	end
	-- Acknowledge an early click locally even before the server round trip.
	if ready and ballot.opening and not game.ReplicatedStorage:GetAttribute("WorldReady") then
		LoadingView.launching = true
	end
	Net.remote("Command"):FireServer({
		kind = "vote",
		id = ballot.id,
		map = map,
		view = view,
		ready = ready,
		vehicle = vehicle,
	})
	if ready then
		Sounds.play("deploy")
	elseif not vehicle then
		-- A draft submitted automatically when another player joins is silent.
		Sounds.play("vote")
	end
	return true
end

local function tankRow(
	root: Frame,
	left: number,
	y: number,
	w: number,
	h: number,
	selected: string,
	choose: (string) -> boolean
)
	local gap = 12
	local inset = if left > 0 then 0 elseif w < 600 then 108 else 166
	local width = (w - inset - gap * (#Config.VehicleOrder - 1)) / #Config.VehicleOrder
	if left > 0 then
		section(root, left, 78, w, "YOUR TANK")
	else
		UI.text(root, "YOUR TANK", 0, y, inset, h, 18, K.TEXT_LABEL, true)
	end
	local buttons = {}
	local function paint()
		for id, button in buttons do
			local active = id == selected
			button.BackgroundColor3 = hex(if active then 0x245583 else 0x142e52)
			button.UIStroke.Color = if active then K.GOLD else K.PLATE_EDGE
			button.UIStroke.Thickness = if active then 4 else 2
			button.Title.TextColor3 = if active then K.GOLD else K.WHITE
		end
	end
	for i, id in Config.VehicleOrder do
		local x = left + inset + (width + gap) * (i - 1)
		local button = Hangar.button(root, id, x, y, width, h, function()
			if id ~= selected and choose(id) then
				selected = id
				paint()
			end
		end)
		buttons[id] = button
		UI.text(button, Config.Vehicles[id].name, 0, 7, width, 36, 22, K.WHITE, true, true).Name =
			"Title"
		UI.text(
			button,
			HudMenus.TANK_CARDS[id].class,
			0,
			42,
			width,
			24,
			15,
			K.TEXT_DIM,
			false,
			true
		)
	end
	paint()
end

local function buildBallot(
	parent: Frame,
	ballot: Vote.Ballot,
	tall: boolean,
	openSolo: (string) -> (),
	vehicle: string,
	team: number,
	onTeam: (string) -> ()
)
	local n = #ballot.maps
	-- At 568×320 the desktop stack leaves only 18 points for Launch.
	-- Put the personal choices beside the shared vote in short landscapes.
	-- Both phone canvases fit two rows of maps, even with extra levels.
	local split = not tall and (parent.AbsoluteSize.Y < 660 or parent.AbsoluteSize.X < 730)
	local compact = tall or split
	local w = if tall then 522 elseif split then 998 else 1010
	local column = if split then (w - GAP) / 2 else w
	local actionX = w - column
	local cols = if compact then math.min(n, math.max(2, math.ceil(n / 2))) else n
	local rows = math.ceil(n / cols)
	local mapY = if split then 110 else 120
	local h = if split then 92 elseif tall then 120 else 196
	local cardWidth = (column - GAP * (cols - 1)) / cols
	local viewY = mapY + rows * (h + GAP) - (if split then 8 else 0)
	local viewTop = viewY + (if split then 36 else 42)
	local viewWidth = (column - GAP) / 2
	local viewHeight = if split then 90 elseif tall then 94 else 124
	local tankY = if split then mapY else viewTop + viewHeight + GAP
	local tankHeight = if compact then 82 else 76
	local footer = tankY + tankHeight + (if split then 12 else GAP)
	local actionHeight = if compact then 82 else 64
	local actionsBottom = footer + actionHeight
	local root = UI.canvas(
		parent,
		"RoundVote",
		w,
		actionsBottom + HudCareer.HEIGHT,
		if split then 10 else nil
	)
	HudCareer.collection(root, actionsBottom, column, function()
		return vehicle
	end, team, actionX)
	local heading = UI.text(root, "", 0, 0, w - 120, 65, if tall then 28 else 48, K.WHITE, true)
	local timer = UI.text(root, "", w - 114, 0, 114, 65, 37, K.GOLD, true, true)
	heading.Name = "BallotHeading"
	local track = K.rect(root, 0, 69, w, 5, K.PLATE_EDGE, 0.2, 3)
	local bar = K.rect(track, 0, 0, w, 5, K.GOLD, 1, 3)
	section(root, 0, if split then 78 else 83, column, "01    MAP")
	section(root, 0, viewY, column, "02    CAMERA")
	local mineMap, mineView = ballot.suggested, "Classic"
	-- Rebuilding after a device rotation must preserve the choices sent by Ready.
	for _, voter in ballot.voters do
		if voter.userId == me then
			mineMap, mineView = voter.map or mineMap, voter.view or mineView
		end
	end
	local closed = false
	tankRow(root, actionX, tankY, column, tankHeight, vehicle, function(id)
		if closed or not HudVote.send(ballot, nil, nil, false, id) then
			return false
		end
		vehicle = id
		onTeam(id)
		Sounds.play("tankSelect")
		return true
	end)
	local mapCards, viewCards = {}, {}
	for i, id in ballot.maps do
		local row = math.floor((i - 1) / cols)
		local remaining = math.min(cols, n - row * cols)
		local offset = (cols - remaining) * (cardWidth + GAP) / 2
		mapCards[id] = card(
			root,
			id,
			offset + ((i - 1) % cols) * (cardWidth + GAP),
			mapY + row * (h + GAP),
			cardWidth,
			h,
			false,
			compact,
			function()
				mineMap = id
				HudVote.send(ballot, id, nil)
			end
		)
	end
	for i, id in Vote.VIEWS do
		viewCards[id] = card(
			root,
			id,
			(i - 1) * (viewWidth + GAP),
			viewTop,
			viewWidth,
			viewHeight,
			true,
			compact,
			function()
				mineView = id
				HudVote.send(ballot, nil, id)
			end
		)
	end
	local secondary = if compact then 185 else 240
	UI.action(root, "SOLO ASSAULT", actionX, footer, secondary, actionHeight, false, function()
		openSolo(mineMap)
	end)
	local start = UI.action(
		root,
		"LET’S GO!",
		actionX + secondary + GAP,
		footer,
		column - secondary - GAP,
		actionHeight,
		true,
		function()
			HudVote.send(ballot, mineMap, mineView, true)
		end
	)
	local hint = UI.text(
		root,
		"Votes are live",
		actionX + secondary + GAP,
		footer,
		column - secondary - GAP,
		actionHeight,
		if compact then 17 else 21,
		K.TEXT_DIM,
		false,
		true
	)
	local function update(state: Vote.Ballot)
		if state.deadline then
			LoadingView.launching = false
		end
		ballot = state
		local alone = #state.voters == 1
		local myMap, myView = nil, nil
		for _, voter in state.voters do
			if voter.userId == me then
				myMap, myView = voter.map, voter.view
			end
		end
		if alone then
			myMap = myMap or mineMap
			myView = myView or mineView
		end
		heading.Text = if not alone
			then "VOTE FOR THE NEXT BATTLE"
			elseif ballot.opening then "START THE FIRST BATTLE"
			else "PICK THE NEXT BATTLE"
		start.Visible = alone
		hint.Visible = not alone
		hint.Text = if myMap and myView then "Votes in! Tap to change." else "Pick a map and camera"
		for _, paint in mapCards do
			paint(state.voters, myMap, alone)
		end
		for _, paint in viewCards do
			paint(state.voters, myView, alone)
		end
	end
	update(ballot)
	return {
		update = update,
		tick = function(now: number)
			local deadline = ballot.deadline
			local left = if deadline then math.max(0, deadline - now) else nil
			-- The vote closes at its deadline even if the opening arena
			-- still needs time to build. Don't invite votes the server rejects.
			if left == 0 then
				if not closed then
					closed = true
					for _, group in { ballot.maps, Vote.VIEWS, Config.VehicleOrder } do
						for _, id in group do
							local button = root[id] :: TextButton
							button.Interactable = false
							button.Selectable = false
						end
					end
				end
				heading.Text = if ballot.opening
						and not game.ReplicatedStorage:GetAttribute("WorldReady")
					then "PREPARING ARENA"
					else "STARTING BATTLE"
				hint.Text = "Voting closed"
				hint.Visible = true
				start.Visible = false
			end
			timer.Text = if left and left > 0 then string.format("0:%02d", math.ceil(left)) else ""
			if root:GetAttribute("Countdown") ~= timer.Text then
				root:SetAttribute("Countdown", timer.Text)
			end
			bar.Size =
				UDim2.fromScale(if left then math.clamp(left / Vote.VOTE_SECONDS, 0, 1) else 1, 1)
		end,
	}
end

-- Only untimed opening rooms get the hangar. Hand off to the live ballot
-- immediately if another player joins, including while browsing the garage.
function HudVote.build(
	parent: Frame,
	ballot: Vote.Ballot,
	tall: boolean,
	openSolo: (string) -> (),
	vehicle: string,
	team: number,
	expanded: boolean,
	draft: HudStart.Draft,
	actions: HudStart.Actions & { onTeam: (string) -> () }
)
	-- The Team vote still runs beneath Solo setup. Only hand off the
	-- opening hangar once, never reopen Solo when a ballot rotates.
	local function showBallot(state: Vote.Ballot, tank: string)
		local ballotView = buildBallot(parent, state, tall, openSolo, tank, team, actions.onTeam)
		if not expanded and state.deadline and draft.solo then
			openSolo(draft.options.mapId)
		end
		return ballotView
	end
	local empty = ballot.opening and not ballot.deadline and #ballot.voters == 0
	if expanded or (not empty and not Vote.canQuickPlay(ballot, me)) then
		return showBallot(ballot, vehicle)
	end
	local details
	local function submit(ready: boolean)
		-- Hand off only edited fields when a second player opens the vote.
		-- Choosing a tank alone must not vote for Classic or the suggested map.
		local map = if ready or draft.map ~= ballot.suggested then draft.map else nil
		local view = if ready or draft.camera ~= "Classic" then draft.camera else nil
		if HudVote.send(ballot, map, view, ready, draft.teamTank, true) then
			actions.onTeam(draft.teamTank)
		end
	end
	local root = HudStart.build(parent, tall, ballot.maps, draft, team, actions, function()
		submit(true)
	end)
	return {
		update = function(state: Vote.Ballot)
			if details then
				details.update(state)
			elseif not Vote.canQuickPlay(state, me) and root.Parent then
				if
					state.deadline
					and not preparing
					and (
						draft.teamTank ~= vehicle
						or draft.map ~= ballot.suggested
						or draft.camera ~= "Classic"
					)
				then
					submit(false)
				end
				root:Destroy()
				details = showBallot(state, draft.teamTank)
			end
		end,
		tick = function(now: number)
			if details then
				details.tick(now)
			end
		end,
	}
end
return HudVote
