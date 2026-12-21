-- What first person adds to the screen beneath the HUD (crates/desktop/src/ui/hud.rs
-- `hud`, crates/render/src/presentation/models.rs `reticle`, view.rs): the cockpit's
-- vignette, darkest in the corners round an optical centre a little above the middle;
-- the reticle floating on the shell lane with the overhead sight's reload and hit
-- feedback; and pickups faded so tanks behind them stay visible.
-- The toolbar's lit eye, the hull compass and the shorter kill feed are the HUD's.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local FirstPerson = require(script.Parent.FirstPerson)
local HudArt = require(script.Parent.HudArt)
local HudKit = require(script.Parent.HudKit)
local WorldHud = require(script.Parent.WorldHud)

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
local VIGNETTE_TEXELS = 96
local vignetteBuilt = false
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

local vignette: Frame
local reticle: Frame
local reticleScale: UIScale
local inkRing: UIStroke
local inkTicks: { Frame }
local center: Frame
local paintedLook: typeof(WorldHud.reticleLook())? = nil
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

-- Single 96x96 EditableImage vignette painted lazily on first entry into first-person:
-- 1 draw call instead of 64 full-screen gradient strips, and zero cost in overhead play.
local function buildVignette()
	if vignetteBuilt then
		return
	end
	vignetteBuilt = true
	local label = create("ImageLabel", {
		Name = "VignetteImage",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = vignette,
	})
	HudArt.paint(label, "cockpit-vignette", function()
		local size = VIGNETTE_TEXELS
		local pixels = buffer.create(size * size * 4)
		local cx, cy = VIGNETTE_CENTER.X, VIGNETTE_CENTER.Y
		local rx, ry = VIGNETTE_RADII.X, VIGNETTE_RADII.Y
		for row = 0, size - 1 do
			local b = ((row + 0.5) / size - cy) / ry
			local b2 = b * b
			local base = row * size
			for col = 0, size - 1 do
				local a = ((col + 0.5) / size - cx) / rx
				local opacity, color = vignetteAt(math.sqrt(a * a + b2))
				local at = (base + col) * 4
				buffer.writeu8(pixels, at, math.round(color.R * 255))
				buffer.writeu8(pixels, at + 1, math.round(color.G * 255))
				buffer.writeu8(pixels, at + 2, math.round(color.B * 255))
				buffer.writeu8(pixels, at + 3, math.round(opacity * 255))
			end
		end
		return { width = size, height = size, pixels = pixels }
	end)
end

-- One paint of the reticle: its ring and four ticks.
local function reticleLayer(layer: { ring: { number }, tick: { number }, color: Color3 })
	local k = RETICLE_BUILD_UNIT
	local inner, outer = layer.ring[1], layer.ring[2]
	local stroke = HudKit.stroke(layer.color, (outer - inner) * k)
	local ticks = {}
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(2 * inner * k, 2 * inner * k),
		Parent = reticle,
	}, { HudKit.round(), stroke })
	local length, width = layer.tick[1], layer.tick[2]
	for _, side in { Vector2.new(-1, 0), Vector2.new(1, 0), Vector2.new(0, -1), Vector2.new(0, 1) } do
		local size = if side.X ~= 0 then Vector2.new(length, width) else Vector2.new(width, length)
		local tick = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = layer.color,
			BorderSizePixel = 0,
			Position = UDim2.new(0.5, side.X * TICK_REACH * k, 0.5, side.Y * TICK_REACH * k),
			Size = UDim2.fromOffset(size.X * k, size.Y * k),
			Parent = reticle,
		})
		table.insert(ticks, tick)
	end
	return stroke, ticks
end

function HudCockpit.init(parent: Instance, hud: ScreenGui): ScreenGui
	local gui = create("ScreenGui", {
		Name = "SloppyTanksCockpit",
		DisplayOrder = 0,
		IgnoreGuiInset = true,
		ResetOnSpawn = false,
		ScreenInsets = Enum.ScreenInsets.None,
		ClipToDeviceSafeArea = false,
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
	local span = 2 * (TICK_REACH + OUTLINE.tick[1] / 2) * RETICLE_BUILD_UNIT
	reticle = create("Frame", {
		Name = "Reticle",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(span, span),
		Visible = false,
		-- The sight uses WorldToViewportPoint, relative to the device-safe area.
		Parent = hud,
	})
	reticleScale = create("UIScale", { Parent = reticle })
	reticleLayer(OUTLINE)
	inkRing, inkTicks = reticleLayer(INK)
	center = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = DOT.color,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(
			2 * DOT.radius * RETICLE_BUILD_UNIT,
			2 * DOT.radius * RETICLE_BUILD_UNIT
		),
		Parent = reticle,
	}, { HudKit.round() })
	return gui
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
	if cockpit and not vignetteBuilt then
		buildVignette()
	end
	if vignette.Visible ~= cockpit then
		vignette.Visible = cockpit
	end
	local sight = if cockpit then FirstPerson.reticle else nil
	local sightShown = sight ~= nil
	if reticle.Visible ~= sightShown then
		reticle.Visible = sightShown
	end
	if sight then
		local look = WorldHud.reticleLook()
		if paintedLook ~= look then
			paintedLook = look
			inkRing.Color = look.ink
			inkRing.Transparency = 1 - look.opacity
			for _, tick in inkTicks do
				tick.BackgroundColor3 = look.ink
				tick.BackgroundTransparency = 1 - look.opacity
			end
			center.BackgroundColor3 = look.center
			center.BackgroundTransparency = 1 - look.opacity
		end
		reticle.Position = UDim2.fromOffset(sight.position.X, sight.position.Y)
		reticleScale.Scale = sight.unit * look.scale / RETICLE_BUILD_UNIT
	end
	fadePickups(FirstPerson.inFirstPerson, dt)
end

return HudCockpit
