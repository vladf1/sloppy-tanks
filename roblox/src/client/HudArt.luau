--!strict
-- The original's vector art on the HUD (crates/desktop/src/ui/icons.rs `Art`): each
-- picture rasterized once by VectorArt, on its first use, into an EditableImage that every
-- image of it shares. A place built by code has no uploaded images; where the client
-- cannot make EditableImages, the images stay empty and callers keep their stand-ins.

local AssetService = game:GetService("AssetService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local VectorArt = require(Shared:WaitForChild("VectorArt"))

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

-- Calls `use` with picture `name`'s content (nil if it could not be made), at once when
-- it is made and otherwise once it is: the first ask rasterizes it, a layer a frame.
local function withContent(name: string, use: (Content?) -> ())
	local entry = made[name]
	if entry and entry.waiting then
		table.insert(entry.waiting, use)
		return
	elseif entry then
		use(entry.content)
		return
	end
	local fresh: Entry = { content = nil, waiting = { use } }
	made[name] = fresh
	task.spawn(function()
		local ok, image = pcall(function(): VectorArt.Image
			if name == "rays" then
				return VectorArt.rays(HudArt.RAY_REACH, RAY_SCALE)
			end
			return VectorArt.rasterize(VectorArt.SOURCES[name], function()
				task.wait()
			end)
		end)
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

-- An image of picture `name` (a VectorArt source, or "rays") filling `size` at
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
	withContent(name, function(content: Content?)
		if content and label.Parent then
			label.ImageContent = content
		end
		if onReady then
			onReady(content ~= nil)
		end
	end)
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

return HudArt
