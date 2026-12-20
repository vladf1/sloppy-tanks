--!strict
-- Live Team Battle seats. Keep players in arrival order so a new driver's
-- name appears at the end and the rows stay put as the scores change.
local Players = game:GetService("Players")
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)

local HudRoster = {}
local HEADER = 36
local GAP = 8

export type Tally = { id: number, team: number, kills: number, deaths: number, userId: number }
export type Panel = { frame: Frame, refresh: ({ Tally }) -> () }

-- Match.luau syncLeaderstats publishes "id,team,kills,deaths,userId;…".
function HudRoster.tallies(match: Instance): { Tally }
	local list = {}
	local text = match:GetAttribute("Standings")
	if type(text) ~= "string" then
		return list
	end
	for _, entry in string.split(text, ";") do
		local fields = string.split(entry, ",")
		if #fields == 5 then
			table.insert(list, {
				id = tonumber(fields[1]) or 0,
				team = tonumber(fields[2]) or 0,
				kills = tonumber(fields[3]) or 0,
				deaths = tonumber(fields[4]) or 0,
				userId = tonumber(fields[5]) or 0,
			})
		end
	end
	return list
end

-- 1st, 2nd, 3rd, 4th … 11th, 12th, 13th, 21st (`ordinal`, in lower case as the fact).
local function ordinal(value: number): string
	local suffix = "th"
	if not (value % 100 >= 11 and value % 100 <= 13) then
		suffix = ({ "st", "nd", "rd" })[value % 10] or "th"
	end
	return tostring(value) .. suffix
end

-- Only strictly better scores count ahead. Seat order never breaks a tie (`team_place`).
function HudRoster.teamRank(list: { Tally }, mine: Tally): (string, string)
	local place, size, tied = 1, 0, false
	for _, tally in list do
		if tally.team ~= mine.team then
			continue
		end
		size += 1
		if
			tally.kills > mine.kills or (tally.kills == mine.kills and tally.deaths < mine.deaths)
		then
			place += 1
		elseif
			tally.id ~= mine.id
			and tally.kills == mine.kills
			and tally.deaths == mine.deaths
		then
			tied = true
		end
	end
	return string.format("%s of %d", ordinal(place), size), if tied then "tied" else "by kills"
end

local function column(parent: Frame, team: number, width: number, height: number)
	local narrow = width < 250
	local tint = K.mix(K.teamColor(team), K.WHITE, 0.4)
	local x = (team - 1) * (width + GAP)
	local card = K.rect(parent, x, 0, width, height, K.INK_0, 0.9, 10)
	local name = string.upper(Config.Teams[team].name)
	card.Name = name
	K.rect(card, 0, 0, width, HEADER, K.teamColor(team), 0.15, 10)
	K.rect(card, 0, HEADER - 2, width, 2, K.teamColor(team))
	local pad = if narrow then 6 else 10
	local koWidth = if narrow then 30 else 46
	local wreckWidth = if narrow then 46 else 68
	local wreckX = width - wreckWidth - 4
	local koX = wreckX - koWidth
	local size = if narrow then 11 else 14
	local heading = UI.text(card, "", pad, 0, koX - pad, HEADER, size, tint)
	UI.text(card, "KOs", koX, 0, koWidth, HEADER, size, K.TEXT_DIM, false, true)
	UI.text(card, "Wrecks", wreckX, 0, wreckWidth, HEADER, size, K.TEXT_DIM, false, true)

	-- The public place fits every human on one page. A larger server
	-- keeps the same line height and lets the extra seats scroll.
	local bodyHeight = height - HEADER
	local rowHeight = bodyHeight / Config.Match.teamSize
	local body = K.create("ScrollingFrame", {
		Name = "Drivers",
		Position = UDim2.fromOffset(0, HEADER),
		Size = UDim2.fromOffset(width, bodyHeight),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = tint,
		Parent = card,
	})
	local empty =
		UI.text(body, "Bots only", 0, 0, width, rowHeight * 2, 14, K.TEXT_DIM, false, true)
	local function row(id: number)
		local mine = id == Players.LocalPlayer.UserId
		local color = if mine then K.GOLD_HOT else K.WHITE
		local line = K.rect(body, 0, 0, width, rowHeight, if mine then K.GOLD else tint, 0)
		line.Name = if mine then "You" else "Player"
		local left = pad
		if not narrow then
			UI.portrait(line, id, pad, (rowHeight - 22) / 2, 22, if mine then K.GOLD else tint)
			left += 30
		end
		local font = if narrow then 14 else 16
		local driver = UI.text(line, "", left, 0, koX - left, rowHeight, font, color)
		local kos = UI.text(line, "", koX, 0, koWidth, rowHeight, font, color, false, true)
		local wrecks =
			UI.text(line, "", wreckX, 0, wreckWidth, rowHeight, font, K.TEXT_DIM, false, true)
		return {
			frame = line,
			update = function(tally: Tally, index: number)
				line.Position = UDim2.fromOffset(0, (index - 1) * rowHeight)
				line.BackgroundTransparency = if mine
					then 0.86
					elseif index % 2 == 0 then 0.94
					else 1
				-- Standings and the Player instance can arrive in either order.
				local player = Players:GetPlayerByUserId(id)
				driver.Text = if mine
					then "YOU"
					elseif player then player.DisplayName
					else "Joining…"
				kos.Text = tostring(tally.kills)
				wrecks.Text = tostring(tally.deaths)
			end,
		}
	end

	local rows: { [number]: typeof(row(0)) } = {}
	local present: { [number]: boolean } = {}
	return function(list: { Tally })
		local bots, count = 0, 0
		table.clear(present)
		for _, tally in list do
			if tally.team ~= team then
				continue
			end
			local id = tally.userId
			if id == 0 then
				bots += 1
				continue
			end
			count += 1
			present[id] = true
			rows[id] = rows[id] or row(id)
			rows[id].update(tally, count)
		end
		for id, entry in rows do
			if not present[id] then
				entry.frame:Destroy()
				rows[id] = nil
			end
		end
		local drivers = if narrow
			then ""
			else ` · {count} {if count == 1 then "player" else "players"}`
		heading.Text = `{name}{drivers} · {bots} {if bots == 1 then "bot" else "bots"}`
		empty.Visible = count == 0
		empty.Text = if bots > 0 then "Bots only" else "Waiting for players"
		body.CanvasSize = UDim2.fromOffset(0, count * rowHeight)
		body.Selectable = count * rowHeight > bodyHeight
	end
end

function HudRoster.build(parent: Frame, origin: Vector2, width: number, height: number): Panel
	local frame = K.rect(parent, origin.X, origin.Y, width, height, K.BLACK, 0)
	frame.Name = "Roster"
	local blue = column(frame, 1, (width - GAP) / 2, height)
	local red = column(frame, 2, (width - GAP) / 2, height)
	return {
		frame = frame,
		refresh = function(list)
			blue(list)
			red(list)
		end,
	}
end

return HudRoster
