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
local LoadingView =
	{ arrival = nil :: string?, menuReady = false, launching = false, preparing = false }

-- The first join is self-contained. Once the HUD is available it can supply
-- the match artwork without making startup or recovery depend on HUD assets.
function LoadingView.show(name: string, illustrate: ((Frame) -> ())?, backToHangar: (() -> ())?)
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
	sky.Name = "Backdrop"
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
	local back: TextButton? = nil
	local returning = false
	if backToHangar and not illustrate then
		-- Sink taps anywhere over the hangar, including through the transparent
		-- artwork. The callback only requests cancellation on the next tick.
		create("TextButton", {
			Name = "Blocker",
			Text = "",
			AutoButtonColor = false,
			Selectable = false,
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Parent = sky,
		})
		local button = create("TextButton", {
			Name = "BackToHangar",
			Text = "BACK TO HANGAR",
			TextSize = 19,
			FontFace = DISPLAY,
			TextColor3 = white,
			BackgroundColor3 = hex(0x183a62),
			AnchorPoint = Vector2.new(0.5, 0),
			Size = UDim2.fromOffset(184, 50),
			Parent = sky,
		})
		create("UICorner", { CornerRadius = UDim.new(0, 12), Parent = button })
		create("UIStroke", {
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
			Color = hex(0x568ecc),
			Parent = button,
		})
		button.Activated:Connect(function()
			if button.Visible and gui.Parent then
				returning = true
				button.Visible = false
				backToHangar()
			end
		end)
		back = button
	end
	local center = panel(sky, 0, 0, 600, 350)
	center.Name = "Content"
	center.AnchorPoint = Vector2.new(0.5, 0.5)
	center.Position = UDim2.fromScale(0.5, 0.5)
	local scale = create("UIScale", { Parent = center })
	local art = panel(center, 0, 0, 600, 190)
	art.Name = "Scene"
	if not illustrate then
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
	end
	local card = panel(center, 0, 218, 600, 132, hex(0x0c1d35))
	create("UICorner", { CornerRadius = UDim.new(0, 18), Parent = card })
	create("UIStroke", { Color = hex(0x355375), Thickness = 2, Parent = card })
	if illustrate then
		card.BackgroundTransparency = 1
		card.UIStroke.Enabled = false
	end
	local detail = label(card, "CONNECTING", 24, 14, 448, 25, 19, hex(0x84d9ff))
	local status = label(card, "Joining server", 24, 39, 430, 48, 34, white)
	status.Name = "Status"
	local percent = label(card, "", 462, 25, 114, 62, 50, GOLD, Enum.TextXAlignment.Right)
	percent.Name = "Readout"
	local track = panel(card, 24, 98, 552, 12, hex(0x263f5a))
	create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = track })
	track.Name = "Track"
	-- There is no percent while Roblox is finding a server. Sweep a light
	-- across the track without advancing the clock or delaying recovery.
	local sweep = panel(track, 0, 0, 0, 0, GOLD)
	sweep.Name = "Searching"
	sweep.Size = UDim2.fromScale(1, 1)
	create("UICorner", { CornerRadius = UDim.new(1, 0), Parent = sweep })
	local glow = create("UIGradient", {
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.3, 1),
			NumberSequenceKeypoint.new(0.5, 0),
			NumberSequenceKeypoint.new(0.7, 1),
			NumberSequenceKeypoint.new(1, 1),
		}),
		Parent = sweep,
	})
	local bar = panel(track, 0, 0, 0, 12, white)
	bar.Name = "Fill"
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

	-- Keep the live stage behind recovery so a late reply can restore it
	-- without counting the error message itself as a change of stage.
	local errorTitle = label(card, "LOADING ERROR", 24, 20, 350, 25, 23, hex(0xff9875))
	errorTitle.Name = "RecoveryTitle"
	local reason = label(card, "", 24, 49, 375, 60, 20, white)
	reason.Name = "Reason"
	reason.FontFace = BOLD
	reason.TextWrapped = true
	reason.Visible = false
	errorTitle.Visible = false

	local function fit()
		local size = sky.AbsoluteSize
		local tall = size.Y > size.X
		if illustrate then
			local zoom = math.max(
				0.1,
				math.min(size.X / (if tall then 500 else 960), size.Y / (if tall then 790 else 520))
			)
			local w, h = size.X / zoom, size.Y / zoom
			local margin = if tall then 32 else math.max(60, (w - 1200) / 2)
			scale.Scale = zoom
			center.Size = UDim2.fromOffset(w, h)
			art.Size = center.Size
			card.Position = UDim2.fromOffset(margin - 24, h - 148)
			card.Size = UDim2.fromOffset(w - 2 * margin + 48, 132)
			track.Size = UDim2.new(1, -48, 0, 12)
			percent.Position = UDim2.new(1, -138, 0, 25)
			retry.Position = UDim2.new(1, -179, 0, 31)
			detail.Size = UDim2.new(1, -48, 0, 25)
			status.TextSize = if tall then 30 else 34
			status.Size = UDim2.new(1, -160, 0, 48)
			reason.Size = UDim2.new(1, if retry.Visible then -218 else -48, 0, 70)
			return
		end
		center.Size = UDim2.fromOffset(600, if tall then 510 else 350)
		card.Position = UDim2.fromOffset(0, center.Size.Y.Offset - 132)
		art.Position = UDim2.fromOffset(0, if tall then 181 else 0)
		-- Reserve room below the scaled card for an unscaled phone touch target.
		local footer = if back then 80 else 0
		center.Position = UDim2.new(0.5, 0, 0.5, -footer / 2)
		scale.Scale = math.clamp(
			math.min(
				(size.X - 32) / (if tall then 600 else 842),
				(size.Y - 28 - footer) / center.Size.Y.Offset
			),
			0.1,
			1.5
		)
		if back then
			back.Position =
				UDim2.new(0.5, 0, 0.5, (center.Size.Y.Offset * scale.Scale - footer) / 2 + 16)
			local height = math.max(70, math.ceil(44 / scale.Scale))
			retry.Size = UDim2.fromOffset(155, height)
			retry.Position = UDim2.fromOffset(422, (132 - height) / 2)
		end
		for side, box in art:GetChildren() do
			box.Position = UDim2.fromOffset(
				300 + (if side == 1 then -1 else 1) * (if tall then 157 else 281),
				98
			)
		end
	end
	sky:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
	gui.Parent = player:WaitForChild("PlayerGui")
	fit()
	task.defer(function()
		if illustrate then
			if gui.Parent then
				illustrate(art)
			end
			return
		end
		local shared = storage:WaitForChild("Shared", 8)
		local assets = shared and shared:WaitForChild("ImageAssets", 4)
		if not assets or not gui.Parent then
			return
		end
		local images = require(assets :: ModuleScript)
		if not gui.Parent then
			return
		end
		-- Reuse the hangar atlas. Reverse the blue crop to face the
		-- opponent without downloading a second copy of all three tanks.
		for side, image in { images.previews_tanks_blue, images.previews_tanks_red } do
			create("ImageLabel", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(320, 171),
				Image = "rbxassetid://" .. image.id,
				ImageRectOffset = Vector2.new(if side == 1 then 560 else 0, 300),
				ImageRectSize = Vector2.new(if side == 1 then -560 else 560, 300),
				Parent = art,
			})
		end
		fit()
	end)

	local clock = LoadingClock.new(os.clock())
	local failed = false
	local function recovery(message: string?, allowRetry: boolean, title: string?)
		local active = message ~= nil
		if active then
			gui.Enabled = true
			errorTitle.Text = title or "LOADING ERROR"
			reason.Text = message
		end
		reason.Visible = active
		errorTitle.Visible = active
		retry.Visible = active and allowRetry
		detail.Visible = not active
		status.Visible = not active
		track.Visible = not active
		percent.Visible = not active
		fit()
	end
	local function fail(message: string)
		failed = true
		if back then
			back.Visible = false
		end
		recovery(message, true)
	end
	local function resume()
		if reason.Visible then
			recovery(nil, false)
		end
	end

	local retrying = false
	local attempt = 0
	local function retryFailed()
		if retrying and gui.Parent then
			retrying = false
			retry.Text = "REJOIN"
			errorTitle.Text = "REJOIN FAILED"
			reason.Text = "Couldn’t reconnect. Leave and reopen the game in Roblox."
		end
	end
	local connection = TeleportService.TeleportInitFailed:Connect(function(who)
		if who == player then
			retryFailed()
		end
	end)
	retry.Activated:Connect(function()
		if retrying or returning or not retry.Visible then
			return
		end
		retrying = true
		if back then
			-- A delayed platform teleport cannot be cancelled, even if field
			-- progress arrives or our local retry timer expires.
			back.Visible = false
		end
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
	local function say(text: string, info: string?, fieldWait: boolean?, fieldStallSeconds: number?)
		if failed then
			return
		end
		if text ~= status.Text or (info and info ~= detail.Text) then
			resume()
			clock.stage(os.clock(), fieldWait, fieldStallSeconds)
			status.Text = text
			detail.Text = info or "MATCH TRANSFER"
		end
	end
	local function advance(share: number)
		if failed or not clock.advance(share, os.clock()) then
			return
		end
		resume()
		sweep.Visible = false
		local progress = clock.progress
		bar.Size = UDim2.fromScale(progress, 1)
		percent.Text = `{math.floor(progress * 100 + 0.5)}%`
	end
	local previous = -1
	local started = os.clock()
	local watchdog = RunService.Heartbeat:Connect(function()
		if failed or reason.Visible then
			return
		end
		local now = os.clock()
		local elapsed = math.floor(now - started)
		if gui.Enabled and sweep.Visible then
			glow.Offset = Vector2.new(0.55 * math.sin(4 * (now - started)), 0)
		end
		local delay = clock.recovery(now, illustrate ~= nil)
		if delay == "transfer" then
			recovery("Transfer delayed. Wait or leave and reopen the game.", false)
		elseif delay == "field" then
			recovery("Wait for this battle or\nrejoin a public server.", true, "STILL LOADING")
		elseif delay == "timeout" then
			if back then
				back.Visible = false
			end
			recovery("Loading took too long.\nRejoin to try again.", true)
		elseif clock.progress == 0 and elapsed ~= previous then
			percent.Text = if elapsed == 0 then "" else `{elapsed}s`
			previous = elapsed
		end
	end)
	gui.Destroying:Connect(function()
		watchdog:Disconnect()
		connection:Disconnect()
	end)
	return {
		say = say,
		abandoning = function()
			return retrying or returning
		end,
		showMenu = function(visible: boolean)
			if not reason.Visible and gui.Enabled == visible then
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
