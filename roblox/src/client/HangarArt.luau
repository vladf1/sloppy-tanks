--!strict
-- The backdrop and the cards share the ballot's image cache. All controls
-- remain usable if the device has no EditableImage budget.
local Shared = game:GetService("ReplicatedStorage").Shared
local Config = require(Shared.Config)
local Career = require(Shared.Career)
local Report = require(Shared.BattleReport)
local player = game:GetService("Players").LocalPlayer
local Layout = require(Shared.Layout)
local Art = require(script.Parent.HudArt)
local K = require(script.Parent.HudKit)
local UI = require(script.Parent.RoundUI)
local Parts = require(script.Parent.HudSetupParts)
local V, hex = Vector2.new, K.hex
local Hangar = {}

function Hangar.backdrop(root: Frame, tall: boolean, short: boolean)
	local w = if tall then 736 elseif short then 1120 else 1280
	local h = w * 9 / 16
	local x = if tall then -70 elseif short then -155 else -180
	local y = if tall then -64 elseif short then -130 else -146
	local compact = tall or short
	local image = UI.photo(root, "Hangar", w, h)
	image.Position = UDim2.fromOffset(x, y)
	image.BackgroundTransparency = 1
	local shade = K.rect(root, x, y, w, h, K.WHITE)
	local navy = { { 0, hex(0x071832) } }
	K.vgradient(navy, { { 0, 1 }, { 0.15, 0 }, { 0.80, 0 }, { 0.89, 0.79 }, { 1, 1 } }).Parent =
		shade
	local side = K.rect(root, x, y, w, h, K.WHITE)
	K.hgradient(navy, { { 0, 1 }, { 0.14, 0 }, { 0.52, 0 }, { 0.70, 0.94 }, { 1, 1 } }).Parent =
		side
	local fallback = UI.text(
		root,
		"SLOPPY TANKS",
		0,
		0,
		if compact then 120 else 242,
		65,
		if compact then 16 else 30,
		K.WHITE,
		true,
		true
	)
	local box = K.rect(root, 6, 3, 0, 0, K.BLACK, 0)
	K.create("UIScale", { Scale = if compact then 1.08 else 1.94, Parent = box })
	Art.logo(box, Vector2.zero, function(ok)
		if fallback.Parent then
			fallback.Visible = not ok
		end
	end)
end

function Hangar.arrow(parent: Instance, x: number, y: number, dir: number, size: number)
	for _, side in { -1, 1 } do
		K.line(
			parent,
			V(x + dir * size * 0.36, y),
			V(x - dir * size * 0.36, y + side * size * 0.76),
			K.WHITE,
			1,
			size * 0.34
		)
	end
end

local function tick(parent: Instance, x: number)
	local check = K.rect(parent, x, 10, 28, 28, K.GOLD, 1, 14)
	K.line(check, V(7, 14), V(12, 19), K.INK_1, 1, 4)
	K.line(check, V(12, 19), V(22, 9), K.INK_1, 1, 4)
	return check
end

function Hangar.button(
	root: Instance,
	name: string,
	x: number,
	y: number,
	w: number,
	h: number,
	clicked: () -> ()
): TextButton
	local button = K.create("TextButton", {
		Name = name,
		Text = "",
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(w, h),
		BackgroundColor3 = hex(0x142e52),
		Parent = root,
	}, { K.corner(13), K.stroke(hex(0x52769b), 2) })
	button.Activated:Connect(clicked)
	return button
end

-- A gradient on the image itself fades it into the button's solid colour.
local function art(button: TextButton, id: string)
	local photo = UI.photo(button, id, 10, 10)
	photo.Size = UDim2.fromScale(0.74, 1)
	photo.Position = UDim2.fromScale(0.26, 0)
	K.hgradient({ { 0, K.WHITE } }, { { 0, 0 }, { 0.15, 0.05 }, { 0.53, 1 } }).Parent = photo
	return photo
end

function Hangar.mode(
	root: Frame,
	solo: boolean,
	x: number,
	y: number,
	w: number,
	h: number,
	tall: boolean,
	clicked: () -> ()
)
	local name = if solo then "SOLO ASSAULT" else "TEAM BATTLE"
	local button = Hangar.button(root, name, x, y, w, h, clicked)
	button.BackgroundColor3 = hex(if solo then 0x952e09 else 0x0b397e)
	local edge = button:FindFirstChildOfClass("UIStroke") :: UIStroke
	art(button, if solo then "Solo" else "Team")
	local check = tick(button, w - 38)
	K.shadowed({
		Position = UDim2.fromOffset(18, h / 2 - 30),
		Text = name,
		FontFace = K.DISPLAY,
		TextSize = if tall then 26 else 31,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = K.WHITE,
		Size = UDim2.fromOffset(w - 32, 42),
		Parent = button,
	}, 3, 0.72)
	local detail = UI.text(button, "", 18, h / 2 + 6, w - 28, 24, if tall then 14 else 16, K.WHITE)
	return function(isSolo: boolean, map: string, link: string?)
		local selected = isSolo == solo
		check.Visible = selected
		edge.Color = if selected then K.GOLD elseif solo then hex(0xc0683d) else hex(0x4684d4)
		edge.Thickness = if selected then 4 else 2
		local n = Layout.maps[map].rules.teamSize
		detail.Text = if link
			then link
			elseif solo then `One life · Survive {Config.Solo.time / 60} min`
			else `{n} vs {n} · First to {Config.Match.scoreLimit} KOs`
	end
end

function Hangar.rules(root: Frame, x: number, y: number, w: number, h: number, tall: boolean)
	local row = K.rect(root, x, y, w, h, K.BLACK, 0)
	row.Name = "TeamRules"
	local half = w / 2
	local mid = h / 2
	local size = if tall then 17 else 20
	K.rect(row, half, mid - 13, 1, 26, K.PLATE_EDGE, 0.4)
	local clock = K.rect(row, half * 0.17 - 10, mid - 10, 20, 20, K.BLACK, 0, 10)
	K.stroke(K.TEXT_LABEL, 2).Parent = clock
	K.line(clock, V(10, 4), V(10, 10), K.TEXT_LABEL, 1, 2)
	K.line(clock, V(10, 10), V(15, 13), K.TEXT_LABEL, 1, 2)
	UI.text(
		row,
		`{Config.Match.roundTime / 60} MIN ROUND`,
		half * 0.17 + 23,
		0,
		half * 0.83 - 23,
		h,
		size,
		K.TEXT,
		true
	)
	local mark = K.rect(row, half + half * 0.12 - 10, mid - 10, 20, 20, K.BLACK, 0)
	K.rect(mark, 7, 0, 6, 20, K.TEXT_LABEL, 1, 1)
	K.rect(mark, 0, 7, 20, 6, K.TEXT_LABEL, 1, 1)
	UI.text(
		row,
		`{Config.Match.respawnSeconds} SEC RESPAWN`,
		half + half * 0.12 + 23,
		0,
		half * 0.88 - 23,
		h,
		size,
		K.TEXT,
		true
	)
	return row
end

local function caption(id: string)
	return if id == "Cockpit"
		then "FIRST-PERSON"
		elseif id == "Classic" then "TOP-DOWN"
		else string.upper(Layout.maps[id].name)
end

local CLEAR_COLOR = hex(0x6ff5ba)

function Hangar.soloBest(seconds: number): (string, Color3)
	if seconds >= Config.Solo.time then
		return "CLEARED  " .. Report.duration(seconds), CLEAR_COLOR
	end
	return "BEST  " .. Report.duration(seconds), K.GOLD_HOT
end

local function clearCount(difficulty: string): string
	local cleared = 0
	for _, map in Layout.order do
		local field = Career.soloFields(map, difficulty)
		if (player:GetAttribute(field) or 0) >= Config.Solo.time then
			cleared += 1
		end
	end
	return `{cleared}/{#Layout.order}`
end

function Hangar.choice(
	root: Frame,
	name: string,
	x: number,
	y: number,
	w: number,
	h: number,
	clicked: () -> ()
)
	local button = Hangar.button(root, name, x, y, w, h, clicked)
	local bg = K.rect(button, 0, 0, w, h, K.INK_1, 0)
	Hangar.arrow(button, w - 16, h / 2, 1, 9)
	local heading = UI.text(button, name, 13, h / 2 - 24, w - 30, 20, 13, K.TEXT_LABEL)
	heading.Name = "Heading"
	local label =
		UI.text(button, "", 13, h / 2 - 4, w - 34, 30, if w < 200 then 17 else 20, K.WHITE, true)
	local last = ""
	return function(id: string, difficulty: string?)
		heading.Text = if difficulty then `MAP   ·   {clearCount(difficulty)} CLEARED` else name
		if last == id then
			return
		end
		last = id
		bg:ClearAllChildren()
		-- Keep the label legible on bright maps.
		local photo = UI.photo(bg, id, math.floor(w * 0.75), h)
		photo.Position = UDim2.fromScale(0.25, 0)
		K.hgradient({ { 0, K.WHITE } }, { { 0, 0 }, { 0.42, 0.3 }, { 1, 0.92 } }).Parent = photo
		label.Text = caption(id)
	end
end

-- A new profile may finish loading while the picker is already open.
local function personalBest(
	button: TextButton,
	map: string,
	difficulty: string,
	progress: TextLabel
)
	local timeField, koField = Career.soloFields(map, difficulty)
	local chip = K.rect(button, 10, 10, 270, 34, hex(0x061631), 0.92, 10)
	chip.Name = "PersonalBest"
	local star = Art.icon(chip, "star", V(17, 17), 20, K.GOLD)
	local label = UI.text(chip, "", 33, 0, 233, 34, 17, K.GOLD_HOT, true)
	local function update()
		progress.Text = clearCount(difficulty) .. " MAPS CLEARED"
		local time = player:GetAttribute(timeField)
		local kills = player:GetAttribute(koField) or 0
		chip.Visible = time ~= nil
		if time then
			local best, color = Hangar.soloBest(time)
			label.Text = best .. "   ·   " .. kills .. (if kills == 1 then " KO" else " KOs")
			label.TextColor3 = color
			star.ImageColor3 = color
		end
	end
	for _, field in { timeField, koField } do
		local changed = player:GetAttributeChangedSignal(field):Connect(update)
		chip.Destroying:Once(function()
			changed:Disconnect()
		end)
	end
	update()
end

function Hangar.picker(
	root: Frame,
	title: string,
	ids: { string },
	selected: string,
	tall: boolean,
	pick: (string) -> (),
	difficulty: string?
)
	local gui = game:GetService("GuiService")
	local previous = gui.SelectedObject
	local shade = K.create("TextButton", {
		Name = "Picker",
		Text = "",
		Size = UDim2.fromScale(5, 5),
		Position = UDim2.fromScale(-2, -2),
		BackgroundColor3 = K.INK_0,
		BackgroundTransparency = 0.16,
		AutoButtonColor = false,
		Selectable = false,
		Parent = root,
	})
	local cols = if tall or #ids == 1 then 1 else 2
	local w = if tall then 322 else 368
	local rows = math.ceil(#ids / cols)
	-- Reserve a full touch target above the photos, including on the short
	-- landscape canvas. Keep the close mark at the same visual size.
	local target = if tall then 68 else 84
	local header = target + 20
	local available = root.Size.Y.Offset - header - 10
	local h = math.min(if tall then 162 else 173, math.floor(available / rows) - 16)
	local width = cols * (w + 18) + 26
	local height = header + rows * (h + 16) + 10
	local panel = K.rect(shade, 0, 0, width, height, K.INK_2, 1, 20)
	panel.Active = true
	panel.AnchorPoint = V(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	K.stroke(K.PLATE_EDGE, 2, 0.45).Parent = panel
	local progress = nil
	if difficulty then
		progress =
			UI.text(panel, "", 22, header / 2 + 5, width - target - 50, 26, 17, CLEAR_COLOR, true)
		progress.Name = "ClearedMaps"
	end
	UI.text(
		panel,
		if difficulty then "MAP   /   " .. string.upper(difficulty) else "CHOOSE " .. title,
		22,
		0,
		width - target - 50,
		if difficulty then header - 26 else header,
		if tall then 26 else 34,
		K.WHITE,
		true
	)
	local function close()
		shade:Destroy()
		if previous and previous.Parent then
			gui.SelectedObject = previous
		end
	end
	shade.Activated:Connect(close)
	local closeButton = Parts.closeButton(panel, V(width - header / 2 - 25, header / 2 - 25), 50)
	closeButton.AnchorPoint = V(0.5, 0.5)
	closeButton.Position = UDim2.fromScale(0.5, 0.5)
	closeButton.Size = UDim2.fromOffset(target, target)
	closeButton.Activated:Connect(close)
	for i, id in ids do
		local button = Hangar.button(
			panel,
			id,
			22 + (i - 1) % cols * (w + 18),
			header + math.floor((i - 1) / cols) * (h + 16),
			w,
			h,
			function()
				close()
				pick(id)
			end
		)
		UI.photo(button, id, w, h)
		local wash = K.rect(button, 0, 0, w, h, K.WHITE, 1, 11)
		K.vgradient({ { 0, K.INK_0 } }, { { 0, 0 }, { 0.44, 0 }, { 1, 0.97 } }).Parent = wash
		UI.text(button, caption(id), 14, h - 46, w - 20, 40, 22, K.WHITE, true)
		if difficulty and progress then
			personalBest(button, id, difficulty, progress)
		end
		if selected == id then
			tick(button, w - 38)
			local rim = button:FindFirstChildOfClass("UIStroke") :: UIStroke
			rim.Color = K.GOLD
			rim.Thickness = 4
			if previous then
				gui.SelectedObject = button
			end
		end
	end
end

return Hangar
