--!strict
-- The two corner sticks and right-thumb keys from ui/touch.rs.
-- Everything is built once. Only the keys are GuiButtons: Controls routes the
-- sticks by where a finger first lands, retaining each touch as it drags off.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Config = require(Shared.Config)
local TouchInput = require(Shared.TouchInput)

local Controls = require(script.Parent.Controls)
local HudIcons = require(script.Parent.HudIcons)
local HudKit = require(script.Parent.HudKit)
local HudPanel = require(script.Parent.HudPanel)

local create = HudKit.create
local hex = HudKit.hex
local middle = Vector2.new(0.5, 0.5)

local HudTouch = {}

local function place(at: Vector2): UDim2
	return UDim2.fromOffset(at.X, at.Y)
end

local function disc(
	parent: Instance,
	diameter: number,
	color: Color3,
	alpha: number,
	rim: UIStroke?
): Frame
	local face = create("Frame", {
		AnchorPoint = middle,
		BackgroundColor3 = color,
		BackgroundTransparency = 1 - alpha,
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(diameter, diameter),
		Parent = parent,
	}, { HudKit.round() })
	if rim then
		rim.Parent = face
	end
	return face
end

local function ticks(parent: Frame, radius: number, color: Color3, opacity: number)
	for _, side in { -1, 1 } do
		HudKit.rect(parent, radius - 1, radius + side * (radius - 10) - 4, 2, 8, color, opacity, 1)
		HudKit.rect(parent, radius + side * (radius - 10) - 4, radius - 1, 8, 2, color, opacity, 1)
	end
end

local function stick(parent: Instance, fire: boolean, layout: TouchInput.Layout)
	local radius, phone = layout.ring, layout.phone
	local center = if fire then layout.fire else layout.drive
	local rim = HudKit.stroke(hex(0xdff0ff), 2)
	local base = disc(parent, 2 * radius, hex(0x0a1730), 0.48, rim)
	base.Name = if fire then "Fire" else "Drive"
	disc(base, radius, HudKit.WHITE, 0, HudKit.stroke(hex(0xbfe2ff), 1, 0.8))
	ticks(base, radius, hex(0xbfe2ff), 0.4)
	local light = if fire then hex(0xfff0c8) else hex(0xe8f8ff)
	local glow = if fire then hex(0xffb347) else hex(0x6fd2ff)
	-- Rotating a clipping frame disables Roblox clipping, so use a gradient on
	-- a round stroke for the moving segment of light.
	local edge = HudKit.stroke(light, 3)
	disc(base, 2 * radius, light, 0, edge)
	local arc = create("UIGradient", {
		Parent = edge,
		Transparency = HudKit.alphas({
			{ 0, 0 },
			{ 0.84, 0 },
			{ 0.87, 0.8 },
			{ 1, 1 },
		}),
	})
	local knob = disc(base, 60, hex(0x06102a), 0.4, nil)
	local halo = disc(knob, 70, glow, 0.18, nil)
	local face = disc(knob, 50, HudKit.WHITE, 1, HudKit.stroke(hex(0xe8f4ff), 2))
	local colors = if fire
		then { 0x9a8a72, 0x4f4436, 0x221b14 }
		else { 0x6f97c4, 0x2b4f7f, 0x12274a }
	HudKit.vgradient({
		{ 0, light },
		{ 0.08, hex(colors[1]) },
		{ 0.6, hex(colors[2]) },
		{ 1, hex(colors[3]) },
	}).Parent =
		face
	if fire then
		disc(face, 27, HudKit.WHITE, 0, HudKit.stroke(HudKit.GOLD, 1.6))
		ticks(face, 25, HudKit.GOLD, 1)
	else
		disc(face, 34, HudKit.WHITE, 0, HudKit.stroke(HudKit.WHITE, 1.2, 0.8))
	end
	local size = TouchInput.labelSize
	local tag = HudKit.rect(parent, 0, 0, size.X, size.Y, hex(0x06102a), 0.77, 10)
	tag.AnchorPoint = middle
	tag.Name = base.Name .. "Label"
	-- On a phone there is no room below the ring. Use its lower edge
	-- until the thumb lands, then get out of the moving knob's way.
	tag.Position = place(center + layout.labelOffset)
	local name = HudKit.label({
		Size = UDim2.fromScale(1, 1),
		TextSize = 12,
		TextColor3 = light,
		Parent = tag,
	})
	local shownOrigin: Vector2? = nil
	local shownOffset: Vector2? = nil
	local shownStage: string? = nil
	return function(finger: TouchInput.Finger?)
		local origin = if finger then finger.origin else center
		if shownOrigin ~= origin then
			shownOrigin = origin
			base.Position = place(origin)
		end
		local stage = if finger then finger.stage else "idle"
		if stage ~= shownStage then
			shownStage = stage
			rim.Transparency = if finger then 0.3 elseif phone then 0.45 else 0.6
			halo.Visible = finger ~= nil
			local cancelled = fire and stage == "cancelled"
			tag.Visible = not phone or not finger or cancelled
			name.Text = if not fire then "DRIVE" elseif cancelled then "CANCEL" else "FIRE"
		end
		local offset = if finger then TouchInput.knob(finger, fire) else Vector2.zero
		if offset ~= shownOffset then
			shownOffset = offset
			knob.Position = UDim2.new(0.5, offset.X, 0.5, offset.Y)
			edge.Enabled = offset.Magnitude > 0
			if edge.Enabled then
				arc.Rotation = math.deg(math.atan2(offset.Y, offset.X))
			end
		end
	end
end

local function key(parent: Instance, name: string, position: Vector2, radius: number)
	local button = create("TextButton", {
		Name = name,
		AnchorPoint = middle,
		AutoButtonColor = false,
		BackgroundColor3 = HudKit.WHITE,
		Text = "",
		Size = UDim2.fromOffset(radius * 2, radius * 2),
		Position = place(position),
		Parent = parent,
	}, {
		HudKit.round(),
		HudKit.vgradient({ { 0, hex(0x244570) }, { 0.3, hex(0x183460) }, { 1, hex(0x0b1a33) } }),
		HudKit.stroke(hex(0xbfe2ff), 1, 0.7),
	})
	return button
end

local function mineKey(parent: Instance, layout: TouchInput.Layout)
	local r = if layout.phone then 26 else 38
	local button = key(parent, "Mine", layout.mine, r)
	local _, setReady = HudKit.arc(button, Vector2.new(r, r), r - 1.5, 3, HudKit.GOLD)
	local scale = r / 38
	local icon =
		HudIcons.make(button, "mine", Vector2.new(r, r - 7 * scale), 26 * scale, HudKit.GOLD_HOT)
	local name = HudKit.label({
		AnchorPoint = middle,
		Position = UDim2.new(0.5, 0, 0.5, 15 * scale),
		Size = UDim2.fromOffset(2 * r, 16),
		TextSize = math.max(10, 12 * scale),
		Parent = button,
	})
	local left = -1
	button.InputBegan:Connect(function(input: InputObject)
		if
			left == 0
			and (
				input.UserInputType == Enum.UserInputType.Touch
				or input.UserInputType == Enum.UserInputType.MouseButton1
			)
		then
			Controls.command({ kind = "mine" })
		end
	end)
	return function(cooldown: number)
		if left == cooldown then
			return
		end
		left = cooldown
		setReady(1 - cooldown / math.max(Config.Mine.cooldownSeconds, cooldown))
		name.Text = if cooldown > 0 then string.format("%.1fs", cooldown) else "MINE"
		name.TextColor3 = if cooldown > 0 then hex(0xa1b4c6) else HudKit.TEXT
		HudIcons.tint(icon, if cooldown > 0 then hex(0x6d84a0) else HudKit.GOLD_HOT)
	end
end

local function ammoKey(parent: Frame, position: Vector2, onEmpty: (() -> ())?)
	local button = key(parent, "Next ammo", position, 26)
	local rim = button:FindFirstChildOfClass("UIStroke") :: UIStroke
	local icon = HudIcons.make(button, "standard", Vector2.new(26, 19), 20, HudKit.WHITE)
	local count = HudKit.label({
		Position = UDim2.fromOffset(0, 30),
		Size = UDim2.fromOffset(52, 16),
		TextSize = 12,
		Parent = button,
	})
	local infinity = HudIcons.infinity(button, Vector2.new(26, 38), 16, HudKit.WHITE)
	local selected = ""
	local choice = false
	button.Activated:Connect(function()
		if choice then
			Controls.command({ kind = "cycle", direction = 1 })
		elseif selected == "Standard" and parent.Visible and onEmpty then
			onEmpty()
		end
	end)
	return function(state: HudPanel.PanelState)
		local stocked = false
		for _, rounds in state.ammo do
			stocked = stocked or rounds > 0
		end
		if selected ~= state.selected or stocked ~= choice then
			selected = state.selected
			choice = stocked
			local color = Config.Weapons[selected].color
			rim.Color = if choice then color else hex(0xbfe2ff)
			rim.Transparency = if choice then 0 else 0.7
			rim.Thickness = if choice then 2.5 else 1
			HudIcons.swap(icon, selected:lower(), color, if choice then 1 else 0.5)
			infinity.Visible = selected == "Standard"
			count.Visible = not infinity.Visible
		end
		count.Text = tostring(state.ammo[selected] or 0)
	end
end

-- WorldHud hides the driver's meters inside the turret. Spawn protection
-- takes priority over any remaining capacity from a shield pickup.
local function shieldShare(own: Model?): number
	if not own then
		return 0
	end
	if own:GetAttribute("Protected") then
		return 1
	end
	if (own:GetAttribute("ShieldTime") or 0) <= 0 then
		return 0
	end
	return math.clamp((own:GetAttribute("Shield") or 0) / Config.Combat.shieldCapacity, 0, 1)
end

-- A phone has no tank panel. Its compass and hull readout are needed only
-- inside the turret, where the player's own world-space bar is hidden.
local function cockpitPlate(parent: Instance, layout: TouchInput.Layout)
	-- On narrow phones the old stacked dial reached the reticle. Place it
	-- beside the health bar, between the sticks or the two raised keys.
	local compact = layout.size.X < 580
	local toolbar = TouchInput.phoneBar(layout.size)
	local width = if toolbar.compact then 128 else 148
	local between = layout.size.X - 2 * (layout.drive.X + layout.ring)
	local landscape = layout.size.X > layout.size.Y
	local bottom = if not compact then 10 elseif between >= width or landscape then 78 else 158
	local plate =
		HudKit.rect(parent, 0, 0, width, if compact then 46 else 31, hex(0x06102a), 0.84, 6)
	plate.Name = "Hull"
	if toolbar.compact then
		-- The sticks leave as little as 24px between them. Cockpit hides
		-- Classic's zoom keys, freeing their 88px slot beside the score.
		create("UIScale", { Scale = 88 / width, Parent = plate })
		plate.AnchorPoint = middle
		plate.Position = UDim2.fromOffset(toolbar.zoomRight - 44, toolbar.top + 25)
	else
		if landscape and between < width then
			create("UIScale", { Scale = between / width, Parent = plate })
		end
		plate.AnchorPoint = Vector2.new(0.5, 1)
		plate.Position = UDim2.new(0.5, 0, 1, -bottom)
	end
	local icon = HudIcons.make(plate, "hull", Vector2.new(20, 15.5), 16, HudKit.WHITE)
	local hp = HudKit.label({
		Position = UDim2.fromOffset(32, 0),
		Size = UDim2.fromOffset(42, 31),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextSize = 20,
		FontFace = HudKit.DISPLAY,
		Parent = plate,
	})
	local bar = HudKit.rect(
		plate,
		if compact then 11 else 76,
		if compact then 37 else 15,
		60,
		7,
		hex(0x030913),
		1,
		3
	)
	bar.Name = "Health"
	local shield = HudKit.rect(bar, 0, -6, 60, 4, hex(0x6fe6ff), 1, 2)
	shield.Name = "Shield"
	shield.Visible = false
	local fill = HudKit.rect(bar, 0, 0, 60, 7, HudKit.WHITE, 1, 3)
	fill.Name = "Fill"
	for i = 1, 9 do
		HudKit.rect(bar, 6 * i - 1, 0, 1, 7, hex(0x030913))
	end
	local dial = HudKit.rect(
		plate,
		if toolbar.compact then 64 elseif compact then 80 else 42,
		if compact then 0 else -59,
		64,
		46,
		HudKit.BLACK,
		0,
		0
	)
	dial.Name = "Compass"
	local previous, previousShield = -1, 0
	local turn = HudPanel.compassDial(dial, 46)
	return function(state: HudPanel.PanelState, own: Model?)
		plate.Visible = state.compass ~= nil
		if state.compass then
			turn(state.compass)
			local ratio = math.clamp(state.hp / state.maxHp, 0, 1)
			local share = shieldShare(own)
			hp.Text = tostring(math.ceil(state.hp))
			if previous ~= ratio then
				fill.Size = UDim2.fromScale(ratio, 1)
				fill.BackgroundColor3 = HudKit.hullRamp(ratio)
			end
			if share ~= previousShield then
				shield.Visible = share > 0
				shield.Size = UDim2.new(share, 0, 0, 4)
			end
			if (share > 0) ~= (previousShield > 0) then
				if share > 0 then
					HudIcons.swap(icon, "shield", shield.BackgroundColor3)
				else
					HudIcons.swap(icon, "hull", fill.BackgroundColor3)
				end
			elseif share == 0 and previous ~= ratio then
				HudIcons.tint(icon, fill.BackgroundColor3)
			end
			previous, previousShield = ratio, share
		end
	end
end

function HudTouch.build(parent: Instance, layout: TouchInput.Layout, onEmptyAmmo: (() -> ())?)
	local root = create("Frame", {
		Name = "Touch",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Parent = parent,
	})
	local drive = stick(root, false, layout)
	local fire = stick(root, true, layout)
	local mine = mineKey(root, layout)
	local ammo = if layout.phone then ammoKey(root, layout.ammo, onEmptyAmmo) else nil
	local cockpit = if layout.phone then cockpitPlate(root, layout) else nil
	local function update(state: HudPanel.PanelState?, own: Model?)
		root.Visible = state ~= nil
		Controls.setLayout(if state then layout else nil)
		if not state then
			return
		end
		drive(Controls.drive)
		fire(Controls.fire)
		mine(state.mineCooldown)
		if ammo and cockpit then
			ammo(state)
			cockpit(state, own)
		end
	end
	return { frame = root, update = update, size = layout.size }
end

export type View = { frame: Frame, update: (HudPanel.PanelState?, Model?) -> (), size: Vector2 }
return HudTouch
