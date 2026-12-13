--!strict
-- The original's vector art on the HUD (crates/desktop/src/ui/icons.rs `Art`): each
-- picture rasterized once by VectorArt, on its first use, into an EditableImage that every
-- image of it shares; and the pictures BackdropArt computes (soft shadows, washes, Battle
-- Setup's land), kept the same way by a key. A place built by code has no uploaded images; where the client
-- cannot make EditableImages, the images stay empty and callers keep their stand-ins.

local AssetService = game:GetService("AssetService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local VectorArt = require(Shared:WaitForChild("VectorArt"))

local BackdropArt = require(script.Parent.BackdropArt)
local HudKit = require(script.Parent.HudKit)

local create = HudKit.create

local HudArt = {}

-- The victory rays' reach (recap.rs `RAY_REACH`) and their texels a point: soft rays
-- read the same at half the resolution.
HudArt.RAY_REACH = 312
local RAY_SCALE = 0.5

type Entry = { content: Content?, waiting: { (Content?) -> () }? }
local made: { [string]: Entry } = {}

local function upload(image: VectorArt.Image): Content?
	local ok, content = pcall(function()
		local size = Vector2.new(image.width, image.height)
		local editable = AssetService:CreateEditableImage({ Size = size })
		if not editable then
			error("no room for an EditableImage")
		end
		editable:WritePixelsBuffer(Vector2.zero, size, image.pixels)
		return Content.fromObject(editable)
	end)
	if not ok then
		warn("HudArt: " .. tostring(content))
		return nil
	end
	return content
end

-- The dialogs' button marks (icons.rs `ACTION_ICONS`), white 24-unit icons the buttons
-- tint, beside the shared art's.
local function mark(path: string): VectorArt.Source
	return {
		view = { 0, 0, 24, 24 },
		scale = 3,
		layers = { { paint = "fill", color = 0xffffff, path = path } },
	}
end
local MARKS: { [string]: VectorArt.Source } = {
	cup = mark(
		"M6 3h12v2h4v3c0 4-2 6-6 6l-3 2v3h4v2H7v-2h4v-3l-3-2c-4 0-6-2-6-6V5h4zm0 4H4v1c0 2 1 3 3 4zm12 0-1 5c2-1 3-2 3-4V7z"
	),
	resume = mark("M7 4.5v15l12.5-7.5z"),
	sliders = mark(
		"M4 6.5h9.2a2.8 2.8 0 0 1 5.6 0H20v2h-1.2a2.8 2.8 0 0 1-5.6 0H4zm0 9h1.2a2.8 2.8 0 0 1 5.6 0H20v2h-9.2a2.8 2.8 0 0 1-5.6 0H4z"
	),
	["end"] = mark("M5 3.5h2v17H5zM8.5 4h10l-2.5 4 2.5 4h-10z"),
}

-- Calls `use` with the content of the picture kept as `key` (nil if it could not be
-- made), at once when it is made and otherwise once it is: the first ask runs `make`,
-- which may yield between pieces of its work.
local function withContent(key: string, make: () -> VectorArt.Image, use: (Content?) -> ())
	local entry = made[key]
	if entry and entry.waiting then
		table.insert(entry.waiting, use)
		return
	elseif entry then
		use(entry.content)
		return
	end
	local fresh: Entry = { content = nil, waiting = { use } }
	made[key] = fresh
	task.spawn(function()
		local ok, image = pcall(make)
		if ok then
			fresh.content = upload(image)
		else
			warn("HudArt: " .. tostring(image))
		end
		local waiting = fresh.waiting or {}
		fresh.waiting = nil
		for _, each in waiting do
			task.spawn(each, fresh.content)
		end
	end)
end

-- A layer a frame: the logo's rasterizing would otherwise hold a frame up.
local function nextFrame()
	task.wait()
end

-- Picture `name`'s pixels: a VectorArt source, a button mark, or the rays.
local function named(name: string): () -> VectorArt.Image
	return function()
		if name == "rays" then
			return VectorArt.rays(HudArt.RAY_REACH, RAY_SCALE)
		end
		local source = VectorArt.SOURCES[name] or MARKS[name]
		if not source then
			error("no picture named " .. name)
		end
		return VectorArt.rasterize(source, nextFrame)
	end
end

-- Shows the picture kept as `key` in `label` once it is made (`make` makes it the first
-- time anything asks for `key`). `onReady` hears whether it came.
function HudArt.paint(
	label: ImageLabel,
	key: string,
	make: () -> VectorArt.Image,
	onReady: ((boolean) -> ())?
)
	withContent(key, make, function(content: Content?)
		if content and label.Parent then
			label.ImageContent = content
		end
		if onReady then
			onReady(content ~= nil)
		end
	end)
end

-- An image of picture `name` (a VectorArt source, a button mark, or "rays") filling `size` at
-- `position`, tinted `color` (white keeps a coloured picture's colours). `onReady` hears
-- whether the picture came.
function HudArt.image(
	parent: Instance,
	name: string,
	position: Vector2,
	size: Vector2,
	color: Color3?,
	onReady: ((boolean) -> ())?
): ImageLabel
	local label = create("ImageLabel", {
		BackgroundTransparency = 1,
		ImageColor3 = color or HudKit.WHITE,
		Position = UDim2.fromOffset(position.X, position.Y),
		Size = UDim2.fromOffset(size.X, size.Y),
		Parent = parent,
	})
	HudArt.paint(label, "art:" .. name, named(name), onReady)
	return label
end

-- A 24-unit icon centred at `center`, `size` points square.
function HudArt.icon(
	parent: Instance,
	name: string,
	center: Vector2,
	size: number,
	color: Color3
): ImageLabel
	return HudArt.image(
		parent,
		name,
		center - Vector2.new(size, size) / 2,
		Vector2.new(size, size),
		color
	)
end

-- Battle Setup's logo with its layout box's top-left at `origin` (`Art::logo`): the
-- picture's view keeps room round the box for the tilt and the shadows.
function HudArt.logo(parent: Instance, origin: Vector2, onReady: ((boolean) -> ())?): ImageLabel
	local view = VectorArt.LOGO_VIEW
	return HudArt.image(
		parent,
		"logo",
		origin + Vector2.new(view[1], view[2]),
		Vector2.new(view[3], view[4]),
		nil,
		onReady
	)
end

-- A soft shadow (egui's `Shadow::as_shape`) under the rect at `position` of `size`,
-- rounded `radius`: moved by `offset`, blurred `blur`, in `color` at `alpha`. Shadows of
-- one shape share a picture.
function HudArt.softShadow(
	parent: Instance,
	position: Vector2,
	size: Vector2,
	radius: number,
	offset: Vector2,
	blur: number,
	color: Color3,
	alpha: number
): ImageLabel
	local used = BackdropArt.shadowBlur(size.X, size.Y, blur)
	local label = create("ImageLabel", {
		BackgroundTransparency = 1,
		ImageColor3 = color,
		ImageTransparency = 1 - alpha,
		Position = UDim2.fromOffset(
			position.X + offset.X - used / 2,
			position.Y + offset.Y - used / 2
		),
		Size = UDim2.fromOffset(size.X + used, size.Y + used),
		Parent = parent,
	})
	local key = string.format("shadow:%g:%g:%g:%g", size.X, size.Y, radius, used)
	HudArt.paint(label, key, function()
		return BackdropArt.softShadow(size.X, size.Y, radius, used)
	end)
	return label
end

return HudArt
