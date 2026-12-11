-- The tank panel (crates/desktop/src/ui/hud.rs `tank_panel` and what it draws): an
-- armour plate tinted by your team, or by the hull's tone once damaged, with the tank's
-- name and rank, the hull readout and its segmented bar on the left, the ammunition
-- rack (the loaded round's slot wide and named, a round not carried a dim ghost) and the
-- mine socket on the right; power-up tabs stand on its top edge and the ammunition
-- notice above its left end. In first person a hull compass joins its right end.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local Controls = require(script.Parent.Controls)
local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

local HudPanel = {}

-- hud.rs's desktop panel: the status column, the rack's slots and gaps, the mine
-- socket, the content's height and the plate's padding (left, top, right, bottom).
local STATUS_WIDTH = 128
local SLOT_WIDTH = 36
local SELECTED_SLOT_WIDTH = 100
local SLOT_GAP = 4
local SLOT_RADIUS = 8
-- ui/hud.rs TouchPanel: the status line and a thumb-sized rack below it.
-- The mine lives by the fire stick. The gap between the sticks scales the plate.
local TOUCH_RACK_WIDTH = 380
local TOUCH_KEY_HEIGHT = 54
local TOUCH_PANEL = Vector2.new(TOUCH_RACK_WIDTH + 23, 108)
HudPanel.MIN_GAP_SHARE = 0.75 -- hud.rs MIN_PANEL_GAP_SHARE
local MINE_WIDTH = 42
local CONTENT_HEIGHT = 65.4
local PADDING = { 14, 10, 11, 10 }
local CUT = 12
local RANK_GAP = 7
-- The loaded slot: the border and padding over its icon's row and under it (the name's
-- line), the side padding and the icon.
local LOADED_ROW_TOP = 17
local LOADED_ROW_FOOT = 20.8
local LOADED_SIDE = 10
local LOADED_ICON = 24
-- The hull readout (`DESKTOP_READOUT`): type, how far under the readout's middle the
-- number's foot and the maximum's sit, the number's distance from the left past the
-- icon, and how far above the middle the icon sits.
local READOUT_SIZE = 32
local READOUT_NUMBER_DROP = 16.5
local READOUT_MAX_DROP = 14
local READOUT_NUMBER_LEFT = 26
local READOUT_ICON_RISE = 2.5
local READOUT_MAX_SIZE = 21
local READOUT_MAX_GAP = 5
-- The boxes the number and the maximum stand in: wider than any hull's digits and
-- taller than Oswald's line box at the number's size, which HudKit makes 1.48 of it.
local READOUT_BOX = Vector2.new(120, 56)
-- Below this share of its hull the panel warns (feedback.rs `CRITICAL_HULL`).
HudPanel.CRITICAL_HULL = 0.25
-- The ammunition notice's gap over the plate and how long it shows (feedback.rs).
local NOTICE_GAP = 10
HudPanel.NOTICE_SECONDS = 3
-- The effect tabs' height and their colours and icons (hud.rs `effect_art`).
local TAB_HEIGHT = 32
local EFFECT_ART = {
	spawn = { "shield", hex(0x6fe6ff) },
	shield = { "shield", hex(0x6fe6ff) },
	rapid = { "rapid", hex(0xffb547) },
	boost = { "boost", hex(0x9dff6a) },
	laser = { "target", hex(0xff6fd8) },
	repair = { "repair", hex(0x8ff0b0) },
}
HudPanel.EFFECT_ORDER = { "spawn", "shield", "rapid", "boost", "laser", "repair" }
-- First person's hull compass (hud.rs `COMPASS_WIDTH`, `compass_dial`): the segment's
-- width, the dial's middle under the panel's top (a touch screen centres it, having no
-- key), and the key back to the overhead view at its foot.
HudPanel.COMPASS_WIDTH = 68
local DIAL_TOP = 8 + 20
local COMPASS_KEY = Vector2.new(26, 18)

local RACK_WIDTH = SELECTED_SLOT_WIDTH + (#Config.AmmoOrder - 1) * (SLOT_WIDTH + SLOT_GAP)
local INNER = Vector2.new(STATUS_WIDTH + 20 + RACK_WIDTH + 20 + MINE_WIDTH, CONTENT_HEIGHT)
HudPanel.SIZE = Vector2.new(INNER.X + PADDING[1] + PADDING[3], INNER.Y + PADDING[2] + PADDING[4])

export type Effect = { kind: string, name: string, detail: string, share: number }

export type PanelState = {
	vehicle: string,
	rank: string,
	rankIndex: number,
	hp: number,
	maxHp: number,
	ghost: number,
	team: number?,
	selected: string,
	ammo: { [string]: number },
	mineCooldown: number,
	panelSpan: number?, -- width between the drive stick and mine button
	effects: { Effect },
	playing: boolean,
	now: number,
	-- First person's hull angle (clockwise screen radians from the view's straight up),
	-- which shows the compass; nil overhead.
	compass: number?,
}

-- A round's count (`count_mark`): its number in the display face, or ∞.
local function countMark(
	parent: Instance,
	center: Vector2,
	align: number,
	count: number?,
	size: number,
	color: Color3
)
	if count == nil then
		local width = 0.62 * size
		HudIcons.infinity(parent, center - Vector2.new((align - 0.5) * width, 0), size, color)
		return
	end
	HudKit.shadowed({
		AnchorPoint = Vector2.new(align, 0.5),
		Position = UDim2.fromOffset(center.X, center.Y),
		Size = UDim2.fromOffset(40, size + 6),
		FontFace = HudKit.DISPLAY,
		TextSize = size,
		TextColor3 = color,
		TextXAlignment = if align == 1
			then Enum.TextXAlignment.Right
			elseif align == 0 then Enum.TextXAlignment.Left
			else Enum.TextXAlignment.Center,
		Text = tostring(count),
		Parent = parent,
	})
end

local function selectAmmo(weapon: string)
	Controls.command({ kind = "ammo", weapon = weapon })
end

-- The cockpit's hull compass in its segment `height` tall: a top-down hull turned against
-- the turret's straight up, with the key back to the overhead view at its foot. Returns
-- a function that turns the hull to an angle and places the dial for the input in use.
function HudPanel.compassDial(parent: Instance, height: number): (number) -> ()
	-- The dial's pieces sit about its middle, a point that moves with `place`.
	local dial = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(HudPanel.COMPASS_WIDTH / 2 - 2, DIAL_TOP),
		Size = UDim2.fromOffset(0, 0),
		Parent = parent,
	})
	local function disc(radius: number, color: Color3, alpha: number?)
		return create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = color,
			BackgroundTransparency = 1 - (alpha or 1),
			Size = UDim2.fromOffset(2 * radius, 2 * radius),
			Parent = dial,
		}, { HudKit.round() })
	end
	disc(20, hex(0x050d1c), 0.6)
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(26, 26),
		Parent = dial,
	}, { HudKit.round(), HudKit.stroke(hex(0x9fd0ff), 1, 0.81) })
	-- The hull: its body, two track runs and the white bow, as (left, top, right,
	-- bottom) about the dial's middle with the bow up.
	local hullParts = {}
	for _, quad in
		{
			{ -9, -12.5, 9, 12.5, hex(0x2a4466) },
			{ -9, -12.5, -4, 12.5, hex(0x9fb4c9) },
			{ 4, -12.5, 9, 12.5, hex(0x9fb4c9) },
			{ -9, -12.5, 9, -9.5, hex(0xe6eef8) },
		}
	do
		local middle = Vector2.new((quad[1] + quad[3]) / 2, (quad[2] + quad[4]) / 2)
		local frame = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = quad[5],
			Size = UDim2.fromOffset(quad[3] - quad[1], quad[4] - quad[2]),
			Parent = dial,
		})
		table.insert(hullParts, { frame = frame, middle = middle })
	end
	-- The turret and gun always point up: the way the view looks.
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 1),
		BackgroundColor3 = HudKit.GOLD,
		Size = UDim2.fromOffset(3, 19),
		Parent = dial,
	}, { HudKit.corner(1) })
	disc(7.5, hex(0x0b1a33))
	disc(5.5, HudKit.GOLD)
	local key = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = parent,
	})
	HudKit.keyCap(
		key,
		Vector2.new(HudPanel.COMPASS_WIDTH / 2 - 2, height - COMPASS_KEY.Y / 2),
		"V",
		12,
		COMPASS_KEY.X,
		COMPASS_KEY.Y
	)
	local shownAngle: number? = nil
	return function(angle: number)
		-- A touch screen has the eye button instead of the key, and centres the dial.
		local touch = Controls.touchEnabled()
		key.Visible = not touch
		dial.Position =
			UDim2.fromOffset(HudPanel.COMPASS_WIDTH / 2 - 2, if touch then height / 2 else DIAL_TOP)
		if shownAngle == angle then
			return
		end
		shownAngle = angle
		-- Turned clockwise on screen, as the rotation the original paints.
		local sin, cos = math.sin(angle), math.cos(angle)
		for _, part in hullParts do
			local m = part.middle
			part.frame.Position = UDim2.fromOffset(m.X * cos - m.Y * sin, m.X * sin + m.Y * cos)
			part.frame.Rotation = math.deg(angle)
		end
	end
end

-- The rack's slots, rebuilt when what they show changes.
local function buildRack(rack: Frame, state: PanelState, touch: boolean)
	for _, child in rack:GetChildren() do
		if child.Name ~= "Channel" then
			child:Destroy()
		end
	end
	local height = rack.Size.Y.Offset
	local slotWidth = if touch
		then (TOUCH_RACK_WIDTH - SELECTED_SLOT_WIDTH) / (#Config.AmmoOrder - 1) - SLOT_GAP
		else SLOT_WIDTH
	local x = 0
	for index, weapon in Config.AmmoOrder do
		local stats = Config.Weapons[weapon]
		local color = stats.color
		local selected = weapon == state.selected
		local count: number? = if weapon == "Standard" then nil else (state.ammo[weapon] or 0)
		local available = selected or count == nil or (count :: number) > 0
		local width = if selected then SELECTED_SLOT_WIDTH else slotWidth
		local slot = create("Frame", {
			Name = weapon,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(x, 0),
			Size = UDim2.fromOffset(width, height),
			Parent = rack,
		})
		x += width + SLOT_GAP
		local rim: UIStroke? = nil
		if not available then
			-- A ghost of what a crate would load.
			HudIcons.make(
				slot,
				weapon:lower(),
				Vector2.new(width / 2, height / 2),
				20,
				hex(0x8195ad),
				0.38
			)
		elseif selected then
			-- The round's glow under the slot, its navy face lit by its colour from the top,
			-- and its colour as a border.
			HudKit.rect(slot, -6, -6, width + 12, height + 12, color, 0.08, SLOT_RADIUS + 6)
			HudKit.rect(slot, -3, -3, width + 6, height + 6, color, 0.16, SLOT_RADIUS + 3)
			create("Frame", {
				BackgroundColor3 = HudKit.WHITE,
				Size = UDim2.fromScale(1, 1),
				Parent = slot,
			}, {
				HudKit.corner(SLOT_RADIUS),
				HudKit.vgradient({ { 0, hex(0x1a3863) }, { 1, hex(0x0a1830) } }),
			})
			create("Frame", {
				BackgroundColor3 = color,
				Size = UDim2.fromScale(1, 1),
				Parent = slot,
			}, {
				HudKit.corner(SLOT_RADIUS),
				create("UIGradient", {
					Rotation = 70,
					Transparency = HudKit.alphas({ { 0, 0.3 }, { 0.35, 0.12 }, { 0.7, 0 } }),
				}),
			})
			create("Frame", {
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(1, 1),
				Size = UDim2.new(1, -2, 1, -2),
				Parent = slot,
			}, { HudKit.corner(SLOT_RADIUS - 1), HudKit.stroke(color, 2) })
		else
			create("Frame", {
				BackgroundColor3 = hex(0x081427),
				Size = UDim2.fromScale(1, 1),
				Parent = slot,
			}, { HudKit.corner(SLOT_RADIUS) })
			create("Frame", {
				BackgroundColor3 = HudKit.WHITE,
				Position = UDim2.fromOffset(0, 4),
				Size = UDim2.new(1, 0, 1, -8),
				Parent = slot,
			}, { HudKit.vgradient({ { 0, hex(0x11284a) }, { 1, hex(0x081427) } }) })
			local edge = create("Frame", {
				BackgroundTransparency = 1,
				Position = UDim2.fromOffset(1, 1),
				Size = UDim2.new(1, -2, 1, -2),
				Parent = slot,
			}, { HudKit.corner(SLOT_RADIUS - 1) })
			rim = HudKit.stroke(HudKit.WHITE, 1, 0.89)
			rim.Parent = edge
		end
		if available then
			-- The round's colour along the slot's top.
			HudKit.rect(
				slot,
				3,
				1,
				width - 6,
				if selected then 3 else 2,
				color,
				if selected then 1 else 0.7,
				1
			)
			if selected then
				-- The icon and the count share the row over the round's name.
				local middle = (LOADED_ROW_TOP + height - LOADED_ROW_FOOT) / 2
				HudIcons.make(
					slot,
					weapon:lower(),
					Vector2.new(LOADED_SIDE + LOADED_ICON / 2, middle),
					LOADED_ICON,
					color
				)
				countMark(
					slot,
					Vector2.new(width - LOADED_SIDE, middle),
					1,
					count,
					20,
					HudKit.WHITE
				)
				HudKit.label({
					AnchorPoint = Vector2.new(0, 1),
					Position = UDim2.fromOffset(9, height - 5),
					Size = UDim2.fromOffset(width - 14, 14),
					TextSize = 12,
					TextColor3 = color,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Text = stats.label,
					Parent = slot,
				})
			elseif touch then
				HudIcons.make(slot, weapon:lower(), Vector2.new(width / 2, 19), 22, color)
				countMark(slot, Vector2.new(width / 2, height - 13), 0.5, count, 16, HudKit.TEXT)
			else
				-- The key at the top, the icon and the count under it.
				local key =
					HudKit.rect(slot, width / 2 - 8, 11 - 7.5, 16, 15, HudKit.WHITE, 0.12, 3)
				HudKit.label({
					Size = UDim2.fromScale(1, 1),
					TextSize = 12,
					TextColor3 = hex(0xf2f7fc),
					Text = tostring(index),
					Parent = key,
				})
				HudIcons.make(slot, weapon:lower(), Vector2.new(width / 2, 33), 20, color)
				countMark(slot, Vector2.new(width / 2, height - 10), 0.5, count, 14, HudKit.TEXT)
			end
		end
		local button = create("TextButton", {
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Text = "",
			Parent = slot,
		})
		button.Activated:Connect(function()
			selectAmmo(weapon)
		end)
		local lit = rim
		if lit then
			button.MouseEnter:Connect(function()
				lit.Transparency = 0.75
			end)
			button.MouseLeave:Connect(function()
				lit.Transparency = 0.89
			end)
		end
	end
end

local function rackSignature(state: PanelState): string
	local parts = { state.selected }
	for _, weapon in Config.AmmoOrder do
		table.insert(parts, tostring(state.ammo[weapon] or 0))
	end
	return table.concat(parts, "|")
end

-- One effect's tab: a timer ring round its icon, its name and what is left, and a bar
-- along its foot repeating the ring.
local function buildTab(parent: Instance, kind: string, order: number)
	local art = EFFECT_ART[kind]
	local color = art[2]
	local tab = create("Frame", {
		Name = kind,
		LayoutOrder = order,
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, TAB_HEIGHT + 1),
		Visible = false,
		Parent = parent,
	})
	-- Rounded along its top only: a rounded face over a square foot.
	create("Frame", {
		BackgroundColor3 = hex(0x12284b),
		Size = UDim2.fromScale(1, 1),
		Parent = tab,
	}, { HudKit.corner(9) })
	create("Frame", {
		BackgroundColor3 = hex(0x12284b),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.fromScale(1, 0.5),
		Parent = tab,
	})
	-- White under the wash's gradient, whose colour multiplies the frame's.
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(0, 6),
		Size = UDim2.new(1, 0, 1, -6),
		Parent = tab,
	}, { HudKit.vgradient({ { 0, color } }, { { 0, 0.2 }, { 0.85, 0 }, { 1, 0 } }) })
	create("Frame", {
		BackgroundColor3 = color,
		BackgroundTransparency = 0.15,
		Position = UDim2.fromOffset(5, 0),
		Size = UDim2.new(1, -10, 0, 2),
		Parent = tab,
	}, { HudKit.corner(1) })
	for _, side in { 0, 1 } do
		create("Frame", {
			AnchorPoint = Vector2.new(side, 0),
			BackgroundColor3 = HudKit.PLATE_EDGE,
			BackgroundTransparency = HudKit.PLATE_EDGE_TRANSPARENCY,
			Position = UDim2.new(side, 0, 0, 8),
			Size = UDim2.new(0, 1, 1, -9),
			Parent = tab,
		})
	end
	local content = create("Frame", {
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, TAB_HEIGHT - 2),
		Parent = tab,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 7),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
		create("UIPadding", {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 16),
		}),
	})
	local ring = create("Frame", {
		LayoutOrder = 1,
		BackgroundColor3 = hex(0x071228),
		Size = UDim2.fromOffset(26, 26),
		Parent = content,
	}, { HudKit.round(), HudKit.stroke(HudKit.WHITE, 1, 0.88) })
	local track = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(21 - 3, 21 - 3),
		Parent = ring,
	}, { HudKit.round(), HudKit.stroke(hex(0x02060f), 3, 0.1) })
	track.Name = "Track"
	local _, setShare = HudKit.arc(ring, Vector2.new(13, 13), 10.5, 3, color)
	HudIcons.make(ring, art[1], Vector2.new(13, 13), 13, color)
	local words = create("Frame", {
		LayoutOrder = 2,
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(0, 20),
		Parent = content,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 5),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local name = HudKit.label({
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 18),
		TextSize = 13,
		TextColor3 = color,
		Parent = words,
	})
	local detail = HudKit.label({
		LayoutOrder = 2,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 18),
		TextSize = 13,
		TextColor3 = HudKit.WHITE,
		Parent = words,
	})
	local foot = create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 0.9,
		Position = UDim2.new(0, 9, 1, -4),
		Size = UDim2.new(1, -18, 0, 2),
		Parent = tab,
	}, { HudKit.corner(1) })
	local footFill = create("Frame", {
		BackgroundColor3 = color,
		Size = UDim2.fromScale(1, 1),
		Parent = foot,
	}, { HudKit.corner(1) })
	return {
		frame = tab,
		name = name,
		detail = detail,
		setShare = setShare,
		foot = footFill,
	}
end

export type Panel = {
	frame: Frame,
	update: (PanelState) -> (),
	notice: (string, number) -> (),
}

function HudPanel.build(parent: Instance, tablet: boolean?): Panel
	local touch = tablet == true
	local size = if touch then TOUCH_PANEL else HudPanel.SIZE
	local frame = create("Frame", {
		Name = "TankPanel",
		AnchorPoint = Vector2.new(0, 1),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	local plate, wash = HudKit.plate(frame, UDim2.new(), size, CUT, HudKit.BLUE)
	-- In first person the plate reaches past the panel over the compass's segment: one
	-- outline, untinted, keeping only the top-left and bottom-right cuts, with a
	-- hairline between the panel and the dial.
	local cockpitSize = size + Vector2.new(HudPanel.COMPASS_WIDTH, 0)
	local cockpitPlate = HudKit.plate(frame, UDim2.new(), cockpitSize, CUT, nil)
	cockpitPlate.Visible = false
	HudKit.rect(cockpitPlate, size.X, 10, 1, size.Y - 20, HudKit.WHITE, 0.09)
	local compass = create("Frame", {
		Name = "Compass",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(size.X, 0),
		Size = UDim2.fromOffset(HudPanel.COMPASS_WIDTH, size.Y),
		Visible = false,
		Parent = frame,
	})
	local turnCompass = HudPanel.compassDial(compass, size.Y)
	local left, top = PADDING[1], PADDING[2]
	local readoutLeft = if touch then left + 148 else left
	local readoutSize = if touch then 26 else READOUT_SIZE

	-- A slow red pulse behind the hull's status while it is critical.
	local critical =
		HudKit.rect(frame, left - 5, top - 5, STATUS_WIDTH + 10, INNER.Y + 10, hex(0xff3b4a), 0, 8)
	if touch then
		critical.Size = UDim2.fromOffset(TOUCH_RACK_WIDTH + 10, 36)
	end
	critical.Visible = false

	-- The tank's name and its rank's pill after it.
	local label = create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(left, if touch then 16 else top - 1),
		Size = UDim2.fromOffset(STATUS_WIDTH + 30, 17),
		Parent = frame,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, RANK_GAP),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local vehicleName = HudKit.label({
		LayoutOrder = 1,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 17),
		TextSize = 13,
		TextColor3 = HudKit.WHITE,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = label,
	})
	create(
		"UISizeConstraint",
		{ MaxSize = Vector2.new(STATUS_WIDTH - 40, 17), Parent = vehicleName }
	)
	local rankPill = create("Frame", {
		LayoutOrder = 2,
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundColor3 = HudKit.WHITE,
		BackgroundTransparency = 0.89,
		Size = UDim2.fromOffset(0, 17),
		Parent = label,
	}, {
		HudKit.corner(4),
		create("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }),
	})
	local rankGold = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(-6, 3),
		Size = UDim2.new(1, 12, 1, -6),
		Visible = false,
		Parent = rankPill,
	}, { HudKit.vgradient({ { 0, HudKit.GOLD_HOT }, { 1, HudKit.GOLD } }) })
	local rankText = HudKit.label({
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 17),
		TextSize = 12,
		TextColor3 = hex(0xc3d4e6),
		Parent = rankPill,
	})

	-- The hull readout: the icon in the ramp's colour, the number and the maximum.
	local middle = if touch then 22 else top + 36
	local hullIcon = HudIcons.make(
		frame,
		"hull",
		Vector2.new(readoutLeft + 10, middle - READOUT_ICON_RISE),
		20,
		HudKit.HEALTHY
	)
	-- The number and the maximum stand on their feet (`Align2::LEFT_BOTTOM`), the number's
	-- `READOUT_NUMBER_DROP` and the maximum's `READOUT_MAX_DROP` under the middle, which
	-- puts both on one baseline; the maximum starts `READOUT_MAX_GAP` past the number's
	-- end. Fixed boxes, bottom-aligned, so HudKit's fit stands the type on the original's
	-- baseline (a box sized to its text would ignore that padding and ride up).
	local numberLeft = readoutLeft + READOUT_NUMBER_LEFT
	local number = HudKit.shadowed({
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromOffset(numberLeft, middle + READOUT_NUMBER_DROP),
		Size = UDim2.fromOffset(READOUT_BOX.X, READOUT_BOX.Y),
		FontFace = HudKit.DISPLAY,
		TextSize = readoutSize,
		TextColor3 = HudKit.WHITE,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Bottom,
		Text = "100",
		Parent = frame,
	})
	local maximum = HudKit.shadowed({
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromOffset(numberLeft, middle + READOUT_MAX_DROP),
		Size = UDim2.fromOffset(READOUT_BOX.X, READOUT_BOX.Y),
		FontFace = HudKit.DISPLAY,
		TextSize = READOUT_MAX_SIZE,
		TextColor3 = hex(0xb9cadd),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Bottom,
		Text = "/ 100",
		Parent = frame,
	})
	-- `shadowed` returns the type; its parent is the shadow that carries the place.
	local maximumShadow = maximum.Parent :: TextLabel
	local numberWidths: { [string]: number } = {}
	local measuring: { [string]: boolean } = {}
	-- The number's width as Roblox draws it. Measuring yields the first time it meets a
	-- text, which the frame's update must not, so it runs beside it and the drawn
	-- type's own bounds stand in until it lands.
	local function numberWidth(text: string): number
		local known = numberWidths[text]
		if known then
			return known
		end
		if not measuring[text] then
			measuring[text] = true
			task.spawn(function()
				numberWidths[text] = HudKit.textWidth(text, HudKit.DISPLAY, readoutSize)
			end)
		end
		return numberWidths[text] or number.TextBounds.X
	end

	-- The segmented hull bar: the fill drops at once; a ghost trails it to show the chunk.
	local barTop = if touch then 20 else top + INNER.Y - 9
	local bar = HudKit.rect(
		frame,
		if touch then left + 280 else left,
		barTop,
		if touch then TOUCH_RACK_WIDTH - 280 else STATUS_WIDTH,
		9,
		hex(0x030913),
		1,
		3
	)
	local ghost = HudKit.rect(bar, 0, 0, STATUS_WIDTH, 9, HudKit.WHITE, 0.22, 3)
	local fillGlow = create("Frame", {
		BackgroundColor3 = HudKit.HEALTHY,
		BackgroundTransparency = 0.75,
		Position = UDim2.fromOffset(-2, -2),
		Size = UDim2.new(1, 4, 1, 4),
		Parent = bar,
	}, { HudKit.corner(4) })
	local fill = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = bar,
	})
	local fillGradient = HudKit.vgradient({ { 0, HudKit.WHITE } })
	fillGradient.Parent = fill
	for segment = 1, 9 do
		create("Frame", {
			BackgroundColor3 = hex(0x030913),
			Position = UDim2.new(segment / 10, -2, 0, 0),
			Size = UDim2.new(0, 2, 1, 0),
			ZIndex = 50,
			Parent = bar,
		})
	end

	-- Hairlines between the status column, the rack and the mine socket.
	local rackLeft = if touch then left else left + STATUS_WIDTH + 20
	local mineLeft = rackLeft + RACK_WIDTH + 20
	if not touch then
		HudKit.rect(frame, rackLeft - 10, top, 1, INNER.Y, HudKit.WHITE, 0.09)
		HudKit.rect(frame, mineLeft - 10, top, 1, INNER.Y, HudKit.WHITE, 0.09)
	end

	local rack = create("Frame", {
		Name = "Rack",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(rackLeft, if touch then size.Y - 9 - TOUCH_KEY_HEIGHT else top),
		Size = if touch
			then UDim2.fromOffset(TOUCH_RACK_WIDTH, TOUCH_KEY_HEIGHT)
			else UDim2.fromOffset(RACK_WIDTH, INNER.Y),
		Parent = frame,
	})
	create("Frame", {
		Name = "Channel",
		BackgroundColor3 = hex(0x020812),
		BackgroundTransparency = 0.65,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 0,
		Parent = rack,
	}, { HudKit.corner(8) })

	-- The mine socket: armed, or a dial that refills while the seconds count down.
	local socket = create("Frame", {
		Name = "Mine",
		Visible = not touch,
		BackgroundColor3 = hex(0x081427),
		Position = UDim2.fromOffset(mineLeft, top),
		Size = UDim2.fromOffset(MINE_WIDTH, INNER.Y),
		Parent = frame,
	}, { HudKit.corner(8) })
	local socketFace = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Position = UDim2.fromOffset(0, 4),
		Size = UDim2.new(1, 0, 1, -8),
		Parent = socket,
	}, { HudKit.vgradient({ { 0, hex(0x11284a) }, { 1, hex(0x081427) } }) })
	local armedFill = create("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		BackgroundColor3 = HudKit.GOLD,
		BackgroundTransparency = 0.88,
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 1),
		Parent = socket,
	}, { HudKit.corner(8) })
	create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(1, 1),
		Size = UDim2.new(1, -2, 1, -2),
		Parent = socket,
	}, { HudKit.corner(7), HudKit.stroke(HudKit.WHITE, 1, 0.89) })
	local socketMiddle = (INNER.Y - 16) / 2
	local mineStripe = HudKit.rect(socket, 3, 1, MINE_WIDTH - 6, 2, HudKit.GOLD, 0.7, 1)
	local mineIcon = HudIcons.make(
		socket,
		"mine",
		Vector2.new(MINE_WIDTH / 2, socketMiddle),
		22,
		HudKit.GOLD_HOT
	)
	local mineSeconds = HudKit.shadowed({
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(MINE_WIDTH / 2, socketMiddle),
		Size = UDim2.fromOffset(MINE_WIDTH, 24),
		FontFace = HudKit.DISPLAY,
		TextSize = 18,
		TextColor3 = hex(0xe6eef8),
		Parent = socket,
	})
	local mineKey = HudKit.keyCap(socket, Vector2.new(MINE_WIDTH / 2, INNER.Y - 11), "RMB", 11, 38)
	local keyShade = HudKit.rect(mineKey, 0, 0, 38, 24.3, hex(0x050d1c), 0.45, 4)
	keyShade.Size = UDim2.fromScale(1, 1)
	local mineButton = create("TextButton", {
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Text = "",
		Parent = socket,
	})
	mineButton.Activated:Connect(function()
		Controls.command({ kind = "mine" })
	end)

	-- Power-up tabs docked on the plate's top edge over the rack, growing leftward.
	local tabs = create("Frame", {
		Name = "Effects",
		AnchorPoint = Vector2.new(1, 1),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(size.X - 12, 1),
		Size = UDim2.fromOffset(size.X, TAB_HEIGHT + 1),
		Parent = frame,
	}, {
		create("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			Padding = UDim.new(0, 3),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	local tabFor = {}
	for order, kind in HudPanel.EFFECT_ORDER do
		tabFor[kind] = buildTab(tabs, kind, order)
	end

	-- The ammunition notice above the plate's left end.
	local noticeHolder = create("Frame", {
		Name = "AmmoNotice",
		AnchorPoint = Vector2.new(0, 1),
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, -NOTICE_GAP),
		Size = UDim2.fromOffset(200, 30),
		Visible = false,
		Parent = frame,
	})
	HudKit.rect(noticeHolder, 0, 4, 200, 30, HudKit.BLACK, 0.3, 8).Size = UDim2.fromScale(1, 1)
	local noticeFace = create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = noticeHolder,
	}, {
		HudKit.corner(8),
		HudKit.vgradient(
			{ { 0, hex(0x11264a) }, { 1, hex(0x08142a) } },
			{ { 0, 0.94 }, { 1, 0.95 } }
		),
		HudKit.stroke(hex(0xffdf91), 1, 0.67),
	})
	create("Frame", {
		BackgroundColor3 = HudKit.GOLD,
		Size = UDim2.new(0, 3, 1, 0),
		Parent = noticeFace,
	})
	-- Wrapped at the notice's widest (`min(room, 600) - 24`); the plate follows the text.
	local noticeText = HudKit.label({
		Position = UDim2.fromOffset(12, 7),
		Size = UDim2.fromOffset(576, 200),
		TextSize = 12,
		TextColor3 = HudKit.GOLD_HOT,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextWrapped = true,
		Parent = noticeFace,
	})
	local noticeUntil = 0

	local shown: { [string]: any } = {}
	local function update(state: PanelState)
		local cockpit = state.compass ~= nil
		-- Leave the panel between the sticks when the compass alone would
		-- move it up into the middle of the arena (ui/hud.rs tank_panel).
		if touch and cockpit and state.panelSpan then
			local span = state.panelSpan
			cockpit = span >= cockpitSize.X * HudPanel.MIN_GAP_SHARE
				or span < size.X * HudPanel.MIN_GAP_SHARE
		end
		if shown.cockpit ~= cockpit then
			shown.cockpit = cockpit
			plate.Visible = not cockpit
			cockpitPlate.Visible = cockpit
			compass.Visible = cockpit
			frame.Size = UDim2.fromOffset(if cockpit then cockpitSize.X else size.X, size.Y)
		end
		if state.compass then
			turnCompass(state.compass)
		end
		local ratio = math.clamp(state.hp / math.max(1, state.maxHp), 0, 1)
		local ramp = HudKit.hullRamp(ratio)
		local tone = HudKit.hullTone(ratio)
		local washColor = if tone == "critical"
			then hex(0xff2a40)
			elseif tone == "damaged" then hex(0xff8a2a)
			else HudKit.teamColor(state.team)
		if shown.washColor ~= washColor then
			shown.washColor = washColor
			wash.BackgroundTransparency = 0
			wash.BackgroundColor3 = washColor
		end
		if shown.vehicle ~= state.vehicle then
			shown.vehicle = state.vehicle
			vehicleName.Text = string.upper(state.vehicle)
		end
		if shown.rank ~= state.rank then
			shown.rank = state.rank
			rankText.Text = string.upper(state.rank)
			local promoted = state.rankIndex > 1
			rankGold.Visible = promoted
			rankPill.BackgroundColor3 = if promoted then HudKit.GOLD else HudKit.WHITE
			rankPill.BackgroundTransparency = if promoted then 0 else 0.89
			rankText.TextColor3 = if promoted then hex(0x1a2433) else hex(0xc3d4e6)
		end

		local isCritical = state.playing and ratio < HudPanel.CRITICAL_HULL
		if shown.isCritical ~= isCritical then
			shown.isCritical = isCritical
			critical.Visible = isCritical
		end
		if isCritical then
			local beat = 0.5 - 0.5 * math.cos(state.now / 1.6 * 2 * math.pi)
			critical.BackgroundTransparency = 1 - (0.06 + 0.14 * beat)
		end

		local hp = tostring(math.max(0, math.ceil(state.hp)))
		if number.Text ~= hp then
			number.Text = hp
		end
		-- Placed every frame, not only when the number changes: the number starts at its
		-- spawn value, and a new number's measured width lands a few frames after it shows.
		local maxLeft = numberLeft + numberWidth(hp) + READOUT_MAX_GAP
		local maxPlace = maximumShadow.Position
		if maxPlace.X.Offset ~= maxLeft then
			maximumShadow.Position = UDim2.fromOffset(maxLeft, maxPlace.Y.Offset)
		end
		local maxText = "/ " .. tostring(math.floor(state.maxHp + 0.5))
		if maximum.Text ~= maxText then
			maximum.Text = maxText
		end
		local ink = if tone == "healthy" then HudKit.WHITE else HudKit.mix(HudKit.WHITE, ramp, 0.72)
		if tone == "critical" and state.playing then
			local flare = 0.5 - 0.5 * math.cos(state.now / 0.9 * 2 * math.pi)
			ink = HudKit.mix(ink, HudKit.WHITE, flare)
		end
		if shown.ink ~= ink then
			shown.ink = ink
			number.TextColor3 = ink
		end

		if shown.ratio ~= ratio then
			shown.ratio = ratio
			fill.Size = UDim2.fromScale(ratio, 1)
			fill.Visible = ratio > 0
			fillGlow.Size = UDim2.new(ratio, 4, 1, 4)
			fillGlow.Visible = ratio > 0
		end
		local ghostClamped = math.clamp(state.ghost, 0, 1)
		local ghostShown = state.ghost > ratio
		if shown.ghostShown ~= ghostShown then
			shown.ghostShown = ghostShown
			ghost.Visible = ghostShown
		end
		if ghostShown and shown.ghost ~= ghostClamped then
			shown.ghost = ghostClamped
			ghost.Size = UDim2.fromScale(ghostClamped, 1)
		end
		if shown.ramp ~= ramp then
			shown.ramp = ramp
			HudIcons.tint(hullIcon, ramp)
			fillGlow.BackgroundColor3 = ramp
			fillGradient.Color = HudKit.colors({
				{ 0, HudKit.mix(HudKit.WHITE, ramp, 0.4) },
				{ 0.45, ramp },
				{ 0.7, ramp },
				{ 1, HudKit.mix(ramp, HudKit.BLACK, 0.3) },
			})
		end

		local signature = rackSignature(state)
		if shown.rack ~= signature then
			shown.rack = signature
			buildRack(rack, state, touch)
		end

		local total = Config.Mine.cooldownSeconds
		local cooling = state.mineCooldown > 0
		if shown.cooling ~= cooling then
			shown.cooling = cooling
			socket.BackgroundColor3 = if cooling then hex(0x050d1c) else hex(0x081427)
			socketFace.Visible = not cooling
			armedFill.BackgroundTransparency = if cooling then 0.85 else 0.88
			mineStripe.Visible = not cooling
			mineIcon.Visible = not cooling
			mineSeconds.Visible = cooling
			keyShade.Visible = cooling
			if not cooling then
				armedFill.Size = UDim2.fromScale(1, 1)
			end
		end
		if cooling then
			local armed =
				math.clamp(1 - state.mineCooldown / math.max(total, state.mineCooldown), 0, 1)
			armedFill.Size = UDim2.fromScale(1, armed)
			local secs = tostring(math.ceil(state.mineCooldown))
			if mineSeconds.Text ~= secs then
				mineSeconds.Text = secs
			end
		end

		local active = {}
		for _, effect in state.effects do
			active[effect.kind] = effect
		end
		for kind, tab in tabFor do
			local effect = active[kind]
			local visible = effect ~= nil
			if tab.frame.Visible ~= visible then
				tab.frame.Visible = visible
			end
			if effect then
				if tab.name.Text ~= effect.name then
					tab.name.Text = effect.name
				end
				if tab.detail.Text ~= effect.detail then
					tab.detail.Text = effect.detail
				end
				local detailVisible = effect.detail ~= ""
				if tab.detail.Visible ~= detailVisible then
					tab.detail.Visible = detailVisible
				end
				tab.setShare(effect.share)
				tab.foot.Size = UDim2.fromScale(math.clamp(effect.share, 0, 1), 1)
			end
		end

		local noticeVisible = state.now < noticeUntil
		if noticeHolder.Visible ~= noticeVisible then
			noticeHolder.Visible = noticeVisible
		end
		if noticeVisible then
			local bounds = noticeText.TextBounds
			noticeHolder.Size = UDim2.fromOffset(bounds.X + 23, bounds.Y + 14)
		end
	end

	local function notice(text: string, now: number)
		noticeText.Text = text
		noticeUntil = now + HudPanel.NOTICE_SECONDS
	end

	return { frame = frame, update = update, notice = notice }
end

return HudPanel
