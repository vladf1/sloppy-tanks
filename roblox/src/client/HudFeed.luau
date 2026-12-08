-- The kill feed and the toast (crates/desktop/src/ui/hud.rs `kill_feed`, `toast`; rows
-- from crates/web/src/feedback.rs `feed_row`). The feed is the kill confirmation: no
-- banners or hit markers over the field. Each row is a steel plate: killer, the weapon's
-- icon, victim, each side's team as a bright edge at its end, newest on top; the
-- viewer's own kills and death are framed. The toast is a notice under the score on a
-- band that fades out at both ends.

local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

local HudFeed = {}

-- crates/web/src/feedback.rs: how many lines and for how long; the toasts' lives.
HudFeed.LINES = 3
HudFeed.SECONDS = 5
HudFeed.PICKUP_TOAST_SECONDS = 1.5
HudFeed.TOAST_SECONDS = 2
-- The feed's place and rows (hud.rs).
HudFeed.TOP = 74
HudFeed.WIDTH = 336
HudFeed.WIDTH_SHARE = 0.42
local ROW_HEIGHT = 30
local ROW_GAP = 4
local NAME_FONT_SIZE = 13.5
local TAG_SIZE = 9.5
-- The viewer's name in the feed, and ordnance nobody owns (feedback.rs).
HudFeed.VIEWER_NAME = "YOU"
HudFeed.YARD_NAME = "YARD"
-- The rows' opacity by place, newest first, outside the viewer's own rows.
local ROW_OPACITY = { 1, 0.92, 0.82 }
-- The newest row's entrance (`feed-in`): it grows from 0.9 over 0.35 s; the viewer's
-- own kill pops from 0.86 past full size and back over 0.6 s.
local FEED_IN = { seconds = 0.35, from = 0.9, curve = { 0.2, 0.9, 0.3, 1.15 } }
local OWN_KILL_POP = {
	seconds = 0.6,
	from = 0.86,
	peak = 1.03,
	at = 0.45,
	curve = { 0.2, 1.4, 0.4, 1.0 },
}

local SIDE_COLORS = { hex(0x3d9cff), hex(0xff4d63) }
local NEUTRAL = hex(0xc9b994)

export type Entry = {
	killer: string,
	victim: string,
	killerTeam: number?,
	victimTeam: number?,
	killerBot: boolean,
	victimBot: boolean,
	weapon: string?,
	ownKill: boolean,
	ownDeath: boolean,
	born: number,
}

local function sideColor(team: number?): Color3
	return if team then SIDE_COLORS[team] or NEUTRAL else NEUTRAL
end

-- A name and, for a bot, its muted tag (`paint::bot_tag`), laid out in a row from its
-- anchor: right-aligned for the killer, whose tag sits between the name and the icon,
-- left-aligned for the victim. `ink` is nil for the drop shadow's copy.
local function nameRow(
	parent: Instance,
	anchor: Vector2,
	rightAligned: boolean,
	name: string,
	bot: boolean,
	ink: Color3?,
	opacity: number,
	room: number
)
	local row = create("Frame", {
		AnchorPoint = Vector2.new(if rightAligned then 1 else 0, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(anchor.X, anchor.Y),
		Size = UDim2.fromOffset(room, ROW_HEIGHT),
		Parent = parent,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = if rightAligned
				then Enum.HorizontalAlignment.Right
				else Enum.HorizontalAlignment.Left,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 5),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local tagWidth = if bot then 26 else 0
	create("TextLabel", {
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		FontFace = HudKit.BOLD,
		Size = UDim2.fromOffset(0, 18),
		Text = name,
		TextColor3 = ink or HudKit.BLACK,
		TextSize = HudKit.textSize(HudKit.BOLD, NAME_FONT_SIZE),
		TextTransparency = if ink then 1 - opacity else 1 - 0.8 * opacity,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = row,
	}, {
		create("UISizeConstraint", {
			MaxSize = Vector2.new(room - tagWidth - (if bot then 5 else 0), ROW_HEIGHT),
		}),
	})
	if bot and ink then
		create("Frame", {
			LayoutOrder = 2,
			BackgroundColor3 = hex(0xc9d6e2),
			BackgroundTransparency = 1 - 0.14 * opacity,
			Size = UDim2.fromOffset(tagWidth, TAG_SIZE + 5),
			Parent = row,
		}, {
			HudKit.corner(3),
			HudKit.label({
				Size = UDim2.fromScale(1, 1),
				TextSize = TAG_SIZE,
				TextColor3 = hex(0xb4c2cf),
				TextTransparency = 1 - opacity,
				Text = "BOT",
			}),
		})
	elseif bot then
		-- The shadow row keeps the tag's room so the names line up.
		create("Frame", {
			LayoutOrder = 2,
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(tagWidth, TAG_SIZE + 5),
			Parent = row,
		})
	end
	return row
end

-- One row, `index` from the top.
local function buildRow(parent: Instance, entry: Entry, index: number, width: number): Frame
	local top = (index - 1) * (ROW_HEIGHT + ROW_GAP)
	local holder = create("Frame", {
		Name = "Row" .. index,
		AnchorPoint = Vector2.new(1, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.new(1, 0, 0, top + ROW_HEIGHT / 2),
		Size = UDim2.fromOffset(width, ROW_HEIGHT),
		Parent = parent,
	})
	create("UIScale", { Name = "Entrance", Parent = holder })
	local from = sideColor(entry.killerTeam)
	local to = sideColor(entry.victimTeam)
	local own = entry.ownKill or entry.ownDeath
	local frame = if entry.ownDeath then hex(0xff5d70) else HudKit.GOLD
	if own then
		HudKit.rect(holder, -3, -3, width + 6, ROW_HEIGHT + 6, frame, 0.18, 5)
	end
	local base = hex(0x11161f)
	local topColor = if own then HudKit.mix(hex(0x1f2735), frame, 0.24) else hex(0x1f2735)
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = holder,
	}, {
		HudKit.vgradient({ { 0, topColor }, { if own then 0.85 else 1, base }, { 1, base } }),
	})
	create("Frame", {
		BackgroundColor3 = from,
		Size = UDim2.fromScale(1, 1),
		Parent = holder,
	}, { HudKit.hgradient({ { 0, from } }, { { 0, 0.3 }, { 0.4, 0 }, { 1, 0 } }) })
	create("Frame", {
		BackgroundColor3 = to,
		Size = UDim2.fromScale(1, 1),
		Parent = holder,
	}, { HudKit.hgradient({ { 0, to } }, { { 0, 0 }, { 0.6, 0 }, { 1, 0.3 } }) })
	local edge = if own then 7 else 5
	HudKit.rect(holder, 0, 0, edge, ROW_HEIGHT, from)
	HudKit.rect(holder, width - edge, 0, edge, ROW_HEIGHT, to)
	HudKit.rect(holder, edge, 0, width - 2 * edge, 1, HudKit.WHITE, 0.15)
	if own then
		-- A 2 px frame inside the row's edge.
		create("Frame", {
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.new(1, -4, 1, -4),
			Parent = holder,
		}, { HudKit.corner(1), HudKit.stroke(frame, 2) })
	end
	local opacity = if own then 1 else ROW_OPACITY[math.min(index, #ROW_OPACITY)]
	local room = (width - 32 - 26 - 16) / 2
	local middle = Vector2.new(width / 2, ROW_HEIGHT / 2)
	local killerInk = if entry.ownKill then HudKit.GOLD_HOT else HudKit.WHITE
	local victimInk = if entry.ownDeath then hex(0xff9aa5) else HudKit.WHITE
	for _, shadow in { true, false } do
		local drop = Vector2.new(0, if shadow then 1 else 0)
		nameRow(
			holder,
			middle + Vector2.new(-21, 0) + drop,
			true,
			string.upper(entry.killer),
			entry.killerBot,
			if shadow then nil else killerInk,
			opacity,
			room
		)
		nameRow(
			holder,
			middle + Vector2.new(21, 0) + drop,
			false,
			string.upper(entry.victim),
			entry.victimBot,
			if shadow then nil else victimInk,
			opacity,
			room
		)
	end
	HudIcons.make(
		holder,
		HudIcons.cause(entry.weapon),
		middle,
		22,
		if own then HudKit.WHITE else hex(0xb9cbe0),
		opacity
	)
	return holder
end

-- The newest row's scale `age` seconds in (hud.rs `feed_entrance`).
local function entrance(age: number, ownKill: boolean): number
	if ownKill then
		local pop = OWN_KILL_POP
		local share = math.clamp(age / pop.seconds, 0, 1)
		if share < pop.at then
			return pop.from + (pop.peak - pop.from) * HudKit.cubicBezier(pop.curve, share / pop.at)
		end
		local step = (share - pop.at) / (1 - pop.at)
		return pop.peak + (1 - pop.peak) * HudKit.cubicBezier(pop.curve, step)
	end
	local share = math.clamp(age / FEED_IN.seconds, 0, 1)
	return FEED_IN.from + (1 - FEED_IN.from) * HudKit.cubicBezier(FEED_IN.curve, share)
end

export type Feed = {
	frame: Frame,
	entries: { Entry },
	rows: { Frame },
	width: number,
}

-- The feed's column, anchored at its top-right corner.
function HudFeed.build(parent: Instance): Feed
	local frame = create("Frame", {
		Name = "KillFeed",
		AnchorPoint = Vector2.new(1, 0),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(HudFeed.WIDTH, HudFeed.LINES * (ROW_HEIGHT + ROW_GAP)),
		Parent = parent,
	})
	return { frame = frame, entries = {}, rows = {}, width = HudFeed.WIDTH }
end

local function rebuild(feed: Feed)
	for _, row in feed.rows do
		row:Destroy()
	end
	table.clear(feed.rows)
	for index, entry in feed.entries do
		feed.rows[index] = buildRow(feed.frame, entry, index, feed.width)
	end
end

function HudFeed.add(feed: Feed, entry: Entry)
	table.insert(feed.entries, 1, entry)
	while #feed.entries > HudFeed.LINES do
		table.remove(feed.entries)
	end
	rebuild(feed)
end

-- Ages the rows out, grows the newest in and follows the column's width. `lines` caps
-- the rows shown (first person keeps two, hud.rs `kill_feed`).
function HudFeed.update(feed: Feed, now: number, width: number, lines: number?)
	local changed = math.abs(width - feed.width) > 0.5
	feed.width = width
	feed.frame.Size = UDim2.fromOffset(width, HudFeed.LINES * (ROW_HEIGHT + ROW_GAP))
	for index = #feed.entries, 1, -1 do
		if now - feed.entries[index].born > HudFeed.SECONDS then
			table.remove(feed.entries, index)
			changed = true
		end
	end
	if changed then
		rebuild(feed)
	end
	local shown = lines or HudFeed.LINES
	for index, row in feed.rows do
		row.Visible = index <= shown
	end
	local newest = feed.entries[1]
	local row = feed.rows[1]
	if newest and row then
		local scale = row:FindFirstChild("Entrance") :: UIScale
		scale.Scale = entrance(now - newest.born, newest.ownKill)
	end
end

-- Toasts -----------------------------------------------------------------------------

export type Toast = {
	band: Frame,
	text: TextLabel,
	rules: { Frame },
	untilTime: number,
	born: number,
}

-- The toast's place: centred, 150 px down, on a band that fades at both ends.
function HudFeed.toast(parent: Instance): Toast
	-- The band is sized to its text each frame (`TOAST_PADDING` round it).
	local band = create("Frame", {
		Name = "Toast",
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundColor3 = hex(0x08142a),
		Position = UDim2.new(0.5, 0, 0, 150),
		Size = UDim2.fromOffset(200, 34),
		Visible = false,
		Parent = parent,
	}, {
		HudKit.hgradient(
			{ { 0, hex(0x08142a) } },
			{ { 0, 0 }, { 0.16, 0.91 }, { 0.84, 0.91 }, { 1, 0 } }
		),
	})
	local text = HudKit.shadowed({
		Size = UDim2.fromScale(1, 1),
		TextSize = 14,
		Text = "",
		Parent = band,
	}, 2, 0.6)
	local rules = {}
	for index, y in { 0, 1 } do
		rules[index] = create("Frame", {
			AnchorPoint = Vector2.new(0, y),
			BackgroundColor3 = HudKit.WHITE,
			Position = UDim2.fromScale(0, y),
			Size = UDim2.new(1, 0, 0, 1),
			Parent = band,
		}, {
			HudKit.hgradient(
				{ { 0, HudKit.WHITE } },
				{ { 0, 0 }, { 0.16, 1 }, { 0.84, 1 }, { 1, 0 } }
			),
		})
	end
	return { band = band, text = text, rules = rules, untilTime = 0, born = 0 }
end

-- Shows a notice: a pickup in cyan, a promotion in gold, a step larger.
function HudFeed.show(toast: Toast, text: string, tone: string, now: number)
	local promotion = tone == "promotion"
	local ruleColor = if promotion then HudKit.GOLD else hex(0x6fe6ff)
	local ruleAlpha = if promotion then 0.4 else 0.47
	toast.text.Text = text
	HudKit.setTextSize(toast.text, if promotion then 17 else 14)
	toast.text.TextColor3 = if promotion then HudKit.GOLD_HOT else hex(0xbff6ff)
	for _, rule in toast.rules do
		rule.BackgroundColor3 = ruleColor
		local gradient = rule:FindFirstChildOfClass("UIGradient") :: UIGradient
		gradient.Transparency = HudKit.alphas({
			{ 0, 0 },
			{ 0.16, ruleAlpha },
			{ 0.84, ruleAlpha },
			{ 1, 0 },
		})
	end
	toast.born = now
	toast.untilTime = now
		+ if promotion then HudFeed.TOAST_SECONDS else HudFeed.PICKUP_TOAST_SECONDS
	toast.band.Visible = true
end

-- The band round the text: 88 px wider and 16 px taller (hud.rs `toast`), settling from
-- 92% of that width over its first quarter second.
local TOAST_PADDING = Vector2.new(88, 16)

function HudFeed.updateToast(toast: Toast, now: number)
	local showing = now < toast.untilTime
	toast.band.Visible = showing
	if showing then
		local grow = 0.92 + 0.08 * math.min(1, (now - toast.born) / 0.25)
		local size = toast.text.TextBounds + TOAST_PADDING
		toast.band.Size = UDim2.fromOffset(size.X * grow, size.Y)
	end
end

return HudFeed
