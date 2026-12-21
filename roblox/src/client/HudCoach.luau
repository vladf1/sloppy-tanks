--!strict
-- One compact space for first-match objectives and the current life's streak.
local player = game:GetService("Players").LocalPlayer
local input = game:GetService("UserInputService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local AceHunt = require(Shared.AceHunt)
local Daily = require(Shared.DailyGoals)
local Arcade = require(Shared.Arcade)
local Career = require(Shared.Career)
local SoloMilestone = require(Shared.SoloMilestone)
local TouchInput = require(Shared.TouchInput)
local Config = require(Shared.Config)
local Art = require(script.Parent.HudArt)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Coach = {}
local COLORS = { K.GOLD, K.hex(0xffac4e), K.hex(0xff7959) }
local FINISH_SECONDS = 4
local HINT_DELAY = 7
local BONUS_SECONDS = 3.5
local seen: { [string]: boolean } = {}
local pickup: string? = nil
local pickupUntil, bonusUntil = 0, 0
local hiddenAt: number?
local earnedAce = false
local huntHintUntil = 0
local hintShown = false
local GOAL_SECONDS = 3
-- Only two daily objectives have mid-round targets. Coalesce progress while
-- the player is respawning, learning a pickup, or completing a hunt.
type GoalCard = {
	id: number,
	title: string,
	detail: string,
	compact: string,
	color: Color3,
	untilTime: number?,
	resetAt: number?,
}
local goals: { GoalCard } = {}
local soloTarget: SoloMilestone.Target?
-- Activity belongs to this run. Control lessons, once learned, survive a replay.
local soloActive, soloStarter = false, false
local soloConnections: { RBXScriptConnection } = {}
local bonus: Frame
local bonusScale: UIScale
local burst: (Color3) -> ()
local guided = false
local compact = false
local prompt: TextLabel
local card: Frame
local stripe: Frame
local heading: TextLabel
local instruction: TextLabel
local scale: UIScale
local pips: { Frame } = {}
local drove, fired = false, false
local lastStep: string? = nil
local lastStreak = 0
local lastTeam: number?
local changed = 0
local displayed: string?
local displayedStreak = 0
local lastTouch, lastPad, lastCockpit = false, false, false

function Coach.init(layer: Frame)
	prompt = K.label({
		Name = "CompactMission",
		FontFace = K.DISPLAY,
		BackgroundColor3 = K.INK_1,
		BackgroundTransparency = 0.11,
		Visible = false,
		Parent = layer,
	})
	K.corner(5).Parent = prompt
	card = K.rect(layer, 12, 96, 238, 64, K.INK_1, 0.89, 9)
	card.Name = "Mission"
	bonus = K.rect(layer, 12, 96, 238, 64, K.WHITE, 1, 10)
	bonus.Name = "FirstKO"
	bonus.Visible = false
	K.hgradient({ { 0, K.hex(0xff9c26) }, { 1, K.hex(0xffe769) } }).Parent = bonus
	K.stroke(K.GOLD_HOT, 2).Parent = bonus
	local medal = K.rect(bonus, 8, 8, 48, 48, K.INK_1, 1, 24)
	Art.icon(medal, "star", Vector2.new(24, 24), 32, K.GOLD)
	UI.text(bonus, "FIRST KO!", 68, 2, 163, 35, 26, K.INK_1, true)
	UI.text(bonus, `+{Career.FIRST_KO_BONUS} CAREER POINTS`, 69, 33, 165, 25, 15, K.INK_1)
	bonusScale = K.create("UIScale", { Parent = bonus })
	burst = UI.rays(bonus, 112)
	card.Visible = false
	scale = K.create("UIScale", { Parent = card })
	stripe = K.rect(card, 0, 8, 4, 48, K.GOLD, 1, 2)
	heading = UI.text(card, "", 14, 4, 210, 27, 18, K.GOLD, true)
	instruction = UI.text(card, "", 14, 32, 218, 24, 14, K.WHITE)
	for i = 1, 5 do
		local pip = K.rect(card, 151 + i * 13, 14, 8, 12, K.GOLD, 1, 2)
		pip.Rotation = 15
		pips[i] = pip
	end
end

function Coach.layout(screen: Vector2, phone: boolean)
	local bar = TouchInput.phoneBar(screen)
	compact = phone and bar.compact
	if compact then
		local width = bar.noticeLeft - bar.coachLeft - 6
		prompt.Size = UDim2.fromOffset(width, 20)
		prompt.Position = UDim2.fromOffset(bar.coachLeft, bar.top + 54)
		K.setTextSize(prompt, math.min(11, width / 14))
	end
	card.Position = UDim2.fromOffset(12, if phone then bar.top + 55 else 98)
	bonus.Position = card.Position
end

local function stopSolo()
	for _, connection in soloConnections do
		connection:Disconnect()
	end
	table.clear(soloConnections)
	soloTarget = nil
	soloActive, soloStarter = false, false
end

-- The replicated clock stops on pause. Record attributes may arrive after
-- deployment, including on replays while the previous result is saving.
function Coach.startSolo(match: Instance, map: string, difficulty: string)
	stopSolo()
	local timeField, koField = Career.soloFields(map, difficulty)
	local function update()
		local status = player:GetAttribute("CareerStatus")
		local ready = status ~= nil and status ~= "Loading"
		local left = match:GetAttribute("TimeLeft") or Config.Solo.time
		soloStarter = ready
			and Config.Solo.time - left < HINT_DELAY
			and (player:GetAttribute("CareerPoints") or 0) < Career.finishes[2].cost
		soloTarget = SoloMilestone.next(
			left,
			match:GetAttribute("Kills") or 0,
			if ready then player:GetAttribute(timeField) else nil,
			if ready then player:GetAttribute(koField) else nil,
			if ready then player:GetAttribute("SoloTime") else nil
		)
		if displayed == "Solo" then
			displayed = nil
		end
	end
	local function watch(source: Instance, field: string)
		table.insert(soloConnections, source:GetAttributeChangedSignal(field):Connect(update))
	end
	watch(match, "TimeLeft")
	watch(match, "Kills")
	for _, field in { "CareerStatus", "SoloTime", timeField, koField } do
		watch(player, field)
	end
	update()
end

-- A menu also hides the coach. Only death takes away the tank's pickups.
function Coach.clearPickup()
	pickup = nil
	pickupUntil = 0
end

function Coach.roundOver()
	stopSolo()
	table.clear(goals)
	earnedAce, hintShown = false, false
	hiddenAt = nil
	huntHintUntil, bonusUntil = 0, 0
	Coach.clearPickup()
end

function Coach.ace(role: AceHunt.Role)
	if earnedAce then
		return
	end
	earnedAce = true
	local title = if role == "Hunt" then "ACE DOWN!" else "ESCAPED!"
	table.insert(goals, 1, {
		id = 0,
		title = title,
		detail = `+{AceHunt.BONUS} points at round end`,
		compact = `{title} +{AceHunt.BONUS} at finish`,
		color = K.GOLD_HOT,
	})
end

function Coach.enemyMarked()
	if not hintShown and not earnedAce then
		-- Start the tip when it can be seen, including after a respawn.
		huntHintUntil = math.huge
		hintShown = true
	end
end

function Coach.daily(day: number, index: number, value: number)
	local serverTime = workspace:GetServerTimeNow()
	if day ~= Daily.day(serverTime) then
		return
	end
	local goal = Daily.goals(day)[index]
	local title, compactText = Daily.notice(goal, value)
	local notice: GoalCard = {
		id = index,
		resetAt = os.clock() + ((day + 1) * Daily.SECONDS - serverTime),
		title = title,
		detail = goal.objective,
		compact = compactText,
		color = if value >= goal.target then K.hex(0x6ff5ba) else K.GOLD,
	}
	for i, queued in goals do
		if queued.id == index then
			goals[i] = notice
			return
		end
	end
	table.insert(goals, notice)
end

function Coach.firstKO(now: number)
	hiddenAt = nil
	bonusUntil = now + BONUS_SECONDS
end

function Coach.pickup(kind: string, now: number)
	if
		not seen[kind]
		and Arcade.pickupHints[kind]
		and (player:GetAttribute("CareerPoints") or 0) < Config.StarterPoints
	then
		pickup = kind
		pickupUntil = math.max(now, bonusUntil) + FINISH_SECONDS
	end
end

function Coach.input(moving: boolean, manualFire: boolean, firing: boolean?)
	-- Assist is activity too, but only a deliberate shot teaches the fire control.
	-- This changes the tip immediately, without claiming the server accepted the run.
	if
		soloTarget
		and (moving or manualFire or firing)
		and (not soloActive or (moving and not drove) or (manualFire and not fired))
	then
		soloActive = true
		if displayed == "Solo" then
			displayed = nil
		end
	end
	drove = drove or moving
	fired = fired or manualFire
end

local function fireHint(cockpit: boolean, touch: boolean, gamepad: boolean): (string, string)
	if touch then
		if cockpit then
			return "Drag FIRE to turn and shoot", "Drag FIRE"
		end
		return "Tap fire or tap an enemy", "Tap FIRE"
	elseif gamepad then
		return "Right stick · R2 to fire", "R2"
	end
	return "Aim with mouse · Click", "Click"
end

function Coach.update(
	now: number,
	tank: Model?,
	teamBattle: boolean,
	phone: boolean,
	touch: boolean,
	cockpit: boolean
)
	-- A simultaneous KO can put the entire award behind the respawn screen.
	if hiddenAt then
		if tank then
			bonusUntil += now - hiddenAt
			if pickup and pickupUntil > hiddenAt then
				pickupUntil += now - hiddenAt
			end
			hiddenAt = nil
		end
	elseif not tank and now < bonusUntil then
		hiddenAt = now
	end
	local celebrate = tank ~= nil and now < bonusUntil
	if celebrate and not compact and not bonus.Visible then
		burst(K.GOLD)
	end
	if celebrate then
		local age = BONUS_SECONDS - (bonusUntil - now)
		bonusScale.Scale = (if phone then 0.78 else 1)
			* (1 + 0.14 * math.sin(math.pi * math.min(1, age / 0.32)))
		changed = now
	end
	bonus.Visible = celebrate and not compact
	if not tank or celebrate then
		prompt.Visible = compact and celebrate
		if prompt.Visible and displayed ~= "FirstBonus" then
			displayed = "FirstBonus"
			prompt.Text = `FIRST KO!  +{Career.FIRST_KO_BONUS} CAREER POINTS`
			prompt.TextColor3 = K.GOLD_HOT
		end
		card.Visible = false
		return
	end
	local target = if teamBattle then nil else soloTarget
	local streak = if target then 0 else tank:GetAttribute("Streak") or 0
	local status = if target then nil else player:GetAttribute("CareerStatus")
	local ready = teamBattle and status ~= nil and status ~= "Loading"
	local starter = ready and (player:GetAttribute("CareerPoints") or 0) < Career.finishes[2].cost
	local step = if target
		then "Solo"
		else Arcade.lesson(drove, fired, ready and not player:GetAttribute("FirstKO"), starter)
	if step ~= lastStep or streak ~= lastStreak then
		changed = now
		lastStep, lastStreak = step, streak
	end
	local age = now - changed
	if pickup and now < pickupUntil then
		step = pickup
	end
	local hint = age >= HINT_DELAY
	-- Even without a knockout, an active player earns the trail for finishing.
	if step == "Knockout" and starter and hint and age < HINT_DELAY + FINISH_SECONDS then
		step = "Trail"
	end
	if step == "Finish" and (age >= FINISH_SECONDS or streak >= 2) then
		step = nil
	end
	local goal = goals[1]
	while
		goal
		and ((goal.untilTime and now >= goal.untilTime) or (goal.resetAt and now >= goal.resetAt))
	do
		table.remove(goals, 1)
		goal = goals[1]
	end
	-- A third KO can both win a hunt and mark the hunter. Let the
	-- bonus announce itself first, independent of replication order.
	if goal and goal.id == 0 then
		step = "Goal"
	elseif teamBattle and AceHunt.marked(streak) and tank:GetAttribute("Hunted") then
		step = "Marked"
	elseif step ~= "Drive" and step ~= "Fire" and not (pickup and step == pickup) then
		if goal then
			step = "Goal"
		elseif now < huntHintUntil and not earnedAce and teamBattle then
			step = "Hunt"
			if huntHintUntil == math.huge then
				huntHintUntil = now + FINISH_SECONDS
			end
		end
	end
	local visible = step ~= nil or streak > 0
	card.Visible = not compact and visible
	prompt.Visible = compact and visible
	if not visible then
		return
	end
	local team = tank:GetAttribute("Team")
	local gamepad = input.PreferredInput == Enum.PreferredInput.Gamepad
	-- A phone keeps the touch layout even while a controller is active.
	touch = touch and not gamepad
	scale.Scale = (if phone then 0.78 else 1)
		* (1 + 0.09 * math.sin(math.pi * math.min(1, age / 0.3)))
	if goal and step == "Goal" and not goal.untilTime then
		goal.untilTime = now + GOAL_SECONDS
		displayed = nil
	end
	if
		displayed == step
		and guided == hint
		and displayedStreak == streak
		and team == lastTeam
		and touch == lastTouch
		and gamepad == lastPad
		and cockpit == lastCockpit
	then
		return
	end
	guided = hint
	lastTeam = team
	displayed, displayedStreak = step, streak
	lastTouch, lastPad, lastCockpit = touch, gamepad, cockpit
	local color = COLORS[Arcade.tier(streak)]
	local progress = 0
	local supply = step and Config.Pickups[step]
	local soloPrompt: string? = nil
	if step == "Goal" and goal then
		color = goal.color
		heading.Text = goal.title
		instruction.Text = goal.detail
	elseif step == "Solo" and target then
		color = if target.fraction == 1 then K.hex(0x6ff5ba) else K.GOLD
		progress = math.floor(target.fraction * #pips)
		heading.Text = target.title
		if target.firstMinute and soloActive then
			local key: string? = nil
			if soloStarter and not drove then
				instruction.Text = Arcade.driveHint(team, cockpit, touch or gamepad)
				key = if touch or gamepad then "Left stick" else "WASD"
			elseif soloStarter and not fired then
				instruction.Text, key = fireHint(cockpit, touch, gamepad)
			else
				instruction.Text = "One life · Dodge shots"
			end
			soloPrompt = if key then `{target.title} · {key}` else target.title
		else
			instruction.Text = if target.firstMinute and gamepad
				then "Left stick or R2 to qualify"
				elseif target.firstMinute and not touch then "WASD or click to qualify"
				else target.detail
			soloPrompt = target.compact
		end
	elseif step == "Marked" then
		progress = streak
		heading.Text = `MARKED   {streak}/{AceHunt.ESCAPE}`
		local need = AceHunt.ESCAPE - streak
		instruction.Text = if need == 1 then "1 KO to escape" else `{need} KOs to escape`
	elseif step == "Hunt" then
		heading.Text = "ACE HUNT"
		instruction.Text = `KO a marked enemy for +{AceHunt.BONUS}`
	elseif step and supply then
		-- A first KO can keep this hint hidden until after the tank dies.
		seen[step] = true
		color = supply.color
		heading.Text = supply.name
		instruction.Text = Arcade.pickupHints[step]
	elseif step == "Drive" then
		heading.Text = "GET MOVING"
		instruction.Text = if hint
			then Arcade.driveHint(team, cockpit, touch or gamepad)
			elseif touch then "Drag the left stick"
			elseif gamepad then "Push the left stick"
			else "Use WASD to drive"
	elseif step == "Fire" then
		progress = 1
		heading.Text = "TAKE AIM"
		instruction.Text = if hint
			then (if touch
				then "Hold fire to keep firing"
				elseif gamepad then "Hold R2 to keep firing"
				else "Hold left click to fire")
			else fireHint(cockpit, touch, gamepad)
	elseif step == "Knockout" then
		progress = 2
		heading.Text = "FIRST KO"
		instruction.Text = if hint
			then "Grab crates for power-ups"
			elseif touch and not cockpit then "Tap tanks under arrows"
			else "Aim at tanks under arrows"
	elseif step == "Trail" or step == "Finish" then
		progress = if step == "Trail" then 2 else 3
		heading.Text = "SOLAR FLARE"
		instruction.Text = if step == "Trail"
			then "Finish for a trail, even at 0 KOs"
			else "Finish to unlock your trail"
	else
		progress = streak
		heading.Text = streak .. " KO STREAK"
		instruction.Text = if streak < AceHunt.MARKED
			then `{AceHunt.MARKED} in one life · Dominating`
			elseif streak < AceHunt.ESCAPE then `{AceHunt.ESCAPE} in one life · Unstoppable`
			else "Unstoppable!"
	end
	prompt.Text = if step == "Goal" and goal
		then goal.compact
		elseif soloPrompt then soloPrompt
		elseif step == "Marked" then `MARKED · {streak}/{AceHunt.ESCAPE} KOs`
		elseif step == "Hunt" then `Hunt an ACE · +{AceHunt.BONUS}`
		elseif step then instruction.Text
		else heading.Text
	prompt.TextColor3 = if step == "Goal"
			or step == "Solo"
			or step == "Marked"
			or not step
		then color
		else K.WHITE
	heading.TextColor3 = color
	stripe.BackgroundColor3 = color
	for i, pip in pips do
		pip.Visible = not supply
			and step ~= "Goal"
			and step ~= "Hunt"
			and (not step or step == "Marked" or step == "Solo" or i <= 3)
		pip.BackgroundColor3 = color
		pip.BackgroundTransparency = if i <= progress then 0 else 0.75
	end
end
return Coach
