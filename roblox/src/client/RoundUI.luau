--!strict
-- Shared type, artwork and actions for the Roblox intermission screens.
local GuiService = game:GetService("GuiService")
local EncodingService = game:GetService("EncodingService")
local TweenService = game:GetService("TweenService")
local HudArt = require(script.Parent.HudArt)
local K = require(script.Parent.HudKit)
local MapArt = require(script.Parent.HudMapArt)
local shots = script.Parent:WaitForChild("VoteShots")

local UI = {}
local make, hex = K.create, K.hex

function UI.text(
	parent: Instance,
	words: string,
	x: number,
	y: number,
	w: number,
	h: number,
	size: number,
	color: Color3,
	display: boolean?,
	center: boolean?
): TextLabel
	return K.label({
		Text = words,
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		TextColor3 = color,
		FontFace = if display then K.DISPLAY else K.BOLD,
		TextSize = size,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextXAlignment = if center then Enum.TextXAlignment.Center else Enum.TextXAlignment.Left,
		Parent = parent,
	})
end

-- Short rays on either side of a headline. Replay the same set on rapid KOs.
function UI.rays(parent: Frame, offset: number): (Color3) -> ()
	local rays = {}
	for _, side in { -1, 1 } do
		for i = -2, 2 do
			local ray = K.rect(parent, 0, 0, if i == 0 then 44 else 28, 5, K.GOLD, 0, 2)
			ray.AnchorPoint = Vector2.new(0.5, 0.5)
			ray.Rotation = side * i * 15
			local start = UDim2.new(0.5, side * offset, 0.5, i * 8)
			local finish = start + UDim2.fromOffset(side * (if i == 0 then 72 else 52), i * 20)
			local tween = TweenService:Create(ray, TweenInfo.new(0.52, Enum.EasingStyle.Quad), {
				Position = finish,
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(7, 2),
			})
			table.insert(rays, { ray = ray, start = start, size = ray.Size, tween = tween })
		end
	end
	return function(color)
		for _, r in rays do
			r.tween:Cancel()
			r.ray.Position = r.start
			r.ray.Size = r.size
			r.ray.BackgroundColor3 = color
			r.ray.BackgroundTransparency = 0
			r.tween:Play()
		end
	end
end

function UI.pop(frame: GuiObject)
	local scale = make("UIScale", { Scale = 0.84, Parent = frame })
	TweenService:Create(
		scale,
		TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Scale = 1 }
	):Play()
end

function UI.action(
	parent: Instance,
	caption: string,
	x: number,
	y: number,
	w: number,
	h: number,
	primary: boolean,
	activated: () -> ()
): TextButton
	local button = make("TextButton", {
		Name = caption,
		Text = "",
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		BackgroundColor3 = K.WHITE,
		Parent = parent,
	}, {
		K.corner(12),
		K.stroke(if primary then K.GOLD_HOT else K.PLATE_EDGE, 2, if primary then 0 else 0.6),
		K.vgradient(
			if primary
				then { { 0, hex(0xffe771) }, { 1, hex(0xffae21) } }
				else { { 0, hex(0x22466c) }, { 1, hex(0x112844) } }
		),
	})
	UI.text(
		button,
		caption,
		0,
		0,
		w,
		h,
		if primary then 29 else 21,
		if primary then K.INK_1 else K.WHITE,
		true,
		true
	)
	button.Activated:Connect(activated)
	return button
end

function UI.portrait(
	parent: Instance,
	userId: number,
	x: number,
	y: number,
	size: number,
	rim: Color3
)
	local disk = K.rect(parent, x, y, size, size, hex(0x274969), 1, size / 2)
	K.stroke(rim, 2).Parent = disk
	if userId > 0 then
		make("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=100&h=100", userId),
			Parent = disk,
		}, { K.round() })
	else
		UI.text(
			disk,
			if userId == 0 then "BOT" else "P" .. math.abs(userId),
			0,
			0,
			size,
			size,
			size * 0.34,
			K.WHITE,
			true,
			true
		)
	end
end

-- Decode once per picture. HudArt caches the GPU image across votes and rotations.
local function decode(shot: { width: number, height: number, pixels: string })
	local packed = EncodingService:DecompressBuffer(
		EncodingService:Base64Decode(buffer.fromstring(shot.pixels)),
		Enum.CompressionAlgorithm.Zstd
	)
	local pixels = buffer.create(shot.width * shot.height * 4)
	for i = 0, shot.width * shot.height - 1 do
		-- Yield on the large hangar image so controls work during decoding.
		if i > 0 and i % 65536 == 0 then
			task.wait()
		end
		local value = buffer.readu16(packed, i * 2)
		local red = bit32.rshift(value, 11)
		local green = bit32.extract(value, 5, 6)
		local blue = bit32.band(value, 31)
		buffer.writeu32(
			pixels,
			i * 4,
			bit32.bor(
				red * 255 // 31,
				bit32.lshift(green * 255 // 63, 8),
				bit32.lshift(blue * 255 // 31, 16),
				0xff000000
			)
		)
	end
	return { width = shot.width, height = shot.height, pixels = pixels }
end

-- A device with no EditableImage budget still gets a recognizable view.
local function illustration(image: ImageLabel, id: string, w: number, h: number)
	if MapArt.has(id) then
		MapArt.draw(image, id, math.max(h, w / MapArt.VIEW.X * MapArt.VIEW.Y))
	elseif id == "Hangar" or id == "Team" or id == "Solo" then
		image.BackgroundTransparency = 1
	elseif id == "Classic" then
		image.BackgroundColor3 = hex(0x477c4c)
		K.rect(image, w / 2 - 58, 0, 116, h, hex(0x956c49))
		for _, side in { -1, 1 } do
			K.rect(image, w / 2 + side * 27 - 8, 35, 16, 70, K.INK_1, 1, 4)
		end
		K.rect(image, w / 2 - 23, 36, 46, 65, hex(0x2978b8), 1, 6)
		K.rect(image, w / 2 - 5, 11, 10, 50, K.TEXT_LABEL, 1, 3)
		K.rect(image, w / 2 - 17, 46, 34, 34, K.TEXT_LABEL, 1, 17)
	elseif id == "Cockpit" then
		MapArt.draw(image, "Harbor", math.max(h, w / MapArt.VIEW.X * MapArt.VIEW.Y))
		K.rect(image, w / 2 - 8, h - 41, 16, 41, K.INK_1, 1, 4)
		local sight = K.rect(image, w / 2 - 15, h / 2 - 15, 30, 30, K.INK_1, 0.3, 15)
		K.stroke(K.WHITE, 2).Parent = sight
		K.rect(sight, 12, 12, 6, 6, K.GOLD, 1, 3)
	else
		UI.text(image, "TEST MAP", 0, 0, w, h, 18, K.TEXT_LABEL, true, true)
	end
end

function UI.photo(parent: Instance, id: string, w: number, h: number)
	local image = make("ImageLabel", {
		Name = id .. "Preview",
		Size = UDim2.fromOffset(w, h),
		BackgroundColor3 = hex(0x23547b),
		ClipsDescendants = true,
		ScaleType = Enum.ScaleType.Crop,
		Parent = parent,
	}, { K.corner(10) })
	local function fallback()
		if image.Parent then
			illustration(image, id, w, h)
		end
	end
	local source = shots:FindFirstChild(id)
	if source then
		HudArt.paint(image, "vote:" .. id, function()
			return decode(require(source :: ModuleScript))
		end, function(ok)
			if not ok then
				fallback()
			end
		end)
	else
		fallback()
	end
	return image
end

-- Virtual canvases keep touch targets large in both phone orientations.
function UI.canvas(parent: GuiObject, name: string, w: number, h: number, marginY: number?): Frame
	local root = make("Frame", {
		Name = name,
		Size = UDim2.fromOffset(w, h),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundTransparency = 1,
		Parent = parent,
	})
	local scale = make("UIScale", { Parent = root })
	local function fit()
		local size = parent.AbsoluteSize
		local top = GuiService:GetGuiInset().Y
		root.Position = UDim2.new(0.5, 0, 0.5, top / 2)
		local height = size.Y - top - 2 * (marginY or 12)
		scale.Scale = math.clamp(math.min((size.X - 30) / w, height / h), 0.01, 1.35)
	end
	local resized = parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
	root.Destroying:Once(function()
		resized:Disconnect()
	end)
	fit()
	return root
end

return UI
