-- Run on the opening vote with bun tools/studio.ts luau tests/round_layout.studio.luau Client.
-- Exercise Roblox's actual UIScale and inset math at both desktop zoom thresholds.
local player = game.Players.LocalPlayer
local gui = player.PlayerGui.SloppyTanksHud
local vote = gui:FindFirstChild("Intermission", true)
assert(vote and vote:FindFirstChild("QuickPlay"), "open Play before testing")
assert(vote.Parent == gui and gui:FindFirstChild("Garage"), "round screens inherit battle HUD zoom")

local viewport = Instance.new("Frame")
viewport.Parent = gui
local scripts = player.PlayerScripts.SloppyTanks
local HudVote = require(scripts.HudVote)
local HudStart = require(scripts.HudStart)
local Vote = require(game.ReplicatedStorage.Shared.RoundVote)
local Config = require(game.ReplicatedStorage.Shared.Config)
local Layout = require(game.ReplicatedStorage.Shared.Layout)
local gold = require(scripts.HudKit).GOLD
local inset = game.GuiService:GetGuiInset().Y
local function check(canvas, button, size)
	local top = canvas.AbsolutePosition - viewport.AbsolutePosition
	local garage, daily = canvas.GARAGE, canvas["DAILY GOALS"]
	local scale = canvas.UIScale.Scale
	local board = canvas.LEADERBOARDS
	assert(
		board.AbsolutePosition.X - daily.AbsolutePosition.X - daily.AbsoluteSize.X >= 11 * scale - 1,
		"leaderboard spacing"
	)
	assert(board:FindFirstChildOfClass("TextLabel").TextFits, "leaderboards clipped")
	assert(garage:FindFirstChildOfClass("TextLabel").TextFits, "garage clipped")
	local function gap(a, b)
		return b.AbsolutePosition.Y - a.AbsolutePosition.Y - a.AbsoluteSize.Y
	end
	assert(gap(button, garage) >= 20 * scale - 1, `crowded launch row at {size}`)
	assert(
		daily.AbsolutePosition.X - garage.AbsolutePosition.X - garage.AbsoluteSize.X
			>= 11 * scale - 1,
		"daily spacing"
	)
	assert(not canvas:FindFirstChild("Stock"), "trail picker belongs in Garage")
	local goal = canvas.NextReward
	assert(gap(garage, goal) >= 10 * scale - 1 and goal.TextFits, "crowded career progress")
	local bottom = goal.AbsolutePosition.Y - viewport.AbsolutePosition.Y + goal.AbsoluteSize.Y
	assert(size.Y - bottom >= 12 + 12 * scale - 1, `crowded bottom edge at {size}`)
	assert(top.Y >= inset and bottom <= size.Y, `vertical clipping at {size}`)
	assert(top.X >= 0 and top.X + canvas.AbsoluteSize.X <= size.X, `horizontal clipping at {size}`)
end

local function checkBallot(full, selected, size)
	check(full, full["LET’S GO!"], size)
	local buttons = {}
	for _, button in full:GetChildren() do
		if button:IsA("TextLabel") and button.Visible then
			assert(button.TextFits, `clipped ballot label {button.Text} at {size}`)
		elseif button:IsA("TextButton") and button.Visible then
			local pos, extent = button.AbsolutePosition, button.AbsoluteSize
			assert(
				extent.Y >= 43.5 and extent.X >= 43.5,
				`small {button.Name} at {size} ({extent})`
			)
			local offset = pos - full.AbsolutePosition
			assert(
				offset.X >= -1
					and offset.Y >= -1
					and offset.X + extent.X <= full.AbsoluteSize.X + 1
					and offset.Y + extent.Y <= full.AbsoluteSize.Y + 1,
				`ballot {button.Name} outside canvas at {size}`
			)
			for _, other in buttons do
				local delta = pos - other.AbsolutePosition
				assert(
					delta.Y >= other.AbsoluteSize.Y + 6
						or delta.X >= other.AbsoluteSize.X + 6
						or -delta.Y >= extent.Y + 6
						or -delta.X >= extent.X + 6,
					`ballot {button.Name} crowded by {other.Name} at {size}`
				)
			end
			for _, label in button:GetChildren() do
				if label:IsA("TextLabel") and label.Visible then
					assert(label.TextFits, `clipped ballot button {label.Text} at {size}`)
				end
			end
			table.insert(buttons, button)
		end
	end
	for _, id in Config.VehicleOrder do
		local button = full[id]
		assert(button.Title.Text == Config.Vehicles[id].name, "wrong tank name")
		assert((button.UIStroke.Color == gold) == (id == selected), "wrong tank highlighted")
		assert(
			button.AbsolutePosition.Y + button.AbsoluteSize.Y
				< full["SOLO ASSAULT"].AbsolutePosition.Y
		)
	end
end

local function checkOpening(size, solo)
	local ballot = Vote.new(1, Layout.order, nil, 0, "Neighborhood")
	local draft = HudStart.draft(ballot.suggested, "Balanced", false)
	draft.solo = solo
	draft.soloTank = "Scout"
	draft.options.camera = "Cockpit"
	draft.options.mapId = "Harbor"
	draft.options.difficulty = "Hard"
	local handoffs = 0
	local function openSolo(map)
		handoffs += 1
		assert(solo and map == "Harbor", "Team ballot replaced Solo map")
		assert(draft.soloTank == "Scout" and draft.options.camera == "Cockpit")
		assert(draft.options.difficulty == "Hard")
	end
	local screen = HudVote.build(
		viewport,
		ballot,
		size.Y > size.X,
		openSolo,
		"Balanced",
		1,
		false,
		draft,
		{ deploy = function() end, settings = function() end, onTeam = function() end }
	)
	task.wait()
	local start = viewport.QuickPlay
	Vote.join(ballot, player.UserId, 0)
	screen.update(ballot)
	assert(start.Parent == viewport, "seat confirmation replaced early Play")
	local top = start.AbsolutePosition - viewport.AbsolutePosition
	assert(top.Y >= inset and top.Y + start.AbsoluteSize.Y <= size.Y, "Play outside safe area")
	assert(top.X >= 0 and top.X + start.AbsoluteSize.X <= size.X, "Play too wide")
	assert(not viewport:FindFirstChild("RoundVote"), "full vote built before setup")
	local model = start.Display.Turntable.WorldModel:FindFirstChildOfClass("Model")
	assert(model and model.Name == (if solo then "Scout1" else "Balanced1"), "missing 3D tank")
	assert(start.Difficulty.Visible == solo and start.TeamRules.Visible ~= solo, "wrong mode row")
	local row = if solo then start.Difficulty else start.TeamRules
	for _, label in row:GetDescendants() do
		if label:IsA("TextLabel") then
			assert(label.TextFits, `clipped {label.Text} at {size}`)
		elseif label:IsA("TextButton") then
			assert(
				label.AbsoluteSize.Y >= 43.5,
				`small difficulty at {size} ({label.AbsoluteSize.Y})`
			)
		end
	end
	assert(
		start.CAMERA:FindFirstChild(if solo then "CockpitPreview" else "ClassicPreview", true),
		"wrong camera"
	)
	local buttons, bounds =
		{}, { ModeRow = Rect.new(row.AbsolutePosition, row.AbsolutePosition + row.AbsoluteSize) }
	for _, name in
		{
			"PLAY",
			"MAP",
			"CAMERA",
			"TEAM BATTLE",
			"SOLO ASSAULT",
			"GARAGE",
			"DAILY GOALS",
			"LEADERBOARDS",
			"SETTINGS",
			"NextTank",
			"PreviousTank",
		}
	do
		local button = start[name]
		local pos, extent = button.AbsolutePosition, button.AbsoluteSize
		bounds[name] = Rect.new(pos, pos + extent)
		local minHeight = 43.5
		assert(extent.Y >= minHeight, `small {name} at {size} ({extent.Y})`)
		for _, other in buttons do
			local delta = pos - other.AbsolutePosition
			assert(
				delta.Y >= other.AbsoluteSize.Y + 6
					or delta.X >= other.AbsoluteSize.X + 6
					or -delta.Y >= extent.Y + 6
					or -delta.X >= extent.X + 6,
				`crowded {name} at {size}`
			)
		end
		for _, label in button:GetDescendants() do
			if label:IsA("TextLabel") and label.Visible then
				assert(label.TextFits, `clipped {label.Text} at {size}`)
			end
		end
		table.insert(buttons, button)
	end
	Vote.join(ballot, -2, 3)
	screen.update(ballot)
	screen.tick(4)
	screen.update(ballot)
	assert(handoffs == (if solo then 1 else 0), "lost or repeated Solo handoff")
	task.wait()
	local full = viewport.RoundVote
	assert(not start.Parent and not full["LET’S GO!"].Visible, "still offering solo start")
	assert(full:GetAttribute("Countdown") == "0:11", "shared timer missing")
	checkBallot(full, "Balanced", size)
	for _, group in { ballot.maps, Vote.VIEWS, Config.VehicleOrder } do
		for _, id in group do
			assert(full[id].Interactable and full[id].Selectable, "open vote disabled " .. id)
		end
	end
	-- A public vote selects only the option the player picked.
	Vote.cast(ballot, player.UserId, { id = ballot.id, map = "Harbor" }, 5)
	screen.update(ballot)
	assert(full.Harbor.UIStroke.Color == gold and full.Classic.UIStroke.Color ~= gold)
	Vote.cast(ballot, player.UserId, { id = ballot.id, view = "Cockpit" }, 6)
	screen.update(ballot)
	task.wait()
	assert(full.Harbor.UIStroke.Color == gold and full.Cockpit.UIStroke.Color == gold)
	checkBallot(full, "Balanced", size)
	local storage = game.ReplicatedStorage
	local ready = storage:GetAttribute("WorldReady")
	storage:SetAttribute("WorldReady", false)
	screen.tick(ballot.deadline)
	local waiting = full.BallotHeading.Text
	storage:SetAttribute("WorldReady", ready)
	assert(
		waiting == "PREPARING ARENA" and full:GetAttribute("Countdown") == "",
		"expired vote looks stuck"
	)
	for _, group in { ballot.maps, Vote.VIEWS, Config.VehicleOrder } do
		for _, id in group do
			assert(
				not full[id].Interactable and not full[id].Selectable,
				"closed vote still accepting " .. id
			)
		end
	end
	screen.tick(ballot.deadline + 1)
	assert(
		full.BallotHeading.Text == "STARTING BATTLE" and full.BallotHeading.TextFits,
		"missing launch status"
	)
	full:Destroy()
	if solo then
		HudVote.build(
			viewport,
			ballot,
			size.Y > size.X,
			openSolo,
			"Balanced",
			1,
			true,
			draft,
			{ deploy = function() end, settings = function() end, onTeam = function() end }
		)
		assert(handoffs == 1, "rotation reopened Solo setup after returning to Team")
		viewport.RoundVote:Destroy()
	end
	-- A rematch rebuild (including after rotation) starts with the player's
	-- queued tank even if they have not voted for either shared choice.
	if not solo then
		local nextVote = Vote.new(2, Layout.order, "Village", 30)
		Vote.join(nextVote, player.UserId, 30)
		HudVote.build(
			viewport,
			nextVote,
			size.Y > size.X,
			function() end,
			"Heavy",
			1,
			true,
			draft,
			{ deploy = function() end, settings = function() end, onTeam = function() end }
		)
		task.wait()
		assert(viewport.RoundVote["LET’S GO!"].Visible, "missing lone rematch start")
		checkBallot(viewport.RoundVote, "Heavy", size)
		viewport.RoundVote:Destroy()
	end
	return bounds
end

local function checkSoloReturn(size, teamLive)
	local draft = HudStart.draft("Harbor", "Heavy", false)
	draft.solo = true
	draft.options.camera = "Cockpit"
	draft.options.difficulty = "Hard"
	local link = if teamLive then "Back to Team  ›" else "Join public server  ›"
	local start = HudStart.build(viewport, size.Y > size.X, Layout.order, draft, 1, {
		deploy = function() end,
		settings = function() end,
		teamLink = link,
		teamLive = teamLive,
	}, function() end)
	task.wait()
	assert(start.Display.Turntable.WorldModel:FindFirstChild("Heavy1"), "lost Solo tank")
	assert(start.MAP:FindFirstChild("HarborPreview", true), "lost Solo map")
	assert(start.CAMERA:FindFirstChild("CockpitPreview", true), "lost Solo camera")
	assert(
		start.Difficulty.Visible
			and start.Difficulty.Hard.UIStroke.Color == require(scripts.HudKit).GOLD,
		"lost Solo difficulty"
	)
	local found = false
	for _, label in start["TEAM BATTLE"]:GetDescendants() do
		if label:IsA("TextLabel") and label.Text == link then
			found = label.Visible and label.TextFits
		end
	end
	assert(found, `missing Team link at {size}`)
	local warning = false
	for _, label in start.PLAY:GetChildren() do
		if label:IsA("TextLabel") and string.find(label.Text, "leaves the match") then
			warning = label.Visible and label.TextFits
		end
	end
	assert(warning == teamLive, `incorrect Solo launch warning at {size}`)
	start:Destroy()
end

-- Use a separate picker so the player's active selection stays untouched.
local menus = require(scripts.HudMenus)
local picker = menus.garage(viewport, function() end)
local ok, problem = pcall(function()
	for _, size in
		{
			Vector2.new(1800, 1000),
			Vector2.new(2400, 1300),
			Vector2.new(1440, 900),
			Vector2.new(390, 844),
			Vector2.new(320, 568),
			Vector2.new(375, 667),
			Vector2.new(844, 390),
			Vector2.new(667, 375),
			Vector2.new(568, 320),
		}
	do
		viewport.Size = UDim2.fromOffset(size.X, size.Y)
		picker.open("Scout", 1)
		task.wait()
		local teamBounds = checkOpening(size, false)
		local soloBounds = checkOpening(size, true)
		for name, rect in teamBounds do
			assert(soloBounds[name] == rect, `{name} moves or resizes between modes at {size}`)
		end
		checkSoloReturn(size, false)
		checkSoloReturn(size, true)
		check(viewport.Garage.PickTank, viewport.Garage.PickTank["SELECT TANK"], size)
	end
end)
picker.close()
viewport:Destroy()
assert(ok, problem)
return "Stable hangar controls in both modes, Solo return, shared ballot and Next Tank fit all nine viewports"
