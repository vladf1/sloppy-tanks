--!strict
local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Awards = require(Shared.RoundAwards)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local HudCareer = require(script.Parent.HudCareer)
local Sounds = require(script.Parent.Sounds)
local HudPodium = {}
local me = Players.LocalPlayer.UserId
local COLORS = { K.GOLD, K.TEXT_LABEL, K.hex(0xffaa71) }
local CONFETTI_COUNT = 42

-- Pieces live under the recap, so a resize or a new vote retires them all.
local function confetti(parent: Frame)
	local random = Random.new()
	for i = 1, CONFETTI_COUNT do
		local piece = K.rect(
			parent,
			0,
			0,
			random:NextInteger(5, 10),
			random:NextInteger(10, 20),
			COLORS[i % 3 + 1],
			0.9,
			1
		)
		local x = random:NextNumber()
		piece.Position = UDim2.fromScale(x, random:NextNumber(-0.65, 0))
		piece.Rotation = random:NextInteger(-180, 180)
		TweenService:Create(
			piece,
			TweenInfo.new(
				random:NextNumber(1.6, 3.9),
				Enum.EasingStyle.Quad,
				Enum.EasingDirection.In
			),
			{
				Position = UDim2.fromScale(x + random:NextNumber(-0.22, 0.22), 1.1),
				Rotation = piece.Rotation + 540,
			}
		):Play()
	end
end

local function playerName(row: any): string
	return if row.userId == me then "YOU" else row.name
end

-- The narrow portrait layout leaves 56 points between the avatar and card edge.
-- Keep the unit under the count so it still fits without a separate icon texture.
local function serviceStars(tile: Frame, width: number, stars: number)
	local badge = K.rect(tile, width - 49, 12, 42, 51, K.INK_1, 0.72, 8)
	badge.Name = "ServiceStars"
	local count = if stars > 999 then "999+" else tostring(stars)
	local size = if stars > 999 then 16 else 19
	local unit = if stars == 1 then "STAR" else "STARS"
	UI.text(badge, count, 0, 0, 42, 32, size, K.GOLD, true, true).Name = "Count"
	UI.text(badge, unit, 0, 27, 42, 23, 13, K.GOLD_HOT, true, true).Name = "Unit"
end

function HudPodium.show(parent: Frame, result: any, tall: boolean, animate: boolean)
	local ranked, medals = Awards.results(result.rows)
	local mine = nil
	for _, row in result.rows do
		if row.userId == me then
			mine = row
			break
		end
	end
	local won = mine and mine.team == result.winner
	local title = if not mine then "ROUND OVER" elseif won then "VICTORY!" else "DEFEAT"
	local accent = if not mine then K.TEXT_LABEL elseif won then K.GOLD else K.hex(0xff7482)
	local w = if tall then 540 else 970
	local careerY = if #medals == 0 then 435 elseif tall then 451 + #medals * 122 else 554
	local records = {}
	if mine and mine.records then
		if mine.records.kills then
			table.insert(records, mine.kills .. " KOs")
		end
		if mine.records.bestLife then
			table.insert(records, mine.bestSpree .. " STREAK")
		end
		if mine.records.damage then
			table.insert(records, mine.damage .. " DAMAGE")
		end
	end
	local recordHeight = if #records > 0 then 54 else 0
	careerY += recordHeight
	local h = careerY + (if mine then HudCareer.RESULT_HEIGHT else 0) + 36
	if animate and won then
		confetti(parent)
	end
	local root = UI.canvas(parent, "Results", w, h)
	local banner = K.create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.new(0.5, 0, 0, 52),
		Size = UDim2.fromOffset(w, 104),
		Parent = root,
	})
	if animate and won then
		local shine = UI.rays(banner, 183)
		shine(K.GOLD)
	end
	UI.text(banner, title, 0, 0, w, 104, 80, accent, true, true)
	if animate then
		UI.pop(banner)
		if won then
			Sounds.play("victoryBass")
			Sounds.play("victory")
		elseif mine then
			Sounds.play("defeat")
		end
	end
	UI.text(
		root,
		"BLUE   " .. result.scores[1],
		w / 2 - 190,
		107,
		180,
		42,
		29,
		K.TEXT_LABEL,
		true,
		true
	)
	UI.text(root, "/", w / 2 - 12, 107, 24, 42, 25, K.TEXT_DIM, true, true)
	UI.text(
		root,
		result.scores[2] .. "   RED",
		w / 2 + 10,
		107,
		180,
		42,
		29,
		K.hex(0xff8392),
		true,
		true
	)
	local podiumY = 172
	local width = (w - 32) / 3
	for place, column in { 2, 1, 3 } do
		local row = ranked[place]
		if not row then
			continue
		end
		local lift = if place == 1 then 0 else 25
		local medal = COLORS[place]
		local tile = K.rect(
			root,
			(column - 1) * (width + 16),
			podiumY + lift,
			width,
			180 - lift,
			K.hex(0x122d50),
			1,
			12
		)
		if animate then
			local resting = tile.Position
			tile.Position += UDim2.fromOffset(0, 26)
			TweenService:Create(
				tile,
				TweenInfo.new(
					0.33,
					Enum.EasingStyle.Back,
					Enum.EasingDirection.Out,
					0,
					false,
					(3 - place) * 0.09
				),
				{ Position = resting }
			):Play()
		end
		K.stroke(medal, if place == 1 then 3 else 1.5).Parent = tile
		UI.text(tile, "#" .. place, 10, 9, 55, 35, 24, medal, true)
		UI.portrait(tile, row.userId, width / 2 - 29, 12, 58, medal)
		if not row.bot and row.stars and row.stars > 0 then
			serviceStars(tile, width, row.stars)
		end
		UI.text(
			tile,
			playerName(row),
			7,
			76,
			width - 14,
			36,
			if tall then 19 else 24,
			K.WHITE,
			true,
			true
		)
		UI.text(tile, Awards.count(row.kills, "KO"), 0, 112, width, 36, 22, medal, true, true)
		if place == 1 then
			UI.text(tile, "MVP", 0, 148, width, 24, 16, K.GOLD, true, true)
		end
	end
	local personal = if mine
		then string.format(
			"YOU     %s     /     %s     /     %d DAMAGE",
			Awards.count(mine.kills, "KO"),
			string.upper(Awards.count(mine.deaths, "wreck")),
			mine.damage
		)
		else "JOINING NEXT BATTLE"
	UI.text(root, personal, 0, 368, w, 52, if tall then 21 else 25, K.WHITE, true, true)
	if #records > 0 then
		local ribbon = K.rect(root, 0, 423, w, 42, K.hex(0x503413), 1, 12)
		ribbon.Name = "PersonalBest"
		K.stroke(K.GOLD, 1.5).Parent = ribbon
		UI.text(
			ribbon,
			"NEW BEST    /    " .. table.concat(records, "    +    "),
			6,
			0,
			w - 12,
			42,
			if tall then 17 else 22,
			K.GOLD,
			true,
			true
		)
	end
	local tileWidth = if tall or #medals == 1 then math.min(w, 530) else (w - 18) / 2
	for index, medal in medals do
		local x = if tall or #medals == 1
			then (w - tileWidth) / 2
			else (index - 1) * (tileWidth + 18)
		local y = recordHeight + (if tall then 451 + (index - 1) * 122 else 439)
		local tile = K.rect(root, x, y, tileWidth, 97, K.hex(0x153254), 1, 12)
		UI.portrait(tile, medal.row.userId, 17, 16, 65, K.TEXT_LABEL)
		UI.text(tile, medal.title, 101, 9, tileWidth - 112, 40, 26, K.GOLD, true)
		UI.text(
			tile,
			playerName(medal.row) .. "   /   " .. medal.detail,
			101,
			51,
			tileWidth - 112,
			30,
			18,
			K.WHITE
		)
	end
	if mine then
		HudCareer.result(
			root,
			0,
			careerY,
			w,
			mine.earned or 0,
			mine.reason,
			mine.daily,
			mine.mastery,
			false,
			mine.postPoints
		)
	end
	UI.text(
		root,
		"UP NEXT    /    MAP & CAMERA VOTE",
		0,
		h - 32,
		w,
		32,
		18,
		K.TEXT_LABEL,
		true,
		true
	)
end

return HudPodium
