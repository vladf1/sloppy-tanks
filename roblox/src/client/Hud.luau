-- Team battles enter straight from the server's round cycle. Only a private
-- Solo Assault uses the original pause and replay flow.
local HttpService = game:GetService("HttpService")
local UI = require(script.Parent.RoundUI)
local Coach = require(script.Parent.HudCoach)
local HudPodium = require(script.Parent.HudPodium)
local HudCareer = require(script.Parent.HudCareer)
local HudVote = require(script.Parent.HudVote)
local OpeningAssets = require(script.Parent.OpeningAssets)
local HudTransfer = require(script.Parent.HudTransfer)
local HudStart = require(script.Parent.HudStart)
local HudSettings = require(script.Parent.HudSettings)
local HudReport = require(script.Parent.HudReport)
local LoadingView = require(
	game:GetService("ReplicatedFirst"):WaitForChild("SloppyTanks"):WaitForChild("LoadingView")
)
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Arcade = require(Shared.Arcade)
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local Driving = require(Shared.Driving)
local Net = require(Shared.Net)
local SoundPlanner = require(Shared.SoundPlanner)
local TouchInput = require(Shared.TouchInput)

local Controls = require(script.Parent.Controls)
local FirstPerson = require(script.Parent.FirstPerson)
local HudCockpit = require(script.Parent.HudCockpit)
local HudDamage = require(script.Parent.HudDamage)
local HudFeed = require(script.Parent.HudFeed)
local HudGamepad = require(script.Parent.HudGamepad)
local HudKit = require(script.Parent.HudKit)
local HudBattle = require(script.Parent.HudBattle)
local HudMenus = require(script.Parent.HudMenus)
local HudPanel = require(script.Parent.HudPanel)
local HudScore = require(script.Parent.HudScore)
local HudTouch = require(script.Parent.HudTouch)
local Sounds = require(script.Parent.Sounds)

local hex = HudKit.hex
local create = HudKit.create

local player = Players.LocalPlayer
local Hud = {}
local command = Net.remote("Command")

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
local HIT_FLASH_SECONDS = require(Shared.GameData).feedback.hitFlashSeconds
local CRITICAL_BEAT_SECONDS = 1.6
local HULL_GHOST_DELAY = 0.35
local HULL_GHOST_SECONDS = 0.55
-- The top edge's shade, which keeps the score, buttons and feed legible.
local TOP_SHADE_HEIGHT = 120
-- A death's feed line arrives just before its Hurt; one older than this is not it.
local DEATH_LINE_SECONDS = 1
-- First person leaves more space for the view.
local COCKPIT_FEED_LINES = 2
-- The touch zoom keys' radius and the gap between them (touch.rs `ZOOM_RADIUS`,
-- `ZOOM_GAP`).
local ZOOM_RADIUS = 26
local ZOOM_GAP = 8

local gui: ScreenGui
local layer: Frame
local layerScale: UIScale
local edgeHit: Frame
local damage: HudDamage.View
local edgeCritical: Frame
local topShade: Frame
local scoreBar: Frame
local scoreScale: UIScale
local updateScore: (HudScore.ScoreState) -> ()
local toolbar: Frame
local toolbarSize: Vector2
local feed: HudFeed.Feed
local toast: HudFeed.Toast
local panel: HudPanel.Panel
local tabletPanel: HudPanel.Panel? = nil
local desktopPanel: HudPanel.Panel
local panelScale: UIScale
local garage
local settings
local rounds: Frame
local soloMenu: Frame? = nil
local lastPhase: string?
local coaching = false
local lastVote: string?
local lastResults: string?
local celebrated = false
local lastLayout: string?
local vote
local expandedVote = false
local draft: HudStart.Draft? = nil
-- Team votes expire with their round. The player's private setup outlives
-- the ballot, even after switching back to Team or a failed transfer.
local publicSoloDraft: HudStart.Draft? = nil
local battle: HudBattle.Battle
local respawn: HudMenus.Respawn
local report: HudReport.Report
local reportScale: UIScale
local touch: HudTouch.View?
local lastTouch = false
local phone = false
local phoneScore: Frame
local updatePhoneScore: (HudScore.ScoreState) -> ()
local phoneTools: Frame
local zoomFaces = {}
local zoomPair: Frame
local lastScreen = Vector2.new(-1, -1)
local lastPanelWidth = -1
local panelSpan: number? = nil
local lastReportWidth = -1
local lastReportHeight = -1
local cachedFeedWidth = HudFeed.WIDTH

local chosen = false
local solo: HudStart.Options? = nil
local waiting = nil
local focused = true
local soloLaunch: ("loading" | "interrupted" | "ready" | "paused")? = nil
local PAUSE_ACK_SECONDS = 0.5
local previewOpening = false
local settingsOpen = false
local wanted: string? = nil
local suggestedMap = ""
local diedAt: number? = nil
local destroyedHull: Model? = nil
local death: HudMenus.Death? = nil
local respawnShown = false
local lastOwnLine: { entry: any, at: number }? = nil
local hitAt: number? = nil
local hullGhost = 1
local hullGhostWait = 0
local lastRankIndex: number? = nil
local protectedSince: number? = nil
local longest: { [string]: number } = {}
local NO_EFFECTS: { HudPanel.Effect } = {}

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

-- Several panels can change together. Select once, after the new buttons
-- have been parented and any career panel has restored its own selection.
local focusPending = false
local usingPad = false
local function focusMenu()
	local active = UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
	if focusPending or not (usingPad or active) then
		return
	end
	focusPending = true
	task.defer(function()
		focusPending = false
		usingPad = UserInputService.PreferredInput == Enum.PreferredInput.Gamepad
		HudGamepad.focus(gui, wanted or Config.VehicleOrder[1], suggestedMap, waiting ~= nil)
	end)
end

local function choose(id: string)
	wanted = id
	command:FireServer({ kind = "vehicle", vehicle = id })
end

local function deploy(id: string, options: HudStart.Options?)
	if waiting then
		return
	end
	waiting = HudTransfer.show(id, options, solo ~= nil)
	focusMenu()
	if game.PlaceId == 0 and options then
		while not ReplicatedStorage:GetAttribute("WorldReady") do
			ReplicatedStorage:GetAttributeChangedSignal("WorldReady"):Wait()
		end
	end
	command:FireServer({
		kind = "deploy",
		vehicle = id,
		solo = options ~= nil,
		mapId = options and options.mapId,
		difficulty = options and options.difficulty,
		camera = options and options.camera,
	})
end

-- Settings opened directly from the toolbar pause a Solo run too.
local function openSettings()
	if settingsOpen then
		return
	end
	settingsOpen = true
	local previousLayer = layer.ZIndex
	layer.ZIndex = (soloMenu or rounds).ZIndex + 1
	if solo and chosen then
		command:FireServer({ kind = "pauseSolo", paused = true })
	end
	settings.open(function()
		settingsOpen = false
		layer.ZIndex = previousLayer
		if solo and chosen then
			command:FireServer({ kind = "pauseSolo", paused = false })
		end
	end)
end

local function closeSoloMenu()
	if soloMenu then
		soloMenu:Destroy()
		soloMenu = nil
		focusMenu()
	end
end

-- A finished Solo run stays in its private server. Replays can start
-- here immediately. Only Team Battle needs to return to matchmaking.
local function openSolo(map: string)
	if soloMenu then
		return
	end
	local returning = solo ~= nil
	local draftSolo = if not returning and publicSoloDraft
		then publicSoloDraft
		else HudStart.draft(map, wanted or "Balanced", phone)
	draftSolo.solo = true
	if solo then
		draftSolo.options = table.clone(solo)
	else
		publicSoloDraft = draftSolo
	end
	local host = create("Frame", {
		Name = "SoloHangar",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = HudKit.INK_1,
		Active = true,
		Parent = gui,
	})
	soloMenu = host
	local lastMenuLayout
	local function layoutMenu()
		local layout = HudStart.layout(host.AbsoluteSize)
		if lastMenuLayout == layout or not host.Parent then
			return
		end
		lastMenuLayout = layout
		local restore = HudCareer.restorePanel(host)
		host:ClearAllChildren()
		local owner = HudStart.build(host, layout == "portrait", Layout.order, draftSolo, 1, {
			settings = openSettings,
			deploy = deploy,
			teamLink = if returning then "Join public server  ›" else "Back to Team  ›",
			teamLive = not returning,
		}, function()
			if returning then
				deploy("Balanced", nil)
			else
				closeSoloMenu()
			end
		end)
		if restore then
			restore(owner, 1)
		end
		focusMenu()
	end
	host:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutMenu)
	layoutMenu()
end

local function pauseSolo(value: boolean)
	-- Opening the sheet after a launch interruption must not pause twice.
	if value and soloLaunch == "paused" then
		return
	end
	command:FireServer({ kind = "pauseSolo", paused = value })
end

local function finishSoloLaunch(match: Instance)
	-- Deployment and replicated state can arrive in either order. The
	-- battle sheet reads Solo to choose its buttons and Resume behavior.
	if waiting or not match:GetAttribute("Solo") or match:GetAttribute("Phase") ~= "playing" then
		return
	end
	if soloLaunch == "paused" then
		battle.open()
		-- A burst of menu commands can spend the server's last token on
		-- readySolo. Retry once only if this run is still behind Resume.
		if not match:GetAttribute("Paused") then
			local run = solo
			task.delay(PAUSE_ACK_SECONDS, function()
				if
					solo == run
					and chosen
					and battle.isOpen()
					and not match:GetAttribute("Paused")
				then
					pauseSolo(true)
				end
			end)
		end
	end
	soloLaunch = nil
end

-- A round number keeps the previous arena from satisfying a replay's wait.
local function deployment(status, result, plan, damageParts)
	if status ~= "preparing" and status ~= "started" and status ~= "error" then
		return
	end
	-- Release the initial screen on the server's reply, including the hand-off
	-- to a private Solo server's own preparation screen.
	if not LoadingView.arrival then
		LoadingView.arrival = status
		if status == "started" and not result.solo then
			-- A player may already be browsing Solo options when the seat
			-- acknowledgement arrives. Keep the active selection intact.
			chosen = true
			wanted = wanted or result.vehicle
			return
		end
	end
	if status == "preparing" then
		soloLaunch = if focused and not GuiService.MenuIsOpen then "loading" else "interrupted"
		waiting = waiting or HudTransfer.show(plan.vehicle, plan)
		local view = waiting
		view.say("Building the battlefield", "SOLO ASSAULT")
		view.advance(0.5)
		while waiting == view do
			local arena = workspace:FindFirstChild("Arena")
			if
				arena
				and arena:GetAttribute("SoloRound") == result
				and arena:GetAttribute("Dressed")
			then
				local function cancelled()
					return waiting ~= view
						or not arena.Parent
						or view.abandoning()
						or arena:GetAttribute("SoloRound") ~= result
				end
				if
					not OpeningAssets.waitForSoloField(
						view,
						cancelled,
						arena,
						plan.vehicle,
						damageParts
					)
				then
					return
				end
				view.say("Joining battle", "ARENA READY")
				view.advance(0.9)
				command:FireServer({ kind = "readySolo", round = result })
				local interrupted = soloLaunch == "interrupted"
				soloLaunch = "ready"
				if interrupted then
					Hud.interrupt()
				end
				break
			end
			task.wait(0.05)
		end
		return
	end
	if status == "error" or not result.solo then
		soloLaunch = nil
	end
	if waiting then
		local view = waiting
		waiting = nil
		focusMenu()
		task.spawn(view.close)
	end
	if status == "error" then
		if solo and not soloMenu then
			openSolo(solo.mapId)
		end
		local host = soloMenu or rounds
		local owner = host:FindFirstChild("QuickPlay") or host:FindFirstChild("RoundVote")
		if owner then
			local previous = owner:FindFirstChild("LaunchError")
			if previous then
				previous:Destroy()
			end
			local message
			message = UI.action(
				owner,
				tostring(result) .. "    ×",
				0,
				0,
				owner.Size.X.Offset,
				72,
				false,
				function()
					message:Destroy()
				end
			)
			message.Name = "LaunchError"
			game:GetService("Debris"):AddItem(message, 6)
		end
		return
	end
	closeSoloMenu()
	garage.close()
	rounds.Visible = false
	rounds:ClearAllChildren()
	report.hide()
	chosen = true
	wanted = result.vehicle
	solo = if result.solo
		then {
			mapId = result.mapId,
			difficulty = result.difficulty,
			camera = result.camera or "Classic",
		}
		else nil
	if solo then
		Coach.startSolo(ReplicatedStorage.Match, solo.mapId, solo.difficulty)
		finishSoloLaunch(ReplicatedStorage.Match)
	end
	diedAt, death, hitAt, destroyedHull = nil, nil, nil, nil
end

-- The report also releases held input, even if its remote arrives before the
-- replicated match phase changes. Nothing held should carry into the next round.
function Hud.menuOpen(): boolean
	return waiting ~= nil
		or soloLaunch == "paused"
		or soloMenu ~= nil
		or (rounds ~= nil and rounds.Visible)
		or (garage ~= nil and garage.isOpen())
		or (battle ~= nil and battle.isOpen())
		or (report ~= nil and report.frame.Visible)
		or settingsOpen
end

local function toggleGarage()
	if not chosen or soloMenu or solo or report.frame.Visible or rounds.Visible or settingsOpen then
		return
	end
	if garage.isOpen() then
		garage.close()
	else
		battle.close()
		garage.open(wanted, ownTeam(nil) or 1)
	end
end

-- Only a private Solo run can pause under the battle sheet.
local function toggleBattle()
	if
		soloLaunch
		or not chosen
		or soloMenu
		or report.frame.Visible
		or settingsOpen
		or rounds.Visible
	then
		return
	end
	if battle.isOpen() then
		battle.close()
	else
		if garage.isOpen() then
			garage.close()
		end
		battle.open()
	end
end

-- System menus and app switching can both interrupt the same run. Keep
-- the sheet up until Resume, and never toggle an existing pause off.
function Hud.interrupt()
	if soloLaunch == "loading" then
		soloLaunch = "interrupted"
		return
	elseif soloLaunch == "ready" then
		-- The same ordered remote delivers readySolo first. Don't wait for
		-- the round trip with the one life running behind the system menu.
		pauseSolo(true)
		soloLaunch = "paused"
		return
	end
	if not solo or not chosen or Hud.menuOpen() then
		return
	end
	local match = ReplicatedStorage:FindFirstChild("Match")
	if match and match:GetAttribute("Solo") and match:GetAttribute("Phase") == "playing" then
		battle.open()
	end
end

local function bindInterruptions()
	GuiService.MenuOpened:Connect(Hud.interrupt)
	UserInputService.WindowFocusReleased:Connect(function()
		focused = false
		Hud.interrupt()
	end)
	UserInputService.WindowFocused:Connect(function()
		focused = true
	end)
end

-- The kill feed --------------------------------------------------------------------

local function onFeed(line)
	local victim = line.victim or ""
	local ownDeath = line.victimId == player.UserId
	local ownKill = line.killerId == player.UserId and line.multi > 0
	local note
	if ownKill then
		if coaching and line.firstKO then
			Coach.firstKO(now())
		end
		if coaching and line.ace then
			Coach.ace(line.ace)
		end
		note = Arcade.feedNote(line.multi, line.streak, line.firstKO == true, line.feats)
		local cue, pitch = SoundPlanner.knockout(line.multi, line.streak, line.firstKO == true)
		Sounds.play(cue, nil, nil, pitch)
	elseif coaching and line.marked and line.killerTeam ~= ownTeam(nil) then
		Coach.enemyMarked()
	end
	local killer = if line.killer == nil then HudFeed.YARD_NAME else line.killer
	if not phone or ownKill then
		HudFeed.add(feed, {
			killer = if line.killerId == player.UserId then HudFeed.VIEWER_NAME else killer,
			victim = if ownDeath then HudFeed.VIEWER_NAME else victim,
			killerTeam = line.killerTeam,
			victimTeam = line.victimTeam,
			killerBot = line.killerBot == true,
			victimBot = line.victimBot == true,
			weapon = line.weapon,
			ownKill = ownKill,
			note = note,
			ownDeath = ownDeath,
			born = now(),
		})
	end
	if ownDeath then
		lastOwnLine = { entry = line, at = now() }
	end
end

local AMMO_HINT = { text = "COLLECT AN AMMO CRATE" }

-- Hurt: a hit flashes the screen's rim; a death opens the respawn card, filled from the
-- feed's line for it when that came first.
local function onHurt(event)
	if event.died then
		-- Hurt can beat replication of Wreck. The same hull is never a respawn.
		destroyedHull = event.model
		Coach.clearPickup()
		if toast.text.Text == AMMO_HINT.text then
			toast.untilTime = 0
		end
		diedAt = now()
		respawnShown = false
		local line = lastOwnLine
			and now() - lastOwnLine.at < DEATH_LINE_SECONDS
			and lastOwnLine.entry
		local killer = if line then line.killer else event.killer
		death = {
			killer = killer,
			killerTeam = if line then line.killerTeam else nil,
			ownGoal = if line then line.killerId == player.UserId else event.ownGoal == true,
			weapon = if line then line.weapon else nil,
		}
	elseif (event.amount or 0) > 0 then
		hitAt = now()
		if event.toSource then
			damage.hit(event.toSource, hitAt)
		end
	end
end

-- A pickup's notice comes with its colour and shows as a toast; one without (a round
-- type run dry) is the ammo notice over the tank panel.
local function onNotice(notice)
	if notice.daily then
		if coaching then
			Coach.daily(notice.day, notice.daily, notice.value)
		end
		return
	end
	if notice.pickup then
		-- The burst is public, but only the collecting driver gets this notice.
		Sounds.play("pickup")
		Coach.pickup(notice.pickup, now())
	elseif not notice.color then
		Sounds.play("ammoEmpty")
	end
	if notice.color or phone then
		-- Keep the seconds suffix on timed power-ups in the same case as the panel.
		local pickup = notice.pickup and Config.Pickups[notice.pickup]
		local text = if pickup and pickup.duration > 0
			then notice.text
			else string.upper(notice.text)
		HudFeed.show(toast, text, "pickup", now())
	else
		panel.notice(notice.text, now())
	end
end

-- A phone's lone ammo key has no other slot to show how to restock.
-- Leave pickups and promotions alone. The toast also limits repeat taps.
local function onEmptyAmmo()
	if not phone or not chosen or not coaching or diedAt then
		return
	end
	if not focused or GuiService.MenuIsOpen or Hud.menuOpen() then
		return
	end
	if now() >= toast.untilTime then
		onNotice(AMMO_HINT)
	end
end

local function onRoundOver(result)
	soloLaunch = nil
	battle.close()
	chosen = false
	-- Solo seats the driver on team 1. Play on receipt so rotating the phone never repeats it.
	if result.solo and not result.endedEarly and result.winner == 1 then
		Sounds.play("victoryBass")
		Sounds.play("victory")
	end
	report.show(result, function()
		deploy(wanted or "Balanced", solo)
	end, function()
		openSolo(result.mapId)
	end)
end

-- A lone Team player chose a different map. Its assets can start loading
-- during replication. A timed vote or a second driver never waits on this.
local lastTeamLaunch: number? = nil
local function prepareTeam(match: Instance)
	local arena = workspace:FindFirstChild("Arena")
	local id = arena and arena:GetAttribute("TeamLaunch")
	if not arena or not id or id == lastTeamLaunch then
		return
	end
	lastTeamLaunch = id
	task.spawn(function()
		local screen = LoadingView.show("PreparingField")
		local proceed = OpeningAssets.waitForField(screen, function()
			return not arena.Parent or match:GetAttribute("Phase") ~= "loading"
		end, arena)
		if proceed then
			command:FireServer({ kind = "readyTeam", id = id })
		end
		screen.close()
	end)
end

local function updateRounds(match: Instance)
	local phase = match:GetAttribute("Phase")
	local layout = HudStart.layout(rounds.AbsoluteSize)
	local tall = layout == "portrait"
	local restoreOwner, restore
	if phase ~= lastPhase or lastLayout ~= layout then
		if phase ~= lastPhase then
			celebrated = false
			-- A slow client can skip straight from the opening hangar
			-- to gameplay. Never discard a Solo setup with the Team vote.
			if draft and draft.solo and rounds:FindFirstChild("QuickPlay") then
				openSolo(draft.options.mapId)
			end
			draft = nil
			if lastPhase ~= nil then
				if not soloMenu then
					settings.close()
				end
				battle.close()
				garage.close()
			end
			diedAt, death, hitAt, destroyedHull = nil, nil, nil, nil
			lastOwnLine, lastRankIndex = nil, nil
		end
		-- Keep browsing on rotation, but never cover a new timed ballot
		-- with a preview from the previous untimed Play screen.
		expandedVote = phase == lastPhase and rounds:FindFirstChild("RoundVote") ~= nil
		if phase == "voting" and phase == lastPhase then
			restoreOwner = if expandedVote then "RoundVote" else "QuickPlay"
			restore = HudCareer.restorePanel(rounds)
		end
		lastPhase, lastLayout = phase, layout
		lastVote, lastResults, vote = nil, nil, nil
		rounds:ClearAllChildren()
		rounds.Visible = phase ~= "playing"
		if phase == "loading" then
			local root = UI.canvas(rounds, "LoadingArena", 600, 120)
			UI.text(
				root,
				string.upper(match:GetAttribute("MapName") or ""),
				0,
				0,
				600,
				70,
				48,
				HudKit.GOLD,
				true,
				true
			)
			UI.text(
				root,
				"Loading  /  " .. (match:GetAttribute("Camera") or ""),
				0,
				80,
				600,
				35,
				23,
				HudKit.WHITE,
				false,
				true
			)
		end
	end
	if phase == "loading" and not match:GetAttribute("Solo") then
		prepareTeam(match)
	end
	if phase == "voting" then
		local raw = match:GetAttribute("Ballot")
		if raw and raw ~= lastVote then
			lastVote = raw
			local ballot = HttpService:JSONDecode(raw)
			suggestedMap = ballot.suggested
			if ballot.deadline and rounds:FindFirstChild("QuickPlay") then
				settings.close()
			end
			if vote then
				vote.update(ballot)
			elseif #ballot.voters > 0 or ballot.opening then
				draft = draft or HudStart.draft(ballot.suggested, wanted or "Balanced", phone)
				vote = HudVote.build(
					rounds,
					ballot,
					tall,
					openSolo,
					wanted or "Balanced",
					ownTeam(nil) or 1,
					expandedVote,
					draft,
					{
						deploy = deploy,
						settings = openSettings,
						onSolo = function(selection)
							publicSoloDraft = selection
						end,
						onTeam = function(id)
							wanted = id
						end,
					}
				)
				local owner = restoreOwner and rounds:FindFirstChild(restoreOwner)
				if owner and restore then
					restore(owner, ownTeam(nil) or 1)
				end
			end
		end
		if vote then
			vote.tick(workspace:GetServerTimeNow())
			LoadingView.menuReady = true
		end
	elseif phase == "over" then
		local raw = match:GetAttribute("Results")
		if raw and raw ~= lastResults then
			lastResults = raw
			HudPodium.show(rounds, HttpService:JSONDecode(raw), tall, not celebrated)
			celebrated = true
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
		zoomFaces[index] = face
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

local function buildRespawn()
	if respawn then
		respawn.hide()
		respawn.frame:Destroy()
		respawnShown = false
	end
	respawn = HudMenus.respawn(layer, choose, phone)
	respawn.frame:GetPropertyChangedSignal("Visible"):Connect(focusMenu)
end

function Hud.init()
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
	local backdrop = HudCockpit.init(player:WaitForChild("PlayerGui"), gui)
	edgeCritical = HudKit.edgeGlow(backdrop, hex(0xd01025), hex(0x8a0014), 0.2)
	edgeHit = HudKit.edgeGlow(backdrop, hex(0xff1f3d), hex(0xb00020), 0.14)
	damage = HudDamage.build(gui, backdrop)
	-- White under its gradient, whose colour multiplies the frame's.
	topShade = create("Frame", {
		Name = "TopShade",
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.new(1, 0, 0, TOP_SHADE_HEIGHT),
		Parent = backdrop,
	}, {
		HudKit.vgradient({ { 0, hex(0x030a18) } }, { { 0, 0.45 }, { 0.55, 0.15 }, { 1, 0 } }),
	})
	-- The battle HUD sits on one layer in the original's CSS pixels, scaled by the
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
	buildZoomPair()
	local tools = {
		{
			icon = "menu",
			tip = "Battle menu (P)",
			action = function()
				toggleBattle()
			end,
		},
		{ icon = "gear", tip = "Settings", action = openSettings },
	}
	toolbar, toolbarSize = HudScore.toolbar(layer, tools)
	local _phoneSize
	phoneTools, _phoneSize = HudScore.toolbar(layer, { tools[1], tools[2] })
	scaleOf(phoneTools).Scale = 44 / 38
	phoneScore, updatePhoneScore = HudScore.phone(layer)
	feed = HudFeed.build(layer)
	toast = HudFeed.toast(layer)
	Coach.init(layer)
	desktopPanel = HudPanel.build(layer)
	panel = desktopPanel
	panelScale = scaleOf(panel.frame)
	phone = Controls.phone(gui.AbsoluteSize)
	buildRespawn()
	report = HudReport.build(layer)
	-- RoundUI fits these screens to the physical viewport. Keep them outside
	-- the HUD's big-screen zoom so the available space is scaled only once.
	rounds = create("Frame", {
		Name = "Intermission",
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		BackgroundColor3 = hex(0x03142d),
		BackgroundTransparency = 0.12,
		Active = true,
		Parent = gui,
	})
	garage = HudMenus.garage(gui, choose)
	settings = HudSettings.build(layer)
	reportScale = scaleOf(report.frame)
	battle = HudBattle.build(layer, {
		pause = pauseSolo,
		openSolo = function()
			battle.close()
			openSolo(ReplicatedStorage.Match:GetAttribute("MapId") or Layout.order[1])
		end,
		endBattle = function()
			if solo then
				command:FireServer({ kind = "endSolo" })
				return
			end
			garage.open(wanted, ownTeam(nil) or 1)
		end,
		-- The sheet steps aside for Settings, which still cover the battle.
		settings = function(onClosed)
			settingsOpen = true
			settings.open(function()
				settingsOpen = false
				onClosed()
			end)
		end,
	})

	for _, screen in { layer.Settings, report.frame, battle.frame, gui.Garage, rounds } do
		screen:GetPropertyChangedSignal("Visible"):Connect(focusMenu)
	end
	-- The first and second player share a phase, but the hangar becomes a ballot.
	rounds.ChildAdded:Connect(focusMenu)
	GuiService.MenuClosed:Connect(focusMenu)
	desktopPanel.setInput(UserInputService.PreferredInput)
	UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
		desktopPanel.setInput(UserInputService.PreferredInput)
		focusMenu()
	end)
	bindInterruptions()
	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		local key = input.KeyCode
		if key == Enum.KeyCode.T then
			toggleGarage()
		elseif
			key == Enum.KeyCode.P
			or (key == Enum.KeyCode.ButtonY and not GuiService.MenuIsOpen and not waiting)
		then
			toggleBattle()
		end
	end)

	Net.remote("Feed").OnClientEvent:Connect(onFeed)
	Net.remote("Notice").OnClientEvent:Connect(onNotice)
	Net.remote("Hurt").OnClientEvent:Connect(onHurt)
	Net.remote("RoundOver").OnClientEvent:Connect(onRoundOver)
	Net.remote("Deployment").OnClientEvent:Connect(deployment)
	-- A live arrival takes over immediately. Warm the field before requesting that seat.
	task.spawn(function()
		while not ReplicatedStorage:GetAttribute("MenuReady") do
			ReplicatedStorage:GetAttributeChangedSignal("MenuReady"):Wait()
		end
		LoadingView.preparing = true
		OpeningAssets.waitForArrival()
		LoadingView.preparing = false
		command:FireServer({ kind = "arrival" })
		-- Play and votes use the same ordered Command remote. The seat
		-- request precedes any selection even on a slow round trip.
		previewOpening = not ReplicatedStorage:GetAttribute("WorldReady")
	end)
end

-- Layout --------------------------------------------------------------------------------

-- Places the score bar, toolbar and feed (hud.rs `hud`): the score bar shrinks to the
-- screen's width; where the toolbar would cover it, the toolbar and the feed move
-- under it.
local function layout(width: number, height: number)
	Coach.layout(Vector2.new(width, height), phone)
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

	-- Its width grows by the compass in first person.
	panelScale.Scale = math.min(1, (width - 2 * EDGE) / panel.frame.Size.X.Offset)

	HudFeed.layoutDesktop(feed, toast)
	panelSpan = nil
	if lastTouch then
		local area = TouchInput.layout(Vector2.new(width, height))
		if not touch or touch.size ~= area.size then
			if touch then
				touch.frame:Destroy()
			end
			touch = HudTouch.build(layer, area, onEmptyAmmo)
		end
		if phone then
			local bar = TouchInput.phoneBar(area.size)
			phoneTools.Position = UDim2.fromOffset(bar.toolRight, bar.top)
			phoneScore.Position = UDim2.fromOffset(bar.score, bar.top + 25 - 22 * bar.scale)
			scaleOf(phoneScore).Scale = bar.scale
			zoomPair.Position = UDim2.fromOffset(bar.zoomRight, bar.top + 47)
			zoomPair.Size = UDim2.fromOffset(88, 44)
			feedWidth = HudFeed.layoutPhone(feed, toast, area.size, bar, area.ammo.Y)
		else
			zoomPair.Size = UDim2.fromOffset(2 * ZOOM_RADIUS, 4 * ZOOM_RADIUS + ZOOM_GAP)
			zoomPair.Position =
				UDim2.fromOffset(area.fire.X + ZOOM_RADIUS, area.fire.Y - area.radius - ZOOM_GAP)
			local left = area.drive.X + area.radius + 12
			local right = area.mine.X - 38 - 16
			local panelWidth = panel.frame.Size.X.Offset
			local span = right - left
			panelSpan = span
			-- A narrow tablet puts the panel above the drive stick.
			if span < panelWidth * HudPanel.MIN_GAP_SHARE then
				panel.frame.Position = UDim2.new(0, EDGE, 1, -332)
				panelScale.Scale = math.min(1, (width - 2 * EDGE) / panelWidth)
			else
				panelScale.Scale = math.min(1, span / panelWidth)
				panel.frame.Position =
					UDim2.new(0, left + (span - panelScale.Scale * panelWidth) / 2, 1, -EDGE)
			end
		end
		for index, face in zoomFaces do
			face.Position = if phone
				then UDim2.fromOffset((2 - index) * 44, 0)
				else UDim2.fromOffset(0, (index - 1) * (2 * ZOOM_RADIUS + ZOOM_GAP))
			face.Size = if phone then UDim2.fromOffset(44, 44) else UDim2.fromOffset(52, 52)
		end
	end

	if not phone then
		scaleOf(respawn.frame).Scale = math.min(
			1,
			(width - 2 * EDGE) / HudMenus.RESPAWN_WIDTH,
			(height - HudMenus.RESPAWN_BOTTOM - HudMenus.RESPAWN_TOP_ROOM) / HudMenus.RESPAWN_HEIGHT
		)
	end
	reportScale.Scale = math.min(
		1,
		(width - 2 * EDGE) / report.frame.Size.X.Offset,
		(height - 2 * EDGE) / report.frame.Size.Y.Offset
	)
	return feedWidth
end

-- Each frame ----------------------------------------------------------------------------

function Hud.update(own: Model?, dt: number, controls: Controls.Reading?)
	local clock = now()
	local screen = gui.AbsoluteSize
	local byTouch = Controls.touchEnabled()
	local panelW = panel.frame.Size.X.Offset
	local reportW = report.frame.Size.X.Offset
	local reportH = report.frame.Size.Y.Offset
	if
		screen ~= lastScreen
		or byTouch ~= lastTouch
		or panelW ~= lastPanelWidth
		or reportW ~= lastReportWidth
		or reportH ~= lastReportHeight
	then
		lastScreen = screen
		lastTouch = byTouch
		local usePhone = Controls.phone(screen)
		if phone ~= usePhone then
			phone = usePhone
			-- The phone skips the panel's effect timers. Don't reuse an old
			-- pickup's duration when switching back to a larger layout.
			protectedSince = nil
			table.clear(longest)
			buildRespawn()
		end
		panel.frame.Visible = false
		if byTouch and not phone then
			tabletPanel = tabletPanel or HudPanel.build(layer, true)
			panel = tabletPanel
		else
			panel = desktopPanel
		end
		panelScale = scaleOf(panel.frame)
		lastPanelWidth = panel.frame.Size.X.Offset
		lastReportWidth = reportW
		lastReportHeight = reportH
		local zoom = if byTouch then 1 else bigScreenZoom(screen)
		layerScale.Scale = zoom
		layer.Size = UDim2.fromOffset(screen.X / zoom, screen.Y / zoom)
		cachedFeedWidth = layout(screen.X / zoom, screen.Y / zoom)
	end
	local feedWidth = cachedFeedWidth

	local match = ReplicatedStorage:FindFirstChild("Match")
	local playing = match ~= nil and match:GetAttribute("Phase") == "playing"
	if soloLaunch and playing then
		finishSoloLaunch(match)
	end
	local alive = own ~= nil
		and own ~= destroyedHull
		and own.Parent ~= nil
		and not own:GetAttribute("Wreck")
	local team = ownTeam(if alive then own else nil)
	local preview = previewOpening and not LoadingView.arrival
	if
		match
		and (chosen or (preview and match:GetAttribute("Phase") == "voting"))
		and not solo
		and not match:GetAttribute("Solo")
	then
		updateRounds(match)
	else
		LoadingView.menuReady = false
		rounds.Visible = false
		lastPhase = nil
	end
	if coaching and not playing then
		Coach.roundOver()
	end
	coaching = playing
	local hudShown = playing and chosen and not Hud.menuOpen()
	local active = hudShown and alive and not GuiService.MenuIsOpen
	local teamBattle = match and not solo and not match:GetAttribute("Solo")
	if active and controls then
		Coach.input(controls.move.Magnitude > 0, controls.manualFire, controls.firing)
	end
	Coach.update(
		clock,
		if active then own else nil,
		teamBattle == true,
		phone,
		byTouch,
		FirstPerson.seatWanted
	)
	topShade.Visible = hudShown
	feed.frame.Visible = hudShown
	scoreBar.Visible = hudShown and not phone
	toolbar.Visible = hudShown and not phone
	phoneScore.Visible = hudShown and phone
	phoneTools.Visible = hudShown and phone

	if hudShown and match then
		local overtime = match:GetAttribute("Overtime") == true
		local score = if phone then updatePhoneScore else updateScore
		local private = match:GetAttribute("Solo") == true
		if toolbar:GetAttribute("Solo") ~= private then
			toolbar:SetAttribute("Solo", private)
			phoneTools:SetAttribute("Solo", private)
		end
		score({
			solo = private,
			kills = match:GetAttribute("Kills"),
			enemies = match:GetAttribute("Enemies"),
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
	HudCockpit.update(cockpit and hudShown, dt)

	if hudShown then
		HudFeed.update(feed, clock, feedWidth, if cockpit then COCKPIT_FEED_LINES else nil)
	end
	if not playing then
		toast.untilTime = 0
	end
	-- The tank panel, while the tank lives.
	local state: HudPanel.PanelState? = nil
	panel.frame.Visible = alive and chosen and hudShown and not phone
	if alive and own then
		diedAt, death, destroyedHull = nil, nil, nil
		local health = own:GetAttribute("Health") or 0
		local maxHealth = math.max(1, own:GetAttribute("MaxHealth") or 1)
		trailGhost(math.clamp(health / maxHealth, 0, 1), dt)
		local rankIndex = own:GetAttribute("RankIndex") or 1
		local rankName = own:GetAttribute("Rank") or "Rookie"
		if lastRankIndex and rankIndex > lastRankIndex then
			HudFeed.show(toast, "PROMOTED TO " .. string.upper(rankName), "promotion", clock)
			Sounds.play("promotion")
		end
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
		state = {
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
			panelSpan = panelSpan,
			effects = if phone then NO_EFFECTS else effectsOf(own, rankIndex, clock),
			playing = playing,
			now = clock,
			compass = if cockpit and own.PrimaryPart
				then FirstPerson.screenAngle(Driving.headingOf(own.PrimaryPart.CFrame))
				else nil,
		}
		if not phone then
			panel.update(state)
		end
	else
		hullGhost = 1
		hullGhostWait = 0
		protectedSince = nil
		table.clear(longest)
	end

	HudFeed.updateToast(toast, clock)
	if not hudShown then
		toast.band.Visible = false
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
	damage.update(clock, if alive and own then own.PrimaryPart else nil, hudShown)

	-- The respawn card while dead: the killer, the countdown and the next tank.
	if diedAt and not solo and chosen and hudShown then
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

	local showTouch = hudShown and byTouch and not GuiService.MenuIsOpen
	zoomPair.Visible = showTouch and not cockpit
	if touch then
		touch.update(if showTouch and chosen then state else nil, own)
	end
end

return Hud
