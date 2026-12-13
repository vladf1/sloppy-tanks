--!strict
-- ReplicatedFirst must show progress and recovery controls even when the
-- rest of the game never replicates. The two menu illustrations are optional.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local storage = game:GetService("ReplicatedStorage")
local RETRY_SECONDS = 10
local DISPLAY = Font.new(Font.fromEnum(Enum.Font.Oswald).Family, Enum.FontWeight.Bold)
local BOLD = Font.new(Font.fromEnum(Enum.Font.Roboto).Family, Enum.FontWeight.Heavy)
local GOLD = Color3.fromRGB(0xff, 0xcf, 0x38)

local function hex(value: number): Color3
	return Color3.fromRGB(
		bit32.extract(value, 16, 8),
		bit32.extract(value, 8, 8),
		bit32.extract(value, 0, 8)
	)
end

local function create(
	className: string,
	properties: { [string]: any },
	children: { Instance }?
): any
	local instance = Instance.new(className)
	for key, value in properties do
		(instance :: any)[key] = value
	end
	for _, child in children or {} do
		child.Parent = instance
	end
	return instance
end

local LoadingClock = require(script.Parent:WaitForChild("LoadingClock"))
local LoadingView = { arrival = nil :: string?, menuReady = false, launching = false }

function LoadingView.show(name: string)
	local player = Players.LocalPlayer
	local gui = create("ScreenGui", {
		Name = name,
		ScreenInsets = Enum.ScreenInsets.None,
		DisplayOrder = 1000,
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	})
	local function panel(parent, x, y, w, h, color)
		return create("Frame", {
			BackgroundColor3 = color or Color3.new(1, 1, 1),
			BackgroundTransparency = if color then 0 else 1,
			BorderSizePixel = 0,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(w, h),
			Parent = parent,
		})
	end
	local function label(parent, value, x, y, w, h, size, color, align)
		return create("TextLabel", {
			BackgroundTransparency = 1,
			FontFace = DISPLAY,
			Text = value,
			TextColor3 = color,
			TextSize = size,
			TextXAlignment = align or Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(x, y),
			Size = UDim2.fromOffset(w, h),
			Parent = parent,
		})
	end
	local white = Color3.new(1, 1, 1)
	local sky = panel(gui, 0, 0, 0, 0, white)
	sky.Size = UDim2.fromScale(1, 1)
	sky.Active = true
	create("UIGradient", {
		Rotation = 16,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, hex(0x103569)),
			ColorSequenceKeypoint.new(0.47, hex(0x0d203c)),
			ColorSequenceKeypoint.new(0.53, hex(0x111e36)),
			ColorSequenceKeypoint.new(1, hex(0x462136)),
		}),
		Parent = sky,
	})
	-- Light the two teams from opposite edges, fading into the navy below.
	local shade = panel(sky, 0, 0, 0, 0, hex(0x041021))
	shade.Size = UDim2.fromScale(1, 1)
	create("UIGradient", {
		Rotation = 90,
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.25),
			NumberSequenceKeypoint.new(0.38, 1),
			NumberSequenceKeypoint.new(0.84, 0.1),
			NumberSequenceKeypoint.new(1, 0),
		}),
		Parent = shade,
	})
	local center = panel(sky, 0, 0, 600, 350)
	center.Name = "Content"
	center.AnchorPoint = Vector2.new(0.5, 0.5)
	center.Position = UDim2.fromScale(0.5, 0.5)
	local scale = create("UIScale", { Parent = center })
	local art = panel(center, 0, 0, 600, 190)
	local brand = panel(center, 180, 6, 240, 165)
	brand.Rotation = -5
	for _, word in
		{
			{ "SLOPPY", 75, 0, white, hex(0x060f20) },
			{ "TANKS", 110, 58, GOLD, hex(0xa0550d) },
		}
	do
		for _, drop in { 6, 0 } do
			label(
				brand,
				word[1],
				0,
				word[3] + drop,
				240,
				word[2],
				word[2],
				if drop > 0 then word[5] else word[4],
				Enum.TextXAlignment.Center
			)
		end
	end
	local card = panel(center, 0, 218, 600, 132, hex(0x0c1d35))
	create("UICorner", { CornerRadius = UDim.new(0, 18), Parent = card })
	create("UIStroke", { Color = hex(0x355375), Thickness = 2, Parent = card })
	local detail = label(card, "CONNECTING", 24, 14, 448, 25, 19, hex(0x84d9ff))
	local status = label(card, "Joining server", 24, 39, 430, 48, 34, white)
	status.Name = "Status"
	local percent = label(card, "", 462, 25, 114, 62, 50, GOLD, Enum.TextXAlignment.Right)
	local track = panel(card, 24, 98, 552, 12, hex(0x263f5a))
	create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = track })
	local bar = panel(track, 0, 0, 0, 12, white)
	create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = bar })
	create("UIGradient", { Color = ColorSequence.new(hex(0xff862c), hex(0xffea6b)), Parent = bar })
	card.Name = "Progress"
	local retry = create("TextButton", {
		Name = "Rejoin",
		Text = "REJOIN",
		TextSize = 29,
		FontFace = DISPLAY,
		BackgroundColor3 = GOLD,
		TextColor3 = hex(0x081a30),
		Size = UDim2.fromOffset(155, 70),
		Position = UDim2.fromOffset(422, 31),
		Visible = false,
		Parent = card,
	})
	create("UICorner", { CornerRadius = UDim.new(0, 13), Parent = retry })

	local function fit()
		local size = gui.AbsoluteSize
		local tall = size.Y > size.X
		center.Size = UDim2.fromOffset(600, if tall then 510 else 350)
		card.Position = UDim2.fromOffset(0, center.Size.Y.Offset - 132)
		art.Position = UDim2.fromOffset(0, if tall then 181 else 0)
		scale.Scale = math.clamp(
			math.min(
				(size.X - 32) / (if tall then 600 else 842),
				(size.Y - 28) / center.Size.Y.Offset
			),
			0.1,
			1.5
		)
		for side, box in art:GetChildren() do
			box.Position = UDim2.fromOffset(
				300 + (if side == 1 then -1 else 1) * (if tall then 157 else 281),
				98
			)
		end
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
	gui.Parent = player:WaitForChild("PlayerGui")
	fit()
	task.defer(function()
		local shared = storage:WaitForChild("Shared", 8)
		local assets = shared and shared:WaitForChild("ImageAssets", 4)
		if not assets or not gui.Parent then
			return
		end
		local images = require(assets :: ModuleScript)
		if not gui.Parent then
			return
		end
		for _, image in { images.previews_tanks_blue_mirrored, images.previews_tanks_red } do
			create("ImageLabel", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(320, 171),
				Image = "rbxassetid://" .. image.id,
				ImageRectOffset = Vector2.new(0, 300),
				ImageRectSize = Vector2.new(560, 300),
				Parent = art,
			})
		end
		fit()
	end)

	local clock = LoadingClock.new(os.clock())
	local failed = false
	local function fail(reason: string)
		if failed then
			return
		end
		failed = true
		gui.Enabled = true
		track.Visible = false
		percent.Visible = false
		retry.Visible = true
		detail.Text = "LOADING ERROR"
		detail.TextColor3 = hex(0xff9875)
		detail.TextSize = 23
		detail.Position = UDim2.fromOffset(24, 20)
		status.FontFace = BOLD
		status.TextSize = 20
		status.TextWrapped = true
		status.Size = UDim2.fromOffset(375, 60)
		status.Position = UDim2.fromOffset(24, 49)
		status.Text = reason
	end

	local retrying = false
	local attempt = 0
	local function retryFailed()
		if retrying and gui.Parent then
			retrying = false
			retry.Text = "REJOIN"
			status.Text = "Couldn’t reconnect. Leave and reopen the game in Roblox."
		end
	end
	local connection = TeleportService.TeleportInitFailed:Connect(function(who)
		if who == player then
			retryFailed()
		end
	end)
	retry.Activated:Connect(function()
		if retrying then
			return
		end
		retrying = true
		retry.Text = "JOINING…"
		attempt += 1
		local current = attempt
		task.delay(RETRY_SECONDS, function()
			if current == attempt then
				retryFailed()
			end
		end)
		if not pcall(function()
			TeleportService:Teleport(game.PlaceId, player)
		end) then
			retryFailed()
		end
	end)
	local function say(text: string, info: string?)
		if failed then
			return
		end
		if text ~= status.Text or (info and info ~= detail.Text) then
			clock.changed = os.clock()
			status.Text = text
			detail.Text = info or "MATCH TRANSFER"
		end
	end
	local function advance(share: number)
		if failed or not clock.advance(share, os.clock()) then
			return
		end
		local progress = clock.progress
		bar.Size = UDim2.fromScale(progress, 1)
		percent.Text = `{math.floor(progress * 100 + 0.5)}%`
	end
	local previous = -1
	local watchdog = RunService.Heartbeat:Connect(function()
		if failed then
			return
		end
		local elapsed = math.floor(os.clock() - clock.changed)
		if clock.stalled(os.clock()) then
			fail("Loading took too long.\nRejoin to try again.")
		elseif clock.progress == 0 and elapsed ~= previous then
			percent.Text = `{elapsed}s`
			previous = elapsed
		end
	end)
	gui.Destroying:Connect(function()
		watchdog:Disconnect()
		connection:Disconnect()
	end)
	return {
		say = say,
		showMenu = function(visible: boolean)
			if not failed and gui.Enabled == visible then
				gui.Enabled = not visible
			end
		end,
		advance = advance,
		fail = fail,
		close = function()
			gui:Destroy()
		end,
	}
end
return LoadingView
