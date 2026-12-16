--!strict
-- The dialogs’ softened arena and the respawn glow.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PerfTier = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("PerfTier"))

local BackdropArt = require(script.Parent.BackdropArt)
local HudArt = require(script.Parent.HudArt)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create

local HudBackdrop = {}

-- Texels across a wash's picture: its fades are slow, which the image's filtering
-- carries between them.
local WASH_TEXELS = 96

-- A wash's picture over a box: `stops` ({share, colour, opacity}) out to radii of
-- `radiusX`, `radiusY` shares of the box (BackdropArt.wash), as an image filling `size`
-- at `position` (both UDim2, so it follows its parent's size).
local function wash(
	parent: Instance,
	key: string,
	position: UDim2,
	size: UDim2,
	radiusX: number,
	radiusY: number,
	stops: { BackdropArt.Stop },
	vignette: boolean
): ImageLabel
	local label = create("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = position,
		Size = size,
		Parent = parent,
	})
	HudArt.paint(label, "wash:" .. key, function()
		return BackdropArt.wash(WASH_TEXELS, radiusX, radiusY, stops, vignette)
	end)
	return label
end

-- The dialogs' backdrop -----------------------------------------------------------------

-- The arena behind a dialog (`dim_backdrop`): a vignette from `#071224` at 24% in the
-- middle to `#030812` at 77% at radii of 70% of the screen, holding past them.
local DIM_STOPS = { { 0, 0x071224, 0.24 }, { 1, 0x030812, 0.77 } }
local DIM_RADII = 0.7
-- The page's `backdrop-filter: blur(2px) saturate(0.9)` (BACKDROP_BLUR_CSS_PX,
-- BACKDROP_SATURATION): Roblox's blur size for that Gaussian, and the saturation as a
-- colour correction's offset.
local BLUR_SIZE = 4
local BACKDROP_SATURATION = 0.9

-- The backdrops showing now, and the camera effects they share. The effects live under
-- the camera: Look keeps the world's Lighting free of blur.
local shownDims: { [GuiObject]: boolean } = {}
local blur: BlurEffect? = nil
local grade: ColorCorrectionEffect? = nil

local function refreshBlur()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	if not blur then
		blur = create("BlurEffect", { Name = "DialogBlur", Size = BLUR_SIZE, Enabled = false })
		grade = create("ColorCorrectionEffect", {
			Name = "DialogSaturation",
			Saturation = BACKDROP_SATURATION - 1,
			Enabled = false,
		})
	end
	local on = next(shownDims) ~= nil
	local blurOn = on and PerfTier.current().dialogBlur
	local blurEffect = blur :: BlurEffect
	local gradeEffect = grade :: ColorCorrectionEffect
	blurEffect.Parent = camera
	blurEffect.Enabled = blurOn
	gradeEffect.Parent = camera
	gradeEffect.Enabled = on
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(refreshBlur)
PerfTier.onChange(refreshBlur)

-- Makes `backdrop` (a full-screen frame or button a dialog shows behind it) the arena's
-- softening: the vignette over it, and the blur and the dimmed colour while it shows.
function HudBackdrop.dim(backdrop: GuiObject)
	backdrop.BackgroundTransparency = 1
	wash(
		backdrop,
		"dialog-dim",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromScale(1, 1),
		DIM_RADII,
		DIM_RADII,
		DIM_STOPS,
		true
	)
	local function follow()
		shownDims[backdrop] = if backdrop.Visible and backdrop.Parent then true else nil
		refreshBlur()
	end
	backdrop:GetPropertyChangedSignal("Visible"):Connect(follow)
	backdrop.AncestryChanged:Connect(follow)
	follow()
end

-- The respawn card's glow ------------------------------------------------------------

-- A dark red glow rising from the screen's bottom edge behind the card: round the
-- bottom's middle, radii of 90% of the screen's width and 60% of its height, `#3a050c`
-- at 33% fading out by 70% of them.
local RESPAWN_GLOW = { { 0, 0x3a050c, 0.33 }, { 0.7, 0x3a050c, 0 } }

-- The glow under `parent`'s other pieces (the original paints it on the background
-- layer, under the HUD), shown while `card` is.
function HudBackdrop.respawnGlow(parent: Instance, card: GuiObject): ImageLabel
	local glow = wash(
		parent,
		"respawn-glow",
		UDim2.fromScale(0.5, 1),
		UDim2.fromScale(1.8, 1.2),
		0.5,
		0.5,
		RESPAWN_GLOW,
		false
	)
	glow.Name = "RespawnGlow"
	glow.ZIndex = 0
	local function follow()
		glow.Visible = card.Visible
	end
	card:GetPropertyChangedSignal("Visible"):Connect(follow)
	follow()
	return glow
end

return HudBackdrop
