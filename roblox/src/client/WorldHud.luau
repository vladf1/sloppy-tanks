-- The HUD that lives in the world, ported from crates/render/src/presentation/models.rs
-- (`player_ring`, `spawn_pulse`, `reticle`, `tank_bar`, `protection_meter`; once
-- tank-bars.ts and reticle.ts) and the code that places it each frame (view.rs
-- `update_player_indicators`, `place_bars` and the bar half of `update_tanks`; hud.rs
-- `bar_scale`, `protection_meters`, `BarTrail`, `spawn_pulse`; view_settings.rs).
--
-- * The player ring: a dark rim under yellow paint round the player's own tank, lying
--   just over the spawn pads and grown with the vehicle; for 2.5 s after each spawn a
--   yellow ring pulses out from it. When touch hides the sight, the ring briefly
--   widens on a confirmed hit. Hidden while seated in the turret.
-- * The reticle: a dark ring and four ticks under a cream one with a gold centre, lying
--   flat just over the aiming plane where the pointer meets it, drawn over everything.
--   It stands in for the mouse cursor in the overhead view: faint while the gun
--   reloads, white and a fifth larger for 0.16 s after the player damages an
--   enemy hull. First person draws its own reticle (FirstPerson.reticle).
-- * The tank bars over every tank: the hull fill (green, orange or red by its share,
--   never the team's colour) on a navy track in a dark rim, with a team-coloured edge,
--   a pointer for opponents, the last hit's trail, rank chevrons, and the shield and
--   spawn-protection meters over it. World-sized, but held under a share of the view
--   and turned to face it; faded out behind solid cover.
--
-- Everything is made once (a bar per tank as it appears); a frame only moves, sizes and
-- recolours it.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Layout = require(Shared.Layout)
local Net = require(Shared.Net)
local Relief = require(Shared.Relief)

local Camera = require(script.Parent.Camera)
local AimLine = require(script.Parent.AimLine)
local Controls = require(script.Parent.Controls)
local HudKit = require(script.Parent.HudKit)
local FirstPerson = require(script.Parent.FirstPerson)

local M = Config.M
local player = Players.LocalPlayer

local WorldHud = {}

local function hex(value: number): Color3
	return Color3.fromHex(string.format("%06x", value))
end

-- Settings (view_settings.rs, metres and seconds) ------------------------------------

-- The overhead aiming plane the pointer is picked on, and the reticle lying just over
-- it (`AIM_PLANE_HEIGHT`, `RETICLE_HEIGHT`).
local AIM_PLANE_HEIGHT = Config.Camera.aimPlaneHeight
local RETICLE_HEIGHT = Config.Camera.reticleHeight
-- The reticle's size at the default zoom; it grows with the zoom, within 0.5-1.6 of it,
-- to keep its size on screen (`OVERHEAD_RETICLE_SCALE`, `update_player_indicators`).
local OVERHEAD_RETICLE_SCALE = 0.9
local RETICLE_ZOOM_RANGE = { 0.5, 1.6 }
-- Tank bars float this high over the ground; the player's own higher (`BAR_HEIGHT`,
-- `PLAYER_BAR_HEIGHT`).
local BAR_HEIGHT = 2.15
local PLAYER_BAR_HEIGHT = 2.85
-- `FEEDBACK`: the hit confirmation, the spawn cue and each of its pulses.
local HIT_CONFIRMATION_SECONDS = 0.16
local SPAWN_CUE_SECONDS = 2.5
local SPAWN_PULSE_SECONDS = 1.25
-- The vehicles' model scale (sim/model_data.rs `vehicle_scale`): the ring grows with it.
local VEHICLE_SCALE = {
	Scout = (3.59 / 2.3) * (1.95 / 3.66),
	Balanced = 1.95 / 2.42,
	Heavy = (3.5 / 2.5) * (1.95 / 3.66) * 1.15,
}
-- Handle adornments are solids: the flat marks are this thin (studs).
local FLAT = 0.02
local LIE_FLAT = CFrame.Angles(math.pi / 2, 0, 0) -- a cylinder's axis (Z) turned up

-- The player ring and spawn pulse (models.rs) ----------------------------------------

-- World heights of the ring's dark rim and yellow paint: both clear the tallest spawn
-- pad deck (0.2325 m) (`PLAYER_RING_RIM_HEIGHT`, `PLAYER_RING_PAINT_HEIGHT`).
local RING_HIT_SCALE = 1.12 -- view.rs RING_HIT_SCALE
local RING_RIM = { inner = 1.48, outer = 1.9, color = hex(0x172f4a), height = 0.26 }
local RING_PAINT = { inner = 1.56, outer = 1.8, color = hex(0xffe522), height = 0.28 }
local PULSE = { inner = 1.8, outer = 1.96, color = hex(0xffe522), height = 0.3 }

-- The reticle (models.rs `reticle_layer`, `reticle`) ---------------------------------

local RETICLE_OUTLINE = {
	inner = 0.35,
	outer = 0.69,
	tickLength = 0.49,
	tickWidth = 0.24,
	color = hex(0x081626),
}
local RETICLE_INK = { inner = 0.445, outer = 0.585, tickLength = 0.31, tickWidth = 0.095 }
local RETICLE_TICK_OFFSET = 0.83
local RETICLE_CENTER_RADIUS = 0.075
local TICK_DIRECTIONS = {
	Vector2.new(1, 0),
	Vector2.new(-1, 0),
	Vector2.new(0, 1),
	Vector2.new(0, -1),
}
-- The ink's three looks; a confirmed hit also scales the reticle by 1.2 (view.rs).
local RETICLE_LOOKS = {
	ready = { ink = hex(0xfff9da), center = hex(0xffdf38), opacity = 1, scale = 1 },
	reloading = { ink = hex(0xfff9da), center = hex(0xffdf38), opacity = 0.3, scale = 1 },
	confirmed = { ink = hex(0xffffff), center = hex(0xffffff), opacity = 1, scale = 1.2 },
}

-- The tank bar (models.rs `tank_bar`, hud.rs) -----------------------------------------

local BAR_WIDTH = 1.7 -- the hull fill
local BAR_FILL_HEIGHT = 0.18
local BAR_RIM_WIDTH = 1.84
local BAR_RIM_HEIGHT = 0.32
local BAR_SEGMENTS = 4
local BAR_DARK = hex(0x050a12)
local BAR_TRACK = hex(0x1a2638)
local BAR_TRAIL = hex(0xa8432a)
-- The teams' colours a shade deeper than their paint, for the edge and its pointer.
local BAR_EDGE_COLORS = { hex(0x2a78d0), hex(0xc22c3c) }
-- The edge's band round the rim: 1.95 × 0.43 outside, 1.82 × 0.30 inside.
local BAR_EDGE_BAND = 0.065
-- Roblox draws the bar as UI. At long range on a phone, keep enough pixels
-- for the enemy notch and a full pixel of team colour around the health fill.
local BAR_MIN_WIDTH_PIXELS = 22
local BAR_MIN_EDGE_PIXELS = 1
local HEALTHY_COLOR = hex(0x5fe39a)
local WARNING_COLOR = hex(0xff9a3c)
local CRITICAL_COLOR = hex(0xff4d5e)
local RANK_GOLD = hex(0xffd477)
local METER_DARK = hex(0x07141f)
local METER_FILL_WIDTH = 1.34
local METER_FILL_X = -0.51
local SPAWN_PROTECTION_COLOR = hex(0xffdf86)
-- The shield meter always sits low; the spawn meter rises above a shown shield.
local METER_LOW_Y = 0.38
local METER_HIGH_Y = 0.72
-- `bar_scale`: the bar's largest share of the view's height, less for a tank close to
-- the lens, never below a fifth of its size, and larger on short (phone) views.
local BAR_MAX_SCREEN_SHARE = 0.055
local BAR_NEAR_SCREEN_SHARE = 0.035
local BAR_NEAR_DISTANCE = 12
local BAR_FAR_DISTANCE = 30
local BAR_MIN_SCALE = 0.2
local BAR_REFERENCE_CSS_HEIGHT = 720
local BAR_MAX_BOOST = 1.8
-- The damage trail holds a hit's chunk for a beat, then drains (`BarTrail`).
local TRAIL_HOLD_SECONDS = 0.16
local TRAIL_DRAIN_PER_SECOND = 2.2
-- How fast a bar fades as cover hides or reveals its tank (1/s), and the margin cover
-- footprints get for meshes bulging past them (`BAR_FADE_RATE`, `SIGHT_MARGIN`).
local BAR_FADE_RATE = 14
local SIGHT_MARGIN = 0.3
local SIGHT_EPSILON = 1e-9
local SOLID_COVER = {
	Rock = true,
	Container = true,
	Cargo = true,
	House = true,
	Timber = true,
	Concrete = true,
}
-- A name tag's foot over the bar's centre, in bar units (`name_tag_lift`).
local BAR_TOP = 0.16
local METER_TOP = 0.16
local NAME_TAG_GAP = 0.1

-- The bar's canvas in bar units (metres at scale 1): everything a bar can show, from the
-- rank chevrons on the left to the meters, the raised spawn meter on top and the
-- pointer's notch below.
type Canvas = { left: number, top: number, width: number, height: number }
local BOARD: Canvas = { left = -1.4, top = 1.0, width = 2.8, height = 1.4 }
local TAG_WIDTH = 120
local TAG_TYPE = 14
-- Under the rim, where the notch and the team's pointer show.
local RIM_BOTTOM = -BAR_RIM_HEIGHT / 2
local UNDER_RIM: Canvas = {
	left = BOARD.left,
	top = RIM_BOTTOM,
	width = BOARD.width,
	height = RIM_BOTTOM - (BOARD.top - BOARD.height),
}

-- State --------------------------------------------------------------------------------

local folder: Folder
local playerGui: PlayerGui
local barLayer: ScreenGui
local ringAnchor: Part
local ringRim: CylinderHandleAdornment
local ringPaint: CylinderHandleAdornment
local pulse: CylinderHandleAdornment
local reticleAnchor: Part
local lineAnchor: Part
type Sight = { ring: CylinderHandleAdornment, ticks: { BoxHandleAdornment } }
local outline: Sight
local ink: Sight
local center: CylinderHandleAdornment

local own: Model? = nil
local ownTeam: number? = nil
local ringScale = -1
local wasAlive = false
local spawnCue = 0
local aimPoint = Vector3.new(0, AIM_PLANE_HEIGHT, 0)
local reticleScale = -1
local paintedLook: typeof(RETICLE_LOOKS.ready)? = nil
local cursorHidden = false
local reloadUntil = 0
local reloadDuration = 0
local reloadRate = 1
local confirmUntil = 0
local pausedAt: number? = nil
local pausedSeconds = 0

type Trail = { ratio: number, last: number, hold: number, time: number }
type Paint = { object: Instance, property: string, opacity: number }
type Bar = {
	team: number,
	pointer: Frame,
	huntChanged: RBXScriptConnection,
	board: Frame,
	paints: { Paint },
	edge: UIStroke,
	trail: Frame,
	fill: Frame,
	shield: Frame,
	shieldFill: Frame,
	spawn: Frame,
	spawnFill: Frame,
	chevrons: { Frame },
	fade: number,
	appliedFade: number,
	trailState: Trail?,
	ratio: number,
	tone: Color3?,
	trailRatio: number,
	rank: number,
	shieldShare: number,
	spawnShare: number,
	spawnY: number,
	protectedSince: number?,
	lift: number,
	tag: Frame?,
	seen: number,

	shownEdge: number,
}
local bars: { [Model]: Bar } = {}
local frameNumber = 0
local lastMouseLocation = Vector2.new(-1, -1)
local lastOverButtonAt = 0
local cachedOverButton = false

-- Solid cover footprints, metres: axis-aligned boxes rising from the ground.
type Footprint = {
	model: Instance,
	x: number,
	z: number,
	hw: number,
	hd: number,
	h: number,
	x0: number,
	x1: number,
}
local footprints: { Footprint } = {}
-- Both bar anchors clear the Neighborhood's low concrete fences. Append
-- short blockers only when a sight line actually dips below them.
local SHORT_COVER = 1.25
local shortCover: { { model: Instance, def: Layout.Cover } } = {}
local tallCount = 0
local coverFolder: Instance? = nil
local coverMap: string? = nil
local coverDirty = true
local coverConnections: { RBXScriptConnection } = {}

-- Shared helpers -------------------------------------------------------------------------

local function approach(current: number, target: number, rate: number, dt: number): number
	local nextValue = current + (target - current) * (1 - math.exp(-rate * dt))
	if math.abs(nextValue - target) < 0.01 then
		return target
	end
	return nextValue
end

local function now(): number
	return (pausedAt or os.clock()) - pausedSeconds
end

local function ownAlive(): boolean
	local model = own
	return model ~= nil
		and model.Parent ~= nil
		and not model:GetAttribute("Wreck")
		and model.PrimaryPart ~= nil
end

local function findOwn(): Model?
	if ownAlive() then
		return own
	end
	local tanks = workspace:FindFirstChild("Tanks")
	if tanks then
		for _, model in tanks:GetChildren() do
			if
				model:IsA("Model")
				and model:GetAttribute("OwnerUserId") == player.UserId
				and not model:GetAttribute("Wreck")
				and model.PrimaryPart
			then
				return model
			end
		end
	end
	return nil
end

-- Adornments -----------------------------------------------------------------------------

local function anchorPart(name: string): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
	part.Size = Vector3.one * 0.2
	part.Parent = folder
	return part
end

local function adorn(object: HandleAdornment, anchor: BasePart)
	object.Adornee = anchor
	pcall(function()
		object.AdornCullingMode = Enum.AdornCullingMode.Never
	end)
	object.Parent = anchor
end

local function ring(anchor: BasePart, color: Color3): CylinderHandleAdornment
	local object = Instance.new("CylinderHandleAdornment")
	object.Color3 = color
	object.Height = FLAT
	object.Radius = 1
	object.InnerRadius = 0
	adorn(object, anchor)
	return object
end

-- Resize a ring (studs), keeping its inner radius under its outer one on the way.
local function setRing(object: CylinderHandleAdornment, inner: number, outer: number)
	if outer < object.InnerRadius then
		object.InnerRadius = inner
		object.Radius = outer
	else
		object.Radius = outer
		object.InnerRadius = inner
	end
end

local function sight(anchor: BasePart, color: Color3): Sight
	local ticks = {}
	for i = 1, #TICK_DIRECTIONS do
		local mark = Instance.new("BoxHandleAdornment")
		mark.Color3 = color
		adorn(mark, anchor)
		ticks[i] = mark
	end
	return { ring = ring(anchor, color), ticks = ticks }
end

local function sizeSight(target: Sight, spec: any, scale: number, height: number)
	local unit = scale * M
	setRing(target.ring, spec.inner * unit, spec.outer * unit)
	target.ring.CFrame = CFrame.new(0, height, 0) * LIE_FLAT
	local length, width = spec.tickLength * unit, spec.tickWidth * unit
	for i, mark in target.ticks do
		local direction = TICK_DIRECTIONS[i]
		mark.Size = if direction.X ~= 0
			then Vector3.new(length, FLAT, width)
			else Vector3.new(width, FLAT, length)
		mark.CFrame = CFrame.new(
			direction.X * RETICLE_TICK_OFFSET * unit,
			height,
			direction.Y * RETICLE_TICK_OFFSET * unit
		)
	end
end

local function paintSight(target: Sight, color: Color3, transparency: number)
	target.ring.Color3 = color
	target.ring.Transparency = transparency
	for _, mark in target.ticks do
		mark.Color3 = color
		mark.Transparency = transparency
	end
end

local function showSight(target: Sight, visible: boolean)
	target.ring.Visible = visible
	for _, mark in target.ticks do
		mark.Visible = visible
	end
end

-- Tank bars ------------------------------------------------------------------------------

local function place(frame: GuiObject, canvas: Canvas, x: number, y: number, w: number, h: number)
	frame.Position =
		UDim2.fromScale((x - canvas.left) / canvas.width, (canvas.top - y) / canvas.height)
	frame.Size = UDim2.fromScale(w / canvas.width, h / canvas.height)
end

local function tint(bar: Bar, object: Instance, property: string, opacity: number)
	table.insert(bar.paints, { object = object, property = property, opacity = opacity });
	-- A hunt can start mid-fade. Match what was last drawn, even when hidden.
	(object :: any)[property] = 1 - opacity * (if bar.appliedFade < 0 then 1 else bar.appliedFade)
end

-- A rectangle of the bar centred on (x, y) in `canvas` units; `radius` rounds it, and a
-- left-anchored one (`fromLeft`) has x at its left edge, so it scales from there.
local function rect(
	bar: Bar,
	parent: Instance,
	canvas: Canvas,
	x: number,
	y: number,
	w: number,
	h: number,
	color: Color3,
	opacity: number,
	z: number,
	radius: number?,
	fromLeft: boolean?
): Frame
	local frame = Instance.new("Frame")
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = color
	frame.ZIndex = z
	frame.AnchorPoint = Vector2.new(if fromLeft then 0 else 0.5, 0.5)
	place(frame, canvas, x, y, w, h)
	if radius then
		-- The scale is a share of the shorter side.
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(radius / math.min(w, h), 0)
		corner.Parent = frame
	end
	tint(bar, frame, "BackgroundTransparency", opacity)
	frame.Parent = parent
	return frame
end

-- A transparent layer over the whole canvas, shifted up by `y`, to group parts.
local function layer(parent: Instance, z: number, y: number): Frame
	local frame = Instance.new("Frame")
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.Size = UDim2.fromScale(1, 1)
	frame.Position = UDim2.fromScale(0, -y / BOARD.height)
	frame.ZIndex = z
	frame.Parent = parent
	return frame
end

-- A square turned to a diamond, `half` from its centre to each tip: its lower half is
-- the downward triangles of the bar's notch, pointer and badge.
local function diamond(
	bar: Bar,
	parent: Instance,
	canvas: Canvas,
	x: number,
	y: number,
	half: number,
	color: Color3,
	opacity: number,
	z: number
): Frame
	local side = half * math.sqrt(2)
	local frame = rect(bar, parent, canvas, x, y, side, side, color, opacity, z)
	frame.Rotation = 45
	return frame
end

-- The meters' shield-shaped badge, `k` times its size about (x, y): a block over a
-- point (the pentagon (±0.13, 0.12), (±0.11, -0.035), (0, -0.14)).
local function badge(
	bar: Bar,
	parent: Instance,
	x: number,
	y: number,
	k: number,
	color: Color3,
	z: number
)
	rect(bar, parent, BOARD, x, y + 0.0425 * k, 0.24 * k, 0.155 * k, color, 1, z)
	diamond(bar, parent, BOARD, x, y - 0.035 * k, 0.105 * k, color, 1, z)
end

-- `protection_meter`: a rimmed badge and a fill bar; three charge sections mark pickup
-- armor apart from the continuous spawn timer. Returns the meter and its fill.
local function meter(bar: Bar, color: Color3, segmented: boolean, y: number): (Frame, Frame)
	local group = layer(bar.board, 13, y)
	group.Visible = false
	badge(bar, group, -0.8, 0, 1.3, METER_DARK, 1)
	badge(bar, group, -0.8, 0, 1, color, 2)
	rect(bar, group, BOARD, 0.16, 0, 1.42, 0.18, METER_DARK, 1, 1)
	local fill =
		rect(bar, group, BOARD, METER_FILL_X, 0, METER_FILL_WIDTH, 0.1, color, 1, 2, nil, true)
	if segmented then
		for _, share in { 1 / 3, 2 / 3 } do
			rect(
				bar,
				group,
				BOARD,
				METER_FILL_X + METER_FILL_WIDTH * share,
				0,
				0.035,
				0.12,
				METER_DARK,
				1,
				3
			)
		end
	end
	return group, fill
end

-- A rank chevron pointing up at (x, y): two arms (models.rs: (±0.16, -0.015..-0.075) up
-- to (0, 0.075..0.015)).
local CHEVRON_ARM_ANGLE = math.deg(math.atan2(0.09, 0.16))
local CHEVRON_ARM_LENGTH = 0.19
local CHEVRON_ARM_THICKNESS = 0.06 * math.cos(math.atan2(0.09, 0.16))
local function chevron(bar: Bar, parent: Instance, x: number, y: number): Frame
	local group = layer(parent, 16, y)
	group.Visible = false
	for _, side in { -1, 1 } do
		local arm = rect(
			bar,
			group,
			BOARD,
			x + side * 0.08,
			0,
			CHEVRON_ARM_LENGTH,
			CHEVRON_ARM_THICKNESS,
			RANK_GOLD,
			1,
			1
		)
		arm.Rotation = side * CHEVRON_ARM_ANGLE
	end
	return group
end

-- The bar already handles cover, distance and the flight into the cockpit.
-- Keep the same gold tab for either side, opposite the rank chevrons and
-- outside the team rim. At minimum bar size a name can sit just 3 px above it.
local function watchHunt(model: Model, bar: Bar): RBXScriptConnection
	local mark: TextLabel? = nil
	local function update()
		local hunted = model:GetAttribute("Hunted") == true
		if mark then
			mark.Visible = hunted
		elseif hunted then
			local tab = Instance.new("TextLabel")
			tab.Name = "AceHunt"
			tab.Text = "ACE"
			tab.FontFace = HudKit.BOLD
			tab.TextSize = 14
			tab.TextColor3 = BAR_DARK
			tab.BackgroundColor3 = HudKit.GOLD
			tab.BorderSizePixel = 0
			tab.AnchorPoint = Vector2.new(0, 0.5)
			local right = (BAR_RIM_WIDTH / 2 + BAR_EDGE_BAND - BOARD.left) / BOARD.width
			tab.Position = UDim2.new(right, 2, BOARD.top / BOARD.height, if bar.tag then 5 else 0)
			tab.Size = UDim2.fromOffset(30, 15)
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 3)
			corner.Parent = tab
			tint(bar, tab, "BackgroundTransparency", 1)
			tint(bar, tab, "TextTransparency", 1)
			tab.Parent = bar.board
			mark = tab
		end
	end
	update()
	return model:GetAttributeChangedSignal("Hunted"):Connect(update)
end

local function buildBar(model: Model): Bar
	local team = model:GetAttribute("Team") or 1
	local edgeColor = BAR_EDGE_COLORS[team] or BAR_EDGE_COLORS[1]
	-- In Studio recordings AlwaysOnTop can lose the entire billboard pass.
	-- Project at the original depth and keep the same cover fade and size.
	local board = Instance.new("Frame")
	board.Name = "TankBar"
	board.BackgroundTransparency = 1
	board.AnchorPoint = Vector2.new(0.5, BOARD.top / BOARD.height)
	board.Visible = false
	local bar = {
		team = team,
		board = board,
		paints = {},
		chevrons = {},
		fade = 0,
		appliedFade = -1,
		trailState = nil,
		ratio = -1,
		tone = nil,
		trailRatio = -1,
		rank = -1,
		shieldShare = -1,
		spawnShare = -1,
		spawnY = METER_LOW_Y,
		protectedSince = nil,
		lift = BAR_TOP + NAME_TAG_GAP,
		tag = nil,
		seen = frameNumber,
	} :: any

	-- Only enemies get the downward point, so shape still distinguishes the
	-- two sides when team colours are hard to tell apart.
	rect(bar, board, BOARD, 0, 0, BAR_RIM_WIDTH, BAR_RIM_HEIGHT, BAR_DARK, 0.9, 10, 0.08)
	local under = Instance.new("Frame")
	bar.pointer = under
	under.Name = "EnemyPointer"
	under.Visible = ownTeam ~= nil and team ~= ownTeam
	under.BackgroundTransparency = 1
	under.BorderSizePixel = 0
	under.ClipsDescendants = true
	under.AnchorPoint = Vector2.new(0.5, 0.5)
	under.ZIndex = 11
	place(under, BOARD, 0, UNDER_RIM.top - UNDER_RIM.height / 2, UNDER_RIM.width, UNDER_RIM.height)
	under.Parent = board
	diamond(bar, under, UNDER_RIM, 0, RIM_BOTTOM + 0.01, 0.24, BAR_DARK, 0.9, 1)
	diamond(bar, under, UNDER_RIM, 0, RIM_BOTTOM - 0.005, 0.165, edgeColor, 1, 2)
	-- The empty track, then the team's edge round the rim.
	rect(
		bar,
		board,
		BOARD,
		0,
		0,
		BAR_WIDTH + 0.06,
		BAR_FILL_HEIGHT + 0.06,
		BAR_TRACK,
		0.96,
		11,
		0.06
	)
	local edgeHole = BAR_RIM_HEIGHT - 0.02
	local edge = Instance.new("Frame")
	edge.BackgroundTransparency = 1
	edge.BorderSizePixel = 0
	edge.AnchorPoint = Vector2.new(0.5, 0.5)
	edge.ZIndex = 12
	place(edge, BOARD, 0, 0, BAR_RIM_WIDTH - 0.02, edgeHole)
	local edgeCorner = Instance.new("UICorner")
	edgeCorner.CornerRadius = UDim.new(0.07 / edgeHole, 0)
	edgeCorner.Parent = edge
	local stroke = Instance.new("UIStroke")
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.Color = edgeColor
	stroke.Thickness = 1
	stroke.Parent = edge
	tint(bar, stroke, "Transparency", 1)
	edge.Parent = board
	bar.edge = stroke
	-- The trail of the last hit, the fill with its sheen, and the segment notches.
	local fillLeft = -BAR_WIDTH / 2
	bar.trail = rect(
		bar,
		board,
		BOARD,
		fillLeft,
		0,
		BAR_WIDTH,
		BAR_FILL_HEIGHT,
		BAR_TRAIL,
		0.95,
		12,
		0.045,
		true
	)
	bar.trail.Visible = false
	local fill = rect(
		bar,
		board,
		BOARD,
		fillLeft,
		0,
		BAR_WIDTH,
		BAR_FILL_HEIGHT,
		HEALTHY_COLOR,
		1,
		13,
		0.045,
		true
	)
	fill.Visible = false
	local sheen = Instance.new("Frame")
	sheen.BorderSizePixel = 0
	sheen.BackgroundColor3 = Color3.new(1, 1, 1)
	sheen.AnchorPoint = Vector2.new(0, 0.5)
	sheen.Position = UDim2.fromScale(0.015 / BAR_WIDTH, 0.032 / BAR_FILL_HEIGHT)
	sheen.Size = UDim2.fromScale((BAR_WIDTH - 0.03) / BAR_WIDTH, 0.035 / BAR_FILL_HEIGHT)
	sheen.ZIndex = 14
	local sheenCorner = Instance.new("UICorner")
	sheenCorner.CornerRadius = UDim.new(0.5, 0)
	sheenCorner.Parent = sheen
	tint(bar, sheen, "BackgroundTransparency", 0.3)
	sheen.Parent = fill
	bar.fill = fill
	for i = 1, BAR_SEGMENTS - 1 do
		local x = fillLeft + BAR_WIDTH * i / BAR_SEGMENTS
		rect(bar, board, BOARD, x, 0, 0.032, BAR_FILL_HEIGHT + 0.02, BAR_DARK, 0.7, 15)
	end
	-- The meters over the bar and the rank chevrons beside it.
	bar.shield, bar.shieldFill = meter(bar, Config.Pickups.Shield.color, true, METER_LOW_Y)
	bar.spawn, bar.spawnFill = meter(bar, SPAWN_PROTECTION_COLOR, false, METER_LOW_Y)
	for i = 0, 2 do
		table.insert(bar.chevrons, chevron(bar, board, -1.2, 0.15 - i * 0.15))
	end
	-- A remote player's name sits above whichever meters are showing and
	-- shares their exact position and opacity, even during a camera flight.
	if not model:GetAttribute("IsBot") and model:GetAttribute("OwnerUserId") ~= player.UserId then
		local tag = Instance.new("Frame")
		tag.Name = "Nameplate"
		tag.BackgroundTransparency = 1
		tag.Size = UDim2.fromOffset(TAG_WIDTH, 18)
		tag.AnchorPoint = Vector2.new(0.5, 1)
		tag.Parent = board
		local label = HudKit.shadowed({
			Size = UDim2.fromScale(1, 1),
			TextSize = TAG_TYPE,
			TextColor3 = HudKit.mix(HudKit.teamColor(team), HudKit.WHITE, 0.55),
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = model:GetAttribute("DisplayName") or "",
			Parent = tag,
		}, 1.5, 0.6)
		tint(bar, label, "TextTransparency", 1)
		tint(bar, label.Parent :: Instance, "TextTransparency", 0.6)
		bar.tag = tag
	end
	bar.huntChanged = watchHunt(model, bar)
	board.Parent = barLayer
	return bar
end

-- `bar_scale`: the world scale of a bar `distance` metres from a lens with a vertical
-- span of `span` at unit depth, on a view `viewHeight` pixels tall.
local function barScale(distance: number, span: number, viewHeight: number): number
	local view = distance * span
	local far =
		math.clamp((distance - BAR_NEAR_DISTANCE) / (BAR_FAR_DISTANCE - BAR_NEAR_DISTANCE), 0, 1)
	far = far * far * (3 - 2 * far)
	local share = BAR_NEAR_SCREEN_SHARE + (BAR_MAX_SCREEN_SHARE - BAR_NEAR_SCREEN_SHARE) * far
	local cap = share * view / BAR_RIM_WIDTH
	local boost = if viewHeight > 0
		then math.clamp(BAR_REFERENCE_CSS_HEIGHT / viewHeight, 1, BAR_MAX_BOOST)
		else 1
	return math.max(math.min(1, cap) * boost, BAR_MIN_SCALE)
end

-- `BarTrail::update`: the trail's ratio at `time` toward the hull `ratio`.
local function stepTrail(trail: Trail, ratio: number, time: number): number
	local dt = math.clamp(time - trail.time, 0, 0.25)
	trail.time = time
	if ratio < trail.last then
		trail.hold = TRAIL_HOLD_SECONDS
	end
	trail.last = ratio
	if ratio >= trail.ratio then
		trail.ratio = ratio
		trail.hold = 0
	elseif trail.hold > 0 then
		trail.hold -= dt
	else
		trail.ratio = math.max(trail.ratio - TRAIL_DRAIN_PER_SECOND * dt, ratio)
	end
	return trail.ratio
end

local function applyFade(bar: Bar, fade: number)
	if math.abs(fade - bar.appliedFade) < 0.004 and (fade < 1 or bar.appliedFade == 1) then
		return
	end
	bar.appliedFade = fade
	for _, paint in bar.paints do
		(paint.object :: any)[paint.property] = 1 - paint.opacity * fade
	end
end

-- Cover ---------------------------------------------------------------------------------

-- The height (m) of a cover's top over the level plane, wherever its ground lies.
local function coverTop(def: Layout.Cover): number
	return def.h + Relief.height(def.x * M, def.z * M) / M
end

-- Cache both X bounds for the first rejection test on every bar. The
-- precise intersection still needs the centre and padded half-width.
local function addFootprint(model: Instance, def: Layout.Cover)
	local c, s = 1, 0
	if def.turn and def.turn ~= 0 then
		c, s = math.abs(math.cos(def.turn)), math.abs(math.sin(def.turn))
	end
	local hw = (def.w * c + def.d * s) / 2 + SIGHT_MARGIN
	table.insert(footprints, {
		model = model,
		x = def.x,
		z = def.z,
		h = coverTop(def),
		hw = hw,
		hd = (def.w * s + def.d * c) / 2 + SIGHT_MARGIN,
		x0 = def.x - hw,
		x1 = def.x + hw,
	})
end

local function rebuildFootprints(mapId: string?)
	table.clear(footprints)
	table.clear(shortCover)
	tallCount = 0
	local map = mapId and Layout.maps[mapId]
	if not map or not coverFolder then
		return
	end
	for _, model in (coverFolder :: Instance):GetChildren() do
		local id = model:GetAttribute("CoverId")
		local def = id and map.cover[id]
		if def and SOLID_COVER[def.kind] then
			if coverTop(def) <= SHORT_COVER then
				table.insert(shortCover, { model = model, def = def })
			else
				addFootprint(model, def)
			end
		end
	end
	tallCount = #footprints
end

local function refreshCover(mapId: string?)
	local arena = workspace:FindFirstChild("Arena")
	local current = arena and arena:FindFirstChild("Cover")
	if current ~= coverFolder then
		for _, connection in coverConnections do
			connection:Disconnect()
		end
		table.clear(coverConnections)
		coverFolder = current
		if current then
			local function dirty()
				coverDirty = true
			end
			table.insert(coverConnections, current.ChildAdded:Connect(dirty))
			table.insert(coverConnections, current.ChildRemoved:Connect(dirty))
		end
		coverDirty = true
	end
	if mapId ~= coverMap then
		coverMap = mapId
		coverDirty = true
	end
	if coverDirty then
		coverDirty = false
		rebuildFootprints(mapId)
	end
end

-- `sight_blocked`: whether solid cover hides the line from `eye` to `target` (metres).
local function sightBlocked(eye: Vector3, target: Vector3): boolean
	local ex: number, ey: number, ez: number = eye.X, eye.Y, eye.Z
	local dx: number, dy: number, dz: number = target.X - ex, target.Y - ey, target.Z - ez
	-- Expand the segment's bounds slightly so rounding at grazing edges
	-- leaves the decision to the exact intersection below.
	local minY = math.min(ey, target.Y) - SIGHT_EPSILON
	local minX, maxX =
		math.min(ex, target.X) - SIGHT_EPSILON, math.max(ex, target.X) + SIGHT_EPSILON
	local minZ, maxZ =
		math.min(ez, target.Z) - SIGHT_EPSILON, math.max(ez, target.Z) + SIGHT_EPSILON
	local limit = tallCount
	if minY < SHORT_COVER then
		if #shortCover > 0 then
			for _, entry in shortCover do
				addFootprint(entry.model, entry.def)
			end
			table.clear(shortCover)
		end
		limit = #footprints
	end
	for i = 1, limit do
		local cover = footprints[i]
		if
			cover.h <= minY
			or cover.x1 < minX
			or cover.x0 > maxX
			or cover.z + cover.hd < minZ
			or cover.z - cover.hd > maxZ
		then
			continue
		end
		local enter, leave = 0, 1
		local missed = false
		for axis = 1, 2 do
			local origin: number, delta: number, centre: number, half: number
			if axis == 1 then
				origin, delta, centre, half = ex, dx, cover.x, cover.hw
			else
				origin, delta, centre, half = ez, dz, cover.z, cover.hd
			end
			if math.abs(delta) < SIGHT_EPSILON then
				if math.abs(origin - centre) > half then
					missed = true
					break
				end
				continue
			end
			local a, b = (centre - half - origin) / delta, (centre + half - origin) / delta
			enter = math.max(enter, math.min(a, b))
			leave = math.min(leave, math.max(a, b))
			if enter > leave then
				missed = true
				break
			end
		end
		if not missed then
			-- The sight line's lowest point over the footprint.
			local lowest = ey + dy * (if dy < 0 then leave else enter)
			if lowest < cover.h and cover.model.Parent ~= nil then
				return true
			end
		end
	end
	return false
end

-- Hits and reloads ----------------------------------------------------------------------

-- Both sights use the same timer and paint. A hit briefly takes precedence
-- over the current reload without restarting it (view.rs update_player_indicators).
function WorldHud.reticleLook(t: number?)
	local time = t or now()
	return if confirmUntil > time
		then RETICLE_LOOKS.confirmed
		elseif reloadUntil > time then RETICLE_LOOKS.reloading
		else RETICLE_LOOKS.ready
end

-- The gun's reload after firing `weapon` (Weapons.luau `fireInterval`, a player's).
local function fireInterval(model: Model, weapon: string, rapid: boolean?): (number, number)
	local stats = Config.Weapons[weapon] or Config.Weapons.Standard
	local interval = stats.interval
	if rapid then
		interval *= Config.Combat.rapidReloadMultiplier
	end
	local rank = Config.rankFor(model:GetAttribute("Xp") or 0)
	return interval / (rank.fireRate * Config.Combat.playerFireRateMultiplier), rank.fireRate
end

local function listen()
	Net.remote("Shot").OnClientEvent:Connect(function(shot)
		local model = own
		if
			model
			and not shot.sidePellet
			and shot.shooter ~= nil
			and shot.shooter == model:GetAttribute("TankId")
		then
			reloadDuration, reloadRate = fireInterval(model, shot.weapon, shot.rapid)
			reloadUntil = now() + reloadDuration
		end
	end)
	-- Tanks.damage sends this only to the attacker, on enemy hull damage.
	-- A shield loss or another player's hit nearby must not confirm our shot.
	Net.remote("Effect").OnClientEvent:Connect(function(event)
		if event.kind == "playerHit" then
			confirmUntil = now() + HIT_CONFIRMATION_SECONDS
		end
	end)
end

-- Per frame ------------------------------------------------------------------------------

local function updateBars(camera: Camera, playing: boolean, dt: number, t: number)
	frameNumber += 1
	local tanks = workspace:FindFirstChild("Tanks")
	local eye = camera.CFrame.Position
	local span = 2 * math.tan(math.rad(camera.FieldOfView) / 2)
	local viewHeight = camera.ViewportSize.Y
	local blend = FirstPerson.seatBlend
	if tanks then
		for _, model in tanks:GetChildren() do
			if not model:IsA("Model") then
				continue
			end
			local hull = model.PrimaryPart
			if model:GetAttribute("Wreck") or not hull then
				continue
			end
			local bar = bars[model]
			if not bar then
				bar = buildBar(model)
				bars[model] = bar
			end
			bar.seen = frameNumber
			local board = bar.board
			if not playing then
				board.Visible = false
				continue
			end
			local viewer = model == own
			local height = if viewer then PLAYER_BAR_HEIGHT else BAR_HEIGHT
			local position = hull.Position
			local anchor = Relief.lift(Vector3.new(position.X, height * M, position.Z))

			-- The hull, its trail and the meters follow the tank even while hidden.
			local ratio = math.clamp(
				(model:GetAttribute("Health") or 0)
					/ math.max(1, model:GetAttribute("MaxHealth") or 1),
				0,
				1
			)
			local trailState = bar.trailState
			if not trailState then
				trailState = { ratio = ratio, last = ratio, hold = 0, time = t }
				bar.trailState = trailState
			end
			local trail = stepTrail(trailState :: Trail, ratio, t)
			local trailing = trail > ratio + 0.002
			bar.trail.Visible = trailing
			if trailing and math.abs(trail - bar.trailRatio) > 1e-4 then
				bar.trailRatio = trail
				bar.trail.Size =
					UDim2.fromScale(BAR_WIDTH * trail / BOARD.width, BAR_FILL_HEIGHT / BOARD.height)
			end
			if ratio ~= bar.ratio then
				bar.ratio = ratio
				bar.fill.Visible = ratio > 0
				bar.fill.Size =
					UDim2.fromScale(BAR_WIDTH * ratio / BOARD.width, BAR_FILL_HEIGHT / BOARD.height)
				local tone = if ratio <= 0.3
					then CRITICAL_COLOR
					elseif ratio <= 0.6 then WARNING_COLOR
					else HEALTHY_COLOR
				if tone ~= bar.tone then
					bar.tone = tone
					bar.fill.BackgroundColor3 = tone
				end
			end
			local rank = math.max(0, (model:GetAttribute("RankIndex") or 1) - 1)
			if rank ~= bar.rank then
				-- Tanks.earnExperience preserves the fraction loaded when a
				-- promotion speeds up the gun, including during the hit flash.
				if viewer and reloadUntil > t then
					local rate = Config.Ranks[rank + 1].fireRate
					local factor = reloadRate / rate
					reloadUntil = t + (reloadUntil - t) * factor
					reloadDuration *= factor
					reloadRate = rate
				end
				bar.rank = rank
				for i, mark in bar.chevrons do
					mark.Visible = i <= rank
				end
			end
			-- `protection_meters`: the shield's points of its capacity while it lasts,
			-- and the spawn protection's share of its seconds, raised over a shield.
			local shieldPoints = model:GetAttribute("Shield") or 0
			local shieldShown = (model:GetAttribute("ShieldTime") or 0) > 0 and shieldPoints > 0
			bar.shield.Visible = shieldShown
			local shieldShare = math.clamp(shieldPoints / Config.Combat.shieldCapacity, 0, 1)
			if shieldShare ~= bar.shieldShare then
				bar.shieldShare = shieldShare
				bar.shieldFill.Size = UDim2.fromScale(
					METER_FILL_WIDTH * shieldShare / BOARD.width,
					0.1 / BOARD.height
				)
			end
			local protected = model:GetAttribute("Protected") == true
			if protected and not bar.protectedSince then
				bar.protectedSince = t
			elseif not protected then
				bar.protectedSince = nil
			end
			bar.spawn.Visible = protected
			if protected then
				local share = math.clamp(
					1 - (t - (bar.protectedSince :: number)) / Config.Match.spawnProtection,
					0,
					1
				)
				if math.abs(share - bar.spawnShare) > 1e-3 then
					bar.spawnShare = share
					bar.spawnFill.Size =
						UDim2.fromScale(METER_FILL_WIDTH * share / BOARD.width, 0.1 / BOARD.height)
				end
				local spawnY = if shieldShown then METER_HIGH_Y else METER_LOW_Y
				if spawnY ~= bar.spawnY then
					bar.spawnY = spawnY
					bar.spawn.Position = UDim2.fromScale(0, -spawnY / BOARD.height)
				end
			end
			bar.lift = (
				if protected
					then bar.spawnY + METER_TOP
					elseif shieldShown then METER_LOW_Y + METER_TOP
					else BAR_TOP
			) + NAME_TAG_GAP

			-- The camera flies through the player's bar on the way into the turret, and
			-- solid cover hides a bar behind it.
			local shown = not (viewer and blend > 0)
			local fade = 0
			if shown then
				local visible = not sightBlocked(eye / M, anchor / M)
				fade = approach(bar.fade, if visible then 1 else 0, BAR_FADE_RATE, dt)
			end
			bar.fade = fade
			local point, inView = camera:WorldToViewportPoint(anchor)
			board.Visible = inView and fade > 0.02
			if not board.Visible then
				continue
			end
			applyFade(bar, fade)
			local size = barScale((anchor - eye).Magnitude / M, span, viewHeight)
			local pixels = math.max(
				BAR_MIN_WIDTH_PIXELS / BAR_RIM_WIDTH,
				size * M * viewHeight / (point.Z * span)
			)
			board.Size = UDim2.fromOffset(BOARD.width * pixels, BOARD.height * pixels)
			board.Position = UDim2.fromOffset(point.X, point.Y)
			local edgeThickness = math.max(BAR_MIN_EDGE_PIXELS, BAR_EDGE_BAND * pixels)
			if math.abs(edgeThickness - (bar.shownEdge or -1)) > 0.2 then
				bar.shownEdge = edgeThickness
				bar.edge.Thickness = edgeThickness
			end
			if bar.tag then
				bar.tag.Position = UDim2.fromScale(0.5, (BOARD.top - bar.lift) / BOARD.height)
			end
		end
	end
	for model, bar in bars do
		if bar.seen ~= frameNumber then
			bar.huntChanged:Disconnect()
			bar.board:Destroy()
			bars[model] = nil
		end
	end
end

local function updateRing(dt: number, confirmed: boolean)
	local alive = ownAlive()
	if alive and not wasAlive then
		spawnCue = SPAWN_CUE_SECONDS
	end
	wasAlive = alive
	spawnCue = math.max(spawnCue - dt, 0)
	local seated = FirstPerson.inFirstPerson
	local visible = alive and not seated
	ringRim.Visible = visible
	ringPaint.Visible = visible
	local pulseVisible = visible and spawnCue > 0
	pulse.Visible = pulseVisible
	if not visible then
		return
	end
	local model = own :: Model
	local hull = model.PrimaryPart :: BasePart
	ringAnchor.CFrame = Relief.lay(hull.Position.X, hull.Position.Z, RING_RIM.outer * ringScale)
	-- The ring grows with the vehicle but keeps its heights over the spawn pads.
	local vehicle = model:GetAttribute("Vehicle") or "Balanced"
	local scale = (VEHICLE_SCALE[vehicle] or VEHICLE_SCALE.Balanced) * M
	if confirmed then
		scale *= RING_HIT_SCALE
	end
	if scale ~= ringScale then
		ringScale = scale
		setRing(ringRim, RING_RIM.inner * scale, RING_RIM.outer * scale)
		setRing(ringPaint, RING_PAINT.inner * scale, RING_PAINT.outer * scale)
	end
	if pulseVisible then
		-- `spawn_pulse`: each pulse spreads to three times its size as it fades.
		local phase = (SPAWN_CUE_SECONDS - spawnCue) % SPAWN_PULSE_SECONDS
		local size = (1 + phase * 2) * M
		local opacity = math.min(spawnCue, 1) * (1 - phase / SPAWN_PULSE_SECONDS)
		setRing(pulse, PULSE.inner * size, PULSE.outer * size)
		pulse.Transparency = 1 - opacity
	end
end

-- Whether the pointer is over a button of the HUD, which keeps the cursor to press it.
local function overButton(location: Vector2): boolean
	local inset = GuiService:GetGuiInset()
	local at = location - inset
	for _, object in playerGui:GetGuiObjectsAtPosition(at.X, at.Y) do
		if object:IsA("GuiButton") or object:IsA("TextBox") then
			return true
		end
	end
	return false
end

local function setCursorHidden(hidden: boolean)
	if hidden then
		if UserInputService.MouseIconEnabled then
			UserInputService.MouseIconEnabled = false
		end
		cursorHidden = true
	elseif cursorHidden then
		cursorHidden = false
		-- First person keeps the mouse locked and hidden itself (Camera.luau).
		if UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
			UserInputService.MouseIconEnabled = true
		end
	end
end

local function pointerAims(): boolean
	if Controls.path or Controls.phone(workspace.CurrentCamera.ViewportSize) then
		return false
	end
	local last = UserInputService:GetLastInputType()
	return last ~= Enum.UserInputType.Touch and string.sub(last.Name, 1, 7) ~= "Gamepad"
end

-- Return whether the player ring should carry the hit cue in the absence of a sight.
local function updateReticle(camera: Camera, playing: boolean, t: number, dt: number): boolean
	local overhead = not FirstPerson.enabled and FirstPerson.seatBlend == 0
	local menuOpen = GuiService.MenuIsOpen or (Camera.menuOpen ~= nil and Camera.menuOpen())
	local aiming = playing and ownAlive() and overhead and not menuOpen
	local settings = Config.Camera
	local focus = camera.Focus.Position
	local above = camera.CFrame.Position.Y - Relief.height(focus.X, focus.Z)
	local zoom = (above / M - settings.followHeight) / settings.height
	local scale = math.clamp(zoom / settings.zoom, RETICLE_ZOOM_RANGE[1], RETICLE_ZOOM_RANGE[2])
	local charge = if reloadUntil > t
		then 1 - math.min(1, (reloadUntil - t) / reloadDuration)
		else 1
	AimLine.update(lineAnchor, if aiming then Controls.path else nil, scale, charge, dt)
	local visible = aiming and pointerAims()
	if center.Visible ~= visible then
		showSight(outline, visible)
		showSight(ink, visible)
		center.Visible = visible
	end
	if not visible then
		setCursorHidden(false)
		return aiming and confirmUntil > t
	end
	local location = UserInputService:GetMouseLocation()
	if (location - lastMouseLocation).Magnitude > 1 or t - lastOverButtonAt > 0.15 then
		lastMouseLocation = location
		lastOverButtonAt = t
		cachedOverButton = overButton(location)
	end
	setCursorHidden(not cachedOverButton)
	-- The pointer's point on the aiming plane; a ray that misses it keeps the last one.
	local ray = camera:ViewportPointToRay(location.X, location.Y)
	aimPoint = Relief.pick(ray.Origin, ray.Direction, AIM_PLANE_HEIGHT) or aimPoint
	local at = Relief.lift(Vector3.new(aimPoint.X, RETICLE_HEIGHT, aimPoint.Z))
	reticleAnchor.CFrame = CFrame.new(camera.CFrame.Position:Lerp(at, AimLine.DEPTH))
		* Relief.lean(aimPoint.X, aimPoint.Z)

	local look = WorldHud.reticleLook(t)
	if look ~= paintedLook then
		paintedLook = look
		paintSight(ink, look.ink, 1 - look.opacity)
		center.Color3 = look.center
		center.Transparency = 1 - look.opacity
	end
	scale *= OVERHEAD_RETICLE_SCALE * look.scale * AimLine.DEPTH
	if math.abs(scale - reticleScale) > 0.002 then
		reticleScale = scale
		sizeSight(outline, RETICLE_OUTLINE, scale, 0)
		sizeSight(ink, RETICLE_INK, scale, FLAT * 1.1)
		local radius = RETICLE_CENTER_RADIUS * scale * M
		setRing(center, 0, radius)
		center.CFrame = LIE_FLAT
	end
	return false
end

local function update(dt: number)
	local camera = workspace.CurrentCamera
	local match = ReplicatedStorage:FindFirstChild("Match")
	-- Only Solo can pause. Freeze the same clock for shots and HUD timers
	-- so opening the menu cannot finish the gun's reload.
	if match and match:GetAttribute("Paused") then
		pausedAt = pausedAt or os.clock()
	elseif pausedAt then
		pausedSeconds += os.clock() - pausedAt
		pausedAt = nil
	end
	local t = now()
	local playing = match == nil or match:GetAttribute("Phase") == "playing"
	refreshCover(match and match:GetAttribute("MapId"))
	local found = findOwn()
	if found ~= own then
		own = found
		-- Tanks.spawn gives every new life a loaded gun.
		reloadUntil, confirmUntil = 0, 0
	end
	if own then
		-- Other bars can arrive before our tank. A new round can also
		-- move us to the opposite team, but a model keeps its side for life.
		local team = own:GetAttribute("Team")
		if team and team ~= ownTeam then
			ownTeam = team
			for _, bar in bars do
				bar.pointer.Visible = bar.team ~= team
			end
		end
	end
	updateBars(camera, playing and ownTeam ~= nil, dt, t)
	local ringHit = updateReticle(camera, playing, t, dt)
	updateRing(dt, ringHit)
end

function WorldHud.init()
	playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	barLayer = Instance.new("ScreenGui")
	barLayer.Name = "TankBars"
	barLayer.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	barLayer.ResetOnSpawn = false
	barLayer.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	barLayer.Parent = playerGui
	folder = Instance.new("Folder")
	folder.Name = "WorldHud"
	folder.Parent = workspace

	-- The ring and pulse are depth-tested, so the hull covers their inner edge.
	ringAnchor = anchorPart("PlayerRing")
	ringRim = ring(ringAnchor, RING_RIM.color)
	ringRim.CFrame = CFrame.new(0, RING_RIM.height * M, 0) * LIE_FLAT
	ringPaint = ring(ringAnchor, RING_PAINT.color)
	ringPaint.CFrame = CFrame.new(0, RING_PAINT.height * M, 0) * LIE_FLAT
	pulse = ring(ringAnchor, PULSE.color)
	pulse.CFrame = CFrame.new(0, PULSE.height * M, 0) * LIE_FLAT
	for _, object in { ringRim, ringPaint, pulse } do
		object.Visible = false
	end

	-- The reticle draws over everything: the dark outline, the ink, then its centre.
	lineAnchor = anchorPart("AimLine")
	reticleAnchor = anchorPart("Reticle")
	outline = sight(reticleAnchor, RETICLE_OUTLINE.color)
	ink = sight(reticleAnchor, RETICLE_LOOKS.ready.ink)
	center = ring(reticleAnchor, RETICLE_LOOKS.ready.center)
	showSight(outline, false)
	showSight(ink, false)
	center.Visible = false

	listen()
	-- After the camera has placed itself, so bars face and size for this frame's view.
	RunService:BindToRenderStep("SloppyTanksWorldHud", Enum.RenderPriority.Camera.Value + 2, update)
end

return WorldHud
