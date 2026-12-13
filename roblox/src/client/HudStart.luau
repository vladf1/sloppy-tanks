--!strict
-- Only the first seated player in an untimed room sees this screen.
local Storage = game:GetService("ReplicatedStorage")
local Shared = Storage:WaitForChild("Shared")
local Layout = require(Shared.Layout)
local Art = require(script.Parent.HudArt)
local Parts = require(script.Parent.HudSetupParts)
local Garage = require(script.Parent.HudGarage)
local Leaders = require(script.Parent.HudLeaders)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local HudStart = {}

local function poster(root: Frame, w: number, tall: boolean)
	local middle = w / 2
	local width = if tall then 216 else 284
	local y = if tall then 137 else 6
	for team, side in { -1, 1 } do
		local x = middle + side * (if tall then 113 else 280)
		Parts.radial(
			root,
			Vector2.new(x, y + 74),
			Vector2.new(width, 184),
			K.teamColor(team),
			0.55,
			nil,
			1
		)
		local box = Parts.tankPicture(root, x - width / 2, y, width, width * 300 / 560)
		-- The preview atlas loads independently. Play never waits for the art.
		task.defer(function()
			if box.Parent and not Parts.fillPreview(box, "Balanced", team, side == -1, 1.12) then
				task.wait()
				if box.Parent then
					Parts.fillPreview(box, "Balanced", team, side == -1, 1.12)
				end
			end
		end)
	end
	local fallback =
		UI.text(root, "SLOPPY TANKS", middle - 148, 40, 296, 72, 39, K.WHITE, true, true)
	local scale = if tall then 2.3 else 2.42
	local logo = K.rect(root, middle - 52 * scale, 10, 0, 0, K.BLACK, 0)
	K.create("UIScale", { Scale = scale, Parent = logo })
	Art.logo(logo, Vector2.zero, function(ok)
		if ok and fallback.Parent then
			fallback.Visible = false
		end
	end)
end

function HudStart.build(
	parent: Frame,
	tall: boolean,
	map: string,
	vehicle: string,
	team: number,
	play: () -> (),
	setup: () -> (),
	solo: () -> ()
)
	local w = if tall then 456 else 880
	local buttonWidth = if tall then w else 654
	local left = (w - buttonWidth) / 2
	local y = if tall then 280 else 178
	local gap = 18
	local playHeight, rowHeight = 98, 68
	local row = y + playHeight + gap
	local bottom = row + rowHeight + gap
	local navY = if tall then bottom + rowHeight + gap else bottom
	local root = UI.canvas(parent, "QuickPlay", w, navY + rowHeight + 2)
	poster(root, w, tall)

	local start = UI.action(root, "PLAY", left, y, buttonWidth, playHeight, true, play)
	local label = start:FindFirstChildOfClass("TextLabel") :: TextLabel
	label.Size = UDim2.fromOffset(buttonWidth, 71)
	K.setTextSize(label, 48)
	local subtitle = UI.text(start, "TEAM BATTLE", 0, 60, buttonWidth, 26, 16, K.INK_2, false, true)
	if not Storage:GetAttribute("WorldReady") then
		local function progress()
			local total = Storage:GetAttribute("BuildTotal")
			local finished = Storage:GetAttribute("BuildFinished") or 0
			subtitle.Text = if Storage:GetAttribute("WorldReady")
				then "TEAM BATTLE"
				elseif
					total and finished < total
				then `TEAM BATTLE    /    PREPARING {finished} OF {total}`
				else "TEAM BATTLE    /    SETTING UP ARENA"
		end
		for _, field in { "WorldReady", "BuildFinished", "BuildTotal" } do
			local changed = Storage:GetAttributeChangedSignal(field):Connect(progress)
			root.Destroying:Once(function()
				changed:Disconnect()
			end)
		end
		progress()
	end

	local change = UI.action(root, "MAP & CAMERA", left, row, buttonWidth, rowHeight, false, setup)
	local title = change:FindFirstChildOfClass("TextLabel") :: TextLabel
	title.Size = UDim2.fromOffset(buttonWidth - 18, rowHeight)
	title.TextXAlignment = Enum.TextXAlignment.Right
	title.TextColor3 = K.TEXT_LABEL
	K.setTextSize(title, if tall then 18 else 20)
	Art.icon(change, "sliders", Vector2.new(32, 34), 28, K.TEXT_LABEL)
	local name = string.upper(Layout.maps[map].name)
	UI.text(
		change,
		name .. "   /   TOP-DOWN",
		58,
		0,
		buttonWidth - 210,
		rowHeight,
		if tall then 18 else 21,
		K.WHITE,
		true
	)

	local span = if tall then (buttonWidth - gap) / 2 else (buttonWidth - 2 * gap) / 3
	UI.action(
		root,
		"SOLO ASSAULT",
		left,
		bottom,
		if tall then buttonWidth else span,
		rowHeight,
		false,
		solo
	)
	local navX = if tall then left else left + span + gap
	UI.action(root, "GARAGE", navX, navY, span, rowHeight, false, function()
		Garage.open(root, vehicle, team)
	end)
	UI.action(root, "LEADERBOARDS", navX + span + gap, navY, span, rowHeight, false, function()
		Leaders.open(root)
	end)
	return root
end

return HudStart
