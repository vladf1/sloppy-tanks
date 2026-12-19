--!strict
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local Vote = require(Shared.RoundVote)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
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

local function section(root: Frame, y: number, width: number, label: string)
	UI.text(root, label, 0, y, 180, 28, 18, K.TEXT_LABEL, true)
	K.rect(root, 166, y + 14, width - 166, 2, K.PLATE_EDGE, 0.24)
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
	local inset = if view then math.floor(w * 0.46) else 0
	local labelX = inset + 14
	local labelY = if view then 13 else h - 76
	UI.photo(button, id, if view then inset else w, if view then h else labelY - 6)
	local title = UI.text(
		button,
		if view then string.upper(id) else string.upper(Layout.maps[id].name),
		labelX,
		labelY,
		w - labelX - 6,
		36,
		if w < 190 then 18 else 24,
		K.WHITE,
		true
	)
	if view then
		UI.text(
			button,
			if id == "Classic" then "Top-down" else "First-person",
			labelX,
			labelY + 36,
			w - labelX - 8,
			22,
			17,
			K.TEXT_DIM
		)
	end
	local check = K.rect(button, 9, 9, 32, 32, K.GOLD, 1, 16)
	K.stroke(K.INK_1, 2, 0.35).Parent = check
	K.line(check, Vector2.new(8, 16), Vector2.new(14, 22), K.INK_1, 1, 4)
	K.line(check, Vector2.new(14, 22), Vector2.new(24, 10), K.INK_1, 1, 4)
	local faces = K.rect(button, labelX, h - 38, w - labelX - 6, FACE, K.BLACK, 0)
	local count = UI.text(button, "", w - 52, h - 39, 48, 30, 19, K.TEXT_DIM, true, true)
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
	vehicle: string?
)
	-- A pointer can be released after the deadline but before the next HUD tick.
	if Vote.expired(ballot, workspace:GetServerTimeNow()) then
		return
	end
	if
		ready
		and ballot.opening
		and not ballot.deadline
		and map == ballot.suggested
		and not OpeningAssets.ready()
	then
		if preparing then
			return
		end
		preparing = true
		local match = game.ReplicatedStorage:FindFirstChild("Match")
		local lastRaw, latest
		local function cancelled(): boolean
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
		local screen = LoadingView.show("PreparingField")
		local proceed = OpeningAssets.waitForField(screen, cancelled)
		preparing = false
		screen.close()
		if not proceed then
			-- Another voter joined during launch. Preserve the choice but
			-- never ask to start the field ahead of the countdown.
			if
				not latest
				or latest.id ~= ballot.id
				or not latest.deadline
				or Vote.expired(latest, workspace:GetServerTimeNow())
			then
				return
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
end

local function buildBallot(
	parent: Frame,
	ballot: Vote.Ballot,
	tall: boolean,
	openSolo: (string) -> (),
	vehicle: string,
	team: number
)
	local n = #ballot.maps
	local w = if tall then 522 else 1010
	local cols = if tall then math.min(2, n) else n
	local rows = math.ceil(n / cols)
	local h = if rows == 3 then 145 elseif tall then 178 else 216
	local cardWidth = (w - GAP * (cols - 1)) / cols
	local viewY = 120 + rows * (h + GAP)
	local viewWidth = if tall then w else (w - GAP) / 2
	local viewHeight = 124
	local footer = viewY + 42 + viewHeight + (if tall then viewHeight + GAP else 0) + 28
	local actionsBottom = footer + 64
	local root = UI.canvas(parent, "RoundVote", w, actionsBottom + HudCareer.HEIGHT)
	HudCareer.collection(root, actionsBottom, w, function()
		return vehicle
	end, team)
	local heading = UI.text(root, "", 0, 0, w - 120, 65, if tall then 35 else 48, K.WHITE, true)
	local timer = UI.text(root, "", w - 114, 0, 114, 65, 37, K.GOLD, true, true)
	heading.Name = "BallotHeading"
	local track = K.rect(root, 0, 69, w, 5, K.PLATE_EDGE, 0.2, 3)
	local bar = K.rect(track, 0, 0, w, 5, K.GOLD, 1, 3)
	section(root, 83, w, "01    MAP")
	section(root, viewY, w, "02    CAMERA")
	local mineMap, mineView = ballot.suggested, "Classic"
	-- Rebuilding after a device rotation must preserve the choices sent by Ready.
	for _, voter in ballot.voters do
		if voter.userId == me then
			mineMap, mineView = voter.map or mineMap, voter.view or mineView
		end
	end
	local closed = false
	local mapCards, viewCards = {}, {}
	for i, id in ballot.maps do
		local row = math.floor((i - 1) / cols)
		local offset = if row == rows - 1 and n % cols == 1 then (cardWidth + GAP) / 2 else 0
		mapCards[id] = card(
			root,
			id,
			offset + ((i - 1) % cols) * (cardWidth + GAP),
			120 + row * (h + GAP),
			cardWidth,
			h,
			false,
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
			if tall then 0 else (i - 1) * (viewWidth + GAP),
			viewY + 42 + (if tall then (i - 1) * (viewHeight + GAP) else 0),
			viewWidth,
			viewHeight,
			true,
			function()
				mineView = id
				HudVote.send(ballot, nil, id)
			end
		)
	end
	local secondary = if tall then 185 else 240
	UI.action(root, "SOLO ASSAULT", 0, footer, secondary, 64, false, function()
		openSolo(mineMap)
	end)
	local start = UI.action(
		root,
		"LET’S GO!",
		secondary + GAP,
		footer,
		w - secondary - GAP,
		64,
		true,
		function()
			HudVote.send(ballot, mineMap, mineView, true)
		end
	)
	local hint = UI.text(
		root,
		"Votes are live",
		secondary + GAP,
		footer,
		w - secondary - GAP,
		64,
		if tall then 17 else 21,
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
					for _, group in { ballot.maps, Vote.VIEWS } do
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
	local empty = ballot.opening and not ballot.deadline and #ballot.voters == 0
	if expanded or (not empty and not Vote.canQuickPlay(ballot, me)) then
		return buildBallot(parent, ballot, tall, openSolo, vehicle, team)
	end
	local details
	local function submit(ready: boolean)
		actions.onTeam(draft.teamTank)
		HudVote.send(ballot, draft.map, draft.camera, ready, draft.teamTank)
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
				details = buildBallot(parent, state, tall, openSolo, draft.teamTank, team)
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
