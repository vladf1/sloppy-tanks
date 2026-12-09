-- What first person adds to the screen beneath the HUD (crates/desktop/src/ui/hud.rs
-- `hud`, crates/render/src/presentation/models.rs `reticle`, view.rs): the cockpit's
-- vignette, darkest in the corners round an optical centre a little above the middle;
-- the reticle floating on the shell lane, which the overhead view has none of (the
-- mouse's own cursor aims there); and pickups faded so tanks behind them stay visible.
-- The toolbar's lit eye, the hull compass and the shorter kill feed are the HUD's.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local FirstPerson = require(script.Parent.FirstPerson)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

local HudCockpit = {}

-- The vignette (`paint::vignette_at` in hud.rs): its centre as a share of the screen,
-- its radii as shares of the screen's width and height, and its radial stops (share of
-- the radii, colour, opacity); past the last stop it keeps the last's. Roblox gradients
-- are linear, so it is drawn as horizontal strips, each a gradient along its row. In
-- shares of the screen it is the same at every size.
local VIGNETTE_CENTER = Vector2.new(0.5, 0.46)
local VIGNETTE_RADII = Vector2.new(0.8, 0.76)
local VIGNETTE_STOPS = {
	{ 0.66, hex(0x0a121a), 0 },
	{ 0.9, hex(0x0a121a), 0.6 },
	{ 1, hex(0x05090d), 0.8 },
}
local VIGNETTE_STRIPS = 64
local EDGE_CLEARANCE = 1e-3
-- The reticle (`reticle_layer`) in its model units: the dark outline's ring (inner,
-- outer radius) and ticks (length, width), the ink's, the ticks' distance from the
-- middle, and the centre dot's radius. Ink and centre are the ready look's colours.
local OUTLINE = { ring = { 0.35, 0.69 }, tick = { 0.49, 0.24 }, color = hex(0x081626) }
local INK = { ring = { 0.445, 0.585 }, tick = { 0.31, 0.095 }, color = hex(0xfff9da) }
local TICK_REACH = 0.83
local DOT = { radius = 0.075, color = hex(0xffdf38) }
-- The reticle is built at this many pixels per model unit and scaled to the frame's.
local RETICLE_BUILD_UNIT = 100
-- How often (seconds) the field is searched for pickups to fade.
local PICKUP_SCAN_SECONDS = 0.25

local gui: ScreenGui
local vignette: Frame
local reticle: Frame
local reticleScale: UIScale
local faded: { [BasePart]: boolean } = {}
local scanClock = math.huge

-- The vignette's opacity and colour at a share of its radii.
local function vignetteAt(share: number): (number, Color3)
	local first = VIGNETTE_STOPS[1]
	if share <= first[1] then
		return first[3], first[2]
	end
	for index = 2, #VIGNETTE_STOPS do
		local stop = VIGNETTE_STOPS[index]
		if share <= stop[1] then
			local before = VIGNETTE_STOPS[index - 1]
			local t = (share - before[1]) / (stop[1] - before[1])
			return before[3] + (stop[3] - before[3]) * t, before[2]:Lerp(stop[2], t)
		end
	end
	local last = VIGNETTE_STOPS[#VIGNETTE_STOPS]
	return last[3], last[2]
end

-- One row's gradient: keypoints at the screen's edges, where the row crosses each
-- stop's ellipse, and halfway between those (the opacity follows a square root there).
local function stripGradient(rowShare: number): UIGradient?
	local cx, rx = VIGNETTE_CENTER.X, VIGNETTE_RADII.X
	local b = (rowShare - VIGNETTE_CENTER.Y) / VIGNETTE_RADII.Y
	local cuts = { 0, 1 }
	for _, stop in VIGNETTE_STOPS do
		if stop[1] > math.abs(b) then
			local reach = rx * math.sqrt(stop[1] * stop[1] - b * b)
			for _, x in { cx - reach, cx + reach } do
				-- Clear of the edges, whose keypoints a gradient needs at exactly 0 and 1.
				if x > EDGE_CLEARANCE and x < 1 - EDGE_CLEARANCE then
					table.insert(cuts, x)
				end
			end
		end
	end
	table.sort(cuts)
	local times = {}
	for index, x in cuts do
		if index > 1 then
			local previous = cuts[index - 1]
			if x - previous < 1e-4 then
				continue
			end
			table.insert(times, (previous + x) / 2)
		end
		table.insert(times, x)
	end
	local colors, alphas = {}, {}
	local darkest = 0
	for _, x in times do
		local a = (x - cx) / rx
		local opacity, color = vignetteAt(math.sqrt(a * a + b * b))
		darkest = math.max(darkest, opacity)
		table.insert(colors, ColorSequenceKeypoint.new(x, color))
		table.insert(alphas, NumberSequenceKeypoint.new(x, 1 - opacity))
	end
	if darkest <= 0 then
		return nil
	end
	return create("UIGradient", {
		Color = ColorSequence.new(colors),
		Transparency = NumberSequence.new(alphas),
	})
end

local function buildVignette()
	for row = 0, VIGNETTE_STRIPS - 1 do
		local gradient = stripGradient((row + 0.5) / VIGNETTE_STRIPS)
		if gradient then
			create("Frame", {
				BackgroundColor3 = HudKit.WHITE,
				BorderSizePixel = 0,
				Position = UDim2.fromScale(0, row / VIGNETTE_STRIPS),
				Size = UDim2.fromScale(1, 1 / VIGNETTE_STRIPS),
				Parent = vignette,
			}, { gradient })
		end
	end
end

-- One paint of the reticle: its ring and four ticks.
local function reticleLayer(layer: { ring: { number }, tick: { number }, color: Color3 })
	local k = RETICLE_BUILD_UNIT
	local inner, outer = layer.ring[1], layer.ring[2]
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(2 * inner * k, 2 * inner * k),
		Parent = reticle,
	}, { HudKit.round(), HudKit.stroke(layer.color, (outer - inner) * k) })
	local length, width = layer.tick[1], layer.tick[2]
	for _, side in { Vector2.new(-1, 0), Vector2.new(1, 0), Vector2.new(0, -1), Vector2.new(0, 1) } do
		local size = if side.X ~= 0 then Vector2.new(length, width) else Vector2.new(width, length)
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = layer.color,
			BorderSizePixel = 0,
			Position = UDim2.new(0.5, side.X * TICK_REACH * k, 0.5, side.Y * TICK_REACH * k),
			Size = UDim2.fromOffset(size.X * k, size.Y * k),
			Parent = reticle,
		})
	end
end

function HudCockpit.init(parent: Instance)
	gui = create("ScreenGui", {
		Name = "SloppyTanksCockpit",
		DisplayOrder = 0,
		IgnoreGuiInset = true,
		ResetOnSpawn = false,
		ScreenInsets = Enum.ScreenInsets.None,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = parent,
	})
	vignette = create("Frame", {
		Name = "Vignette",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = gui,
	})
	buildVignette()
	local span = 2 * (TICK_REACH + OUTLINE.tick[1] / 2) * RETICLE_BUILD_UNIT
	reticle = create("Frame", {
		Name = "Reticle",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(span, span),
		Visible = false,
		Parent = gui,
	})
	reticleScale = create("UIScale", { Parent = reticle })
	reticleLayer(OUTLINE)
	reticleLayer(INK)
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = DOT.color,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(
			2 * DOT.radius * RETICLE_BUILD_UNIT,
			2 * DOT.radius * RETICLE_BUILD_UNIT
		),
		Parent = reticle,
	}, { HudKit.round() })
end

-- Fade the field's pickups while seated, and restore them otherwise.
local function fadePickups(seated: boolean, dt: number)
	if not seated then
		if next(faded) then
			for part in faded do
				part.LocalTransparencyModifier = 0
			end
			table.clear(faded)
		end
		scanClock = math.huge
		return
	end
	scanClock += dt
	if scanClock < PICKUP_SCAN_SECONDS then
		return
	end
	scanClock = 0
	local arena = workspace:FindFirstChild("Arena")
	if not arena then
		return
	end
	local fade = 1 - Config.FirstPerson.pickupOpacity
	for _, child in arena:GetChildren() do
		if child:IsA("Model") and string.sub(child.Name, 1, 7) == "Supply_" then
			for _, part in child:GetDescendants() do
				if part:IsA("BasePart") and not faded[part] then
					part.LocalTransparencyModifier = fade
					faded[part] = true
				end
			end
		end
	end
	for part in faded do
		if not part.Parent then
			faded[part] = nil
		end
	end
end

-- `cockpit` while the view heads into the turret during a battle.
function HudCockpit.update(cockpit: boolean, dt: number)
	vignette.Visible = cockpit
	local sight = FirstPerson.reticle
	reticle.Visible = sight ~= nil
	if sight then
		reticle.Position = UDim2.fromOffset(sight.position.X, sight.position.Y)
		reticleScale.Scale = sight.unit / RETICLE_BUILD_UNIT
	end
	fadePickups(FirstPerson.inFirstPerson, dt)
end

return HudCockpit
