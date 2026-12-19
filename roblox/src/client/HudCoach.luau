--!strict
-- One compact space for first-match objectives and the current life's streak.
local player = game:GetService("Players").LocalPlayer
local input = game:GetService("UserInputService")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Arcade = require(Shared.Arcade)
local Career = require(Shared.Career)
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

function Coach.firstKO(now: number)
	bonusUntil = now + BONUS_SECONDS
end

function Coach.pickup(kind: string, now: number)
	if
		not seen[kind]
		and Arcade.pickupHints[kind]
		and (player:GetAttribute("CareerPoints") or 0) < Config.StarterPoints
	then
		seen[kind] = true
		pickup = kind
		pickupUntil = math.max(now, bonusUntil) + FINISH_SECONDS
	end
end

function Coach.input(moving: boolean, manualFire: boolean)
	drove = drove or moving
	fired = fired or manualFire
end

function Coach.update(
	now: number,
	tank: Model?,
	teamBattle: boolean,
	phone: boolean,
	touch: boolean,
	cockpit: boolean
)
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
	local streak = tank:GetAttribute("Streak") or 0
	local status = player:GetAttribute("CareerStatus")
	local ready = teamBattle and status ~= nil and status ~= "Loading"
	local starter = ready and (player:GetAttribute("CareerPoints") or 0) < Career.finishes[2].cost
	local step = Arcade.lesson(drove, fired, ready and not player:GetAttribute("FirstKO"), starter)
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
	local visible = step ~= nil or streak > 0
	card.Visible = not compact and visible
	prompt.Visible = compact and visible
	if not visible then
		return
	end
	local team = tank:GetAttribute("Team")
	local gamepad = input.PreferredInput == Enum.PreferredInput.Gamepad
	scale.Scale = (if phone then 0.78 else 1)
		* (1 + 0.09 * math.sin(math.pi * math.min(1, age / 0.3)))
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
	if step and supply then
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
			elseif touch then (if cockpit
				then "Drag FIRE to turn and shoot"
				else "Tap fire or tap an enemy")
			elseif gamepad then "Right stick · R2 to fire"
			else "Aim with mouse · Click"
	elseif step == "Knockout" then
		progress = 2
		heading.Text = "FIRST KO"
		local enemy = if team == 1 then "a red" elseif team == 2 then "a blue" else "an enemy"
		instruction.Text = if hint
			then "Grab crates for power-ups"
			elseif touch and not cockpit then `Tap {enemy} tank to fire`
			else `Knock out {enemy} tank`
	elseif step == "Trail" or step == "Finish" then
		progress = if step == "Trail" then 2 else 3
		heading.Text = "SOLAR FLARE"
		instruction.Text = if step == "Trail"
			then "Finish for a trail, even at 0 KOs"
			else "Finish to unlock your trail"
	else
		progress = streak
		heading.Text = streak .. " KO STREAK"
		instruction.Text = if streak < 3
			then "3 in one life · Dominating"
			elseif streak < 5 then "5 in one life · Unstoppable"
			else "Unstoppable!"
	end
	prompt.Text = if step then instruction.Text else heading.Text
	prompt.TextColor3 = if step then K.WHITE else color
	heading.TextColor3 = color
	stripe.BackgroundColor3 = color
	for i, pip in pips do
		pip.Visible = not supply and (not step or i <= 3)
		pip.BackgroundColor3 = color
		pip.BackgroundTransparency = if i <= progress then 0 else 0.75
	end
end
return Coach
