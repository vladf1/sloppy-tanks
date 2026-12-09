--!strict
-- What lies behind the menus: Battle Setup's dusk battlefield (crates/desktop/src/ui/
-- backdrop.rs), the dialogs' softened arena (menus.rs `dim_backdrop`, with the
-- renderer's backdrop blur, crates/render/src/gpu/mod.rs) and the red glow rising behind
-- the respawn card (respawn.rs `card`). Shapes Roblox's GUI cannot draw are pictures
-- BackdropArt computes, which HudArt makes once and every user shares.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local PerfTier = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("PerfTier"))

local BackdropArt = require(script.Parent.BackdropArt)
local HudArt = require(script.Parent.HudArt)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create
local hex = HudKit.hex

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

-- A radial gradient (`paint::radial`) round `center` (shares of the parent) with radii
-- `radii` (shares of the parent's width and height): its picture spans the radii's box.
local function radial(
	parent: Instance,
	key: string,
	center: Vector2,
	radii: Vector2,
	stops: { BackdropArt.Stop }
): ImageLabel
	return wash(
		parent,
		key,
		UDim2.fromScale(center.X, center.Y),
		UDim2.fromScale(2 * radii.X, 2 * radii.Y),
		0.5,
		0.5,
		stops,
		false
	)
end

-- The size of `parent` in its own units: the HUD layer's CSS pixels before its UIScale,
-- which its Size gives once the HUD lays it out.
local function unitsOf(parent: GuiObject): Vector2
	local size = parent.Size
	if size.X.Scale == 0 and size.Y.Scale == 0 and size.X.Offset > 0 and size.Y.Offset > 0 then
		return Vector2.new(size.X.Offset, size.Y.Offset)
	end
	return parent.AbsoluteSize
end

-- Battle Setup's backdrop --------------------------------------------------------------

-- The sky (`sky_mesh`): night overhead to a warm horizon, then a glow at the top, the
-- horizon's warmth and the low sun, each round a point (shares of the screen) with its
-- radii (shares of its width and height) and its stops.
local SKY = {
	{ 0, hex(0x060c1a) },
	{ 0.42, hex(0x0f2347) },
	{ 0.6, hex(0x2a3d6b) },
	{ 0.7, hex(0x5a4a6a) },
	{ 0.78, hex(0x1a2338) },
	{ 1, hex(0x1a2338) },
}
local SKY_GLOWS = {
	{
		key = "sky-top",
		center = Vector2.new(0.5, 0),
		radii = Vector2.new(0.7, 0.6),
		stops = { { 0, 0x1d3f7a, 0.4 }, { 0.7, 0x1d3f7a, 0 } },
	},
	{
		key = "sky-horizon",
		center = Vector2.new(0.5, 0.7),
		radii = Vector2.new(0.9, 0.45),
		stops = { { 0, 0xff7a3d, 0.18 }, { 0.75, 0xff7a3d, 0 } },
	},
	{
		key = "sky-sun",
		center = Vector2.new(0.5, 0.66),
		radii = Vector2.new(0.55, 0.3),
		stops = { { 0, 0xffb35c, 0.33 }, { 0.7, 0xffb35c, 0 } },
	},
}

-- Searchlights (`.backdrop-beams i`): their foot above the screen's foot (a share of its
-- height), width at the top (CSS px), height (a share of the screen's), the swing
-- between their angles in degrees, colour and strength; each light's distance in from
-- the screen's left (a share of its width), its sweep's period and the time it starts
-- into it (seconds), and whether it sweeps the other way first. The picture's texels.
local BEAM_FOOT = 0.16
local BEAM_WIDTH = 180
local BEAM_HEIGHT = 1.2
local BEAM_SWING = { -24, 18 }
local BEAM_COLOR = hex(0xbfe3ff)
local BEAM_OPACITY = 0.55
local BEAMS = {
	{ across = 0.07, period = 11, start = 0, reverse = false },
	{ across = 0.93, period = 13, start = 6, reverse = true },
}
local BEAM_TEXELS = Vector2.new(64, 128)

-- The land's texels a view unit (it spans 1600 units): the screen shows it at about
-- 1.2 pixels a unit on a 2x display, and its edges are soft at this.
local LAND_SCALE = 0.8
local LAND_KEY = "setup-land"

-- Embers (`.backdrop-embers i`): two layers, each three tiled dots (tile size, offset,
-- colour, radius) rising a screen's height in a period (seconds) at an opacity; each
-- dot's soft edge a point wide at a share of its strength.
local EMBERS = {
	{
		dots = {
			{
				tile = Vector2.new(310, 330),
				offset = Vector2.new(20, 40),
				color = 0xffb35c,
				radius = 1.5,
			},
			{
				tile = Vector2.new(230, 270),
				offset = Vector2.new(140, 120),
				color = 0xffd27a,
				radius = 1,
			},
			{
				tile = Vector2.new(420, 380),
				offset = Vector2.new(60, 260),
				color = 0xff8a3d,
				radius = 1.2,
			},
		},
		period = 26,
		opacity = 0.5,
	},
	{
		dots = {
			{
				tile = Vector2.new(270, 410),
				offset = Vector2.new(100, 10),
				color = 0xffb35c,
				radius = 1.5,
			},
			{
				tile = Vector2.new(370, 300),
				offset = Vector2.new(10, 200),
				color = 0xffd27a,
				radius = 1,
			},
			{
				tile = Vector2.new(190, 350),
				offset = Vector2.new(170, 90),
				color = 0xff8a3d,
				radius = 1.2,
			},
		},
		period = 38,
		opacity = 0.35,
	},
}
local EMBER_EDGE_SHARE = 0.35

-- The vignette over it all: clear to 55% of radii of 80% of the screen, darkening to
-- `#02050b` at 80% at the radii.
local SETUP_VIGNETTE = { { 0.55, 0x02050b, 0 }, { 1, 0x02050b, 0.8 } }
local SETUP_VIGNETTE_RADII = 0.8

-- CSS `ease-in-out` closely enough for a slow sweep.
local function easeInOut(t: number): number
	return t * t * (3 - 2 * t)
end

-- The dusk battlefield behind Battle Setup, under `parent` (the HUD layer): it hides the
-- battle and the HUD under the sheet. Its sky, searchlights, land, floor, embers and
-- vignette, back to front. Made before the sheet, so that it lies under it; the returned
-- function binds it to the sheet, to show while the sheet does.
function HudBackdrop.setup(parent: GuiObject): (Frame, (sheet: GuiObject) -> ())
	local root = create("Frame", {
		Name = "SetupBackdrop",
		BackgroundColor3 = SKY[#SKY][2],
		ClipsDescendants = true,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = parent,
	})
	create("Frame", {
		BackgroundColor3 = HudKit.WHITE,
		Size = UDim2.fromScale(1, 1),
		Parent = root,
	}, { HudKit.vgradient(SKY) })
	for _, glow in SKY_GLOWS do
		radial(root, glow.key, glow.center, glow.radii, glow.stops)
	end

	local beamLabels = {}
	for _ in BEAMS do
		local label = create("ImageLabel", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundTransparency = 1,
			ImageColor3 = BEAM_COLOR,
			Parent = root,
		})
		HudArt.paint(label, "setup-beam", function()
			return BackdropArt.beam(BEAM_TEXELS.X, BEAM_TEXELS.Y, BEAM_OPACITY)
		end)
		table.insert(beamLabels, label)
	end

	-- The land and its tanks, made once over a few frames; the sky shows meanwhile.
	local landHolder = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = root,
	})
	local land: BackdropArt.Land? = nil
	local landLabels: { ImageLabel } = {}
	local floorHolder = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = root,
	})
	local emberHolder = create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = root,
	})
	wash(
		root,
		"setup-vignette",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromScale(1, 1),
		SETUP_VIGNETTE_RADII,
		SETUP_VIGNETTE_RADII,
		SETUP_VIGNETTE,
		true
	)

	local screen = unitsOf(parent)

	-- The land covers the screen as the page's `slice` does, its foot on the screen's.
	local function placeLand()
		if not land then
			return
		end
		local view = BackdropArt.LAND_VIEW
		local scale = math.max(screen.X / view.X, screen.Y / view.Y)
		local originX = screen.X / 2 - view.X * scale / 2
		local originY = screen.Y - view.Y * scale
		for index, tile in land.tiles do
			local label = landLabels[index]
			label.Position =
				UDim2.fromOffset(originX + tile.left * scale, originY + land.top * scale)
			label.Size = UDim2.fromOffset(tile.width * scale, (view.Y - land.top) * scale)
		end
	end

	local function placeFloor()
		floorHolder:ClearAllChildren()
		for _, line in BackdropArt.floorLines(screen.X, screen.Y) do
			local delta = line.to - line.from
			local middle = (line.from + line.to) / 2
			local fades = {}
			for _, fade in line.fades do
				table.insert(fades, { fade[1], fade[2] })
			end
			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundColor3 = HudKit.WHITE,
				Position = UDim2.fromOffset(middle.X, middle.Y),
				Rotation = math.deg(math.atan2(delta.Y, delta.X)),
				Size = UDim2.fromOffset(delta.Magnitude, 1),
				Parent = floorHolder,
			}, { HudKit.hgradient({ { 0, hex(0x4aa8ff) } }, fades) })
		end
	end

	-- Embers: a pool of dots, each its soft edge with its core inside.
	local embers: { Frame } = {}
	local function ember(
		index: number,
		center: Vector2,
		color: Color3,
		radius: number,
		alpha: number
	)
		local dot = embers[index]
		if not dot then
			dot = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Parent = emberHolder,
			}, { HudKit.round() })
			create("Frame", {
				Name = "Core",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Parent = dot,
			}, { HudKit.round() })
			embers[index] = dot
		end
		local core = dot:FindFirstChild("Core") :: Frame
		dot.Visible = true
		dot.Position = UDim2.fromOffset(center.X, center.Y)
		dot.Size = UDim2.fromOffset(2 * (radius + 1), 2 * (radius + 1))
		dot.BackgroundColor3 = color
		dot.BackgroundTransparency = 1 - alpha * EMBER_EDGE_SHARE
		core.Size = UDim2.fromOffset(2 * radius, 2 * radius)
		core.BackgroundColor3 = color
		core.BackgroundTransparency = 1 - alpha
	end

	local function animate(time: number)
		for index, beam in BEAMS do
			-- Back and forth over the swing (`alternate`), the second the other way first.
			local phase = ((time + beam.start) / beam.period) % 2
			local sweep = if phase <= 1 then phase else 2 - phase
			if beam.reverse then
				sweep = 1 - sweep
			end
			local label = beamLabels[index]
			local length = screen.Y * BEAM_HEIGHT
			label.Position =
				UDim2.fromOffset(screen.X * beam.across, screen.Y - screen.Y * BEAM_FOOT)
			label.Size = UDim2.fromOffset(BEAM_WIDTH, 2 * length)
			label.Rotation = BEAM_SWING[1] + (BEAM_SWING[2] - BEAM_SWING[1]) * easeInOut(sweep)
		end
		local used = 0
		for _, layer in EMBERS do
			-- The layer rises one screen's height a period.
			local rise = (time / layer.period) % 1 * screen.Y
			for _, dot in layer.dots do
				local color = hex(dot.color)
				local y = dot.offset.Y + dot.tile.Y / 2 - rise
				while y < screen.Y + dot.radius do
					if y > -dot.radius then
						local x = dot.offset.X + dot.tile.X / 2
						while x < screen.X + dot.radius do
							used += 1
							ember(used, Vector2.new(x, y), color, dot.radius, layer.opacity)
							x += dot.tile.X
						end
					end
					y += dot.tile.Y
				end
			end
		end
		for index = used + 1, #embers do
			embers[index].Visible = false
		end
	end

	local function layout()
		screen = unitsOf(parent)
		placeLand()
		placeFloor()
		animate(os.clock())
	end
	parent:GetPropertyChangedSignal("Size"):Connect(layout)
	parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)

	local stepping: RBXScriptConnection? = nil
	local function follow(sheet: GuiObject)
		root.Visible = sheet.Visible
		if sheet.Visible and not stepping then
			layout()
			stepping = RunService.RenderStepped:Connect(function()
				animate(os.clock())
			end)
		elseif not sheet.Visible and stepping then
			stepping:Disconnect()
			stepping = nil
		end
	end
	task.spawn(function()
		local ok, made = pcall(BackdropArt.land, LAND_SCALE, function()
			task.wait()
		end)
		if not ok then
			warn("HudBackdrop: " .. tostring(made))
			return
		end
		land = made
		for index, tile in made.tiles do
			local label = create("ImageLabel", {
				BackgroundTransparency = 1,
				Parent = landHolder,
			})
			HudArt.paint(label, LAND_KEY .. index, function()
				return tile.image
			end)
			landLabels[index] = label
		end
		placeLand()
	end)
	return root,
		function(sheet: GuiObject)
			sheet:GetPropertyChangedSignal("Visible"):Connect(function()
				follow(sheet)
			end)
			follow(sheet)
		end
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
	local glow =
		radial(parent, "respawn-glow", Vector2.new(0.5, 1), Vector2.new(0.9, 0.6), RESPAWN_GLOW)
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
