-- The HUD, after the original's egui shell (crates/desktop/src/ui/hud.rs): the score bar
-- and clock at the top, the corner toolbar, the kill feed under it (the kill
-- confirmation: no banners over the field and no hit markers), toasts, the tank panel
-- in the bottom-left corner, the screen-edge glows, Battle Setup, the respawn card, the
-- round's report, name tags and hull bars over tanks and the touch stick. In first person
-- the toolbar's eye shows gold, a hull compass joins the tank panel, the kill feed keeps
-- two lines, the player's own bar hides, and HudCockpit adds the vignette and reticle
-- beneath it all. The parts are built by the Hud* modules beside this one; this module
-- reads the match and the player's tank each frame and lays them out.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Driving = require(Shared.Driving)
local Net = require(Shared.Net)

local Controls = require(script.Parent.Controls)
local FirstPerson = require(script.Parent.FirstPerson)
local HudCockpit = require(script.Parent.HudCockpit)
local HudFeed = require(script.Parent.HudFeed)
local HudKit = require(script.Parent.HudKit)
local HudBattle = require(script.Parent.HudBattle)
local HudMenus = require(script.Parent.HudMenus)
local HudPanel = require(script.Parent.HudPanel)
local HudScore = require(script.Parent.HudScore)
local Sounds = require(script.Parent.Sounds)
local WorldHud = require(script.Parent.WorldHud)

local hex = HudKit.hex
local create = HudKit.create

local player = Players.LocalPlayer
local Hud = {}
Hud.onChooseVehicle = nil :: ((string) -> ())?
Hud.onToggleView = nil :: (() -> ())?

-- The screen edge the HUD keeps clear, the gap where the toolbar stacks under the
-- score bar, and the feed's place under the toolbar (hud.rs).
local EDGE = 16
local STACK_GAP = 8
-- Big screens draw the HUD larger so its type holds its size against the arena
-- (hud.rs `BIG_SCREEN_ZOOMS`): the screen's smallest size for each zoom, largest first.
local BIG_SCREEN_ZOOMS = {
	{ Vector2.new(2400, 1300), 1.5 },
	{ Vector2.new(1800, 1000), 1.2 },
}
-- Screen-edge feedback (feedback.rs, ui/mod.rs): a hit flashes the rim, a critical hull
-- pulses it, and the hull bar's ghost trails a hit.
local HIT_FLASH_SECONDS = 0.6
local CRITICAL_BEAT_SECONDS = 1.6
local HULL_GHOST_DELAY = 0.35
local HULL_GHOST_SECONDS = 0.55
-- The top edge's shade, which keeps the score, buttons and feed legible.
local TOP_SHADE_HEIGHT = 120
-- A death's feed line arrives just before its Hurt; one older than this is not it.
local DEATH_LINE_SECONDS = 1
-- Name tags (hud.rs `name_tags`) and the bars over tanks (presentation/hud.rs).
local TAG_WIDTH = 120
local TAG_TYPE = 14
-- First person's kill feed keeps this many lines (hud.rs `kill_feed`), and the toolbar's
-- first button is its eye.
local COCKPIT_FEED_LINES = 2
local EYE_TOOL = 1
-- The touch zoom keys' radius and the gap between them (touch.rs `ZOOM_RADIUS`,
-- `ZOOM_GAP`).
local ZOOM_RADIUS = 26
local ZOOM_GAP = 8

local gui: ScreenGui
local layer: Frame
local layerScale: UIScale
local edgeHit: Frame
local edgeCritical: Frame
local topShade: Frame
local scoreBar: Frame
local scoreScale: UIScale
local updateScore: (HudScore.ScoreState) -> ()
local toolbar: Frame
local toolbarSize: Vector2
local setToolLit: (number, boolean) -> ()
local feed: HudFeed.Feed
local toast: HudFeed.Toast
local panel: HudPanel.Panel
local panelScale: UIScale
local setup: HudMenus.Setup
local battle: HudBattle.Battle
local respawn: HudMenus.Respawn
local report: HudMenus.Report
local setupScale: UIScale
local respawnScale: UIScale
local reportScale: UIScale
local stickBase: Frame
local stickKnob: Frame
local zoomPair: Frame
type NameplateEntry = {
	board: BillboardGui,
	labels: { { label: TextLabel, opacity: number } },
	fade: number,
}
local nameplates: { [Model]: NameplateEntry } = {}
local lastScreen = Vector2.new(-1, -1)
local lastPanelWidth = -1
local lastReportWidth = -1
local lastReportHeight = -1
local cachedFeedWidth = HudFeed.WIDTH

local chosen = false
local settingsOpen = false
local wanted: string? = nil
local diedAt: number? = nil
local death: HudMenus.Death? = nil
local respawnShown = false
local lastOwnLine: { entry: any, at: number }? = nil
local hitAt: number? = nil
local hullGhost = 1
local hullGhostWait = 0
local lastRankIndex: number? = nil
-- The player's own hull health last frame: a drop plays the hit tick, at most once per
-- HIT_TICK_INTERVAL s (sounds.rs HIT_INTERVAL_MS) when spread pellets land together.
local lastHealth: number? = nil
local lastHitTick = -math.huge
local HIT_TICK_INTERVAL = 0.08
local protectedSince: number? = nil
local longest: { [string]: number } = {}
local reportToken = 0

local function now(): number
	return os.clock()
end

local function scaleOf(frame: GuiObject): UIScale
	local scale = frame:FindFirstChildOfClass("UIScale")
	if not scale then
		scale = create("UIScale", { Parent = frame })
	end
	return scale :: UIScale
end

local function bigScreenZoom(size: Vector2): number
	for _, step in BIG_SCREEN_ZOOMS do
		if size.X >= step[1].X and size.Y >= step[1].Y then
			return step[2]
		end
	end
	return 1
end

local function formatClock(seconds: number): string
	seconds = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

-- The viewer's team: their tank's, else the Roblox team the match seated them on.
local function ownTeam(own: Model?): number?
	local team = own and own:GetAttribute("Team")
	if team then
		return team
	end
	if player.Team then
		for index, info in Config.Teams do
			if string.upper(player.Team.Name) == info.name then
				return index
			end
		end
	end
	return nil
end

local function ownName(): string
	return player.DisplayName
end

local function choose(id: string)
	chosen = true
	wanted = id
	if Hud.onChooseVehicle then
		Hud.onChooseVehicle(id)
	end
end

-- Battle Setup, the battle sheet or Settings covers the battle: first person waits, and
-- the mouse is free for it.
function Hud.menuOpen(): boolean
	return (setup ~= nil and setup.isOpen()) or (battle ~= nil and battle.isOpen()) or settingsOpen
end

local function toggleSetup()
	if not chosen then
		return
	end
	if setup.isOpen() then
		setup.close()
	else
		battle.close()
		setup.open(false, wanted, ownTeam(nil) or 1)
	end
end

-- The battle sheet (the original's pause sheet; a Roblox room never pauses).
local function toggleBattle()
	if not chosen then
		return
	end
	if battle.isOpen() then
		battle.close()
	else
		if setup.isOpen() then
			setup.close()
		end
		battle.open()
	end
end

-- Settings from the toolbar's gear, over the battle: a room never pauses, so nothing
-- resumes when it closes.
local function openSettings()
	if settingsOpen then
		return
	end
	settingsOpen = true
	HudMenus.openSettings(function()
		settingsOpen = false
	end)
end

-- The kill feed --------------------------------------------------------------------

local function onFeed(line)
	local me = ownName()
	local victim = line.victim or ""
	local selfKill = line.killer == nil or line.killer == victim
	local ownDeath = victim == me
	local ownKill = line.killer == me and not selfKill
	local killer = if line.killer == nil then HudFeed.YARD_NAME else line.killer
	HudFeed.add(feed, {
		killer = if line.killer == me then HudFeed.VIEWER_NAME else killer,
		victim = if ownDeath then HudFeed.VIEWER_NAME else victim,
		killerTeam = line.killerTeam,
		victimTeam = line.victimTeam,
		killerBot = line.killerBot == true,
		victimBot = line.victimBot == true,
		weapon = line.weapon,
		ownKill = ownKill,
		ownDeath = ownDeath,
		born = now(),
	})
	if ownDeath then
		lastOwnLine = { entry = line, at = now() }
	end
end

-- Hurt: a hit flashes the screen's rim; a death opens the respawn card, filled from the
-- feed's line for it when that came first.
local function onHurt(event)
	if event.died then
		diedAt = now()
		respawnShown = false
		local line = lastOwnLine
			and now() - lastOwnLine.at < DEATH_LINE_SECONDS
			and lastOwnLine.entry
		local killer = if line then line.killer else event.killer
		death = {
			killer = killer,
			killerTeam = if line then line.killerTeam else nil,
			ownGoal = killer ~= nil and killer == ownName(),
			weapon = if line then line.weapon else nil,
		}
	elseif (event.amount or 0) > 0 then
		hitAt = now()
	end
end

-- A pickup's notice comes with its colour and shows as a toast; one without (a round
-- type run dry) is the ammo notice over the tank panel.
local function onNotice(notice)
	if notice.color then
		HudFeed.show(toast, string.upper(notice.text), "pickup", now())
	else
		panel.notice(notice.text, now())
	end
end

local function onRoundOver(result)
	report.show(result)
	reportToken += 1
	local token = reportToken
	task.delay(Config.Match.intermissionSeconds - 0.5, function()
		if token == reportToken then
			report.hide()
		end
	end)
end

-- Name tags over tanks ----------------------------------------------------------------

-- Names show over other players' tanks only, as the original's name tags do; fill bots
-- and the viewer wear none. The bars under them are WorldHud's (presentation/hud.rs),
-- and a name fades with its tank's bar behind cover.
local function nameplate(model: Model)
	local hull = model.PrimaryPart
	if not hull or nameplates[model] then
		return
	end
	local team = model:GetAttribute("Team") or 1
	local board = create("BillboardGui", {
		Name = "Nameplate",
		Adornee = hull,
		AlwaysOnTop = true,
		Size = UDim2.fromOffset(TAG_WIDTH, 18),
		StudsOffsetWorldSpace = Vector3.new(0, 3.2 * Config.M, 0),
		MaxDistance = 400,
		ResetOnSpawn = false,
		-- Billboards draw from PlayerGui, not from inside a ScreenGui.
		Parent = gui.Parent,
	})
	HudKit.shadowed({
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.fromScale(1, 1),
		FontFace = HudKit.BOLD,
		TextSize = TAG_TYPE,
		TextColor3 = HudKit.mix(HudKit.teamColor(team), HudKit.WHITE, 0.55),
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = model:GetAttribute("DisplayName") or "",
		Parent = board,
	}, 1.5, 0.6)
	local labels: { { label: TextLabel, opacity: number } } = {}
	for _, d in board:GetDescendants() do
		if d:IsA("TextLabel") then
			table.insert(labels, {
				label = d,
				opacity = if d.TextColor3 == HudKit.BLACK then 0.6 else 1,
			})
		end
	end
	nameplates[model] = { board = board, labels = labels, fade = -1 }
end

local function updateNameplates(shown: boolean)
	local folder = workspace:FindFirstChild("Tanks")
	if folder then
		for _, model in folder:GetChildren() do
			if
				model:IsA("Model")
				and not model:GetAttribute("Wreck")
				and not model:GetAttribute("IsBot")
				and model:GetAttribute("OwnerUserId") ~= player.UserId
			then
				nameplate(model)
			end
		end
	end
	for model, entry in nameplates do
		if not model.Parent or model:GetAttribute("Wreck") then
			entry.board:Destroy()
			nameplates[model] = nil
		else
			local _, fade = WorldHud.tagPoint(model)
			local enabled = shown and fade > 0.01
			if entry.board.Enabled ~= enabled then
				entry.board.Enabled = enabled
			end
			if enabled and math.abs(fade - entry.fade) > 0.01 then
				entry.fade = fade
				for _, item in entry.labels do
					item.label.TextTransparency = 1 - item.opacity * fade
				end
			end
		end
	end
end

-- The tank panel's state ------------------------------------------------------------

-- A timed effect's share of the longest time seen since it began, so its ring drains
-- from full whatever the pickup's length (hud.rs `EffectTimers`).
local function timedShare(kind: string, seconds: number): number
	if seconds <= 0 then
		longest[kind] = nil
		return 0
	end
	longest[kind] = math.max(longest[kind] or 0, seconds)
	return math.min(1, seconds / longest[kind])
end

local function whole(seconds: number): number
	return math.max(0, math.ceil(seconds))
end

local function effectsOf(own: Model, rankIndex: number, clock: number): { HudPanel.Effect }
	local effects = {}
	if own:GetAttribute("Protected") then
		protectedSince = protectedSince or clock
		local left = Config.Match.spawnProtection - (clock - (protectedSince :: number))
		table.insert(effects, {
			kind = "spawn",
			name = "SPAWN SHIELD",
			detail = "",
			share = math.clamp(left / Config.Match.spawnProtection, 0, 1),
		})
	else
		protectedSince = nil
	end
	local shieldTime = own:GetAttribute("ShieldTime") or 0
	local shieldShare = timedShare("shield", shieldTime)
	if shieldTime > 0 then
		table.insert(effects, {
			kind = "shield",
			name = "SHIELD",
			detail = string.format(
				"%d HP · %ds",
				whole(own:GetAttribute("Shield") or 0),
				whole(shieldTime)
			),
			share = shieldShare,
		})
	end
	for _, timed in
		{
			{ "Rapid", "rapid", "RAPID" },
			{ "Boost", "boost", "BOOST" },
			{ "Laser", "laser", "LASER DEFENSE" },
		}
	do
		local left = own:GetAttribute(timed[1]) or 0
		local share = timedShare(timed[2], left)
		if left > 0 then
			table.insert(effects, {
				kind = timed[2],
				name = timed[3],
				detail = string.format("%ds", whole(left)),
				share = share,
			})
		end
	end
	local rank = Config.Ranks[rankIndex]
	if rank and rank.repair > 0 then
		table.insert(effects, { kind = "repair", name = "SELF-REPAIR", detail = "", share = 1 })
	end
	return effects
end

local function trailGhost(ratio: number, dt: number)
	if ratio >= hullGhost then
		hullGhost = ratio
		hullGhostWait = 0
		return
	end
	hullGhostWait += dt
	if hullGhostWait > HULL_GHOST_DELAY then
		hullGhost = math.max(ratio, hullGhost - dt / HULL_GHOST_SECONDS)
	end
end

-- Building ----------------------------------------------------------------------------

local function buildTouchStick()
	stickBase = create("Frame", {
		Name = "StickBase",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = hex(0x0a1830),
		BackgroundTransparency = 0.55,
		Size = UDim2.fromOffset(140, 140),
		Visible = false,
		Parent = gui,
	}, { HudKit.round(), HudKit.stroke(hex(0x9fd0ff), 1.5, 0.6) })
	stickKnob = create("Frame", {
		Name = "StickKnob",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromOffset(56, 56),
		Visible = false,
		Parent = gui,
	}, {
		HudKit.round(),
		HudKit.vgradient({ { 0, hex(0x3d659e) }, { 1, hex(0x1f3b66) } }),
		HudKit.stroke(hex(0x8bb9dc), 1.5, 0.4),
	})
end

-- The touch layout's zoom pair (ui/touch.rs `zoom_key`): round navy keys, + over −, in
-- the bottom-right corner, where the original stands them over its fire stick.
local function buildZoomPair()
	zoomPair = create("Frame", {
		Name = "ZoomPair",
		AnchorPoint = Vector2.new(1, 1),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(2 * ZOOM_RADIUS, 4 * ZOOM_RADIUS + ZOOM_GAP),
		Visible = false,
		Parent = layer,
	})
	for index, key in { { label = "+", step = -1 }, { label = "−", step = 1 } } do
		local top = (index - 1) * (2 * ZOOM_RADIUS + ZOOM_GAP)
		create("Frame", {
			BackgroundColor3 = HudKit.BLACK,
			BackgroundTransparency = 0.7,
			Position = UDim2.fromOffset(0, top + 5),
			Size = UDim2.fromOffset(2 * ZOOM_RADIUS, 2 * ZOOM_RADIUS),
			Parent = zoomPair,
		}, { HudKit.round() })
		local face = create("Frame", {
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromOffset(0, top),
			Size = UDim2.fromOffset(2 * ZOOM_RADIUS, 2 * ZOOM_RADIUS),
			Parent = zoomPair,
		}, {
			HudKit.round(),
			HudKit.vgradient({ { 0, hex(0x183460) }, { 1, hex(0x0b1a33) } }),
			HudKit.stroke(hex(0xbfe2ff), 2, 0.7),
		})
		HudKit.label({
			Size = UDim2.fromScale(1, 1),
			TextSize = 24,
			TextColor3 = hex(0xe9f2fb),
			Text = key.label,
			Parent = face,
		})
		local button = create("TextButton", {
			Name = if key.step < 0 then "Zoom in" else "Zoom out",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Text = "",
			Parent = face,
		})
		button.Activated:Connect(function()
			if Controls.onZoom then
				Controls.onZoom(key.step)
			end
		end)
	end
end

function Hud.init()
	-- First person's vignette and reticle sit under the HUD, in a screen of their own.
	HudCockpit.init(player:WaitForChild("PlayerGui"))
	gui = create("ScreenGui", {
		Name = "SloppyTanksHud",
		DisplayOrder = 1,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	-- The edge glows and the top shade cover the whole screen, under the HUD.
	edgeCritical = HudKit.edgeGlow(gui, hex(0xd01025), hex(0x8a0014), 0.2)
	edgeHit = HudKit.edgeGlow(gui, hex(0xff1f3d), hex(0xb00020), 0.14)
	-- White under its gradient, whose colour multiplies the frame's.
	topShade = create("Frame", {
		Name = "TopShade",
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.new(1, 0, 0, TOP_SHADE_HEIGHT),
		Parent = gui,
	}, {
		HudKit.vgradient({ { 0, hex(0x030a18) } }, { { 0, 0.45 }, { 0.55, 0.15 }, { 1, 0 } }),
	})
	-- Everything else sits on one layer in the original's CSS pixels, scaled by the
	-- big-screen zoom.
	layer = create("Frame", {
		Name = "Layer",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = gui,
	})
	layerScale = create("UIScale", { Parent = layer })

	scoreBar, updateScore = HudScore.build(layer)
	scoreScale = scaleOf(scoreBar)
	-- The corner toolbar (hud.rs `toolbar`): first person, pause and Settings. The
	-- original's fullscreen button is Roblox's own, in its menu.
	toolbar, toolbarSize, setToolLit = HudScore.toolbar(layer, {
		{
			icon = "eye",
			tip = "First-person view (V)",
			action = function()
				if Hud.onToggleView then
					Hud.onToggleView()
				end
			end,
		},
		{
			icon = "pause",
			tip = "Battle sheet (P)",
			action = function()
				toggleBattle()
			end,
		},
		{ icon = "gear", tip = "Settings", action = openSettings },
	})
	feed = HudFeed.build(layer)
	toast = HudFeed.toast(layer)
	panel = HudPanel.build(layer)
	panelScale = scaleOf(panel.frame)
	respawn = HudMenus.respawn(layer, function(id: string)
		choose(id)
	end)
	report = HudMenus.report(layer)
	setup = HudMenus.setup(layer, choose)
	setupScale = scaleOf(setup.frame)
	respawnScale = scaleOf(respawn.frame)
	reportScale = scaleOf(report.frame)
	battle = HudBattle.build(layer, {
		endBattle = function()
			setup.open(false, wanted, ownTeam(nil) or 1)
		end,
		-- The sheet steps aside for Settings, which still cover the battle.
		settings = function(onClosed)
			settingsOpen = true
			HudMenus.openSettings(function()
				settingsOpen = false
				onClosed()
			end)
		end,
	})
	buildTouchStick()
	buildZoomPair()

	setup.open(true, nil, ownTeam(nil) or 1)
	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and input.KeyCode == Enum.KeyCode.T then
			toggleSetup()
		elseif not processed and input.KeyCode == Enum.KeyCode.P then
			toggleBattle()
		end
	end)

	Net.remote("Feed").OnClientEvent:Connect(onFeed)
	Net.remote("Notice").OnClientEvent:Connect(onNotice)
	Net.remote("Hurt").OnClientEvent:Connect(onHurt)
	Net.remote("RoundOver").OnClientEvent:Connect(onRoundOver)
end

-- Layout --------------------------------------------------------------------------------

-- Places the score bar, toolbar and feed (hud.rs `hud`): the score bar shrinks to the
-- screen's width; where the toolbar would cover it, the toolbar and the feed move
-- under it.
local function layout(width: number, height: number)
	local fit = math.min(1, (width - 2 * EDGE) / HudScore.SIZE.X)
	scoreScale.Scale = fit
	local scoreRight = width / 2 + HudScore.SIZE.X * fit / 2
	local scoreBottom = HudScore.SIZE.Y * fit
	local stacked = scoreRight + STACK_GAP > width - (EDGE + toolbarSize.X)
	local toolbarTop = if stacked then scoreBottom + STACK_GAP else HudScore.TOOLBAR_TOP
	toolbar.Position = UDim2.new(1, -EDGE, 0, toolbarTop)

	local feedWidth = math.min(HudFeed.WIDTH, HudFeed.WIDTH_SHARE * width)
	local underScore = scoreRight + STACK_GAP > width - (EDGE + feedWidth)
	local feedTop = if stacked
		then toolbarTop + toolbarSize.Y + STACK_GAP
		elseif underScore then math.max(HudFeed.TOP, scoreBottom + STACK_GAP)
		else HudFeed.TOP
	feed.frame.Position = UDim2.new(1, -EDGE, 0, feedTop)

	panel.frame.Position = UDim2.new(0, EDGE, 1, -EDGE)
	zoomPair.Position = UDim2.new(1, -EDGE, 1, -EDGE)
	-- Its width grows by the compass in first person.
	panelScale.Scale = math.min(1, (width - 2 * EDGE) / panel.frame.Size.X.Offset)

	setupScale.Scale = math.min(
		1,
		(width - 2 * EDGE) / HudMenus.SETUP_SIZE.X,
		(height - 2 * EDGE) / HudMenus.SETUP_SIZE.Y
	)
	respawnScale.Scale = math.min(
		1,
		(width - 2 * EDGE) / HudMenus.RESPAWN_WIDTH,
		(height - HudMenus.RESPAWN_BOTTOM - HudMenus.RESPAWN_TOP_ROOM) / HudMenus.RESPAWN_HEIGHT
	)
	reportScale.Scale = math.min(
		1,
		(width - 2 * EDGE) / report.frame.Size.X.Offset,
		(height - 2 * EDGE) / report.frame.Size.Y.Offset
	)
	return feedWidth
end

-- Each frame ----------------------------------------------------------------------------

function Hud.update(own: Model?, dt: number)
	local clock = now()
	local screen = gui.AbsoluteSize
	local panelW = panel.frame.Size.X.Offset
	local reportW = report.frame.Size.X.Offset
	local reportH = report.frame.Size.Y.Offset
	if
		screen ~= lastScreen
		or panelW ~= lastPanelWidth
		or reportW ~= lastReportWidth
		or reportH ~= lastReportHeight
	then
		lastScreen = screen
		lastPanelWidth = panelW
		lastReportWidth = reportW
		lastReportHeight = reportH
		local zoom = bigScreenZoom(screen)
		layerScale.Scale = zoom
		layer.Size = UDim2.fromOffset(screen.X / zoom, screen.Y / zoom)
		cachedFeedWidth = layout(screen.X / zoom, screen.Y / zoom)
	end
	local feedWidth = cachedFeedWidth

	local match = ReplicatedStorage:FindFirstChild("Match")
	local playing = match == nil or match:GetAttribute("Phase") == "playing"
	local alive = own ~= nil and own.Parent ~= nil and not own:GetAttribute("Wreck")
	local team = ownTeam(if alive then own else nil)
	-- The battle's HUD shows only over the battle itself (ui/mod.rs `draw`): Battle
	-- Setup, the battle sheet (the original's pause), Settings and the round's report
	-- each stand alone, with no score bar, kill feed, toolbar or tank panel under them.
	-- The respawn card is part of the HUD.
	local hudShown = playing and not Hud.menuOpen() and not report.frame.Visible
	if topShade.Visible ~= hudShown then
		topShade.Visible = hudShown
		scoreBar.Visible = hudShown
		feed.frame.Visible = hudShown
		toolbar.Visible = hudShown
	end

	if hudShown and match then
		local overtime = match:GetAttribute("Overtime") == true
		updateScore({
			scores = { match:GetAttribute("Score1") or 0, match:GetAttribute("Score2") or 0 },
			limit = match:GetAttribute("ScoreLimit") or Config.Match.scoreLimit,
			clock = if overtime
				then "NEXT KILL"
				else formatClock(match:GetAttribute("TimeLeft") or 0),
			overtime = overtime,
			yourTeam = team,
		})
	end
	-- First person's cockpit shows from the start of the flight into the turret; its
	-- vignette is the HUD's too.
	local cockpit = playing and FirstPerson.seatWanted
	setToolLit(EYE_TOOL, cockpit)
	HudCockpit.update(cockpit and hudShown, dt)

	if hudShown then
		HudFeed.update(feed, clock, feedWidth, if cockpit then COCKPIT_FEED_LINES else nil)
	end
	if not playing then
		toast.untilTime = 0
	end
	HudFeed.updateToast(toast, clock)
	if not hudShown then
		toast.band.Visible = false
	end

	-- The tank panel, while the tank lives.
	panel.frame.Visible = alive and chosen and hudShown
	if alive and own then
		diedAt = nil
		death = nil
		local health = own:GetAttribute("Health") or 0
		local maxHealth = math.max(1, own:GetAttribute("MaxHealth") or 1)
		trailGhost(math.clamp(health / maxHealth, 0, 1), dt)
		local rankIndex = own:GetAttribute("RankIndex") or 1
		local rankName = own:GetAttribute("Rank") or "Rookie"
		if lastRankIndex and rankIndex > lastRankIndex then
			HudFeed.show(toast, "PROMOTED TO " .. string.upper(rankName), "promotion", clock)
			Sounds.play("promotion")
		end
		if lastHealth and health < lastHealth and clock - lastHitTick >= HIT_TICK_INTERVAL then
			lastHitTick = clock
			Sounds.play("hit")
		end
		lastHealth = health
		lastRankIndex = rankIndex
		local vehicle = own:GetAttribute("Vehicle")
		wanted = wanted or vehicle
		local stats = Config.Vehicles[vehicle or ""]
		local ammo = {}
		for _, weapon in Config.AmmoOrder do
			if weapon ~= "Standard" then
				ammo[weapon] = own:GetAttribute("Ammo_" .. weapon) or 0
			end
		end
		panel.update({
			vehicle = if stats then stats.name else "",
			rank = rankName,
			rankIndex = rankIndex,
			hp = health,
			maxHp = maxHealth,
			ghost = hullGhost,
			team = team,
			selected = own:GetAttribute("Selected") or "Standard",
			ammo = ammo,
			mineCooldown = own:GetAttribute("MineCooldown") or 0,
			effects = effectsOf(own, rankIndex, clock),
			playing = playing,
			now = clock,
			compass = if cockpit and own.PrimaryPart
				then FirstPerson.screenAngle(Driving.headingOf(own.PrimaryPart.CFrame))
				else nil,
		})
	else
		hullGhost = 1
		hullGhostWait = 0
		protectedSince = nil
		table.clear(longest)
	end

	-- The screen's rim: a slow red pulse while the hull is critical, a flash on a hit.
	local ratio = if alive and own
		then (own:GetAttribute("Health") or 0) / math.max(1, own:GetAttribute("MaxHealth") or 1)
		else 1
	if hudShown and alive and ratio < HudPanel.CRITICAL_HULL then
		local beat = 0.5 - 0.5 * math.cos(clock / CRITICAL_BEAT_SECONDS * 2 * math.pi)
		HudKit.setEdgeGlow(edgeCritical, 0.45 + 0.55 * beat)
	else
		HudKit.setEdgeGlow(edgeCritical, 0)
	end
	local hitAge = if hitAt then clock - hitAt else math.huge
	HudKit.setEdgeGlow(edgeHit, if hudShown then 1 - hitAge / HIT_FLASH_SECONDS else 0)

	-- The respawn card while dead: the killer, the countdown and the next tank.
	if diedAt and chosen and hudShown then
		local nextTank = wanted or Config.VehicleOrder[1]
		if not respawnShown then
			respawn.show(death or { ownGoal = false }, nextTank, team or 1)
			respawnShown = true
		end
		respawn.update(clock, Config.Match.respawnSeconds - (clock - diedAt), nextTank)
	elseif respawnShown then
		respawn.hide()
		respawnShown = false
	end

	-- The touch stick, in the screen's pixels below the top bar's inset.
	-- The touch layout's zoom pair: first person sits in the turret and has no zoom.
	zoomPair.Visible = hudShown and Controls.touchEnabled() and not cockpit
	local stick = Controls.stick
	stickBase.Visible = stick ~= nil
	stickKnob.Visible = stick ~= nil
	if stick then
		local inset = GuiService:GetGuiInset()
		stickBase.Position = UDim2.fromOffset(stick.center.X, stick.center.Y + inset.Y)
		stickKnob.Position = UDim2.fromOffset(stick.knob.X, stick.knob.Y + inset.Y)
	end

	updateNameplates(hudShown)
end

return Hud
