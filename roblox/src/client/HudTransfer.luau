--!strict
-- The outgoing server knows the selected loadout. On arrival the reserved
-- server sends the validated choices with the arena preparation notice.
local Shared = game:GetService("ReplicatedStorage").Shared
local LoadingView = require(game:GetService("ReplicatedFirst").SloppyTanks.LoadingView)
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)

local HudTransfer = {}
type Options = { mapId: string, difficulty: string, camera: string }

local function draw(scene: Frame, vehicle: string, options: Options?)
	local solo = options ~= nil
	scene.BackgroundColor3 = K.hex(0x06132b)
	scene.BackgroundTransparency = 0
	local image = UI.photo(scene, if solo then "Solo" else "Team", 720, 360)
	image.BackgroundTransparency = 1
	image.AnchorPoint = Vector2.new(1, 0)
	image.Position = UDim2.fromScale(1, 0)
	local navy = { { 0, K.hex(0x06132b) } }
	local side = K.rect(scene, 0, 0, 0, 0, K.WHITE)
	side.Size = UDim2.fromScale(1, 1)
	K.hgradient(navy, { { 0, 1 }, { 0.23, 0.92 }, { 0.6, 0 } }).Parent = side
	local base = K.rect(scene, 0, 0, 0, 0, K.WHITE)
	base.Size = UDim2.fromScale(1, 1)
	K.vgradient(navy, { { 0.48, 0 }, { 0.72, 0.76 }, { 0.86, 1 } }).Parent = base

	local title = K.rect(scene, 0, 0, 406, 280, K.BLACK, 0)
	title.Name = "Briefing"
	local heading = K.rect(title, 0, 0, 378, 190, K.BLACK, 0)
	heading.Rotation = -4
	for i = 0, 2 do
		local stripe = K.rect(heading, 8 + 10 * i, 4, 6, 17, K.GOLD)
		stripe.Rotation = 18
	end
	UI.text(heading, "SLOPPY TANKS", 44, 0, 250, 25, 18, K.WHITE, true)
	for i, word in (if solo then { "SOLO", "ASSAULT" } else { "TEAM", "BATTLE" }) do
		K.shadowed({
			Parent = heading,
			Position = UDim2.fromOffset(0, 20 + (i - 1) * 76),
			Size = UDim2.fromOffset(380, 100),
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = word,
			TextSize = 86,
			TextColor3 = if i == 1 then K.WHITE else K.GOLD,
			FontFace = K.DISPLAY,
		}, 6, 0.7)
	end
	local description = if options then Layout.maps[options.mapId].name else "Public match"
	local info = if options
		then table.concat({
			Config.Vehicles[vehicle].name,
			options.difficulty,
			if options.camera == "Cockpit" then "First-person" else "Top-down",
		}, "   ·   ")
		else `{Config.Match.teamSize} vs {Config.Match.teamSize}   ·   First to {Config.Match.scoreLimit}`
	UI.text(title, string.upper(description), 0, 216, 400, 37, 29, K.WHITE, true).Name =
		"Destination"
	UI.text(title, info, 0, 255, 400, 30, 19, K.TEXT_LABEL).Name = "Loadout"

	local function fit()
		local w, h = scene.Size.X.Offset, scene.Size.Y.Offset
		local tall = h > w
		local height = if tall then math.min(h - 345, w) else math.min(h * 0.88, w * 0.59)
		image.Size = UDim2.fromOffset(math.max(w, height * 2), height)
		side.Visible = not tall
		base.Size = UDim2.fromOffset(w, height / 0.86)
		title.Position = UDim2.fromOffset(
			if tall then 32 else math.max(60, (w - 1200) / 2),
			if tall then math.min(h - 465, height - 40) else (h - 410) / 2
		)
	end
	scene:GetPropertyChangedSignal("Size"):Connect(fit)
	fit()
end

function HudTransfer.show(vehicle: string, options: Options?, replay: boolean?)
	local view = LoadingView.show("BattleLoading", function(scene)
		draw(scene, vehicle, options)
	end)
	if options then
		view.say(if replay then "Preparing your run" else "Joining a private server", "CONNECTING")
	else
		view.say("Finding a public match", "MATCHMAKING")
	end
	return view
end

return HudTransfer
